#+test
#+private file
package mln_third_party_read_fonts

// The fonts are built here, each with the glyphs that a test looks at, and
// `glyf`, `head` and `loca` tables.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Big-endian writers.

push_be16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

push_be32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

push_bytes :: proc(b: ^[dynamic]u8, bytes_: []u8) {
	append(b, ..bytes_)
}

// The fonts.

// A font of the given glyph records, with `glyf`, `head` and `loca` tables
// (a long `loca` when `long`). Free it with `delete`.
build_glyf_font :: proc(glyphs: [][]u8, long: bool) -> []u8 {
	glyf: [dynamic]u8
	defer delete(glyf)
	offsets: [dynamic]u32
	defer delete(offsets)
	for g in glyphs {
		append(&offsets, u32(len(glyf)))
		push_bytes(&glyf, g)
		if len(glyf) % 2 != 0 {
			append(&glyf, 0)
		}
	}
	append(&offsets, u32(len(glyf)))
	loca: [dynamic]u8
	defer delete(loca)
	for o in offsets {
		if long {
			push_be32(&loca, o)
		} else {
			push_be16(&loca, u16(o / 2))
		}
	}
	head: [54]u8
	head[51] = 1 if long else 0

	font: [dynamic]u8
	header_len := 12 + 3 * 16
	push_be32(&font, font_types.TT_SFNT_VERSION)
	push_be16(&font, 3) // num tables
	push_be16(&font, 32) // search range
	push_be16(&font, 1) // entry selector
	push_be16(&font, 16) // range shift
	tables := [3]struct {
		tag:  font_types.Tag,
		data: []u8,
	}{{GLYF_TAG, glyf[:]}, {font_types.Tag{'h', 'e', 'a', 'd'}, head[:]}, {LOCA_TAG, loca[:]}}
	offset := header_len
	for table in tables {
		append(&font, table.tag[0], table.tag[1], table.tag[2], table.tag[3])
		push_be32(&font, 0) // checksum
		push_be32(&font, u32(offset))
		push_be32(&font, u32(len(table.data)))
		offset += (len(table.data) + 3) / 4 * 4
	}
	for table in tables {
		push_bytes(&font, table.data)
		for len(font) % 4 != 0 {
			append(&font, 0)
		}
	}
	return font[:]
}

// The `loca` table, in the format that `head` says, and the `glyf` table.
stand_in_loca_glyf :: proc(font: ^Font_Ref) -> (loca: Loca, glyf: Glyf, ok: bool) {
	head := font_ref_table_data(font, font_types.Tag{'h', 'e', 'a', 'd'}) or_return
	format, format_err := font_data_read_at(head, i16, 50)
	if format_err != nil {
		return
	}
	loca_data := font_ref_table_data(font, LOCA_TAG) or_return
	loca_err: Read_Error
	loca, loca_err = loca_read(loca_data, format == 1)
	if loca_err != nil {
		return
	}
	glyf_data := font_ref_table_data(font, GLYF_TAG) or_return
	glyf_err: Read_Error
	glyf, glyf_err = font_read_read(Glyf, glyf_data)
	return loca, glyf, glyf_err == nil
}

// A simple glyph record: the contours' end points, then the flags and the
// coordinates as given (no instructions).
simple_record :: proc(b: ^[dynamic]u8, ends: []u16, flags: []u8, coords: []u8) {
	push_be16(b, u16(len(ends)))
	for _ in 0 ..< 4 {
		push_be16(b, 0)
	}
	for e in ends {
		push_be16(b, e)
	}
	push_be16(b, 0) // instruction length
	push_bytes(b, flags)
	push_bytes(b, coords)
}

// Points as their deltas: the x coordinates (i16 each), then the y ones.
coords_of :: proc(b: ^[dynamic]u8, points: [][2]i16) {
	prev: i16
	for p in points {
		push_be16(b, u16(p.x - prev))
		prev = p.x
	}
	prev = 0
	for p in points {
		push_be16(b, u16(p.y - prev))
		prev = p.y
	}
}

// A font whose glyph 0 is two rectangles. Free it with `delete`.
colr_gradient_rect :: proc() -> []u8 {
	glyph: [dynamic]u8
	defer delete(glyph)
	points := [][2]i16{{5, 0}, {5, 100}, {45, 100}, {45, 0}, {10, 5}, {40, 5}, {40, 95}, {10, 95}}
	coords: [dynamic]u8
	defer delete(coords)
	coords_of(&coords, points)
	// ON_CURVE | REPEAT_FLAG, repeated for all eight points.
	simple_record(&glyph, {3, 7}, {0x09, 7}, coords[:])
	return build_glyf_font({glyph[:]}, false)
}

// A font whose glyph 2 has one contour of cubic curves. Free it with `delete`.
cubic_glyf :: proc() -> []u8 {
	square: [dynamic]u8
	defer delete(square)
	square_coords: [dynamic]u8
	defer delete(square_coords)
	coords_of(&square_coords, [][2]i16{{0, 0}, {0, 10}, {10, 10}, {10, 0}})
	simple_record(&square, {3}, {0x09, 3}, square_coords[:])
	glyph: [dynamic]u8
	defer delete(glyph)
	coords: [dynamic]u8
	defer delete(coords)
	coords_of(&coords, [][2]i16{{278, 710}, {278, 470}, {300, 500}, {800, 500}, {998, 470}, {998, 710}})
	// on, on, off cubic, off cubic, on, on
	simple_record(&glyph, {5}, {0x01, 0x01, 0x80, 0x80, 0x01, 0x01}, coords[:])
	return build_glyf_font({{}, square[:], glyph[:]}, true)
}

// A composite record of components (glyph id, extra flags) with byte
// offsets.
composite_record :: proc(b: ^[dynamic]u8, components: [][2]u16) {
	push_be16(b, u16(0xFFFF)) // -1 contours
	for _ in 0 ..< 4 {
		push_be16(b, 0)
	}
	for c, i in components {
		flags := c[1] | 0x0002 // ARGS_ARE_XY_VALUES
		if i + 1 < len(components) {
			flags |= 0x0020 // MORE_COMPONENTS
		}
		push_be16(b, flags)
		push_be16(b, c[0])
		append(b, 0, 0)
	}
}

// A font of whose glyphs only glyph 3 sets OVERLAP_SIMPLE and only glyph 2's
// second component sets OVERLAP_COMPOUND. Free it with `delete`.
vazirmatn_var :: proc() -> []u8 {
	square_coords: [dynamic]u8
	defer delete(square_coords)
	coords_of(&square_coords, [][2]i16{{0, 0}, {0, 10}, {10, 10}, {10, 0}})
	plain: [dynamic]u8
	defer delete(plain)
	simple_record(&plain, {3}, {0x09, 3}, square_coords[:])
	overlap: [dynamic]u8
	defer delete(overlap)
	// OVERLAP_SIMPLE on the first flag byte only.
	simple_record(&overlap, {3}, {0x41, 0x09, 2}, square_coords[:])
	overlap_late: [dynamic]u8
	defer delete(overlap_late)
	// OVERLAP_SIMPLE on a later flag byte, which does not count.
	simple_record(&overlap_late, {3}, {0x01, 0x49, 2}, square_coords[:])
	composite: [dynamic]u8
	defer delete(composite)
	composite_record(&composite, {{0, 0}, {1, 0x0400}})
	plain_composite: [dynamic]u8
	defer delete(plain_composite)
	composite_record(&plain_composite, {{1, 0}, {3, 0}})
	return build_glyf_font(
		{plain[:], overlap_late[:], composite[:], overlap[:], {}, plain_composite[:], plain[:]},
		false,
	)
}

