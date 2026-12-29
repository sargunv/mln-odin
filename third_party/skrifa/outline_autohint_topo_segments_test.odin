#+test
#+private file
package mln_third_party_skrifa

import "core:os"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

NOTOSERIFHEBREW_AUTOHINT_METRICS :: "testdata/autohint-topo-09/fonts/notoserifhebrew_autohint_metrics.ttf"
NOTOSERIFTC_AUTOHINT_METRICS :: "testdata/autohint-topo-09/fonts/notoseriftc_autohint_metrics.ttf"

@(test)
port__outline__autohint__topo__segments__tests__horizontal_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]Segment {
		{
			flags = {},
			dir = .Up,
			pos = 55,
			delta = 0,
			min_coord = 26,
			max_coord = 360,
			height = 372,
			link_ix = 3,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Up,
			pos = 112,
			delta = 0,
			min_coord = 481,
			max_coord = 504,
			height = 34,
			link_ix = 2,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Down,
			pos = 168,
			delta = 0,
			min_coord = 483,
			max_coord = 504,
			height = 26,
			link_ix = 1,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Down,
			pos = 109,
			delta = 0,
			min_coord = 109,
			max_coord = 366,
			height = 288,
			link_ix = 0,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Up,
			pos = 453,
			delta = 0,
			min_coord = 169,
			max_coord = 432,
			height = 304,
			link_ix = 7,
			serif_ix = nil,
		},
		{
			flags = {.Round},
			dir = .Up,
			pos = 62,
			delta = 0,
			min_coord = 517,
			max_coord = 566,
			height = 76,
			link_ix = nil,
			serif_ix = nil,
		},
		{
			flags = {.Round},
			dir = .Down,
			pos = 103,
			delta = 0,
			min_coord = 619,
			max_coord = 647,
			height = 41,
			link_ix = nil,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Down,
			pos = 507,
			delta = 0,
			min_coord = 40,
			max_coord = 485,
			height = 498,
			link_ix = 4,
			serif_ix = nil,
		},
	}
	check_segments(t, NOTOSERIFHEBREW_AUTOHINT_METRICS, font_types.Glyph_Id(8), .Horizontal, 0, .Default, expected[:])
}

@(test)
port__outline__autohint__topo__segments__tests__vertical_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]Segment {
		{
			flags = {},
			dir = .Left,
			pos = 0,
			delta = 0,
			min_coord = 85,
			max_coord = 470,
			height = 418,
			link_ix = 2,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Right,
			pos = 504,
			delta = 0,
			min_coord = 112,
			max_coord = 168,
			height = 56,
			link_ix = 3,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Right,
			pos = 109,
			delta = 0,
			min_coord = 109,
			max_coord = 427,
			height = 327,
			link_ix = 0,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Left,
			pos = 483,
			delta = 0,
			min_coord = 86,
			max_coord = 400,
			height = 352,
			link_ix = 1,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Right,
			pos = 647,
			delta = 0,
			min_coord = 76,
			max_coord = 103,
			height = 29,
			link_ix = nil,
			serif_ix = 1,
		},
		{
			flags = {},
			dir = .Right,
			pos = 592,
			delta = 0,
			min_coord = 131,
			max_coord = 437,
			height = 346,
			link_ix = nil,
			serif_ix = 1,
		},
	}
	check_segments(t, NOTOSERIFHEBREW_AUTOHINT_METRICS, font_types.Glyph_Id(8), .Vertical, 0, .Default, expected[:])
}

@(test)
port__outline__autohint__topo__segments__tests__cjk_horizontal_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]Segment {
		{
			flags = {},
			dir = .Down,
			pos = 731,
			delta = 0,
			min_coord = 155,
			max_coord = 676,
			height = 524,
			link_ix = 1,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Up,
			pos = 670,
			delta = 0,
			min_coord = 133,
			max_coord = 712,
			height = 579,
			link_ix = 0,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Down,
			pos = 458,
			delta = 0,
			min_coord = 741,
			max_coord = 757,
			height = 88,
			link_ix = nil,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Down,
			pos = 911,
			delta = 0,
			min_coord = -9,
			max_coord = 791,
			height = 821,
			link_ix = 5,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Up,
			pos = 693,
			delta = 0,
			min_coord = -7,
			max_coord = 9,
			height = 18,
			link_ix = nil,
			serif_ix = 5,
		},
		{
			flags = {},
			dir = .Up,
			pos = 849,
			delta = 0,
			min_coord = 11,
			max_coord = 829,
			height = 823,
			link_ix = 3,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Down,
			pos = 569,
			delta = 0,
			min_coord = 547,
			max_coord = 576,
			height = 29,
			link_ix = nil,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Down,
			pos = 201,
			delta = 0,
			min_coord = -57,
			max_coord = 540,
			height = 599,
			link_ix = 8,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Up,
			pos = 138,
			delta = 0,
			min_coord = -78,
			max_coord = 543,
			height = 640,
			link_ix = 7,
			serif_ix = nil,
		},
	}
	check_segments(t, NOTOSERIFTC_AUTOHINT_METRICS, font_types.Glyph_Id(9), .Horizontal, 67109, .Cjk, expected[:])
}

