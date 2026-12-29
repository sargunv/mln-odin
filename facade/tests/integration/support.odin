#+test
package mln_facade_tests_integration

// The harness of these tests, directly over `mln_engine.Map` and
// `mln:builtins`. What goes wrong in a proc of the harness ends the test
// through `fmt.assertf`, so none takes the test's `t`.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
@(require) import image_diff "mln:tools/image_diff" // feature: sqlite-cache
import mln_wire "mln:wire"

@(private)
EMPTY_STYLE :: `{"version":8,"sources":{},"layers":[]}`

// Fixtures

// `testdata/`, the fixtures that these tests read, such as
// "test/fixtures/api/empty.json". A path in memory from `allocator`.
@(private, require_results)
fixtures_root :: proc(allocator := context.temp_allocator) -> string {
	return testkit.crate_file("", "testdata", allocator)
}

// The bytes of the fixture at `path`, relative to `fixtures_root`. Returns
// memory from `allocator`; free it with `delete`, or give it to
// `mln_wire.shared_bytes_create`.
@(private, require_results)
read_bytes :: proc(path: string, allocator := context.allocator) -> [dynamic]u8 {
	full, _ := os.join_path({fixtures_root(), path}, context.temp_allocator)
	data, err := os.read_entire_file(full, allocator)
	defer delete(data, allocator)
	fmt.assertf(err == nil, "%s: %s", full, os.error_string(err))
	return slice.clone_to_dynamic(data, allocator)
}

// The text of the fixture at `path`, in memory from `allocator`.
@(private, require_results)
read_file :: proc(path: string, allocator := context.temp_allocator) -> string {
	bytes_ := read_bytes(path, allocator)
	utf8_err, valid := support.utf8_validate(bytes_[:])
	if !valid {
		b := strings.builder_make(context.temp_allocator)
		support.utf8_error_format(&b, utf8_err)
		fmt.assertf(false, "%s: %s", path, strings.to_string(b))
	}
	return string(bytes_[:])
}

// The image of the fixture at `path`. Returns memory from `allocator`; free it
// with `mln_style.bitmap_image_destroy`.
@(private, require_results)
decode_image :: proc(path: string, allocator := context.allocator) -> mln_style.Premultiplied_Image {
	bytes_ := read_bytes(path)
	defer delete(bytes_)
	image, err := mln_engine.decode_image(bytes_[:], allocator)
	fmt.assertf(err == nil, "%s: %s", path, error_text(err))
	return image
}

// A response holding the fixture's bytes. Returns memory from `allocator`; free
// it with `mln_engine.response_destroy`.
@(private, require_results)
file_response :: proc(path: string, allocator := context.allocator) -> mln_engine.Response {
	return mln_engine.response_ok(mln_wire.shared_bytes_create(read_bytes(path, allocator), allocator), allocator)
}

// A response that the resource doesn't exist. Returns memory from `allocator`;
// free it with `mln_engine.response_destroy`.
@(private, require_results)
not_found :: proc(allocator := context.allocator) -> mln_engine.Response {
	return mln_engine.response_not_found("not found", allocator)
}

// Images

when mln_engine.FEATURE_SQLITE_CACHE {
	// How many pixels of `a` differ from those of `b`, an image of the same
	// size, by more than a small threshold, which antialiasing stays within.
	@(private, require_results)
	differing :: proc(a, b: ^mln_style.Premultiplied_Image) -> u64 {
		count, err := image_diff.differing_pixels(a.data[:], b.data[:], a.size.width, a.size.height, 0.1285, nil)
		fmt.assertf(err == nil, "the images can't be compared: %v", err)
		return count
	}
}

// Asserts that `actual` has the size and every pixel of `expected`.
@(private)
assert_same :: proc(actual, expected: ^mln_style.Premultiplied_Image, loc := #caller_location) {
	fmt.assertf(actual.size == expected.size, "%v != %v", actual.size, expected.size, loc = loc)
	differing := 0
	// The sizes are equal, and so the lengths are.
	for i := 0; i < min(len(actual.data), len(expected.data)); i += 4 {
		if !slice.equal(actual.data[i:][:4], expected.data[i:][:4]) {
			differing += 1
		}
	}
	fmt.assertf(differing == 0, "%d pixels differ", differing, loc = loc)
}

// The pixel at `x`, `y`.
@(private, require_results)
pixel :: proc(image: ^mln_style.Premultiplied_Image, x, y: u32) -> [4]u8 {
	offset := int(y) * mln_style.bitmap_image_stride(image) + int(x) * 4
	channels: [4]u8
	copy(channels[:], image.data[offset:][:4])
	return channels
}

// The pixel in the image's center.
@(private, require_results)
center_pixel :: proc(image: ^mln_style.Premultiplied_Image) -> [4]u8 {
	return pixel(image, image.size.width / 2, image.size.height / 2)
}

// A latitude and longitude that are valid.
@(private, require_results)
ll :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lon)
	fmt.assertf(err == nil, "a valid latitude and longitude: %s", error_text(err))
	return lat_lng
}

// Devices

