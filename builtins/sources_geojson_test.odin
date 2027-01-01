#+test
#+private file
package mln_builtins

// The golden tests compare what the GeoJSON sources' tiler and clusters make of
// the package's fixtures with what the oracle, which
// testdata/sources_geojson/README names, made of them:
// testdata/sources_geojson/golden.tsv holds a hash of a text form of each tile,
// coordinates and property bits included. The others check that a source's
// description, its data's edit and a tile's request free what they take on
// every path.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

write_coord :: proc(b: ^strings.Builder, coord: [2]$T) {
	when T == f64 {
		fmt.sbprintf(b, "%016x,%016x ", transmute(u64)coord.x, transmute(u64)coord.y)
	} else {
		fmt.sbprintf(b, "%d,%d ", coord.x, coord.y)
	}
}

write_line :: proc(b: ^strings.Builder, line_: geo_types.Line_String($T)) {
	strings.write_byte(b, '(')
	for c in line_.coords {
		write_coord(b, c)
	}
	strings.write_byte(b, ')')
}

write_polygon :: proc(b: ^strings.Builder, polygon: geo_types.Polygon($T)) {
	strings.write_byte(b, '[')
	write_line(b, polygon.exterior)
	for interior in polygon.interiors {
		write_line(b, interior)
	}
	strings.write_byte(b, ']')
}

write_geometry :: proc(b: ^strings.Builder, geometry: ^geo_types.Geometry($T)) {
	#partial switch g in geometry {
	case geo_types.Point(T):
		strings.write_string(b, "P ")
		write_coord(b, g.coord)
	case geo_types.Multi_Point(T):
		strings.write_string(b, "MP ")
		for p in g.points {
			write_coord(b, p.coord)
		}
	case geo_types.Line_String(T):
		strings.write_string(b, "L ")
		write_line(b, g)
	case geo_types.Multi_Line_String(T):
		strings.write_string(b, "ML ")
		for l in g.lines {
			write_line(b, l)
		}
	case geo_types.Polygon(T):
		strings.write_string(b, "Y ")
		write_polygon(b, g)
	case geo_types.Multi_Polygon(T):
		strings.write_string(b, "MY ")
		for p in g.polygons {
			write_polygon(b, p)
		}
	case:
		strings.write_string(b, "a tile has no such geometry")
	}
}

write_value :: proc(b: ^strings.Builder, value: ^mln_style.Feature_Value) {
	switch &v in value {
	case mln_style.Feature_Value_Null:
		strings.write_byte(b, 'n')
	case bool:
		strings.write_byte(b, 't' if v else 'f')
	case u64:
		fmt.sbprintf(b, "u%d", v)
	case i64:
		fmt.sbprintf(b, "i%d", v)
	case f64:
		fmt.sbprintf(b, "d%016x", transmute(u64)v)
	case string:
		fmt.sbprintf(b, "\"%s\"", v)
	case [dynamic]mln_style.Feature_Value:
		strings.write_byte(b, '[')
		for &item in v {
			write_value(b, &item)
			strings.write_byte(b, ' ')
		}
		strings.write_byte(b, ']')
	case ^mln_style.Value_Object:
		write_properties(b, v)
	}
}

write_properties :: proc(b: ^strings.Builder, properties: ^mln_style.Property_Map) {
	strings.write_byte(b, '{')
	it := mln_style.sorted_map_iter(properties)
	for key, value in mln_style.sorted_map_iter_next(&it) {
		fmt.sbprintf(b, "%s=", key)
		write_value(b, value)
		strings.write_byte(b, ' ')
	}
	strings.write_byte(b, '}')
}

write_feature :: proc(b: ^strings.Builder, feature: ^mln_style.Feature($T, $P)) {
	if geometry, ok := &feature.geometry.?; ok {
		write_geometry(b, geometry)
	} else {
		strings.write_byte(b, '-')
	}
	strings.write_string(b, " id=")
	switch id in feature.id {
	case mln_style.Identifier_Null:
		strings.write_byte(b, 'n')
	case u64:
		fmt.sbprintf(b, "u%d", id)
	case i64:
		fmt.sbprintf(b, "i%d", id)
	case f64:
		fmt.sbprintf(b, "d%016x", transmute(u64)id)
	case string:
		fmt.sbprintf(b, "\"%s\"", id)
	}
	strings.write_byte(b, ' ')
	when P == mln_style.Property_Map {
		write_properties(b, &feature.properties)
	} else {
		write_properties(b, &feature.properties.property_map)
	}
	strings.write_byte(b, '\n')
}

