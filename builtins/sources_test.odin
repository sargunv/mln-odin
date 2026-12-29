#+test
#+private file
package mln_builtins

// How the source types' sources load: what they describe their fetched data and
// the style's GeoJSON as, and what they report. `mln-rs`'s integration tests
// cover how their tiles load.

import "base:intrinsics"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// What the source type `type` describes `data` as, for a source of `options`
// on a Mercator map: a fetched resource, or nil for what it makes of the
// options alone.
//
// The caller owns the description; the error lives in temp memory.
describe :: proc(
	t: ^testing.T,
	type: ^mln_engine.Source_Type_Type($S, $D),
	options: ^$O,
	data: Maybe(string),
	loc := #caller_location,
) -> mln_engine.Described(D) where O ==
	intrinsics.type_field_type(S, "options") {
	Described :: mln_engine.Described(D)
	// The one answer is received below, so the channel drops none.
	sender, receiver := support.channel_make(Described)
	defer support.receiver_destroy(&receiver)
	fetched: mln_engine.Data
	if text, ok := data.?; ok {
		bytes_ := make([dynamic]u8, 0, len(text))
		append(&bytes_, text)
		fetched = mln_wire.shared_bytes_create(bytes_)
	}
	world: mln_style.World_Mapping // The zero value: Mercator's.
	type.describe(
		options,
		&world,
		fetched,
		support.task_make(
			sender,
			proc(sender: ^support.Sender(Described), described: Described) {
				// The channel keeps the error, which lives in temp memory for the
				// call alone.
				support.sender_send(sender^, Described{described.value, mln_style.error_clone(described.err)})
			},
			support.sender_destroy,
		),
	)
	described, answered := support.receiver_recv(receiver)
	if !testing.expect(t, answered, "an answer", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	defer mln_style.error_destroy(&described.err)
	return Described{described.value, mln_style.error_clone(described.err, context.temp_allocator)}
}

// In temp memory.
to_string :: proc(err: mln_style.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return strings.to_string(b)
}

// The data of `source`, whose type has the data `T`. Borrowed: valid while
// `source` lives.
source_data :: proc(
	t: ^testing.T,
	$T: typeid,
	source: ^mln_style.Source,
	loc := #caller_location,
) -> ^mln_style.Source_Data(T) {
	if !testing.expect(t, source != nil, "the source", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	data := mln_style.source_data_recover(T, source)
	if !testing.expect(t, data != nil, "a source of the type", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return data
}

// The options of `source`, a GeoJSON source. Borrowed: valid while `source`
// lives.
geojson_options :: proc(
	t: ^testing.T,
	source: ^mln_style.Source,
	loc := #caller_location,
) -> ^mln_style.Geo_Json_Source_Options {
	return &source_data(t, mln_style.Geo_Json_Source_Type, source, loc).options
}

// `source`, a GeoJSON source, with the description `data` gives it. Free it
// with `mln_style.source_destroy`.
described_geojson :: proc(
	t: ^testing.T,
	source: ^mln_style.Source,
	data: Maybe(string),
	loc := #caller_location,
) -> mln_style.Source {
	described := describe(t, &geo_json_source_type, geojson_options(t, source, loc), data, loc)
	if !testing.expectf(t, described.err == nil, "%s", to_string(described.err), loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	description: mln_style.Erased_Description
	if value, ok := described.value.?; ok {
		description = support.arc_erased_create(
			support.erased_make(value, proc(value: ^^Geo_JSON_Data) {geo_json_data_release(value^)}),
		)
	}
	return mln_style.source_with_description(source, description)
}

// Takes ownership of `source`; free the style with `mln_style.style_destroy`.
style_with :: proc(t: ^testing.T, source: mln_style.Source, loc := #caller_location) -> mln_style.Style {
	builtins := registry()
	defer support.arc_release(builtins)
	style := mln_style.style_make(support.arc_clone(builtins.style))
	apply(t, &style, mln_style.Edit_Add_Source(source), loc)
	return style
}

// Takes ownership of `edit`; an error ends the test.
apply :: proc(t: ^testing.T, style: ^mln_style.Style, edit: mln_style.Edit, loc := #caller_location) {
	err := mln_style.style_apply(style, edit)
	if !testing.expectf(t, err == nil, "applied: %s", to_string(err), loc = loc) {
		testing.fail_now(t, loc = loc)
	}
}

// The source the style JSON `json_` converts to, which the caller frees with
// `mln_style.source_destroy`, or why it doesn't convert, in temp memory.
converted_source :: proc(
	t: ^testing.T,
	json_: string,
	loc := #caller_location,
) -> (
	source: mln_style.Source,
	err: Maybe(string),
) {
	value, json_err := serde_json.from_str(json_)
	if !testing.expect(t, json_err == nil, "JSON", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	defer serde_json.value_destroy(&value)
	builtins := registry()
	defer support.arc_release(builtins)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	convertible := mln_style.convertible_from_t(&value)
	converted, ok := mln_style.convert_source(&convertible, &error, "source", builtins.style)
	if !ok {
		return {}, strings.clone(error.message, context.temp_allocator)
	}
	return converted, nil
}

// `converted_source`, where an error ends the test.
expect_source :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> mln_style.Source {
	source, err := converted_source(t, json_, loc)
	if !testing.expectf(t, err == nil, "a source: %v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return source
}

// The caller's to free, or to give to the proc that takes it over.
parsed :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> geojson.Geo_Json {
	geojson_, err := geojson.geo_json_from_str(json_)
	if !testing.expectf(t, err == nil, "GeoJSON: %v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return geojson_
}

// Release it with `geo_json_data_release`.
data_of :: proc(
	t: ^testing.T,
	json_: string,
	options: ^mln_style.Geo_JSON_Options,
	loc := #caller_location,
) -> ^Geo_JSON_Data {
	data, err := create_geojson_data(parsed(t, json_, loc), options)
	if !testing.expectf(t, err == nil, "data: %s", to_string(err), loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return data
}

// `data_of` with the default options.
default_data_of :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> ^Geo_JSON_Data {
	options := mln_style.geo_json_options_default_options()
	defer support.arc_release(options)
	return data_of(t, json_, options, loc)
}

// Takes ownership of `options`; release the result with `support.arc_release`.
shared_options :: proc(options: mln_style.Geo_JSON_Options) -> ^mln_style.Geo_JSON_Options {
	return support.arc_create(options, mln_style.geo_json_options_destroy)
}

expect_attribution :: proc(t: ^testing.T, source: ^mln_style.Source, expected: string, loc := #caller_location) {
	if !testing.expect(t, source != nil, "the source", loc = loc) {
		return
	}
	builtins := registry()
	defer support.arc_release(builtins)
	attribution, ok := mln_engine.registry_source_attribution(builtins, source)
	defer delete(attribution)
	testing.expect(t, ok && attribution == expected, attribution, loc = loc)
}

// `pieces` joined, in temp memory.
json_of :: proc(pieces: ..string) -> string {
	return strings.concatenate(pieces, context.temp_allocator)
}

// A vector source with a URL fetches its TileJSON, and a TileJSON that
// isn't JSON fails it with the parser's message.
@(test)
sources__tests__a_corrupt_tilejson_fails_the_vector_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := mln_style.tileset_vector_source("source", strings.clone("url"), mln_style.Partial_Tileset{})
	defer mln_style.source_destroy(&source)
	data := source_data(t, mln_style.Vector_Source_Type, &source)
	vector := &vector_source_type
	load := vector.load(data, context.allocator)
	defer mln_engine.source_loading_load_destroy(&load, mln_style.tileset_destroy)
	fetch, fetches := &load.(mln_engine.Fetch)
	if !testing.expect(t, fetches, "a TileJSON to fetch") do return
	expected := mln_engine.Fetch(mln_engine.Fetch_Source("url"))
	testing.expectf(t, mln_engine.fetch_equal(&expected, fetch), "%v != %v", expected, fetch^)
	described := describe(t, vector, &data.options, "CORRUPTED")
	if !testing.expect(t, described.err != nil, "an error") {
		if tileset, ok := &described.value.?; ok {
			mln_style.tileset_destroy(tileset)
		}
		return
	}
	testing.expect_value(t, to_string(described.err), "expected value at line 1 column 1")
}

// A vector source's TileJSON gives it its tileset, which changes its metadata.
@(test)
sources__tests__a_tilejson_describes_a_vector_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := mln_style.tileset_vector_source("source", strings.clone("url"), mln_style.Partial_Tileset{})
	defer mln_style.source_destroy(&source)
	data := source_data(t, mln_style.Vector_Source_Type, &source)
	vector := &vector_source_type
	described := describe(t, vector, &data.options, `{"tiles": ["tiles"], "attribution": "a"}`)
	if !testing.expectf(t, described.err == nil, "%s", to_string(described.err)) do return
	tileset, ok := described.value.?
	if !testing.expect(t, ok, "a tileset") do return
	testing.expect(t, slice.equal(tileset.tiles[:], []string{"tiles"}))
	testing.expect(t, vector.metadata_changed(nil, &tileset))
	clone := mln_style.tileset_clone(&tileset)
	defer mln_style.tileset_destroy(&clone)
	testing.expect(t, !vector.metadata_changed(&tileset, &clone))

	described_source := mln_style.source_with_description(
		&source,
		support.arc_erased_create(support.erased_make(tileset, mln_style.tileset_destroy)),
	)
	defer mln_style.source_destroy(&described_source)
	expect_attribution(t, &described_source, "a")
}

// An inline tileset is the source's description, known without a fetch.
@(test)
sources__tests__an_inline_tileset_is_ready :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := expect_source(t, `{"type": "vector", "tiles": ["tiles"], "sparse": true}`)
	defer mln_style.source_destroy(&source)
	data := source_data(t, mln_style.Vector_Source_Type, &source)
	vector := &vector_source_type
	load := vector.load(data, context.allocator)
	defer mln_engine.source_loading_load_destroy(&load, mln_style.tileset_destroy)
	tileset, ready := &load.(mln_style.Tileset)
	if !testing.expect(t, ready, "an inline tileset") do return
	testing.expect(t, tileset.sparse)
	testing.expect(t, slice.equal(tileset.tiles[:], []string{"tiles"}))
}

// The style's attribution stays through data the API sets and data fetched
// from a URL.
@(test)
sources__tests__a_geojson_source_keeps_the_styles_attribution :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := expect_source(
		t,
		`{"type": "geojson", "attribution": "Fixture data", "data": {"type": "FeatureCollection", "features": []}}`,
	)
	expect_attribution(t, &source, "Fixture data")

	style := style_with(t, source)
	defer mln_style.style_destroy(&style)
	data := default_data_of(t, `{"type": "Point", "coordinates": [1.1, 1.1]}`)
	apply(t, &style, set_data("source", data))
	expect_attribution(t, mln_style.style_source(&style, "source"), "Fixture data")

	apply(t, &style, mln_style.geo_json_source_type_set_url("source", "url"))
	described := described_geojson(
		t,
		mln_style.style_source(&style, "source"),
		`{"type": "Point", "coordinates": [2.2, 2.2]}`,
	)
	defer mln_style.source_destroy(&described)
	testing.expect(t, geojson_data(&described) != nil)
	expect_attribution(t, &described, "Fixture data")
}

// The style's GeoJSON is indexed as the source loads, from its options
// alone.
@(test)
sources__tests__inline_geojson_describes_its_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := expect_source(t, `{"type": "geojson", "data": {"type": "Point", "coordinates": [1, 2]}}`)
	defer mln_style.source_destroy(&source)
	data := source_data(t, mln_style.Geo_Json_Source_Type, &source)
	expect_load(t, data, mln_engine.Source_Loading_Load_Describe)
	described := described_geojson(t, &source, nil)
	defer mln_style.source_destroy(&described)
	described_data := geojson_data(&described)
	if !testing.expect(t, described_data != nil, "the GeoJSON's data") do return
	features := geo_json_data_tile(described_data, mln_style.canonical_tile_id_make(0, 0, 0))
	defer support.arc_release(features)
	testing.expect_value(t, len(features.geo_json_features), 1)
}

// Checks that loading `data` starts a load of the kind `Variant`.
expect_load :: proc(
	t: ^testing.T,
	data: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type),
	$Variant: typeid,
	loc := #caller_location,
) {
	load := geo_json_source_type.load(data, context.allocator)
	defer mln_engine.source_loading_load_destroy(
		&load,
		proc(description: ^^Geo_JSON_Data) {geo_json_data_release(description^)},
	)
	_, matches := load.(Variant)
	testing.expectf(t, matches, "%v", load, loc = loc)
}

// GeoJSON, fetched or in the style, that doesn't parse, convert or index
// fails the source, which loads empty, rather than the style.
geojson_that_does_not_parse_or_index_describes_no_data :: proc(
	t: ^testing.T,
	json_: string,
	fetched: Maybe(string),
	loc := #caller_location,
) {
	style := style_with(t, expect_source(t, json_, loc), loc)
	defer mln_style.style_destroy(&style)
	source := mln_style.style_source(&style, "source")
	described := describe(t, &geo_json_source_type, geojson_options(t, source, loc), fetched, loc)
	data, ok := described.value.?
	testing.expectf(t, described.err == nil && !ok, "%s", to_string(described.err), loc = loc)
	geo_json_data_release(data)
}

@(test)
sources__tests__geojson_that_does_not_parse_or_index_describes_no_data__case_1_fetched_data_that_is_not_json :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	geojson_that_does_not_parse_or_index_describes_no_data(t, `{"type": "geojson", "data": "url"}`, "not json")
}

@(test)
sources__tests__geojson_that_does_not_parse_or_index_describes_no_data__case_2_data_of_no_geojson_type :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	geojson_that_does_not_parse_or_index_describes_no_data(t, `{"type": "geojson", "data": {"type": "Nothing"}}`, nil)
}

