package mln_sys_platform

import "core:sync"
import win32 "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(private = "file", default_calling_convention = "system")
foreign kernel32 {
	// <processthreadsapi.h>, which core:sys/windows lacks.
	GetThreadId :: proc(thread_: win32.HANDLE) -> win32.DWORD ---
}

// A thread that `thread_start` started, until it is joined or detached.
Thread :: win32.HANDLE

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
	// There is one calling convention on 64 bits, and the result's low half is the
	// thread's exit code.
	#assert(size_of(rawptr) == 8)
	start := cast(proc "system" (data: rawptr) -> win32.DWORD)entry
	// Without the flag, the size is what the thread has committed as it starts.
	thread_ = win32.CreateThread(nil, uint(stack_size), start, data, win32.STACK_SIZE_PARAM_IS_A_RESERVATION, nil)
	if thread_ == nil {
		return nil, last_errno()
	}
	return thread_, NO_ERROR
}

// Waits for the thread to end. A thread can't join itself, which is an error.
@(require_results)
thread_join :: proc(thread_: Thread) -> Errno {
	if thread_id(thread_) == thread_current_id() {
		return .POSSIBLE_DEADLOCK
	}
	if win32.WaitForSingleObject(thread_, win32.INFINITE) != win32.WAIT_OBJECT_0 {
		return last_errno()
	}
	win32.CloseHandle(thread_)
	return NO_ERROR
}

// Leaves the thread to end alone.
thread_detach :: proc(thread_: Thread) {
	win32.CloseHandle(thread_)
}

// The id of a thread that is neither joined nor detached: what
// `thread_current_id` returns on it. Never 0.
@(require_results)
thread_id :: proc(thread_: Thread) -> int {
	return int(GetThreadId(thread_))
}

// The calling thread's id.
@(require_results)
thread_current_id :: proc "contextless" () -> int {
	return sync.current_thread_id()
}
