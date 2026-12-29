package mln_sys_platform

foreign import libsystem "system:System"

foreign libsystem {
	// <mach-o/dyld_priv.h>: calls `dtor(arg)` as the calling thread exits.
	@(private = "file")
	_tlv_atexit :: proc "c" (dtor: proc "c" (arg: rawptr), arg: rawptr) ---
}

// Calls `run(nil)` as the calling thread exits, its `@(thread_local)` variables
// still as the thread left them. Not from a `run` itself. `run` is the same
// procedure for every call.
//
// `exit` runs it for the thread that calls it, before the `atexit` handlers.
thread_at_exit :: proc(run: proc "c" (_: rawptr)) -> (ok: bool) {
	// A pthread key would not do: dyld frees the thread's `@(thread_local)`
	// variables in a key's destructor of its own, and one of ours that ran after
	// it would read fresh, zero ones. `_tlv_atexit` is undefined while dyld runs
	// the thread's destructors.
	_tlv_atexit(run, nil)
	return true
}
