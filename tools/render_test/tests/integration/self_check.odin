#+test
#+private file
package mln_tools_render_test_tests_integration

// Every test of the suites with its first expected image or result as its
// render: the manifest, each test's options and operations, the comparison and
// the reports. Every test that runs must pass.

import "core:testing"

import "mln:support/testkit"
import render_test "mln:tools/render_test"

@(test)
self_check__self_check :: proc(t: ^testing.T) {
	testkit.begin(t)
	args := arguments(t, "self_check")
	defer render_test.arguments_destroy(&args)
	args.self_check = true
	result := run(t, &args, nil)
	defer render_test.run_result_destroy(&result)
	testing.expect(t, render_test.run_result_passed(&result))
	// A run that renders the suites passes too, but not this check.
	testing.expect(t, result.self_check)
}
