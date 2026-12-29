package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// The requests run in the online core (`Online_Core`), which owns their state
// and runs the tasks of its queue (`Online_Queue`): an `Online_Request` per
// caller request, started by a deadline (the first request at once, then
// revalidation when a response that came fresh expires, or retries with
// backoff after errors), queued while `maximum_concurrent_requests` transfers
// are active (regular priority before low priority, and within a priority by
// the resource's `Request_Order`), and performed by the HTTP transport.
// `requests` is keyed by id, so it iterates in id order.
//
// Requests whose transfers would be the same, of one URL, byte range and
// validators, share one: a request due while that transfer is in flight, or
// waiting for room when it starts, joins it, and each request takes its
// response as its own. A shared transfer takes one place in the active set,
// and is cancelled when the last of its requests is.
//
// A request's attempt starts with the resource transform, when one is set:
// it gets the URL as requested, and its answer gives the URL and the
// headers of that attempt's transfer.
//
// The resource transform's answers and the transfers' responses come back
// to the core as tasks, from whichever thread posts them, numbered with a
// generation: an answer whose generation is no longer the one its request
// waits for, or a response to a transfer no longer in flight, is dropped,
// so a stale one can't end a transfer twice; they need the number because
// they may already be on their way when the core moves on. A deadline is a
// timed task of the core's own queue, which runs on the core's thread, so
// restarting or stopping a request's deadline, or cancelling the request,
// cancels that task instead.
//
// The core runs on a thread of its own.

// Free it with `online_request_destroy`.
@(private)
Online_Request :: struct {
	// What the request's transfer loads: the resource as requested, at the
	// URL of the attempt.
	resource:      Resource, // Owned.
	responder:     Responder, // Owned.
	// The generation of the transfer in flight that it waits for.
	transfer:      Maybe(u64),
	// The generation of the resource transform's answer it waits for.
	transforming:  Maybe(u64),
	// The task of the deadline that starts it again, while one runs.
	timer:         Maybe(Timed_Task),

	// amount and type of failures in a row since the request last succeeded.
	// This decides when it retries with nil meaning "succeded last".
	failure:       Maybe(Failure),

	// The URL as requested, while the resource transform's answer replaces
	// it in `resource` for an attempt.
	requested_url: Maybe(string), // Owned: from the resource's allocator.
	// The headers that the resource transform added to the attempt.
	headers:       Http_Headers, // Owned: they and their strings are from the resource's allocator.
}

// Ends the caller's request without a response. The timer names a task of the
// core's queue, which this leaves there.
@(private = "file")
online_request_destroy :: proc(self: ^Online_Request) {
	allocator := self.resource.allocator
	resource_destroy(&self.resource)
	responder_destroy(&self.responder)
	if url, ok := self.requested_url.?; ok {
		delete(url, allocator)
	}
	http_headers_destroy(&self.headers, allocator)
	self^ = {}
}

// A request's run of failures, the last of which failed for `reason`.
@(private = "file")
Failure :: struct {
	// How many requests in a row failed, never 0.
	count:       u32,
	reason:      Reason,
	// When the server asked the last failed request to retry.
	retry_after: Maybe(Timestamp),
}

// A transfer in flight, for the requests that wait for it. Free it with
// `transfer_destroy`.
@(private = "file")
Transfer :: struct {
	// Cancels the transfer when it is destroyed.
	_request: Request, // Owned.
	// The requests that wait for it, in the order they joined. Never
	// empty, and none of their resources change while they wait, so any
	// one of them says what the transfer sends.
	waiters:  [dynamic]u64, // Owned.
}

// Cancels the transfer.
@(private = "file")
transfer_destroy :: proc(self: ^Transfer) {
	request_destroy(&self._request)
	delete(self.waiters)
	self^ = {}
}

// Whether transfers of `a` and `b` would send the same, so that the
// requests can share one.
@(private = "file", require_results)
same_transfer :: proc(a, b: ^Online_Request) -> bool {
	format :: proc(resource: ^Resource) -> Maybe(Tile_Format) {
		tile, ok := resource.tile_data.?
		return tile.format if ok else nil
	}
	a_resource, b_resource := &a.resource, &b.resource
	a_prior, a_has_prior := a_resource.prior.?
	b_prior, b_has_prior := b_resource.prior.?
	return(
		a_resource.kind == b_resource.kind &&
		a_resource.url == b_resource.url &&
		a_resource.data_range == b_resource.data_range &&
		format(a_resource) == format(b_resource) &&
		a_has_prior == b_has_prior &&
		a_prior.etag == b_prior.etag &&
		a_prior.modified == b_prior.modified &&
		slice.equal(a.headers[:], b.headers[:]) \
	)
}

// What waiting requests start by, lowest first (`low_priority`, false before
// true, then `order_`): regular priority before low priority, then the
// resource's `Request_Order` as it is now.
@(private = "file", require_results)
start_key :: proc(priority: Resource_Priority, order: ^Request_Order) -> (low_priority: bool, order_: u32) {
	return priority == .Low, request_order_get(order)
}

// The requests waiting for room in the active set, in the order they started to
// wait. Free it with `pending_requests_destroy`.
@(private)
Pending_Requests :: [dynamic]Pending_Request

