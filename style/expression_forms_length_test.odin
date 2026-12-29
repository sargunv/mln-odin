#+test
#+private file
package mln_style

import "core:testing"
import "mln:support/testkit"

@(test)
expression__forms__length__tests__char_byte_offset_counts_chars_and_ends_at_the_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	s := "aöオ𝄆オöa"
	for pair in ([?][2]int{{0, 0}, {1, 1}, {2, 3}, {3, 6}, {4, 10}, {5, 13}, {6, 15}, {7, 16}, {50_000, 16}}) {
		chars, bytes := pair[0], pair[1]
		got := char_byte_offset(s, chars)
		testing.expectf(t, got == bytes, "%d: expected %d, got %d", chars, bytes, got)
	}
	testing.expect_value(t, char_byte_offset("", 0), 0)
}
