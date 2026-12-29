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

// The tests run the online file source over the simulated network
// (storage_tests_network.odin): its server answers on the test's thread, and
// its clock moves only when a test moves it.

// The URL of `path` on the simulated server. In temp memory.
url :: proc(path: string) -> string {
	return fmt.tprintf("http://example.invalid%s", path)
}

resource :: proc(path: string) -> Resource {
	return resource_make(.Unknown, url(path))
}

data :: proc(t: ^testing.T, res: ^Response, loc := #caller_location) -> string {
	bytes_ := response_data(res)
	if bytes_ == nil {
		testing.fail_now(t, "data", loc)
	}
	return string(bytes_.bytes[:])
}

// `network.request(&resource(path))`.
request :: proc(network: ^Network, path: string) -> (request_: Request, answers: Answers) {
	res := resource(path)
	defer resource_destroy(&res)
	return network_request(network, &res)
}

// The bytes of `text`, for a transfer's body.
body :: proc(text: string) -> [dynamic]u8 {
	return slice.clone_to_dynamic(transmute([]u8)text)
}

// Ends the test when the count is another, as what follows reads the answers.
// The caller holds the answers' lock.
assert_len :: proc(t: ^testing.T, answers: Answers, expected: int, loc := #caller_location) {
	if len(answers.responses) != expected {
		testing.fail_now(t, fmt.tprintf("%d answers, not %d", len(answers.responses), expected), loc)
	}
}

// Checks and takes what the server was asked for.
expect_requested :: proc(
	t: ^testing.T,
	network: ^Network,
	expected: []string,
	message := "requested",
	loc := #caller_location,
) {
	requested := server_requested(network.server)
	testing.expectf(t, slice.equal(requested, expected), "%s: %v, not %v", message, requested, expected, loc = loc)
}

// The error of `res`; a response without one ends the test.
error_of :: proc(t: ^testing.T, res: ^Response, loc := #caller_location) -> Resource_Error {
	error := response_error_ref(res)
	if error == nil {
		testing.fail_now(t, "error", loc)
	}
	return error
}

// A server that answers every transfer with "Hello World!" and no
// headers.
hello :: proc() -> Network {
	return network_serving({
		call = proc(env: rawptr, _: ^Resource) -> Network_Reply {return network_reply_ok("Hello World!")},
	})
}

// A server whose first answer is a 500, and every later one "Hello
// World!".
temporary_error :: proc() -> Network {
	answered := u32(0)
	return network_serving(support.closure_create(answered, proc(env: rawptr, _: ^Resource) -> Network_Reply {
			if sync.atomic_add_explicit((^u32)(env), 1, .Seq_Cst) == 0 {
				return network_reply_status(500)
			} else {
				return network_reply_ok("Hello World!")
			}
		}))
}

// Checks a response that came without caching headers: stale at once.
assert_uncached :: proc(t: ^testing.T, res: ^Response, loc := #caller_location) {
	expires, ok := res.caching.expires.?
	testing.expect(t, ok && expires <= now(), loc = loc)
	testing.expect(t, !res.caching.must_revalidate, loc = loc)
	testing.expect(t, res.modified == nil, loc = loc)
	testing.expect(t, res.etag == nil, loc = loc)
}

// Checks an error response, which has no data and no caching rules.
assert_error :: proc(t: ^testing.T, res: ^Response, reason: Reason, loc := #caller_location) {
	testing.expect_value(t, error_of(t, res, loc).reason, reason, loc = loc)
	testing.expect(t, response_data(res) == nil, loc = loc)
	testing.expect(t, res.caching.expires == nil, loc = loc)
	testing.expect(t, !res.caching.must_revalidate, loc = loc)
	testing.expect(t, res.modified == nil, loc = loc)
	testing.expect(t, res.etag == nil, loc = loc)
}

// Answers the held transfers one at a time, the next once the source has
// run with the last one's answer, until none is left.
answer_in_turn :: proc(network: ^Network) {
	network_run(network)
	for {
		held := server_held(network.server)
		defer delete(held)
		if len(held) == 0 {
			return
		}
		for transfer in held {
			transfer_respond(transfer, 200, {}, body("Response"))
		}
		network_run(network)
	}
}

@(test)
storage__tests__online_file_source__a_request_dropped_before_it_starts_makes_no_transfer :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	dropped, answers := request(&network, "/test")
	defer support.arc_release(answers)
	request_destroy(&dropped)
	network_run(&network)
	expect_requested(t, &network, {})
	testing.expect_value(t, answers_len(answers), 0)

	// Nor does one dropped before the source took it.
	early, responder := request_make({
		call = proc(env: rawptr, response: Response) {
			response := response
			defer response_destroy(&response)
			testing.expect((^testing.T)(env), false, "Callback should not be called")
		},
		env = t,
	})
	request_destroy(&early)
	res := resource("/test")
	defer resource_destroy(&res)
	file_source_load(&network.source.file_source, &res, responder)
	network_run(&network)
	expect_requested(t, &network, {})
}

@(test)
storage__tests__online_file_source__a_dropped_request_leaves_another_for_the_same_url_answered :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	cancelled, not_answered := request(&network, "/test")
	defer support.arc_release(not_answered)
	kept, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&kept)
	request_destroy(&cancelled)
	network_run(&network)

	testing.expect_value(t, answers_len(not_answered), 0)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 1)
	testing.expect(t, !response_is_error(&answers.responses[0]))
	testing.expect_value(t, data(t, &answers.responses[0]), "Hello World!")
	assert_uncached(t, &answers.responses[0])
}

@(test)
storage__tests__online_file_source__temporary_error_is_retried_after_a_second :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := temporary_error()
	defer network_destroy(&network)
	request_, answers := request(&network, "/temporary-error")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	{
		sync.guard(&answers.mutex)
		assert_len(t, answers, 1)
		assert_error(t, &answers.responses[0], .Server)
		testing.expect_value(t, error_of(t, &answers.responses[0]).message, "HTTP status code 500")
	}

	network_advance(&network, 999 * time.Millisecond)
	testing.expectf(t, len(server_requested(network.server)) == 1, "no retry before a second")
	network_advance(&network, 1 * time.Millisecond)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 2)
	testing.expect(t, !response_is_error(&answers.responses[1]))
	testing.expect_value(t, data(t, &answers.responses[1]), "Hello World!")
	assert_uncached(t, &answers.responses[1])
}