@(test)
sources__tests__geojson_that_does_not_parse_or_index_describes_no_data__case_3_a_clustered_line :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	geojson_that_does_not_parse_or_index_describes_no_data(
		t,
		`{"type": "geojson", "cluster": true, "data": {"type": "FeatureCollection", "features": [{"type": "Feature", "properties": {}, "geometry": {"type": "LineString", "coordinates": [[0, 0], [1, 1]]}}]}}`,
		nil,
	)
}

// Data that the API gives replaces the style's GeoJSON, which no longer
// loads.
@(test)
sources__tests__set_data_replaces_inline_geojson :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_with(t, expect_source(t, `{"type": "geojson", "data": {"type": "Point", "coordinates": [1, 2]}}`))
	defer mln_style.style_destroy(&style)
	data := default_data_of(t, `{"type": "Point", "coordinates": [3, 4]}`)
	defer geo_json_data_release(data)
	apply(t, &style, set_data("source", geo_json_data_retain(data)))
	source := mln_style.style_source(&style, "source")
	options := geojson_options(t, source)
	testing.expect(t, options.inline == nil && options.url == nil)
	expect_load(t, source_data(t, mln_style.Geo_Json_Source_Type, source), mln_engine.Source_Loading_Load_Done)
	testing.expect(t, data == geojson_data(source))
}

