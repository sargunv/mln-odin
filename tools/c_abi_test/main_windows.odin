package mln_tools_c_abi_test

import "core:os"
import "core:strings"
import "core:time"

// See main_unix.odin. Windows has no signals and no scripts that start as programs
// do.

@(private)
restore_signals :: proc() {
}

// The directory also has what the linker wrote beside each program.
@(private, require_results)
is_executable :: proc(path: string) -> bool {
	return os.is_file(path) && strings.has_suffix(path, ".exe")
}

@(private, require_results)
names_no_interpreter :: proc(err: os.Error) -> bool {
	return false
}

// An exception's code is negative.
@(private, require_results)
exit_status :: proc(exit_code: int) -> int {
	return int(i32(u32(exit_code)))
}

@(private, require_results)
is_interruption :: proc(err: os.Error) -> bool {
	return false
}

@(private, require_results)
process_wait :: proc(process: os.Process, timeout: time.Duration) -> (state: os.Process_State, err: os.Error) {
	return os.process_wait(process, timeout)
}
