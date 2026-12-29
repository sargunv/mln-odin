#+test
#+private file
package mln_engine

// Cameras that move faster than the network answers. Each frame of a fast zoom
// or pan asks for tiles that the next frame no longer shows; the view the
// camera stops at must not wait for them.
//
// The harness updates a vector source drawn by a fill layer and a raster
// source, as a map's frames do, over a network that has `SLOTS` requests in
// flight at once, as the online file source does, and answers each
// `LATENCY` frames after it got a slot, fresh for an hour, or, while it
// fails, with a connection error that leaves the request open for the
// file source's retry. It counts the frames until the view the camera
// stops at has all its tiles, or the requests each tile got.

import "base:runtime"
import "core:c/libc"
import "core:container/queue"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// The requests in flight at once.
SLOTS :: int(DEFAULT_MAXIMUM_CONCURRENT_REQUESTS)
// The frames a request in flight takes: 100 ms at 60 frames a second.
LATENCY :: 6

// The network

// An open request: the tile's `source/z/x/y`, the callback until the
// network answers, and the frame it got a slot in. Free it with
// `pending_destroy`.
Pending :: struct {
	tile:            string, // Owned, from the network's allocator.
	responder:       Responder, // Owned.
	in_flight_since: Maybe(int),
}

// Its tile is from `allocator`.
pending_destroy :: proc(self: ^Pending, allocator: runtime.Allocator) {
	delete(self.tile, allocator)
	responder_destroy(&self.responder)
	self^ = {}
}

// Destroys the requests of `pending`, which are from `allocator`, and the list.
pendings_destroy :: proc(pending: ^[dynamic]Pending, allocator: runtime.Allocator) {
	for &request in pending {
		pending_destroy(&request, allocator)
	}
	delete(pending^)
	pending^ = nil
}

// The open requests, in the order they were made, the frames ended, how
// many requests each tile got, and the requests answered with an error,
// which wait for the file source's retry. Free it with `requests_destroy`.
Requests :: struct {
	open:     queue.Queue(Pending), // Owned.
	frame:    int,
	made:     map[string]int, // Owned, with its keys.
	retrying: [dynamic]Pending, // Owned.
	failed:   map[string]struct{}, // Owned, with its keys.
	failing:  bool,
}

// Returns memory from `allocator`.
@(require_results)
requests_default :: proc(allocator: runtime.Allocator) -> Requests {
	self := Requests {
		made     = make(map[string]int, allocator),
		retrying = make([dynamic]Pending, allocator),
		failed   = make(map[string]struct{}, allocator),
	}
	queue.init(&self.open, allocator = allocator)
	return self
}

// What it holds is from `allocator`.
requests_destroy :: proc(self: ^Requests, allocator: runtime.Allocator) {
	for queue.len(self.open) > 0 {
		pending := queue.pop_front(&self.open)
		pending_destroy(&pending, allocator)
	}
	queue.destroy(&self.open)
	for tile in self.made {
		delete(tile, allocator)
	}
	delete(self.made)
	pendings_destroy(&self.retrying, allocator)
	for tile in self.failed {
		delete(tile, allocator)
	}
	delete(self.failed)
	self^ = {}
}

// Answers every tile of the vector source with the same vector tile, and
// every tile of the raster source with the same image.
//
// Always behind an Arc (`^Network`, Strong); what it keeps is from
// `arc.allocator`.
Network :: struct {
	using arc:      support.Arc,
	file_source:    File_Source,
	requests_mutex: sync.Mutex,
	requests:       Requests, // guarded by requests_mutex. Owned.
	vector_tile:    Data, // Strong.
	raster_tile:    Data, // Strong.
}

@(rodata)
network_vtable := File_Source_VTable {
	load        = network_load,
	can_request = network_can_request,
}

// One strong reference; release it with `support.arc_release`.
@(require_results)
network_create :: proc(allocator := context.allocator) -> ^Network {
	self := support.arc_create(
		Network {
			requests = requests_default(allocator),
			vector_tile = mln_wire.shared_bytes_create(
				testdata("test/fixtures/map/issue12432/0-0-0.mvt", allocator),
				allocator,
			),
			raster_tile = mln_wire.shared_bytes_create(
				testdata("test/fixtures/annotations/emerald.png", allocator),
				allocator,
			),
		},
		network_destroy,
		allocator,
	)
	self.file_source = {
		owner  = &self.arc,
		vtable = &network_vtable,
	}
	return self
}

