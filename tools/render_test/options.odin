package mln_tools_render_test

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"

import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// The fraction of a test's pixels that may differ from its expected image
// unless the test says otherwise: the suite's default.
DEFAULT_ALLOWED :: f64(0.00025)
// The color difference, from 0 to 1, past which a pixel differs unless the test
// says otherwise: the suite's default.
DEFAULT_THRESHOLD :: f64(0.1285)

// How the map of a test renders.
// derive(Json)
Map_Mode :: enum {
	// Frames of a map that keeps rendering, on a clock that only the test's timed
	// waits move: its animations, transitions and fades run as far as they say.
	// The mode of the tests that time their waits or set a fade duration.
	Continuous,
	// A still image of the camera's view, which shows every animation, transition
	// and fade as ended.
	Static,
	// A still image of each tile that covers the camera's view, put together.
	Tile,
}

// How far the skirts of terrain tiles reach down.
// derive(Json)
Terrain_Skirt_Length :: enum {
	Auto,
	None,
}

// What a query test queries: a point, or a box by two corners.
Query_Geometry :: union #no_nil {
	[2]f64,
	[2][2]f64,
}

// Reads a point, or else a box.
@(private)
query_geometry_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: Query_Geometry,
	err: serde_json.Error,
) {
	// The value is read whole before its type is known.
	content := serde_json.read_content(source) or_return
	if point, point_err := serde_json.read_vector2f64(content); point_err == nil {
		return point, nil
	}
	if box, box_err := serde_json.read_array(content, "an array of length 2", 2, serde_json.read_vector2f64);
	   box_err == nil {
		return box, nil
	}
	return {}, serde_json.error_custom("data did not match any variant of untagged enum QueryGeometry")
}

// The point, or the box's corners.
@(require_results)
query_geometry_points :: proc(self: ^Query_Geometry) -> (point: [2]f64, corner: Maybe([2]f64)) {
	switch geometry in self {
	case [2]f64:
		return geometry, nil
	case [2][2]f64:
		return geometry[0], geometry[1]
	}
	return {}, nil
}

// A query test's rendered-feature query. A value tree on the allocator that
// `query_clone` and `query_destroy` take.
Query :: struct {
	geometry: Query_Geometry,
	// The layers to query, or every layer.
	layers:   Maybe([dynamic]string), // Owned, with its strings.
	// The filter that the features must match, as JSON.
	filter:   Maybe(serde_json.Value), // Owned.
}

// Returns memory from `allocator`; free it with `query_destroy`.
@(require_results)
query_clone :: proc(self: ^Query, allocator := context.allocator) -> Query {
	copied := Query {
		geometry = self.geometry,
	}
	if layers, ok := self.layers.?; ok {
		copied.layers = strings_clone(layers[:], allocator)
	}
	if filter, ok := self.filter.?; ok {
		copied.filter = serde_json.value_clone(filter, allocator)
	}
	return copied
}

// Frees what `self` owns, which came from `allocator`.
query_destroy :: proc(self: ^Query, allocator := context.allocator) {
	if layers, ok := &self.layers.?; ok {
		strings_destroy(layers)
	}
	if filter, ok := &self.filter.?; ok {
		serde_json.value_destroy(filter, allocator)
	}
	self^ = {}
}

@(require_results)
query_equal :: proc(a, b: ^Query) -> bool {
	if a.geometry != b.geometry {
		return false
	}
	a_layers, a_has_layers := a.layers.?
	b_layers, b_has_layers := b.layers.?
	if a_has_layers != b_has_layers || !slice.equal(a_layers[:], b_layers[:]) {
		return false
	}
	a_filter, a_has_filter := a.filter.?
	b_filter, b_has_filter := b.filter.?
	return a_has_filter == b_has_filter && serde_json.value_equal(a_filter, b_filter)
}

