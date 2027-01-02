package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// The map owns its style versions, its transform and its style loader. An
// edit reacts in the call that makes it; the loader and the renderer report
// through queues that the map drains in `map_process_events`.

// How many times the terrain may move the camera while a still image
// waits, before the map stops following it for that image: a camera whose
// ground changes with each move would otherwise never settle.
@(private)
MAX_GROUND_MOVES_PER_STILL :: u32(8)

// The camera options of `style`'s default camera, which the map jumps to
// once the style loads, unless a camera command came first.
@(require_results)
style_camera :: proc(style: ^mln_style.Style) -> Camera_Options {
	camera := style.default_camera
	return {
		center = camera.center,
		center_altitude = camera.center_altitude,
		zoom = camera.zoom,
		bearing = camera.bearing,
		pitch = camera.pitch,
		roll = camera.roll,
	}
}

// How long a continuous map waits to draw again after the first of a run
// of frames that failed on the GPU, in case the failure passes.
@(private = "file")
RETRY_DELAY :: 200 * time.Millisecond

// The type of `Map.tiles_dirty`: whether an attached renderer has finished tile
// or glyph replies to receive. The waker that the map gives its renderer shares
// it. Crosses threads.
@(private)
Map_Tiles_Dirty :: struct {
	using arc: support.Arc,
	dirty:     bool, // atomic
}

// The type of `Map.waker_slot`: the waker of the map's owner. The waker that
// the map gives its renderer shares it and runs what it holds. The last
// `support.arc_release` releases the waker. Crosses threads.
@(private)
Map_Waker_Slot :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	waker:     ^Event_Queue_Waker, // guarded by mutex. Strong; nil for none.
}

// How a still image ended: with a complete frame where `err` is nil.
@(private = "file")
Map_Still_Result :: struct {
	err: mln_style.Error, // Owned: a clone from the map's allocator.
}

// The two versions of the style that `map_react_to_change` compares.
@(private = "file")
Style_Versions :: struct {
	before: ^mln_style.Style, // Borrowed: valid for the call.
	after:  ^mln_style.Style, // Borrowed: valid for the call.
}

// What the resolver of `map_share_projection_with_transform` captures. Crosses
// threads.
@(private = "file")
Style_Projection_Env :: struct {
	style_projection: ^mln_style.Projection, // Strong.
	registry:         ^mln_style.Style_Registry, // Strong.
	tile_mode:        bool,
}

// A single-owner map: its style, camera, feature state, updates, and an
// optional attached GPU render target on one thread.
//
// Created from a shared `Context` via `context_create_map` (or standalone via
// `map_make` / `map_with_file_source` for headless style and camera work).
// Call `map_set_target` to attach a GPU target and draw frames directly with
// `map_render` or `map_render_still`; renderer events drain synchronously
// into the map without an actor thread.
//
// Free it with `map_destroy`. Nothing keeps a map's address, so it can move
// between calls.
Map :: struct {
	// Drop order: tear down GPU target/renderer first, then style/requests,
	// then shared context.
	attached:                  Maybe(Attached_Target), // Owned.
	overlay:                   Maybe(Surface_Overlay), // Owned.
	updates:                   Update_Slot, // Owned.
	transform:                 Transform, // Owned.
	mode:                      Map_Mode,
	// Device pixels per logical pixel.
	scale_factor:              f64,
	cross_source_collisions:   bool,
	fade_duration:             Maybe(time.Duration),
	// Whether the map went idle once: until it does, nothing fades.
	idled:                     bool,
	unused_style_image_policy: Unused_Style_Image_Policy,
	// How the map draws its terrain.
	terrain:                   Terrain_Options,
	// The ground of the terrain as the renderer last drew it, while
	// terrain draws. Each update carries it, and the renderer completes a
	// frame only of an update that carries its newest ground.
	elevation:                 ^Elevation, // Strong; may be nil.
	// The terrain's moves of the camera while the still image waits.
	ground_moves:              u32,
	// The current version of the style; a change of the style replaces it.
	style:                     ^mln_style.Shared_Style, // Strong.
	// The faces that the map draws the style's text with: its
	// `font-faces`, then the fallback faces in effect when it parsed.
	font_faces:                ^Shared_Font_Faces, // Strong; may be nil.
	// Loads the style's document, its sprites and its sources'
	// descriptions.
	loader:                    Style_Loader, // Owned.
	// The state of the sources' features, which each update carries.
	feature_state:             Feature_State_Store, // Owned.
	image_frames:              ^Shared_Image_Frames, // Strong.
	image_source_frames:       ^Shared_Image_Frames, // Strong.
	// Monotonic invalidation counters for `mln_style.Dependency.Host` expression
	// functions, preserved across style reloads.
	host_expression_epochs:    ^Host_Expression_Epochs, // Strong.
	camera_mutated:            bool,
	// How the map picks the tiles to load, as its snapshot reports it.
	tile:                      Tile_Settings,
	// The color the frame clears to before drawing sky and layers.
	clear_color:               mln_style.Color,
	// Samples per pixel asked for, at least 1.
	antialiasing_sample_count: u32,
	loading:                   bool,
	renderer_fully_loaded:     bool,
	// When the map changes next on its own, though its last frame asked for
	// no other: the owner calls `map_trigger_repaint` then, by the frame clock.
	// nil once an update went out since.
	repaint_at:                Maybe(time.Tick),
	// Whether the last frame of a continuous map failed on the GPU.
	render_failing:            bool,
	// The last completed image, until taken or another request starts.
	still_result:              Maybe(Map_Still_Result), // Owned.
	// The last still image request, so the renderer can tell a new one; 0 for
	// none.
	still_image_id:            Still_Image_Id,
	// The `update_id` of the last update the map made.
	update_id:                 Update_Id,
	// Grows with each change to the map's state: each call that changes it,
	// and each change that loading, rendering and animations make.
	generation:                u64,
	renderer_events:           Renderer_Events, // Owned.
	// What the map reports to its owner.
	events:                    Event_Queue(Map_Event), // Owned.
	// The ends of the camera commands, for its owner.
	command_ends:              [dynamic]Command_End, // Owned.
	tiles_dirty:               ^Map_Tiles_Dirty, // Strong.
	waker_slot:                ^Map_Waker_Slot, // Strong.
	target_generation:         u64,
	system_fonts:              bool,
	local_ideographs:          bool,
	text_language:             ^support.Shared_String, // Strong; may be nil.
	tile_cache_enabled:        bool,
	// The players of the style's video sources.
	videos:                    Videos, // Owned.
	// Declared after `style`, so the style and its requests go first.
	file_source:               ^File_Source, // Strong; may be nil.
	// What the style parses against and its sources load through.
	registry:                  ^Registry, // Strong.
	// Where the map's background work runs.
	pool:                      Pool, // Owned.
	// Shared `Context` when created via `context_create_map`.
	context_:                  Maybe(Context) `debug:"context"`, // Owned.
	// What a `Gesture_Recognizer(Map)` drives the map through.
	gesture_camera:            Gesture_Camera,
	// What the map's own memory is from.
	allocator:                 runtime.Allocator,
}

// Removes the waker, ends the camera commands and tears the attached target
// down, or abandons it once its device is lost, before it frees the map's own
// state. A destroyed map is allowed.
map_destroy :: proc(self: ^Map) {
	// A map without its waker slot is the zero value: never built, or destroyed.
	if self.waker_slot == nil {
		return
	}
	map_set_waker(self, nil)
	map_close_camera(self)
	if attached, ok := &self.attached.?; ok {
		session := attached.session
		attached.session = {}
		if target_session_device_lost(&session) != nil {
			target_session_abandon(session, false)
		} else {
			events := target_session_tear_down(session, self.allocator)
			support.destroy_list(&events, renderer_event_destroy)
		}
		ring_state_destroy(&attached.ring)
		self.attached = nil
	}

	// The style and its requests go before the file source and the registry
	// that they use.
	if overlay, ok := &self.overlay.?; ok {
		surface_overlay_destroy(overlay)
	}
	update_slot_destroy(&self.updates)
	transform_destroy(&self.transform)
	elevation_release(self.elevation)
	support.arc_release(self.style)
	support.arc_release(self.font_faces)
	style_loader_destroy(&self.loader)
	feature_state_store_destroy(&self.feature_state)
	support.arc_release(self.image_frames)
	support.arc_release(self.image_source_frames)
	support.arc_release(self.host_expression_epochs)
	map_set_still_result(self, nil)
	event_queue_destroy(&self.renderer_events)
	event_queue_destroy(&self.events)
	delete(self.command_ends)
	support.arc_release(self.tiles_dirty)
	support.arc_release(self.waker_slot)
	support.arc_release(self.text_language)
	videos_destroy(&self.videos)
	file_source_release(self.file_source)
	support.arc_release(self.registry)
	pool_destroy(&self.pool)
	if context_, ok := &self.context_.?; ok {
		context_destroy(context_)
	}
	self^ = {}
}

// Takes ownership of `context_` on every path. Returns memory from
// `allocator`; free it with `map_destroy`.
@(private)
map_with_context :: proc(
	context_: Context,
	options: ^Map_Options,
	allocator := context.allocator,
) -> (
	map_: Map,
	err: mln_style.Error,
) {
	context_ := context_
	defer context_destroy(&context_)
	size := options.size
	if mln_style.size_is_empty(size) {
		return {}, mln_style.error_invalid_argument("the map's size must not be empty")
	}
	_ = validate_scale_factor(options.scale_factor) or_return
	when FEATURE_SYSTEM_FONTS {
		if options.system_fonts && options.fallback_font_faces == nil {
			prefetch()
		}
	}
	file_source := context_file_source(&context_)
	registry := support.arc_clone(context_registry(&context_))
	pool := pool_clone(context_pool(&context_))
	defer pool_destroy(&pool)
	kept := context_
	context_ = {}
	map_ = map_build(file_source, options, registry, &pool, kept, allocator) or_return
	if json_, ok := options.fallback_font_faces.?; ok {
		if err = map_set_fallback_font_faces(&map_, json_); err != nil {
			map_destroy(&map_)
			return {}, err
		}
	} else if options.system_fonts {
		when FEATURE_SYSTEM_FONTS {
			faces := make(Font_Faces, allocator)
			if face, has_face := font_face(allocator); has_face {
				append(&faces, face)
			}
			map_set_fallback_font_face_list(&map_, faces)
		}
	}
	return map_, nil
}

// A map with a `Loader` of its own for the default `Resource_Options`, whose
// style parses against and whose sources load through `registry`, and whose
// background work runs on `pool`.
//
// Fails with `Error_Kind.Invalid_Argument` for an empty `map_options.size`.
//
// Takes ownership of `map_options`, whose strings come from `allocator`, and
// of `registry` (a strong reference) on every path. Returns memory from
// `allocator`; free it with `map_destroy`.
map_make :: proc(
	map_options: Map_Options,
	registry: ^Registry,
	pool: ^Pool,
	allocator := context.allocator,
) -> (
	map_: Map,
	err: mln_style.Error,
) {
	resource_options := RESOURCE_OPTIONS_DEFAULT
	return map_with_resource_options(map_options, &resource_options, registry, pool, allocator)
}

// A map with a `Loader` of its own for `resource_options`, as `map_make`.
//
// Takes ownership of `map_options`, whose strings come from `allocator`, and
// of `registry` (a strong reference) on every path. Returns memory from
// `allocator`; free it with `map_destroy`.
map_with_resource_options :: proc(
	map_options: Map_Options,
	resource_options: ^Resource_Options,
	registry: ^Registry,
	pool: ^Pool,
	allocator := context.allocator,
) -> (
	map_: Map,
	err: mln_style.Error,
) {
	loader := loader_create(resource_options, pool, allocator)
	return map_with_file_source(&loader.file_source, map_options, registry, pool, allocator)
}

// A map whose resources come from `file_source`, whose style parses
// against and whose sources load through `registry`, on `pool`.
//
// The renderer that draws the map must be given a registry filled by
// the same calls as `registry`: it finds a layer's type by name, and
// draws no layer whose type it lacks.
//
// Takes ownership of `file_source` and `registry` (a strong reference each)
// and of `map_options`, whose strings come from `allocator`, on every path.
// Returns memory from `allocator`; free it with `map_destroy`.
map_with_file_source :: proc(
	file_source: ^File_Source,
	map_options: Map_Options,
	registry: ^Registry,
	pool: ^Pool,
	allocator := context.allocator,
) -> (
	map_: Map,
	err: mln_style.Error,
) {
	options := map_options
	defer map_options_destroy(&options, allocator)
	return map_build(file_source, &options, registry, pool, nil, allocator)
}

// Takes ownership of `file_source` and `registry` (a strong reference each)
// and of `context_` on every path.
@(private = "file")
map_build :: proc(
	file_source: ^File_Source,
	map_options: ^Map_Options,
	registry: ^Registry,
	pool: ^Pool,
	context_: Maybe(Context),
	allocator: runtime.Allocator,
) -> (
	map_: Map,
	err: mln_style.Error,
) {
	scale_factor := map_options.scale_factor
	pixel_ratio, scale_err := validate_scale_factor(scale_factor)
	if scale_err != nil {
		file_source_release(file_source)
		support.arc_release(registry)
		if owned, ok := context_.?; ok {
			context_destroy(&owned)
		}
		return {}, scale_err
	}
	events := event_queue_make(Map_Event, proc(event: ^Map_Event) {map_event_destroy(event)}, allocator)
	renderer_events := event_queue_make(Renderer_Event, renderer_event_destroy, allocator)
	style := mln_style.shared_style_create(
		mln_style.style_make(support.arc_clone(registry.style), allocator),
		allocator,
	)
	loader := style_loader_make(file_source_retain(file_source), pool, pixel_ratio, allocator)
	transform := transform_make(map_options.constrain_mode, allocator)
	transform_set_north_orientation(&transform, map_options.north_orientation)
	transform_set_center_clamped_to_ground(&transform, map_options.center_clamped_to_ground)
	text_language: ^support.Shared_String
	if language, ok := map_options.text_language.?; ok {
		text_language = support.shared_string_create(language, allocator)
	}
	map_ = Map {
		updates = update_slot_make(allocator),
		transform = transform,
		mode = map_options.map_mode,
		scale_factor = scale_factor,
		cross_source_collisions = map_options.cross_source_collisions,
		fade_duration = map_options.fade_duration,
		unused_style_image_policy = map_options.unused_style_image_policy,
		terrain = map_options.terrain,
		style = style,
		loader = loader,
		feature_state = feature_state_store_default(allocator),
		image_frames = shared_image_frames_create(make(Image_Frames, allocator), allocator),
		image_source_frames = shared_image_frames_create(make(Image_Frames, allocator), allocator),
		host_expression_epochs = support.arc_create(
			host_expression_epochs_default(allocator),
			host_expression_epochs_destroy,
			allocator,
		),
		tile = {
			prefetch_zoom_delta = mln_style.DEFAULT_PREFETCH_ZOOM_DELTA,
			lod_zoom_tolerance = DEFAULT_ZOOM_TOLERANCE,
		},
		generation = 1,
		renderer_events = renderer_events,
		events = events,
		command_ends = make([dynamic]Command_End, allocator),
		tiles_dirty = support.arc_create(Map_Tiles_Dirty{}, allocator),
		waker_slot = support.arc_create(Map_Waker_Slot{}, proc(self: ^Map_Waker_Slot) {
				support.arc_release(self.waker)
			}, allocator),
		system_fonts = map_options.system_fonts,
		local_ideographs = map_options.local_ideographs,
		text_language = text_language,
		tile_cache_enabled = map_options.tile_cache_enabled,
		antialiasing_sample_count = max(map_options.antialiasing_sample_count, 1),
		videos = videos_make(video_players_retain(map_options.video_players), allocator),
		file_source = file_source,
		registry = registry,
		pool = pool_clone(pool),
		context_ = context_,
		gesture_camera = {vtable = &map_gesture_camera_vtable},
		allocator = allocator,
	}
	map_share_projection_with_transform(&map_)
	if err = transform_resize(&map_.transform, map_options.size); err != nil {
		map_destroy(&map_)
		return {}, err
	}
	return map_, nil
}

