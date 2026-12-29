package mln_support

import "base:runtime"

// The crash hook's `prefix` for an allocation failure, whose message is "memory
// allocation of N bytes failed".
@(private)
CRASH_PREFIX_OUT_OF_MEMORY :: "Out of memory"

@(private = "file", thread_local)
fallible_depth: int // open `fallible_scope`s on this thread

// Until the calling scope ends, an allocation on this thread that fails returns
// its error instead of aborting. Scopes nest.
@(deferred_none = fallible_scope_end)
fallible_scope :: proc "contextless" () {
	fallible_depth += 1
}

@(private = "file")
fallible_scope_end :: proc "contextless" () {
	fallible_depth -= 1
}

// The failure of an allocation or a resize to `size` bytes: logs the crash
// (`crash` with `CRASH_PREFIX_OUT_OF_MEMORY`) and aborts, or, inside a
// `fallible_scope` on the allocating thread, returns, for the caller to return
// the error. Not inlined, as its text would take a frame of 2 KiB in every
// allocation.
@(private)
allocation_failed :: #force_no_inline proc(size: int, loc: runtime.Source_Code_Location) {
	if fallible_depth == 0 {
		// Formatted without allocating.
		message: Crash_Text
		crash_text_string(&message, "memory allocation of ")
		crash_text_int(&message, size)
		crash_text_string(&message, " bytes failed")
		crash(CRASH_PREFIX_OUT_OF_MEMORY, string(message.buf[:message.n]), loc)
	}
}
