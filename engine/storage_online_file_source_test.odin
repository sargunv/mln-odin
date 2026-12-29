#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// Keeps each transfer in flight, unanswered.
Unanswered :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
	mutex:          sync.Mutex,
	requests:       [dynamic]Transfer_Request, // guarded by mutex. Owned.
}

@(rodata)
unanswered_vtable := Http_Transport_VTable {
	start = unanswered_start,
}

// One strong reference to the interface.
unanswered_create :: proc() -> ^Http_Transport {
	self := support.arc_create(Unanswered{requests = make([dynamic]Transfer_Request)}, unanswered_destroy)
	self.http_transport = {
		owner  = &self.arc,
		vtable = &unanswered_vtable,
	}
	return &self.http_transport
}

unanswered_destroy :: proc(self: ^Unanswered) {
	support.destroy_list(&self.requests, transfer_request_destroy)
}

unanswered_start :: proc(http_transport: ^Http_Transport, request_: Transfer_Request) {
	self := container_of(http_transport, Unanswered, "http_transport")
	sync.guard(&self.mutex)
	append(&self.requests, request_)
}

// A core that no thread runs, whose tasks the test runs or calls itself, whose
// transfers stay in flight, and the source whose last release ends it.
core :: proc(maximum: u32) -> (source: ^Online_File_Source, core_: Online_Core) {
	make_core: support.Task(^Online_Core)
	source, make_core = online_file_source_with_core_transport(
		support.arc_create(network_status_make(), network_status_destroy),
		support.task_from_proc(proc(transport: ^^Http_Transport) {
				transport^ = unanswered_create()
			}),
	)
	support.task_run(&make_core, &core_)
	core_.maximum_concurrent_requests = maximum
	return source, core_
}

// The URL of `path` on a server that never answers. In temp memory.
url :: proc(path: string) -> string {
	return fmt.tprintf("http://example.invalid%s", path)
}

// A callback that ignores its answers.
IGNORE :: Callback {
	call = proc(env: rawptr, response: Response) {
		response := response
		response_destroy(&response)
	},
}

request :: proc(core_: ^Online_Core, id: u64, url_: string) -> Request {
	request_, responder := request_make(IGNORE)
	online_core_request(core_, id, resource_make(.Unknown, url_), responder)
	return request_
}

// Borrowed: valid until the core changes.
request_of :: proc(t: ^testing.T, core_: ^Online_Core, id: u64, loc := #caller_location) -> ^Online_Request {
	request_, ok := mln_style.sorted_map_get(&core_.requests, id)
	if !ok {
		testing.fail_now(t, "no such request", loc)
	}
	return request_
}

// Passes request `id`'s deadline, as the queue does once it's due: it
// takes the deadline's task and runs it. The test calls this rather
// than running the queue, which would also run the responses of the
// transfers that it starts.
pass_deadline :: proc(t: ^testing.T, core_: ^Online_Core, id: u64, loc := #caller_location) {
	timer, ok := request_of(t, core_, id, loc).timer.?
	if !ok {
		testing.fail_now(t, "a deadline", loc)
	}
	queue_cancel(&core_.queue, timer)
	online_core_deadline_passed(core_, id)
}

// The generation of request `id`'s transfer in flight.
transfer :: proc(t: ^testing.T, core_: ^Online_Core, id: u64, loc := #caller_location) -> Maybe(u64) {
	return request_of(t, core_, id, loc).transfer
}

// The generation of `transfer`, which the request must have.
expect_transfer :: proc(t: ^testing.T, core_: ^Online_Core, id: u64, message: string, loc := #caller_location) -> u64 {
	generation, ok := transfer(t, core_, id, loc).?
	if !ok {
		testing.fail_now(t, message, loc)
	}
	return generation
}

