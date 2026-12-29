#+test
#+private file
package mln_third_party_read_fonts

// The tests read an HVAR table built here, the HVAR and VVAR stores of
// crates/core/engine/tests/fixtures/cjk-vf.otf, and the synthesized store
// testdata/variations-01/synth-store-two-axes.bin
// (testdata/variations-01/README.md).
//
// They read the few fields they need of the tables that hold a store or tuple
// variation data (HVAR, VVAR, MVAR, fvar, gvar, cvar, COLR) from the table's
// bytes.

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Big-endian values appended to a byte buffer.
be_u8 :: proc(b: ^[dynamic]u8, v: u8) {
	append(b, v)
}

be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_i16 :: proc(b: ^[dynamic]u8, v: i16) {
	be_u16(b, u16(v))
}

be_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

be_i32 :: proc(b: ^[dynamic]u8, v: i32) {
	be_u32(b, u32(v))
}

be_f2_dot14 :: proc(b: ^[dynamic]u8, v: font_types.F2_Dot14) {
	be_i16(b, i16(v))
}

f2 :: font_types.f2_dot14_from_f32

be_f2 :: proc(v: f32) -> font_types.Big_Endian(font_types.F2_Dot14) {
	return font_types.big_endian_from(f2(v))
}

expect_delta :: proc(
	t: ^testing.T,
	got: font_types.F48_Dot16,
	got_ok: bool,
	want: font_types.F48_Dot16,
	want_ok: bool,
	loc := #caller_location,
) {
	testing.expectf(
		t,
		got_ok == want_ok && (!got_ok || got == want),
		"got (%d, %v), want (%d, %v)",
		i64(got),
		got_ok,
		i64(want),
		want_ok,
		loc = loc,
	)
}

// `GlyphDelta`: a point's delta.
@(private = "package")
Test_Glyph_Delta :: struct {
	position: u16,
	x_delta:  i32,
	y_delta:  i32,
}

// impl(TupleDelta)
@(private = "package")
test_glyph_delta_is_point :: proc($T: typeid) -> bool where T == Test_Glyph_Delta {
	return true
}

// impl(TupleDelta)
@(private = "package")
test_glyph_delta_make :: proc($T: typeid, position: u16, x, y: i32) -> T where T == Test_Glyph_Delta {
	return Test_Glyph_Delta{position = position, x_delta = x, y_delta = y}
}

// `CvtDelta`: a scalar delta.
@(private = "package")
Test_Cvt_Delta :: struct {
	position: u16,
	value:    i32,
}

// impl(TupleDelta)
@(private = "package")
test_cvt_delta_is_point :: proc($T: typeid) -> bool where T == Test_Cvt_Delta {
	return false
}

// impl(TupleDelta)
@(private = "package")
test_cvt_delta_make :: proc($T: typeid, position: u16, x, _: i32) -> T where T == Test_Cvt_Delta {
	return Test_Cvt_Delta{position = position, value = x}
}

// A TrueType font holding the one table `tag`.
build_font :: proc(tag: font_types.Tag, table: []u8) -> []u8 {
	b: [dynamic]u8
	be_u32(&b, 0x00010000)
	be_u16(&b, 1) // numTables
	be_u16(&b, 16) // searchRange
	be_u16(&b, 0) // entrySelector
	be_u16(&b, 0) // rangeShift
	append(&b, tag[0], tag[1], tag[2], tag[3])
	be_u32(&b, 0) // checksum
	be_u32(&b, 28) // offset
	be_u32(&b, u32(len(table)))
	append(&b, ..table)
	for len(b) % 4 != 0 {
		append(&b, 0)
	}
	return b[:]
}

// The item variation store of an HVAR or VVAR table (`item_variation_store`):
// its non-null Offset32 at byte 4.
hvar_item_variation_store :: proc(data: Font_Data) -> (store: Item_Variation_Store, err: Read_Error) {
	raw, _ := font_data_read_at(data, u32, 4)
	return offset_resolve(font_types.Offset32(raw), Item_Variation_Store, data)
}

@(test)
port__tables__variations__tests__zero_deltas_still_validate_their_regions :: proc(t: ^testing.T) {
	testkit.begin(t)
	store_bytes :: proc(indices: [2]u16) -> []u8 {
		b: [dynamic]u8
		be_u16(&b, 1) // ItemVariationStore format
		be_u32(&b, 12) // region list offset
		be_u16(&b, 1) // variation data count
		be_u32(&b, 28) // variation data offset
		be_u16(&b, 1) // axis count
		be_u16(&b, 2) // region count
		for v in ([?]font_types.F2_Dot14{font_types.F2_DOT14_ZERO, font_types.F2_DOT14_ONE, font_types.F2_DOT14_ONE}) {
			be_f2_dot14(&b, v)
		}
		for v in ([?]font_types.F2_Dot14{font_types.F2_DOT14_NEG_ONE, font_types.F2_DOT14_NEG_ONE, font_types.F2_DOT14_ZERO}) {
			be_f2_dot14(&b, v)
		}
		be_u16(&b, 2) // item count
		be_u16(&b, 2) // word delta count
		be_u16(&b, 2) // region index count
		for i in indices {
			be_u16(&b, i)
		}
		for v in ([?]i16{0, 120, -40, 0}) {
			be_i16(&b, v)
		}
		return b[:]
	}
	bytes := store_bytes({0, 1})
	defer delete(bytes, context.allocator)
	store, err := font_read_read(Item_Variation_Store, Font_Data{bytes})
	testing.expect_value(t, err, nil)
	for coord in ([?]f32{-1.0, -0.25, 0.0, 0.25, 1.0}) {
		coords := [1]font_types.F2_Dot14{f2(coord)}
		scalars: [2]font_types.Fixed
		testing.expect_value(t, item_variation_store_compute_scalars(&store, coords[:], scalars[:]), 2)
		for expected, inner in ([2]f32{120.0 * max(-coord, 0.0), -40.0 * max(coord, 0.0)}) {
			index := Delta_Set_Index {
				outer = 0,
				inner = u16(inner),
			}
			want := font_types.f48_dot16_from_f64(f64(expected))
			delta, ok := item_variation_store_compute_delta(&store, index, coords[:])
			expect_delta(t, delta, ok, want, true)
			for count in 0 ..= 2 {
				delta, ok = item_variation_store_compute_delta_with_scalars(&store, index, coords[:], scalars[:count])
				expect_delta(t, delta, ok, want, true)
			}
		}
	}
	// Both the leading and trailing zero must reject an invalid region.
	Case :: struct {
		indices: [2]u16,
		inner:   u16,
	}
	for c in ([?]Case{{{2, 1}, 0}, {{0, 2}, 1}}) {
		bad_bytes := store_bytes(c.indices)
		defer delete(bad_bytes, context.allocator)
		bad_store, bad_err := font_read_read(Item_Variation_Store, Font_Data{bad_bytes})
		testing.expect_value(t, bad_err, nil)
		one := [1]font_types.F2_Dot14{font_types.F2_DOT14_ONE}
		delta, ok := item_variation_store_compute_delta(
			&bad_store,
			Delta_Set_Index{outer = 0, inner = c.inner},
			one[:],
		)
		expect_delta(t, delta, ok, 0, false)
	}
}

@(test)
port__tables__variations__tests__implicit_advance_indices_do_not_truncate_glyph_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes: [dynamic]u8
	defer delete(bytes)
	be_u16(&bytes, 1) // ItemVariationStore format
	be_u32(&bytes, 12) // region list offset
	be_u16(&bytes, 1) // variation data count
	be_u32(&bytes, 22) // variation data offset
	be_u16(&bytes, 1) // axis count
	be_u16(&bytes, 1) // region count
	for v in ([?]font_types.F2_Dot14{font_types.F2_DOT14_ZERO, font_types.F2_DOT14_ONE, font_types.F2_DOT14_ONE}) {
		be_f2_dot14(&bytes, v)
	}
	be_u16(&bytes, 2) // item count
	be_u16(&bytes, 1) // word delta count
	be_u16(&bytes, 1) // region index count
	be_u16(&bytes, 0) // region index
	be_i16(&bytes, 10)
	be_i16(&bytes, 100)
	store, err := font_read_read(Item_Variation_Store, Font_Data{bytes[:]})
	testing.expect_value(t, err, nil)
	mapping_bytes := [?]u8{0, 0, 0, 1, 0}
	mapping, mapping_err := font_read_read(Delta_Set_Index_Map, Font_Data{mapping_bytes[:]})
	testing.expect_value(t, mapping_err, nil)
	coords := [1]font_types.F2_Dot14{f2(0.75)}
	all_scalars: [32]font_types.Fixed
	scalar_count := item_variation_store_compute_scalars(&store, coords[:], all_scalars[:])
	for scalars in ([2][]font_types.Fixed{{}, all_scalars[:scalar_count]}) {
		delta, ok := advance_delta_with_scalars(nil, store, font_types.Glyph_Id(1), coords[:], scalars)
		testing.expect(t, ok && delta != font_types.F48_DOT16_ZERO)
		for gid in ([?]u32{0xFFFF, 0x10000, 0x10001, 0xFFFF0001}) {
			delta, ok = advance_delta_with_scalars(nil, store, font_types.Glyph_Id(gid), coords[:], scalars)
			testing.expectf(
				t,
				ok && delta == font_types.F48_DOT16_ZERO,
				"implicit advance mapping wrapped glyph ID %d",
				gid,
			)
		}
		// Explicit mappings keep their last-entry repetition for high IDs.
		for gid in ([?]u32{0x10000, 0x10001}) {
			delta, ok = advance_delta_with_scalars(mapping, store, font_types.Glyph_Id(gid), coords[:], scalars)
			expect_delta(t, delta, ok, font_types.f48_dot16_from_f64(7.5), true)
		}
	}
}

