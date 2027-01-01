package mln_builtins

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Style options and tile formats for application-provided sources.

// Defaults for a registered source type, overridden by each style source.
//
// Start from `CUSTOM_OPTIONS_DEFAULT`, not from the zero value. The options
// hold no allocator, as `mln_engine.Tile_Source_Options` doesn't:
// `custom_options_clone` and `custom_options_destroy` take that of the grid's
// attribution.
Custom_Options :: struct {
	grid:     mln_engine.Tile_Source_Options, // Owned.
	geometry: Geometry_Options,
}

// Returns memory from `allocator`; free it with `custom_options_destroy`.
@(require_results)
custom_options_clone :: proc(self: ^Custom_Options, allocator := context.allocator) -> Custom_Options {
	return {grid = mln_engine.tile_source_options_clone(&self.grid, allocator), geometry = self.geometry}
}

// `allocator` is the one that made the grid's attribution.
custom_options_destroy :: proc(self: ^Custom_Options, allocator := context.allocator) {
	mln_engine.tile_source_options_destroy(&self.grid, allocator)
	self^ = {}
}

CUSTOM_OPTIONS_DEFAULT :: Custom_Options {
	grid     = mln_engine.TILE_SOURCE_OPTIONS_DEFAULT,
	geometry = GEOMETRY_OPTIONS_DEFAULT,
}

// How to cut geographic features into a geometry tile.
//
// The defaults are `GEOMETRY_OPTIONS_DEFAULT`.
Geometry_Options :: struct {
	tolerance: f64,
	buffer:    u32,
	// Whether a tile's features are cut at its buffer. Without it, a tile
	// also keeps what lies past its buffer, up to about two tiles before
	// its edges and one after them, which is also as far as a buffer
	// reaches.
	clip:      bool,
	wrap:      bool,
}

GEOMETRY_OPTIONS_DEFAULT :: Geometry_Options {
	tolerance = 0.375,
	buffer    = 128,
	clip      = false,
	wrap      = false,
}

// The member `name` of `value` as `read` gives it; `ok` is false, without an
// error, for an object without it. The error, for a member that `read` refuses,
// lives in temp memory.
@(private = "file")
optional_member :: proc(
	value: ^mln_style.Convertible,
	name: string,
	read: proc(member: ^mln_style.Convertible) -> ($T, bool),
) -> (
	member: T,
	ok: bool,
	err: Maybe(string),
) {
	view, found := mln_style.convertible_object_member(value, name)
	if !found {
		return {}, false, nil
	}
	valid: bool
	if member, valid = read(&view); !valid {
		return {}, false, fmt.tprintf("invalid %s", name)
	}
	return member, true, nil
}

@(private = "file")
non_negative_u32 :: proc(value: ^mln_style.Convertible) -> (n: u32, ok: bool) {
	number := mln_style.convertible_to_double(value) or_return
	if !(number >= 0.0 && number <= f64(max(u32))) || number - support.trunc(number) != 0.0 {
		return 0, false
	}
	return support.saturating_cast(u32, number), true
}

// The error lives in temp memory.
@(private = "file")
parse_bounds :: proc(value: ^mln_style.Convertible) -> (bounds: mln_style.Lat_Lng_Bounds, err: Maybe(string)) {
	NOT_FOUR_NUMBERS :: "bounds must be an array of 4 numbers"
	if !mln_style.convertible_is_array(value) || mln_style.convertible_array_length(value) != 4 {
		return {}, NOT_FOUR_NUMBERS
	}
	numbers: [4]f64
	for &number, i in numbers {
		member := mln_style.convertible_array_member(value, i)
		ok: bool
		if number, ok = mln_style.convertible_to_double(&member); !ok {
			return {}, NOT_FOUR_NUMBERS
		}
	}
	west, south, east, north := numbers[0], numbers[1], numbers[2], numbers[3]
	sw, sw_err := mln_style.lat_lng_make(south, west)
	if sw_err != nil {
		return {}, sw_err.message
	}
	ne, ne_err := mln_style.lat_lng_make(north, east)
	if ne_err != nil {
		return {}, ne_err.message
	}
	if south > north || west > east {
		return {}, "bounds southwest must be less than or equal to northeast"
	}
	return mln_style.lat_lng_bounds_hull(sw, ne), nil
}