fnv :: proc(text: string) -> u64 {
	hash := u64(0xcbf29ce484222325)
	for byte_ in transmute([]byte)text {
		hash = (hash ~ u64(byte_)) * 0x100000001b3
	}
	return hash
}

// The tile options of the golden's `cut<i>` rows, and whether they clip.
Cut_Options :: struct {
	options: Tile_Options,
	clip:    bool,
}

// A case's data, made the first time a row needs it.
Case :: struct {
	data:     ^Geo_JSON_Data, // Strong.
	world:    mln_style.World_Mapping,
	features: Features, // In the world square; nil until a `cut<i>` row.
	source:   string, // The fixture's text, in temp memory.
}

case_destroy :: proc(self: ^Case) {
	geo_json_data_release(self.data)
	features_destroy(&self.features)
	mln_style.world_mapping_destroy(&self.world)
	self^ = {}
}

parse :: proc(t: ^testing.T, source: string, loc := #caller_location) -> geojson.Geo_Json {
	parsed, err := geojson.geo_json_from_str(source)
	if !testing.expectf(t, err == nil, "%v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return parsed
}

case_init :: proc(t: ^testing.T, self: ^Case, file, world, options: string) {
	if world == "identity" {
		self.world = mln_style.world_mapping_make(support.arc_create(mln_style.crs_identity(), mln_style.crs_destroy))
	}
	json, json_err := serde_json.from_str(options)
	defer serde_json.value_destroy(&json)
	testing.expectf(t, json_err == nil, "%s: %v", options, json_err)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	convertible := mln_style.convertible_from_t(&json)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	converted, ok := mln_style.convert_geojson_options(&convertible, functions, &error)
	if !testing.expectf(t, ok, "%s: %s", options, error.message) {
		testing.fail_now(t)
	}
	shared := new_clone(converted)
	defer {
		mln_style.geo_json_options_destroy(shared)
		free(shared)
	}

	bytes, read := testkit.read_crate_file(
		t,
		"crates/core/builtins",
		fmt.tprintf("testdata/%s", file),
		context.temp_allocator,
	)
	if !read {
		testing.fail_now(t)
	}
	self.source = string(bytes)
	data, err := create_geojson_data_in(parse(t, self.source), shared, &self.world)
	if !testing.expectf(t, err == nil, "%s: %v", file, err) {
		testing.fail_now(t)
	}
	self.data = data
}

// Checks the golden's rows of `cases`.
check_golden :: proc(t: ^testing.T, cases: ..string) {
	cuts := [3]Cut_Options {
		{TILE_OPTIONS_DEFAULT, true},
		{{tolerance = 1.0, extent = 8192, buffer = 128, line_metrics = true}, false},
		{{tolerance = 0.5, extent = 8192, buffer = 20000, line_metrics = false}, false},
	}
	bytes, read_err := os.read_entire_file(
		testkit.package_file("testdata/sources_geojson/golden.tsv"),
		context.temp_allocator,
	)
	if !testing.expectf(t, read_err == nil, "golden.tsv: %v", read_err) {
		return
	}
	current: Case
	defer case_destroy(&current)
	taken := false
	seen, rows := 0, 0
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	text := string(bytes)
	for row in strings.split_lines_iterator(&text) {
		fields: [5]string
		rest := row
		for &field in fields {
			field = strings.split_iterator(&rest, "\t") or_break
		}
		if fields[0] == "case" {
			case_destroy(&current)
			taken = false
			for name in cases {
				taken ||= name == fields[1]
			}
			if taken {
				seen += 1
				case_init(t, &current, fields[2], fields[3], fields[4])
			}
			continue
		}
		if !taken {
			continue
		}
		rows += 1
		strings.builder_reset(&b)
		count := 0
		what := strings.split(fields[1], " ", context.temp_allocator)
		numbers: [3]u32
		for part, i in what[1:] {
			ok: bool
			numbers[i], ok = support.parse_int(u32, part)
			testing.expectf(t, ok, "%s", row)
		}
		clusters := geo_json_data_clusters(current.data)
		switch what[0] {
		case "tile":
			tile := geo_json_data_tile_data(
				current.data,
				mln_style.Canonical_Tile_ID{z = u8(numbers[0]), x = numbers[1], y = numbers[2]},
			)
			defer mln_engine.tile_tile_data_destroy(&tile)
			#partial switch data in tile {
			case ^mln_engine.Feature_Parts:
				if data.features != nil {
					count = len(data.features.geo_json_features)
					for &feature in data.features.geo_json_features {
						write_feature(&b, &feature)
					}
				}
				for &whole in data.whole_polygons {
					fmt.sbprintf(&b, "W %d %d ", whole.feature, whole.part)
					write_polygon(&b, whole.polygon)
					strings.write_byte(&b, '\n')
				}
			case ^mln_engine.Shared_Geo_Json_Features:
				count = len(data.geo_json_features)
				for &feature in data.geo_json_features {
					write_feature(&b, &feature)
				}
			case:
				testing.expectf(t, false, "%s: not a tile of GeoJSON", row)
			}
		case "children":
			zoom, zoom_err := cluster_queries_expansion_zoom(clusters, numbers[0])
			testing.expectf(t, zoom_err == nil, "%s: %v", row, zoom_err)
			fmt.sbprintf(&b, "%d\n", zoom)
			children, err := cluster_queries_children(clusters, numbers[0])
			defer features_destroy(&children)
			testing.expectf(t, err == nil, "%s: %v", row, err)
			count = len(children)
			for &feature in children {
				write_feature(&b, &feature)
			}
		case "leaves":
			leaves, err := cluster_queries_leaves(clusters, numbers[0], Page{limit = 7, offset = 3})
			defer features_destroy(&leaves)
			testing.expectf(t, err == nil, "%s: %v", row, err)
			count = len(leaves)
			for &feature in leaves {
				write_feature(&b, &feature)
			}
		case:
			cut := &cuts[what[0][len("cut")] - '0']
			if current.features == nil {
				features, err := mln_style.features(parse(t, current.source))
				testing.expectf(t, err == nil, "%s: %v", row, err)
				current.features = mln_style.features_to_world(features, &current.world)
			}
			tile := cut_tile(
				current.features[:],
				u8(numbers[0]),
				numbers[1],
				numbers[2],
				&cut.options,
				mln_style.world_mapping_wraps(&current.world),
				cut.clip,
			)
			defer tile_features_destroy(&tile)
			count = len(tile)
			for &feature in tile {
				write_feature(&b, &feature)
			}
		}
		made := strings.to_string(b)
		hash := fmt.tprintf("%016x", fnv(made))
		testing.expectf(
			t,
			fmt.tprint(count) == fields[2] && testkit.golden_text(hash, fields[3], hashes = true),
			"%s: %d features, hash %s\n%s",
			row,
			count,
			hash,
			made[:min(len(made), 2000)],
		)
	}
	testing.expect_value(t, seen, len(cases))
	testing.expect(t, rows > 0)
}

