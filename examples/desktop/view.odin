package mln_examples_desktop

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_example_common "mln:examples/common"
import mln_opening_hours "mln:plugins/opening_hours"
import mln_style "mln:style"
import "mln:support"

// The render thread: the engine context, the map that presents to the window,
// and the controls over the map (ui.odin).
//
// The map and its GPU render target live directly on this thread (mln_engine),
// while background threads load resources and lay out tiles, waking this
// thread's inbox when work completes. The controls draw over each frame here
// via the target's overlay (overlay.odin).
//
// The thread sleeps until it has work: a message from the window (host.odin),
// a wake from the map's background work, or a deadline. Each frame takes the
// messages that came since the last, and rendering waits for the surface's
// next texture. Frames start at the display's refreshes, or at its refresh
// interval where the platform reports no refreshes (engine's
// frame_pacer.odin). In benchmark mode (benchmark.odin) they come as fast as
// the surface takes them, each at the next point of the benchmark's camera
// path, without the controls, and input doesn't move the map. While the
// surface takes none, as for a hidden window, they come at the refresh
// interval.
//
// Mouse, touch, wheel, trackpad and the arrow, `+` and `-` keys go to a
// `Gesture_Recognizer(mln_engine.Map)` (engine's gestures.odin), which moves
// the map's camera and continues releases with the map's momentum.
//
// The controls lay out in microui on this thread, in the frames that have
// their input, a repaint they asked for, or a new frame of the map. The
// overlay paints them over the map's frame before it is presented
// (overlay.odin); when only the controls change, the map draws its last
// update again under them.
//
// For checking frames without screenshots: `--readback <file.png>` writes
// the map once it is idle (or at exit), rendered into an offscreen target on
// the window's device without the controls; `--quit-after <seconds>` closes
// the window.

// The target of this file's events.
@(private = "file")
LOG_TARGET :: "mln_desktop::view"

// What the render thread starts with.
//
// It owns every reference in it and crosses threads once, from the window's
// thread to the render thread, where `view__run` takes it over; one that never
// starts is freed with `launch_destroy`.
@(private)
Launch :: struct {
	// The display's frame pacer, except in benchmark mode.
	frame_pacer:    Maybe(Frame_Pacer_Result), // Owned.
	args:           Args,
	settings:       Settings,
	// The controls' context, which the window's thread feeds.
	ui:             ^Ui_Context, // Strong.
	// The window's scale factor when it opened: the map's first pixel
	// ratio.
	pixel_ratio:    f64,
	// The window's size in physical pixels.
	size:           Physical_Size,
	// The least time between frames, outside benchmark mode.
	frame_interval: time.Duration,
	// The epoch of the gesture recognizer's clock.
	start:          time.Tick,
	inbox:          ^Inbox, // Strong.
	proxy:          Event_Loop_Proxy, // Owned.
	// The window to present to (`Window_Surfaces`).
	window:         ^Window, // Strong; nil on macOS.
}

// The display's frame pacer, or why there is none.
@(private)
Frame_Pacer_Result :: struct {
	value: ^mln_engine.Frame_Pacer, // Strong; nil with an `err`.
	err:   mln_style.Error, // Owned, from `support.process_allocator()`; nil is success.
}

// Frees what a launch that never started owns.
@(private)
launch_destroy :: proc(self: ^Launch) {
	if frame_pacer, ok := &self.frame_pacer.?; ok {
		if frame_pacer.value != nil {
			support.arc_release(frame_pacer.value)
		}
		mln_style.error_destroy(&frame_pacer.err, support.process_allocator())
	}
	if self.ui != nil {
		support.arc_release(self.ui)
	}
	if self.inbox != nil {
		support.arc_release(self.inbox)
	}
	event_loop_proxy_destroy(&self.proxy)
	if self.window != nil {
		support.arc_release(self.window)
	}
	self^ = {}
}

// How long a readback waits for its offscreen session to load the map.
@(private = "file")
READBACK_TIMEOUT :: 30 * time.Second

// What the controls show of the map's style.
//
// What it owns comes from its `allocator`.
@(private = "file")
Style_Info :: struct {
	// The style's own name.
	name:         string, // Owned.
	// The sources' attributions, as HTML.
	attributions: [dynamic]string, // Owned, as each string is.
	// How many layers the style has.
	layers:       int,
	// How many sources the style has.
	sources:      int,
	allocator:    runtime.Allocator,
}

@(private = "file")
style_info_destroy :: proc(self: ^Style_Info) {
	delete(self.name, self.allocator)
	for attribution in self.attributions {
		delete(attribution, self.allocator)
	}
	delete(self.attributions)
	self^ = {}
}

// Reads the style of `map_`. Returns memory from `allocator`; free it with
// `style_info_destroy`.
@(private = "file", require_results)
style_info_read :: proc(map_: ^mln_engine.Map, allocator := context.allocator) -> Style_Info {
	style := &map_.style.style
	attributions := make([dynamic]string, allocator)
	sources := mln_style.source_list_iter(style.sources)
	for source in mln_style.source_list_iter_next(&sources) {
		attribution := mln_engine.registry_source_attribution(map_.registry, source, allocator) or_continue
		if attribution == "" {
			delete(attribution, allocator)
			continue
		}
		append(&attributions, attribution)
	}
	return {
		name = strings.clone(mln_style.style_name(style), allocator),
		attributions = attributions,
		layers = mln_style.layer_list_len(style.layers),
		sources = mln_style.source_list_len(style.sources),
		allocator = allocator,
	}
}