// The shared `Context` this map was created from, or nil. Borrowed: valid
// while `self` lives and stays in place.
@(require_results)
map_context :: proc(self: ^Map) -> ^Context {
	context_, _ := &self.context_.?
	return context_
}

// Invalidates host-dependent (`mln_style.Dependency.Host`) expression functions so
// the renderer re-evaluates affected layers and re-lays out affected
// sources. Pass nil (or an empty slice) to invalidate all
// host-dependent functions, or specific function names to invalidate only
// layers and sources that reference them.
map_invalidate_expression_functions :: proc(self: ^Map, names: []string) {
	epochs := support.arc_make_unique(&self.host_expression_epochs, host_expression_epochs_shared_clone)
	if len(names) == 0 {
		epochs.all += 1
	} else {
		for name in names {
			// `by_name`'s keys come from its allocator.
			key := strings.clone(name, epochs.by_name.allocator)
			entry := mln_style.entry_or_insert(mln_style.sorted_map_entry(&epochs.by_name, key), 0)
			entry^ += 1
		}
	}
	map_trigger_repaint(self)
}

// A new strong reference to a copy of `src`, from the allocator of its block.
@(private = "file")
host_expression_epochs_shared_clone :: proc(src: ^Host_Expression_Epochs) -> ^Host_Expression_Epochs {
	allocator := src.arc.allocator
	return support.arc_create(host_expression_epochs_clone(src, allocator), host_expression_epochs_destroy, allocator)
}

// A reader of the updates that the map publishes for its renderer. Free it
// with `update_reader_destroy`.
@(require_results)
map_update_reader :: proc(self: ^Map) -> Update_Reader {
	return update_slot_reader(&self.updates)
}

// The queue that the map's renderer reports its events to: another handle to
// it, freed with `event_queue_destroy`.
@(require_results)
map_renderer_events :: proc(self: ^Map) -> Renderer_Events {
	return event_queue_clone(&self.renderer_events)
}

// Holds the map's updates back from its renderer until the matching
// `map_end_command_group`, so the changes in between show in the same frame.
// Groups nest, and the changes show when the outermost group ends.
map_begin_command_group :: proc(self: ^Map) {
	update_slot_begin_group(&self.updates)
}

// Ends the group that `map_begin_command_group` began. Fails with
// `Error_Kind.Invalid_State` when no group is open.
map_end_command_group :: proc(self: ^Map) -> (err: mln_style.Error) {
	return update_slot_end_group(&self.updates)
}

// How many command groups are open.
@(require_results)
map_command_group_depth :: proc(self: ^Map) -> u32 {
	return update_slot_group_depth(&self.updates)
}

// Holds the map's updates back from its renderer, as a command group
// does, until `map_release_updates`. The hold is apart from the groups: it
// doesn't nest, and `map_command_group_depth` doesn't count it.
map_hold_updates :: proc(self: ^Map) {
	update_slot_hold(&self.updates)
}

// Ends the hold that `map_hold_updates` began. The changes show unless a
// command group still holds them.
map_release_updates :: proc(self: ^Map) {
	update_slot_release(&self.updates)
}

// Sets the waker notified (from any thread) whenever background style
// loading, tile layout, glyph loading, or an attached renderer produces
// work for `map_process_events`, `map_drain_events`, or `map_render`; nil
// removes it.
//
// Events emitted synchronously by the map's own procs do not fire this
// waker.
//
// Takes ownership of `waker`, one strong reference.
map_set_waker :: proc(self: ^Map, waker: ^Event_Queue_Waker) {
	slot := self.waker_slot
	sync.mutex_lock(&slot.mutex)
	previous := slot.waker
	slot.waker = support.arc_clone(waker)
	sync.mutex_unlock(&slot.mutex)
	support.arc_release(previous)
	style_loader_set_waker(&self.loader, support.arc_clone(waker))
	event_queue_set_waker(&self.renderer_events, waker)
	event_queue_set_waker(&self.events, nil)
}

// Whether background style loading, tile/glyph work, or renderer events
// are waiting for `map_process_events`.
@(require_results)
map_has_reports :: proc(self: ^Map) -> bool {
	return(
		sync.atomic_load_explicit(&self.tiles_dirty.dirty, .Acquire) ||
		style_loader_has_replies(&self.loader) ||
		!event_queue_is_empty(&self.renderer_events) \
	)
}

// Alias of `map_set_waker` for owners that drain map events after each local
// call and only want background reports to wake. Takes ownership of `waker`,
// one strong reference.
map_set_reports_waker :: proc(self: ^Map, waker: ^Event_Queue_Waker) {
	map_set_waker(self, waker)
}

// Whether the map has background work, a running animation, a due
// scheduled repaint, or an unrendered update or target change.
@(require_results)
map_has_pending_update :: proc(self: ^Map) -> bool {
	if map_has_reports(self) {
		return true
	}
	if self.mode == .Continuous {
		if map_is_animating(self) {
			return true
		}
		if at, ok := self.repaint_at.?; ok {
			clock := map_frame_clock(self)
			now := transform_frame_clock_held(&clock) or_else mln_style.clock_now(nil)
			transform_frame_clock_destroy(&clock)
			if !tick_before(now, at) {
				return true
			}
		}
	}
	latest := map_update_generation(self)
	if attached, ok := &self.attached.?; ok {
		return target_session_has_unrendered_change(&attached.session, latest)
	}
	return latest > 0
}

// Receives any finished tile/glyph replies into the attached renderer,
// drains renderer events synchronously into the map, and handles style
// loader replies. The map's reactions run here, and its `Map_Event`s
// wait for `map_drain_events`.
map_process_events :: proc(self: ^Map) {
	map_receive_tiles_and_drain(self)
	map_process_reports(self)
}

@(private)
map_process_reports :: proc(self: ^Map) {
	for {
		replies := style_loader_take_replies(&self.loader, self.allocator)
		defer delete(replies, self.allocator)
		renderer_events := event_queue_take(&self.renderer_events, self.allocator)
		defer delete(renderer_events)
		if len(replies) == 0 && len(renderer_events) == 0 {
			break
		}
		for reply in replies {
			events := style_loader_on_reply(&self.loader, self.registry, &self.style.style, reply, self.allocator)
			map_handle_load_events(self, events)
		}
		for event in renderer_events {
			map_handle_renderer_event(self, event)
		}
	}
}

// Handles what the style and the renderer reported, as
// `map_process_events` does, and takes the map's events, oldest first. The
// caller owns the events: free each with `map_event_destroy` and the map's
// allocator, then the slice, which is from `allocator`.
@(require_results)
map_drain_events :: proc(self: ^Map, allocator := context.allocator) -> []Map_Event {
	map_process_events(self)
	map_forward_camera_events(self)
	events := event_queue_take(&self.events, allocator)
	return events[:]
}

// Takes ownership of `event`, whose memory comes from the map's allocator.
@(private = "file")
map_emit :: proc(self: ^Map, event: Map_Event) {
	map_forward_camera_events(self)
	event_queue_push(&self.events, event)
}

// Moves what the transform reported to the map's events, after the
// events before it, and to its command ends.
@(private = "file")
map_forward_camera_events :: proc(self: ^Map) {
	for event in transform_drain_events(&self.transform) {
		switch e in event {
		case Transform_Event_Camera_Will_Change:
			event_queue_push(&self.events, Map_Event_Camera_Will_Change(e))
		case Transform_Event_Camera_Is_Changing:
			event_queue_push(&self.events, Map_Event_Camera_Is_Changing(e))
		case Transform_Event_Camera_Did_Change:
			event_queue_push(&self.events, Map_Event_Camera_Did_Change(e))
		case Camera_Notch:
			event_queue_push(&self.events, e)
		case Transform_Event_Camera_Motion_Changed:
			event_queue_push(&self.events, Map_Event_Camera_Motion_Changed(e))
		case Command_End:
			append(&self.command_ends, e)
		}
	}
}

// Drains the ends of the camera commands that ended since the last
// call, oldest first: each command's end comes once, unless the map
// drops while the command runs (see `map_close_camera`). They come with the
// camera events of the same calls, which `map_drain_events` takes. The map
// keeps its buffer for the ends that come next. Borrowed: valid until the map
// is next changed.
map_drain_command_ends :: proc(self: ^Map) -> []Command_End {
	map_forward_camera_events(self)
	ends := self.command_ends[:]
	clear(&self.command_ends)
	return ends
}

// Does what the loader's events ask, in their order. Takes ownership of
// `events`, which come from the map's allocator.
@(private = "file")
map_handle_load_events :: proc(self: ^Map, events: []Load_Event) {
	for &event in events {
		map_handle_load_event(self, &event)
		load_event_destroy(&event, self.allocator)
	}
	delete(events, self.allocator)
}

// The body of `map_handle_load_events`'s loop. Takes what it keeps out of
// `event`, which the caller destroys.
@(private = "file")
map_handle_load_event :: proc(self: ^Map, event: ^Load_Event) {
	switch &e in event {
	case Load_Event_Loading:
		map_record_change(self)
		self.loading = true
		self.renderer_fully_loaded = false
		map_emit(self, Map_Event_Loading_Started{})
	case Load_Event_Parsed:
		style, font_faces := e.style, e.font_faces
		e.style, e.font_faces = nil, nil
		// The host's transition settings are the map's, so a
		// style that loads keeps them.
		host_transition := self.style.style.host_transition_settings
		if style.style.host_transition_settings != host_transition {
			unique := support.arc_make_unique(&style, mln_style.shared_style_clone)
			_ = mln_style.style_apply(&unique.style, host_transition)
		}
		map_retain_tile_sources(self, &style)
		previous_style := self.style
		self.style = style
		support.arc_release(previous_style)
		support.arc_release(self.image_frames)
		self.image_frames = shared_image_frames_create(make(Image_Frames, self.allocator), self.allocator)
		support.arc_release(self.image_source_frames)
		self.image_source_frames = shared_image_frames_create(make(Image_Frames, self.allocator), self.allocator)
		support.arc_release(self.font_faces)
		self.font_faces = font_faces
		map_watch_sources(self)
		// A style that loads takes every source's feature state
		// with it.
		feature_state_store_clear(&self.feature_state)
		map_share_projection_with_transform(self)
		map_trigger_repaint(self)
	case Load_Event_Loaded:
		map_record_change(self)
		if !self.camera_mutated {
			camera := style_camera(&self.style.style)
			map_jump_to(self, &camera)
		}
		map_emit(self, Map_Event_Style_Loaded{})
	case Load_Event_Failed:
		error := e.error
		e.error = nil
		map_emit(self, Map_Event_Loading_Failed{error})
	case Load_Event_Resource_Error:
		map_on_resource_error(self, mln_style.Error(e))
	case Load_Event_Sprite_Requested:
		sprite := e.sprite
		e.sprite = nil
		map_emit(self, Map_Event_Sprite_Requested{sprite})
	case Load_Event_Sprite_Images:
		sprite, images := e.sprite, e.images
		e.sprite, e.images = nil, {}
		// The update this publishes is for *-pattern properties.
		_ = map_apply_loaded(self, images)
		map_emit(self, Map_Event_Sprite_Loaded{sprite})
	case Load_Event_Sprite_Failed:
		sprite, error := e.sprite, e.error
		e.sprite, e.error = nil, nil
		// Unblocks the tiles that wait for the sprite.
		map_trigger_repaint(self)
		map_emit(self, Map_Event_Sprite_Error{sprite, error})
	case Load_Event_Source_Described:
		id := support.shared_string_text(e.load.id)
		if e.result.err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_STYLE,
				"Failed to load a source",
				{"source_id", id},
				{"error", e.result.err.message},
			)
			map_on_resource_error(self, e.result.err)
			return
		}
		previous: mln_style.Source
		defer mln_style.source_destroy(&previous)
		had_source := false
		if source := mln_style.style_source(&self.style.style, id); source != nil {
			previous, had_source = mln_style.source_clone(source), true
		}
		edit := mln_style.Edit_Set_Source_Description {
			id          = strings.clone(id, self.style.style.allocator),
			instance    = e.load.instance,
			load        = e.load.load,
			description = e.result.value.? or_else nil,
		}
		e.result.value = nil
		if !map_apply_loaded_changes(self, edit) {
			// The source is loaded now, which the update says.
			map_trigger_repaint(self)
		}
		source := mln_style.style_source(&self.style.style, id)
		if !had_source || source == nil {
			return
		}
		source_type := registry_source_type(self.registry, mln_style.source_info(source).name)
		if source_type != nil && erased_source_type_metadata_changed(source_type, &previous, source) {
			map_emit(self, Map_Event_Source_Changed{source_id = strings.clone(id, self.allocator)})
			map_trigger_repaint(self)
		}
	}
}

// Loads the descriptions of the sources whose loads the loader hasn't
// seen, and gives the style the ones their types know without a fetch,
// before the version is published.
// The style's video sources play from the moment the version that adds
// them is published.
@(private = "file")
map_watch_sources :: proc(self: ^Map) {
	edits := style_loader_watch_sources(&self.loader, self.registry, &self.style.style, self.style.style.allocator)
	if len(edits) != 0 {
		style := &support.arc_make_unique(&self.style, mln_style.shared_style_clone).style
		for edit in edits {
			// A description that the loader found for the version can't
			// fail.
			_ = mln_style.style_apply(style, edit)
		}
	}
	delete(edits, self.style.style.allocator)
	videos_sync(&self.videos, &self.style.style, self.file_source, map_context(self), &self.renderer_events)
}

