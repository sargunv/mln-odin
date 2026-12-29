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
port__outline__autohint__topo__edges__tests__edges_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected_h_edges := [?]Edge {
		{
			fpos = 15,
			opos = 15,
			pos = 15,
			flags = {.Round},
			dir = .Up,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 3,
			serif_ix = nil,
			scale = 0,
			first_ix = 1,
			last_ix = 1,
		},
		{
			fpos = 123,
			opos = 126,
			pos = 126,
			flags = {},
			dir = .Up,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 2,
			serif_ix = nil,
			scale = 0,
			first_ix = 0,
			last_ix = 0,
		},
		{
			fpos = 186,
			opos = 190,
			pos = 190,
			flags = {},
			dir = .Down,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 1,
			serif_ix = nil,
			scale = 0,
			first_ix = 4,
			last_ix = 4,
		},
		{
			fpos = 205,
			opos = 210,
			pos = 210,
			flags = {.Round},
			dir = .Down,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 0,
			serif_ix = nil,
			scale = 0,
			first_ix = 3,
			last_ix = 3,
		},
	}
	expected_v_edges := [?]Edge {
		{
			fpos = -240,
			opos = -246,
			pos = -246,
			flags = {},
			dir = .Left,
			blue_edge = Scaled_Width{scaled = -246, fitted = -256},
			blue_provenance = Blue_Provenance{index = 2, is_shoot = false},
			link_ix = nil,
			serif_ix = 1,
			scale = 0,
			first_ix = 3,
			last_ix = 3,
		},
		{
			fpos = 481,
			opos = 493,
			pos = 493,
			flags = {},
			dir = .Left,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 2,
			serif_ix = nil,
			scale = 0,
			first_ix = 0,
			last_ix = 0,
		},
		{
			fpos = 592,
			opos = 606,
			pos = 606,
			flags = {.Round, .Serif},
			dir = .Right,
			blue_edge = Scaled_Width{scaled = 606, fitted = 576},
			blue_provenance = Blue_Provenance{index = 0, is_shoot = false},
			link_ix = 1,
			serif_ix = nil,
			scale = 0,
			first_ix = 2,
			last_ix = 2,
		},
		{
			fpos = 647,
			opos = 663,
			pos = 663,
			flags = {},
			dir = .Right,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = nil,
			serif_ix = 2,
			scale = 0,
			first_ix = 1,
			last_ix = 1,
		},
	}
	check_edges(
		t,
		NOTOSERIFHEBREW_AUTOHINT_METRICS,
		font_types.Glyph_Id(9),
		STYLE_CLASS_HEBR,
		expected_h_edges[:],
		expected_v_edges[:],
	)
}

