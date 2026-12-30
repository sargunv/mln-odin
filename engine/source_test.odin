#+test
package mln_engine

// A source's tiles as a map's frames update them: which tiles it requests and
// when, what their answers become, how long it keeps them, and how GeoJSON and
// image sources follow their data. These are the helpers that the tests of
// `source_tests_*.odin` share.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// A map's camera, 512 pixels square at zoom 0 over lng/lat 0, 0 until a
// test moves it, and the loop and pool that its sources' tiles load and lay
// out on. Free it with `source_test_destroy`.
@(private)
Source_Test :: struct {
	run_loop:    Queue(struct {}), // Owned.
	transform:   Transform, // Owned.
	thread_pool: Task_Group, // Owned.
}

// Ends the test with the error's text.
@(private = "file")
assert_ok :: proc(err: mln_style.Error, loc := #caller_location) {
	if err == nil {
		return
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	fmt.panicf("%s", strings.to_string(b), loc = loc)
}

// The tile parameters of a frame of `state` on a map of `mode`, whose tiles
// load through `file_source`, which can be nil, and prefetch no coarser zoom.
//
// Takes ownership of `file_source`, a strong reference. The result borrows the
// view of `state`; free it with `tile_parameters_destroy`.
@(private, require_results)
tile_parameters :: proc(state: ^Transform_State, mode: Map_Mode, file_source: ^File_Source) -> Tile_Parameters {
	return Tile_Parameters {
		pixel_ratio = 1.0,
		view = &state.view,
		min_zoom = transform_state_min_zoom(state),
		max_zoom = state.limits.max_zoom,
		file_source = file_source,
		mode = mode,
		time = nil,
		prefetch_zoom_delta = 0,
		tile_lod_zoom_tolerance = DEFAULT_ZOOM_TOLERANCE,
		tile_lod_zoom_shift = 0.0,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		global_state = nil,
		font_faces = nil,
		glyph_url = "glyphs/{fontstack}/{range}.pbf",
		placement_commits = 0,
		terrain = nil,
	}
}

// Returns memory from `allocator`; free it with `source_test_destroy`.
@(private, require_results)
source_test_make :: proc(allocator := context.allocator) -> Source_Test {
	transform := transform_make(.Height_Only, allocator)
	assert_ok(transform_resize(&transform, {512, 512}))
	transform_jump_to(&transform, &Camera_Options{center = mln_style.Lat_Lng{}, zoom = 0.0})
	run_loop := queue_make(struct {}, allocator)
	pool_ := pool(allocator)
	defer pool_destroy(&pool_)
	return Source_Test{run_loop = run_loop, transform = transform, thread_pool = task_group_make(&pool_, allocator)}
}

// Moves the camera to `zoom` over `center`, north up.
@(private)
source_test_look_at :: proc(self: ^Source_Test, center: mln_style.Lat_Lng, zoom: f64) {
	transform_jump_to(&self.transform, &Camera_Options{center = center, zoom = zoom})
}

// The tile parameters of a frame of the camera, whose tiles load through
// `file_source`, which can be nil.
//
// Takes ownership of `file_source`, a strong reference. The result borrows the
// camera's view until the camera next moves; free it with
// `tile_parameters_destroy`.
@(private, require_results)
source_test_parameters :: proc(self: ^Source_Test, mode: Map_Mode, file_source: ^File_Source) -> Tile_Parameters {
	return tile_parameters(&self.transform.state, mode, file_source)
}

// A tile store whose jobs run on the thread pool, and whose replies wake
// the test's loop. Returns memory from `allocator`; free it with
// `tile_store_destroy`, before `self`.
@(private, require_results)
source_test_store :: proc(self: ^Source_Test, allocator := context.allocator) -> Tile_Store {
	return pool_store_waking(&self.thread_pool, &self.run_loop, allocator)
}

// Waits for a task for the test's loop or a reply for `store`, a store
// of `source_test_store`, then runs the loop's tasks and `store`'s
// update, as the renderer's.
@(private)
source_test_turn :: proc(self: ^Source_Test, store: ^Tile_Store) {
	queue_park(&self.run_loop)
	unit: struct{}
	queue_run_once(&self.run_loop, &unit)
	update(store)
}

// Turns until `done` holds after a turn.
@(private)
source_test_turn_until :: proc {
	source_test_turn_until_plain,
	source_test_turn_until_data,
}

@(private)
source_test_turn_until_plain :: proc(self: ^Source_Test, store: ^Tile_Store, done: proc(store: ^Tile_Store) -> bool) {
	source_test_turn_until_data(
		self,
		store,
		proc(store: ^Tile_Store, done: proc(store: ^Tile_Store) -> bool) -> bool {return done(store)},
		done,
	)
}

@(private)
source_test_turn_until_data :: proc(
	self: ^Source_Test,
	store: ^Tile_Store,
	done: proc(store: ^Tile_Store, data: $D) -> bool,
	data: D,
) {
	for {
		source_test_turn(self, store)
		if done(store, data) {
			return
		}
	}
}

// Waits for the pool's tasks first.
@(private)
source_test_destroy :: proc(self: ^Source_Test) {
	if self.thread_pool.lane != nil {
		waited := task_group_wait(&self.thread_pool)
		fmt.assertf(waited, "a task group was waited on from a task of its pool")
	}
	queue_destroy(&self.run_loop)
	transform_destroy(&self.transform)
	task_group_destroy(&self.thread_pool)
	self^ = {}
}

// `source` after `edit`, made through a style that holds it.
//
// Takes ownership of `edit`, whose memory comes from `allocator`. Free the
// result with `mln_style.source_destroy`.
@(private, require_results)
edited :: proc(source: ^mln_style.Source, edit: mln_style.Edit, allocator := context.allocator) -> mln_style.Source {
	registry_ := registry()
	defer support.arc_release(registry_)
	style_ := mln_style.style_make(support.arc_clone(registry_.style), allocator)
	defer mln_style.style_destroy(&style_)
	assert_ok(mln_style.style_apply(&style_, mln_style.Edit_Add_Source(mln_style.source_clone(source))))
	assert_ok(mln_style.style_apply(&style_, edit))
	changed := mln_style.style_source(&style_, mln_style.source_id(source))
	fmt.assertf(changed != nil, "the style holds the source")
	return mln_style.source_clone(changed)
}

// The tiled source types.
@(private)
Tiled :: enum {
	Raster,
	Raster_Dem,
	Vector,
}

// A layer "id" of the type `kind` on "source". Returns memory from `allocator`;
// free it with `mln_style.layer_destroy`.
@(private = "file", require_results)
layer_of_kind :: proc(kind: string, allocator := context.allocator) -> mln_style.Layer {
	registry_ := registry()
	defer support.arc_release(registry_)
	layer_, err := mln_style.layer_make(registry_.style, kind, "id", "source", allocator)
	assert_ok(err)
	return layer_
}

// The evaluated values of `layer_`: one strong reference from `allocator`,
// whose maker may still change it.
@(private = "file", require_results)
evaluated_of :: proc($S: typeid, layer_: ^mln_style.Layer, allocator := context.allocator) -> ^Evaluated_Layer(S) {
	style_ := mln_style.layer_style_recover(S, layer_.style)
	fmt.assertf(style_ != nil, "the style of a layer of another type")
	return evaluated_layer_registered(style_, allocator)
}

// A raster, hillshade or line (source-layer "water") layer "id" on
// "source", as evaluated values. Returns memory from `allocator`; free it with
// `layers_destroy`.
@(private, require_results)
tiled_layers :: proc(self: Tiled, allocator := context.allocator) -> [dynamic]^Erased_Evaluated_Layer {
	properties: ^Erased_Evaluated_Layer
	switch self {
	case .Raster:
		layer_ := layer_of_kind("raster", allocator)
		defer mln_style.layer_destroy(&layer_)
		evaluated := evaluated_of(mln_style.Raster, &layer_, allocator)
		// The style's default, which the layer's evaluation gives.
		mln_style.evaluated_destroy(&evaluated.paint.raster_fade_duration, allocator)
		evaluated.paint.raster_fade_duration = f32(300.0)
		properties = &evaluated.erased_evaluated_layer
	case .Raster_Dem:
		layer_ := layer_of_kind("hillshade", allocator)
		defer mln_style.layer_destroy(&layer_)
		properties = &evaluated_of(mln_style.Hillshade, &layer_, allocator).erased_evaluated_layer
	case .Vector:
		layer_ := layer_of_kind("line", allocator)
		defer mln_style.layer_destroy(&layer_)
		mln_style.layer_set_source_layer(&layer_, "water")
		properties = &evaluated_of(mln_style.Line, &layer_, allocator).erased_evaluated_layer
	}
	return slice.clone_to_dynamic([]^Erased_Evaluated_Layer{properties}, allocator)
}

// The source "source" of `tileset`, described as the style lists it:
// raster or raster-dem with tile size 512, or vector.
//
// Takes ownership of `tileset`, whose memory comes from `allocator`. Free the
// result with `mln_style.source_destroy`.
@(private, require_results)
tiled_source :: proc(
	self: Tiled,
	tileset: mln_style.Partial_Tileset,
	allocator := context.allocator,
) -> mln_style.Source {
	switch self {
	case .Raster:
		return ready(mln_style.raster_source("source", nil, tileset, 512, allocator), allocator)
	case .Raster_Dem:
		return ready(mln_style.raster_dem_source("source", nil, tileset, 512, allocator), allocator)
	case .Vector:
		return ready(mln_style.tileset_vector_source("source", nil, tileset, allocator), allocator)
	}
	return {}
}

// A tileset of every zoom, whose tiles' URLs are "tiles". Returns memory from
// `allocator`; free it with `mln_style.partial_tileset_destroy`, or give it to
// `tiled_source`.
@(private, require_results)
tiles_tileset :: proc(allocator := context.allocator) -> mln_style.Partial_Tileset {
	tiles := make([dynamic]string, allocator)
	append(&tiles, strings.clone("tiles", allocator))
	return mln_style.Partial_Tileset{tiles = tiles, allocator = allocator}
}

// A circle layer "id" on "source", as evaluated values. Returns memory from
// `allocator`; free it with `layers_destroy`.
@(private, require_results)
circle_layers :: proc(allocator := context.allocator) -> [dynamic]^Erased_Evaluated_Layer {
	layer_ := layer_of_kind("circle", allocator)
	defer mln_style.layer_destroy(&layer_)
	evaluated := evaluated_of(mln_style.Circle, &layer_, allocator)
	return slice.clone_to_dynamic([]^Erased_Evaluated_Layer{&evaluated.erased_evaluated_layer}, allocator)
}

// A symbol layer "id" on "source", as evaluated values (a placing layer).
// Returns memory from `allocator`; free it with `layers_destroy`.
@(private, require_results)
symbol_layers :: proc(allocator := context.allocator) -> [dynamic]^Erased_Evaluated_Layer {
	layer_ := layer_of_kind("symbol", allocator)
	defer mln_style.layer_destroy(&layer_)
	evaluated := evaluated_of(mln_style.Symbol, &layer_, allocator)
	return slice.clone_to_dynamic([]^Erased_Evaluated_Layer{&evaluated.erased_evaluated_layer}, allocator)
}

// Frees what `tiled_layers` and its like return.
@(private)
layers_destroy :: proc(layers: ^[dynamic]^Erased_Evaluated_Layer) {
	for layer_ in layers {
		erased_evaluated_layer_release(layer_)
	}
	delete(layers^)
	layers^ = nil
}

// The tile of a request.
@(private)
Requested_Tiles_Result :: struct {
	z: u8,
	x: u32,
	y: u32,
}

// The tile coordinates `(z, x, y)` of each tile request in `resources`.
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
requested_tiles :: proc(resources: []Resource, allocator := context.allocator) -> []Requested_Tiles_Result {
	tiles := make([dynamic]Requested_Tiles_Result, 0, len(resources), allocator)
	for &resource in resources {
		data, ok := &resource.tile_data.?
		fmt.assertf(ok, "only tiles are requested")
		append(&tiles, Requested_Tiles_Result{data.z, data.x, data.y})
	}
	return tiles[:]
}

// How many tile requests the file source of a `Frames` answered, which its
// response shares. Make one with `support.arc_create(Frames_Requests{},
// allocator)`; it owns nothing. Crosses threads.
@(private)
Frames_Requests :: struct {
	using arc: support.Arc,
	requests:  int, // atomic
}

// A tiled source of tiles up to zoom 14, drawn with the camera of a map,
// whose tile requests are answered, empty, only when the test says so. Free it
// with `frames_destroy`.
@(private)
Frames :: struct {
	test:                Source_Test, // Owned.
	file_source:         ^Stub_File_Source, // Strong.
	requests:            ^Frames_Requests, // Strong.
	source:              mln_style.Source, // Owned.
	store:               Tile_Store, // Owned.
	render_source:       Render_Source, // Owned.
	layers:              [dynamic]^Erased_Evaluated_Layer, // Owned; each is Strong.
	prefetch_zoom_delta: u8,
	latitude:            f64,
	// The placements committed before the next update.
	placement_commits:   u64,
	// The time of the next update.
	time:                Maybe(time.Tick),
	// The zoom tolerance of the next updates' covers; nil for the default.
	zoom_tolerance:      Maybe(f64),
}

@(private)
frames_destroy :: proc(self: ^Frames) {
	source_test_destroy(&self.test)
	support.arc_release(self.file_source)
	support.arc_release(self.requests)
	mln_style.source_destroy(&self.source)
	tile_store_destroy(&self.store)
	render_source_destroy(&self.render_source)
	layers_destroy(&self.layers)
	self^ = {}
}

// A vector source from `min_zoom` in `projection`, seen in a viewport
// `size` large. Returns memory from `allocator`; free it with `frames_destroy`.
@(private, require_results)
frames_make :: proc(projection: string, size: mln_style.Size, min_zoom: u8, allocator := context.allocator) -> Frames {
	return frames_of(.Vector, projection, size, min_zoom, allocator)
}

// A source of `kind`, as `frames_make` makes.
@(private, require_results)
frames_of :: proc(
	kind: Tiled,
	projection: string,
	size: mln_style.Size,
	min_zoom: u8,
	allocator := context.allocator,
) -> Frames {
	test := source_test_make(allocator)
	assert_ok(transform_resize(&test.transform, size))
	transform_set_projection(
		&test.transform,
		view_projection_vertical_perspective() if projection == "vertical-perspective" else view_projection_mercator(),
	)
	file_source := stub_file_source_create(.Manual, allocator)
	requests := support.arc_create(Frames_Requests{}, allocator)
	Captures :: struct {
		requests: ^Frames_Requests, // Strong.
	}
	stub_file_source_set_response(
		file_source,
		.Tile,
		support.closure_create(
			Captures{support.arc_clone(requests)},
			proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
				sync.atomic_add_explicit(&(^Captures)(env).requests.requests, 1, .Seq_Cst)
				return response_no_content()
			},
			proc(env: ^Captures) {
				support.arc_release(env.requests)
			},
			allocator,
		),
	)
	tileset := tiles_tileset(allocator)
	tileset.min_zoom = min_zoom
	tileset.max_zoom = 14
	source := tiled_source(kind, tileset, allocator)
	store := tile_store(&test.thread_pool, inline_workers_create(allocator), allocator)
	render_source := create_render_source(&source, &store, allocator)
	return Frames {
		test = test,
		file_source = file_source,
		requests = requests,
		source = source,
		store = store,
		render_source = render_source,
		layers = tiled_layers(kind, allocator),
		prefetch_zoom_delta = 0,
		latitude = 0.0,
		placement_commits = 0,
		time = nil,
	}
}