@(private)
pending_requests_destroy :: proc(self: ^Pending_Requests) {
	support.destroy_all(self[:], pending_request_destroy)
	delete(self^)
	self^ = nil
}

@(private)
Pending_Request :: struct {
	id:       u64,
	priority: Resource_Priority,
	order:    Request_Order, // Owned.
}

@(private = "file")
pending_request_destroy :: proc(self: ^Pending_Request) {
	request_order_destroy(&self.order)
	self^ = {}
}

// Where the request `id` waits.
@(private, require_results)
pending_requests_find :: proc(self: []Pending_Request, id: u64) -> (index: int, ok: bool) {
	for pending, at in self {
		if pending.id == id {
			return at, true
		}
	}
	return
}

@(private)
pending_requests_remove :: proc(self: ^Pending_Requests, id: u64) {
	if index, waits := pending_requests_find(self[:], id); waits {
		pending_request_destroy(&self[index])
		ordered_remove(self, index)
	}
}

// Takes a handle of its own to the resource's order.
@(private)
pending_requests_insert :: proc(self: ^Pending_Requests, id: u64, resource: ^Resource) {
	append(self, Pending_Request{id = id, priority = resource.priority, order = request_order_clone(&resource.order)})
}

// Removes the request to start next: the one with the lowest
// `start_key`, and of those the one that has waited longest; `ok` is false
// when none waits. A request's order may change while it waits, so every call
// reads them all.
@(private)
pending_requests_pop :: proc(self: ^Pending_Requests) -> (id: u64, ok: bool) {
	least := -1
	least_low: bool
	least_order: u32
	for &pending, i in self {
		low, order := start_key(pending.priority, &pending.order)
		if least < 0 || (!low && least_low) || (low == least_low && order < least_order) {
			least, least_low, least_order = i, low, order
		}
	}
	if least < 0 {
		return 0, false
	}
	id = self[least].id
	pending_request_destroy(&self[least])
	ordered_remove(self, least)
	return id, true
}

// When to request the resource again after a response: after an error,
// its retry's backoff; else when the data expires, if it came fresh. A
// response that came stale, as one without a freshness lifetime,
// isn't asked for again until it is requested anew.
@(private = "file", require_results)
online_request_update_interval :: proc(self: ^Online_Request, response: ^Response) -> Maybe(time.Duration) {
	now_ := now()
	if response_is_error(response) {
		failure, failed := self.failure.?
		if !failed {
			return nil
		}
		return error_retry_timeout(failure.reason, failure.count, failure.retry_after, now_)
	}
	expires, ok := response.caching.expires.?
	if !ok || expires <= now_ {
		return nil
	}
	return max(until(expires, now_), self.resource.minimum_update_interval)
}

// Whether a task that tells the core that the network is reachable again is on
// its way. The observer of the network's status shares it. Crosses threads.
@(private = "file")
Online_Core_Reachable :: struct {
	using arc:   support.Arc,
	atomic_bool: bool, // atomic
}

// The type of `Online_Core.clock`, which only the builds with the simulated
// network have.
when ODIN_TEST || FEATURE_BENCH {
	@(private = "file")
	Online_Core_Clock :: Simulated_Network_Clock // Strong; nil for none.
} else {
	@(private = "file")
	Online_Core_Clock :: struct {}
}

// The state of an `Online_File_Source`'s requests, which the tasks of its
// `Online_Queue` change on the thread that owns it. A movable value; free it
// with `online_core_destroy`.
@(private)
Online_Core :: struct {
	// For the transform's answers, the transfers' responses and the
	// deadlines.
	queue:                       Online_Queue, // Owned.
	// The lifetime of a request is:
	//
	// 1. Waiting for its deadline (revalidation or retry)
	// 2. Pending (waiting for room in the active set)
	// 3. Active (waiting for a transfer in flight, maybe shared)
	// 4. Back to #1
	//
	// Requests in any state are in `requests`. Requests in the pending
	// state are in `pending_requests`. The transfers of requests in the
	// active state are in `transfers`, by their generation: the active set.
	requests:                    mln_style.Sorted_Map(u64, Online_Request), // Owned.
	pending_requests:            Pending_Requests, // Owned.
	transfers:                   mln_style.Sorted_Map(u64, Transfer), // Owned.
	// The last generation handed out.
	generation:                  u64,
	online:                      bool,
	maximum_concurrent_requests: u32,
	transport:                   ^Http_Transport, // Strong.
	resource_transform:          Resource_Transform, // Strong; nil for none.
	network:                     ^Network_Status, // Strong.
	// A task that tells the core the network is reachable again is on its
	// way.
	reachable:                   ^Online_Core_Reachable, // Strong.
	// The clock that the deadlines go by, in place of the system's
	// (storage_simulated_network.odin).
	clock:                       Online_Core_Clock,
	// What the core allocates from: its containers, tasks and responses.
	allocator:                   runtime.Allocator,
}

// The queue of an `Online_Core`, whose tasks run in the order they were posted.
// It stops once its source is destroyed, and the queue's owner then closes it.
@(private)
Online_Queue :: Queue(Online_Core)