@(test)
storage__tests__online_file_source__a_connection_error_is_retried_with_a_doubling_backoff :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_serving({
		call = proc(env: rawptr, _: ^Resource) -> Network_Reply {return Network_Reply_Refused{}},
	})
	defer network_destroy(&network)
	request_, answers := request(&network, "/")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	testing.expect_value(t, answers_len(answers), 1)

	// The backoff doubles: a second, then two.
	for backoff in ([2]time.Duration{1000, 2000}) {
		answered := answers_len(answers)
		network_advance(&network, (backoff - 1) * time.Millisecond)
		testing.expectf(t, answers_len(answers) == answered, "no retry before %d ms", int(backoff))
		network_advance(&network, 1 * time.Millisecond)
		testing.expectf(t, answers_len(answers) == answered + 1, "a retry after %d ms", int(backoff))
	}
	sync.guard(&answers.mutex)
	for &answer_ in answers.responses {
		assert_error(t, &answer_, .Connection)
	}
}

// A response revalidates when it expires, each time. Its lifetime is a
// minute, which the source counts in whole seconds: 59 or 60.
@(test)
storage__tests__online_file_source__a_response_is_revalidated_each_time_it_expires :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_serving({
		call = proc(env: rawptr, _: ^Resource) -> Network_Reply {
			return network_reply_header(network_reply_ok("Hello World!"), "Cache-Control", "max-age=60")
		},
	})
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	for answered in 1 ..< 4 {
		network_advance(&network, 58 * time.Second)
		testing.expectf(t, answers_len(answers) == answered, "no revalidation before the response expires")
		network_advance(&network, 2 * time.Second)
		testing.expectf(t, answers_len(answers) == answered + 1, "a revalidation once it expires")
	}
	sync.guard(&answers.mutex)
	for &res in answers.responses {
		testing.expect(t, !response_is_error(&res))
		testing.expect_value(t, data(t, &res), "Hello World!")
		testing.expect(t, res.caching.expires != nil)
		testing.expect(t, !res.caching.must_revalidate)
		testing.expect(t, res.modified == nil)
		testing.expect(t, res.etag == nil)
	}
}

// A response that is fresh isn't asked for again while it is, whatever the
// order of its caching headers: here tile.openstreetmap.org's, whose
// `Expires`, after `max-age`, is in the past.
@(test)
storage__tests__online_file_source__a_fresh_response_is_not_requested_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_serving({
		call = proc(env: rawptr, _: ^Resource) -> Network_Reply {
			reply := network_reply_ok("tile")
			reply = network_reply_header(reply, "ETag", "\"a\"")
			reply = network_reply_header(
				reply,
				"Cache-Control",
				"max-age=88823, stale-while-revalidate=604800, stale-if-error=604800",
			)
			reply = network_reply_header(reply, "Expires", "Wed, 18 Nov 2026 02:37:39 GMT")
			reply = network_reply_header(reply, "Age", "67981")
			return reply
		},
	})
	defer network_destroy(&network)
	request_, answers := request(&network, "/0/0/0.png")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	// Less than the 88823 - 67981 seconds it stays fresh.
	network_advance(&network, 3600 * time.Second)

	sync.guard(&answers.mutex)
	assert_len(t, answers, 1)
	testing.expect(t, !response_is_error(&answers.responses[0]))
	expires, ok := answers.responses[0].caching.expires.?
	testing.expectf(t, ok && expires > now(), "fresh")
	testing.expect_value(t, len(server_requested(network.server)), 1)
}

// A 404 isn't requested again, even with caching headers.
@(test)
storage__tests__online_file_source__a_not_found_is_not_requested_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	replies := [2]proc(env: rawptr, _: ^Resource) -> Network_Reply {
		proc(env: rawptr, _: ^Resource) -> Network_Reply {return network_reply_status(404)},
		proc(env: rawptr, _: ^Resource) -> Network_Reply {
			return network_reply_header(network_reply_status(404), "Cache-Control", "max-age=30")
		},
	}
	for reply in replies {
		network := network_serving({call = reply})
		defer network_destroy(&network)
		request_, answers := request(&network, "/style.json")
		defer support.arc_release(answers)
		defer request_destroy(&request_)
		network_run(&network)
		network_advance(&network, 3600 * time.Second)

		sync.guard(&answers.mutex)
		assert_len(t, answers, 1)
		assert_error(t, &answers.responses[0], .Not_Found)
		testing.expect_value(t, len(server_requested(network.server)), 1)
	}
}

// A response that came expired has no freshness lifetime to revalidate it
// at: the source doesn't ask for it again until it is requested anew.
@(test)
storage__tests__online_file_source__an_expired_response_is_not_requested_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_serving({
		call = proc(env: rawptr, _: ^Resource) -> Network_Reply {
			return network_reply_header(
				network_reply_ok("Hello World!"),
				"Expires",
				rfc1123(Timestamp(10000), context.temp_allocator),
			)
		},
	})
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_advance(&network, 3600 * time.Second)

	sync.guard(&answers.mutex)
	assert_len(t, answers, 1)
	testing.expect(t, !response_is_error(&answers.responses[0]))
	expires, ok := answers.responses[0].caching.expires.?
	testing.expectf(t, ok, "expires")
	testing.expect(t, now() >= expires)
	testing.expect(t, !answers.responses[0].caching.must_revalidate)
	testing.expect_value(t, len(server_requested(network.server)), 1)
}

// The freshness lifetime counts from the server's `Date`, whatever its
// clock says.
@(test)
storage__tests__online_file_source__the_freshness_lifetime_counts_from_the_servers_date :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_serving({
		call = proc(env: rawptr, _: ^Resource) -> Network_Reply {
			reply := network_reply_ok("Response")
			reply = network_reply_header(reply, "Date", "Fri, 01 Jan 2010 10:00:00 GMT")
			reply = network_reply_header(reply, "Expires", "Fri, 01 Jan 2010 10:01:00 GMT")
			return reply
		},
	})
	defer network_destroy(&network)
	request_, answers := request(&network, "/clockskew")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)

	sync.guard(&answers.mutex)
	assert_len(t, answers, 1)
	testing.expect(t, !response_is_error(&answers.responses[0]))
	expires, ok := answers.responses[0].caching.expires.?
	testing.expectf(t, ok, "expires")
	lifetime := i64(expires) - i64(now())
	testing.expectf(t, 58 <= lifetime && lifetime <= 60, "a minute's lifetime, not %ds", lifetime)
}

