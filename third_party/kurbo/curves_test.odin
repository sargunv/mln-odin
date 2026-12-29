#+test
#+private file
package mln_third_party_kurbo

import "core:math/linalg"
import "core:testing"

import "mln:support/testkit"

EPSILON :: 1e-9

distance_squared :: proc(a, b: Point) -> f64 {
	return linalg.dot(a - b, a - b)
}

@(test)
port__line__tests__line_nearest :: proc(t: ^testing.T) {
	testkit.begin(t)
	p0, p1 := Point{-4, 0}, Point{2, 1}

	// Nearest to the end of the segment.
	point := Point{4, 0}
	distance_sq, at := line_nearest(p0, p1, point)
	testing.expect_value(t, at, 1)
	testing.expect(t, abs(distance_sq - distance_squared(p1, point)) < EPSILON)

	// Nearest to its start.
	point = {0, -50}
	distance_sq, at = line_nearest(p0, p1, point)
	testing.expect_value(t, at, 0)
	testing.expect(t, abs(distance_sq - distance_squared(p0, point)) < EPSILON)

	// Nearest to a point between them.
	point = {-1, 0.5}
	distance_sq, at = line_nearest(p0, p1, point)
	testing.expect(t, at > 0 && at < 1)
	testing.expect(t, abs(distance_squared(linalg.lerp(p0, p1, at), point) - distance_sq) < EPSILON)
	// Other points of the segment are farther.
	testing.expect(t, distance_squared(linalg.lerp(p0, p1, at * 0.95), point) > distance_sq)
	testing.expect(t, distance_squared(linalg.lerp(p0, p1, at * 1.05), point) > distance_sq)
}

@(test)
port__line__nearest_of_a_segment_without_a_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	distance_sq, at := line_nearest({1, 2}, {1, 2}, {4, 6})
	testing.expect_value(t, distance_sq, 25)
	testing.expect_value(t, at, 0)
}

@(test)
port__quadbez__eval_has_the_ends_and_the_middle :: proc(t: ^testing.T) {
	testkit.begin(t)
	p0, p1, p2 := Point{0, 0}, Point{0, 8}, Point{16, 8}
	testing.expect_value(t, quad_bez_eval(p0, p1, p2, 0), p0)
	testing.expect_value(t, quad_bez_eval(p0, p1, p2, 1), p2)
	testing.expect_value(t, quad_bez_eval(p0, p1, p2, 0.5), Point{4, 6})
	testing.expect_value(t, quad_bez_eval(p0, p1, p2, 0.25), Point{1, 3.5})
}