// Ends the requests without a response and cancels the transfers.
@(private)
online_core_destroy :: proc(self: ^Online_Core) {
	queue_destroy(&self.queue)
	mln_style.sorted_map_destroy(&self.requests)
	pending_requests_destroy(&self.pending_requests)
	mln_style.sorted_map_destroy(&self.transfers)
	http_transport_release(self.transport)
	support.arc_release(self.resource_transform)
	support.arc_release(self.network)
	support.arc_release(self.reachable)
	when ODIN_TEST || FEATURE_BENCH {
		support.arc_release(self.clock)
	}
	self^ = {}
}

@(private = "file")
online_core_next_generation :: proc(self: ^Online_Core) -> u64 {
	self.generation += 1
	return self.generation
}

// The resource transform's answer for request `id`, which it takes
// unless it no longer waits for answer `generation`. Takes ownership of
// `result.value` on every path; `result.err` is borrowed for the call.
@(private)
online_core_transformed :: proc(self: ^Online_Core, id, generation: u64, result: Transform_Result) {
	if req, ok := mln_style.sorted_map_get(&self.requests, id); ok && req.transforming == generation {
		online_core_set_transform_result(self, id, result)
	} else {
		value := result.value
		transformed_destroy(&value)
	}
}

// Transfer `generation`'s response, which goes to each request that
// waits for it, unless the transfer is no longer in flight. Starts the
// pending requests that the room it leaves allows.
@(private)
online_core_transferred :: proc(self: ^Online_Core, generation: u64, response: ^Response) {
	transfer, ok := mln_style.sorted_map_remove(&self.transfers, generation)
	if !ok {
		return
	}
	defer transfer_destroy(&transfer)
	for id in transfer.waiters {
		if req, waits := mln_style.sorted_map_get(&self.requests, id); waits {
			req.transfer = nil
			online_core_completed(self, id, response_clone(response, self.allocator))
		}
	}
	online_core_activate_pending_requests(self)
}

// Starts request `id` again: what its deadline's task does. Cancelling
// or replacing the request's deadline cancels that task, so it runs
// only for the deadline that the request waits for.
@(private)
online_core_deadline_passed :: proc(self: ^Online_Core, id: u64) {
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		return
	}
	req.timer = nil
	online_core_transform(self, id)
}

// Takes ownership of `resource` and `responder`.
@(private)
online_core_request :: proc(self: ^Online_Core, id: u64, resource: Resource, responder: Responder) {
	resource, responder := resource, responder
	// A request cancelled before this ran had its cancel run first,
	// which found nothing to cancel.
	if responder_is_cancelled(&responder) {
		resource_destroy(&resource)
		responder_destroy(&responder)
		return
	}
	old, _ := mln_style.sorted_map_insert(
		&self.requests,
		id,
		Online_Request{headers = make(Http_Headers, resource.allocator), resource = resource, responder = responder},
	)
	online_request_destroy(&old)
	online_core_activate(self, id)
}

// Starts an attempt of request `id`: with a resource transform, once
// it has answered with the attempt's URL and headers.
@(private = "file")
online_core_transform :: proc(self: ^Online_Core, id: u64) {
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		return
	}
	allocator := req.resource.allocator
	// Each attempt starts from the request as it came.
	if url, replaced := req.requested_url.?; replaced {
		delete(req.resource.url, allocator)
		req.resource.url = url
		req.requested_url = nil
	}
	http_headers_destroy(&req.headers, allocator)
	req.headers = make(Http_Headers, allocator)
	if self.resource_transform == nil {
		online_core_activate_or_queue_request(self, id)
		return
	}
	transform := support.arc_clone(self.resource_transform)
	defer support.arc_release(transform)
	generation := online_core_next_generation(self)
	req.transforming = generation
	// What the transform's answer posts.
	Answer_Captures :: struct {
		queue:          Online_Queue, // Owned.
		id, generation: u64,
		allocator:      runtime.Allocator,
	}
	Posted :: struct {
		id, generation: u64,
		result:         Transform_Result, // Owned.
		allocator:      runtime.Allocator,
	}
	captures := Answer_Captures{queue_clone(&self.queue), id, generation, self.allocator}
	finished := support.task_make(captures, proc(captures: ^Answer_Captures, result: Transform_Result) {
			posted := Posted {
				id         = captures.id,
				generation = captures.generation,
				result     = {result.value, resource_error_clone(result.err, captures.allocator)},
				allocator  = captures.allocator,
			}
			queue_post(&captures.queue, support.task_make(posted, proc(posted: ^Posted, core: ^Online_Core) {
						value := posted.result.value
						posted.result.value = {}
						online_core_transformed(core, posted.id, posted.generation, {value, posted.result.err})
					}, proc(posted: ^Posted) {
						transformed_destroy(&posted.result.value)
						resource_error_destroy(&posted.result.err, posted.allocator)
					}, captures.allocator))
		}, proc(captures: ^Answer_Captures) {
			queue_destroy(&captures.queue)
		}, self.allocator)
	transform.closure.call(transform.closure.env, req.resource.kind, req.resource.url, finished)
}

// Takes ownership of `result.value` on every path; `result.err` is borrowed
// for the call.
@(private = "file")
online_core_set_transform_result :: proc(self: ^Online_Core, id: u64, result: Transform_Result) {
	value := result.value
	defer transformed_destroy(&value)
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		return
	}
	req.transforming = nil
	// The network may have been forced offline while the transform
	// answered.
	if result.err == nil && online_core_waits_for_network(self, id) {
		return
	}
	if result.err != nil {
		online_core_completed(self, id, response_error(result.err, self.allocator))
		return
	}
	allocator := req.resource.allocator
	if url, has_url := value.url.?; has_url {
		req.requested_url = req.resource.url
		req.resource.url = strings.clone(url, allocator)
	}
	http_headers_destroy(&req.headers, allocator)
	req.headers = http_headers_clone(value.headers[:], allocator)
	online_core_activate_or_queue_request(self, id)
}

