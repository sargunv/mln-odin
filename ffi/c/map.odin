package mln_ffi_c

import "base:runtime"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// `map.h`: maps' lifecycle, snapshots, settings, size, styles by URL or
// JSON, and feature state.

// Always behind a reference, which `map_resolve` and `find` give. Crosses
// threads.
@(private)
Map_Object :: struct {
	using arc:   support.Arc,
	map_:        mln_runtime.Map `debug:"map"`, // Owned.
	// The handles of the runtime's maps, which this map's entry leaves once
	// it is released.
	handles:     ^Shared_Map_Handles, // Strong.
	// Keeps the runtime's registry callback registrations alive while this map
	// lives.
	keep_alive:  Keep_Alive, // Strong.
	wakes_mutex: sync.Mutex,
	// The queued wakes of the map's current or most recent attached render
	// target, if any.
	wakes:       Maybe(Target_Wakes), // guarded by wakes_mutex. Owned.
}

// Destroys the map before it lets go of the rest.
@(private = "file")
map_object_destroy :: proc(self: ^Map_Object) {
	mln_runtime.map_destroy(&self.map_)
	support.arc_release(self.handles)
	support.arc_release(self.keep_alive)
	if wakes, ok := &self.wakes.?; ok {
		target_wakes_destroy(wakes)
	}
}

// Takes ownership of `pending`; a nil one discards the result, and logs a
// failure.
@(private, require_results)
map_object_command_reply :: proc(
	self: ^Map_Object,
	pending: Maybe(Pending_Completion),
) -> mln_runtime.Reply(mln_runtime.Applied) {
	if pending == nil {
		return discard_reply(mln_runtime.Applied)
	}
	return reply(
		pending,
		support.task_make(
			mln_runtime.map_clone(&self.map_),
			proc(map_: ^mln_runtime.Map, call: ^Reply_Call(mln_runtime.Applied)) {
				call.generations = generations(map_, &call.result if call.result_err == nil else nil)
				call.err = error_from_error(call.result_err)
			},
			mln_runtime.map_destroy,
		),
	)
}

// Returns the queued wakes of the attached render target, a copy that the
// caller frees with `target_wakes_destroy`, or `.INVALID_STATE` when none has
// been attached yet.
@(private)
map_object_wakes :: proc(self: ^Map_Object) -> (wakes: Target_Wakes, err: Error) {
	sync.guard(&self.wakes_mutex)
	current, ok := &self.wakes.?
	if !ok {
		return {}, error_invalid_state("the map has no attached render target")
	}
	return target_wakes_clone(current), nil
}

@(private = "file")
map_handles := Handle_Table(Map_Object) {
	kind = .Map,
}

// The map that `map_` names: a new strong reference, which the caller releases
// with `support.arc_release`.
@(private)
map_resolve :: proc(map_: mln_map) -> (object: ^Map_Object, err: Error) {
	return handle_table_get(&map_handles, u64(map_))
}

// The map that `map_` names, a new strong reference, or nil when it was
// retired.
@(private)
find :: proc(map_: mln_map) -> (object: ^Map_Object, err: Error) {
	return handle_table_find(&map_handles, u64(map_))
}

