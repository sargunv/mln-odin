#+test
#+private file
package mln_examples_desktop

import "core:testing"

import "mln:support/testkit"

@(test)
port__backend__the_command_line_names_each_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	kinds := KIND_ALL
	for name, i in ([len(KIND_ALL)]string{"metal"}) {
		kind, err := kind_parse(name)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, kind, kinds[i])
		testing.expect_value(t, kind_next(kind), kinds[(i + 1) % len(kinds)])
	}
	testing.expect_value(t, kind_name(.Metal), "Metal")
	_, err := kind_parse("Metal")
	testing.expect_value(t, err, "Unknown backend 'Metal' (available: metal)")
}
