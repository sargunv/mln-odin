package mln_examples_web// lint: os-token (a module for browsers alone)

import "core:strings"
import "core:time"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_example_common "mln:examples/common"
import mln_projections "mln:plugins/projections"
import mln_style "mln:style"
import "mln:support"
import web "mln:sys/web"

// The map of the module, one for its lifetime, and what the page's scripts call.
//
// Work of the map's that no frame waits for, finished requests and the tiles'
// layout, runs in the slices of the engine's pump. So does what the map makes of it, a
// step of the pump here, so that each step of a load starts the next one at once rather
// than in an animation frame. The script asks for animation frames only while the map has
// something to do in them: `map_next_frame` says when that is, and `frame_wanted` when
// that step changed it.
//
// Times are in milliseconds on the clock of the page's `performance.now()`,
// positions in CSS pixels from the canvas's top left corner, and a text that the
// script gives is a `cstring` of `Module.putText`, which the module frees.

@(private = "file")
LOG_TARGET :: "mln_examples_web::map"

// How far the camera tilts, in degrees: past the map's default of 60, to look
// across terrain.
@(private = "file")
MAX_PITCH :: 85.0

foreign import mln_example_web "mln_example_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_example_web {
	// `map_start` ended: with why the browser can't draw the map, or no text.
	started :: proc(error: [^]u8, size: i32) ---
	// The map wants its next animation frame at `at`, as `map_next_frame` gives it, or
	// waits. It comes from within the module, so the script must not call it now.
	frame_wanted :: proc(at: f64) ---
	// The camera of the frame that was drawn, when it moved.
	camera_moved :: proc(latitude, longitude, zoom, bearing, pitch: f64) ---
	// The box that a drag zooms to, when it changed; no `shown` once it is gone.
	box_changed :: proc(shown: b32, x0, y0, x1, y1: f64) ---
	// The attributions of the style's sources, HTML that has a line for each.
	attributions_changed :: proc(text: [^]u8, size: i32) ---
	// Everything that the view shows has loaded and is drawn.
	loaded :: proc() ---
	// The style couldn't be loaded.
	style_failed :: proc(text: [^]u8, size: i32) ---
}

// What came of an animation frame, as page/map-runtime.js numbers it.
@(private = "file")
Frame_Outcome :: enum i32 {
	Unchanged,
	Drawn,
	// Drawing failed, and the map is of no more use.
	Failed,
	// As `Failed`, because the browser lost the device.
	Device_Lost,
}

@(private = "file")
Web_Map :: struct {
	context_:      mln_engine.Context, // Owned.
	gestures:      mln_engine.Gesture_Recognizer(mln_engine.Map), // Owned.
	// The terrain that the style gets once it loads.
	terrain:       Maybe(mln_example_common.Terrain), // Owned.
	style_loaded:  bool, // A style loaded, and hasn't got its terrain yet.
	style_changed: bool, // The style's sources may have other attributions.
	force:         bool, // The next frame draws even when nothing changed.
	pointers:      [dynamic]u32, // Owned. Those that went down and didn't lift.
	camera:        [5]f64, // What `camera_moved` last had.
	box:           Maybe([2]mln_engine.Screen_Coordinate), // As `box_changed` last had it.
	step_time:     time.Duration, // What the pump's step took since `map_take_work`.
}

// Only the module's one thread reads and writes it. Nil before `map_start` and
// where that failed.
@(private = "file")
web_map: ^Web_Map

main :: proc() {
	context = support.thread_context(support.process_allocator())
	mln_engine.web_start()
}

// Makes the map, `width * height` CSS pixels at `pixel_ratio`, and attaches it to
// `canvas`. `started` tells the end, on a later turn of the event loop unless it
// fails at once. Takes ownership of `canvas`.
//
// A `checked` map can be compared with a render test's: its glyphs come from the style
// alone, and it tilts to `MAX_PITCH` at every zoom.
@(export, private = "file")
map_start :: proc "c" (canvas: web.Object, width, height: u32, pixel_ratio: f64, checked: b32) {
	context = support.thread_context(support.process_allocator())
	if err := start(canvas, {max(width, 1), max(height, 1)}, pixel_ratio, bool(checked)); err != nil {
		started(raw_data(err.message), i32(len(err.message)))
	}
}