// In temp memory.
identifier_debug :: proc(id: mln_style.Identifier) -> string {
	b := strings.builder_make(context.temp_allocator)
	switch v in id {
	case mln_style.Identifier_Null:
		strings.write_string(&b, "Null")
	case u64:
		strings.write_string(&b, "Uint(")
		strings.write_u64(&b, v)
		strings.write_string(&b, ")")
	case i64:
		strings.write_string(&b, "Int(")
		strings.write_i64(&b, v)
		strings.write_string(&b, ")")
	case f64:
		strings.write_string(&b, "Double(")
		support.write_rust_debug_f64(&b, v)
		strings.write_string(&b, ")")
	case string:
		strings.write_string(&b, "String(")
		support.write_rust_debug_str(&b, v)
		strings.write_string(&b, ")")
	}
	return strings.to_string(b)
}

// The ids of the features of `geojson_`'s tile 0/0/0, built with `options`, in
// temp memory. Takes ownership of `options`.
tile_ids :: proc(
	t: ^testing.T,
	geojson_: string,
	options: mln_style.Geo_JSON_Options,
	loc := #caller_location,
) -> []mln_style.Identifier {
	shared := shared_options(options)
	defer support.arc_release(shared)
	data := data_of(t, geojson_, shared, loc)
	defer geo_json_data_release(data)
	tile := geo_json_data_tile(data, mln_style.canonical_tile_id_make(0, 0, 0))
	defer support.arc_release(tile)
	ids := make([dynamic]mln_style.Identifier, 0, len(tile.geo_json_features), context.temp_allocator)
	for &feature in tile.geo_json_features {
		append(&ids, mln_style.identifier_clone(&feature.id, context.temp_allocator))
	}
	slice.sort_by(ids[:], proc(a, b: mln_style.Identifier) -> bool {
		return identifier_debug(a) < identifier_debug(b)
	})
	return ids[:]
}

