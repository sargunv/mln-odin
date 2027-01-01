package mln_ffi_c

import "base:runtime"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"

// The events of a runtime and its maps as the C structs that an event
// handler receives: a batch that owns its text and lends views of it.

// Events as C structs, with the text they lend. The structs point into
// memory of the batch's arena, which stays where it is when the batch moves,
// also to the thread that delivers it as a whole.
@(private)
Event_Batch :: struct {
	events: [dynamic]mln_runtime_event, // Owned.
	// The texts and the font stacks' views that `events` points at. Owned.
	arena:  runtime.Arena,
}

// The least that a batch's arena allocates at once. A batch without texts
// allocates nothing.
@(private = "file")
ARENA_BLOCK_SIZE :: 1024

// Text that a batch's arena keeps, and its view.
@(private = "file", require_results)
arena_text :: proc(arena: ^runtime.Arena, text: string) -> mln_buffer_view {
	if text == "" {
		return empty_text_view
	}
	lent := lent_text_make(text, runtime.arena_allocator(arena))
	return lent_text_view(&lent)
}

// The views of `fonts`, kept in `arena` with their texts; nil for none.
@(private = "file")
arena_font_stack :: proc(arena: ^runtime.Arena, fonts: []string) -> (views: ^mln_buffer_view, count: uint) {
	if len(fonts) == 0 {
		return nil, 0
	}
	stack := make([]mln_buffer_view, len(fonts), runtime.arena_allocator(arena))
	for font, i in fonts {
		stack[i] = arena_text(arena, font)
	}
	return raw_data(stack), uint(len(stack))
}

// The batch of `events`, which the runtime `runtime_` raised: a map event
// names its map by the handle that `map_handles` has for it. Borrows its arguments
// and copies what it lends. Returns memory from `allocator`; free it with
// `event_batch_destroy`, on whichever thread the batch ends.
@(private, require_results)
event_batch_make :: proc(
	events: []mln_runtime.Runtime_Event,
	runtime_: u64,
	map_handles: map[mln_runtime.Map_Id]u64,
	allocator := context.allocator,
) -> Event_Batch {
	batch := Event_Batch {
		events = make([dynamic]mln_runtime_event, 0, len(events), allocator),
		arena = {backing_allocator = allocator, minimum_block_size = ARENA_BLOCK_SIZE},
	}
	for &event in events {
		source_type: mln_runtime_event_source_type
		source, generation: u64
		switch from in event.source {
		case mln_runtime.Event_Source_Runtime:
			source_type, source, generation = .RUNTIME, runtime_, 0
		case mln_runtime.Event_Source_Map:
			source_type, source, generation = .MAP, map_handles[from.id] or_else NULL, from.generation
		}
		payload_type, payload_, message := payload(&event.kind, &batch.arena)
		append(
			&batch.events,
			mln_runtime_event {
				type = mln_runtime_event_type(mln_runtime.runtime_event_kind_event_type(&event.kind)),
				source_type = source_type,
				source = source,
				generation = generation,
				payload_type = payload_type,
				message = arena_text(&batch.arena, message),
				payload = payload_,
			},
		)
	}
	return batch
}

@(private)
event_batch_destroy :: proc(self: ^Event_Batch) {
	delete(self.events)
	runtime.arena_destroy(&self.arena)
	self^ = {}
}

// A view of the batch, valid while the batch is.
@(private, require_results)
event_batch_lend :: proc(self: ^Event_Batch) -> mln_event_batch_view {
	return mln_event_batch_view {
		size = size_of(mln_event_batch_view),
		event_size = size_of(mln_runtime_event),
		events = raw_data(self.events),
		event_count = uint(len(self.events)),
	}
}

// An event's payload type, payload and message, which is borrowed from
// `kind`.
@(private = "file")
payload :: proc(
	kind: ^mln_runtime.Runtime_Event_Kind,
	arena: ^runtime.Arena,
) -> (
	payload_type: mln_runtime_event_payload_type,
	payload_: mln_runtime_event_payload,
	message: string,
) {
	switch &event in kind {
	case mln_engine.Map_Event:
		return map_payload(&event, arena)
	case mln_runtime.Runtime_Event_Kind_Offline_Region_Status_Changed:
		payload_.offline_region_status = mln_runtime_event_offline_region_status {
			region_id = event.region_id,
			status    = offline_status(&event.status),
		}
		return .OFFLINE_REGION_STATUS, payload_, ""
	case mln_runtime.Runtime_Event_Kind_Offline_Region_Response_Error:
		payload_.offline_region_response_error = mln_runtime_event_offline_region_response_error {
			region_id = event.region_id,
			reason    = events_error_reason(event.error.reason),
		}
		return .OFFLINE_REGION_RESPONSE_ERROR, payload_, event.error.message
	}
	return {}, {}, ""
}

// The sprite that `sprite_` holds, borrowed from it, or nil.
@(private = "file", require_results)
sprite_or_nil :: proc(sprite_: ^Maybe(mln_style.Sprite)) -> ^mln_style.Sprite {
	value, _ := &sprite_.?
	return value
}