// A response to a transfer that ended, or that never was, ends
// nothing: it neither starts a waiting request twice nor starts one
// beyond the maximum.
@(test)
storage__online_file_source__tests__a_stale_transfer_response_is_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, core_ := core(1)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	first_request := request(&core_, 1, url("/stale-1"))
	defer request_destroy(&first_request)
	second_request := request(&core_, 2, url("/stale-2"))
	defer request_destroy(&second_request)
	pass_deadline(t, &core_, 1)
	pass_deadline(t, &core_, 2)
	first := expect_transfer(t, &core_, 1, "the first request's transfer")
	testing.expect(t, waits(&core_.pending_requests, 2))

	no_content := response_no_content()
	defer response_destroy(&no_content)
	online_core_transferred(&core_, first + 1000, &no_content)
	testing.expect_value(t, transfer(t, &core_, 1), first)
	testing.expect(t, waits(&core_.pending_requests, 2))

	online_core_transferred(&core_, first, &no_content)
	testing.expect_value(t, transfer(t, &core_, 1), nil)
	second := expect_transfer(t, &core_, 2, "the second request's transfer")
	testing.expect_value(t, mln_style.sorted_map_len(&core_.transfers), 1)

	online_core_transferred(&core_, first, &no_content)
	testing.expect_value(t, transfer(t, &core_, 2), second)
	testing.expect_value(t, mln_style.sorted_map_len(&core_.transfers), 1)
	testing.expect(t, !waits(&core_.pending_requests, 2))
}

Shared_Atomic_U32 :: struct {
	using arc:  support.Arc,
	atomic_u32: u32, // atomic
}

load :: proc(count: ^Shared_Atomic_U32) -> u32 {
	return sync.atomic_load_explicit(&count.atomic_u32, .Seq_Cst)
}

// A request whose answers the test counts. Takes ownership of `resource_`; the
// caller owns both results.
counted :: proc(
	core_: ^Online_Core,
	id: u64,
	resource_: Resource,
) -> (
	request_: Request,
	answers: ^Shared_Atomic_U32,
) {
	answers = support.arc_create(Shared_Atomic_U32{})
	responder: Responder
	request_, responder = request_make(
		support.closure_create(support.arc_clone(answers), proc(env: rawptr, response: Response) {
				response := response
				defer response_destroy(&response)
				sync.atomic_add_explicit(&(^^Shared_Atomic_U32)(env)^.atomic_u32, 1, .Seq_Cst)
			}, proc(env: ^^Shared_Atomic_U32) {
				support.arc_release(env^)
			}),
	)
	online_core_request(core_, id, resource_, responder)
	return request_, answers
}

tile :: proc(url_: string) -> Resource {
	return resource_make(.Tile, url_)
}

data :: proc() -> Response {
	return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{'t', 'i', 'l', 'e'})))
}

// A shared transfer goes on while a request waits for it, and stops
// with the last.
@(test)
storage__online_file_source__tests__a_shared_transfer_stops_with_its_last_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, core_ := core(2)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	shared := url("/shared")
	first_request, first := counted(&core_, 1, tile(shared))
	defer support.arc_release(first)
	defer request_destroy(&first_request)
	second_request, second := counted(&core_, 2, tile(shared))
	defer support.arc_release(second)
	defer request_destroy(&second_request)
	pass_deadline(t, &core_, 1)
	pass_deadline(t, &core_, 2)
	generation := expect_transfer(t, &core_, 1, "the transfer")

	online_core_cancel(&core_, 1)
	testing.expect(t, mln_style.sorted_map_contains_key(&core_.transfers, generation))
	online_core_cancel(&core_, 2)
	testing.expect(t, mln_style.sorted_map_is_empty(&core_.transfers))
	response := data()
	defer response_destroy(&response)
	online_core_transferred(&core_, generation, &response)
	testing.expect_value(t, load(second), 0)
}

