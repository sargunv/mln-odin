#+build linux, freebsd, openbsd, netbsd
package mln_sys_platform

import "core:sync"
import "core:sys/posix"

@(private = "file")
exit_once: sync.Once
@(private = "file")
exit_key: posix.pthread_key_t // written once, under exit_once
@(private = "file")
exit_ready: bool // exit_key exists; written once, under exit_once

// Calls `run(nil)` as the calling thread exits, its `@(thread_local)` variables
// still as the thread left them. Not from a `run` itself. `run` is the same
// procedure for every call.
//
// No thread's runs when the process ends. Not ok when the process is out of
// keys for thread-local values.
thread_at_exit :: proc(run: proc "c" (_: rawptr)) -> (ok: bool) {
	run := run
	// The thread's `@(thread_local)` variables outlive its keys' destructors here.
	sync.once_do(&exit_once, proc "contextless" (data: rawptr) {
			run := (^proc "c" (_: rawptr))(data)^
			exit_ready = posix.pthread_key_create(&exit_key, run) == .NONE
		}, &run)
	if !exit_ready {
		return false
	}
	// Any value but nil makes the thread's exit call the destructor.
	return posix.pthread_setspecific(exit_key, &exit_key) == .NONE
}