expect_ids :: proc(
	t: ^testing.T,
	ids: []mln_style.Identifier,
	expected: []mln_style.Identifier,
	message := "",
	loc := #caller_location,
) {
	equal := len(ids) == len(expected)
	if equal {
		for &id, i in ids {
			equal &&= mln_style.identifier_equal(&id, &expected[i])
		}
	}
	testing.expectf(t, equal, "%s: %v != %v", message, ids, expected, loc = loc)
}

// `generateId` numbers the features in order, in place of their ids, and
// `promoteId` gives them the values of its property instead.
@(test)
sources__tests__geojson_features_take_generated_or_promoted_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	point :: proc(id, foo: string) -> string {
		return json_of(
			`{"type": "Feature", "id": `,
			id,
			`, "properties": {"foo": `,
			foo,
			`}, "geometry": {"type": "Point", "coordinates": [0, 0]}}`,
		)
	}
	features := []string{point("7", `"a"`), point(`"x"`, "true"), point("9", "1.5"), point("10", "{}")}
	geojson_ := json_of(
		`{"type": "FeatureCollection", "features": [`,
		strings.join(features, ",", context.temp_allocator),
		`]}`,
	)
	generated := mln_style.geo_json_options_default()
	generated.generate_id = true
	expect_ids(t, tile_ids(t, geojson_, generated), {u64(0), u64(1), u64(2), u64(3)})
	for generate_id in ([2]bool{false, true}) {
		options := mln_style.geo_json_options_default()
		options.generate_id = generate_id
		options.promote_id = strings.clone("foo", options.contents_allocator)
		expect_ids(
			t,
			tile_ids(t, geojson_, options),
			{f64(1.5), mln_style.Identifier_Null{}, "a", u64(1)},
			"promoteId wins over generateId: true" if generate_id else "promoteId wins over generateId: false",
		)
	}
}