// The device the tests render on: the backend that `MLN_RENDER_BACKEND`
// names (`webgpu`, `metal`, `vulkan`, `d3d12`, `gl` or `gl-desktop`), or
// without it the platform's default (nil). Returns memory from `allocator`; a
// map target takes it over.
@(private, require_results)
test_device :: proc(allocator := context.allocator) -> Maybe(mln_engine.Target_Device) {
	backend, options, some, env_err := mln_engine.backend_from_env()
	fmt.assertf(env_err == nil, "valid MLN_RENDER_BACKEND: %s", error_text(env_err))
	if !some {
		return nil
	}
	device, err := mln_engine.target_device_with_backend(backend, options, allocator)
	fmt.assertf(err == nil, "a device of MLN_RENDER_BACKEND's backend: %s", error_text(err))
	return device
}

// Whether this machine has the device that the tests render on (`test_device`), for the
// second line of every test that attaches a target:
// `if !testkit.require_device(t, has_device()) do return`. Only a machine without one
// skips the test: a device that fails otherwise fails it in `still_map_on`.
@(private, require_results)
has_device :: proc() -> bool {
	device: mln_engine.Target_Device
	backend, options, named, err := mln_engine.backend_from_env()
	if named {
		device, err = mln_engine.target_device_with_backend(backend, options)
	} else if err == nil {
		device, err = mln_engine.target_device_make(mln_engine.DEVICE_OPTIONS_DEFAULT)
	}
	if err != nil {
		return !testkit.device_missing(err.message)
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// Resource providers

// The requests that a provider served: each resource's kind and URL. Always
// behind its reference count, which the provider shares. Crosses threads.
@(private)
Requests :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// guarded by mutex. Owned, with the URLs, from `arc.allocator`.
	requests:  [dynamic]Served_Request,
}

// A resource's kind and URL.
@(private)
Served_Request :: struct {
	kind: mln_engine.Kind,
	url:  string,
}

// Frees the list, once its last reference goes.
@(private = "file")
requests_destroy :: proc(self: ^Requests) {
	for request in self.requests {
		delete(request.url, self.allocator)
	}
	delete(self.requests)
}

// No requests yet. Returns memory from `allocator`, which a provider's threads
// also use; release it with `support.arc_release`.
@(private, require_results)
requests_create :: proc(allocator := context.allocator) -> ^Requests {
	return support.arc_create(
		Requests{requests = make([dynamic]Served_Request, allocator)},
		requests_destroy,
		allocator,
	)
}

// Copies the kind and URL of `resource`.
@(private)
requests_push :: proc(self: ^Requests, resource: ^mln_engine.Resource) {
	sync.mutex_guard(&self.mutex)
	append(&self.requests, Served_Request{resource.kind, strings.clone(resource.url, self.allocator)})
}

// A copy of the requests, the URLs included, all in `allocator`.
@(private, require_results)
requests_all :: proc(self: ^Requests, allocator := context.temp_allocator) -> []Served_Request {
	sync.mutex_guard(&self.mutex)
	all := make([dynamic]Served_Request, 0, len(self.requests), allocator)
	for request in self.requests {
		append(&all, Served_Request{request.kind, strings.clone(request.url, allocator)})
	}
	return all[:]
}

// The URLs of the requests of `kind`: copies, all in `allocator`.
@(private, require_results)
requests_urls :: proc(self: ^Requests, kind: mln_engine.Kind, allocator := context.temp_allocator) -> []string {
	sync.mutex_guard(&self.mutex)
	urls := make([dynamic]string, allocator)
	for request in self.requests {
		if request.kind == kind {
			append(&urls, strings.clone(request.url, allocator))
		}
	}
	return urls[:]
}

@(private, require_results)
requests_count :: proc(self: ^Requests, kind: mln_engine.Kind) -> int {
	sync.mutex_guard(&self.mutex)
	count := 0
	for request in self.requests {
		if request.kind == kind {
			count += 1
		}
	}
	return count
}

@(private, require_results)
requests_len :: proc(self: ^Requests) -> int {
	sync.mutex_guard(&self.mutex)
	return len(self.requests)
}

@(private)
requests_clear :: proc(self: ^Requests) {
	sync.mutex_guard(&self.mutex)
	for request in self.requests {
		delete(request.url, self.allocator)
	}
	clear(&self.requests)
}

// Serves every request of `context_` with what `answer` makes of its
// resource, and records it.
//
// Takes ownership of `answer`, whose response the request takes over, and which
// runs on the context's threads, on several at once. Returns memory from
// `allocator`, which those threads also use; release it with `support.arc_release`,
// also when the test doesn't read it.
@(private, require_results)
serve :: proc(
	context_: ^mln_rs.Context,
	answer: support.Closure(proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response),
	allocator := context.allocator,
) -> ^Requests {
	requests := requests_create(allocator)
	log := support.arc_clone(requests)
	closure := support.closure_create(
		Serve_Env{log = log, answer = answer},
		serve_env_request,
		serve_env_destroy,
		allocator,
	)
	mln_engine.context_set_resource_provider(context_, mln_engine.resource_provider_from_closure(closure, allocator))
	return requests
}

// What `serve`'s provider captures.
@(private = "file")
Serve_Env :: struct {
	log:    ^Requests, // Strong.
	answer: support.Closure(proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response), // Owned.
}

@(private = "file")
serve_env_destroy :: proc(self: ^Serve_Env) {
	support.arc_release(self.log)
	support.closure_destroy(&self.answer)
}

// The closure that `serve` makes. Takes ownership of `request`.
@(private = "file")
serve_env_request :: proc(env: rawptr, request: mln_rs.Resource_Request) {
	self := (^Serve_Env)(env)
	request := request
	requests_push(self.log, &request.resource)
	response := self.answer.call(self.answer.env, &request.resource)
	_ = mln_engine.resource_request_respond(request, response)
}

// Warnings

// The lines that `warnings` returns.
@(private = "file")
recorded_warnings: struct {
	mutex: sync.Mutex,
	// guarded by mutex. Owned, with its lines, from
	// `support.process_allocator()`.
	lines: [dynamic]string,
}

@(private = "file")
warnings_install: sync.Once

// The test binary's subscriber, which `warnings` installs for the process.
@(private = "file", rodata)
warnings_subscriber := support.Subscriber {
	event = warnings_on_event,
}

// Records the event's line when it is a warning or an error.
@(private = "file")
warnings_on_event :: proc(data: rawptr, event: ^support.Event) {
	if event.level >= .Warn {
		b := strings.builder_make(support.process_allocator())
		support.event_write_line(&b, event^)
		sync.mutex_guard(&recorded_warnings.mutex)
		append(&recorded_warnings.lines, strings.to_string(b))
	}
}

// The warnings logged so far in the test's process, from any thread, each
// its message followed by ` name=value` for each of its fields; the first
// call makes the test binary's subscriber record them. Copies, all in
// `allocator`.
@(private)
warnings :: proc(allocator := context.temp_allocator) -> []string {
	sync.once_do(&warnings_install, proc() {
		recorded_warnings.lines = make([dynamic]string, support.process_allocator())
		fmt.assertf(support.log_set_global(&warnings_subscriber), "the test has no other subscriber")
	})
	sync.mutex_guard(&recorded_warnings.mutex)
	return owned_strings(recorded_warnings.lines[:], allocator)[:]
}

// Maps

// How far a continuous test map's held frame clock moves on after a frame
// that animates.
@(private)
FRAME :: 16 * time.Millisecond

// How `still_map_make` makes its map.
//
// Start from `still_options_default`; the zero value has no size. Its strings
// and lists come from one allocator, which `still_options_destroy` takes.
@(private)
Still_Options :: struct {
	size:            mln_style.Size,
	pixel_ratio:     f32,
	mode:            mln_engine.Map_Mode,
	registry:        ^mln_engine.Registry, // Strong; nil: None.
	context_options: mln_rs.Context_Options, // Owned.
	// Edits the map's options before it is made.
	map_:            mln_rs.Map_Options `debug:"map"`, // Owned.
}

// A static 256 by 256 map at pixel ratio 1. Owns no memory.
@(private, require_results)
still_options_default :: proc() -> Still_Options {
	// The fonts of the machine would make the images differ between
	// machines: the fixtures' glyphs have every label's.
	map_options := mln_engine.MAP_OPTIONS_DEFAULT
	map_options.system_fonts = false
	map_options.local_ideographs = false
	return {size = {256, 256}, pixel_ratio = 1.0, mode = .Static, map_ = map_options}
}

// Releases the registry and frees the options, made in `allocator`.
@(private)
still_options_destroy :: proc(self: ^Still_Options, allocator := context.allocator) {
	support.arc_release(self.registry)
	mln_engine.context_options_destroy(&self.context_options, allocator)
	mln_engine.map_options_destroy(&self.map_, allocator)
	self^ = {}
}

// A `Context`, a `Map` on it, and an attached offscreen target, with all
// `Map_Event`s recorded. Continuous maps hold their frame clock so fades and
// transitions step deterministically instead of spinning on the wall clock.
//
// A movable value; free it with `still_map_destroy`.
@(private)
Still_Map :: struct {
	map_:      mln_rs.Map `debug:"map"`, // Owned.
	context_:  mln_rs.Context `debug:"context"`, // Owned.
	events:    [dynamic]mln_engine.Map_Event, // Owned, as are the events.
	woken:     ^Still_Map_Woken, // Strong.
	clock:     Maybe(time.Tick),
	allocator: runtime.Allocator, // Of the map, the context and the events.
}

// Whether the map's waker or the test's (`still_map_waker`) woke the test since
// it last waited. The wakers hold references too. Crosses threads.
@(private)
Still_Map_Woken :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	flag:      bool, // guarded by mutex
	condvar:   sync.Cond,
}

