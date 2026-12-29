#+test
#+private file
package mln_ffi_c

// What the tests of completion.odin, delivery.odin and callback.odin leave out:
// what each value lends, a reply that no command accepts, when a queue wakes
// its host, and what a dispatch or a release from inside a queued call does.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_runtime "mln:ffi/runtime"
import "mln:support"
import "mln:support/testkit"

expect_none :: proc(t: ^testing.T, value: Completion_Value, loc := #caller_location) {
	value := value
	defer completion_value_destroy(&value)
	testing.expect_value(t, completion_value_lend(&value), Strided{}, loc = loc)
}

expect_items :: proc(t: ^testing.T, value: Completion_Value, expected: []$T, loc := #caller_location) {
	value := value
	defer completion_value_destroy(&value)
	lent := completion_value_lend(&value)
	testing.expect_value(t, lent.stride, u32(size_of(T)), loc = loc)
	if testing.expect_value(t, lent.count, len(expected), loc = loc) {
		items := slice.from_ptr((^T)(lent.items), len(expected))
		testing.expectf(t, slice.equal(items, expected), "expected %v, got %v", expected, items, loc = loc)
	}
}

@(test)
port__completion__each_value_lends_its_items_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	a, b := mln_screen_point{1, 2}, mln_screen_point{3, 4}
	expect_none(t, {})
	expect_none(t, maybe_completion_value(Maybe(mln_screen_point){}))
	expect_items(t, plain_completion_value(a), []mln_screen_point{a})
	expect_items(t, maybe_completion_value(Maybe(mln_screen_point)(b)), []mln_screen_point{b})
	expect_items(t, array_completion_value([2]mln_screen_point{a, b}), []mln_screen_point{a, b})
	expect_items(t, u32_completion_value(7), []u32{7})
}

@(test)
port__completion__text_lends_one_view_that_ends_before_a_nul :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := lent_text_completion_value(lent_text_make("roads"))
	defer completion_value_destroy(&value)
	items := completion_value_lend(&value)
	testing.expect_value(t, items.count, 1)
	testing.expect_value(t, items.stride, u32(size_of(mln_buffer_view)))
	view := (^mln_buffer_view)(items.items)^
	testing.expect_value(t, string(([^]u8)(view.data)[:view.size + 1]), "roads\x00")
}

record :: proc "c" (user_data: rawptr, _: ^mln_completion_result) {
	context = library_context()
	log_record(User_Data(user_data), 'c')
}

// A command that fails as it is submitted drops its reply: the completion stays
// the caller's, and what `finish` captured is dropped once.
@(test)
port__completion__a_dropped_reply_leaves_its_completion_with_the_caller :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	descriptor := mln_completion {
		size              = size_of(mln_completion),
		callback          = record,
		user_data         = log_pointer(&log_, '1'),
		release_user_data = log_release,
	}
	pending, err := pending_completion_optional(&descriptor)
	if !testing.expect(t, err == nil && pending != nil) {
		return
	}
	finish := support.task_make(log_user_data(&log_, 'f'), proc(user_data: ^User_Data, _: ^Reply_Call(struct {})) {
		log_record(user_data^, 'c')
	}, proc(user_data: ^User_Data) {
		log_record(user_data^, 'd')
	})
	reply_ := reply(pending, finish)
	mln_runtime.reply_destroy(&reply_)
	testing.expect_value(t, log_take(&log_), "fd")
}

// What a completion saw of a failure.
Failure :: struct {
	calls:      int,
	releases:   int,
	status:     mln_status,
	buffer:     [64]u8,
	length:     int,
	terminated: bool,
	valueless:  bool,
}

record_failure :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
	self := (^Failure)(user_data)
	self.calls += 1
	self.status = result.status
	bytes_ := ([^]u8)(result.diagnostic.data)
	self.length = min(int(result.diagnostic.size), len(self.buffer))
	copy(self.buffer[:], bytes_[:self.length])
	self.terminated = bytes_[result.diagnostic.size] == 0
	self.valueless = result.value == nil && result.value_count == 0 && result.value_size == 0
}