network_destroy :: proc(self: ^Network) {
	requests_destroy(&self.requests, self.arc.allocator)
	support.arc_release(self.vector_tile)
	support.arc_release(self.raster_tile)
}

// Ends a frame: the requests that have been open the longest take the
// free slots, and those in flight for `LATENCY` frames are answered.
network_end_frame :: proc(self: ^Network) {
	allocator := self.arc.allocator
	// Answered with the lock released: an answer's callback may request
	// again.
	answered := make([dynamic]Pending)
	defer pendings_destroy(&answered, allocator)
	// The requests that their tiles cancelled, dropped with the lock released.
	cancelled := make([dynamic]Pending)
	defer pendings_destroy(&cancelled, allocator)
	{
		sync.guard(&self.requests_mutex)
		requests := &self.requests
		frame := requests.frame
		requests.frame += 1
		// Each pass turns the queue once, which keeps its order.
		opened := queue.len(requests.open)
		for _ in 0 ..< opened {
			pending := queue.pop_front(&requests.open)
			if responder_is_cancelled(&pending.responder) {
				append(&cancelled, pending)
			} else {
				queue.push_back(&requests.open, pending)
			}
		}
		opened = queue.len(requests.open)
		for i in 0 ..< opened {
			pending := queue.pop_front(&requests.open)
			if i < SLOTS && pending.in_flight_since == nil {
				pending.in_flight_since = frame
			}
			since, in_flight := pending.in_flight_since.?
			if in_flight && frame + 1 - since >= LATENCY {
				append(&answered, pending)
			} else {
				queue.push_back(&requests.open, pending)
			}
		}
	}
	failing: bool
	{
		sync.guard(&self.requests_mutex)
		failing = self.requests.failing
	}
	for &pending in answered {
		// An earlier answer in the batch may have cancelled it.
		if responder_is_cancelled(&pending.responder) {
			pending_destroy(&pending, allocator)
			continue
		}
		if failing {
			responder_send(
				&pending.responder,
				response_error(resource_error_make(.Connection, "NetworkError"), allocator),
			)
			sync.guard(&self.requests_mutex)
			if pending.tile not_in self.requests.failed {
				self.requests.failed[strings.clone(pending.tile, allocator)] = {}
			}
			append(&self.requests.retrying, pending)
			// Moved.
			pending = {}
		} else {
			network_answer(self, &pending)
			pending_destroy(&pending, allocator)
		}
	}
}

// Answers `pending` with its tile, fresh for an hour.
network_answer :: proc(self: ^Network, pending: ^Pending) {
	data := self.vector_tile if strings.has_prefix(pending.tile, "vector") else self.raster_tile
	response := response_ok(support.arc_clone(data), self.arc.allocator)
	response.caching.expires = Timestamp(i64(now()) + 3600)
	responder_send(&pending.responder, response)
}

// Answers the requests in flight with a connection error from now on,
// or with their tiles again.
network_set_failing :: proc(self: ^Network, failing: bool) {
	sync.guard(&self.requests_mutex)
	self.requests.failing = failing
}

// The file source's retry: answers each request that an error left
// open, and that the tile still holds, with its tile.
network_retry_failed :: proc(self: ^Network) {
	allocator := self.arc.allocator
	retrying: [dynamic]Pending
	{
		sync.guard(&self.requests_mutex)
		retrying = self.requests.retrying
		self.requests.retrying = make([dynamic]Pending, allocator)
	}
	defer pendings_destroy(&retrying, allocator)
	for &pending in retrying {
		if !responder_is_cancelled(&pending.responder) {
			network_answer(self, &pending)
		}
	}
}

// The tiles whose requests the network answered with an error, in order. The
// list and its strings are from `allocator`.
@(require_results)
network_failed :: proc(self: ^Network, allocator := context.temp_allocator) -> []string {
	sync.guard(&self.requests_mutex)
	failed := make([dynamic]string, allocator)
	for tile in self.requests.failed {
		append(&failed, strings.clone(tile, allocator))
	}
	slice.sort(failed[:])
	return failed[:]
}