// Takes ownership of `event`.
map_handle_renderer_event :: proc(self: ^Map, event: Renderer_Event) {
	event := event
	defer renderer_event_destroy(&event)
	continuous := self.mode == .Continuous
	switch &e in event {
	case Renderer_Event_Invalidate:
		map_trigger_repaint(self)
	case Renderer_Event_Resource_Error:
		map_on_resource_error(self, mln_style.Error(e))
	case Renderer_Event_Still_Image_Failed:
		// A request is never 0, which stands for no pending image.
		if map_pending_still_image(self) == e.request {
			map_finish_still_image(self, e.error)
		}
	case Renderer_Event_Render_Frame_Started:
		if continuous {
			map_emit(self, Map_Event_Render_Frame_Started{})
		}
	case Renderer_Event_Render_Frame_Finished:
		self.repaint_at = nil
		if at, ok := e.repaint.(Repaint_At); ok && continuous {
			self.repaint_at = time.Tick(at)
		}
		if e.error != nil {
			map_on_render_failure(self, e.error, e.still_image)
		} else {
			self.render_failing = false
		}
		_, now := e.repaint.(Repaint_Now)
		stats := e.stats
		e.stats = nil
		map_on_render_frame_finished(self, e.mode, now, e.placement_changed, e.still_image, e.update_id, stats)
	// The renderer completes a frame only of an update that carries
	// its newest ground, so the map answers new ground with one,
	// whether or not the camera moves onto it (`map_follow_terrain`).
	// The renderer tells it again of ground that an update in flight
	// already carries.
	case Renderer_Event_Terrain_Elevation:
		told := (^Elevation)(e)
		if told != nil {
			world := elevation_world(told)
			defer mln_style.world_mapping_destroy(&world)
			if !mln_style.world_mapping_equal(world, view_world(&self.transform.state.view)^) {
				return
			}
		}
		if self.elevation != told {
			e = nil
			previous := self.elevation
			self.elevation = told
			elevation_release(previous)
			map_trigger_repaint(self)
		}
	case Renderer_Event_Render_Map_Started:
		if continuous {
			map_emit(self, Map_Event_Render_Map_Started{})
		}
	case Renderer_Event_Render_Map_Finished:
		if continuous && self.loading {
			map_emit(self, Render_Mode.Full)
			self.loading = false
			map_emit(self, Map_Event_Loading_Finished{})
		}
	case string:
		// The id of an image that the style lacks.
		if mln_style.style_image(&self.style.style, e) == nil {
			map_emit(self, Map_Event_Style_Image_Missing{id = strings.clone(e, self.allocator)})
		}
		map_trigger_repaint(self)
	case [dynamic]string:
		// The ids of images that no layer uses.
		if self.unused_style_image_policy == .Remove {
			for id in e {
				image := mln_style.style_image(&self.style.style, id)
				if image != nil && !image.keep_unused {
					edit := mln_style.Edit_Remove_Image(strings.clone(id, self.style.style.allocator))
					_ = map_apply_loaded(self, edit)
				}
			}
		}
	// The event's memory is the process allocator's, and a map's event owns
	// memory of the map's.
	case Renderer_Event_Glyphs_Requested:
		map_emit(
			self,
			Map_Event_Glyphs_Requested{font_stack = font_stack_clone(&e.font_stack, self.allocator), range = e.range},
		)
	case Renderer_Event_Glyphs_Loaded:
		map_emit(
			self,
			Map_Event_Glyphs_Loaded{font_stack = font_stack_clone(&e.font_stack, self.allocator), range = e.range},
		)
	case Renderer_Event_Glyphs_Error:
		map_emit(
			self,
			Map_Event_Glyphs_Error {
				font_stack = font_stack_clone(&e.font_stack, self.allocator),
				range = e.range,
				error = mln_style.error_clone(e.error, self.allocator),
			},
		)
	case Renderer_Event_Tile_Action:
		map_emit(
			self,
			Map_Event_Tile_Action{op = e.op, id = e.id, source_id = strings.clone(e.source_id, self.allocator)},
		)
	}
}

// Reports a frame that failed on the GPU, and fails the still image it was
// drawn for, unless `still_image` is 0. A continuous map reports a run of
// failed frames once, and draws again after `RETRY_DELAY` unless a frame comes
// sooner. Borrows `error`: the map keeps clones of it.
@(private = "file")
map_on_render_failure :: proc(self: ^Map, error: mln_style.Error, still_image: Still_Image_Id) {
	if self.mode == .Continuous {
		was_failing := self.render_failing
		self.render_failing = true
		if was_failing {
			return
		}
		if self.repaint_at == nil {
			self.repaint_at = time.tick_add(transform_clock_now(&self.transform), RETRY_DELAY)
		}
	} else if still_image != 0 && still_image == self.still_image_id {
		map_on_resource_error(self, error)
	}
	map_emit(self, Map_Event_Render_Error(mln_style.error_clone(error, self.allocator)))
}

// Fails the still image being rendered. Borrows `error`.
@(private = "file")
map_on_resource_error :: proc(self: ^Map, error: mln_style.Error) {
	if map_still_image_pending(self) {
		map_finish_still_image(self, error)
	}
}

// Handles the end of a frame. Only a `Full` frame completes a still image,
// `still_image` unless it is 0; one whose camera hadn't stood on the terrain's
// newest ground isn't `Full`. Only a `Full` frame of the map's last update
// leaves a continuous map idle: the map may have made an update since the
// renderer took the frame's, such as its answer to the new ground or to a tile
// that the frame itself took in, and that update's frame is still to come.
//
// Takes ownership of `stats`, one strong reference.
@(private = "file")
map_on_render_frame_finished :: proc(
	self: ^Map,
	mode: Render_Mode,
	needs_repaint: bool,
	placement_changed: bool,
	still_image: Still_Image_Id,
	update_id: Update_Id,
	stats: ^mln_gfx.Shared_Rendering_Stats,
) {
	stats := stats
	defer support.arc_release(stats)
	fully_loaded := mode == .Full
	was_fully_loaded := self.renderer_fully_loaded
	self.renderer_fully_loaded = fully_loaded
	if was_fully_loaded != fully_loaded {
		map_record_change(self)
	}

	if self.mode == .Continuous {
		status := Render_Frame_Status {
			mode              = mode,
			needs_repaint     = needs_repaint || self.repaint_at != nil,
			placement_changed = placement_changed,
			rendering_stats   = stats,
		}
		stats = nil
		map_emit(self, status)

		// A host on a frame clock has each frame sample the running
		// animations (`map_sample_frame`), so a frame's report adds no update
		// for them, which would only repeat the frame's camera.
		animating := transform_in_transition(&self.transform)
		_, on_frame_clock := transform_frame_time(&self.transform)
		if needs_repaint || (animating && !on_frame_clock) {
			map_trigger_repaint(self)
		} else if !animating && self.renderer_fully_loaded && self.repaint_at == nil && update_id == self.update_id {
			self.idled = true
			map_emit(self, Map_Event_Idle{})
		}
	} else if self.renderer_fully_loaded && still_image != 0 && still_image == map_pending_still_image(self) {
		map_finish_still_image(self, nil)
	}
}

// Counts a change to the map's state in its `generation`: one the map makes,
// or one to state that the map's owner keeps for it, such as which of its events
// a runtime reports.
map_record_change :: proc(self: ^Map) {
	self.generation += 1
}

// Triggers a repaint: publishes an update of the map's state for the renderer.
map_trigger_repaint :: proc(self: ^Map) {
	// Each update request comes from a change, so the generation grows
	// even in still mode, where no update goes out.
	map_record_change(self)

	// Don't load/render anything in still mode until explicitly requested.
	if self.mode != .Continuous && !map_still_image_pending(self) {
		// The camera stands on the ground all the same.
		map_follow_terrain(self)
		return
	}

	// Still modes have no clock: they show every transition as ended.
	time_point: Maybe(time.Tick)
	if self.mode == .Continuous {
		time_point = transform_frame_time(&self.transform) or_else mln_style.clock_now(nil)
	}
	// An update once the time the map changes next came shows the map at
	// that time, though the host's last frame came before it.
	repaint_at := self.repaint_at
	self.repaint_at = nil
	if time_, has_time := time_point.?; has_time {
		if at, has_at := repaint_at.?; has_at && !tick_before(transform_clock_now(&self.transform), at) {
			time_point = time.Tick{max(time_._nsec, at._nsec)}
		}
	}

	// The frame's commands keep their eye above the newest ground.
	transform_set_terrain(&self.transform, map_terrain_ground(self))
	transform_update_transitions(&self.transform, time_point)
	map_follow_terrain(self)

	self.update_id = update_id_next(self.update_id)
	state := &self.transform.state
	subdivision_granularity := mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE
	if view_is_globe(&state.view) {
		subdivision_granularity = mln_style.projection_subdivision_granularity(self.style.style.projection)
	}
	if map_terrain_applies(self) {
		// Standing geometry samples heights at vertices. Keep samples
		// at most one 16th of a tile apart along either axis.
		subdivision_granularity.terrain = 16
	}
	params := Update_Parameters {
		style_loaded              = map_style_loaded(self),
		mode                      = self.mode,
		pixel_ratio               = map_pixel_ratio(self),
		time_point                = time_point,
		view                      = view_clone(&state.view),
		min_zoom                  = transform_state_min_zoom(state),
		max_zoom                  = state.limits.max_zoom,
		camera_moving             = transform_is_camera_moving(&self.transform),
		style                     = support.arc_clone(self.style),
		font_faces                = support.arc_clone(self.font_faces),
		sprite_loaded             = style_loader_sprites_loaded(&self.loader),
		feature_states            = feature_state_store_shared(&self.feature_state),
		file_source               = file_source_retain(self.file_source),
		prefetch_zoom_delta       = self.tile.prefetch_zoom_delta,
		still_image               = map_pending_still_image(self),
		update_id                 = self.update_id,
		cross_source_collisions   = self.cross_source_collisions,
		fade_duration             = self.fade_duration,
		fades                     = self.idled,
		terrain                   = self.terrain,
		elevation                 = elevation_retain(self.elevation),
		tile_lod_zoom_tolerance   = self.tile.lod_zoom_tolerance,
		tile_lod_zoom_shift       = self.tile.lod_zoom_shift,
		subdivision_granularity   = subdivision_granularity,
		image_frames              = support.arc_clone(self.image_frames),
		image_source_frames       = support.arc_clone(self.image_source_frames),
		host_expression_epochs    = support.arc_clone(self.host_expression_epochs),
		clear_color               = self.clear_color,
		antialiasing_sample_count = self.antialiasing_sample_count,
	}

	update_slot_publish(&self.updates, support.arc_create(params, update_parameters_destroy, self.allocator))
	map_forward_camera_events(self)
}

map_jump_to :: proc(self: ^Map, camera: ^Camera_Options) {
	self.camera_mutated = true
	transform_set_terrain(&self.transform, map_terrain_ground(self))
	transform_jump_to(&self.transform, camera)
	map_trigger_repaint(self)
}

// Gives the transform the style's current projection, which constrains
// the target of an animation it starts, and what it draws in. The style
// reports each change to its projection, and the map calls this then. A
// name that the registry lacks draws Mercator, with a warning.
@(private = "file")
map_share_projection_with_transform :: proc(self: ^Map) {
	projection := self.style.style.projection
	registry := self.style.style.registry
	if name, ok := mln_style.projection_plain_name(projection);
	   ok && name != "globe" && mln_style.style_registry_projection(registry, name) == nil {
		support.log_event(
			.Warn,
			LOG_TARGET_GENERAL,
			"The style's projection isn't registered: the map draws in Mercator",
			{"name", support.Str(name)},
		)
	}
	env := Style_Projection_Env {
		style_projection = support.arc_clone(projection),
		registry         = support.arc_clone(registry),
		tile_mode        = self.mode == .Tile,
	}
	before := mln_style.world_mapping_clone(view_world(&self.transform.state.view))
	defer mln_style.world_mapping_destroy(&before)
	resolver := support.arc_closure_create(
		env,
		proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
			env := (^Style_Projection_Env)(env)
			definition := mln_style.projection_evaluate(env.style_projection, zoom, allocator)
			defer mln_style.projection_definition_destroy(&definition)
			return resolve_style_projection(&definition, env.registry, env.tile_mode, allocator)
		},
		proc(env: ^Style_Projection_Env) {
			support.arc_release(env.style_projection)
			support.arc_release(env.registry)
		},
		self.allocator,
	)
	transform_set_projection(&self.transform, Projection_Resolver_By_Zoom(resolver))
	if !mln_style.world_mapping_equal(view_world(&self.transform.state.view)^, before) {
		elevation_release(self.elevation)
		self.elevation = nil
	}
}

// Starts a still image request on a `Map_Mode.Static` or `Map_Mode.Tile` map:
// the map's renderer draws frames until one has everything loaded, and
// `map_take_still_image` then reports it.
//
// Fails with `Error_Kind.Invalid_State` for a continuous map, while a command
// group is open, while another still image is on its way, or for a map with no
// style loaded or on its way, and with the style's error when it failed to
// load.
map_request_still_image :: proc(self: ^Map) -> (err: mln_style.Error) {
	if map_command_group_depth(self) > 0 {
		return mln_style.error_invalid_state("a still image can't render while a command group is open")
	}
	map_mode_check_still_image(self.mode) or_return
	if map_still_image_pending(self) {
		return mln_style.error_invalid_state("Map is currently rendering an image")
	}
	if error := self.loader.last_error; error != nil {
		return mln_style.error_clone(error, context.temp_allocator)
	}
	// No frame is complete without a loaded style, so the image would
	// never end.
	if !self.loader.document_loaded && !style_loader_document_requested(&self.loader) {
		return mln_style.error_invalid_state("a still image can't render before a style is set")
	}
	map_set_still_result(self, nil)
	self.still_image_id = still_image_id_after(self.still_image_id)
	// A renderer can discover device loss as soon as the update wakes it.
	update_slot_set_pending_still_image(&self.updates, self.still_image_id)
	self.ground_moves = 0
	map_trigger_repaint(self)
	return nil
}

// How the still image that `map_request_still_image` asked for ended, once
// it has (`ended`): a nil `err` once a complete frame rendered, or why the
// image failed. The map handles its renderer's reports in
// `map_process_events`, so call that first. The error lives in temp memory.
map_take_still_image :: proc(self: ^Map) -> (err: mln_style.Error, ended: bool) {
	result := self.still_result.? or_return
	err = mln_style.error_clone(result.err, context.temp_allocator)
	map_set_still_result(self, nil)
	return err, true
}

// Ends the still image with `err`, nil for a complete one. Borrows `err`: the
// map keeps a clone.
@(private = "file")
map_finish_still_image :: proc(self: ^Map, err: mln_style.Error) {
	update_slot_set_pending_still_image(&self.updates, 0)
	map_set_still_result(self, Map_Still_Result{err = mln_style.error_clone(err, self.allocator)})
}

// Replaces `Map.still_result`, freeing the one before. Takes ownership of
// `result`.
@(private = "file")
map_set_still_result :: proc(self: ^Map, result: Maybe(Map_Still_Result)) {
	previous := self.still_result
	self.still_result = result
	if old, ok := &previous.?; ok {
		mln_style.error_destroy(&old.err, self.allocator)
	}
}

