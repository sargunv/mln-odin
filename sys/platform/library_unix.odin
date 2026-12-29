#+build darwin, linux, freebsd, openbsd, netbsd
package mln_sys_platform

import "core:strings"
import "core:sys/posix"

// A dynamic library; nil is none.
Library :: posix.Symbol_Table

// Loads the library at `path`, or one that the system finds by that name, with
// its symbols for the caller only. nil when it can't, with the system's words
// for why in `problem`, in temp memory.
@(require_results)
library_open :: proc(path: string) -> (library: Library, problem: string) {
	library = posix.dlopen(strings.clone_to_cstring(path, context.temp_allocator), posix.RTLD_LOCAL + {.LAZY})
	if library == nil {
		problem = last_library_error()
		if problem == "" {
			problem = "dlopen failed, but system did not report the error"
		}
	}
	return library, problem
}

library_close :: proc(library: Library) {
	posix.dlclose(library)
}

// The address of the symbol `name`, which can be null: a library that lacks it
// has the system's words for that in `problem`, in temp memory, else "".
@(require_results)
library_symbol :: proc(library: Library, name: string) -> (address: rawptr, problem: string) {
	c_name := strings.clone_to_cstring(name, context.temp_allocator)
	posix.dlerror() // forgets an earlier failure
	address = posix.dlsym(library, c_name)
	if address == nil {
		problem = last_library_error()
	}
	return address, problem
}

@(private = "file")
last_library_error :: proc() -> string {
	return strings.clone(string(posix.dlerror()), context.temp_allocator)
}