// The tiles of the requests an error left open that their tiles still
// hold, each once, in order. The list and its strings are from `allocator`.
@(require_results)
network_retrying :: proc(self: ^Network, allocator := context.temp_allocator) -> []string {
	sync.guard(&self.requests_mutex)
	retrying := make([dynamic]string, allocator)
	for &pending in self.requests.retrying {
		if !responder_is_cancelled(&pending.responder) && !slice.contains(retrying[:], pending.tile) {
			append(&retrying, strings.clone(pending.tile, allocator))
		}
	}
	slice.sort(retrying[:])
	return retrying[:]
}

// The tiles of the open requests, oldest first. The list and its strings are
// from `allocator`.
@(require_results)
network_open_requests :: proc(self: ^Network, allocator := context.temp_allocator) -> []string {
	sync.guard(&self.requests_mutex)
	open := make([dynamic]string, allocator)
	for i in 0 ..< queue.len(self.requests.open) {
		pending := queue.get_ptr(&self.requests.open, i)
		if !responder_is_cancelled(&pending.responder) {
			append(&open, strings.clone(pending.tile, allocator))
		}
	}
	return open[:]
}

// The tiles requested more than once, and how many times. The map and its keys
// are from `allocator`.
@(require_results)
network_requested_again :: proc(self: ^Network, allocator := context.temp_allocator) -> map[string]int {
	sync.guard(&self.requests_mutex)
	again := make(map[string]int, allocator)
	for tile, count in self.requests.made {
		if count > 1 {
			again[strings.clone(tile, allocator)] = count
		}
	}
	return again
}

// `File_Source_VTable.load` of a `Network`. Takes ownership of `responder`.
network_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
	self := container_of(file_source, Network, "file_source")
	allocator := self.arc.allocator
	responder := responder
	data, is_tile := resource.tile_data.?
	fmt.assertf(is_tile, "only tiles are requested")
	source := resource.url
	if slash := strings.index_byte(source, '/'); slash >= 0 {
		source = source[:slash]
	}
	// A tile that is still fresh, which the online file source holds
	// until it expires: never answered.
	if prior, ok := &resource.prior.?; ok {
		if expires, expiring := prior.caching.expires.?; expiring && expires > now() {
			responder_destroy(&responder)
			return
		}
	}
	tile := fmt.aprintf("%s/%d/%d/%d", source, data.z, data.x, data.y, allocator = allocator)
	sync.guard(&self.requests_mutex)
	if tile not_in self.requests.made {
		self.requests.made[strings.clone(tile, allocator)] = 0
	}
	self.requests.made[tile] += 1
	queue.push_back(&self.requests.open, Pending{tile = tile, responder = responder})
}

// `File_Source_VTable.can_request` of a `Network`.
network_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
	return true
}

// The view

// A vector source of 512-pixel tiles up to zoom 14 under a fill layer, and
// a raster source of 256-pixel tiles up to zoom 6, as the Liberty style
// draws its land and water at low zoom levels. Free it with `scene_destroy`.
Scene :: struct {
	run_loop:             Queue(struct {}), // Owned.
	thread_pool:          Task_Group, // Owned.
	network:              ^Network, // Strong.
	transform:            Transform, // Owned.
	vector:               mln_style.Source, // Owned.
	raster:               mln_style.Source, // Owned.
	fill_layers:          [dynamic]^Erased_Evaluated_Layer, // Owned; each is Strong.
	raster_layers:        [dynamic]^Erased_Evaluated_Layer, // Owned; each is Strong.
	vector_render_source: Render_Source, // Owned.
	raster_render_source: Render_Source, // Owned.
	store:                Tile_Store, // Owned.
	laid_out:             bool,
}

