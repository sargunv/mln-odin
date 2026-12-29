package mln_engine

import "base:runtime"
import "core:slice"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// Single-threaded render target, texture ring and frame state.
//
// A proc that returns the renderer's events returns an array from its
// `allocator`, whose events the caller owns: `renderer_event_destroy` frees
// each.

// What a driver should do with the pending still after a frame attempt.
Still_Progress :: enum {
	Finished,
	Wait_For_Update,
	Wait_For_Target,
	Retry,
}

// The result, renderer events and ring handoff from one render attempt. Free it
// with `frame_output_destroy`.
Frame_Output :: struct {
	result:         Frame_Result, // Owned.
	events:         [dynamic]Renderer_Event, // Owned, with the events.
	// Ring slot rendered into, paired with the published frame (or nil when
	// nothing was published so the caller frees the slot).
	slot:           Maybe(Frame_Output_Slot), // Owned.
	// Whether the target entered `local_target_render` (vs failing readiness
	// before starting a render pass).
	entered_render: bool,
	still:          Still_Progress,
	// Whether `local_target_render` produced no handoff.
	handoff_none:   bool,
}

Frame_Output_Slot :: struct {
	slot:      int,
	published: Maybe(Published_Frame), // Owned.
}

frame_output_destroy :: proc(self: ^Frame_Output) {
	frame_result_destroy(&self.result)
	support.destroy_list(&self.events, renderer_event_destroy)
	if slot, ok := &self.slot.?; ok {
		if published, has_frame := &slot.published.?; has_frame {
			published_frame_destroy(published)
		}
	}
	self^ = {}
}

// Make the handoff visible with the final frame metadata, or free the reserved
// slot. The caller synchronizes this with publishing the result.
frame_output_finish_slot :: proc(self: ^Frame_Output, ring: ^Ring_State) {
	reserved, ok := self.slot.?
	if !ok {
		return
	}
	self.slot = nil
	if frame, published := &reserved.published.?; published {
		frame.result.needs_repaint = self.result.needs_repaint
	}
	ring_state_finish_slot(ring, reserved.slot, reserved.published)
}

// The output of an attempt that rendered nothing. Takes ownership of `events`.
@(private = "file", require_results)
frame_output_unrendered :: proc(
	origin: Demand_Origin,
	map_update_generation: u64,
	disposition: Frame_Disposition,
	still: Still_Progress,
	slot: Maybe(int),
	entered_render: bool,
	events: [dynamic]Renderer_Event,
) -> Frame_Output {
	output := Frame_Output {
		result         = frame_result_unrendered(origin, disposition, map_update_generation),
		events         = events,
		entered_render = entered_render,
		still          = still,
		handoff_none   = !entered_render,
	}
	if reserved, ok := slot.?; ok {
		output.slot = Frame_Output_Slot{reserved, nil}
	}
	return output
}

// `events`, which the renderer made in its own allocator, as an array of
// `allocator`. Takes ownership of `events`.
@(private = "file", require_results)
events_in :: proc(events: [dynamic]Renderer_Event, allocator: runtime.Allocator) -> [dynamic]Renderer_Event {
	if events.allocator == allocator {
		return events
	}
	defer delete(events)
	return slice.clone_to_dynamic(events[:], allocator)
}

// Why a frame could not proceed, or nil if it did. A driver can park an
// asynchronous demand for an update or a slot. A synchronous caller returns
// immediately.
Frame_Block :: union {
	// The frame waits for an update: how the demand finishes for a caller that
	// doesn't wait for an update.
	Frame_Disposition,
	Frame_Block_Ring_Full,
	Frame_Block_Device_Lost,
}

Frame_Block_Ring_Full :: struct {}

// Terminal. Discard the session and its ring, including any reserved slot. The
// error lives in temp memory: a keeper clones it with `mln_style.error_clone`.
Frame_Block_Device_Lost :: distinct mln_style.Error

