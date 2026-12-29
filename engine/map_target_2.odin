package mln_engine

import "base:runtime"
import "core:sync"
@(require) import "core:time" // feature: testing, bench
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// GPU render target attachment, frame driving, and renderer queries on `Map`.
// `Attached_Target` is in map_target.odin.
//
// Errors live in temp memory.

// Target lifecycle

// Attaches a GPU render target and creates a `Renderer` for it, tearing down
// any previously attached target on success.
//
// Resizes the logical map to the target's logical size.
//
// Takes ownership of `target` on every path.
map_set_target :: proc(self: ^Map, target: Map_Target) -> (err: mln_style.Error) {
	plan := map_target_plan(target, self.allocator) or_return
	return map_attach_planned_target(self, plan)
}

// Takes ownership of `plan` on every path.
@(private = "file")
map_attach_planned_target :: proc(self: ^Map, plan: Target_Plan(Device_Surface)) -> (err: mln_style.Error) {
	plan := plan
	defer target_plan_destroy(&plan)
	factory := map_renderer_factory(self) or_return
	defer renderer_factory_destroy(&factory)
	size := plan.size
	scale_factor := self.scale_factor
	physical := physical_size(size, scale_factor) or_return
	kind := target_plan_kind(&plan)
	borrowed_ring: Maybe(Borrowed_Ring)
	if ring := target_plan_borrowed_ring(&plan); ring != nil {
		borrowed_ring = borrowed_ring_clone(ring, self.allocator)
	}
	overlay: Maybe(Surface_Overlay)
	if target_plan_is_presenting(&plan) {
		overlay = self.overlay
		self.overlay = nil
	}
	planned := plan
	plan = {}
	local: Local_Target
	local, err = target_plan_build(planned, physical, overlay, self.allocator)
	if err != nil {
		if ring, ok := &borrowed_ring.?; ok {
			borrowed_ring_destroy(ring)
		}
		return
	}
	waker := map_renderer_waker(self)
	defer support.arc_release(waker)
	renderer_factory_install(
		&factory,
		&local,
		map_pixel_ratio(self),
		self.tile_cache_enabled,
		waker,
		nil,
		self.allocator,
	)
	session := target_session_make(local, factory, size, scale_factor, borrowed_ring)
	factory = {}

	if snapshot_extent(self).size != size {
		err = map_set_size_logical(self, size)
		if err != nil {
			target_session_destroy(&session)
			return
		}
	}

	map_clear_target(self)
	self.target_generation += 1
	// The zero plan, without slots, for a target that isn't a ring.
	ring_plan, _ := target_kind_ring(kind)
	self.attached = Attached_Target {
		session = session,
		kind    = kind,
		id      = next_ring_id(),
		ring    = ring_state_make(ring_plan.depth, self.allocator),
	}
	return nil
}

// Replaces the surface of an attached presenting target at logical `size`.
//
// Fails with `Error_Kind.Invalid_State` when no target is attached, and
// `.Unsupported` when the attached target is not a surface target.
//
// Takes ownership of `surface` on every path.
map_set_surface :: proc(self: ^Map, size: mln_style.Size, surface: Device_Surface) -> (err: mln_style.Error) {
	surface := surface
	defer device_surface_destroy(&surface)
	scale_factor := self.scale_factor
	_ = physical_size(size, scale_factor) or_return
	attached, ok := &self.attached.?
	if !ok {
		return mln_style.error_invalid_state("the map has no attached render target")
	}
	attached_target_check(attached, target_change_surface(&surface)) or_return
	if snapshot_extent(self).size != size {
		map_set_size_logical(self, size) or_return
	}
	overlay := self.overlay
	self.overlay = nil
	waker := map_renderer_waker(self)
	defer support.arc_release(waker)
	self.target_generation += 1
	attached, ok = &self.attached.?
	if !ok {
		if unused, has_overlay := &overlay.?; has_overlay {
			surface_overlay_destroy(unused)
		}
		return mln_style.error_invalid_state("the map has no attached render target")
	}
	given := surface
	surface = {}
	return target_session_set_surface(&attached.session, size, scale_factor, given, overlay, waker, nil)
}

// Sets the overlay drawn over frames presented to the next surface target
// attached via `map_set_target` or `map_set_surface`; nil for none.
//
// Takes ownership of `overlay`, and destroys the one that it replaces.
map_set_overlay :: proc(self: ^Map, overlay: Maybe(Surface_Overlay)) {
	previous := self.overlay
	self.overlay = overlay
	if replaced, ok := &previous.?; ok {
		surface_overlay_destroy(replaced)
	}
}

