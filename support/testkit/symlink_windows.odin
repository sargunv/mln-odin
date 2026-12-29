package mln_support_testkit

import "core:os"
import win32 "core:sys/windows"

// Makes the symbolic link `link` to `target`, which is an absolute path if it is a
// directory. The user must be an administrator, or have turned on the developer
// mode.
symlink :: proc(target, link: string) -> os.Error {
	flags := win32.SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE
	if os.is_directory(target) {
		flags |= win32.SYMBOLIC_LINK_FLAG_DIRECTORY
	}
	// The system follows a relative target only with its own separators.
	backslashed, _ := os.replace_path_separators(target, '\\', context.temp_allocator)
	if !win32.CreateSymbolicLinkW(win32.utf8_to_wstring(link), win32.utf8_to_wstring(backslashed), flags) {
		return os.Platform_Error(win32.GetLastError())
	}
	return nil
}