@(test)
port__outline__autohint__topo__segments__tests__cjk_vertical_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]Segment {
		{
			flags = {},
			dir = .Right,
			pos = 758,
			delta = 0,
			min_coord = 280,
			max_coord = 545,
			height = 288,
			link_ix = 1,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Left,
			pos = 729,
			delta = 0,
			min_coord = 288,
			max_coord = 674,
			height = 391,
			link_ix = 0,
			serif_ix = nil,
		},
		{
			flags = {.Round},
			dir = .Left,
			pos = 133,
			delta = 0,
			min_coord = 670,
			max_coord = 693,
			height = 34,
			link_ix = nil,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Right,
			pos = 757,
			delta = 0,
			min_coord = 393,
			max_coord = 458,
			height = 70,
			link_ix = nil,
			serif_ix = 0,
		},
		{
			flags = {.Round},
			dir = .Right,
			pos = 3,
			delta = 2,
			min_coord = 727,
			max_coord = 838,
			height = 133,
			link_ix = nil,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Right,
			pos = 576,
			delta = 0,
			min_coord = 397,
			max_coord = 569,
			height = 177,
			link_ix = 7,
			serif_ix = nil,
		},
		{
			flags = {},
			dir = .Left,
			pos = 547,
			delta = 0,
			min_coord = 387,
			max_coord = 569,
			height = 182,
			link_ix = nil,
			serif_ix = 7,
		},
		{
			flags = {},
			dir = .Left,
			pos = 576,
			delta = 0,
			min_coord = 536,
			max_coord = 546,
			height = 10,
			link_ix = 5,
			serif_ix = nil,
		},
		{
			flags = {.Round},
			dir = .Left,
			pos = -78,
			delta = 0,
			min_coord = 138,
			max_coord = 161,
			height = 34,
			link_ix = nil,
			serif_ix = nil,
		},
		{
			flags = {.Round},
			dir = .Left,
			pos = 788,
			delta = 0,
			min_coord = 262,
			max_coord = 294,
			height = 46,
			link_ix = nil,
			serif_ix = nil,
		},
	}
	check_segments(t, NOTOSERIFTC_AUTOHINT_METRICS, font_types.Glyph_Id(9), .Vertical, 67109, .Cjk, expected[:])
}

// Computes and links the segments of a glyph along `dim`.
check_segments :: proc(
	t: ^testing.T,
	font_path: string,
	glyph_id: font_types.Glyph_Id,
	dim: Dimension,
	scale: i32,
	group: Script_Group,
	expected: []Segment,
) {
	path := testkit.package_file(font_path)
	data, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s", path) {
		return
	}
	defer delete(data)
	font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(data)), 0)
	if !testing.expect(t, font_ok) {
		return
	}
	defer read_fonts.font_destroy(&font)
	cx := font_context_make(&font, read_fonts.font_outline_glyphs(&font))
	outline := outline_default()
	defer outline_destroy(&outline)
	_, has_outline, draw_err := autohint_context_fill_outline(&cx.autohint_context, glyph_id, &outline, .Jit)
	if !testing.expect(t, has_outline) || !testing.expect(t, draw_err == nil) {
		return
	}
	axis := topo_axis_make(dim, outline.orientation)
	defer topo_axis_destroy(&axis)
	compute_segments(&outline, &axis, group)
	link_segments(&outline, &axis, scale, group, nil)
	segments := retain_segment_test_fields(axis.segments[:])
	defer delete(segments, context.allocator)
	testing.expect_value(t, len(segments), len(expected))
	for segment, ix in segments {
		if ix < len(expected) {
			testing.expectf(t, segment == expected[ix], "segment %d: expected %v, got %v", ix, expected[ix], segment)
		}
	}
}

// Retain the fields that are valid and comparable after
// the segment pass. Free the result with `delete`.
retain_segment_test_fields :: proc(segments: []Segment) -> []Segment {
	retained := make([dynamic]Segment, 0, len(segments))
	for segment in segments {
		append(
			&retained,
			Segment {
				flags = segment.flags,
				dir = segment.dir,
				pos = segment.pos,
				delta = segment.delta,
				min_coord = segment.min_coord,
				max_coord = segment.max_coord,
				height = segment.height,
				link_ix = segment.link_ix,
				serif_ix = segment.serif_ix,
			},
		)
	}
	return retained[:]
}

// OSS Fuzz caught subtract with overflow in `segments_state_apply_to_segment`.
// See <https://oss-fuzz.com/testcase-detail/5446493076258816> and
// <https://issues.oss-fuzz.com/issues/438909305>
@(test)
port__outline__autohint__topo__segments__tests__state_apply_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	segment := SEGMENT_DEFAULT
	state := SEGMENTS_STATE_DEFAULT
	state.min_coord = MAX_SCORE
	state.max_coord = MIN_SCORE
	// Just don't panic with overflow
	segments_state_apply_to_segment(&state, &segment, 0)
}

@(test)
port__outline__autohint__topo__segments__tests__mid_extreme_values_do_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Just don't panic with overflow
	_ = compute_mid_pos(min(i32), max(i32))
	_ = compute_mid_pos(max(i32), min(i32))
	_ = compute_mid_delta(min(i32), max(i32))
	_ = compute_mid_delta(max(i32), min(i32))
}