// Applies a source's standard style members, leaving custom members to the
// provider.
//
// Borrows `self`: the result is a copy of it with the members of
// `options_json` in place of its own. Returns memory from `allocator`; free it
// with `custom_options_destroy`. The error lives in temp memory.
custom_options_resolve :: proc(
	self: ^Custom_Options,
	kind: mln_style.Source_Kind,
	options_json: string,
	allocator := context.allocator,
) -> (
	options: Custom_Options,
	err: Maybe(string),
) {
	value, json_err := serde_json.from_str(options_json, context.temp_allocator)
	if json_err != nil {
		return {}, serde_json.error_text(json_err)
	}
	conv := mln_style.convertible_from_t(&value)
	if !mln_style.convertible_is_object(&conv) {
		return {}, "source options must be a JSON object"
	}
	options = custom_options_clone(self, allocator)
	if err = custom_options_apply(&options, kind, &conv, allocator); err != nil {
		custom_options_destroy(&options, allocator)
		return {}, err
	}
	return options, nil
}

// The part of `custom_options_resolve` that can fail once it has its copy of the
// options: puts the members of `conv` in place of `options`' own, whose
// attribution comes from `allocator`. The caller destroys `options` on error,
// which lives in temp memory.
@(private = "file")
custom_options_apply :: proc(
	options: ^Custom_Options,
	kind: mln_style.Source_Kind,
	conv: ^mln_style.Convertible,
	allocator: runtime.Allocator,
) -> (
	err: Maybe(string),
) {
	// The string is in temp memory.
	to_string :: proc(member: ^mln_style.Convertible) -> (string, bool) {
		return mln_style.convertible_to_string(member, context.temp_allocator)
	}
	grid := &options.grid
	if n, ok := optional_member(conv, "minzoom", mln_style.convertible_to_double) or_return; ok {
		level, zoom_err := zoom(n, "min_zoom")
		if zoom_err != nil {
			return zoom_err.message
		}
		grid.zoom_range.min = level
	}
	if n, ok := optional_member(conv, "maxzoom", mln_style.convertible_to_double) or_return; ok {
		level, zoom_err := zoom(n, "max_zoom")
		if zoom_err != nil {
			return zoom_err.message
		}
		grid.zoom_range.max = level
	}
	if n, ok := optional_member(conv, "tileSize", non_negative_u32) or_return; ok {
		tile_size, size_err := mln_engine.tile_source_options_tile_size(n)
		if size_err != nil {
			return size_err.message
		}
		grid.tile_size = tile_size
	}
	if scheme, ok := optional_member(conv, "scheme", to_string) or_return; ok {
		switch scheme {
		case "xyz":
			grid.scheme = .Xyz
		case "tms":
			grid.scheme = .Tms
		case:
			return "expected xyz or tms tile scheme"
		}
	}
	if bounds, ok := mln_style.convertible_object_member(conv, "bounds"); ok {
		grid.bounds = parse_bounds(&bounds) or_return
	}
	if attribution, ok := optional_member(conv, "attribution", to_string) or_return; ok {
		if strings.contains(attribution, "\x00") {
			return "attribution must not contain NUL bytes"
		}
		if replaced, had := grid.attribution.?; had {
			delete(replaced, allocator)
		}
		grid.attribution = nil
		if attribution != "" {
			grid.attribution = strings.clone(attribution, allocator)
		}
	}
	if encoding, ok := optional_member(conv, "encoding", to_string) or_return; ok {
		factor :: proc(conv: ^mln_style.Convertible, name: string, default_: f32) -> (value: f32, err: Maybe(string)) {
			member, ok := optional_member(conv, name, mln_style.convertible_to_number) or_return
			return member if ok else default_, nil
		}
		switch encoding {
		case "mapbox":
			grid.dem_encoding = mln_style.Raster_Encoding_Mapbox{}
		case "terrarium":
			grid.dem_encoding = mln_style.Raster_Encoding_Terrarium{}
		case "custom":
			custom: mln_style.Raster_Encoding_Custom
			custom.red_factor = factor(conv, "redFactor", 1.0) or_return
			custom.green_factor = factor(conv, "greenFactor", 1.0) or_return
			custom.blue_factor = factor(conv, "blueFactor", 1.0) or_return
			custom.base_shift = factor(conv, "baseShift", 0.0) or_return
			grid.dem_encoding = custom
		case:
			return "expected mapbox, terrarium, or custom encoding"
		}
	}
	if n, ok := optional_member(conv, "buffer", non_negative_u32) or_return; ok {
		options.geometry.buffer = n
	}
	if n, ok := optional_member(conv, "tolerance", mln_style.convertible_to_double) or_return; ok {
		options.geometry.tolerance = n
	}
	if clip, ok := optional_member(conv, "clip", mln_style.convertible_to_bool) or_return; ok {
		options.geometry.clip = clip
	}
	if wrap, ok := optional_member(conv, "wrap", mln_style.convertible_to_bool) or_return; ok {
		options.geometry.wrap = wrap
	}
	_, has_buffer := mln_style.convertible_object_member(conv, "buffer")
	if check_err := custom_options_check(options, kind == .Geometry || has_buffer); check_err != nil {
		return check_err.message
	}
	return nil
}

