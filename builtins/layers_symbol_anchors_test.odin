#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

FRAC_PI_2 :: f32(1.57079632679489661923132169163975144)
FRAC_PI_4 :: f32(0.785398163397448309615660845819875721)
PI :: f32(3.14159265358979323846264338327950288)
EPSILON :: f32(1.1920929e-7)

// Free it with `delete`.
line :: proc(points: [][2]i16) -> []mln_style.Geometry_Coordinate {
	coordinates := make([dynamic]mln_style.Geometry_Coordinate, 0, len(points))
	append(&coordinates, ..points)
	return coordinates[:]
}

// A vertical line of ten vertices from `(1, start)`, which continues
// from the next tile when it starts on the tile's edge. Free it with `delete`.
vertical :: proc(start: i16) -> []mln_style.Geometry_Coordinate {
	coordinates := make([dynamic]mln_style.Geometry_Coordinate, 0, 10)
	for y in start ..< 10 + start {
		append(&coordinates, [2]i16{1, y})
	}
	return coordinates[:]
}

LABEL :: Anchors_Line_Label {
	text_width = 2.0,
	icon_width = 1.0,
	glyph_size = 0.1,
	box_scale  = 1.0,
}

up :: proc(y: f32, segment: int) -> Anchor {
	return Anchor{point = {1.0, y}, angle = FRAC_PI_2, segment = segment}
}

@(test)
layers__symbol__anchors__tests__resampling_stops_when_spacing_cannot_advance_the_distance :: proc(t: ^testing.T) {
	testkit.begin(t)
	line_ := vertical(1)
	defer delete(line_, context.allocator)
	label := LABEL
	Keep :: struct {
		t:    ^testing.T,
		seen: bool,
	}
	seen := Keep {
		t = t,
	}
	keep :: proc(point: [2]f32, seen: ^Keep) -> bool {
		if seen.seen {
			// Resampling wouldn't end.
			testing.fail_now(seen.t, "repeated the same anchor")
		}
		seen.seen = true
		return true
	}
	result := resample(line_, &label, 4.0, EPSILON, PI, anchor_line_length(line_), keep, &seen)
	defer resampled_destroy(&result)
	testing.expect_value(t, len(result.kept), 1)
}

@(test)
layers__symbol__anchors__tests__line_anchors_repeat_at_the_spacing_where_the_label_fits :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Takes ownership of `line_`.
	check :: proc(
		t: ^testing.T,
		line_: []mln_style.Geometry_Coordinate,
		spacing: f32,
		expected: []Anchor,
		loc := #caller_location,
	) {
		defer delete(line_, context.allocator)
		label := LABEL
		anchors := line_anchors(line_, &label, spacing, PI, 1.0)
		defer delete(anchors, context.allocator)
		testing.expectf(t, slice.equal(anchors, expected), "found %v, expected %v", anchors, expected, loc = loc)
	}
	check(t, vertical(1), 3.0, {up(2.0, 1), up(5.0, 4), up(8.0, 7)})
	// Labels longer than three quarters of the spacing keep a
	// quarter of it between them.
	check(t, vertical(1), 2.0, {up(2.0, 1), up(5.0, 3), up(7.0, 6)})
	// A line that continues from the next tile has no extra offset.
	check(t, vertical(0), 3.0, {up(2.0, 1), up(5.0, 4), up(8.0, 7)})
	check(t, vertical(0), 2.0, {up(1.0, 1), up(4.0, 3), up(6.0, 6)})
	// A line too short for the offset gets one label at its middle.
	check(t, line({{1, 1}, {1, 3}}), 2.0, {up(2.0, 0)})
}

@(test)
layers__symbol__anchors__tests__keeping_some_anchors_moves_none_and_adds_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	line_ := vertical(1)
	defer delete(line_, context.allocator)
	label := LABEL
	all := line_anchors_where(line_, &label, 3.0, PI, 1.0, proc(point: [2]f32) -> bool {return true})
	defer delete(all, context.allocator)
	below := line_anchors_where(line_, &label, 3.0, PI, 1.0, proc(p: [2]f32) -> bool {return p.y > 4.0})
	defer delete(below, context.allocator)
	if testing.expect(t, len(all) >= 1) {
		testing.expectf(t, slice.equal(below, all[1:]), "found %v, expected %v", below, all[1:])
	}
	// A line whose labels all lie elsewhere takes no label at its
	// middle.
	none := line_anchors_where(line_, &label, 3.0, PI, 1.0, proc(point: [2]f32) -> bool {return false})
	defer delete(none, context.allocator)
	testing.expectf(t, len(none) == 0, "found %v", none)
}

@(test)
layers__symbol__anchors__tests__an_overscaled_tiles_anchors_include_its_parents :: proc(t: ^testing.T) {
	testkit.begin(t)
	line_ := vertical(1)
	defer delete(line_, context.allocator)
	label := LABEL
	anchors := line_anchors(line_, &label, 3.0, PI, 1.0)
	defer delete(anchors, context.allocator)
	child_label := LABEL
	child_label.box_scale = 0.5
	child_anchors := line_anchors(line_, &child_label, 1.5, PI, 2.0)
	defer delete(child_anchors, context.allocator)
	for anchor in anchors {
		testing.expectf(t, slice.contains(child_anchors, anchor), "%v", anchor)
	}
}

@(test)
layers__symbol__anchors__tests__the_center_anchor_is_at_the_middle_of_the_line_if_the_label_fits_there :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Takes ownership of `line_`.
	check :: proc(
		t: ^testing.T,
		line_: []mln_style.Geometry_Coordinate,
		max_angle: f32,
		expected: Maybe(Anchor),
		loc := #caller_location,
	) {
		defer delete(line_, context.allocator)
		label := LABEL
		testing.expect_value(t, testkit.maybe(center_anchor(line_, &label, max_angle)), expected, loc = loc)
	}
	check(t, line({{1, 1}, {1, 3}, {3, 6}, {4, 7}}), PI, Anchor{point = {2.0, 4.0}, angle = 0.982_793_75, segment = 1})
	check(t, line({{-10, -10}, {5, 5}}), PI, Anchor{point = {-3.0, -3.0}, angle = FRAC_PI_4, segment = 0})
	check(t, line({{1, 1}, {1, 3}, {3, 3}}), PI / 4.0, nil)
}