@(private)
online_core_cancel :: proc(self: ^Online_Core, id: u64) {
	pending_requests_remove(&self.pending_requests, id)
	req, ok := mln_style.sorted_map_remove(&self.requests, id)
	if !ok {
		return
	}
	defer online_request_destroy(&req)
	if timer, runs := req.timer.?; runs {
		queue_cancel(&self.queue, timer)
	}
	// The transfer goes on while another request waits for it.
	generation, waits := req.transfer.?
	if !waits {
		return
	}
	transfer, in_flight := mln_style.sorted_map_get(&self.transfers, generation)
	if !in_flight {
		return
	}
	// A request waits for a transfer once.
	if i, found := slice.linear_search(transfer.waiters[:], id); found {
		ordered_remove(&transfer.waiters, i)
	}
	if len(transfer.waiters) == 0 {
		last, _ := mln_style.sorted_map_remove(&self.transfers, generation)
		transfer_destroy(&last)
		online_core_activate_pending_requests(self)
	}
}

// Starts request `id`: it joins the transfer in flight that it shares,
// or starts its own if the active set has room, or waits for room.
@(private = "file")
online_core_activate_or_queue_request :: proc(self: ^Online_Core, id: u64) {
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		return
	}
	assert(req.transfer == nil)
	it := mln_style.sorted_map_iter(&self.transfers)
	for generation, transfer in mln_style.sorted_map_iter_next(&it) {
		if len(transfer.waiters) == 0 {
			continue
		}
		waiter, waits := mln_style.sorted_map_get(&self.requests, transfer.waiters[0])
		if waits && same_transfer(waiter, req) {
			append(&transfer.waiters, id)
			req.transfer = generation
			return
		}
	}
	if mln_style.sorted_map_len(&self.transfers) >= int(self.maximum_concurrent_requests) {
		pending_requests_insert(&self.pending_requests, id, &req.resource)
	} else {
		online_core_activate_request(self, id)
	}
}

// Starts request `id`'s transfer, which the pending requests that
// share it join.
@(private = "file")
online_core_activate_request :: proc(self: ^Online_Core, id: u64) {
	if !self.online {
		online_core_completed(
			self,
			id,
			response_error(resource_error_make(.Connection, "Online connectivity is disabled."), self.allocator),
		)
		return
	}
	generation := online_core_next_generation(self)
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		return
	}
	Captures :: struct {
		queue:      Online_Queue, // Owned.
		generation: u64,
		allocator:  runtime.Allocator,
	}
	Posted :: struct {
		generation: u64,
		response:   Response, // Owned.
	}
	captures := Captures{queue_clone(&self.queue), generation, self.allocator}
	request, responder := request_make(support.closure_create(captures, proc(env: rawptr, response: Response) {
				captures := (^Captures)(env)
				posted := Posted{captures.generation, response}
				queue_post(&captures.queue, support.task_make(posted, proc(posted: ^Posted, core: ^Online_Core) {
							online_core_transferred(core, posted.generation, &posted.response)
						}, proc(posted: ^Posted) {
							response_destroy(&posted.response)
						}, captures.allocator))
			}, proc(env: ^Captures) {
				queue_destroy(&env.queue)
			}, self.allocator), self.allocator)
	req.transfer = generation
	http_transport_start(
		self.transport,
		transfer_request_make(
			resource_clone(&req.resource, self.allocator),
			http_headers_clone(req.headers[:], self.allocator),
			responder,
			self.allocator,
		),
	)
	waiters := make([dynamic]u64, self.allocator)
	append(&waiters, id)
	for i := 0; i < len(self.pending_requests); {
		pending := &self.pending_requests[i]
		other, waits := mln_style.sorted_map_get(&self.requests, pending.id)
		if !waits || !same_transfer(other, req) {
			i += 1
			continue
		}
		other.transfer = generation
		append(&waiters, pending.id)
		pending_request_destroy(pending)
		ordered_remove(&self.pending_requests, i)
	}
	mln_style.sorted_map_insert(&self.transfers, generation, Transfer{request, waiters})
}

// Starts pending requests while the active set has room.
@(private = "file")
online_core_activate_pending_requests :: proc(self: ^Online_Core) {
	for mln_style.sorted_map_len(&self.transfers) < int(self.maximum_concurrent_requests) {
		id := pending_requests_pop(&self.pending_requests) or_break
		if mln_style.sorted_map_contains_key(&self.requests, id) {
			online_core_activate_request(self, id)
		}
	}
}