// All TrueType glyphs in the given font; nil for one that is empty or can't be
// read.
all_glyphs :: proc(font_data: []u8, allocator := context.temp_allocator) -> (glyphs: []Maybe(Glyph), ok: bool) {
	font, err := font_ref_make(font_data)
	if err != nil {
		return
	}
	loca, glyf := stand_in_loca_glyf(&font) or_return
	glyph_count := u32(loca_len(&loca))
	glyphs_list := make([dynamic]Maybe(Glyph), allocator)
	for gid in 0 ..< glyph_count {
		found, found_ok := loca_get(&loca, font_types.Glyph_Id(gid), &glyf)
		if !found_ok {
			append(&glyphs_list, nil)
			continue
		}
		append(&glyphs_list, loca_glyph_into_glyph(found))
	}
	return glyphs_list[:], true
}

// The glyf table.

@(test)
port__tables__glyf__tests__simple_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := colr_gradient_rect()
	defer delete(data, context.allocator)
	font, err := font_ref_make(data)
	if !testing.expect(t, err == nil) {
		return
	}
	loca, glyf, ok := stand_in_loca_glyf(&font)
	if !testing.expect(t, ok) {
		return
	}
	found, found_ok := loca_get(&loca, font_types.Glyph_Id(0), &glyf)
	if !testing.expect(t, found_ok) {
		return
	}
	glyph, has_glyph := loca_glyph_into_glyph(found).?
	if !testing.expect(t, has_glyph) {
		return
	}
	testing.expect_value(t, glyph_number_of_contours(&glyph), 2)
	simple_glyph, is_simple := glyph.(Simple_Glyph)
	if !testing.expect(t, is_simple, "expected simple glyph") {
		return
	}
	ends: [dynamic]u16
	defer delete(ends)
	for x in simple_glyph_end_pts_of_contours(&simple_glyph) {
		append(&ends, font_types.big_endian_get(x))
	}
	testing.expect(t, slice_equal(ends[:], []u16{3, 7}))
	Pt :: struct {
		x, y:     i16,
		on_curve: bool,
	}
	points: [dynamic]Pt
	defer delete(points)
	it := simple_glyph_points(&simple_glyph)
	for pt in simple_glyph_points_next(&it) {
		append(&points, Pt{pt.x, pt.y, pt.on_curve})
	}
	testing.expect(
		t,
		slice_equal(
			points[:],
			[]Pt {
				{5, 0, true},
				{5, 100, true},
				{45, 100, true},
				{45, 0, true},
				{10, 5, true},
				{40, 5, true},
				{40, 95, true},
				{10, 95, true},
			},
		),
	)
}

slice_equal :: proc(a, b: []$T) -> bool {
	if len(a) != len(b) {
		return false
	}
	for x, i in a {
		if x != b[i] {
			return false
		}
	}
	return true
}

@(test)
port__tables__glyf__tests__simple_glyph_overlapping_contour_flag :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := vazirmatn_var()
	defer delete(data, context.allocator)
	glyphs, ok := all_glyphs(data)
	if !testing.expect(t, ok) {
		return
	}
	gids_with_overlap: [dynamic]int
	defer delete(gids_with_overlap)
	for &glyph, gid in glyphs {
		g := (&glyph.?) or_continue
		if s, simple := &g.(Simple_Glyph); simple && simple_glyph_has_overlapping_contours(s) {
			append(&gids_with_overlap, gid)
		}
	}
	// Only GID 3 has the overlap bit set
	expected_gids_with_overlap := []int{3}
	testing.expect(t, slice_equal(expected_gids_with_overlap, gids_with_overlap[:]))
}

@(test)
port__tables__glyf__tests__composite_glyph_overlapping_contour_flag :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := vazirmatn_var()
	defer delete(data, context.allocator)
	glyphs, ok := all_glyphs(data)
	if !testing.expect(t, ok) {
		return
	}
	gids_components_with_overlap: [dynamic][2]int
	defer delete(gids_components_with_overlap)
	for &glyph, gid in glyphs {
		g := (&glyph.?) or_continue
		composite := (&g.(Composite_Glyph)) or_continue
		it := composite_glyph_components(composite)
		comp_ix := 0
		for comp in composite_glyph_components_next(&it) {
			if .Overlap_Compound in comp.flags {
				append(&gids_components_with_overlap, [2]int{gid, comp_ix})
			}
			comp_ix += 1
		}
	}
	// Only GID 2, component 1 has the overlap bit set
	expected_gids_components_with_overlap := [][2]int{{2, 1}}
	testing.expect(t, slice_equal(expected_gids_components_with_overlap, gids_components_with_overlap[:]))
}

@(test)
port__tables__glyf__tests__composite_instructions_flag_on_any_component :: proc(t: ^testing.T) {
	testkit.begin(t)
	instructions := [3]u8{0x40, 0x01, 0x2A}
	for wide_first in ([2]bool{false, true}) {
		for pair in ([4][2]bool{{true, false}, {false, true}, {true, true}, {false, false}}) {
			first_flag, last_flag := pair[0], pair[1]
			first_flags := Composite_Glyph_Flags{.Args_Are_Xy_Values, .More_Components}
			last_flags := Composite_Glyph_Flags{.Args_Are_Xy_Values}
			if wide_first {
				first_flags += {.Gid_Is_24_Bit}
			}
			if first_flag {
				first_flags += {.We_Have_Instructions}
			}
			if last_flag {
				last_flags += {.We_Have_Instructions}
			}
			buf: [dynamic]u8
			defer delete(buf)
			push_be16(&buf, transmute(u16)i16(-1))
			for _ in 0 ..< 4 {
				push_be16(&buf, 0)
			}
			push_be16(&buf, transmute(u16)first_flags)
			if wide_first {
				u24 := font_types.uint24_make(65536).be
				push_bytes(&buf, u24[:])
			} else {
				push_be16(&buf, 1)
			}
			append(&buf, 0, 0)
			push_be16(&buf, transmute(u16)last_flags)
			push_be16(&buf, 2)
			append(&buf, 0, 0)
			expected: []u8
			if first_flag || last_flag {
				expected = instructions[:]
			}
			if expected != nil {
				push_be16(&buf, u16(len(instructions)))
				push_bytes(&buf, instructions[:])
			}
			glyph, err := font_read_read(Composite_Glyph, Font_Data{buf[:]})
			if !testing.expect(t, err == nil) {
				continue
			}
			count := 0
			it := composite_glyph_components(&glyph)
			for _ in composite_glyph_components_next(&it) {
				count += 1
			}
			testing.expect_value(t, count, 2)
			cai_count, cai_instructions := composite_glyph_count_and_instructions(&glyph)
			testing.expect_value(t, cai_count, 2)
			testing.expect(t, (cai_instructions == nil) == (expected == nil))
			testing.expect(t, slice_equal(cai_instructions, expected))
			glyph_instructions := composite_glyph_instructions(&glyph)
			testing.expect(t, (glyph_instructions == nil) == (expected == nil))
			testing.expect(t, slice_equal(glyph_instructions, expected))
		}
	}
}