@(test)
storage__tests__online_file_source__a_copy_that_expires_later_is_not_requested_before :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	far_ahead := Timestamp(i64(now()) + 100_000)

	// A copy that expires far ahead isn't requested before it does.
	fresh := resource("/test")
	defer resource_destroy(&fresh)
	fresh.prior = Prior {
		caching = {expires = far_ahead, must_revalidate = false},
		withheld = nil,
	}
	first_request, first := network_request(&network, &fresh)
	defer support.arc_release(first)
	defer request_destroy(&first_request)
	// Without a prior copy, at once.
	second_request, second := request(&network, "/test")
	defer support.arc_release(second)
	defer request_destroy(&second_request)
	third_request, third := network_request(&network, &fresh)
	defer support.arc_release(third)
	defer request_destroy(&third_request)
	network_run(&network)
	network_advance(&network, 3600 * time.Second)

	testing.expect_value(t, answers_len(second), 1)
	testing.expect_value(t, answers_len(first), 0)
	testing.expect_value(t, answers_len(third), 0)
	testing.expect_value(t, len(server_requested(network.server)), 1)
}

@(test)
storage__tests__online_file_source__an_update_waits_for_the_minimum_update_interval :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	res := resource("/test")
	defer resource_destroy(&res)
	res.prior = Prior {
		caching = {expires = now(), must_revalidate = false},
		withheld = nil,
	}
	res.minimum_update_interval = 1 * time.Second

	request_, answers := network_request(&network, &res)
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_advance(&network, 999 * time.Millisecond)
	testing.expectf(t, answers_len(answers) == 0, "no request before the minimum update interval")
	network_advance(&network, 1 * time.Millisecond)
	testing.expect_value(t, answers_len(answers), 1)
}

// The network becoming reachable retries the requests that wait, and
// leaves alone the one whose retry is in flight.
@(test)
storage__tests__online_file_source__reachability_does_not_restart_a_request_in_flight :: proc(t: ^testing.T) {
	testkit.begin(t)
	refused := false
	network := network_serving(support.closure_create(refused, proc(env: rawptr, _: ^Resource) -> Network_Reply {
			if sync.atomic_exchange_explicit((^bool)(env), true, .Seq_Cst) {
				return Network_Reply_Hold{}
			} else {
				return Network_Reply_Refused{}
			}
		}))
	defer network_destroy(&network)
	request_, answers := request(&network, "/delayed")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_advance(&network, 1 * time.Second)
	testing.expectf(t, len(server_requested(network.server)) == 2, "the retry is in flight")
	network_status_reachable(network.status)
	network_run(&network)
	expect_requested(t, &network, {}, "no second transfer")

	held := server_held(network.server)
	defer delete(held)
	for transfer in held {
		transfer_respond(transfer, 200, {}, body("Response"))
	}
	network_run(&network)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 2)
	testing.expect(t, !response_is_error(&answers.responses[1]))
	testing.expect_value(t, data(t, &answers.responses[1]), "Response")
	assert_uncached(t, &answers.responses[1])
	expect_requested(t, &network, {})
}

// The network becoming reachable ends the backoff of a request that failed
// to connect: it retries at once.
@(test)
storage__tests__online_file_source__reachability_ends_a_backoff_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_serving({
		call = proc(env: rawptr, _: ^Resource) -> Network_Reply {return Network_Reply_Refused{}},
	})
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	testing.expect_value(t, answers_len(answers), 1)

	// The clock stays where it is, a second before the backoff ends.
	network_status_reachable(network.status)
	network_run(&network)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 2)
	for &answer_ in answers.responses {
		assert_error(t, &answer_, .Connection)
	}
}

@(test)
storage__tests__online_file_source__offline_a_request_fails_at_once_and_loads_once_back_online :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	testing.expectf(t, network_status_get(network.status) == .Online, "Default status should be Online")
	network_status_set(network.status, .Offline)

	// Offline, the request fails at once, without a transfer, then loads
	// once back online.
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	{
		sync.guard(&answers.mutex)
		assert_len(t, answers, 1)
		testing.expect_value(t, error_of(t, &answers.responses[0]).reason, Reason.Connection)
	}
	expect_requested(t, &network, {})

	network_status_set(network.status, .Online)
	network_run(&network)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 2)
	testing.expect(t, !response_is_error(&answers.responses[1]))
	testing.expect(t, response_data(&answers.responses[1]) != nil)
}

// A 429 reports when to retry, from `Retry-After` or `x-rate-limit-reset`,
// if it says, and no time if it doesn't.
@(test)
storage__tests__online_file_source__a_rate_limit_reports_when_to_retry :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		case_:       string,
		reply:       proc(env: rawptr, _: ^Resource) -> Network_Reply,
		retry_after: bool,
	}
	cases := [3]Case{{"Retry-After", proc(env: rawptr, _: ^Resource) -> Network_Reply {
				return network_reply_header(network_reply_status(429), "Retry-After", "1")
			}, true}, {"x-rate-limit-reset", proc(env: rawptr, _: ^Resource) -> Network_Reply {
				return network_reply_header(
					network_reply_status(429),
					"x-rate-limit-reset",
					fmt.tprintf("%d", i64(now()) + 1),
				)
			}, true}, {"no header", proc(env: rawptr, _: ^Resource) -> Network_Reply {return network_reply_status(429)}, false}}
	for c in cases {
		network := network_serving({call = c.reply})
		defer network_destroy(&network)
		// The reset time has whole seconds, so it can pass before the
		// response arrives; it's only certain to be after the request.
		requested_at := now()
		request_, answers := request(&network, "/rate-limit")
		defer support.arc_release(answers)
		defer request_destroy(&request_)
		network_run(&network)

		sync.guard(&answers.mutex)
		assert_len(t, answers, 1)
		error := error_of(t, &answers.responses[0])
		testing.expectf(t, error.reason == .Rate_Limit, "%s: %v", c.case_, error.reason)
		if at, ok := error.retry_after.?; ok {
			testing.expectf(t, c.retry_after && requested_at < at, "%s", c.case_)
		} else {
			testing.expectf(t, !c.retry_after, "%s", c.case_)
		}
	}
}