// Leaves what it made of the map when it fails, as the page then lets the whole
// module go, or tries another canvas once. The error lives in temp memory.
@(private = "file")
start :: proc(canvas: web.Object, size: mln_style.Size, pixel_ratio: f64, checked: bool) -> (err: mln_style.Error) {
	surface := mln_engine.device_surface_web_canvas(canvas) or_return
	self := new(Web_Map)
	self.pointers = make([dynamic]u32)
	self.force = true
	options: mln_engine.Context_Options
	self.context_ = mln_engine.context_with_registry(&options, registry()) or_return
	map_options := mln_engine.MAP_OPTIONS_DEFAULT
	map_options.size = size
	map_options.scale_factor = pixel_ratio
	map_options.local_ideographs = !checked
	map_options.system_fonts = !checked
	made := mln_engine.context_create_map(&self.context_, map_options) or_return
	self.gestures = mln_engine.gesture_recognizer_make(made, mln_engine.map_destroy)
	map_ := &self.gestures.camera
	settings := mln_engine.Camera_Settings_Options {
		max_pitch = mln_engine.pitch_limit_default_with_max(MAX_PITCH),
	}
	if checked {
		settings = {
			max_pitch  = mln_engine.Pitch_Limit(MAX_PITCH),
			bearing    = mln_engine.Bearing_Limit(mln_engine.Bearing_Limit_Free{}),
			elasticity = mln_engine.CAMERA_ELASTICITY_NONE,
		}
	}
	log_failure(mln_engine.map_set_camera_settings(map_, &settings))
	mln_engine.map_set_waker(map_, support.arc_closure_from_proc(proc(env: rawptr) {mln_engine.pump_wake()}))
	mln_engine.map_set_target_async(map_, mln_engine.Map_Target_Surface{size = size, surface = surface}, {
		call = proc(env: rawptr, err: mln_style.Error) {
			message := err.message if err != nil else ""
			if err == nil {
				web_map = (^Web_Map)(env)
				step := mln_engine.pump_add({call = pump_step, env = env})
				mln_engine.pump_step_detach(&step)
			}
			started(raw_data(message), i32(len(message)))
		},
		env = self,
	})
	return nil
}

// The built-in types, and the projections that styles of the catalog are in.
// Returns a strong reference.
@(private = "file", require_results)
registry :: proc() -> ^mln_engine.Registry {
	builder := mln_engine.registry_builder_make()
	mln_engine.registry_builder_enable_experimental_style(&builder)
	builtins_err := mln_builtins.register_builtins(&builder)
	assert(builtins_err == nil, "the built-ins register into an empty builder")
	polar_err := mln_engine.registry_builder_add_projection_plugin(
		&builder,
		mln_projections.epsg3413_plugin_make(),
		&mln_projections.epsg3413_plugin_type,
	)
	assert(polar_err == nil, "EPSG:3413 registers once")
	plate_err := mln_engine.registry_builder_add_projection_plugin(
		&builder,
		mln_projections.Epsg4326_Plugin{},
		&mln_projections.epsg4326_plugin_type,
	)
	assert(plate_err == nil, "EPSG:4326 registers once")
	return mln_engine.registry_builder_build(builder)
}

// Runs tile workers for a session of another instance's map, as page/tile-worker.js asks.
@(export, private = "file")
serve_tile_worker :: proc "c" (session, data_cache_bytes: i32) {
	context = support.thread_context(support.process_allocator())
	mln_engine.web_tile_worker_serve(session, registry(), data_cache_bytes)
}

@(private = "file")
log_failure :: proc(err: mln_style.Error) {
	if err != nil {
		support.log_event(.Error, LOG_TARGET, "The map refused a command", {"error", err.message})
	}
}

