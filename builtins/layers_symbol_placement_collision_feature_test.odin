#+test
#+private file
package mln_builtins

import "core:math"
import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The collision circles of a label of length 20 and circles of diameter 10 on
// `line`, at overscaling 1 without an offset. Free it with `delete`.
circles_on :: proc(line: []mln_style.Geometry_Coordinate, anchor: Anchor) -> []Collision_Box {
	anchor := anchor
	circles := make([dynamic]Collision_Box)
	it := line_circles({line = line, overscaling = 1.0, offset = {0.0, 0.0}}, &anchor, 20.0, 10.0)
	for circle in line_circles_next(&it) {
		append(&circles, circle)
	}
	return circles[:]
}

// The circles' centers' x, rounded. Free it with `delete`.
centers_of :: proc(circles: []Collision_Box) -> []f32 {
	centers := make([dynamic]f32, 0, len(circles))
	for circle in circles {
		append(&centers, math.round(circle.anchor.x))
	}
	return centers[:]
}

@(test)
layers__symbol__placement__collision_feature__tests__line_circles_cover_the_label_and_space_out_beyond_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	line := []mln_style.Geometry_Coordinate{{0, 0}, {100, 0}}
	anchor := Anchor {
		point   = {50.0, 0.0},
		angle   = 0.0,
		segment = 0,
	}
	circles := circles_on(line, anchor)
	defer delete(circles, context.allocator)

	centers := centers_of(circles)
	defer delete(centers, context.allocator)
	testing.expectf(
		t,
		slice.equal(centers, []f32{25.0, 35.0, 45.0, 50.0, 55.0, 60.0, 65.0, 75.0}),
		"centers %v",
		centers,
	)
	distances := make([dynamic]f32, 0, len(circles))
	defer delete(distances)
	for circle in circles {
		append(&distances, circle.signed_distance_from_anchor)
	}
	testing.expectf(
		t,
		slice.equal(distances[:], []f32{-20.0, -12.0, -4.0, 0.0, 4.0, 8.0, 12.0, 20.0}),
		"distances %v",
		distances,
	)
	for circle in circles {
		testing.expect_value(t, [4]f32{circle.x1, circle.y1, circle.x2, circle.y2}, [4]f32{-5.0, -5.0, 5.0, 5.0})
	}
}

@(test)
layers__symbol__placement__collision_feature__tests__line_circles_stop_at_the_line_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		line := []mln_style.Geometry_Coordinate{{0, 0}, {58, 0}}
		anchor := Anchor {
			point   = {50.0, 0.0},
			angle   = 0.0,
			segment = 0,
		}
		circles := circles_on(line, anchor)
		defer delete(circles, context.allocator)
		centers := centers_of(circles)
		defer delete(centers, context.allocator)
		testing.expectf(t, slice.equal(centers, []f32{25.0, 35.0, 45.0, 50.0, 55.0}), "centers %v", centers)
	}

	// The circles reach back only to the first vertex an eighth of the
	// label's length before its start.
	line := []mln_style.Geometry_Coordinate{{0, 0}, {40, 0}, {100, 0}}
	{
		anchor := Anchor {
			point   = {50.0, 0.0},
			angle   = 0.0,
			segment = 1,
		}
		circles := circles_on(line, anchor)
		defer delete(circles, context.allocator)
		centers := centers_of(circles)
		defer delete(centers, context.allocator)
		testing.expectf(t, slice.equal(centers, []f32{45.0, 50.0, 55.0, 60.0, 65.0, 75.0}), "centers %v", centers)
	}

	// Not even the label reaches back to the line's start.
	anchor := Anchor {
		point   = {4.0, 0.0},
		angle   = 0.0,
		segment = 0,
	}
	circles := circles_on(line, anchor)
	defer delete(circles, context.allocator)
	testing.expect_value(t, len(circles), 0)
}

@(test)
layers__symbol__placement__collision_feature__tests__off_centre_or_offset_line_labels_use_along_path_collision :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	line := []mln_style.Geometry_Coordinate{{0, 0}, {100, 0}}
	layout := Box_Layout {
		scale   = 1.0,
		padding = mln_style.padding_uniform(2.0),
		rotate  = 0.0,
	}
	indexed := mln_engine.Indexed_Subfeature {
		index              = 0,
		source_layer_name  = support.shared_string_create(""),
		bucket_leader_id   = support.shared_string_create(""),
		sort_index         = 0,
		bucket_instance_id = 0,
		collision_group_id = 0,
		overlap_mode       = .Never,
		stands_at          = nil,
	}
	defer mln_engine.indexed_subfeature_destroy(&indexed)
	// It owns nothing.
	shaping :: proc(left, right: f32) -> mln_engine.Shaping {
		return {bounds = {left = left, top = -12.0, right = right, bottom = 12.0}}
	}

	Case :: struct {
		name:              string,
		anchor:            Anchor,
		left:              f32,
		right:             f32,
		offset:            [2]f32,
		expect_along_path: bool,
	}
	cases := []Case {
		{"centred un-offset", Anchor{point = {50.0, 0.0}, angle = 0.0, segment = 0}, -20.0, 20.0, {0.0, 0.0}, false},
		{"left-anchored", Anchor{point = {50.0, 0.0}, angle = 0.0, segment = 0}, 0.0, 40.0, {0.0, 0.0}, true},
		{"right-anchored", Anchor{point = {50.0, 0.0}, angle = 0.0, segment = 0}, -40.0, 0.0, {0.0, 0.0}, true},
		{"x-offset", Anchor{point = {50.0, 0.0}, angle = 0.0, segment = 0}, -10.0, 30.0, {10.0, 0.0}, true},
		{"y-offset", Anchor{point = {50.0, 0.0}, angle = 0.0, segment = 0}, -20.0, 20.0, {0.0, 12.0}, true},
		// Left-anchored shifted back by half-length cancels bounds.left + bounds.right,
		// but line_offset.x does not mirror on flip so it still needs Along_Path.
		{
			"cancelling x-offset",
			Anchor{point = {50.0, 0.0}, angle = 0.0, segment = 0},
			-20.0,
			20.0,
			{-20.0, 0.0},
			true,
		},
		// Anchor right at line start: Prebuilt would emit 0 circles, Along_Path still keeps its radius.
		{
			"left-anchored at line start",
			Anchor{point = {0.0, 0.0}, angle = 0.0, segment = 0},
			0.0,
			40.0,
			{0.0, 0.0},
			true,
		},
	}

	for &c in cases {
		pool: [dynamic]Collision_Box
		defer delete(pool)
		shaping_ := shaping(c.left, c.right)
		feature := collision_feature_make_text(
			&c.anchor,
			&shaping_,
			Along_Line{line = line, overscaling = 1.0, offset = c.offset},
			&layout,
			&indexed,
			&pool,
		)
		defer collision_feature_destroy(&feature)
		if c.expect_along_path {
			testing.expectf(
				t,
				feature.line_collision == Line_Collision(Line_Collision_Along_Path{radius = 14.0}),
				"%s: %v",
				c.name,
				feature.line_collision,
			)
			testing.expectf(t, len(pool) == 0, "%s: AlongPath should not populate pre-built boxes", c.name)
		} else {
			testing.expectf(
				t,
				feature.line_collision == Line_Collision(Line_Collision_Prebuilt{}),
				"%s: %v",
				c.name,
				feature.line_collision,
			)
			testing.expectf(t, len(pool) != 0, "%s: Prebuilt should populate pre-built boxes", c.name)
		}
	}
}