// The library's errors live in temp memory: a queued call holds a copy, which
// outlives the call that failed.
@(test)
port__completion__a_queued_failure_keeps_its_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	queue_handle := queue_()
	seen_: Failure
	descriptor := mln_completion {
		size = size_of(mln_completion),
		callback = record_failure,
		user_data = &seen_,
		release_user_data = proc "c" (user_data: rawptr) {(^Failure)(user_data).releases += 1},
		queue = queue_handle,
	}
	{
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		pending, err := pending_completion_make(&descriptor)
		if !testing.expect(t, err == nil) {
			return
		}
		failure := error_make(.Not_Found, fmt.tprintf("no region %d", 7))
		completion_complete(pending_completion_accept(pending), {}, failure, Generations{})
	}
	// Written over the error, were it still in temp memory.
	junk := make([]u8, 4096, context.temp_allocator)
	slice.fill(junk, 'x')
	testing.expect_value(t, seen_.calls, 0)
	testing.expect_value(t, _export_mln_delivery_queue_dispatch(queue_handle, nil), mln_status.OK)
	testing.expect_value(t, seen_.calls, 1)
	testing.expect_value(t, seen_.releases, 1)
	testing.expect_value(t, seen_.status, mln_status.NOT_FOUND)
	testing.expect_value(t, string(seen_.buffer[:seen_.length]), "no region 7")
	testing.expect(t, seen_.terminated)
	testing.expect(t, seen_.valueless)
	tests_dispose(queue_handle)
}

dispatch :: proc(queue_handle: mln_delivery_queue) -> mln_status {
	return _export_mln_delivery_queue_dispatch(queue_handle, nil)
}

// A call that records `kind`, and that records 'd' when it is discarded.
recording :: proc(tag: User_Data, kind: rune) -> Call {
	Captures :: struct {
		tag:  User_Data,
		kind: rune,
	}
	return support.job_make(Captures{tag, kind}, proc(captured: ^Captures) {
		log_record(captured.tag, captured.kind)
	}, proc(captured: ^Captures) {
		log_record(captured.tag, 'd')
	})
}

// Queues `call`, which it takes ownership of, and returns whether the queue
// took it.
push :: proc(queue_handle: mln_delivery_queue, call: Call, loc := #caller_location) -> bool {
	resolved, err := delivery_resolve(queue_handle)
	fmt.assertf(err == nil, "the handle names no queue", loc = loc)
	defer support.arc_release(resolved)
	return queue_push(resolved, call)
}

@(test)
port__delivery__a_queue_wakes_its_host_once_until_a_dispatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	tag := log_user_data(&log_, 'c')
	queue_handle, wakes := queue_with_abandon(nil)
	testing.expect_value(t, sync.atomic_load(wakes), 0)
	testing.expect(t, push(queue_handle, recording(tag, '1')))
	testing.expect(t, push(queue_handle, recording(tag, '2')))
	testing.expect_value(t, sync.atomic_load(wakes), 1)
	testing.expect_value(t, dispatch(queue_handle), mln_status.OK)
	testing.expect_value(t, log_take(&log_), "c1cdc2cd")
	testing.expect_value(t, dispatch(queue_handle), mln_status.OK)
	testing.expect_value(t, sync.atomic_load(wakes), 1)
	testing.expect(t, push(queue_handle, recording(tag, '3')))
	testing.expect_value(t, sync.atomic_load(wakes), 2)
	tests_dispose(queue_handle)
	testing.expect_value(t, log_take(&log_), "cd")
}

@(test)
port__delivery__a_dispatch_inside_a_call_leaves_its_calls_to_the_running_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	Captures :: struct {
		t:            ^testing.T,
		queue_handle: mln_delivery_queue,
		tag:          User_Data,
	}
	captures := Captures{t, queue_(), log_user_data(&log_, 'c')}
	push(captures.queue_handle, support.job_make(captures, proc(captured: ^Captures) {
			push(captured.queue_handle, support.job_make(captured.tag, proc(tag: ^User_Data) {
					log_record(tag^, 'n')
				}))
			testing.expect_value(captured.t, dispatch(captured.queue_handle), mln_status.BUSY)
			log_record(captured.tag, 'o')
		}))
	testing.expect_value(t, dispatch(captures.queue_handle), mln_status.OK)
	testing.expect_value(t, log_take(&log_), "cocn")
	// The dispatch ended: another may run.
	testing.expect_value(t, dispatch(captures.queue_handle), mln_status.OK)
	tests_dispose(captures.queue_handle)
}

