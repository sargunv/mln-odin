#+test
#+private
package mln_tools_bench

import "core:os"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// Expects `text`, whole lines, to be testdata/`name`, which the oracle wrote.
expect_golden :: proc(t: ^testing.T, text, name: string, loc := #caller_location) {
	golden := strings.split_lines(read_golden(t, name, loc), context.temp_allocator)
	for line, i in strings.split_lines(text, context.temp_allocator) {
		if i >= len(golden) || line != golden[i] {
			testing.expectf(
				t,
				false,
				"line %d of %s is\n%s\nnot\n%s",
				i + 1,
				name,
				line,
				golden[i] if i < len(golden) else "nothing",
				loc = loc,
			)
			return
		}
	}
	testing.expect_value(t, strings.count(text, "\n") + 1, len(golden), loc = loc)
}

// The text of testdata/`name`, in temp memory.
read_golden :: proc(t: ^testing.T, name: string, loc := #caller_location) -> string {
	path := support.path_join(testkit.package_file("testdata"), name, context.temp_allocator)
	contents, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil, loc = loc)
	return string(contents)
}
