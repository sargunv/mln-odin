package mln_sys_platform

import "core:strings"
import win32 "core:sys/windows"

// A dynamic library; nil is none.
Library :: win32.HMODULE

// Loads the library at `path`, or one that the system finds by that name. nil
// when it can't, with the system's words for why in `problem`, in temp memory.
@(require_results)
library_open :: proc(path: string) -> (library: Library, problem: string) {
	library = win32.LoadLibraryW(wide_path(path))
	if library == nil {
		problem = last_library_error()
	}
	return library, problem
}

// Loads the library `name` of the system itself, never another of that name beside
// the program. Its results are those of `library_open`.
@(require_results)
library_open_system :: proc(name: string) -> (library: Library, problem: string) {
	library = win32.LoadLibraryExW(wide_path(name), nil, {.LOAD_LIBRARY_SEARCH_SYSTEM32})
	if library == nil {
		problem = last_library_error()
	}
	return library, problem
}

library_close :: proc(library: Library) {
	win32.FreeLibrary(library)
}

// The address of the symbol `name`: nil when the library lacks it, with the
// system's words for that in `problem`, in temp memory.
@(require_results)
library_symbol :: proc(library: Library, name: string) -> (address: rawptr, problem: string) {
	address = win32.GetProcAddress(library, strings.clone_to_cstring(name, context.temp_allocator))
	if address == nil {
		problem = last_library_error()
	}
	return address, problem
}

// The path of the loaded library that `address` lies in, in temp memory; false
// where it lies in none, and always on Windows.
@(require_results)
library_path_of :: proc(address: rawptr) -> (path: string, ok: bool) {
	return "", false
}

@(private = "file", require_results)
last_library_error :: proc() -> string {
	code := i32(last_errno())
	text := strings.builder_make(context.temp_allocator)
	write_errno_text(&text, code)
	return strings.to_string(text)
}