// Checks the grid and the scaled GeoJSON buffer before registration. nil is
// success; the error lives in temp memory.
custom_options_validate :: proc(self: ^Custom_Options, kind: mln_style.Source_Kind) -> (err: mln_style.Error) {
	return custom_options_check(self, kind == .Geometry)
}

// The error lives in temp memory.
@(private = "file")
custom_options_check :: proc(self: ^Custom_Options, check_buffer: bool) -> (err: mln_style.Error) {
	mln_engine.tile_source_options_validate(&self.grid) or_return
	if check_buffer {
		max_ := u32(max(u16)) / (u32(mln_style.EXTENT) / u32(self.grid.tile_size))
		if self.geometry.buffer > max_ {
			return mln_style.error_invalid_argumentf(
				"buffer must be at most %d for a tile_size of %d",
				max_,
				self.grid.tile_size,
			)
		}
	}
	tolerance := self.geometry.tolerance
	if !support.is_finite(tolerance) || tolerance < 0.0 {
		return mln_style.error_invalid_argument("tolerance must be finite and non-negative")
	}
	return nil
}

// `value` as a zoom level, an integer within 0 through 32. The error, which
// calls it `name`, lives in temp memory.
zoom :: proc(value: f64, name: string) -> (level: u8, err: mln_style.Error) {
	if value >= 0.0 && value <= 32.0 && value - support.trunc(value) == 0.0 {
		return support.saturating_cast(u8, value), nil
	}
	return 0, mln_style.error_invalid_argumentf("%s must be an integer within [0, 32]", name)
}

// A tile as supplied by its provider.
//
// Every variant borrows the provider's memory, valid for the call that takes
// the response.
Response :: union #no_nil {
	// UTF-8 GeoJSON text.
	string,
	Response_Mvt,
	Response_Mlt,
	Response_Image,
	Response_Empty,
}

Response_Mvt :: distinct []u8

Response_Mlt :: distinct []u8

Response_Image :: distinct []u8

Response_Empty :: struct {}

// A new strong reference to a copy of `bytes_`, from `allocator`.
@(private = "file", require_results)
shared_copy :: proc(bytes_: $B/[]u8, allocator: runtime.Allocator) -> mln_engine.Data {
	return mln_wire.shared_bytes_create(slice.clone_to_dynamic(([]u8)(bytes_), allocator), allocator)
}

// A reply of a geometry tile's data. Takes ownership of `data`.
@(private = "file", require_results)
geometry_reply :: proc(data: mln_engine.Tile_Tile_Data) -> mln_engine.Tile_Reply {
	return mln_engine.Tile_Payload(mln_engine.Tile_Payload_Geometry{data})
}

// Accepts a tile of the registered kind. Geographic features are cut on the
// worker pool.
//
// Takes ownership of `request` on every path: an error destroys it unanswered,
// which fails the tile (`mln_engine.tile_request_destroy`). Borrows `options`
// and copies what `response` holds. The error lives in temp memory.
deliver :: proc(
	request: mln_engine.Tile_Request,
	kind: mln_style.Source_Kind,
	options: ^Custom_Options,
	response: Response,
	times: mln_engine.Tile_Times,
) -> (
	err: mln_style.Error,
) {
	MISMATCHED :: "tile format does not match source kind"
	request := request
	defer if err != nil {
		mln_engine.tile_request_destroy(&request)
	}
	// The tile can outlive its map's allocator, on any thread.
	allocator := support.process_allocator()
	reply: mln_engine.Tile_Reply = mln_engine.Tile_Reply_Empty{}
	switch bytes_ in response {
	case Response_Empty:
	case string:
		if kind != .Geometry {
			return mln_style.error_invalid_argument(MISMATCHED)
		}
		geojson_ := parse_tile_geojson(bytes_, allocator) or_return
		// What the task captures. Crosses threads.
		Captures :: struct {
			geojson:  geojson.Geo_Json, // Owned.
			geometry: Geometry_Options,
			size:     u16,
		}
		mln_engine.tile_request_build(
			request,
			times,
			support.task_make(
				Captures{geojson_, options.geometry, options.grid.tile_size},
				proc(captured: ^Captures, call: ^mln_engine.Tile_Request_Build_Call) {
					allocator := support.process_allocator()
					cut_geojson := captured.geojson
					captured.geojson = {}
					features := tile_features(
						cut_geojson,
						call.request.canonical,
						&captured.geometry,
						captured.size,
						&call.request.world,
						allocator,
					)
					call.reply = geometry_reply(mln_engine.shared_geo_json_features_create(features, allocator))
				},
				proc(captured: ^Captures) {
					geojson.geo_json_destroy(&captured.geojson, support.process_allocator())
				},
				allocator,
			),
		)
		return nil
	case Response_Mvt:
		if kind != .Geometry {
			return mln_style.error_invalid_argument(MISMATCHED)
		}
		if len(bytes_) > 0 {
			if data, ok := mln_engine.tile_tile_data_from_mvt(shared_copy(bytes_, allocator), nil, allocator); ok {
				reply = geometry_reply(data)
			}
		}
	case Response_Mlt:
		if kind != .Geometry {
			return mln_style.error_invalid_argument(MISMATCHED)
		}
		if len(bytes_) > 0 {
			if data, ok := mln_engine.tile_tile_data_from_mlt(shared_copy(bytes_, allocator), nil, allocator); ok {
				reply = geometry_reply(data)
			}
		}
	case Response_Image:
		if len(bytes_) == 0 {
			return mln_style.error_invalid_argument("image bytes must not be empty")
		}
		if kind != .Raster && kind != .Raster_Dem {
			return mln_style.error_invalid_argument(MISMATCHED)
		}
		reply = mln_engine.Tile_Payload(mln_engine.Tile_Payload_Image(shared_copy(bytes_, allocator)))
	}
	mln_engine.tile_request_deliver(request, reply, times)
	return nil
}