// Opens the map in the window and runs it until the window closes. Fails if the
// context, the map, or the window's render target can't be made; the error
// lives in temp memory.
//
// Takes ownership of `launch` on every path. Runs on the render thread, whose
// `context.allocator` the view's memory comes from.
@(private)
view__run :: proc(launch: Launch) -> (err: Maybe(string)) {
	launch := launch
	defer launch_destroy(&launch)
	args, settings := &launch.args, launch.settings
	pixel_ratio, size := launch.pixel_ratio, launch.size

	// The view as far as it is made: `view_destroy` frees it on every path.
	view := View {
		allocator = context.allocator,
	}
	defer view_destroy(&view)
	allocator := view.allocator
	view.inbox, launch.inbox = launch.inbox, nil
	view.proxy, launch.proxy = launch.proxy, {}
	view.surfaces = {
		proxy          = event_loop_proxy_clone(&view.proxy),
		window         = launch.window,
		cap_frame_rate = args.benchmark == nil,
	}
	launch.window = nil

	if path, ok := args.benchmark.?; ok {
		view.benchmark = benchmark_make(path, args.laps.? or_else 10, allocator) or_return
	}
	benchmark, benchmarking := &view.benchmark.?
	// A benchmark reads its fixtures through `asset://` URLs, and nothing
	// else: no cache database, and no network.
	context_options: mln_engine.Context_Options
	if benchmarking {
		context_options.asset_path = benchmark_asset_path(benchmark)
	} else if cache, ok := args.cache.?; ok {
		context_options.cache_path = cache
	} else {
		temp_dir, temp_dir_err := os.temp_directory(context.temp_allocator)
		if temp_dir_err != nil {
			// Every Unix has it.
			temp_dir = "/tmp"
		}
		context_options.cache_path = support.path_join(temp_dir, "mln-rs-cache.db", context.temp_allocator)
	}
	registry: ^mln_engine.Registry
	registry, view.plugin_handles = mln_example_common.registry_with_handles(allocator)
	context_err: mln_style.Error
	view.context_, context_err = mln_engine.context_with_registry(&context_options, registry, allocator)
	if context_err != nil {
		return context_err.message
	}
	view.network = .Offline if benchmarking else settings.network
	if view.network != .Online {
		log_failure(network_apply(view.network, &view.context_))
		if !benchmarking {
			support.log_event(
				.Warn,
				LOG_TARGET,
				"Network throttling is on",
				{"network", support.Str(network_label(view.network))},
			)
		}
	}
	if settings.cache_disabled {
		log_failure(mln_engine.context_set_maximum_ambient_cache_size(&view.context_, 0))
	}

	map_size := logical_size(size, pixel_ratio)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = map_size
	options.scale_factor = pixel_ratio
	options.system_fonts = !args.no_system_fonts && !benchmarking
	made_map, map_err := mln_engine.context_create_map(&view.context_, options, allocator)
	if map_err != nil {
		return map_err.message
	}
	view.gestures = mln_engine.gesture_recognizer_make(made_map, mln_engine.map_destroy, allocator)
	map_ := view_map(&view)
	mln_engine.map_set_waker(
		map_,
		support.arc_closure_create(
			support.arc_clone(view.inbox),
			proc(env: rawptr) {inbox_wake((^^Inbox)(env)^)},
			proc(env: ^^Inbox) {support.arc_release(env^)},
			support.process_allocator(),
		),
	)
	log_failure(
		mln_engine.map_set_camera_settings(
			map_,
			&{max_pitch = mln_engine.pitch_limit_default_with_max(settings.max_pitch)},
		),
	)
	if spec, ok := args.style.?; ok {
		view.style = mln_example_common.style_for(spec, allocator)
	} else if url, has_url := lookup_env("MLN_STYLE_URL"); has_url {
		view.style = mln_example_common.style_for(url, allocator)
	} else {
		view.style = mln_example_common.style_entry_clone(mln_example_common.default_style(), allocator)
	}
	camera: mln_engine.Camera_Options
	if benchmarking {
		camera = benchmark_start(benchmark)
	} else {
		camera = {
			center_altitude = settings.altitude,
			zoom            = settings.zoom,
			bearing         = settings.bearing,
			pitch           = settings.pitch,
			roll            = settings.roll,
			fov             = settings.fov,
		}
		if center, center_err := mln_style.lat_lng_make(settings.latitude, settings.longitude); center_err == nil {
			camera.center = center
		}
		// Where the style opens, unless the command line gives a place.
		if place, ok := view.style.camera.?; ok && args.lon == nil && args.lat == nil && args.zoom == nil {
			camera.center = place.center
			camera.zoom = place.zoom
		}
	}
	free_bearing := free_bearing_options(settings.free_bearing)
	log_failure(mln_engine.map_set_camera_settings(map_, &free_bearing))
	mln_engine.map_update_camera(map_, &{camera = camera})

	view.paint = paint_create(allocator)
	device: Maybe(mln_engine.Target_Device)
	if kind, ok := args.backend.?; ok {
		view.kind = kind
	} else {
		default_kind, made_device, device_err := default_device(allocator)
		if device_err != nil {
			return device_err.message
		}
		view.kind, device = default_kind, made_device
	}
	attach_err := attach_surface(map_, view.kind, device, &view.surfaces, map_size, support.arc_clone(view.paint))
	if attach_err != nil {
		return attach_err.message
	}

	refreshes: ^mln_engine.Refresh_Source
	if frame_pacer, ok := &launch.frame_pacer.?; ok {
		if frame_pacer.err == nil {
			woken := support.arc_clone(view.inbox)
			waiter := mln_engine.refresh_waiter_from_closure(
				support.closure_create(
					woken,
					proc(env: rawptr, _: time.Duration) {inbox_wake_for_refresh((^^Inbox)(env)^)},
					proc(env: ^^Inbox) {support.arc_release(env^)},
					support.process_allocator(),
				),
				support.process_allocator(),
			)
			display := new(Display_Refreshes, allocator)
			display^ = {
				refresh_source = {vtable = &display_refreshes_vtable},
				pacer = frame_pacer.value,
				waiter = waiter,
				inbox = support.arc_clone(view.inbox),
				allocator = allocator,
			}
			frame_pacer.value = nil
			refreshes = &display.refresh_source
		} else {
			support.log_event(.Info, LOG_TARGET, "Pacing frames on a timer", {"error", frame_pacer.err.message})
		}
	}

	view.lab = mln_example_common.lab_make(allocator)
	{
		snapshot := mln_engine.map_snapshot(map_, context.temp_allocator)
		defer mln_engine.map_snapshot_destroy(&snapshot)
		mln_example_common.lab_sync_camera_settings(&view.lab, &snapshot.camera_settings)
	}
	view.controls = controls_default(allocator)
	if args.probe != nil {
		controls_open_lab(&view.controls)
	}
	view.lab_snapshot = mln_example_common.lab_snapshot(&view.lab, virtual.arena_allocator(&view.lab_snapshot_arena))

	view.start = launch.start
	view.pacing = {
		refreshes     = refreshes,
		interval      = launch.frame_interval,
		next_frame_at = mln_style.clock_now(nil),
	}
	view.cache_disabled = settings.cache_disabled
	view.dirty = true
	view.last_pointer_primary = true
	view.ui, launch.ui = launch.ui, nil
	view.ui_window = raw_input_default(allocator)
	view.ui_shapes = make([dynamic]Clipped_Shape, allocator)
	view.style_info = {
		allocator = allocator,
	}
	view.styles = mln_example_common.styles()
	view.active_dark = view.style.dark
	view.last_lab_tick = mln_style.clock_now(nil)
	view.lab_fetches = make(map[u64]mln_engine.Request, allocator)
	view.pixel_ratio = pixel_ratio
	view.physical_size = size
	view.size = map_size
	view.last_reported = mln_style.clock_now(nil)
	if args.gesture_test {
		view.gesture_test = Gesture_Test{}
	}
	view.readback_path = args.readback
	if seconds, ok := args.quit_after.?; ok {
		after, valid := support.duration_try_from_secs_f64(seconds)
		if !valid {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "--quit-after takes a time in seconds, not ")
			support.write_rust_display_f64(&b, seconds)
			return strings.to_string(b)
		}
		view.quit_at = tick_after(mln_style.clock_now(nil), after)
	}

	if benchmarking {
		style_json := benchmark_style(benchmark, context.temp_allocator) or_return
		title := fmt.aprintf(
			"mln-rs: benchmark, %s path",
			benchmark_name(benchmark),
			allocator = support.process_allocator(),
		)
		if style_err := mln_engine.map_set_style_json(map_, style_json); style_err != nil {
			support.log_event(
				.Error,
				LOG_TARGET,
				"Failed to load the benchmark style",
				{"error", style_load_error_text(style_err)},
			)
		}
		event_loop_proxy_send_event(&view.proxy, User_Event_Set_Title(title))
	} else {
		view_load_style(&view, mln_example_common.style_entry_clone(&view.style, allocator))
		if args.probe != nil {
			effects := mln_example_common.lab_select_probe(&view.lab, args.probe, map_, allocator)
			// A camera given on the command line outranks the showcase's opening view.
			if args_places_camera(args) {
				kept := 0
				for &effect in effects {
					#partial switch _ in effect {
					case ^mln_engine.Camera_Update, mln_example_common.Lab_Effect_Fit_Bounds:
						mln_example_common.lab_effect_destroy(&effect, effects.allocator)
					case:
						effects[kept] = effect
						kept += 1
					}
				}
				resize(&effects, kept)
			}
			view_run_lab_effects(&view, effects)
		}
	}

	view_run(&view)

	if benchmarking {
		window := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&window, "%dx%d at pixel ratio ", view.size.width, view.size.height)
		support.write_rust_display_f64(&window, view.pixel_ratio)
		fmt.sbprintf(&window, ", %s", view_adapter_name(&view, context.temp_allocator))
		fmt.println(benchmark_summary(benchmark, strings.to_string(window), context.temp_allocator))
	}

	exit_camera := mln_engine.map_camera(view_map(&view))
	support.log_event(
		.Info,
		LOG_TARGET,
		"Exit location, as command-line options",
		{"lat", fmt.tprintf("%.6f", exit_camera.center.lat)},
		{"lon", fmt.tprintf("%.6f", exit_camera.center.lon)},
		{"zoom", fmt.tprintf("%.6f", exit_camera.zoom)},
		{"bearing", fmt.tprintf("%.6f", exit_camera.bearing)},
		{"pitch", fmt.tprintf("%.6f", exit_camera.pitch)},
	)
	// Release the window's surface while the window is still open.
	mln_engine.map_clear_target(view_map(&view))
	return nil
}

// A physical size in the map's logical pixels.
@(private = "file", require_results)
logical_size :: proc(size: Physical_Size, pixel_ratio: f64) -> mln_style.Size {
	logical := physical_size_to_logical(size, pixel_ratio)
	return {logical.width, logical.height}
}

// How long `now` is after `earlier`, zero when it is before.
@(private = "file", require_results)
saturating_duration_since :: proc(now, earlier: time.Tick) -> time.Duration {
	return max(time.tick_diff(earlier, now), 0)
}

// `delay`, zero or more, after `at`, or the last tick there is.
@(private = "file", require_results)
tick_after :: proc(at: time.Tick, delay: time.Duration) -> time.Tick {
	if i64(delay) > max(i64) - at._nsec {
		return {max(i64)}
	}
	return time.tick_add(at, delay)
}

// Whether there is an `at`, which `now` has reached.
@(private = "file", require_results)
tick_is_due :: proc(at: Maybe(time.Tick), now: time.Tick) -> bool {
	deadline, ok := at.?
	return ok && deadline._nsec <= now._nsec
}

// The environment variable `name`: not ok when it isn't set or isn't UTF-8.
// The value lives in temp memory.
@(private = "file", require_results)
lookup_env :: proc(name: string) -> (text: string, ok: bool) {
	value := os.lookup_env(name, context.temp_allocator) or_return
	if _, valid := support.utf8_validate(transmute([]u8)value); !valid {
		return "", false
	}
	return value, true
}

// The error's text, in temp memory.
@(private = "file", require_results)
style_load_error_text :: proc(err: mln_style.Style_Load_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.style_load_error_format(&b, err)
	return strings.to_string(b)
}

// Logs a map or context operation's failure; nil is success.
@(private = "file")
log_failure :: proc(err: mln_style.Error) {
	if err != nil {
		support.log_event(.Warn, LOG_TARGET, "A map command failed", {"error", err.message})
	}
}

