#+test
#+private file
package mln_ffi_c

import "core:c/libc"
@(require) import "core:os" // darwin
@(require) import "core:sys/posix" // darwin
import "core:testing"
import "core:thread"
import "mln:support/testkit"

diagnostic :: proc() -> ^mln_diagnostic {
	diagnostic_ := new(mln_diagnostic)
	diagnostic_.size = size_of(mln_diagnostic)
	diagnostic_.message[0] = 'x'
	diagnostic_.message[1] = 0
	return diagnostic_
}

message :: proc(diagnostic_: ^mln_diagnostic) -> string {
	// `message` holds a NUL within its capacity.
	return string(cstring(&diagnostic_.message[0]))
}

// What a generated shim does, and the body that it calls.
entry :: proc(pointer: ^u8, fail: bool, out_diagnostic: ^mln_diagnostic) -> mln_status {
	body :: proc(pointer: ^u8, fail: bool) -> Error {
		require_non_null(pointer, "pointer") or_return
		if fail {
			return error_make(.Not_Found, "nothing is there")
		}
		return nil
	}
	install_logger()
	if err := refusal(); err != nil {
		return finish(out_diagnostic, err)
	}
	return finish(out_diagnostic, body(pointer, fail))
}

@(test)
export__tests__success_clears_the_diagnostic :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	zero: u8
	testing.expect_value(t, entry(&zero, false, out), mln_status.OK)
	testing.expect_value(t, message(out), "")
}

@(test)
export__tests__a_failure_writes_its_status_and_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	zero: u8
	testing.expect_value(t, entry(&zero, true, out), mln_status.NOT_FOUND)
	testing.expect_value(t, message(out), "nothing is there")
	testing.expect_value(t, entry(&zero, true, nil), mln_status.NOT_FOUND)
}

@(test)
export__tests__a_listed_null_pointer_is_an_invalid_argument :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	testing.expect_value(t, entry(nil, false, out), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, message(out), "pointer must not be null")
}

@(test)
export__tests__a_forbidden_scope_refuses_calls_until_it_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	zero: u8
	{
		forbid_reentry_enter("outer callback")
		{
			forbid_reentry_enter("inner callback")
			testing.expect_value(t, entry(&zero, false, out), mln_status.INVALID_STATE)
			testing.expect_value(t, message(out), "inner callback")
		}
		testing.expect_value(t, entry(&zero, false, out), mln_status.INVALID_STATE)
		testing.expect_value(t, message(out), "outer callback")
		// Another thread isn't in the scope.
		status_ := mln_status.BUSY
		other := thread.create_and_start_with_poly_data(&status_, proc(status_: ^mln_status) {
				zero: u8
				status_^ = entry(&zero, false, nil)
			}, init_context = context)
		thread.join(other)
		thread.destroy(other)
		testing.expect_value(t, status_, mln_status.OK)
	}
	testing.expect_value(t, entry(&zero, false, out), mln_status.OK)
}

// An entry point's temp memory is its thread's scratch arena, which each call
// empties, also one that a callback inside another call makes.
@(test)
port__export__each_call_empties_its_scratch :: proc(t: ^testing.T) {
	testkit.begin(t)
	call :: proc "c" (nested: bool) -> uint {
		context = entry_context()
		scratch := scratch_guard()
		text := make([]u8, 1024, context.temp_allocator)
		text[0] = 'x'
		used := scratch.arena.total_used
		if nested {
			used = call(false)
			if text[0] != 'x' {
				return 0
			}
		}
		return used
	}
	first := call(false)
	testing.expect(t, first >= 1024)
	testing.expect_value(t, call(false), first)
	testing.expect(t, call(true) > first)
	testing.expect_value(t, call(false), first)
}

when ODIN_OS == .Darwin {
	foreign import libsystem "system:System"

	// <malloc/malloc.h>
	Malloc_Statistics :: struct {
		blocks_in_use:   u32,
		size_in_use:     uint,
		max_size_in_use: uint,
		size_allocated:  uint,
	}

	@(default_calling_convention = "c")
	foreign libsystem {
		// A nil `zone` sums every zone.
		malloc_zone_statistics :: proc(zone: rawptr, stats: ^Malloc_Statistics) ---
	}

	// The bytes of the process's live blocks.
	heap_in_use :: proc() -> int {
		statistics: Malloc_Statistics
		malloc_zone_statistics(nil, &statistics)
		return int(statistics.size_in_use)
	}
}

// A thread that the host created frees what a call left for the thread as it
// ends: the scratch arena, and the temp arenas that core:os keeps for each
// thread. The test counts the bytes of a process of its own, as other tests
// allocate too.
@(test)
port__export__a_host_thread_frees_its_temp_memory :: proc(t: ^testing.T) {
	testkit.begin(t)
	when ODIN_OS == .Darwin {
		if !testkit.in_child_run() {
			run_, ok := testkit.child_run(t, {#procedure})
			if !ok do return
			testing.expectf(t, run_.exited && run_.exit_code == 0, "%s", run_.output)
			return
		}
		round :: proc(t: ^testing.T) {
			host_thread: posix.pthread_t
			errno := posix.pthread_create(&host_thread, nil, proc "c" (_: rawptr) -> rawptr {
					context = entry_context()
					_ = scratch_guard()
					_, _ = os.lookup_env("MLN_NO_SUCH_VARIABLE", context.temp_allocator)
					return nil
				}, nil)
			if testing.expect_value(t, errno, posix.Errno.NONE) {
				posix.pthread_join(host_thread, nil)
			}
		}
		ROUNDS :: 64
		round(t)
		before := heap_in_use()
		for _ in 0 ..< ROUNDS {
			round(t)
		}
		growth := heap_in_use() - before
		// The smaller of the two is an arena's block of 16 KiB.
		testing.expectf(t, growth < ROUNDS * 4096, "%d bytes leaked in %d threads", growth, ROUNDS)
	}
}

// The exit status of the child below once its host's handler saw exit begin.
EXIT_SEEN :: 42

// Exit handlers run in reverse order, so one that the host registered before
// the library's sees that exit began. A child exits, as exit ends the process.
@(test)
port__process_exit__exit_is_seen_by_earlier_handlers :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		_ = libc.atexit(proc "c" () {
			context = library_context()
			libc._Exit(EXIT_SEEN if exiting() else libc.EXIT_FAILURE)
		})
		watch()
		watch()
		if testing.expect(t, !exiting()) {
			libc.exit(libc.EXIT_SUCCESS)
		}
		return
	}
	run_, ok := testkit.child_run(t, {#procedure})
	if !ok {
		return
	}
	testing.expectf(
		t,
		run_.exited && run_.exit_code == EXIT_SEEN,
		"the child exited with %d:\n%s",
		run_.exit_code,
		run_.output,
	)
}