// Tears down and detaches the current render target, preserving the map's
// style, camera, and feature state.
map_clear_target :: proc(self: ^Map) {
	attached, ok := self.attached.?
	if !ok {
		return
	}
	self.attached = nil
	events := target_session_tear_down(attached.session, self.allocator)
	for event in events {
		map_handle_renderer_event(self, event)
	}
	delete(events)
	ring_state_destroy(&attached.ring)
}

// Detaches the current render target after a lost or abandoned GPU context,
// calling `lose_context` instead of destroying dead GPU objects.
map_abandon_target :: proc(self: ^Map) {
	attached, ok := self.attached.?
	if !ok {
		return
	}
	self.attached = nil
	keep := target_device_abandon_keeps_graphics(&attached.session.local.device)
	target_session_abandon(attached.session, keep)
	ring_state_destroy(&attached.ring)
}

// Whether a GPU render target is currently attached.
@(require_results)
map_has_target :: proc(self: ^Map) -> bool {
	return self.attached != nil
}

// The attached target's graphics backend, if a target is attached. Borrowed:
// valid until the map's target or its surface changes.
@(require_results)
map_backend :: proc(self: ^Map) -> (backend: Backend_Ref, ok: bool) {
	attached := (&self.attached.?) or_return
	return local_target_backend(&attached.session.local), true
}

// The attached target's GPU device, or nil if no target is attached. Borrowed:
// valid until the map's target changes, while `self` stays in place.
@(require_results)
map_device :: proc(self: ^Map) -> ^Target_Device {
	attached, ok := &self.attached.?
	if !ok {
		return nil
	}
	return &attached.session.local.device
}

// Negotiated configuration of the attached borrowed or exported texture
// ring, or none when no ring target is attached.
@(require_results)
map_ring_plan :: proc(self: ^Map) -> (plan: Ring_Plan, ok: bool) {
	attached := (&self.attached.?) or_return
	return target_kind_ring(attached.kind)
}

// Number of ring frames currently acquired by the host.
@(require_results)
map_acquired_frames :: proc(self: ^Map) -> int {
	attached, ok := &self.attached.?
	if !ok {
		return 0
	}
	return ring_state_acquired_count(&attached.ring)
}

// Takes the newest unacquired frame rendered into the attached borrowed
// or exported ring, discarding any older unacquired frames so the host
// always receives the latest one.
//
// `ok` is false when no new frame has been rendered since the last
// acquisition. Fails with `Error_Kind.Invalid_State` when no target is
// attached, and `.Unsupported` when the attached target is not a ring target.
//
// The caller owns the frame: hand it back with `map_release_frame` or
// `map_discard_frame`, or free it with `acquired_frame_destroy`.
map_acquire_frame :: proc(self: ^Map) -> (frame: Acquired_Frame, ok: bool, err: mln_style.Error) {
	attached, is_attached := &self.attached.?
	if !is_attached {
		return {}, false, mln_style.error_invalid_state("the map has no attached render target")
	}
	return ring_state_acquire(&attached.ring, attached.id, attached.kind)
}

// Hands an acquired ring `frame` back once the host's reads reach
// `consumer`: the target waits for `consumer` before rendering into the
// slot again, and takes ownership of any sync file or GL fence it names.
//
// When `frame` does not belong to this map's currently attached ring
// (`Error_Kind.Invalid_State`) or the ring does not support
// `consumer.sync.kind` (`.Unsupported`), the error returns `frame` and
// `consumer` unconsumed so the caller can retry or call `map_discard_frame`.
// When installing the wait fails in the backend, the slot is un-acquired (and
// quarantined unless retired or `mln_gfx.Sync_Kind.Cpu_Complete`) and the
// error's `frame` and `consumer` are nil.
//
// Takes ownership of `frame` and `consumer`, which only the error gives back.
map_release_frame :: proc(
	self: ^Map,
	frame: Acquired_Frame,
	consumer: mln_gfx.Consumer_Sync,
) -> (
	err: Release_Frame_Error,
) {
	frame := frame
	attached, ok := &self.attached.?
	if !ok {
		return release_frame_refused(
			mln_style.error_invalid_state("the map has no attached render target"),
			frame,
			consumer,
		)
	}
	if attached.id != frame.ring_id {
		return release_frame_refused(
			mln_style.error_invalid_state("the frame does not belong to this map's current render target"),
			frame,
			consumer,
		)
	}
	kind := consumer.sync.kind
	if !acquired_frame_accepts(&frame, kind) {
		return release_frame_refused(
			mln_style.error_unsupported("render target does not support this gpu sync kind"),
			frame,
			consumer,
		)
	}
	defer acquired_frame_destroy(&frame)
	slot := frame.slot
	outcome := target_session_release_slot(&attached.session, slot, consumer)
	if error := ring_state_finish_release(&attached.ring, slot, kind, outcome); error != nil {
		return release_frame_refused(error, nil, nil)
	}
	return nil
}

