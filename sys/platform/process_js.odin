package mln_sys_platform

import "base:runtime"

// A page has no environment and one thread, and no exit that its code sees.

environment_lookup :: proc(name: string, allocator: runtime.Allocator) -> (value: string, found: bool) {
	return "", false
}

process_id :: proc() -> int { 	// lint: static-getter (a call elsewhere)
	return 1
}

// How many threads the machine runs at once, for this module.
processor_count :: proc() -> int { 	// lint: static-getter (a call elsewhere)
	return 1
}

// Ends the module: a trap, which JavaScript sees as an exception.
abort :: proc "c" () -> ! {
	runtime.trap()
}

// `handler` never runs.
at_exit :: proc(handler: proc "c" ()) -> (ok: bool) {
	return true
}

// Writes `text` to what `odin_env.write` gives it to, the page's console. The
// platform's log only.
stderr_write :: proc(text: string) {
	runtime.print_string(text) // lint: stderr (platform log)
}