// The latest published update for the renderer, if any. Free it with
// `update_destroy`.
@(require_results)
map_latest_update :: proc(self: ^Map) -> (update: Update, ok: bool) {
	return update_slot_latest(&self.updates)
}

// The map's pixel ratio (single-precision view for renderer and sprite boundaries).
@(private, require_results)
map_pixel_ratio :: proc(self: ^Map) -> f32 {
	return f32(self.scale_factor)
}

// Whether a camera transition is currently running.
@(private, require_results)
map_is_animating :: proc(self: ^Map) -> bool {
	return transform_in_transition(&self.transform)
}

// Whether a still image request is currently waiting for a complete frame.
@(private, require_results)
map_still_image_pending :: proc(self: ^Map) -> bool {
	return map_pending_still_image(self) != 0
}

// The still image request that waits for a frame, which the updates that ask
// for it carry, or 0 once it ended.
@(require_results)
map_pending_still_image :: proc(self: ^Map) -> Still_Image_Id {
	if self.still_image_id == 0 {
		return 0
	}
	return update_slot_pending_still_image(&self.updates)
}

// Triggers a repaint on a `Map_Mode.Continuous` map even when nothing
// changed.
map_request_repaint :: proc(self: ^Map) -> (err: mln_style.Error) {
	map_mode_check_repaint(self.mode) or_return
	map_trigger_repaint(self)
	return nil
}

// Merges `state` into the feature selected by `selector`: its keys
// replace the same keys of the feature's state, and the other keys stay.
//
// The map keeps the state until it is removed or a style loads, which
// removes the state of every source, and sends it to the renderer with
// its updates. Publishes an update when the state changes. Returns
// whether it changed.
//
// Takes ownership of `state` on every path.
map_set_feature_state :: proc(
	self: ^Map,
	selector: ^Feature_State_Selector,
	state: Feature_State,
) -> (
	changed: bool,
	err: mln_style.Error,
) {
	key, key_err := feature_state_selector_key(selector, true, context.temp_allocator)
	if key_err != nil {
		dropped := state
		mln_style.sorted_map_destroy(&dropped)
		return false, key_err
	}
	feature_id := key.feature_id.? or_else ""
	changed = feature_state_store_set(&self.feature_state, key.source_id, key.source_layer_id, feature_id, state)
	if changed {
		map_trigger_repaint(self)
	}
	return changed, nil
}

// Reads the feature state of the feature selected by `selector`, empty
// when it has none. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
map_feature_state :: proc(
	self: ^Map,
	selector: ^Feature_State_Selector,
	allocator := context.allocator,
) -> (
	state: Feature_State,
	err: mln_style.Error,
) {
	key := feature_state_selector_key(selector, true, context.temp_allocator) or_return
	feature_id := key.feature_id.? or_else ""
	return feature_state_store_get(&self.feature_state, key.source_id, key.source_layer_id, feature_id, allocator), nil
}

// Removes feature state matching `selector`. Publishes an update when
// the state changes. Returns whether it changed.
map_remove_feature_state :: proc(
	self: ^Map,
	selector: ^Feature_State_Selector,
) -> (
	changed: bool,
	err: mln_style.Error,
) {
	key := feature_state_selector_key(selector, false, context.temp_allocator) or_return
	changed = feature_state_store_remove(
		&self.feature_state,
		key.source_id,
		key.source_layer_id,
		key.feature_id,
		key.state_key,
	)
	if changed {
		map_trigger_repaint(self)
	}
	return changed, nil
}

// Removes the state of every feature of the source `source_id`, as when
// the source leaves the style. Publishes an update when the state
// changes. Returns whether it changed.
map_remove_source_feature_state :: proc(self: ^Map, source_id: string) -> bool {
	changed := feature_state_store_remove_source(&self.feature_state, source_id)
	if changed {
		map_trigger_repaint(self)
	}
	return changed
}

// An edit of a map's style, which `map_edit_style` and `map_edit_loaded_style`
// begin and the end of the caller's scope ends.
Style_Edit :: struct {
	// The style's next version, to change. The memory an edit gives it comes from
	// its allocator. Borrowed: valid until the edit ends.
	style:  ^mln_style.Style,
	map_:   ^Map, // Borrowed.
	before: ^mln_style.Shared_Style, // Strong; nil for an edit that did not begin.
}

// Edits the style: the caller changes the next version of it, and at the end of
// the caller's scope the map publishes that version for the renderer if
// anything changed. A version that stays as it was stays the same
// `^mln_style.Shared_Style`, so it publishes nothing. An edit that fails halfway keeps
// what it changed before.
//
// Each source that the edit changed, rather than added or removed,
// reports `Map_Event_Source_Changed`.
@(deferred_out = map_end_edit, require_results)
map_edit_style :: proc(self: ^Map) -> Style_Edit {
	return map_begin_edit(self)
}

// As `map_edit_style`, but fails with `Error_Kind.Invalid_State` ("style is
// not loaded") until a style document parsed, and from the start of each
// `map_load_style_url` until its document parses: the parse replaces the
// whole style, so an edit made before it would be lost.
@(deferred_out = map_end_loaded_edit, require_results)
map_edit_loaded_style :: proc(self: ^Map) -> (edit: Style_Edit, err: mln_style.Error) {
	if !self.loader.document_loaded {
		return {}, mln_style.error_invalid_state("style is not loaded")
	}
	return map_begin_edit(self), nil
}

@(private = "file")
map_begin_edit :: proc(self: ^Map) -> Style_Edit {
	before := support.arc_clone(self.style)
	return {&support.arc_make_unique(&self.style, mln_style.shared_style_clone).style, self, before}
}

@(private = "file")
map_end_edit :: proc(edit: Style_Edit) {
	self := edit.map_
	changed := changed_sources(&edit.before.style, &self.style.style, self.allocator)
	if map_react_to_change(self, edit.before) {
		// A revalidated document no longer replaces the edited style.
		style_loader_edited(&self.loader)
	}
	for source_id in changed {
		map_emit(self, Map_Event_Source_Changed{source_id = source_id})
	}
	delete(changed, self.allocator)
}

@(private = "file")
map_end_loaded_edit :: proc(edit: Style_Edit, err: mln_style.Error) {
	if err == nil {
		map_end_edit(edit)
	}
}

// Makes an edit that the map itself causes, such as a sprite's images,
// which doesn't count as an edit of the loaded document. Takes ownership of
// `edit`, whose memory comes from the style's allocator, on every path.
@(private)
map_apply_loaded :: proc(self: ^Map, edit: mln_style.Edit) -> (err: mln_style.Error) {
	before := support.arc_clone(self.style)
	err = mln_style.style_apply(&support.arc_make_unique(&self.style, mln_style.shared_style_clone).style, edit)
	map_react_to_change(self, before)
	return err
}

// As `map_apply_loaded`, for an edit that can't fail.
// Returns whether it changed the style.
@(private = "file")
map_apply_loaded_changes :: proc(self: ^Map, edit: mln_style.Edit) -> bool {
	before := support.arc_clone(self.style)
	_ = mln_style.style_apply(&support.arc_make_unique(&self.style, mln_style.shared_style_clone).style, edit)
	return map_react_to_change(self, before)
}

// Reacts to the change from `before` to the current version: keeps
// `before` when nothing changed, and otherwise starts the loads of new
// sources, and of sources described in the world square that a new
// projection changes, shares a new projection with the transform and
// publishes an update. Returns whether anything changed.
//
// Takes ownership of `before`, one strong reference.
@(private = "file")
map_react_to_change :: proc(self: ^Map, before: ^mln_style.Shared_Style) -> bool {
	if mln_style.style_is_same_version(&before.style, &self.style.style) {
		support.arc_release(self.style)
		self.style = before
		return false
	}
	defer support.arc_release(before)
	versions := Style_Versions {
		before = &before.style,
		after  = &self.style.style,
	}
	if len(self.image_frames.image_frames) != 0 && versions.before.images != versions.after.images {
		image_frames_retain(
			&self.image_frames,
			proc(id: string, _: ^Shared_Image_Frame, versions: ^Style_Versions) -> bool {
				old := mln_style.style_image(versions.before, id)
				return old != nil && old == mln_style.style_image(versions.after, id)
			},
			&versions,
		)
	}
	if len(self.image_source_frames.image_frames) != 0 && versions.before.sources != versions.after.sources {
		image_frames_retain(
			&self.image_source_frames,
			proc(id: string, _: ^Shared_Image_Frame, versions: ^Style_Versions) -> bool {
				old := mln_style.style_source(versions.before, id)
				new_ := mln_style.style_source(versions.after, id)
				if old == nil || new_ == nil {
					return false
				}
				if mln_style.source_ptr_eq(old, new_) {
					return true
				}
				if old.instance != new_.instance {
					return false
				}
				old_data := mln_style.source_data_recover(mln_style.Image_Source_Type, old)
				new_data := mln_style.source_data_recover(mln_style.Image_Source_Type, new_)
				return old_data != nil && new_data != nil && old_data.load == new_data.load
			},
			&versions,
		)
	}
	new_projection := versions.before.projection != versions.after.projection
	if new_projection || versions.before.sources != versions.after.sources {
		map_watch_sources(self)
	}
	if new_projection {
		map_share_projection_with_transform(self)
	}
	map_trigger_repaint(self)
	return true
}

// Drops the frames that `keep` turns down, in a map of `frames`' own.
@(private = "file")
image_frames_retain :: proc {
	image_frames_retain_plain,
	image_frames_retain_data,
}

@(private = "file")
image_frames_retain_plain :: proc(
	frames: ^^Shared_Image_Frames,
	keep: proc(id: string, frame: ^Shared_Image_Frame) -> bool,
) {
	image_frames_retain_data(
		frames,
		proc(
			id: string,
			frame: ^Shared_Image_Frame,
			keep: proc(id: string, frame: ^Shared_Image_Frame) -> bool,
		) -> bool {return keep(id, frame)},
		keep,
	)
}

@(private = "file")
image_frames_retain_data :: proc(
	frames: ^^Shared_Image_Frames,
	keep: proc(id: string, frame: ^Shared_Image_Frame, data: $D) -> bool,
	data: D,
) {
	unique := support.arc_make_unique(frames, shared_image_frames_clone)
	dropped := make([dynamic]string, context.temp_allocator)
	for id, frame in unique.image_frames {
		if !keep(id, frame, data) {
			append(&dropped, id)
		}
	}
	for id in dropped {
		key, frame := delete_key(&unique.image_frames, id)
		delete(key, unique.arc.allocator)
		support.arc_release(frame)
	}
}

// Makes `frame` the frame of `id` in `frames`, first replacing `frames` with a
// copy where others share it. Copies `id`, and takes ownership of `frame`, one
// strong reference.
@(private = "file")
image_frames_insert :: proc(frames: ^^Shared_Image_Frames, id: string, frame: ^Shared_Image_Frame) {
	unique := support.arc_make_unique(frames, shared_image_frames_clone)
	if held, found := &unique.image_frames[id]; found {
		previous := held^
		held^ = frame
		support.arc_release(previous)
		return
	}
	unique.image_frames[strings.clone(id, unique.arc.allocator)] = frame
}

@(private = "file")
source_not_found :: proc(source_id: string) -> mln_style.Error {
	return mln_style.error_not_foundf("source \"%s\" does not exist", source_id)
}

// Borrows the player of `source_id` to play, pause or seek its video, until
// the map's style changes.
//
// Fails with `Error_Kind.Invalid_State` while the style isn't loaded, with
// `.Not_Found` when no source named `source_id` exists, with
// `.Invalid_Argument` for a non-video source, and with `.Failed` when the
// video could not open or failed to play.
map_video_player :: proc(self: ^Map, source_id: string) -> (player: ^Video_Player, err: mln_style.Error) {
	if !self.loader.document_loaded {
		return nil, mln_style.error_invalid_state("style is not loaded")
	}
	if map_source(self, source_id) == nil {
		return nil, source_not_found(source_id)
	}
	return videos_player(&self.videos, source_id)
}

// Adds `source` to the style, last, and starts loading its description.
// Fails with `Error_Kind.Already_Exists` if the style has a source with its
// id, and with `.Invalid_Argument` if the source type isn't registered here
// or a layer can't draw this kind.
//
// Takes ownership of `source` on every path.
map_add_source :: proc(self: ^Map, source: mln_style.Source) -> (err: mln_style.Error) {
	source := source
	defer mln_style.source_destroy(&source)
	info := mln_style.source_info(&source)
	registered := false
	if source_type := registry_source_type(self.registry, info.name); source_type != nil {
		style_type := erased_source_type_style(source_type, context.temp_allocator)
		registered = mln_style.erased_style_source_type_info(style_type) == info
		mln_style.erased_style_source_type_release(style_type)
	}
	if !registered {
		return mln_style.error_invalid_argument("source type is not registered on this map")
	}
	edit := map_edit_style(self)
	moved := source
	source = {}
	return mln_style.style_apply(edit.style, mln_style.Edit_Add_Source(moved))
}

// Adds the [source](https://maplibre.org/maplibre-style-spec/sources/)
// that `json_` describes, with the ID `id`.
//
// Fails with `Error_Kind.Invalid_State` while the style isn't loaded, with
// `.Already_Exists` if the style has a source named `id`, and with
// `.Invalid_Argument` if `json_` isn't a valid source or a layer that names
// `id` can't draw it.
map_add_source_json :: proc(self: ^Map, id: string, json_: string) -> (err: mln_style.Error) {
	if !self.loader.document_loaded {
		return mln_style.error_invalid_state("style is not loaded")
	}
	if mln_style.style_source(&self.style.style, id) != nil {
		return mln_style.error_already_existsf("source \"%s\" already exists", id)
	}
	value, parse_err := serde_json.from_str(json_, self.allocator)
	if parse_err != nil {
		return mln_style.error_invalid_argumentf(
			"style source \"%s\" is not valid JSON: %s",
			id,
			serde_json.error_text(parse_err),
		)
	}
	defer serde_json.value_destroy(&value, self.allocator)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	convertible := mln_style.convertible_from_t(&value)
	registry := self.style.style.registry
	source, ok := mln_style.convert_source(&convertible, &error, id, registry, self.style.style.allocator)
	if !ok {
		return mln_style.error_invalid_argumentf("style source \"%s\": %s", id, error.message)
	}
	return map_add_source(self, source)
}