// Loads the style at `url`, or the document `json_` where that isn't nil, and adds
// `terrain` to it once it loads: an entry's of the catalog, as JSON, or nil.
@(export, private = "file")
map_set_style :: proc "c" (url, json_, terrain: cstring) {
	context = support.thread_context(support.process_allocator())
	defer free_all(context.temp_allocator)
	self := web_map
	if previous, ok := &self.terrain.?; ok {
		mln_example_common.terrain_destroy(previous)
		self.terrain = nil
	}
	if text, ok := support.js_text_take(terrain, context.temp_allocator); ok {
		parsed, err := mln_example_common.terrain_parse(text)
		if message, failed := err.?; failed {
			support.log_event(.Error, LOG_TARGET, "The style's terrain isn't valid", {"error", message})
		} else {
			self.terrain = parsed
		}
	}
	if text, ok := support.js_text_take(url, context.temp_allocator); ok {
		mln_engine.map_set_style_url(&self.gestures.camera, text)
	}
	if text, ok := support.js_text_take(json_, context.temp_allocator); ok {
		// `style_failed` tells an error, which an event has too.
		mln_engine.map_load_style_json(&self.gestures.camera, text)
	}
}

@(export, private = "file")
map_jump_to :: proc "c" (latitude, longitude, zoom, bearing, pitch: f64) {
	context = support.thread_context(support.process_allocator())
	defer free_all(context.temp_allocator)
	camera := mln_engine.Camera_Options {
		zoom    = zoom,
		bearing = bearing,
		pitch   = pitch,
	}
	if center, err := mln_style.lat_lng_make(latitude, longitude); err == nil {
		camera.center = center
	}
	mln_engine.map_update_camera(&web_map.gestures.camera, &{camera = camera})
}

// Eases to north up, the grid's where the projection has no north there, without a
// tilt.
@(export, private = "file")
map_reset_north :: proc "c" () {
	context = support.thread_context(support.process_allocator())
	converter := mln_engine.map_view_converter(&web_map.gestures.camera)
	defer mln_engine.view_converter_destroy(&converter)
	center := mln_engine.map_camera(&web_map.gestures.camera).center
	bearing, has_north := mln_engine.view_converter_bearing_for_heading_at(&converter, &center, 0)
	mln_engine.gesture_recognizer_step_to(
		&web_map.gestures,
		&{
			mode = .Ease,
			camera = {bearing = bearing if has_north else 0, pitch = 0, roll = 0},
			animation = {duration = 500 * time.Millisecond},
		},
	)
}

// Sizes the map and the canvas.
@(export, private = "file")
map_resize :: proc "c" (width, height: u32, pixel_ratio: f64) {
	context = support.thread_context(support.process_allocator())
	defer free_all(context.temp_allocator)
	log_failure(
		mln_engine.map_resize(
			&web_map.gestures.camera,
			{size = {max(width, 1), max(height, 1)}, scale_factor = pixel_ratio},
		),
	)
}

// Takes the map's news in each slice of the engine's pump, without drawing.
@(private = "file")
pump_step :: proc(env: rawptr, deadline: time.Tick) -> bool {
	self := (^Web_Map)(env)
	began := mln_style.clock_now(nil)
	take_news(self)
	frame_wanted(next_frame(self))
	self.step_time += time.tick_diff(began, mln_style.clock_now(nil))
	return true
}

// Takes the map's events, and gives a style that has loaded its terrain.
@(private = "file")
take_news :: proc(self: ^Web_Map) {
	take_events(self)
	if self.style_loaded {
		self.style_loaded = false
		if terrain, ok := &self.terrain.?; ok {
			log_failure(mln_example_common.add_terrain(&self.gestures.camera, terrain))
		}
	}
}

