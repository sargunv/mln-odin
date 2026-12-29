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
CUBIC_GLYF :: "../read_fonts/testdata/model-outline-01/fonts/cubic_glyf.ttf"
AHEM :: "../read_fonts/testdata/model-font-01/fonts/ahem.ttf"

@(test)
port__outline__autohint__hint__outline__tests__hinted_coords_and_metrics_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline, metrics, ok := hint_font_outline(
		t,
		NOTOSERIFHEBREW_AUTOHINT_METRICS,
		16,
		font_types.Glyph_Id(9),
		STYLE_CLASS_HEBR,
	)
	if !ok {
		return
	}
	defer outline_destroy(&outline)
	// Expected values were painfully extracted from FreeType with some
	// printf debugging
	expected_coords := [?][2]i32 {
		{133, -256},
		{133, 282},
		{133, 343},
		{146, 431},
		{158, 463},
		{158, 463},
		{57, 463},
		{30, 463},
		{0, 495},
		{0, 534},
		{0, 548},
		{2, 570},
		{11, 604},
		{17, 633},
		{50, 633},
		{50, 629},
		{50, 604},
		{77, 576},
		{101, 576},
		{163, 576},
		{180, 576},
		{192, 562},
		{192, 542},
		{192, 475},
		{190, 457},
		{187, 423},
		{187, 366},
		{187, 315},
		{187, -220},
		{178, -231},
		{159, -248},
		{146, -256},
	}
	expect_coords(t, &outline, expected_coords[:])
	expected_metrics := Hinted_Metrics {
		x_scale = 67109,
		edge_metrics = Edge_Metrics{left_opos = 15, left_pos = 0, right_opos = 210, right_pos = 192},
	}
	testing.expect_value(t, metrics, expected_metrics)
}

@(test)
port__outline__autohint__hint__outline__tests__recorder_collects_edge_and_point_actions :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_data(t, NOTOSERIFHEBREW_AUTOHINT_METRICS)
	defer delete(data)
	if !data_ok {
		return
	}
	font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(data)), 0)
	if !testing.expect(t, font_ok) {
		return
	}
	defer read_fonts.font_destroy(&font)
	cx := font_context_make(&font, read_fonts.font_outline_glyphs(&font))
	shaper := shaper_make(&cx.autohint_context, .Nominal)
	outline := outline_default()
	defer outline_destroy(&outline)
	_, filled, draw_err := autohint_context_fill_outline(&cx.autohint_context, font_types.Glyph_Id(9), &outline, .Jit)
	if !testing.expect(t, filled) || !testing.expect(t, draw_err == nil) {
		return
	}
	metrics := compute_unscaled_style_metrics(&shaper, &style_classes[STYLE_CLASS_HEBR], .Jit)
	defer unscaled_style_metrics_destroy(&metrics)
	scale := scale_make(
		16,
		i32(read_fonts.font_units_per_em(&font)),
		Style_Normal{},
		target_default(),
		unscaled_style_metrics_style_class(&metrics).script.group,
	)
	recorder := hints_recorder_default()
	defer hints_recorder_destroy(&recorder)

	plan := hint_outline_with_recorder(&outline, &metrics, &scale, nil, &recorder)
	defer hinted_plan_destroy(&plan)

	any_blue, any_edge, any_point: bool
	for record in recorder.actions {
		switch action in record {
		case Edge_Hint:
			any_blue ||= action.blue != nil
			#partial switch action.action {
			case .Blue, .Blue_Anchor, .Anchor, .Stem, .Adjust:
				any_edge = true
			}
		case Point_Hint:
			switch action.action {
			case .Ip_Before, .Ip_After, .Ip_On, .Ip_Between:
				any_point = true
			}
		}
	}
	testing.expect(t, any_blue)
	testing.expect(t, any_edge)
	testing.expect(t, any_point)
}

@(test)
port__outline__autohint__hint__outline__tests__hinted_coords_and_metrics_cjk :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline, metrics, ok := hint_font_outline(
		t,
		NOTOSERIFTC_AUTOHINT_METRICS,
		16,
		font_types.Glyph_Id(9),
		STYLE_CLASS_HANI,
	)
	if !ok {
		return
	}
	defer outline_destroy(&outline)
	// Expected values were painfully extracted from FreeType with some
	// printf debugging
	expected_coords := [?][2]i32 {
		{279, 768},
		{568, 768},
		{618, 829},
		{618, 829},
		{634, 812},
		{657, 788},
		{685, 758},
		{695, 746},
		{692, 720},
		{667, 720},
		{288, 720},
		{704, 704},
		{786, 694},
		{785, 685},
		{777, 672},
		{767, 670},
		{767, 163},
		{767, 159},
		{750, 148},
		{728, 142},
		{716, 142},
		{704, 142},
		{402, 767},
		{473, 767},
		{473, 740},
		{450, 598},
		{338, 357},
		{236, 258},
		{220, 270},
		{274, 340},
		{345, 499},
		{390, 675},
		{344, 440},
		{398, 425},
		{464, 384},
		{496, 343},
		{501, 307},
		{486, 284},
		{458, 281},
		{441, 291},
		{434, 314},
		{398, 366},
		{354, 416},
		{334, 433},
		{832, 841},
		{934, 830},
		{932, 819},
		{914, 804},
		{896, 802},
		{896, 30},
		{896, 5},
		{885, -35},
		{848, -60},
		{809, -65},
		{807, -51},
		{794, -27},
		{781, -19},
		{767, -11},
		{715, 0},
		{673, 5},
		{673, 21},
		{673, 21},
		{707, 18},
		{756, 15},
		{799, 13},
		{807, 13},
		{821, 13},
		{832, 23},
		{832, 35},
		{407, 624},
		{594, 624},
		{594, 546},
		{396, 546},
		{569, 576},
		{558, 576},
		{599, 614},
		{677, 559},
		{671, 552},
		{654, 547},
		{636, 545},
		{622, 458},
		{572, 288},
		{488, 130},
		{357, -5},
		{259, -60},
		{246, -45},
		{327, 9},
		{440, 150},
		{516, 311},
		{558, 486},
		{128, 542},
		{158, 581},
		{226, 576},
		{223, 562},
		{207, 543},
		{193, 539},
		{193, -44},
		{193, -46},
		{175, -56},
		{152, -64},
		{141, -64},
		{128, -64},
		{195, 850},
		{300, 820},
		{295, 799},
		{259, 799},
		{234, 712},
		{163, 543},
		{80, 395},
		{33, 338},
		{19, 347},
		{54, 410},
		{120, 575},
		{176, 759},
	}
	expect_coords(t, &outline, expected_coords[:])
	expected_metrics := Hinted_Metrics {
		x_scale = 67109,
		edge_metrics = Edge_Metrics{left_opos = 141, left_pos = 128, right_opos = 933, right_pos = 896},
	}
	testing.expect_value(t, metrics, expected_metrics)
}