// Outcome of `target_session_set_ring`. Free it with
// `set_ring_outcome_destroy`.
Set_Ring_Outcome :: union #no_nil {
	// The ring, size, and scale factor were unchanged and the ring was active.
	mln_gfx.Gpu_Sync,
	Set_Ring_Outcome_Replaced,
}

// The new ring replaced `previous`.
Set_Ring_Outcome_Replaced :: struct {
	sync:     mln_gfx.Gpu_Sync,
	previous: Maybe(Borrowed_Ring), // Owned.
}

set_ring_outcome_destroy :: proc(self: ^Set_Ring_Outcome) {
	if replaced, ok := &self.(Set_Ring_Outcome_Replaced); ok {
		if previous, has_previous := &replaced.previous.?; has_previous {
			borrowed_ring_destroy(previous)
		}
	}
	self^ = {}
}

// Outcome of `target_session_resize`.
Resize_Outcome :: union #no_nil {
	Resize_Outcome_Unchanged,
	Resize_Outcome_Resized,
}

// Logical size and scale factor were already current.
Resize_Outcome_Unchanged :: struct {}

// Target resized (`reallocated_exported` is true when an exported ring
// allocated new images and its ring state needs
// `ring_state_on_exported_resized`).
Resize_Outcome_Resized :: struct {
	reallocated_exported: bool,
}

// Outcome of `target_session_release_slot`.
Slot_Release_Outcome :: union #no_nil {
	Slot_Release_Outcome_Already_Released,
	Slot_Release_Outcome_Released,
	Slot_Release_Outcome_Failed,
}

// The borrowed ring had already been released; mark the slot released without
// treating it as a failure.
Slot_Release_Outcome_Already_Released :: struct {}

// The backend accepted the consumer sync.
Slot_Release_Outcome_Released :: struct {}

// The backend failed to install the consumer sync wait. The error lives in temp
// memory: a keeper clones it with `mln_style.error_clone`.
Slot_Release_Outcome_Failed :: distinct mln_style.Error

// An attached render target with its logical extent and frame generations. Free
// it with `target_session_destroy`, or use it up with
// `target_session_tear_down`, `target_session_tear_down_keeping_target` or
// `target_session_abandon`.
Target_Session :: struct {
	local:            Local_Target, // Owned.
	factory:          Renderer_Factory, // Owned.
	// The sources of the update rendered last, or nil.
	sources:          ^mln_style.Source_List, // Strong.
	rendered_update:  u64,
	has_frame:        bool,
	size:             mln_style.Size,
	scale_factor:     f64,
	target_changed:   bool,
	frame_generation: u64,
	borrowed_ring:    Maybe(Borrowed_Ring), // Owned.
}

// How many graphics objects an attached target holds (the target itself and
// the renderer's resources).
TARGET_SESSION_GRAPHICS_OBJECTS :: u32(2)

// A target with its renderer installed by `factory`. Takes ownership of
// `local`, `factory` and `borrowed_ring`; free it with
// `target_session_destroy`.
@(require_results)
target_session_make :: proc(
	local: Local_Target,
	factory: Renderer_Factory,
	size: mln_style.Size,
	scale_factor: f64,
	borrowed_ring: Maybe(Borrowed_Ring),
) -> Target_Session {
	return {
		local = local,
		factory = factory,
		size = size,
		scale_factor = scale_factor,
		target_changed = true,
		borrowed_ring = borrowed_ring,
	}
}

target_session_destroy :: proc(self: ^Target_Session) {
	local_target_destroy(&self.local)
	renderer_factory_destroy(&self.factory)
	support.arc_release(self.sources)
	target_session_destroy_borrowed_ring(self)
	self^ = {}
}

@(private = "file")
target_session_destroy_borrowed_ring :: proc(self: ^Target_Session) {
	if ring, ok := &self.borrowed_ring.?; ok {
		borrowed_ring_destroy(ring)
	}
	self.borrowed_ring = nil
}

// The host's ring that the target renders into, or nil. Borrowed: valid while
// the session lives and stays in place, and until its ring changes.
@(require_results)
target_session_borrowed_ring :: proc(self: ^Target_Session) -> ^Borrowed_Ring {
	ring, _ := &self.borrowed_ring.?
	return ring
}