// The map goes first, then the context, with its resource provider, and then
// the events and the wake.
@(private)
still_map_destroy :: proc(self: ^Still_Map) {
	mln_engine.map_destroy(&self.map_)
	if self.context_.inner != nil {
		// A request that a test's provider still holds keeps the context's
		// hooks, and they the provider that holds it: without this, the cycle
		// leaks.
		mln_engine.context_clear_resource_provider(&self.context_)
	}
	mln_engine.context_destroy(&self.context_)
	support.destroy_list(&self.events, mln_engine.map_event_destroy, self.allocator)
	support.arc_release(self.woken)
	self^ = {}
}

// A static 256 by 256 map at pixel ratio 1, as `still_map_make` makes.
@(private, require_results)
still_map_still :: proc(allocator := context.allocator) -> Still_Map {
	return still_map_make(still_options_default(), allocator)
}

// A continuous 256 by 256 map at pixel ratio 1, as `still_map_make` makes.
@(private, require_results)
still_map_continuous :: proc(allocator := context.allocator) -> Still_Map {
	options := still_options_default()
	options.mode = .Continuous
	return still_map_make(options, allocator)
}

// Takes ownership of `options`, whose memory comes from `allocator`. Returns
// memory from `allocator`, which the context's threads also use; free it with
// `still_map_destroy`.
@(private, require_results)
still_map_make :: proc(options: Still_Options, allocator := context.allocator) -> Still_Map {
	options := options
	context_: mln_rs.Context
	err: mln_rs.Error
	if options.registry != nil {
		context_, err = mln_engine.context_with_registry(
			&options.context_options,
			support.arc_clone(options.registry),
			allocator,
		)
	} else {
		context_, err = mln_rs.context_(&options.context_options, allocator)
	}
	fmt.assertf(err == nil, "a context: %s", error_text(err))
	return still_map_on(context_, options, allocator)
}