// Requests that wait for room join the transfer they share when it
// starts, rather than starting another after it.
@(test)
storage__online_file_source__tests__waiting_requests_join_the_transfer_they_share_when_it_starts :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	source, core_ := core(1)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	other_request, other_answers := counted(&core_, 1, tile(url("/other")))
	defer support.arc_release(other_answers)
	defer request_destroy(&other_request)
	shared := url("/shared")
	first_request, first := counted(&core_, 2, tile(shared))
	defer support.arc_release(first)
	defer request_destroy(&first_request)
	second_request, second := counted(&core_, 3, tile(shared))
	defer support.arc_release(second)
	defer request_destroy(&second_request)
	for id in u64(1) ..= 3 {
		pass_deadline(t, &core_, id)
	}
	other := expect_transfer(t, &core_, 1, "the first transfer")
	testing.expect(t, waits(&core_.pending_requests, 2) && waits(&core_.pending_requests, 3))

	response := data()
	defer response_destroy(&response)
	online_core_transferred(&core_, other, &response)
	generation := expect_transfer(t, &core_, 2, "the shared transfer")
	testing.expect_value(t, transfer(t, &core_, 3), generation)
	testing.expect(t, !waits(&core_.pending_requests, 3))
	online_core_transferred(&core_, generation, &response)
	testing.expect_value(t, load(first), 1)
	testing.expect_value(t, load(second), 1)
}

// Requests that would send different validators, or ask for different
// bytes, don't share a transfer.
@(test)
storage__online_file_source__tests__requests_of_other_validators_or_bytes_transfer_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, core_ := core(4)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	apart := url("/apart")
	validated := tile(apart)
	validated.prior = Prior {
		etag      = strings.clone("\"v1\""),
		allocator = context.allocator,
	}
	ranged := tile(apart)
	ranged.data_range = [2]u64{0, 99}
	requests: [3]Request
	defer for &request_ in requests {
		request_destroy(&request_)
	}
	for resource_, i in ([3]Resource{tile(apart), validated, ranged}) {
		answers: ^Shared_Atomic_U32
		requests[i], answers = counted(&core_, u64(i) + 1, resource_)
		support.arc_release(answers)
	}
	for id in u64(1) ..= 3 {
		pass_deadline(t, &core_, id)
	}
	testing.expect_value(t, mln_style.sorted_map_len(&core_.transfers), 3)
}

// Requests share a transfer only where all it sends is the same: the kind, the
// tile's format and each validator too, and whether there is a prior copy.
@(test)
port__storage__online_file_source__what_a_shared_transfer_sends :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Copies, so that equal text isn't the same text.
	with_prior :: proc(etag: Maybe(string), modified: Maybe(Timestamp)) -> Resource {
		resource_ := tile(url("/one"))
		prior := Prior {
			modified  = modified,
			allocator = context.allocator,
		}
		if text, ok := etag.?; ok {
			prior.etag = strings.clone(text)
		}
		resource_.prior = prior
		return resource_
	}
	with_format :: proc(format: Tile_Format) -> Resource {
		resource_ := tile(url("/one"))
		resource_.tile_data = Resource_Tile_Data {
			url_template = strings.clone("template", resource_.allocator),
			format       = format,
		}
		return resource_
	}
	resources := []Resource {
		tile(url("/one")),
		resource_make(.Image, url("/one")),
		with_format(.Mvt),
		with_format(.Mlt),
		with_prior(nil, nil),
		with_prior("a", nil),
		with_prior("b", nil),
		with_prior("a", Timestamp(1)),
		with_prior("a", Timestamp(2)),
	}
	source, core_ := core(100)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	requests: [dynamic]Request
	defer {
		support.destroy_list(&requests, request_destroy)
	}
	// Each twice: the second joins the first's transfer.
	for round in 0 ..< 2 {
		for &resource_, i in resources {
			id := u64(round * len(resources) + i + 1)
			request_, answers := counted(&core_, id, resource_clone(&resource_) if round == 0 else resource_)
			support.arc_release(answers)
			append(&requests, request_)
			pass_deadline(t, &core_, id)
		}
	}
	testing.expect_value(t, mln_style.sorted_map_len(&core_.transfers), len(resources))
	for i in 1 ..= u64(len(resources)) {
		testing.expect_value(t, transfer(t, &core_, i + u64(len(resources))), transfer(t, &core_, i))
	}
}

