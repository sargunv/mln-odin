#+build linux:android
package mln_engine

import "core:container/queue"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"

import "base:runtime"
import "mln:support"
import "mln:sys/platform"

// A pool of worker threads for an HTTP transport whose transfers block.

// How long shutting down a `Blocking_Http_Pool` waits for its workers.
// Interrupting active transfers ends reads, writes and TLS handshakes at once,
// so only an uninterruptible name lookup or TCP connect lasts longer: a second
// covers a lookup or connect that is merely slow without holding up runtime
// teardown for an OS connect timeout.
@(private = "file")
STOP_TIMEOUT :: 1 * time.Second

// What a worker does with a request, which it takes ownership of. It runs on
// several threads at once.
@(private)
Blocking_Http_Handler :: ^support.Arc_Closure(proc(env: rawptr, request: Transfer_Request))

// What the pool and its workers share. Crosses threads.
@(private = "file")
Pool_State :: struct {
	using arc: support.Arc,
	handler:   Blocking_Http_Handler, // Strong.
	mutex:     sync.Mutex,
	wake:      sync.Cond, // Signalled for a request in `requests`, and for `closed`.
	changed:   sync.Cond, // Signalled when `running` reaches 0.
	requests:  queue.Queue(Transfer_Request), // guarded by mutex. Owned.
	workers:   int, // guarded by mutex. Those started that take requests.
	idle:      int, // guarded by mutex. Those that wait for a request.
	running:   int, // guarded by mutex. Those whose thread hasn't ended.
	closed:    bool, // guarded by mutex
}

@(private = "file")
pool_state_destroy :: proc(self: ^Pool_State) {
	for queue.len(self.requests) > 0 {
		request := queue.pop_front(&self.requests)
		transfer_request_destroy(&request)
	}
	queue.destroy(&self.requests)
	support.arc_release(self.handler)
}

// Demand-grown worker pool for blocking HTTP transports. Spawns worker threads
// lazily only when queued work exceeds idle workers, up to `max_workers`.
// Free it with `blocking_http_pool_destroy`. Crosses threads.
@(private)
Blocking_Http_Pool :: struct {
	state:       ^Pool_State, // Strong.
	threads:     [dynamic]Join_Handle(struct {}), // guarded by state.mutex. Owned.
	max_workers: int,
}

// Takes ownership of `handler`, one strong reference. Allocates from
// `support.process_allocator()`, as its workers do.
@(private, require_results)
blocking_http_pool_make :: proc(max_workers: int, handler: Blocking_Http_Handler) -> Blocking_Http_Pool {
	allocator := support.process_allocator()
	state := support.arc_create(Pool_State{handler = handler}, pool_state_destroy, allocator)
	queue.init(&state.requests, allocator = allocator)
	return {
		state = state,
		threads = make([dynamic]Join_Handle(struct {}), allocator),
		max_workers = max(max_workers, 1),
	}
}

// Queues `request`, which it takes ownership of, for the workers.
@(private)
blocking_http_pool_start :: proc(self: ^Blocking_Http_Pool, request: Transfer_Request) {
	request := request
	if transfer_request_is_cancelled(&request) {
		transfer_request_destroy(&request)
		return
	}
	state := self.state
	index := 0
	spawns, closed: bool
	{
		sync.guard(&state.mutex)
		closed = state.closed
		if !closed {
			queue.push_back(&state.requests, request)
			spawns = state.idle < queue.len(state.requests) && state.workers < self.max_workers
			if spawns {
				index = state.workers
				state.workers += 1
				state.running += 1
			}
			sync.cond_signal(&state.wake)
		}
	}
	if closed {
		transfer_request_destroy(&request)
		return
	}
	if !spawns {
		return
	}

	allocator := support.process_allocator()
	thread, err := spawn(
		fmt.tprintf("HTTPTransport %d", index),
		support.job_make(support.arc_clone(state), proc(state: ^^Pool_State) {
				pool_worker(state^)
			}, proc(state: ^^Pool_State) {
				support.arc_release(state^)
			}, allocator),
		allocator,
	)
	if err == platform.NO_ERROR {
		sync.guard(&state.mutex)
		append(&self.threads, thread)
		return
	}
	text := strings.builder_make(context.temp_allocator)
	support.write_rust_os_error(&text, i32(err))
	message := strings.to_string(text)
	support.log_event(
		.Error,
		LOG_TARGET_HTTP_REQUEST,
		"HTTP transport worker thread failed to start",
		{"error", message},
	)
	// Every queued transfer ends when no workers remain to run them, outside the
	// lock.
	failed := make([dynamic]Transfer_Request, context.temp_allocator)
	{
		sync.guard(&state.mutex)
		state.workers -= 1
		state.running -= 1
		for state.workers == 0 && queue.len(state.requests) > 0 {
			append(&failed, queue.pop_front(&state.requests))
		}
	}
	for request in failed {
		error_message := fmt.tprintf("HTTP transport worker failed to start: %s", message)
		transfer_request_finish(request, {err = resource_error_make(.Other, error_message)}, allocator)
	}
}