@(test)
port__sources__geojson__golden__tiles_of_polygons :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "states", "states-metrics")
}

@(test)
port__sources__geojson__golden__tiles_of_polygons_with_other_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "states-exact", "states-filter", "states-identity")
}

@(test)
port__sources__geojson__golden__tiles_at_the_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "dateline", "dateline-metrics", "dateline-identity", "triangle")
}

@(test)
port__sources__geojson__golden__tiles_of_other_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "feature", "collection", "geometry", "polygon", "line", "single", "places")
}

@(test)
port__sources__geojson__golden__tiles_and_queries_of_clusters :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "clusters", "clusters-properties", "clusters-identity")
}

// The default options but for `cluster`. Release them with
// `support.arc_release`.
shared_options :: proc(cluster: bool) -> ^mln_style.Geo_JSON_Options {
	options := mln_style.geo_json_options_default()
	options.cluster = cluster
	return support.arc_create(options, mln_style.geo_json_options_destroy)
}

// GeoJSON as the style gives it: `source` parsed, or the message `err`.
inline_of :: proc(t: ^testing.T, source: string, err: Maybe(string) = nil) -> ^mln_style.Inline_Geo_Json {
	inline: mln_style.Inline_Geo_Json
	if message, failed := err.?; failed {
		inline.err = strings.clone(message)
	} else {
		inline.value = parse(t, source)
	}
	return support.arc_create(inline, proc(self: ^mln_style.Inline_Geo_Json) {
		if message, failed := self.err.?; failed {
			delete(message)
		} else {
			geojson.geo_json_destroy(&self.value)
		}
	})
}

