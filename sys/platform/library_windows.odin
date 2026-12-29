package mln_sys_platform

import "core:dynlib"
import "core:strings"

// A dynamic library; nil is none.
Library :: dynlib.Library

// Loads the library at `path`, or one that the system finds by that name. nil
// when it can't, with the system's words for why in `problem`, in temp memory.
@(require_results)
library_open :: proc(path: string) -> (library: Library, problem: string) {
	loaded: bool
	if library, loaded = dynlib.load_library(path); !loaded {
		return nil, last_library_error()
	}
	return library, ""
}

library_close :: proc(library: Library) {
	dynlib.unload_library(library)
}

// The address of the symbol `name`: nil when the library lacks it, with the
// system's words for that in `problem`, in temp memory.
@(require_results)
library_symbol :: proc(library: Library, name: string) -> (address: rawptr, problem: string) {
	found: bool
	if address, found = dynlib.symbol_address(library, name); !found {
		return nil, last_library_error()
	}
	return address, ""
}

@(private = "file")
last_library_error :: proc() -> string {
	return strings.clone(dynlib.last_error(), context.temp_allocator)
}
