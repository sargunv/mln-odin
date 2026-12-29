package mln_ffi_runtime

import "base:runtime"
import "core:container/queue"
import "core:sync"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The errors that these procs return live in temp memory.

// Publishes the new target extent and advances its generation. A nil
// `has_target` leaves whether the session has one.
@(private = "file")
worker_sync_target_state :: proc(self: ^Worker, has_target: Maybe(bool)) {
	session, attached := &self.session.?
	if !attached {
		return
	}
	sync.guard(&self.shared.state_mutex)
	state := &self.shared.state
	state.size = session.size
	state.scale_factor = session.scale_factor
	if state.map_ != nil {
		state.generation = map_shared_next_target_generation(state.map_)
	} else {
		state.generation += 1
	}
	if known, ok := has_target.?; ok {
		state.has_target = known
	}
}

// The host gave the ring's `slot` back with its `consumer` sync: the
// next frame rendered into it waits for that. Takes ownership of `consumer`.
@(private)
worker_release_slot :: proc(self: ^Worker, slot: int, consumer: mln_gfx.Consumer_Sync, sequence: u64, turn: ^Outbox) {
	consumer := consumer
	// Raise each parked demand's sequence so its retry waits for commands
	// sent before the slot came back, including any ring replacement.
	if channel, ok := &self.channel.?;
	   queue.len(self.parked) > 0 && ok && published_applied(channel.published) < sequence {
		for pending in queue.pop_back_safe(&self.parked) {
			pending := pending
			pending.demand.sequence = max(pending.demand.sequence, sequence)
			queue.push_front(&self.queue, pending)
		}
	}
	kind := consumer.sync.kind
	outcome: mln_engine.Slot_Release_Outcome
	if session, attached := &self.session.?; attached {
		outcome = mln_engine.target_session_release_slot(session, slot, consumer)
	} else {
		mln_gfx.consumer_sync_destroy(&consumer)
		outcome = mln_engine.Slot_Release_Outcome_Failed(target_lost())
	}
	err: mln_style.Error
	if sync.guard(&self.shared.state_mutex) {
		err = mln_engine.ring_state_finish_release(&self.shared.state.ring, slot, kind, outcome)
	}
	if err != nil && worker_fail(self, err, turn) {
		return
	}
	worker_pump(self, turn)
}

// The host gave up the ring's `slot`, which the session quarantined.
@(private)
worker_discard_slot :: proc(self: ^Worker, slot: int, turn: ^Outbox) {
	if session, attached := &self.session.?; attached {
		mln_engine.target_session_discard_slot(session, slot)
	}
	worker_pump(self, turn)
}

// Renders into `ring` from now on, at `size` logical pixels, after the
// map resized. Borrows `ring`. Returns what ends the session's use of the
// textures that it let go of.
@(private)
worker_set_ring :: proc(
	self: ^Worker,
	size: mln_style.Size,
	scale_factor: f64,
	ring: ^mln_engine.Borrowed_Ring,
	turn: ^Outbox,
) -> (
	sync_: mln_gfx.Gpu_Sync,
	err: mln_style.Error,
) {
	latest := worker_latest_generation(self)
	session, attached := &self.session.?
	if !attached {
		return {}, target_lost()
	}
	given := mln_engine.borrowed_ring_clone(ring, self.shared.arc.allocator)
	outcome := mln_engine.target_session_set_ring(session, size, scale_factor, given) or_return
	defer mln_engine.set_ring_outcome_destroy(&outcome)
	switch &found in outcome {
	case mln_gfx.Gpu_Sync:
		for &waits in self.waiting {
			waits.generation = latest
		}
		sync_ = found
	case mln_engine.Set_Ring_Outcome_Replaced:
		previous, ok := &found.previous.?
		if sync.guard(&self.shared.state_mutex) {
			mln_engine.ring_state_on_set_ring(&self.shared.state.ring, previous if ok else nil, ring)
		}
		worker_ring_ready(self, turn)
		sync_ = found.sync
	}
	return sync_, nil
}

@(private = "file")
worker_ring_ready :: proc(self: ^Worker, turn: ^Outbox) {
	for waits in self.waiting {
		queue.push_back(&self.parked, waits.pending)
	}
	clear(&self.waiting)
	worker_sync_target_state(self, true)
	worker_wake_for_redraw(self, turn)
	worker_post(self, worker_still_image_changed)
}

// Target and renderer operations

// Resizes the target, and draws at `scale_factor`, after the map resized.
@(private)
worker_resize :: proc(
	self: ^Worker,
	size: mln_style.Size,
	scale_factor: f64,
	turn: ^Outbox,
) -> (
	err: mln_style.Error,
) {
	session, attached := &self.session.?
	if !attached {
		return target_lost()
	}
	outcome, resize_err := mln_engine.target_session_resize(
		session,
		size,
		scale_factor,
		proc(allocator: runtime.Allocator, shared: ^Session_Shared) -> []int {
			sync.guard(&shared.state_mutex)
			return mln_engine.ring_state_held_slots(&shared.state.ring, allocator)
		},
		self.shared,
	)
	if resize_err != nil {
		worker_fail(self, resize_err, turn)
		return resize_err
	}
	switch resized in outcome {
	case mln_engine.Resize_Outcome_Unchanged:
	case mln_engine.Resize_Outcome_Resized:
		if resized.reallocated_exported {
			if sync.guard(&self.shared.state_mutex) {
				mln_engine.ring_state_on_exported_resized(&self.shared.state.ring)
			}
		}
		worker_sync_target_state(self, nil)
		worker_wake_for_redraw(self, turn)
	}
	return nil
}

