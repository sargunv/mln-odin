package mln_support

import "base:runtime"

// The crash hook's `prefix` for an allocation failure, whose message is "memory
// allocation of N bytes failed".
@(private)
CRASH_PREFIX_OUT_OF_MEMORY :: "Out of memory"

// The backing of a root allocator, whose failures end the process, so that the
// library's procs return no `Allocator_Error`. Every root allocator that the
// library hands out (`process_allocator`, `heap_allocator`, the entry context
// of ffi/c, that of a program's `main`) is one. Lives as long as every
// allocator made from it.
@(private)
Abort_On_Oom :: struct {
	backing: runtime.Allocator,
}

@(private = "file", thread_local)
fallible_depth: int // open `fallible_scope`s on this thread

// The allocator over `a`: a failed allocation or resize logs the crash
// (`crash` with `CRASH_PREFIX_OUT_OF_MEMORY`) and aborts, except inside a
// `fallible_scope` on the allocating thread, where it returns the error.
// Crosses threads when `a.backing` does.
@(private)
abort_on_oom :: proc "contextless" (a: ^Abort_On_Oom) -> runtime.Allocator {
	return {procedure = abort_on_oom_proc, data = a}
}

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

@(private = "file")
abort_on_oom_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	a := (^Abort_On_Oom)(data)
	bytes, err := a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err == .Out_Of_Memory && fallible_depth == 0 {
		// Formatted without allocating.
		message: Crash_Text
		crash_text_string(&message, "memory allocation of ")
		crash_text_int(&message, size)
		crash_text_string(&message, " bytes failed")
		crash(CRASH_PREFIX_OUT_OF_MEMORY, string(message.buf[:message.n]), loc)
	}
	return bytes, err
}
