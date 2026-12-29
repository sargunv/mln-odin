package mln_tools_common

import "core:fmt"
import "core:os"
import win32 "core:sys/windows"

// How a child process ended: 0 is success. An exception's code is that of the
// process which it ended.
Exit_Status :: distinct u32

// Waits for `process`, a child, to end.
@(require_results)
wait_for_exit :: proc(process: os.Process) -> (status: Exit_Status, err: os.Error) {
	handle := win32.HANDLE(process.handle)
	defer win32.CloseHandle(handle)
	code: win32.DWORD
	if win32.WaitForSingleObject(handle, win32.INFINITE) != win32.WAIT_OBJECT_0 ||
	   !win32.GetExitCodeProcess(handle, &code) {
		return 0, os.Platform_Error(win32.GetLastError())
	}
	return Exit_Status(code), nil
}

// `exit code: 1`, or `exit code: 0xc0000005` for an exception. In temp memory.
@(require_results)
exit_status_text :: proc(status: Exit_Status) -> string {
	if status & 0x8000_0000 != 0 {
		return fmt.tprintf("exit code: %#x", u32(status))
	}
	return fmt.tprintf("exit code: %d", u32(status))
}