// Why the device was lost, or nil if it wasn't. The error lives in temp memory.
@(private, require_results)
target_session_device_lost :: proc(self: ^Target_Session) -> mln_style.Error {
	return local_target_lost(&self.local)
}

// Whether `update_generation` or the target itself changed since the last
// render.
@(require_results)
target_session_has_unrendered_change :: proc(self: ^Target_Session, update_generation: u64) -> bool {
	return update_generation > 0 && (update_generation != self.rendered_update || self.target_changed)
}

// Evaluates and draws one demand. Reserve the slot and snapshot the target
// generation together, without holding a lock during GPU work.
//
// `latest` is the map's latest update, or nil. `reserve` is a borrowed closure,
// called at most once with whether the frame draws; it returns the slot it
// reserved and the target's generation. `queued_events` is the queue that the
// renderer reports to; without one (nil), the renderer buffers its events. The
// output owns memory from `allocator`: free it with `frame_output_destroy`.
target_session_render_frame :: proc(
	self: ^Target_Session,
	origin: Demand_Origin,
	mode: Demand_Mode,
	latest: ^Update,
	reserve: proc(draw: bool, data: ^$D) -> (pick: Ring_Pick, target_generation: u64),
	data: ^D,
	queued_events: ^Renderer_Events,
	allocator := context.allocator,
) -> (
	output: Frame_Output,
	err: Frame_Block,
) {
	return target_session_render_frame_rawptr(
		self,
		origin,
		mode,
		latest,
		(proc(draw: bool, data: rawptr) -> (pick: Ring_Pick, target_generation: u64))(reserve),
		data,
		queued_events,
		allocator,
	)
}

