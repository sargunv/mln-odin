package mln_tools_render_test

// The runner's maps: `mln_engine` maps, each drawn into an offscreen target
// synchronously on the runner's thread.
//
// A proc that waits returns early with the timeout of a test that ran out of
// time (`check_deadline`), and what the runner calls then fails as
// `Map_Error_Failed` with `test_timed_out_message`'s text; the factory fails
// with that text.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// The device that the runner, the benchmarks and the tests of the crates
// that run render tests render on: the backend that `MLN_RENDER_BACKEND`
// names, or WebGPU. `gl` names OpenGL ES, and `gl-desktop` desktop OpenGL.
//
// Fails for a name that `MLN_RENDER_BACKEND` doesn't know, and as
// `mln_engine.target_device_with_backend` fails. Returns memory from
// `allocator`; free it with `mln_engine.target_device_destroy`.
@(require_results)
harness_device :: proc(allocator := context.allocator) -> (device: mln_engine.Target_Device, err: mln_style.Error) {
	backend, options, ok := mln_engine.backend_from_env() or_return
	if !ok {
		backend, options = .Web_GPU, mln_engine.DEVICE_OPTIONS_DEFAULT
	}
	return mln_engine.target_device_with_backend(backend, options, allocator)
}

// What the closure of a `factory` captures.
@(private = "file")
Factory_Env :: struct {
	cached:    ^Engine_Map_Shared_Device, // Strong.
	registry:  ^mln_engine.Registry, // Strong.
	pool:      mln_engine.Pool, // Owned.
	allocator: runtime.Allocator, // Of the shared device.
}

// The maps of `registry`'s layer and source types, sharing one
// `harness_device` across tests and replacing it if lost.
//
// Takes ownership of `registry`, a strong reference. Returns memory from
// `allocator`, which the pool's threads and the shared device also allocate
// from; free it with `support.closure_destroy`.
@(require_results)
factory :: proc(registry: ^mln_engine.Registry, allocator := context.allocator) -> Map_Factory {
	env := Factory_Env {
		cached    = support.arc_create(Engine_Map_Shared_Device{}, engine_map_shared_device_destroy, allocator),
		registry  = registry,
		// The asset file source reads the tests' files on these threads.
		pool      = mln_engine.pool_make(4, allocator),
		allocator = allocator,
	}
	return support.closure_create(env, factory_call, factory_env_destroy, allocator)
}

@(private = "file")
factory_call :: proc(
	env: rawptr,
	config: ^Map_Config,
	allocator: runtime.Allocator,
) -> (
	map_: ^Test_Map,
	err: Maybe(string),
) {
	env := (^Factory_Env)(env)
	existing, lost: Maybe(mln_engine.Target_Device)
	{
		sync.guard(&env.cached.mutex)
		if cached, ok := &env.cached.device.?; ok {
			if mln_engine.target_device_lost(cached) != nil {
				lost = env.cached.device
				env.cached.device = nil
			} else {
				existing = mln_engine.target_device_clone(cached)
			}
		}
	}
	if gone, ok := &lost.?; ok {
		mln_engine.target_device_destroy(gone)
	}
	device, found := existing.?
	defer mln_engine.target_device_destroy(&device)
	if !found {
		doing("while creating the graphics device")
		created_err: mln_style.Error
		device, created_err = harness_device(env.allocator)
		if timed_out, late := check_deadline().?; late {
			return nil, test_timed_out_message(&timed_out, context.temp_allocator)
		}
		if created_err != nil {
			return nil, created_err.message
		}
		engine_map_shared_device_set(env.cached, mln_engine.target_device_clone(&device))
	}
	made := engine_map_make(
		env.registry,
		config,
		&env.pool,
		&device,
		support.arc_clone(env.cached),
		allocator,
	) or_return
	return &new_clone(made, allocator).test_map, nil
}

@(private = "file")
factory_env_destroy :: proc(self: ^Factory_Env) {
	support.arc_release(self.cached)
	support.arc_release(self.registry)
	mln_engine.pool_destroy(&self.pool)
	self^ = {}
}

// How many frames in a row a continuous map draws with nothing loading
// between them, short of showing its view loaded, before it fails.
@(private = "file")
STALLED_FRAMES :: u32(3)

// The test's view of an engine error; nil stays nil. Borrows the text of
// `error`, which lives in temp memory.
@(private = "file", require_results)
map_error :: proc(error: mln_style.Error) -> Map_Error {
	if error == nil {
		return nil
	}
	#partial switch error.kind {
	case .Invalid_Argument:
		return Map_Error_Invalid(error.message)
	case .Unsupported:
		return Map_Error_Unsupported(error.message)
	}
	return Map_Error_Failed(error.message)
}

// The error of a wait that a test ran out of time in, with
// `test_timed_out_message`'s text; nil stays nil. The error lives in temp memory.
@(private = "file", require_results)
timed_out_error :: proc(timed_out: Maybe(Test_Timed_Out)) -> mln_style.Error {
	timeout, late := timed_out.?
	if !late {
		return nil
	}
	return mln_style.error_failed(test_timed_out_message(&timeout, context.temp_allocator))
}

// Serves the context's requests from the test's assets.
//
// A box from `allocator`, which `mln_engine.context_set_resource_provider` takes
// ownership of as its `resource_provider`. Crosses threads.
@(private = "file")
Provider :: struct {
	resource_provider: mln_engine.Resource_Provider,
	file_source:       ^mln_engine.File_Source, // Strong.
	allocator:         runtime.Allocator, // Of the box, and of what a request shares.
}

@(private = "file", rodata)
provider_vtable := mln_engine.Resource_Provider_VTable {
	request = provider_request,
	destroy = provider_destroy,
}

// Releases the file source and frees the box.
@(private = "file")
provider_destroy :: proc(provider: ^mln_engine.Resource_Provider) {
	self := container_of(provider, Provider, "resource_provider")
	mln_engine.file_source_release(self.file_source)
	free(self, self.allocator)
}

// The context's request, until the file source's answer takes it. Crosses
// threads.
@(private = "file")
Provider_Request_Answering :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	request:   Maybe(mln_engine.Resource_Request), // guarded by mutex. Owned.
}

