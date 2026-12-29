package mln_ffi_runtime

import "base:intrinsics"
import "core:sync"
import "core:sys/posix"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// A frame of a borrowed ring that the host acquired, until it gives it back.
// Destroying it (`acquired_frame_destroy`) gives it back as
// `acquired_frame_release` with `mln_gfx.Sync_Kind.Cpu_Complete` does.
//
// A movable value. Crosses threads.
Acquired_Frame :: struct {
	shared: ^Session_Shared, // Strong.
	frame:  mln_engine.Acquired_Frame, // Owned.
	done:   bool,
}

// What to wait for before reading the frame's texture. Raw GPU objects
// (`VkSemaphore`, `MTLSharedEvent`, `GLsync`) and GPU-side waits belong to the
// session and stay valid until the frame is given back or the session fails or
// is detached, abandoned, or disposed (or while a `Frame_View` from
// `acquired_frame_view` is open); do not close or destroy raw descriptors,
// handles, or GPU objects. For `.Sync_Fd` and `.D3d12_Fence`, this frame
// retains the underlying OS handle so both its raw `handle` number and
// `acquired_frame_producer_sync_fd` stay open until this frame is destroyed,
// even across session teardown.
@(require_results)
acquired_frame_producer_sync :: proc(self: ^Acquired_Frame) -> mln_gfx.Gpu_Sync {
	return mln_engine.acquired_frame_producer_sync(&self.frame)
}

// The host's texture that holds the frame; nil: none. Borrowed: valid while
// the frame lives and stays in place.
@(require_results)
acquired_frame_texture :: proc(self: ^Acquired_Frame) -> ^mln_engine.Frame_Texture {
	return mln_engine.acquired_frame_texture(&self.frame)
}

// Borrows the file descriptor of dmabuf `plane`, when this frame holds a
// `mln_gfx.Exported_Image_Dma_Buf`: valid while the frame lives.
//
// Duplicate it (`posix.dup`) if your importing API takes ownership of the
// descriptor.
@(require_results)
acquired_frame_dma_buf_plane_fd :: proc(self: ^Acquired_Frame, plane: int) -> (fd: posix.FD, ok: bool) {
	return mln_engine.acquired_frame_dma_buf_plane_fd(&self.frame, plane)
}

// Borrows the opaque memory file descriptor, when this frame holds a
// `mln_gfx.Exported_Image_Opaque_Fd`: valid while the frame lives.
//
// Duplicate it (`posix.dup`) if your importing API takes ownership of the
// descriptor.
@(require_results)
acquired_frame_opaque_fd :: proc(self: ^Acquired_Frame) -> (fd: posix.FD, ok: bool) {
	return mln_engine.acquired_frame_opaque_fd(&self.frame)
}

// Borrows the producer sync file descriptor, when
// `acquired_frame_producer_sync` has the kind `.Sync_Fd`: valid while the frame
// lives.
//
// Duplicate it (`posix.dup`) if your importing API takes ownership of the
// descriptor.
@(require_results)
acquired_frame_producer_sync_fd :: proc(self: ^Acquired_Frame) -> (fd: posix.FD, ok: bool) {
	return mln_engine.acquired_frame_producer_sync_fd(&self.frame)
}

// Whether `acquired_frame_release` takes a sync of `kind`.
@(require_results)
acquired_frame_accepts :: proc(self: ^Acquired_Frame, kind: mln_gfx.Sync_Kind) -> bool {
	return mln_engine.acquired_frame_accepts(&self.frame, kind)
}

// Opens a view of the frame, which keeps the frame's texture and sync objects
// in place until the view is destroyed (`frame_view_destroy`): a
// `map_abandon_target` fails while one is open, and a dispose of the map keeps
// them until the last view ends. Keep the frame until its views end.
//
// Fails with `mln_style.Error_Kind.Target_Lost` once the session can no longer
// render. The error lives in temp memory.
acquired_frame_view :: proc(self: ^Acquired_Frame) -> (view: Frame_View, err: mln_style.Error) {
	sync.guard(&self.shared.state_mutex)
	state := &self.shared.state
	if !session_state_accepts_views(state) {
		return {}, mln_style.error_target_lost("the render session failed, or was detached, abandoned, or disposed")
	}
	state.views += 1
	return {shared = support.arc_clone(self.shared)}, nil
}

// Whether the session can still render: the frame's objects stay valid until
// it ends.
@(require_results)
acquired_frame_session_live :: proc(self: ^Acquired_Frame) -> bool {
	sync.guard(&self.shared.state_mutex)
	return session_state_accepts_views(&self.shared.state)
}

// Gives the frame back once the host's reads of its texture reach `consumer`:
// the session waits for it before it renders into the texture again, and takes
// the sync file or GL fence that it names.
//
// Fails with `mln_style.Error_Kind.Unsupported` for a kind that the session's
// `Render_Session_Capabilities.consumer_sync_kinds` lacks, handing back the
// frame and `consumer`, so that the caller can release it another way.
//
// Takes ownership of `self` and `consumer`, which come back as `frame` and
// `unused` with an `err`, and are zero without one. The error lives in temp
// memory.
@(require_results)
acquired_frame_release :: proc(
	self: Acquired_Frame,
	consumer: mln_gfx.Consumer_Sync,
) -> (
	frame: Acquired_Frame,
	unused: mln_gfx.Consumer_Sync,
	err: mln_style.Error,
) {
	released := self
	if !acquired_frame_accepts(&released, consumer.sync.kind) {
		return released, consumer, mln_style.error_unsupported("render backend does not support this gpu sync kind")
	}
	released.done = true
	give_back(released.shared, released.frame.slot, consumer)
	acquired_frame_destroy(&released)
	return {}, {}, nil
}

