#+test
#+private file
package mln_support

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "mln:support/testkit"

@(test)
port__thread_destructors__run_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 0
	thread_destructor_register({
		run = proc(data: rawptr) {(^int)(data)^ += 1},
		data = &count,
	})
	run_thread_destructors()
	run_thread_destructors()
	testing.expect_value(t, count, 1)
}

Order :: struct {
	ran:  [dynamic]int, // Owned.
	late: ^Step, // registered by step 1 while destructors run
}

Step :: struct {
	order: ^Order,
	id:    int,
}

record :: proc(data: rawptr) {
	s := (^Step)(data)
	append(&s.order.ran, s.id)
	if s.id == 1 {
		thread_destructor_register({run = record, data = s.order.late})
	}
}

@(test)
port__thread_destructors__run_last_first_and_late_registrations_run_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	order := Order{}
	defer delete(order.ran)
	late := Step{&order, 3}
	order.late = &late
	steps := [3]Step{{&order, 0}, {&order, 1}, {&order, 2}}
	for &s in steps {
		thread_destructor_register({run = record, data = &s})
	}
	run_thread_destructors()
	testing.expect_value(t, len(order.ran), 4)
	testing.expect_value(t, order.ran[0], 2)
	testing.expect_value(t, order.ran[1], 1)
	testing.expect_value(t, order.ran[2], 3) // registered by 1, so before 0
	testing.expect_value(t, order.ran[3], 0)
}

Host :: struct {
	runs: int, // atomic
}

// A thread the host created, which never calls `run_thread_destructors`.
host_thread :: proc "c" (arg: rawptr) -> rawptr {
	context = thread_context(heap_allocator())
	thread_destructor_register({
		run = proc(data: rawptr) {sync.atomic_add(&(^Host)(data).runs, 1)},
		data = arg,
	})
	thread_destructor_register({
		run = proc(data: rawptr) {sync.atomic_add(&(^Host)(data).runs, 10)},
		data = arg,
	})
	return nil
}

@(test)
port__thread_destructors__host_threads_run_them_at_exit :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := Host{}
	th: posix.pthread_t
	testing.expect_value(t, posix.pthread_create(&th, nil, host_thread, &host), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_join(th, nil), posix.Errno.NONE)
	testing.expect_value(t, sync.atomic_load(&host.runs), 11)
}

// What a host's thread leaves in its `@(thread_local)` variables.
@(thread_local)
host_value: int

// What `value_thread` and its destructor work with.
Value_Host :: struct {
	read:        int, // what the destructor read from `host_value`
	late:        int, // what the one it registered read
	// The backing of the thread's temp allocator.
	temp:        mem.Tracking_Allocator,
	temp_blocks: int, // blocks the thread's temp allocator had before it ended
}

// A thread the host created that leaves a thread-local value and temp memory.
value_thread :: proc "c" (arg: rawptr) -> rawptr {
	context = thread_context(heap_allocator())
	host := (^Value_Host)(arg)
	runtime.default_temp_allocator_init(
		&runtime.global_default_temp_allocator_data,
		4096,
		mem.tracking_allocator(&host.temp),
	)
	_ = make([]u8, 100, context.temp_allocator)
	host.temp_blocks = len(host.temp.allocation_map)
	host_value = 42
	thread_destructor_register({
		run = proc(data: rawptr) {
			(^Value_Host)(data).read = host_value
			host_value += 1
			thread_destructor_register({
				run = proc(data: rawptr) {(^Value_Host)(data).late = host_value},
				data = data,
			})
		},
		data = arg,
	})
	return nil
}

// Destructors run while the thread still has its `@(thread_local)` variables:
// one that finds what it frees through such a variable would leak it otherwise,
// as would the thread's temp allocator, which is one.
@(test)
port__thread_destructors__host_threads_run_them_before_thread_locals_go :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := Value_Host{}
	mem.tracking_allocator_init(&host.temp, heap_allocator(), heap_allocator())
	defer mem.tracking_allocator_destroy(&host.temp)
	th: posix.pthread_t
	testing.expect_value(t, posix.pthread_create(&th, nil, value_thread, &host), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_join(th, nil), posix.Errno.NONE)
	testing.expect_value(t, host.read, 42)
	testing.expect_value(t, host.late, 43)
	testing.expect_value(t, host.temp_blocks, 1)
	testing.expect_value(t, len(host.temp.allocation_map), 0)
}

// The library's own threads run theirs before they end, and their exit runs
// none again.
@(test)
port__thread_destructors__a_thread_that_ran_them_runs_none_at_exit :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := Host{}
	th: posix.pthread_t
	entry :: proc "c" (arg: rawptr) -> rawptr {
		host_thread(arg)
		context = thread_context(heap_allocator())
		run_thread_destructors()
		return nil
	}
	testing.expect_value(t, posix.pthread_create(&th, nil, entry, &host), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_join(th, nil), posix.Errno.NONE)
	testing.expect_value(t, sync.atomic_load(&host.runs), 11)
}

@(test)
port__thread_destructors__a_thread_without_registrations_runs_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	th := thread.create_and_start(proc() {
		run_thread_destructors()
		run_thread_destructors()
	})
	thread.join(th)
	thread.destroy(th)
	run_thread_destructors() // this thread's list is empty too
}