// A map as `still_map_make` makes, on `context_`, which may serve its
// resources already. Takes ownership of `context_` too.
@(private, require_results)
still_map_on :: proc(context_: mln_rs.Context, options: Still_Options, allocator := context.allocator) -> Still_Map {
	context_, options := context_, options
	defer still_options_destroy(&options, allocator)
	map_options := options.map_
	options.map_ = {}
	map_options.size = options.size
	map_options.scale_factor = f64(options.pixel_ratio)
	map_options.map_mode = options.mode
	map_, map_err := mln_engine.context_create_map(&context_, map_options, allocator)
	fmt.assertf(map_err == nil, "a map: %s", error_text(map_err))
	woken := support.arc_create(Still_Map_Woken{}, allocator)
	mln_engine.map_set_waker(&map_, waker_of(woken))
	clock: Maybe(time.Tick)
	if options.mode == .Continuous {
		now := mln_style.clock_now(nil)
		frame_clock := mln_engine.map_frame_clock(&map_)
		defer mln_engine.transform_frame_clock_destroy(&frame_clock)
		mln_engine.transform_frame_clock_hold(&frame_clock, now)
		clock = now
	}
	target := mln_engine.Map_Target_Offscreen {
		size   = options.size,
		device = test_device(allocator),
	}
	target_err := mln_engine.map_set_target(&map_, target)
	fmt.assertf(target_err == nil, "the target attaches: %s", error_text(target_err))
	return {
		map_ = map_,
		context_ = context_,
		events = make([dynamic]mln_engine.Map_Event, allocator),
		woken = woken,
		clock = clock,
		allocator = allocator,
	}
}

// Pumps pending resource/worker events into the map and records them.
@(private)
still_map_pump :: proc(self: ^Still_Map) {
	mln_engine.map_process_events(&self.map_)
	events := mln_engine.map_drain_events(&self.map_, self.allocator)
	defer delete(events, self.allocator)
	append(&self.events, ..events)
}

// A wake that ends a wait for the map's waker, for the test's own
// threads that the map's progress waits on, such as its resource
// provider's. A new strong reference; release it with `support.arc_release`.
@(private, require_results)
still_map_waker :: proc(self: ^Still_Map) -> ^mln_engine.Event_Queue_Waker {
	return waker_of(self.woken)
}

// Waits for the map's waker if no event or update is already pending,
// then pumps.
@(private)
still_map_wait_wake :: proc(self: ^Still_Map) {
	if !mln_engine.map_has_pending_update(&self.map_) {
		still_map_wait_woken(self)
	}
	still_map_pump(self)
}

// Waits for a wake (`still_map_waker`'s or the map's) if no event is already
// pending.
@(private)
still_map_wait_woken :: proc(self: ^Still_Map) {
	woken := self.woken
	sync.mutex_guard(&woken.mutex)
	if !woken.flag && !mln_engine.map_has_reports(&self.map_) {
		sync.cond_wait(&woken.condvar, &woken.mutex)
	}
	woken.flag = false
}

// Moves a continuous map's held frame clock on by `duration`, and asks the
// map to repaint at the new time.
@(private)
still_map_advance :: proc(self: ^Still_Map, duration: time.Duration) {
	clock, ok := &self.clock.?
	fmt.assertf(ok, "a continuous map holds its clock")
	clock^ = time.tick_add(clock^, duration)
	frame_clock := mln_engine.map_frame_clock(&self.map_)
	defer mln_engine.transform_frame_clock_destroy(&frame_clock)
	mln_engine.transform_frame_clock_hold(&frame_clock, clock^)
	expect_ok(mln_engine.map_request_repaint(&self.map_))
}