// Answers every tile request with `response`, which it takes ownership of.
@(private)
frames_answer_with :: proc(self: ^Frames, response: Response) {
	stub_file_source_set_response(
		self.file_source,
		.Tile,
		support.closure_create(response, proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
				return response_clone((^Response)(env))
			}, response_destroy),
	)
}

@(private)
frames_set_max_overscale_factor :: proc(self: ^Frames, factor: Maybe(u8)) {
	common := self.source.common
	common.max_overscale_factor = factor
	source := mln_style.source_with_common(&self.source, common)
	mln_style.source_destroy(&self.source)
	self.source = source
}

// Borrowed: valid until the store changes.
@(private, require_results)
frames_pyramid :: proc(self: ^Frames) -> ^Source_Tiles {
	tiles: ^Source_Tiles
	if key, ok := render_source_tiles(&self.render_source); ok {
		tiles = &self.store.sources[key]
	}
	fmt.assertf(tiles != nil, "the source's tiles")
	return tiles
}

// Moves the camera and updates the source, as a frame would.
@(private)
frames_update :: proc(self: ^Frames, longitude, zoom: f64) {
	center, err := mln_style.lat_lng_make(self.latitude, longitude)
	assert_ok(err)
	source_test_look_at(&self.test, center, zoom)
	frames_update_rendering(self, true)
}

