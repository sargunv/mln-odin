package mln_engine

import "core:sync"
import "mln:support"

// A request for a resource, and the file source's side of it.

// Receives a request's responses, on the thread that sends each one. The call
// takes ownership of `response`.
//
// Crosses threads.
Callback :: support.Closure(proc(env: rawptr, response: Response))

// A request for a resource. Destroying it (`request_destroy`) cancels the
// request: the file source stops what work it can, and no response reaches the
// callback after that. It doesn't wait for a call that began before it, on the
// responder's thread, so a callback may destroy its own request.
//
// The zero value is no request.
Request :: struct {
	shared: ^Shared, // Strong.
}

// The file source's side of a `Request`: where it sends the responses,
// from any thread, and how it learns that the requester cancelled.
//
// Destroying it (`responder_destroy`) ends the request without a response; a
// file source that can't load a resource sends a response with an error
// instead. Crosses threads.
Responder :: struct {
	shared: ^Shared, // Strong.
}

@(private = "file")
Shared :: struct {
	using arc:       support.Arc,
	cancelled:       bool, // atomic
	// Live `Responder` handles; when the last one is destroyed, no further
	// responses can arrive and the callback can be released at once.
	responders:      int, // atomic
	// The first response ends the request.
	once:            bool,
	on_cancel_mutex: sync.Mutex,
	on_cancel:       support.Job, // guarded by on_cancel_mutex. Owned; empty for none.
	callback_mutex:  sync.Mutex,
	// nil once the request was destroyed while no response was being sent, or
	// once the last responder was.
	callback:        Maybe(Callback), // guarded by callback_mutex. Owned.
}

// One responder's state, with one strong reference. Takes ownership of
// `callback`. Returns memory from `allocator`; release it with
// `support.arc_release`.
@(private = "file", require_results)
shared_create :: proc(callback: Callback, once: bool, allocator := context.allocator) -> ^Shared {
	return support.arc_create(Shared{responders = 1, once = once, callback = callback}, shared_destroy, allocator)
}

// Discards an `on_cancel` that never ran, then the callback.
@(private = "file")
shared_destroy :: proc(self: ^Shared) {
	support.job_discard(&self.on_cancel)
	if callback, ok := &self.callback.?; ok {
		support.closure_destroy(callback)
	}
}

@(private = "file", require_results)
shared_is_cancelled :: proc(self: ^Shared) -> bool {
	return sync.atomic_load_explicit(&self.cancelled, .Seq_Cst)
}

// Takes the hook out. The caller runs or discards it, without the lock.
@(private = "file", require_results)
shared_take_on_cancel :: proc(self: ^Shared) -> support.Job {
	sync.guard(&self.on_cancel_mutex)
	on_cancel := self.on_cancel
	self.on_cancel = {}
	return on_cancel
}

@(private = "file")
shared_cancel :: proc(self: ^Shared) {
	sync.atomic_store_explicit(&self.cancelled, true, .Seq_Cst)
	on_cancel := shared_take_on_cancel(self)
	support.job_run(&on_cancel)
}

// A request whose responses `callback` receives on the thread that sends each
// one. Takes ownership of `callback`. The state the two share is from
// `allocator`; free them with `request_destroy` and `responder_destroy`.
@(require_results)
request_make :: proc(callback: Callback, allocator := context.allocator) -> (request: Request, responder: Responder) {
	shared := shared_create(callback, false, allocator)
	return {support.arc_clone(shared)}, {shared}
}

// A request for one response, which `callback` receives on the thread
// that sends it, and owns. The request ends with it: the file source sees it
// cancelled and sends nothing more, though its cancel hook runs only
// when the request is destroyed. Takes ownership of `callback`, which is
// discarded when no response comes. The state the two share is from
// `allocator`; free them with `request_destroy` and `responder_destroy`.
@(require_results)
request_once :: proc(
	callback: support.Task(Response),
	allocator := context.allocator,
) -> (
	request: Request,
	responder: Responder,
) {
	shared := shared_create(support.closure_create(callback, proc(env: rawptr, response: Response) {
				callback := (^support.Task(Response))(env)
				if callback.run == nil {
					response := response
					response_destroy(&response)
					return
				}
				support.task_run(callback, response)
			}, support.task_discard, allocator), true, allocator)
	return {support.arc_clone(shared)}, {shared}
}