@(private = "file")
provider_request_answering_destroy :: proc(self: ^Provider_Request_Answering) {
	if request, ok := &self.request.?; ok {
		mln_engine.resource_request_destroy(request)
	}
}

// The callback of the file source's request. Takes ownership of `response`.
@(private = "file")
provider_request_answer :: proc(answer: ^^Provider_Request_Answering, response: mln_engine.Response) {
	answering := answer^
	sync.mutex_lock(&answering.mutex)
	taken := answering.request
	answering.request = nil
	sync.mutex_unlock(&answering.mutex)
	if request, ok := taken.?; ok {
		_ = mln_engine.resource_request_respond(request, response)
	} else {
		response := response
		mln_engine.response_destroy(&response)
	}
}

// `Resource_Provider_VTable.request` of a `Provider`: the file source's first
// answer answers `request`, and the context's cancellation cancels the file
// source's request. Takes ownership of `request`.
@(private = "file")
provider_request :: proc(provider: ^mln_engine.Resource_Provider, request: mln_engine.Resource_Request) {
	self := container_of(provider, Provider, "resource_provider")
	request := request
	resource := mln_engine.resource_clone(&request.resource, self.allocator)
	defer mln_engine.resource_destroy(&resource)
	// The file source's first answer answers the context's request.
	answering := support.arc_create(Provider_Request_Answering{}, provider_request_answering_destroy, self.allocator)
	defer support.arc_release(answering)
	answer := support.arc_clone(answering)
	handle, responder := mln_engine.request_once(
		support.task_make(answer, provider_request_answer, proc(answer: ^^Provider_Request_Answering) {
				support.arc_release(answer^)
			}, self.allocator),
		self.allocator,
	)
	// The context's cancellation cancels the file source's request, which
	// `task_make` destroys once its body ran, or instead of it.
	cancel := support.job_make(handle, proc(_: ^mln_engine.Request) {}, mln_engine.request_destroy, self.allocator)
	if err := mln_engine.resource_request_on_cancel(&request, cancel); err != nil {
		mln_engine.responder_destroy(&responder)
		mln_engine.resource_request_destroy(&request)
		return
	}
	sync.mutex_lock(&answering.mutex)
	answering.request = request
	sync.mutex_unlock(&answering.mutex)
	mln_engine.file_source_load(self.file_source, &resource, responder)
}

// The device that a `factory`'s maps share, nil until one creates it and once
// it is lost. Made with `support.arc_create`; the last `support.arc_release`
// destroys the device.
@(private = "file")
Engine_Map_Shared_Device :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	device:    Maybe(mln_engine.Target_Device), // guarded by mutex. Owned.
}

// Destroys the device, if any.
@(private = "file")
engine_map_shared_device_destroy :: proc(self: ^Engine_Map_Shared_Device) {
	if device, ok := &self.device.?; ok {
		mln_engine.target_device_destroy(device)
	}
}

// Replaces the shared device; the one before is destroyed outside the lock.
// Takes ownership of `device`.
@(private = "file")
engine_map_shared_device_set :: proc(self: ^Engine_Map_Shared_Device, device: Maybe(mln_engine.Target_Device)) {
	sync.mutex_lock(&self.mutex)
	previous := self.device
	self.device = device
	sync.mutex_unlock(&self.mutex)
	if old, ok := &previous.?; ok {
		mln_engine.target_device_destroy(old)
	}
}

// Says that work arrived for a map. Made with `support.arc_create`. Crosses
// threads.
@(private = "file")
Engine_Map_Signal :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// Whether work arrived since the last wait.
	woken:     bool, // guarded by mutex
	// Signalled when work arrives.
	changed:   sync.Cond,
}

// Says that work arrived.
@(private = "file")
engine_map_signal_wake :: proc(self: ^Engine_Map_Signal) {
	sync.mutex_lock(&self.mutex)
	self.woken = true
	sync.mutex_unlock(&self.mutex)
	sync.cond_broadcast(&self.changed)
}

// How many times work arrived on a continuous map's local pool, which the
// pool's waker counts. Made with `support.arc_create`.
@(private = "file")
Engine_Map_Arrivals :: struct {
	using arc: support.Arc,
	arrivals:  u64, // atomic
}

// The value of `Engine_Map.local`.
@(private = "file")
Engine_Map_Local :: struct {
	pool:     mln_engine.Pool, // Owned.
	arrivals: ^Engine_Map_Arrivals, // Strong.
}

// An engine map drawn into an offscreen target on the runner's thread. It is a
// box from `allocator`, which `test_map_destroy` of its `test_map` frees.
@(private = "file")
Engine_Map :: struct {
	test_map:        Test_Map,
	map_:            mln_engine.Map `debug:"map"`, // Owned.
	// Shared device cache from `factory`, cleared if this map loses its target.
	shared_device:   ^Engine_Map_Shared_Device, // Strong.
	// Wakes the runner when background style, tile, or pool work arrives.
	signal:          ^Engine_Map_Signal, // Strong.
	// A continuous map's pool without threads, which runs its background
	// work on this thread, and how many times work arrived on it.
	local:           Maybe(Engine_Map_Local), // Owned.
	// The directories of the test's assets, which images load from.
	assets:          [dynamic]string, // Owned, with its strings.
	pixel_ratio:     f32,
	// Why the last style failed to load, which the next render reports: the
	// map keeps the style before.
	style_error:     Maybe(string), // Owned.
	// The time a continuous map's frame clock holds, which only the test's
	// timed waits move.
	clock:           Maybe(time.Tick),
	// Whose level of detail the test's expected images show.
	level_of_detail: Level_Of_Detail,
	allocator:       runtime.Allocator, // Of the box and of the memory above.
}

@(private = "file", rodata)
engine_map_vtable := Test_Map_VTable {
	reset           = engine_map_reset,
	default_camera  = engine_map_default_camera,
	apply           = engine_map_apply,
	render          = engine_map_render,
	tile_cover      = engine_map_tile_cover,
	query           = engine_map_query,
	padding         = engine_map_padding,
	dump_debug_logs = engine_map_dump_debug_logs,
	destroy         = engine_map_destroy,
}