// Removes the source `id` from the style, clears its feature state, and
// gives the removed source back, unless a layer uses it, which logs a
// warning. Free the source with `mln_style.source_destroy`.
map_remove_source :: proc(self: ^Map, id: string) -> (source: mln_style.Source, ok: bool) {
	layers := mln_style.style_layers(&self.style.style)
	for layer in mln_style.style_layers_next(&layers) {
		if mln_style.layer_source_id(layer) == id {
			support.log_event(.Warn, LOG_TARGET_GENERAL, "Source is in use, cannot remove", {"source_id", id})
			return {}, false
		}
	}
	found := mln_style.style_source(&self.style.style, id)
	if found == nil {
		return {}, false
	}
	source = mln_style.source_clone(found)
	{
		edit := map_edit_style(self)
		removal := mln_style.Edit_Remove_Source(strings.clone(id, edit.style.allocator))
		if err := mln_style.style_apply(edit.style, removal); err != nil {
			mln_style.source_destroy(&source)
			return {}, false
		}
	}
	map_remove_source_feature_state(self, id)
	return source, true
}

// The style's source `id`, or nil. Borrowed: valid until the map's style
// changes.
@(require_results)
map_source :: proc(self: ^Map, id: string) -> ^mln_style.Source {
	return mln_style.style_source(&self.style.style, id)
}

// `map_sources`'s cursor over the style's sources.
Map_Sources_Iter :: struct {
	it: mln_style.Source_List_Iter,
}

// The style's sources, in the order they were added. Borrows the map's style,
// which must not change while the cursor is used.
map_sources :: proc(self: ^Map) -> Map_Sources_Iter {
	return {it = mln_style.source_list_iter(self.style.style.sources)}
}

// The next source. Borrowed: valid until the map's style changes.
map_sources_next :: proc(it: ^Map_Sources_Iter) -> (source: ^mln_style.Source, ok: bool) {
	return mln_style.source_list_iter_next(&it.it)
}

// Parses and loads the style document `json_` synchronously, replacing the
// style and cancelling any URL load. Returns the parse error, in temp memory,
// if the document failed to parse (leaving the previous style in place and
// reporting `Map_Event_Loading_Failed`).
map_set_style_json :: proc(self: ^Map, json_: string) -> (err: mln_style.Style_Load_Error) {
	registry := self.style.style.registry
	events := style_loader_load_json(&self.loader, registry, json_, self.allocator)
	for &event in events {
		if failed, ok := &event.(Load_Event_Failed); ok {
			err = mln_style.style_load_error_clone(failed.error, context.temp_allocator)
			break
		}
	}
	map_handle_load_events(self, events)
	return err
}

// Loads the style document `json_`, which replaces the style, and
// cancels a URL load. A document that doesn't parse leaves the style
// as it was and reports `Map_Event_Loading_Failed`.
map_load_style_json :: proc(self: ^Map, json_: string) {
	_ = map_set_style_json(self, json_)
}

// Fetches and loads the map's style from `url`.
map_set_style_url :: proc(self: ^Map, url: string) {
	map_load_style_url(self, url)
}

// Fetches the style document at `url`, which replaces the style when it
// arrives and parses. The style stays meanwhile, but isn't loaded.
map_load_style_url :: proc(self: ^Map, url: string) {
	events := style_loader_load_url(&self.loader, url, self.allocator)
	map_handle_load_events(self, events)
}

// Adds a style layer from JSON below `before_layer_id` or on top (nil).
map_add_style_layer_json :: proc(self: ^Map, json_: string, before_layer_id: Maybe(string)) -> (err: mln_style.Error) {
	edit := map_edit_loaded_style(self) or_return
	return mln_style.style_add_layer_json(edit.style, json_, before_layer_id)
}

// Adds a typed style `mln_style.Layer` below `before_layer_id` or on top
// (nil). Takes ownership of `layer` on every path.
map_add_style_layer :: proc(
	self: ^Map,
	layer: mln_style.Layer,
	before_layer_id: Maybe(string),
) -> (
	err: mln_style.Error,
) {
	layer := layer
	defer mln_style.layer_destroy(&layer)
	edit := map_edit_loaded_style(self) or_return
	moved := layer
	layer = {}
	return mln_style.style_add_layer(edit.style, moved, before_layer_id)
}

// Removes a layer from the loaded style.
map_remove_style_layer :: proc(self: ^Map, layer_id: string) -> (err: mln_style.Error) {
	edit := map_edit_loaded_style(self) or_return
	return mln_style.style_apply(
		edit.style,
		mln_style.Edit_Remove_Layer(strings.clone(layer_id, edit.style.allocator)),
	)
}

// Sets a paint or layout property of a layer from JSON.
map_set_style_layer_property :: proc(
	self: ^Map,
	layer_id: string,
	name: string,
	json_: string,
) -> (
	err: mln_style.Error,
) {
	edit := map_edit_loaded_style(self) or_return
	return mln_style.style_set_layer_property_json(edit.style, layer_id, name, json_)
}

// Adds a style source from JSON.
map_add_style_source_json :: proc(self: ^Map, source_id: string, json_: string) -> (err: mln_style.Error) {
	return map_add_source_json(self, source_id, json_)
}

// Removes a source from the loaded style and clears all feature state for
// that source.
map_remove_style_source :: proc(self: ^Map, source_id: string) -> (err: mln_style.Error) {
	if !self.loader.document_loaded {
		return mln_style.error_invalid_state("style is not loaded")
	}
	if map_source(self, source_id) == nil {
		return source_not_found(source_id)
	}
	layers := mln_style.style_layers(&self.style.style)
	for layer in mln_style.style_layers_next(&layers) {
		if mln_style.layer_source_id(layer) == source_id {
			return mln_style.error_invalid_statef(
				"source \"%s\" is used by layer \"%s\"",
				source_id,
				mln_style.layer_id(layer),
			)
		}
	}
	if source, removed := map_remove_source(self, source_id); removed {
		mln_style.source_destroy(&source)
	}
	return nil
}

// Adds or replaces an image in the loaded style. Takes ownership of `image`
// on every path.
map_set_style_image :: proc(self: ^Map, image: mln_style.Style_Image) -> (err: mln_style.Error) {
	image := image
	defer mln_style.style_image_destroy(&image)
	edit := map_edit_loaded_style(self) or_return
	shared := support.arc_create(image, mln_style.style_image_destroy, edit.style.allocator)
	image = {}
	return mln_style.style_apply(edit.style, shared)
}

// Publishes the next frame of a dynamic image and requests a render.
// The frame must match the registered size. A renderer that falls behind
// skips directly to the newest frame.
//
// GPU texture frames belong to the rendering device they were created on.
// After a device change, target detach or device loss, a dynamic image
// draws nothing until the host publishes a new frame for the new device.
//
// Takes ownership of `frame` on every path.
map_update_style_image :: proc(self: ^Map, id: string, frame: Image_Frame) -> (err: mln_style.Error) {
	return map_update_dynamic_frames(self, {{Dynamic_Image_Target_Style_Image(strings.clone(id)), frame}})
}

// An element of `map_update_style_images`'s `frames`: a dynamic style image's
// ID and its next frame.
Map_Update_Style_Images_Frame :: struct {
	id:    string, // Borrowed: valid for the call.
	frame: Image_Frame, // Owned.
}

// Publishes the next frames of several dynamic images together, as
// `map_update_style_image` does for one. A renderer shows either all of them
// or none, and an error leaves every image as it was.
//
// GPU texture frames belong to the rendering device they were created on;
// call `map_clear_gpu_image_frames` when detaching or losing a device so the
// map releases its references to old textures immediately. After a device
// change, affected images draw nothing until published again.
//
// Takes ownership of each element's frame on every path; the slice and the
// IDs stay the caller's.
map_update_style_images :: proc(self: ^Map, frames: []Map_Update_Style_Images_Frame) -> (err: mln_style.Error) {
	targets := make([dynamic]Map_Update_Dynamic_Frames_Frame, 0, len(frames), context.temp_allocator)
	for frame in frames {
		append(
			&targets,
			Map_Update_Dynamic_Frames_Frame{Dynamic_Image_Target_Style_Image(strings.clone(frame.id)), frame.frame},
		)
	}
	return map_update_dynamic_frames(self, targets[:])
}

// An element of `map_update_dynamic_frames`'s `frames`: what a frame updates,
// and the frame.
Map_Update_Dynamic_Frames_Frame :: struct {
	target: Dynamic_Image_Target, // Owned.
	frame:  Image_Frame, // Owned.
}

// Publishes frames for dynamic style images and empty image sources
// together in one atomic update without reloading or editing the style.
// A renderer shows either all of them or none, and an error leaves every
// image and source as it was.
//
// Image source targets must be empty image sources (created without a
// `url` or static image); static image sources fail with
// `Error_Kind.Invalid_State`, matching static style images.
//
// GPU texture frames belong to the rendering device they were created on.
// After a device change, target detach or device loss, affected dynamic
// images and image sources draw nothing until the host publishes again on
// the new device.
//
// Takes ownership of each element's target and frame, whose memory comes from
// `context.allocator`, on every path; the slice stays the caller's.
map_update_dynamic_frames :: proc(self: ^Map, frames: []Map_Update_Dynamic_Frames_Frame) -> (err: mln_style.Error) {
	// Copied, as the slice stays the caller's.
	owned := slice.clone(frames, context.temp_allocator)
	defer for &frame in owned {
		dynamic_image_target_destroy(&frame.target)
		image_frame_destroy(&frame.frame)
	}
	if !self.loader.document_loaded {
		return mln_style.error_invalid_state("style is not loaded")
	}
	seen := make(map[Dynamic_Image_Target]struct{}, context.temp_allocator)
	for &f in owned {
		target, frame := f.target, &f.frame
		if target in seen {
			switch id in target {
			case Dynamic_Image_Target_Style_Image:
				return mln_style.error_invalid_argumentf("duplicate style image %s", string(id))
			case Dynamic_Image_Target_Image_Source:
				return mln_style.error_invalid_argumentf("duplicate image source %s", string(id))
			}
		}
		seen[target] = {}
		switch target_id in target {
		case Dynamic_Image_Target_Style_Image:
			id := string(target_id)
			image := mln_style.style_image(&self.style.style, id)
			if image == nil {
				return mln_style.error_not_foundf("unknown image %s", id)
			}
			if !mln_style.style_image_is_dynamic(image) {
				return mln_style.error_invalid_statef("style image %s is static", id)
			}
			if image_frame_size(frame) != mln_style.style_image_size(image) {
				return mln_style.error_invalid_argumentf("frame dimensions differ from style image %s", id)
			}
		case Dynamic_Image_Target_Image_Source:
			id := string(target_id)
			source := mln_style.style_source(&self.style.style, id)
			if source == nil {
				return source_not_found(id)
			}
			data := mln_style.source_data_recover(mln_style.Image_Source_Type, source)
			if data == nil {
				return mln_style.error_invalid_argumentf("source \"%s\" is not an image source", id)
			}
			if data.options.url != nil || data.description != nil {
				return mln_style.error_invalid_statef("image source \"%s\" is static", id)
			}
		}
		validate_frame(frame) or_return
	}
	if len(owned) == 0 {
		return nil
	}
	for &f in owned {
		frame := shared_image_frame_create(f.frame, self.allocator)
		f.frame = {}
		switch id in f.target {
		case Dynamic_Image_Target_Style_Image:
			image_frames_insert(&self.image_frames, string(id), frame)
		case Dynamic_Image_Target_Image_Source:
			image_frames_insert(&self.image_source_frames, string(id), frame)
		}
	}
	map_trigger_repaint(self)
	return nil
}

@(private = "file")
validate_frame :: proc(frame: ^Image_Frame) -> mln_style.Error {
	switch &f in frame {
	case mln_style.Premultiplied_Image:
		channels := u64(mln_style.alpha_mode_channels(mln_style.Premultiplied))
		// Two `u32`s' product fits a `u64`; the channels' may not.
		expected, overflowed := intrinsics.overflow_mul(u64(f.size.width) * u64(f.size.height), channels)
		if mln_style.size_is_empty(f.size) || overflowed || expected != u64(len(f.data)) {
			return mln_style.error_invalid_argument("invalid frame byte length")
		}
	case Image_Frame_Texture:
		size := f.region.size
		_, x_overflowed := intrinsics.overflow_add(f.region.x, size.width)
		_, y_overflowed := intrinsics.overflow_add(f.region.y, size.height)
		if mln_gfx.size_is_empty(size) || x_overflowed || y_overflowed {
			return mln_style.error_invalid_argument("frame region is empty or overflows")
		}
	}
	return nil
}

// Releases every GPU-backed dynamic image and image-source frame held by
// the map and its pending update slot, keeping CPU pixel frames intact.
// Call this when detaching a render target or handling GPU device loss so
// host texture release signals fire even while the map stays alive.
map_clear_gpu_image_frames :: proc(self: ^Map) {
	for frames in ([2]^^Shared_Image_Frames{&self.image_frames, &self.image_source_frames}) {
		has_gpu := false
		for _, frame in frames^.image_frames {
			has_gpu ||= image_frame_is_gpu(&frame.image_frame)
		}
		if has_gpu {
			image_frames_retain(frames, proc(_: string, frame: ^Shared_Image_Frame) -> bool {
				return !image_frame_is_gpu(&frame.image_frame)
			})
		}
	}
	videos_clear_gpu_frames(&self.videos)
	update_slot_clear_gpu_frames(&self.updates)
}

// Removes an image from the loaded style.
map_remove_style_image :: proc(self: ^Map, image_id: string) -> (err: mln_style.Error) {
	edit := map_edit_loaded_style(self) or_return
	if mln_style.style_image(edit.style, image_id) == nil {
		return mln_style.error_not_foundf("style image \"%s\" does not exist", image_id)
	}
	return mln_style.style_apply(
		edit.style,
		mln_style.Edit_Remove_Image(strings.clone(image_id, edit.style.allocator)),
	)
}

// Sets a root property of the loaded style from JSON.
map_set_style_root_property :: proc(self: ^Map, name: string, json_: string) -> (err: mln_style.Error) {
	edit := map_edit_loaded_style(self) or_return
	return mln_style.style_set_root_property_json(edit.style, name, json_)
}

// Reads a root property of the style as JSON, or nil when unset, as
// `mln_style.style_root_property_json` returns it. Returns memory from
// `allocator`.
map_style_root_property :: proc(
	self: ^Map,
	name: string,
	allocator := context.allocator,
) -> (
	json_: Maybe(string),
	err: mln_style.Error,
) {
	return mln_style.style_root_property_json(&self.style.style, name, allocator)
}

// Sets a `global-state` property on the loaded style from JSON.
map_set_global_state_property :: proc(self: ^Map, name: string, json_: string) -> (err: mln_style.Error) {
	edit := map_edit_loaded_style(self) or_return
	return mln_style.style_set_global_state_property_json(edit.style, name, json_)
}

