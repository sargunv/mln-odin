package mln_tools_render_test

import "base:runtime"
import "core:strings"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Why a call to a `Test_Map` failed; nil is success.
//
// The text lives in temp memory: whoever keeps an error clones it with
// `map_error_clone`. A test that ran out of time fails as `Map_Error_Failed`
// with `test_timed_out_message`'s text.
Map_Error :: union {
	Map_Error_Invalid,
	Map_Error_Failed,
	Map_Error_Unsupported,
}

// The map rejected a value that doesn't fit, such as a property value or a
// filter that doesn't convert.
Map_Error_Invalid :: distinct string

// The call failed, such as for a layer or a source that the style doesn't
// have.
Map_Error_Failed :: distinct string

// The map can't do what the test asks.
Map_Error_Unsupported :: distinct string

// Writes the error's text; nothing for nil.
map_error_format :: proc(b: ^strings.Builder, err: Map_Error) {
	switch e in err {
	case Map_Error_Invalid:
		strings.write_string(b, string(e))
	case Map_Error_Failed:
		strings.write_string(b, string(e))
	case Map_Error_Unsupported:
		strings.write_string(b, "Unsupported: ")
		strings.write_string(b, string(e))
	}
}

// Returns memory from `allocator`; free it with `map_error_destroy`.
@(require_results)
map_error_clone :: proc(err: Map_Error, allocator := context.allocator) -> Map_Error {
	switch e in err {
	case Map_Error_Invalid:
		return Map_Error_Invalid(strings.clone(string(e), allocator))
	case Map_Error_Failed:
		return Map_Error_Failed(strings.clone(string(e), allocator))
	case Map_Error_Unsupported:
		return Map_Error_Unsupported(strings.clone(string(e), allocator))
	}
	return nil
}

// Frees the text of an error that `map_error_clone` made from `allocator`, and
// leaves nil.
map_error_destroy :: proc(err: ^Map_Error, allocator := context.allocator) {
	switch e in err {
	case Map_Error_Invalid:
		delete(string(e), allocator)
	case Map_Error_Failed:
		delete(string(e), allocator)
	case Map_Error_Unsupported:
		delete(string(e), allocator)
	}
	err^ = nil
}

// Whether both are the same kind of error with the same text.
@(require_results)
map_error_equal :: proc(a, b: Map_Error) -> bool {
	return a == b
}

// What a map is made for: the options of the test it renders that a map is
// created with.
//
// Free it with `map_config_destroy`.
Map_Config :: struct {
	map_mode:                  Map_Mode,
	fade_duration:             time.Duration,
	size:                      mln_style.Size,
	pixel_ratio:               f32,
	antialiasing_sample_count: u32,
	cross_source_collisions:   bool,
	terrain_skirt_length:      Terrain_Skirt_Length,
	max_pitch:                 Maybe(f64),
	max_zoom:                  Maybe(f64),
	// The directories that `local://` URLs load from, in order.
	assets:                    [dynamic]string, // Owned, with its strings, all from its allocator.
	// The number of workers behind the worker codec that run a still map's tile
	// workers; 0 runs them on the map's thread pool.
	tile_worker_codec:         int,
}

// Returns memory from `allocator`; free it with `map_config_destroy`.
@(require_results)
map_config_clone :: proc(self: ^Map_Config, allocator := context.allocator) -> Map_Config {
	copied := self^
	copied.assets = strings_clone(self.assets[:], allocator)
	return copied
}

map_config_destroy :: proc(self: ^Map_Config) {
	strings_destroy(&self.assets)
	self^ = {}
}

// Whether the configs are equal, their paths by `support.path_equal`.
@(require_results)
map_config_equal :: proc(a, b: ^Map_Config) -> bool {
	return(
		a.map_mode == b.map_mode &&
		a.fade_duration == b.fade_duration &&
		a.size == b.size &&
		a.pixel_ratio == b.pixel_ratio &&
		a.antialiasing_sample_count == b.antialiasing_sample_count &&
		a.cross_source_collisions == b.cross_source_collisions &&
		a.terrain_skirt_length == b.terrain_skirt_length &&
		a.max_pitch == b.max_pitch &&
		a.max_zoom == b.max_zoom &&
		paths_equal(a.assets[:], b.assets[:]) &&
		a.tile_worker_codec == b.tile_worker_codec \
	)
}

// A tile of the cover of a tile-mode test.
Tile_Id :: struct {
	z: u8,
	x: u32,
	y: u32,
}

