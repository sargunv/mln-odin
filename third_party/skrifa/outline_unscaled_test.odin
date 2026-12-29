#+test
#+private file
package mln_third_party_skrifa

// Each outline is drawn through a `Font_Context`.

import "core:os"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

CANTARELL_VF_TRIMMED :: "../read_fonts/testdata/cff-02/cantarell_vf_trimmed.ttf"
CUBIC_GLYF :: "../read_fonts/testdata/model-outline-01/fonts/cubic_glyf.ttf"
MATERIAL_SYMBOLS_SUBSET :: "../read_fonts/testdata/model-varc-01/fonts/material_symbols_subset.ttf"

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

// The font in the file `rel`, relative to the package. A file that is missing
// or no font fails the test.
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

// The points of a glyph. Free with `unscaled_outline_buf_destroy`.
drawn :: proc(
	t: ^testing.T,
	rel: string,
	glyph_id: u32,
	loc := #caller_location,
) -> (
	outline: Unscaled_Outline_Buf,
	ok: bool,
) {
	font := test_font(t, rel, loc) or_return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	outline = unscaled_outline_buf_make()
	_, some, err := autohint_context_draw_unscaled(&cx.autohint_context, font_types.Glyph_Id(glyph_id), &outline)
	testing.expect(t, some, "no outline", loc = loc)
	testing.expect_value(t, err, nil, loc = loc)
	return outline, true
}

// A point's position and its flags' bits.
Expected_Point :: struct {
	x:     i32,
	y:     i32,
	flags: u8,
}

// Expects the points of a glyph.
expect_points :: proc(t: ^testing.T, rel: string, glyph_id: u32, expected: []Expected_Point, loc := #caller_location) {
	outline, ok := drawn(t, rel, glyph_id, loc)
	if !ok do return
	defer unscaled_outline_buf_destroy(&outline)
	points := unscaled_outline_buf_as_ref(&outline).points
	testing.expect_value(t, len(points), len(expected), loc = loc)
	for i in 0 ..< min(len(points), len(expected)) {
		point := points[i]
		actual := Expected_Point{point.x, point.y, transmute(u8)point.flags}
		testing.expectf(t, actual == expected[i], "point %d: got %v, expected %v", i, actual, expected[i], loc = loc)
	}
}

@(test)
port__outline__unscaled__tests__read_glyf_outline :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]Expected_Point {
		// contour 0
		{400, 80, 1},
		{400, 360, 1},
		{320, 360, 1},
		{320, 600, 1},
		{320, 633, 0},
		{367, 680, 0},
		{400, 680, 1},
		{560, 680, 1},
		{593, 680, 0},
		{640, 633, 0},
		{640, 600, 1},
		{640, 360, 1},
		{560, 360, 1},
		{560, 80, 1},
		// contour 1
		{480, 720, 1},
		{447, 720, 0},
		{400, 767, 0},
		{400, 800, 1},
		{400, 833, 0},
		{447, 880, 0},
		{480, 880, 1},
		{513, 880, 0},
		{560, 833, 0},
		{560, 800, 1},
		{560, 767, 0},
		{513, 720, 0},
	}
	expect_points(t, MATERIAL_SYMBOLS_SUBSET, 5, expected[:])
}

@(test)
port__outline__unscaled__tests__read_cubic_glyf_outline :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]Expected_Point {
		// contour 0
		{278, 710, 1},
		{278, 470, 1},
		{300, 500, 128},
		{800, 500, 128},
		{998, 470, 1},
		{998, 710, 1},
	}
	expect_points(t, CUBIC_GLYF, 2, expected[:])
}

@(test)
port__outline__unscaled__tests__read_cff_outline :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]Expected_Point {
		// contour 0
		{83, 0, 1},
		{163, 0, 1},
		{163, 482, 1},
		{83, 482, 1},
		// contour 1
		{124, 595, 1},
		{160, 595, 128},
		{181, 616, 128},
		{181, 652, 1},
		{181, 688, 128},
		{160, 709, 128},
		{124, 709, 1},
		{88, 709, 128},
		{67, 688, 128},
		{67, 652, 1},
		{67, 616, 128},
		{88, 595, 128},
	}
	expect_points(t, CANTARELL_VF_TRIMMED, 2, expected[:])
}

@(test)
port__outline__unscaled__tests__find_vertical_extrema :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf, ok := drawn(t, MATERIAL_SYMBOLS_SUBSET, 5)
	if !ok do return
	defer unscaled_outline_buf_destroy(&buf)
	outline := unscaled_outline_buf_as_ref(&buf)
	// Find the maximum Y value and its containing contour
	top_y: Maybe(i32)
	top_contour, top_point_ix, top_ok := unscaled_outline_ref_find_last_contour(
		outline,
		proc(point: ^Unscaled_Point, top_y: ^Maybe(i32)) -> bool {
			y, ok := top_y.?
			if !ok || point.y > y {
				top_y^ = point.y
				return true
			}
			return false
		},
		&top_y,
	)
	testing.expect(t, top_ok)
	testing.expect_value(t, top_contour, support.Range(int){14, 26})
	testing.expect_value(t, top_point_ix, 5)
	testing.expect_value(t, top_y, 880)
	// Find the minimum Y value and its containing contour
	bottom_y: Maybe(i32)
	bottom_contour, bottom_point_ix, bottom_ok := unscaled_outline_ref_find_last_contour(
		outline,
		proc(point: ^Unscaled_Point, bottom_y: ^Maybe(i32)) -> bool {
			y, ok := bottom_y.?
			if !ok || point.y < y {
				bottom_y^ = point.y
				return true
			}
			return false
		},
		&bottom_y,
	)
	testing.expect(t, bottom_ok)
	testing.expect_value(t, bottom_contour, support.Range(int){0, 14})
	testing.expect_value(t, bottom_point_ix, 0)
	testing.expect_value(t, bottom_y, 80)
}