// Sets the font faces that every font stack falls back to, for the
// style documents that load after this call. They shape the text that
// glyph PBFs can't shape, or all the text of a style without glyph
// PBFs, and draw the glyphs that come from local fonts (`Local_Glyphs`)
// before the device's fonts do.
//
// `json_` is an array of font files, each an object with a `url` and an
// optional `unicode-range`, as in a font face of a style's `font-faces`.
// It fails with `Error_Kind.Invalid_Argument` if `json_` isn't such an array.
// Without a font-face shaper, the map ignores them, as it ignores a style's
// `font-faces`.
map_set_fallback_font_faces :: proc(self: ^Map, json_: string) -> (err: mln_style.Error) {
	parsed := mln_style.parse_fallback_font_faces(json_, self.allocator) or_return
	faces := make(Font_Faces, 0, len(parsed), self.allocator)
	for &face in parsed {
		append(&faces, font_face_from_font_face(&face, self.allocator))
		mln_style.font_face_destroy(&face, self.allocator)
	}
	delete(parsed)
	map_set_fallback_font_face_list(self, faces)
	return nil
}

// Like `map_set_fallback_font_faces`, but without the JSON.
//
// Use `font_face_with_data` for a font you already have in memory, and
// `font_face_system` for the device's fonts.
//
// Takes ownership of `faces`.
map_set_fallback_font_face_list :: proc(self: ^Map, faces: Font_Faces) {
	style_loader_set_fallback_font_faces(&self.loader, shared_font_faces_create(faces, self.allocator))
}

// Whether the style document parsed, and its sprites and sources
// loaded.
@(private)
map_style_loaded :: proc(self: ^Map) -> bool {
	return(
		self.loader.document_loaded &&
		style_loader_sprites_loaded(&self.loader) &&
		style_loader_sources_loaded(&self.loader, &self.style.style) \
	)
}

// The map's current camera state.
@(require_results)
map_camera :: proc(self: ^Map) -> Camera {
	snapshot := map_snapshot(self)
	camera := snapshot.view.camera
	map_snapshot_destroy(&snapshot)
	return camera
}

// Computes camera options that fit `area` in the map's view.
map_camera_for :: proc(
	self: ^Map,
	area: ^Camera_Fit_Area,
	options: ^Camera_Fit_Options,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	return camera_for(self, area, options)
}

// Moves the camera to fit `area` in the map's view.
map_fit_camera :: proc(
	self: ^Map,
	area: ^Camera_Fit_Area,
	update: ^Camera_Fit_Update,
) -> (
	command: Camera_Command_Id,
	err: mln_style.Error,
) {
	return fit_camera_on(self, area, update)
}

// Updates how the map orients and constrains its viewport.
map_set_viewport_options :: proc(self: ^Map, options: ^Viewport_Options) {
	set_viewport(self, options)
}

// Updates how the map selects tiles to load.
map_set_tile_options :: proc(self: ^Map, options: ^Tile_Options) {
	set_tile_options(self, options)
}

// A standalone `View_Converter` for the map's current camera and terrain
// ground. Returns memory from `allocator`; free it with
// `view_converter_destroy`.
@(require_results)
map_view_converter :: proc(self: ^Map, allocator := context.allocator) -> View_Converter {
	return view_converter_make(self, allocator)
}

map_cancel_transitions :: proc(self: ^Map) {
	transform_cancel_transitions(&self.transform)
	map_trigger_repaint(self)
}

// Cancels the commands whose `Animation_Options.transition_id` equals
// `transition_id`, and leaves the others running. Requests an
// update only when a command ended.
map_cancel_transitions_with_id :: proc(self: ^Map, transition_id: u64) {
	if transform_cancel_transitions_with_id(&self.transform, transition_id) {
		map_trigger_repaint(self)
	}
}

// Moves the camera relative to where it is, as a gesture does
// (the C API's `mln_map_apply_camera_delta`): a pan, a zoom,
// turn and tilt around an anchor, a gesture phase, and the momentum a
// gesture's end continues with. See `Camera_Delta`. Returns the
// command, whose end `map_drain_command_ends` reports.
map_apply_camera_delta :: proc(self: ^Map, delta: ^Camera_Delta) -> (command: Camera_Command_Id, err: Camera_Error) {
	command = transform_apply_camera_delta(&self.transform, delta) or_return
	self.camera_mutated = true
	map_trigger_repaint(self)
	return command, nil
}

// Moves the camera to absolute values, by a jump, an ease or a flight,
// as a command or as part of a gesture (the C API's
// `mln_map_update_camera`). See `Camera_Update`. Returns the command,
// whose end `map_drain_command_ends` reports.
map_update_camera :: proc(self: ^Map, update: ^Camera_Update) -> Camera_Command_Id {
	self.camera_mutated = true
	transform_set_terrain(&self.transform, map_terrain_ground(self))
	command := transform_update_camera(&self.transform, update)
	map_trigger_repaint(self)
	return command
}

// Ends the running camera commands as closed, as when the map closes,
// which `map_drain_command_ends` reports. An owner that waits for the
// commands' ends calls it before it destroys the map.
map_close_camera :: proc(self: ^Map) {
	transform_close(&self.transform)
	map_forward_camera_events(self)
}

when ODIN_TEST {
	// Sets how drags and zooms move the camera on the globe, as
	// `map_set_camera_settings` does.
	@(private)
	map_set_globe_pan_mode :: proc(self: ^Map, mode: Globe_Pan_Mode) {
		_ = map_set_camera_settings(self, &Camera_Settings_Options{globe_pan_mode = mode})
	}
}

// Samples the camera's animations at the host's frame time, from now on,
// and starts new ones from it: call it at the start of each frame with
// `mln_style.clock_now(nil)`, before rendering. A stale frame time counts as
// unset, so commands made while the host isn't drawing start now. If an
// animation runs, the map updates for this frame at once. nil goes
// back to sampling at the current time whenever the map updates. A
// held (`transform_frame_clock_hold`) frame clock keeps its time. Still images
// ignore it.
map_set_frame_time :: proc(self: ^Map, time_: Maybe(time.Tick)) {
	transform_set_frame_time(&self.transform, time_)
	map_sample_frame(self)
}

// The clock that `map_set_frame_time` sets, for a host that sets it from the
// thread that draws, without updating the map. It then calls
// `map_sample_frame` for each frame that an animation runs in. A new handle:
// free it with `transform_frame_clock_destroy`.
@(require_results)
map_frame_clock :: proc(self: ^Map) -> Transform_Frame_Clock {
	return transform_frame_clock(&self.transform)
}

// Current monotonic timestamp in nanoseconds on the same epoch as
// plugin `Frame_Info.time_point_ns` and `mln_plugin_get_time_point_ns()`.
//
// Reads the active or held frame clock when set, falling back to
// the current time.
@(require_results)
map_time_point_ns :: proc(self: ^Map) -> i64 {
	return mln_style.instant_to_ns(transform_frame_time(&self.transform) or_else transform_clock_now(&self.transform))
}

// Updates the map for a frame at the frame clock's time, if an
// animation runs.
map_sample_frame :: proc(self: ^Map) {
	if transform_in_transition(&self.transform) {
		map_trigger_repaint(self)
	}
}

// The bounds of the area the map shows from `camera`. Fails with
// `Error_Kind.Invalid_Argument` for a camera whose corners have no `Lat_Lng`.
//
// Over terrain, the area is where the view meets the plane through the
// camera's center, as `map_camera_for_lat_lngs` fits it. In a registered
// projection, where north needn't be up, they are the bounds of the locations
// at the view's corners and the middles of its edges; with a pole inside the
// view where the projection's meridians meet, they reach the pole and span
// every longitude.
map_lat_lng_bounds_for_camera :: proc(
	self: ^Map,
	camera: ^Camera_Options,
) -> (
	bounds: mln_style.Lat_Lng_Bounds,
	err: mln_style.Error,
) {
	transform := map_fitting_transform(self, camera)
	defer transform_destroy(&transform)
	return lat_lng_bounds_for_transform(&transform, false)
}

// The camera that fits `bounds` in the view: on the flat map, the box
// sampled in the world square as `mln_style.world_mapping_lng_lat_box_samples`
// samples it, at the bearing, grown by how far its edges curve between
// samples, since the corners alone miss most of a box whose edges
// curve, as a polar cap's do in a polar projection; on the globe, its
// corners and the middles of its edges, between which its edges bulge,
// as `map_camera_for_lat_lngs` fits them.
map_camera_for_lat_lng_bounds :: proc(
	self: ^Map,
	bounds: ^mln_style.Lat_Lng_Bounds,
	options: ^Camera_Fit_Options,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	return map_camera_fitting(self, options, bounds)
}

// The camera that fits every point of `lat_lngs` inside the visible
// area less `options.margin`, with `options.center`, or else their
// middle, at the focal point, as `Camera_Fit_Options` describes. The
// camera has every field that decides what it shows: center, zoom,
// focus, bearing and pitch. Fails with `Error_Kind.Invalid_Argument` for a
// focus or a margin that isn't valid and for a margin that leaves the
// frame empty or the focal point outside it, as `Camera_Fit_Options`
// describes.
//
// On the flat map the points stand at sea level, and the center keeps
// its altitude. Over terrain, where the center will stand isn't known
// until the ground there draws, so the points fit as if they stood as
// high as the center: the camera shows them inside the frame at that
// height, whatever altitude it comes to. Points on higher ground can
// show past the frame, and those on lower ground inside it.
map_camera_for_lat_lngs :: proc(
	self: ^Map,
	lat_lngs: []mln_style.Lat_Lng,
	options: ^Camera_Fit_Options,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	if len(lat_lngs) == 0 {
		return {}, nil
	}
	return map_camera_fitting(self, options, lat_lngs)
}

// What a camera fits: the points of a list, or a box.
@(private = "file")
Fitted_Area :: union #no_nil {
	[]mln_style.Lat_Lng, // Borrowed.
	^mln_style.Lat_Lng_Bounds, // Borrowed.
}

// The camera with the center and zoom that fit `area` on a copy of the
// map's transform at `options`' focus, bearing and pitch, and with that
// focus, and that bearing and pitch clamped to the map's limits at the
// fitted zoom.
@(private = "file")
map_camera_fitting :: proc(
	self: ^Map,
	options: ^Camera_Fit_Options,
	area: Fitted_Area,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	state := &self.transform.state
	view := &state.view
	focus := options.focus.? or_else view_focus(view)
	if !focus_is_valid(focus) {
		return {}, mln_style.error_invalid_argument("camera fit focus must be within 0 and 1")
	}
	if !edge_insets_is_valid(&options.margin) {
		return {}, mln_style.error_invalid_argument("camera fit margin must be finite and at least 0")
	}
	domain := transform_state_domain(state)
	given_pitch, has_pitch := options.pitch.?
	desired_pitch := camera_domain_trial_pitch(
		&domain,
		mln_style.deg2rad(given_pitch) if has_pitch else view_pitch(view),
	)
	given_bearing, has_bearing := options.bearing.?
	desired_bearing := mln_style.deg2rad(given_bearing) if has_bearing else view_bearing_rad(view)

	make_transform :: proc(self: ^Map, focus: Focus, zoom, pitch_rad, bearing_rad: f64) -> Transform {
		copy := transform_at_zoom(&self.transform, zoom)
		if map_terrain_applies(self) {
			transform_state_set_center_altitude(&copy, 0.0)
		}
		transform_state_set_focus(&copy, focus)
		transform_state_set_pitch(&copy, pitch_rad)
		transform_state_set_bearing_rad(&copy, bearing_rad)
		return transform_from_state(copy)
	}

	fit :: proc(
		area: Fitted_Area,
		transform: ^Transform,
		options: ^Camera_Fit_Options,
		max_zoom: f64,
	) -> (
		camera: Camera_Options,
		err: mln_style.Error,
	) {
		if bounds, ok := area.(^mln_style.Lat_Lng_Bounds); ok {
			return camera_for_lat_lng_bounds(bounds, transform, &options.margin, options.center, max_zoom)
		}
		lat_lngs, _ := area.([]mln_style.Lat_Lng)
		return camera_for_lat_lngs(lat_lngs, transform, &options.margin, options.center, max_zoom)
	}

	max_zoom := options.max_zoom.? or_else math.INF_F64
	pitch := desired_pitch
	bearing := desired_bearing
	trial := make_transform(self, focus, view_zoom(view), pitch, bearing)
	defer transform_destroy(&trial)
	fitted := fit(area, &trial, options, max_zoom) or_return
	// Flattening a pitched fit or locking bearing can lower the fitted
	// zoom, which in turn can tighten the dynamic pitch/bearing ceiling;
	// iterate monotonically until the fitted pose satisfies limits at its
	// own zoom, falling back conservatively to universally legal
	// orientation and refitting if the curve hasn't converged.
	converged := false
	lowest := max_zoom
	for _ in 0 ..< 64 {
		fitted_zoom := fitted.zoom.? or_else view_zoom(view)
		lowest = support.min_num(lowest, fitted_zoom)
		center := fitted.center.? or_else view_center(view, .Unwrapped)
		desired := transform_state_pose_at(state, center, Mercator_Zoom(fitted_zoom))
		desired.pitch = pitch
		desired.bearing = bearing
		target := transform_state_resolve_pose(state, desired, CAMERA_FIELDS_POSITION, AXIS_REGIMES_RESTING, nil)
		trial_view := &trial.state.view
		geometry_changed :=
			view_is_globe(trial_view) != (view_projection_globe_transition(&target.projection) > 0.0) ||
			!mln_style.world_mapping_equal(view_world(trial_view)^, view_projection_world(&target.projection)^)
		next_pitch, next_bearing := target.pose.pitch, target.pose.bearing
		resolved_pose_destroy(&target)
		changed :=
			abs(next_pitch - pitch) > 1e-6 || abs(mln_style.wrap(next_bearing - bearing, -math.PI, math.PI)) > 1e-6
		pitch = next_pitch
		bearing = next_bearing
		if !changed && !geometry_changed {
			converged = true
			break
		}
		transform_destroy(&trial)
		trial = make_transform(self, focus, fitted_zoom, pitch, bearing)
		fitted = fit(area, &trial, options, max_zoom) or_return
	}
	if !converged {
		floor := view_projection_ground_zoom(&view_params(view).projection, Apparent_Zoom(state.limits.min_zoom))
		pitch = axis_domain_clamp_resting(camera_domain_pitch(&domain, floor), pitch)
		bearing = camera_domain_bearing(&domain, floor, nil) or_else bearing
		// If two geometries alternate at a projection boundary, a
		// fit at the lower zoom cannot cross back to the upper one.
		zoom := support.min_num(lowest, fitted.zoom.? or_else view_zoom(view))
		transform_destroy(&trial)
		trial = make_transform(self, focus, zoom, pitch, bearing)
		fitted = fit(area, &trial, options, zoom) or_return
	}

	camera = fitted
	camera.focus = focus
	camera.bearing = mln_style.rad2deg(bearing)
	camera.pitch = mln_style.rad2deg(pitch)
	return camera, nil
}