// One animation frame at `now`: moves the camera along what the gestures started,
// takes the map's news, and draws if there is something new to draw.
@(export, private = "file")
map_frame :: proc "c" (now: f64) -> Frame_Outcome {
	context = support.thread_context(support.process_allocator())
	defer free_all(context.temp_allocator)
	self := web_map
	map_ := &self.gestures.camera
	take_events(self)
	mln_engine.gesture_recognizer_tick(&self.gestures, now)
	drop_gesture_events(self)
	take_news(self)
	if !self.force && !mln_engine.map_has_pending_update(map_) {
		return .Unchanged
	}
	mode := mln_engine.Demand_Mode.Force if self.force else .If_Changed
	self.force = false
	result, err := mln_engine.map_render(map_, mode)
	defer mln_engine.frame_result_destroy(&result)
	if err != nil {
		support.log_event(.Error, LOG_TARGET, "Drawing a frame failed", {"error", err.message})
		return .Device_Lost if err.kind == .Target_Lost else .Failed
	}
	take_events(self)
	if self.style_changed {
		self.style_changed = false
		tell_attributions(map_)
	}
	tell_camera(self)
	switch result.disposition {
	case .Rendered:
		return .Drawn
	case .Failed:
		return .Failed
	case .Target_Not_Ready:
		self.force |= mode == .Force
	case .No_Update, .Superseded:
	}
	return .Unchanged
}

// When the map needs its next animation frame: 0 for as soon as there is one, a
// time to come, or -1 while it waits only for what `frame_wanted` announces.
@(export, private = "file")
map_next_frame :: proc "c" () -> f64 {
	context = support.thread_context(support.process_allocator())
	return next_frame(web_map)
}

@(private = "file")
next_frame :: proc(self: ^Web_Map) -> f64 {
	map_ := &self.gestures.camera
	if self.style_loaded || self.force || mln_engine.map_has_pending_update(map_) {
		return 0
	}
	next := f64(-1)
	if at, ok := map_.repaint_at.?; ok {
		// A tick counts the nanoseconds of `performance.now()`.
		next = support.max_num(f64(at._nsec) / 1e6, 0)
	}
	switch tick in mln_engine.gesture_recognizer_next_tick(&self.gestures).? or_else f64(-1) {
	case mln_engine.Next_Tick_Frame:
		return 0
	case f64:
		if tick >= 0 {
			next = support.min_num(next, tick) if next >= 0 else tick
		}
	}
	return next
}

// How long the module worked for the map outside the page's calls since the last call of
// this, in milliseconds: on tiles that no tile worker lays out, and in `pump_step`.
@(export, private = "file")
map_take_work :: proc "c" () -> f64 {
	context = support.thread_context(support.process_allocator())
	taken := mln_engine.pump_take_pool_time() + web_map.step_time
	web_map.step_time = 0
	return time.duration_milliseconds(taken)
}

// What examples/web/check asks for, which page/questions.js answers.

// Has the next animation frame draw, also when nothing changed.
@(export, private = "file")
map_redraw :: proc "c" () {
	web_map.force = true
}

// Whether the style and every tile and resource that the view needs are loaded and
// drawn.
@(export, private = "file")
map_is_loaded :: proc "c" () -> b32 {
	context = support.thread_context(support.process_allocator())
	snapshot := mln_engine.map_snapshot(&web_map.gestures.camera)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	return b32(snapshot.fully_loaded)
}

@(export, private = "file")
map_panic :: proc "c" () {
	context = support.thread_context(support.process_allocator())
	panic("the page was asked for this panic")
}

// Takes what the map reports, and tells the script what the page shows of it.
@(private = "file")
take_events :: proc(self: ^Web_Map) {
	map_ := &self.gestures.camera
	events := mln_engine.map_drain_events(map_)
	defer delete(events)
	mln_engine.map_drain_command_ends(map_)
	for &event in events {
		defer mln_engine.map_event_destroy(&event, map_.allocator)
		#partial switch value in event {
		case mln_engine.Map_Event_Style_Loaded:
			self.style_loaded = true
			self.style_changed = true
		case mln_engine.Map_Event_Source_Changed:
			self.style_changed = true
		case mln_engine.Map_Event_Loading_Finished:
			loaded()
		case mln_engine.Map_Event_Loading_Failed:
			text := strings.builder_make(context.temp_allocator)
			mln_style.style_load_error_format(&text, value.error)
			style_failed(raw_data(text.buf), i32(len(text.buf)))
		}
	}
}

@(private = "file")
tell_attributions :: proc(map_: ^mln_engine.Map) {
	text := strings.builder_make(context.temp_allocator)
	sources := mln_style.source_list_iter(map_.style.style.sources)
	for source in mln_style.source_list_iter_next(&sources) {
		attribution := mln_engine.registry_source_attribution(
			map_.registry,
			source,
			context.temp_allocator,
		) or_continue
		if attribution != "" {
			strings.write_string(&text, attribution)
			strings.write_byte(&text, '\n')
		}
	}
	attributions_changed(raw_data(text.buf), i32(len(text.buf)))
}