// Logs the failure of an edit of the map's style; nil is success.
@(private = "file")
log_edit_failure :: proc(err: mln_style.Error) {
	if err != nil {
		support.log_event(.Warn, LOG_TARGET, "A style edit failed", {"error", err.message})
	}
}

// The display's refreshes that a frame pacer reports, which wake the
// render thread through its inbox.
//
// The view's `Frame_Gate` owns it, and frees it to its `allocator`.
@(private = "file")
Display_Refreshes :: struct {
	refresh_source: mln_engine.Refresh_Source,
	pacer:          ^mln_engine.Frame_Pacer, // Strong.
	// Wakes the render thread.
	waiter:         ^mln_engine.Refresh_Waiter, // Strong.
	inbox:          ^Inbox, // Strong.
	allocator:      runtime.Allocator,
}

@(private = "file", rodata)
display_refreshes_vtable := mln_engine.Refresh_Source_VTable {
	request = display_refreshes_request,
	take    = display_refreshes_take,
	destroy = display_refreshes_destroy,
}

@(private = "file")
display_refreshes_request :: proc(self: ^mln_engine.Refresh_Source) {
	self := container_of(self, Display_Refreshes, "refresh_source")
	mln_engine.frame_pacer_request(self.pacer, self.waiter)
}

@(private = "file")
display_refreshes_take :: proc(self: ^mln_engine.Refresh_Source) -> bool {
	self := container_of(self, Display_Refreshes, "refresh_source")
	return inbox_take_refresh(self.inbox)
}

@(private = "file")
display_refreshes_destroy :: proc(self: ^mln_engine.Refresh_Source) {
	self := container_of(self, Display_Refreshes, "refresh_source")
	support.arc_release(self.pacer)
	mln_engine.refresh_waiter_release(self.waiter)
	support.arc_release(self.inbox)
	free(self, self.allocator)
}

// Free it with `view_destroy`. What it owns and no other type's allocator
// holds comes from its `allocator`.
@(private)
View :: struct {
	inbox:                ^Inbox, // Strong.
	proxy:                Event_Loop_Proxy, // Owned.
	start:                time.Tick,
	// Its refresh source, if it has one, is an owned `Display_Refreshes`.
	pacing:               mln_engine.Frame_Gate, // Owned.
	context_:             mln_engine.Context `debug:"context"`, // Owned.
	plugin_handles:       mln_example_common.Plugin_Handles, // Owned.
	network:              Network,
	// Whether the cache database keeps nothing the map loads.
	cache_disabled:       bool,
	surfaces:             Window_Surfaces, // Owned.
	// The backend the map renders with.
	kind:                 Kind,
	next_token:           u64,
	// The view has something new to draw besides the map's updates.
	dirty:                bool,
	// The last frame found no surface texture to draw into, so the next
	// waits for the frame pacing, even in benchmark mode.
	target_not_ready:     bool,
	// The map loaded the current style.
	style_loaded:         bool,
	// The map has become idle since the view opened.
	idle:                 bool,
	gestures:             mln_engine.Gesture_Recognizer(mln_engine.Map), // Owned.
	// The recognizer eases a scroll, and wants frames.
	gestures_animating:   bool,
	// When the recognizer next needs a tick, outside the frames it asks for.
	gestures_deadline:    Maybe(time.Tick),
	// Keep wheel/pinch/tap zoom anchored at the camera's center (Follow mode).
	center_anchored_zoom: bool,
	// Whether the most recent `Input_Pointer_Down` was a primary click/touch (vs right-click).
	last_pointer_primary: bool,
	// The box a box-zoom drag draws, which the controls show.
	box_zoom:             Maybe([2]mln_engine.Screen_Coordinate),
	ui:                   ^Ui_Context, // Strong.
	controls:             Controls, // Owned.
	// The controls' input since their last frame.
	ui_input:             Maybe(Raw_Input), // Owned.
	// The window's state as the controls' last input had it, without its
	// events: a frame without input starts from it, since a default
	// `Raw_Input` has no window's state, and the controls would lay out
	// at one pixel per point, and unfocused.
	ui_window:            Raw_Input, // Owned.
	// When the controls asked for their next frame (a tooltip's delay).
	ui_repaint_at:        Maybe(time.Tick),
	// The controls' last frame, to tell whether a frame changed them.
	ui_shapes:            [dynamic]Clipped_Shape, // Owned, as each shape is.
	paint:                Shared_Paint, // Strong.
	style_info:           Style_Info, // Owned.
	styles:               []mln_example_common.Style_Entry, // Borrowed: the catalog's.
	style:                mln_example_common.Style_Entry, // Owned.
	// Whether the currently displayed style (catalog or probe) is dark.
	active_dark:          bool,
	// The projection override picked in the Lab, applied to each style.
	projection:           mln_example_common.Projection_Override,
	lab:                  mln_example_common.Lab, // Owned.
	lab_snapshot:         mln_example_common.Lab_Snapshot, // All of it in `lab_snapshot_arena`.
	lab_snapshot_arena:   virtual.Arena, // Owned.
	lab_snapshot_rev:     u64,
	last_lab_tick:        time.Tick,
	// Lazy HTTP source and in-flight requests for `Lab_Effect_Fetch_Json`.
	lab_http:             Maybe(View_Lab_Http), // Owned.
	lab_fetches:          map[u64]mln_engine.Request, // Owned, as each request is.
	// The backend the controls asked for, which the next frame switches to.
	next_backend:         Maybe(Kind),
	frame_report:         string, // Owned.
	// The benchmark mode's path and the frames it timed.
	benchmark:            Maybe(Benchmark), // Owned.
	pixel_ratio:          f64,
	// The window's size in physical pixels.
	physical_size:        Physical_Size,
	// The map's size, in logical pixels.
	size:                 mln_style.Size,
	quit:                 bool,

	// Frame timer
	frames:               i32,
	frame_time:           f32,
	last_reported:        time.Tick,
	gesture_test:         Maybe(Gesture_Test),
	readback_path:        Maybe(string), // Borrowed: the process's argument.
	quit_at:              Maybe(time.Tick),
	allocator:            runtime.Allocator,
}

// What loads the lab's requests, and what keeps the network on for it.
@(private = "file")
View_Lab_Http :: struct {
	network_guard: mln_engine.Network_Guard, // Owned.
	source:        ^mln_engine.Online_File_Source, // Strong.
}

@(private)
view_destroy :: proc(self: ^View) {
	if self.inbox != nil {
		support.arc_release(self.inbox)
	}
	event_loop_proxy_destroy(&self.proxy)
	mln_engine.frame_gate_destroy(&self.pacing)
	mln_engine.context_destroy(&self.context_)
	mln_example_common.plugin_handles_destroy(&self.plugin_handles)
	window_surfaces_destroy(&self.surfaces)
	mln_engine.gesture_recognizer_destroy(&self.gestures)
	if self.ui != nil {
		support.arc_release(self.ui)
	}
	controls_destroy(&self.controls)
	if input, ok := &self.ui_input.?; ok {
		raw_input_destroy(input)
	}
	raw_input_destroy(&self.ui_window)
	clipped_shapes_destroy(&self.ui_shapes)
	if self.paint != nil {
		support.arc_release(self.paint)
	}
	style_info_destroy(&self.style_info)
	mln_example_common.style_entry_destroy(&self.style)
	mln_example_common.lab_destroy(&self.lab)
	virtual.arena_destroy(&self.lab_snapshot_arena)
	if http, ok := &self.lab_http.?; ok {
		mln_engine.network_guard_destroy(&http.network_guard)
		support.arc_release(http.source)
	}
	for _, &request in self.lab_fetches {
		mln_engine.request_destroy(&request)
	}
	delete(self.lab_fetches)
	delete(self.frame_report, self.allocator)
	if benchmark, ok := &self.benchmark.?; ok {
		benchmark_destroy(benchmark)
	}
	self^ = {}
}

// Borrowed: valid while the view lives.
@(private, require_results)
view_map :: proc(self: ^View) -> ^mln_engine.Map {
	return &self.gestures.camera
}

// Returns memory from `allocator`; empty without a device.
@(private = "file", require_results)
view_adapter_name :: proc(self: ^View, allocator := context.allocator) -> string {
	device := mln_engine.map_device(view_map(self))
	if device == nil {
		return ""
	}
	return adapter_name(self.kind, device, self.paint, allocator)
}

// Milliseconds on the gesture recognizer's clock.
@(private = "file", require_results)
view_ms :: proc(self: ^View, at: time.Tick) -> f64 {
	return time.duration_seconds(saturating_duration_since(at, self.start)) * 1000.0
}

