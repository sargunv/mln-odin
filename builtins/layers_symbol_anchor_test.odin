#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
layers__symbol__anchor__tests__the_line_around_an_anchor_reaches_as_far_as_asked_or_the_lines_ends :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	line := []mln_style.Geometry_Coordinate{{0, 0}, {10, 0}, {10, 10}}
	Case :: struct {
		distance: f32,
		reach:    [2]f32,
		scale:    f32,
		around:   []mln_style.Geometry_Coordinate,
		anchor:   [2]f32,
		segment:  int,
	}
	cases := []Case {
		{8.0, {3.0, 5.0}, 1.0, {{5, 0}, {10, 0}, {10, 3}}, {8.0, 0.0}, 0},
		{8.0, {3.0, 5.0}, 2.0, {{10, 0}, {20, 0}, {20, 6}}, {16.0, 0.0}, 0},
		{12.0, {20.0, 20.0}, 1.0, {{0, 0}, {10, 0}, {10, 10}}, {10.0, 2.0}, 1},
	}
	for &c in cases {
		found, found_anchor := line_around(
			line,
			c.distance,
			c.reach[0],
			c.reach[1],
			0.5,
			proc(point: [2]f32, data: ^f32) -> [2]f32 {return point * data^},
			&c.scale,
		)
		defer delete(found)
		testing.expectf(
			t,
			slice.equal(found[:], c.around),
			"at %v: found %v, expected %v",
			c.distance,
			found,
			c.around,
		)
		anchor := Anchor {
			point   = {c.anchor[0], c.anchor[1]},
			angle   = 0.5,
			segment = c.segment,
		}
		testing.expectf(t, found_anchor == anchor, "at %v: found %v, expected %v", c.distance, found_anchor, anchor)
	}
}