@(private = "file")
target_session_render_frame_rawptr :: proc(
	self: ^Target_Session,
	origin: Demand_Origin,
	mode: Demand_Mode,
	latest: ^Update,
	reserve: proc(draw: bool, data: rawptr) -> (pick: Ring_Pick, target_generation: u64),
	data: rawptr,
	queued_events: ^Renderer_Events,
	allocator := context.allocator,
) -> (
	output: Frame_Output,
	err: Frame_Block,
) {
	generation := latest.generation if latest != nil else 0
	_, still_owner := origin.(Demand_Origin_Still_Image)
	if lost := target_session_device_lost(self); lost != nil {
		return {}, Frame_Block_Device_Lost(lost)
	}
	update := latest
	if update != nil && mode != .Force && !target_session_has_unrendered_change(self, generation) {
		update = nil
	}
	released := local_target_released(&self.local)
	pick, target_generation := reserve(update != nil && !released, data)
	_, quarantined := pick.(Ring_Pick_Quarantined)
	unavailable := released || quarantined
	if update == nil && mode == .Wait_For_Update {
		return {}, Frame_Disposition.Target_Not_Ready if unavailable else Frame_Disposition.No_Update
	}
	if unavailable {
		events := make([dynamic]Renderer_Event, allocator)
		return frame_output_unrendered(origin, generation, .Target_Not_Ready, .Wait_For_Target, nil, false, events),
			nil
	}
	if update == nil {
		events := make([dynamic]Renderer_Event, allocator)
		return frame_output_unrendered(origin, generation, .No_Update, .Wait_For_Update, nil, false, events), nil
	}
	slot: Maybe(int)
	switch picked in pick {
	case Ring_Pick_Full:
		return {}, Frame_Block_Ring_Full{}
	case Ring_Pick_None, Ring_Pick_Quarantined:
	case int:
		slot = picked
	}
	picked_slot, has_slot := slot.?
	ready :=
		(!has_slot || local_target_select_slot(&self.local, picked_slot) == nil) &&
		local_target_ready_for_frame(&self.local)
	// Beginning a frame can itself discover a lost device.
	if lost := target_session_device_lost(self); lost != nil {
		return {}, Frame_Block_Device_Lost(lost)
	}
	if !ready {
		events := make([dynamic]Renderer_Event, allocator)
		if still_owner && local_target_is_offscreen(&self.local) {
			error := mln_style.error_invalid_state(
				"the offscreen target has no pixels at its size and scale factor, or more than the device's textures take",
			)
			append(&events, Renderer_Event_Resource_Error(mln_style.error_clone(error, support.process_allocator())))
			return frame_output_unrendered(origin, generation, .No_Update, .Finished, slot, false, events), nil
		}
		return frame_output_unrendered(origin, generation, .Target_Not_Ready, .Retry, slot, false, events), nil
	}
	handoff, handoff_err, has_handoff := local_target_render(&self.local, update.parameters)
	defer mln_gfx.handoff_destroy(&handoff)
	events: [dynamic]Renderer_Event
	if queued_events != nil {
		events = event_queue_take(queued_events, allocator)
	} else {
		events = target_session_take_events(self, allocator)
	}
	// Submitting or presenting a frame can discover a lost device or context.
	if lost := target_session_device_lost(self); lost != nil {
		support.destroy_list(&events, renderer_event_destroy)
		return {}, Frame_Block_Device_Lost(lost)
	}
	_, handoff_dropped := handoff.(mln_gfx.Handoff_Dropped)
	dropped := has_handoff && (handoff_err != nil || (local_target_is_presenting(&self.local) && handoff_dropped))
	outcome: Still_Outcome
	if !still_owner {
		outcome = .For_Demand
	} else if dropped {
		outcome = .Dropped
	} else {
		outcome = .Handed
	}
	disown_still(events[:], outcome)
	// A failed tile counts as loaded. A frame containing it can finish
	// a still request with an error, but must never enter the ring.
	still_failed := false
	if pending := update.parameters.still_image; still_owner && pending != 0 {
		for &event in events {
			#partial switch &e in event {
			case Renderer_Event_Resource_Error:
				still_failed = true
			case Renderer_Event_Render_Frame_Finished:
				still_failed = e.error != nil && e.still_image == pending
			}
			if still_failed {
				break
			}
		}
	}
	if dropped {
		disposition: Frame_Disposition = .No_Update if still_failed else .Target_Not_Ready
		still: Still_Progress = .Finished if still_failed else .Retry
		return frame_output_unrendered(origin, generation, disposition, still, slot, true, events), nil
	}

	report_mode: Render_Mode
	needs_repaint, has_report := false, false
	#reverse for &event in events {
		if finished, ok := &event.(Renderer_Event_Render_Frame_Finished); ok {
			_, idle := finished.repaint.(Repaint_Idle)
			report_mode, needs_repaint, has_report = finished.mode, !idle, true
			break
		}
	}
	// Upload can discover that a decoder frame needs a replacement.
	// Keep the still pending and release its slot until the player wakes us.
	partial := still_owner && has_report && report_mode == .Partial
	if still_failed || partial {
		// A completed draw overwrites the offscreen pixels, even when
		// the still request failed and no frame can be published.
		if has_report {
			self.has_frame = false
		}
		target_session_record_update(self, update, still_owner, .No_Update)
		still: Still_Progress = .Finished if still_failed else .Wait_For_Update
		return frame_output_unrendered(origin, generation, .No_Update, still, slot, true, events), nil
	}
	result: Frame_Result
	if has_report {
		self.frame_generation += 1
		renderer := local_target_renderer(&self.local)
		result = Frame_Result {
			disposition           = .Rendered,
			origin                = origin,
			map_update_generation = update.generation,
			generation            = target_generation,
			frame_generation      = self.frame_generation,
			needs_repaint         = needs_repaint,
			view                  = view_map_view(&update.parameters.view, self.scale_factor, allocator),
			mode                  = report_mode,
			transform             = renderer.encoder.frame_transform if renderer != nil else nil,
		}
	} else {
		result = frame_result_unrendered(origin, .No_Update, update.generation)
	}
	target_session_record_update(self, update, still_owner, result.disposition)
	output_slot: Maybe(Frame_Output_Slot)
	if has_slot {
		published: Maybe(Published_Frame)
		if has_handoff && handoff_err == nil && has_report {
			#partial switch &given in handoff {
			case mln_gfx.Handoff_Given_Back:
				if given.slot == picked_slot {
					texture: Maybe(Frame_Texture)
					if ring := target_session_borrowed_ring(self); ring != nil {
						texture = borrowed_ring_texture(ring, picked_slot, &self.local.device)
					}
					published = Published_Frame {
						result  = frame_result_clone(&result, allocator),
						sync    = given.sync,
						texture = texture,
					}
					given.sync = {}
				}
			case mln_gfx.Handoff_Queued:
				if given.slot == picked_slot {
					published = Published_Frame {
						texture = local_target_exported_texture(&self.local, picked_slot, allocator),
						result  = frame_result_clone(&result, allocator),
						sync    = given.sync,
					}
					given.sync = {}
				}
			}
		}
		output_slot = Frame_Output_Slot{picked_slot, published}
	}
	output = {
		result         = result,
		events         = events,
		slot           = output_slot,
		entered_render = true,
		still          = .Finished if has_report else .Wait_For_Update,
		handoff_none   = !has_handoff,
	}
	return output, nil
}

