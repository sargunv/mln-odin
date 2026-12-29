// `render-test --manifest <manifest> --output <dir>`: the program of
// mln:tools/render_test.
package mln_tools_render_test_main

import "core:fmt"
import "core:os"

import "mln:support"
import render_test "mln:tools/render_test"

// Logs to stderr and exits with the status of the library's `main_` over the
// process's arguments. An argument that is not UTF-8 ends the process with a
// message on standard error and status 1.
@(private)
main :: proc() {
	context.allocator = support.process_allocator()
	render_test.log_to_stderr()
	// None, also where the caller passed no program name.
	args := os.args[min(1, len(os.args)):]
	for arg in args {
		if _, valid := support.utf8_validate(transmute([]u8)arg); !valid {
			fmt.eprintfln(
				"render-test: an argument is not valid UTF-8: %s",
				support.string_from_utf8_lossy(transmute([]u8)arg),
			)
			os.exit(1)
		}
	}
	// `main_` has destroyed the factory, and the registry with it, when it returns.
	os.exit(int(render_test.main_(args, render_test.factory(render_test.registry()))))
}
