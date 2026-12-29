package mln_ffi_runtime

import mln_engine "mln:engine"
import "mln:support"

// What a runtime and its maps report to the runtime's event handler.

// The runtime's event handler. It runs on the runtime's thread with each batch
// of events, oldest first.
//
// A strong reference (nil: none), made with `support.arc_closure_create` and
// shared with `support.arc_clone` and `support.arc_release`. `events` is
// borrowed: valid until the call returns. Crosses threads.
Event_Handler :: ^support.Arc_Closure(proc(env: rawptr, events: []Runtime_Event))

// What raised an event.
Event_Source :: union #no_nil {
	Event_Source_Runtime,
	Event_Source_Map,
}

Event_Source_Runtime :: struct {}

// A map: a snapshot of it with `generation` or a later one includes what the
// event reports.
Event_Source_Map :: struct {
	id:         Map_Id,
	generation: u64,
}

// The map that raised the event; `ok` is false for an event of the runtime.
@(require_results)
event_source_map_id :: proc(self: Event_Source) -> (id: Map_Id, ok: bool) {
	source := self.(Event_Source_Map) or_return
	return source.id, true
}

// An event of a runtime or of one of its maps.
//
// It owns the strings, errors and font stacks of its kind, all from one
// allocator, which `runtime_event_clone` and `runtime_event_destroy` take.
// Crosses threads.
Runtime_Event :: struct {
	source: Event_Source,
	kind:   Runtime_Event_Kind, // Owned.
}

// Returns memory from `allocator`; free it with `runtime_event_destroy`.
@(require_results)
runtime_event_clone :: proc(self: ^Runtime_Event, allocator := context.allocator) -> Runtime_Event {
	return {source = self.source, kind = runtime_event_kind_clone(&self.kind, allocator)}
}

// The event's memory came from `allocator`.
runtime_event_destroy :: proc(self: ^Runtime_Event, allocator := context.allocator) {
	runtime_event_kind_destroy(&self.kind, allocator)
	self^ = {}
}

// What an event reports.
Runtime_Event_Kind :: union #no_nil {
	// An event of a map.
	mln_engine.Map_Event, // Owned.
	// An observed offline region's download made progress or changed state.
	Runtime_Event_Kind_Offline_Region_Status_Changed,
	// A resource that an observed offline region needs failed to download.
	Runtime_Event_Kind_Offline_Region_Response_Error,
}

Runtime_Event_Kind_Offline_Region_Status_Changed :: struct {
	region_id: i64,
	status:    mln_engine.Offline_Region_Status,
}

Runtime_Event_Kind_Offline_Region_Response_Error :: struct {
	region_id: i64,
	error:     mln_engine.Resource_Error, // Owned: a clone, never nil.
}

// Returns memory from `allocator`; free it with `runtime_event_kind_destroy`.
@(require_results)
runtime_event_kind_clone :: proc(self: ^Runtime_Event_Kind, allocator := context.allocator) -> Runtime_Event_Kind {
	switch &kind in self {
	case mln_engine.Map_Event:
		return mln_engine.map_event_clone(&kind, allocator)
	case Runtime_Event_Kind_Offline_Region_Status_Changed:
		return kind
	case Runtime_Event_Kind_Offline_Region_Response_Error:
		return Runtime_Event_Kind_Offline_Region_Response_Error {
			region_id = kind.region_id,
			error = mln_engine.resource_error_clone(kind.error, allocator),
		}
	}
	return {}
}

// The kind's memory came from `allocator`.
runtime_event_kind_destroy :: proc(self: ^Runtime_Event_Kind, allocator := context.allocator) {
	switch &kind in self {
	case mln_engine.Map_Event:
		mln_engine.map_event_destroy(&kind, allocator)
	case Runtime_Event_Kind_Offline_Region_Status_Changed:
	case Runtime_Event_Kind_Offline_Region_Response_Error:
		mln_engine.resource_error_destroy(&kind.error, allocator)
	}
	self^ = {}
}

@(require_results)
runtime_event_kind_event_type :: proc(self: ^Runtime_Event_Kind) -> Event_Type {
	switch &kind in self {
	case mln_engine.Map_Event:
		return map_event_type(&kind)
	case Runtime_Event_Kind_Offline_Region_Status_Changed:
		return .Offline_Region_Status_Changed
	case Runtime_Event_Kind_Offline_Region_Response_Error:
		return .Offline_Region_Response_Error
	}
	return {}
}