@(private = "file")
target_session_record_update :: proc(
	self: ^Target_Session,
	update: ^Update,
	still_owner: bool,
	disposition: Frame_Disposition,
) {
	sources := update.parameters.style.style.sources
	previous := self.sources
	self.sources = support.arc_clone(sources)
	renderer: ^Renderer
	if previous != nil && previous != sources {
		renderer = local_target_renderer(&self.local)
	}
	if renderer == nil || (still_owner && update.parameters.still_image != 0) {
		support.arc_release(previous)
	} else {
		renderer_destroy_on_workers(renderer, previous, destroy_sources)
	}

	self.rendered_update = update.generation
	self.target_changed = false
	self.has_frame ||= disposition == .Rendered
}

// Lets go of the sources of an earlier update, on a worker.
@(private = "file")
destroy_sources :: proc(sources: ^^mln_style.Source_List) {
	support.arc_release(sources^)
}

// Target and ring operations

@(private = "file")
target_session_set_extent :: proc(self: ^Target_Session, size: mln_style.Size, scale_factor: f64) {
	if renderer := local_target_renderer(&self.local); renderer != nil {
		renderer_set_pixel_ratio(renderer, f32(scale_factor))
	}
	self.size = size
	self.scale_factor = scale_factor
	self.has_frame = false
	self.target_changed = true
}

// Releases a ring slot back to the backend with `consumer`, which it takes
// ownership of on every path.
target_session_release_slot :: proc(
	self: ^Target_Session,
	slot: int,
	consumer: mln_gfx.Consumer_Sync,
) -> Slot_Release_Outcome {
	if local_target_ring_released(&self.local) {
		consumer := consumer
		mln_gfx.consumer_sync_destroy(&consumer)
		return Slot_Release_Outcome_Already_Released{}
	}
	if err := local_target_release_slot(&self.local, slot, consumer); err != nil {
		return Slot_Release_Outcome_Failed(err)
	}
	return Slot_Release_Outcome_Released{}
}

// Discards a ring slot on the backend without a consumer sync.
target_session_discard_slot :: proc(self: ^Target_Session, slot: int) {
	_ = local_target_discard_slot(&self.local, slot)
}

// Replaces the borrowed ring at `size` and `scale_factor`. Takes ownership of
// `ring` on every path; free the outcome with `set_ring_outcome_destroy`.
target_session_set_ring :: proc(
	self: ^Target_Session,
	size: mln_style.Size,
	scale_factor: f64,
	ring: Borrowed_Ring,
) -> (
	outcome: Set_Ring_Outcome,
	err: mln_style.Error,
) {
	ring := ring
	defer borrowed_ring_destroy(&ring)
	current := target_session_borrowed_ring(self)
	if current != nil &&
	   borrowed_ring_equal(current, &ring) &&
	   !local_target_ring_released(&self.local) &&
	   self.size == size &&
	   self.scale_factor == scale_factor {
		return mln_gfx.Gpu_Sync{kind = .Cpu_Complete}, nil
	}
	// The target keeps the clone, and the session `ring`.
	sync_ := local_target_set_ring(&self.local, borrowed_ring_clone(&ring, self.local.allocator)) or_return
	target_session_set_extent(self, size, scale_factor)
	previous := self.borrowed_ring
	self.borrowed_ring = ring
	ring = {}
	return Set_Ring_Outcome_Replaced{sync = sync_, previous = previous}, nil
}