// Stops the pool: drops the requests that wait and waits up to `STOP_TIMEOUT` for
// the workers to finish theirs.
@(private)
blocking_http_pool_destroy :: proc(self: ^Blocking_Http_Pool) {
	state := self.state
	requests: queue.Queue(Transfer_Request)
	{
		sync.guard(&state.mutex)
		state.closed = true
		requests, state.requests = state.requests, {}
	}
	// The requests end outside the lock: their callbacks can use the transport.
	for queue.len(requests) > 0 {
		request := queue.pop_front(&requests)
		transfer_request_destroy(&request)
	}
	queue.destroy(&requests)
	sync.cond_broadcast(&state.wake)

	// The callback of a response can release the last reference, on a worker.
	own := false
	for &thread in self.threads {
		own ||= join_handle_thread_id(&thread) == platform.thread_current_id()
	}
	ended: bool
	{
		sync.guard(&state.mutex)
		for state.running > 0 && !own {
			sync.cond_wait_with_timeout(&state.changed, &state.mutex, STOP_TIMEOUT) or_break
		}
		ended = state.running == 0
	}
	for &thread in self.threads {
		if ended {
			join_handle_join(thread)
		} else {
			join_handle_destroy(&thread)
		}
	}
	delete(self.threads)
	support.arc_release(state)
	self^ = {}
}

when ODIN_TEST {
	@(private, require_results)
	blocking_http_pool_worker_count :: proc(self: ^Blocking_Http_Pool) -> int {
		sync.guard(&self.state.mutex)
		return self.state.workers
	}
}

// A worker thread: handles requests until the pool closes.
@(private = "file")
pool_worker :: proc(state: ^Pool_State) {
	context.allocator = support.process_allocator()
	// Of its own, as it is freed after each request: what a callback runs gets it.
	temp: runtime.Arena
	defer runtime.arena_destroy(&temp)
	context.temp_allocator = runtime.arena_allocator(&temp)
	for {
		request := pool_state_next(state) or_break
		if transfer_request_is_cancelled(&request) {
			transfer_request_destroy(&request)
		} else {
			state.handler.closure.call(state.handler.closure.env, request)
		}
		free_all(context.temp_allocator)
	}
	sync.guard(&state.mutex)
	state.workers -= 1
	state.running -= 1
	if state.running == 0 {
		sync.cond_broadcast(&state.changed)
	}
}

// The next request, which the caller owns, once there is one; not ok when the
// pool closed.
@(private = "file", require_results)
pool_state_next :: proc(state: ^Pool_State) -> (request: Transfer_Request, ok: bool) {
	sync.guard(&state.mutex)
	for {
		if state.closed {
			return {}, false
		}
		if queue.len(state.requests) > 0 {
			return queue.pop_front(&state.requests), true
		}
		state.idle += 1
		sync.cond_wait(&state.wake, &state.mutex)
		state.idle -= 1
	}
}