// Gives an exported ring new images of `size` logical pixels at
// `scale_factor`, also after a release, and renders the demands that wait.
@(private)
worker_restore_exported :: proc(
	self: ^Worker,
	size: mln_style.Size,
	scale_factor: f64,
	turn: ^Outbox,
) -> (
	err: mln_style.Error,
) {
	session, attached := &self.session.?
	if !attached {
		return target_lost()
	}
	if err = mln_engine.target_session_restore_exported(session, size, scale_factor); err != nil {
		worker_fail(self, err, turn)
		return err
	}
	if sync.guard(&self.shared.state_mutex) {
		mln_engine.ring_state_reset_slots(&self.shared.state.ring)
	}
	worker_ring_ready(self, turn)
	return nil
}

// Lets go of a surface session's surface, or of a ring's textures, and
// ends the demands on their way, up to the serial `demands`. `ok` is false
// when there is no sync to wait for.
@(private)
worker_release_target :: proc(
	self: ^Worker,
	demands: u64,
	turn: ^Outbox,
) -> (
	sync_: mln_gfx.Gpu_Sync,
	ok: bool,
	err: mln_style.Error,
) {
	session, attached := &self.session.?
	if !attached {
		return {}, false, target_lost()
	}
	sync_, ok = mln_engine.target_session_release_target(session) or_return
	if sync.guard(&self.shared.state_mutex) {
		state := &self.shared.state
		state.has_target = false
		state.redraw_armed = true
		if pacing, has_pacing := &state.pacing.?; has_pacing {
			mln_engine.pacing_controller_clear(&pacing.controller)
		}
		mln_engine.ring_state_reset_slots(&state.ring)
	}
	worker_end_demands_through(self, demands, .Target_Not_Ready, turn)
	return sync_, ok, nil
}

// Presents to `surface` from now on, at `size` logical pixels, after
// the map resized. Takes ownership of `surface` on every path.
@(private)
worker_set_surface :: proc(
	self: ^Worker,
	size: mln_style.Size,
	scale_factor: f64,
	surface: mln_engine.Device_Surface,
	turn: ^Outbox,
) -> (
	err: mln_style.Error,
) {
	session, attached := &self.session.?
	if !attached {
		surface := surface
		mln_engine.device_surface_destroy(&surface)
		return target_lost()
	}
	waker := invalidate(&self.events, self.shared.arc.allocator)
	defer support.arc_release(waker)
	err = mln_engine.target_session_set_surface(session, size, scale_factor, surface, nil, waker, &self.events)
	// Even a failed replacement resizes the previous surface.
	worker_sync_target_state(self, true if err == nil else nil)
	if err == nil {
		worker_wake_for_redraw(self, turn)
		worker_post(self, worker_still_image_changed)
	}
	return err
}

@(private)
worker_reduce_memory_use :: proc(self: ^Worker) -> (err: mln_style.Error) {
	session, attached := &self.session.?
	if !attached {
		return target_lost()
	}
	events := mln_engine.target_session_reduce_memory_use(session, self.shared.arc.allocator)
	worker_forward(self, events)
	return nil
}

@(private)
worker_clear_data :: proc(self: ^Worker, turn: ^Outbox) -> (err: mln_style.Error) {
	session, attached := &self.session.?
	if !attached {
		return target_lost()
	}
	events := mln_engine.target_session_clear_data(session, self.shared.arc.allocator)
	worker_forward(self, events)
	if still, ok := &self.still.?; ok {
		still.tried = nil
		worker_post(self, worker_still_image_changed)
	}
	worker_wake_for_redraw(self, turn)
	return nil
}

// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private)
worker_read_texture :: proc(
	self: ^Worker,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	session, attached := &self.session.?
	if !attached {
		return {}, target_lost()
	}
	return mln_engine.target_session_read_pixels(session, allocator)
}

// Returns memory from `allocator`; free each feature with
// `mln_engine.tile_feature_destroy`.
@(private)
worker_query_rendered_features :: proc(
	self: ^Worker,
	geometry: ^mln_engine.Rendered_Query_Geometry,
	options: ^mln_engine.Rendered_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]mln_engine.Tile_Feature,
	err: mln_style.Error,
) {
	session, attached := &self.session.?
	if !attached {
		return nil, target_lost()
	}
	events: [dynamic]mln_engine.Renderer_Event
	features, events, err = mln_engine.target_session_query_rendered_features(session, geometry, options, allocator)
	worker_forward(self, events)
	return features, err
}

// Returns memory from `allocator`, as `worker_query_rendered_features` does.
@(private)
worker_query_source_features :: proc(
	self: ^Worker,
	source_id: string,
	options: ^mln_engine.Source_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]mln_engine.Tile_Feature,
	err: mln_style.Error,
) {
	session, attached := &self.session.?
	if !attached {
		return nil, target_lost()
	}
	events: [dynamic]mln_engine.Renderer_Event
	features, events, err = mln_engine.target_session_query_source_features(session, source_id, options, allocator)
	worker_forward(self, events)
	return features, err
}

// The sources of the update rendered last; nil: none. Borrowed: valid until the
// session's next frame.
@(private)
worker_rendered_sources :: proc(self: ^Worker) -> (sources: ^mln_style.Source_List, err: mln_style.Error) {
	session, attached := &self.session.?
	if !attached {
		return nil, target_lost()
	}
	return session.sources, nil
}