// `Test_Map_VTable.destroy` of an `Engine_Map`: destroys what it owns and frees
// the box.
@(private = "file")
engine_map_destroy :: proc(test_map: ^Test_Map) {
	self := container_of(test_map, Engine_Map, "test_map")
	engine_map_destroy_fields(self)
	free(self, self.allocator)
}

// Destroys what the map owns, also of one that `engine_map_init` left
// unfinished. The engine's map goes first.
@(private = "file")
engine_map_destroy_fields :: proc(self: ^Engine_Map) {
	mln_engine.map_destroy(&self.map_)
	support.arc_release(self.shared_device)
	self.shared_device = nil
	support.arc_release(self.signal)
	self.signal = nil
	if local, ok := &self.local.?; ok {
		mln_engine.pool_destroy(&local.pool)
		support.arc_release(local.arrivals)
	}
	self.local = nil
	strings_destroy(&self.assets)
	engine_map_set_style_error(self, nil)
}

// Keeps a copy of `error`.
@(private = "file")
engine_map_set_style_error :: proc(self: ^Engine_Map, error: Maybe(string)) {
	previous := self.style_error
	self.style_error = maybe_string_clone(error, self.allocator)
	maybe_string_destroy(&previous, self.allocator)
}

// What the waker of a continuous map's local pool captures.
@(private = "file")
Local_Waker_Env :: struct {
	counter: ^Engine_Map_Arrivals, // Strong.
	wake:    ^Engine_Map_Signal, // Strong.
}

// What the map's waker captures.
@(private = "file")
Map_Waker_Env :: struct {
	wake: ^Engine_Map_Signal, // Strong.
}

// A map for `config`, with its offscreen target on `device`. A still map's
// asset files load on `pool`.
//
// Borrows `registry`, `config`, `pool` and `device`, and shares what it keeps
// of them; takes ownership of `shared_device`, a strong reference, on every
// path. The error text lives in temp memory. Returns memory from `allocator`:
// the factory boxes the map, and `test_map_destroy` frees it.
//
// A continuous map holds its frame clock (`mln_engine.map_hold_frame_clock`),
// and `config.tile_worker_codec` sets the context's worker instances. The
// engine has both only with `FEATURE_TESTING`: a build without it (no
// `-define:MLN_TESTING=true`) fails here for a config that needs either.
@(private = "file", require_results)
engine_map_make :: proc(
	registry: ^mln_engine.Registry,
	config: ^Map_Config,
	pool: ^mln_engine.Pool,
	device: ^mln_engine.Target_Device,
	shared_device: ^Engine_Map_Shared_Device,
	allocator := context.allocator,
) -> (
	map_: Engine_Map,
	err: Maybe(string),
) {
	map_ = Engine_Map {
		test_map = {vtable = &engine_map_vtable},
		shared_device = shared_device,
		allocator = allocator,
	}
	if err = engine_map_init(&map_, registry, config, pool, device); err != nil {
		engine_map_destroy_fields(&map_)
		return {}, err
	}
	return map_, nil
}

// The body of `engine_map_make` on `self`, whose fields it sets as it goes: the
// caller destroys them when it fails, with an error text in temp memory.
@(private = "file", require_results)
engine_map_init :: proc(
	self: ^Engine_Map,
	registry: ^mln_engine.Registry,
	config: ^Map_Config,
	pool: ^mln_engine.Pool,
	device: ^mln_engine.Target_Device,
) -> (
	err: Maybe(string),
) {
	allocator := self.allocator
	context.allocator = allocator
	self.signal = support.arc_create(Engine_Map_Signal{}, allocator)
	continuous := config.map_mode == .Continuous
	// A continuous map's background work runs on this thread, between
	// its frames, so that what each frame shows doesn't depend on how
	// the work's threads ran.
	if continuous {
		local := Engine_Map_Local {
			pool     = mln_engine.pool_local(allocator),
			arrivals = support.arc_create(Engine_Map_Arrivals{}, allocator),
		}
		mln_engine.pool_set_waker(
			&local.pool,
			support.arc_closure_create(
				Local_Waker_Env{counter = support.arc_clone(local.arrivals), wake = support.arc_clone(self.signal)},
				proc(env: rawptr) {
					env := (^Local_Waker_Env)(env)
					sync.atomic_add_explicit(&env.counter.arrivals, 1, .Seq_Cst)
					engine_map_signal_wake(env.wake)
				},
				proc(env: ^Local_Waker_Env) {
					support.arc_release(env.counter)
					support.arc_release(env.wake)
				},
				allocator,
			),
		)
		self.local = local
	}
	context_: mln_engine.Context
	defer mln_engine.context_destroy(&context_)
	if local, ok := &self.local.?; ok {
		file_source := asset_file_source_create(
			strings_clone(config.assets[:], allocator),
			mln_engine.pool_clone(&local.pool),
			allocator,
		)
		context_ = mln_engine.context_with_pool_and_file_source(
			support.arc_clone(registry),
			mln_engine.pool_clone(&local.pool),
			&file_source.file_source,
			allocator,
		)
	} else {
		context_err: mln_style.Error
		context_, context_err = mln_engine.context_with_registry(
			&mln_engine.Context_Options{},
			support.arc_clone(registry),
			allocator,
		)
		if context_err != nil {
			return fmt.tprintf("a context: %s", context_err.message)
		}
		file_source := asset_file_source_create(
			strings_clone(config.assets[:], allocator),
			mln_engine.pool_clone(pool),
			allocator,
		)
		provider := new_clone(
			Provider {
				resource_provider = {vtable = &provider_vtable},
				file_source = &file_source.file_source,
				allocator = allocator,
			},
			allocator,
		)
		mln_engine.context_set_resource_provider(&context_, &provider.resource_provider)
	}
	// The codec's worker instances run on threads of their own, so a
	// continuous map's tile workers stay on its pool.
	codec := 0 if continuous else config.tile_worker_codec
	when mln_engine.FEATURE_TESTING {
		mln_engine.context_set_tile_worker_instances(&context_, codec)
	} else {
		if codec != 0 {
			return "this build has no tile worker codec: build with -define:MLN_TESTING=true"
		}
		if continuous {
			return "this build can't hold a continuous map's clock: build with -define:MLN_TESTING=true"
		}
	}

	options := mln_engine.MAP_OPTIONS_DEFAULT
	switch config.map_mode {
	case .Continuous:
		options.map_mode = .Continuous
	case .Static:
		options.map_mode = .Static
	case .Tile:
		options.map_mode = .Tile
	}
	options.size = config.size
	options.scale_factor = f64(config.pixel_ratio)
	options.antialiasing_sample_count = config.antialiasing_sample_count
	options.cross_source_collisions = config.cross_source_collisions
	options.fade_duration = config.fade_duration
	options.terrain = mln_engine.TERRAIN_OPTIONS_DEFAULT
	options.terrain.skirt_length = .Auto if config.terrain_skirt_length == .Auto else .None
	// The expected images draw every glyph from the styles' glyph
	// PBFs.
	options.system_fonts = false
	options.local_ideographs = false
	// The suite's video tests compare the video's first frame.
	options.video_players = players(allocator)
	doing("while creating the map")
	map_err: mln_style.Error
	self.map_, map_err = mln_engine.context_create_map(&context_, options, allocator)
	if map_err != nil {
		return fmt.tprintf("a map: %s", map_err.message)
	}
	mln_engine.map_set_waker(
		&self.map_,
		support.arc_closure_create(
			Map_Waker_Env{wake = support.arc_clone(self.signal)},
			proc(env: rawptr) {engine_map_signal_wake((^Map_Waker_Env)(env).wake)},
			proc(env: ^Map_Waker_Env) {support.arc_release(env.wake)},
			allocator,
		),
	)
	doing("while attaching the map's render target")
	target := mln_engine.Map_Target_Offscreen {
		size   = config.size,
		device = mln_engine.target_device_clone(device),
	}
	if error := mln_engine.map_set_target(&self.map_, target); error != nil {
		// Evict a cached device that failed to accept a target so the next
		// test creates a fresh one.
		engine_map_shared_device_set(self.shared_device, nil)
		return fmt.tprintf("a render target: %s", error.message)
	}
	// Style-spec render tests expect unconstrained bearing and a fixed
	// pitch ceiling (60° unless the test overrides it).
	doing("while setting the map's bounds")
	bounds := mln_engine.Camera_Settings_Options {
		max_pitch  = mln_engine.Pitch_Limit(config.max_pitch.? or_else 60.0),
		bearing    = mln_engine.Bearing_Limit(mln_engine.Bearing_Limit_Free{}),
		elasticity = mln_engine.CAMERA_ELASTICITY_NONE,
		detents    = mln_engine.CAMERA_DETENTS_NONE,
		max_zoom   = config.max_zoom,
	}
	if error := mln_engine.map_set_camera_settings(&self.map_, &bounds); error != nil {
		return error.message
	}
	doing(nil)
	if continuous {
		clock := mln_style.clock_now(nil)
		self.clock = clock
		engine_map_hold_frame_clock(self, clock)
	}
	self.assets = strings_clone(config.assets[:], allocator)
	self.pixel_ratio = config.pixel_ratio
	return nil
}