@(require_results)
scene_make :: proc(size: mln_style.Size) -> Scene {
	self: Scene
	self.run_loop = queue_make(struct {})
	{
		pool_ := pool()
		defer pool_destroy(&pool_)
		self.thread_pool = task_group_make(&pool_)
	}
	self.network = network_create()

	tileset :: proc(url: string, max_zoom: u8) -> mln_style.Partial_Tileset {
		tiles := make([dynamic]string)
		append(&tiles, strings.clone(url))
		return {tiles = tiles, max_zoom = max_zoom, allocator = context.allocator}
	}
	self.vector = ready(mln_style.tileset_vector_source("vector", nil, tileset("vector/{z}/{x}/{y}", 14)))
	self.raster = ready(mln_style.raster_source("raster", nil, tileset("raster/{z}/{x}/{y}", 6), 256))

	registry_ := registry()
	defer support.arc_release(registry_)
	fill, fill_err := mln_style.layer_make(registry_.style, "fill", "water", "vector")
	defer mln_style.layer_destroy(&fill)
	fmt.assertf(fill_err == nil, "a fill layer")
	mln_style.layer_set_source_layer(&fill, "water")
	self.fill_layers = make([dynamic]^Erased_Evaluated_Layer)
	evaluated_fill := evaluated_layer_registered(mln_style.layer_style_recover(mln_style.Fill, fill.style))
	append(&self.fill_layers, &evaluated_fill.erased_evaluated_layer)
	raster_layer, raster_err := mln_style.layer_make(registry_.style, "raster", "raster", "raster")
	defer mln_style.layer_destroy(&raster_layer)
	fmt.assertf(raster_err == nil, "a raster layer")
	self.raster_layers = make([dynamic]^Erased_Evaluated_Layer)
	evaluated_raster := evaluated_layer_registered(mln_style.layer_style_recover(mln_style.Raster, raster_layer.style))
	append(&self.raster_layers, &evaluated_raster.erased_evaluated_layer)

	self.transform = transform_make(.Height_Only)
	err := transform_resize(&self.transform, size)
	fmt.assertf(err == nil, "the view resizes")

	self.store = pool_store(&self.thread_pool)
	self.vector_render_source = create_render_source(&self.vector, &self.store)
	self.raster_render_source = create_render_source(&self.raster, &self.store)
	return self
}

scene_destroy :: proc(self: ^Scene) {
	queue_destroy(&self.run_loop)
	task_group_destroy(&self.thread_pool)
	support.arc_release(self.network)
	transform_destroy(&self.transform)
	mln_style.source_destroy(&self.vector)
	mln_style.source_destroy(&self.raster)
	layers_destroy(&self.fill_layers)
	layers_destroy(&self.raster_layers)
	render_source_destroy(&self.vector_render_source)
	render_source_destroy(&self.raster_render_source)
	tile_store_destroy(&self.store)
	self^ = {}
}

// The vector source's tiles and the raster source's. Borrowed: valid until the
// store changes.
@(require_results)
scene_pyramids :: proc(self: ^Scene) -> (pyramids: [2]^Source_Tiles) {
	sources := [2]^Render_Source{&self.vector_render_source, &self.raster_render_source}
	for source, i in sources {
		key, tiled := render_source_tiles(source)
		if tiled {
			pyramids[i] = &self.store.sources[key]
		}
		fmt.assertf(pyramids[i] != nil, "the source's tiles")
	}
	return pyramids
}

// A frame at `zoom` over `center`, north up.
scene_frame :: proc(self: ^Scene, zoom: f64, center: [2]f64) {
	scene_frame_rotated(self, zoom, center, 0.0)
}

// A frame at `zoom` over `center`, turned by `bearing` degrees: the
// sources update for the camera, then the network answers what is due,
// and the tile workers lay out what it answered.
scene_frame_rotated :: proc(self: ^Scene, zoom: f64, center: [2]f64, bearing: f64) {
	location, err := mln_style.lat_lng_make(center[0], center[1])
	fmt.assertf(err == nil, "%v is no location", center)
	transform_jump_to(&self.transform, &Camera_Options{center = location, zoom = zoom, bearing = bearing})
	file_source := file_source_retain(&self.network.file_source)
	parameters := tile_parameters(&self.transform.state, .Continuous, file_source)
	defer tile_parameters_destroy(&parameters)
	// The map's default.
	parameters.prefetch_zoom_delta = 4
	// The first frame lays the tiles out.
	relayout := !self.laid_out
	self.laid_out = true
	render_source_update(
		&self.vector_render_source,
		&self.store,
		mln_style.source_clone(&self.vector),
		self.fill_layers[:],
		true,
		relayout,
		&parameters,
	)
	render_source_update(
		&self.raster_render_source,
		&self.store,
		mln_style.source_clone(&self.raster),
		self.raster_layers[:],
		true,
		relayout,
		&parameters,
	)

	network_end_frame(self.network)
	// Until neither the tile workers nor the replies they sent have
	// anything left to do.
	for {
		task_group_wait(&self.thread_pool)
		unit: struct{}
		ran := queue_run_once(&self.run_loop, &unit)
		update(&self.store)
		work := false
		for source in scene_pyramids(self) {
			for &slot in source_tiles_slots(source) {
				work ||= tile_has_work(&slot.tile)
			}
		}
		if !ran && !work && tile_store_is_idle(&self.store) {
			break
		}
	}
}