// The generations of the map's latest snapshot, which a query or a failed
// command reports, as do the failure's events.
@(private, require_results)
snapshot_generations :: proc(map_: ^mln_runtime.Map) -> Generations {
	snapshot, err := mln_runtime.map_snapshot(map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	if err != nil {
		return {}
	}
	return Generations{snapshot = snapshot.generation, render_update = snapshot.update_generation}
}

// The generations that a command's completion reports: those it applied at, or
// for a failure (`applied` is nil), those of the map's latest snapshot.
@(private, require_results)
generations :: proc(map_: ^mln_runtime.Map, applied: ^mln_runtime.Applied) -> Generations {
	if applied == nil {
		return snapshot_generations(map_)
	}
	return Generations{snapshot = applied.generation, render_update = applied.render_update_generation}
}

// Begins a map command, which takes an optional completion: the map that `map_` names, a new strong reference, and the
// reply that the command takes ownership of. The caller sends the command at once, as nothing else ends the reply.
//
// `completion` is null or valid for the header's use of it.
@(private)
command_begin :: proc(
	map_: mln_map,
	completion: ^mln_completion,
) -> (
	object: ^Map_Object,
	reply: mln_runtime.Reply(mln_runtime.Applied),
	err: Error,
) {
	object = map_resolve(map_) or_return
	pending, pending_err := pending_completion_optional(completion)
	if pending_err != nil {
		support.arc_release(object)
		return nil, {}, pending_err
	}
	return object, map_object_command_reply(object, pending), nil
}

// Begins a map query or render operation, as `command_begin` does a command. The completion reports the snapshot
// generations at the time the result is delivered.
//
// `T` is the type of the runtime's result. `value` makes the completion's value of the result, which it takes ownership
// of, on the thread that delivers it: the memory of both is from `context.allocator`, the runtime's.
//
// `completion` is null or valid for the header's use of it.
@(private)
query_begin :: proc(
	$T: typeid,
	map_: mln_map,
	completion: ^mln_completion,
	value: proc(result: T) -> Completion_Value,
) -> (
	object: ^Map_Object,
	reply_: mln_runtime.Reply(T),
	err: Error,
) {
	Captures :: struct {
		map_:  mln_runtime.Map, // Owned.
		value: proc(result: T) -> Completion_Value,
	}
	object = map_resolve(map_) or_return
	pending, pending_err := pending_completion_make(completion)
	if pending_err != nil {
		support.arc_release(object)
		return nil, {}, pending_err
	}
	captures := Captures {
		map_  = mln_runtime.map_clone(&object.map_),
		value = value,
	}
	return object, reply(pending, support.task_make(captures, proc(captures: ^Captures, call: ^Reply_Call(T)) {
				call.generations = snapshot_generations(&captures.map_)
				if call.result_err != nil {
					call.err = error_from_error(call.result_err)
				} else {
					call.value = captures.value(call.result)
				}
			}, proc(captures: ^Captures) {mln_runtime.map_destroy(&captures.map_)})), nil
}

// The runtime layer's options for a caller's `mln_map_create_options`.
//
// `options` is null or points to a readable `mln_map_create_options` of the
// size it declares, whose views are valid.
//
// Returns memory from `allocator`, for `mln_runtime.runtime_begin_create_map`;
// else free it with `mln_engine.map_options_destroy(&value.map_, allocator)`.
@(private)
map_options :: proc(
	options: ^mln_map_create_options,
	allocator := context.allocator,
) -> (
	value: mln_runtime.Map_Options,
	err: Error,
) {
	options := read_sized(options) or_return
	fields := check_fields(options.fields, KNOWN_MAP_CREATE_OPTION_FIELDS, "mln_map_create_options.fields") or_return
	event_mask := mln_runtime.EVENT_MASK_ALL
	if .EVENT_MASK in fields {
		mask, known := mln_runtime.event_mask_from_bits(transmute(u64)options.event_mask)
		if !known {
			return {}, error_invalid_argument("mln_map_create_options.event_mask contains unknown bits")
		}
		event_mask = mask
	}
	extent := options.initial_extent
	if extent.width == 0 ||
	   extent.height == 0 ||
	   !support.is_finite(extent.scale_factor) ||
	   extent.scale_factor <= 0.0 {
		return {}, error_invalid_argument("initial extent dimensions and scale factor must be positive")
	}
	mode: mln_engine.Map_Mode
	switch enum_value(options.map_mode, .CONTINUOUS, .TILE, "map_mode") or_return {
	case .CONTINUOUS:
		mode = .Continuous
	case .STATIC:
		mode = .Static
	case .TILE:
		mode = .Tile
	}
	terrain := mln_engine.TERRAIN_OPTIONS_DEFAULT
	if .TERRAIN_SKIRT_LENGTH in fields {
		switch enum_value(options.terrain_skirt_length, .AUTO, .NONE, "terrain_skirt_length") or_return {
		case .AUTO:
			terrain.skirt_length = .Auto
		case .NONE:
			terrain.skirt_length = .None
		}
	}
	terrain.drape_memory_limit = options.terrain_drape_memory_limit if .TERRAIN_DRAPE_MEMORY_LIMIT in fields else nil
	// Borrowed, as is `language`: copied once nothing can fail.
	faces := buffer_text(options.fallback_font_faces, "mln_map_create_options.fallback_font_faces") or_return
	if faces != "" {
		// Checked here, so that the call fails rather than the map's
		// creation, and on the parse thread, which has the stack for it. It
		// borrows `faces`, as this thread waits for it.
		parsed := run(support.task_make(faces, proc(json_: ^string, out: ^mln_style.Error) {
				font_faces, parse_err := mln_style.parse_fallback_font_faces(json_^)
				support.destroy_list(&font_faces, mln_style.font_face_destroy)
				out^ = parse_err
			})) or_return
		if parsed != nil {
			return {}, error_invalid_argumentf("mln_map_create_options.fallback_font_faces is invalid: %s", parsed.message)
		}
	}
	language := buffer_text(options.text_language, "mln_map_create_options.text_language") or_return
	if language != "" && !is_language_tag(language) {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "mln_map_create_options.text_language ")
		support.write_rust_debug_str(&b, language)
		strings.write_string(&b, " isn't a BCP 47 language tag")
		return {}, error_invalid_argument(strings.to_string(b))
	}
	value = mln_runtime.Map_Options {
		map_       = mln_engine.MAP_OPTIONS_DEFAULT,
		event_mask = event_mask,
	}
	value.map_.map_mode = mode
	value.map_.size = {extent.width, extent.height}
	value.map_.scale_factor = extent.scale_factor
	value.map_.terrain = terrain
	if faces != "" {
		value.map_.fallback_font_faces = strings.clone(faces, allocator)
	}
	value.map_.system_fonts = options.system_fonts_enabled if .SYSTEM_FONTS_ENABLED in fields else true
	value.map_.local_ideographs = options.local_ideographs_enabled if .LOCAL_IDEOGRAPHS_ENABLED in fields else true
	if language != "" {
		value.map_.text_language = strings.clone(language, allocator)
	}
	value.map_.tile_cache_enabled = options.tile_cache_enabled if .TILE_CACHE_ENABLED in fields else true
	if .ANTIALIASING_SAMPLE_COUNT in fields {
		value.map_.antialiasing_sample_count = max(options.antialiasing_sample_count, 1)
	}
	return value, nil
}