// A clustered source's clusters don't take the ids that `generateId` gives
// its points: here the cluster of points 0 and 1 at zoom 1 has the
// `cluster_id` 2, the id of point 2. Points with promoted ids leave the
// clusters their own.
@(test)
sources__tests__generated_ids_leave_clusters_ids_of_their_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	point :: proc(lng: string) -> string {
		return json_of(
			`{"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [`,
			lng,
			`, 10]}}`,
		)
	}
	geojson_ := json_of(
		`{"type": "FeatureCollection", "features": [`,
		point("10"),
		`, `,
		point("10.01"),
		`, `,
		point("80"),
		`]}`,
	)
	// Release it with `support.arc_release`.
	tile :: proc(t: ^testing.T, geojson_: string, promote_id: Maybe(string)) -> ^Shared_Tile_Features {
		options := mln_style.geo_json_options_default()
		options.cluster = true
		options.cluster_max_zoom = 1
		options.generate_id = true
		if property, ok := promote_id.?; ok {
			options.promote_id = strings.clone(property, options.contents_allocator)
		}
		shared := shared_options(options)
		defer support.arc_release(shared)
		data := data_of(t, geojson_, shared)
		defer geo_json_data_release(data)
		return geo_json_data_tile(data, mln_style.canonical_tile_id_make(1, 1, 0))
	}
	expect_cluster_id :: proc(
		t: ^testing.T,
		features: ^Shared_Tile_Features,
		cluster_id: u64,
		id: u64,
		loc := #caller_location,
	) {
		for &feature in features.geo_json_features {
			properties := &feature.properties.property_map
			if !mln_style.sorted_map_contains_key(properties, "cluster") {
				continue
			}
			value, found := mln_style.sorted_map_get(properties, "cluster_id")
			expected_value, expected_id := mln_style.Feature_Value(cluster_id), mln_style.Identifier(id)
			testing.expect(t, found && mln_style.feature_value_equal(value, &expected_value), loc = loc)
			testing.expectf(
				t,
				mln_style.identifier_equal(&feature.id, &expected_id),
				"%v != %v",
				feature.id,
				expected_id,
				loc = loc,
			)
			return
		}
		testing.expect(t, false, "a cluster", loc = loc)
	}
	generated := tile(t, geojson_, nil)
	defer support.arc_release(generated)
	expect_cluster_id(t, generated, 2, 5)
	found_point := false
	for &feature in generated.geo_json_features {
		if !mln_style.sorted_map_contains_key(&feature.properties.property_map, "cluster") {
			expected := mln_style.Identifier(u64(2))
			testing.expectf(t, mln_style.identifier_equal(&feature.id, &expected), "%v != %v", feature.id, expected)
			found_point = true
			break
		}
	}
	testing.expect(t, found_point, "a point")
	promoted := tile(t, geojson_, "name")
	defer support.arc_release(promoted)
	expect_cluster_id(t, promoted, 2, 2)
}