@(test)
port__tables__variations__tests__ivs_regions :: proc(t: ^testing.T) {
	testkit.begin(t)
	// VAZIRMATN_VAR's HVAR: one axis, the regions below, no subtables.
	hvar: [dynamic]u8
	defer delete(hvar)
	be_u16(&hvar, 1)
	be_u16(&hvar, 0)
	be_u32(&hvar, 20) // item variation store
	be_u32(&hvar, 0)
	be_u32(&hvar, 0)
	be_u32(&hvar, 0)
	be_u16(&hvar, 1) // format
	be_u32(&hvar, 8) // region list offset
	be_u16(&hvar, 0) // variation data count
	be_u16(&hvar, 1) // axis count
	be_u16(&hvar, 2) // region count
	for v in ([?]f32{-1.0, -1.0, 0.0, 0.0, 1.0, 1.0}) {
		be_f2_dot14(&hvar, f2(v))
	}
	font_bytes := build_font(font_types.Tag{'H', 'V', 'A', 'R'}, hvar[:])
	defer delete(font_bytes, context.allocator)

	font, font_err := font_ref_make(font_bytes)
	testing.expect_value(t, font_err, nil)
	data, hvar_err := table_provider_expect_data_for_tag(&font, font_types.Tag{'H', 'V', 'A', 'R'})
	testing.expectf(t, hvar_err == nil, "missing HVAR table")
	ivs, ivs_err := hvar_item_variation_store(data)
	testing.expectf(t, ivs_err == nil, "missing item variation store in HVAR")
	region_list, list_err := item_variation_store_variation_region_list(&ivs)
	testing.expectf(t, list_err == nil, "missing region list!")
	regions := variation_region_list_variation_regions(&region_list)
	expected := [2][1][3]f32 {
		// start_coord, peak_coord, end_coord
		{{-1.0, -1.0, 0.0}},
		{{0.0, 1.0, 1.0}},
	}
	region_coords: [dynamic][dynamic][3]f32
	defer {
		for r in region_coords {
			delete(r)
		}
		delete(region_coords)
	}
	it := computed_array_iter(&regions)
	for {
		region, err := computed_array_iter_next(&it) or_break
		testing.expect_value(t, err, nil)
		axes: [dynamic][3]f32
		for coords in region.region_axes {
			append(
				&axes,
				[3]f32 {
					font_types.f2_dot14_to_f32(region_axis_coordinates_start_coord(coords)),
					font_types.f2_dot14_to_f32(region_axis_coordinates_peak_coord(coords)),
					font_types.f2_dot14_to_f32(region_axis_coordinates_end_coord(coords)),
				},
			)
		}
		append(&region_coords, axes)
	}
	testing.expect_value(t, len(region_coords), len(expected))
	for i in 0 ..< min(len(expected), len(region_coords)) {
		testing.expectf(t, slice.equal(region_coords[i][:], expected[i][:]), "%v != %v", region_coords[i], expected[i])
	}
}

// A gvar/cvar intermediate region that does not enclose its own peak, or that
// straddles the default, must be ignored (contribute a factor of one) rather
// than interpolated. This matches the OpenType algorithm and the sibling
// `tuple_variation_compute_scalar_f32` and `variation_region_compute_scalar`,
// which apply the same guard.
@(test)
port__tables__variations__tests__scalar_for_ignores_invalid_intermediate_region :: proc(t: ^testing.T) {
	testkit.begin(t)
	tuple :: proc(values: []font_types.Big_Endian(font_types.F2_Dot14)) -> Tuple {
		return Tuple{values = values}
	}
	intermediate :: proc(
		start, end: []font_types.Big_Endian(font_types.F2_Dot14),
	) -> Tuple_Variation_Header_Intermediate_Tuples {
		return Tuple_Variation_Header_Intermediate_Tuples{tuple(start), tuple(end)}
	}

	// start > peak: the coord sits inside (start, end) but the region does
	// not contain the peak, so the axis is skipped. Before the guard this
	// interpolated to (end - coord) / (end - peak) = 0.2.
	peak := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(0.5)}
	start := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(0.8)}
	end := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(1.0)}
	coords := [1]font_types.F2_Dot14{f2(0.9)}
	peak_tuple := tuple(peak[:])
	scalar, ok := scalar_for(&peak_tuple, intermediate(start[:], end[:]), coords[:])
	testing.expect(t, ok && scalar == font_types.FIXED_ONE)

	// peak > end.
	peak2 := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(1.0)}
	start2 := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(0.0)}
	end2 := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(0.5)}
	coords2 := [1]font_types.F2_Dot14{f2(0.25)}
	peak2_tuple := tuple(peak2[:])
	scalar, ok = scalar_for(&peak2_tuple, intermediate(start2[:], end2[:]), coords2[:])
	testing.expect(t, ok && scalar == font_types.FIXED_ONE)

	// Region straddling the default (start < 0 < end).
	start3 := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(-0.5)}
	end3 := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(1.0)}
	coords3 := [1]font_types.F2_Dot14{f2(0.25)}
	scalar, ok = scalar_for(&peak_tuple, intermediate(start3[:], end3[:]), coords3[:])
	testing.expect(t, ok && scalar == font_types.FIXED_ONE)

	// A well-formed region (start <= peak <= end) still interpolates.
	start4 := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(0.0)}
	end4 := [1]font_types.Big_Endian(font_types.F2_Dot14){be_f2(1.0)}
	coords4 := [1]font_types.F2_Dot14{f2(0.25)}
	scalar, ok = scalar_for(&peak_tuple, intermediate(start4[:], end4[:]), coords4[:])
	testing.expect(t, ok)
	testing.expect(t, abs(font_types.fixed_to_f32(scalar) - 0.5) < 1e-4)
}

// adapted from https://github.com/fonttools/fonttools/blob/f73220816264fc383b8a75f2146e8d69e455d398/Tests/ttLib/tables/TupleVariation_test.py#L492
@(test)
port__tables__variations__tests__packed_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The points, or `ok = false` for none.
	decode_points :: proc(bytes_: []u8) -> (points: []u16, ok: bool) {
		points_list: [dynamic]u16
		data := Font_Data{bytes_}
		packed := Packed_Point_Numbers{data}
		if packed_point_numbers_count(&packed) == 0 {
			return nil, false
		}
		it := packed_point_numbers_iter(&packed)
		for {
			p := packed_point_numbers_iter_next(&it) or_break
			append(&points_list, p)
		}
		return points_list[:], true
	}
	expect_points :: proc(t: ^testing.T, bytes_: []u8, want: Maybe([]u16), loc := #caller_location) {
		got, ok := decode_points(bytes_)
		defer delete(got, context.allocator)
		want_points, want_ok := want.?
		testing.expectf(
			t,
			ok == want_ok && slice.equal(got, want_points),
			"%v: got %v (%v), want %v",
			bytes_,
			got,
			ok,
			want,
			loc = loc,
		)
	}

	expect_points(t, {0}, nil)
	// all points in glyph (in overly verbose encoding, not explicitly prohibited by spec)
	expect_points(t, {0x80, 0}, nil)
	// 2 points; first run: [9, 9+6]
	expect_points(t, {0x02, 0x01, 0x09, 0x06}, []u16{9, 15})
	// 2 points; first run: [0xBEEF, 0xCAFE]. (0x0C0F = 0xCAFE - 0xBEEF)
	expect_points(t, {0x02, 0x81, 0xbe, 0xef, 0x0c, 0x0f}, []u16{0xbeef, 0xcafe})
	// 1 point; first run: [7]
	expect_points(t, {0x01, 0, 0x07}, []u16{7})
	// 1 point; first run: [7] in overly verbose encoding
	expect_points(t, {0x01, 0x80, 0, 0x07}, []u16{7})
	// 1 point; first run: [65535]; requires words to be treated as unsigned numbers
	expect_points(t, {0x01, 0x80, 0xff, 0xff}, []u16{65535})
	// 4 points; first run: [7, 8]; second run: [255, 257]. 257 is stored in delta-encoded bytes (0xFF + 2).
	expect_points(t, {0x04, 1, 7, 1, 1, 0xff, 2}, []u16{7, 8, 263, 265})
}

