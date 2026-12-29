#+test
#+private file
package mln_engine

import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

Shared_Atomic_Usize :: struct {
	using arc:    support.Arc,
	atomic_usize: int, // atomic
}

load :: proc(count: ^Shared_Atomic_Usize) -> int {
	return sync.atomic_load_explicit(&count.atomic_usize, .Seq_Cst)
}

// A callback that counts its responses in `count`, of which it holds a
// reference. The caller owns both.
counter :: proc() -> (count: ^Shared_Atomic_Usize, callback: Callback) {
	count = support.arc_create(Shared_Atomic_Usize{})
	counted := support.arc_clone(count)
	callback = support.closure_create(counted, proc(env: rawptr, response: Response) {
		response := response
		defer response_destroy(&response)
		sync.atomic_add_explicit(&(^^Shared_Atomic_Usize)(env)^.atomic_usize, 1, .Seq_Cst)
	}, proc(env: ^^Shared_Atomic_Usize) {
		support.arc_release(env^)
	})
	return count, callback
}

// Takes ownership of `callback`.
once :: proc(callback: Callback) -> support.Task(Response) {
	return support.task_make(callback, proc(callback: ^Callback, response: Response) {
		callback.call(callback.env, response)
	}, proc(callback: ^Callback) {
		support.closure_destroy(callback)
	})
}

// A task that adds one to `count`, of which it holds a reference.
counting_task :: proc(count: ^Shared_Atomic_Usize) -> support.Job {
	return support.job_make(support.arc_clone(count), proc(count: ^^Shared_Atomic_Usize) {
		sync.atomic_add_explicit(&count^.atomic_usize, 1, .Seq_Cst)
	}, proc(count: ^^Shared_Atomic_Usize) {
		support.arc_release(count^)
	})
}

// A request for one response ends at it: the responder sees it
// cancelled, and a second response goes nowhere.
@(test)
storage__request__tests__a_once_request_ends_at_its_response :: proc(t: ^testing.T) {
	testkit.begin(t)
	responses, callback := counter()
	defer support.arc_release(responses)
	request, responder := request_once(once(callback))
	defer responder_destroy(&responder)
	testing.expect(t, !responder_is_cancelled(&responder))
	responder_send(&responder, response_no_content())
	testing.expect(t, responder_is_cancelled(&responder))
	responder_send(&responder, response_no_content())
	testing.expect_value(t, load(responses), 1)
	request_destroy(&request)
}

// No response reaches the callback after the request is destroyed, and that
// releases the callback without waiting for the responders.
@(test)
storage__request__tests__a_dropped_request_answers_nothing_more :: proc(t: ^testing.T) {
	testkit.begin(t)
	responses, callback := counter()
	defer support.arc_release(responses)
	request, responder := request_make(callback)
	defer responder_destroy(&responder)
	responder_send(&responder, response_no_content())
	request_destroy(&request)
	responder_send(&responder, response_no_content())
	testing.expect_value(t, load(responses), 1)
	testing.expectf(t, support.arc_strong_count(responses) == 1, "the callback went with the request")
}

Shared_Slot :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	request:   Maybe(Request), // guarded by mutex. Owned.
}

// Takes the request out of the slot. The caller owns it.
slot_take :: proc(slot: ^Shared_Slot) -> (request: Request, ok: bool) {
	sync.mutex_lock(&slot.mutex)
	defer sync.mutex_unlock(&slot.mutex)
	defer slot.request = nil
	return slot.request.?
}

// A callback may destroy its own request, which cancels it without
// waiting for the call that destroys it.
@(test)
storage__request__tests__a_callback_drops_its_own_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := support.arc_create(Shared_Slot{}, proc(self: ^Shared_Slot) {
		if request, ok := slot_take(self); ok {
			request_destroy(&request)
		}
	})
	defer support.arc_release(slot)
	held := support.arc_clone(slot)
	request, responder := request_make(support.closure_create(held, proc(env: rawptr, response: Response) {
			response := response
			defer response_destroy(&response)
			if request, ok := slot_take((^^Shared_Slot)(env)^); ok {
				request_destroy(&request)
			}
		}, proc(env: ^^Shared_Slot) {
			support.arc_release(env^)
		}))
	defer responder_destroy(&responder)
	sync.mutex_lock(&slot.mutex)
	slot.request = request
	sync.mutex_unlock(&slot.mutex)
	responder_send(&responder, response_no_content())
	testing.expect(t, responder_is_cancelled(&responder))
	_, ok := slot_take(slot)
	testing.expect(t, !ok)
}

// The last responder releases the callback, though the request lives on.
@(test)
port__storage__request__the_last_responder_releases_the_callback :: proc(t: ^testing.T) {
	testkit.begin(t)
	responses, callback := counter()
	defer support.arc_release(responses)
	request, responder := request_make(callback)
	defer request_destroy(&request)
	again := responder_clone(&responder)
	responder_destroy(&responder)
	testing.expect_value(t, support.arc_strong_count(responses), 2)
	responder_send(&again, response_no_content())
	testing.expect_value(t, load(responses), 1)
	responder_destroy(&again)
	responder_destroy(&again)
	testing.expect_value(t, support.arc_strong_count(responses), 1)
}