// Loads the style from JSON text, and pumps its events.
@(private)
still_map_load_json :: proc(self: ^Still_Map, json_: string, loc := #caller_location) {
	if err := mln_engine.map_set_style_json(&self.map_, json_); err != nil {
		fmt.assertf(false, "valid style JSON: %s", mln_style.style_load_error_message(err), loc = loc)
	}
	still_map_pump(self)
}

// Loads the style from `url`, waiting until it finishes loading.
@(private)
still_map_load_url :: proc(self: ^Still_Map, url: string, loc := #caller_location) {
	start := len(self.events)
	mln_engine.map_set_style_url(&self.map_, url)
	for {
		still_map_pump(self)
		for &event in self.events[start:] {
			#partial switch &e in event {
			case mln_engine.Map_Event_Style_Loaded:
				return
			case mln_engine.Map_Event_Loading_Failed:
				message := mln_style.style_load_error_message(e.error)
				fmt.assertf(false, "style url %s failed: %s", url, message, loc = loc)
			case:
			}
		}
		still_map_wait_woken(self)
	}
}

// Jumps the camera to `camera`.
@(private)
still_map_jump :: proc(self: ^Still_Map, camera: mln_engine.Camera_Options, loc := #caller_location) {
	camera := camera
	mln_engine.map_jump_to(&self.map_, &camera)
	still_map_pump(self)
}

// A still image of the static or tile map, once it has loaded what it
// needs, or why it failed. The image is from `allocator`: free it with
// `mln_style.bitmap_image_destroy`; the error lives in temp memory.
@(private, require_results)
still_map_try_render :: proc(
	self: ^Still_Map,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_rs.Error,
) {
	image, err = mln_engine.map_render_still(&self.map_, allocator)
	still_map_pump(self)
	return image, err
}

// A still image of the static or tile map. Returns memory from `allocator`;
// free it with `mln_style.bitmap_image_destroy`.
@(private, require_results)
still_map_render :: proc(
	self: ^Still_Map,
	allocator := context.allocator,
	loc := #caller_location,
) -> mln_style.Premultiplied_Image {
	image, err := still_map_try_render(self, allocator)
	fmt.assertf(err == nil, "a still image: %s", error_text(err), loc = loc)
	return image
}

// The pixels of the frame rendered last. Returns memory from `allocator`; free
// it with `mln_style.bitmap_image_destroy`.
@(private, require_results)
still_map_image :: proc(
	self: ^Still_Map,
	allocator := context.allocator,
	loc := #caller_location,
) -> mln_style.Premultiplied_Image {
	image, err := mln_engine.map_read_pixels(&self.map_, allocator)
	fmt.assertf(err == nil, "read pixels: %s", error_text(err), loc = loc)
	return image
}

// Demands a frame of a continuous map in `mode`. Free the result, whose memory
// is the map's allocator's, with `mln_engine.frame_result_destroy`, or an
// ignored one with `frame_result_destroy`.
@(private, require_results)
still_map_frame_with :: proc(
	self: ^Still_Map,
	mode: mln_engine.Demand_Mode,
	loc := #caller_location,
) -> mln_engine.Frame_Result {
	still_map_pump(self)
	result, err := mln_engine.map_render(&self.map_, mode)
	fmt.assertf(err == nil, "render frame: %s", error_text(err), loc = loc)
	still_map_pump(self)
	return result
}

// A frame of a continuous map, drawn even if nothing changed. Free the result
// as `still_map_frame_with`'s.
@(private, require_results)
still_map_frame :: proc(self: ^Still_Map, loc := #caller_location) -> mln_engine.Frame_Result {
	return still_map_frame_with(self, .Force, loc)
}

// The status reported for the frame of `result`: a copy, which the caller frees
// with `mln_engine.render_frame_status_destroy`.
@(private, require_results)
still_map_frame_status :: proc(
	self: ^Still_Map,
	result: ^mln_engine.Frame_Result,
	loc := #caller_location,
) -> mln_engine.Render_Frame_Status {
	still_map_pump(self)
	drawn := result.frame_generation
	fmt.assertf(drawn > 0, "the frame didn't render", loc = loc)
	#reverse for &event in self.events {
		status, ok := &event.(mln_engine.Render_Frame_Status)
		if ok && status.rendering_stats.rendering_stats.num_frames == drawn {
			return mln_engine.render_frame_status_clone(status)
		}
	}
	fmt.assertf(false, "the frame's RenderFrameFinished event", loc = loc)
	return {}
}

// Draws frames of a continuous map until one shows everything loaded with
// nothing left to animate, advancing a held clock by `FRAME` after each
// animating frame. Free the last frame's result as `still_map_frame_with`'s.
@(private, require_results)
still_map_settle :: proc(self: ^Still_Map, loc := #caller_location) -> mln_engine.Frame_Result {
	return still_map_settle_from(self, .If_Changed, loc)
}