// Loads `style` and names the window after it. Takes ownership of `style`.
@(private)
view_load_style :: proc(self: ^View, style: mln_example_common.Style_Entry) {
	style := style
	switch source in style.source {
	case mln_example_common.Style_Source_Url:
		mln_engine.map_set_style_url(view_map(self), string(source))
	case mln_example_common.Style_Source_Json:
		if err := mln_engine.map_set_style_json(view_map(self), string(source)); err != nil {
			support.log_event(.Error, LOG_TARGET, "Failed to load the style", {"error", style_load_error_text(err)})
		}
	}
	name := "custom style"
	if style.name != "" {
		name = style.name
	} else if url, ok := style.source.(mln_example_common.Style_Source_Url); ok {
		name = string(url)
	}
	event_loop_proxy_send_event(
		&self.proxy,
		User_Event_Set_Title(fmt.aprintf("mln-rs Lab: %s", name, allocator = support.process_allocator())),
	)
	self.active_dark = style.dark
	mln_example_common.style_entry_destroy(&self.style)
	self.style = style
	self.style_loaded = false
}

// Adds the style's terrain to the style that loaded, and draws it with
// the projection the Lab picked.
@(private = "file")
view_customize_style :: proc(self: ^View) {
	terrain: ^mln_example_common.Terrain
	if !mln_example_common.lab_active_owns_style(&self.lab) {
		terrain, _ = &self.style.terrain.?
	}
	projection := self.projection
	if terrain == nil && projection == .Style {
		return
	}
	// Ends at the first failure.
	customize :: proc(
		core: ^mln_engine.Map,
		terrain: ^mln_example_common.Terrain,
		projection: mln_example_common.Projection_Override,
	) -> mln_style.Error {
		if terrain != nil {
			mln_example_common.add_terrain(core, terrain) or_return
		}
		if projection != .Style {
			mln_example_common.projection_override_apply(projection, core) or_return
		}
		return nil
	}
	log_edit_failure(customize(view_map(self), terrain, projection))
}

@(private = "file", require_results)
view_live_camera :: proc(self: ^View) -> mln_example_common.Live_Camera {
	options := mln_engine.camera_options_from_camera(mln_engine.map_camera(view_map(self)))
	return mln_example_common.live_camera_from_camera(&options)
}

// Takes ownership of `effects`, the list and each effect in it, whose memory
// is the list's allocator's.
@(private)
view_run_lab_effects :: proc(self: ^View, effects: [dynamic]mln_example_common.Lab_Effect) {
	queue := effects
	allocator := queue.allocator
	defer delete(queue)
	for i := 0; i < len(queue); i += 1 {
		effect := queue[i]
		queue[i] = {}
		defer mln_example_common.lab_effect_destroy(&effect, allocator)
		switch value in effect {
		case mln_example_common.Lab_Effect_Load_Style_Json:
			self.active_dark = value.dark
			self.style_loaded = false
			if err := mln_engine.map_set_style_json(view_map(self), value.json); err != nil {
				support.log_event(
					.Warn,
					LOG_TARGET,
					"Loading showcase style JSON failed",
					{"error", style_load_error_text(err)},
				)
			}
		case mln_example_common.Lab_Effect_Load_Catalog_Style:
			if key, ok := self.style.key.?; !ok || key != string(value) {
				view_load_style(self, mln_example_common.style_for(string(value), self.allocator))
			}
		case mln_example_common.Lab_Effect_Restore_Catalog_Style:
			view_load_style(self, mln_example_common.style_entry_clone(&self.style, self.allocator))
		case ^mln_engine.Camera_Update:
			mln_engine.map_update_camera(view_map(self), value)
		case mln_example_common.Lab_Effect_Fit_Bounds:
			update := mln_example_common.fit_bounds_update(value.margin, value.mode, value.duration_ms)
			area := mln_engine.Camera_Fit_Area(value.bounds)
			_, err := mln_engine.map_fit_camera(view_map(self), &area, &update)
			log_failure(err)
		case mln_example_common.Lab_Effect_Set_Projection:
			spec, ok := value.name.?
			self.projection = mln_example_common.projection_override_from_key(spec) if ok else .Style
			log_edit_failure(mln_example_common.projection_override_apply(self.projection, view_map(self)))
		case mln_example_common.Lab_Effect_Set_Globe_Trackball:
		case mln_example_common.Lab_Effect_Set_Center_Anchored_Zoom:
			self.center_anchored_zoom = bool(value)
			options := self.gestures.options
			mln_example_common.apply_follow_anchors(&options, bool(value))
			_ = mln_engine.gesture_recognizer_set_options(&self.gestures, options)
		case mln_example_common.Lab_Effect_Set_Opening_Hours_Clock:
			mln_example_common.plugin_handles_set_opening_hours_unix_seconds(&self.plugin_handles, i64(value))
			mln_engine.map_invalidate_expression_functions(view_map(self), {mln_opening_hours.IS_OPEN_NOW_EXPRESSION})
		case mln_example_common.Lab_Effect_Query_Rendered_Features:
			// The options take the layers over, so the effect lets go of them.
			screen := value.screen
			options := mln_engine.rendered_query_options_make(value.layers, nil, allocator)
			defer mln_engine.rendered_query_options_destroy(&options)
			effect = {}
			geometry := mln_engine.Rendered_Query_Geometry(screen)
			features, err := mln_engine.map_query_rendered_features(
				view_map(self),
				&geometry,
				&options,
				self.allocator,
			)
			if err != nil {
				support.log_event(.Debug, LOG_TARGET, "rendered query failed", {"error", err.message})
				continue
			}
			hits := make([dynamic]mln_example_common.Query_Hit, 0, len(features), self.allocator)
			for &feature in features {
				append(&hits, mln_example_common.query_hit_from_feature(&feature, self.allocator))
			}
			more := mln_example_common.lab_on_query_result(&self.lab, screen, hits[:], view_map(self), allocator)
			append(&queue, ..more[:])
			delete(more)
			support.destroy_list(&hits, mln_example_common.query_hit_destroy)
			support.destroy_list(&features, mln_engine.tile_feature_destroy)
		case mln_example_common.Lab_Effect_Fetch_Json:
			view_fetch_json(self, value.request_id, value.url)
		}
	}
	self.ui_repaint_at = mln_style.clock_now(nil)
	self.dirty = true
}

// What the callback of a Lab fetch captures.
@(private = "file")
Fetch_Env :: struct {
	inbox:      ^Inbox, // Strong.
	request_id: u64,
}

// Requests `url`, and sends what comes to the inbox as the result of
// `request_id`.
@(private = "file")
view_fetch_json :: proc(self: ^View, request_id: u64, url: string) {
	// The source's thread and its callbacks free to it.
	allocator := support.process_allocator()
	if self.lab_http == nil {
		controller := mln_engine.network_controller_global()
		guard := mln_engine.network_controller_acquire(controller)
		online := mln_engine.online_file_source_create(support.arc_clone(controller.status), allocator)
		self.lab_http = View_Lab_Http{guard, online}
	}
	online := self.lab_http.?.source
	resource := mln_engine.resource_source(url, allocator)
	defer mln_engine.resource_destroy(&resource)
	callback := support.closure_create(
		Fetch_Env{support.arc_clone(self.inbox), request_id},
		proc(env: rawptr, response: mln_engine.Response) {
			captured := (^Fetch_Env)(env)
			response := response
			defer mln_engine.response_destroy(&response)
			allocator := support.process_allocator()
			result: String_Result
			if err := mln_engine.response_error_ref(&response); err != nil {
				result.err = strings.clone(err.message, allocator)
			} else if data := mln_engine.response_data(&response); data != nil {
				if utf8_err, valid := support.utf8_validate(data.bytes[:]); valid {
					result.value = strings.clone(string(data.bytes[:]), allocator)
				} else {
					b := strings.builder_make(allocator)
					strings.write_string(&b, "invalid UTF-8: ")
					support.utf8_error_format(&b, utf8_err)
					result.err = strings.to_string(b)
				}
			} else {
				result.err = strings.clone("empty response", allocator)
			}
			inbox_send(captured.inbox, Message_Fetch_Result{captured.request_id, result})
		},
		proc(env: ^Fetch_Env) {support.arc_release(env.inbox)},
		allocator,
	)
	request := mln_engine.file_source_ext_request(&online.file_source, &resource, callback, allocator)
	if old, ok := &self.lab_fetches[request_id]; ok {
		mln_engine.request_destroy(old)
	}
	self.lab_fetches[request_id] = request
}

// Reads what the controls show of the map's style.
@(private = "file")
view_refresh_style_info :: proc(self: ^View, loaded: bool) {
	info := style_info_read(view_map(self), self.allocator)
	if loaded {
		view_log_loaded_style(self, &info)
	}
	style_info_destroy(&self.style_info)
	self.style_info = info
	self.ui_repaint_at = mln_style.clock_now(nil)
}