@(test)
port__tables__variations__tests__packed_point_byte_len :: proc(t: ^testing.T) {
	testkit.begin(t)
	count_bytes :: proc(bytes_: []u8) -> int {
		packed := Packed_Point_Numbers {
			data = Font_Data{bytes_},
		}
		return packed_point_numbers_total_len(&packed)
	}

	CASES := [?][]u8 {
		{0},
		{0x80, 0},
		{0x02, 0x01, 0x09, 0x06},
		{0x02, 0x81, 0xbe, 0xef, 0x0c, 0x0f},
		{0x01, 0, 0x07},
		{0x01, 0x80, 0, 0x07},
		{0x01, 0x80, 0xff, 0xff},
		{0x04, 1, 7, 1, 1, 0xff, 2},
	}

	for c in CASES {
		testing.expectf(t, count_bytes(c) == len(c), "%v", c)
	}
}

collect_deltas :: proc(it: Delta_Run_Iter) -> []i32 {
	it := it
	out: [dynamic]i32
	for {
		v := delta_run_iter_next(&it) or_break
		append(&out, v)
	}
	return out[:]
}

expect_i32s :: proc(t: ^testing.T, got: []i32, want: []i32, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%v != %v", got, want, loc = loc)
}

// https://github.com/fonttools/fonttools/blob/c30a6355ffdf7f09d31e7719975b4b59bac410af/Tests/ttLib/tables/TupleVariation_test.py#L670
@(test)
port__tables__variations__tests__packed_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	INPUT_BYTES := [?]u8{0x83, 0x40, 0x01, 0x02, 0x01, 0x81, 0x80}
	input := Font_Data{INPUT_BYTES[:]}

	deltas := packed_deltas_consume_all(input)
	testing.expect_value(t, packed_deltas_count_or_compute(&deltas), 7)
	got := collect_deltas(packed_deltas_iter(&deltas))
	defer delete(got, context.allocator)
	expect_i32s(t, got, {0, 0, 0, 0, 258, -127, -128})

	one := [?]u8{0x81}
	single := packed_deltas_consume_all(Font_Data{one[:]})
	got_single := collect_deltas(packed_deltas_iter(&single))
	defer delete(got_single, context.allocator)
	expect_i32s(t, got_single, {0, 0})
}

// The packed deltas of the spec's example: [10, -105, 0, -58, 0 x8, 4130, -1228].
SPEC_INPUT :: [?]u8{0x03, 0x0A, 0x97, 0x00, 0xC6, 0x87, 0x41, 0x10, 0x22, 0xFB, 0x34}

// https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#packed-deltas
@(test)
port__tables__variations__tests__packed_deltas_spec :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := SPEC_INPUT
	EXPECTED := [?]i32{10, -105, 0, -58, 0, 0, 0, 0, 0, 0, 0, 0, 4130, -1228}

	deltas := packed_deltas_consume_all(Font_Data{input_bytes[:]})
	testing.expect_value(t, packed_deltas_count_or_compute(&deltas), len(EXPECTED))
	got := collect_deltas(packed_deltas_iter(&deltas))
	defer delete(got, context.allocator)
	expect_i32s(t, got, EXPECTED[:])
}

@(test)
port__tables__variations__tests__packed_delta_fetcher_skip_matches_iterator_suffix :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := SPEC_INPUT
	deltas := packed_deltas_consume_all(Font_Data{input_bytes[:]})
	expected := collect_deltas(packed_deltas_iter(&deltas))
	defer delete(expected, context.allocator)

	for skip in 0 ..= len(expected) {
		fetcher := packed_deltas_fetcher(&deltas)
		testing.expect_value(t, packed_delta_fetcher_skip(&fetcher, skip), nil)
		out := make([]f32, len(expected) - skip)
		defer delete(out)
		testing.expect_value(t, packed_delta_fetcher_add_to_f32_scaled(&fetcher, out, 1.0), nil)
		got := make([]i32, len(out))
		defer delete(got)
		for v, i in out {
			got[i] = support.saturating_cast(i32, v)
		}
		testing.expectf(t, slice.equal(got, expected[skip:]), "skip=%d", skip)
	}

	fetcher := packed_deltas_fetcher(&deltas)
	_, is_oob := packed_delta_fetcher_skip(&fetcher, len(expected) + 1).(Read_Error_Out_Of_Bounds)
	testing.expect(t, is_oob)
}

@(test)
port__tables__variations__tests__packed_delta_fetcher_scaled_add_and_exhaustion :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := SPEC_INPUT
	// First four deltas are [10, -105, 0, -58].
	deltas := Packed_Deltas {
		data  = Font_Data{input_bytes[:]},
		count = 4,
	}
	fetcher := packed_deltas_fetcher(&deltas)
	out := [4]f32{1.0, 1.0, 1.0, 1.0}
	testing.expect_value(t, packed_delta_fetcher_add_to_f32_scaled(&fetcher, out[:], 0.5), nil)
	testing.expect_value(t, out, [4]f32{6.0, -51.5, 1.0, -28.0})

	// Bounded fetcher should now be exhausted.
	extra := [1]f32{0.0}
	_, is_oob := packed_delta_fetcher_add_to_f32_scaled(&fetcher, extra[:], 1.0).(Read_Error_Out_Of_Bounds)
	testing.expect(t, is_oob)
}

@(test)
port__tables__variations__tests__packed_delta_fetcher_f64_preserves_i32_residuals :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := [?]u8{0xC1, 0x01, 0x00, 0x00, 0x01, 0xFF, 0x00, 0x00, 0x00}
	deltas := Packed_Deltas {
		data  = Font_Data{input_bytes[:]},
		count = 2,
	}
	fetcher := packed_deltas_fetcher(&deltas)
	out := [1]f64{0.0}
	testing.expect_value(t, packed_delta_fetcher_add_to_f64_scaled(&fetcher, out[:], 0.5), nil)
	testing.expect_value(t, packed_delta_fetcher_add_to_f64_scaled(&fetcher, out[:], 0.5), nil)
	testing.expect_value(t, out, [1]f64{0.5})
	_, is_oob := packed_delta_fetcher_add_to_f64_scaled(&fetcher, out[:], 1.0).(Read_Error_Out_Of_Bounds)
	testing.expect(t, is_oob)
}

// The packed deltas [0, 0, 0, 0, 258, -127, -128].
ZERO_RUN_INPUT :: [?]u8{0x83, 0x40, 0x01, 0x02, 0x01, 0x81, 0x80}

@(test)
port__tables__variations__tests__packed_delta_fetcher_skip_then_add_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := ZERO_RUN_INPUT
	// Full decoded stream: [0, 0, 0, 0, 258, -127, -128]
	deltas := Packed_Deltas {
		data  = Font_Data{input_bytes[:]},
		count = 7,
	}
	fetcher := packed_deltas_fetcher(&deltas)
	testing.expect_value(t, packed_delta_fetcher_skip(&fetcher, 3), nil)
	out: [4]f32
	testing.expect_value(t, packed_delta_fetcher_add_to_f32_scaled(&fetcher, out[:], 1.0), nil)
	testing.expect_value(t, out, [4]f32{0.0, 258.0, -127.0, -128.0})
}

@(test)
port__tables__variations__tests__delta_run_iter_end_exhausts_unbounded_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := ZERO_RUN_INPUT
	deltas := packed_deltas_consume_all(Font_Data{input_bytes[:]})
	end := delta_run_iter_end(packed_deltas_iter(&deltas))
	testing.expect_value(t, cursor_remaining_bytes(&end), 0)
}