@(test)
port__tables__glyf__tests__compute_anchor_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	anchor: Anchor = Anchor_Offset {
		x = -128,
		y = 127,
	}
	testing.expect_value(t, anchor_compute_flags(anchor), Composite_Glyph_Flags{.Args_Are_Xy_Values})

	anchor = Anchor_Offset {
		x = -129,
		y = 127,
	}
	testing.expect_value(
		t,
		anchor_compute_flags(anchor),
		Composite_Glyph_Flags{.Args_Are_Xy_Values, .Arg_1_And_2_Are_Words},
	)
	anchor = Anchor_Offset {
		x = -1,
		y = 128,
	}
	testing.expect_value(
		t,
		anchor_compute_flags(anchor),
		Composite_Glyph_Flags{.Args_Are_Xy_Values, .Arg_1_And_2_Are_Words},
	)

	anchor = Anchor_Point {
		base      = 255,
		component = 20,
	}
	testing.expect_value(t, anchor_compute_flags(anchor), Composite_Glyph_Flags{})

	anchor = Anchor_Point {
		base      = 256,
		component = 20,
	}
	testing.expect_value(t, anchor_compute_flags(anchor), Composite_Glyph_Flags{.Arg_1_And_2_Are_Words})
}

@(test)
port__tables__glyf__tests__compute_transform_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	make_xform :: proc(xx: f32, yx: f32, xy: f32, yy: f32) -> Transform {
		return Transform {
			xx = font_types.f2_dot14_from_f32(xx),
			yx = font_types.f2_dot14_from_f32(yx),
			xy = font_types.f2_dot14_from_f32(xy),
			yy = font_types.f2_dot14_from_f32(yy),
		}
	}

	testing.expect_value(t, transform_compute_flags(make_xform(1.0, 0., 0., 1.0)), Composite_Glyph_Flags{})
	testing.expect_value(
		t,
		transform_compute_flags(make_xform(2.0, 0., 0., 2.0)),
		Composite_Glyph_Flags{.We_Have_A_Scale},
	)
	testing.expect_value(
		t,
		transform_compute_flags(make_xform(2.0, 0., 0., 1.0)),
		Composite_Glyph_Flags{.We_Have_An_X_And_Y_Scale},
	)
	testing.expect_value(
		t,
		transform_compute_flags(make_xform(2.0, 0., 1.0, 1.0)),
		Composite_Glyph_Flags{.We_Have_A_Two_By_Two},
	)
}

@(test)
port__tables__glyf__tests__point_flags_and_marker_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	bits := [?]u8 {
		transmute(u8)Point_Flags{.Off_Curve_Cubic},
		transmute(u8)Point_Flags{.On_Curve},
		transmute(u8)Point_Flags{.Has_Delta},
		transmute(u8)Point_Flags{.Touched_X},
		transmute(u8)Point_Flags{.Touched_Y},
	}
	// Ensure bits don't overlap
	for a, i in bits {
		for b in bits[i + 1:] {
			testing.expect_value(t, a & b, 0)
		}
	}
}

@(test)
port__tables__glyf__tests__cubic_glyf :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := cubic_glyf()
	defer delete(data, context.allocator)
	font, err := font_ref_make(data)
	if !testing.expect(t, err == nil) {
		return
	}
	loca, glyf, ok := stand_in_loca_glyf(&font)
	if !testing.expect(t, ok) {
		return
	}
	found, found_ok := loca_get(&loca, font_types.Glyph_Id(2), &glyf)
	if !testing.expect(t, found_ok) {
		return
	}
	glyph, has_glyph := loca_glyph_into_glyph(found).?
	if !testing.expect(t, has_glyph) {
		return
	}
	testing.expect_value(t, glyph_number_of_contours(&glyph), 1)
	simple_glyph, is_simple := glyph.(Simple_Glyph)
	if !testing.expect(t, is_simple, "expected simple glyph") {
		return
	}
	Pt :: struct {
		x, y:     i16,
		on_curve: bool,
	}
	points: [dynamic]Pt
	defer delete(points)
	it := simple_glyph_points(&simple_glyph)
	for pt in simple_glyph_points_next(&it) {
		append(&points, Pt{pt.x, pt.y, pt.on_curve})
	}
	testing.expect(
		t,
		slice_equal(
			points[:],
			[]Pt {
				{278, 710, true},
				{278, 470, true},
				{300, 500, false},
				{800, 500, false},
				{998, 470, true},
				{998, 710, true},
			},
		),
	)
}

// Minimized test case from https://issues.oss-fuzz.com/issues/382732980
// Add with overflow when computing midpoint of 1084092352 and 1085243712
// during outline -> path conversion
@(test)
port__tables__glyf__tests__avoid_midpoint_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := font_types.F26_Dot6(1084092352)
	b := font_types.F26_Dot6(1085243712)
	expected := i32(a + b) / 2
	// Don't panic!
	midpoint := point_coord_midpoint(a, b)
	testing.expect_value(t, i32(midpoint), expected)
}

// `Simple_Glyph` should not panic on truncated data.
//
// `Simple_Glyph` has a variable-length array (end_pts_of_contours) followed by
// a scalar field (instruction_length). The MIN_SIZE validation only checks that
// the fixed-size fields fit, but doesn't account for the array's runtime
// length. This causes a panic when accessing fields that come after the array
// if the data is truncated.
@(test)
port__tables__glyf__tests__simple_glyph_truncated_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Build a `Simple_Glyph` with number_of_contours = 100. This means
	// end_pts_of_contours should be 200 bytes, pushing instruction_length to
	// offset 210. But we only provide 12 bytes (MIN_SIZE).
	buf: [dynamic]u8
	defer delete(buf)
	push_be16(&buf, 100) // number_of_contours = 100
	push_be16(&buf, 0) // x_min
	push_be16(&buf, 0) // y_min
	push_be16(&buf, 0) // x_max
	push_be16(&buf, 0) // y_max
	push_be16(&buf, 0) // would be first element of end_pts_of_contours

	// Parsing succeeds - we have MIN_SIZE (12) bytes
	glyph, err := font_read_read(Simple_Glyph, Font_Data{buf[:]})
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, simple_glyph_number_of_contours(&glyph), 100)

	// return default value instead of panicking
	testing.expect_value(t, simple_glyph_instruction_length(&glyph), 0)
}

// The flags run can encode up to two bytes per point (a flag plus a repeat
// count). `simple_glyph_read_points_fast` must agree with `simple_glyph_points`
// even when the flags section is longer than the point count.
@(test)
port__tables__glyf__tests__read_points_fast_long_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 1 contour, 3 points. Each point is its own REPEAT_FLAG entry with a
	// repeat count of 0, so the flags section is 6 bytes for 3 points and
	// there are no coordinate bytes. flag 0x39 = ON_CURVE | REPEAT_FLAG |
	// X_IS_SAME_OR_POSITIVE | Y_IS_SAME_OR_POSITIVE.
	buf: [dynamic]u8
	defer delete(buf)
	push_be16(&buf, 1) // number_of_contours
	for _ in 0 ..< 4 {
		push_be16(&buf, 0) // bounding box
	}
	push_be16(&buf, 2) // end_pts_of_contours[0] => 3 points
	push_be16(&buf, 0) // instruction_length
	push_bytes(&buf, {0x39, 0x00, 0x39, 0x00, 0x39, 0x00})

	glyph, err := font_read_read(Simple_Glyph, Font_Data{buf[:]})
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, simple_glyph_num_points(&glyph), 3)

	expected: [dynamic][2]i32
	defer delete(expected)
	it := simple_glyph_points(&glyph)
	for p in simple_glyph_points_next(&it) {
		append(&expected, [2]i32{i32(p.x), i32(p.y)})
	}

	points := make([]font_types.Point(i32), 3)
	defer delete(points)
	flags := make([]Point_Flags, 3)
	defer delete(flags)
	testing.expect(t, simple_glyph_read_points_fast(&glyph, points, flags) == nil)
	actual: [dynamic][2]i32
	defer delete(actual)
	for p in points {
		append(&actual, [2]i32{p.x, p.y})
	}

	testing.expect(t, slice_equal(actual[:], expected[:]))
}

