#+test
#+private file
package mln_plugins_debug_overlays

import "core:testing"
import "mln:support/testkit"

@(test)
font__tests__text_size_spans_the_glyphs_the_font_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, text_size("", 1.0), {0.0, 7.0})
	testing.expect_value(t, text_size("1", 1.0), {5.0, 7.0})
	testing.expect_value(t, text_size("12", 2.0), {22.0, 14.0})
	testing.expect_value(t, text_size("1?2", 1.0), {11.0, 7.0})
}