// The error that hands `frame` and `consumer` back, nil for one that is
// consumed. It lives in temp memory. Takes ownership of both; `error` is lent
// and in temp memory.
@(private = "file", require_results)
release_frame_refused :: proc(
	error: mln_style.Error,
	frame: Maybe(Acquired_Frame),
	consumer: Maybe(mln_gfx.Consumer_Sync),
) -> Release_Frame_Error {
	data := Release_Frame_Error_Data {
		error    = error,
		frame    = frame,
		consumer = consumer,
	}
	return Release_Frame_Error(new_clone(data, context.temp_allocator))
}

// Gives an acquired ring `frame` up without a consumer sync: the target
// quarantines the slot and never renders into its texture again while it
// remains in the ring across `map_set_ring` replacements, until
// `map_release_target` releases the ring or the texture is replaced with a
// different one, unless the frame was already retired by an exported-ring
// `map_resize`.
//
// Fails with `Error_Kind.Invalid_State` when `frame` does not belong to this
// map's currently attached ring, returning `frame` intact so the caller can
// pass it to its owning map.
//
// Takes ownership of `frame`, which only the error gives back.
map_discard_frame :: proc(self: ^Map, frame: Acquired_Frame) -> (err: Discard_Frame_Error) {
	frame := frame
	attached, ok := &self.attached.?
	if !ok {
		return discard_frame_refused(mln_style.error_invalid_state("the map has no attached render target"), frame)
	}
	if attached.id != frame.ring_id {
		return discard_frame_refused(
			mln_style.error_invalid_state("the frame does not belong to this map's current render target"),
			frame,
		)
	}
	defer acquired_frame_destroy(&frame)
	slot := frame.slot
	target_session_discard_slot(&attached.session, slot)
	ring_state_mark_discarded(&attached.ring, slot)
	return nil
}

// The error that hands `frame` back, in temp memory. Takes ownership of
// `frame`; `error` is lent and in temp memory.
@(private = "file", require_results)
discard_frame_refused :: proc(error: mln_style.Error, frame: Acquired_Frame) -> Discard_Frame_Error {
	data := Discard_Frame_Error_Data {
		error = error,
		frame = frame,
	}
	return Discard_Frame_Error(new_clone(data, context.temp_allocator))
}

// Replaces the textures of an attached borrowed ring and updates the
// map's logical `extent` in lockstep, keeping the renderer, tiles, and
// map state alive.
//
// Returns the `mln_gfx.Gpu_Sync` after which the map's own GPU work on
// textures removed from the ring has finished (or
// `mln_gfx.Sync_Kind.Cpu_Complete` when the ring had already been released or
// was unchanged); any host reads left outstanding by `map_discard_frame` must
// still complete before destroying or reusing those textures. Textures kept in
// the replacement ring remain in use by the map. Any object named by the
// returned sync belongs to the target and stays valid until the next
// `map_set_ring`, `map_set_target`, `map_release_target`, `map_clear_target`,
// `map_abandon_target`, or `map_destroy`.
//
// Fails with `Error_Kind.Invalid_State` when no target is attached or frames
// are still acquired, with `.Unsupported` when the attached target is not a
// borrowed ring, and with `.Invalid_Argument` when `extent` is invalid or
// `ring`'s depth or pixel size is invalid.
//
// Takes ownership of `ring` on every path.
map_set_ring :: proc(
	self: ^Map,
	extent: Logical_Extent,
	ring: Borrowed_Ring,
) -> (
	sync_: mln_gfx.Gpu_Sync,
	err: mln_style.Error,
) {
	ring := ring
	defer borrowed_ring_destroy(&ring)
	size, scale_factor := extent.size, extent.scale_factor
	_ = physical_size(size, scale_factor) or_return
	current := snapshot_extent(self)
	attached, ok := &self.attached.?
	if !ok {
		err = mln_style.error_invalid_state("the map has no attached render target")
		return
	}
	attached_target_check(attached, target_change_borrowed(&ring)) or_return
	given := ring
	ring = {}
	outcome := target_session_set_ring(&attached.session, size, scale_factor, given) or_return
	defer set_ring_outcome_destroy(&outcome)
	if unchanged, is_unchanged := outcome.(mln_gfx.Gpu_Sync); is_unchanged {
		return unchanged, nil
	}
	replaced, _ := &outcome.(Set_Ring_Outcome_Replaced)
	if new_ring := target_session_borrowed_ring(&attached.session); new_ring != nil {
		// nil without a previous ring.
		previous, _ := &replaced.previous.?
		ring_state_on_set_ring(&attached.ring, previous, new_ring)
	}
	self.target_generation += 1
	if current.size != size {
		map_set_size_logical(self, size) or_return
	}
	map_set_scale_factor_logical(self, scale_factor) or_return
	return replaced.sync, nil
}