// Whether `tag` is spelled as a BCP 47 language tag: subtags of one to
// eight ASCII letters and digits, joined by hyphens. A POSIX locale, such
// as `en_US.UTF-8`, isn't.
@(private = "file", require_results)
is_language_tag :: proc(tag: string) -> bool {
	rest := tag
	for {
		subtag, after, more := support.split_once(rest, "-")
		if len(subtag) < 1 || len(subtag) > 8 {
			return false
		}
		for i in 0 ..< len(subtag) {
			if !support.is_ascii_alphanumeric(subtag[i]) {
				return false
			}
		}
		if !more {
			return true
		}
		rest = after
	}
}

@(private)
mln_runtime_create_map :: proc(
	runtime_: mln_runtime_,
	options: ^mln_map_create_options,
	out_map: ^mln_map,
	completion: ^mln_completion,
) -> Error {
	options := map_options(options) or_return
	defer mln_engine.map_options_destroy(&options.map_)
	out_handle(out_map, "out_map") or_return
	object := runtime_resolve(runtime_) or_return
	defer support.arc_release(object)
	pending := pending_completion_make(completion) or_return
	reply_ := reply(pending, support.task_from_proc(proc(call: ^Reply_Call(mln_runtime.Applied)) {
			if call.result_err == nil {
				call.generations = Generations {
					snapshot      = call.result.generation,
					render_update = call.result.render_update_generation,
				}
			}
			call.err = error_from_error(call.result_err)
		}))
	// `runtime_begin_create_map` owns the options from here on.
	sent := options
	options = {}
	creation, create_err := mln_runtime.runtime_begin_create_map(&object.runtime, sent, reply_)
	error_from_error(create_err) or_return
	defer mln_runtime.map_creation_destroy(&creation)
	id := mln_runtime.map_id(&creation.map_)
	handle := handle_table_insert(
		&map_handles,
		support.arc_create(
			Map_Object {
				map_ = mln_runtime.map_clone(&creation.map_),
				handles = support.arc_clone(object.maps),
				keep_alive = support.arc_clone(object.keep_alive),
				wakes = nil,
			},
			map_object_destroy,
		),
	) or_return
	// Publish the handle before creation posts so creation events and the
	// completion callback both see it.
	maps := &object.maps.map_handles
	if sync.guard(&maps.mutex) {
		maps.handles[id] = handle
	}
	out_map^ = mln_map(handle)
	mln_runtime.map_creation_post(&creation)
	return nil
}

// The ID of the attachment that a map's teardown retires, which the teardown
// tells its reply's callback.
@(private = "file")
Retiring_Id :: struct {
	using arc:   support.Arc,
	mutex:       sync.Mutex,
	retiring_id: Maybe(u64), // guarded by mutex
}