// Holds the map's frame clock at `clock`; a build without `FEATURE_TESTING` has
// no map with a clock (`engine_map_make`).
@(private = "file")
engine_map_hold_frame_clock :: proc(self: ^Engine_Map, clock: time.Tick) {
	when mln_engine.FEATURE_TESTING {
		mln_engine.map_hold_frame_clock(&self.map_, clock)
	}
}

// Moves the held clock on from `clock` by `length`, a test's. Saturates.
@(private = "file")
engine_map_advance_clock :: proc(self: ^Engine_Map, clock: time.Tick, length: time.Duration) {
	moved := time.Tick{intrinsics.saturating_add(clock._nsec, i64(length))}
	self.clock = moved
	engine_map_hold_frame_clock(self, moved)
}

@(private = "file")
engine_map_clear_wake :: proc(self: ^Engine_Map) {
	sync.guard(&self.signal.mutex)
	self.signal.woken = false
}

@(private = "file")
engine_map_wait_wake :: proc(self: ^Engine_Map, limit: time.Duration) {
	signal := self.signal
	sync.guard(&signal.mutex)
	if !signal.woken {
		sync.cond_wait_with_timeout(&signal.changed, &signal.mutex, limit)
	}
	signal.woken = false
}

// How many times work arrived on a continuous map's local pool.
@(private = "file", require_results)
engine_map_arrivals :: proc(self: ^Engine_Map) -> u64 {
	if local, ok := &self.local.?; ok {
		return sync.atomic_load_explicit(&local.arrivals.arrivals, .Seq_Cst)
	}
	return 0
}

// Runs a continuous map's local pool and drains resulting events until no
// new pool work arrives: the next frame then has everything the frames
// before it asked for, and the map loads in the same steps on every run.
//
// Returns the timeout of a test that ran out of time meanwhile, else nil.
@(private = "file", require_results)
engine_map_settle :: proc(self: ^Engine_Map) -> Maybe(Test_Timed_Out) {
	local, ok := &self.local.?
	if !ok {
		return nil
	}
	for {
		if timed_out := check_deadline(); timed_out != nil {
			return timed_out
		}
		before := engine_map_arrivals(self)
		mln_engine.pool_run_all(&local.pool)
		mln_engine.map_process_events(&self.map_)
		if engine_map_arrivals(self) == before {
			return nil
		}
	}
}

// Requests and drives a still image until it completes or fails, or the test
// runs out of time, an error with `test_timed_out_message`'s text.
@(private = "file", require_results)
engine_map_draw_still_image :: proc(self: ^Engine_Map) -> (err: mln_style.Error) {
	mln_engine.map_request_still_image(&self.map_) or_return
	for {
		timed_out_error(check_deadline()) or_return
		engine_map_clear_wake(self)
		mln_engine.map_process_events(&self.map_)
		if result, ended := mln_engine.map_take_still_image(&self.map_); ended {
			return result
		}
		frame := mln_engine.map_render(&self.map_, .Force) or_return
		mln_engine.frame_result_destroy(&frame)
		mln_engine.map_process_events(&self.map_)
		if result, ended := mln_engine.map_take_still_image(&self.map_); ended {
			return result
		}
		if mln_engine.map_pending_still_image(&self.map_) == 0 {
			return mln_style.error_failed("the still image request ended without a result")
		}
		if mln_engine.map_has_pending_update(&self.map_) {
			continue
		}
		engine_map_wait_wake(self, min(remaining() or_else max(time.Duration), 50 * time.Millisecond))
	}
}

