#+test
#+private file
package mln_third_party_skrifa

// The fonts are those of the unpublished `font-test-data` crate.

import "core:os"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

NOTOSERIFHEBREW_AUTOHINT_METRICS :: "testdata/autohint-topo-09/fonts/notoserifhebrew_autohint_metrics.ttf"
NOTOSERIFTC_AUTOHINT_METRICS :: "testdata/autohint-topo-09/fonts/notoseriftc_autohint_metrics.ttf"

// What edge hinting leaves of an edge.
Expected_Edge :: struct {
	pos:   i32,
	flags: Topo_Flags,
}

// Edge 0 is on a blue zone and linked to edge 1; edge 2 is linked to
// edge 0 too. When the loop reaches edge 2, edge 0 is already on its
// zone, and edge 2 is still aligned to it, as FreeType aligns it.
@(test)
port__outline__autohint__hint__edges__tests__edges_linked_to_a_placed_blue_edge_are_aligned :: proc(t: ^testing.T) {
	testkit.begin(t)
	make_edge :: proc(opos: i32, link: u16) -> Edge {
		edge := EDGE_DEFAULT
		edge.opos = opos
		edge.pos = opos
		edge.link_ix = link
		return edge
	}
	axis := topo_axis_default()
	defer topo_axis_destroy(&axis)
	axis.dim = .Vertical
	append(&axis.edges, make_edge(10, 1), make_edge(40, 0), make_edge(54, 0))
	axis.edges[0].blue_edge = Scaled_Width {
		scaled = 10,
		fitted = 0,
	}
	metrics := Scaled_Axis_Metrics {
		dim = .Vertical,
	}
	// No stem adjustment, so linked edges keep their distance.
	scale: Scale
	align_edges_to_blues(&axis, &metrics, .Default, &scale, nil)
	edges := axis.edges[:]
	testing.expect_value(t, edges[0].pos, 0)
	testing.expect_value(t, edges[1].pos, 30)
	testing.expect(t, .Done in edges[2].flags)
	testing.expect_value(t, edges[2].pos, 44)
}

@(test)
port__outline__autohint__hint__edges__tests__edge_hinting_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected_h_edges := [?]Expected_Edge{{0, {.Done, .Round}}, {133, {.Done}}, {187, {.Done}}, {192, {.Done, .Round}}}
	expected_v_edges := [?]Expected_Edge {
		{-256, {.Done}},
		{463, {.Done}},
		{576, {.Done, .Round, .Serif}},
		{633, {.Done}},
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
port__outline__autohint__hint__edges__tests__edge_hinting_cjk :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected_h_edges := [?]Expected_Edge {
		{128, {.Done}},
		{193, {.Done}},
		{473, {}},
		{594, {}},
		{704, {.Done}},
		{673, {.Done}},
		{767, {.Done}},
		{832, {.Done}},
		{896, {.Done}},
	}
	expected_v_edges := [?]Expected_Edge {
		{-64, {.Done, .Round}},
		{15, {.Round}},
		{142, {.Round}},
		{546, {.Done}},
		{624, {.Done}},
		{576, {.Done}},
		{720, {.Done}},
		{768, {.Done}},
		{799, {.Round}},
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
	class_ix: int,
	expected_h_edges: []Expected_Edge,
	expected_v_edges: []Expected_Edge,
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
	class := &style_classes[class_ix]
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
	_, filled, draw_err := autohint_context_fill_outline(&cx.autohint_context, glyph_id, &outline, .Jit)
	if !testing.expect(t, filled) || !testing.expect(t, draw_err == nil) {
		return
	}
	axes := [2]Topo_Axis {
		topo_axis_make(.Horizontal, outline.orientation),
		topo_axis_make(.Vertical, outline.orientation),
	}
	defer for &axis in axes {
		topo_axis_destroy(&axis)
	}
	for &axis in axes {
		compute_segments(&outline, &axis, class.script.group)
		dim := axis.dim
		link_segments(
			&outline,
			&axis,
			scaled_metrics.axes[int(dim)].scale,
			class.script.group,
			unscaled_axis_metrics_max_width(&unscaled_metrics.axes[int(dim)]),
		)
		compute_edges(
			&axis,
			&scaled_metrics.axes[0],
			class.script.hint_top_to_bottom,
			scaled_metrics.axes[1].scale,
			class.script.group,
		)
		if dim == .Vertical {
			compute_blue_edges(
				&axis,
				&scale,
				unscaled_metrics.axes[int(dim)].blues[:],
				scaled_metrics.axes[int(dim)].blues[:],
				class.script.group,
			)
		}
		hint_edges(
			&axis,
			&scaled_metrics.axes[int(dim)],
			class.script.group,
			&scale,
			class.script.hint_top_to_bottom,
			nil,
		)
	}
	// Only pos and flags fields are modified by edge hinting
	expect_edges(t, axes[int(Dimension.Horizontal)].edges[:], expected_h_edges)
	expect_edges(t, axes[int(Dimension.Vertical)].edges[:], expected_v_edges)
}

expect_edges :: proc(t: ^testing.T, edges: []Edge, expected: []Expected_Edge, loc := #caller_location) {
	testing.expect_value(t, len(edges), len(expected), loc = loc)
	for edge, ix in edges {
		if ix < len(expected) {
			actual := Expected_Edge{edge.pos, edge.flags}
			testing.expectf(
				t,
				actual == expected[ix],
				"edge %d: expected %v, got %v",
				ix,
				expected[ix],
				actual,
				loc = loc,
			)
		}
	}
}
