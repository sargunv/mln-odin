package mln_sys_platform

import "core:c"

foreign import libc "system:c"

@(private = "file", default_calling_convention = "c")
foreign libc {
	// <sys/prctl.h>: `option` is one of the two below, and `arg` a name's bytes.
	prctl :: proc(option: c.int, arg: rawptr, _, _, _: c.ulong) -> c.int ---
	// <sys/resource.h>: with `which` 0, PRIO_PROCESS, and `who` 0, the calling
	// thread's nice value. Linux keeps one for each thread.
	setpriority :: proc(which: c.int, who: c.uint, nice: c.int) -> c.int ---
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

// The nice values of the threads that make a display's frames, best first: that
// of an Android app's frame thread, and that of its UI. The first that the system
// allows is taken. Off Android, a process with no right to raise its priority
// gets none.
when ODIN_PLATFORM_SUBTARGET == .Android {
	@(private = "file", rodata)
	display_nices := [?]c.int{-8, -4}
} else {
	@(private = "file", rodata)
	display_nices := [?]c.int{-4}
}

// Gives the calling thread the priority of the threads that make a display's
// frames, or the normal one, as far as the system lets it.
thread_set_priority :: proc(display: bool) {
	if !display {
		setpriority(0, 0, 0)
		return
	}
	for nice in display_nices {
		if setpriority(0, 0, nice) == 0 {
			return
		}
	}
}
