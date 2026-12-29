#+test
#+private file
package mln_third_party_skrifa

// The fonts are those of the unpublished `font-test-data` crate
// (testdata/autohint-outline-07/README.md).

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

CANTARELL_VF_TRIMMED :: "../read_fonts/testdata/cff-02/cantarell_vf_trimmed.ttf"
CUBIC_GLYF :: "../read_fonts/testdata/model-outline-01/fonts/cubic_glyf.ttf"
MOSTLY_OFF_CURVE :: "testdata/autohint-outline-07/fonts/mostly_off_curve.ttf"
STARTING_OFF_CURVE :: "testdata/autohint-outline-07/fonts/starts_off_curve.ttf"
NOTOSERIFHEBREW_AUTOHINT_METRICS :: "testdata/autohint-topo-09/fonts/notoserifhebrew_autohint_metrics.ttf"

// The bytes of `path`, relative to the package; free them with `delete`.
read_file :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(rel)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// A font of testdata and its bytes. Destroy with `test_font_destroy`; borrow
// `font` only once this has its final address.
Test_Font :: struct {
	font: read_fonts.Font, // Owned.
	data: []u8, // Owned.
}

// Opens the font file `rel` of this package. Destroy with `test_font_destroy`.
test_font :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (self: Test_Font, ok: bool) {
	self.data = read_file(t, rel, loc) or_return
	self.font, ok = read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(self.data)), 0)
	testing.expectf(t, ok, "%s: no font", rel, loc = loc)
	if !ok {
		delete(self.data)
		return {}, false
	}
	return self, true
}

test_font_destroy :: proc(self: ^Test_Font) {
	read_fonts.font_destroy(&self.font)
	delete(self.data)
	self^ = {}
}

// Points far outside the em, as transformed components can place them,
// are analyzed without overflow.
@(test)
port__outline__autohint__outline__tests__distant_points_are_analyzed :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline := outline_default()
	defer outline_destroy(&outline)
	for far in ([?]i32{1 << 26, max(i32)}) {
		outline_reset(&outline, 1000)
		sink := &outline.unscaled_outline_sink
		read_fonts.unscaled_outline_sink_start_contour(sink)
		for p in ([?][2]i32{{-far, -far}, {far, -far}, {far, far}, {min(i32), far}}) {
			read_fonts.unscaled_outline_sink_point(sink, p.x, p.y, {.On_Curve})
		}
		read_fonts.unscaled_outline_sink_end_contour(sink)
		outline.advance = far
		err := outline_analyze_and_validate(&outline, font_types.Glyph_Id(0), .Jit)
		testing.expect_value(t, err, nil)
		scale := scale_make(16.0, 1000, Style{}, target_default(), Script_Group{})
		outline_scale(&outline, &scale)
	}
}

@(test)
port__outline__autohint__outline__tests__direction_from_vectors :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, direction_make(-100, 0), Direction.Left)
	testing.expect_value(t, direction_make(100, 0), Direction.Right)
	testing.expect_value(t, direction_make(0, -100), Direction.Down)
	testing.expect_value(t, direction_make(0, 100), Direction.Up)
	testing.expect_value(t, direction_make(7, 100), Direction.Up)
	// This triggers the too close heuristic
	testing.expect_value(t, direction_make(8, 100), Direction.None)
}

@(test)
port__outline__autohint__outline__tests__direction_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	hori := [?]Direction{.Left, .Right}
	vert := [?]Direction{.Up, .Down}
	for h in hori {
		for h2 in hori {
			testing.expect(t, direction_is_same_axis(h, h2))
			if h != h2 {
				testing.expect(t, direction_is_opposite(h, h2))
			} else {
				testing.expect(t, !direction_is_opposite(h, h2))
			}
		}
		for v in vert {
			testing.expect(t, !direction_is_same_axis(h, v))
			testing.expect(t, !direction_is_opposite(h, v))
		}
	}
	for v in vert {
		for v2 in vert {
			testing.expect(t, direction_is_same_axis(v, v2))
			if v != v2 {
				testing.expect(t, direction_is_opposite(v, v2))
			} else {
				testing.expect(t, !direction_is_opposite(v, v2))
			}
		}
	}
}