// Waiting requests start by priority, then by their resources' order as it
// is when a connection frees up, which the requester may have changed since
// it made the request, and one cancelled meanwhile doesn't start.
@(test)
storage__tests__online_file_source__waiting_requests_start_by_priority_then_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_holding()
	defer network_destroy(&network)
	online_file_source_set_maximum_concurrent_requests(network.source, 1)
	resources: [6]Resource
	defer for &res in resources {
		resource_destroy(&res)
	}
	for &res, order in resources {
		res = resource(fmt.tprintf("/load/%d", order))
		request_order_set(&res.order, u32(order))
		if order == 5 {
			resource_set_priority(&res, .Low)
			request_order_set(&res.order, 0)
		}
	}
	requests: [6]Request
	defer for &request_ in requests {
		request_destroy(&request_)
	}
	for &res, i in resources {
		answers: Answers
		requests[i], answers = network_request(&network, &res)
		support.arc_release(answers)
	}
	// The first request starts; the others wait for it.
	network_run(&network)

	request_order_set(&resources[4].order, 1)
	request_order_set(&resources[1].order, 5)
	request_destroy(&requests[2])
	answer_in_turn(&network)
	expected: [5]string
	for n, i in ([5]int{0, 4, 3, 1, 5}) {
		expected[i] = url(fmt.tprintf("/load/%d", n))
	}
	expect_requested(t, &network, expected[:])
}

// The requests share one transfer, and each takes the answer.
@(test)
storage__tests__online_file_source__requests_for_one_url_share_a_transfer :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_serving({
		call = proc(env: rawptr, _: ^Resource) -> Network_Reply {return network_reply_ok("Request")},
	})
	defer network_destroy(&network)
	Sent :: struct {
		request: Request, // Owned.
		answers: Answers, // Strong.
	}
	requests: [100]Sent
	defer for &sent in requests {
		request_destroy(&sent.request)
		support.arc_release(sent.answers)
	}
	for &sent in requests {
		sent.request, sent.answers = request(&network, "/load")
	}
	network_run(&network)
	for sent in requests {
		testing.expect_value(t, answers_len(sent.answers), 1)
	}
	testing.expect_value(t, len(server_requested(network.server)), 1)
}

@(test)
storage__tests__online_file_source__a_failed_resource_transform_fails_the_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	online_file_source_set_resource_transform(
		network.source,
		support.arc_closure_from_proc(proc(env: rawptr, _: Kind, _: string, finished: Finished_Callback) {
				finished := finished
				support.task_run(&finished, Transform_Result{err = resource_error_make(.Other, "No credential")})
			}),
	)

	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 1)
	error := error_of(t, &answers.responses[0])
	testing.expect_value(t, error.reason, Reason.Other)
	testing.expect_value(t, error.message, "No credential")
	testing.expect(t, response_data(&answers.responses[0]) == nil)
	expect_requested(t, &network, {})
}

// A count that a callback shares with its test.
Shared_Atomic_U32 :: struct {
	using arc:  support.Arc,
	atomic_u32: u32, // atomic
}

// A retry of a request that the resource transform failed asks the
// transform again instead of loading the original URL.
@(test)
storage__tests__online_file_source__a_retry_asks_a_failed_resource_transform_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captures :: struct {
		t:       ^testing.T,
		counter: ^Shared_Atomic_U32, // Strong.
	}
	network := hello()
	defer network_destroy(&network)
	transforms := support.arc_create(Shared_Atomic_U32{})
	defer support.arc_release(transforms)
	captures := Captures{t, support.arc_clone(transforms)}
	online_file_source_set_resource_transform(
		network.source,
		support.arc_closure_create(
			captures,
			proc(env: rawptr, _: Kind, original: string, finished: Finished_Callback) {
				captures := (^Captures)(env)
				finished := finished
				testing.expect_value(captures.t, original, url("/delayed"))
				if sync.atomic_add_explicit(&captures.counter.atomic_u32, 1, .Seq_Cst) == 0 {
					support.task_run(&finished, Transform_Result{err = resource_error_make(.Connection, "Offline")})
				} else {
					support.task_run(
						&finished,
						Transform_Result{value = {url = strings.clone(url("/test")), allocator = context.allocator}},
					)
				}
			},
			proc(env: ^Captures) {
				support.arc_release(env.counter)
			},
		),
	)

	request_, answers := request(&network, "/delayed")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	{
		sync.guard(&answers.mutex)
		assert_len(t, answers, 1)
		error := error_of(t, &answers.responses[0])
		testing.expect_value(t, error.reason, Reason.Connection)
		testing.expect_value(t, error.message, "Offline")
	}
	// Retries now instead of after the backoff.
	network_status_reachable(network.status)
	network_run(&network)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 2)
	testing.expect(t, !response_is_error(&answers.responses[1]))
	testing.expect_value(t, data(t, &answers.responses[1]), "Hello World!")
	testing.expect_value(t, sync.atomic_load_explicit(&transforms.atomic_u32, .Seq_Cst), 2)
	expect_requested(t, &network, {url("/test")})
}

// What a resource transform was called with.
Call :: struct {
	kind:      Kind,
	requested: string, // Owned.
}

// The calls that a transform shares with its test.
Shared_Calls :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	calls:     [dynamic]Call, // guarded by mutex. Owned.
}