// Releases the attached surface, borrowed ring textures, or exported ring
// images while keeping the renderer, cached tiles, and map state alive.
//
// For a borrowed ring, returns the `mln_gfx.Gpu_Sync` after which the host may
// safely destroy or reuse its textures; `ok` is false for the other targets.
// Subsequent `map_render` calls return `Frame_Disposition.Target_Not_Ready`
// until `map_set_surface`, `map_set_ring`, or `map_restore_exported` supplies a
// new target.
//
// Fails with `Error_Kind.Invalid_State` when no target is attached or ring
// frames are still acquired, and with `.Unsupported` for an offscreen target.
map_release_target :: proc(self: ^Map) -> (sync_: mln_gfx.Gpu_Sync, ok: bool, err: mln_style.Error) {
	attached, is_attached := &self.attached.?
	if !is_attached {
		return {}, false, mln_style.error_invalid_state("the map has no attached render target")
	}
	attached_target_check(attached, Target_Change_Release{}) or_return
	sync_, ok = target_session_release_target(&attached.session) or_return
	ring_state_reset_slots(&attached.ring)
	self.target_generation += 1
	return sync_, ok, nil
}

// Allocates fresh images for an attached exported ring at logical
// `extent` (for example after `map_release_target`), keeping the renderer,
// tiles, and map state alive.
//
// Fails with `Error_Kind.Invalid_State` when no target is attached or ring
// frames are still acquired, and with `.Unsupported` when the attached target
// is not an exported ring.
map_restore_exported :: proc(self: ^Map, extent: Logical_Extent) -> (err: mln_style.Error) {
	size, scale_factor := extent.size, extent.scale_factor
	_ = physical_size(size, scale_factor) or_return
	current := snapshot_extent(self)
	attached, ok := &self.attached.?
	if !ok {
		return mln_style.error_invalid_state("the map has no attached render target")
	}
	attached_target_check(attached, Target_Change_Exported(nil)) or_return
	target_session_restore_exported(&attached.session, size, scale_factor) or_return
	ring_state_reset_slots(&attached.ring)
	self.target_generation += 1
	if current.size != size {
		map_set_size_logical(self, size) or_return
	}
	return map_set_scale_factor_logical(self, scale_factor)
}

// Resizes the map's logical extent and updates the attached renderer's
// pixel ratio and target framebuffer size in lockstep.
//
// For an exported ring, reallocates the ring's images at the new physical
// size while keeping any acquired frames' previous images alive until
// released or discarded. For a borrowed ring, fails with
// `Error_Kind.Unsupported`: call `map_set_ring` with new textures instead.
map_resize :: proc(self: ^Map, extent: Logical_Extent) -> (err: mln_style.Error) {
	size, scale_factor := extent.size, extent.scale_factor
	_ = physical_size(size, scale_factor) or_return
	if attached, ok := &self.attached.?; ok {
		attached_target_check(attached, Target_Change_Resize{}) or_return
	}
	current := snapshot_extent(self)
	if current.size == size && current.scale_factor == scale_factor {
		return nil
	}
	if attached, ok := &self.attached.?; ok {
		outcome := target_session_resize(
			&attached.session,
			size,
			scale_factor,
			proc(allocator: runtime.Allocator, ring: ^Ring_State) -> []int {
				return ring_state_held_slots(ring, allocator)
			},
			&attached.ring,
		) or_return
		if resized, is_resized := outcome.(Resize_Outcome_Resized); is_resized {
			self.target_generation += 1
			if resized.reallocated_exported {
				ring_state_on_exported_resized(&attached.ring)
			}
		}
	}
	if current.size != size {
		map_set_size_logical(self, size) or_return
	}
	return map_set_scale_factor_logical(self, scale_factor)
}

// Rendering

// What the closure that reserves a ring slot for `map_render` captures.
@(private = "file")
Render_Reserve_Env :: struct {
	ring:              ^Ring_State, // Borrowed: valid for the call.
	target_generation: u64,
}