@(private = "file")
retiring_id_set :: proc(self: ^Retiring_Id, target_id: u64) {
	sync.guard(&self.mutex)
	self.retiring_id = target_id
}

// Takes the ID, if one is set.
@(private = "file", require_results)
retiring_id_take :: proc(self: ^Retiring_Id) -> (target_id: u64, ok: bool) {
	sync.guard(&self.mutex)
	target_id, ok = self.retiring_id.?
	self.retiring_id = nil
	return target_id, ok
}

@(private = "file")
map_handles_remove :: proc(self: ^Shared_Map_Handles, id: mln_runtime.Map_Id) {
	sync.guard(&self.map_handles.mutex)
	delete_key(&self.map_handles.handles, id)
}

// Lets the table go of the map's object, which the caller still holds.
@(private = "file")
maps_remove :: proc(map_: mln_map) {
	removed, _ := handle_table_remove(&map_handles, u64(map_))
	support.arc_release(removed)
}

@(private)
mln_map_release :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	pending := pending_completion_make(completion) or_return
	defer pending_completion_destroy(&pending)
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	Captures :: struct {
		map_:        mln_map,
		retiring_id: ^Retiring_Id, // Strong.
		handles:     ^Shared_Map_Handles, // Strong.
		id:          mln_runtime.Map_Id,
		keep_alive:  Keep_Alive, // Strong.
		pending:     Pending_Completion, // Owned.
	}
	retiring_id := support.arc_create(Retiring_Id{})
	defer support.arc_release(retiring_id)
	captures := Captures {
		map_        = map_,
		retiring_id = support.arc_clone(retiring_id),
		handles     = support.arc_clone(object.handles),
		id          = mln_runtime.map_id(&object.map_),
		keep_alive  = support.arc_clone(object.keep_alive),
		pending     = pending,
	}
	pending = {}
	reply_ := mln_runtime.reply_callback(
		support.task_make(captures, proc(captures: ^Captures, result: mln_runtime.Reply_Result(struct {})) {
				if target_id, ok := retiring_id_take(captures.retiring_id); ok {
					clear_retiring(captures.map_, target_id)
				}
				map_handles_remove(captures.handles, captures.id)
				support.arc_release(captures.keep_alive)
				captures.keep_alive = nil
				accepted := pending_completion_accept(captures.pending)
				captures.pending = {}
				completion_complete(accepted, {}, error_from_error(result.err), {})
			}, proc(captures: ^Captures) {
				support.arc_release(captures.retiring_id)
				support.arc_release(captures.handles)
				support.arc_release(captures.keep_alive)
				pending_completion_destroy(&captures.pending)
			}),
	)
	On_Retiring :: struct {
		map_:        mln_map,
		object:      ^Map_Object,
		retiring_id: ^Retiring_Id,
	}
	env := On_Retiring{map_, object, retiring_id}
	return error_from_error(
		mln_runtime.map_release_with(&object.map_, reply_, proc(target: Maybe(u64), env: ^On_Retiring) {
				if target_id, ok := target.?; ok {
					retiring_id_set(env.retiring_id, target_id)
					mark_retiring(env.map_, target_id)
				} else if sync.guard(&env.object.wakes_mutex) {
					if wakes, attached := &env.object.wakes.?; attached {
						mark_retiring_if_servicing(env.map_, wakes.id)
					}
				}
				maps_remove(env.map_)
			}, &env),
	)
}