// The resource transform gets the request as it came before every attempt,
// a retry too, and its answer's URL and headers go to that attempt's
// transfer.
@(test)
storage__tests__online_file_source__the_resource_transform_runs_for_every_attempt :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := temporary_error()
	defer network_destroy(&network)
	calls := support.arc_create(Shared_Calls{calls = make([dynamic]Call)}, proc(self: ^Shared_Calls) {
		for call in self.calls {
			delete(call.requested)
		}
		delete(self.calls)
	})
	defer support.arc_release(calls)
	online_file_source_set_resource_transform(
		network.source,
		support.arc_closure_create(
			support.arc_clone(calls),
			proc(env: rawptr, kind: Kind, requested: string, finished: Finished_Callback) {
				seen := (^^Shared_Calls)(env)^
				finished := finished
				sync.guard(&seen.mutex)
				append(&seen.calls, Call{kind, strings.clone(requested)})
				headers := make(Http_Headers)
				append(&headers, Http_Headers_Header{strings.clone("X-Attempt"), fmt.aprintf("%d", len(seen.calls))})
				support.task_run(
					&finished,
					Transform_Result {
						value = {
							url = strings.clone(url("/temporary-error")),
							headers = headers,
							allocator = context.allocator,
						},
					},
				)
			},
			proc(env: ^^Shared_Calls) {
				support.arc_release(env^)
			},
		),
	)

	res := resource_make(.Source, "localhost://temporary-error")
	defer resource_destroy(&res)
	request_, answers := network_request(&network, &res)
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_advance(&network, 1 * time.Second)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 2)
	testing.expect(t, !response_is_error(&answers.responses[1]))
	testing.expect_value(t, data(t, &answers.responses[1]), "Hello World!")
	{
		sync.guard(&calls.mutex)
		testing.expect_value(t, len(calls.calls), 2)
		for call in calls.calls {
			testing.expect_value(t, call.kind, Kind.Source)
			testing.expect_value(t, call.requested, "localhost://temporary-error")
		}
	}
	expect_requested(t, &network, {url("/temporary-error"), url("/temporary-error")})
	requested_headers := server_requested_headers(network.server)
	testing.expect_value(t, len(requested_headers), 2)
	for headers, i in requested_headers {
		attempt := []Http_Headers_Header{{"X-Attempt", fmt.tprintf("%d", i + 1)}}
		testing.expectf(t, slice.equal(headers[:], attempt), "%v, not %v", headers[:], attempt)
	}
}

// The callbacks that a transform holds for its test.
Shared_Finished :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	finished:  [dynamic]Finished_Callback, // guarded by mutex. Owned.
}

// Takes the callback held last; without one, the test ends with `message`. The
// caller owns the callback.
finished_pop :: proc(
	t: ^testing.T,
	held: ^Shared_Finished,
	message: string,
	loc := #caller_location,
) -> Finished_Callback {
	sync.guard(&held.mutex)
	finished, ok := pop_safe(&held.finished)
	if !ok {
		testing.fail_now(t, message, loc)
	}
	return finished
}

// A transform's answer that comes once the network is forced offline starts
// no transfer: the request fails to connect, and asks the transform again
// when the network is back.
@(test)
storage__tests__online_file_source__a_transform_answer_that_comes_offline_waits_for_the_network :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	held := support.arc_create(
		Shared_Finished{finished = make([dynamic]Finished_Callback)},
		proc(self: ^Shared_Finished) {
			for &finished in self.finished {
				support.task_discard(&finished)
			}
			delete(self.finished)
		},
	)
	defer support.arc_release(held)
	online_file_source_set_resource_transform(
		network.source,
		support.arc_closure_create(
			support.arc_clone(held),
			proc(env: rawptr, _: Kind, _: string, finished: Finished_Callback) {
				keep := (^^Shared_Finished)(env)^
				sync.guard(&keep.mutex)
				append(&keep.finished, finished)
			},
			proc(env: ^^Shared_Finished) {
				support.arc_release(env^)
			},
		),
	)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_status_set(network.status, .Offline)
	finished := finished_pop(t, held, "the transform's call")
	support.task_run(&finished, Transform_Result{})
	network_run(&network)
	expect_requested(t, &network, {})
	{
		sync.guard(&answers.mutex)
		assert_len(t, answers, 1)
		assert_error(t, &answers.responses[0], .Connection)
	}

	network_status_set(network.status, .Online)
	network_run(&network)
	finished = finished_pop(t, held, "the transform's call for the retry")
	support.task_run(&finished, Transform_Result{})
	network_run(&network)
	expect_requested(t, &network, {url("/test")})
	sync.guard(&answers.mutex)
	assert_len(t, answers, 2)
	testing.expect_value(t, data(t, &answers.responses[1]), "Hello World!")
}

// Offline, a request for a resource the requester has a copy of waits for
// the network quietly, and revalidates the copy once it is back.
@(test)
storage__tests__online_file_source__offline_a_requester_with_a_copy_keeps_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	network_status_set(network.status, .Offline)
	res := resource("/test")
	defer resource_destroy(&res)
	res.prior = Prior {
		etag = strings.clone("a"),
		caching = {expires = now(), must_revalidate = false},
		withheld = nil,
		allocator = context.allocator,
	}

	request_, answers := network_request(&network, &res)
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	testing.expectf(t, answers_len(answers) == 0, "no error while offline")
	{
		// This takes no resource from `requested_resources` below: there are
		// none.
		expect_requested(t, &network, {})
	}

	network_status_set(network.status, .Online)
	network_run(&network)
	sync.guard(&answers.mutex)
	assert_len(t, answers, 1)
	testing.expect(t, !response_is_error(&answers.responses[0]))
	revalidated := server_requested_resources(network.server)
	defer stub_file_source_resources_destroy(&revalidated)
	if len(revalidated) != 1 {
		testing.fail_now(t, fmt.tprintf("%d transfers, not 1", len(revalidated)))
	}
	prior, has_prior := revalidated[0].prior.?
	etag, has_etag := prior.etag.?
	testing.expect(t, has_prior && has_etag && etag == "a")
}