@(test)
port__outline__autohint__topo__edges__tests__edges_cjk :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected_h_edges := [?]Edge {
		{
			fpos = 138,
			opos = 141,
			pos = 141,
			flags = {},
			dir = .Up,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 1,
			serif_ix = nil,
			scale = 0,
			first_ix = 8,
			last_ix = 8,
		},
		{
			fpos = 201,
			opos = 206,
			pos = 206,
			flags = {},
			dir = .Down,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 0,
			serif_ix = nil,
			scale = 0,
			first_ix = 7,
			last_ix = 7,
		},
		{
			fpos = 458,
			opos = 469,
			pos = 469,
			flags = {},
			dir = .Down,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = nil,
			serif_ix = nil,
			scale = 0,
			first_ix = 2,
			last_ix = 2,
		},
		{
			fpos = 569,
			opos = 583,
			pos = 583,
			flags = {},
			dir = .Down,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = nil,
			serif_ix = nil,
			scale = 0,
			first_ix = 6,
			last_ix = 6,
		},
		{
			fpos = 670,
			opos = 686,
			pos = 686,
			flags = {},
			dir = .Up,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 6,
			serif_ix = nil,
			scale = 0,
			first_ix = 1,
			last_ix = 1,
		},
		{
			fpos = 693,
			opos = 710,
			pos = 710,
			flags = {},
			dir = .Up,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = nil,
			serif_ix = 7,
			scale = 0,
			first_ix = 4,
			last_ix = 4,
		},
		{
			fpos = 731,
			opos = 749,
			pos = 749,
			flags = {},
			dir = .Down,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 4,
			serif_ix = nil,
			scale = 0,
			first_ix = 0,
			last_ix = 0,
		},
		{
			fpos = 849,
			opos = 869,
			pos = 869,
			flags = {},
			dir = .Up,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 8,
			serif_ix = nil,
			scale = 0,
			first_ix = 5,
			last_ix = 5,
		},
		{
			fpos = 911,
			opos = 933,
			pos = 933,
			flags = {},
			dir = .Down,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 7,
			serif_ix = nil,
			scale = 0,
			first_ix = 3,
			last_ix = 3,
		},
	}
	expected_v_edges := [?]Edge {
		{
			fpos = -78,
			opos = -80,
			pos = -80,
			flags = {.Round},
			dir = .Left,
			blue_edge = Scaled_Width{scaled = -80, fitted = -64},
			blue_provenance = Blue_Provenance{index = 1, is_shoot = false},
			link_ix = nil,
			serif_ix = nil,
			scale = 0,
			first_ix = 8,
			last_ix = 8,
		},
		{
			fpos = 3,
			opos = 3,
			pos = 3,
			flags = {.Round},
			dir = .Right,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = nil,
			serif_ix = nil,
			scale = 0,
			first_ix = 4,
			last_ix = 4,
		},
		{
			fpos = 133,
			opos = 136,
			pos = 136,
			flags = {.Round},
			dir = .Left,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = nil,
			serif_ix = nil,
			scale = 0,
			first_ix = 2,
			last_ix = 2,
		},
		{
			fpos = 547,
			opos = 560,
			pos = 560,
			flags = {},
			dir = .Left,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = nil,
			serif_ix = 5,
			scale = 0,
			first_ix = 6,
			last_ix = 6,
		},
		{
			fpos = 576,
			opos = 590,
			pos = 590,
			flags = {},
			dir = .Right,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 5,
			serif_ix = nil,
			scale = 0,
			first_ix = 5,
			last_ix = 5,
		},
		{
			fpos = 576,
			opos = 590,
			pos = 590,
			flags = {},
			dir = .Left,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 4,
			serif_ix = nil,
			scale = 0,
			first_ix = 7,
			last_ix = 7,
		},
		{
			fpos = 729,
			opos = 746,
			pos = 746,
			flags = {},
			dir = .Left,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 7,
			serif_ix = nil,
			scale = 0,
			first_ix = 1,
			last_ix = 1,
		},
		{
			fpos = 758,
			opos = 776,
			pos = 776,
			flags = {},
			dir = .Right,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = 6,
			serif_ix = nil,
			scale = 0,
			first_ix = 0,
			last_ix = 3,
		},
		{
			fpos = 788,
			opos = 807,
			pos = 807,
			flags = {.Round},
			dir = .Left,
			blue_edge = nil,
			blue_provenance = nil,
			link_ix = nil,
			serif_ix = nil,
			scale = 0,
			first_ix = 9,
			last_ix = 9,
		},
	}
	check_edges(
		t,
		NOTOSERIFTC_AUTOHINT_METRICS,
		font_types.Glyph_Id(9),
		STYLE_CLASS_HANI,
		expected_h_edges[:],
		expected_v_edges[:],
	)
}

check_edges :: proc(
	t: ^testing.T,
	font_path: string,
	glyph_id: font_types.Glyph_Id,
	style_class: int,
	expected_h_edges: []Edge,
	expected_v_edges: []Edge,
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
	shaper := shaper_make(&cx.autohint_context, .Nominal)
	class := &style_classes[style_class]
	unscaled_metrics := compute_unscaled_style_metrics(&shaper, class, .Jit)
	defer unscaled_style_metrics_destroy(&unscaled_metrics)
	scale := scale_make(
		16,
		i32(read_fonts.font_units_per_em(&font)),
		Style_Normal{},
		target_default(),
		class.script.group,
	)
	scaled_metrics := scale_style_metrics(&unscaled_metrics, scale, .Jit)
	defer scaled_style_metrics_destroy(&scaled_metrics)
	outline := outline_default()
	defer outline_destroy(&outline)
	_, has_outline, draw_err := autohint_context_fill_outline(&cx.autohint_context, glyph_id, &outline, .Jit)
	if !testing.expect(t, has_outline) || !testing.expect(t, draw_err == nil) {
		return
	}
	axes := [2]Topo_Axis {
		topo_axis_make(.Horizontal, outline.orientation),
		topo_axis_make(.Vertical, outline.orientation),
	}
	defer for &axis in axes {
		topo_axis_destroy(&axis)
	}
	for &axis, dim in axes {
		compute_segments(&outline, &axis, class.script.group)
		link_segments(
			&outline,
			&axis,
			scaled_metrics.axes[dim].scale,
			class.script.group,
			unscaled_axis_metrics_max_width(&unscaled_metrics.axes[dim]),
		)
		compute_edges(
			&axis,
			&scaled_metrics.axes[dim],
			class.script.hint_top_to_bottom,
			scaled_metrics.axes[1].scale,
			class.script.group,
		)
		compute_blue_edges(
			&axis,
			&scale,
			unscaled_metrics.axes[dim].blues[:],
			scaled_metrics.axes[dim].blues[:],
			class.script.group,
		)
	}
	expect_edges(t, axes[int(Dimension.Horizontal)].edges[:], expected_h_edges)
	expect_edges(t, axes[int(Dimension.Vertical)].edges[:], expected_v_edges)
}

expect_edges :: proc(t: ^testing.T, edges: []Edge, expected: []Edge, loc := #caller_location) {
	testing.expect_value(t, len(edges), len(expected), loc = loc)
	for edge, ix in edges {
		if ix < len(expected) {
			testing.expectf(t, edge == expected[ix], "edge %d: expected %v, got %v", ix, expected[ix], edge, loc = loc)
		}
	}
}