// A source's filter drops the features that fail it, at zoom 0, before
// `generateId` numbers the rest; a lone feature, too.
@(test)
sources__tests__geojson_filter_drops_features_before_they_take_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := expect_source(
		t,
		`{"type": "geojson", "data": "url", "generateId": true, "filter": [">", ["get", "n"], ["zoom"]]}`,
	)
	defer mln_style.source_destroy(&source)
	// `tile_ids` takes it over.
	options :: proc(t: ^testing.T, source: ^mln_style.Source) -> mln_style.Geo_JSON_Options {
		return mln_style.geo_json_options_clone(geojson_options(t, source).options)
	}
	point :: proc(n: string) -> string {
		return json_of(
			`{"type": "Feature", "properties": {"n": `,
			n,
			`}, "geometry": {"type": "Point", "coordinates": [0, 0]}}`,
		)
	}
	features := []string{point("0"), point("1"), point("0"), point("2")}
	geojson_ := json_of(
		`{"type": "FeatureCollection", "features": [`,
		strings.join(features, ",", context.temp_allocator),
		`]}`,
	)
	expect_ids(t, tile_ids(t, geojson_, options(t, &source)), {u64(0), u64(1)})
	expect_ids(t, tile_ids(t, point("0"), options(t, &source)), {})
	expect_ids(t, tile_ids(t, point("1"), options(t, &source)), {u64(0)})
}

// A feature whose property `cluster_id` is `id`. Free it with
// `mln_engine.tile_feature_destroy`.
cluster_feature :: proc(id: u64) -> mln_engine.Tile_Feature {
	properties := mln_style.value_object_make(context.allocator)
	_, _ = mln_style.sorted_map_insert(&properties, strings.clone("cluster_id"), mln_style.Feature_Value(id))
	return {
		properties = properties,
		state = mln_style.value_object_make(context.allocator),
		allocator = context.allocator,
	}
}

CLUSTER_FIELDS :: [3]string{"children", "leaves", "expansion-zoom"}