Shared_Finished :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	finished:  [dynamic]Finished_Callback, // guarded by mutex. Owned.
}

// An answer of the resource transform that the request no longer waits
// for changes nothing.
@(test)
storage__online_file_source__tests__a_stale_transform_answer_is_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, core_ := core(1)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	answers := support.arc_create(
		Shared_Finished{finished = make([dynamic]Finished_Callback)},
		proc(self: ^Shared_Finished) {
			for &finished in self.finished {
				support.task_discard(&finished)
			}
			delete(self.finished)
		},
	)
	defer support.arc_release(answers)
	core_.resource_transform = support.arc_closure_create(
		support.arc_clone(answers),
		proc(env: rawptr, _: Kind, _: string, finished: Finished_Callback) {
			saved := (^^Shared_Finished)(env)^
			sync.guard(&saved.mutex)
			append(&saved.finished, finished)
		},
		proc(env: ^^Shared_Finished) {
			support.arc_release(env^)
		},
	)
	original := "http://example.invalid/original"
	request_ := request(&core_, 1, original)
	defer request_destroy(&request_)
	pass_deadline(t, &core_, 1)
	generation, transforms := request_of(t, &core_, 1).transforming.?
	if !transforms {
		testing.fail_now(t, "a transform")
	}

	stale := Transformed {
		url       = strings.clone("stale"),
		allocator = context.allocator,
	}
	online_core_transformed(&core_, 1, generation - 1, {value = stale})
	testing.expect_value(t, request_of(t, &core_, 1).transforming, generation)
	testing.expect_value(t, request_of(t, &core_, 1).resource.url, original)
	testing.expect_value(t, transfer(t, &core_, 1), nil)

	transformed := url("/transformed")
	finished: Finished_Callback
	{
		sync.guard(&answers.mutex)
		ok: bool
		if finished, ok = pop_safe(&answers.finished); !ok {
			testing.fail_now(t, "the transform's callback")
		}
	}
	support.task_run(
		&finished,
		Transform_Result{value = {url = strings.clone(transformed), allocator = context.allocator}},
	)
	queue_ := queue_clone(&core_.queue)
	defer queue_destroy(&queue_)
	testing.expectf(t, queue_run_once(&queue_, &core_), "the transform's answer")
	testing.expect_value(t, request_of(t, &core_, 1).transforming, nil)
	testing.expect_value(t, request_of(t, &core_, 1).resource.url, transformed)
	testing.expect(t, transfer(t, &core_, 1) != nil)
}

// Requests of one URL whose transforms added different headers don't
// share a transfer.
@(test)
storage__online_file_source__tests__requests_of_other_headers_transfer_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, core_ := core(4)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	tokens := u32(0)
	core_.resource_transform = support.arc_closure_create(
		tokens,
		proc(env: rawptr, _: Kind, _: string, finished: Finished_Callback) {
			finished := finished
			token := sync.atomic_add_explicit((^u32)(env), 1, .Seq_Cst) / 2
			headers := make(Http_Headers)
			append(&headers, Http_Headers_Header{strings.clone("X-Token"), fmt.aprintf("%d", token)})
			support.task_run(
				&finished,
				Transform_Result{value = {url = nil, headers = headers, allocator = context.allocator}},
			)
		},
	)
	url_ := url("/tokens")
	requests: [3]Request
	defer for &request_ in requests {
		request_destroy(&request_)
	}
	for &request_, i in requests {
		request_ = request(&core_, u64(i) + 1, url_)
	}
	queue_ := queue_clone(&core_.queue)
	defer queue_destroy(&queue_)
	for id in u64(1) ..= 3 {
		pass_deadline(t, &core_, id)
	}
	testing.expectf(t, queue_run_once(&queue_, &core_), "the transform's answers")
	testing.expect(t, transfer(t, &core_, 1) != nil)
	testing.expect_value(t, transfer(t, &core_, 2), transfer(t, &core_, 1))
	testing.expect(t, transfer(t, &core_, 1) != transfer(t, &core_, 3))
}

