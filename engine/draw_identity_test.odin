#+test
#+private file
package mln_engine

import "core:fmt"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
draw__identity__tests__identities_are_unique_and_ordered :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := simple_identity_make()
	b := simple_identity_make()
	testing.expect(t, a < b)
	testing.expect(t, a != b)
	text := strings.builder_make(context.temp_allocator)
	simple_identity_format(&text, a)
	testing.expect_value(t, strings.to_string(text), fmt.tprint("{", u64(a), "}", sep = ""))
}