// A driver destroyed with a request in flight cancels its transfer and answers
// nothing, and the source fails a later request at once.
@(test)
port__storage__simulated_network__a_destroyed_driver_ends_its_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_holding()
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	held := server_held(network.server)
	defer delete(held)
	defer for &transfer in held {
		transfer_destroy(&transfer)
	}
	testing.expect_value(t, len(held), 1)
	for &transfer in held {
		testing.expect(t, !transfer_is_cancelled(&transfer))
	}

	online_driver_destroy(&network.driver)
	online_driver_destroy(&network.driver)
	for &transfer in held {
		testing.expect(t, transfer_is_cancelled(&transfer))
	}
	testing.expect_value(t, answers_len(answers), 0)

	later, failed := request(&network, "/test")
	defer support.arc_release(failed)
	defer request_destroy(&later)
	sync.guard(&failed.mutex)
	assert_len(t, failed, 1)
	assert_error(t, &failed.responses[0], .Other)
	testing.expect_value(
		t,
		error_of(t, &failed.responses[0]).message,
		"The online file source's thread isn't running.",
	)
}

// A transfer destroyed without an answer answers nothing, and still takes its
// place among those in flight.
@(test)
port__storage__simulated_network__a_transfer_destroyed_unanswered_answers_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_holding()
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	held := server_held(network.server)
	defer delete(held)
	testing.expect_value(t, len(held), 1)
	for &transfer in held {
		testing.expect_value(t, transfer_resource(&transfer).url, url("/test"))
		transfer_destroy(&transfer)
		transfer_destroy(&transfer)
	}
	network_advance(&network, 3600 * time.Second)
	testing.expect_value(t, answers_len(answers), 0)
	testing.expect_value(t, len(server_requested(network.server)), 1)
}

// A source on a thread of its own that was shut down, twice, fails each
// request at once, on the caller's thread.
@(test)
port__storage__online_file_source__a_source_shut_down_fails_its_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := online_file_source_create(support.arc_create(network_status_make(), network_status_destroy))
	defer support.arc_release(source)
	online_file_source_shut_down(source)
	online_file_source_shut_down(source)

	reason: Maybe(Reason)
	res := resource("/test")
	defer resource_destroy(&res)
	request_ := file_source_ext_request(&source.file_source, &res, {
		call = proc(env: rawptr, response: Response) {
			response := response
			defer response_destroy(&response)
			if error := response_error_ref(&response); error != nil {
				(^Maybe(Reason))(env)^ = error.reason
			}
		},
		env = &reason,
	})
	defer request_destroy(&request_)
	testing.expect_value(t, reason, Reason.Other)
}

// A server whose reply is `replies[n]` to its transfer `n`, from 0, and the
// last one's to every later transfer.
scripted :: proc(replies: ..proc() -> Network_Reply) -> Network {
	Script :: struct {
		answered: int, // atomic
		replies:  [8]proc() -> Network_Reply,
		count:    int,
	}
	script := Script {
		count = len(replies),
	}
	copy(script.replies[:], replies)
	return network_serving(support.closure_create(script, proc(env: rawptr, _: ^Resource) -> Network_Reply {
			script := (^Script)(env)
			n := sync.atomic_add_explicit(&script.answered, 1, .Seq_Cst)
			return script.replies[min(n, script.count - 1)]()
		}))
}

refused :: proc() -> Network_Reply {return Network_Reply_Refused{}}
hold :: proc() -> Network_Reply {return Network_Reply_Hold{}}

// A resource transform that answers each call as `answer` does, given the
// number of calls before it. Returns a strong reference.
transform_of :: proc(answer: proc(n: u32, finished: Finished_Callback)) -> Resource_Transform {
	Captures :: struct {
		calls:  u32, // atomic
		answer: proc(n: u32, finished: Finished_Callback),
	}
	return support.arc_closure_create(
		Captures{answer = answer},
		proc(env: rawptr, _: Kind, _: string, finished: Finished_Callback) {
			captures := (^Captures)(env)
			captures.answer(sync.atomic_add_explicit(&captures.calls, 1, .Seq_Cst), finished)
		},
	)
}

// A transfer whose last request is cancelled is cancelled, and leaves its
// place to a request that waits.
@(test)
port__storage__online_file_source__a_cancelled_transfer_leaves_its_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_holding()
	defer network_destroy(&network)
	online_file_source_set_maximum_concurrent_requests(network.source, 1)
	first, first_answers := request(&network, "/first")
	defer support.arc_release(first_answers)
	defer request_destroy(&first)
	second, second_answers := request(&network, "/second")
	defer support.arc_release(second_answers)
	defer request_destroy(&second)
	network_run(&network)
	expect_requested(t, &network, {url("/first")})
	transfers := server_held(network.server)
	defer delete(transfers)
	defer for &transfer in transfers {
		transfer_destroy(&transfer)
	}

	request_destroy(&first)
	network_run(&network)
	expect_requested(t, &network, {url("/second")})
	for &transfer in transfers {
		testing.expect(t, transfer_is_cancelled(&transfer))
	}
}

// Offline, a requester has a copy that spares it the error when the copy came
// with an expiry, an etag or a modification date, and isn't withheld from it.
@(test)
port__storage__online_file_source__offline_only_a_shown_copy_spares_the_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		what:     string,
		expires:  bool,
		etag:     bool,
		modified: bool,
		withheld: bool,
		answers:  int,
	}
	cases := []Case {
		{"nothing", false, false, false, false, 1},
		{"an expiry", true, false, false, false, 0},
		{"an etag", false, true, false, false, 0},
		{"a modification date", false, false, true, false, 0},
		{"a withheld copy", true, true, true, true, 1},
	}
	for c in cases {
		network := hello()
		defer network_destroy(&network)
		network_status_set(network.status, .Offline)
		res := resource("/test")
		defer resource_destroy(&res)
		prior := Prior {
			allocator = context.allocator,
		}
		if c.expires {
			prior.caching.expires = now()
		}
		if c.etag {
			prior.etag = strings.clone("a")
		}
		if c.modified {
			prior.modified = Timestamp(1)
		}
		if c.withheld {
			prior.withheld = mln_wire.shared_bytes_create(body("old"))
		}
		res.prior = prior
		request_, answers := network_request(&network, &res)
		defer support.arc_release(answers)
		defer request_destroy(&request_)
		network_run(&network)
		testing.expectf(t, answers_len(answers) == c.answers, "%s: %d answers", c.what, answers_len(answers))
	}
}

