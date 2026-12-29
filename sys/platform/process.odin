#+build !js
package mln_sys_platform

import "core:c/libc"
import "core:os"

// The value of an environment variable.
when ODIN_OS != .Windows {
	environment_lookup :: os.lookup_env
}

process_id :: os.get_pid

// How many threads the machine runs at once. 0 if the system can't say.
when ODIN_OS != .Linux {
	processor_count :: os.get_processor_core_count
}

// Ends the process as a crash does.
abort :: libc.abort

// Runs `handler` when the process exits, before the handlers registered earlier.
// Not ok when there is no room for another.
at_exit :: proc(handler: proc "c" ()) -> (ok: bool) {
	return libc.atexit(handler) == 0
}

// Writes `text` to the process's standard error, in one write if the system
// takes it whole. The platform's log only.
stderr_write :: proc(text: string) {
	os.write_string(os.stderr, text) // lint: stderr (platform log)
}
