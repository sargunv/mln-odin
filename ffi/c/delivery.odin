package mln_ffi_c

import "core:container/queue"
import "core:sync"
import "mln:support"

// `delivery.h`: queues that hold callback calls until the host dispatches
// them on a thread it chooses.
//
// Calls run in push order. A queue wakes its host when it goes from empty to
// nonempty, and a dispatch takes every call queued by then, so a host that
// dispatches after each wake misses none. Registrations hold their queue, so
// a released queue lives on, closed, until the last of them goes. Closing
// drops queued calls and refuses new ones. Each call owns its cleanup.

// A queued call, which runs once or is discarded.
@(private)
Call :: support.Job

// Always behind a reference. Crosses threads.
@(private)
Queue :: struct {
	using arc:          support.Arc,
	mutex:              sync.Mutex,
	state:              State, // guarded by mutex
	abandon:            mln_user_data_release, // nil: none
	// Set while a dispatch runs calls. A dispatch that finds one running sets
	// `dispatch_requested`, which makes the running one take the calls again.
	dispatching:        bool, // atomic
	dispatch_requested: bool, // atomic
}

@(private = "file")
State :: struct {
	pending: queue.Queue(Call), // Owned.
	// The calls that the running dispatch took and hasn't run yet, which a
	// release from inside one of them abandons.
	running: queue.Queue(Call), // Owned.
	closed:  bool,
	wake:    ^Wake, // Strong. Nil: none.
}

// Discards the calls, then lets go of the wake. Call it outside the queue's
// lock: the calls' cleanup may call back into the library.
@(private = "file")
state_destroy :: proc(self: ^State) {
	for calls in ([2]^queue.Queue(Call){&self.pending, &self.running}) {
		for queue.len(calls^) > 0 {
			call := queue.pop_front(calls)
			support.job_discard(&call)
		}
		queue.destroy(calls)
	}
	support.arc_release(self.wake)
	self^ = {}
}

// Takes ownership of `wake`, a strong reference (nil: none). The calls' lists
// are memory from `allocator`, which any thread may allocate from.
@(private = "file", require_results)
queue_make :: proc(wake: ^Wake, abandon: mln_user_data_release, allocator := context.allocator) -> Queue {
	self := Queue {
		abandon = abandon,
	}
	queue.init(&self.state.pending, allocator = allocator)
	queue.init(&self.state.running, allocator = allocator)
	self.state.wake = wake
	return self
}

// Queues a call, or discards it and returns false when the queue is closed.
// Takes ownership of `call`.
@(private)
queue_push :: proc(self: ^Queue, call: Call) -> bool {
	call := call
	sync.mutex_lock(&self.mutex)
	if self.state.closed {
		sync.mutex_unlock(&self.mutex)
		support.job_discard(&call)
		return false
	}
	was_empty := queue.len(self.state.pending) == 0
	queue.push_back(&self.state.pending, call)
	// The new reference keeps the wake alive across the call, even when the
	// host releases the queue from inside it.
	wake := support.arc_clone(self.state.wake) if was_empty else nil
	sync.mutex_unlock(&self.mutex)
	if wake != nil {
		wake_notify(wake)
		support.arc_release(wake)
	}
	return true
}

// Runs the queued calls on this thread, in push order. Returns false
// when another dispatch is running, which then runs them instead.
@(private, require_results)
queue_dispatch :: proc(self: ^Queue) -> bool {
	sync.atomic_store_explicit(&self.dispatch_requested, true, .Release)
	acquired := false
	for !sync.atomic_exchange_explicit(&self.dispatching, true, .Acq_Rel) {
		acquired = true
		for sync.atomic_exchange_explicit(&self.dispatch_requested, false, .Acq_Rel) {
			queue_run_calls(self)
		}
		// An exchange rather than a store, so that a dispatch that saw this one
		// running has its request visible to the check after it.
		sync.atomic_exchange_explicit(&self.dispatching, false, .Acq_Rel)
		if !sync.atomic_load_explicit(&self.dispatch_requested, .Acquire) {
			break
		}
	}
	return acquired
}

// Runs the queued calls, until the process begins to exit.
@(private = "file")
queue_run_calls :: proc(self: ^Queue) {
	if sync.guard(&self.mutex) {
		if self.state.closed || exiting() {
			return
		}
		for queue.len(self.state.pending) > 0 {
			queue.push_back(&self.state.running, queue.pop_front(&self.state.pending))
		}
	}
	for {
		call: Call
		if sync.guard(&self.mutex) {
			if self.state.closed || exiting() || queue.len(self.state.running) == 0 {
				return
			}
			call = queue.pop_front(&self.state.running)
		}
		support.job_run(&call)
	}
}

// Discards the queued calls outside the lock: their cleanup may call back into
// the library.
//
// Closes the wake and lets go of it before it discards the calls: a host sees
// the wake's release before the calls' abandon hooks.
@(private = "file")
queue_close :: proc(self: ^Queue) {
	sync.mutex_lock(&self.mutex)
	closed := self.state
	self.state = State {
		closed = true,
	}
	sync.mutex_unlock(&self.mutex)
	if closed.wake != nil {
		wake_close(closed.wake)
		support.arc_release(closed.wake)
		closed.wake = nil
	}
	state_destroy(&closed)
}

@(private = "file")
queue_destroy :: proc(self: ^Queue) {
	queue_close(self)
}

@(private = "file")
queues := Handle_Table(Queue) {
	kind = .Delivery_Queue,
}

// The queue that a registration's `queue` member names. Returns a new strong
// reference.
@(private, require_results)
delivery_resolve :: proc(queue_: mln_delivery_queue) -> (value: ^Queue, err: Error) {
	return handle_table_get(&queues, u64(queue_))
}

@(private)
mln_delivery_queue_create :: proc(options: ^mln_delivery_queue_options, out_queue: ^mln_delivery_queue) -> Error {
	checked := mln_delivery_queue_options {
		size = size_of(mln_delivery_queue_options),
		wake = {queue = NULL},
	}
	if options != nil {
		checked = read_sized(options) or_return
	}
	if checked.wake.queue != NULL {
		return error_invalid_argument("a delivery queue's own wake must not name a queue")
	}
	allocator := support.process_allocator()
	checked_wake := wake_make(&checked.wake, allocator) or_return
	wake := support.arc_create(checked_wake, wake_destroy, allocator)
	defer support.arc_release(wake)
	out_handle(out_queue, "out_queue") or_return
	created := support.arc_create(
		queue_make(support.arc_clone(wake), checked.release_abandoned_user_data, allocator),
		queue_destroy,
		allocator,
	)
	handle := handle_table_insert(&queues, created) or_return
	out_queue^ = mln_delivery_queue(handle)
	wake_accept(wake)
	return nil
}

// Disposes of `queue_`, as `mln_handle_dispose()` does.
@(private, require_results)
delivery_dispose :: proc(queue_: mln_delivery_queue) -> Error {
	retired := handle_table_retire(&queues, u64(queue_)) or_return
	if retired != nil {
		queue_close(retired)
		support.arc_release(retired)
	}
	return nil
}

@(private)
mln_delivery_queue_dispatch :: proc(queue_: mln_delivery_queue) -> Error {
	resolved := handle_table_get(&queues, u64(queue_)) or_return
	dispatched := queue_dispatch(resolved)
	support.arc_release(resolved)
	if dispatched {
		return nil
	}
	return error_make(.Busy, "the delivery queue is already dispatching")
}
