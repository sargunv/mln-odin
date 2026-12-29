#+build darwin, linux, freebsd, openbsd, netbsd
package mln_sys_platform

import "core:c"
import "core:sys/posix"

// A thread that `thread_start` started, until it is joined or detached.
Thread :: posix.pthread_t

// Starts a thread with a stack of `stack_size` bytes that runs `entry(data)`,
// whose result nothing reads. `thread_join` or `thread_detach` lets go of it.
@(require_results)
thread_start :: proc(
	stack_size: int,
	entry: proc "c" (data: rawptr) -> rawptr,
	data: rawptr,
) -> (
	thread_: Thread,
	err: Errno,
) {
	attr: posix.pthread_attr_t
	if init := posix.pthread_attr_init(&attr); init != .NONE {
		return {}, Errno(init)
	}
	defer posix.pthread_attr_destroy(&attr)
	started := posix.pthread_attr_setstacksize(&attr, c.size_t(stack_size))
	if started == .NONE {
		started = posix.pthread_create(&thread_, &attr, entry, data)
	}
	return thread_, Errno(started)
}

// Waits for the thread to end. A thread can't join itself, which is an error.
@(require_results)
thread_join :: proc(thread_: Thread) -> Errno {
	return Errno(posix.pthread_join(thread_, nil))
}

// Leaves the thread to end alone.
thread_detach :: proc(thread_: Thread) {
	posix.pthread_detach(thread_)
}

when ODIN_OS != .Darwin {
	// The id of a thread that is neither joined nor detached: what
	// `thread_current_id` returns on it. Never 0.
	@(require_results)
	thread_id :: proc(thread_: Thread) -> int {
		return int(uintptr(thread_))
	}

	// The calling thread's id.
	@(require_results)
	thread_current_id :: proc "contextless" () -> int {
		return int(uintptr(posix.pthread_self()))
	}
}