@(test)
port__tables__glyf__tests__point_iter_repeat_count_255_does_not_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// repeat byte 0xFF means the same flag applies to 256 points total
	flags := [2]u8{transmute(u8)Simple_Glyph_Flags{.Repeat_Flag}, 0xFF}
	// 256 coords of 2 bytes each
	coords: [256 * 2]u8
	iter := point_iter_make(flags[:], coords[:], coords[:])
	count := 0
	for _ in point_iter_next(&iter) {
		count += 1
	}
	testing.expect_value(t, count, 256)
}

@(test)
port__tables__glyf__tests__read_points_fast_does_not_panic_on_empty_glyph_with_padding :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyph_bytes := []u8 {
		0x00,
		0x00, // numberOfContours = 0
		0x00,
		0x00,
		0x00,
		0x00,
		0x00,
		0x00,
		0x00,
		0x00, // bbox
		0x00,
		0x00, // instructionLength = 0
		0x00, // trailing pad byte
	}
	glyph, err := font_read_read(Simple_Glyph, Font_Data{glyph_bytes})
	if !testing.expect(t, err == nil, "parses") {
		return
	}
	testing.expect_value(t, simple_glyph_num_points(&glyph), 0)
	points: []font_types.Point(f32)
	flags: []Point_Flags
	testing.expect(t, simple_glyph_read_points_fast(&glyph, points, flags) == nil)
}

// The loca table.

to_loca_bytes :: proc(values: []$T) -> (buffer: []u8, is_long: bool) {
	buffer_list: [dynamic]u8
	value_num_bytes := size_of(T)
	when size_of(T) == 2 {
		is_long = false
	} else when size_of(T) == 4 {
		is_long = true
	} else {
		#panic("invalid integer type must be u32 or u16")
	}
	_ = value_num_bytes

	for v in values {
		when size_of(T) == 2 {
			push_be16(&buffer_list, u16(v))
		} else {
			push_be32(&buffer_list, u32(v))
		}
	}

	return buffer_list[:], is_long
}

check_loca_sorting :: proc(t: ^testing.T, values: []u16, is_sorted: bool, loc := #caller_location) {
	bytes, is_long := to_loca_bytes(values)
	defer delete(bytes, context.allocator)
	loca, err := loca_read(Font_Data{bytes}, is_long)
	if !testing.expect(t, err == nil, loc = loc) {
		return
	}
	testing.expect_value(t, loca_all_offsets_are_ascending(&loca), is_sorted, loc = loc)

	u32_values := make([]u32, len(values))
	defer delete(u32_values)
	for v, i in values {
		u32_values[i] = u32(v)
	}
	bytes_long, is_long_long := to_loca_bytes(u32_values)
	defer delete(bytes_long, context.allocator)
	loca_long, err_long := loca_read(Font_Data{bytes_long}, is_long_long)
	if !testing.expect(t, err_long == nil, loc = loc) {
		return
	}
	testing.expect_value(t, loca_all_offsets_are_ascending(&loca_long), is_sorted, loc = loc)
}

@(test)
port__tables__loca__tests__all_offsets_are_ascending :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Sorted
	empty: []u16
	check_loca_sorting(t, empty, true)
	check_loca_sorting(t, {0}, true)
	check_loca_sorting(t, {0, 0}, true)
	check_loca_sorting(t, {0, 1}, true)
	check_loca_sorting(t, {1, 2, 2, 3, 7}, true)

	// Unsorted
	check_loca_sorting(t, {1, 0}, false)
	check_loca_sorting(t, {1, 3, 2}, false)
	check_loca_sorting(t, {2, 1, 3}, false)
	check_loca_sorting(t, {1, 2, 3, 2, 7}, false)
}

// Golden tests.

// Fonts larger than this many bytes, and macOS system fonts, have their
// glyph lines folded into digests.
HASHED_ABOVE :: 65536

// FNV-1a 64 of `bytes`.
fnv1a64 :: proc(bytes_: []u8) -> u64 {
	h := u64(0xcbf2_9ce4_8422_2325)
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

write_range :: proc(b: ^strings.Builder, r: Range(int)) {
	fmt.sbprintf(b, "%d..%d", r.start, r.end)
}

write_opt_bytes :: proc(b: ^strings.Builder, bytes_: []u8) {
	if raw_data(bytes_) == nil {
		strings.write_string(b, "none")
	} else {
		fmt.sbprintf(b, "some %d %016x", len(bytes_), fnv1a64(bytes_))
	}
}

write_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	for x in bytes_ {
		fmt.sbprintf(b, "%02x", x)
	}
}

end_line :: proc(d: ^Golden_Dump) {
	strings.write_byte(&d.text, '\n')
}

// The `Glyph` union's own accessors.
write_glyph_line :: proc(b: ^strings.Builder, glyph: ^Glyph) {
	kind := "simple"
	if _, ok := glyph.(Composite_Glyph); ok {
		kind = "composite"
	}
	fmt.sbprintf(
		b,
		"%s n=%d bbox=%d,%d,%d,%d data=%d min=",
		kind,
		glyph_number_of_contours(glyph),
		glyph_x_min(glyph),
		glyph_y_min(glyph),
		glyph_x_max(glyph),
		glyph_y_max(glyph),
		len(glyph_offset_data(glyph).bytes),
	)
	write_range(b, glyph_min_byte_range(glyph))
	fmt.sbprintf(b, " min_bytes=%d", len(glyph_min_table_bytes(glyph)))
}

dump_glyph :: proc(d: ^Golden_Dump, ind: string, glyph: ^Glyph) {
	switch &g in glyph {
	case Simple_Glyph:
		dump_simple_glyph(d, ind, &g)
	case Composite_Glyph:
		dump_composite_glyph(d, ind, &g)
	}
}

point_flag_text :: proc(on_curve, cubic: bool) -> string {
	switch {
	case on_curve && cubic:
		return "oc"
	case on_curve:
		return "o-"
	case cubic:
		return "-c"
	}
	return "--"
}

// Each item after a space; a run of equal items as `<item>*<count>`.
write_run_lengths :: proc(b: ^strings.Builder, items: []string) {
	i := 0
	for i < len(items) {
		j := i + 1
		for j < len(items) && items[j] == items[i] {
			j += 1
		}
		strings.write_byte(b, ' ')
		strings.write_string(b, items[i])
		if j - i > 1 {
			fmt.sbprintf(b, "*%d", j - i)
		}
		i = j
	}
}