@(test)
sources__tests__unclustered_geojson_answers_cluster_queries_with_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	point :: `{"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [0, 0]}}`
	feature := cluster_feature(1)
	defer mln_engine.tile_feature_destroy(&feature)
	jsons := [?]string {
		`{"type": "geojson", "data": {"type": "FeatureCollection", "features": [` + point + `]}}`,
		`{"type": "geojson", "cluster": true, "data": ` + point + `}`,
		`{"type": "geojson", "cluster": true, "data": {"type": "FeatureCollection", "features": []}}`,
	}
	for json_ in jsons {
		converted := expect_source(t, json_)
		defer mln_style.source_destroy(&converted)
		source := described_geojson(t, &converted, nil)
		defer mln_style.source_destroy(&source)
		data := geojson_data(&source)
		if !testing.expect(t, data != nil, "data") do return
		testing.expect(t, geo_json_data_clusters(data) == nil, json_)
		for field in CLUSTER_FIELDS {
			value, err := geo_json_source_type.query_feature_extension(
				&source,
				&feature,
				"supercluster",
				field,
				nil,
				context.allocator,
			)
			defer mln_engine.feature_extension_value_destroy(&value)
			null: mln_engine.Feature_Extension_Value
			testing.expectf(
				t,
				err == nil && mln_engine.feature_extension_value_equal(&null, &value),
				"%s %s",
				json_,
				field,
			)
		}
	}
}

@(test)
sources__tests__a_cluster_id_above_u32_is_an_unknown_cluster :: proc(t: ^testing.T) {
	testkit.begin(t)
	point :: `{"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [0, 0]}}`
	json_ ::
		`{"type": "geojson", "cluster": true, "data": {"type": "FeatureCollection", "features": [` +
		point +
		`, ` +
		point +
		`]}}`
	converted := expect_source(t, json_)
	defer mln_style.source_destroy(&converted)
	source := described_geojson(t, &converted, nil)
	defer mln_style.source_destroy(&source)
	data := geojson_data(&source)
	if !testing.expect(t, data != nil, "data") do return
	tile := geo_json_data_tile(data, mln_style.canonical_tile_id_make(0, 0, 0))
	defer support.arc_release(tile)
	features := tile.geo_json_features[:]
	if !testing.expectf(t, len(features) == 1, "one cluster: %v", features) do return
	cluster_id, found := mln_style.sorted_map_get(&features[0].properties.property_map, "cluster_id")
	if !testing.expect(t, found, "a cluster ID") do return
	id, is_uint := cluster_id.(u64)
	if !testing.expect(t, is_uint, "a cluster ID") do return
	// What each field of the cluster `id` answers: `kind` is the error's, or nil
	// for a value.
	expect_answers :: proc(
		t: ^testing.T,
		source: ^mln_style.Source,
		id: u64,
		kind: Maybe(mln_style.Error_Kind),
		loc := #caller_location,
	) {
		feature := cluster_feature(id)
		defer mln_engine.tile_feature_destroy(&feature)
		for field in CLUSTER_FIELDS {
			value, err := geo_json_source_type.query_feature_extension(
				source,
				&feature,
				"supercluster",
				field,
				nil,
				context.allocator,
			)
			defer mln_engine.feature_extension_value_destroy(&value)
			answered: Maybe(mln_style.Error_Kind)
			if err != nil {
				answered = err.kind
			}
			testing.expectf(t, answered == kind, "%d %s: %s", id, field, to_string(err), loc = loc)
		}
	}
	expect_answers(t, &source, id, nil)
	expect_answers(t, &source, u64(max(u32)) - 1, .Not_Found)
	expect_answers(t, &source, id + (1 << 32), .Not_Found)
}

// A source serializes as style JSON that converts back to it, with the
// defaults that its type fills in.
a_source_serializes_as_its_style_json :: proc(
	t: ^testing.T,
	json_: string,
	expected_json: string,
	loc := #caller_location,
) {
	source := expect_source(t, json_, loc)
	defer mln_style.source_destroy(&source)
	expected, err := serde_json.from_str(expected_json)
	defer serde_json.value_destroy(&expected)
	if !testing.expect(t, err == nil, "JSON", loc = loc) do return
	serialized := mln_style.source_serialize(&source)
	defer serde_json.value_destroy(&serialized)
	expect_json(t, serialized, expected, loc)
	read_back := expect_source(t, serde_json.to_string(expected, context.temp_allocator), loc)
	defer mln_style.source_destroy(&read_back)
	again := mln_style.source_serialize(&read_back)
	defer serde_json.value_destroy(&again)
	expect_json(t, again, expected, loc)
}