// What the source type describes for `options` and the fetched `text`, if any.
// The data is a strong reference, nil when it describes none.
describe :: proc(
	options: ^mln_style.Geo_Json_Source_Options,
	text: Maybe(string),
) -> (
	data: ^Geo_JSON_Data,
	err: mln_style.Error,
) {
	fetched: mln_engine.Data
	if source, ok := text.?; ok {
		bytes := make([dynamic]u8, 0, len(source))
		append(&bytes, source)
		fetched = mln_wire.shared_bytes_create(bytes)
	}
	described: mln_engine.Described(^Geo_JSON_Data)
	world: mln_style.World_Mapping
	respond := support.task_make(
		&described,
		proc(captured: ^^mln_engine.Described(^Geo_JSON_Data), arg: mln_engine.Described(^Geo_JSON_Data)) {
			captured^^ = arg
		},
	)
	geo_json_source_type.describe(options, &world, fetched, respond)
	return described.value.? or_else nil, described.err
}

// Three points in one place, one elsewhere: a cluster of three from zoom 0.
POINTS :: `{"type":"FeatureCollection","features":[
	{"type":"Feature","properties":{"n":0},"geometry":{"type":"Point","coordinates":[10,10]}},
	{"type":"Feature","properties":{"n":1},"geometry":{"type":"Point","coordinates":[10,10]}},
	{"type":"Feature","properties":{"n":2},"geometry":{"type":"Point","coordinates":[10,10]}},
	{"type":"Feature","properties":{"n":3},"geometry":{"type":"Point","coordinates":[-170,-60]}}]}`

LINE :: `{"type":"LineString","coordinates":[[0,0],[10,10]]}`

@(test)
port__sources__geojson__describes_a_source_from_what_it_fetched_or_the_style_gives :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := &geo_json_source_type

	fetched := mln_style.Source_Data(mln_style.Geo_Json_Source_Type) {
		options = mln_style.geo_json_source_options_make(shared_options(true)),
	}
	defer mln_style.source_data_destroy(&fetched)
	load := table.load(&fetched, context.allocator)
	_, done := load.(mln_engine.Source_Loading_Load_Done)
	testing.expect(t, done, "a source of no GeoJSON loads nothing")
	mln_engine.source_loading_load_destroy(&load, table.destroy_description)
	_, err := describe(&fetched.options, nil)
	testing.expect(t, err != nil, "a source of no GeoJSON describes nothing")

	fetched.options.input = strings.clone("points.json")
	load = table.load(&fetched, context.allocator)
	_, fetches := load.(mln_engine.Fetch)
	testing.expect(t, fetches, "a source with a URL fetches it")
	mln_engine.source_loading_load_destroy(&load, table.destroy_description)
	offline := table.offline(&fetched, context.allocator)
	defer mln_engine.offline_resources_destroy(&offline)
	resource, is_source := offline.(mln_engine.Offline_Resources_Source)
	testing.expect(t, is_source)
	testing.expect_value(t, resource.url, "points.json")

	data: ^Geo_JSON_Data
	data, err = describe(&fetched.options, POINTS)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, data != nil && geo_json_data_clusters(data) != nil)
	geo_json_data_release(data)
	// Not UTF-8, not JSON, not GeoJSON, a position of one number, and a line, which can't
	// cluster: each logs why and describes an empty source.
	for text in ([?]string{"{\"type\":\"Point\",\"coordinates\":[1,2],\"a\":\"\xff\"}", `{"type":`, `{"type":"Nothing"}`, `{"type":"Point","coordinates":[1]}`, `{"type":"FeatureCollection","features":[{"type":"Feature","properties":{"a":"b"},"id":"c","geometry":` + LINE + `}]}`}) {
		data, err = describe(&fetched.options, text)
		testing.expectf(t, data == nil && err == nil, "%s: %v, %v", text, data, err)
	}

	for inline, i in ([?]^mln_style.Inline_Geo_Json{inline_of(t, LINE), inline_of(t, "", "not GeoJSON")}) {
		listed := mln_style.Source_Data(mln_style.Geo_Json_Source_Type) {
			options = mln_style.geo_json_source_options_make(shared_options(false)),
		}
		defer mln_style.source_data_destroy(&listed)
		listed.options.input = inline
		load = table.load(&listed, context.allocator)
		_, describes := load.(mln_engine.Source_Loading_Load_Describe)
		testing.expect(t, describes, "a source with the style's GeoJSON describes it")
		mln_engine.source_loading_load_destroy(&load, table.destroy_description)
		data, err = describe(&listed.options, nil)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect_value(t, data != nil, i == 0)
		geo_json_data_release(data)
	}
}