// The type of an event. The values are the C API's `mln_runtime_event_type`.
Event_Type :: enum u32 {
	Map_Camera_Will_Change        = 1,
	Map_Camera_Is_Changing        = 2,
	Map_Camera_Did_Change         = 3,
	Map_Style_Loaded              = 4,
	Map_Loading_Started           = 5,
	Map_Loading_Finished          = 6,
	Map_Loading_Failed            = 7,
	Map_Idle                      = 8,
	Map_Render_Error              = 9,
	Map_Render_Frame_Started      = 10,
	Map_Render_Frame_Finished     = 11,
	Map_Render_Map_Started        = 12,
	Map_Render_Map_Finished       = 13,
	Map_Style_Image_Missing       = 14,
	Map_Tile_Action               = 15,
	Map_Source_Changed            = 16,
	Offline_Region_Status_Changed = 17,
	Offline_Region_Response_Error = 18,
	Map_Glyphs_Requested          = 19,
	Map_Glyphs_Loaded             = 20,
	Map_Glyphs_Error              = 21,
	Map_Sprite_Requested          = 22,
	Map_Sprite_Loaded             = 23,
	Map_Sprite_Error              = 24,
	Map_Camera_Notch              = 25,
	Map_Camera_Motion_Changed     = 26,
}

@(private = "file", require_results)
map_event_type :: proc(event: ^mln_engine.Map_Event) -> Event_Type {
	switch _ in event {
	case mln_engine.Map_Event_Camera_Will_Change:
		return .Map_Camera_Will_Change
	case mln_engine.Map_Event_Camera_Is_Changing:
		return .Map_Camera_Is_Changing
	case mln_engine.Map_Event_Camera_Did_Change:
		return .Map_Camera_Did_Change
	case mln_engine.Camera_Notch:
		return .Map_Camera_Notch
	case mln_engine.Map_Event_Camera_Motion_Changed:
		return .Map_Camera_Motion_Changed
	case mln_engine.Map_Event_Style_Loaded:
		return .Map_Style_Loaded
	case mln_engine.Map_Event_Loading_Started:
		return .Map_Loading_Started
	case mln_engine.Map_Event_Loading_Finished:
		return .Map_Loading_Finished
	case mln_engine.Map_Event_Loading_Failed:
		return .Map_Loading_Failed
	case mln_engine.Map_Event_Idle:
		return .Map_Idle
	case mln_engine.Map_Event_Render_Error:
		return .Map_Render_Error
	case mln_engine.Map_Event_Render_Frame_Started:
		return .Map_Render_Frame_Started
	case mln_engine.Render_Frame_Status:
		return .Map_Render_Frame_Finished
	case mln_engine.Map_Event_Render_Map_Started:
		return .Map_Render_Map_Started
	case mln_engine.Render_Mode:
		return .Map_Render_Map_Finished
	case mln_engine.Map_Event_Style_Image_Missing:
		return .Map_Style_Image_Missing
	case mln_engine.Map_Event_Tile_Action:
		return .Map_Tile_Action
	case mln_engine.Map_Event_Source_Changed:
		return .Map_Source_Changed
	case mln_engine.Map_Event_Glyphs_Requested:
		return .Map_Glyphs_Requested
	case mln_engine.Map_Event_Glyphs_Loaded:
		return .Map_Glyphs_Loaded
	case mln_engine.Map_Event_Glyphs_Error:
		return .Map_Glyphs_Error
	case mln_engine.Map_Event_Sprite_Requested:
		return .Map_Sprite_Requested
	case mln_engine.Map_Event_Sprite_Loaded:
		return .Map_Sprite_Loaded
	case mln_engine.Map_Event_Sprite_Error:
		return .Map_Sprite_Error
	}
	return {}
}

// A set of event types. The bits are the C API's `mln_runtime_event_flag`:
// `1 << type` for each type.
Event_Mask :: distinct bit_set[Event_Type;u64]

// Every event that a map raises.
EVENT_MASK_ALL_MAP_EVENTS :: Event_Mask {
	.Map_Camera_Will_Change,
	.Map_Camera_Is_Changing,
	.Map_Camera_Did_Change,
	.Map_Camera_Notch,
	.Map_Camera_Motion_Changed,
	.Map_Style_Loaded,
	.Map_Loading_Started,
	.Map_Loading_Finished,
	.Map_Loading_Failed,
	.Map_Idle,
	.Map_Render_Error,
	.Map_Render_Frame_Started,
	.Map_Render_Frame_Finished,
	.Map_Render_Map_Started,
	.Map_Render_Map_Finished,
	.Map_Style_Image_Missing,
	.Map_Tile_Action,
	.Map_Source_Changed,
	.Map_Glyphs_Requested,
	.Map_Glyphs_Loaded,
	.Map_Glyphs_Error,
	.Map_Sprite_Requested,
	.Map_Sprite_Loaded,
	.Map_Sprite_Error,
}
// Every event that a runtime raises: those of its offline regions.
EVENT_MASK_ALL_RUNTIME_EVENTS :: Event_Mask{.Offline_Region_Status_Changed, .Offline_Region_Response_Error}
EVENT_MASK_ALL :: EVENT_MASK_ALL_MAP_EVENTS + EVENT_MASK_ALL_RUNTIME_EVENTS

// The mask with these bits; `ok` is false when a bit names no event type.
@(require_results)
event_mask_from_bits :: proc(bits_: u64) -> (mask: Event_Mask, ok: bool) {
	if bits_ &~ transmute(u64)EVENT_MASK_ALL != 0 {
		return
	}
	return transmute(Event_Mask)bits_, true
}
