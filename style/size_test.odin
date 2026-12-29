#+test
#+private file
package mln_style

import "core:testing"
import "mln:support/testkit"

@(test)
size__tests__area_aspect_ratio_and_emptiness :: proc(t: ^testing.T) {
	testkit.begin(t)
	s := Size{512, 256}
	testing.expect_value(t, size_area(s), 131_072)
	testing.expect_value(t, size_aspect_ratio(s), 2.0)
	testing.expect(t, !size_is_empty(s))
	testing.expect(t, size_is_empty(Size{}))
	testing.expect(t, size_is_empty({0, 5}))
	testing.expect_value(t, Size{1, 2}, Size{width = 1, height = 2})
	testing.expect(t, Size{1, 2} != Size{2, 1})
}