// The camera that fits every point of `geometry` (x longitude, y
// latitude), as `map_camera_for_lat_lngs` fits them. Fails as that does, and
// with `Error_Kind.Invalid_Argument` for a point with no
// `Lat_Lng` (an infinite or NaN coordinate, or a latitude beyond ±90°).
map_camera_for_geometry :: proc(
	self: ^Map,
	geometry: ^geo_types.Geometry(f64),
	options: ^Camera_Fit_Options,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	points := make([dynamic][2]f64, context.temp_allocator)
	mln_style.for_each_point(
		geometry,
		proc(point: ^[2]f64, points: ^[dynamic][2]f64) {append(points, point^)},
		&points,
	)
	lat_lngs := make([dynamic]mln_style.Lat_Lng, 0, len(points), context.temp_allocator)
	for point in points {
		append(&lat_lngs, mln_style.lat_lng_make(point.y, point.x) or_return)
	}
	return map_camera_for_lat_lngs(self, lat_lngs[:], options)
}

// The bounds of the area the map shows from `camera`, with the edges
// unwrapped toward the center when the world wraps, so that the bounds
// can cross the antimeridian; in a non-wrapping registered projection, as
// `map_lat_lng_bounds_for_camera` gives them. Fails as that does.
map_lat_lng_bounds_for_camera_unwrapped :: proc(
	self: ^Map,
	camera: ^Camera_Options,
) -> (
	bounds: mln_style.Lat_Lng_Bounds,
	err: mln_style.Error,
) {
	transform := map_fitting_transform(self, camera)
	defer transform_destroy(&transform)
	return lat_lng_bounds_for_transform(&transform, true)
}

// A copy of the map's transform moved by `camera`, without the map's
// terrain, to fit cameras and find what they show. Over terrain its
// center stands at sea level, whatever its altitude: a view is the same
// raised by any height but for where the ground meets it, so sea-level
// conversions then meet the plane through the center. Free it with
// `transform_destroy`.
@(private = "file")
map_fitting_transform :: proc(self: ^Map, camera: ^Camera_Options) -> Transform {
	transform := transform_for_query(&self.transform)
	camera := camera^
	if map_terrain_applies(self) {
		camera.center_altitude = 0.0
	}
	if camera != {} {
		transform_jump_to(&transform, &camera)
	}
	return transform
}

// Free it with `camera_settings_destroy`.
@(require_results)
map_camera_settings :: proc(self: ^Map) -> Camera_Settings {
	state := &self.transform.state
	limits := &state.limits
	return {
		bounds = limits.bounds,
		constrain_mode = limits.constrain_mode,
		min_zoom = transform_state_min_zoom(state),
		max_zoom = limits.max_zoom,
		min_pitch = limits.min_pitch,
		max_pitch = limits.max_pitch,
		bearing = limits.bearing,
		globe_pan_mode = limits.globe_pan_mode,
		elasticity = limits.elasticity,
		detents = self.transform.detents,
		notches = support.arc_clone(self.transform.notches),
		momentum = self.transform.momentum,
	}
}

map_set_camera_settings :: proc(self: ^Map, options: ^Camera_Settings_Options) -> (err: mln_style.Error) {
	camera_settings_options_validate_feel(options) or_return
	animated: Maybe(Animation_Options)
	if animation, ok := options.animation.?; ok && (animation.duration.? or_else 0) != 0 {
		animated = animation
	}
	before_center := view_center(&self.transform.state.view, .Unwrapped)
	destination: Camera_Options
	moves := false
	if camera_settings_options_has_limit_change(options) {
		limits := merged_limits(&self.transform.state.limits, options)
		destination, moves = transform_limit_destination(&self.transform, &limits, animated != nil) or_return
	}
	if detents, ok := options.detents.?; ok {
		_ = transform_set_detents(&self.transform, detents)
	}
	if notches, ok := &options.notches.?; ok {
		_ = transform_set_notches(&self.transform, camera_notches_clone(notches, self.allocator))
	}
	if momentum, ok := options.momentum.?; ok {
		_ = transform_set_momentum(&self.transform, &momentum)
	}
	if camera_settings_options_has_limit_change(options) || camera_settings_options_has_feel_change(options) {
		map_record_change(self)
	}
	if moves {
		if animation, ok := &animated.?; ok {
			self.camera_mutated = true
			transform_set_terrain(&self.transform, map_terrain_ground(self))
			transform_ease_to_limits(&self.transform, &destination, animation)
			map_trigger_repaint(self)
		} else {
			map_jump_to(self, &destination)
		}
	} else if view_center(&self.transform.state.view, .Unwrapped) != before_center {
		self.camera_mutated = true
		map_trigger_repaint(self)
	}
	return nil
}

// Fails, changing nothing, where `map_set_camera_settings` with `camera` would
// fail after `map_set_viewport_options` with `viewport`: the viewport's north
// orientation decides the least zoom the view allows.
map_check_camera_settings_with_viewport :: proc(
	self: ^Map,
	viewport: ^Viewport_Options,
	camera: ^Camera_Settings_Options,
) -> (
	err: mln_style.Error,
) {
	camera_settings_options_validate_feel(camera) or_return
	if !camera_settings_options_has_limit_change(camera) && viewport.north_orientation == nil {
		return nil
	}
	state := transform_state_clone(&self.transform.state)
	defer transform_state_destroy(&state)
	if orientation, ok := viewport.north_orientation.?; ok {
		transform_state_set_north_orientation(&state, orientation)
	}
	limits := merged_limits(&state.limits, camera)
	return transform_state_set_limits(&state, limits)
}

// Sets how the map orients and projects its view, every setting at
// once. A change of the padding keeps the center.
map_set_viewport :: proc(self: ^Map, viewport: ^Viewport) {
	map_set_viewport_keeping(self, viewport, .Center)
}

// `map_set_viewport`, with a change of the padding keeping what `keep` says.
@(private)
map_set_viewport_keeping :: proc(self: ^Map, viewport: ^Viewport, keep: Padding_Keep) {
	frustum_offset := view_frustum_offset(&self.transform.state.view)
	if viewport.center_clamped_to_ground != map_center_clamped_to_ground(self) {
		transform_set_center_clamped_to_ground(&self.transform, viewport.center_clamped_to_ground)
	}
	// Keeping the picture reads the ground that the map draws now.
	transform_set_terrain(&self.transform, map_terrain_ground(self))
	transform_set_frame(&self.transform, &viewport.padding, keep, viewport.north_orientation)
	if viewport.frustum_offset != frustum_offset {
		transform_set_frustum_offset(&self.transform, &viewport.frustum_offset)
	}
	if viewport.camera_projection != view_camera_projection(&self.transform.state.view) {
		transform_set_camera_projection(&self.transform, viewport.camera_projection)
	}
	map_trigger_repaint(self)
}

// Fails with `Error_Kind.Invalid_Argument` for an empty size.
map_set_size :: proc(self: ^Map, size: mln_style.Size) -> (err: mln_style.Error) {
	return map_resize(self, {size = size, scale_factor = self.scale_factor})
}

@(private)
map_set_size_logical :: proc(self: ^Map, size: mln_style.Size) -> (err: mln_style.Error) {
	transform_resize(&self.transform, size) or_return
	map_trigger_repaint(self)
	return nil
}

// Sets the map's scale factor: device pixels per logical pixel. The
// renderer draws the next frame at the new ratio and lays the loaded
// tiles out again without loading them, and the style loads its sprites
// again where the ratio picks their other resolution. When a render
// target is attached, updates the renderer and target framebuffer size
// in lockstep.
//
// Fails with `Error_Kind.Invalid_Argument` for a scale factor that isn't
// finite and positive.
map_set_scale_factor :: proc(self: ^Map, scale_factor: f64) -> (err: mln_style.Error) {
	snapshot := map_snapshot(self)
	size := snapshot.view.extent.size
	map_snapshot_destroy(&snapshot)
	return map_resize(self, {size = size, scale_factor = scale_factor})
}

@(private)
map_set_scale_factor_logical :: proc(self: ^Map, scale_factor: f64) -> (err: mln_style.Error) {
	pixel_ratio := validate_scale_factor(scale_factor) or_return
	if scale_factor == self.scale_factor {
		return nil
	}
	self.scale_factor = scale_factor
	events := style_loader_set_pixel_ratio(&self.loader, pixel_ratio, self.allocator)
	map_handle_load_events(self, events)
	map_trigger_repaint(self)
	return nil
}

// Sets how the style's transitions run. The settings are the map's: a
// style that loads keeps them, and its edits don't change them.
map_set_host_transition_settings :: proc(self: ^Map, settings: mln_style.Host_Transition_Settings) {
	map_apply_loaded_changes(self, settings)
}

// Sets how the map picks the tiles to load, every setting at once, in
// the units that its snapshot reports them. Publishes an update when
// they change.
map_set_tile_settings :: proc(self: ^Map, tile: ^Tile_Settings) {
	if self.tile != tile^ {
		self.tile = tile^
		map_trigger_repaint(self)
	}
}

// Sets the color the frame clears to before drawing sky and layers.
// Publishes an update when it changes.
map_set_clear_color :: proc(self: ^Map, color: mln_style.Color) {
	if self.clear_color != color {
		self.clear_color = color
		map_trigger_repaint(self)
	}
}

// Sets the samples per pixel asked for, as
// `Map_Options.antialiasing_sample_count` says. Publishes an update when it
// changes.
map_set_antialiasing_sample_count :: proc(self: ^Map, sample_count: u32) {
	count := max(sample_count, 1)
	if self.antialiasing_sample_count != count {
		self.antialiasing_sample_count = count
		map_trigger_repaint(self)
	}
}

// Where `lat_lng` lands on screen, in the copy of the world nearest the
// camera's center, standing on the ground the map draws: over terrain,
// at the height the renderer drew the ground at there (`map_ground`),
// or at the center's altitude where it drew none; on the flat map, at
// sea level. A location that nearer ground hides still has the point
// where its ground draws.
@(require_results)
map_pixel_for_lat_lng :: proc(self: ^Map, lat_lng: ^mln_style.Lat_Lng) -> Projected_Location {
	ground := map_ground(self)
	defer elevation_release(ground)
	return pixel_for_lat_lng(&self.transform.state.view, ground, lat_lng)
}

// The location that `pixel` shows on the ground the map draws: over
// terrain, where its line of sight first meets the ground the renderer
// drew (`map_ground`), or, where it meets none, as in the sky, the
// plane at the center's altitude; on the flat map, sea level.
// `map_pixel_for_lat_lng` takes the location back to the pixel, but above the
// horizon of the plane, which the line of sight doesn't meet. Fails with
// `Error_Kind.Invalid_Argument` for a NaN or infinite pixel.
map_lat_lng_for_pixel :: proc(
	self: ^Map,
	pixel: ^Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	lat_lng: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	ground := map_ground(self)
	defer elevation_release(ground)
	return lat_lng_for_pixel(&self.transform.state.view, ground, pixel, wrap_mode)
}

when ODIN_TEST {
	// Whether the globe hides a location from the camera; a Mercator map
	// hides nothing.
	@(private)
	map_is_location_occluded :: proc(self: ^Map, lat_lng: ^mln_style.Lat_Lng) -> bool {
		return transform_is_location_occluded(&self.transform, lat_lng)
	}
}

// `map_lat_lng_for_pixel` of each pixel. Fails as that does for any of them.
// Returns memory from `allocator`.
map_lat_lngs_for_pixels :: proc(
	self: ^Map,
	screen_coords: []Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
	allocator := context.allocator,
) -> (
	lat_lngs: [dynamic]mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	ground := map_ground(self)
	defer elevation_release(ground)
	view := &self.transform.state.view
	lat_lngs = make([dynamic]mln_style.Lat_Lng, 0, len(screen_coords), allocator)
	for &pixel in screen_coords {
		lat_lng, pixel_err := lat_lng_for_pixel(view, ground, &pixel, wrap_mode)
		if pixel_err != nil {
			delete(lat_lngs)
			return {}, pixel_err
		}
		append(&lat_lngs, lat_lng)
	}
	return lat_lngs, nil
}

// Places the camera by its position and orientation, and cancels the
// running camera commands. A NaN position, or a NaN or zero-length
// orientation, is ignored; the position's height is clamped to the zoom
// range.
map_set_free_camera_options :: proc(self: ^Map, camera: ^Free_Camera_Options) {
	transform_set_free_camera_options(&self.transform, camera)
	self.camera_mutated = true
	map_trigger_repaint(self)
}

// Sets whether the center stands on the terrain, at its height under
// the center (`Viewport.center_clamped_to_ground`), as `map_set_viewport`
// does. Turning it on stands a camera at rest on the ground at once, without
// camera events; turning it off leaves the altitude where it is.
map_set_center_clamped_to_ground :: proc(self: ^Map, clamped: bool) {
	if map_center_clamped_to_ground(self) != clamped {
		transform_set_center_clamped_to_ground(&self.transform, clamped)
		map_trigger_repaint(self)
	}
}

// Whether the center stands on the terrain.
@(private, require_results)
map_center_clamped_to_ground :: proc(self: ^Map) -> bool {
	return view_center_clamped_to_ground(&self.transform.state.view)
}

// Hands the transform the terrain the camera stands on
// (`map_terrain_ground`), and moves the camera onto it
// (`transform_follow_terrain`).
//
// The moves report no camera change. A still image stops following the
// terrain after `MAX_GROUND_MOVES_PER_STILL` of them, though it still
// goes back to the flat map, and its updates still carry the newest
// ground, so its frame draws.
@(private = "file")
map_follow_terrain :: proc(self: ^Map) {
	ground := map_terrain_ground(self)
	terrain, ok := ground.?
	grounded := ok && terrain.elevation != nil
	transform_set_terrain(&self.transform, ground)
	still := map_still_image_pending(self)
	if still && grounded && self.ground_moves >= MAX_GROUND_MOVES_PER_STILL {
		return
	}
	if transform_follow_terrain(&self.transform) && still && grounded {
		self.ground_moves += 1
		if self.ground_moves == MAX_GROUND_MOVES_PER_STILL {
			support.log_event(
				.Warn,
				LOG_TARGET_RENDER,
				"The camera didn't settle on the terrain: the still image shows it where it last moved",
			)
		}
	}
}

// The terrain the camera stands on: the ground the renderer last drew,
// while the style has terrain outside tile mode, on every projection;
// else none, which turns the camera's rules over terrain off. Free it with
// `terrain_ground_destroy`.
@(private = "file")
map_terrain_ground :: proc(self: ^Map) -> Maybe(Terrain_Ground) {
	// The renderer tells of the ground only after it draws an update
	// without it, so the map, which owns the style, lets go first.
	if self.style.style.terrain == nil {
		elevation_release(self.elevation)
		self.elevation = nil
	}
	if !map_terrain_applies(self) {
		return nil
	}
	return Terrain_Ground{elevation = elevation_retain(self.elevation), clamped = map_center_clamped_to_ground(self)}
}

// Whether the style's terrain applies: it has terrain, outside tile
// mode, on every projection.
@(private = "file")
map_terrain_applies :: proc(self: ^Map) -> bool {
	return self.style.style.terrain != nil && self.mode != .Tile
}