// Releases `map_` whatever its state, without waiting, as
// `mln_handle_dispose()` does. A map that was released or disposed already
// leaves nothing to do. With `keep_graphics`, any attached target keeps its
// graphics objects until process exit, for host GC finalizers.
@(private, require_results)
map_dispose :: proc(map_: mln_map, keep_graphics: bool) -> Error {
	object := handle_table_retire(&map_handles, u64(map_)) or_return
	if object == nil {
		return nil
	}
	defer support.arc_release(object)
	Captures :: struct {
		map_:        mln_map,
		retiring_id: ^Retiring_Id, // Strong.
		handles:     ^Shared_Map_Handles, // Strong.
		id:          mln_runtime.Map_Id,
		keep_alive:  Keep_Alive, // Strong.
	}
	retiring_id := support.arc_create(Retiring_Id{})
	defer support.arc_release(retiring_id)
	captures := Captures {
		map_        = map_,
		retiring_id = support.arc_clone(retiring_id),
		handles     = support.arc_clone(object.handles),
		id          = mln_runtime.map_id(&object.map_),
		keep_alive  = support.arc_clone(object.keep_alive),
	}
	reply_ := mln_runtime.reply_callback(
		support.task_make(captures, proc(captures: ^Captures, _: mln_runtime.Reply_Result(struct {})) {
				if target_id, ok := retiring_id_take(captures.retiring_id); ok {
					clear_retiring(captures.map_, target_id)
				}
				map_handles_remove(captures.handles, captures.id)
			}, proc(captures: ^Captures) {
				support.arc_release(captures.keep_alive)
				support.arc_release(captures.retiring_id)
				support.arc_release(captures.handles)
			}),
	)
	On_Retiring :: struct {
		map_:        mln_map,
		object:      ^Map_Object,
		retiring_id: ^Retiring_Id,
	}
	env := On_Retiring{map_, object, retiring_id}
	return error_from_error(
		mln_runtime.map_dispose_with(&object.map_, keep_graphics, reply_, proc(target: Maybe(u64), env: ^On_Retiring) {
				previous: Maybe(Target_Wakes)
				if sync.guard(&env.object.wakes_mutex) {
					previous = env.object.wakes
					env.object.wakes = nil
				}
				wakes, attached := &previous.?
				if target_id, ok := target.?; ok {
					retiring_id_set(env.retiring_id, target_id)
					mark_retiring(env.map_, target_id)
				} else if attached {
					mark_retiring_if_servicing(env.map_, wakes.id)
				}
				maps_remove(env.map_)
				if attached {
					target_wakes_destroy(wakes)
				}
			}, &env),
	)
}

@(private = "file", require_results)
from_snapshot :: proc(snapshot: ^mln_engine.Map_Snapshot, event_mask: mln_runtime_event_flags) -> mln_map_snapshot {
	tile := &snapshot.tile
	camera_settings := &snapshot.camera_settings
	area := camera_settings.bounds.? or_else mln_style.LAT_LNG_BOUNDS_WORLD
	position := snapshot.free_camera.position
	orientation := snapshot.free_camera.orientation
	easing := mln_style.DEFAULT_STYLE_TRANSITION_EASE
	if curve, ok := &snapshot.host_transition.easing.?; ok {
		easing = curve.control_points
	}
	clear_color := mln_style.color_to_srgb(snapshot.clear_color)
	return mln_map_snapshot {
		size = size_of(mln_map_snapshot),
		generation = snapshot.generation,
		fully_loaded = snapshot.fully_loaded,
		gesture_in_progress = snapshot.gesture_in_progress,
		transition_in_progress = snapshot.transition_in_progress,
		event_mask = event_mask,
		latest_render_update_generation = snapshot.update_generation,
		tile = {
			prefetch_zoom_delta = u32(tile.prefetch_zoom_delta),
			lod_zoom_tolerance = tile.lod_zoom_tolerance,
			lod_zoom_shift = tile.lod_zoom_shift,
		},
		camera_settings = {
			bounds = {southwest = from_lat_lng(area.sw), northeast = from_lat_lng(area.ne)},
			unbounded = camera_settings.bounds == nil,
			constrain_mode = from_constrain_mode(camera_settings.constrain_mode),
			min_zoom = camera_settings.min_zoom,
			max_zoom = camera_settings.max_zoom,
			min_pitch = camera_settings.min_pitch,
			max_pitch = from_pitch_limit(camera_settings.max_pitch),
			bearing = from_bearing_limit(camera_settings.bearing),
			globe_pan_mode = from_globe_pan_mode(camera_settings.globe_pan_mode),
			elasticity = from_camera_elasticity(camera_settings.elasticity),
			detents = from_camera_detents(camera_settings.detents),
			notches = from_camera_notches(camera_settings.notches),
			momentum = from_camera_momentum(&camera_settings.momentum),
		},
		free_camera = {
			position = {x = position.x, y = position.y, z = position.z},
			orientation = {x = orientation.x, y = orientation.y, z = orientation.z, w = orientation.w},
		},
		view = from_map_view(&snapshot.view),
		globe_rendering = snapshot.globe_rendering,
		transitions = {
			easing = {x1 = easing[0], y1 = easing[1], x2 = easing[2], y2 = easing[3]},
			enable_placement_transitions = snapshot.host_transition.placement_transitions,
		},
		north_direction = from_north_direction(snapshot.north_direction),
		clear_color = {r = clear_color.r, g = clear_color.g, b = clear_color.b, a = clear_color.a},
		antialiasing_sample_count = snapshot.antialiasing_sample_count,
	}
}