dump_simple_glyph :: proc(d: ^Golden_Dump, ind: string, s: ^Simple_Glyph) {
	b := &d.text
	fmt.sbprintf(
		b,
		"%ssimple n=%d bbox=%d,%d,%d,%d data=%d min=",
		ind,
		simple_glyph_number_of_contours(s),
		simple_glyph_x_min(s),
		simple_glyph_y_min(s),
		simple_glyph_x_max(s),
		simple_glyph_y_max(s),
		len(simple_glyph_offset_data(s).bytes),
	)
	write_range(b, simple_glyph_min_byte_range(s))
	fmt.sbprintf(b, " min_bytes=%d", len(simple_glyph_min_table_bytes(s)))
	end_line(d)
	fmt.sbprintf(b, "%sranges", ind)
	ranges := [?]Range(int) {
		simple_glyph_number_of_contours_byte_range(s),
		simple_glyph_x_min_byte_range(s),
		simple_glyph_y_min_byte_range(s),
		simple_glyph_x_max_byte_range(s),
		simple_glyph_y_max_byte_range(s),
		simple_glyph_end_pts_of_contours_byte_range(s),
		simple_glyph_instruction_length_byte_range(s),
		simple_glyph_instructions_byte_range(s),
		simple_glyph_glyph_data_byte_range(s),
	}
	for r in ranges {
		strings.write_byte(b, ' ')
		write_range(b, r)
	}
	end_line(d)
	fmt.sbprintf(b, "%sends [", ind)
	for e, i in simple_glyph_end_pts_of_contours(s) {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%d", font_types.big_endian_get(e))
	}
	strings.write_byte(b, ']')
	end_line(d)
	instructions := simple_glyph_instructions(s)
	fmt.sbprintf(
		b,
		"%sinstr len=%d bytes=%d fnv=%016x",
		ind,
		simple_glyph_instruction_length(s),
		len(instructions),
		fnv1a64(instructions),
	)
	end_line(d)
	glyph_data := simple_glyph_glyph_data(s)
	fmt.sbprintf(b, "%sgdata len=%d fnv=%016x", ind, len(glyph_data), fnv1a64(glyph_data))
	end_line(d)
	fmt.sbprintf(b, "%snpts %d overlap=%v", ind, simple_glyph_num_points(s), simple_glyph_has_overlapping_contours(s))
	end_line(d)
	pts := make([dynamic]Curve_Point, context.temp_allocator)
	it := simple_glyph_points(s)
	for p in simple_glyph_points_next(&it) {
		append(&pts, p)
	}
	fmt.sbprintf(b, "%spts %d", ind, len(pts))
	for p in pts {
		fmt.sbprintf(b, " %d,%d,%s", p.x, p.y, point_flag_text(p.on_curve, p.cubic))
	}
	end_line(d)

	// read_points_fast, into zeroed buffers of the right length.
	n := simple_glyph_num_points(s)
	p_i32 := make([]font_types.Point(i32), n, context.temp_allocator)
	f_i32 := make([]Point_Flags, n, context.temp_allocator)
	r_i32 := simple_glyph_read_points_fast(s, p_i32, f_i32)
	same_as_pts := r_i32 == nil && len(pts) == n
	if same_as_pts {
		for p, i in pts {
			q := p_i32[i]
			f := f_i32[i]
			cubic_bit: u8 = 0x80 if p.cubic else 0
			on_bit: u8 = 1 if p.on_curve else 0
			if i32(p.x) != q.x || i32(p.y) != q.y || transmute(u8)f != (on_bit | cubic_bit) {
				same_as_pts = false
				break
			}
		}
	}
	items := make([]string, n, context.temp_allocator)
	for p, i in p_i32 {
		items[i] = fmt.tprintf("%d,%d,%02x", p.x, p.y, transmute(u8)f_i32[i])
	}
	if r_i32 == nil && same_as_pts {
		fmt.sbprintf(b, "%sfast_i32 ok = pts", ind)
	} else if r_i32 == nil {
		fmt.sbprintf(b, "%sfast_i32 ok buf", ind)
		write_run_lengths(b, items)
	} else {
		fmt.sbprintf(b, "%sfast_i32 err ", ind)
		read_error_format(b, r_i32)
		strings.write_string(b, " buf")
		write_run_lengths(b, items)
	}
	end_line(d)
	fast_other(d, ind, s, f32, "f32", r_i32, p_i32, f_i32, proc(v: f32) -> string {
		return fmt.tprintf("%08x", transmute(u32)v)
	})
	fast_other(d, ind, s, font_types.F26_Dot6, "f26", r_i32, p_i32, f_i32, proc(v: font_types.F26_Dot6) -> string {
		return fmt.tprintf("%d", i32(v))
	})
	fast_other(d, ind, s, font_types.Fixed, "fixed", r_i32, p_i32, f_i32, proc(v: font_types.Fixed) -> string {
		return fmt.tprintf("%d", i32(v))
	})
	p_bad := make([]font_types.Point(i32), n + 1, context.temp_allocator)
	f_bad := make([]Point_Flags, n + 1, context.temp_allocator)
	if r := simple_glyph_read_points_fast(s, p_bad, f_bad); r == nil {
		fmt.sbprintf(b, "%sfast_badlen ok", ind)
	} else {
		fmt.sbprintf(b, "%sfast_badlen err ", ind)
		read_error_format(b, r)
	}
	end_line(d)
}

// `read_points_fast` into `C` buffers: `= i32` when it gives what the i32
// run gave, through `point_coord_from_i32`, else its own result and buffers.
fast_other :: proc(
	d: ^Golden_Dump,
	ind: string,
	s: ^Simple_Glyph,
	$C: typeid,
	name: string,
	r_i32: Read_Error,
	p_i32: []font_types.Point(i32),
	f_i32: []Point_Flags,
	text: proc(v: C) -> string,
) {
	b := &d.text
	n := simple_glyph_num_points(s)
	points := make([]font_types.Point(C), n, context.temp_allocator)
	flags := make([]Point_Flags, n, context.temp_allocator)
	r := simple_glyph_read_points_fast(s, points, flags)
	same := false
	if r == nil && r_i32 == nil {
		same = true
	} else if r != nil && r_i32 != nil {
		a := strings.builder_make(context.temp_allocator)
		read_error_format(&a, r)
		c := strings.builder_make(context.temp_allocator)
		read_error_format(&c, r_i32)
		same = strings.to_string(a) == strings.to_string(c)
	}
	if same {
		for p, i in points {
			q := p_i32[i]
			if p.x != point_coord_from_i32(C, q.x) ||
			   p.y != point_coord_from_i32(C, q.y) ||
			   transmute(u8)flags[i] != transmute(u8)f_i32[i] {
				same = false
				break
			}
		}
	}
	if same {
		fmt.sbprintf(b, "%sfast_%s = i32", ind, name)
		end_line(d)
		return
	}
	items := make([]string, n, context.temp_allocator)
	for p, i in points {
		items[i] = fmt.tprintf("%s,%s,%02x", text(p.x), text(p.y), transmute(u8)flags[i])
	}
	if r == nil {
		fmt.sbprintf(b, "%sfast_%s ok buf", ind, name)
	} else {
		fmt.sbprintf(b, "%sfast_%s err ", ind, name)
		read_error_format(b, r)
		strings.write_string(b, " buf")
	}
	write_run_lengths(b, items)
	end_line(d)
}

write_anchor :: proc(b: ^strings.Builder, anchor: Anchor) {
	switch a in anchor {
	case Anchor_Offset:
		fmt.sbprintf(b, "off(%d,%d)", a.x, a.y)
	case Anchor_Point:
		fmt.sbprintf(b, "pt(%d,%d)", a.base, a.component)
	}
}

write_transform :: proc(b: ^strings.Builder, t: Transform) {
	fmt.sbprintf(b, "%d,%d,%d,%d", i16(t.xx), i16(t.yx), i16(t.xy), i16(t.yy))
}