@(private)
online_core_network_is_reachable_again :: proc(self: ^Online_Core) {
	ids := slice.clone(mln_style.sorted_map_keys(&self.requests), context.temp_allocator)
	// Notify the requests in the order they would start in: by `start_key`,
	// whose two parts make one number that orders as they do.
	mln_style.sort_by_key(
		ids,
		proc(id: ^u64, self: ^Online_Core) -> u64 {
			req, ok := mln_style.sorted_map_get(&self.requests, id^)
			assert(ok) // `ids` are the keys of `requests`.
			low, order := start_key(req.resource.priority, &req.resource.order)
			return u64(low) << 32 | u64(order)
		},
		self,
	)
	for id in ids {
		// We need all requests to fail at least once before we are
		// going to start retrying them, and we only immediately restart
		// request that failed due to connection issues.
		req, ok := mln_style.sorted_map_get(&self.requests, id)
		if !ok {
			continue
		}
		if failure, failed := req.failure.?; failed && failure.reason == .Connection {
			online_core_schedule(self, id, time.Duration(0))
		}
	}
}

// Whether the network is forced offline, so that request `id` starts
// again once the network is back. A requester that shows no copy of the
// resource hears at once that it failed to connect; one that does keeps
// it meanwhile.
@(private = "file")
online_core_waits_for_network :: proc(self: ^Online_Core, id: u64) -> bool {
	if network_status_get(self.network) != .Offline {
		return false
	}
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		return true
	}
	req.failure = Failure{1, .Connection, nil}
	prior, has_prior := req.resource.prior.?
	has_copy :=
		has_prior &&
		prior.withheld == nil &&
		(prior.caching.expires != nil || prior.etag != nil || prior.modified != nil)
	if !has_copy {
		responder_send(
			&req.responder,
			response_error(resource_error_make(.Connection, "Online connectivity is disabled."), self.allocator),
		)
	}
	return true
}

@(private = "file")
online_core_activate :: proc(self: ^Online_Core, id: u64) {
	if online_core_waits_for_network(self, id) {
		return
	}
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		return
	}
	// A copy that is still fresh is revalidated once it expires, and not
	// before the resource's minimum update interval; anything else at once.
	timeout: time.Duration
	prior, _ := req.resource.prior.?
	if expires, has_expires := prior.caching.expires.?; has_expires {
		timeout = max(until(expires, now()), req.resource.minimum_update_interval)
	}
	online_core_schedule(self, id, timeout)
}

// Requests the resource again after `timeout`, or never for nil.
@(private = "file")
online_core_schedule :: proc(self: ^Online_Core, id: u64, timeout: Maybe(time.Duration)) {
	// The time that deadlines go by.
	now_: time.Tick
	when ODIN_TEST || FEATURE_BENCH {
		if self.clock != nil {
			now_ = self.clock.closure.call(self.clock.closure.env)
		} else {
			now_ = mln_style.clock_now(nil)
		}
	} else {
		now_ = mln_style.clock_now(nil)
	}
	_, pending := pending_requests_find(self.pending_requests[:], id)
	offline := network_status_get(self.network) == .Offline
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		return
	}
	if req.transforming != nil || pending || req.transfer != nil {
		// There's already a request in progress; don't start another one.
		return
	}

	wait, has_timeout := timeout.?
	if !has_timeout {
		return
	}

	if timer, runs := req.timer.?; runs {
		req.timer = nil
		queue_cancel(&self.queue, timer)
	}

	// Emulate a Connection error when the Offline mode is forced, and
	// don't retry: the request will get re-triggered when the
	// `Network_Status` is set back to Online.
	if offline {
		req.failure = Failure{1, .Connection, nil}
		return
	}

	// A deadline past what a `time.Tick` can hold never comes.
	if due, overflow := intrinsics.overflow_add(now_._nsec, i64(wait)); !overflow {
		req.timer = queue_post_at(&self.queue, {due}, support.task_make(id, proc(id: ^u64, core: ^Online_Core) {
					online_core_deadline_passed(core, id^)
				}, self.allocator))
	}
}

// Takes ownership of `response`.
@(private = "file")
online_core_completed :: proc(self: ^Online_Core, id: u64, response: Response) {
	response := response
	req, ok := mln_style.sorted_map_get(&self.requests, id)
	if !ok {
		response_destroy(&response)
		return
	}
	if error := response_error_ref(&response); error != nil {
		if error.reason == .Not_Found {
			support.log_event(
				.Error,
				LOG_TARGET_GENERAL,
				"The resource wasn't found",
				{"url", sanitize_url(req.resource.url)},
			)
		}
		count := u32(1)
		if failure, failed := req.failure.?; failed {
			count = intrinsics.saturating_add(failure.count, 1)
		}
		req.failure = Failure{count, error.reason, error.retry_after}
	} else {
		req.failure = nil
	}
	// After an error, the request retries, even while the requester
	// shows a stale copy.
	interval := online_request_update_interval(req, &response)

	prior, _ := &req.resource.prior.?
	response = merge_not_modified_validators(prior, response, self.allocator)
	if !response_is_error(&response) {
		// The next revalidation is of this copy.
		copy_ := prior_from_response(&response, self.allocator)
		prior_destroy(prior)
		req.resource.prior = copy_
	}

	online_core_schedule(self, id, interval)

	if waiting, waits := mln_style.sorted_map_get(&self.requests, id); waits {
		responder_send(&waiting.responder, response)
	} else {
		response_destroy(&response)
	}
}

// The type of `Online_File_Source.maximum_concurrent_requests`, which only
// this package's tests have.
when ODIN_TEST {
	@(private = "file")
	Online_File_Source_Maximum_Concurrent_Requests :: u32
} else {
	@(private = "file")
	Online_File_Source_Maximum_Concurrent_Requests :: struct {}
}

