#+test
package mln_engine

// The tests' engine half of the GeoJSON source type: features from the style's
// GeoJSON, the GeoJSON at the source's URL or the test's own, described in the
// background and cut into tiles as the tiles start, off the tiles' thread
// unless the source updates synchronously or the test gives them. Unlike the
// built-in type's, it doesn't cluster, clip or simplify: a tile takes whole
// each feature whose bounds meet the tile and its buffer.

import "base:runtime"
import "core:math"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"

// The features of a tile: a new strong reference. Crosses threads.
@(private = "file")
Tile_Features :: support.Closure(proc(env: rawptr, id: mln_style.Canonical_Tile_ID) -> ^Shared_Geo_Json_Features)

// A test GeoJSON source's description: the features of each tile, and
// whether it cuts them as they are asked for, work worth taking off the
// tiles' thread.
//
// Always behind an Arc. Crosses threads.
@(private)
Test_Geo_Json :: struct {
	using arc: support.Arc,
	tiles:     Tile_Features, // Owned.
	cuts:      bool,
}

// The features of `geojson_`, cut into tiles with the buffer of
// `options`. Takes ownership of `geojson_` on every path. Returns memory from
// `allocator` with one strong reference; release it with
// `support.arc_release`. The error lives in temp memory.
@(private, require_results)
test_geo_json_create :: proc(
	geojson_: geojson.Geo_Json,
	options: ^mln_style.Geo_JSON_Options,
	allocator := context.allocator,
) -> (
	data: ^Test_Geo_Json,
	err: mln_style.Error,
) {
	Captures :: struct {
		features:  [dynamic]mln_style.Feature(f64, mln_style.Property_Map), // Owned.
		buffer:    f64,
		allocator: runtime.Allocator,
	}
	features, features_err := mln_style.features(geojson_, allocator)
	if features_err != nil {
		text := strings.builder_make(context.temp_allocator)
		geojson.error_format(&text, features_err)
		return nil, mln_style.error_invalid_argument(strings.to_string(text))
	}
	buffer := f64(mln_style.EXTENT) / mln_style.TILE_SIZE_D * f64(options.buffer)
	tiles := support.closure_create(
		Captures{features, buffer, allocator},
		proc(env: rawptr, id: mln_style.Canonical_Tile_ID) -> ^Shared_Geo_Json_Features {
			c := (^Captures)(env)
			return shared_geo_json_features_create(cut(c.features[:], id, c.buffer, c.allocator), c.allocator)
		},
		proc(env: ^Captures) {
			for &feature in env.features {
				mln_style.feature_destroy(&feature, env.allocator)
			}
			delete(env.features)
		},
		allocator,
	)
	return support.arc_create(Test_Geo_Json{tiles = tiles, cuts = true}, test_geo_json_destroy, allocator), nil
}

// `features` in every tile. Takes ownership of `features`. Returns memory from
// `allocator` with one strong reference; release it with
// `support.arc_release`.
@(private, require_results)
test_geo_json_every_tile :: proc(
	features: [dynamic]Geo_Json_Feature,
	allocator := context.allocator,
) -> ^Test_Geo_Json {
	tiles := support.closure_create(
		shared_geo_json_features_create(features, allocator),
		proc(env: rawptr, id: mln_style.Canonical_Tile_ID) -> ^Shared_Geo_Json_Features {
			return support.arc_clone((^^Shared_Geo_Json_Features)(env)^)
		},
		proc(env: ^^Shared_Geo_Json_Features) {support.arc_release(env^)},
		allocator,
	)
	return support.arc_create(Test_Geo_Json{tiles = tiles, cuts = false}, test_geo_json_destroy, allocator)
}

// The features of tile `id`: a new strong reference.
@(private, require_results)
test_geo_json_tile :: proc(self: ^Test_Geo_Json, id: mln_style.Canonical_Tile_ID) -> ^Shared_Geo_Json_Features {
	return self.tiles.call(self.tiles.env, id)
}

// The data of `text`, or nil for text that isn't GeoJSON this cuts. Returns
// memory from `allocator` with one strong reference.
@(private = "file", require_results)
test_geo_json_of_text :: proc(
	text: []u8,
	options: ^mln_style.Geo_JSON_Options,
	allocator := context.allocator,
) -> ^Test_Geo_Json {
	geojson_, json_err := geojson.geo_json_from_json_str(string(text), allocator)
	if json_err != nil {
		return nil
	}
	data, err := test_geo_json_create(geojson_, options, allocator)
	return data if err == nil else nil
}