// Draws frames of the continuous map at its clock's time until one
// shows the view loaded. Fails once the view stops loading short of
// that, as when a resource it needs failed, and when the test runs out of time,
// with `test_timed_out_message`'s text.
@(private = "file", require_results)
engine_map_draw_loaded_frame :: proc(self: ^Engine_Map) -> (err: mln_style.Error) {
	// An update at the clock's time, though nothing else changed.
	mln_engine.map_request_repaint(&self.map_) or_return
	loaded, idle_frames := engine_map_arrivals(self), u32(0)
	for {
		timed_out_error(check_deadline()) or_return
		timed_out_error(engine_map_settle(self)) or_return
		// Work that arrived while the last frame drew counts too.
		if engine_map_arrivals(self) != loaded {
			loaded, idle_frames = engine_map_arrivals(self), 0
		} else if idle_frames == STALLED_FRAMES {
			return mln_style.error_invalid_state("The view stopped loading before all of it showed")
		} else {
			idle_frames += 1
		}
		frame := mln_engine.map_render(&self.map_, .Force) or_return
		disposition, mode := frame.disposition, frame.mode
		mln_engine.frame_result_destroy(&frame)
		if disposition != .Rendered {
			return mln_style.error_invalid_statef(
				"The frame wasn't drawn: %s",
				mln_engine.frame_disposition_debug_names[disposition],
			)
		}
		if mode == .Full {
			return nil
		}
	}
}

// Frees the events of `mln_engine.map_drain_events`, which own memory from
// `allocator`.
@(private = "file")
map_events_destroy :: proc(events: []mln_engine.Map_Event, allocator: runtime.Allocator) {
	support.destroy_all(events[:], mln_engine.map_event_destroy, allocator)
	delete(events, allocator)
}

// Loads a style from `url` and waits for
// `mln_engine.Map_Event_Style_Loaded` or `mln_engine.Map_Event_Loading_Failed`,
// whose text `err` is, in temp memory. A test that runs out of time meanwhile
// is no failure of the style: its timeout is `timed_out`, else nil.
@(private = "file", require_results)
engine_map_load_style_url :: proc(
	self: ^Engine_Map,
	url: string,
) -> (
	err: Maybe(string),
	timed_out: Maybe(Test_Timed_Out),
) {
	dropped := mln_engine.map_drain_events(&self.map_, self.allocator)
	map_events_destroy(dropped, self.allocator)
	mln_engine.map_set_style_url(&self.map_, url)
	for {
		if timed_out = check_deadline(); timed_out != nil {
			return nil, timed_out
		}
		engine_map_clear_wake(self)
		if local, ok := &self.local.?; ok {
			mln_engine.pool_run_all(&local.pool)
		}
		events := mln_engine.map_drain_events(&self.map_, self.allocator)
		ended := false
		find: for &event in events {
			#partial switch &e in event {
			case mln_engine.Map_Event_Style_Loaded:
				ended = true
				break find
			case mln_engine.Map_Event_Loading_Failed:
				ended = true
				err = strings.clone(mln_style.style_load_error_message(e.error), context.temp_allocator)
				break find
			}
		}
		map_events_destroy(events, self.allocator)
		if ended {
			return err, nil
		}
		engine_map_wait_wake(self, min(remaining() or_else max(time.Duration), 50 * time.Millisecond))
	}
}

// Sets the viewport's padding at once, keeping the center: the
// shared tests' padding is a visible area with the center in its middle.
@(private = "file")
engine_map_set_padding :: proc(self: ^Engine_Map, padding: mln_engine.Edge_Insets) {
	mln_engine.map_set_viewport_options(&self.map_, &{padding = padding})
}

@(private = "file", require_results)
engine_map_set_layer_property :: proc(self: ^Engine_Map, layer, name, value: string) -> Map_Error {
	return map_error(mln_engine.map_set_style_layer_property(&self.map_, layer, name, value))
}

// Adds the image file at `path` of the test's assets to the style.
@(private = "file", require_results)
engine_map_add_image :: proc(self: ^Engine_Map, name, path: string, pixel_ratio: f32, sdf: bool) -> Map_Error {
	file, found := asset_path(self.assets[:], fmt.tprintf("local://%s", path), context.temp_allocator)
	if !found {
		return Map_Error_Failed(fmt.tprintf("No asset of the test has %s", path))
	}
	png, read_err := os.read_entire_file(file, self.allocator)
	if read_err != nil {
		return Map_Error_Failed(fmt.tprintf("%s: %s", file, common.io_error_text(read_err)))
	}
	defer delete(png, self.allocator)
	pixels, decode_err := mln_engine.decode_image(png, self.allocator)
	if decode_err != nil {
		return Map_Error_Failed(fmt.tprintf("%s: %s", path, decode_err.message))
	}
	image, err := mln_style.style_image_make(
		strings.clone(name, self.allocator),
		pixels,
		pixel_ratio,
		sdf,
		make(mln_style.Image_Stretches, self.allocator),
		make(mln_style.Image_Stretches, self.allocator),
		nil,
		nil,
		nil,
		self.allocator,
	)
	if err != nil {
		return Map_Error_Invalid(err.message)
	}
	return map_error(mln_engine.map_set_style_image(&self.map_, image))
}

// Renders the map and drops the image.
@(private = "file", require_results)
engine_map_render_only :: proc(self: ^Engine_Map) -> Map_Error {
	image, err := engine_map_render(&self.test_map, self.allocator)
	mln_style.bitmap_image_destroy(&image)
	return err
}

