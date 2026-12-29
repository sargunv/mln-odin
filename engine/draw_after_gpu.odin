package mln_engine

import "core:sync"

import mln_gfx "mln:gfx"
import "mln:support"

// Work that waits for the GPU to finish what the renderer gave it.

// Where a layer queues work that waits for the GPU: what runs once the GPU
// finished the work that the renderer gave it so far, or once the
// renderer's graphics objects are lost, such as the freeing of what a
// layer made with the commands a frame lent it (`Lent`).
//
// A layer keeps a clone (`after_gpu_clone`) and pushes to it, typically as it
// drops, which is when it leaves the renderer. The renderer runs what was
// pushed at the end of its next update, after waiting for the GPU, or as it
// clears its data, is torn down or loses its graphics objects.
//
// It stays on the renderer's thread; `after_gpu_send_handle` makes a handle
// for the others. Free it with `after_gpu_destroy`.
After_Gpu :: struct {
	local:    support.Weak(After_Gpu_Local), // Weak.
	send:     support.Weak(Send_Queue_State), // Weak.
	next_seq: ^After_Gpu_Next_Seq, // Strong.
}

// Thread-safe counterpart to `After_Gpu` for queuing post-GPU work from any
// thread. Free it with `send_after_gpu_destroy`. Crosses threads.
Send_After_Gpu :: struct {
	send:     support.Weak(Send_Queue_State), // Weak.
	next_seq: ^After_Gpu_Next_Seq, // Strong.
}

// How the GPU's work that a piece of work after it waited for ended.
Gpu_End :: enum {
	// The GPU finished it: what it used can go.
	Finished,
	// The renderer's graphics objects are lost, or may be: what the work
	// used is to be forgotten, not destroyed.
	Lost,
}

// The work pushed on the renderer's thread.
@(private = "file")
After_Gpu_Local :: struct {
	using arc: support.Arc,
	work:      [dynamic]Sequenced_Work, // Owned.
}

// Discards the work it still holds, unrun.
@(private = "file")
after_gpu_local_destroy :: proc(self: ^After_Gpu_Local) {
	for &item in self.work {
		support.task_discard(&item.work)
	}
	delete(self.work)
}

// The place in the queue of the next piece of work, which both of its lists
// count with. Crosses threads.
@(private = "file")
After_Gpu_Next_Seq :: struct {
	using arc: support.Arc,
	next_seq:  u64, // atomic
}

// A piece of work after the GPU.
@(private = "file")
Work :: support.Task(Gpu_End)

@(private = "file")
Sequenced_Work :: struct {
	sequence: u64,
	work:     Work, // Owned.
}

@(private = "file")
Pending_Work :: struct {
	local: [dynamic]Sequenced_Work, // Owned.
	send:  [dynamic]Sequenced_Work, // Owned.
}

@(private = "file")
pending_work_is_empty :: proc(self: ^Pending_Work) -> bool {
	return len(self.local) == 0 && len(self.send) == 0
}

// Discards the work it still holds, unrun.
@(private = "file")
pending_work_destroy :: proc(self: ^Pending_Work) {
	for &item in self.local {
		support.task_discard(&item.work)
	}
	delete(self.local)
	for &item in self.send {
		support.task_discard(&item.work)
	}
	delete(self.send)
	self^ = {}
}

// The work pushed from any thread. Crosses threads.
@(private = "file")
Send_Queue_State :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	work:      [dynamic]Sequenced_Work, // guarded by mutex. Owned.
	closed:    bool, // guarded by mutex
}

// Discards the work it still holds, unrun.
@(private = "file")
send_queue_state_destroy :: proc(self: ^Send_Queue_State) {
	for &item in self.work {
		support.task_discard(&item.work)
	}
	delete(self.work)
}

// Runs `work` once the GPU finished the renderer's work so far, or its
// graphics objects are lost, as its argument says; at once, as lost,
// once the renderer went. Takes ownership of `work`, which runs exactly once.
after_gpu_push :: proc(self: ^After_Gpu, work: support.Task(Gpu_End)) {
	work := work
	queue_ := support.weak_upgrade(self.local)
	if queue_ == nil {
		support.task_run(&work, Gpu_End.Lost)
		return
	}
	seq := sync.atomic_add_explicit(&self.next_seq.next_seq, 1, .Acq_Rel)
	append(&queue_.work, Sequenced_Work{seq, work})
	support.arc_release(queue_)
}

// Returns a handle that pushes to the same renderer queue from any thread.
// Free it with `send_after_gpu_destroy`.
@(require_results)
after_gpu_send_handle :: proc(self: ^After_Gpu) -> Send_After_Gpu {
	return {send = support.weak_clone(self.send), next_seq = support.arc_clone(self.next_seq)}
}

// Another handle of the same queue.
@(require_results)
after_gpu_clone :: proc(self: ^After_Gpu) -> After_Gpu {
	return {
		local = support.weak_clone(self.local),
		send = support.weak_clone(self.send),
		next_seq = support.arc_clone(self.next_seq),
	}
}

// Gives up the handle; its queue keeps what was pushed.
after_gpu_destroy :: proc(self: ^After_Gpu) {
	support.weak_release(&self.local)
	support.weak_release(&self.send)
	support.arc_release(self.next_seq)
	self^ = {}
}