@(test)
port__sources__geojson__set_data_replaces_what_a_source_loads :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := mln_style.style_make(
		support.arc_create(
			mln_style.style_registry_make(mln_style.functions_with_builtins(), {}, {}, {}, {}),
			mln_style.style_registry_destroy,
		),
	)
	defer mln_style.style_destroy(&style)
	options := mln_style.geo_json_source_options_make(shared_options(true))
	options.input = inline_of(t, LINE)
	err := mln_style.style_apply(
		&style,
		mln_style.Edit_Add_Source(
			mln_style.source_make("points", mln_style.Source_Data(mln_style.Geo_Json_Source_Type){options = options}),
		),
	)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, geojson_data(mln_style.style_source(&style, "points")) == nil)

	clustered := shared_options(true)
	defer support.arc_release(clustered)
	data, create_err := create_geojson_data(parse(t, POINTS), clustered)
	if !testing.expectf(t, create_err == nil, "%v", create_err) {
		return
	}
	defer geo_json_data_release(data)
	// Dropped unrun, for a source that isn't there, and applied.
	unrun := set_data("points", geo_json_data_retain(data))
	mln_style.edit_destroy(&unrun)
	testing.expect_value(t, support.arc_strong_count(data.owner), 1)
	err = mln_style.style_apply(&style, set_data("elsewhere", geo_json_data_retain(data)))
	testing.expect(t, err != nil)
	testing.expect_value(t, support.arc_strong_count(data.owner), 1)
	err = mln_style.style_apply(&style, set_data("points", geo_json_data_retain(data)))
	testing.expectf(t, err == nil, "%v", err)
	source := mln_style.style_source(&style, "points")
	testing.expect(t, geojson_data(source) == data)
	testing.expect_value(t, support.arc_strong_count(data.owner), 2)
	changed := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
	testing.expect(t, changed.options.input == nil)
	testing.expect_value(t, changed.load, 1)

	// The cluster extension, of the cluster that the root tile has.
	tile := geo_json_data_tile(data, {})
	defer support.arc_release(tile)
	cluster_id: u64
	for &feature in tile.geo_json_features {
		if value, found := mln_style.sorted_map_get(&feature.properties.property_map, "cluster_id"); found {
			cluster_id = value.(u64) or_else 0
		}
	}
	extension :: proc(
		source: ^mln_style.Source,
		extension, field: string,
		cluster_id: u64,
		args: ^mln_style.Property_Map,
	) -> (
		text: string,
		err: mln_style.Error,
	) {
		feature := mln_engine.Tile_Feature {
			properties = mln_style.value_object_make(context.allocator),
			state      = mln_style.value_object_make(context.allocator),
			allocator  = context.allocator,
		}
		defer mln_engine.tile_feature_destroy(&feature)
		mln_style.sorted_map_insert(
			&feature.properties,
			strings.clone("cluster_id"),
			mln_style.Feature_Value(cluster_id),
		)
		value: mln_engine.Feature_Extension_Value
		value, err = geo_json_source_type.query_feature_extension(
			source,
			&feature,
			extension,
			field,
			args,
			context.allocator,
		)
		defer mln_engine.feature_extension_value_destroy(&value)
		b := strings.builder_make(context.temp_allocator)
		switch &v in value {
		case mln_engine.Feature_Extension_Value_Value:
			write_value(&b, &v.feature_value)
		case [dynamic]mln_style.Feature(f64, mln_style.Property_Map):
			for &found in v {
				n, _ := mln_style.sorted_map_get(&found.properties, "n")
				write_value(&b, n)
			}
		}
		return strings.to_string(b), err
	}
	args := mln_style.value_object_make(context.allocator)
	defer property_map_destroy(&args)
	mln_style.sorted_map_insert(&args, strings.clone("limit"), mln_style.Feature_Value(u64(1)))
	mln_style.sorted_map_insert(&args, strings.clone("offset"), mln_style.Feature_Value(u64(1)))
	Extension_Case :: struct {
		extension:  string,
		field:      string,
		cluster_id: u64,
		args:       ^mln_style.Property_Map,
		want:       string,
		fails:      bool,
	}
	for c in ([?]Extension_Case{{"supercluster", "leaves", cluster_id, nil, "u0u1u2", false}, {"supercluster", "leaves", cluster_id, &args, "u1", false}, {"supercluster", "expansion-zoom", cluster_id, nil, "u18", false}, {"supercluster", "parents", cluster_id, nil, "n", false}, {"hypercluster", "leaves", cluster_id, nil, "n", false}, {"supercluster", "leaves", 1 << 40, nil, "n", true}, {"supercluster", "children", 0, nil, "n", true}}) {
		text, extension_err := extension(source, c.extension, c.field, c.cluster_id, c.args)
		if c.fails {
			testing.expectf(t, extension_err != nil && extension_err.kind == .Not_Found, "%v: %v", c, extension_err)
			continue
		}
		testing.expectf(t, extension_err == nil && text == c.want, "%v: %s, %v", c, text, extension_err)
	}

	err = mln_style.style_apply(&style, set_data("points", nil))
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, geojson_data(mln_style.style_source(&style, "points")) == nil)
	testing.expect_value(t, support.arc_strong_count(data.owner), 1)
}

