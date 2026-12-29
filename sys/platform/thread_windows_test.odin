#+build windows
#+test
#+private file
package mln_sys_platform

import "base:runtime"
import win32 "core:sys/windows"
import "core:testing"
import "mln:support/testkit"

@(test)
port__platform__a_display_thread_runs_ahead_of_normal_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What the thread read after it asked for each priority.
	levels: [2]win32.c_int
	thread, err := thread_start(1 << 20, proc "c" (data: rawptr) -> rawptr {
			context = runtime.default_context()
			levels := (^[2]win32.c_int)(data)
			thread_set_priority(true)
			levels[0] = win32.GetThreadPriority(win32.GetCurrentThread())
			thread_set_priority(false)
			levels[1] = win32.GetThreadPriority(win32.GetCurrentThread())
			return nil
		}, &levels)
	testing.expect_value(t, err, NO_ERROR)
	testing.expect_value(t, thread_join(thread), NO_ERROR)
	testing.expect_value(t, levels, [2]win32.c_int{win32.THREAD_PRIORITY_ABOVE_NORMAL, win32.THREAD_PRIORITY_NORMAL})
}

@(test)
port__platform__a_long_thread_name_ends_at_a_character :: proc(t: ^testing.T) {
	testkit.begin(t)
	Name :: struct {
		buf:    [64]u8,
		length: int,
	}
	name: Name
	thread, err := thread_start(1 << 20, proc "c" (data: rawptr) -> rawptr {
			context = runtime.default_context()
			name := (^Name)(data)
			thread_set_name("xx€€€€€€€€€€€€€€€€€€€€€€")
			name.length = len(thread_name(&name.buf))
			free_all(context.temp_allocator)
			return nil
		}, &name)
	testing.expect_value(t, err, NO_ERROR)
	testing.expect_value(t, thread_join(thread), NO_ERROR)
	// Two bytes, and three for each of 20 euro signs.
	testing.expect_value(t, name.length, 62)
}