@(test)
port__tables__variations__tests__delta_run_iter_end_respects_bounded_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := ZERO_RUN_INPUT
	input := Font_Data{input_bytes[:]}
	// Count is exactly the first run only (4 zeros), so end() should not consume past
	// the run header byte.
	deltas := Packed_Deltas {
		data  = input,
		count = 4,
	}
	end := delta_run_iter_end(packed_deltas_iter(&deltas))
	testing.expect_value(t, cursor_remaining_bytes(&end), len(input.bytes) - 1)

	end_via_skip := delta_run_iter_skip_fast(packed_deltas_iter(&deltas), 4).cursor
	testing.expect_value(t, cursor_remaining_bytes(&end_via_skip), len(input.bytes) - 1)
}

@(test)
port__tables__variations__tests__delta_run_iter_end_matches_manual_iteration_for_bounded_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := SPEC_INPUT
	deltas := Packed_Deltas {
		data  = Font_Data{input_bytes[:]},
		count = 6,
	}

	iter_collected := collect_deltas(packed_deltas_iter(&deltas))
	defer delete(iter_collected, context.allocator)
	testing.expect_value(t, len(iter_collected), 6)

	end := delta_run_iter_end(packed_deltas_iter(&deltas))
	end_via_skip := delta_run_iter_skip_fast(packed_deltas_iter(&deltas), 6).cursor
	testing.expect_value(t, cursor_remaining_bytes(&end), cursor_remaining_bytes(&end_via_skip))
}

lcg_next :: proc(state: ^u32) -> u32 {
	state^ = state^ * 1664525 + 1013904223
	return state^
}

// A random packed delta stream for `seed`, and the deltas it holds.
generated_delta_stream :: proc(seed: u32) -> (bytes_: []u8, expected: []i32) {
	bytes_list: [dynamic]u8
	expected_list: [dynamic]i32
	state := seed
	run_count := int(lcg_next(&state) % 6 + 1)
	for _ in 0 ..< run_count {
		run_type := int(lcg_next(&state) % 4)
		len_ := int(lcg_next(&state) % 8 + 1)
		control: u8
		switch run_type {
		case 0:
			control = u8(len_ - 1) // i8
		case 1:
			control = 0x40 | u8(len_ - 1) // i16
		case 2:
			control = 0x80 | u8(len_ - 1) // zero
		case:
			control = 0xC0 | u8(len_ - 1) // i32
		}
		append(&bytes_list, control)
		switch run_type {
		case 0:
			for _ in 0 ..< len_ {
				v := i8(i32(lcg_next(&state) % 255) - 127)
				append(&bytes_list, u8(v))
				append(&expected_list, i32(v))
			}
		case 1:
			for _ in 0 ..< len_ {
				v := i16(i32(lcg_next(&state) % 65535) - 32767)
				be_i16(&bytes_list, v)
				append(&expected_list, i32(v))
			}
		case 2:
			for _ in 0 ..< len_ {
				append(&expected_list, 0)
			}
		case:
			for _ in 0 ..< len_ {
				v := i32(lcg_next(&state) % 2_000_001) - 1_000_000
				be_i32(&bytes_list, v)
				append(&expected_list, v)
			}
		}
	}
	return bytes_list[:], expected_list[:]
}

@(test)
port__tables__variations__tests__generated_packed_deltas_iter_matches_expected :: proc(t: ^testing.T) {
	testkit.begin(t)
	for seed in u32(1) ..= 64 {
		bytes, expected := generated_delta_stream(seed)
		defer delete(bytes, context.allocator)
		defer delete(expected, context.allocator)
		data := Font_Data{bytes}
		deltas := packed_deltas_consume_all(data)
		testing.expectf(t, packed_deltas_count_or_compute(&deltas) == len(expected), "seed=%d", seed)
		got := collect_deltas(packed_deltas_iter(&deltas))
		defer delete(got, context.allocator)
		testing.expectf(t, slice.equal(got, expected), "seed=%d", seed)
	}
}

@(test)
port__tables__variations__tests__generated_fetcher_skip_scaled_matches_expected :: proc(t: ^testing.T) {
	testkit.begin(t)
	for seed in u32(1) ..= 64 {
		bytes, expected := generated_delta_stream(seed)
		defer delete(bytes, context.allocator)
		defer delete(expected, context.allocator)
		data := Font_Data{bytes}
		deltas := Packed_Deltas {
			data  = data,
			count = len(expected),
		}
		fetcher := packed_deltas_fetcher(&deltas)
		skip := (int(seed) * 7) % (len(expected) + 1)
		testing.expect_value(t, packed_delta_fetcher_skip(&fetcher, skip), nil)

		scale: f32 = 0.25 if seed % 2 == 0 else -0.5
		out := make([]f32, len(expected) - skip)
		defer delete(out)
		slice.fill(out, 10.0)
		testing.expect_value(t, packed_delta_fetcher_add_to_f32_scaled(&fetcher, out, scale), nil)
		for got, i in out {
			want := 10.0 + f32(expected[skip + i]) * scale
			testing.expectf(t, abs(got - want) <= 1e-6, "seed=%d i=%d got=%v want=%v", seed, i, got, want)
		}

		// Bounded fetcher should be exhausted after consuming all remaining entries.
		extra := [1]f32{0.0}
		_, is_oob := packed_delta_fetcher_add_to_f32_scaled(&fetcher, extra[:], 1.0).(Read_Error_Out_Of_Bounds)
		testing.expect(t, is_oob)
	}
}

@(test)
port__tables__variations__tests__packed_point_split :: proc(t: ^testing.T) {
	testkit.begin(t)
	input_bytes := [?]u8{2, 1, 1, 2, 1, 205, 143, 1, 8, 0, 1, 202, 59, 1, 255, 0}
	input := Font_Data{input_bytes[:]}
	points, data := packed_point_numbers_split_off_front(input)
	testing.expect_value(t, packed_point_numbers_count(&points), 2)
	got: [dynamic]u16
	defer delete(got)
	it := packed_point_numbers_iter(&points)
	for {
		p := packed_point_numbers_iter_next(&it) or_break
		append(&got, p)
	}
	testing.expectf(t, slice.equal(got[:], []u16{1, 3}), "%v", got)
	testing.expect_value(t, packed_point_numbers_total_len(&points), 4)
	testing.expect_value(t, len(data.bytes), len(input.bytes) - 4)
}

@(test)
port__tables__variations__tests__packed_points_dont_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	// a single '0' byte means that there are deltas for all points
	all_points_bytes := [?]u8{0}
	all_points, _ := packed_point_numbers_split_off_front(Font_Data{all_points_bytes[:]})
	// in which case the iterator just keeps incrementing until max(u16)
	it := packed_point_numbers_iter(&all_points)
	count := 0
	for {
		packed_point_numbers_iter_next(&it) or_break
		count += 1
	}
	testing.expect_value(t, count, int(max(u16)))
}

// Test that we split properly when the coordinate boundary doesn't align
// with a packed run boundary
@(test)
port__tables__variations__tests__packed_delta_run_crosses_coord_boundary :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 8 deltas with values 0..=7 with a run broken after the first 6; the
	// coordinate boundary occurs after the first 4
	input_bytes := [?]u8 {
		// first run: 6 deltas as bytes
		5,
		0,
		1,
		2,
		3,
		// coordinate boundary is here
		4,
		5,
		// second run: 2 deltas as words
		1 | DELTAS_ARE_WORDS,
		0,
		6,
		0,
		7,
	}
	deltas := packed_deltas_consume_all(Font_Data{input_bytes[:]})
	testing.expect_value(t, packed_deltas_count_or_compute(&deltas), 8)
	x_deltas := collect_deltas(packed_deltas_x_deltas(&deltas))
	defer delete(x_deltas, context.allocator)
	y_deltas := collect_deltas(packed_deltas_y_deltas(&deltas))
	defer delete(y_deltas, context.allocator)
	expect_i32s(t, x_deltas, {0, 1, 2, 3})
	expect_i32s(t, y_deltas, {4, 5, 6, 7})
}

