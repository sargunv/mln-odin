#+build js, windows
package mln_sys_platform

// A system without threads here: none starts.

// A thread that `thread_start` started, until it is joined or detached.
Thread :: distinct rawptr

@(require_results)
thread_start :: proc(
	stack_size: int,
	entry: proc "c" (data: rawptr) -> rawptr,
	data: rawptr,
) -> (
	thread_: Thread,
	err: Errno,
) {
	return nil, UNSUPPORTED
}

@(require_results)
thread_join :: proc(thread_: Thread) -> Errno {
	return UNSUPPORTED
}

thread_detach :: proc(thread_: Thread) {
}

// No thread has an id but the one there is.
@(require_results)
thread_id :: proc(thread_: Thread) -> int {
	return 0
}

@(require_results)
thread_current_id :: proc "contextless" () -> int { 	// lint: static-getter (a call elsewhere)
	return 1
}