// The feature state operations need the source loaded, so they render
// first.
@(private = "file", require_results)
engine_map_feature_state :: proc(self: ^Engine_Map, operation: ^Operation) -> Map_Error {
	engine_map_render_only(self) or_return
	#partial switch &x in operation {
	case Operation_Set_Feature_State:
		state := mln_style.value_object_clone(&x.state, self.allocator)
		selected := selector(&x.feature, nil, self.allocator)
		defer mln_engine.feature_state_selector_destroy(&selected, self.allocator)
		_, err := mln_engine.map_set_feature_state(&self.map_, &selected, state)
		return map_error(err)
	case Operation_Get_Feature_State:
		selected := selector(&x.feature, nil, self.allocator)
		defer mln_engine.feature_state_selector_destroy(&selected, self.allocator)
		state, err := mln_engine.map_feature_state(&self.map_, &selected, self.allocator)
		mln_style.sorted_map_destroy(&state)
		return map_error(err)
	case Operation_Remove_Feature_State:
		selected := selector(&x.feature, maybe_string_clone(x.key, self.allocator), self.allocator)
		defer mln_engine.feature_state_selector_destroy(&selected, self.allocator)
		_, err := mln_engine.map_remove_feature_state(&self.map_, &selected)
		return map_error(err)
	}
	assert(false, "not a feature state operation") // `engine_map_apply` passes no other operation.
	return Map_Error_Failed("not a feature state operation")
}

@(private = "file", require_results)
engine_camera :: proc(camera: ^Camera) -> mln_engine.Camera_Options {
	return {
		center = camera.center,
		center_altitude = camera.center_altitude,
		zoom = camera.zoom,
		bearing = camera.bearing,
		pitch = camera.pitch,
		roll = camera.roll,
		fov = camera.fov,
	}
}

// Takes ownership of `state_key`, which is from `allocator`. Returns memory from
// `allocator`; free it with `mln_engine.feature_state_selector_destroy`.
@(private = "file", require_results)
selector :: proc(
	feature: ^Feature_Selector,
	state_key: Maybe(string),
	allocator := context.allocator,
) -> mln_engine.Feature_State_Selector {
	feature_id: Maybe(mln_style.Identifier)
	if id, ok := feature.id.?; ok {
		feature_id = strings.clone(id, allocator)
	}
	return {
		source_id = strings.clone(feature.source, allocator),
		source_layer_id = maybe_string_clone(feature.source_layer, allocator),
		feature_id = feature_id,
		state_key = state_key,
	}
}

// Sets the map's zoom tolerance to the level of detail of GL JS, which
// drew the expected images of a suite that shows GL JS's
// (`Level_Of_Detail.Gl_Js`). GL JS loads every tile at the zoom
// its size on screen calls for (a tolerance of 0) over terrain, on the
// globe, and on a flat map whose view reaches past 78.5 degrees from
// straight down or is pitched past 60. Any other view it loads at one
// zoom, which no tolerance is too large for.
@(private = "file")
engine_map_match_expected_level_of_detail :: proc(self: ^Engine_Map) {
	camera := mln_engine.map_camera(&self.map_)
	terrain_json, terrain_err := mln_engine.map_style_root_property(&self.map_, "terrain", context.temp_allocator)
	one_zoom_pitch := support.clamp_nan(78.5 - camera.fov / 2.0, 0.0, 60.0)
	by_size := terrain_err == nil && terrain_json != nil
	if !by_size {
		snapshot := mln_engine.map_snapshot(&self.map_, self.allocator)
		by_size = snapshot.globe_rendering
		mln_engine.map_snapshot_destroy(&snapshot)
	}
	tolerance := 0.0 if by_size || camera.pitch > one_zoom_pitch else math.INF_F64
	mln_engine.map_set_tile_options(&self.map_, &{lod_zoom_tolerance = tolerance})
}

// `Test_Map_VTable.reset` of an `Engine_Map`.
@(private = "file")
engine_map_reset :: proc(test_map: ^Test_Map, options: ^Test_Options, style: string) -> Map_Error {
	self := container_of(test_map, Engine_Map, "test_map")
	context.allocator = self.allocator
	doing("while resetting the map for the test")
	mln_engine.map_clear_data(&self.map_)
	// A test that sets the level of detail leaves the map to the next one.
	self.level_of_detail = options.level_of_detail
	mln_engine.map_set_tile_options(
		&self.map_,
		&{lod_zoom_tolerance = mln_engine.DEFAULT_ZOOM_TOLERANCE, lod_zoom_shift = 0.0},
	)
	extent := mln_engine.Logical_Extent {
		size         = options.size,
		scale_factor = f64(self.pixel_ratio),
	}
	map_error(mln_engine.map_resize(&self.map_, extent)) or_return
	camera_projection: mln_engine.Camera_Projection
	if options.axonometric {
		// Legacy suite metadata gives clip-space skews (`x_skew`, `y_skew`, y up);
		// convert to screen pixels per pixel of height (x right, y down) at the
		// default FOV and test viewport aspect ratio.
		half_tan := support.tan(mln_engine.DEFAULT_FOV * 0.5)
		aspect := f64(options.size.width) / f64(options.size.height)
		camera_projection = mln_engine.camera_projection_oblique(
			options.x_skew * aspect * half_tan,
			-options.y_skew * half_tan,
		)
	} else {
		camera_projection = mln_engine.Camera_Projection_Perspective{}
	}
	// A test that pads the viewport or unclamps the center leaves the map
	// to the next one.
	mln_engine.map_set_viewport_options(
		&self.map_,
		&{padding = mln_engine.Edge_Insets{}, center_clamped_to_ground = true, camera_projection = camera_projection},
	)
	doing("while loading the test's style")
	loaded := mln_engine.map_set_style_json(&self.map_, style)
	mln_engine.map_process_events(&self.map_)
	doing(nil)
	engine_map_set_style_error(self, nil if loaded == nil else mln_style.style_load_error_message(loaded))
	return nil
}

// The JSON of the style's root member `name`, in temp memory; not ok
// for one that is missing or doesn't parse.
@(private = "file", require_results)
engine_map_root :: proc(self: ^Engine_Map, name: string) -> (value: serde_json.Value, ok: bool, err: Map_Error) {
	json, json_err := mln_engine.map_style_root_property(&self.map_, name, context.temp_allocator)
	map_error(json_err) or_return
	text, has_text := json.?
	if !has_text {
		return nil, false, nil
	}
	parsed, parse_err := serde_json.from_str(text, context.temp_allocator)
	if parse_err != nil {
		return nil, false, nil
	}
	return parsed, true, nil
}