// A test's options: its style's `metadata.test`. It owns what it holds, from its
// `allocator`; free it with `test_options_destroy`.
Test_Options :: struct {
	// The map's size, in logical pixels.
	size:                      mln_style.Size,
	pixel_ratio:               f32,
	// The samples per pixel that the map antialiases with, 1 for none.
	antialiasing_sample_count: u32,
	// The fraction of the pixels that may differ from the expected image.
	allowed:                   f64,
	// The color difference, from 0 to 1, past which a pixel differs.
	threshold:                 f64,
	map_mode:                  Map_Mode,
	// How long a continuous map's symbols and patterns fade: the test's
	// `fadeDuration` if its first operation is `idle`, and none without an
	// `idle`. GL JS's harness keeps its map repainting, so the map never goes
	// idle, and fades nothing, until an `idle` lets it; the runner's map, which
	// goes idle on its own, fades from its first idle on, and can't start fading
	// after other operations.
	fade_duration:             time.Duration,
	cross_source_collisions:   bool,
	terrain_skirt_length:      Terrain_Skirt_Length,
	axonometric:               bool,
	x_skew:                    f64,
	y_skew:                    f64,
	max_pitch:                 Maybe(f64),
	max_zoom:                  Maybe(f64),
	// Whether the image shows the viewport's padding, as GL JS's `showPadding`
	// draws it.
	show_padding:              bool,
	// Whether the image shows the boundaries of the tiles of one of the style's
	// sources: the test's `debug`.
	tile_boundaries:           bool,
	// Whether the image shows the boxes and circles that symbol placement tested:
	// the test's `collisionDebug`.
	collision_boxes:           bool,
	// The part of the render the test expects, in physical pixels from its
	// bottom-left corner, if not all of it.
	report_size:               Maybe(mln_style.Size),
	// The query of a query test, or nil for a render test.
	query:                     Maybe(Query), // Owned.
	// Whose level of detail the test's expected images show, as its manifest says.
	level_of_detail:           Level_Of_Detail,
	operations:                [dynamic]Operation, // Owned.
	// The pairs of sources whose swap the test renders the same as it is, each
	// pair in turn.
	source_replace:            [dynamic][2]string, // Owned.
	allocator:                 runtime.Allocator, // Of the memory above.
}

test_options_destroy :: proc(self: ^Test_Options) {
	if query, ok := &self.query.?; ok {
		query_destroy(query, self.allocator)
	}
	operations_destroy(&self.operations, self.allocator)
	for pair in self.source_replace {
		delete(pair[0], self.allocator)
		delete(pair[1], self.allocator)
	}
	delete(self.source_replace)
	self^ = {}
}

// `metadata.test` as the style holds it, its members in camelCase but for
// `source-replace`. Every field may be missing.
// derive(Json)
@(private)
Raw_Options :: struct {
	width:                     Maybe(u32),
	height:                    Maybe(u32),
	pixel_ratio:               Maybe(f64) `json:"pixelRatio"`,
	antialiasing_sample_count: Maybe(u32) `json:"antialiasingSampleCount"`,
	allowed:                   Maybe(f64),
	threshold:                 Maybe(f64),
	map_mode:                  Maybe(Map_Mode) `json:"mapMode"`,
	fade_duration:             Maybe(f64) `json:"fadeDuration"`,
	cross_source_collisions:   Maybe(bool) `json:"crossSourceCollisions"`,
	terrain_skirt_length:      Maybe(Terrain_Skirt_Length) `json:"terrainSkirtLength"`,
	axonometric:               Maybe(bool),
	skew:                      Maybe([2]f64),
	max_pitch:                 Maybe(f64) `json:"maxPitch"`,
	max_zoom:                  Maybe(f64) `json:"maxZoom"`,
	show_padding:              Maybe(bool) `json:"showPadding"`,
	debug:                     Maybe(bool),
	collision_debug:           Maybe(bool) `json:"collisionDebug"`,
	report_width:              Maybe(u32) `json:"reportWidth"`,
	report_height:             Maybe(u32) `json:"reportHeight"`,
	query_geometry:            Maybe(Query_Geometry) `json:"queryGeometry"`,
	query_options:             Maybe(Raw_Query_Options) `json:"queryOptions"`, // Owned.
	operations:                [dynamic]serde_json.Value `json:",optional"`, // Owned.
	source_replace:            [dynamic]Source_Replace `json:"source-replace,optional"`, // Owned.
}

// Frees what `self` owns, which came from `allocator`.
@(private)
raw_options_destroy :: proc(self: ^Raw_Options, allocator := context.allocator) {
	if options, ok := &self.query_options.?; ok {
		raw_query_options_destroy(options, allocator)
	}
	support.destroy_list(&self.operations, serde_json.value_destroy, allocator)
	support.destroy_list(&self.source_replace, source_replace_destroy, allocator)
	self^ = {}
}

// derive(Json)
@(private)
Raw_Query_Options :: struct {
	layers: Maybe([dynamic]string), // Owned, with its strings.
	filter: Maybe(serde_json.Value), // Owned.
}

// Frees what `self` owns, which came from `allocator`.
@(private)
raw_query_options_destroy :: proc(self: ^Raw_Query_Options, allocator := context.allocator) {
	if layers, ok := &self.layers.?; ok {
		strings_destroy(layers)
	}
	if filter, ok := &self.filter.?; ok {
		serde_json.value_destroy(filter, allocator)
	}
	self^ = {}
}

// derive(Json)
@(private)
Source_Replace :: struct {
	replace: string, // Owned.
	with:    string, // Owned.
}