// A transfer that fails once the network is forced offline isn't retried until
// it is back, and then at once, whatever the failure was.
@(test)
port__storage__online_file_source__a_failure_that_comes_offline_waits_for_the_network :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := scripted(hold, proc() -> Network_Reply {return network_reply_ok("Hello World!")})
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_status_set(network.status, .Offline)
	transfers := server_held(network.server)
	defer delete(transfers)
	testing.expect_value(t, len(transfers), 1)
	for transfer in transfers {
		transfer_respond(transfer, 500, {}, {})
	}
	network_run(&network)
	testing.expect_value(t, answers_len(answers), 1)
	network_advance(&network, 3600 * time.Second)
	expect_requested(t, &network, {url("/test")}, "no retry offline")

	network_status_set(network.status, .Online)
	network_run(&network)
	expect_requested(t, &network, {url("/test")}, "a retry once back")
	testing.expect_value(t, answers_len(answers), 2)
}

// The network becoming reachable restarts only the requests that failed to
// connect, each time, in the order they would start in.
@(test)
port__storage__online_file_source__reachability_restarts_connection_failures_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := network_serving({
		call = proc(env: rawptr, res: ^Resource) -> Network_Reply {
			if strings.has_suffix(res.url, "/server-error") {
				return network_reply_status(500)
			}
			return Network_Reply_Refused{}
		},
	})
	defer network_destroy(&network)
	Asked :: struct {
		path:     string,
		priority: Resource_Priority,
		order:    u32,
	}
	asked := [5]Asked {
		{"/third", .Regular, 7},
		{"/last", .Low, 0},
		{"/server-error", .Regular, 0},
		{"/first", .Regular, 2},
		{"/second", .Regular, 2},
	}
	requests: [5]Request
	defer for &request_ in requests {
		request_destroy(&request_)
	}
	for a, i in asked {
		res := resource(a.path)
		defer resource_destroy(&res)
		resource_set_priority(&res, a.priority)
		request_order_set(&res.order, a.order)
		answers: Answers
		requests[i], answers = network_request(&network, &res)
		support.arc_release(answers)
	}
	network_run(&network)
	testing.expect_value(t, len(server_requested(network.server)), 5)

	in_order := []string{url("/first"), url("/second"), url("/third"), url("/last")}
	for _ in 0 ..< 2 {
		network_status_reachable(network.status)
		network_run(&network)
		expect_requested(t, &network, in_order)
	}
}

// The network becoming reachable leaves alone a request that waits for room,
// or for the resource transform's answer, to its retry.
@(test)
port__storage__online_file_source__reachability_leaves_a_waiting_retry_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		network := scripted(refused, hold)
		defer network_destroy(&network)
		online_file_source_set_maximum_concurrent_requests(network.source, 1)
		waiting, answers := request(&network, "/waiting")
		defer support.arc_release(answers)
		defer request_destroy(&waiting)
		network_run(&network)
		other, other_answers := request(&network, "/other")
		defer support.arc_release(other_answers)
		defer request_destroy(&other)
		network_run(&network)
		// The retry waits for the room that the other request has.
		network_advance(&network, 1 * time.Second)
		network_status_reachable(network.status)
		network_run(&network)
		answer_in_turn(&network)
		expect_requested(t, &network, {url("/waiting"), url("/other"), url("/waiting")})
		testing.expect_value(t, answers_len(answers), 2)
	}

	network := scripted(refused)
	defer network_destroy(&network)
	calls := support.arc_create(Shared_Atomic_U32{})
	defer support.arc_release(calls)
	online_file_source_set_resource_transform(
		network.source,
		support.arc_closure_create(
			support.arc_clone(calls),
			proc(env: rawptr, _: Kind, _: string, finished: Finished_Callback) {
				finished := finished
				calls := (^^Shared_Atomic_U32)(env)^
				if sync.atomic_add_explicit(&calls.atomic_u32, 1, .Seq_Cst) == 0 {
					support.task_run(&finished, Transform_Result{err = resource_error_make(.Connection, "Offline")})
				} else {
					// Never answered.
					support.task_discard(&finished)
				}
			},
			proc(env: ^^Shared_Atomic_U32) {
				support.arc_release(env^)
			},
		),
	)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	testing.expect_value(t, answers_len(answers), 1)
	network_advance(&network, 1 * time.Second)
	network_status_reachable(network.status)
	network_run(&network)
	testing.expect_value(t, sync.atomic_load_explicit(&calls.atomic_u32, .Seq_Cst), 2)
}

// A revalidation sends the validators of the last copy: those of a response,
// kept by a 304 that repeats none and by an error, until the next response's.
@(test)
port__storage__online_file_source__a_revalidation_sends_the_last_copys_validators :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := scripted(proc() -> Network_Reply {
			reply := network_reply_header(network_reply_ok("one"), "Cache-Control", "max-age=60")
			return network_reply_header(reply, "ETag", "\"a\"")
		}, proc() -> Network_Reply {
			return network_reply_header(network_reply_status(304), "Cache-Control", "max-age=60")
		}, proc() -> Network_Reply {return network_reply_status(500)}, proc() -> Network_Reply {
			reply := network_reply_header(network_reply_ok("two"), "Cache-Control", "max-age=60")
			return network_reply_header(reply, "Last-Modified", "Fri, 01 Jan 2010 10:00:00 GMT")
		}, hold)
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_advance(&network, 60 * time.Second)
	network_advance(&network, 60 * time.Second)
	// The retry of the 500.
	network_advance(&network, 1 * time.Second)
	network_advance(&network, 60 * time.Second)

	sync.guard(&answers.mutex)
	assert_len(t, answers, 4)
	testing.expect(t, response_is_not_modified(&answers.responses[1]))
	testing.expect_value(t, answers.responses[1].etag, "\"a\"")
	assert_error(t, &answers.responses[2], .Server)
	requested := server_requested_resources(network.server)
	defer stub_file_source_resources_destroy(&requested)
	if len(requested) != 5 {
		testing.fail_now(t, fmt.tprintf("%d transfers, not 5", len(requested)))
	}
	testing.expect(t, requested[0].prior == nil)
	for etag, i in ([4]Maybe(string){"\"a\"", "\"a\"", "\"a\"", nil}) {
		prior, ok := requested[i + 1].prior.?
		testing.expectf(t, ok && prior.etag == etag, "transfer %d: %v, not %v", i + 1, prior.etag, etag)
		testing.expectf(t, (prior.modified != nil) == (i == 3), "transfer %d: %v", i + 1, prior.modified)
	}
}