// The number of the style's root member `name`, or 0.
@(private = "file", require_results)
engine_map_root_number :: proc(self: ^Engine_Map, name: string) -> (number: f64, err: Map_Error) {
	value, _ := engine_map_root(self, name) or_return
	number, _ = serde_json.value_as_f64(value)
	return number, nil
}

// `Test_Map_VTable.default_camera` of an `Engine_Map`. A missing or invalid
// member is its default, as the style parser reads it.
@(private = "file")
engine_map_default_camera :: proc(test_map: ^Test_Map) -> (camera: Camera, err: Map_Error) {
	self := container_of(test_map, Engine_Map, "test_map")
	context.allocator = self.allocator
	center: mln_style.Lat_Lng
	if value, has_center := engine_map_root(self, "center") or_return; has_center {
		error: mln_style.Convertible_Error
		defer mln_style.convertible_error_destroy(&error)
		value := value
		convertible := mln_style.convertible_from_t(&value)
		if converted, ok := mln_style.conversion_convert(mln_style.Lat_Lng, &convertible, &error); ok {
			center = converted
		}
	}
	return {
			center = center,
			center_altitude = engine_map_root_number(self, "centerAltitude") or_return,
			zoom = engine_map_root_number(self, "zoom") or_return,
			bearing = engine_map_root_number(self, "bearing") or_return,
			pitch = engine_map_root_number(self, "pitch") or_return,
			roll = engine_map_root_number(self, "roll") or_return,
			fov = nil,
		},
		nil
}

// The JSON of `value`, in temp memory.
@(private = "file", require_results)
value_text :: proc(value: serde_json.Value) -> string {
	return serde_json.to_string(value, context.temp_allocator)
}

// The shortest decimal text that reads as `number`, in temp memory.
@(private = "file", require_results)
number_text :: proc(number: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&b, number)
	return strings.to_string(b)
}

// `Test_Map_VTable.apply` of an `Engine_Map`.
@(private = "file")
engine_map_apply :: proc(test_map: ^Test_Map, operation: ^Operation) -> Map_Error {
	self := container_of(test_map, Engine_Map, "test_map")
	context.allocator = self.allocator
	switch &x in operation {
	case Operation_Wait:
		clock, held := self.clock.?
		if duration_, ok := x.duration.?; held && ok {
			// What changed before the wait shows from now, and the
			// wait runs on from there, as GL JS's map keeps drawing
			// while it waits.
			engine_map_render_only(self) or_return
			engine_map_advance_clock(self, clock, duration_)
		}
		return engine_map_render_only(self)
	case Operation_Idle:
		return engine_map_render_only(self)
	// A still image waits for all it shows, so the sleep changes
	// nothing in it; a continuous map's time is its held clock,
	// which the sleep moves on without drawing.
	case Operation_Sleep:
		if clock, held := self.clock.?; held {
			engine_map_advance_clock(self, clock, time.Duration(x))
		}
	case Operation_Add_Image:
		return engine_map_add_image(self, x.name, x.path, x.pixel_ratio, x.sdf)
	case Operation_Remove_Image:
		if err := mln_engine.map_remove_style_image(&self.map_, string(x)); err != nil && err.kind != .Not_Found {
			return map_error(err)
		}
	case Operation_Set_Style:
		doing("while loading the style of a setStyle operation")
		loaded: Maybe(string)
		switch source in x.source {
		case Style_Source_Url:
			timed_out: Maybe(Test_Timed_Out)
			loaded, timed_out = engine_map_load_style_url(self, string(source))
			map_error(timed_out_error(timed_out)) or_return
		case Style_Source_Json:
			err := mln_engine.map_set_style_json(&self.map_, string(source))
			mln_engine.map_process_events(&self.map_)
			if err != nil {
				loaded = mln_style.style_load_error_message(err)
			}
		}
		doing(nil)
		engine_map_set_style_error(self, loaded)
	case Operation_Set_Camera:
		_ = mln_engine.map_update_camera(&self.map_, &{mode = .Jump, camera = engine_camera((^Camera)(&x))})
	case Operation_Set_Padding:
		engine_map_set_padding(self, mln_engine.Edge_Insets(x))
	case Operation_Ease_To:
		if insets, ok := x.padding.?; ok {
			engine_map_set_padding(self, insets)
		}
		update := mln_engine.Camera_Update {
			mode = .Ease,
			camera = engine_camera(&x.camera),
			// GL JS's easeTo eases with this curve by default.
			animation = {duration = x.duration, easing = mln_style.unit_bezier_make(0.25, 0.1, 0.25, 1.0)},
		}
		_ = mln_engine.map_update_camera(&self.map_, &update)
	case Operation_Set_Center_Clamped_To_Ground:
		mln_engine.map_set_viewport_options(&self.map_, &{center_clamped_to_ground = bool(x)})
	case Operation_Set_Filter:
		return engine_map_set_layer_property(self, x.layer, "filter", value_text(x.filter))
	case Operation_Set_Layer_Zoom_Range:
		engine_map_set_layer_property(self, x.layer, "minzoom", number_text(x.min)) or_return
		return engine_map_set_layer_property(self, x.layer, "maxzoom", number_text(x.max))
	case Operation_Set_Layer_Property:
		return engine_map_set_layer_property(self, x.layer, x.name, value_text(x.value))
	case Operation_Set_Light:
		return map_error(mln_engine.map_set_style_root_property(&self.map_, "light", value_text(x.light)))
	case Operation_Set_Terrain:
		return map_error(mln_engine.map_set_style_root_property(&self.map_, "terrain", value_text(x.terrain)))
	case Operation_Add_Layer:
		return map_error(mln_engine.map_add_style_layer_json(&self.map_, value_text(x.layer), x.before))
	case Operation_Remove_Layer:
		return map_error(mln_engine.map_remove_style_layer(&self.map_, string(x)))
	case Operation_Add_Source:
		return map_error(mln_engine.map_add_style_source_json(&self.map_, x.id, value_text(x.source)))
	case Operation_Remove_Source:
		return map_error(mln_engine.map_remove_style_source(&self.map_, string(x)))
	case Operation_Set_Global_State_Property:
		return map_error(mln_engine.map_set_global_state_property(&self.map_, x.name, value_text(x.value)))
	case Operation_Set_Feature_State, Operation_Get_Feature_State, Operation_Remove_Feature_State:
		return engine_map_feature_state(self, operation)
	case Operation_Set_Tile_Lod_Zoom_Shift:
		mln_engine.map_set_tile_options(&self.map_, &{lod_zoom_shift = f64(x)})
	case Operation_Resize:
		extent := mln_engine.Logical_Extent {
			size         = mln_style.Size(x),
			scale_factor = f64(self.pixel_ratio),
		}
		return map_error(mln_engine.map_resize(&self.map_, extent))
	}
	return nil
}

