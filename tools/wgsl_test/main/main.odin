// `wgsl-test --chrome <path> [--filter <part of a program's name>]`: compiles
// the programs' WGSL in the Chrome at the path; exits with status 0 when every
// shader compiles, 1 when one doesn't or the browser fails, and 2 on a usage
// error.
package mln_tools_wgsl_test_main

import "core:fmt"
import "core:os"

import "mln:support"
import wgsl_test "mln:tools/wgsl_test"

// The process exits with its memory.
@(private)
main :: proc() {
	context.allocator = support.process_allocator()
	chrome, filter: string
	for i := 1; i < len(os.args); i += 2 {
		value := os.args[i + 1] if i + 1 < len(os.args) else ""
		switch {
		case value == "":
			usage()
		case os.args[i] == "--chrome":
			chrome = value
		case os.args[i] == "--filter":
			filter = value
		case:
			usage()
		}
	}
	if chrome == "" {
		usage()
	}
	stats, run_err := wgsl_test.run(chrome, filter)
	if message, failed := run_err.?; failed {
		fmt.eprintfln("wgsl-test: %s", message)
		os.exit(1)
	}
	fmt.printfln("total: %d shaders of %d programs, %d failed", stats.shaders, stats.programs, stats.failed)
	os.exit(1 if stats.failed > 0 || stats.shaders == 0 else 0)
}

@(private = "file")
usage :: proc() -> ! {
	fmt.eprintln("Usage: wgsl-test --chrome <path> [--filter <part of a program's name>]")
	os.exit(2)
}