// Updates the source at this camera, as a frame does in which its
// layers are visible, or (with `false`) hidden.
@(private)
frames_update_rendering :: proc(self: ^Frames, needs_rendering: bool) {
	file_source := file_source_retain(&self.file_source.file_source)
	parameters := source_test_parameters(&self.test, .Continuous, file_source)
	defer tile_parameters_destroy(&parameters)
	parameters.prefetch_zoom_delta = self.prefetch_zoom_delta
	parameters.placement_commits = self.placement_commits
	parameters.time = self.time
	if tolerance, ok := self.zoom_tolerance.?; ok {
		parameters.tile_lod_zoom_tolerance = tolerance
	}
	render_source_update(
		&self.render_source,
		&self.store,
		mln_style.source_clone(&self.source),
		self.layers[:],
		needs_rendering,
		false,
		&parameters,
	)
}

// Updates the source at this camera until every tile it asks for has
// loaded.
@(private)
frames_load :: proc(self: ^Frames, longitude, zoom: f64) {
	frames_update(self, longitude, zoom)
	unit: struct{}
	for _ in 0 ..< 100 {
		stub_file_source_respond_to_all(self.file_source)
		for queue_run_once(&self.test.run_loop, &unit) {}
		waited := task_group_wait(&self.test.thread_pool)
		fmt.assertf(waited, "a task group was waited on from a task of its pool")
		for queue_run_once(&self.test.run_loop, &unit) {}
		update(&self.store)
		frames_update(self, longitude, zoom)
		if source_tiles_is_loaded(frames_pyramid(self)) {
			return
		}
	}
	fmt.panicf("the tiles did not load")
}