// `Test_Map_VTable.render` of an `Engine_Map`.
//
// A map whose target was abandoned after a device loss drops the shared device,
// so that the next test creates a fresh one, and fails with the error's text.
@(private = "file")
engine_map_render :: proc(
	test_map: ^Test_Map,
	allocator: runtime.Allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: Map_Error,
) {
	self := container_of(test_map, Engine_Map, "test_map")
	context.allocator = self.allocator
	if error, ok := self.style_error.?; ok {
		return {}, Map_Error_Failed(strings.clone(error, context.temp_allocator))
	}
	if self.level_of_detail == .Gl_Js {
		engine_map_match_expected_level_of_detail(self)
	}
	error: mln_style.Error
	if self.clock != nil {
		doing("while drawing frames until the view loaded")
		error = engine_map_draw_loaded_frame(self)
	} else {
		doing("while drawing the still image")
		error = engine_map_draw_still_image(self)
	}
	if error == nil {
		doing("while reading back the drawn image")
		image, error = mln_engine.map_read_pixels(&self.map_, allocator)
	}
	doing(nil)
	if error != nil {
		if !mln_engine.map_has_target(&self.map_) {
			// The target was abandoned after a device loss; drop the shared
			// device so the next test creates a fresh one.
			engine_map_shared_device_set(self.shared_device, nil)
		}
		return {}, Map_Error_Failed(error.message)
	}
	return image, nil
}

// `Test_Map_VTable.tile_cover` of an `Engine_Map`.
@(private = "file")
engine_map_tile_cover :: proc(
	test_map: ^Test_Map,
	camera: ^Camera,
	zoom: u8,
	allocator: runtime.Allocator,
) -> (
	tiles: [dynamic]Tile_Id,
	err: Map_Error,
) {
	self := container_of(test_map, Engine_Map, "test_map")
	context.allocator = self.allocator
	view := engine_camera(camera)
	bounds, bounds_err := mln_engine.map_lat_lng_bounds_for_camera_unwrapped(&self.map_, &view)
	map_error(bounds_err) or_return
	tiles = make([dynamic]Tile_Id, allocator)
	if mln_style.lat_lng_bounds_is_empty(&bounds) ||
	   bounds.sw.lat > mln_style.LATITUDE_MAX ||
	   bounds.ne.lat < -mln_style.LATITUDE_MAX {
		return tiles, nil
	}
	world_box := mln_style.world_mapping_lng_lat_box_to_world_box(&mln_style.mercator, &bounds)
	range := mln_engine.tile_range_from_world_box_for(&mln_style.mercator, &world_box, zoom, zoom)
	it := mln_engine.tile_range_iter_at_zoom(&range, zoom)
	for id in mln_engine.tile_range_iter_next(&it) {
		append(&tiles, Tile_Id{z = id.z, x = id.x, y = id.y})
	}
	return tiles, nil
}

// `Test_Map_VTable.padding` of an `Engine_Map`.
@(private = "file")
engine_map_padding :: proc(test_map: ^Test_Map) -> (padding: mln_engine.Edge_Insets, err: Map_Error) {
	self := container_of(test_map, Engine_Map, "test_map")
	context.allocator = self.allocator
	snapshot := mln_engine.map_snapshot(&self.map_, self.allocator)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	return snapshot.view.viewport.padding, nil
}

// `Test_Map_VTable.query` of an `Engine_Map`.
@(private = "file")
engine_map_query :: proc(
	test_map: ^Test_Map,
	query: ^Query,
	allocator: runtime.Allocator,
) -> (
	features: [dynamic]mln_engine.Tile_Feature,
	err: Map_Error,
) {
	self := container_of(test_map, Engine_Map, "test_map")
	context.allocator = self.allocator
	filter: Maybe(mln_style.Filter)
	if json, has_filter := &query.filter.?; has_filter {
		error: mln_style.Convertible_Error
		defer mln_style.convertible_error_destroy(&error)
		functions := mln_engine.registry_functions(self.map_.registry)
		convertible := mln_style.convertible_from_t(json)
		converted, ok := mln_style.convert_filter(&convertible, functions, &error, self.allocator)
		if !ok {
			return nil, Map_Error_Invalid(strings.clone(error.message, context.temp_allocator))
		}
		filter = converted
	}
	layers: Maybe([dynamic]string)
	if ids, ok := query.layers.?; ok {
		layers = strings_clone(ids[:], self.allocator)
	}
	options := mln_engine.rendered_query_options_make(layers, filter, self.allocator)
	defer mln_engine.rendered_query_options_destroy(&options)
	point, corner := query_geometry_points(&query.geometry)
	geometry: mln_engine.Rendered_Query_Geometry = point
	if far, ok := corner.?; ok {
		geometry = mln_engine.Rendered_Query_Geometry_Box {
			min = point,
			max = far,
		}
	}
	query_err: mln_style.Error
	features, query_err = mln_engine.map_query_rendered_features(&self.map_, &geometry, &options, allocator)
	return features, map_error(query_err)
}

// `Test_Map_VTable.dump_debug_logs` of an `Engine_Map`.
@(private = "file")
engine_map_dump_debug_logs :: proc(test_map: ^Test_Map) {
	self := container_of(test_map, Engine_Map, "test_map")
	context.allocator = self.allocator
	mln_engine.map_dump_debug_logs(&self.map_)
}