// The type of `Online_File_Source.driven`, which only the builds with the
// simulated network have.
when ODIN_TEST || FEATURE_BENCH {
	@(private = "file")
	Online_File_Source_Driven :: bool
} else {
	@(private = "file")
	Online_File_Source_Driven :: struct {}
}

// The `Network` file source: HTTP(S) requests, revalidated when they
// expire and retried with a backoff after errors, with a bounded number of
// transfers in flight. Requests that would send the same transfer at once
// share it. Its requests follow the `Network_Status` it was made with.
//
// Its requests run on a thread of its own, which its last release or
// `online_file_source_shut_down` waits for, unless it runs on that thread. When
// that thread can't start, the source logs why and fails each request.
//
// Always behind an Arc, as its constructors return it, whose one count its
// interface, `&online.file_source`, shares. What its requests need later is
// from `arc.allocator`, on any thread. Crosses threads.
Online_File_Source :: struct {
	using arc:                   support.Arc,
	file_source:                 File_Source,
	maximum_concurrent_requests: Online_File_Source_Maximum_Concurrent_Requests, // atomic
	// The id of the next request.
	next_request_id:             u64, // atomic
	queue:                       Online_Queue, // Owned.
	_reachability:               Subscription, // Owned.
	thread_mutex:                sync.Mutex,
	// The thread that runs the core, until the source shuts down.
	thread:                      Maybe(Join_Handle(struct {})), // guarded by thread_mutex. Owned.
	// The caller runs the core, rather than a thread
	// (storage_simulated_network.odin).
	driven:                      Online_File_Source_Driven,
}

// Checks that `value` is a non-empty HTTP `User-Agent` header value made
// of printable ASCII or horizontal tabs. nil is success.
@(require_results)
online_file_source_validate_user_agent :: proc(value: string) -> mln_style.Error {
	return validate_user_agent(value)
}

// A source whose requests run on a thread of its own and follow `network`.
// Takes ownership of `network`, one strong reference. Returns a strong
// reference to memory from `allocator`; release it with `support.arc_release`.
@(require_results)
online_file_source_create :: proc(network: ^Network_Status, allocator := context.allocator) -> ^Online_File_Source {
	return online_file_source_spawn(network, support.task_from_proc(proc(transport: ^^Http_Transport) {
			transport^ = default_transport(USER_AGENT)
		}), allocator)
}

// A source like `online_file_source_create` whose requests send `user_agent`
// by default unless the resource transform's headers override it. Takes
// ownership of `network` on every path; copies `user_agent`.
//
// Fails with `mln_style.Error_Kind.Invalid_Argument` when `user_agent` isn't a
// valid HTTP `User-Agent` header value.
@(require_results)
online_file_source_with_user_agent :: proc(
	network: ^Network_Status,
	user_agent: string,
	allocator := context.allocator,
) -> (
	source: ^Online_File_Source,
	err: mln_style.Error,
) {
	if err = online_file_source_validate_user_agent(user_agent); err != nil {
		support.arc_release(network)
		return nil, err
	}
	Captures :: struct {
		user_agent: string, // Owned.
		allocator:  runtime.Allocator,
	}
	captures := Captures{strings.clone(user_agent, allocator), allocator}
	return online_file_source_spawn(
			network,
			support.task_make(captures, proc(captures: ^Captures, transport: ^^Http_Transport) {
					transport^ = default_transport(captures.user_agent)
				}, proc(captures: ^Captures) {
					delete(captures.user_agent, captures.allocator)
				}, allocator),
			allocator,
		),
		nil
}

// Takes ownership of `network`, one strong reference, and of `make_transport`,
// which runs on the source's thread and writes a strong reference.
@(private = "file", require_results)
online_file_source_spawn :: proc(
	network: ^Network_Status,
	make_transport: support.Task(^^Http_Transport),
	allocator := context.allocator,
) -> ^Online_File_Source {
	source, core := online_file_source_with_core_transport(network, make_transport, allocator)
	Captures :: struct {
		queue: Online_Queue, // Owned.
		core:  support.Task(^Online_Core), // Owned.
	}
	// The core, and its HTTP client, are made on the thread.
	work := support.job_make(Captures{queue_clone(&source.queue), core}, proc(captures: ^Captures) {
			core: Online_Core
			support.task_run(&captures.core, &core)
			queue_run_until_closed(&captures.queue, &core)
			online_core_destroy(&core)
		}, proc(captures: ^Captures) {
			support.task_discard(&captures.core)
			queue_destroy(&captures.queue)
		}, allocator)
	thread, err := spawn("OnlineFileSource", work, allocator)
	if err == platform.NO_ERROR {
		sync.guard(&source.thread_mutex)
		source.thread = thread
	} else {
		queue_close(&source.queue)
		error := strings.builder_make(context.temp_allocator)
		support.write_rust_os_error(&error, i32(err))
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"The online file source's thread didn't start",
			{"error", strings.to_string(error)},
		)
	}
	return source
}