// For the last `support.arc_release`.
@(private = "file")
test_geo_json_destroy :: proc(self: ^Test_Geo_Json) {
	support.closure_destroy(&self.tiles)
}

// The features of `features` whose bounds meet tile `id` and `buffer`
// (in tile units) around it, whole, in the tile's coordinates. Returns memory
// from `allocator`.
@(private = "file")
cut :: proc(
	features: []mln_style.Feature(f64, mln_style.Property_Map),
	id: mln_style.Canonical_Tile_ID,
	buffer: f64,
	allocator := context.allocator,
) -> [dynamic]Geo_Json_Feature {
	extent := f64(mln_style.EXTENT)
	min_, max_ := -buffer, extent + buffer
	result := make([dynamic]Geo_Json_Feature, allocator)
	for &feature in features {
		source := (&feature.geometry.?) or_continue
		into := Cut_Tile {
			id   = id,
			low  = {math.INF_F64, math.INF_F64},
			high = {-math.INF_F64, -math.INF_F64},
		}
		geometry := cut_geometry(source, &into, allocator)
		low, high := into.low, into.high
		if !(high.x >= min_ && low.x <= max_ && high.y >= min_ && low.y <= max_) {
			geo_types.geometry_destroy(&geometry)
			continue
		}
		properties := mln_style.value_object_clone(&feature.properties, allocator)
		append(
			&result,
			Geo_Json_Feature {
				geometry = geometry,
				properties = mln_style.shared_property_map_create(properties, allocator),
				id = mln_style.identifier_clone(&feature.id, allocator),
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return result
}

// The tile that a geometry is cut into, and the bounds of the coordinates cut
// so far, in the tile's coordinates.
@(private = "file")
Cut_Tile :: struct {
	id:        mln_style.Canonical_Tile_ID,
	low, high: [2]f64,
}

// `location` in the tile's coordinates.
@(private = "file")
cut_coord :: proc(location: [2]f64, into: ^Cut_Tile) -> [2]i16 {
	lat_lng := mln_style.lat_lng_saturating(location.y, location.x, .Unwrapped)
	world := tile_coordinate_from_lat_lng(f64(into.id.z), &lat_lng, &mln_style.mercator).p
	p := [2]f64{(world.x - f64(into.id.x)) * f64(mln_style.EXTENT), (world.y - f64(into.id.y)) * f64(mln_style.EXTENT)}
	low, high := &into.low, &into.high
	low.x, low.y = support.min_num(low.x, p.x), support.min_num(low.y, p.y)
	high.x, high.y = support.max_num(high.x, p.x), support.max_num(high.y, p.y)
	return {support.saturating_cast(i16, support.round(p.x)), support.saturating_cast(i16, support.round(p.y))}
}

@(private = "file")
cut_line :: proc(
	line: ^geo_types.Line_String(f64),
	into: ^Cut_Tile,
	allocator: runtime.Allocator,
) -> geo_types.Line_String(i16) {
	coords := make([dynamic][2]i16, 0, len(line.coords), allocator)
	for c in line.coords {
		append(&coords, cut_coord(c, into))
	}
	return {coords}
}

// `geometry` with each of its coordinates in the tile's (`cut_coord`). Returns
// memory from `allocator`; free it with `geo_types.geometry_destroy`.
@(private = "file")
cut_geometry :: proc(
	geometry: ^geo_types.Geometry(f64),
	into: ^Cut_Tile,
	allocator := context.allocator,
) -> geo_types.Geometry(i16) {
	switch &g in geometry {
	case geo_types.Point(f64):
		return geo_types.Point(i16){cut_coord(g.coord, into)}
	case geo_types.Multi_Point(f64):
		points := make([dynamic]geo_types.Point(i16), 0, len(g.points), allocator)
		for p in g.points {
			append(&points, geo_types.Point(i16){cut_coord(p.coord, into)})
		}
		return geo_types.Multi_Point(i16){points}
	case geo_types.Line(f64):
		both := geo_types.line_string_from_iter([][2]f64{g.start, g.end}, context.temp_allocator)
		return cut_line(&both, into, allocator)
	case geo_types.Line_String(f64):
		return cut_line(&g, into, allocator)
	case geo_types.Multi_Line_String(f64):
		lines := make([dynamic]geo_types.Line_String(i16), 0, len(g.lines), allocator)
		for &one in g.lines {
			append(&lines, cut_line(&one, into, allocator))
		}
		return geo_types.Multi_Line_String(i16){lines}
	case geo_types.Polygon(f64):
		return cut_polygon(&g, into, allocator)
	case geo_types.Multi_Polygon(f64):
		polygons := make([dynamic]geo_types.Polygon(i16), 0, len(g.polygons), allocator)
		for &polygon in g.polygons {
			append(&polygons, cut_polygon(&polygon, into, allocator))
		}
		return geo_types.Multi_Polygon(i16){polygons}
	case geo_types.Rect(f64):
		polygon := geo_types.rect_to_polygon(g, context.temp_allocator)
		return cut_polygon(&polygon, into, allocator)
	case geo_types.Triangle(f64):
		polygon := geo_types.triangle_to_polygon(g, context.temp_allocator)
		return cut_polygon(&polygon, into, allocator)
	case geo_types.Geometry_Collection(f64):
		geometries := make([dynamic]geo_types.Geometry(i16), 0, len(g.geometries), allocator)
		for &one in g.geometries {
			append(&geometries, cut_geometry(&one, into, allocator))
		}
		return geo_types.Geometry_Collection(i16){geometries}
	}
	return {}
}

@(private = "file")
cut_polygon :: proc(
	polygon: ^geo_types.Polygon(f64),
	into: ^Cut_Tile,
	allocator: runtime.Allocator,
) -> geo_types.Polygon(i16) {
	exterior := cut_line(&polygon.exterior, into, allocator)
	rings := polygon.interiors[:]
	interiors := make([dynamic]geo_types.Line_String(i16), 0, len(rings), allocator)
	for &ring in rings {
		append(&interiors, cut_line(&ring, into, allocator))
	}
	return geo_types.polygon_make(exterior, interiors)
}

@(private = "file")
TEST_GEO_JSON_SOURCE_DESCRIBES_IN_BACKGROUND :: true

@(private, rodata)
test_geo_json_source_type := Source_Type_Type(mln_style.Geo_Json_Source_Type, ^Test_Geo_Json) {
	DESCRIBES_IN_BACKGROUND = TEST_GEO_JSON_SOURCE_DESCRIBES_IN_BACKGROUND,
	load                    = test_geo_json_source_load,
	describe                = test_geo_json_source_describe,
	attribution             = test_geo_json_source_attribution,
	offline                 = test_geo_json_source_offline,
	supply                  = test_geo_json_source_supply,
	destroy_description     = test_geo_json_source_destroy_description,
}

@(private = "file")
test_geo_json_source_load :: proc(
	source: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type),
	allocator: runtime.Allocator,
) -> Source_Loading_Load(^Test_Geo_Json) {
	if url, ok := source.options.url.?; ok {
		return Fetch(Fetch_Source(strings.clone(url, allocator)))
	}
	if source.options.inline != nil {
		return Source_Loading_Load_Describe{}
	}
	return Source_Loading_Load_Done{}
}

// GeoJSON that doesn't parse describes an empty source. Takes ownership of
// `data`, which may be nil, and of `respond`.
@(private = "file")
test_geo_json_source_describe :: proc(
	options: ^mln_style.Geo_Json_Source_Options,
	world: ^mln_style.World_Mapping,
	data: Data,
	respond: support.Task(Described(^Test_Geo_Json)),
) {
	defer support.arc_release(data)
	respond := respond
	described: Described(^Test_Geo_Json)
	if data != nil {
		if parsed := test_geo_json_of_text(data.bytes[:], options.options); parsed != nil {
			described.value = parsed
		}
	} else if inline := options.inline; inline != nil {
		if inline.err == nil {
			parsed, err := test_geo_json_create(geojson.geo_json_clone(&inline.value), options.options)
			if err == nil {
				described.value = parsed
			}
		}
	} else {
		described.err = mln_style.error_failed("unexpectedly empty GeoJSON")
	}
	support.task_run(&respond, described)
}

@(private = "file")
test_geo_json_source_attribution :: proc(
	source: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type),
	allocator: runtime.Allocator,
) -> (
	text: string,
	ok: bool,
) {
	if attribution, has_attribution := source.options.options.attribution.?; has_attribution {
		return strings.clone(attribution, allocator), true
	}
	return
}

@(private = "file")
test_geo_json_source_offline :: proc(
	source: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type),
	allocator: runtime.Allocator,
) -> Offline_Resources {
	if url, ok := source.options.url.?; ok {
		return Offline_Resources_Source{strings.clone(url, allocator)}
	}
	return Offline_Resources_None{}
}