// `still_map_settle`, starting with a frame drawn even if nothing
// changed.
@(private, require_results)
still_map_settle_forced :: proc(self: ^Still_Map, loc := #caller_location) -> mln_engine.Frame_Result {
	return still_map_settle_from(self, .Force, loc)
}

@(private = "file", require_results)
still_map_settle_from :: proc(
	self: ^Still_Map,
	mode: mln_engine.Demand_Mode,
	loc := #caller_location,
) -> mln_engine.Frame_Result {
	mode := mode
	for {
		still_map_pump(self)
		result, err := mln_engine.map_render(&self.map_, mode)
		fmt.assertf(err == nil, "render frame: %s", error_text(err), loc = loc)
		still_map_pump(self)
		if result.disposition == .Rendered {
			if result.mode == .Full && !result.needs_repaint && !mln_engine.map_has_pending_update(&self.map_) {
				return result
			}
			if result.needs_repaint && self.clock != nil {
				still_map_advance(self, FRAME)
				mode = .If_Changed
				mln_engine.frame_result_destroy(&result)
				continue
			}
			if mln_engine.map_has_pending_update(&self.map_) {
				mode = .If_Changed
				mln_engine.frame_result_destroy(&result)
				continue
			}
		}
		mode = .If_Changed
		still_map_wait_wake(self)
		mln_engine.frame_result_destroy(&result)
	}
}

// Destroys a frame's result that a test ignores:
// `frame_result_destroy(still_map_settle(&still))`. Takes ownership of
// `result`.
@(private)
frame_result_destroy :: proc(result: mln_engine.Frame_Result) {
	result := result
	mln_engine.frame_result_destroy(&result)
}

// The features drawn in `geometry` in the last frame. The caller owns the list,
// in memory from `allocator`, and its features: free both with
// `tile_features_destroy`.
@(private, require_results)
still_map_query :: proc(
	self: ^Still_Map,
	geometry: ^mln_rs.Rendered_Query_Geometry,
	options: ^mln_rs.Rendered_Query_Options,
	allocator := context.allocator,
	loc := #caller_location,
) -> [dynamic]mln_engine.Tile_Feature {
	features, err := mln_engine.map_query_rendered_features(&self.map_, geometry, options, allocator)
	fmt.assertf(err == nil, "rendered query: %s", error_text(err), loc = loc)
	return features
}

// The features drawn at `x`, `y` in the last frame. Free them as
// `still_map_query`'s.
@(private, require_results)
still_map_query_point :: proc(
	self: ^Still_Map,
	x, y: f64,
	options: ^mln_rs.Rendered_Query_Options,
	allocator := context.allocator,
	loc := #caller_location,
) -> [dynamic]mln_engine.Tile_Feature {
	geometry: mln_rs.Rendered_Query_Geometry = mln_engine.Screen_Coordinate{x, y}
	return still_map_query(self, &geometry, options, allocator, loc)
}

// The features of the source `source_id` in its loaded tiles. Free them as
// `still_map_query`'s.
@(private, require_results)
still_map_query_source :: proc(
	self: ^Still_Map,
	source_id: string,
	options: ^mln_rs.Source_Query_Options,
	allocator := context.allocator,
	loc := #caller_location,
) -> [dynamic]mln_engine.Tile_Feature {
	features, err := mln_engine.map_query_source_features(&self.map_, source_id, options, allocator)
	fmt.assertf(err == nil, "source query: %s", error_text(err), loc = loc)
	return features
}

// Frees the features that a query returns, and their list.
@(private)
tile_features_destroy :: proc(features: ^[dynamic]mln_engine.Tile_Feature) {
	support.destroy_all(features[:], mln_engine.tile_feature_destroy)
	delete(features^)
	features^ = {}
}

// A filter parsed from JSON against the map's registry. Returns memory from
// `allocator`; free it with `mln_style.filter_destroy`, or give it to a query's
// options.
@(private, require_results)
still_map_filter :: proc(self: ^Still_Map, json_: string, allocator := context.allocator) -> mln_style.Filter {
	value, json_err := serde_json.from_str(json_)
	if json_err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, json_err)
		fmt.assertf(false, "filter JSON: %s", strings.to_string(b))
	}
	defer serde_json.value_destroy(&value)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	convertible := mln_style.convertible_from_t(&value)
	functions := mln_engine.registry_functions(self.map_.registry)
	filter, ok := mln_style.convert_filter(&convertible, functions, &error, allocator)
	fmt.assertf(ok, "filter: %s", error.message)
	return filter
}

// A wake that sets `woken`'s flag and wakes its waiters. Borrows `woken` and
// takes a reference of its own. Returns a new strong reference; release it with
// `support.arc_release`.
@(private = "file", require_results)
waker_of :: proc(woken: ^Still_Map_Woken) -> ^mln_engine.Event_Queue_Waker {
	return support.arc_closure_create(support.arc_clone(woken), proc(env: rawptr) {
			woken := (^^Still_Map_Woken)(env)^
			sync.mutex_lock(&woken.mutex)
			woken.flag = true
			sync.mutex_unlock(&woken.mutex)
			sync.cond_broadcast(&woken.condvar)
		}, proc(env: ^^Still_Map_Woken) {
			support.arc_release(env^)
		}, woken.arc.allocator)
}