// A response that expires, for a resource whose minimum update
// interval is longer than a `time.Tick` can count, schedules no update.
@(test)
storage__online_file_source__tests__an_update_interval_past_instants_range_never_fires :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, core_ := core(1)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	resource_ := resource_make(.Tile, url("/forever"))
	resource_.minimum_update_interval = max(time.Duration)
	request_, responder := request_make(IGNORE)
	defer request_destroy(&request_)
	online_core_request(&core_, 1, resource_, responder)
	pass_deadline(t, &core_, 1)
	generation := expect_transfer(t, &core_, 1, "the request's transfer")

	response := data()
	defer response_destroy(&response)
	response.caching.expires = Timestamp(i64(now()) + 60)
	online_core_transferred(&core_, generation, &response)
	testing.expect_value(t, request_of(t, &core_, 1).timer, nil)
	expect_absent(t, queue_next_deadline(&core_.queue))
}

// Replacing a request's deadline, or cancelling the request, cancels
// the deadline's task, which leaves the queue.
@(test)
storage__online_file_source__tests__a_replaced_or_cancelled_deadline_leaves_the_queue :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, core_ := core(1)
	defer support.arc_release(source)
	defer online_core_destroy(&core_)
	request_ := request(&core_, 1, url("/retry"))
	defer request_destroy(&request_)
	pass_deadline(t, &core_, 1)
	generation := expect_transfer(t, &core_, 1, "the request's transfer")
	response := response_error(resource_error_make(.Connection, "refused"))
	defer response_destroy(&response)
	online_core_transferred(&core_, generation, &response)
	retry, retries := queue_next_deadline(&core_.queue)
	testing.expectf(t, retries, "the retry, after its backoff")

	online_core_network_is_reachable_again(&core_)
	again, retries_again := queue_next_deadline(&core_.queue)
	testing.expectf(t, retries_again, "the retry, at once")
	testing.expect(t, time.tick_diff(again, retry) > 0)

	online_core_cancel(&core_, 1)
	expect_absent(t, queue_next_deadline(&core_.queue))
}

// The last owner of a source may release it on the source's own thread.
@(test)
storage__online_file_source__tests__a_source_dropped_on_its_own_thread_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The source's thread, which nobody joins, may outlive the test.
	context.allocator = support.process_allocator()
	Captures :: struct {
		source:  ^Online_File_Source, // Strong.
		dropped: support.Sender(struct {}), // Owned.
	}
	source := online_file_source_create(support.arc_create(network_status_make(), network_status_destroy))
	queue_ := queue_clone(&source.queue)
	defer queue_destroy(&queue_)
	dropped, done := support.channel_make(struct {})
	defer support.receiver_destroy(&done)
	queue_post(&queue_, support.task_make(Captures{source, dropped}, proc(captures: ^Captures, _: ^Online_Core) {
			support.arc_release(captures.source)
			captures.source = nil
			assert(support.sender_send(captures.dropped))
		}, proc(captures: ^Captures) {
			support.arc_release(captures.source)
			support.sender_destroy(&captures.dropped)
		}))
	_, ok := support.receiver_recv(done)
	testing.expectf(t, ok, "the drop returns")
}

resource :: proc(priority: Resource_Priority, order: u32) -> Resource {
	resource_ := resource_make(.Tile, "")
	resource_set_priority(&resource_, priority)
	request_order_set(&resource_.order, order)
	return resource_
}

// Whether the request `id` waits in `pending`.
waits :: proc(pending: ^Pending_Requests, id: u64) -> bool {
	_, found := pending_requests_find(pending[:], id)
	return found
}

// The ids in temp memory.
drain :: proc(pending: ^Pending_Requests) -> []u64 {
	ids := make([dynamic]u64, context.temp_allocator)
	for id in pending_requests_pop(pending) {
		append(&ids, id)
	}
	return ids[:]
}