// Whether every tile the view wants has loaded.
@(require_results)
scene_is_complete :: proc(self: ^Scene) -> bool {
	for pyramid in scene_pyramids(self) {
		if !source_tiles_is_loaded(pyramid) {
			return false
		}
	}
	return true
}

// Frames at `zoom` over `center` until the view is complete; the frames
// it took.
scene_frames_until_complete :: proc(self: ^Scene, zoom: f64, center: [2]f64) -> int {
	for frames in 1 ..= 500 {
		scene_frame(self, zoom, center)
		if scene_is_complete(self) {
			return frames
		}
	}
	fmt.panicf("the view didn't complete in 500 frames; open requests: %v", network_open_requests(self.network))
}

// The frames that the requests for the view's tiles take at most, in
// batches of `SLOTS`, with a batch to spare for the requests in flight
// when the camera stopped.
@(require_results)
scene_frames_needed :: proc(self: ^Scene) -> int {
	tiles := 0
	for source in scene_pyramids(self) {
		it := source_tiles_cover(source)
		for _ in source_tiles_cover_next(&it) {
			tiles += 1
		}
	}
	return (1 + (tiles + SLOTS - 1) / SLOTS) * LATENCY
}

// The vector source's tiles at zoom 14, the ideal zoom of a view at 14,
// that can't draw.
@(require_results)
scene_z14_holes :: proc(self: ^Scene) -> int {
	holes := 0
	it := source_tiles_cover(scene_pyramids(self)[0])
	for tile in source_tiles_cover_next(&it) {
		if tile.id.overscaled_z == 14 && !tile_is_renderable(tile) {
			holes += 1
		}
	}
	return holes
}

// The world copies that the vector source draws.
@(require_results)
scene_vector_wraps :: proc(self: ^Scene) -> []i16 {
	return wraps_of(scene_pyramids(self)[0])
}

// The world copies that `source` draws, each once, in order. Temp memory.
@(require_results)
wraps_of :: proc(source: ^Source_Tiles) -> []i16 {
	wraps := make([dynamic]i16, context.temp_allocator)
	it := source_tiles_rendered(source)
	for rendered in source_tiles_rendered_next(&it) {
		if !slice.contains(wraps[:], rendered.id.wrap) {
			append(&wraps, rendered.id.wrap)
		}
	}
	slice.sort(wraps[:])
	return wraps[:]
}

// Tests

// A pinch out from a loaded view at zoom 5.5 over Canada to the whole world,
// a frame at each of a few zoom levels, faster than the network answers.
// Each world copy of the vector tiles, and of the raster tiles, shows as
// soon as the network can answer their requests: the tiles of the zoom
// levels that the pinch passed stop loading rather than go first.
@(test)
source__tests__fast_camera__fast_zoom_out_loads_the_world_copies_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	scene := scene_make({1600, 900})
	defer scene_destroy(&scene)
	canada := [2]f64{58.3, -110.5}
	scene_frames_until_complete(&scene, 5.5, canada)

	Step :: struct {
		zoom:   f64,
		center: [2]f64,
	}
	steps := [?]Step{{4.5, {50.0, -111.0}}, {3.5, {40.0, -112.0}}, {2.5, {25.0, -113.0}}, {1.5, {10.0, -114.0}}}
	for step in steps {
		scene_frame(&scene, step.zoom, step.center)
	}
	open := network_open_requests(scene.network)
	frames := scene_frames_until_complete(&scene, 0.0, {0.0, -114.4})

	needed := scene_frames_needed(&scene)
	testing.expectf(
		t,
		frames <= needed,
		"the world took %v frames to load, its tiles' requests %v; requests open after the pinch: %v",
		frames,
		needed,
		open,
	)
	wraps := scene_vector_wraps(&scene)
	testing.expectf(t, slice.equal(wraps, []i16{-1, 0, 1}), "the view shows three world copies: %v", wraps)
}