when mln_engine.FEATURE_SQLITE_CACHE {
	// Waits for the next value from `receiver`, which the caller owns.
	@(private)
	recv :: proc(receiver: support.Receiver($T), loc := #caller_location) -> T {
		value, ok := support.receiver_recv(receiver)
		fmt.assertf(ok, "a sender sends", loc = loc)
		return value
	}
}

// Helpers

// The text of `err`, "" for nil. In temp memory.
@(private = "file", require_results)
error_text :: proc(err: mln_style.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return strings.to_string(b)
}

// Ends the test with the error's text unless `err` is nil.
@(private)
expect_ok :: proc {
	expect_ok_error,
	expect_ok_style_load_error,
	expect_ok_register_error,
}

@(private = "file")
expect_ok_error :: proc(err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		fmt.assertf(false, "called `unwrap()` on an error: %s", error_text(err), loc = loc)
	}
}

@(private = "file")
expect_ok_style_load_error :: proc(err: mln_style.Style_Load_Error, loc := #caller_location) {
	if err != nil {
		message := mln_style.style_load_error_message(err)
		fmt.assertf(false, "called `unwrap()` on an error: %s", message, loc = loc)
	}
}

@(private = "file")
expect_ok_register_error :: proc(err: mln_style.Register_Error, loc := #caller_location) {
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&b, err)
		fmt.assertf(false, "called `unwrap()` on an error: %s", strings.to_string(b), loc = loc)
	}
}

// Destroys an image that a test ignores:
// `image_destroy(still_map_render(&map_))`. Takes ownership of `image`.
@(private)
image_destroy :: proc(image: mln_style.Premultiplied_Image) {
	image := image
	mln_style.bitmap_image_destroy(&image)
}

// The center pixel of a new still image.
@(private, require_results)
still_map_render_center :: proc(self: ^Still_Map, loc := #caller_location) -> [4]u8 {
	image := still_map_render(self, loc = loc)
	defer mln_style.bitmap_image_destroy(&image)
	return center_pixel(&image)
}

// The center pixel of the frame rendered last.
@(private, require_results)
still_map_image_center :: proc(self: ^Still_Map, loc := #caller_location) -> [4]u8 {
	image := still_map_image(self, loc = loc)
	defer mln_style.bitmap_image_destroy(&image)
	return center_pixel(&image)
}

// A style image of `size` at pixel ratio 1, every pixel `color`. Returns memory
// from `allocator`; free it with `mln_style.style_image_destroy`, or give it to
// a style.
@(private, require_results)
plain_style_image :: proc(
	id: string,
	size: mln_style.Size,
	color: [4]u8,
	allocator := context.allocator,
	loc := #caller_location,
) -> mln_style.Style_Image {
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, size, allocator)
	for &channel, i in pixels.data {
		channel = color[i % 4]
	}
	image, err := mln_style.style_image_make(
		strings.clone(id, allocator),
		pixels,
		1.0,
		false,
		nil,
		nil,
		nil,
		nil,
		nil,
		allocator,
	)
	expect_ok(err, loc)
	return image
}

// Answers every request with `data`, for `serve`:
// `serve(&map_.context_, serving(data))`. Takes ownership of `data`, a strong
// reference. Returns memory from `allocator`.
@(private, require_results)
serving :: proc(
	data: mln_engine.Data,
	allocator := context.allocator,
) -> support.Closure(proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response) {
	return support.closure_create(data, proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			return mln_engine.response_ok(support.arc_clone((^mln_engine.Data)(env)^))
		}, proc(env: ^mln_engine.Data) {
			support.arc_release(env^)
		}, allocator)
}

// Copies of `items`, all in `allocator`.
@(private, require_results)
owned_strings :: proc(items: []string, allocator := context.allocator) -> [dynamic]string {
	list := make([dynamic]string, 0, len(items), allocator)
	for item in items {
		append(&list, strings.clone(item, allocator))
	}
	return list
}

// A feature state in which each of `keys` is true. Returns memory from
// `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private, require_results)
feature_state_of :: proc(keys: []string, allocator := context.allocator) -> mln_rs.Feature_State {
	state := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
			delete(key^)
		}, proc(value: ^mln_style.Feature_Value) {
			mln_style.feature_value_destroy(value)
		}, allocator = allocator)
	for key in keys {
		mln_style.sorted_map_insert(&state, strings.clone(key, allocator), mln_style.Feature_Value(true))
	}
	return state
}

// `value` in the shortest digits that read back as it, for the tests' JSON. In
// temp memory.
@(private, require_results)
number :: proc(value: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&b, value)
	return strings.to_string(b)
}

// Tests of the harness: the tests that use it pass as well with a check of it
// that always holds.

// The target of what the tests of the harness log.
@(private)
LOG_TARGET_TEST :: "mln_rs::integration"

// The environment variable that tells a child run which case to fail.
@(private = "file")
CASE_ENV :: "MLN_PORT_CASE"