@(private)
mln_map_get_snapshot :: proc(map_: mln_map, out_snapshot: ^mln_map_snapshot) -> Error {
	require_non_null(out_snapshot, "out_snapshot") or_return
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	snapshot, event_mask, err := mln_runtime.map_snapshot_and_event_mask(&object.map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	error_from_error(err) or_return
	result := from_snapshot(&snapshot, transmute(mln_runtime_event_flags)event_mask)
	return write_sized(out_snapshot, &result)
}

@(private)
mln_map_resize :: proc(map_: mln_map, extent: mln_logical_extent, completion: ^mln_completion) -> Error {
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	logical := mln_engine.Logical_Extent {
		size         = {extent.width, extent.height},
		scale_factor = extent.scale_factor,
	}
	pending := pending_completion_optional(completion) or_return
	return error_from_error(mln_runtime.map_resize(&object.map_, logical, map_object_command_reply(object, pending)))
}

@(private)
mln_map_request_repaint :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_request_repaint(&object.map_, reply))
}

@(private)
mln_map_begin_command_group :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_begin_command_group(&object.map_, reply))
}

@(private)
mln_map_end_command_group :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_end_command_group(&object.map_, reply))
}

// The settings that a caller's map options change.
//
// `options` is null or points to a readable struct of the size it declares,
// whose members that `fields` marks are initialized: no other member is read.
//
// Free the settings with `mln_engine.map_map_settings_destroy(&value.map_)`.
@(private)
map_settings :: proc(
	options: ^mln_map_options,
	allocator := context.allocator,
) -> (
	value: mln_runtime.Map_Settings,
	err: Error,
) {
	// Each member below is read only when its bit marks it initialized.
	raw := read_sized(options) or_return
	fields := check_fields(raw.fields, KNOWN_MAP_OPTION_FIELDS, "mln_map_options.fields") or_return
	if .EVENT_MASK in fields {
		event_mask, known := mln_runtime.event_mask_from_bits(transmute(u64)raw.event_mask)
		if !known {
			return {}, error_invalid_argument("event mask contains unknown bits")
		}
		value.event_mask = event_mask
	}
	if .TRANSITION_EASING in fields {
		value.map_.transition_easing = unit_bezier(raw.transition_easing, "transition_easing") or_return
	}
	if .CLEAR_COLOR in fields {
		value.map_.clear_color = color(raw.clear_color, "clear_color") or_return
	}
	if .ANTIALIASING_SAMPLE_COUNT in fields {
		value.map_.antialiasing_sample_count = raw.antialiasing_sample_count
	}
	value.map_.viewport = viewport_options(fields, &raw) or_return
	value.map_.tiles = tile_options(fields, &raw) or_return
	value.map_.camera = camera_settings_options(fields, &raw, allocator) or_return
	if .ENABLE_PLACEMENT_TRANSITIONS in fields {
		value.map_.placement_transitions = raw.enable_placement_transitions
	}
	return value, nil
}

@(private)
mln_map_set_options :: proc(map_: mln_map, options: ^mln_map_options, completion: ^mln_completion) -> Error {
	settings := map_settings(options) or_return
	defer mln_engine.map_map_settings_destroy(&settings.map_)
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_set_settings(&object.map_, &settings, reply))
}

// A caller's JSON document, as `mln_json_document` gives it.
@(private)
Json_Document :: union #no_nil {
	// A URL of at least one byte. Owned.
	string,
	// The caller's view of JSON text of at least one byte, which the caller of
	// `json_document` decodes as its function's header says.
	mln_buffer_view,
}

// Frees the URL, from `allocator`.
@(private)
json_document_destroy :: proc(self: ^Json_Document, allocator := context.allocator) {
	if url, ok := self.(string); ok {
		delete(url, allocator)
	}
	self^ = {}
}