// Frees what `self` owns, which came from `allocator`.
@(private)
source_replace_destroy :: proc(self: ^Source_Replace, allocator := context.allocator) {
	delete(self.replace, allocator)
	delete(self.with, allocator)
	self^ = {}
}

// The options of the test whose style is `style`.
//
// Fails when `metadata.test` or one of its operations doesn't parse; the text
// lives in temp memory. Returns memory from `allocator`; free it with
// `test_options_destroy`.
@(private, require_results)
parse_options :: proc(
	style: ^serde_json.Value,
	allocator := context.allocator,
) -> (
	options: Test_Options,
	err: Maybe(string),
) {
	raw: Raw_Options
	metadata, _ := serde_json.value_get(style^, "metadata")
	if test, ok := serde_json.value_get(metadata, "test"); ok {
		json_err: serde_json.Error
		raw, json_err = raw_options_from_json(test, allocator)
		if json_err != nil {
			return {}, fmt.tprintf("Invalid metadata.test: %s", serde_json.error_text(json_err))
		}
	}
	defer raw_options_destroy(&raw, allocator)
	operations := parse_operations(raw.operations[:], allocator) or_return
	kept := false
	defer if !kept {
		operations_destroy(&operations, allocator)
	}
	timed := false
	first_idle: Maybe(int)
	for &operation, i in operations {
		#partial switch &x in operation {
		case Operation_Wait:
			timed ||= x.duration != nil
		case Operation_Idle:
			first_idle = first_idle.? or_else i
		}
	}
	map_mode := raw.map_mode.? or_else (.Continuous if timed || raw.fade_duration != nil else .Static)
	fade_duration, fades := support.duration_try_from_secs_f64((raw.fade_duration.? or_else 0.0) / 1000.0)
	if !fades {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "Invalid metadata.test: fadeDuration is a number of milliseconds, not ")
		support.write_rust_debug_maybe(&b, raw.fade_duration, support.write_rust_debug_f64)
		return {}, strings.to_string(b)
	}
	if at, idles := first_idle.?; !idles {
		fade_duration = 0
	} else if at > 0 {
		if fade_duration > 0 {
			// The map's fade duration is set as it's made.
			return {}, "Unsupported: fadeDuration with an idle after other operations"
		}
		fade_duration = 0
	}
	tile :: u32(mln_style.TILE_SIZE)
	size := mln_style.Size{raw.width.? or_else 512, raw.height.? or_else 512}
	if map_mode == .Tile {
		size = {tile, tile}
	}
	skew := raw.skew.? or_else [2]f64{0.0, 1.0}
	query: Maybe(Query)
	if geometry, ok := raw.query_geometry.?; ok {
		query_ := Query {
			geometry = geometry,
		}
		if raw_options, has_options := &raw.query_options.?; has_options {
			query_.layers, query_.filter = raw_options.layers, raw_options.filter
			raw_options^ = {}
		}
		query = query_
	}
	report_size: Maybe(mln_style.Size)
	if raw.report_width != nil || raw.report_height != nil {
		// As GL JS's harness computes it, in f64.
		physical :: proc(logical: u32, pixel_ratio: f64) -> u32 {
			return support.saturating_cast(u32, support.floor(f64(logical) * pixel_ratio))
		}
		pixel_ratio := raw.pixel_ratio.? or_else 1.0
		report_size = {
			raw.report_width.? or_else physical(size.width, pixel_ratio),
			raw.report_height.? or_else physical(size.height, pixel_ratio),
		}
	}
	source_replace := make([dynamic][2]string, 0, len(raw.source_replace), allocator)
	for &pair in raw.source_replace {
		append(&source_replace, [2]string{pair.replace, pair.with})
		pair = {}
	}
	kept = true
	return {
			size = size,
			pixel_ratio = f32(raw.pixel_ratio.? or_else 1.0),
			antialiasing_sample_count = raw.antialiasing_sample_count.? or_else 1,
			allowed = raw.allowed.? or_else DEFAULT_ALLOWED,
			threshold = raw.threshold.? or_else DEFAULT_THRESHOLD,
			map_mode = map_mode,
			fade_duration = fade_duration,
			cross_source_collisions = raw.cross_source_collisions.? or_else true,
			terrain_skirt_length = raw.terrain_skirt_length.? or_else .Auto,
			axonometric = raw.axonometric.? or_else false,
			x_skew = skew[0],
			y_skew = skew[1],
			max_pitch = raw.max_pitch,
			max_zoom = raw.max_zoom,
			show_padding = raw.show_padding.? or_else false,
			tile_boundaries = raw.debug.? or_else false,
			collision_boxes = raw.collision_debug.? or_else false,
			report_size = report_size,
			query = query,
			level_of_detail = .Gl_Js,
			operations = operations,
			source_replace = source_replace,
			allocator = allocator,
		},
		nil
}