// The case that this child run is to fail (`expect_child_fails`), "" in the
// test's own process. In temp memory.
@(private, require_results)
child_case :: proc() -> string {
	return os.get_env(CASE_ENV, context.temp_allocator) if testkit.in_child_run() else ""
}

// Reruns the test `name` in a child process, whose `child_case` is `case_`: it
// must fail, and print `message`.
@(private)
expect_child_fails :: proc(t: ^testing.T, name, case_, message: string, loc := #caller_location) {
	if !testkit.require_service(t, testkit.HAS_THREAD_END, "the message of a panic", loc) {
		return
	}
	run, ok := testkit.child_run(t, {name}, {fmt.tprintf("%s=%s", CASE_ENV, case_)}, loc)
	if !ok {
		return
	}
	testing.expectf(t, !run.exited || run.exit_code != 0, "%s passed:\n%s", case_, run.output, loc = loc)
	testing.expectf(t, strings.contains(run.output, message), "%s printed:\n%s", case_, run.output, loc = loc)
}

// An image of `size`, every pixel `color`. Free it with
// `mln_style.bitmap_image_destroy`.
@(private, require_results)
plain_image :: proc(size: mln_style.Size, color: [4]u8) -> mln_style.Premultiplied_Image {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, size)
	for &channel, i in image.data {
		channel = color[i % 4]
	}
	return image
}

@(test)
port__support__images_are_the_same_only_with_one_size_and_no_pixel_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := plain_image({4, 2}, {10, 20, 30, 255})
	defer mln_style.bitmap_image_destroy(&a)
	b := plain_image({4, 2}, {10, 20, 30, 255})
	defer mln_style.bitmap_image_destroy(&b)
	switch child_case() {
	case "pixel":
		b.data[7] = 254
	case "size":
		b.size = {2, 4}
	case "":
		expect_child_fails(t, #procedure, "pixel", "1 pixels differ")
		expect_child_fails(t, #procedure, "size", "!=")
	}
	assert_same(&a, &b)

	// The pixel at 3, 1, not at 1, 3.
	copy(a.data[(1 * 4 + 3) * 4:], []u8{1, 2, 3, 4})
	testing.expect_value(t, pixel(&a, 3, 1), [4]u8{1, 2, 3, 4})
	testing.expect_value(t, center_pixel(&a), [4]u8{10, 20, 30, 255})
}

when mln_engine.FEATURE_SQLITE_CACHE {
	@(test)
	port__support__differing_counts_the_pixels_apart_by_more_than_the_threshold :: proc(t: ^testing.T) {
		testkit.begin(t)
		white := plain_image({16, 16}, {255, 255, 255, 255})
		defer mln_style.bitmap_image_destroy(&white)
		near := plain_image({16, 16}, {250, 250, 250, 255})
		defer mln_style.bitmap_image_destroy(&near)
		black := plain_image({16, 16}, {0, 0, 0, 255})
		defer mln_style.bitmap_image_destroy(&black)
		testing.expect_value(t, differing(&white, &near), 0)
		testing.expect_value(t, differing(&white, &black), 256)
	}
}

@(test)
port__support__requests_are_recorded_with_their_kinds_and_urls :: proc(t: ^testing.T) {
	testkit.begin(t)
	requests := requests_create()
	defer support.arc_release(requests)
	handle := support.arc_clone(requests)
	defer support.arc_release(handle)
	push :: proc(requests: ^Requests, kind: mln_engine.Kind, url: string) {
		resource := mln_engine.Resource {
			kind = kind,
			url  = url,
		}
		requests_push(requests, &resource)
	}
	push(handle, .Tile, "a")
	push(handle, .Glyphs, "b")
	push(handle, .Tile, "c")
	testing.expect_value(t, requests_len(requests), 3)
	testing.expect_value(t, requests_count(requests, .Tile), 2)
	testing.expect_value(t, requests_count(requests, .Image), 0)
	urls := requests_urls(requests, .Tile)
	testing.expectf(t, slice.equal(urls, []string{"a", "c"}), "%v", urls)
	all := requests_all(requests)
	testing.expectf(t, slice.equal(all, []Served_Request{{.Tile, "a"}, {.Glyphs, "b"}, {.Tile, "c"}}), "%v", all)
	requests_clear(requests)
	testing.expect_value(t, requests_len(handle), 0)
}

@(test)
port__support__warnings_are_the_warnings_and_errors_alone_with_their_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	warnings()
	for level in support.Level {
		support.log_event(
			level,
			LOG_TARGET_TEST,
			"port-warnings",
			{"layer_id", support.Str("x")},
			{"level", i64(level)},
		)
	}
	// Other tests of the process log too.
	ours := make([dynamic]string, context.temp_allocator)
	for line in warnings() {
		if strings.has_prefix(line, "port-warnings") {
			append(&ours, line)
		}
	}
	expected := []string{"port-warnings layer_id=x level=3", "port-warnings layer_id=x level=4"}
	testing.expectf(t, slice.equal(ours[:], expected), "%v", ours)
}
