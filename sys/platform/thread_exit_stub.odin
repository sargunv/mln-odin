#+build js, windows
package mln_sys_platform

// A system without a file of its own here: no thread's exit is seen, so `run`
// never runs.
thread_at_exit :: proc(run: proc "c" (_: rawptr)) -> (ok: bool) {
	return true
}