// A map that renders the tests of one `Map_Config`, which an implementation
// embeds. An owned one is freed with `test_map_destroy`.
Test_Map :: struct {
	vtable: ^Test_Map_VTable,
}

// The methods of `Test_Map`, as its dispatch procs below document them. An
// error lives in temp memory; what a slot returns is from its `allocator`, the
// caller's to free.
Test_Map_VTable :: struct {
	reset:           proc(self: ^Test_Map, options: ^Test_Options, style: string) -> Map_Error,
	default_camera:  proc(self: ^Test_Map) -> (camera: Camera, err: Map_Error),
	apply:           proc(self: ^Test_Map, operation: ^Operation) -> Map_Error,
	render:          proc(
		self: ^Test_Map,
		allocator: runtime.Allocator,
	) -> (
		image: mln_style.Premultiplied_Image,
		err: Map_Error,
	),
	tile_cover:      proc(
		self: ^Test_Map,
		camera: ^Camera,
		zoom: u8,
		allocator: runtime.Allocator,
	) -> (
		tiles: [dynamic]Tile_Id,
		err: Map_Error,
	),
	query:           proc(
		self: ^Test_Map,
		query: ^Query,
		allocator: runtime.Allocator,
	) -> (
		features: [dynamic]mln_engine.Tile_Feature,
		err: Map_Error,
	),
	padding:         proc(self: ^Test_Map) -> (padding: mln_engine.Edge_Insets, err: Map_Error),
	// nil: logs nothing.
	dump_debug_logs: proc(self: ^Test_Map),
	// Destroys the map and frees its box.
	destroy:         proc(self: ^Test_Map),
}

// Clears the map's data, sizes it and sets its projection for `options`, and
// loads `style`. A style that fails to load fails the next render.
@(require_results)
test_map_reset :: proc(self: ^Test_Map, options: ^Test_Options, style: string) -> Map_Error {
	return self.vtable.reset(self, options, style)
}

// The camera of the loaded style's `center`, `zoom`, `bearing`, `pitch`, `roll`
// and `centerAltitude`.
@(require_results)
test_map_default_camera :: proc(self: ^Test_Map) -> (camera: Camera, err: Map_Error) {
	return self.vtable.default_camera(self)
}

@(require_results)
test_map_apply :: proc(self: ^Test_Map, operation: ^Operation) -> Map_Error {
	return self.vtable.apply(self, operation)
}

// An image of the map, in physical pixels, once its view is loaded: a still
// image, or a continuous map's frame at its clock's time. Returns memory from
// `allocator`; free it with `mln_style.bitmap_image_destroy`.
@(require_results)
test_map_render :: proc(
	self: ^Test_Map,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: Map_Error,
) {
	return self.vtable.render(self, allocator)
}

// The tiles of zoom level `zoom` that cover `camera`'s view. Returns memory from
// `allocator`; free it with `delete`.
@(require_results)
test_map_tile_cover :: proc(
	self: ^Test_Map,
	camera: ^Camera,
	zoom: u8,
	allocator := context.allocator,
) -> (
	tiles: [dynamic]Tile_Id,
	err: Map_Error,
) {
	return self.vtable.tile_cover(self, camera, zoom, allocator)
}

// The rendered features that `query` finds in the last image. Returns memory
// from `allocator`; free each with `mln_engine.tile_feature_destroy`, then the
// array.
@(require_results)
test_map_query :: proc(
	self: ^Test_Map,
	query: ^Query,
	allocator := context.allocator,
) -> (
	features: [dynamic]mln_engine.Tile_Feature,
	err: Map_Error,
) {
	return self.vtable.query(self, query, allocator)
}

// The viewport's padding.
@(require_results)
test_map_padding :: proc(self: ^Test_Map) -> (padding: mln_engine.Edge_Insets, err: Map_Error) {
	return self.vtable.padding(self)
}

// Logs what the map is waiting for, for a test that timed out.
test_map_dump_debug_logs :: proc(self: ^Test_Map) {
	if self.vtable.dump_debug_logs != nil {
		self.vtable.dump_debug_logs(self)
	}
}

// Destroys the map and frees its box. Nil is allowed.
test_map_destroy :: proc(self: ^Test_Map) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// Creates the map for a test, an owned `^Test_Map` in a box from `allocator`;
// `config` is borrowed for the call, and the error text lives in temp memory.
// Free a factory with `support.closure_destroy`.
Map_Factory :: support.Closure(
	proc(env: rawptr, config: ^Map_Config, allocator: runtime.Allocator) -> (map_: ^Test_Map, err: Maybe(string)),
)