// Cuts `geojson_` for `tile_id` in the world square of `world`.
//
// Takes ownership of `geojson_`, whose memory came from `allocator`. Returns
// memory from `allocator`; free it with `tile_features_destroy`.
@(private, require_results)
tile_features :: proc(
	geojson_: geojson.Geo_Json,
	tile_id: mln_style.Canonical_Tile_ID,
	options: ^Geometry_Options,
	tile_size: u16,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> Tile_Features {
	geojson_ := geojson_
	collection, ok := &geojson_.(geojson.Feature_Collection)
	if !ok || len(collection.features) == 0 {
		geojson.geo_json_destroy(&geojson_, allocator)
		return make(Tile_Features, allocator)
	}
	unmoved, err := mln_style.features(geojson_, allocator)
	if err != nil {
		text := strings.builder_make(context.temp_allocator)
		geojson.error_format(&text, err)
		support.log_event(
			.Error,
			GENERAL,
			"Invalid plugin source GeoJSON tile data",
			{"error", strings.to_string(text)},
		)
		return make(Tile_Features, allocator)
	}
	scale := f64(mln_style.EXTENT / i32(max(tile_size, 1)))
	tile_options := Tile_Options {
		extent    = u16(mln_style.EXTENT),
		buffer    = support.saturating_cast(u16, support.round(scale * f64(options.buffer))),
		tolerance = scale * options.tolerance,
	}
	wrap := options.wrap && mln_style.world_mapping_wraps(world)
	features := mln_style.features_to_world(unmoved, world, allocator)
	defer features_destroy(&features)
	return cut_tile(features[:], tile_id.z, tile_id.x, tile_id.y, &tile_options, wrap, options.clip, allocator)
}

// Parses UTF-8 GeoJSON text (`FeatureCollection`, Feature, or Geometry) into a
// `FeatureCollection`. Returns memory from `allocator`; free it with
// `geojson.geo_json_destroy`. The error lives in temp memory.
@(private = "file")
parse_tile_geojson :: proc(
	json_: string,
	allocator := context.allocator,
) -> (
	geojson_: geojson.Geo_Json,
	err: mln_style.Error,
) {
	if json_ == "" {
		return {}, mln_style.error_invalid_argument("GeoJSON data must not be empty")
	}
	parsed, json_err := geojson.geo_json_from_json_str(json_, allocator)
	if json_err != nil {
		return {}, mln_style.error_invalid_argumentf("GeoJSON data is %s: %s", "invalid" if serde_json.error_is_data(json_err) else "not valid JSON", serde_json.error_text(json_err))
	}
	switch g in parsed {
	case geojson.Feature_Collection:
		return g, nil
	case geojson.Feature:
		features := slice.clone_to_dynamic([]geojson.Feature{g}, allocator)
		return geojson.geo_json_from_features(features, allocator), nil
	case geojson.Geometry:
		feature := geojson.feature_from_geometry(g, allocator)
		features := slice.clone_to_dynamic([]geojson.Feature{feature}, allocator)
		return geojson.geo_json_from_features(features, allocator), nil
	}
	return {}, nil
}