// The canonical ids of the pyramid's tiles of zoom `z`. Returns memory from
// `allocator`; free it with `delete`.
@(private, require_results)
frames_tiles_at :: proc(self: ^Frames, z: u8, allocator := context.allocator) -> []mln_style.Canonical_Tile_ID {
	tiles := make([dynamic]mln_style.Canonical_Tile_ID, allocator)
	it := source_tiles_cover(frames_pyramid(self))
	for tile in source_tiles_cover_next(&it) {
		if tile.id.canonical.z == z {
			append(&tiles, tile.id.canonical)
		}
	}
	return tiles[:]
}

// The tiles still loading that no rendered tile stands in for. Returns memory
// from `allocator`; free it with `delete`.
@(private, require_results)
frames_bare_tiles :: proc(self: ^Frames, allocator := context.allocator) -> []Data_Tile_ID {
	// Whether `tile` or a tile that holds it is in `rendered`.
	stands_in :: proc(rendered: []mln_style.Canonical_Tile_ID, tile: mln_style.Canonical_Tile_ID) -> bool {
		for parent in rendered {
			if parent == tile || mln_style.canonical_tile_id_is_child_of(tile, parent) {
				return true
			}
		}
		return false
	}

	rendered := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	rendered_it := source_tiles_rendered(frames_pyramid(self))
	for tile in source_tiles_rendered_next(&rendered_it) {
		append(&rendered, tile.id.canonical)
	}
	tiles := make([dynamic]Data_Tile_ID, allocator)
	it := source_tiles_cover(frames_pyramid(self))
	for tile in source_tiles_cover_next(&it) {
		if !tile_is_renderable(tile) && !stands_in(rendered[:], tile.id.canonical) {
			append(&tiles, tile.id)
		}
	}
	return tiles[:]
}
