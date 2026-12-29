#+build js, windows, freebsd, openbsd, netbsd
package mln_sys_platform

// A system without a file of its own here: threads have no name, and every one
// the same priority.

thread_set_name :: proc(name: string) {
}

@(require_results)
thread_name :: proc(buf: ^[64]u8) -> string {
	return ""
}

thread_set_priority :: proc(display: bool) {
}
