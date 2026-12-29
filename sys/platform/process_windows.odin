package mln_sys_platform

import "base:runtime"
import "core:os"
import win32 "core:sys/windows"

// The value of an environment variable, which can be empty: `os.lookup_env` doesn't
// find an empty one here.
environment_lookup :: proc(name: string, allocator: runtime.Allocator) -> (value: string, found: bool) {
	if value, found = os.lookup_env(name, allocator); found || name == "" {
		return
	}
	// The size of the value with its end, 0 for a variable that isn't set.
	return "", win32.GetEnvironmentVariableW(win32.utf8_to_wstring(name, context.temp_allocator), nil, 0) == 1
}