// Drains and handles pending `mln_engine.Map_Event`s from the map.
@(private)
view_process_map_events :: proc(self: ^View) {
	map_ := view_map(self)
	events := mln_engine.map_drain_events(map_, self.allocator)
	defer delete(events, self.allocator)
	mln_engine.map_drain_command_ends(map_)
	for &event in events {
		defer mln_engine.map_event_destroy(&event, map_.allocator)
		#partial switch value in event {
		case mln_engine.Camera_Notch:
			event_loop_proxy_send_event(&self.proxy, User_Event_Notch{})
		case mln_engine.Map_Event_Style_Loaded:
			self.style_loaded = true
			view_customize_style(self)
			view_run_lab_effects(self, mln_example_common.lab_on_style_loaded(&self.lab, map_, self.allocator))
			view_refresh_style_info(self, true)
		case mln_engine.Map_Event_Source_Changed:
			view_refresh_style_info(self, false)
		case mln_engine.Map_Event_Camera_Will_Change:
			prev_rev := self.lab.revision
			view_run_lab_effects(
				self,
				mln_example_common.lab_on_camera_change(
					&self.lab,
					mln_engine.Camera_Change(value),
					map_,
					self.allocator,
				),
			)
			if self.lab.revision != prev_rev {
				self.ui_repaint_at = mln_style.clock_now(nil)
			}
		case mln_engine.Map_Event_Idle:
			self.idle = true
		case mln_engine.Map_Event_Loading_Failed:
			support.log_event(
				.Error,
				LOG_TARGET,
				"Failed to load the style",
				{"error", style_load_error_text(value.error)},
			)
		}
	}
}

// Draws frames and works until the window closes. A readback that never happened
// (the map never became idle) renders at exit.
@(private = "file")
view_run :: proc(self: ^View) {
	for !self.quit {
		// The thread's loop: nothing in temp memory outlives a turn of it.
		defer free_all(context.temp_allocator)
		view_process_map_events(self)
		if self.quit {
			break
		}
		now := mln_style.clock_now(nil)
		if !view_frame_due(self, now) {
			inbox_wait(self.inbox, view_next_deadline(self))
			continue
		}
		if self.benchmark == nil || self.target_not_ready {
			if until, ok := mln_engine.frame_gate_ready(&self.pacing, now).(mln_engine.Gate_Ready_Wait); ok {
				inbox_wait(self.inbox, time.Tick(until))
				continue
			}
		}
		view_frame(self)
	}
	if self.readback_path != nil {
		view_read_back(self)
	}
}

// Whether the map has a frame to draw: a new update, or what the view
// marked.
@(private, require_results)
view_needs_frame :: proc(self: ^View) -> bool {
	return mln_engine.map_has_pending_update(view_map(self)) || self.dirty || self.benchmark != nil
}

// Whether a frame has something to do.
@(private = "file", require_results)
view_frame_due :: proc(self: ^View, now: time.Tick) -> bool {
	return(
		view_needs_frame(self) ||
		self.gestures_animating ||
		mln_example_common.lab_needs_tick(&self.lab) ||
		!inbox_is_empty(self.inbox) ||
		self.ui_input != nil ||
		tick_is_due(view_next_deadline(self), now) ||
		(self.readback_path != nil && self.idle) \
	)
}

// When a frame is due without input: the controls' repaint, the map's
// scheduled repaint, the gesture test's next step, or the quit timer.
@(private, require_results)
view_next_deadline :: proc(self: ^View) -> Maybe(time.Tick) {
	test_at: Maybe(time.Tick)
	if test, ok := self.gesture_test.?; ok {
		test_at = test.next_at
		if test_at == nil && self.style_loaded {
			test_at = self.start
		}
	}
	deadlines := [?]Maybe(time.Tick) {
		self.ui_repaint_at,
		view_map(self).repaint_at,
		test_at,
		self.quit_at,
		self.gestures_deadline,
	}
	first: Maybe(time.Tick)
	for deadline in deadlines {
		at := deadline.? or_continue
		if earliest, ok := first.?; !ok || at._nsec < earliest._nsec {
			first = at
		}
	}
	return first
}

// One frame: the messages that came since the last, the recognizer's
// eases, the controls, and the map's frame.
@(private)
view_frame :: proc(self: ^View) {
	if kind, ok := self.next_backend.?; ok {
		self.next_backend = nil
		view_switch_backend(self, kind)
	}
	messages := inbox_take(self.inbox)
	for message in messages {
		view_handle(self, message)
	}
	delete(messages)
	now := mln_style.clock_now(nil)
	ms := view_ms(self, now)
	next := mln_engine.gesture_recognizer_tick(&self.gestures, ms)
	view_schedule_tick(self, next)
	view_answer_events(self)
	view_process_map_events(self)

	if mln_example_common.lab_needs_tick(&self.lab) {
		dt_ms := time.duration_seconds(saturating_duration_since(now, self.last_lab_tick)) * 1000.0
		self.last_lab_tick = now
		if dt_ms > 0.0 {
			view_run_lab_effects(
				self,
				mln_example_common.lab_tick(&self.lab, support.min_num(dt_ms, 100.0), view_map(self), self.allocator),
			)
		}
	} else {
		self.last_lab_tick = now
	}

	controls_due := self.ui_input != nil || view_needs_frame(self) || tick_is_due(self.ui_repaint_at, now)
	if controls_due && self.benchmark == nil {
		view_controls_frame(self, now)
	}
	view_render_frame(self)
	view_process_map_events(self)
	view_after_frame(self)
}

// Draws a frame when the map or the controls have something new.
@(private = "file")
view_render_frame :: proc(self: ^View) {
	if !view_needs_frame(self) || !mln_engine.map_has_target(view_map(self)) {
		return
	}
	benchmark, benchmarking := &self.benchmark.?
	mode := mln_engine.Demand_Mode.Force if self.dirty || benchmarking else .If_Changed
	self.dirty = false
	self.next_token += 1
	token := self.next_token
	if benchmarking {
		if camera, ok := benchmark_next_camera(benchmark, token); ok {
			mln_engine.map_update_camera(view_map(self), &{camera = camera})
		}
	}
	started := mln_style.clock_now(nil)
	result, err := mln_engine.map_render(view_map(self), mode)
	defer mln_engine.frame_result_destroy(&result)
	now := mln_style.clock_now(nil)
	elapsed := saturating_duration_since(now, started)
	if err != nil {
		support.log_event(.Error, LOG_TARGET, "Rendering a frame failed", {"error", err.message})
		self.quit = true
		return
	}
	switch result.disposition {
	case .Rendered:
		self.target_not_ready = false
		if benchmarking &&
		   benchmark_rendered(
			   benchmark,
			   mln_engine.Demand_Origin(token),
			   now,
			   result.mode == .Full,
			   result.needs_repaint,
		   ) {
			self.quit = true
		}
		view_report(self, f32(1000.0 * time.duration_seconds(elapsed)))
	case .Target_Not_Ready:
		// No texture right now (e.g. a timeout while the compositor
		// is busy, or a hidden window): try again on the next frame.
		self.dirty = true
		self.target_not_ready = true
	case .Failed:
		support.log_event(.Error, LOG_TARGET, "The render target failed")
		self.quit = true
	case .No_Update, .Superseded:
	}
}

// Applies one message from the window. Takes ownership of `message`.
@(private)
view_handle :: proc(self: ^View, message: Message) {
	message := message
	defer message_destroy(&message)
	// A benchmark's camera follows its path, and it has no controls.
	if self.benchmark != nil {
		#partial switch _ in message {
		case Message_Input, Message_Wheel, Message_Key, Message_Ui:
			return
		}
	}
	switch value in message {
	case Message_Input:
		view_gesture(self, value.input, value.at)
	case Message_Wheel:
		zoom := value.zoom
		if !value.discrete {
			to_min, to_max := mln_engine.gesture_camera_zoom_headroom(&view_map(self).gesture_camera)
			zoom = support.clamp_nan(zoom, support.min_num(to_min, 0.0), support.max_num(to_max, 0.0))
			if zoom == 0.0 {
				return
			}
		}
		view_gesture(
			self,
			mln_engine.Input_Delta{anchor = value.anchor, discrete = value.discrete, zoom = zoom},
			value.at,
		)
	case Message_Key:
		view_on_key(self, value.code, value.pressed, value.repeat, value.modifiers, value.at)
	case Message_Ui:
		// The view takes the input over, so the message lets go of it.
		input := Raw_Input(value)
		message = Message_Close{}
		if pending, ok := &self.ui_input.?; ok {
			raw_input_append(pending, input)
		} else {
			self.ui_input = input
		}
	case Message_Resized:
		view_on_resize(self, Physical_Size(value))
	case Message_Scale_Factor:
		view_on_scale_factor_changed(self, f64(value))
	case Message_Focused:
		if !value.focused {
			mln_engine.map_reduce_memory_use(view_map(self))
		}
	case Message_Close:
		self.quit = true
	case Message_Fetch_Result:
		if request, ok := &self.lab_fetches[value.request_id]; ok {
			mln_engine.request_destroy(request)
			delete_key(&self.lab_fetches, value.request_id)
		}
		self.idle = false
		view_run_lab_effects(
			self,
			mln_example_common.lab_on_fetch_result(
				&self.lab,
				value.request_id,
				value.result.value,
				value.result.err,
				view_map(self),
				self.allocator,
			),
		)
	}
}