// Gives the frame up without saying when the host's reads end: the session
// never renders into its texture again, even when `map_set_ring` gives the ring
// the texture again, until a `map_release_target` of the ring. Takes ownership
// of `self`.
acquired_frame_discard :: proc(self: Acquired_Frame) {
	discarded := self
	discarded.done = true
	give_back(discarded.shared, discarded.frame.slot, nil)
	acquired_frame_destroy(&discarded)
}

// The caller holds the session's `state_mutex`.
@(private = "file")
session_state_accepts_views :: proc(self: ^Session_State) -> bool {
	if self.views_closed {
		return false
	}
	return self.lifecycle == .Attaching || self.lifecycle == .Attached || self.lifecycle == .Detaching
}

// A view of an acquired frame, which `acquired_frame_view` opens, until it is
// destroyed.
//
// A movable value. Crosses threads.
Frame_View :: struct {
	shared: ^Session_Shared, // Strong.
}

// Ends the view. The last one lets go of the target that a teardown kept for
// it, and waits for that unless it runs on a thread of the library.
frame_view_destroy :: proc(self: ^Frame_View) {
	if self.shared == nil {
		return
	}
	shared := self.shared
	self^ = {}
	defer support.arc_release(shared)
	release := false
	if sync.guard(&shared.state_mutex) {
		state := &shared.state
		state.views = intrinsics.saturating_sub(state.views, 1)
		if state.views == 0 {
			release = state.viewed_teardown
			state.viewed_teardown = false
		}
	}
	if !release {
		return
	}
	allocator := shared.arc.allocator
	if shared.driver == .Core_Worker && !mln_engine.is_library_thread() {
		done: sync.One_Shot_Event
		// Signalled also when the queue is closed and discards the task.
		session_queue_post(
			&shared.queue,
			support.task_make(
				&done,
				proc(_: ^^sync.One_Shot_Event, run: Worker_Run_Task) {worker_release_viewed(run.worker)},
				proc(done: ^^sync.One_Shot_Event) {sync.one_shot_event_signal(done^)},
				allocator,
			),
		)
		sync.one_shot_event_wait(&done)
		return
	}
	session_queue_post(
		&shared.queue,
		support.task_from_proc(proc(run: Worker_Run_Task) {worker_release_viewed(run.worker)}),
	)
}

// Gives the frame back with `mln_gfx.Sync_Kind.Cpu_Complete` unless it was
// released or discarded.
acquired_frame_destroy :: proc(self: ^Acquired_Frame) {
	if self.shared == nil {
		return
	}
	if !self.done {
		give_back(self.shared, self.frame.slot, mln_gfx.Consumer_Sync{sync = {kind = .Cpu_Complete}})
	}
	support.arc_release(self.shared)
	mln_engine.acquired_frame_destroy(&self.frame)
	self^ = {}
}

// What the task of a `give_back` with a `consumer` captures.
@(private = "file")
Give_Back_Env :: struct {
	slot:     int,
	consumer: mln_gfx.Consumer_Sync, // Owned.
	sequence: u64,
}

// Gives the ring's `slot` back to the session, with the host's `consumer` sync,
// or discarded without one (nil). Takes ownership of `consumer`.
@(private = "file")
give_back :: proc(shared: ^Session_Shared, slot: int, consumer: Maybe(mln_gfx.Consumer_Sync)) {
	consumer := consumer
	sync.mutex_lock(&shared.state_mutex)
	state := &shared.state
	state.acquired_frames = intrinsics.saturating_sub(state.acquired_frames, 1)
	given, gives := &consumer.?
	if !session_state_accepts_views(state) {
		kind: Maybe(mln_gfx.Sync_Kind)
		if gives {
			kind = given.sync.kind
		}
		mln_engine.ring_state_complete_release(&state.ring, slot, kind, false)
		sync.mutex_unlock(&shared.state_mutex)
		// A sync file that no backend waits on closes with `consumer`.
		if gives {
			mln_gfx.consumer_sync_destroy(given)
		}
		return
	}
	post: mln_engine.Post_Effect
	if gives {
		sequence: u64
		if state.map_ != nil {
			sequence = map_shared_sent_sequence(state.map_)
		}
		captures := Give_Back_Env{slot, given^, sequence}
		post = session_queue_post_deferred(
			&shared.queue,
			support.task_make(captures, proc(c_: ^Give_Back_Env, run: Worker_Run_Task) {
					consumer := c_.consumer
					c_.consumer = {}
					worker_release_slot(run.worker, c_.slot, consumer, c_.sequence, run.outbox)
				}, proc(c_: ^Give_Back_Env) {
					mln_gfx.consumer_sync_destroy(&c_.consumer)
				}, shared.arc.allocator),
		)
	} else {
		mln_engine.ring_state_mark_discarded(&state.ring, slot)
		post = session_queue_post_deferred(
			&shared.queue,
			support.task_make(
				slot,
				proc(slot: ^int, run: Worker_Run_Task) {worker_discard_slot(run.worker, slot^, run.outbox)},
				allocator = shared.arc.allocator,
			),
		)
	}
	sync.mutex_unlock(&shared.state_mutex)
	mln_engine.post_effect_finish(post)
}