// Advances the frame clock, receives any ready tiles, processes pending
// events, and draws a frame if `mode` and the map's state call for one.
//
// Returns `Frame_Disposition.Target_Not_Ready` when no target is attached
// or the target cannot accept a frame right now, and `.No_Update` when nothing
// changed and `mode` is not `Demand_Mode.Force`.
//
// The result's memory comes from the map's allocator, as the ring keeps the
// frame that carries it; free it with `frame_result_destroy`.
map_render :: proc(self: ^Map, mode: Demand_Mode) -> (result: Frame_Result, err: mln_style.Error) {
	clock := map_frame_clock(self)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_set(&clock, mln_style.clock_now(nil))
	if self.mode == .Continuous {
		if map_is_animating(self) {
			map_sample_frame(self)
		}
		if at, ok := self.repaint_at.?; ok {
			now := transform_frame_clock_held(&clock) or_else mln_style.clock_now(nil)
			if !tick_before(now, at) {
				map_trigger_repaint(self)
			}
		}
	}
	map_process_events(self)

	latest_generation := map_update_generation(self)
	origin: Demand_Origin = u64(0)
	if map_still_image_pending(self) {
		origin = Demand_Origin_Still_Image{}
	}

	latest, has_latest := map_latest_update(self)
	defer update_destroy(&latest)
	ground_retries: u32 = 0
	max_retries := MAX_GROUND_MOVES_PER_STILL + 1
	for {
		generation := latest.generation if has_latest else latest_generation
		attached, is_attached := &self.attached.?
		if !is_attached {
			return frame_result_unrendered(origin, .Target_Not_Ready, generation), nil
		}
		reserve := Render_Reserve_Env{&attached.ring, self.target_generation}
		output, block := target_session_render_frame(
			&attached.session,
			origin,
			mode,
			&latest if has_latest else nil,
			proc(draw: bool, e: ^Render_Reserve_Env) -> (pick: Ring_Pick, target_generation: u64) {
				return ring_state_pick_slot(e.ring, draw), e.target_generation
			},
			&reserve,
			nil,
			self.allocator,
		)
		if block != nil {
			switch why in block {
			case Frame_Disposition:
				result = frame_result_unrendered(origin, why, generation)
			case Frame_Block_Ring_Full:
				result = frame_result_unrendered(origin, .Target_Not_Ready, generation)
			case Frame_Block_Device_Lost:
				err = mln_style.Error(why)
				support.log_event(
					.Error,
					LOG_TARGET_RENDER,
					"The render target's device was lost",
					{"error", err.message},
				)
				// The lost device no longer holds any of the target's graphics objects.
				if lost, ok := self.attached.?; ok {
					self.attached = nil
					target_session_abandon(lost.session, false)
					ring_state_destroy(&lost.ring)
				}
				if map_still_image_pending(self) {
					map_handle_renderer_event(
						self,
						Renderer_Event_Resource_Error(mln_style.error_clone(err, support.process_allocator())),
					)
				}
			}
			return
		}
		defer frame_output_destroy(&output)

		saw_ground_or_sync := false
		for &event in output.events {
			#partial switch _ in event {
			case Renderer_Event_Terrain_Elevation, Renderer_Event_Invalidate:
				saw_ground_or_sync = true
			}
		}

		for event in output.events {
			map_handle_renderer_event(self, event)
		}
		clear(&output.events) // The map owns the events now.
		map_process_reports(self)

		// Still images with terrain elevation or synchronous sources may
		// draw nothing (`handoff_none`) while emitting
		// `Renderer_Event_Terrain_Elevation` or `Renderer_Event_Invalidate`
		// that bumps the map's update. Settle synchronously within the bounded
		// ground-move budget.
		if output.handoff_none && saw_ground_or_sync && map_still_image_pending(self) && ground_retries < max_retries {
			next_update, has_next := map_latest_update(self)
			if has_next && next_update.generation > generation {
				ground_retries += 1
				if drawn, ok := &self.attached.?; ok {
					frame_output_finish_slot(&output, &drawn.ring)
				}
				update_destroy(&latest)
				latest, has_latest = next_update, true
				continue
			}
			update_destroy(&next_update)
		}

		if output.result.disposition == .Rendered {
			output.result.needs_repaint =
				output.result.needs_repaint ||
				map_is_animating(self) ||
				map_update_generation(self) > generation ||
				self.repaint_at != nil
		}
		if drawn, ok := &self.attached.?; ok {
			frame_output_finish_slot(&output, &drawn.ring)
		}
		result = output.result
		output.result = {}
		return result, nil
	}
}

// Whether the waker ran since `map_render_still` last looked. Crosses threads.
@(private = "file")
Still_Signal :: struct {
	using arc:   support.Arc,
	woken_mutex: sync.Mutex,
	woken:       bool, // guarded by woken_mutex
	condvar:     sync.Cond,
}