@(private = "file")
map_payload :: proc(
	event: ^mln_engine.Map_Event,
	arena: ^runtime.Arena,
) -> (
	payload_type: mln_runtime_event_payload_type,
	payload_: mln_runtime_event_payload,
	message: string,
) {
	notch_axis :: proc(axis: mln_engine.Camera_Axis) -> mln_camera_axis {
		switch axis {
		case .Zoom:
			return .ZOOM
		case .Bearing:
			return .BEARING
		case .Pitch:
			return .PITCH
		}
		return {}
	}
	load_error :: proc(error: mln_style.Style_Load_Error) -> mln_map_load_error {
		switch _ in error {
		case mln_style.Style_Load_Error_Parse:
			return .STYLE_PARSE
		case mln_style.Style_Load_Error_Load:
			return .STYLE_LOAD
		}
		return {}
	}
	switch &e in event {
	case mln_engine.Map_Event_Camera_Will_Change:
		payload_.camera_change = camera_change(mln_engine.Camera_Change(e))
		return .CAMERA_CHANGE, payload_, ""
	case mln_engine.Map_Event_Camera_Did_Change:
		payload_.camera_change = camera_change(mln_engine.Camera_Change(e))
		return .CAMERA_CHANGE, payload_, ""
	case mln_engine.Map_Event_Camera_Is_Changing:
		payload_.camera_motion = camera_motion(mln_engine.Camera_Motion_State(e))
		return .CAMERA_MOTION, payload_, ""
	case mln_engine.Map_Event_Camera_Motion_Changed:
		payload_.camera_motion = camera_motion(mln_engine.Camera_Motion_State(e))
		return .CAMERA_MOTION, payload_, ""
	case mln_engine.Camera_Notch:
		payload_.camera_notch = mln_runtime_event_camera_notch {
			axis   = notch_axis(e.axis),
			value  = e.value,
			kind   = e.kind,
			source = .MOMENTUM if e.source == .Momentum else .ACTIVE,
		}
		return .CAMERA_NOTCH, payload_, ""
	case mln_engine.Map_Event_Loading_Failed:
		payload_.loading_failed = mln_runtime_event_loading_failed {
			error = load_error(e.error),
		}
		return .LOADING_FAILED, payload_, mln_style.style_load_error_message(e.error)
	case mln_engine.Map_Event_Render_Error:
		return .NONE, payload_, e.message
	case mln_engine.Render_Frame_Status:
		stats := &e.rendering_stats.rendering_stats
		// `count`, or `max(i64)` when it is more.
		running :: proc(count: u64) -> i64 {
			return i64(min(count, u64(max(i64))))
		}
		payload_.render_frame = mln_runtime_event_render_frame {
			mode = render_mode(e.mode),
			needs_repaint = e.needs_repaint,
			placement_changed = e.placement_changed,
			stats = mln_rendering_stats {
				// The renderer measures these in seconds.
				encoding_time_ms      = stats.encoding_time * 1000.0,
				rendering_time_ms     = stats.rendering_time * 1000.0,
				frame_count           = running(stats.num_frames),
				draw_call_count       = i64(stats.num_draw_calls),
				total_draw_call_count = running(stats.total_draw_calls),
			},
		}
		return .RENDER_FRAME, payload_, ""
	case mln_engine.Map_Event_Style_Image_Missing:
		payload_.style_image = mln_runtime_event_style_image {
			image_id = arena_text(arena, e.id),
		}
		return .STYLE_IMAGE, payload_, ""
	case mln_engine.Map_Event_Tile_Action:
		payload_.tile_action = mln_runtime_event_tile_action {
			source_id = arena_text(arena, e.source_id),
			operation = tile_operation(e.op),
			tile_id = mln_tile_id {
				overscaled_z = u32(e.id.overscaled_z),
				canonical_z = u32(e.id.canonical.z),
				canonical_x = e.id.canonical.x,
				canonical_y = e.id.canonical.y,
			},
		}
		return .TILE_ACTION, payload_, ""
	case mln_engine.Map_Event_Source_Changed:
		payload_.source_changed = mln_runtime_event_source_changed {
			source_id = arena_text(arena, e.source_id),
		}
		return .SOURCE_CHANGED, payload_, ""
	case mln_engine.Map_Event_Glyphs_Requested:
		payload_.glyphs = glyphs(e.font_stack[:], e.range, arena)
		return .GLYPHS, payload_, ""
	case mln_engine.Map_Event_Glyphs_Loaded:
		payload_.glyphs = glyphs(e.font_stack[:], e.range, arena)
		return .GLYPHS, payload_, ""
	case mln_engine.Map_Event_Glyphs_Error:
		payload_.glyphs = glyphs(e.font_stack[:], e.range, arena)
		return .GLYPHS, payload_, e.error.message
	case mln_engine.Map_Event_Sprite_Requested:
		payload_.sprite = sprite(sprite_or_nil(&e.sprite), arena)
		return .SPRITE, payload_, ""
	case mln_engine.Map_Event_Sprite_Loaded:
		payload_.sprite = sprite(sprite_or_nil(&e.sprite), arena)
		return .SPRITE, payload_, ""
	case mln_engine.Map_Event_Sprite_Error:
		payload_.sprite = sprite(sprite_or_nil(&e.sprite), arena)
		return .SPRITE, payload_, e.error.message
	case mln_engine.Map_Event_Style_Loaded,
	     mln_engine.Map_Event_Loading_Started,
	     mln_engine.Map_Event_Loading_Finished,
	     mln_engine.Map_Event_Idle,
	     mln_engine.Map_Event_Render_Frame_Started,
	     mln_engine.Map_Event_Render_Map_Started,
	     mln_engine.Render_Mode:
		return .NONE, payload_, ""
	}
	return {}, {}, ""
}

