package mln_support

import "base:runtime"
import "mln:sys/platform"

// What a thread does as it ends: `run(data)` frees what the thread's
// `@(thread_local)` variables own. It runs on that thread with a context whose
// allocator is `heap_allocator()`, so a value from another allocator keeps it
// in `data`.
Thread_Destructor :: struct {
	run:  proc(data: rawptr),
	data: rawptr,
}

// The calling thread's registered destructors. On `heap_allocator()`, which no
// test tracks: a thread's list outlives tests.
@(private = "file", thread_local)
destructors: [dynamic]Thread_Destructor // Owned.

// Whether the calling thread's exit runs `thread_exit`.
@(private = "file", thread_local)
guarded: bool

// Registers `d` to run once when the calling thread ends: from
// `run_thread_destructors` on the library's own threads, else as the thread
// exits, so threads that the host created free their values too, their
// `@(thread_local)` variables still as the thread left them. On macOS `exit`
// runs those of the thread that calls it, before the `atexit` handlers; other
// systems run none when the process ends. Destructors run in reverse
// registration order; one registered while they run runs next.
thread_destructor_register :: proc(d: Thread_Destructor) {
	if !guarded {
		if !platform.thread_at_exit(thread_exit) {
			crash("thread_destructor_register", "the process is out of thread-local values' keys", #location())
		}
		// Stays set, so that a registration from a destructor asks for no other call.
		guarded = true
	}
	if destructors.allocator.procedure == nil {
		destructors.allocator = heap_allocator()
	}
	append(&destructors, d)
}

// Runs the calling thread's destructors now, each once, and forgets them. The
// library's thread entries call it last, so what the destructors free is gone
// once the thread's work is done, not only when the system ends the thread.
run_thread_destructors :: proc() {
	for len(destructors) > 0 {
		// Out of the list first: it can register another, which runs next.
		d := pop(&destructors)
		d.run(d.data)
	}
	delete(destructors)
	destructors = {}
}

// What the system calls as a guarded thread exits, last for a thread that ran
// its destructors itself.
@(private = "file")
thread_exit :: proc "c" (_: rawptr) {
	context = thread_context(heap_allocator())
	run_thread_destructors()
	// The destructors, or what the host called on this thread, may have used
	// core:os's temp arenas and the thread's temp allocator, which nothing else
	// frees on a thread Odin didn't start.
	runtime.run_thread_local_cleaners()
	when !runtime.NO_DEFAULT_TEMP_ALLOCATOR {
		runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
	}
}