// Resizes the target to logical `size` at `scale_factor`.
//
// When resizing an exported ring to a new physical size, invokes
// `prepare_exported` to collect held slot indices without holding caller locks
// across the GPU call. It is called at most once, and its slice
// comes from the allocator it is passed.
target_session_resize :: proc {
	target_session_resize_plain,
	target_session_resize_data,
}

target_session_resize_plain :: proc(
	self: ^Target_Session,
	size: mln_style.Size,
	scale_factor: f64,
	prepare_exported: proc(allocator: runtime.Allocator) -> []int,
) -> (
	outcome: Resize_Outcome,
	err: mln_style.Error,
) {
	return target_session_resize_data(
		self,
		size,
		scale_factor,
		proc(
			allocator: runtime.Allocator,
			prepare_exported: proc(allocator: runtime.Allocator) -> []int,
		) -> []int {return prepare_exported(allocator)},
		prepare_exported,
	)
}

target_session_resize_data :: proc(
	self: ^Target_Session,
	size: mln_style.Size,
	scale_factor: f64,
	prepare_exported: proc(allocator: runtime.Allocator, data: $D) -> []int,
	data: D,
) -> (
	outcome: Resize_Outcome,
	err: mln_style.Error,
) {
	physical := physical_size(size, scale_factor) or_return
	if self.size == size && self.scale_factor == scale_factor {
		return Resize_Outcome_Unchanged{}, nil
	}
	reallocated_exported := false
	if current, ok := local_target_exported_size(&self.local); !ok {
		local_target_resize(&self.local, physical)
	} else if current != physical {
		held := prepare_exported(context.temp_allocator, data)
		reallocated_exported = local_target_resize_exported(&self.local, physical, held) or_return
	}
	target_session_set_extent(self, size, scale_factor)
	return Resize_Outcome_Resized{reallocated_exported = reallocated_exported}, nil
}

// Allocates fresh images for an exported ring at `size` and `scale_factor`.
target_session_restore_exported :: proc(
	self: ^Target_Session,
	size: mln_style.Size,
	scale_factor: f64,
) -> (
	err: mln_style.Error,
) {
	physical := physical_size(size, scale_factor) or_return
	local_target_restore_exported(&self.local, physical) or_return
	target_session_set_extent(self, size, scale_factor)
	return nil
}

// Releases the presenting surface, borrowed ring, or exported ring images
// while keeping the renderer alive. `ok` is false when there is no sync to
// wait for.
target_session_release_target :: proc(
	self: ^Target_Session,
) -> (
	sync_: mln_gfx.Gpu_Sync,
	ok: bool,
	err: mln_style.Error,
) {
	sync_, ok = local_target_release_surface(&self.local) or_return
	self.has_frame = false
	target_session_destroy_borrowed_ring(self)
	return sync_, ok, nil
}

