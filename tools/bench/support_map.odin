package mln_tools_bench

// feature: bench
@(require) import "base:runtime"
import "core:fmt"
import "core:os"
// feature: bench
@(require) import "core:strings"
// feature: bench
@(require) import "core:sync"
// feature: bench
@(require) import "core:time"

// feature: bench
@(require) import mln_d3d12 "mln:backends/d3d12"
// feature: bench
@(require) import mln_gl "mln:backends/gl"
// feature: bench
@(require) import mln_mtl "mln:backends/metal"
// feature: bench
@(require) import mln_vulkan "mln:backends/vulkan"
// feature: bench
@(require) import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
// feature: bench
@(require) import mln_gfx "mln:gfx"
import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
import common "mln:tools/common"

// A unified engine map drawn on the calling thread, which the scenario drives
// one step at a time: frames on a frame clock of its own, and waits for the
// map's background work to finish, so the frames a scenario draws and what each
// has loaded are the same on every run and every machine.
//
// A failure crashes, which fails the scenario's process (`Scenario`).

// What the GPU's pipeline ran for some frames. Only a WebGPU backend counts it,
// which isn't built.
@(private)
Pipeline_Statistics :: struct {} // placeholder: webgpu

// The engine's hooks that drive the map are in these builds only.
when ODIN_TEST || mln_engine.FEATURE_BENCH {
	// The interval of the frame clock: a 60 Hz display's.
	@(private = "file")
	FRAME_INTERVAL :: 16_666_667 * time.Nanosecond

	// How many frames `headless_map_settle`, `headless_map_load`, and
	// `headless_map_render_still` may draw: a guard against a map that never
	// completes.
	@(private = "file")
	FRAME_LIMIT :: u64(10_000)

	// The device the tests render on: the backend that `MLN_RENDER_BACKEND`
	// names, or Metal. `gl` names OpenGL ES, and `gl-desktop` desktop OpenGL.
	//
	// Returns memory from `allocator`; free it with
	// `mln_engine.target_device_destroy`.
	@(private = "file", require_results)
	harness_device :: proc(allocator := context.allocator) -> mln_engine.Target_Device {
		backend, options, ok, err := mln_engine.backend_from_env()
		expect_engine(err, "valid MLN_RENDER_BACKEND")
		if !ok {
			backend, options = .Metal, mln_engine.DEVICE_OPTIONS_DEFAULT
		}
		device, device_err := mln_engine.target_device_with_backend(backend, options, allocator)
		expect_engine(device_err, "a device")
		return device
	}

	// Crashes with `what` and the error's message, unless `err` is nil.
	@(private = "file")
	expect_engine :: proc(err: mln_style.Error, what: string) {
		if err != nil {
			fmt.panicf("%s: %s", what, err.message)
		}
	}

	// The count of `Frontend.arrivals`. Crosses threads.
	@(private)
	Frontend_Arrivals :: struct {
		using arc: support.Arc,
		arrivals:  u64, // atomic
	}

	// The GPU device a map draws on, and the pool its background work runs
	// on. Making the device is the part of a map's start that a scenario
	// leaves out.
	//
	// The pool has no threads: the map's background work (file reads, tile
	// layout, glyph and sprite parsing, GeoJSON slicing) runs on the calling
	// thread when the scenario waits for it, one task after another in the
	// same order on every run, as in the browser.
	//
	// A movable value; free it with `frontend_destroy`, or give it to a
	// `Headless_Map`.
	@(private)
	Frontend :: struct {
		size:     mln_style.Size,
		device:   mln_engine.Target_Device, // Owned.
		pool:     mln_engine.Pool, // Owned.
		// The times work arrived at the pool while none was queued.
		arrivals: ^Frontend_Arrivals, // Strong.
		// What the GPU's pipeline has run for the frames so far, where the
		// device counts it.
		pipeline: Maybe(Pipeline_Statistics), // Cell: single-thread
	}

	// A frontend of `size` at pixel ratio 1, on the device the tests
	// render on: the backend `MLN_RENDER_BACKEND` names, or Metal.
	//
	// Returns memory from `allocator`; free it with `frontend_destroy`.
	@(private, require_results)
	frontend_make :: proc(size: mln_style.Size, allocator := context.allocator) -> Frontend {
		pool := mln_engine.pool_local(allocator)
		arrivals := support.arc_create(Frontend_Arrivals{}, allocator)
		counter := support.arc_clone(arrivals)
		mln_engine.pool_set_waker(&pool, support.arc_closure_create(counter, proc(env: rawptr) {
					counter := (^^Frontend_Arrivals)(env)^
					sync.atomic_add_explicit(&counter.arrivals, 1, .Relaxed)
				}, proc(env: ^^Frontend_Arrivals) {
					support.arc_release(env^)
				}, allocator))
		return {size = size, device = harness_device(allocator), pool = pool, arrivals = arrivals}
	}

	@(private)
	frontend_destroy :: proc(self: ^Frontend) {
		mln_engine.target_device_destroy(&self.device)
		mln_engine.pool_destroy(&self.pool)
		support.arc_release(self.arrivals)
		self^ = {}
	}

	// The device the frontend draws on, which other maps' targets can share: a
	// handle of the caller's, freed with `mln_engine.target_device_destroy`.
	@(private, require_results)
	frontend_device :: proc(self: ^Frontend) -> mln_engine.Target_Device {
		return mln_engine.target_device_clone(&self.device)
	}

	// The device the frontend draws on, described. Returns memory from
	// `allocator`; free it with `gpu_destroy`.
	@(private, require_results)
	frontend_gpu :: proc(self: ^Frontend, allocator := context.allocator) -> Gpu {
		// A target of the device's backend describes it.
		target, err := mln_engine.local_target_offscreen(frontend_device(self), {1, 1}, allocator)
		expect_engine(err, "a target")
		defer mln_engine.local_target_destroy(&target)
		backend := mln_engine.local_target_backend(&target)
		#partial switch it in backend {
		case mln_engine.Backend_Ref_Metal:
			when mln_engine.HAS_METAL {
				return {name = mln_mtl.device_name(&it.device, allocator), backend = strings.clone("Metal", allocator)}
			}
		case mln_engine.Backend_Ref_D3d12:
			when mln_engine.HAS_D3D12 {
				device := mln_d3d12.renderer_backend_device(it)
				return {
					name = strings.clone(mln_d3d12.device_adapter_name(device), allocator),
					backend = strings.clone("D3D12", allocator),
					software = mln_d3d12.device_is_software(device),
				}
			}
		case mln_engine.Backend_Ref_Gl:
			when mln_engine.HAS_NATIVE_GL {
				name := mln_gl.renderer_backend_renderer_name(it)
				lower := strings.to_lower(name, context.temp_allocator)
				software := false
				for rasterizer in ([?]string{"llvmpipe", "softpipe", "swiftshader"}) {
					software ||= strings.contains(lower, rasterizer)
				}
				return {
					name = strings.clone(name, allocator),
					backend = strings.clone("OpenGL", allocator),
					software = software,
				}
			}
		case mln_engine.Backend_Ref_Vulkan:
			when mln_engine.HAS_VULKAN {
				return {
					name = strings.clone(mln_vulkan.renderer_backend_device_name(it), allocator),
					backend = strings.clone("Vulkan", allocator),
					software = mln_vulkan.renderer_backend_is_software_device(it),
				}
			}
		case:
			fmt.panicf("a device of no known backend")
		}
		return {}
	}

	// How a frame went.
	@(private)
	Frame_Status :: struct {
		// Whether everything the frame shows had loaded.
		mode:          mln_engine.Render_Mode,
		// Whether the map changes after the frame without new commands: a
		// transition runs, or the symbols wait for a placement.
		needs_repaint: bool,
	}

	// A unified `mln_engine.Map` over the fixtures or another file source,
	// driven synchronously on the calling thread.
	//
	// Nothing runs on its own: the map's commands, its renderer, its workers'
	// tasks and its handling of the workers' results run only on the scenario's
	// thread, when it draws a frame (`headless_map_draw_frame`) or waits
	// for the map's background work (`headless_map_wait_for_workers`),
	// or does both until the map is loaded (`headless_map_load`,
	// `headless_map_settle`, `headless_map_render_still`). A frame
	// drawn after a wait has everything the frames before it asked for, so a map
	// loads in the same steps on every run. Each continuous frame is one tick of
	// a frame clock that only frames advance, which places and fades symbols and
	// runs transitions as a 60 Hz display would, however long a frame took.
	//
	// A movable value; free it with `headless_map_destroy`.
	@(private)
	Headless_Map :: struct {
		// Destroy the map and its attached renderer/target before the frontend's
		// device and pool.
		map_:       mln_engine.Map `debug:"map"`, // Owned.
		frontend:   Frontend, // Owned.
		// The first resource that the map failed to load, which its event
		// reported.
		failure:    Maybe(string), // Owned.
		frames:     u64,
		incomplete: u64,
		// The time of the next frame, which the map's frame clock holds.
		clock:      time.Tick,
		// `headless_map_background_work` when the pool was last
		// emptied.
		drained:    u64,
		// What the map's memory and `failure` are from.
		allocator:  runtime.Allocator,
	}

	// A map in `mode`, the frontend's size, whose resources come from
	// `file_source`, with an offscreen target on the frontend's device. Make
	// `file_source` run on `frontend_pool`.
	//
	// Takes ownership of `frontend` and of `file_source`, a strong reference.
	// Returns memory from `allocator`; free it with `headless_map_destroy`.
	@(private, require_results)
	headless_map_make :: proc(
		frontend: Frontend,
		mode: mln_engine.Map_Mode,
		file_source: ^mln_engine.File_Source,
		allocator := context.allocator,
	) -> Headless_Map {
		return headless_map_with_registry(frontend, mode, file_source, mln_builtins.registry(), allocator)
	}

	// Like `headless_map_make`, but with a custom `mln_engine.Registry`, of
	// which it takes a strong reference over too.
	@(private, require_results)
	headless_map_with_registry :: proc(
		frontend: Frontend,
		mode: mln_engine.Map_Mode,
		file_source: ^mln_engine.File_Source,
		registry: ^mln_engine.Registry,
		allocator := context.allocator,
	) -> Headless_Map {
		frontend := frontend
		context_ := mln_engine.context_with_pool_and_file_source(
			registry,
			mln_engine.pool_clone(&frontend.pool),
			file_source,
			allocator,
		)
		defer mln_engine.context_destroy(&context_)
		size := frontend.size
		options := mln_engine.MAP_OPTIONS_DEFAULT
		options.map_mode = mode
		options.size = size
		options.scale_factor = 1.0
		// The fonts of the machine would make the work differ between
		// machines: the snapshot's glyphs have every label's.
		options.system_fonts = false
		options.local_ideographs = false
		map_, map_err := mln_engine.context_create_map(&context_, options, allocator)
		expect_engine(map_err, "a map")
		settings := mln_engine.Camera_Settings_Options {
			max_pitch  = mln_engine.Pitch_Limit(f64(60.0)),
			bearing    = mln_engine.Bearing_Limit(mln_engine.Bearing_Limit_Free{}),
			elasticity = mln_engine.CAMERA_ELASTICITY_NONE,
		}
		expect_engine(mln_engine.map_set_camera_settings(&map_, &settings), "fixed bench bounds")
		target := mln_engine.Map_Target_Offscreen {
			size   = size,
			device = frontend_device(&frontend),
		}
		expect_engine(mln_engine.map_set_target(&map_, target), "an offscreen target")
		clock := mln_style.clock_now(nil)
		return {map_ = map_, frontend = frontend, clock = clock, allocator = allocator}
	}

	@(private)
	headless_map_destroy :: proc(self: ^Headless_Map) {
		mln_engine.map_destroy(&self.map_)
		frontend_destroy(&self.frontend)
		if failure, ok := self.failure.?; ok {
			delete(failure, self.allocator)
		}
		self^ = {}
	}

	// A map as `headless_map_make` makes, over the fixtures, on a new
	// frontend of `size`, at `camera`, loading `style`, such as
	// `mln_bench_workload.snapshot_style` gives. Records the frontend's device
	// in `bench`.
	@(private, require_results)
	headless_map_open :: proc(
		bench: ^Bench,
		fixtures: ^Fixtures,
		size: mln_style.Size,
		mode: mln_engine.Map_Mode,
		style: string,
		camera: ^mln_engine.Camera_Options,
		allocator := context.allocator,
	) -> Headless_Map {
		return headless_map_open_with_registry(
			bench,
			fixtures,
			size,
			mode,
			style,
			camera,
			mln_builtins.registry(),
			allocator,
		)
	}

	// Like `headless_map_open`, using a custom `mln_engine.Registry`, of which
	// it takes a strong reference over.
	@(private, require_results)
	headless_map_open_with_registry :: proc(
		bench: ^Bench,
		fixtures: ^Fixtures,
		size: mln_style.Size,
		mode: mln_engine.Map_Mode,
		style: string,
		camera: ^mln_engine.Camera_Options,
		registry: ^mln_engine.Registry,
		allocator := context.allocator,
	) -> Headless_Map {
		frontend := frontend_make(size, allocator)
		gpu := frontend_gpu(&frontend, bench.allocator)
		if previous, ok := &bench.gpu.?; ok {
			gpu_destroy(previous, bench.allocator)
		}
		bench.gpu = gpu
		file_source := fixtures_file_source(fixtures, &frontend.pool, allocator)
		map_ := headless_map_with_registry(frontend, mode, file_source, registry, allocator)
		headless_map_jump(&map_, camera)
		headless_map_load_style_json(&map_, style)
		return map_
	}

	// Drains pending tile replies and map events, recording the first load
	// failure. Returns whether any reports or map events were processed.
	@(private = "file")
	headless_map_drain_events :: proc(self: ^Headless_Map) -> bool {
		had_reports := mln_engine.map_has_reports(&self.map_)
		events := mln_engine.map_drain_events(&self.map_, self.allocator)
		defer delete(events, self.allocator)
		had_events := len(events) > 0
		for &event in events {
			if failed, ok := &event.(mln_engine.Map_Event_Loading_Failed); ok && self.failure == nil {
				error := strings.builder_make(context.temp_allocator)
				mln_style.style_load_error_format(&error, failed.error)
				self.failure = strings.clone(strings.to_string(error), self.allocator)
			}
			mln_engine.map_event_destroy(&event, self.allocator)
		}
		return had_reports || had_events
	}

	// Lets the camera tilt up to `degrees`.
	@(private)
	headless_map_set_max_pitch :: proc(self: ^Headless_Map, degrees: f64) {
		settings := mln_engine.Camera_Settings_Options {
			max_pitch = mln_engine.Pitch_Limit(degrees),
		}
		expect_engine(mln_engine.map_set_camera_settings(&self.map_, &settings), "a pitch limit")
	}

	@(private)
	headless_map_jump :: proc(self: ^Headless_Map, camera: ^mln_engine.Camera_Options) {
		update := mln_engine.Camera_Update {
			mode   = .Jump,
			camera = camera^,
		}
		_ = mln_engine.map_update_camera(&self.map_, &update)
	}

	// Loads the style from JSON text. The style's resources load while the
	// scenario draws and waits.
	@(private)
	headless_map_load_style_json :: proc(self: ^Headless_Map, style: string) {
		if err := mln_engine.map_set_style_json(&self.map_, style); err != nil {
			fmt.panicf("a style: %s", mln_style.style_load_error_message(err))
		}
	}

	// Loads the style from `url`, which loads while the scenario draws and
	// waits.
	@(private)
	headless_map_load_style_url :: proc(self: ^Headless_Map, url: string) {
		mln_engine.map_set_style_url(&self.map_, url)
	}

	// Adds a layer to the style from its JSON.
	@(private)
	headless_map_add_layer_json :: proc(self: ^Headless_Map, json_: string) {
		expect_engine(mln_engine.map_add_style_layer_json(&self.map_, json_, nil), "a layer")
	}

	@(private)
	headless_map_remove_layer :: proc(self: ^Headless_Map, id: string) {
		expect_engine(mln_engine.map_remove_style_layer(&self.map_, id), "a layer")
	}

	// Sets a layer's property to a JSON value.
	@(private)
	headless_map_set_layer_property :: proc(self: ^Headless_Map, layer, name, json_: string) {
		expect_engine(mln_engine.map_set_style_layer_property(&self.map_, layer, name, json_), "a layer property")
	}

	// Sets the state of the feature `feature_id` of the source `source_id`.
	// Copies the ids and takes ownership of `state`.
	@(private)
	headless_map_set_feature_state :: proc(
		self: ^Headless_Map,
		source_id, feature_id: string,
		state: mln_engine.Feature_State,
	) {
		feature := mln_style.Identifier(strings.clone(feature_id, self.allocator))
		selector := mln_engine.feature_state_selector_feature(source_id, feature, self.allocator)
		defer mln_engine.feature_state_selector_destroy(&selector, self.allocator)
		_, err := mln_engine.map_set_feature_state(&self.map_, &selector, state)
		expect_engine(err, "a feature state")
	}

	// Takes ownership of `image`.
	@(private)
	headless_map_add_image :: proc(self: ^Headless_Map, image: mln_style.Style_Image) {
		expect_engine(mln_engine.map_set_style_image(&self.map_, image), "an image")
	}

	// The bounds of the view at `camera`.
	@(private, require_results)
	headless_map_lat_lng_bounds_for_camera :: proc(
		self: ^Headless_Map,
		camera: ^mln_engine.Camera_Options,
	) -> mln_style.Lat_Lng_Bounds {
		bounds, err := mln_engine.map_lat_lng_bounds_for_camera_unwrapped(&self.map_, camera)
		expect_engine(err, "the view's bounds")
		return bounds
	}

	// The features that the last frame drew in `geometry`, of every layer.
	// Returns memory from `allocator`; free each feature with
	// `mln_engine.tile_feature_destroy`, then the array.
	@(private, require_results)
	headless_map_query_rendered_features :: proc(
		self: ^Headless_Map,
		geometry: ^mln_engine.Rendered_Query_Geometry,
		allocator := context.allocator,
	) -> []mln_engine.Tile_Feature {
		options: mln_engine.Rendered_Query_Options
		features, err := mln_engine.map_query_rendered_features(&self.map_, geometry, &options, allocator)
		expect_engine(err, "a rendered-feature query")
		return features[:]
	}

	// What the GPU's pipeline has run for the map's frames so far, where
	// the device counts it: on WebGPU on Vulkan or D3D12.
	@(private, require_results)
	headless_map_pipeline_statistics :: proc(self: ^Headless_Map) -> Maybe(Pipeline_Statistics) {
		return self.frontend.pipeline
	}

	// Declares in `bench` what the GPU's pipeline ran since it ran `since`,
	// where the device counts it: `gpu_vertex_shader_invocations`,
	// `gpu_primitives` (those its clipper passed on) and
	// `gpu_fragment_shader_invocations`.
	@(private)
	headless_map_count_pipeline :: proc(self: ^Headless_Map, bench: ^Bench, since: Maybe(Pipeline_Statistics)) {
		if headless_map_pipeline_statistics(self) == nil || since == nil {
			return
		}
		// Only the WebGPU backend, which isn't built, has the three counts
		// (`Pipeline_Statistics` is a placeholder).
	}

	// How many times background work has arrived at the map's idle pool
	// so far: unchanged while the map starts none.
	@(private, require_results)
	headless_map_background_work :: proc(self: ^Headless_Map) -> u64 {
		return sync.atomic_load_explicit(&self.frontend.arrivals.arrivals, .Relaxed)
	}

	// Runs the map's background work, and what it sends back to the map
	// and its renderer, until none is left. Returns whether there was any.
	@(private)
	headless_map_wait_for_workers :: proc(self: ^Headless_Map) -> bool {
		any_ := headless_map_background_work(self) != self.drained
		for {
			// What the pool's tasks leave in temp memory goes after each turn: this
			// thread runs them.
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			// Read before the pool runs: work that arrives once it's empty,
			// even before `pool_run_all` returns, changes the count.
			arrived := headless_map_background_work(self)
			mln_engine.pool_run_all(&self.frontend.pool)
			drained := headless_map_drain_events(self)
			if headless_map_background_work(self) == arrived {
				self.drained = arrived
				headless_map_check_failures(self)
				return any_ || drained
			}
			any_ = true
		}
	}

	// Draws a frame of a continuous map at the next tick of its frame
	// clock, and waits for the GPU to finish it, as a host does before
	// presenting a frame. Processes ready events first, but doesn't wait for
	// the workers. Returns how the frame went.
	@(private)
	headless_map_draw_frame :: proc(self: ^Headless_Map) -> Frame_Status {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		mln_engine.map_hold_frame_clock(&self.map_, self.clock)
		self.clock = time.tick_add(self.clock, FRAME_INTERVAL)
		// An update at this frame's time, whether or not the map had one.
		expect_engine(mln_engine.map_request_repaint(&self.map_), "a repaint")
		result, err := mln_engine.map_render(&self.map_, .Force)
		expect_engine(err, "a frame render")
		defer mln_engine.frame_result_destroy(&result)
		fmt.ensuref(result.disposition == .Rendered, "the frame renders: %v", result.disposition)
		headless_map_wait_for_gpu(self)
		self.frames += 1
		if result.mode != .Full {
			self.incomplete += 1
		}
		return {mode = result.mode, needs_repaint = result.needs_repaint}
	}

	// Waits for the GPU to finish the frame drawn last: the native backends
	// submit it without waiting, and WebGPU leaves it to the device.
	@(private = "file")
	headless_map_wait_for_gpu :: proc(self: ^Headless_Map) {
		// A test build without the `bench` feature doesn't wait.
		when mln_engine.FEATURE_BENCH {
			mln_engine.map_finish_gpu_work(&self.map_)
		}
	}

	// Draws frames, waiting for the workers before each, until one shows
	// the view complete. Returns how many it drew.
	@(private)
	headless_map_load :: proc(self: ^Headless_Map) -> u64 {
		start := self.frames
		for {
			_ = headless_map_wait_for_workers(self)
			if headless_map_draw_frame(self).mode == .Full {
				return self.frames - start
			}
			fmt.ensuref(self.frames - start < FRAME_LIMIT, "the view isn't complete after %d frames", FRAME_LIMIT)
		}
	}

	// Draws frames, waiting for the workers before each, until one shows
	// the view complete with nothing left to animate, such as symbols
	// fading in. When the map changes next on its own, as when a symbol
	// placement is due, the clock skips to the frame then, as a host's
	// display would draw nothing until it. Returns how many it drew.
	@(private)
	headless_map_settle :: proc(self: ^Headless_Map) -> u64 {
		start := self.frames
		for {
			_ = headless_map_wait_for_workers(self)
			status := headless_map_draw_frame(self)
			if status.mode == .Full {
				if at, ok := self.map_.repaint_at.?; ok {
					for self.clock._nsec < at._nsec {
						self.clock = time.tick_add(self.clock, FRAME_INTERVAL)
					}
					continue
				}
				if !status.needs_repaint {
					return self.frames - start
				}
			}
			fmt.ensuref(self.frames - start < FRAME_LIMIT, "the view isn't settled after %d frames", FRAME_LIMIT)
		}
	}

	// Renders a still image of a static or tile map, waiting for the
	// workers between the renderer's updates, and reads it back from the
	// GPU.
	//
	// Returns memory from `allocator`; free it with
	// `mln_style.bitmap_image_destroy`.
	@(private, require_results)
	headless_map_render_still :: proc(
		self: ^Headless_Map,
		allocator := context.allocator,
	) -> mln_style.Premultiplied_Image {
		expect_engine(mln_engine.map_request_still_image(&self.map_), "a still image starts")
		for _ in 0 ..< FRAME_LIMIT {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
			_ = headless_map_wait_for_workers(self)
			if err, ended := mln_engine.map_take_still_image(&self.map_); ended {
				expect_engine(err, "a still image")
				return headless_map_image(self, allocator)
			}
			result, render_err := mln_engine.map_render(&self.map_, .If_Changed)
			expect_engine(render_err, "a still frame render")
			mln_engine.frame_result_destroy(&result)
			_ = headless_map_drain_events(self)
			headless_map_check_failures(self)
			if err, ended := mln_engine.map_take_still_image(&self.map_); ended {
				expect_engine(err, "a still image")
				return headless_map_image(self, allocator)
			}
		}
		fmt.panicf("the still image didn't finish after %d frames", FRAME_LIMIT)
	}

	// Adds a GeoJSON source `id`, with the default options, holding the
	// GeoJSON text `json_`, as `headless_map_set_geojson` does.
	@(private)
	headless_map_add_geojson_source :: proc(self: ^Headless_Map, id, json_: string) {
		data, data_err := mln_builtins.parse_geojson(json_, self.allocator)
		expect_engine(data_err, "GeoJSON")
		options := mln_builtins.geo_json_source_options_default(self.allocator)
		defer mln_builtins.geo_json_source_options_destroy(&options)
		err := mln_builtins.map_add_geojson_source(&self.map_, id, data, &options, self.allocator)
		expect_engine(err, "a GeoJSON source")
	}

	// Replaces the data of the GeoJSON source `id` with the GeoJSON text
	// `json_`: parses it, indexes it for tiling in the map's world mapping,
	// and installs it on the source. The source's tiles are cut on the map's
	// pool.
	@(private)
	headless_map_set_geojson :: proc(self: ^Headless_Map, id, json_: string) {
		data, data_err := mln_builtins.parse_geojson(json_, self.allocator)
		expect_engine(data_err, "GeoJSON")
		err := mln_builtins.map_set_geojson_source_data(&self.map_, id, data, self.allocator)
		expect_engine(err, "GeoJSON that tiles")
	}

	// The rendering stats of the map's renderer: what it has made and
	// drawn so far, and holds.
	@(private = "file", require_results)
	headless_map_rendering_stats :: proc(self: ^Headless_Map) -> mln_gfx.Rendering_Stats {
		stats: mln_gfx.Rendering_Stats
		// A test build without the `bench` feature reads none.
		when mln_engine.FEATURE_BENCH {
			stats = mln_engine.map_rendering_stats(&self.map_)
		}
		return stats
	}

	// The vertex and index buffers the GPU held after the last frame.
	@(private, require_results)
	headless_map_gpu_buffer_bytes :: proc(self: ^Headless_Map) -> u64 {
		stats := headless_map_rendering_stats(self)
		return u64(stats.mem_vertex_buffers + stats.mem_index_buffers)
	}

	// The draw calls the renderer has made so far, those into terrain's
	// drapes included.
	@(private, require_results)
	headless_map_draw_calls :: proc(self: ^Headless_Map) -> u64 {
		return headless_map_rendering_stats(self).total_draw_calls
	}

	// The textures and buffers the renderer has made on the GPU so far.
	@(private, require_results)
	headless_map_gpu_objects_created :: proc(self: ^Headless_Map) -> u64 {
		stats := headless_map_rendering_stats(self)
		return stats.num_created_textures + stats.total_buffer_objs
	}

	// The last frame, read back from the GPU. Returns memory from `allocator`;
	// free it with `mln_style.bitmap_image_destroy`.
	@(private, require_results)
	headless_map_image :: proc(self: ^Headless_Map, allocator := context.allocator) -> mln_style.Premultiplied_Image {
		image, err := mln_engine.map_read_pixels(&self.map_, allocator)
		expect_engine(err, "the frame's pixels")
		return image
	}

	// Writes the last frame as a PNG to `path`.
	@(private)
	headless_map_save_image :: proc(self: ^Headless_Map, path: string) {
		image := headless_map_image(self, self.allocator)
		defer mln_style.bitmap_image_destroy(&image)
		save_png(&image, path)
	}

	// Fails the scenario if the map failed to load something.
	@(private = "file")
	headless_map_check_failures :: proc(self: ^Headless_Map) {
		if failure, ok := self.failure.?; ok {
			fmt.panicf("the map failed to load: %s", failure)
		}
	}

	// Whether the map's style has terrain.
	@(private = "file", require_results)
	headless_map_has_terrain :: proc(self: ^Headless_Map) -> bool {
		terrain, err := mln_engine.map_style_root_property(&self.map_, "terrain", context.temp_allocator)
		expect_engine(err, "the terrain")
		return terrain != nil
	}

	// What a map's 3D terrain drew and held over the frames a scenario
	// measured, from the rendering stats after each (`drapes_frame`).
	@(private)
	Drapes :: struct {
		drawn:      u64,
		most:       u64,
		most_bytes: u64,
	}

	// Adds what `map_`'s last frame drew of its drapes, and what they hold.
	@(private)
	drapes_frame :: proc(self: ^Drapes, map_: ^Headless_Map) {
		terrain := headless_map_rendering_stats(map_).terrain
		self.drawn += u64(terrain.drapes_drawn)
		self.most = max(self.most, u64(terrain.drapes))
		self.most_bytes = max(self.most_bytes, u64(terrain.mem_drapes))
	}

	// Declares in `bench`, where `map_`'s style has terrain, the drapes the
	// frames drew, `drapes_drawn`; the most drapes held after any of them,
	// `drapes`; and the most bytes their textures held, `gpu_drapes`.
	@(private)
	drapes_declare :: proc(self: ^Drapes, bench: ^Bench, map_: ^Headless_Map) {
		if !headless_map_has_terrain(map_) {
			return
		}
		bench_count(bench, "drapes_drawn", self.drawn)
		bench_count(bench, "drapes", self.most)
		bench_bytes(bench, "gpu_drapes", self.most_bytes)
	}
}

// Writes `image` as a PNG to `path`.
@(private)
save_png :: proc(image: ^mln_style.Premultiplied_Image, path: string) {
	png := mln_engine.encode_png(image)
	defer delete(png)
	if message, failed := common.path_error(path, os.write_entire_file(path, png[:], os.Permissions_Read_Write_All)).?;
	   failed {
		fmt.panicf("%s", message)
	}
}