@(private = "file", require_results)
camera_change :: proc(change: mln_engine.Camera_Change) -> mln_runtime_event_camera_change {
	change_source :: proc(source: mln_engine.Camera_Change_Source) -> mln_camera_change_source {
		switch source {
		case .Command:
			return .COMMAND
		case .Gesture:
			return .GESTURE
		case .Momentum:
			return .MOMENTUM
		}
		return {}
	}
	parts: mln_camera_change_part_flags
	if change.parts.pan {
		parts += {.PAN}
	}
	if change.parts.zoom {
		parts += {.ZOOM}
	}
	if change.parts.bearing {
		parts += {.BEARING}
	}
	if change.parts.pitch {
		parts += {.PITCH}
	}
	return mln_runtime_event_camera_change {
		mode = .ANIMATED if change.mode == .Animated else .IMMEDIATE,
		source = change_source(change.source),
		parts = parts,
		gesture_in_progress = change.gesture_in_progress,
		transition_in_progress = change.transition_in_progress,
	}
}

@(private = "file", require_results)
camera_motion :: proc(motion: mln_engine.Camera_Motion_State) -> mln_runtime_event_camera_motion {
	return mln_runtime_event_camera_motion {
		gesture_in_progress = motion.gesture_in_progress,
		transition_in_progress = motion.transition_in_progress,
	}
}

@(private, require_results)
render_mode :: proc(mode: mln_engine.Render_Mode) -> mln_render_mode {
	return .FULL if mode == .Full else .PARTIAL
}

@(private = "file", require_results)
tile_operation :: proc(operation: mln_engine.Tile_Operation) -> mln_tile_operation {
	switch operation {
	case .Requested_From_Cache:
		return .REQUESTED_FROM_CACHE
	case .Requested_From_Network:
		return .REQUESTED_FROM_NETWORK
	case .Load_From_Network:
		return .LOAD_FROM_NETWORK
	case .Load_From_Cache:
		return .LOAD_FROM_CACHE
	case .Start_Parse:
		return .START_PARSE
	case .End_Parse:
		return .END_PARSE
	case .Error:
		return .ERROR
	case .Cancelled:
		return .CANCELLED
	}
	return {}
}

@(private = "file", require_results)
glyphs :: proc(
	font_stack: []string,
	range: mln_engine.Glyph_Range,
	arena: ^runtime.Arena,
) -> mln_runtime_event_glyphs {
	fonts, font_count := arena_font_stack(arena, font_stack)
	return mln_runtime_event_glyphs {
		font_stack = fonts,
		font_count = font_count,
		first = u32(range.first),
		last = u32(range.second),
		font_face = range.font != mln_engine.Glyph_Font_Font_PBF,
	}
}

// `sprite_` is nil for none, whose texts are empty.
@(private = "file", require_results)
sprite :: proc(sprite_: ^mln_style.Sprite, arena: ^runtime.Arena) -> mln_runtime_event_sprite {
	id, url: string
	if sprite_ != nil {
		id, url = sprite_.id, sprite_.source.(string) or_else ""
	}
	return mln_runtime_event_sprite{id = arena_text(arena, id), url = arena_text(arena, url)}
}

@(private, require_results)
events_error_reason :: proc(reason: mln_engine.Reason) -> mln_resource_error_reason {
	switch reason {
	case .Not_Found:
		return .NOT_FOUND
	case .Server:
		return .SERVER
	case .Connection:
		return .CONNECTION
	case .Rate_Limit:
		return .RATE_LIMIT
	case .Other:
		return .OTHER
	}
	return {}
}

@(private, require_results)
offline_status :: proc(status_: ^mln_engine.Offline_Region_Status) -> mln_offline_region_status {
	return mln_offline_region_status {
		download_state = .ACTIVE if status_.download_state == .Active else .INACTIVE,
		completed_resource_count = status_.completed_resource_count,
		completed_resource_size = status_.completed_resource_size,
		completed_tile_count = status_.completed_tile_count,
		required_tile_count = status_.required_tile_count,
		completed_tile_size = status_.completed_tile_size,
		required_resource_count = status_.required_resource_count,
		required_resource_count_is_precise = status_.required_resource_count_is_precise,
		complete = mln_engine.offline_region_status_complete(status_),
	}
}