Expected_Point :: struct {
	x:       i32,
	y:       i32,
	in_dir:  Direction,
	out_dir: Direction,
	flags:   u8,
}

@(test)
port__outline__autohint__outline__tests__fill_outline :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline, ok := make_outline(t, NOTOSERIFHEBREW_AUTOHINT_METRICS, 8)
	if !ok do return
	defer outline_destroy(&outline)
	expected := [?]Expected_Point {
		// (x, y, in_dir, out_dir, flags)
		{107, 0, .Left, .Left, 3},
		{85, 0, .Left, .None, 2},
		{55, 26, .None, .Up, 2},
		{55, 71, .Up, .Up, 3},
		{55, 332, .Up, .Up, 3},
		{55, 360, .Up, .None, 2},
		{67, 411, .None, .None, 2},
		{93, 459, .None, .None, 2},
		{112, 481, .None, .Up, 1},
		{112, 504, .Up, .Right, 1},
		{168, 504, .Right, .Down, 1},
		{168, 483, .Down, .None, 1},
		{153, 473, .None, .None, 2},
		{126, 428, .None, .None, 2},
		{109, 366, .None, .Down, 2},
		{109, 332, .Down, .Down, 3},
		{109, 109, .Down, .Right, 1},
		{407, 109, .Right, .Right, 3},
		{427, 109, .Right, .None, 2},
		{446, 136, .None, .None, 2},
		{453, 169, .None, .Up, 2},
		{453, 178, .Up, .Up, 3},
		{453, 374, .Up, .Up, 3},
		{453, 432, .Up, .None, 2},
		{400, 483, .None, .Left, 2},
		{362, 483, .Left, .Left, 3},
		{109, 483, .Left, .Left, 3},
		{86, 483, .Left, .None, 2},
		{62, 517, .None, .Up, 2},
		{62, 555, .Up, .Up, 3},
		{62, 566, .Up, .None, 2},
		{64, 587, .None, .None, 2},
		{71, 619, .None, .None, 2},
		{76, 647, .None, .Right, 1},
		{103, 647, .Right, .Down, 9},
		{103, 644, .Down, .Down, 3},
		{103, 619, .Down, .None, 2},
		{131, 592, .None, .Right, 2},
		{155, 592, .Right, .Right, 3},
		{386, 592, .Right, .Right, 3},
		{437, 592, .Right, .None, 2},
		{489, 552, .None, .None, 2},
		{507, 485, .None, .Down, 2},
		{507, 443, .Down, .Down, 3},
		{507, 75, .Down, .Down, 3},
		{507, 40, .Down, .None, 2},
		{470, 0, .None, .Left, 2},
		{436, 0, .Left, .Left, 3},
	}
	testing.expect_value(t, len(outline.points), len(expected))
	for i in 0 ..< min(len(outline.points), len(expected)) {
		point := outline.points[i]
		actual := Expected_Point{point.fx, point.fy, point.in_dir, point.out_dir, transmute(u8)point.flags}
		testing.expectf(t, actual == expected[i], "point %d: got %v, expected %v", i, actual, expected[i])
	}
}

// Appends default points until the outline has `len_`.
resize_points :: proc(outline: ^Outline, len_: int) {
	for len(outline.points) < len_ {
		append(&outline.points, POINT_DEFAULT)
	}
}

@(test)
port__outline__autohint__outline__tests__fill_sanity_checks_u16_index_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline := outline_default()
	defer outline_destroy(&outline)
	gid := font_types.Glyph_Id(42)
	quirks := Quirks_Mode.Jit
	resize_points(&outline, int(max(u16)) + 1)
	resize(&outline.contours, int(max(u16)) + 1)
	testing.expect_value(t, outline_analyze_and_validate(&outline, gid, quirks), nil)
	resize_points(&outline, int(max(u16)) + 2)
	testing.expect_value(
		t,
		outline_analyze_and_validate(&outline, gid, quirks),
		Draw_Error(Draw_Error_Too_Many_Points(gid)),
	)
	clear(&outline.points)
	resize(&outline.contours, int(max(u16)) + 2)
	testing.expect_value(
		t,
		outline_analyze_and_validate(&outline, gid, quirks),
		Draw_Error(Draw_Error_Too_Many_Points(gid)),
	)
}