@(private = "file")
tell_camera :: proc(self: ^Web_Map) {
	camera := mln_engine.map_camera(&self.gestures.camera)
	next := [5]f64{camera.center.lat, camera.center.lon, camera.zoom, camera.bearing, camera.pitch}
	if next != self.camera {
		self.camera = next
		camera_moved(next[0], next[1], next[2], next[3], next[4])
	}
}

// Input

// The kinds of a pointer, as page/main.js numbers a DOM event's
// `pointerType`.
@(private = "file")
Dom_Pointer_Kind :: enum i32 {
	Mouse,
	Touch,
	Pen,
}

// The keys that move the map, as page/main.js numbers them.
@(private = "file")
Dom_Key :: enum i32 {
	Escape,
	Zoom_In,
	Zoom_Out,
	Left,
	Right,
	Up,
	Down,
}

// The modifier keys that were held, as page/main.js packs them.
@(private = "file")
Dom_Modifiers :: distinct bit_set[enum {
	Shift,
	Control,
};i32]

// What held keys do: Ctrl rotates and tilts on a drag, and Shift zooms to a box on
// a drag and out on a double click.
@(private = "file")
key_modes :: proc(modifiers: Dom_Modifiers) -> mln_engine.Modes {
	shift := .Shift in modifiers
	return {rotate = .Control in modifiers, box_zoom = shift, zoom_out = shift}
}

// A pointer went down: `button` is the DOM event's, 0 the primary one and 2 the
// secondary one, which rotates and tilts.
@(export, private = "file")
map_pointer_down :: proc "c" (
	id: u32,
	kind: Dom_Pointer_Kind,
	button: i32,
	x, y: f64,
	modifiers: Dom_Modifiers,
	at: f64,
) {
	context = support.thread_context(support.process_allocator())
	drag_action: mln_engine.Drag_Action
	switch button {
	case 0:
		drag_action = .Pan
	case 2:
		drag_action = .Rotate
	case:
		return
	}
	pointer_kind: mln_engine.Pointer_Kind
	switch kind {
	case .Mouse:
		pointer_kind = .Mouse
	case .Touch:
		pointer_kind = .Touch
	case .Pen:
		pointer_kind = .Pen
	}
	self := web_map
	gesture(self, key_modes(modifiers), at)
	append(&self.pointers, id)
	gesture(
		self,
		mln_engine.Input_Pointer_Down {
			id = id,
			kind = pointer_kind,
			position = {x, y},
			drag_action = drag_action,
			flags = mln_engine.pointer_flags_for_kind(pointer_kind),
		},
		at,
	)
}

@(export, private = "file")
map_pointer_move :: proc "c" (id: u32, x, y: f64, at: f64) {
	context = support.thread_context(support.process_allocator())
	gesture(web_map, mln_engine.Input_Pointer_Move{id = id, position = {x, y}}, at)
}

@(export, private = "file")
map_pointer_up :: proc "c" (id: u32, x, y: f64, at: f64) {
	context = support.thread_context(support.process_allocator())
	forget_pointer(web_map, id)
	gesture(web_map, mln_engine.Input_Pointer_Up{id = id, position = {x, y}}, at)
}

// The browser took the pointer away.
@(export, private = "file")
map_pointer_cancel :: proc "c" (id: u32, at: f64) {
	context = support.thread_context(support.process_allocator())
	forget_pointer(web_map, id)
	gesture(web_map, mln_engine.Input_Pointer_Cancel{id = id}, at)
}

@(private = "file")
forget_pointer :: proc(self: ^Web_Map, id: u32) {
	for pointer, i in self.pointers {
		if pointer == id {
			unordered_remove(&self.pointers, i)
			return
		}
	}
}