// A fling at zoom 6 from Paris to Beijing, a tile a frame, faster than the
// network answers. The tiles the view passes stop loading once it has left
// them behind, and Beijing's load first.
@(test)
source__tests__fast_camera__fast_pan_loads_the_final_view_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	scene := scene_make({1600, 900})
	defer scene_destroy(&scene)
	paris, beijing := [2]f64{48.86, 2.35}, [2]f64{39.90, 116.40}
	scene_frames_until_complete(&scene, 6.0, paris)

	steps := 20
	for step in 1 ..< steps {
		f := f64(step) / f64(steps)
		scene_frame(&scene, 6.0, paris + (beijing - paris) * f)
	}
	open := network_open_requests(scene.network)
	frames := scene_frames_until_complete(&scene, 6.0, beijing)

	needed := scene_frames_needed(&scene)
	testing.expectf(
		t,
		frames <= needed,
		"Beijing took %v frames to load, its tiles' requests %v; requests open after the fling: %v",
		frames,
		needed,
		open,
	)
}

// From 0 at `seconds`: to 1, then between -1 and 1, each swing half a
// second, back to 0 after each second.
@(require_results)
swing :: proc(seconds: f64) -> f64 {
	return 4.0 * abs(support.rem_euclid(seconds - 0.25, 1.0) - 0.5) - 1.0
}

// A point of zoom 14's tiles, in tile coordinates.
@(require_results)
z14_point :: proc(x, y: f64) -> [2]f64 {
	tiles := f64(16384.0)
	latitude := math.to_degrees(libc.atan(libc.sinh(f64(math.PI) * (1.0 - 2.0 * y / tiles))))
	return {latitude, x / tiles * 360.0 - 180.0}
}

// A camera's zoom, center and bearing.
Camera :: struct {
	zoom:    f64,
	center:  [2]f64,
	bearing: f64,
}

// Three seconds of the camera swinging back and forth along `path`, its
// camera at a time in seconds, a frame at a time at 60 Hz,
// from a loaded view. A tile that the view needs only for moments, too
// short to load it, goes on loading after it leaves the view, so that each
// swing back finds it rather than fetching it again.
assert_swing_fetches_each_tile_once :: proc(t: ^testing.T, path: proc(seconds: f64) -> Camera) {
	defer support.run_thread_destructors()
	scene := scene_make({1024, 768})
	defer scene_destroy(&scene)
	first := path(0.0)
	for _ in 0 ..< 500 {
		scene_frame_rotated(&scene, first.zoom, first.center, first.bearing)
		if scene_is_complete(&scene) {
			break
		}
	}
	testing.expect(t, scene_is_complete(&scene), "the first view didn't complete")
	for frame in 1 ..= 180 {
		camera := path(f64(frame) / 60.0)
		scene_frame_rotated(&scene, camera.zoom, camera.center, camera.bearing)
	}
	again := network_requested_again(scene.network)
	testing.expectf(t, len(again) == 0, "the tiles requested again during the swings: %v", again)
}

// A turn between -90° and 90° around a point 0.23 of a tile south-east of a
// tile corner: the view reaches the column and the row of tiles two west
// and two north of that corner only near its widest, for a sixth of each
// swing.
@(test)
source__tests__fast_camera__turning_back_and_forth_fetches_each_tile_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_swing_fetches_each_tile_once(t, proc(seconds: f64) -> Camera {
		return {14.0, z14_point(2620.23, 6332.23), 90.0 * swing(seconds)}
	})
}

