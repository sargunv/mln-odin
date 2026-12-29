#+build linux, windows
#+build !linux:android
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

import "mln:support"
import "mln:sys/platform"

// What the transports on a system's HTTP library share: one thread that runs all
// transfers of a transport (`Transfer_Queue.run`), and what they send and follow.
//
// The first request starts the thread, which loads the library: without one, each
// request fails with what is missing. The thread is woken for a new request, for
// one that was dropped, whose transfer it ends at once, and for its own end.

// Whether the library makes HTTP requests with this system's own transport.
HAS_HTTP_TRANSPORT :: true

// How long a transfer may go without receiving data, or a connection may take,
// before it fails with a timeout: bounds a stalled connection or handshake
// without capping a slow download that still progresses.
@(private)
IDLE_TIMEOUT_SECONDS :: 30

@(private)
MAXIMUM_REDIRECTS :: 10

// How long destroying the transport waits for its thread, which only a callback,
// or a library that is slow to let go, can hold up.
@(private = "file")
STOP_TIMEOUT :: 1 * time.Second

// A request for the thread to start.
@(private)
Queued_Transfer :: struct {
	id:      u64,
	request: Transfer_Request, // Owned.
}

// What the transport, its thread and the cancel handlers of its requests share.
// Crosses threads.
@(private)
Transfer_Queue :: struct {
	using arc:  support.Arc,
	// The thread's work, until the transport is destroyed. It ends with
	// `transfer_queue_end`.
	run:        proc(self: ^Transfer_Queue),
	user_agent: string, // Owned.
	mutex:      sync.Mutex,
	changed:    sync.Cond, // Signalled when `ended` is set.
	queue:      [dynamic]Queued_Transfer, // guarded by mutex. Owned.
	// The ids of the dropped requests, whose transfers may have ended.
	cancelled:  [dynamic]u64, // guarded by mutex. Owned.
	next_id:    u64, // guarded by mutex
	// Wakes the thread, which sets it, with the mutex held; nil before it can wait
	// and after it ended.
	wake:       proc(waker: rawptr), // guarded by mutex
	waker:      rawptr, // guarded by mutex. The thread's.
	started:    bool, // guarded by mutex
	stopping:   bool, // guarded by mutex
	ended:      bool, // guarded by mutex. The thread takes no more requests.
	// Why no request can be made, "" while they can. Owned.
	problem:    string, // guarded by mutex
}

@(private = "file")
transfer_queue_destroy :: proc(self: ^Transfer_Queue) {
	delete(self.user_agent, self.allocator)
	delete(self.problem, self.allocator)
	for &queued in self.queue {
		transfer_request_destroy(&queued.request)
	}
	delete(self.queue)
	delete(self.cancelled)
}

// Wakes the thread. The caller holds `self.mutex`.
@(private = "file")
transfer_queue_wake :: proc(self: ^Transfer_Queue) {
	if self.wake != nil {
		self.wake(self.waker)
	}
}

// The transport. Destroying it ends its transfers, whose requests get no
// response, and waits up to `STOP_TIMEOUT` for its thread.
//
// Always behind an Arc, whose one count its interface,
// `&transport.http_transport`, shares. Crosses threads.
@(private = "file")
Threaded_Transport :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
	shared:         ^Transfer_Queue, // Strong.
	thread:         Join_Handle(struct {}), // guarded by shared.mutex. Owned.
}

@(private = "file", rodata)
threaded_transport_vtable := Http_Transport_VTable {
	start = threaded_transport_start,
}