// Runs `work` once the GPU finished the renderer's work so far, or its
// graphics objects are lost, as its argument says; at once, as lost,
// once the renderer went. Takes ownership of `work`, which runs exactly once,
// on the renderer's thread or, at once, on this one, outside the queue's lock.
send_after_gpu_push :: proc(self: ^Send_After_Gpu, work: support.Task(Gpu_End)) {
	work := work
	if queue_ := support.weak_upgrade(self.send); queue_ != nil {
		sync.mutex_lock(&queue_.mutex)
		waits := !queue_.closed
		if waits {
			seq := sync.atomic_add_explicit(&self.next_seq.next_seq, 1, .Acq_Rel)
			append(&queue_.work, Sequenced_Work{seq, work})
		}
		sync.mutex_unlock(&queue_.mutex)
		support.arc_release(queue_)
		if waits {
			return
		}
	}
	support.task_run(&work, Gpu_End.Lost)
}

// Another handle of the same queue.
@(require_results)
send_after_gpu_clone :: proc(self: ^Send_After_Gpu) -> Send_After_Gpu {
	return {send = support.weak_clone(self.send), next_seq = support.arc_clone(self.next_seq)}
}

// Gives up the handle; its queue keeps what was pushed.
send_after_gpu_destroy :: proc(self: ^Send_After_Gpu) {
	support.weak_release(&self.send)
	support.arc_release(self.next_seq)
	self^ = {}
}

// The work pushed to the `After_Gpu`s of a renderer and not run yet,
// which runs as `Gpu_End.Lost` if the queue drops first.
@(private)
After_Gpu_Queue :: struct {
	work:      ^After_Gpu_Local, // Strong.
	send_work: ^Send_Queue_State, // Strong.
	handle:    After_Gpu, // Owned.
}

// Runs the work of `pending`, whose ownership it takes, in the order it was
// pushed: that of both lists, by their numbers.
@(private = "file")
run_merged :: proc(pending: Pending_Work, end: Gpu_End) {
	pending := pending
	defer pending_work_destroy(&pending)
	local, send := pending.local[:], pending.send[:]
	for len(local) > 0 || len(send) > 0 {
		if len(send) == 0 || len(local) > 0 && local[0].sequence <= send[0].sequence {
			support.task_run(&local[0].work, end)
			local = local[1:]
		} else {
			support.task_run(&send[0].work, end)
			send = send[1:]
		}
	}
}

// An empty queue. Returns memory from `allocator`; free with
// `after_gpu_queue_destroy`.
@(private, require_results)
after_gpu_queue_make :: proc(allocator := context.allocator) -> After_Gpu_Queue {
	work := support.arc_create(
		After_Gpu_Local{work = make([dynamic]Sequenced_Work, allocator)},
		after_gpu_local_destroy,
		allocator,
	)
	send_work := support.arc_create(
		Send_Queue_State{work = make([dynamic]Sequenced_Work, allocator)},
		send_queue_state_destroy,
		allocator,
	)
	next_seq := support.arc_create(After_Gpu_Next_Seq{}, allocator)
	handle := After_Gpu {
		local    = support.arc_downgrade(work),
		send     = support.arc_downgrade(send_work),
		next_seq = next_seq,
	}
	return {work = work, send_work = send_work, handle = handle}
}

// Takes the work that waits, in the order it was pushed, which the caller
// owns. Work that it pushes as it runs waits for the next run.
@(private = "file")
after_gpu_queue_take :: proc(self: ^After_Gpu_Queue) -> Pending_Work {
	local := take_all(&self.work.work)
	sync.guard(&self.send_work.mutex)
	send := take_all(&self.send_work.work)
	return {local = local, send = send}
}

// Runs the work that waits, in the order it was pushed, once `gpu`
// finished what the renderer gave it, if any work waits.
@(private)
after_gpu_queue_finish :: proc(self: ^After_Gpu_Queue, gpu: ^mln_gfx.Gpu) {
	pending := after_gpu_queue_take(self)
	if pending_work_is_empty(&pending) {
		pending_work_destroy(&pending)
		return
	}
	if err := mln_gfx.gpu_flush(gpu, .Until_Done); err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"Waiting for the GPU before the work after it failed",
			{"error", gpu_error_text(err)},
		)
	}
	run_merged(pending, .Finished)
}

// Runs the work that waits, in the order it was pushed, as lost, and
// the work that it pushes.
@(private)
after_gpu_queue_lose :: proc(self: ^After_Gpu_Queue) {
	for {
		pending := after_gpu_queue_take(self)
		if pending_work_is_empty(&pending) {
			pending_work_destroy(&pending)
			return
		}
		run_merged(pending, .Lost)
	}
}

// Runs the work that waits as lost.
@(private)
after_gpu_queue_destroy :: proc(self: ^After_Gpu_Queue) {
	if self.work == nil {
		return
	}
	// Mark the cross-thread queue closed before draining so concurrent
	// `send_after_gpu_push` calls run immediately as `Lost` instead of
	// enqueueing after the final drain.
	{
		sync.guard(&self.send_work.mutex)
		self.send_work.closed = true
	}
	after_gpu_queue_lose(self)
	support.arc_release(self.work)
	support.arc_release(self.send_work)
	after_gpu_destroy(&self.handle)
	self^ = {}
}