@(test)
port__sources__geojson__a_request_answers_at_once_without_a_group_and_frees_a_cut_dropped_unrun :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := shared_options(false)
	defer support.arc_release(options)
	data, err := create_geojson_data(parse(t, LINE), options)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	defer geo_json_data_release(data)

	// Without a group the data answers at once.
	tile, answered := request_tile(data, {}, {}, nil)
	testing.expect(t, answered)
	parts, is_parts := tile.(^mln_engine.Feature_Parts)
	testing.expect(t, is_parts && len(parts.features.geo_json_features) == 1)
	mln_engine.tile_tile_data_destroy(&tile)
	testing.expect_value(t, support.arc_strong_count(data.owner), 1)

	// A pool without threads runs no task before the request returns; its last
	// handle drops the cut unrun.
	pool := mln_engine.pool_local()
	cuts := mln_engine.task_group_make(&pool)
	tile, answered = request_tile(data, {}, {}, &cuts)
	testing.expect(t, !answered)
	testing.expect_value(t, support.arc_strong_count(data.owner), 2)
	mln_engine.task_group_destroy(&cuts)
	mln_engine.pool_destroy(&pool)
	testing.expect_value(t, support.arc_strong_count(data.owner), 1)
}

// Whether `tile` is the one feature that `LINE` has in the root tile. Takes
// ownership of `tile`.
is_line_tile :: proc(tile: mln_engine.Tile_Tile_Data) -> bool {
	tile := tile
	defer mln_engine.tile_tile_data_destroy(&tile)
	parts, is_parts := tile.(^mln_engine.Feature_Parts)
	return is_parts && len(parts.features.geo_json_features) == 1
}

// Asks for `LINE`'s root tile `count` times, cut on a pool of `threads` threads,
// or, with none, on this one once the request returned. Each request must
// answer once: with its return, or later through its replier. Returns how many
// answered later.
//
// The unnamed parameter is a replier's channel end, for its event type `E`, which
// is the engine's own.
cut_requests :: proc(t: ^testing.T, _: support.Sender($E), threads, count: int) -> (later: int) {
	options := shared_options(false)
	defer support.arc_release(options)
	data, err := create_geojson_data(parse(t, LINE), options)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	defer geo_json_data_release(data)
	{
		pool := mln_engine.pool_make(threads)
		defer mln_engine.pool_destroy(&pool)
		cuts := mln_engine.task_group_make(&pool)
		defer mln_engine.task_group_destroy(&cuts)
		sender, receiver := support.channel_make(E)
		defer support.receiver_destroy(&receiver)
		defer support.sender_destroy(&sender)
		wake := support.arc_closure_create(rawptr(nil), proc(env: rawptr) {})
		defer support.arc_release(wake)
		for i in 0 ..< count {
			replier := mln_engine.Replier {
				load = u64(i),
			}
			replier.inbox.sender = support.sender_clone(sender)
			replier.inbox.wake = support.arc_clone(wake)
			tile, answered := request_tile(data, {}, replier, &cuts)
			if answered {
				testing.expectf(t, is_line_tile(tile), "%d", i)
				continue
			}
			later += 1
			if threads == 0 {
				mln_engine.pool_run_all(&pool)
				if !testing.expect_value(t, support.arc_strong_count(data.owner), 1) do return
			}
			event, sent := support.receiver_recv(receiver)
			load, is_load := event.(intrinsics.type_variant_type_of(E, 0))
			if !testing.expectf(t, sent && is_load && load.load == u64(i), "%d: %v", i, load.load) do return
			reply, is_tile := support.erased_get(load.reply, mln_engine.Tile_Tile_Data)
			testing.expectf(t, is_tile && is_line_tile(mln_engine.tile_tile_data_clone(reply)), "%d", i)
			support.erased_destroy(&load.reply)
		}
		_, again, _ := support.receiver_try_recv(receiver)
		testing.expect(t, !again, "no request answers twice")
		mln_engine.pool_shut_down_and_wait(&pool)
	}
	testing.expect_value(t, support.arc_strong_count(data.owner), 1)
	return
}

