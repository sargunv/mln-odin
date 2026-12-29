#+test
#+private file
package mln_third_party_i_tree

import "core:testing"
import "mln:support/testkit"

@(test)
port__seg__bit__tests__test_00 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, u64_fill(0, 2), 0b111)
	testing.expect_value(t, u64_fill(1, 2), 0b110)
	testing.expect_value(t, u64_fill(2, 2), 0b100)
}