// The `ivs_float_deltas_nearly_match_fixed_deltas` checks over one store.
check_float_deltas :: proc(t: ^testing.T, ivs: ^Item_Variation_Store, axis_count: int, loc := #caller_location) {
	coords := make([]font_types.F2_Dot14, axis_count)
	defer delete(coords)
	// Generate a set of coords from -1 to 1 in 0.1 increments
	for x in 0 ..= 20 {
		coord := f2(f32(x) / 10.0 - 1.0)
		// For testing purposes, just splat the coord to all axes
		slice.fill(coords, coord)
		all_data := item_variation_store_item_variation_data(ivs)
		for outer_ix in 0 ..< len(all_data.offsets) {
			data, err, found := array_of_nullable_offsets_get(&all_data, outer_ix)
			if !found || err != nil {
				continue
			}
			for inner_ix in 0 ..< item_variation_data_item_count(&data) {
				delta_ix := Delta_Set_Index {
					outer = u16(outer_ix),
					inner = inner_ix,
				}
				// Check the deltas against all possible target values
				delta, ok := item_variation_store_compute_delta(ivs, delta_ix, coords)
				testing.expect(t, ok, loc = loc)
				orig_delta := font_types.f48_dot16_to_i32(delta)
				float_delta := font_types.f48_dot16_to_f64(delta)

				// For font unit types, we need to accept both rounding and
				// truncation to account for the additional accumulation of
				// fractional bits in floating point
				testing.expect(
					t,
					orig_delta == support.saturating_cast(i32, math.round(float_delta)) ||
					orig_delta == support.saturating_cast(i32, math.trunc(float_delta)),
					loc = loc,
				)
				// For the fixed point types, check with an epsilon
				EPSILON :: f32(1e12)
				fixed_delta := font_types.fixed_apply_delta(font_types.FIXED_ZERO, delta)
				testing.expect(
					t,
					abs(font_types.fixed_to_f32(font_types.Fixed(orig_delta)) - fixed_delta) < EPSILON,
					loc = loc,
				)
				f2dot14_delta := font_types.f2_dot14_apply_delta(font_types.F2_DOT14_ZERO, delta)
				testing.expect(
					t,
					abs(font_types.f2_dot14_to_f32(font_types.F2_Dot14(i16(orig_delta))) - f2dot14_delta) < EPSILON,
					loc = loc,
				)
			}
		}
	}
}

// We don't have a reference for our float delta computation, so this is
// a sanity test to ensure that floating point deltas are within a
// reasonable margin of the same in fixed point.
@(test)
port__tables__variations__tests__ivs_float_deltas_nearly_match_fixed_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/cjk-vf.otf")
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	font, font_err := font_ref_make(font_bytes)
	testing.expect_value(t, font_err, nil)
	axis_count := int(fvar_axis_count(&font))
	testing.expect_value(t, axis_count, 1)
	for tag in ([?]font_types.Tag{{'H', 'V', 'A', 'R'}, {'V', 'V', 'A', 'R'}}) {
		data, err := table_provider_expect_data_for_tag(&font, tag)
		testing.expect_value(t, err, nil)
		ivs, ivs_err := hvar_item_variation_store(data)
		testing.expect_value(t, ivs_err, nil)
		check_float_deltas(t, &ivs, axis_count)
	}
	store_bytes, store_ok := read_variations_testdata(t, "synth-store-two-axes.bin")
	if !store_ok {
		return
	}
	defer delete(store_bytes)
	ivs, ivs_err := font_read_read(Item_Variation_Store, Font_Data{store_bytes})
	testing.expect_value(t, ivs_err, nil)
	check_float_deltas(t, &ivs, 2)
}

@(test)
port__tables__variations__tests__ivs_data_len_short :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [dynamic]u8
	defer delete(data)
	be_u16(&data, 2) // item_count
	be_u16(&data, 3) // word_delta_count
	be_u16(&data, 5) // region_index_count
	for i in ([?]u16{0, 1, 2, 3, 4}) {
		be_u16(&data, i) // region_indices
	}
	for _ in 0 ..< 128 {
		be_u8(&data, 1) // this is much more data than we need!
	}

	ivs, err := font_read_read(Item_Variation_Data, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	row_len := (3 * size_of(u16)) + (2 * size_of(u8)) // 3 word deltas, 2 byte deltas
	expected_len := 2 * row_len
	testing.expect_value(t, len(item_variation_data_delta_sets(&ivs)), expected_len)
}

@(test)
port__tables__variations__tests__ivs_data_len_long :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [dynamic]u8
	defer delete(data)
	be_u16(&data, 2) // item_count
	be_u16(&data, 2 | 0x8000) // word_delta_count, long deltas
	be_u16(&data, 4) // region_index_count
	for i in ([?]u16{0, 1, 2}) {
		be_u16(&data, i) // region_indices
	}
	for _ in 0 ..< 128 {
		be_u8(&data, 1) // this is much more data than we need!
	}

	ivs, err := font_read_read(Item_Variation_Data, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	row_len := (2 * size_of(u32)) + (2 * size_of(u16)) // 1 word (4-byte) delta, 2 short (2-byte)
	expected_len := 2 * row_len
	testing.expect_value(t, len(item_variation_data_delta_sets(&ivs)), expected_len)
}

// Add with overflow when accumulating packed point numbers
// https://issues.oss-fuzz.com/issues/378159154
@(test)
port__tables__variations__tests__packed_point_numbers_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Lots of 1 bits triggers the behavior quite nicely
	buf := make([]u8, 0xFFFF)
	defer delete(buf)
	slice.fill(buf, 0xFF)
	it := Packed_Point_Numbers_Iter {
		count = 0xFFFF,
		current_run = {cursor = font_data_cursor(Font_Data{buf})},
	}
	// This must end without a crash.
	for {
		packed_point_numbers_iter_next(&it) or_break
	}
}

@(test)
port__tables__variations__tests__delta_set_index_map_empty_is_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [dynamic]u8
	defer delete(data)
	be_u8(&data, 0) // format 0
	be_u8(&data, u8(Entry_Format(0)))
	be_u16(&data, 0) // map_count
	m, err := font_read_read(Delta_Set_Index_Map, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	index, get_err := delta_set_index_map_get(&m, 0x0001_0002)
	testing.expect_value(t, get_err, nil)
	testing.expect_value(t, index, Delta_Set_Index{outer = 1, inner = 2})
}

// ---- golden: testdata/variations-01 ----
//
// Writes the text that the oracle writes, line by line.

// Variable macOS fonts (gvar, cvar, HVAR, MVAR), dumped after the corpus, used
// only when their SHA-256 matches.
@(rodata)
extra_fonts := [?]Golden_Entry {
	{
		name = "system-sfarmenian.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/SFArmenian.ttf",
		sha256 = "0be96891f71de37d0bf3d0504c613ad852d0c04d9638dc7ba90f86a670d73904",
	},
	{
		name = "system-notosansnagmundari.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/NotoSansNagMundari-Regular.ttf",
		sha256 = "94789e3ed944ce32f1757e23df8ae3bd4d4d3c46539e8f986b02a5f8fe5954fc",
	},
	{
		name = "system-skia.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Skia.ttf",
		sha256 = "2b7486d3a830ce4b1e352717074383c686a5fe42c8721207b68fb3fdfe92b0db",
	},
}

// The synthesized stores and maps, in the order the oracle writes them.
SYNTH_STORES :: [?]string {
	"synth-store-two-axes",
	"synth-store-cut-0",
	"synth-store-cut-7",
	"synth-store-cut-8",
	"synth-store-cut-13",
	"synth-store-cut-20",
	"synth-store-cut-24",
	"synth-store-cut-40",
	"synth-store-cut-60",
	"synth-store-cut-75",
	"synth-store-cut-80",
	"synth-store-cut-86",
	"synth-store-cut-90",
	"synth-store-cut-100",
	"synth-store-zero-deltas",
	"synth-store-bad-leading-region",
	"synth-store-bad-trailing-region",
	"synth-store-bad-region-offset",
}

SYNTH_MAPS :: [?]string {
	"synth-map-empty",
	"synth-map-f0-00",
	"synth-map-f0-13",
	"synth-map-f1-2f",
	"synth-map-f1-35",
	"synth-map-f0-3a",
	"synth-map-f1-10",
	"synth-map-short",
	"synth-map-extra-bits",
	"synth-map-format-2",
	"synth-map-truncated",
}

// Inner indices dumped per item variation data subtable.
MAX_INNER :: 160
// Mapping entries dumped per delta set index map, past its count.
MAP_EXTRA :: 3
// Mapping entries dumped per delta set index map.
MAX_MAP :: 200
// Glyphs whose tuple variation data is dumped.
MAX_GLYPHS :: 24

read_variations_testdata :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/variations-01/", name}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// ---- text of values ----

error_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

opt_fixed :: proc(v: font_types.Fixed, ok: bool) -> string {
	if ok {
		return fmt.tprintf("%d", i32(v))
	}
	return "none"
}

opt_f32 :: proc(v: f32, ok: bool) -> string {
	if ok {
		return fmt.tprintf("0x%08x", transmute(u32)v)
	}
	return "none"
}

opt_delta :: proc(v: font_types.F48_Dot16, ok: bool) -> string {
	if ok {
		return fmt.tprintf("%d", i64(v))
	}
	return "none"
}

coords_text :: proc(coords: []font_types.F2_Dot14) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c, i in coords {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", i16(c))
	}
	return strings.to_string(b)
}

