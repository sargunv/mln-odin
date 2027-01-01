#+test
#+private file
package mln_builtins

import "core:testing"
import "mln:support/testkit"

// Free it with `vertices_destroy`.
vertices :: proc(points: [][2]f64) -> Vertices {
	result := vertices_make()
	for point in points {
		vertices_push(&result, vertex_make(point.x, point.y, 0.0), false)
	}
	return result
}

// The line of all of `vertices_`.
line :: proc(vertices_: ^Vertices) -> Line {
	return {points = parts_range(0, len(vertices_.coords))}
}

assert_points_eq :: proc(
	t: ^testing.T,
	expected: [][2]f64,
	actual: ^Vertices,
	range: Parts_Range,
	loc := #caller_location,
) {
	coords := actual.coords[range.start:range.end]
	if !testing.expectf(t, len(expected) == len(coords), "%v != %v", expected, coords, loc = loc) {
		return
	}
	for point, i in expected {
		testkit.expect_ulps_eq(t, point.x, coords[i].x, loc = loc)
		testkit.expect_ulps_eq(t, point.y, coords[i].y, loc = loc)
	}
}

// A line or ring that crosses the band from 10 to 40 on x several times.
ZIGZAG :: [14][2]f64 {
	{0.0, 0.0},
	{50.0, 0.0},
	{50.0, 10.0},
	{20.0, 10.0},
	{20.0, 20.0},
	{30.0, 20.0},
	{30.0, 30.0},
	{50.0, 30.0},
	{50.0, 40.0},
	{25.0, 40.0},
	{25.0, 50.0},
	{0.0, 50.0},
	{0.0, 60.0},
	{25.0, 60.0},
}

// A line's pieces within the band, each with where along the line it
// starts and ends when cutting tracks line metrics.
@(test)
sources__geojson__tile__clip__tests__a_line_is_cut_into_the_pieces_within_the_band :: proc(t: ^testing.T) {
	testkit.begin(t)
	zigzag: [15][2]f64
	turns := ZIGZAG
	copy(zigzag[:], turns[:])
	zigzag[14] = {30.0, 60.0}
	Expected :: struct {
		points:     [][2]f64,
		start, end: f64,
	}
	expected := [?]Expected {
		{{{10.0, 0.0}, {40.0, 0.0}}, 10.0, 40.0},
		{{{40.0, 10.0}, {20.0, 10.0}, {20.0, 20.0}, {30.0, 20.0}, {30.0, 30.0}, {40.0, 30.0}}, 70.0, 130.0},
		{{{40.0, 40.0}, {25.0, 40.0}, {25.0, 50.0}, {10.0, 50.0}}, 160.0, 200.0},
		{{{10.0, 60.0}, {25.0, 60.0}, {30.0, 60.0}}, 230.0, 250.0},
	}
	{
		pieces := feature_pool_make()
		defer feature_pool_destroy(&pieces)
		points := vertices(zigzag[:])
		defer vertices_destroy(&points)
		whole := line(&points)
		clip_line(X, &points, &whole, 10.0, 40.0, true, &pieces)
		lines := pieces.lines[:]
		if !testing.expectf(t, len(expected) == len(lines), "%v", lines) do return
		for &want, i in expected {
			assert_points_eq(t, want.points, &pieces.vertices, lines[i].points)
			testing.expect_value(t, want.start, lines[i].start)
			testing.expect_value(t, want.end, lines[i].end)
		}
	}

	pieces := feature_pool_make()
	defer feature_pool_destroy(&pieces)
	points := vertices({{0.0, 0.0}, {50.0, 0.0}, {50.0, 10.0}, {0.0, 10.0}})
	defer vertices_destroy(&points)
	whole := line(&points)
	clip_line(X, &points, &whole, 10.0, 40.0, false, &pieces)
	lines := pieces.lines[:]
	if !testing.expectf(t, len(lines) == 2, "%v", lines) do return
	assert_points_eq(t, {{10.0, 0.0}, {40.0, 0.0}}, &pieces.vertices, lines[0].points)
	assert_points_eq(t, {{40.0, 10.0}, {10.0, 10.0}}, &pieces.vertices, lines[1].points)
}

// A right angle lengthens an offset line by two offsets or shortens it by as
// much. Each piece starts with the change of all the turns before it, whether
// they lie within the band or not, and a piece that is cut again keeps it.
@(test)
port__sources__geojson__tile__clip__a_piece_starts_with_the_turns_before_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	turns := ZIGZAG
	points := vertices(turns[:])
	defer vertices_destroy(&points)
	whole := line(&points)
	pieces := feature_pool_make()
	defer feature_pool_destroy(&pieces)
	clip_line(X, &points, &whole, 10.0, 40.0, true, &pieces)
	lines := pieces.lines[:]
	expected := [?]f64{0.0, -4.0, -4.0, 0.0}
	if !testing.expectf(t, len(lines) == len(expected), "%v", lines) do return
	for want, i in expected {
		testkit.expect_abs_diff_eq(t, want, lines[i].offset, epsilon = 1e-9)
	}

	// The second piece turns three times before y reaches 25.
	again := feature_pool_make()
	defer feature_pool_destroy(&again)
	clip_line(Y, &pieces.vertices, &lines[1], 25.0, 30.0, true, &again)
	cut := again.lines[:]
	if !testing.expectf(t, len(cut) == 1, "%v", cut) do return
	testkit.expect_abs_diff_eq(t, -2.0, cut[0].offset, epsilon = 1e-9)
}

@(test)
sources__geojson__tile__clip__tests__a_ring_is_cut_along_the_band_and_closed :: proc(t: ^testing.T) {
	testkit.begin(t)
	zigzag: [15][2]f64
	turns := ZIGZAG
	copy(zigzag[:], turns[:])
	zigzag[14] = {0.0, 0.0}
	// What lies of the ring of `points` in the band is `expected`.
	expect_clipped :: proc(t: ^testing.T, points: [][2]f64, expected: [][2]f64, loc := #caller_location) {
		ring := vertices(points)
		defer vertices_destroy(&ring)
		clipped := vertices_make()
		defer vertices_destroy(&clipped)
		bbox := BBOX_EMPTY
		clip_ring(X, &ring, parts_range(0, len(points)), 10.0, 40.0, &clipped, &bbox)
		assert_points_eq(t, expected, &clipped, parts_range(0, len(clipped.coords)), loc)
	}
	{
		expected := [?][2]f64 {
			{10.0, 0.0},
			{40.0, 0.0},
			{40.0, 10.0},
			{20.0, 10.0},
			{20.0, 20.0},
			{30.0, 20.0},
			{30.0, 30.0},
			{40.0, 30.0},
			{40.0, 40.0},
			{25.0, 40.0},
			{25.0, 50.0},
			{10.0, 50.0},
			{10.0, 60.0},
			{25.0, 60.0},
			{10.0, 24.0},
			{10.0, 0.0},
		}
		expect_clipped(t, zigzag[:], expected[:])
	}

	expect_clipped(
		t,
		{{0.0, 0.0}, {50.0, 0.0}, {50.0, 10.0}, {0.0, 10.0}, {0.0, 0.0}},
		{{10.0, 0.0}, {40.0, 0.0}, {40.0, 10.0}, {10.0, 10.0}, {10.0, 0.0}},
	)
}