// Replaces the presenting surface at `size` and `scale_factor`. If replacement
// fails, resizes the previous surface to the new extent.
//
// Takes ownership of `surface` and `overlay` on every path. A renderer that it
// installs keeps references of its own to `waker` and `event_queue`, which may
// be nil, and its memory is from the target's allocator (`local.allocator`), as
// that of the renderer it replaces is.
target_session_set_surface :: proc(
	self: ^Target_Session,
	size: mln_style.Size,
	scale_factor: f64,
	surface: Device_Surface,
	overlay: Maybe(Surface_Overlay),
	waker: ^Event_Queue_Waker,
	event_queue: ^Renderer_Events,
) -> (
	err: mln_style.Error,
) {
	physical: mln_style.Size
	physical, err = physical_size(size, scale_factor)
	if err == nil && !local_target_is_presenting(&self.local) {
		err = mln_style.error_unsupported("only a surface target presents to another surface")
	}
	if err != nil {
		surface, overlay := surface, overlay
		maybe_overlay_destroy(&overlay)
		device_surface_destroy(&surface)
		return
	}
	target_session_set_extent(self, size, scale_factor)
	renderer := local_target_renderer(&self.local)
	tile_cache_enabled := renderer != nil && renderer.orchestrator.tile_cache_enabled
	new_backend: bool
	new_backend, err = local_target_set_surface(&self.local, surface, overlay, physical)
	if err != nil {
		local_target_resize(&self.local, physical)
		return
	}
	if new_backend {
		renderer_factory_install(
			&self.factory,
			&self.local,
			f32(scale_factor),
			tile_cache_enabled,
			waker,
			event_queue,
			self.local.allocator,
		)
	}
	return nil
}

// Reads back the last rendered frame from an offscreen target. Returns memory
// from `allocator`; free it with `mln_style.bitmap_image_destroy`.
target_session_read_pixels :: proc(
	self: ^Target_Session,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	if !self.has_frame {
		return {}, mln_style.error_invalid_state("the map has no rendered frame since its target was attached or resized")
	}
	return local_target_read_image(&self.local, allocator)
}

// Frees cached renderer memory and returns any renderer events produced.
@(require_results)
target_session_reduce_memory_use :: proc(
	self: ^Target_Session,
	allocator := context.allocator,
) -> [dynamic]Renderer_Event {
	renderer := local_target_renderer(&self.local)
	if renderer == nil {
		return events_in(nil, allocator)
	}
	renderer_reduce_memory_use(renderer, local_target_gpu(&self.local))
	return events_in(renderer_take_events(renderer), allocator)
}

// Clears cached tiles, sources, and layers on the renderer, resets
// `rendered_update`, and returns any renderer events produced.
@(require_results)
target_session_clear_data :: proc(self: ^Target_Session, allocator := context.allocator) -> [dynamic]Renderer_Event {
	self.rendered_update = 0
	renderer := local_target_renderer(&self.local)
	if renderer == nil {
		return events_in(nil, allocator)
	}
	renderer_clear_data(renderer, local_target_gpu(&self.local))
	return events_in(renderer_take_events(renderer), allocator)
}

// Logs the attached renderer's sources and tiles.
target_session_dump_debug_logs :: proc(self: ^Target_Session) {
	if renderer := local_target_renderer(&self.local); renderer != nil {
		renderer_dump_debug_logs(renderer)
	}
}

// Receives finished background tile/glyph replies and returns buffered
// renderer events.
@(require_results)
target_session_receive_tiles :: proc(
	self: ^Target_Session,
	allocator := context.allocator,
) -> [dynamic]Renderer_Event {
	renderer := local_target_renderer(&self.local)
	if renderer == nil {
		return make([dynamic]Renderer_Event, allocator)
	}
	renderer_receive_tiles(renderer)
	return events_in(renderer_take_events(renderer), allocator)
}

// Drains buffered events from the attached renderer.
@(require_results)
target_session_take_events :: proc(self: ^Target_Session, allocator := context.allocator) -> [dynamic]Renderer_Event {
	renderer := local_target_renderer(&self.local)
	if renderer == nil {
		return make([dynamic]Renderer_Event, allocator)
	}
	return events_in(renderer_take_events(renderer), allocator)
}