// What the waker that `map_render_still` sets while it waits captures. Free it
// with `still_waker_env_destroy`.
@(private = "file")
Still_Waker_Env :: struct {
	wake_signal: ^Still_Signal, // Strong.
	// The waker that it replaces, which it runs too.
	chained:     ^Event_Queue_Waker, // Strong; may be nil.
}

@(private = "file")
still_waker_env_destroy :: proc(self: ^Still_Waker_Env) {
	support.arc_release(self.wake_signal)
	support.arc_release(self.chained)
	self^ = {}
}

// Gives the map back the waker that it had before `map_render_still`.
@(private = "file")
Restore_Waker :: struct {
	map_:     ^Map `debug:"map"`, // Borrowed: valid until `map_render_still` returns.
	previous: ^Event_Queue_Waker, // Strong; may be nil.
}

@(private = "file")
restore_waker_destroy :: proc(self: ^Restore_Waker) {
	if self.map_ == nil {
		return
	}
	map_, previous := self.map_, self.previous
	self^ = {}
	map_set_waker(map_, previous)
}

// Renders a complete still image on an attached offscreen target and reads
// its pixels back.
//
// Requires a `Map_Mode.Static` or `Map_Mode.Tile` map with an attached
// offscreen target. Waits for asynchronous resources and tiles using a
// condition variable until the still image finishes or fails. A browser's one
// thread can't wait: there it fails as unsupported unless everything has loaded
// already, and `map_request_still_image` serves instead.
//
// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
map_render_still :: proc(
	self: ^Map,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	attached, ok := &self.attached.?
	if !ok {
		err = mln_style.error_invalid_state("the map has no attached render target")
		return
	}
	target_kind_check_readback(attached.kind) or_return
	map_request_still_image(self) or_return
	when ODIN_OS == .JS {
		return map_render_still_now(self, allocator)
	}

	signal := support.arc_create(Still_Signal{}, self.allocator)
	defer support.arc_release(signal)
	sync.mutex_lock(&self.waker_slot.mutex)
	previous_waker := support.arc_clone(self.waker_slot.waker)
	sync.mutex_unlock(&self.waker_slot.mutex)
	env := Still_Waker_Env {
		wake_signal = support.arc_clone(signal),
		chained     = support.arc_clone(previous_waker),
	}
	temp_waker := support.arc_closure_create(env, proc(env: rawptr) {
			e := (^Still_Waker_Env)(env)
			sync.mutex_lock(&e.wake_signal.woken_mutex)
			e.wake_signal.woken = true
			sync.mutex_unlock(&e.wake_signal.woken_mutex)
			sync.cond_signal(&e.wake_signal.condvar)
			if e.chained != nil {
				e.chained.closure.call(e.chained.closure.env)
			}
		}, still_waker_env_destroy, self.allocator)
	map_set_waker(self, temp_waker)

	guard := Restore_Waker {
		map_     = self,
		previous = previous_waker,
	}
	defer restore_waker_destroy(&guard)
	for {
		map_process_events(self)
		if still_err, ended := map_take_still_image(self); ended {
			if still_err != nil {
				return {}, still_err
			}
			return map_read_pixels(self, allocator)
		}
		result, render_err := map_render(self, .If_Changed)
		frame_result_destroy(&result)
		if render_err != nil {
			_, _ = map_take_still_image(self)
			return {}, render_err
		}
		if still_err, ended := map_take_still_image(self); ended {
			if still_err != nil {
				return {}, still_err
			}
			return map_read_pixels(self, allocator)
		}
		if !map_still_image_pending(self) {
			return {}, mln_style.error_failed("the still image request ended without a result")
		}
		sync.mutex_guard(&signal.woken_mutex)
		if !signal.woken && !map_has_pending_update(self) {
			sync.cond_wait(&signal.condvar, &signal.woken_mutex)
		}
		signal.woken = false
	}
}

when ODIN_OS == .JS {
	// The still image that was requested, if one frame draws it.
	@(private = "file")
	map_render_still_now :: proc(
		self: ^Map,
		allocator := context.allocator,
	) -> (
		image: mln_style.Premultiplied_Image,
		err: mln_style.Error,
	) {
		map_process_events(self)
		result, render_err := map_render(self, .If_Changed)
		frame_result_destroy(&result)
		if render_err != nil {
			_, _ = map_take_still_image(self)
			return {}, render_err
		}
		if still_err, ended := map_take_still_image(self); ended {
			if still_err != nil {
				return {}, still_err
			}
			return map_read_pixels(self, allocator)
		}
		err = mln_style.error_unsupported(
			"blocking render_still cannot wait for asynchronous resources on wasm; use request_still_image",
		)
		map_handle_renderer_event(
			self,
			Renderer_Event_Resource_Error(mln_style.error_clone(err, support.process_allocator())),
		)
		_, _ = map_take_still_image(self)
		return {}, err
	}
}