@(test)
port__sources__geojson__a_cut_after_its_request_returned_sends_its_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, cut_requests(t, mln_engine.Replier{}.inbox.sender, 0, 2), 2)
}

@(test)
port__sources__geojson__a_request_answers_once_whichever_thread_is_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	_ = cut_requests(t, mln_engine.Replier{}.inbox.sender, 2, 256)
}

// A feature's parts are in the lists of its pool: where another pool's go after
// them, its features find their own, at the heights that they had.
@(test)
port__sources__geojson__tile__geometry__a_pool_goes_after_another :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A pool of a point, a line and a polygon whose x starts at `x`.
	pool_at :: proc(x: f64) -> Feature_Pool {
		raised :: proc(coords: [][2]f64) -> geo_types.Line_String(f64) {
			return geo_types.line_string_from_iter(coords)
		}
		features := [3]mln_style.Feature(f64, mln_style.Property_Map) {
			{geometry = geo_types.Geometry(f64)(geo_types.Point(f64){{x, 0}})},
			{geometry = geo_types.Geometry(f64)(raised({{x, 0}, {x + 1, 1}}))},
			{
				geometry = geo_types.Geometry(f64)(
					geo_types.polygon_make(raised({{x, 0}, {x + 1, 0}, {x + 1, 1}, {x, 0}}), nil),
				),
			},
		}
		defer for &feature in features {
			geometry := &feature.geometry.?
			geo_types.geometry_destroy(geometry)
		}
		heights: [3]mln_style.Heights
		for &list, i in heights {
			list.meters = slice.clone_to_dynamic([]f32{f32(x), 1, 2, 3}[:max(1, 2 * i)], context.temp_allocator)
		}
		world := mln_style.mercator
		return convert(features[:], heights[:], &world, {0}, false)
	}
	pool := pool_at(1)
	defer feature_pool_destroy(&pool)
	feature_pool_append(&pool, pool_at(5))
	if !testing.expect_value(t, len(pool.features), 6) do return
	for feature, i in pool.features {
		testing.expect_value(t, feature.kind, Geometry_Kind(i % 3))
		vertex: u32
		switch feature.kind {
		case .Points:
			vertex = feature.parts.start
		case .Lines:
			vertex = pool.lines[feature.parts.start].points.start
		case .Polygons:
			ring := pool.polygons[feature.parts.start].rings.start
			vertex = pool.rings[ring].points.start
		}
		x := f64(1 if i < 3 else 5)
		testing.expect_value(t, pool.vertices.coords[vertex], [2]f64{x, 0})
		testing.expect_value(t, pool.vertices.meters[vertex], f32(x))
	}
}

@(test)
sources__geojson__source_bounds_include_signed_heights_before_the_first_tile_is_cut :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := mln_style.geo_json_options_default()
	defer mln_style.geo_json_options_destroy(&options)
	Range :: Maybe(mln_style.Range(f32))
	Case :: struct {
		mode:   Maybe(mln_style.Height_Mode),
		bounds: Range,
	}
	raised := mln_style.Range(f32) {
		min = -32.0,
		max = 90.0,
	}
	for c in ([]Case{{nil, nil}, {.Ground, raised}, {.Absolute, raised}}) {
		line := parse(t, `{"type":"LineString","coordinates":[[0,0,-32],[1,0,90],[2,0]]}`)
		options.height_mode = c.mode
		data, err := create_geojson_data(line, &options)
		defer geo_json_data_release(data)
		if !testing.expectf(t, err == nil, "%v", err) do return
		testing.expect_value(t, geo_json_data_height_range(data), c.bounds)
	}
}