// Another responder of the same request; free it with `responder_destroy`.
@(require_results)
responder_clone :: proc(self: ^Responder) -> Responder {
	sync.atomic_add_explicit(&self.shared.responders, 1, .Relaxed)
	return {shared = support.arc_clone(self.shared)}
}

// The last responder of a request releases its callback.
responder_destroy :: proc(self: ^Responder) {
	if self.shared == nil {
		return
	}
	shared := self.shared
	self.shared = nil
	if sync.atomic_sub_explicit(&shared.responders, 1, .Acq_Rel) == 1 {
		sync.mutex_lock(&shared.callback_mutex)
		callback := shared.callback
		shared.callback = nil
		sync.mutex_unlock(&shared.callback_mutex)
		if closure, ok := &callback.?; ok {
			support.closure_destroy(closure)
		}
	}
	support.arc_release(shared)
}

// Cancels the request, which runs its responder's `on_cancel`, and releases the
// callback. It doesn't wait for a response that is being sent.
request_destroy :: proc(self: ^Request) {
	if self.shared == nil {
		return
	}
	shared := self.shared
	self.shared = nil
	shared_cancel(shared)
	// While a response is being sent, its callback goes when the
	// responders are destroyed, rather than this waiting for it.
	if sync.mutex_try_lock(&shared.callback_mutex) {
		callback := shared.callback
		shared.callback = nil
		sync.mutex_unlock(&shared.callback_mutex)
		if closure, ok := &callback.?; ok {
			support.closure_destroy(closure)
		}
	}
	support.arc_release(shared)
}

// Sends a response to the callback, on this thread. It does nothing
// once the requester cancelled. Takes ownership of `response` on every path.
responder_send :: proc(self: ^Responder, response: Response) {
	response := response
	if responder_is_cancelled(self) {
		response_destroy(&response)
		return
	}
	shared := self.shared
	sync.mutex_lock(&shared.callback_mutex)
	// The request may have been destroyed while this waited for the lock.
	if shared_is_cancelled(shared) {
		sync.mutex_unlock(&shared.callback_mutex)
		response_destroy(&response)
		return
	}
	if shared.once {
		sync.atomic_store_explicit(&shared.cancelled, true, .Seq_Cst)
	}
	if callback, ok := shared.callback.?; ok {
		callback.call(callback.env, response)
		response = {}
	}
	dropped: Maybe(Callback)
	if shared_is_cancelled(shared) {
		dropped = shared.callback
		shared.callback = nil
	}
	sync.mutex_unlock(&shared.callback_mutex)
	if closure, ok := &dropped.?; ok {
		support.closure_destroy(closure)
	}
	response_destroy(&response)
}

// Whether the requester cancelled the request.
@(require_results)
responder_is_cancelled :: proc(self: ^Responder) -> bool {
	return shared_is_cancelled(self.shared)
}

// Runs `on_cancel` when the requester cancels the request, on the thread
// that cancels it, or now if it has. It replaces the one before. Takes
// ownership of `on_cancel`, which is discarded when the request ends without
// running it.
responder_on_cancel :: proc(self: ^Responder, on_cancel: support.Job) {
	sync.mutex_lock(&self.shared.on_cancel_mutex)
	previous := self.shared.on_cancel
	self.shared.on_cancel = on_cancel
	sync.mutex_unlock(&self.shared.on_cancel_mutex)
	support.job_discard(&previous)
	// The request may have been cancelled before `on_cancel` was there.
	if responder_is_cancelled(self) {
		hook := shared_take_on_cancel(self.shared)
		support.job_run(&hook)
	}
}
