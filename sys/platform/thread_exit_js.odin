package mln_sys_platform

// The one thread there is ends with the page, so `run` never runs.
thread_at_exit :: proc(run: proc "c" (_: rawptr)) -> (ok: bool) {
	return true
}