// The source, a strong reference, and `core`, what makes its core with
// `make_transport`: run it once, on the thread that then owns the core, or
// discard it. Takes ownership of `network`, one strong reference, and of
// `make_transport`, which writes one.
@(private, require_results)
online_file_source_with_core_transport :: proc(
	network: ^Network_Status,
	make_transport: support.Task(^^Http_Transport),
	allocator := context.allocator,
) -> (
	source: ^Online_File_Source,
	core: support.Task(^Online_Core),
) {
	queue_ := queue_make(Online_Core, allocator)
	reachable := support.arc_create(Online_Core_Reachable{}, allocator)
	Reachability :: struct {
		queue:     Online_Queue, // Owned.
		reachable: ^Online_Core_Reachable, // Strong.
		allocator: runtime.Allocator,
	}
	reachability := network_status_subscribe(
		network,
		support.arc_closure_create(
			Reachability{queue_clone(&queue_), support.arc_clone(reachable), allocator},
			proc(env: rawptr) {
				captures := (^Reachability)(env)
				if !sync.atomic_exchange_explicit(&captures.reachable.atomic_bool, true, .Seq_Cst) {
					queue_post(&captures.queue, support.task_from_proc(proc(core: ^Online_Core) {
							sync.atomic_store_explicit(&core.reachable.atomic_bool, false, .Seq_Cst)
							online_core_network_is_reachable_again(core)
						}))
				}
			},
			proc(captures: ^Reachability) {
				queue_destroy(&captures.queue)
				support.arc_release(captures.reachable)
			},
			allocator,
		),
	)
	Captures :: struct {
		queue:          Online_Queue, // Owned.
		make_transport: support.Task(^^Http_Transport), // Owned.
		network:        ^Network_Status, // Strong.
		reachable:      ^Online_Core_Reachable, // Strong.
		allocator:      runtime.Allocator,
	}
	captures := Captures{queue_clone(&queue_), make_transport, network, reachable, allocator}
	core = support.task_make(captures, proc(captures: ^Captures, core: ^Online_Core) {
			transport: ^Http_Transport
			support.task_run(&captures.make_transport, &transport)
			core^ = {
				queue                       = captures.queue,
				requests                    = mln_style.sorted_map_make(
					u64,
					Online_Request,
					nil,
					online_request_destroy,
					nil,
					captures.allocator,
				),
				pending_requests            = make(Pending_Requests, captures.allocator),
				transfers                   = mln_style.sorted_map_make(
					u64,
					Transfer,
					nil,
					transfer_destroy,
					nil,
					captures.allocator,
				),
				online                      = true,
				maximum_concurrent_requests = DEFAULT_MAXIMUM_CONCURRENT_REQUESTS,
				transport                   = transport,
				network                     = captures.network,
				reachable                   = captures.reachable,
				allocator                   = captures.allocator,
			}
			captures^ = {}
		}, proc(captures: ^Captures) {
			queue_destroy(&captures.queue)
			support.task_discard(&captures.make_transport)
			support.arc_release(captures.network)
			support.arc_release(captures.reachable)
		}, allocator)
	source = support.arc_create(
		Online_File_Source{next_request_id = 1, queue = queue_, _reachability = reachability},
		online_file_source_destroy,
		allocator,
	)
	when ODIN_TEST {
		sync.atomic_store_explicit(&source.maximum_concurrent_requests, DEFAULT_MAXIMUM_CONCURRENT_REQUESTS, .Relaxed)
	}
	source.file_source = {
		owner  = &source.arc,
		vtable = &online_file_source_vtable,
	}
	return source, core
}

when ODIN_OS == .JS {
	// A source, a strong reference, whose requests follow `network` and run in
	// the returned core, with the returned queue, which the caller runs on this
	// thread with `queue_run_for` until `queue_is_stopped`, then closes; it frees
	// both. The queue's waker tells the caller when it has tasks, and
	// `queue_next_deadline` when a retry or a revalidation is due. Takes
	// ownership of `network`, one strong reference.
	@(private, require_results)
	online_file_source_local :: proc(
		network: ^Network_Status,
		allocator := context.allocator,
	) -> (
		source: ^Online_File_Source,
		queue_: Online_Queue,
		core: Online_Core,
	) {
		make_core: support.Task(^Online_Core)
		source, make_core = online_file_source_with_core_transport(
			network,
			support.task_from_proc(proc(transport: ^^Http_Transport) {
					transport^ = default_transport(USER_AGENT)
				}),
			allocator,
		)
		support.task_run(&make_core, &core)
		return source, queue_clone(&source.queue), core
	}
}

when ODIN_TEST || FEATURE_BENCH {
	// A source, a strong reference, whose core the caller runs on its own
	// thread, with the returned queue, whose transfers go to `transport` and
	// whose deadlines go by `clock` (storage_simulated_network.odin). The
	// caller closes the queue once it runs the core no more, and frees both.
	// Takes ownership of `network`, `transport` and `clock`, one strong
	// reference each.
	@(private, require_results)
	online_file_source_driven :: proc(
		network: ^Network_Status,
		transport: ^Http_Transport,
		clock: Simulated_Network_Clock,
		allocator := context.allocator,
	) -> (
		source: ^Online_File_Source,
		queue_: Online_Queue,
		core: Online_Core,
	) {
		make_core: support.Task(^Online_Core)
		source, make_core = online_file_source_with_core_transport(
			network,
			support.task_make(transport, proc(transport: ^^Http_Transport, made: ^^Http_Transport) {
					made^ = transport^
					transport^ = nil
				}, proc(transport: ^^Http_Transport) {
					http_transport_release(transport^)
				}, allocator),
			allocator,
		)
		source.driven = true
		support.task_run(&make_core, &core)
		core.clock = clock
		return source, queue_clone(&source.queue), core
	}
}