// A response ends a request's run of failures: the backoff starts over.
@(test)
port__storage__online_file_source__a_response_starts_the_backoff_over :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := scripted(refused, refused, proc() -> Network_Reply {
			return network_reply_header(network_reply_ok("Hello World!"), "Cache-Control", "max-age=60")
		}, refused)
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_advance(&network, 1 * time.Second)
	network_advance(&network, 2 * time.Second)
	testing.expect_value(t, answers_len(answers), 3)
	network_advance(&network, 60 * time.Second)
	testing.expect_value(t, answers_len(answers), 4)
	network_advance(&network, 1 * time.Second)
	testing.expect_value(t, answers_len(answers), 5)
	network_advance(&network, 1 * time.Second)
	testing.expect_value(t, answers_len(answers), 5)
	network_advance(&network, 1 * time.Second)
	testing.expect_value(t, answers_len(answers), 6)
}

// A rate limited request retries when the server asked it to, which the source
// counts in whole seconds: after 9 or 10.
@(test)
port__storage__online_file_source__a_rate_limited_request_retries_when_asked :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := scripted(proc() -> Network_Reply {
		return network_reply_header(network_reply_status(429), "Retry-After", "10")
	})
	defer network_destroy(&network)
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_advance(&network, 8 * time.Second)
	testing.expect_value(t, answers_len(answers), 1)
	network_advance(&network, 2 * time.Second)
	testing.expect_value(t, answers_len(answers), 2)
}

// A response that expires sooner than the resource's minimum update interval
// is revalidated after the interval.
@(test)
port__storage__online_file_source__a_revalidation_waits_for_the_minimum_update_interval :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := scripted(proc() -> Network_Reply {
		return network_reply_header(network_reply_ok("Hello World!"), "Cache-Control", "max-age=10")
	})
	defer network_destroy(&network)
	res := resource("/test")
	defer resource_destroy(&res)
	res.minimum_update_interval = 60 * time.Second
	request_, answers := network_request(&network, &res)
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	network_advance(&network, 59 * time.Second)
	testing.expect_value(t, answers_len(answers), 1)
	network_advance(&network, 1 * time.Second)
	testing.expect_value(t, answers_len(answers), 2)
}

// An attempt without a transform starts from the request as it came, without
// the URL and the headers that a transform gave the one before.
@(test)
port__storage__online_file_source__an_attempt_without_the_transform_has_none_of_its_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := scripted(
		proc() -> Network_Reply {return network_reply_status(500)},
		proc() -> Network_Reply {return network_reply_ok("Hello World!")},
	)
	defer network_destroy(&network)
	online_file_source_set_resource_transform(network.source, transform_of(proc(n: u32, finished: Finished_Callback) {
			finished := finished
			headers := make(Http_Headers)
			append(&headers, Http_Headers_Header{strings.clone("X-Token"), strings.clone("a")})
			support.task_run(
				&finished,
				Transform_Result {
					value = {url = strings.clone(url("/changed")), headers = headers, allocator = context.allocator},
				},
			)
		}))
	request_, answers := request(&network, "/test")
	defer support.arc_release(answers)
	defer request_destroy(&request_)
	network_run(&network)
	online_file_source_set_resource_transform(network.source, nil)
	network_run(&network)
	network_advance(&network, 1 * time.Second)
	expect_requested(t, &network, {url("/changed"), url("/test")})
	headers := server_requested_headers(network.server)
	testing.expect_value(t, len(headers), 2)
	for wanted, i in ([2]int{1, 0}) {
		testing.expect_value(t, len(headers[i]), wanted)
	}
	testing.expect_value(t, answers_len(answers), 2)
}

// Only a 404 is logged, with its URL.
@(test)
port__storage__online_file_source__a_missing_resource_is_logged :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	for status in ([2]proc() -> Network_Reply{proc() -> Network_Reply {return network_reply_status(404)}, proc() -> Network_Reply {return network_reply_status(500)}}) {
		network := scripted(status)
		defer network_destroy(&network)
		request_, answers := request(&network, "/test")
		defer support.arc_release(answers)
		defer request_destroy(&request_)
		network_run(&network)
		testing.expect_value(t, answers_len(answers), 1)
	}
	line := fmt.tprintf("The resource wasn't found url=%s", url("/test"))
	testing.expect_value(t, log_capture_count(&logs, .Error, LOG_TARGET_GENERAL, line), 1)
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
}

// The source takes what may come from the network and isn't an asset or a
// file.
@(test)
port__storage__online_file_source__which_resources_it_can_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	network := hello()
	defer network_destroy(&network)
	Case :: struct {
		url:            string,
		loading_method: Loading_Method,
		can_request:    bool,
	}
	cases := []Case {
		{"http://example.invalid/", .All, true},
		{"http://example.invalid/", .Network_Only, true},
		{"http://example.invalid/", .Cache_Only, false},
		{"asset://a", .All, false},
		{"file://a", .All, false},
		{"custom://a", .All, true},
	}
	for c in cases {
		res := resource_make(.Unknown, c.url)
		defer resource_destroy(&res)
		res.loading_method = c.loading_method
		got := file_source_can_request(&network.source.file_source, &res)
		testing.expectf(t, got == c.can_request, "%s, %v: %v", c.url, c.loading_method, got)
	}
}

// An invalid `User-Agent` is an error, and a valid one a source.
@(test)
port__storage__online_file_source__a_user_agent_is_validated :: proc(t: ^testing.T) {
	testkit.begin(t)
	none, err := online_file_source_with_user_agent(
		support.arc_create(network_status_make(), network_status_destroy),
		"a\nb",
	)
	testing.expect(t, none == nil)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_Argument)
	}
	source, none_err := online_file_source_with_user_agent(
		support.arc_create(network_status_make(), network_status_destroy),
		"an app/1.0",
	)
	testing.expect(t, none_err == nil)
	defer support.arc_release(source)
	testing.expect_value(t, support.arc_strong_count(source), 1)
}