// Feeds one input to the gesture recognizer, answers its events, and
// draws the controls again when a box zoom's box moved.
@(private = "file")
view_gesture :: proc(self: ^View, input: mln_engine.Input, at: time.Tick) {
	input := input
	if down, ok := input.(mln_engine.Input_Pointer_Down); ok {
		self.last_pointer_primary = down.drag_action != .Rotate
	}
	if self.center_anchored_zoom {
		if delta, ok := &input.(mln_engine.Input_Delta); ok {
			delta.anchor = nil
		}
	}
	ms := view_ms(self, at)
	mln_engine.gesture_recognizer_handle(&self.gestures, input, ms)
	view_schedule_tick(self, mln_engine.gesture_recognizer_next_tick(&self.gestures))
	view_answer_events(self)
	box_zoom := mln_engine.gesture_recognizer_box_zoom(&self.gestures)
	if box_zoom != self.box_zoom {
		self.box_zoom = box_zoom
		self.ui_repaint_at = mln_style.clock_now(nil)
	}
}

// Ticks the recognizer when it asks: every frame while something moves,
// or at its deadline.
@(private = "file")
view_schedule_tick :: proc(self: ^View, next: Maybe(mln_engine.Next_Tick)) {
	self.gestures_animating = false
	self.gestures_deadline = nil
	tick, ok := next.?
	if !ok {
		return
	}
	switch at in tick {
	case mln_engine.Next_Tick_Frame:
		self.gestures_animating = true
	case f64:
		// Zero or more, so only one too large for a duration fails.
		delay := support.duration_try_from_secs_f64(support.max_num(at, 0.0) / 1000.0) or_else max(time.Duration)
		self.gestures_deadline = tick_after(self.start, delay)
	}
}

// Primary single taps dismiss transient popovers and go to the Lab.
@(private = "file")
view_answer_events :: proc(self: ^View) {
	taps := make([dynamic]mln_engine.Screen_Coordinate, context.temp_allocator)
	events := mln_engine.gesture_recognizer_take_events(&self.gestures)
	defer delete(events)
	for event in events {
		if tap, ok := event.(mln_engine.Gesture_Event_Single_Tap); ok && self.last_pointer_primary {
			append(&taps, tap.position)
		}
	}
	if len(taps) > 0 {
		controls_dismiss_popovers(&self.controls)
		self.ui_repaint_at = mln_style.clock_now(nil)
	}
	for &screen in taps {
		lng_lat: Maybe(mln_style.Lat_Lng)
		{
			converter := mln_engine.map_view_converter(view_map(self), self.allocator)
			defer mln_engine.view_converter_destroy(&converter)
			if location, err := mln_engine.view_converter_lat_lng_for_pixel(&converter, &screen, .Unwrapped);
			   err == nil {
				lng_lat = location
			}
		}
		view_run_lab_effects(
			self,
			mln_example_common.lab_on_tap(&self.lab, {screen, lng_lat}, view_map(self), self.allocator),
		)
	}
}

@(private)
view_on_resize :: proc(self: ^View, size: Physical_Size) {
	self.physical_size = size
	self.size = logical_size(size, self.pixel_ratio)
	extent := mln_engine.Logical_Extent{self.size, self.pixel_ratio}
	// An empty size (a minimized window) fails.
	log_failure(mln_engine.map_resize(view_map(self), extent))
	self.dirty = true
}

// Draws the map at `pixel_ratio` from now on, keeping its tiles, and
// sizes it in logical pixels of the new ratio. The window's `Message_Resized`
// that follows brings the new physical size, where it changed.
@(private = "file")
view_on_scale_factor_changed :: proc(self: ^View, pixel_ratio: f64) {
	self.pixel_ratio = pixel_ratio
	view_on_resize(self, self.physical_size)
}

// The keys the map takes, which the controls didn't, each repeating
// while held: the arrows pan 100 px (Shift: turn 15° and tilt 10°),
// `+` and `-` zoom a level (Shift: two), and Escape drops a drag.
// Repeats move half as far as the initial press.
@(private = "file")
view_on_key :: proc(self: ^View, code: Key_Code, pressed, repeat: bool, modifiers: Modifiers_State, at: time.Tick) {
	if !pressed {
		return
	}
	if (code == .Key_L || code == .Key_D) && !repeat && modifiers & {.Control, .Super, .Alt} == {} {
		if code == .Key_L {
			controls_toggle_lab(&self.controls)
		} else {
			controls_toggle_perf(&self.controls)
		}
		self.ui_repaint_at = mln_style.clock_now(nil)
		return
	}
	shift := .Shift in modifiers
	levels := 2.0 if shift else 1.0
	pan: [2]f64
	zoom, bearing, pitch: f64
	#partial switch code {
	case .Escape:
		view_gesture(self, mln_engine.Input_Pointer_Cancel{id = 0}, at)
		return
	case .Equal, .Numpad_Add:
		zoom = levels
	case .Minus, .Numpad_Subtract:
		zoom = -levels
	case .Arrow_Left:
		if shift {
			bearing = -15.0
		} else {
			pan = {100.0, 0.0}
		}
	case .Arrow_Right:
		if shift {
			bearing = 15.0
		} else {
			pan = {-100.0, 0.0}
		}
	case .Arrow_Up:
		if shift {
			pitch = 10.0
		} else {
			pan = {0.0, 100.0}
		}
	case .Arrow_Down:
		if shift {
			pitch = -10.0
		} else {
			pan = {0.0, -100.0}
		}
	case:
		return
	}
	factor := 0.5 if repeat else 1.0
	input := mln_engine.Input_Delta {
		discrete = true,
		pan      = pan * factor,
		zoom     = zoom * factor,
		bearing  = bearing * factor,
		pitch    = pitch * factor,
	}
	view_gesture(self, input, at)
}

// The middle of the map, in logical pixels.
@(private = "file", require_results)
view_center :: proc(self: ^View) -> mln_engine.Screen_Coordinate {
	return {f64(self.size.width) / 2.0, f64(self.size.height) / 2.0}
}

// The controls' frame: lays them out with their input, carries out what
// they ask, and draws the map again under them when they changed.
@(private)
view_controls_frame :: proc(self: ^View, now: time.Tick) {
	input := raw_input_clone(&self.ui_window, self.allocator)
	if newer, ok := self.ui_input.?; ok {
		self.ui_input = nil
		raw_input_append(&input, newer)
		raw_input_destroy(&self.ui_window)
		self.ui_window = raw_input_clone(&input, self.allocator)
		raw_input_clear_events(&self.ui_window)
	}
	input.time = time.duration_seconds(saturating_duration_since(now, self.start))

	live_camera := view_live_camera(self)
	mln_example_common.lab_set_live_camera(&self.lab, live_camera)
	mln_example_common.lab_sync_lod(&self.lab, view_map(self))
	if self.lab_snapshot_rev != self.lab.revision {
		virtual.arena_free_all(&self.lab_snapshot_arena)
		self.lab_snapshot = mln_example_common.lab_snapshot(
			&self.lab,
			virtual.arena_allocator(&self.lab_snapshot_arena),
		)
		self.lab_snapshot_rev = self.lab.revision
	}
	adapter := view_adapter_name(self, context.temp_allocator)
	snapshot := mln_engine.map_snapshot(view_map(self), context.temp_allocator)
	north_direction := snapshot.north_direction
	mln_engine.map_snapshot_destroy(&snapshot)
	kinds := KIND_ALL
	shown := Shown {
		styles                 = self.styles,
		style                  = &self.style,
		dark                   = self.active_dark,
		style_name             = self.style_info.name,
		projection             = self.projection,
		projection_overridable = mln_example_common.style_projection_is_geographic(view_map(self)),
		camera                 = live_camera,
		north_direction        = north_direction,
		attributions           = self.style_info.attributions[:],
		backend                = self.kind,
		backends               = kinds[:],
		network                = self.network,
		cache_disabled         = self.cache_disabled,
		adapter                = adapter,
		frame_report           = self.frame_report,
		box_zoom               = self.box_zoom,
		lab                    = &self.lab_snapshot,
	}
	// The window's thread frees the platform's output.
	ui_context_begin_pass(self.ui, input, support.process_allocator())
	actions := controls_show(&self.controls, self.ui, &shown, self.allocator)
	output := ui_context_end_pass(self.ui)
	defer full_output_destroy(&output)

	platform_output := new_clone(output.platform_output, support.process_allocator())
	output.platform_output = {}
	event_loop_proxy_send_event(&self.proxy, User_Event_Ui(platform_output))
	self.ui_repaint_at = nil
	if output.repaint_delay < 3600 * time.Second {
		self.ui_repaint_at = time.tick_add(now, output.repaint_delay)
	}
	paint := self.paint
	// A change of scale needs no new texture: microui's atlas is the same at
	// every scale.
	if !clipped_shapes_equal(output.shapes[:], self.ui_shapes[:]) ||
	   output.pixels_per_point != paint.pixels_per_point {
		clipped_shapes_destroy(&paint.primitives)
		paint.primitives = clipped_shapes_clone(output.shapes[:], paint.contents_allocator)
		paint.pixels_per_point = output.pixels_per_point
		clipped_shapes_destroy(&self.ui_shapes)
		self.ui_shapes = output.shapes
		output.shapes = {}
		self.dirty = true
	}
	for action in actions {
		view_apply(self, action, now)
	}
	delete(actions, self.allocator)
}

