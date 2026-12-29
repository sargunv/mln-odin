package mln_ffi_runtime

import "core:sync"
import mln_style "mln:style"
import "mln:support"

// Service of a render session on the runtime or host thread.

// A render session's graphics work, owned by its runtime or by the graphics
// thread of a `Driver.Caller_Thread` host.
//
// A host takes it with `map_take_driver_work` and keeps it on that thread,
// where the renderer and graphics objects live. Call `driver_work_service`
// each time the target's `Attach_Options.driver_work_wake` runs, until
// `finished` is true.
//
// Destroying it before then (`driver_work_destroy`) abandons the target, as
// `map_abandon_target` does, and lets go of the graphics objects on this
// thread.
//
// A movable value, but not while a service of it runs.
Driver_Work :: struct {
	shared:   ^Session_Shared, // Strong.
	// The session's worker, once the first service built it; nil: none.
	worker:   ^Worker, // Owned, from the session's allocator.
	finished: bool,
}

// What a `driver_work_service` found.
Service_Outcome :: enum {
	// The service ran the session's work that was ready.
	Ran,
	// The session ended before the call: its detach or release completed,
	// or it was abandoned. A service of an abandoned session lets go of its
	// graphics objects before it reports this.
	Ended,
}

// Runs the session's work that is ready, and returns once none is: the
// attach, frames, the work that the handle sent, and the detach. The first
// service builds the session's renderer. The session's completions and other
// wakes may run inside it, on this thread, but its driver work wake doesn't:
// the service takes the work that comes while it runs. Work that is ready
// after it runs the wake again.
//
// Fails with `mln_style.Error_Kind.Busy` inside a service that is running,
// which takes the work instead.
driver_work_service :: proc(self: ^Driver_Work) -> (outcome: Service_Outcome, err: mln_style.Error) {
	return driver_work_run(self, nil, nil)
}

// The host drains work through its callbacks. A runtime turn runs one task,
// publishing the map's reports before its replies and wakes.
//
// `step` gets `data` and runs once for each turn of the service.
@(private)
driver_work_service_with :: proc(
	self: ^Driver_Work,
	step: proc(queue: ^Session_Queue, worker: ^Worker, data: ^$D),
	data: ^D,
) -> (
	outcome: Service_Outcome,
	err: mln_style.Error,
) {
	return driver_work_run(self, (proc(queue: ^Session_Queue, worker: ^Worker, data: rawptr))(step), data)
}

// A nil `step` runs one task of the queue.
@(private = "file")
driver_work_run :: proc(
	self: ^Driver_Work,
	step: proc(queue: ^Session_Queue, worker: ^Worker, data: rawptr),
	data: rawptr,
) -> (
	outcome: Service_Outcome,
	err: mln_style.Error,
) {
	if self.finished {
		return .Ended, nil
	}
	if sync.atomic_exchange_explicit(&self.shared.in_call, true, .Seq_Cst) {
		return .Ran, mln_style.error_busy("the render session's driver work is running on this thread")
	}
	// Reentrant services and abandons are busy until the callbacks are delivered.
	shared := self.shared
	defer sync.atomic_store_explicit(&shared.in_call, false, .Seq_Cst)
	armed := &self.shared.driver_armed.driver_armed
	lifecycle: Render_Session_State
	if sync.guard(&self.shared.state_mutex) {
		if session_state_needs_renderer(&self.shared.state, self.shared.driver) &&
		   sync.atomic_load_explicit(&self.shared.preparing, .Seq_Cst) {
			sync.atomic_store_explicit(armed, true, .Seq_Cst)
			return .Ran, nil
		}
		lifecycle = self.shared.state.lifecycle
	}
	sync.atomic_store_explicit(armed, false, .Seq_Cst)
	worker := self.worker
	self.worker = nil
	if worker == nil {
		built, ok := worker_build(self.shared)
		if !ok {
			driver_work_end(self)
			return .Ended, nil
		}
		worker = new_clone(built, self.shared.arc.allocator)
	}
	queue_ := &self.shared.queue
	outbox_send(&worker.outbox)
	for {
		if step != nil {
			step(queue_, worker, data)
		} else {
			session_queue_run_one(queue_, worker)
		}
		outbox_send(&worker.outbox)
		if self.shared.driver == .Caller_Thread && !worker_is_done(worker) && session_queue_has_pending(queue_) {
			continue
		}
		// A post just before rearming may have skipped its wake.
		sync.atomic_store_explicit(armed, true, .Seq_Cst)
		if worker_is_done(worker) || !session_queue_has_pending(queue_) {
			break
		}
		if self.shared.driver == .Core_Worker {
			session_queue_wake(queue_)
			break
		}
		sync.atomic_store_explicit(armed, false, .Seq_Cst)
	}
	done := worker_is_done(worker)
	self.worker = worker
	if done {
		driver_work_end(self)
	}
	return .Ended if lifecycle == .Abandoned else .Ran, nil
}

@(private)
driver_work_shut_down :: proc(self: ^Driver_Work) -> bool {
	return self.worker != nil && worker_shut_down(self.worker)
}

// Lets go of the session's renderer and graphics objects, then of the
// driver-work wake: its release tells the host that the session makes no more
// graphics calls.
@(private = "file")
driver_work_end :: proc(self: ^Driver_Work) {
	self.finished = true
	outbox := outbox_make(self.shared.arc.allocator)
	if sync.guard(&self.shared.gate) {
		worker := self.worker
		self.worker = nil
		if worker != nil {
			worker_close(worker^, &outbox)
			free(worker, self.shared.arc.allocator)
		}
	}
	session_shared_clear_driver_waker(self.shared)
	delete(outbox_deliver(outbox))
	// The session's work that waits, and that comes from now on, is discarded,
	// so tasks that hold the queue can't keep it alive.
	session_queue_close(&self.shared.queue)
}

// Abandons a caller-driven session that hasn't ended, or tells a core worker's
// that its runtime stopped, and lets go of the graphics objects on this thread.
driver_work_destroy :: proc(self: ^Driver_Work) {
	if self.shared == nil {
		return
	}
	if !self.finished {
		if self.shared.driver == .Caller_Thread {
			_, _ = session_shared_abandon(self.shared, .Library, false)
			driver_work_end(self)
		} else {
			driver_work_end(self)
			session_shared_runtime_stopped(self.shared)
		}
	}
	shared := self.shared
	self^ = {}
	support.arc_release(shared)
}