expect_json :: proc(t: ^testing.T, value, expected: serde_json.Value, loc := #caller_location) {
	testing.expectf(
		t,
		serde_json.value_equal(value, expected),
		"%s != %s",
		serde_json.to_string(value, context.temp_allocator),
		serde_json.to_string(expected, context.temp_allocator),
		loc = loc,
	)
}

@(test)
sources__tests__a_source_serializes_as_its_style_json__case_1_a_raster_source_with_a_url :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_source_serializes_as_its_style_json(
		t,
		`{"type": "raster", "url": "fixture://tiles.json", "volatile": true}`,
		`{"type": "raster", "url": "fixture://tiles.json", "tileSize": 512, "volatile": true}`,
	)
}

@(test)
sources__tests__a_source_serializes_as_its_style_json__case_2_an_inline_raster_dem_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_source_serializes_as_its_style_json(
		t,
		`{"type": "raster-dem", "attribution": "Fixture tiles", "tiles": ["fixture://a/{z}/{x}/{y}.png"], "encoding": "custom", "redFactor": 2, "greenFactor": 3, "blueFactor": 4, "baseShift": 5}`,
		`{"type": "raster-dem", "tiles": ["fixture://a/{z}/{x}/{y}.png"], "attribution": "Fixture tiles", "encoding": "custom", "redFactor": 2.0, "greenFactor": 3.0, "blueFactor": 4.0, "baseShift": 5.0, "tileSize": 512}`,
	)
}

// A GeoJSON source serializes its options as JSON that adds a source of the
// same options, and its data only when it loads it from a URL, so that
// reading a source never copies its GeoJSON.
@(test)
sources__tests__a_geojson_source_serializes_its_options_and_only_a_url_for_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	clustered := expect_source(
		t,
		`{"type": "geojson", "data": {"type": "FeatureCollection", "features": []}, "minzoom": 3, "maxzoom": 12, "buffer": 64, "tolerance": 0.5, "cluster": true, "clusterRadius": 40, "clusterMaxZoom": 10, "clusterMinPoints": 3, "clusterProperties": {"total": ["+", ["get", "weight"]]}, "attribution": "Fixture data"}`,
	)
	defer mln_style.source_destroy(&clustered)
	json_ := mln_style.source_serialize(&clustered)
	defer serde_json.value_destroy(&json_)
	// Null for a member it lacks.
	member :: proc(value: serde_json.Value, name: string) -> serde_json.Value {
		found, _ := serde_json.value_get(value, name)
		return found
	}
	expect_json(t, member(json_, "minzoom"), u64(3))
	expect_json(t, member(json_, "maxzoom"), u64(12))
	expect_json(t, member(json_, "clusterMinPoints"), u64(3))
	text := serde_json.to_string(json_, context.temp_allocator)
	_, is_array := member(member(json_, "clusterProperties"), "total").(serde_json.Array)
	testing.expect(t, is_array, text)
	_, has_data := serde_json.value_get(json_, "data")
	testing.expect(t, !has_data)

	expect_serialized :: proc(
		t: ^testing.T,
		style: ^mln_style.Style,
		expected: serde_json.Value,
		loc := #caller_location,
	) {
		source := mln_style.style_source(style, "source")
		if !testing.expect(t, source != nil, "the source", loc = loc) {
			return
		}
		serialized := mln_style.source_serialize(source)
		defer serde_json.value_destroy(&serialized)
		expect_json(t, serialized, expected, loc)
	}
	style := style_with(t, expect_source(t, text))
	defer mln_style.style_destroy(&style)
	expect_serialized(t, &style, json_)
	data := default_data_of(t, `{"type": "FeatureCollection", "features": []}`)
	apply(t, &style, set_data("source", data))
	expect_serialized(t, &style, json_)
	apply(t, &style, mln_style.geo_json_source_type_set_url("source", "fixture://points.geojson"))
	source := mln_style.style_source(&style, "source")
	if !testing.expect(t, source != nil, "the source") do return
	serialized := mln_style.source_serialize(source)
	defer serde_json.value_destroy(&serialized)
	expect_json(t, member(serialized, "data"), "fixture://points.geojson")
}
