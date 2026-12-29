#+test
#+private file
package mln_engine

import "core:math"
import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

point :: proc(x, y: f64) -> Screen_Coordinate {
	return {x, y}
}

query_box :: proc(min_, max_: Screen_Coordinate) -> Rendered_Query_Geometry {
	return Rendered_Query_Geometry_Box{min = min_, max = max_}
}

// Fails the test unless `geometry` within `size` is `expected`. Takes ownership
// of `geometry`.
expect_within :: proc(
	t: ^testing.T,
	geometry: Rendered_Query_Geometry,
	size: mln_style.Size,
	expected: Rendered_Query_Geometry,
	loc := #caller_location,
) {
	expected := expected
	within, ok := rendered_query_geometry_within(geometry, size)
	defer rendered_query_geometry_destroy(&within)
	testing.expect(t, ok, "within is None", loc = loc)
	testing.expectf(
		t,
		rendered_query_geometry_equal(&within, &expected),
		"expected %v, got %v",
		expected,
		within,
		loc = loc,
	)
}

@(test)
query__geometry__tests__a_box_is_normalized_and_clipped_to_the_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := mln_style.Size{64, 32}
	beyond := query_box(point(-100.0, -100.0), point(100.0, 100.0))
	expect_within(t, beyond, size, query_box(point(0.0, 0.0), point(64.0, 32.0)))
	swapped := query_box(point(50.0, 30.0), point(10.0, 5.0))
	expect_within(t, swapped, size, query_box(point(10.0, 5.0), point(50.0, 30.0)))
	_, ok := rendered_query_geometry_within(query_box(point(70.0, 0.0), point(90.0, 10.0)), size)
	testing.expect(t, !ok)
	line: Rendered_Query_Geometry = slice.clone_to_dynamic([]Screen_Coordinate{point(-5.0, 0.0), point(500.0, 0.0)})
	defer rendered_query_geometry_destroy(&line)
	expect_within(t, rendered_query_geometry_clone(&line), size, line)
}

// `points` of each variant, and why the query can't use some.
@(test)
port__query__geometry__points_follow_the_geometry_or_say_why_not :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_points :: proc(
		t: ^testing.T,
		geometry: Rendered_Query_Geometry,
		expected: []Screen_Coordinate,
		loc := #caller_location,
	) {
		geometry := geometry
		points, err := rendered_query_geometry_points(&geometry)
		defer delete(points)
		testing.expect(t, err == nil, loc = loc)
		testing.expectf(t, slice.equal(points[:], expected), "got %v", points, loc = loc)
	}
	expect_points(t, point(1.0, 2.0), {point(1.0, 2.0)})
	expect_points(
		t,
		query_box(point(1.0, 2.0), point(3.0, 4.0)),
		{point(1.0, 2.0), point(3.0, 2.0), point(3.0, 4.0), point(1.0, 4.0), point(1.0, 2.0)},
	)
	expect_err :: proc(t: ^testing.T, geometry: Rendered_Query_Geometry, message: string, loc := #caller_location) {
		geometry := geometry
		points, err := rendered_query_geometry_points(&geometry)
		testing.expect(t, points == nil, loc = loc)
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, err.message, message, loc = loc)
		}
	}
	expect_err(t, make([dynamic]Screen_Coordinate), "a query line string needs points")
	expect_err(t, point(math.nan_f64(), 0.0), "a query point must be finite")
	expect_err(t, query_box(point(0.0, 0.0), point(0.0, math.INF_F64)), "a query point must be finite")
	nan: Rendered_Query_Geometry = point(math.nan_f64(), 0.0)
	testing.expect(t, !rendered_query_geometry_equal(&nan, &nan))
}
