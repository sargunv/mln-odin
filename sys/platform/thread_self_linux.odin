package mln_sys_platform

import "core:c"

foreign import libc "system:c"

@(private = "file", default_calling_convention = "c")
foreign libc {
	// <sys/prctl.h>: `option` is one of the two below, and `arg` a name's bytes.
	prctl :: proc(option: c.int, arg: rawptr, _, _, _: c.ulong) -> c.int ---
}

@(private = "file")
PR_SET_NAME :: 15
@(private = "file")
PR_GET_NAME :: 16

// The most bytes of a thread's name that the system keeps.
@(private = "file")
THREAD_NAME_MAX :: 15

// Names the calling thread, with as much of `name` as the system keeps.
thread_set_name :: proc(name: string) {
	buf: [THREAD_NAME_MAX + 1]u8
	copy(buf[:THREAD_NAME_MAX], name)
	prctl(PR_SET_NAME, &buf[0], 0, 0, 0)
}

// The calling thread's name, in `buf`. A thread that has set none has its
// starter's.
@(require_results)
thread_name :: proc(buf: ^[64]u8) -> string {
	buf^ = {}
	prctl(PR_GET_NAME, &buf[0], 0, 0, 0)
	return string(cstring(&buf[0]))
}

// Every thread keeps the priority it started with.
thread_set_priority :: proc(display: bool) {
}