tuple_text :: proc(values: []font_types.Big_Endian(font_types.F2_Dot14)) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for c, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", i16(font_types.big_endian_get(c)))
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// The coordinate sets every dump visits, for `axis_count` axes: each value
// on every axis, each nonzero value on one axis, and a mix. Returns memory
// from the temp allocator.
coord_sets :: proc(axis_count: int) -> [][]font_types.F2_Dot14 {
	values := [5]f32{-1.0, -0.5, 0.0, 0.3, 1.0}
	sets := make([dynamic][]font_types.F2_Dot14, context.temp_allocator)
	for v in values {
		set := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
		slice.fill(set, f2(v))
		append(&sets, set)
	}
	for axis in 0 ..< axis_count {
		for v in ([4]f32{-1.0, -0.5, 0.3, 1.0}) {
			set := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
			set[axis] = f2(v)
			append(&sets, set)
		}
	}
	if axis_count > 1 {
		set := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
		for i in 0 ..< axis_count {
			set[i] = f2(values[i % 5])
		}
		append(&sets, set)
	}
	// Fewer coordinates than axes: the missing ones read as zero.
	last := make([]font_types.F2_Dot14, 1, context.temp_allocator)
	last[0] = f2(0.7)
	append(&sets, last)
	return sets[:]
}

// fvar's axis count, 0 without a readable fvar table: the u16 at byte 8 of a
// table of at least 16 bytes.
fvar_axis_count :: proc(font: ^Font_Ref) -> u16 {
	data, err := table_provider_expect_data_for_tag(font, font_types.Tag{'f', 'v', 'a', 'r'})
	if err != nil || len(data.bytes) < 16 {
		return 0
	}
	count, _ := font_data_read_at(data, u16, 8)
	return count
}

// The data of a top-level table, checked to hold at least `min_size` bytes.
expect_table_data :: proc(font: ^Font_Ref, tag: font_types.Tag, min_size: int) -> (data: Font_Data, err: Read_Error) {
	data = table_provider_expect_data_for_tag(font, tag) or_return
	if len(data.bytes) < min_size {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return data, nil
}

// ---- item variation stores ----

dump_font_stores :: proc(d: ^Golden_Dump, font: ^Font_Ref) {
	axis_count := fvar_axis_count(font)
	golden_line(d, "fvar axis_count %d", axis_count)
	map_at :: proc(data: Font_Data, pos: int) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
		raw, _ := font_data_read_at(data, u32, pos)
		return nullable_resolve(
			font_types.Nullable(font_types.Offset32){font_types.Offset32(raw)},
			Delta_Set_Index_Map,
			data,
		)
	}
	// HVAR, of 20 bytes at least: the store's Offset32 at 4, then the
	// advance, lsb and rsb mappings' nullable Offset32s.
	if hvar, err := expect_table_data(font, font_types.Tag{'H', 'V', 'A', 'R'}, 20); err == nil {
		golden_line(d, "table HVAR")
		store, store_err := hvar_item_variation_store(hvar)
		dump_store(d, store, store_err, axis_count)
		for name, i in ([3]string{"advance", "lsb", "rsb"}) {
			m, m_err, m_some := map_at(hvar, 8 + 4 * i)
			dump_map(d, name, &m, m_err, m_some)
		}
	} else {
		golden_line(d, "table HVAR: %s", error_text(err))
	}
	// VVAR, of 24 bytes at least: the advance, tsb, bsb and vorg mappings.
	if vvar, err := expect_table_data(font, font_types.Tag{'V', 'V', 'A', 'R'}, 24); err == nil {
		golden_line(d, "table VVAR")
		store, store_err := hvar_item_variation_store(vvar)
		dump_store(d, store, store_err, axis_count)
		for name, i in ([4]string{"advance", "tsb", "bsb", "vorg"}) {
			m, m_err, m_some := map_at(vvar, 8 + 4 * i)
			dump_map(d, name, &m, m_err, m_some)
		}
	} else {
		golden_line(d, "table VVAR: %s", error_text(err))
	}
	// MVAR, of 12 bytes at least: the store's nullable Offset16 at 10.
	if mvar, err := expect_table_data(font, font_types.Tag{'M', 'V', 'A', 'R'}, 12); err == nil {
		golden_line(d, "table MVAR")
		raw, _ := font_data_read_at(mvar, u16, 10)
		store, store_err, ok := nullable_resolve(
			font_types.Nullable(font_types.Offset16){font_types.Offset16(raw)},
			Item_Variation_Store,
			mvar,
		)
		if ok {
			dump_store(d, store, store_err, axis_count)
		} else {
			golden_line(d, "store none")
		}
	} else {
		golden_line(d, "table MVAR: %s", error_text(err))
	}
}

dump_store :: proc(d: ^Golden_Dump, store_value: Item_Variation_Store, store_err: Read_Error, axis_count: u16) {
	if store_err != nil {
		golden_line(d, "store: %s", error_text(store_err))
		return
	}
	store := store_value
	data_count := item_variation_store_item_variation_data_count(&store)
	golden_line(d, "store format %d data_count %d", item_variation_store_format(&store), data_count)
	coord_axes := int(axis_count)
	if list, list_err := item_variation_store_variation_region_list(&store); list_err == nil {
		golden_line(
			d,
			"regions axis_count %d region_count %d",
			variation_region_list_axis_count(&list),
			variation_region_list_region_count(&list),
		)
		if coord_axes == 0 {
			coord_axes = int(variation_region_list_axis_count(&list))
		}
		regions := variation_region_list_variation_regions(&list)
		it := computed_array_iter(&regions)
		for i := 0;; i += 1 {
			region, err := computed_array_iter_next(&it) or_break
			if err != nil {
				golden_line(d, "region %d: %s", i, error_text(err))
				continue
			}
			b := strings.builder_make(context.temp_allocator)
			for a, j in region.region_axes {
				if j > 0 {
					strings.write_byte(&b, ' ')
				}
				fmt.sbprintf(
					&b,
					"%d/%d/%d",
					i16(region_axis_coordinates_start_coord(a)),
					i16(region_axis_coordinates_peak_coord(a)),
					i16(region_axis_coordinates_end_coord(a)),
				)
			}
			golden_line(d, "region %d: %s", i, strings.to_string(b))
		}
	} else {
		golden_line(d, "regions: %s", error_text(list_err))
	}
	coord_axes = max(coord_axes, 1)
	sets := coord_sets(coord_axes)
	all_data := item_variation_store_item_variation_data(&store)
	// Every subtable, and one index past them.
	rows := make([dynamic]Delta_Set_Index, context.temp_allocator)
	for outer in 0 ..= int(data_count) {
		data, err, ok := array_of_nullable_offsets_get(&all_data, outer)
		if !ok {
			golden_line(d, "data %d: none", outer)
			continue
		}
		if err != nil {
			golden_line(d, "data %d: %s", outer, error_text(err))
			continue
		}
		indexes := strings.builder_make(context.temp_allocator)
		for index, i in item_variation_data_region_indexes(&data) {
			if i > 0 {
				strings.write_byte(&indexes, ',')
			}
			fmt.sbprintf(&indexes, "%d", font_types.big_endian_get(index))
		}
		item_count := item_variation_data_item_count(&data)
		golden_line(
			d,
			"data %d: items %d words %d regions %d row_len %d delta_sets %d indexes [%s]",
			outer,
			item_count,
			item_variation_data_word_delta_count(&data),
			item_variation_data_region_index_count(&data),
			item_variation_data_get_delta_row_len(&data),
			len(item_variation_data_delta_sets(&data)),
			strings.to_string(indexes),
		)
		n := min(item_count, MAX_INNER)
		// Every row, and one past the last.
		for inner in 0 ..= n {
			deltas := item_variation_data_delta_set(&data, inner)
			b := strings.builder_make(context.temp_allocator)
			for i := 0;; i += 1 {
				v := item_deltas_next(&deltas) or_break
				if i > 0 {
					strings.write_byte(&b, ',')
				}
				fmt.sbprintf(&b, "%d", v)
			}
			golden_line(d, "row %d %d: %s", outer, inner, strings.to_string(b))
			append(&rows, Delta_Set_Index{u16(outer), inner})
		}
	}
	append(&rows, Delta_Set_Index{0xFFFF, 0xFFFF})
	append(&rows, Delta_Set_Index{data_count, 0})
	for coords, k in sets {
		scalars: [64]font_types.Fixed
		count := item_variation_store_compute_scalars(&store, coords, scalars[:])
		s := strings.builder_make(context.temp_allocator)
		for v, i in scalars[:count] {
			if i > 0 {
				strings.write_byte(&s, ',')
			}
			fmt.sbprintf(&s, "%d", i32(v))
		}
		golden_line(d, "coords %d: %s scalars %d: %s", k, coords_text(coords), count, strings.to_string(s))
		half := count / 2
		for index in rows {
			plain, plain_ok := item_variation_store_compute_delta(&store, index, coords)
			full, full_ok := item_variation_store_compute_delta_with_scalars(&store, index, coords, scalars[:count])
			partial, partial_ok := item_variation_store_compute_delta_with_scalars(
				&store,
				index,
				coords,
				scalars[:half],
			)
			golden_line(
				d,
				"delta %d %d %d: %s %s %s",
				k,
				index.outer,
				index.inner,
				opt_delta(plain, plain_ok),
				opt_delta(full, full_ok),
				opt_delta(partial, partial_ok),
			)
		}
		empty, empty_ok := item_variation_store_compute_delta(&store, Delta_Set_Index{outer = 0, inner = 0}, nil)
		golden_line(d, "delta %d no coords: %s", k, opt_delta(empty, empty_ok))
	}
}