// A transport whose thread runs `run`, and whose requests send `user_agent`, which
// it copies, by default: a strong reference to memory from
// `support.process_allocator()`, to release with `http_transport_release`.
@(private, require_results)
threaded_transport_create :: proc(user_agent: string, run: proc(shared: ^Transfer_Queue)) -> ^Http_Transport {
	allocator := support.process_allocator()
	self := support.arc_create(
		Threaded_Transport {
			shared = support.arc_create(
				Transfer_Queue {
					run = run,
					user_agent = strings.clone(user_agent, allocator),
					queue = make([dynamic]Queued_Transfer, allocator),
					cancelled = make([dynamic]u64, allocator),
				},
				transfer_queue_destroy,
				allocator,
			),
		},
		threaded_transport_destroy,
		allocator,
	)
	self.http_transport = {
		owner  = &self.arc,
		vtable = &threaded_transport_vtable,
	}
	return &self.http_transport
}

@(private = "file")
threaded_transport_destroy :: proc(self: ^Threaded_Transport) {
	shared := self.shared
	sync.mutex_lock(&shared.mutex)
	shared.stopping = true
	transfer_queue_wake(shared)
	// A callback of a response can release the last reference, on the thread
	// itself.
	own := join_handle_thread_id(&self.thread) == platform.thread_current_id()
	deadline := time.Duration(STOP_TIMEOUT)
	for shared.started && !shared.ended && !own {
		sync.cond_wait_with_timeout(&shared.changed, &shared.mutex, deadline) or_break
	}
	ended := shared.ended
	sync.mutex_unlock(&shared.mutex)
	if ended && !own {
		join_handle_join(self.thread)
	} else {
		join_handle_destroy(&self.thread)
	}
	support.arc_release(shared)
}

// `Http_Transport_VTable.start` of a `Threaded_Transport`. Takes ownership of
// `request`.
@(private = "file")
threaded_transport_start :: proc(http_transport: ^Http_Transport, request: Transfer_Request) {
	self := container_of(http_transport, Threaded_Transport, "http_transport")
	request := request
	if transfer_request_is_cancelled(&request) {
		transfer_request_destroy(&request)
		return
	}
	allocator := support.process_allocator()
	shared := self.shared

	Dropped :: struct {
		shared: ^Transfer_Queue, // Strong.
		id:     u64,
	}
	dropped := Dropped {
		shared = support.arc_clone(shared),
	}
	{
		sync.guard(&shared.mutex)
		dropped.id = shared.next_id
		shared.next_id += 1
	}
	// Set before the thread can finish the request. It can run at once.
	transfer_request_set_cancel_handler(&request, support.job_make(dropped, proc(dropped: ^Dropped) {
				shared := dropped.shared
				{
					sync.guard(&shared.mutex)
					if !shared.ended {
						append(&shared.cancelled, dropped.id)
						transfer_queue_wake(shared)
					}
				}
			}, proc(dropped: ^Dropped) {
				support.arc_release(dropped.shared)
			}, allocator))

	// The error of a request that no thread takes, in temp memory.
	problem: string
	{
		sync.guard(&shared.mutex)
		if !shared.started && shared.problem == "" {
			thread, err := spawn(
				"HTTPTransport",
				support.job_make(support.arc_clone(shared), proc(shared: ^^Transfer_Queue) {
						transfer_queue_run(shared^)
					}, proc(shared: ^^Transfer_Queue) {
						support.arc_release(shared^)
					}, allocator),
				allocator,
			)
			if err == platform.NO_ERROR {
				self.thread = thread
				shared.started = true
			} else {
				text := strings.builder_make(context.temp_allocator)
				strings.write_string(&text, "HTTP transport thread failed to start: ")
				support.write_rust_os_error(&text, i32(err))
				problem = strings.to_string(text)
			}
		}
		if problem == "" {
			problem = strings.clone(shared.problem, context.temp_allocator)
		}
		if problem == "" {
			append(&shared.queue, Queued_Transfer{dropped.id, request})
			request = {}
			transfer_queue_wake(shared)
		}
	}
	if problem != "" {
		transfer_request_finish(request, {err = resource_error_make(.Other, problem)}, allocator)
	}
}