// The document at `document`, which `name` names.
//
// `document` is null or points to a readable struct of the size it
// declares, whose views are valid for `buffer_text`.
//
// Returns memory from `allocator`; free it with `json_document_destroy`.
@(private)
json_document :: proc(
	document: ^mln_json_document,
	name: string,
	allocator := context.allocator,
) -> (
	value: Json_Document,
	err: Error,
) {
	if document == nil {
		return {}, error_invalid_argumentf("%s must not be null", name)
	}
	document := read_sized(document) or_return
	#partial switch document.kind {
	case .URL:
		if document.data.url.size == 0 {
			return {}, error_invalid_argumentf("%s URL must not be empty", name)
		}
		url := buffer_text(document.data.url, name) or_return
		return strings.clone(url, allocator), nil
	case .TEXT:
		if document.data.text.size == 0 {
			return {}, error_invalid_argumentf("%s text must not be empty", name)
		}
		return document.data.text, nil
	}
	return {}, error_invalid_argumentf("%s kind is invalid", name)
}

@(private)
mln_map_set_style :: proc(map_: mln_map, style: ^mln_json_document, completion: ^mln_completion) -> Error {
	document := json_document(style, "style") or_return
	defer json_document_destroy(&document)
	switch source in document {
	case string:
		object, reply := command_begin(map_, completion) or_return
		defer support.arc_release(object)
		return error_from_error(mln_runtime.map_set_style_url(&object.map_, source, reply))
	case mln_buffer_view:
		json_ := buffer_text(source, "style") or_return
		object, reply := command_begin(map_, completion) or_return
		defer support.arc_release(object)
		return error_from_error(mln_runtime.map_set_style_json(&object.map_, json_, reply))
	}
	return nil
}

@(private)
mln_map_get_loaded_style_json :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(string, map_, completion, proc(json_: string) -> Completion_Value {
		defer delete(json_)
		return lent_text_completion_value(lent_text_make(json_))
	}) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_loaded_style_json(&object.map_, reply))
}

@(private)
mln_map_get_style_url :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(Maybe(string), map_, completion, proc(url: Maybe(string)) -> Completion_Value {
		url := url.? or_else ""
		defer delete(url)
		return lent_text_completion_value(lent_text_make(url))
	}) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_style_url(&object.map_, reply))
}

@(private)
mln_map_request_still_image :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(struct {}, map_, completion, no_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_request_still_image(&object.map_, reply))
}

// Feature state

// The text of a caller's view, which may be empty but never null with a
// size.
//
// As for `buffer_text`. Returns a copy from `allocator`.
@(private = "file")
selector_text :: proc(
	view: mln_buffer_view,
	name: string,
	allocator := context.allocator,
) -> (
	text: string,
	err: Error,
) {
	if view.data == nil && view.size != 0 {
		return "", error_invalid_argumentf("%s must not be null", name)
	}
	borrowed := buffer_text(view, name) or_return
	return strings.clone(borrowed, allocator), nil
}

// The runtime layer's selector for a caller's `mln_feature_state_selector`.
//
// `selector_` is null or points to a readable selector of the size it
// declares, whose views are valid.
//
// Returns memory from `allocator`; free it with
// `mln_engine.feature_state_selector_destroy`.
@(private = "file")
selector :: proc(
	selector_: ^mln_feature_state_selector,
	allocator := context.allocator,
) -> (
	value: mln_engine.Feature_State_Selector,
	err: Error,
) {
	if selector_ == nil {
		return {}, error_invalid_argument("feature state selector must not be null")
	}
	selector_ := read_sized(selector_) or_return
	if selector_.fields &~ KNOWN_FEATURE_STATE_SELECTOR_FIELDS != {} {
		return {}, error_invalid_argument("feature state selector has unknown fields")
	}
	checked: mln_engine.Feature_State_Selector
	defer if err != nil {
		mln_engine.feature_state_selector_destroy(&checked, allocator)
	}
	checked.source_id = selector_text(selector_.source_id, "feature state source_id", allocator) or_return
	// An empty one owns no memory.
	if id := selector_text(selector_.source_layer_id, "feature state source_layer_id", allocator) or_return; id != "" {
		checked.source_layer_id = id
	}
	if key := selector_text(selector_.state_key, "feature state state_key", allocator) or_return; key != "" {
		checked.state_key = key
	}
	if .FEATURE_ID in selector_.fields {
		id := selector_.feature_id
		// Each arm reads the member that `type` names.
		#partial switch id.type {
		case .STRING:
			text := selector_text(id.data.string_value, "feature_id string_value", allocator) or_return
			checked.feature_id = mln_style.Identifier(text)
		case .UINT:
			checked.feature_id = mln_style.Identifier(id.data.uint_value)
		case .INT:
			checked.feature_id = mln_style.Identifier(id.data.int_value)
		case .DOUBLE:
			checked.feature_id = mln_style.Identifier(id.data.double_value)
		case:
			return {}, error_invalid_argument("feature_id has an unknown type")
		}
	}
	return checked, nil
}