// ---- delta set index maps ----

dump_map :: proc(d: ^Golden_Dump, name: string, m: ^Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	if !ok {
		golden_line(d, "map %s: none", name)
	} else if err != nil {
		golden_line(d, "map %s: %s", name, error_text(err))
	} else {
		dump_map_value(d, name, m)
	}
}

dump_map_value :: proc(d: ^Golden_Dump, name: string, m: ^Delta_Set_Index_Map) {
	count: u32
	switch &table in m {
	case Delta_Set_Index_Map_Format0:
		count = u32(delta_set_index_map_format0_map_count(&table))
	case Delta_Set_Index_Map_Format1:
		count = delta_set_index_map_format1_map_count(&table)
	}
	ef := delta_set_index_map_entry_format(m)
	debug := strings.builder_make(context.temp_allocator)
	entry_format_debug_format(&debug, ef)
	golden_line(
		d,
		"map %s: format %d entry_format %d entry_size %d bit_count %d count %d map_data %d debug %s",
		name,
		delta_set_index_map_format(m),
		u8(ef),
		entry_format_entry_size(ef),
		entry_format_bit_count(ef),
		count,
		len(delta_set_index_map_map_data(m)),
		strings.to_string(debug),
	)
	indices := make([dynamic]u32, context.temp_allocator)
	for i in 0 ..< min(u64(count) + MAP_EXTRA, MAX_MAP) {
		append(&indices, u32(i))
	}
	append(&indices, 0xFFFF, 0x10000, 0x10001, max(u32))
	for i in indices {
		if ix, err := delta_set_index_map_get(m, i); err == nil {
			golden_line(d, "get %d: %d %d", i, ix.outer, ix.inner)
		} else {
			golden_line(d, "get %d: %s", i, error_text(err))
		}
	}
}

// ---- tuple variation data ----

// gvar's header fields, of 20 bytes.
Test_Gvar :: struct {
	data:                              Font_Data,
	axis_count:                        u16,
	shared_tuple_count:                u16,
	shared_tuples_offset:              u32,
	glyph_count:                       u16,
	flags:                             u16,
	glyph_variation_data_array_offset: u32,
}

test_gvar_make :: proc(data: Font_Data) -> Test_Gvar {
	g := Test_Gvar {
		data = data,
	}
	g.axis_count, _ = font_data_read_at(data, u16, 4)
	g.shared_tuple_count, _ = font_data_read_at(data, u16, 6)
	g.shared_tuples_offset, _ = font_data_read_at(data, u32, 8)
	g.glyph_count, _ = font_data_read_at(data, u16, 12)
	g.flags, _ = font_data_read_at(data, u16, 14)
	g.glyph_variation_data_array_offset, _ = font_data_read_at(data, u32, 16)
	return g
}

// The shared tuples.
test_gvar_shared_tuples :: proc(g: ^Test_Gvar) -> (tuples: Computed_Array(Tuple, u16), err: Read_Error) {
	data := g.data
	if g.shared_tuple_count == 0 && g.shared_tuples_offset == 0 {
		// An empty array.
		return computed_array_make(Tuple, data, Range(int){0, 0}, g.axis_count) or_else {}, nil
	}
	if g.shared_tuples_offset == 0 {
		return {}, Read_Error_Null_Offset{}
	}
	target := require_in_bounds(font_data_split_off(data, int(g.shared_tuples_offset))) or_return
	item_len := tuple_compute_size(Tuple, g.axis_count) or_else 0
	range := Range(int){0, usize_saturating_mul(int(g.shared_tuple_count), item_len)}
	return computed_array_make(Tuple, target, range, g.axis_count) or_else {}, nil
}

// The glyph's variation data. `ok` is false without an error for a glyph that
// has none.
test_gvar_glyph_variation_data :: proc(
	g: ^Test_Gvar,
	gid: u32,
) -> (
	value: Tuple_Variation_Data(Test_Glyph_Delta),
	err: Read_Error,
	ok: bool,
) {
	shared_tuples, shared_err := test_gvar_shared_tuples(g)
	if shared_err != nil {
		return {}, shared_err, true
	}
	// `data_for_gid`: the glyph offsets are a `ComputedArray<U16Or32>`
	// after the header, empty when it runs past the table.
	item_len := 4 if g.flags & 1 != 0 else 2
	offsets_start := 20
	offsets_end := offsets_start + usize_saturating_mul(int(g.glyph_count) + 1, item_len)
	offsets_len := 0
	if offsets_end <= len(g.data.bytes) {
		offsets_len = (offsets_end - offsets_start) / item_len
	}
	offset_at :: proc(g: ^Test_Gvar, idx, len_, item_len: int) -> (offset: u32, err: Read_Error) {
		if idx >= len_ {
			return 0, Read_Error_Out_Of_Bounds{}
		}
		pos := 20 + idx * item_len
		if item_len == 4 {
			return font_data_read_at(g.data, u32, pos)
		}
		short := font_data_read_at(g.data, u16, pos) or_return
		return u32(short) * 2, nil
	}
	start_idx := int(gid)
	start_offset, start_err := offset_at(g, start_idx, offsets_len, item_len)
	if start_err != nil {
		return {}, start_err, true
	}
	end_offset, end_err := offset_at(g, start_idx + 1, offsets_len, item_len)
	if end_err != nil {
		return {}, end_err, true
	}
	base := g.glyph_variation_data_array_offset
	start, start_overflow := intrinsics.overflow_add(base, start_offset)
	end, end_overflow := intrinsics.overflow_add(base, end_offset)
	if start_overflow || end_overflow {
		return {}, Read_Error_Out_Of_Bounds{}, true
	}
	if start >= end {
		return {}, nil, false
	}
	data, in_bounds := font_data_slice(g.data, Range(int){int(start), int(end)})
	if !in_bounds {
		return {}, Read_Error_Out_Of_Bounds{}, true
	}
	// The count, the Offset16 to the serialized data, then the tuple variation
	// headers.
	if len(data.bytes) < 4 {
		return {}, Read_Error_Out_Of_Bounds{}, true
	}
	raw_count, _ := font_data_read_at(data, u16, 0)
	count := Tuple_Variation_Count(raw_count)
	header_data, _ := font_data_split_off(data, 4)
	serialized_offset, _ := font_data_read_at(data, u16, 2)
	serialized, serialized_err := offset_resolve(font_types.Offset16(serialized_offset), Font_Data, data)
	if serialized_err != nil {
		return {}, serialized_err, true
	}
	value = Tuple_Variation_Data(Test_Glyph_Delta) {
		tuple_count   = count,
		axis_count    = g.axis_count,
		shared_tuples = shared_tuples,
		header_data   = header_data,
	}
	// if there are shared point numbers, get them now
	if tuple_variation_count_shared_point_numbers(count) {
		packed, rest := packed_point_numbers_split_off_front(serialized)
		value.shared_point_numbers = packed
		value.serialized_data = rest
	} else {
		value.serialized_data = serialized
	}
	return value, nil, true
}

// Writes the scalar of each shared tuple at `coords`, and returns how many
// there are.
test_gvar_compute_scalars :: proc(g: ^Test_Gvar, coords: []font_types.F2_Dot14, out: []font_types.Fixed) -> int {
	shared, err := test_gvar_shared_tuples(g)
	if err != nil {
		slice.fill(out, NOT_COMPUTED)
		return 0
	}
	axis_count := int(g.axis_count)
	count := min(len(out), int(g.shared_tuple_count))
	for i in 0 ..< count {
		// An unreadable tuple ends the run.
		tuple, tuple_err := computed_array_get(&shared, i)
		if tuple_err != nil {
			return i
		}
		out[i] = font_types.FIXED_ZERO
		if tuple_len(&tuple) == axis_count {
			if s, ok := scalar_for(&tuple, nil, coords); ok {
				out[i] = s
			}
		}
	}
	// Mark the tail so a slice longer than the table is safe to read.
	slice.fill(out[count:], NOT_COMPUTED)
	return count
}