@(private = "file")
test_geo_json_source_supply :: proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> Supply {
	return supply_tiles(Test_Geo_Json_Origin{}, &test_geo_json_origin_type, allocator)
}

@(private = "file")
test_geo_json_source_destroy_description :: proc(description: ^^Test_Geo_Json) {
	support.arc_release(description^)
	description^ = nil
}

// The data of `source`, if it's a GeoJSON source with data, else nil. Borrowed:
// valid while the source's data lives; a keeper retains it.
@(private, require_results)
geojson_data :: proc(source: ^mln_style.Source) -> ^Test_Geo_Json {
	source_data := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
	if source_data == nil {
		return nil
	}
	data := mln_style.source_data_description(source_data, ^Test_Geo_Json)
	return data^ if data != nil else nil
}

// The edit that replaces the data of the GeoJSON source `id`, which no longer
// loads it from a URL or the style. Copies `id`; takes ownership of a strong
// reference to `data`, which may be nil. Returns memory from `allocator`; free
// it with `mln_style.edit_destroy`.
@(private, require_results)
set_data :: proc(id: string, data: ^Test_Geo_Json, allocator := context.allocator) -> mln_style.Edit {
	return mln_style.edit_update_source(
		mln_style.Geo_Json_Source_Type,
		id,
		"a GeoJSON source",
		data,
		proc(data: ^^Test_Geo_Json, source: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type)) -> bool {
			options := &source.options
			if replaced, ok := options.url.?; ok {
				delete(replaced, options.allocator)
			}
			options.url = nil
			support.arc_release(options.inline)
			options.inline = nil
			description: mln_style.Erased_Description
			if data^ != nil {
				description = support.arc_erased_create(
					support.erased_make(data^, test_geo_json_source_destroy_description, options.allocator),
					options.allocator,
				)
				data^ = nil
			}
			support.arc_release(source.description)
			source.description = description
			source.load += 1
			return true
		},
		test_geo_json_source_destroy_description,
		allocator,
	)
}