// A pan 0.65 of a tile east and west of a tile's center that zooms out
// from 14.9 to 14 at each end: the view's edges reach the next tiles only
// in the last eighth of each swing, as a pinch back and forth does.
@(test)
source__tests__fast_camera__panning_and_zooming_back_and_forth_fetches_each_tile_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_swing_fetches_each_tile_once(t, proc(seconds: f64) -> Camera {
		swing_ := swing(seconds)
		return {14.0 + 0.9 * (1.0 - abs(swing_)), z14_point(2620.5 + 0.65 * swing_, 6332.0), 0.0}
	})
}

// A pan at zoom 0 from a loaded view of one world to the next world copy
// east, then west. The frame that first shows a world copy draws it, from
// the tiles of the world that has loaded, and the network isn't asked for
// them again.
@(test)
source__tests__fast_camera__pan_to_a_new_world_copy_draws_it_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	// Half the world wide, so that the view starts inside one world copy.
	scene := scene_make({256, 256})
	defer scene_destroy(&scene)
	scene_frames_until_complete(&scene, 0.0, {0.0, 0.0})

	Case :: struct {
		longitude: f64,
		wraps:     [2]i16,
	}
	cases := [?]Case{{100.0, {0, 1}}, {-100.0, {-1, 0}}}
	for &c in cases {
		scene_frame(&scene, 0.0, {0.0, c.longitude})
		vector_wraps := scene_vector_wraps(&scene)
		testing.expectf(
			t,
			slice.equal(vector_wraps, c.wraps[:]),
			"the vector tiles' world copies at %v: %v",
			c.longitude,
			vector_wraps,
		)
		raster_wraps := wraps_of(scene_pyramids(&scene)[1])
		testing.expectf(
			t,
			slice.equal(raster_wraps, c.wraps[:]),
			"the raster tiles' world copies at %v: %v",
			c.longitude,
			raster_wraps,
		)
		testing.expect(t, scene_is_complete(&scene), "the copies' tiles laid out the data of the loaded ones")
	}
	again := network_requested_again(scene.network)
	testing.expectf(t, len(again) == 0, "%v", again)
}

// When multiple world copies of the same tile are visible simultaneously,
// the source fetches and lays out the canonical tile once and renders all
// visible world copies from that single tile.
@(test)
source__tests__fast_camera__two_world_copies_fetch_and_lay_out_once_and_render_both :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	scene := scene_make({1024, 256})
	defer scene_destroy(&scene)
	scene_frames_until_complete(&scene, 0.0, {0.0, 0.0})
	scene_frame(&scene, 0.0, {0.0, 0.0})

	vector := scene_pyramids(&scene)[0]
	wraps := scene_vector_wraps(&scene)
	testing.expectf(t, len(wraps) >= 2, "expected multiple world copies visible simultaneously, got %v", wraps)
	slots := 0
	for _ in source_tiles_slots(vector) {
		slots += 1
	}
	testing.expectf(t, slots == 1, "one canonical tile in the store: %v", slots)
	rendered := make([dynamic]int)
	defer delete(rendered)
	rendered_it := source_tiles_rendered(vector)
	for entry in source_tiles_rendered_next(&rendered_it) {
		append(&rendered, entry.slot)
	}
	testing.expectf(
		t,
		len(rendered) == len(wraps),
		"one rendered entry per visible world copy: %v != %v",
		len(rendered),
		len(wraps),
	)
	for slot in rendered {
		testing.expect(t, slot == rendered[0], "all world copies share the single canonical tile slot")
	}
	again := network_requested_again(scene.network)
	testing.expectf(t, len(again) == 0, "each canonical tile is fetched once: %v", again)
}

// A fly from far away into a view at zoom 14 whose tile requests fail, as
// a dropped connection fails every request in flight on it.
fly_into_failing_view :: proc(t: ^testing.T, scene: ^Scene, view: [2]f64) {
	scene_frames_until_complete(scene, 6.0, {40.0, 60.0})
	network_set_failing(scene.network, true)
	for _ in 0 ..< 12 {
		scene_frame(scene, 14.0, view)
	}
	network_set_failing(scene.network, false)
	testing.expect(t, scene_z14_holes(scene) > 0, "the failed requests left holes")
}