// Carries out what the controls ask. Takes ownership of `action`, whose memory
// is the view's allocator's.
@(private)
view_apply :: proc(self: ^View, action: Action, now: time.Tick) {
	action := action
	defer action_destroy(&action, self.allocator)
	map_ := view_map(self)
	switch value in action {
	case Action_Zoom_In:
		view_gesture(self, zoom_step(1.0), now)
	case Action_Zoom_Out:
		view_gesture(self, zoom_step(-1.0), now)
	case Action_Reset_North:
		converter := mln_engine.map_view_converter(map_, self.allocator)
		defer mln_engine.view_converter_destroy(&converter)
		center := mln_engine.view_converter_camera(&converter).center
		target_bearing := mln_engine.view_converter_bearing_for_heading_at(&converter, &center, 0.0) or_else 0.0
		north := mln_engine.Camera_Update {
			mode = .Ease,
			camera = {bearing = target_bearing, pitch = 0.0, roll = 0.0},
			animation = mln_engine.Animation_Options{duration = 500 * time.Millisecond},
			phase = .None,
		}
		mln_engine.gesture_recognizer_step_to(&self.gestures, &north)
	case Action_Select_Style:
		if value < 0 || int(value) >= len(self.styles) {
			return
		}
		style := mln_example_common.style_entry_clone(&self.styles[value], self.allocator)
		camera, has_camera := style.camera.?
		if mln_example_common.lab_active_owns_style(&self.lab) {
			deferred: Maybe(mln_engine.Camera_Update)
			if has_camera {
				deferred = mln_engine.Camera_Update {
					camera = mln_example_common.style_camera_options(camera),
				}
			}
			view_run_lab_effects(
				self,
				mln_example_common.lab_dismiss_style_probe(&self.lab, map_, deferred, self.allocator),
			)
			view_load_style(self, style)
		} else {
			view_load_style(self, style)
			if has_camera {
				mln_engine.gesture_recognizer_step_to(
					&self.gestures,
					&{camera = mln_example_common.style_camera_options(camera)},
				)
			}
		}
	case Action_Set_Projection:
		self.projection = mln_example_common.Projection_Override(value)
		log_edit_failure(mln_example_common.projection_override_apply(self.projection, map_))
	case Action_Select_Probe:
		view_run_lab_effects(self, mln_example_common.lab_select_probe(&self.lab, value.id, map_, self.allocator))
		self.ui_repaint_at = mln_style.clock_now(nil)
	case Action_Set_Probe_Control:
		view_run_lab_effects(
			self,
			mln_example_common.lab_set_control(&self.lab, value.id, value.value, map_, self.allocator),
		)
		self.ui_repaint_at = mln_style.clock_now(nil)
	case Action_Set_Camera_Control:
		view_run_lab_effects(
			self,
			mln_example_common.lab_set_camera_control(&self.lab, value.id, value.value, map_, self.allocator),
		)
		self.ui_repaint_at = mln_style.clock_now(nil)
	case Action_Set_Lod_Control:
		control := value.value
		view_run_lab_effects(
			self,
			mln_example_common.lab_set_lod_control(&self.lab, value.id, &control, map_, self.allocator),
		)
		self.ui_repaint_at = mln_style.clock_now(nil)
	case Action_Set_Tool:
		view_run_lab_effects(
			self,
			mln_example_common.lab_set_tool(&self.lab, value.id, value.on, map_, self.allocator),
		)
		self.ui_repaint_at = mln_style.clock_now(nil)
	case Action_Clear_Popup:
		mln_example_common.lab_clear_popup(&self.lab)
		self.ui_repaint_at = mln_style.clock_now(nil)
	case Action_Set_Network:
		self.network = Network(value)
		log_failure(network_apply(self.network, &self.context_))
	case Action_Disable_Cache:
		self.cache_disabled = bool(value)
		size := 0 if value else mln_engine.DEFAULT_MAX_CACHE_SIZE
		log_failure(mln_engine.context_set_maximum_ambient_cache_size(&self.context_, size))
	case Action_Reset_Cache:
		view_reset_cache(self)
	case Action_Set_Backend:
		self.next_backend = Kind(value)
		self.dirty = true
	}
}

// Renders with `kind` from now on: a new target on a device of its own,
// which loads the tiles again (from the cache).
@(private = "file")
view_switch_backend :: proc(self: ^View, kind: Kind) {
	old := self.kind
	if old == kind {
		return
	}
	// The old target goes first: the window takes one surface at a time.
	// When the new one fails, the old kind takes the window back.
	mln_engine.map_clear_target(view_map(self))
	err := view_reattach(self, kind, nil)
	if err != nil {
		support.log_event(
			.Error,
			LOG_TARGET,
			"Can't switch the render backend",
			{"kind", support.Str(kind_name(kind))},
			{"error", err.message},
		)
		err = view_reattach(self, old, nil)
	}
	if err != nil {
		support.log_event(.Error, LOG_TARGET, "Attaching a render target failed", {"error", err.message})
		self.quit = true
	}
}

// Attaches a surface target of `kind` to the window again, on `device` or
// a new one, after another target let go of it. Takes ownership of `device` on
// every path. nil is success.
@(private = "file", require_results)
view_reattach :: proc(self: ^View, kind: Kind, device: Maybe(mln_engine.Target_Device)) -> (err: mln_style.Error) {
	attach_surface(view_map(self), kind, device, &self.surfaces, self.size, support.arc_clone(self.paint)) or_return
	// The new overlay has none of the controls' textures, and names its GPU
	// again.
	paint_resend_textures(self.paint)
	if renderer, ok := self.paint.renderer.?; ok {
		delete(renderer, self.paint.contents_allocator)
	}
	self.paint.renderer = nil
	self.kind = kind
	// The controls take their textures before the map's next frame.
	self.ui_repaint_at = mln_style.clock_now(nil)
	self.dirty = true
	return nil
}

// Empties the cache database, then the renderer's tiles, glyphs and
// images, so that the map loads them again from the network.
@(private = "file")
view_reset_cache :: proc(self: ^View) {
	if err := mln_engine.context_run_cache_database_operation(&self.context_, .Reset); err == nil {
		support.log_event(.Info, LOG_TARGET, "Reset the cache")
	} else {
		support.log_event(.Error, LOG_TARGET, "Failed to reset the cache", {"error", err.message})
	}
	view_clear_renderer(self)
}

// Drops what the renderer has loaded, so that the next frame loads it
// again.
@(private = "file")
view_clear_renderer :: proc(self: ^View) {
	mln_engine.map_clear_data(view_map(self))
	self.dirty = true
}

// The time the session took for a frame, `duration` in milliseconds, waiting
// for the surface's texture included, logged and shown in the controls' panel
// once a second.
@(private = "file")
view_report :: proc(self: ^View, duration: f32) {
	self.frames += 1
	self.frame_time += duration
	elapsed := time.duration_seconds(saturating_duration_since(mln_style.clock_now(nil), self.last_reported))
	if elapsed < 1.0 {
		return
	}
	fps := f64(self.frames) / elapsed
	self.frame_time /= f32(self.frames)
	delete(self.frame_report, self.allocator)
	self.frame_report = fmt.aprintf("Frame time: %.2f ms (%.0f fps)", self.frame_time, fps, allocator = self.allocator)
	support.log_event(
		.Info,
		LOG_TARGET,
		"Frame time",
		{"frame_time_ms", fmt.tprintf("%.2f", self.frame_time)},
		{"fps", fmt.tprintf("%.0f", fps)},
	)
	self.frames = 0
	self.frame_time = 0.0
	self.last_reported = mln_style.clock_now(nil)
}

// Logs a one-line summary when a style finishes loading.
@(private = "file")
view_log_loaded_style :: proc(self: ^View, info: ^Style_Info) {
	label := "(unnamed)"
	if benchmark, ok := &self.benchmark.?; ok {
		label = fmt.tprintf("\"%s\"", benchmark_name(benchmark))
	} else if self.style.name != "" {
		label = fmt.tprintf("\"%s\"", self.style.name)
	} else if info.name != "" {
		label = fmt.tprintf("\"%s\"", info.name)
	} else if url, has_url := self.style.source.(mln_example_common.Style_Source_Url); has_url && url != "" {
		label = string(url)
	}
	support.log_event(
		.Info,
		LOG_TARGET,
		"Loaded style",
		{"style", support.Str(label)},
		{"layers", u64(info.layers)},
		{"sources", u64(info.sources)},
	)
}