glyph_delta_text :: proc(v: Test_Glyph_Delta) -> string {
	return fmt.tprintf("%d:%d,%d", v.position, v.x_delta, v.y_delta)
}

cvt_delta_text :: proc(v: Test_Cvt_Delta) -> string {
	return fmt.tprintf("%d:%d", v.position, v.value)
}

// `gvar` gives the shared scalars of `active_with_scalars`; nil, none.
dump_tuples :: proc(
	d: ^Golden_Dump,
	data: ^Tuple_Variation_Data($T),
	axis_count: u16,
	gvar: ^Test_Gvar,
	delta_text: proc(v: T) -> string,
) {
	count_deltas :: proc(tuple: ^Tuple_Variation(T)) -> int {
		it := tuple_variation_deltas(tuple)
		n := 0
		for {
			tuple_delta_iter_next(&it) or_break
			n += 1
		}
		return n
	}
	sets := coord_sets(int(max(axis_count, 1)))
	tuples := tuple_variation_data_tuples(data)
	for j := 0;; j += 1 {
		tuple := tuple_variation_iter_next(&tuples) or_break
		points := strings.builder_make(context.temp_allocator)
		point_it := tuple_variation_point_numbers(&tuple)
		for i in 0 ..< 24 {
			p := packed_point_numbers_iter_next(&point_it) or_break
			if i > 0 {
				strings.write_byte(&points, ',')
			}
			fmt.sbprintf(&points, "%d", p)
		}
		deltas := strings.builder_make(context.temp_allocator)
		n_deltas := 0
		delta_it := tuple_variation_deltas(&tuple)
		for {
			v := tuple_delta_iter_next(&delta_it) or_break
			if n_deltas > 0 {
				strings.write_byte(&deltas, ' ')
			}
			strings.write_string(&deltas, delta_text(v))
			n_deltas += 1
		}
		start_text, end_text := "none", "none"
		if start, ok := tuple_variation_intermediate_start(&tuple); ok {
			start_text = tuple_text(start.values)
		}
		if end, ok := tuple_variation_intermediate_end(&tuple); ok {
			end_text = tuple_text(end.values)
		}
		peak := tuple_variation_peak(&tuple)
		golden_line(
			d,
			"tuple %d: peak %s start %s end %s all_points %v points [%s] deltas %d: %s",
			j,
			tuple_text(peak.values),
			start_text,
			end_text,
			tuple_variation_has_deltas_for_all_points(&tuple),
			strings.to_string(points),
			n_deltas,
			strings.to_string(deltas),
		)
		for coords, k in sets {
			s, s_ok := tuple_variation_compute_scalar(&tuple, coords)
			f, f_ok := tuple_variation_compute_scalar_f32(&tuple, coords)
			golden_line(d, "scalar %d %d: %s %s", j, k, opt_fixed(s, s_ok), opt_f32(f, f_ok))
		}
	}
	for coords, k in sets {
		scalars: []font_types.Fixed
		if gvar != nil {
			scalars = make([]font_types.Fixed, int(gvar.shared_tuple_count) + 2, context.temp_allocator)
			slice.fill(scalars, NOT_COMPUTED)
			test_gvar_compute_scalars(gvar, coords, scalars)
		}
		for label in ([2]string{"active", "active_with_scalars"}) {
			active :=
				tuple_variation_data_active_tuples_at(data, coords) if label == "active" else tuple_variation_data_active_tuples_at_with_scalars(data, coords, scalars)
			items := strings.builder_make(context.temp_allocator)
			for i := 0;; i += 1 {
				tuple, scalar := active_tuple_variation_iter_next(&active) or_break
				if i > 0 {
					strings.write_byte(&items, ' ')
				}
				peak := tuple_variation_peak(&tuple)
				fmt.sbprintf(&items, "%s:%d:%d", tuple_text(peak.values), i32(scalar), count_deltas(&tuple))
			}
			golden_line(d, "%s %d: %s", label, k, strings.to_string(items))
		}
	}
}

dump_font_tuples :: proc(d: ^Golden_Dump, font: ^Font_Ref) {
	axis_count := fvar_axis_count(font)
	golden_line(d, "fvar axis_count %d", axis_count)
	if data, err := expect_table_data(font, font_types.Tag{'g', 'v', 'a', 'r'}, 20); err != nil {
		golden_line(d, "table gvar: %s", error_text(err))
	} else {
		gvar := test_gvar_make(data)
		golden_line(
			d,
			"table gvar axis_count %d shared %d glyphs %d",
			gvar.axis_count,
			gvar.shared_tuple_count,
			gvar.glyph_count,
		)
		count := min(u32(gvar.glyph_count), MAX_GLYPHS)
		for gid in 0 ..< count {
			glyph_data, glyph_err, ok := test_gvar_glyph_variation_data(&gvar, gid)
			if glyph_err != nil {
				golden_line(d, "glyph %d: %s", gid, error_text(glyph_err))
			} else if !ok {
				golden_line(d, "glyph %d: none", gid)
			} else {
				golden_line(d, "glyph %d", gid)
				dump_tuples(d, &glyph_data, gvar.axis_count, &gvar, glyph_delta_text)
			}
		}
	}
	// cvar: the count at 4, the Offset16 to the serialized data at 6, then the
	// tuple variation headers.
	if data, err := expect_table_data(font, font_types.Tag{'c', 'v', 'a', 'r'}, 8); err != nil {
		golden_line(d, "table cvar: %s", error_text(err))
	} else {
		raw_count, _ := font_data_read_at(data, u16, 4)
		count := Tuple_Variation_Count(raw_count)
		raw_offset, _ := font_data_read_at(data, u16, 6)
		serialized, serialized_err := offset_resolve(font_types.Offset16(raw_offset), Font_Data, data)
		if serialized_err != nil {
			golden_line(d, "table cvar: no data")
			return
		}
		header_data, _ := font_data_split_off(data, 8)
		var_data := Tuple_Variation_Data(Test_Cvt_Delta) {
			tuple_count = count,
			axis_count  = axis_count,
			header_data = header_data,
		}
		// if there are shared point numbers, get them now
		if tuple_variation_count_shared_point_numbers(count) {
			packed, rest := packed_point_numbers_split_off_front(serialized)
			var_data.shared_point_numbers = packed
			var_data.serialized_data = rest
		} else {
			var_data.serialized_data = serialized
		}
		golden_line(d, "table cvar")
		dump_tuples(d, &var_data, axis_count, nil, cvt_delta_text)
	}
}

@(test)
port__tables__variations__goldens_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for name in SYNTH_STORES {
		bytes := read_variations_testdata(t, fmt.tprintf("%s.bin", name)) or_continue
		d := golden_dump_make()
		store, err := font_read_read(Item_Variation_Store, Font_Data{bytes})
		dump_store(&d, store, err, 0)
		golden_expect(t, fmt.tprintf("variations-01/%s.ivs.txt", name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(bytes)
		free_all(context.temp_allocator)
	}
	for name in SYNTH_MAPS {
		bytes := read_variations_testdata(t, fmt.tprintf("%s.bin", name)) or_continue
		d := golden_dump_make()
		if m, err := font_read_read(Delta_Set_Index_Map, Font_Data{bytes}); err == nil {
			dump_map_value(&d, "synth", &m)
		} else {
			golden_line(&d, "map synth: %s", error_text(err))
		}
		golden_expect(t, fmt.tprintf("variations-01/%s.map.txt", name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(bytes)
		free_all(context.temp_allocator)
	}
	entries := make([dynamic]Golden_Entry, context.allocator)
	defer delete(entries)
	append(&entries, ..golden_corpus[:])
	append(&entries, ..extra_fonts[:])
	for entry in entries {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		font, font_err := font_ref_from_index(data, 0)
		if font_err != nil {
			continue
		}
		d := golden_dump_make()
		dump_font_stores(&d, &font)
		golden_expect(t, fmt.tprintf("variations-01/%s.ivs.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		d = golden_dump_make()
		dump_font_tuples(&d, &font)
		golden_expect(t, fmt.tprintf("variations-01/%s.tuples.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		free_all(context.temp_allocator)
	}
}
