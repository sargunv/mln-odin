#+build linux:android
#+test
#+private file
package mln_engine

import "core:fmt"
import "core:sync"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// What the workers of a pool meet at. Outlives the pool.
Gate :: struct {
	entered: sync.Sema,
	release: sync.One_Shot_Event,
	done:    sync.Sema,
}

@(test)
storage__http_transport__tests__blocking_pool_spawns_workers_lazily_up_to_cap :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	gate: Gate
	handler := support.arc_closure_create(&gate, proc(env: rawptr, request: Transfer_Request) {
		gate := (^^Gate)(env)^
		sync.sema_post(&gate.entered)
		sync.one_shot_event_wait(&gate.release)
		allocator := support.process_allocator()
		transfer_request_finish(
			request,
			{value = {status = 204, headers = make(Http_Headers, allocator), allocator = allocator}},
			allocator,
		)
	})
	pool := blocking_http_pool_make(3, handler)
	defer blocking_http_pool_destroy(&pool)
	testing.expect_value(t, blocking_http_pool_worker_count(&pool), 0)

	// Start 4 concurrent requests against a cap of 3: exactly 3 workers spawn.
	requests: [4]Request
	defer for &request in requests {
		request_destroy(&request)
	}
	for &request, i in requests {
		transfer: Transfer_Request
		transfer, request = transfer_request_answered(
			resource_style(fmt.tprintf("http://example.invalid/%d", i)),
			support.closure_create(&gate, proc(env: rawptr, response: Response) {
					response := response
					response_destroy(&response)
					sync.sema_post(&(^^Gate)(env)^.done)
				}),
		)
		blocking_http_pool_start(&pool, transfer)
	}
	sync.sema_wait(&gate.entered)
	sync.sema_wait(&gate.entered)
	sync.sema_wait(&gate.entered)
	testing.expect_value(t, blocking_http_pool_worker_count(&pool), 3)

	// Unblock workers so all 4 requests complete without spawning a 4th thread.
	sync.one_shot_event_signal(&gate.release)
	for _ in requests {
		sync.sema_wait(&gate.done)
	}
	testing.expect_value(t, blocking_http_pool_worker_count(&pool), 3)
}