// A test GeoJSON source's tiles: the data they were made from, and whether
// they were made with synchronous updates.
@(private = "file")
Test_Geo_Json_Origin :: struct {
	data:        ^Test_Geo_Json, // Strong; nil for none.
	// Counts the changes of `data`.
	version:     u64,
	// Where tiles are cut.
	cuts:        Maybe(Task_Group), // Owned.
	synchronous: bool,
}

@(private = "file")
test_geo_json_origin_destroy :: proc(self: ^Test_Geo_Json_Origin) {
	support.arc_release(self.data)
	if cuts, ok := &self.cuts.?; ok {
		task_group_destroy(cuts)
	}
	self^ = {}
}

// The version of the data a tile's latest load is of, and whether its cut is
// still to answer.
@(private = "file")
Tile_Load :: struct {
	version: u64,
	cutting: bool,
}

// Delivers the tile's features, after dropping its data and style for
// a `relayout`.
@(private = "file")
test_geo_json_origin_load :: proc(self: ^Test_Geo_Json_Origin, tile: ^Tile_Load, cx: ^Load_Context, relayout: bool) {
	Captures :: struct {
		replier: Replier, // Owned.
		data:    ^Test_Geo_Json, // Strong.
		id:      mln_style.Canonical_Tile_ID,
	}
	data := self.data
	if data == nil {
		return
	}
	if relayout {
		load_context_reset(cx)
	}
	replier := load_context_begin_load(cx)
	defer replier_destroy(&replier)
	tile.version = self.version
	id := load_context_id(cx).canonical
	cuts, ok := &self.cuts.?
	if ok && !self.synchronous && data.cuts {
		tile.cutting = true
		captures := Captures{replier, support.arc_clone(data), id}
		replier = {}
		task_group_spawn(cuts, support.job_make(captures, proc(c_: ^Captures) {
				replier_send(
					&c_.replier,
					Tile_Tile_Data(test_geo_json_tile(c_.data, c_.id)),
					test_geo_json_origin_type.destroy_reply,
				)
			}, proc(c_: ^Captures) {
				replier_destroy(&c_.replier)
				support.arc_release(c_.data)
			}))
	} else {
		tile.cutting = false
		load_context_deliver(cx, Tile_Payload(Tile_Payload_Geometry{Tile_Tile_Data(test_geo_json_tile(data, id))}))
	}
}