@(test)
port__outline__autohint__outline__tests__link_points_handles_max_points_last_next_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline := outline_default()
	defer outline_destroy(&outline)
	resize_points(&outline, int(max(u16)) + 1)
	append(&outline.contours, Contour{first_ix = 0, last_ix = max(u16)})
	quirks := Quirks_Mode.Jit
	testing.expect_value(t, outline_analyze_and_validate(&outline, font_types.Glyph_Id(0), quirks), nil)
	// The loop writes `ix + 1` to next_ix first, which overflows for the
	// last point; this should then be patched to the contour's first index.
	testing.expect_value(t, int(outline.points[0].prev_ix), int(max(u16)))
	testing.expect_value(t, int(outline.points[0].next_ix), 1)
	testing.expect_value(t, int(outline.points[int(max(u16))].prev_ix), int(max(u16)) - 1)
	testing.expect_value(t, int(outline.points[int(max(u16))].next_ix), 0)
}

@(test)
port__outline__autohint__outline__tests__orientation :: proc(t: ^testing.T) {
	testkit.begin(t)
	tt_outline, tt_ok := make_outline(t, NOTOSERIFHEBREW_AUTOHINT_METRICS, 8)
	if !tt_ok do return
	defer outline_destroy(&tt_outline)
	// TrueType outlines are counter clockwise
	testing.expect_value(t, tt_outline.orientation, Orientation.Counter_Clockwise)
	ps_outline, ps_ok := make_outline(t, CANTARELL_VF_TRIMMED, 4)
	if !ps_ok do return
	defer outline_destroy(&ps_outline)
	// PostScript outlines are clockwise
	testing.expect_value(t, ps_outline.orientation, Orientation.Clockwise)
}

// Free with `outline_destroy`.
make_outline :: proc(
	t: ^testing.T,
	rel: string,
	glyph_id: u32,
	loc := #caller_location,
) -> (
	outline: Outline,
	ok: bool,
) {
	font := test_font(t, rel, loc) or_return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	outline = outline_default()
	expect_filled(t, &cx, font_types.Glyph_Id(glyph_id), &outline, loc)
	return outline, true
}

// Fills `outline` with `glyph`, and fails the test if it has none.
expect_filled :: proc(
	t: ^testing.T,
	cx: ^Font_Context,
	glyph: font_types.Glyph_Id,
	outline: ^Outline,
	loc := #caller_location,
) {
	_, ok, err := autohint_context_fill_outline(&cx.autohint_context, glyph, outline, .Jit)
	testing.expect(t, ok, "no outline", loc = loc)
	testing.expect_value(t, err, nil, loc = loc)
}

@(test)
port__outline__autohint__outline__tests__mostly_off_curve_to_path_scan_backward :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare_path_conversion(t, MOSTLY_OFF_CURVE, .Free_Type)
}

@(test)
port__outline__autohint__outline__tests__mostly_off_curve_to_path_scan_forward :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare_path_conversion(t, MOSTLY_OFF_CURVE, .Harf_Buzz)
}

@(test)
port__outline__autohint__outline__tests__starting_off_curve_to_path_scan_backward :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare_path_conversion(t, STARTING_OFF_CURVE, .Free_Type)
}

@(test)
port__outline__autohint__outline__tests__starting_off_curve_to_path_scan_forward :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare_path_conversion(t, STARTING_OFF_CURVE, .Harf_Buzz)
}

@(test)
port__outline__autohint__outline__tests__cubic_to_path_scan_backward :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare_path_conversion(t, CUBIC_GLYF, .Free_Type)
}

@(test)
port__outline__autohint__outline__tests__cubic_to_path_scan_forward :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare_path_conversion(t, CUBIC_GLYF, .Harf_Buzz)
}

@(test)
port__outline__autohint__outline__tests__cff_to_path_scan_backward :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare_path_conversion(t, CANTARELL_VF_TRIMMED, .Free_Type)
}

@(test)
port__outline__autohint__outline__tests__cff_to_path_scan_forward :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare_path_conversion(t, CANTARELL_VF_TRIMMED, .Harf_Buzz)
}