expect_ids :: proc(t: ^testing.T, ids, expected: []u64, loc := #caller_location) {
	testing.expectf(t, slice.equal(ids, expected), "%v, not %v", ids, expected, loc = loc)
}

// Waiting requests start by priority, then by order, those without
// one first, as styles, sources, sprites and glyphs leave it, then by
// arrival; one removed doesn't start.
@(test)
storage__online_file_source__tests__pending_requests_start_by_priority_then_order_then_arrival :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A request and its resource.
	Unordered :: struct {}
	Ordered :: struct {
		priority: Resource_Priority,
		order:    u32,
	}
	Inserted :: struct {
		id:       u64,
		resource: union #no_nil {
			Unordered,
			Ordered,
		},
	}
	Case :: struct {
		inserted: []Inserted,
		removed:  []u64,
		expected: []u64,
	}
	cases := []Case {
		{{{3, Unordered{}}, {1, Unordered{}}, {2, Unordered{}}}, {}, {3, 1, 2}},
		{
			{
				{1, Ordered{.Low, 0}},
				{2, Ordered{.Regular, 7}},
				{3, Ordered{.Regular, 5}},
				{4, Ordered{.Low, 9}},
				{5, Ordered{.Regular, 7}},
				{6, Ordered{.Low, 0}},
			},
			{},
			{3, 2, 5, 1, 6, 4},
		},
		{
			{{1, Ordered{.Regular, 999}}, {2, Ordered{.Regular, 998}}, {3, Unordered{}}, {4, Unordered{}}},
			{},
			{3, 4, 2, 1},
		},
		{{{1, Ordered{.Regular, 2}}, {2, Ordered{.Regular, 1}}, {3, Ordered{.Regular, 3}}}, {2}, {1, 3}},
	}
	for c in cases {
		pending := make(Pending_Requests)
		defer pending_requests_destroy(&pending)
		for inserted in c.inserted {
			resource_: Resource
			defer resource_destroy(&resource_)
			switch made in inserted.resource {
			case Unordered:
				resource_ = resource_make(.Glyphs, "")
			case Ordered:
				resource_ = resource(made.priority, made.order)
			}
			pending_requests_insert(&pending, inserted.id, &resource_)
		}
		for id in c.removed {
			testing.expect(t, waits(&pending, id))
			pending_requests_remove(&pending, id)
			testing.expect(t, !waits(&pending, id))
		}
		expect_ids(t, drain(&pending), c.expected)
	}
}

// A requester changes a waiting request's order through the resource it
// kept, a clone of the one it requested with.
@(test)
storage__online_file_source__tests__pending_request_moves_when_its_order_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	pending := make(Pending_Requests)
	defer pending_requests_destroy(&pending)
	resources := [3]Resource{resource(.Regular, 1), resource(.Regular, 2), resource(.Regular, 3)}
	defer for &resource_ in resources {
		resource_destroy(&resource_)
	}
	for &resource_, i in resources {
		requested := resource_clone(&resource_)
		defer resource_destroy(&requested)
		pending_requests_insert(&pending, u64(i) + 1, &requested)
	}

	request_order_set(&resources[2].order, 0)
	id, ok := pending_requests_pop(&pending)
	testing.expect(t, ok && id == 3)

	request_order_set(&resources[0].order, max(u32))
	expect_ids(t, drain(&pending), {2, 1})
}

// A low priority request stays behind every regular one, whatever its
// order.
@(test)
storage__online_file_source__tests__pending_order_does_not_cross_priorities :: proc(t: ^testing.T) {
	testkit.begin(t)
	pending := make(Pending_Requests)
	defer pending_requests_destroy(&pending)
	low := resource(.Low, 5)
	defer resource_destroy(&low)
	pending_requests_insert(&pending, 1, &low)
	regular := resource(.Regular, max(u32))
	defer resource_destroy(&regular)
	pending_requests_insert(&pending, 2, &regular)
	request_order_set(&low.order, 0)
	expect_ids(t, drain(&pending), {2, 1})
}