@(test)
port__delivery__a_release_inside_a_call_discards_the_calls_after_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	tag := log_user_data(&log_, 'c')
	queue_handle := queue_()
	resolved, err := delivery_resolve(queue_handle)
	if !testing.expect(t, err == nil) {
		return
	}
	defer support.arc_release(resolved)
	push(queue_handle, support.job_make(queue_handle, proc(queue_handle: ^mln_delivery_queue) {
			tests_dispose(queue_handle^)
		}))
	push(queue_handle, recording(tag, '1'))
	push(queue_handle, recording(tag, '2'))
	testing.expect_value(t, dispatch(queue_handle), mln_status.OK)
	testing.expect_value(t, log_take(&log_), "cdcd")
	// A closed queue discards a call at once.
	testing.expect(t, !queue_push(resolved, recording(tag, '3')))
	testing.expect_value(t, log_take(&log_), "cd")
	testing.expect_value(t, dispatch(queue_handle), mln_status.INVALID_STATE)
}

@(test)
port__delivery__a_queue_checks_its_options_and_its_out_handle :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	diagnostic_ := sized(mln_diagnostic)
	refused :: proc(t: ^testing.T, options: ^mln_delivery_queue_options, out: ^mln_delivery_queue, text: string) {
		diagnostic_ := sized(mln_diagnostic)
		status_ := _export_mln_delivery_queue_create(options, out, &diagnostic_)
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
		message_ := string(cstring(&diagnostic_.message[0]))
		testing.expect(t, strings.contains(message_, text), message_)
	}
	options := mln_delivery_queue_options {
		size = size_of(mln_delivery_queue_options),
		wake = {callback = log_wake, user_data = log_pointer(&log_, 'w'), release_user_data = log_release},
	}
	queue_handle := mln_delivery_queue(NULL)
	named := options
	named.wake.queue = queue_()
	refused(t, &named, &queue_handle, "a delivery queue's own wake must not name a queue")
	small := options
	small.size = 4
	refused(t, &small, &queue_handle, "size is too small")
	refused(t, &options, nil, "out_queue")
	testing.expect_value(t, queue_handle, mln_delivery_queue(NULL))
	set := mln_delivery_queue(1)
	refused(t, &options, &set, "out_queue")
	// Each left the wake's user data with the caller.
	testing.expect_value(t, log_take(&log_), "")

	testing.expect_value(t, _export_mln_delivery_queue_create(&options, &queue_handle, &diagnostic_), mln_status.OK)
	tag := log_user_data(&log_, 'c')
	push(queue_handle, recording(tag, '1'))
	testing.expect_value(t, log_take(&log_), "ww")
	// The wake's release comes before the calls' cleanup.
	tests_dispose(queue_handle)
	testing.expect_value(t, log_take(&log_), "wrcd")
	tests_dispose(named.wake.queue)
}

// A queued wake whose queue closed keeps no call pending, and lets go of its
// user data through the queue's abandon hook.
@(test)
port__callback__a_wake_on_a_closed_queue_is_silent :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle, _ := queue_with_abandon(log_abandon)
	wake, err := wake_make(
		&mln_wake {
			callback = log_wake,
			user_data = log_pointer(&log_, 'w'),
			release_user_data = log_release,
			queue = queue_handle,
		},
	)
	if !testing.expect(t, err == nil) {
		return
	}
	wake_accept(&wake)
	tests_dispose(queue_handle)
	wake_notify(&wake)
	testing.expect(t, !wake_withdraw(&wake))
	wake_destroy(&wake)
	testing.expect_value(t, log_take(&log_), "wa")
}

// A registration without a release has nothing to abandon.
@(test)
port__callback__a_registration_without_a_release_is_not_abandoned :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle, _ := queue_with_abandon(log_abandon)
	callback: struct{}
	_, registration, err := registration_make(
		"handler",
		Maybe(struct {})(callback),
		log_pointer(&log_, 'h'),
		nil,
		queue_handle,
	)
	testing.expect(t, err == nil)
	registration_accept(&registration)
	registration_deliver(&registration, support.task_from_proc(proc(data: User_Data) {
			log_record(data, 'c')
		}))
	tests_dispose(queue_handle)
	registration_destroy(&registration)
	testing.expect_value(t, log_take(&log_), "")
}