// A tile whose request failed waits, in the view, for the file source to
// ask again, and loads from that answer: its request stays open, and the
// network gets no new one.
@(test)
source__tests__fast_camera__a_failed_tile_in_view_loads_when_the_file_source_retries :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	scene := scene_make({1024, 768})
	defer scene_destroy(&scene)
	view := z14_point(8418.5, 5384.5)
	fly_into_failing_view(t, &scene, view)
	for _ in 0 ..< 30 {
		scene_frame(&scene, 14.0, view)
	}
	holes := scene_z14_holes(&scene)
	testing.expect(t, holes > 0, "nothing loads a failed tile but the file source's retry")
	failed, retrying := network_failed(scene.network), network_retrying(scene.network)
	testing.expectf(
		t,
		slice.equal(failed, retrying[:]),
		"every failed request stays open for the retry: %v != %v",
		failed,
		retrying,
	)

	network_retry_failed(scene.network)
	for _ in 0 ..< 30 {
		scene_frame(&scene, 14.0, view)
	}
	left := scene_z14_holes(&scene)
	testing.expectf(t, left == 0, "the retry filled the %v holes: %v are left", holes, left)
	again := network_requested_again(scene.network)
	testing.expectf(t, len(again) == 0, "the retry made no new requests: %v", again)
}

// A tile whose request failed and that left the view goes, rather than
// wait in the cache as if it were loading, whether or not it is next to
// the view: back in the view, it is requested anew, and loads without the
// file source's retry.
@(test)
source__tests__fast_camera__a_failed_tile_that_leaves_the_view_is_requested_again_on_its_return :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	scene := scene_make({1024, 768})
	defer scene_destroy(&scene)
	view := z14_point(8418.5, 5384.5)
	fly_into_failing_view(t, &scene, view)

	// Two and three quarter tiles east: the column the view leaves last is a
	// quarter of a tile from the new view, the others further.
	east := z14_point(8421.25, 5384.5)
	for _ in 0 ..< 30 {
		scene_frame(&scene, 14.0, east)
	}
	retrying := network_retrying(scene.network)
	for tile in network_failed(scene.network) {
		if !strings.has_prefix(tile, "vector/14/") {
			continue
		}
		testing.expectf(
			t,
			!slice.contains(retrying, tile),
			"the tiles that left the view stopped their retries: %v",
			retrying,
		)
	}

	for _ in 0 ..< 60 {
		scene_frame(&scene, 14.0, view)
	}
	holes := scene_z14_holes(&scene)
	testing.expectf(t, holes == 0, "the failed tiles loaded again: %v holes", holes)
	again := network_requested_again(scene.network)
	failed := network_failed(scene.network)
	for tile, count in again {
		testing.expectf(
			t,
			count == 2 && slice.contains(failed, tile),
			"only the failed tiles were requested again, once each: %v",
			again,
		)
	}
}

// A tile that leaves the view while it loads, and fails in the cache,
// is requested anew when the view comes back on the next frame, rather
// than wait for a retry that may never come.
@(test)
source__tests__fast_camera__a_tile_that_fails_in_the_cache_is_requested_again_on_its_return :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	scene := scene_make({1024, 768})
	defer scene_destroy(&scene)
	view := z14_point(8418.5, 5384.5)
	scene_frames_until_complete(&scene, 6.0, {40.0, 60.0})
	for _ in 0 ..< LATENCY - 1 {
		scene_frame(&scene, 14.0, view)
	}
	// The centre column, at x 8419 and loading first, leaves the view still
	// loading, next to the new one, and its answers fail as the frame ends.
	network_set_failing(scene.network, true)
	scene_frame(&scene, 14.0, z14_point(8417.4, 5384.5))
	network_set_failing(scene.network, false)
	parked := make([dynamic]string)
	defer delete(parked)
	for tile in network_failed(scene.network) {
		if strings.has_prefix(tile, "vector/14/8419/") {
			append(&parked, tile)
		}
	}
	testing.expect(t, len(parked) > 0, "the column that left failed in the cache")

	scene_frame(&scene, 14.0, view)
	again := network_requested_again(scene.network)
	for tile in parked {
		testing.expectf(t, tile in again, "requested anew: %v, %v", parked, again)
	}
}
