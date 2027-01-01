#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// Checks the distances along a line that goes through `(1, y)` for each of
// `ys`.
expect_distances :: proc(t: ^testing.T, ys: []i16, anchor: Anchor, expected: []f32, loc := #caller_location) {
	line := make([dynamic]mln_style.Geometry_Coordinate, 0, len(ys))
	defer delete(line)
	for y in ys {
		append(&line, [2]i16{1, y})
	}
	anchor := anchor
	distances := make([dynamic]f32)
	defer delete(distances)
	range := push_tile_distances(&distances, line[:], &anchor)
	testing.expect_value(t, range, Pool_Range{0, u32(len(ys))})
	testing.expectf(t, slice.equal(distances[:], expected), "%v != %v", distances, expected, loc = loc)
}

@(test)
layers__symbol__layout__bucket_writer__tests__tile_distances_measure_along_the_line_from_the_anchor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_distances(t, {1}, Anchor{point = {1.0, 1.0}, angle = 0.0, segment = 0}, {0.0})
	expect_distances(t, {1, 2, 3, 4}, Anchor{point = {1.0, 3.0}, angle = 0.0, segment = 2}, {2.0, 1.0, 0.0, 1.0})
	expect_distances(t, {}, Anchor{point = {1.0, 1.0}, angle = 0.0, segment = nil}, {})
	// An anchor off the line's segments measures nothing.
	expect_distances(t, {1, 2}, Anchor{point = {1.0, 1.0}, angle = 0.0, segment = 5}, {0.0, 0.0})
}