when ODIN_TEST {
	// Sets the most transfers in flight at once.
	@(private)
	online_file_source_set_maximum_concurrent_requests :: proc(self: ^Online_File_Source, maximum: u32) {
		sync.atomic_store_explicit(&self.maximum_concurrent_requests, maximum, .Relaxed)
		queue_post(&self.queue, support.task_make(maximum, proc(maximum: ^u32, core: ^Online_Core) {
					core.maximum_concurrent_requests = maximum^
				}, self.arc.allocator))
	}
}

// Changes requests before each attempt to load them, or stops changing
// them for nil. Takes ownership of `transform`, one strong reference.
online_file_source_set_resource_transform :: proc(self: ^Online_File_Source, transform: Resource_Transform) {
	queue_post(
		&self.queue,
		support.task_make(
			transform,
			proc(transform: ^Resource_Transform, core: ^Online_Core) {
				// The old one goes with the task.
				core.resource_transform, transform^ = transform^, core.resource_transform
			},
			proc(transform: ^Resource_Transform) {
				support.arc_release(transform^)
			},
			self.arc.allocator,
		),
	)
}

// Whether a thread, or the caller, runs the source's core.
@(private = "file", require_results)
online_file_source_is_running :: proc(self: ^Online_File_Source) -> bool {
	if queue_is_closed(&self.queue) {
		return false
	}
	when ODIN_TEST || FEATURE_BENCH {
		if self.driven {
			return true
		}
	}
	when ODIN_OS == .JS {
		// The page's one thread runs it (`online_file_source_local`).
		return true
	} else {
		sync.guard(&self.thread_mutex)
		return self.thread != nil
	}
}

// Stops the source, as its last release does, for an owner that must know its
// thread has ended although the source may be held elsewhere. The first call
// waits for that thread, unless it runs on it; a later call returns at once, so
// one owner shuts it down. Requests in flight end without a response, and later
// ones fail as when the thread didn't start.
online_file_source_shut_down :: proc(self: ^Online_File_Source) {
	queue_stop(&self.queue)
	// Released before the join, as the thread may load from this
	// source meanwhile.
	sync.mutex_lock(&self.thread_mutex)
	thread, ok := self.thread.?
	self.thread = nil
	sync.mutex_unlock(&self.thread_mutex)
	if !ok {
		return
	}
	if join_handle_thread_id(&thread) != platform.thread_current_id() {
		join_handle_join(thread)
	} else {
		join_handle_destroy(&thread)
	}
}

// Shuts the source down first.
online_file_source_destroy :: proc(self: ^Online_File_Source) {
	if self.queue.inner == nil {
		return
	}
	online_file_source_shut_down(self)
	queue_destroy(&self.queue)
	network_status_subscription_destroy(&self._reachability)
}

@(private = "file", rodata)
online_file_source_vtable := File_Source_VTable {
	load        = online_file_source_load,
	can_request = online_file_source_can_request,
}

// `File_Source_VTable.load` of an `Online_File_Source`. Takes ownership of
// `responder`.
@(private = "file")
online_file_source_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
	self := container_of(file_source, Online_File_Source, "file_source")
	responder := responder
	allocator := self.arc.allocator
	if !online_file_source_is_running(self) {
		responder_send(
			&responder,
			response_error(resource_error_make(.Other, "The online file source's thread isn't running."), allocator),
		)
		responder_destroy(&responder)
		return
	}
	id := sync.atomic_add_explicit(&self.next_request_id, 1, .Relaxed)
	Cancel :: struct {
		queue:     Online_Queue, // Owned.
		id:        u64,
		allocator: runtime.Allocator,
	}
	cancel := Cancel{queue_clone(&self.queue), id, allocator}
	responder_on_cancel(&responder, support.job_make(cancel, proc(cancel: ^Cancel) {
				queue_post(&cancel.queue, support.task_make(cancel.id, proc(id: ^u64, core: ^Online_Core) {
							online_core_cancel(core, id^)
						}, cancel.allocator))
			}, proc(cancel: ^Cancel) {
				queue_destroy(&cancel.queue)
			}, allocator))
	Asked :: struct {
		id:        u64,
		resource:  Resource, // Owned.
		responder: Responder, // Owned.
	}
	asked := Asked{id, resource_clone(resource, allocator), responder}
	queue_post(&self.queue, support.task_make(asked, proc(asked: ^Asked, core: ^Online_Core) {
				resource, responder := asked.resource, asked.responder
				asked.resource, asked.responder = {}, {}
				online_core_request(core, asked.id, resource, responder)
			}, proc(asked: ^Asked) {
				resource_destroy(&asked.resource)
				responder_destroy(&asked.responder)
			}, allocator))
}

// `File_Source_VTable.can_request` of an `Online_File_Source`.
@(private = "file")
online_file_source_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
	return(
		loading_method_allows_network(resource.loading_method) &&
		!strings.has_prefix(resource.url, ASSET_PROTOCOL) &&
		!strings.has_prefix(resource.url, FILE_PROTOCOL) \
	)
}