// Loads the tile again if its load is of older data, once it has cut
// and laid out what it was given; at once if it updates synchronously.
@(private = "file")
test_geo_json_origin_refresh_tile :: proc(
	self: ^Test_Geo_Json_Origin,
	tile: ^Tile_Load,
	cx: ^Load_Context,
	relayout: bool,
) -> bool {
	if tile.version == self.version {
		return true
	}
	if !self.synchronous && (tile.cutting || load_context_is_pipeline_active(cx)) {
		return false
	}
	if self.data == nil {
		tile.version = self.version
		return true
	}
	test_geo_json_origin_load(self, tile, cx, relayout)
	return true
}

@(private = "file", rodata)
test_geo_json_origin_type := Tile_Origin_Type(Test_Geo_Json_Origin, Tile_Load, Tile_Tile_Data) {
	kind = test_geo_json_origin_kind,
	source_version = test_geo_json_origin_source_version,
	update = test_geo_json_origin_update,
	start = test_geo_json_origin_start,
	receive = test_geo_json_origin_receive,
	refresh = test_geo_json_origin_refresh,
	destroy = test_geo_json_origin_destroy,
	destroy_reply = proc(reply: ^Tile_Tile_Data) {tile_tile_data_destroy(reply)},
}

@(private = "file")
test_geo_json_origin_kind :: proc(self: ^Test_Geo_Json_Origin) -> Tile_Kind {
	return .Geometry
}

@(private = "file")
test_geo_json_origin_source_version :: proc(self: ^Test_Geo_Json_Origin) -> u64 {
	return self.version
}

// New data loads the tiles again: on a continuous map in place, keeping
// what they show until it lays out, once each has finished what it was
// given, and otherwise as new tiles. A change of the synchronous updates
// makes the tiles anew.
@(private = "file")
test_geo_json_origin_update :: proc(self: ^Test_Geo_Json_Origin, update: ^Origin_Update) -> Maybe(Cover) {
	Captures :: struct {
		self:     ^Test_Geo_Json_Origin, // Borrowed: valid for the call.
		max_z:    u8,
		relayout: bool,
	}
	source := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, origin_update_source(update))
	if source == nil {
		return nil
	}
	synchronous := source.options.synchronous_update
	if synchronous != self.synchronous {
		self.synchronous = synchronous
		origin_update_clear_tiles(update)
	}
	description := mln_style.source_data_description(source, ^Test_Geo_Json)
	data := description^ if description != nil else nil
	if self.data != data {
		old := self.data
		self.data = support.arc_clone(data)
		support.arc_release(old)
		self.version += 1
		if data != nil && self.cuts == nil {
			self.cuts = task_group_make(origin_update_pool(update))
		}
		if origin_update_map(update).mode != .Continuous {
			origin_update_clear_tiles(update)
		} else if data != nil {
			origin_update_clear_cache(update)
			captures := Captures {
				self     = self,
				max_z    = mln_style.geo_json_source_options_zoom_range(&source.options).max,
				relayout = origin_update_needs_relayout(update),
			}
			origin_update_update_tiles(
				update,
				proc(id: Data_Tile_ID, env: ^Captures) -> bool {return id.canonical.z <= env.max_z},
				proc(tile: ^Tile_Load, cx: ^Load_Context, env: ^Captures) {
					test_geo_json_origin_refresh_tile(env.self, tile, cx, env.relayout)
				},
				&captures,
			)
		}
	}
	if data == nil {
		return nil
	}
	return Cover {
		tile_size = mln_style.TILE_SIZE_I,
		zoom_range = mln_style.geo_json_source_options_zoom_range(&source.options),
		bounds = nil,
		round_zoom = false,
		overscale = true,
		prefetch = false,
		synchronous = synchronous,
	}
}

@(private = "file")
test_geo_json_origin_start :: proc(self: ^Test_Geo_Json_Origin, cx: ^Load_Context) -> Tile_Load {
	tile: Tile_Load
	test_geo_json_origin_load(self, &tile, cx, false)
	return tile
}

// Takes ownership of `features`.
@(private = "file")
test_geo_json_origin_receive :: proc(
	self: ^Test_Geo_Json_Origin,
	tile: ^Tile_Load,
	features: Tile_Tile_Data,
	cx: ^Load_Context,
) {
	tile.cutting = false
	load_context_deliver(cx, Tile_Payload(Tile_Payload_Geometry{features}))
}

@(private = "file")
test_geo_json_origin_refresh :: proc(self: ^Test_Geo_Json_Origin, tile: ^Tile_Load, cx: ^Load_Context) -> bool {
	return test_geo_json_origin_refresh_tile(self, tile, cx, false)
}