// Records a path as SVG path data. Destroy with `svg_pen_destroy`.
Svg_Pen :: struct {
	path_sink: read_fonts.Path_Sink,
	text:      strings.Builder, // Owned.
}

svg_pen_make :: proc() -> Svg_Pen {
	return Svg_Pen{path_sink = {vtable = &svg_pen_vtable}, text = strings.builder_make()}
}

svg_pen_destroy :: proc(self: ^Svg_Pen) {
	strings.builder_destroy(&self.text)
}

svg_pen_command :: proc(sink: ^read_fonts.Path_Sink, name: string, coords: ..f32) {
	self := container_of(sink, Svg_Pen, "path_sink")
	if strings.builder_len(self.text) != 0 {
		strings.write_byte(&self.text, ' ')
	}
	strings.write_string(&self.text, name)
	for coord, i in coords {
		if i > 0 {
			strings.write_byte(&self.text, i % 2 == 1 ? ',' : ' ')
		}
		support.write_rust_display_f32(&self.text, coord)
	}
}

@(rodata)
svg_pen_vtable := read_fonts.Path_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		svg_pen_command(sink, "M", x, y)
	},
	line_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		svg_pen_command(sink, "L", x, y)
	},
	quad_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, x, y: f32) {
		svg_pen_command(sink, "Q", cx0, cy0, x, y)
	},
	curve_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		svg_pen_command(sink, "C", cx0, cy0, cx1, cy1, x, y)
	},
	close = proc(sink: ^read_fonts.Path_Sink) {
		svg_pen_command(sink, "Z")
	},
}

// Ensures autohint path conversion matches the base scaler path
// conversion for all glyphs in the given font with a certain
// path style.
compare_path_conversion :: proc(t: ^testing.T, rel: string, path_style: Path_Style, loc := #caller_location) {
	font, ok := test_font(t, rel, loc)
	if !ok do return
	defer test_font_destroy(&font)
	glyph_count := read_fonts.font_num_glyphs(&font.font)
	testing.expect(t, glyph_count > 0, loc = loc)
	glyphs := read_fonts.font_outline_glyphs(&font.font)
	cx := font_context_make(&font.font, glyphs)
	report := strings.builder_make()
	defer strings.builder_destroy(&report)
	// And all glyphs
	for gid in 0 ..< glyph_count {
		glyph, glyph_ok := read_fonts.outline_glyphs_get(&glyphs, font_types.Glyph_Id(gid))
		testing.expectf(t, glyph_ok, "glyph %d has no outline", gid, loc = loc)
		// Unscaled, unhinted code path
		base_svg := svg_pen_make()
		defer svg_pen_destroy(&base_svg)
		options := read_fonts.Draw_Options {
			contour_start = path_contour_start_from_path_style(path_style),
		}
		_, base_err := read_fonts.outline_glyph_draw(
			&glyph,
			&options,
			read_fonts.Draw_Memory_Scratch{},
			&base_svg.path_sink,
		)
		testing.expect_value(t, base_err, read_fonts.Error.None, loc = loc)
		// Autohinter outline code path
		outline := outline_default()
		defer outline_destroy(&outline)
		expect_filled(t, &cx, font_types.Glyph_Id(gid), &outline, loc)
		// The to_path proc uses the (x, y) coords which aren't filled
		// until we scale (and we aren't doing that here) so update
		// them with 26.6 values manually
		for &point in outline.points {
			point.x = point.fx << 6
			point.y = point.fy << 6
		}
		autohint_svg := svg_pen_make()
		defer svg_pen_destroy(&autohint_svg)
		testing.expect_value(t, outline_to_path(&outline, path_style, &autohint_svg.path_sink), nil, loc = loc)
		expected, got := strings.to_string(base_svg.text), strings.to_string(autohint_svg.text)
		if expected != got {
			fmt.sbprintf(&report, "\n[glyph %d]\nexpected: %s\n     got: %s", gid, expected, got)
		}
	}
	testing.expectf(
		t,
		strings.builder_len(report) == 0,
		"outline to path comparison failed:%s",
		strings.to_string(report),
		loc = loc,
	)
}
