package mln_backends_d3d12

// The text of the errors that Windows and COM calls return.

import "core:fmt"
import "core:strings"
import win32 "core:sys/windows"

// The system's message for `code`, if it has one, and the code:
// `The specified module could not be found. (0x8007007E)`. In temp memory.
@(private)
hresult_text :: proc(code: win32.HRESULT) -> string {
	buffer: [512]u16
	length := win32.FormatMessageW(
		win32.FORMAT_MESSAGE_FROM_SYSTEM | win32.FORMAT_MESSAGE_IGNORE_INSERTS,
		nil,
		u32(code),
		0,
		raw_data(&buffer),
		len(buffer),
		nil,
	)
	message, _ := win32.utf16_to_utf8(buffer[:length], context.temp_allocator)
	message = strings.trim_right_space(message)
	if message == "" {
		return fmt.tprintf("0x%08X", u32(code))
	}
	return fmt.tprintf("%s (0x%08X)", message, u32(code))
}

// The text of the calling thread's last Win32 error, in temp memory.
@(private)
last_error_text :: proc() -> string {
	return hresult_text(win32.HRESULT_FROM_WIN32(win32.GetLastError()))
}