// Reads back the last rendered frame from an attached offscreen target.
// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
map_read_pixels :: proc(
	self: ^Map,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	attached, ok := &self.attached.?
	if !ok {
		err = mln_style.error_invalid_state("the map has no attached render target")
		return
	}
	target_kind_check_readback(attached.kind) or_return
	return target_session_read_pixels(&attached.session, allocator)
}

// Frees cached renderer memory and flushes released GPU objects.
map_reduce_memory_use :: proc(self: ^Map) {
	attached, ok := &self.attached.?
	if !ok {
		return
	}
	events := target_session_reduce_memory_use(&attached.session, self.allocator)
	for event in events {
		map_handle_renderer_event(self, event)
	}
	delete(events)
}

// Clears the renderer's cached tiles, sources, and layers so the next
// render reloads them.
map_clear_data :: proc(self: ^Map) {
	attached, ok := &self.attached.?
	if !ok {
		return
	}
	events := target_session_clear_data(&attached.session, self.allocator)
	for event in events {
		map_handle_renderer_event(self, event)
	}
	delete(events)
}

// Queries

// The sources from the attached target's most recent render attempt,
// even if it drew no frame, or nil before the first attempt.
// Fails with `Error_Kind.Invalid_State` when the map has no target. Borrowed:
// valid until the map's next render attempt or change of target; a keeper
// retains it.
map_rendered_sources :: proc(self: ^Map) -> (sources: ^mln_style.Source_List, err: mln_style.Error) {
	attached, ok := &self.attached.?
	if !ok {
		return nil, mln_style.error_invalid_state("the map has no attached render target")
	}
	return attached.session.sources, nil
}

// Queries rendered features intersecting `geometry` (in logical pixels).
// Returns memory from `allocator`; free each feature with
// `tile_feature_destroy`, then the array.
map_query_rendered_features :: proc(
	self: ^Map,
	geometry: ^Rendered_Query_Geometry,
	options: ^Rendered_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	// Validate geometry up front even if no target is attached.
	_ = rendered_query_geometry_points(geometry, context.temp_allocator) or_return
	attached, ok := &self.attached.?
	if !ok {
		err = mln_style.error_invalid_state("the map has no attached render target")
		return
	}
	events: [dynamic]Renderer_Event
	features, events, err = target_session_query_rendered_features(&attached.session, geometry, options, allocator)
	for event in events {
		map_handle_renderer_event(self, event)
	}
	delete(events)
	return
}

// Queries features directly from a loaded source on the attached renderer.
// Returns memory from `allocator`; free each feature with
// `tile_feature_destroy`, then the array.
map_query_source_features :: proc(
	self: ^Map,
	source_id: string,
	options: ^Source_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	attached, ok := &self.attached.?
	if !ok {
		err = mln_style.error_invalid_state("the map has no attached render target")
		return
	}
	events: [dynamic]Renderer_Event
	features, events, err = target_session_query_source_features(&attached.session, source_id, options, allocator)
	for event in events {
		map_handle_renderer_event(self, event)
	}
	delete(events)
	return
}

// Queries a feature extension (such as `supercluster` children/leaves) on the
// attached renderer. `args` can be nil. Returns memory from `allocator`; free
// it with `feature_extension_value_destroy`.
map_query_feature_extensions :: proc(
	self: ^Map,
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
	attached, ok := &self.attached.?
	if !ok {
		err = mln_style.error_invalid_state("the map has no attached render target")
		return
	}
	return target_session_query_feature_extensions(
		&attached.session,
		source_id,
		feature,
		extension,
		extension_field,
		args,
		allocator,
	)
}

// Testing & bench helpers

when FEATURE_TESTING || FEATURE_BENCH {
	// Holds the map's frame clock at `instant` for deterministic tests and
	// benchmarks.
	//
	// Not part of the documented API.
	map_hold_frame_clock :: proc(self: ^Map, instant: time.Tick) {
		clock := map_frame_clock(self)
		defer transform_frame_clock_destroy(&clock)
		transform_frame_clock_hold(&clock, instant)
	}

	// Releases a previously held frame clock.
	//
	// Not part of the documented API.
	map_release_frame_clock :: proc(self: ^Map) {
		clock := map_frame_clock(self)
		defer transform_frame_clock_destroy(&clock)
		transform_frame_clock_hold(&clock, nil)
	}
}