// A request for one response that gets none discards its callback, from
// either side.
@(test)
port__storage__request__an_unanswered_once_request_discards_its_callback :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		responses, callback := counter()
		defer support.arc_release(responses)
		request, responder := request_once(once(callback))
		request_destroy(&request)
		testing.expect_value(t, support.arc_strong_count(responses), 1)
		responder_destroy(&responder)
		testing.expect_value(t, load(responses), 0)
	}
	{
		responses, callback := counter()
		defer support.arc_release(responses)
		request, responder := request_once(once(callback))
		responder_destroy(&responder)
		testing.expect_value(t, support.arc_strong_count(responses), 1)
		request_destroy(&request)
		testing.expect_value(t, load(responses), 0)
	}
}

// Destroying a request runs the responder's cancel hook, once; one set later
// runs at once, and one it replaces, or that the request ends without, is
// discarded.
@(test)
port__storage__request__a_cancelled_request_runs_its_hook_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	cancels := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(cancels)
	responses, callback := counter()
	defer support.arc_release(responses)
	request, responder := request_make(callback)
	responder_on_cancel(&responder, counting_task(cancels))
	testing.expect_value(t, support.arc_strong_count(cancels), 2)
	responder_on_cancel(&responder, counting_task(cancels))
	testing.expect_value(t, support.arc_strong_count(cancels), 2)
	testing.expect_value(t, load(cancels), 0)
	request_destroy(&request)
	request_destroy(&request)
	testing.expect_value(t, load(cancels), 1)
	testing.expect_value(t, support.arc_strong_count(cancels), 1)
	responder_on_cancel(&responder, counting_task(cancels))
	testing.expect_value(t, load(cancels), 2)
	testing.expect_value(t, support.arc_strong_count(cancels), 1)
	responder_destroy(&responder)
	testing.expect_value(t, load(cancels), 2)
}

// A file source that keeps the responder of its last request.
Test_Source :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	responder:   Responder, // Owned.
}

@(rodata)
test_source_vtable := File_Source_VTable {
	load = proc(self: ^File_Source, resource: ^Resource, responder: Responder) {
		source := container_of(self, Test_Source, "file_source")
		responder_destroy(&source.responder)
		source.responder = responder
	},
	can_request = proc(self: ^File_Source, resource: ^Resource) -> bool {
		return resource.kind == .Style
	},
}

// A request through a file source reaches its `load`, and the source's
// references end with their last holder.
@(test)
port__storage__file_source__a_request_goes_to_its_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := support.arc_create(Test_Source{}, proc(self: ^Test_Source) {
		responder_destroy(&self.responder)
	})
	source.file_source = {
		owner  = &source.arc,
		vtable = &test_source_vtable,
	}
	file_source := file_source_retain(&source.file_source)
	testing.expect_value(t, support.arc_strong_count(source), 2)
	support.arc_release(source)
	defer file_source_release(file_source)
	testing.expect(t, file_source_retain(nil) == nil)
	file_source_release(nil)

	resource := resource_style("http://example.com/style.json")
	defer resource_destroy(&resource)
	testing.expect(t, file_source_can_request(file_source, &resource))
	testing.expect(t, !file_source_supports_cache_only(file_source))
	responses, callback := counter()
	defer support.arc_release(responses)
	request := file_source_ext_request(file_source, &resource, callback)
	responder_send(&source.responder, response_no_content())
	testing.expect_value(t, load(responses), 1)
	request_destroy(&request)
	testing.expect(t, responder_is_cancelled(&source.responder))
	testing.expect_value(t, support.arc_strong_count(responses), 1)
}

// A callback that destroys its own request is released once its call ends,
// though a responder is left.
@(test)
port__storage__request__a_callback_that_ends_its_request_is_released :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captured :: struct {
		request: ^Request,
		count:   ^Shared_Atomic_Usize, // Strong.
	}
	count := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(count)
	request: Request
	responder: Responder
	request, responder = request_make(
		support.closure_create(Captured{&request, support.arc_clone(count)}, proc(env: rawptr, response: Response) {
				response := response
				defer response_destroy(&response)
				captured := (^Captured)(env)
				request_destroy(captured.request)
				testing_count := support.arc_strong_count(captured.count)
				assert(testing_count == 2, "the callback is there while it runs")
			}, proc(env: ^Captured) {
				support.arc_release(env.count)
			}),
	)
	defer responder_destroy(&responder)
	responder_send(&responder, response_no_content())
	testing.expect_value(t, support.arc_strong_count(count), 1)
}

// The interface's calls reach the slots that a source fills.
@(test)
port__storage__file_source__the_optional_slots_are_called :: proc(t: ^testing.T) {
	testkit.begin(t)
	@(static, rodata)
	cache_only_vtable := File_Source_VTable {
		supports_cache_only = proc(self: ^File_Source) -> bool {return true},
	}
	file_source := File_Source {
		vtable = &cache_only_vtable,
	}
	testing.expect(t, file_source_supports_cache_only(&file_source))

	when HAS_AMBIENT_CACHE {
		// A cache that counts in the resource's order what is put.
		@(static, rodata)
		cache_vtable := Cache_VTable {
			put = proc(self: ^Cache, resource: ^Resource, response: ^Response) {
				request_order_set(&resource.order, 1 if response.no_store else 2)
			},
		}
		header := support.arc_create(Shared_Atomic_Usize{})
		cache := Cache {
			owner  = &header.arc,
			vtable = &cache_vtable,
		}
		testing.expect(t, cache_retain(&cache) == &cache)
		testing.expect_value(t, support.arc_strong_count(header), 2)
		cache_release(&cache)
		cache_release(nil)
		resource := resource_style("a")
		defer resource_destroy(&resource)
		response := response_no_content()
		response.no_store = true
		cache_put(&cache, &resource, &response)
		testing.expect_value(t, request_order_get(&resource.order), 1)
		cache_release(&cache)
	}
}