dump_composite_glyph :: proc(d: ^Golden_Dump, ind: string, c_: ^Composite_Glyph) {
	b := &d.text
	fmt.sbprintf(
		b,
		"%scomposite n=%d bbox=%d,%d,%d,%d data=%d min=",
		ind,
		composite_glyph_number_of_contours(c_),
		composite_glyph_x_min(c_),
		composite_glyph_y_min(c_),
		composite_glyph_x_max(c_),
		composite_glyph_y_max(c_),
		len(composite_glyph_offset_data(c_).bytes),
	)
	write_range(b, composite_glyph_min_byte_range(c_))
	fmt.sbprintf(b, " min_bytes=%d", len(composite_glyph_min_table_bytes(c_)))
	end_line(d)
	fmt.sbprintf(b, "%sranges", ind)
	ranges := [?]Range(int) {
		composite_glyph_number_of_contours_byte_range(c_),
		composite_glyph_x_min_byte_range(c_),
		composite_glyph_y_min_byte_range(c_),
		composite_glyph_x_max_byte_range(c_),
		composite_glyph_y_max_byte_range(c_),
		composite_glyph_component_data_byte_range(c_),
	}
	for r in ranges {
		strings.write_byte(b, ' ')
		write_range(b, r)
	}
	end_line(d)
	component_data := composite_glyph_component_data(c_)
	fmt.sbprintf(b, "%scdata len=%d fnv=%016x", ind, len(component_data), fnv1a64(component_data))
	end_line(d)
	it := composite_glyph_components(c_)
	for comp in composite_glyph_components_next(&it) {
		fmt.sbprintf(b, "%scomp flags=0x%04x gid=%d anchor=", ind, transmute(u16)comp.flags, u32(comp.glyph))
		write_anchor(b, comp.anchor)
		strings.write_string(b, " xf=")
		write_transform(b, comp.transform)
		fmt.sbprintf(
			b,
			" af=0x%04x tf=0x%04x",
			transmute(u16)anchor_compute_flags(comp.anchor),
			transmute(u16)transform_compute_flags(comp.transform),
		)
		end_line(d)
	}
	fmt.sbprintf(b, "%sgf", ind)
	gf := composite_glyph_component_glyphs_and_flags(c_)
	for gid, flags in composite_glyph_component_glyphs_and_flags_next(&gf) {
		fmt.sbprintf(b, " %d:0x%04x", u32(gid), transmute(u16)flags)
	}
	end_line(d)
	count, instructions := composite_glyph_count_and_instructions(c_)
	fmt.sbprintf(b, "%scai %d ", ind, count)
	write_opt_bytes(b, instructions)
	end_line(d)
	fmt.sbprintf(b, "%sinstructions ", ind)
	write_opt_bytes(b, composite_glyph_instructions(c_))
	end_line(d)
}

write_opt_u32 :: proc(b: ^strings.Builder, v: u32, ok: bool) {
	if ok {
		fmt.sbprintf(b, "%d", v)
	} else {
		strings.write_string(b, "None")
	}
}

write_get_glyf :: proc(b: ^strings.Builder, loca: ^Loca, glyf: ^Glyf, gid: u32) {
	glyph, err := loca_get_glyf(loca, font_types.Glyph_Id(gid), glyf)
	if err != nil {
		strings.write_string(b, "err:")
		read_error_format(b, err)
	} else if _, ok := glyph.?; ok {
		strings.write_string(b, "ok_some")
	} else {
		strings.write_string(b, "ok_none")
	}
}

// One glyph of a loca/glyf pair: the raw offsets, `get` and `get_glyf`,
// then (when `full`) the glyph's dump.
dump_loca_glyph :: proc(d: ^Golden_Dump, loca: ^Loca, glyf: ^Glyf, gid: u32, full: bool) {
	b := &d.text
	fmt.sbprintf(b, "g %d raw ", gid)
	start, start_ok := loca_get_raw(loca, int(gid))
	write_opt_u32(b, start, start_ok)
	strings.write_byte(b, ' ')
	end, end_ok := loca_get_raw(loca, int(gid) + 1)
	write_opt_u32(b, end, end_ok)
	found, ok := loca_get(loca, font_types.Glyph_Id(gid), glyf)
	if !ok {
		strings.write_string(b, " none gg=")
		write_get_glyf(b, loca, glyf, gid)
		end_line(d)
		return
	}
	glyph := loca_glyph_glyph(&found)
	if glyph == nil {
		strings.write_string(b, " empty gg=")
		write_get_glyf(b, loca, glyf, gid)
		end_line(d)
	} else {
		strings.write_byte(b, ' ')
		write_glyph_line(b, glyph)
		strings.write_string(b, " gg=")
		write_get_glyf(b, loca, glyf, gid)
		end_line(d)
		if full {
			dump_glyph(d, "  ", glyph)
		}
	}
}

write_loca_line :: proc(b: ^strings.Builder, loca: ^Loca) {
	_, is_long := loca.([]font_types.Big_Endian(u32))
	fmt.sbprintf(
		b,
		"loca %s len=%d empty=%v ascending=%v",
		"long" if is_long else "short",
		loca_len(loca),
		loca_is_empty(loca),
		loca_all_offsets_are_ascending(loca),
	)
}

// Glyph lines are written to the dump, or, when `hashed`, folded into one
// digest line per block of 256 glyphs.
Glyph_Lines :: struct {
	d:           ^Golden_Dump,
	hashed:      bool,
	block:       Golden_Dump,
	block_start: u32,
	count:       u32,
}

glyph_lines_glyph :: proc(g: ^Glyph_Lines, gid: u32, loca: ^Loca, glyf: ^Glyf) {
	if !g.hashed {
		dump_loca_glyph(g.d, loca, glyf, gid, true)
		return
	}
	if g.count == 0 {
		g.block_start = gid
	}
	dump_loca_glyph(&g.block, loca, glyf, gid, true)
	g.count += 1
	if g.count == 256 {
		glyph_lines_flush(g, gid + 1)
	}
}

glyph_lines_flush :: proc(g: ^Glyph_Lines, end: u32) {
	if g.count == 0 {
		return
	}
	fmt.sbprintf(
		&g.d.text,
		"block %d..%d fnv=%016x\n",
		g.block_start,
		end,
		fnv1a64(transmute([]u8)strings.to_string(g.block.text)),
	)
	strings.builder_reset(&g.block.text)
	g.count = 0
}

dump_glyf_file :: proc(d: ^Golden_Dump, data: []u8, hashed: bool) {
	golden_line(d, "file %d", len(data))
	fonts := font_ref_fonts(data)
	for i := 0;; i += 1 {
		font, err, more := font_ref_fonts_next(&fonts)
		if !more {
			break
		}
		if err != nil {
			fmt.sbprintf(&d.text, "font %d error ", i)
			read_error_format(&d.text, err)
			end_line(d)
			continue
		}
		golden_line(d, "font %d", i)
		head, has_head := font_ref_table_data(&font, font_types.Tag{'h', 'e', 'a', 'd'})
		if !has_head {
			golden_line(d, "head missing")
			continue
		}
		format, format_err := font_data_read_at(head, i16, 50)
		if format_err != nil {
			strings.write_string(&d.text, "head error ")
			read_error_format(&d.text, format_err)
			end_line(d)
			continue
		}
		golden_line(d, "head loca_format %d", format)
		is_long := format == 1
		loca_data, has_loca := font_ref_table_data(&font, LOCA_TAG)
		if !has_loca {
			golden_line(d, "loca missing")
			continue
		}
		glyf_data, has_glyf := font_ref_table_data(&font, GLYF_TAG)
		if !has_glyf {
			golden_line(d, "glyf missing")
			continue
		}
		loca, loca_err := loca_read(loca_data, is_long)
		if loca_err != nil {
			strings.write_string(&d.text, "loca error ")
			read_error_format(&d.text, loca_err)
			end_line(d)
			continue
		}
		write_loca_line(&d.text, &loca)
		end_line(d)
		glyf, glyf_err := font_read_read(Glyf, glyf_data)
		if glyf_err != nil {
			strings.write_string(&d.text, "glyf error ")
			read_error_format(&d.text, glyf_err)
			end_line(d)
			continue
		}
		golden_line(d, "glyf len=%d", len(glyf_offset_data(&glyf).bytes))
		lines := Glyph_Lines {
			d      = d,
			hashed = hashed,
			block  = golden_dump_make(),
		}
		defer golden_dump_destroy(&lines.block)
		end := u32(loca_len(&loca)) + 2
		for gid in 0 ..< end {
			glyph_lines_glyph(&lines, gid, &loca, &glyf)
			free_all(context.temp_allocator)
		}
		glyph_lines_flush(&lines, end)
	}
}