when FEATURE_BENCH {
	// Waits for all submitted GPU work on the attached target to complete.
	//
	// Not part of the documented API.
	map_finish_gpu_work :: proc(self: ^Map) {
		if attached, ok := &self.attached.?; ok {
			_ = mln_gfx.gpu_flush(local_target_gpu(&attached.session.local), .Until_Done)
		}
	}

	// Returns the attached renderer's `mln_gfx.Rendering_Stats`, or default
	// stats if no target is attached.
	//
	// Not part of the documented API.
	@(require_results)
	map_rendering_stats :: proc(self: ^Map) -> mln_gfx.Rendering_Stats {
		attached, ok := &self.attached.?
		if !ok {
			return {}
		}
		renderer := local_target_renderer(&attached.session.local)
		if renderer == nil {
			return {}
		}
		return renderer_rendering_stats(renderer)
	}
}

// Local glyph rasterizer and system-font chooser settings for `system_fonts`
// and `local_ideographs`. Returns memory from `allocator`; free it with
// `local_glyphs_destroy`.
//
// Not part of the documented API.
@(require_results)
map_local_glyphs_for :: proc(
	system_fonts: bool,
	local_ideographs: bool,
	allocator := context.allocator,
) -> Local_Glyphs {
	local := Local_Glyphs {
		ideographs = local_ideographs,
	}
	if system_fonts {
		when FEATURE_SYSTEM_FONTS {
			local.chooser = system_fonts_create(allocator)
		}
		when ODIN_OS == .JS {
			local.rasterizer = browser_glyph_rasterizer_create("sans-serif", allocator)
		}
	}
	return local
}

// Internal helpers

@(private = "file", require_results)
snapshot_extent :: proc(self: ^Map) -> Logical_Extent {
	snapshot := map_snapshot(self)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.view.extent
}

// Free the factory with `renderer_factory_destroy`.
@(private)
map_renderer_factory :: proc(self: ^Map) -> (factory: Renderer_Factory, err: mln_style.Error) {
	context_, ok := &self.context_.?
	if !ok {
		err = mln_style.error_invalid_state("attaching a render target requires a Map created from a Context")
		return
	}
	of_context := context_renderer_factory(
		context_,
		map_local_glyphs_for(self.system_fonts, self.local_ideographs, self.allocator),
	)
	defer renderer_factory_destroy(&of_context)
	return renderer_factory_with_text_language(&of_context, support.arc_clone(self.text_language)), nil
}

// What the waker of `map_renderer_waker` captures. Free it with
// `renderer_waker_env_destroy`.
@(private = "file")
Renderer_Waker_Env :: struct {
	tiles_dirty: ^Map_Tiles_Dirty, // Strong.
	waker_slot:  ^Map_Waker_Slot, // Strong.
}

@(private = "file")
renderer_waker_env_destroy :: proc(self: ^Renderer_Waker_Env) {
	support.arc_release(self.tiles_dirty)
	support.arc_release(self.waker_slot)
	self^ = {}
}

// The waker of the map's renderer: it marks the map's tiles dirty, then runs
// the waker of the map's owner, if any. A new strong reference: release it
// with `support.arc_release`.
@(private = "file", require_results)
map_renderer_waker :: proc(self: ^Map) -> ^Event_Queue_Waker {
	env := Renderer_Waker_Env {
		tiles_dirty = support.arc_clone(self.tiles_dirty),
		waker_slot  = support.arc_clone(self.waker_slot),
	}
	return support.arc_closure_create(env, proc(env: rawptr) {
			e := (^Renderer_Waker_Env)(env)
			sync.atomic_store_explicit(&e.tiles_dirty.dirty, true, .Release)
			sync.mutex_lock(&e.waker_slot.mutex)
			waker := support.arc_clone(e.waker_slot.waker)
			sync.mutex_unlock(&e.waker_slot.mutex)
			if waker != nil {
				waker.closure.call(waker.closure.env)
				support.arc_release(waker)
			}
		}, renderer_waker_env_destroy, self.allocator)
}

@(private)
map_receive_tiles_and_drain :: proc(self: ^Map) {
	if !sync.atomic_exchange_explicit(&self.tiles_dirty.dirty, false, .Acq_Rel) {
		return
	}
	attached, ok := &self.attached.?
	if !ok {
		return
	}
	events := target_session_receive_tiles(&attached.session, self.allocator)
	for event in events {
		map_handle_renderer_event(self, event)
	}
	delete(events)
}
