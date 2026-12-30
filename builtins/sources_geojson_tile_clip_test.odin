#+test
#+private file
package mln_builtins

import "core:testing"
import "mln:support/testkit"

// Free it with `delete`.
vertices :: proc(points: [][2]f64) -> [dynamic]Vertex {
	result := make([dynamic]Vertex, 0, len(points))
	for point in points {
		append(&result, vertex_make(point.x, point.y, 0.0))
	}
	return result
}

// Free it with `line_destroy`.
line :: proc(points: [][2]f64) -> Line {
	return {points = vertices(points)}
}

assert_points_eq :: proc(t: ^testing.T, expected: [][2]f64, actual: []Vertex, loc := #caller_location) {
	if !testing.expectf(t, len(expected) == len(actual), "%v != %v", expected, actual, loc = loc) {
		return
	}
	for point, i in expected {
		testkit.expect_ulps_eq(t, point.x, actual[i].x, loc = loc)
		testkit.expect_ulps_eq(t, point.y, actual[i].y, loc = loc)
	}
}

pieces_destroy :: proc(pieces: ^Parts(Line)) {
	for &piece in parts_slice(pieces) {
		line_destroy(&piece)
	}
	parts_destroy(pieces)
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
		pieces: Parts(Line)
		defer pieces_destroy(&pieces)
		whole := line(zigzag[:])
		defer line_destroy(&whole)
		clip_line(X, &whole, 10.0, 40.0, true, &pieces)
		lines := parts_slice(&pieces)
		if !testing.expectf(t, len(expected) == len(lines), "%v", lines) do return
		for &want, i in expected {
			assert_points_eq(t, want.points, lines[i].points[:])
			testing.expect_value(t, want.start, lines[i].start)
			testing.expect_value(t, want.end, lines[i].end)
		}
	}

	pieces: Parts(Line)
	defer pieces_destroy(&pieces)
	whole := line({{0.0, 0.0}, {50.0, 0.0}, {50.0, 10.0}, {0.0, 10.0}})
	defer line_destroy(&whole)
	clip_line(X, &whole, 10.0, 40.0, false, &pieces)
	lines := parts_slice(&pieces)
	if !testing.expectf(t, len(lines) == 2, "%v", lines) do return
	assert_points_eq(t, {{10.0, 0.0}, {40.0, 0.0}}, lines[0].points[:])
	assert_points_eq(t, {{40.0, 10.0}, {10.0, 10.0}}, lines[1].points[:])
}

// A right angle lengthens an offset line by two offsets or shortens it by as
// much. Each piece starts with the change of all the turns before it, whether
// they lie within the band or not, and a piece that is cut again keeps it.
@(test)
port__sources__geojson__tile__clip__a_piece_starts_with_the_turns_before_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	turns := ZIGZAG
	whole := line(turns[:])
	defer line_destroy(&whole)
	pieces: Parts(Line)
	defer pieces_destroy(&pieces)
	clip_line(X, &whole, 10.0, 40.0, true, &pieces)
	lines := parts_slice(&pieces)
	expected := [?]f64{0.0, -4.0, -4.0, 0.0}
	if !testing.expectf(t, len(lines) == len(expected), "%v", lines) do return
	for want, i in expected {
		testkit.expect_abs_diff_eq(t, want, lines[i].offset, epsilon = 1e-9)
	}

	// The second piece turns three times before y reaches 25.
	again: Parts(Line)
	defer pieces_destroy(&again)
	clip_line(Y, &lines[1], 25.0, 30.0, true, &again)
	cut := parts_slice(&again)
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
	{
		ring := Ring {
			points = vertices(zigzag[:]),
			area   = 0.0,
		}
		defer ring_destroy(&ring)
		clipped := clip_ring(X, &ring, 10.0, 40.0)
		defer ring_destroy(&clipped)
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
		assert_points_eq(t, expected[:], clipped.points[:])
	}

	square := Ring {
		points = vertices({{0.0, 0.0}, {50.0, 0.0}, {50.0, 10.0}, {0.0, 10.0}, {0.0, 0.0}}),
		area   = 0.0,
	}
	defer ring_destroy(&square)
	clipped := clip_ring(X, &square, 10.0, 40.0)
	defer ring_destroy(&clipped)
	assert_points_eq(t, {{10.0, 0.0}, {40.0, 0.0}, {40.0, 10.0}, {10.0, 10.0}, {10.0, 0.0}}, clipped.points[:])
}