// The ground of the style's terrain as the renderer last drew it, which
// the camera stands on and the map's conversions meet
// (`map_pixel_for_lat_lng`). nil while the map draws flat: without terrain, in
// tile mode, and until the renderer draws the terrain. A new strong
// reference: release it with `elevation_release`.
@(require_results)
map_ground :: proc(self: ^Map) -> ^Elevation {
	return elevation_retain(self.elevation) if map_terrain_applies(self) else nil
}

// Counts the updates that the map has published for its renderer.
// An update that a command group holds back counts when it shows.
@(require_results)
map_update_generation :: proc(self: ^Map) -> u64 {
	return update_slot_generation(&self.updates)
}

// The generation of the update that shows the map's changes so far:
// `map_update_generation`, or while a command group holds an update back, the
// one that the outermost group's end shows.
@(require_results)
map_pending_update_generation :: proc(self: ^Map) -> u64 {
	return update_slot_pending_generation(&self.updates)
}

// Copies the map's state. Returns memory from `allocator`; free it with
// `map_snapshot_destroy`.
@(require_results)
map_snapshot :: proc(self: ^Map, allocator := context.allocator) -> Map_Snapshot {
	transform := &self.transform
	view := &transform.state.view
	free_camera := view_free_camera_options(view)
	origin := FREE_CAMERA_DEFAULT
	return {
		generation = self.generation,
		update_generation = update_slot_generation(&self.updates),
		fully_loaded = map_is_fully_loaded(self),
		gesture_in_progress = transform_is_gesture_in_progress(transform),
		transition_in_progress = transform_in_transition(transform),
		tile = self.tile,
		camera_settings = map_camera_settings(self),
		free_camera = {
			position = free_camera.position.? or_else origin.position,
			orientation = free_camera.orientation.? or_else origin.orientation,
		},
		view = view_map_view(view, self.scale_factor, allocator),
		globe_rendering = view_is_globe(view),
		north_direction = view_north_direction(view),
		host_transition = self.style.style.host_transition_settings,
		clear_color = self.clear_color,
		antialiasing_sample_count = self.antialiasing_sample_count,
	}
}

@(private = "file")
map_is_fully_loaded :: proc(self: ^Map) -> bool {
	return map_style_loaded(self) && self.renderer_fully_loaded
}

// Logs the style's sources and their state.
//
// The dump is text for people to read, a fixed sequence of lines that the
// C API's hosts and tests read as records, so each line carries its
// values in its message rather than in fields.
map_dump_debug_logs :: proc(self: ^Map) {
	rule := strings.repeat("-", 80, context.temp_allocator)
	support.log_event(.Info, LOG_TARGET_GENERAL, rule)
	support.log_event(.Info, LOG_TARGET_GENERAL, fmt.tprintf("styleURL: %s", self.loader.url.? or_else ""))
	it := map_sources(self)
	for source in map_sources_next(&it) {
		id := mln_style.source_id(source)
		support.log_event(.Info, LOG_TARGET_GENERAL, fmt.tprintf("Source::id: %s", id))
		support.log_event(
			.Info,
			LOG_TARGET_GENERAL,
			fmt.tprintf("Source::loaded: %d", int(style_loader_source_loaded(&self.loader, id))),
		)
	}
	support.log_event(.Info, LOG_TARGET_GENERAL, rule)
	if attached, ok := &self.attached.?; ok {
		target_session_dump_debug_logs(&attached.session)
	}
}

// The settings that `map_apply_settings` changes atomically. Each nil,
// and each member of the options that is nil, keeps the map's current
// setting.
//
// Free it with `map_map_settings_destroy`.
Map_Map_Settings :: struct {
	viewport:                  Viewport_Options,
	tiles:                     Tile_Options,
	camera:                    Camera_Settings_Options, // Owned.
	// The curve that eases the style's property transitions.
	transition_easing:         Maybe(mln_style.Cubic_Bezier_Interpolator),
	// Whether symbols fade in and out as their placements change.
	placement_transitions:     Maybe(bool),
	// The color the frame clears to before drawing sky and layers.
	clear_color:               Maybe(mln_style.Color),
	// The samples per pixel, as `Map_Options.antialiasing_sample_count` says.
	antialiasing_sample_count: Maybe(u32),
}

// Returns memory from `allocator`; free it with `map_map_settings_destroy`.
@(require_results)
map_map_settings_clone :: proc(self: ^Map_Map_Settings, allocator := context.allocator) -> Map_Map_Settings {
	clone := self^
	clone.camera = camera_settings_options_clone(&self.camera, allocator)
	return clone
}

map_map_settings_destroy :: proc(self: ^Map_Map_Settings) {
	camera_settings_options_destroy(&self.camera)
	self^ = {}
}

@(require_results)
map_map_settings_equal :: proc(a, b: ^Map_Map_Settings) -> bool {
	// Copies, so that a NaN differs from itself.
	x, y := a^, b^
	return(
		x.viewport == y.viewport &&
		x.tiles == y.tiles &&
		camera_settings_options_equal(&a.camera, &b.camera) &&
		x.transition_easing == y.transition_easing &&
		x.placement_transitions == y.placement_transitions &&
		x.clear_color == y.clear_color &&
		x.antialiasing_sample_count == y.antialiasing_sample_count \
	)
}

// Summary of one layer in a map's style, returned by `map_layer_infos`.
//
// Its strings come from one allocator, which `layer_info_clone` and
// `layer_info_destroy` take.
Layer_Info :: struct {
	id:           string, // Owned.
	// The layer's [type](https://maplibre.org/maplibre-style-spec/layers/#type),
	// such as `"fill"`.
	layer_type:   string, // Owned.
	// The source's ID, for a layer that takes one.
	source_id:    Maybe(string), // Owned.
	// The layer of a vector source that the layer draws.
	source_layer: Maybe(string), // Owned.
	min_zoom:     Maybe(f64),
	max_zoom:     Maybe(f64),
	visible:      bool,
}

// Returns memory from `allocator`; free it with `layer_info_destroy`.
@(require_results)
layer_info_clone :: proc(self: ^Layer_Info, allocator := context.allocator) -> Layer_Info {
	clone := self^
	clone.id = strings.clone(self.id, allocator)
	clone.layer_type = strings.clone(self.layer_type, allocator)
	clone.source_id = maybe_string_clone(self.source_id, allocator)
	clone.source_layer = maybe_string_clone(self.source_layer, allocator)
	return clone
}

// `allocator` is the one that the strings came from.
layer_info_destroy :: proc(self: ^Layer_Info, allocator := context.allocator) {
	delete(self.id, allocator)
	delete(self.layer_type, allocator)
	maybe_string_destroy(self.source_id, allocator)
	maybe_string_destroy(self.source_layer, allocator)
	self^ = {}
}

@(require_results)
layer_info_equal :: proc(a, b: ^Layer_Info) -> bool {
	// Copies, so that a NaN differs from itself.
	x, y := a^, b^
	return(
		x.id == y.id &&
		x.layer_type == y.layer_type &&
		x.source_id == y.source_id &&
		x.source_layer == y.source_layer &&
		x.min_zoom == y.min_zoom &&
		x.max_zoom == y.max_zoom &&
		x.visible == y.visible \
	)
}

// Applies every setting populated in `settings` atomically. When bounds or
// settings affecting the lowest zoom (`viewport.north_orientation`) are
// set, validates them against the resulting viewport before mutating
// anything.
map_apply_settings :: proc(self: ^Map, settings: ^Map_Map_Settings) -> (err: mln_style.Error) {
	sets_viewport := settings.viewport != {}
	sets_camera := !camera_settings_options_equal(&settings.camera, &Camera_Settings_Options{})
	sets_lowest_zoom := settings.viewport.north_orientation != nil
	if sets_camera || sets_lowest_zoom {
		map_check_camera_settings_with_viewport(self, &settings.viewport, &settings.camera) or_return
	}
	if sets_viewport {
		map_set_viewport_options(self, &settings.viewport)
	}
	if sets_camera {
		map_set_camera_settings(self, &settings.camera) or_return
	}
	if settings.tiles != {} {
		map_set_tile_options(self, &settings.tiles)
	}
	if settings.transition_easing != nil || settings.placement_transitions != nil {
		current := self.style.style.host_transition_settings
		map_set_host_transition_settings(
			self,
			{
				easing = settings.transition_easing if settings.transition_easing != nil else current.easing,
				placement_transitions = settings.placement_transitions.? or_else current.placement_transitions,
			},
		)
	}
	if color, ok := settings.clear_color.?; ok {
		map_set_clear_color(self, color)
	}
	if sample_count, ok := settings.antialiasing_sample_count.?; ok {
		map_set_antialiasing_sample_count(self, sample_count)
	}
	return nil
}

// The style's layers, from bottom to top. Returns memory from `allocator`;
// free each with `layer_info_destroy`, then the array.
@(require_results)
map_layer_infos :: proc(self: ^Map, allocator := context.allocator) -> [dynamic]Layer_Info {
	non_empty :: proc(id: string, allocator: runtime.Allocator) -> Maybe(string) {
		return strings.clone(id, allocator) if id != "" else nil
	}
	finite :: proc(zoom: f64) -> Maybe(f64) {
		return zoom if support.is_finite(zoom) else nil
	}
	infos := make([dynamic]Layer_Info, allocator)
	it := mln_style.style_layers(&self.style.style)
	for layer in mln_style.style_layers_next(&it) {
		append(
			&infos,
			Layer_Info {
				id = strings.clone(mln_style.layer_id(layer), allocator),
				layer_type = strings.clone(mln_style.layer_info(layer).name, allocator),
				source_id = non_empty(mln_style.layer_source_id(layer), allocator),
				source_layer = non_empty(mln_style.layer_source_layer(layer), allocator),
				min_zoom = finite(mln_style.layer_min_zoom(layer)),
				max_zoom = finite(mln_style.layer_max_zoom(layer)),
				visible = mln_style.layer_visibility(layer) != .None,
			},
		)
	}
	return infos
}

// Moves a layer below `before_layer_id`, or above every layer when nil.
map_move_style_layer :: proc(self: ^Map, layer_id: string, before_layer_id: Maybe(string)) -> (err: mln_style.Error) {
	edit := map_edit_loaded_style(self) or_return
	return mln_style.style_move_layer(edit.style, layer_id, before_layer_id)
}

// Serializes source `source_id` as a style JSON object (including any
// attribution reported by its source type, such as loaded TileJSON), or
// none when the style has no such source. Returns memory from `allocator`.
@(require_results)
map_source_json :: proc(self: ^Map, source_id: string, allocator := context.allocator) -> (text: string, ok: bool) {
	source := map_source(self, source_id)
	if source == nil {
		return "", false
	}
	json_ := serialize_source_json(self.registry, source, allocator)
	defer serde_json.value_destroy(&json_, allocator)
	return serde_json.to_string(json_, allocator), true
}

// Serializes all style sources as a JSON object keyed by source ID in
// style order. Returns memory from `allocator`.
@(require_results)
map_sources_json :: proc(self: ^Map, allocator := context.allocator) -> string {
	sources := serde_json.object_make(allocator)
	it := map_sources(self)
	for source in map_sources_next(&it) {
		// The ids are unique, so no member replaces another.
		serde_json.object_insert(
			&sources,
			strings.clone(mln_style.source_id(source), allocator),
			serialize_source_json(self.registry, source, allocator),
		)
	}
	value := serde_json.Value(sources)
	defer serde_json.value_destroy(&value, allocator)
	return serde_json.to_string(value, allocator)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file")
serialize_source_json :: proc(
	registry: ^Registry,
	source: ^mln_style.Source,
	allocator: runtime.Allocator,
) -> serde_json.Value {
	json_ := mln_style.source_serialize(source, allocator)
	attribution, ok := registry_source_attribution(registry, source, allocator)
	if !ok {
		return json_
	}
	members, is_object := &json_.(serde_json.Object)
	if attribution == "" || !is_object {
		delete(attribution, allocator)
		return json_
	}
	replaced, _ := serde_json.object_insert(members, strings.clone("attribution", allocator), attribution)
	serde_json.value_destroy(&replaced, allocator)
	return json_
}

// The ids of the sources that are in both `before` and `after`, as the same
// instance, and changed from one to the other, in `after`'s order. Returns
// memory from `allocator`, the ids too.
@(private = "file")
changed_sources :: proc(before: ^mln_style.Style, after: ^mln_style.Style, allocator: runtime.Allocator) -> []string {
	ids := make([dynamic]string, allocator)
	old, new_ := before.sources, after.sources
	if old == new_ {
		return ids[:]
	}
	it := mln_style.source_list_iter(new_)
	for source in mln_style.source_list_iter_next(&it) {
		id := mln_style.source_id(source)
		previous := mln_style.source_list_get(old, id)
		if previous != nil && previous.instance == source.instance && !mln_style.source_ptr_eq(previous, source) {
			append(&ids, strings.clone(id, allocator))
		}
	}
	return ids[:]
}

// `current` with the limits that `options` sets.
@(private = "file")
merged_limits :: proc(current: ^Camera_Limits, options: ^Camera_Settings_Options) -> Camera_Limits {
	return {
		bounds = options.bounds if options.bounds != nil else current.bounds,
		constrain_mode = options.constrain_mode.? or_else current.constrain_mode,
		min_zoom = options.min_zoom.? or_else current.min_zoom,
		max_zoom = options.max_zoom.? or_else current.max_zoom,
		min_pitch = options.min_pitch.? or_else current.min_pitch,
		max_pitch = options.max_pitch.? or_else current.max_pitch,
		bearing = options.bearing.? or_else current.bearing,
		globe_pan_mode = options.globe_pan_mode.? or_else current.globe_pan_mode,
		elasticity = options.elasticity.? or_else current.elasticity,
	}
}

// Resolves an evaluated style `definition` against `registry`, falling back
// to Mercator when a name isn't registered or when `tile_mode` asks for a
// spherical projection. Returns memory from `allocator`; free it with
// `view_projection_destroy`.
@(private = "file")
resolve_style_projection :: proc(
	definition: ^mln_style.Projection_Definition,
	registry: ^mln_style.Style_Registry,
	tile_mode: bool,
	allocator: runtime.Allocator,
) -> View_Projection {
	lookup :: proc(
		registry: ^mln_style.Style_Registry,
		name: string,
		allocator: runtime.Allocator,
	) -> mln_style.Map_Projection {
		projection := mln_style.style_registry_projection(registry, name)
		if projection == nil {
			return mln_style.map_projection_mercator()
		}
		return mln_style.map_projection_clone(projection, allocator)
	}
	from := lookup(registry, mln_style.projection_name_as_str(&definition.from), allocator)
	to := lookup(registry, mln_style.projection_name_as_str(&definition.to), allocator)
	if tile_mode && (mln_style.map_projection_is_spherical(&from) || mln_style.map_projection_is_spherical(&to)) {
		mln_style.map_projection_destroy(&from)
		mln_style.map_projection_destroy(&to)
		return view_projection_mercator()
	}
	projection, err := view_projection_between(from, to, definition.transition)
	return projection if err == nil else view_projection_mercator()
}
