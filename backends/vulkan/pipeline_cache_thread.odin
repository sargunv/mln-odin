package mln_backends_vulkan

import "base:runtime"
import "core:strings"
import "core:sys/posix"
import "mln:support"

// The thread of a `Saver`.

// Starts a thread, detached, that runs `saver_run`. It takes over a reference to
// `saver`, and allocates from its allocator. Returns what the system says when it
// can't start the thread, in temp memory; the reference is then still the caller's.
@(private)
@(require_results)
saver_thread_start :: proc(saver: ^Saver) -> (problem: Maybe(string)) {
	entry :: proc "c" (data: rawptr) -> rawptr {
		saver := (^Saver)(data)
		context = support.thread_context(saver.allocator)
		defer {
			support.run_thread_destructors()
			// The temp arenas that core:os keeps for each thread that calls it.
			runtime.run_thread_local_cleaners()
			runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
		}
		saver_run(saver)
		support.arc_release(saver)
		return nil
	}
	thread: posix.pthread_t
	if err := posix.pthread_create(&thread, nil, entry, saver); err != .NONE {
		text := strings.builder_make(context.temp_allocator)
		support.write_rust_os_error(&text, i32(err))
		return strings.to_string(text)
	}
	posix.pthread_detach(thread)
	return nil
}