// The thread, whose temp memory is of its own, as `Transfer_Queue.run` frees it:
// what a callback of a response runs gets it.
@(private = "file")
transfer_queue_run :: proc(self: ^Transfer_Queue) {
	context.allocator = support.process_allocator()
	temp: runtime.Arena
	defer runtime.arena_destroy(&temp)
	context.temp_allocator = runtime.arena_allocator(&temp)
	self.run(self)
}

// Has the transport call `wake(waker)` for what the thread is to take
// (`transfer_queue_take`), with `self.mutex` held, until `transfer_queue_end`.
@(private)
transfer_queue_set_waker :: proc(self: ^Transfer_Queue, wake: proc(waker: rawptr), waker: rawptr) {
	sync.guard(&self.mutex)
	self.wake, self.waker = wake, waker
}

// What the thread has to do now, in temp memory: the requests to start, which it
// then owns, and the ids of the dropped ones. The caller holds `self.mutex`.
@(private, require_results)
transfer_queue_take :: proc(self: ^Transfer_Queue) -> (requests: []Queued_Transfer, cancelled: []u64) {
	requests = slice.clone(self.queue[:], context.temp_allocator)
	clear(&self.queue)
	cancelled = slice.clone(self.cancelled[:], context.temp_allocator)
	clear(&self.cancelled)
	return
}

// The thread takes no more requests: those that it never took fail with `problem`,
// or end without a response if there is none.
@(private)
transfer_queue_refuse :: proc(self: ^Transfer_Queue, problem: string) {
	// They end without the lock: a callback that is dropped can use the transport.
	queue: [dynamic]Queued_Transfer
	{
		sync.guard(&self.mutex)
		self.wake, self.waker = nil, nil
		self.problem = strings.clone(problem if problem != "" else "The HTTP transport is stopping")
		queue = self.queue
		self.queue = {}
	}
	for &queued in queue {
		if problem != "" {
			transfer_request_finish(queued.request, {err = resource_error_make(.Other, problem)})
		} else {
			transfer_request_destroy(&queued.request)
		}
	}
	delete(queue)
}

// The thread is done, but for freeing its own memory.
@(private)
transfer_queue_end :: proc(self: ^Transfer_Queue) {
	sync.mutex_lock(&self.mutex)
	self.ended = true
	sync.mutex_unlock(&self.mutex)
	sync.cond_broadcast(&self.changed)
}

// Whether a library sends the header as it is, given its bytes: a line break would
// start another header.
@(private, require_results)
header_is_sendable :: proc(header: Http_Headers_Header) -> bool {
	for byte_ in transmute([]u8)header.name {
		if byte_ <= ' ' || byte_ >= 0x7F || byte_ == ':' || byte_ == ';' {
			return false
		}
	}
	for byte_ in transmute([]u8)header.value {
		if byte_ < ' ' && byte_ != '\t' || byte_ == 0x7F {
			return false
		}
	}
	return header.name != ""
}

// `url` with the bytes that a URL can't hold, spaces and what isn't ASCII,
// percent-encoded, in temp memory.
@(private, require_results)
sendable_url :: proc(url: string) -> cstring {
	encoded := strings.builder_make(0, len(url) + 1, context.temp_allocator)
	for byte_ in transmute([]u8)url {
		if byte_ <= ' ' || byte_ >= 0x7F {
			fmt.sbprintf(&encoded, "%%%2X", byte_)
		} else {
			strings.write_byte(&encoded, byte_)
		}
	}
	text, _ := strings.to_cstring(&encoded)
	return text
}

// Where a response from `url` redirects to, in temp memory; not ok when it doesn't.
@(private, require_results)
redirect_target :: proc(url: string, status: i64, headers: []Http_Headers_Header) -> (next: string, ok: bool) {
	switch status {
	case 301, 302, 303, 307, 308:
		for header in headers {
			if support.eq_ignore_ascii_case(header.name, "location") {
				return redirect_url(url, header.value, context.temp_allocator)
			}
		}
	}
	return
}
