// `expression-test [--filter <substring of test ids>] [--verbose]`: runs the
// expression tests; exits with status 0 when every test that fails is in
// expected_failures.txt, 1 when another fails, and 2 on a usage error.
package mln_tools_expression_test_main

import "core:fmt"
import "core:os"

import "mln:support"
import _ "mln:support/test_host"
import expression_test "mln:tools/expression_test"

// The library's error goes to standard error and the status is 1, as for an
// argument that is not UTF-8. The process exits with its memory.
//
// `require`: a test build for Android calls `main` from another package, for which the
// compiler doesn't keep it.
@(private, require)
main :: proc() {
	context.allocator = support.process_allocator()
	filter: Maybe(string)
	verbose := false
	args := os.args[1:]
	for {
		arg := next_arg(&args).? or_break
		switch arg {
		case "-f", "--filter":
			filter = next_arg(&args)
		case "-v", "--verbose":
			verbose = true
		case:
			fmt.eprintln("Usage: expression-test [--filter <substring of test ids>] [--verbose]")
			os.exit(2)
		}
	}
	suites := expression_test.suites()
	stats, run_err := expression_test.run(suites[:], filter, verbose)
	if message, failed := run_err.?; failed {
		fmt.eprintfln("expression-test: %s", message)
		os.exit(1)
	}
	expression_test.print_stats(&stats)
	// Fails on a test that fails and isn't in expected_failures.txt.
	expected, expected_err := expression_test.expected_failures()
	if message, failed := expected_err.?; failed {
		fmt.eprintfln("expression-test: %s", message)
		os.exit(1)
	}
	unexpected := 0
	for tests in ([2][]expression_test.Test_Run_Output{stats.failed[:], stats.errored[:]}) {
		for &test in tests {
			if !expression_test.failed_as_expected(&test, expected) {
				unexpected += 1
			}
		}
	}
	os.exit(1 if unexpected != 0 else 0)
}

// Takes the first of `args`, nil when none is left.
@(private = "file")
next_arg :: proc(args: ^[]string) -> Maybe(string) {
	if len(args) == 0 {
		return nil
	}
	arg := args[0]
	args^ = args[1:]
	if _, valid := support.utf8_validate(transmute([]u8)arg); !valid {
		fmt.eprintfln(
			"expression-test: an argument is not valid UTF-8: %s",
			support.string_from_utf8_lossy(transmute([]u8)arg),
		)
		os.exit(1)
	}
	return arg
}
