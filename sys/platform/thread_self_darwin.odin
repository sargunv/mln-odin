package mln_sys_platform

import "core:c"
import "core:sync"
import "core:sys/posix"

foreign import libsystem "system:System"

@(private = "file", default_calling_convention = "c")
foreign libsystem {
	// Names the calling thread, with at most 63 bytes.
	pthread_setname_np :: proc(name: cstring) -> posix.Errno ---
	// Writes the thread's name and a NUL to the `len` bytes at `name`: an empty
	// one for a thread without a name.
	pthread_getname_np :: proc(thread_: posix.pthread_t, name: [^]u8, len: c.size_t) -> posix.Errno ---
	// Sets the calling thread's quality-of-service class; 0 on success.
	pthread_set_qos_class_self_np :: proc(qos_class: c.uint, relative_priority: c.int) -> c.int ---
	// Writes the system-wide id of `thread`, which must not be joined yet.
	pthread_threadid_np :: proc(thread_: posix.pthread_t, id: ^u64) -> posix.Errno ---
}

// The C library's `qos_class_t` values (<sys/qos.h>).
@(private = "file")
QOS_CLASS_USER_INTERACTIVE :: c.uint(0x21)
@(private = "file")
QOS_CLASS_DEFAULT :: c.uint(0x15)

// The most bytes of a thread's name that the system keeps.
@(private = "file")
THREAD_NAME_MAX :: 63

// Names the calling thread, with as much of `name` as the system keeps.
thread_set_name :: proc(name: string) {
	buf: [THREAD_NAME_MAX + 1]u8
	copy(buf[:THREAD_NAME_MAX], name)
	_ = pthread_setname_np(cstring(&buf[0]))
}

// The calling thread's name, in `buf`; empty for one without a name.
@(require_results)
thread_name :: proc(buf: ^[64]u8) -> string {
	buf[0] = 0
	_ = pthread_getname_np(posix.pthread_self(), &buf[0], len(buf))
	return string(cstring(&buf[0]))
}

// How soon the system runs the calling thread when it is ready to run: ahead of
// others and on the fast cores for `display`, the user-interactive
// quality-of-service class, else the default class.
thread_set_priority :: proc(display: bool) {
	_ = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE if display else QOS_CLASS_DEFAULT, 0)
}

// The id of a thread that is neither joined nor detached: what
// `thread_current_id` returns on it. Never 0.
@(require_results)
thread_id :: proc(thread_: Thread) -> int {
	id: u64
	_ = pthread_threadid_np(thread_, &id)
	return int(id)
}

// The calling thread's id.
@(require_results)
thread_current_id :: proc "contextless" () -> int {
	return sync.current_thread_id()
}