// Empty glyphs (like spaces) have no edges and therefore no edge
// metrics
@(test)
port__outline__autohint__hint__outline__tests__missing_edge_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline, metrics, ok := hint_font_outline(t, CUBIC_GLYF, 16, font_types.Glyph_Id(1), STYLE_CLASS_LATN)
	if !ok {
		return
	}
	defer outline_destroy(&outline)
	expected_metrics := Hinted_Metrics {
		x_scale      = 65536,
		edge_metrics = nil,
	}
	testing.expect_value(t, metrics, expected_metrics)
}

// Specific test case for <https://issues.skia.org/issues/344529168> which
// uses the Ahem <https://web-platform-tests.org/writing-tests/ahem.html>
// font
@(test)
port__outline__autohint__hint__outline__tests__skia_ahem_test_case :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline, _, ok := hint_font_outline(
		t,
		AHEM,
		24,
		// This glyph is the typical Ahem block square; the link to the
		// font description above more detail.
		font_types.Glyph_Id(5),
		STYLE_CLASS_LATN,
	)
	if !ok {
		return
	}
	defer outline_destroy(&outline)
	expected_coords := [?][2]i32{{0, 1216}, {1536, 1216}, {1536, -320}, {0, -320}}
	// See <https://issues.skia.org/issues/344529168#comment3>
	// Note that Skia inverts y coords
	expected_float_coords := [?][2]f32{{0, 19}, {24, 19}, {24, -5}, {0, -5}}
	expect_coords(t, &outline, expected_coords[:])
	for point, ix in outline.points {
		if ix < len(expected_float_coords) {
			testing.expect_value(t, [2]f32{f32(point.x) / 64, f32(point.y) / 64}, expected_float_coords[ix])
		}
	}
}

// Hints glyph `gid` of a testdata font at its default location. Fails the test,
// with `ok` false, when it cannot; otherwise the outline is the caller's to
// destroy.
hint_font_outline :: proc(
	t: ^testing.T,
	font_path: string,
	size: f32,
	gid: font_types.Glyph_Id,
	class_ix: int,
	loc := #caller_location,
) -> (
	outline: Outline,
	hinted_metrics: Hinted_Metrics,
	ok: bool,
) {
	data, data_ok := read_font_data(t, font_path, loc)
	defer delete(data)
	if !data_ok {
		return
	}
	font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(data)), 0)
	if !testing.expect(t, font_ok, loc = loc) {
		return
	}
	defer read_fonts.font_destroy(&font)
	cx := font_context_make(&font, read_fonts.font_outline_glyphs(&font))
	shaper := shaper_make(&cx.autohint_context, .Nominal)
	outline = outline_default()
	_, filled, draw_err := autohint_context_fill_outline(&cx.autohint_context, gid, &outline, .Jit)
	if !testing.expect(t, filled, loc = loc) || !testing.expect(t, draw_err == nil, loc = loc) {
		outline_destroy(&outline)
		return
	}
	metrics := compute_unscaled_style_metrics(&shaper, &style_classes[class_ix], .Jit)
	defer unscaled_style_metrics_destroy(&metrics)
	scale := scale_make(
		size,
		i32(read_fonts.font_units_per_em(&font)),
		Style_Normal{},
		target_default(),
		unscaled_style_metrics_style_class(&metrics).script.group,
	)
	hinted_metrics = hint_outline(&outline, &metrics, &scale, nil)
	return outline, hinted_metrics, true
}

// The bytes of a testdata font; free them with `delete`.
read_font_data :: proc(t: ^testing.T, font_path: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(font_path)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	ok = testing.expectf(t, err == nil, "could not read %s", path, loc = loc)
	return
}

expect_coords :: proc(t: ^testing.T, outline: ^Outline, expected: [][2]i32, loc := #caller_location) {
	testing.expect_value(t, len(outline.points), len(expected), loc = loc)
	for point, ix in outline.points {
		if ix < len(expected) {
			coords := [2]i32{point.x, point.y}
			testing.expectf(
				t,
				coords == expected[ix],
				"point %d: expected %v, got %v",
				ix,
				expected[ix],
				coords,
				loc = loc,
			)
		}
	}
}