// A wheel turned by `amount`, which page/wheel.js reads from the DOM event:
// `notches` of a mouse wheel, a third of a level each and eased, or the pixels of
// continuous scrolling, 1/300 of a level each. More than 0 scrolls down, which
// zooms out. With Ctrl, which browsers add to a trackpad's pinch, a pixel is 1/100
// of a level.
@(export, private = "file")
map_wheel :: proc "c" (x, y: f64, notches: b32, amount: f64, modifiers: Dom_Modifiers, at: f64) {
	context = support.thread_context(support.process_allocator())
	self := web_map
	pinch := .Control in modifiers
	zoom := -amount / (3 if notches else 100 if pinch else 300)
	// The momentum of a trackpad's scrolling has no end that the page hears of, so it
	// must not go past the zoom's limits, where the map would stay stretched.
	if !notches && !pinch {
		to_min, to_max := mln_engine.gesture_camera_zoom_headroom(&self.gestures.camera.gesture_camera)
		zoom = support.clamp_nan(zoom, support.min_num(to_min, 0), support.max_num(to_max, 0))
		if zoom == 0 {
			return
		}
	}
	gesture(
		self,
		mln_engine.Input_Delta{anchor = mln_engine.Screen_Coordinate{x, y}, discrete = bool(notches), zoom = zoom},
		at,
	)
}

// A key went down, or repeats while it is held, which moves half as far. The
// arrows pan by 100 pixels, or with Shift turn by 15 degrees and tilt by 10; plus
// and minus zoom by a level, or with Shift by two; Escape drops a drag.
@(export, private = "file")
map_key :: proc "c" (key: Dom_Key, modifiers: Dom_Modifiers, repeat: b32, at: f64) {
	context = support.thread_context(support.process_allocator())
	self := web_map
	gesture(self, key_modes(modifiers), at)
	shift := .Shift in modifiers
	delta := mln_engine.Input_Delta {
		discrete = true,
	}
	switch key {
	case .Escape:
		cancel_pointers(self, at)
		return
	case .Zoom_In:
		delta.zoom = 2 if shift else 1
	case .Zoom_Out:
		delta.zoom = -2 if shift else -1
	case .Left:
		if shift {delta.bearing = -15} else {delta.pan.x = 100}
	case .Right:
		if shift {delta.bearing = 15} else {delta.pan.x = -100}
	case .Up:
		if shift {delta.pitch = 10} else {delta.pan.y = 100}
	case .Down:
		if shift {delta.pitch = -10} else {delta.pan.y = -100}
	}
	if repeat {
		delta.pan *= 0.5
		delta.zoom *= 0.5
		delta.bearing *= 0.5
		delta.pitch *= 0.5
	}
	gesture(self, delta, at)
}

// A modifier key went down or up; `modifiers` are held now.
@(export, private = "file")
map_modifiers :: proc "c" (modifiers: Dom_Modifiers, at: f64) {
	context = support.thread_context(support.process_allocator())
	gesture(web_map, key_modes(modifiers), at)
}

// The canvas lost the focus, and the pointers and keys end.
@(export, private = "file")
map_blur :: proc "c" (at: f64) {
	context = support.thread_context(support.process_allocator())
	gesture(web_map, mln_engine.Modes{}, at)
	cancel_pointers(web_map, at)
}

@(private = "file")
cancel_pointers :: proc(self: ^Web_Map, at: f64) {
	for id in self.pointers {
		gesture(self, mln_engine.Input_Pointer_Cancel{id = id}, at)
	}
	clear(&self.pointers)
}

@(private = "file")
gesture :: proc(self: ^Web_Map, input: mln_engine.Input, at: f64) {
	mln_engine.gesture_recognizer_handle(&self.gestures, input, at)
	drop_gesture_events(self)
	box := mln_engine.gesture_recognizer_box_zoom(&self.gestures)
	if box != self.box {
		self.box = box
		corners, shown := box.?
		box_changed(b32(shown), corners[0].x, corners[0].y, corners[1].x, corners[1].y)
	}
}

// The page does nothing on taps and long presses but what the map does itself.
@(private = "file")
drop_gesture_events :: proc(self: ^Web_Map) {
	delete(mln_engine.gesture_recognizer_take_events(&self.gestures))
}