@(test)
port__tables__glyf__glyphs_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		hashed := entry.source == .System || len(data) > HASHED_ABOVE
		dump_glyf_file(&d, data, hashed)
		golden_expect(t, fmt.tprintf("glyf-01/%s.glyf.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
	}
}

// The golden's text (free it with `delete`), or `ok = false` after failing
// the test.
read_golden_text :: proc(t: ^testing.T, rel: string) -> (text: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return nil, false
	}
	return data, true
}

hex_digit :: proc(c_: u8) -> (v: u8, ok: bool) {
	switch c_ {
	case '0' ..= '9':
		return c_ - '0', true
	case 'a' ..= 'f':
		return c_ - 'a' + 10, true
	}
	return 0, false
}

// The bytes of a hex string, in temp memory.
decode_hex :: proc(t: ^testing.T, hex_: string) -> (bytes_: []u8, ok: bool) {
	if len(hex_) % 2 != 0 {
		testing.expectf(t, false, "odd hex length in %q", hex_)
		return nil, false
	}
	bytes_ = make([]u8, len(hex_) / 2, context.temp_allocator)
	for i in 0 ..< len(bytes_) {
		hi, hi_ok := hex_digit(hex_[2 * i])
		lo, lo_ok := hex_digit(hex_[2 * i + 1])
		if !hi_ok || !lo_ok {
			testing.expectf(t, false, "bad hex %q", hex_)
			return nil, false
		}
		bytes_[i] = hi << 4 | lo
	}
	return bytes_, true
}

dump_input :: proc(d: ^Golden_Dump, label: string, bytes_: []u8) {
	b := &d.text
	fmt.sbprintf(b, "input %s ", label)
	write_hex(b, bytes_)
	end_line(d)
	data := Font_Data{bytes_}
	if glyph, err := font_read_read(Glyph, data); err == nil {
		strings.write_string(b, "glyph ")
		write_glyph_line(b, &glyph)
	} else {
		strings.write_string(b, "glyph error ")
		read_error_format(b, err)
	}
	end_line(d)
	if s, err := font_read_read(Simple_Glyph, data); err == nil {
		dump_simple_glyph(d, "s ", &s)
	} else {
		strings.write_string(b, "s error ")
		read_error_format(b, err)
		end_line(d)
	}
	if c, err := font_read_read(Composite_Glyph, data); err == nil {
		dump_composite_glyph(d, "c ", &c)
	} else {
		strings.write_string(b, "c error ")
		read_error_format(b, err)
		end_line(d)
	}
}

dump_loca_input :: proc(d: ^Golden_Dump, label: string, is_long: bool, loca_bytes, glyf_bytes: []u8) {
	b := &d.text
	fmt.sbprintf(b, "loca_input %s long=%v loca=", label, is_long)
	write_hex(b, loca_bytes)
	strings.write_string(b, " glyf=")
	write_hex(b, glyf_bytes)
	end_line(d)
	loca, loca_err := loca_read(Font_Data{loca_bytes}, is_long)
	if loca_err != nil {
		strings.write_string(b, "loca error ")
		read_error_format(b, loca_err)
		end_line(d)
		return
	}
	write_loca_line(b, &loca)
	end_line(d)
	glyf, glyf_err := font_read_read(Glyf, Font_Data{glyf_bytes})
	if glyf_err != nil {
		strings.write_string(b, "glyf error ")
		read_error_format(b, glyf_err)
		end_line(d)
		return
	}
	for gid in 0 ..< u32(loca_len(&loca)) + 3 {
		dump_loca_glyph(d, &loca, &glyf, gid, false)
	}
}

@(test)
port__tables__glyf__edges_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, ok := read_golden_text(t, "glyf-01/edges.txt")
	if !ok {
		return
	}
	defer delete(golden)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	rest := string(golden)
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "input ") {
			fields := line[len("input "):]
			space := strings.index_byte(fields, ' ')
			if !testing.expectf(t, space >= 0, "bad input line %q", line) {
				return
			}
			bytes := decode_hex(t, fields[space + 1:]) or_continue
			dump_input(&d, fields[:space], bytes)
		} else if strings.has_prefix(line, "loca_input ") {
			parts := strings.split(line[len("loca_input "):], " ", context.temp_allocator)
			if !testing.expectf(t, len(parts) == 4, "bad loca_input line %q", line) {
				return
			}
			is_long := parts[1] == "long=true"
			loca_bytes := decode_hex(t, strings.trim_prefix(parts[2], "loca=")) or_continue
			glyf_bytes := decode_hex(t, strings.trim_prefix(parts[3], "glyf=")) or_continue
			dump_loca_input(&d, parts[0], is_long, loca_bytes, glyf_bytes)
		}
	}
	golden_expect(t, "glyf-01/edges.txt", strings.to_string(d.text))
}

MARKERS :: [6]Point_Flags {
	{.Has_Delta},
	{.Touched_X},
	{.Touched_Y},
	POINT_FLAGS_TOUCHED,
	{.Weak_Interpolation},
	{.Near},
}