// Queries rendered features intersecting `geometry`, clipped to the session's
// current logical size.
//
// The features (free each with `tile_feature_destroy`) come from `allocator`,
// as the events' array does. The query's error comes with events too: the
// caller owns them whether `err` is nil or not.
target_session_query_rendered_features :: proc(
	self: ^Target_Session,
	geometry: ^Rendered_Query_Geometry,
	options: ^Rendered_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	events: [dynamic]Renderer_Event,
	err: mln_style.Error,
) {
	features = make([dynamic]Tile_Feature, allocator)
	events = make([dynamic]Renderer_Event, allocator)
	if _, err = rendered_query_geometry_points(geometry, context.temp_allocator); err != nil {
		return
	}
	clipped, covers := rendered_query_geometry_within(
		rendered_query_geometry_clone(geometry, context.temp_allocator),
		self.size,
	)
	if !covers {
		return
	}
	points, points_err := rendered_query_geometry_points(&clipped, context.temp_allocator)
	if points_err != nil {
		return features, events, points_err
	}
	renderer := local_target_renderer(&self.local)
	if renderer == nil {
		err = mln_style.error_invalid_state("the map has no attached renderer")
		return
	}
	features, err = renderer_query_rendered_features(renderer, points[:], options, allocator)
	events = events_in(renderer_take_events(renderer), allocator)
	return
}

// Queries features directly from a loaded source on the attached renderer.
//
// The features (free each with `tile_feature_destroy`) come from `allocator`,
// as the events' array does. The query's error comes with events too: the
// caller owns them whether `err` is nil or not.
target_session_query_source_features :: proc(
	self: ^Target_Session,
	source_id: string,
	options: ^Source_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	events: [dynamic]Renderer_Event,
	err: mln_style.Error,
) {
	renderer := local_target_renderer(&self.local)
	if renderer == nil {
		features = make([dynamic]Tile_Feature, allocator)
		events = make([dynamic]Renderer_Event, allocator)
		err = mln_style.error_invalid_state("the map has no attached renderer")
		return
	}
	features, err = renderer_query_source_features(renderer, source_id, options, allocator)
	events = events_in(renderer_take_events(renderer), allocator)
	return
}

// Queries a feature extension (such as `supercluster` children/leaves) on the
// attached renderer. `args` may be nil. Returns memory from `allocator`; free
// it with `feature_extension_value_destroy`.
target_session_query_feature_extensions :: proc(
	self: ^Target_Session,
	source_id: string,
	feature: ^Tile_Feature,
	extension: string,
	extension_field: string,
	args: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> (
	value: Feature_Extension_Value,
	err: mln_style.Error,
) {
	renderer := local_target_renderer(&self.local)
	if renderer == nil {
		return {}, mln_style.error_invalid_state("the map has no attached renderer")
	}
	return renderer_query_feature_extensions(renderer, source_id, feature, extension, extension_field, args, allocator)
}

// Drains pending renderer events and tears down the renderer cleanly. Takes
// ownership of `self`.
@(require_results)
target_session_tear_down :: proc(self: Target_Session, allocator := context.allocator) -> [dynamic]Renderer_Event {
	self := self
	defer target_session_destroy(&self)
	events := target_session_take_events(&self, allocator)
	_ = local_target_tear_down_renderer(&self.local)
	return events
}

// Tears down the renderer while returning the `Local_Target` so open frame
// views can keep its sync/texture objects alive. When `lose_context` is true,
// marks the renderer's GPU context as lost first. Takes ownership of `self`;
// free the target with `local_target_destroy`.
@(require_results)
target_session_tear_down_keeping_target :: proc(self: Target_Session, lose_context: bool) -> Local_Target {
	self := self
	defer target_session_destroy(&self)
	if lose_context {
		if renderer := local_target_renderer(&self.local); renderer != nil {
			renderer_lose_context(renderer)
		}
	}
	_ = local_target_tear_down_renderer(&self.local)
	local := self.local
	self.local = {}
	return local
}

// Marks the renderer's GPU context as lost and destroys the session unless
// `keep_graphics` is set: then what it holds other than its ring leaks, as no
// graphics call may be made. Takes ownership of `self`.
target_session_abandon :: proc(self: Target_Session, keep_graphics: bool) {
	self := self
	if renderer := local_target_renderer(&self.local); renderer != nil {
		renderer_lose_context(renderer)
	}
	if keep_graphics {
		target_session_destroy_borrowed_ring(&self)
		// The rest leaks.
		return
	}
	target_session_destroy(&self)
}