// What the parse thread gives back, its error in the caller's temp memory.
@(private = "file")
Feature_State_Result :: struct {
	value: mln_engine.Feature_State,
	err:   Error,
}

// The state that the JSON object `json_` holds, parsed on the parse thread.
//
// Returns memory from `allocator`: what `mln_runtime.map_set_feature_state`
// takes over.
@(private = "file")
feature_state :: proc(json_: string, allocator := context.allocator) -> (state: mln_engine.Feature_State, err: Error) {
	if json_ == "" {
		return {}, error_invalid_argument("feature state must not be empty")
	}
	Captures :: struct {
		json:      string, // Borrowed: valid while the caller waits.
		allocator: runtime.Allocator,
	}
	result := run(
		support.task_make(
		Captures{json_, allocator},
		proc(captures: ^Captures, out: ^Feature_State_Result) {
			value, parse_err := serde_json.from_str(captures.json)
			defer serde_json.value_destroy(&value)
			if parse_err != nil {
				out.err = error_invalid_argumentf(
					"feature state isn't valid JSON: %s",
					serde_json.error_text(parse_err),
				)
				return
			}
			members, ok := &value.(serde_json.Object)
			if !ok {
				out.err = error_invalid_argument("feature state must be a JSON object")
				return
			}
			out.value = mln_style.value_object_make(captures.allocator)
			for &member in members {
				// The object has each key once, so no member replaces another.
				mln_style.sorted_map_insert(
					&out.value,
					strings.clone(member.key, captures.allocator),
					mln_style.json_to_value(&member.value, captures.allocator),
				)
			}
		},
		),
	) or_return
	return result.value, result.err
}

@(private)
mln_map_set_feature_state :: proc(
	map_: mln_map,
	selector_: ^mln_feature_state_selector,
	state: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	selected := selector(selector_) or_return
	defer mln_engine.feature_state_selector_destroy(&selected)
	json_ := buffer_text(state, "feature state") or_return
	parsed := feature_state(json_) or_return
	defer mln_style.sorted_map_destroy(&parsed)
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	state := parsed
	parsed = {}
	return error_from_error(mln_runtime.map_set_feature_state(&object.map_, &selected, state, reply))
}

@(private)
mln_map_get_feature_state :: proc(
	map_: mln_map,
	selector_: ^mln_feature_state_selector,
	completion: ^mln_completion,
) -> Error {
	selected := selector(selector_) or_return
	defer mln_engine.feature_state_selector_destroy(&selected)
	object, reply := query_begin(
		mln_engine.Feature_State,
		map_,
		completion,
		proc(state: mln_engine.Feature_State) -> Completion_Value {
			state := state
			defer mln_style.value_object_destroy(&state)
			object := mln_style.Feature_Value(&state)
			json_ := mln_style.value_to_json(&object)
			defer serde_json.value_destroy(&json_)
			text := serde_json.to_string(json_)
			defer delete(text)
			return lent_text_completion_value(lent_text_make(text))
		},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_feature_state(&object.map_, &selected, reply))
}

@(private)
mln_map_remove_feature_state :: proc(
	map_: mln_map,
	selector_: ^mln_feature_state_selector,
	completion: ^mln_completion,
) -> Error {
	selected := selector(selector_) or_return
	defer mln_engine.feature_state_selector_destroy(&selected)
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_remove_feature_state(&object.map_, &selected, reply))
}

@(private)
mln_map_invalidate_expression_functions :: proc(
	map_: mln_map,
	function_names: ^mln_buffer_view,
	function_count: uint,
	completion: ^mln_completion,
) -> Error {
	// Borrows the caller's text, which the command copies.
	names := make([dynamic]string, context.temp_allocator)
	if function_count != 0 {
		if function_names == nil {
			return error_invalid_argument("function_names must not be null when function_count is nonzero")
		}
		views := ([^]mln_buffer_view)(function_names)[:function_count]
		reserve(&names, len(views))
		for view_ in views {
			name := buffer_text(view_, "function_names") or_return
			if name == "" {
				return error_invalid_argument("function_names must not contain an empty name")
			}
			append(&names, name)
		}
	}
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_invalidate_expression_functions(&object.map_, names[:], reply))
}