@(test)
port__tables__glyf__flags_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	b := &d.text
	golden_line(
		&d,
		"simple all=0x%02x empty=0x%02x",
		transmute(u8)SIMPLE_GLYPH_FLAGS_ALL,
		transmute(u8)Simple_Glyph_Flags{},
	)
	golden_line(
		&d,
		"composite all=0x%04x empty=0x%04x",
		transmute(u16)COMPOSITE_GLYPH_FLAGS_ALL,
		transmute(u16)Composite_Glyph_Flags{},
	)
	default_flags: Point_Flags
	golden_line(
		&d,
		"point_flags on_curve=%d off_curve_quad=%d off_curve_cubic=%d default=%d",
		transmute(u8)Point_Flags{.On_Curve},
		transmute(u8)Point_Flags{},
		transmute(u8)Point_Flags{.Off_Curve_Cubic},
		transmute(u8)default_flags,
	)
	strings.write_string(b, "markers")
	for m in MARKERS {
		fmt.sbprintf(b, " PointMarker(%d)", transmute(u8)m)
	}
	default_marker: Point_Flags
	fmt.sbprintf(
		b,
		" or=PointMarker(%d) default=PointMarker(%d)",
		transmute(u8)Point_Flags{.Has_Delta, .Near},
		transmute(u8)default_marker,
	)
	end_line(&d)
	for i in 0 ..= 255 {
		v := u8(i)
		f := simple_glyph_flags_from_bits_truncate(v)
		fmt.sbprintf(b, "sgf %d dbg=", v)
		simple_glyph_flags_debug_format(b, f)
		if fb, fb_ok := simple_glyph_flags_from_bits(v); fb_ok {
			fmt.sbprintf(b, " fb=0x%02x", transmute(u8)fb)
		} else {
			strings.write_string(b, " fb=None")
		}
		fmt.sbprintf(b, " not=0x%02x", transmute(u8)(~f))
		end_line(&d)
		raw := transmute(Point_Flags)v
		flip := raw
		flip ~= {.On_Curve}
		set := raw
		set |= {.On_Curve}
		clear := raw
		clear -= {.On_Curve}
		fmt.sbprintf(
			b,
			"pf %d fb=%d on=%d quad=%d cubic=%d off=%d wm=%d flip=%d set=%d clear=%d hm=",
			v,
			transmute(u8)point_flags_from_bits(v),
			u8(.On_Curve in raw),
			u8(point_flags_is_off_curve_quad(raw)),
			u8(point_flags_is_off_curve_cubic(raw)),
			u8(.On_Curve not_in raw),
			transmute(u8)point_flags_without_markers(raw),
			transmute(u8)flip,
			transmute(u8)set,
			transmute(u8)clear,
		)
		for m in MARKERS {
			strings.write_byte(b, '1' if raw & m != {} else '0')
		}
		strings.write_string(b, " sm=")
		for m in MARKERS {
			x := raw
			x |= m
			fmt.sbprintf(b, "%d,", transmute(u8)x)
		}
		strings.write_string(b, " cm=")
		for m in MARKERS {
			x := raw
			x -= m
			fmt.sbprintf(b, "%d,", transmute(u8)x)
		}
		end_line(&d)
	}
	values := make([dynamic]u16, context.temp_allocator)
	append(&values, 0)
	for k in 0 ..< u16(16) {
		append(&values, u16(1) << k)
	}
	append(&values, 0x0021, 0x0103, 0x2FF7, 0xFFFF, 0x1234, 0xEFFF, 0x3FEF, 0x0010)
	for v in values {
		f := composite_glyph_flags_from_bits_truncate(v)
		fmt.sbprintf(b, "cgf 0x%04x dbg=", v)
		composite_glyph_flags_debug_format(b, f)
		if fb, fb_ok := composite_glyph_flags_from_bits(v); fb_ok {
			fmt.sbprintf(b, " fb=0x%04x", transmute(u16)fb)
		} else {
			strings.write_string(b, " fb=None")
		}
		fmt.sbprintf(b, " fbt=0x%04x not=0x%04x", transmute(u16)f, transmute(u16)(~f))
		end_line(&d)
	}
	xs := [10]i16{-129, -128, -1, 0, 127, 128, 255, 256, min(i16), max(i16)}
	for x in xs {
		fmt.sbprintf(b, "anchor_off %d", x)
		for y in xs {
			fmt.sbprintf(b, " 0x%04x", transmute(u16)anchor_compute_flags(Anchor_Offset{x = x, y = y}))
		}
		end_line(&d)
	}
	us := [5]u16{0, 20, 255, 256, max(u16)}
	for base in us {
		fmt.sbprintf(b, "anchor_pt %d", base)
		for component in us {
			fmt.sbprintf(
				b,
				" 0x%04x",
				transmute(u16)anchor_compute_flags(Anchor_Point{base = base, component = component}),
			)
		}
		end_line(&d)
	}
	td := TRANSFORM_DEFAULT
	strings.write_string(b, "transform_default ")
	write_transform(b, td)
	fmt.sbprintf(b, " tf=0x%04x", transmute(u16)transform_compute_flags(td))
	end_line(&d)
	bits := [4]i16{0, 1 << 14, -(1 << 14), 1}
	for xx in bits {
		for yx in bits {
			fmt.sbprintf(b, "transform %d %d", xx, yx)
			for xy in bits {
				for yy in bits {
					tr := Transform {
						xx = font_types.F2_Dot14(xx),
						yx = font_types.F2_Dot14(yx),
						xy = font_types.F2_Dot14(xy),
						yy = font_types.F2_Dot14(yy),
					}
					fmt.sbprintf(b, " 0x%04x", transmute(u16)transform_compute_flags(tr))
				}
			}
			end_line(&d)
		}
	}
	golden_expect(t, "glyf-01/flags.txt", strings.to_string(d.text))
}

@(test)
port__tables__glyf__point_coords_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	b := &d.text
	values := [29]i32 {
		0,
		1,
		-1,
		2,
		-2,
		63,
		64,
		-64,
		65,
		100,
		-100,
		32767,
		-32768,
		32768,
		65535,
		65536,
		-65536,
		1 << 25,
		(1 << 25) - 1,
		-(1 << 25),
		1 << 26,
		max(i32),
		min(i32),
		max(i32) - 1,
		min(i32) + 1,
		1084092352,
		1085243712,
		0x1234_5678,
		-0x1234_5678,
	}
	for v in values {
		golden_line(
			&d,
			"from_i32 %d f26=%d fixed=%d i32=%d f32=%08x",
			v,
			i32(point_coord_from_i32(font_types.F26_Dot6, v)),
			i32(point_coord_from_i32(font_types.Fixed, v)),
			point_coord_from_i32(i32, v),
			transmute(u32)point_coord_from_i32(f32, v),
		)
		golden_line(
			&d,
			"to_f32 %d f26=%08x fixed=%08x i32=%08x",
			v,
			transmute(u32)point_coord_to_f32(font_types.F26_Dot6(v)),
			transmute(u32)point_coord_to_f32(font_types.Fixed(v)),
			transmute(u32)point_coord_to_f32(v),
		)
		x := font_types.Fixed(v)
		golden_line(
			&d,
			"from_fixed %d f26=%d fixed=%d i32=%d f32=%08x",
			v,
			i32(point_coord_from_fixed(font_types.F26_Dot6, x)),
			i32(point_coord_from_fixed(font_types.Fixed, x)),
			point_coord_from_fixed(i32, x),
			transmute(u32)point_coord_from_fixed(f32, x),
		)
	}
	for a in values {
		fmt.sbprintf(b, "midpoint %d", a)
		for c in values {
			fmt.sbprintf(
				b,
				" %d,%d,%d,%08x",
				i32(point_coord_midpoint(font_types.F26_Dot6(a), font_types.F26_Dot6(c))),
				i32(point_coord_midpoint(font_types.Fixed(a), font_types.Fixed(c))),
				point_coord_midpoint(a, c),
				transmute(u32)point_coord_midpoint(f32(a), f32(c)),
			)
		}
		end_line(&d)
	}
	floats := [12]f32 {
		0.0,
		-0.0,
		0.5,
		-1.25,
		1e-40,
		3.0e7,
		1e30,
		-1e30,
		max(f32),
		min(f32),
		math.INF_F32,
		math.NEG_INF_F32,
	}
	floats[1] = transmute(f32)u32(0x8000_0000) // -0.0
	for a in floats {
		fmt.sbprintf(b, "midpoint_f32 %08x", transmute(u32)a)
		for c in floats {
			fmt.sbprintf(b, " %08x", transmute(u32)point_coord_midpoint(a, c))
		}
		end_line(&d)
		golden_line(&d, "to_f32_f32 %08x %08x", transmute(u32)a, transmute(u32)point_coord_to_f32(a))
	}
	golden_expect(t, "glyf-01/point-coord.txt", strings.to_string(d.text))
}
