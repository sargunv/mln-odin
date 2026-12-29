#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"

// Returns memory from `context.allocator`; free it with `delete`.
pts :: proc(points: [][2]i16) -> [dynamic][2]i16 {
	result := make([dynamic][2]i16, 0, len(points))
	append(&result, ..points)
	return result
}

@(test)
geo__intersection_tests__tests__a_polygon_contains_and_intersects_the_geometry_it_touches :: proc(t: ^testing.T) {
	testkit.begin(t)
	square := pts({{0, 0}, {10, 0}, {10, 10}, {0, 10}, {0, 0}})
	defer delete(square)
	testing.expect(t, polygon_contains_point(square[:], {5, 5}))
	testing.expect(t, !polygon_contains_point(square[:], {15, 5}))
	testing.expect(t, polygon_intersects_buffered_point(square[:], {12, 5}, 3.0))
	testing.expect(t, !polygon_intersects_buffered_point(square[:], {12, 5}, 1.0))
	line := pts({{-5, 5}, {20, 5}})
	defer delete(line)
	testing.expect(t, polygon_intersects_buffered_multi_line(square[:], {line}, 0.5))
	far := pts({{20, 20}, {30, 30}})
	defer delete(far)
	testing.expect(t, !polygon_intersects_multi_polygon(square[:], {far}))
	query := pts({{5, 5}})
	defer delete(query)
	testing.expect(t, polygon_intersects_multi_polygon(query[:], {square}))
}