// The checks after each frame: the gesture test, the readback and the
// quit timer.
@(private = "file")
view_after_frame :: proc(self: ^View) {
	if self.style_loaded {
		view_run_gesture_test(self)
	}

	if self.readback_path != nil && self.idle && self.style_loaded && len(self.lab_fetches) == 0 {
		view_read_back(self)
	}

	if tick_is_due(self.quit_at, mln_style.clock_now(nil)) {
		support.log_event(.Info, LOG_TARGET, "--quit-after: closing the window")
		self.quit = true
	}
}

// Writes the map to the readback's file, rendered into an offscreen target
// on the window's device once everything has loaded. The window's surface
// target is detached meanwhile, and reattached on the same device unless
// the window is closing.
@(private)
view_read_back :: proc(self: ^View) {
	path, has_path := self.readback_path.?
	self.readback_path = nil
	attached := mln_engine.map_device(view_map(self))
	if !has_path || attached == nil {
		return
	}
	device := mln_engine.target_device_clone(attached)
	mln_engine.map_clear_target(view_map(self))
	image, err := read_offscreen(
		view_map(self),
		mln_engine.target_device_clone(&device),
		self.size,
		READBACK_TIMEOUT,
		self.allocator,
	)
	if err == nil {
		png := mln_engine.encode_png(&image, self.allocator)
		if write_err := os.write_entire_file(path, png[:]); write_err == nil {
			support.log_event(
				.Info,
				LOG_TARGET,
				"Read back the map",
				{"width", u64(image.size.width)},
				{"height", u64(image.size.height)},
				{"path", path},
			)
		} else {
			reason := strings.builder_make(context.temp_allocator)
			support.write_rust_io_error(&reason, write_err)
			support.log_event(
				.Error,
				LOG_TARGET,
				"Failed to write the readback",
				{"path", path},
				{"error", strings.to_string(reason)},
			)
		}
		delete(png)
		mln_style.bitmap_image_destroy(&image)
	} else {
		support.log_event(.Error, LOG_TARGET, "Failed to read the map back", {"error", err.message})
	}
	if self.quit {
		mln_engine.target_device_destroy(&device)
		return
	}
	if attach_err := view_reattach(self, self.kind, device); attach_err != nil {
		support.log_event(.Error, LOG_TARGET, "Attaching a render target failed", {"error", attach_err.message})
		self.quit = true
	}
}

// Scripted input (`--gesture-test`).
@(private)
Gesture_Test :: struct {
	step:    int,
	next_at: Maybe(time.Tick),
}

// Once the style is loaded, feeds a scripted sequence of messages (drag,
// scroll, double click, rotate, pitch, trackpad pinch, keys) through the
// same handlers as the window's, and the controls' actions, logs the
// camera after each, resizes the window, switches through the
// platform's backends back to the first where there are several, then
// closes.
@(private)
view_run_gesture_test :: proc(self: ^View) {
	test, ok := &self.gesture_test.?
	if !ok {
		return
	}
	now := mln_style.clock_now(nil)
	if test.next_at != nil && !tick_is_due(test.next_at, now) {
		return
	}
	test.next_at = time.tick_add(now, 1500 * time.Millisecond)
	step := test.step
	test.step += 1

	center := view_center(self)
	inputs := make([dynamic]mln_engine.Input, context.temp_allocator)
	keys := make([dynamic]Key_Code, context.temp_allocator)
	actions := make([dynamic]Action, context.temp_allocator)
	down :: proc(center: [2]f64, drag_action: mln_engine.Drag_Action) -> mln_engine.Input {
		return mln_engine.Input_Pointer_Down{id = 0, kind = .Mouse, position = center, drag_action = drag_action}
	}
	drag :: proc(
		inputs: ^[dynamic]mln_engine.Input,
		center: [2]f64,
		drag_action: mln_engine.Drag_Action,
		dx, dy: f64,
	) {
		append(inputs, mln_engine.Input_Pointer_Move{id = 0, position = center}, down(center, drag_action))
		for i in 1 ..= 10 {
			t := f64(i) / 10.0
			append(inputs, mln_engine.Input_Pointer_Move{id = 0, position = {center.x + dx * t, center.y + dy * t}})
		}
		append(inputs, mln_engine.Input_Pointer_Up{id = 0, position = {center.x + dx, center.y + dy}})
	}
	wheel :: proc(inputs: ^[dynamic]mln_engine.Input, center: [2]f64, discrete: bool, zoom: f64, count: int) {
		for _ in 0 ..< count {
			append(inputs, mln_engine.Input_Delta{anchor = center, discrete = discrete, zoom = zoom})
		}
	}
	// A trackpad pinch's update, as the host sends it: zoom levels, and
	// the fingers' clockwise turn as a bearing the other way.
	pinch :: proc(center: [2]f64, zoom, rotation: f64) -> mln_engine.Input {
		return mln_engine.Input_Delta{anchor = center, discrete = false, zoom = zoom, bearing = -rotation}
	}
	name: string
	switch step {
	case 0:
		name = "start"
	case 1:
		name = "drag (pan, then glide) by (200, 100)"
		drag(&inputs, center, .Pan, 200.0, 100.0)
	case 2:
		name = "scroll up 5 wheel detents (eased)"
		wheel(&inputs, center, true, 1.0 / 3.0, 5)
	case 3:
		name = "scroll down 2 wheel detents (eased)"
		wheel(&inputs, center, true, -1.0 / 3.0, 2)
	case 4:
		name = "scroll a trackpad up 240 px"
		wheel(&inputs, center, false, 0.1, 8)
	case 5:
		name = "double click (zoom in, animated)"
		append(
			&inputs,
			mln_engine.Input_Pointer_Move{id = 0, position = center},
			down(center, .Pan),
			mln_engine.Input_Pointer_Up{id = 0, position = center},
			down(center, .Pan),
			mln_engine.Input_Pointer_Up{id = 0, position = center},
		)
	case 6:
		name = "ctrl+drag (rotate)"
		drag(&inputs, center, .Rotate, 150.0, 0.0)
	case 7:
		name = "right drag up (tilt)"
		drag(&inputs, center, .Rotate, 0.0, -120.0)
	case 8:
		name = "shift+drag (box zoom)"
		drag(&inputs, center, .Box_Zoom, 200.0, 150.0)
	case 9:
		name = "trackpad pinch (zoom out half a level, turn 20 degrees counterclockwise, then glide)"
		for _ in 0 ..< 10 {
			append(&inputs, pinch(center, -0.05, -2.0))
		}
		append(&inputs, mln_engine.Input_Delta_End{fling = nil})
	case 10:
		name = "key Right (pan, animated)"
		append(&keys, Key_Code.Arrow_Right)
	case 11:
		name = "compass (reset north and tilt, animated)"
		append(&actions, Action_Reset_North{})
	case 12:
		name = "key - (zoom out, animated)"
		append(&keys, Key_Code.Minus)
	case 13:
		name = "zoom in button (animated)"
		append(&actions, Action_Zoom_In{})
	case 14:
		event_loop_proxy_send_event(&self.proxy, User_Event_Request_Size{800.0, 600.0})
		name = "window resize to 800x600"
	case:
		if len(KIND_ALL) > 1 && 15 <= step && step < 15 + len(KIND_ALL) {
			name = "switch to the next backend"
			append(&actions, Action_Set_Backend(kind_next(self.kind)))
		} else {
			support.log_event(.Info, LOG_TARGET, "Gesture test: done")
			self.gesture_test = nil
			self.quit = true
			return
		}
	}
	// Each step's inputs, 16 ms apart (the recognizer measures release
	// velocities and double clicks with their times).
	at := now
	for input in inputs {
		view_handle(self, Message_Input{input, at})
		at = time.tick_add(at, 16 * time.Millisecond)
	}
	for code in keys {
		view_handle(self, Message_Key{code = code, pressed = true, repeat = false, at = at})
	}
	for action in actions {
		view_apply(self, action, at)
	}
	// The camera once the step's commands ran.
	camera := mln_engine.map_camera(view_map(self))
	support.log_event(
		.Info,
		LOG_TARGET,
		"Gesture test step",
		{"step", u64(step)},
		{"name", support.Str(name)},
		{"lat", fmt.tprintf("%.5f", camera.center.lat)},
		{"lon", fmt.tprintf("%.5f", camera.center.lon)},
		{"zoom", fmt.tprintf("%.3f", camera.zoom)},
		{"bearing", fmt.tprintf("%.1f", camera.bearing)},
		{"pitch", fmt.tprintf("%.1f", camera.pitch)},
	)
}

// A discrete delta that zooms `levels` around the camera's center, as a
// button or a key does.
@(private = "file", require_results)
zoom_step :: proc(levels: f64) -> mln_engine.Input {
	return mln_engine.Input_Delta{discrete = true, zoom = levels}
}

// The bound options that toggle trackball globe panning and free bearing.
@(private, require_results)
free_bearing_options :: proc(free_bearing: bool) -> mln_engine.Camera_Settings_Options {
	return {
		globe_pan_mode = .Trackball if free_bearing else .Turntable,
		bearing = mln_engine.Bearing_Limit(mln_engine.Bearing_Limit_Free{}) if free_bearing else mln_engine.BEARING_LIMIT_DEFAULT,
	}
}
