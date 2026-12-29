#+test
package mln_ffi_c

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// What a test's callbacks did, as a string of a tag and a kind per call.
//
// A handle whose clones share the text: free each with `log_destroy`. Its
// memory is `support.process_allocator()`'s, as the calls that take it may
// outlive the test.
@(private)
Log :: ^Log_Text // Strong.

@(private)
Log_Text :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	text:      strings.Builder, // Owned. guarded by mutex
}

@(private = "file")
Entry :: struct {
	log: Log, // Owned.
	tag: rune,
}

@(private, require_results)
log_make :: proc() -> Log {
	allocator := support.process_allocator()
	text := Log_Text {
		text = strings.builder_make(allocator),
	}
	return support.arc_create(text, proc(self: ^Log_Text) {
			strings.builder_destroy(&self.text)
		}, allocator)
}

// Another handle to the same text.
@(private, require_results)
log_clone :: proc(self: ^Log) -> Log {
	return support.arc_clone(self^)
}

@(private)
log_destroy :: proc(self: ^Log) {
	support.arc_release(self^)
	self^ = nil
}

// User data that names this log and `tag`. Leaked, as the calls
// that take it may outlive a failing test.
@(private, require_results)
log_user_data :: proc(self: ^Log, tag: rune) -> User_Data {
	return User_Data(log_pointer(self, tag))
}

@(private, require_results)
log_pointer :: proc(self: ^Log, tag: rune) -> rawptr {
	return new_clone(Entry{log = log_clone(self), tag = tag}, support.process_allocator())
}

// The text so far, which leaves the log empty. In temp memory by default.
@(private, require_results)
log_take :: proc(self: ^Log, allocator := context.temp_allocator) -> string {
	sync.mutex_lock(&self^.mutex)
	defer sync.mutex_unlock(&self^.mutex)
	text := strings.clone(strings.to_string(self^.text), allocator)
	strings.builder_reset(&self^.text)
	return text
}

// Every test's user data is an `Entry` from `log_pointer`.
@(private)
log_record :: proc(user_data: User_Data, kind: rune) {
	entry_ := (^Entry)(rawptr(user_data))
	shared := entry_.log
	sync.mutex_lock(&shared.mutex)
	defer sync.mutex_unlock(&shared.mutex)
	strings.write_rune(&shared.text, entry_.tag)
	strings.write_rune(&shared.text, kind)
}

@(private)
log_release :: proc "c" (user_data: rawptr) {
	context = library_context()
	log_record(User_Data(user_data), 'r')
}

@(private)
log_abandon :: proc "c" (user_data: rawptr) {
	context = library_context()
	log_record(User_Data(user_data), 'a')
}

@(private)
log_wake :: proc "c" (user_data: rawptr) {
	context = library_context()
	log_record(User_Data(user_data), 'w')
}

// A queue without a wake.
@(private, require_results)
queue_ :: proc(loc := #caller_location) -> mln_delivery_queue {
	queue_handle := mln_delivery_queue(0)
	status_ := _export_mln_delivery_queue_create(nil, &queue_handle, nil)
	fmt.assertf(status_ == .OK, "mln_delivery_queue_create(): %v", status_, loc = loc)
	return queue_handle
}

// A queue whose wake counts, with `abandon` as its abandon hook. The count is
// read with `sync.atomic_load_explicit`, and leaked.
@(private)
queue_with_abandon :: proc(
	abandon: mln_user_data_release,
	loc := #caller_location,
) -> (
	queue_handle: mln_delivery_queue,
	wakes: ^int, // atomic
) {
	count :: proc "c" (user_data: rawptr) {
		// The counter that `queue_with_abandon` leaked.
		sync.atomic_add_explicit((^int)(user_data), 1, .Seq_Cst)
	}
	wakes = new(int, support.process_allocator())
	options := mln_delivery_queue_options {
		size = size_of(mln_delivery_queue_options),
		wake = {callback = count, user_data = wakes},
		release_abandoned_user_data = abandon,
	}
	status_ := _export_mln_delivery_queue_create(&options, &queue_handle, nil)
	fmt.assertf(status_ == .OK, "mln_delivery_queue_create(): %v", status_, loc = loc)
	return queue_handle, wakes
}

@(private = "file")
dispatch :: proc(queue_handle: mln_delivery_queue) -> mln_status {
	return _export_mln_delivery_queue_dispatch(queue_handle, nil)
}

// Takes ownership of `call`.
@(private = "file")
push :: proc(queue_handle: mln_delivery_queue, call: Call, loc := #caller_location) {
	resolved, err := delivery_resolve(queue_handle)
	fmt.assertf(err == nil, "the handle names no queue", loc = loc)
	defer support.arc_release(resolved)
	fmt.assertf(queue_push(resolved, call), "the queue is closed", loc = loc)
}

@(test)
delivery__tests__callbacks_may_call_the_library_without_deadlocking :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	Captures :: struct {
		t:            ^testing.T,
		queue_handle: mln_delivery_queue,
		other:        mln_delivery_queue,
		tag:          User_Data,
	}
	captures := Captures {
		t = t,
	}
	captures.queue_handle, _ = queue_with_abandon(log_abandon)
	captures.other = queue_()
	captures.tag = log_user_data(&log_, 'c')
	push(
		captures.queue_handle,
		support.job_make(
			captures,
			proc(captured: ^Captures) {
				// Push to, dispatch and release queues from inside a call.
				push(captured.queue_handle, support.job_make(captured.tag, proc(tag: ^User_Data) {
						log_record(tag^, 'n')
					}))
				push(captured.other, support.job_make(captured.tag, proc(tag: ^User_Data) {
						log_record(tag^, 'o')
					}))
				testing.expect_value(captured.t, dispatch(captured.other), mln_status.OK)
				tests_dispose(captured.other)
				_ = queue_()
				log_record(captured.tag, 'c')
			},
		),
	)
	testing.expect_value(t, dispatch(captures.queue_handle), mln_status.OK)
	testing.expect_value(t, log_take(&log_), "cocc")
	// A call queued during a dispatch waits for the next one.
	testing.expect_value(t, dispatch(captures.queue_handle), mln_status.OK)
	testing.expect_value(t, log_take(&log_), "cn")
	tests_dispose(captures.queue_handle)
}
