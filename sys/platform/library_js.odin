package mln_sys_platform

// A page loads no library.

// A dynamic library; nil is none.
Library :: distinct rawptr

@(private = "file")
NO_LIBRARIES :: "libraries can't be loaded on this platform"

@(require_results)
library_open :: proc(path: string) -> (library: Library, problem: string) {
	return nil, NO_LIBRARIES
}

library_close :: proc(library: Library) {
}

@(require_results)
library_symbol :: proc(library: Library, name: string) -> (address: rawptr, problem: string) {
	return nil, NO_LIBRARIES
}

// The path of the loaded library that `address` lies in: none in a page.
@(require_results)
library_path_of :: proc(address: rawptr) -> (path: string, ok: bool) {
	return "", false
}
