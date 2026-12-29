#+test
#+private file
package mln_third_party_read_fonts

// The fonts are fixtures of mln-rs: `AHEM` (a single font) is
// crates/core/engine/tests/fixtures/fraction.ttf and `TTC` (a collection of two
// fonts) crates/core/engine/tests/fixtures/collection.ttc. The tables
// `unsorted_table_directory` places are zero bytes of the lengths its offsets
// imply, as only their bounds are read.

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

ENGINE_CRATE :: "crates/core/engine"

// Free the bytes with `delete`.
read_ahem :: proc(t: ^testing.T, loc := #caller_location) -> (data: []u8, ok: bool) {
	return testkit.read_crate_file(t, ENGINE_CRATE, "tests/fixtures/fraction.ttf", context.allocator, loc)
}

// Free the bytes with `delete`.
read_ttc :: proc(t: ^testing.T, loc := #caller_location) -> (data: []u8, ok: bool) {
	return testkit.read_crate_file(t, ENGINE_CRATE, "tests/fixtures/collection.ttc", context.allocator, loc)
}

// `BeBuffer`: big-endian values appended to a byte buffer.
be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

be_tag :: proc(b: ^[dynamic]u8, tag: font_types.Tag) {
	append(b, tag[0], tag[1], tag[2], tag[3])
}

be_zeros :: proc(b: ^[dynamic]u8, n: int) {
	for _ in 0 ..< n {
		append(b, 0)
	}
}

put_u32 :: proc(dst: []u8, v: u32) {
	dst[0] = u8(v >> 24)
	dst[1] = u8(v >> 16)
	dst[2] = u8(v >> 8)
	dst[3] = u8(v)
}

count_fonts :: proc(data: []u8) -> int {
	it := font_ref_fonts(data)
	n := 0
	for {
		_, _, ok := font_ref_fonts_next(&it)
		if !ok {
			break
		}
		n += 1
	}
	return n
}

sfnt_version_of :: proc(font: ^Font_Ref) -> u32 {
	return table_directory_sfnt_version(&font.table_directory)
}

// ---- lib.rs ----

@(test)
port__tests__file_ref_non_collection :: proc(t: ^testing.T) {
	testkit.begin(t)
	ahem, ok := read_ahem(t)
	if !ok {
		return
	}
	defer delete(ahem)
	file, err := file_make(ahem)
	_, is_font := file.(Font_Ref)
	testing.expect(t, err == nil && is_font)
}

@(test)
port__tests__file_ref_collection :: proc(t: ^testing.T) {
	testkit.begin(t)
	ttc, ok := read_ttc(t)
	if !ok {
		return
	}
	defer delete(ttc)
	file, err := file_make(ttc)
	collection, is_collection := file.(Collection)
	if !testing.expect(t, err == nil && is_collection, "Expected a collection") {
		return
	}
	testing.expect_value(t, collection_len(&collection), 2)
	testing.expect(t, !collection_is_empty(&collection))
}

@(test)
port__tests__extended_ttc_directory_list_takes_precedence :: proc(t: ^testing.T) {
	testkit.begin(t)
	for major in ([?]u16{1, 2}) {
		for legacy_count in ([?]u32{0, 1}) {
			extended_start := 12 + int(legacy_count) * 4 + (12 if major == 2 else 0)
			first_directory := extended_start + 12
			second_directory := first_directory + 12
			bytes: [dynamic]u8
			defer delete(bytes)
			be_tag(&bytes, font_types.TTC_HEADER_TAG)
			be_u16(&bytes, major)
			be_u16(&bytes, 1)
			be_u32(&bytes, legacy_count)
			if legacy_count != 0 {
				be_u32(&bytes, u32(first_directory))
			}
			if major == 2 {
				// Nonzero DSIG fields must not be confused with numFonts2.
				be_u32(&bytes, 0x44534947)
				be_u32(&bytes, 8)
				be_u32(&bytes, u32(second_directory + 12))
			}
			be_u32(&bytes, 2)
			be_u32(&bytes, u32(second_directory))
			be_u32(&bytes, u32(first_directory))
			be_u32(&bytes, font_types.TT_SFNT_VERSION)
			be_zeros(&bytes, 8)
			be_u32(&bytes, 0x4F54544F)
			be_zeros(&bytes, 8)
			be_zeros(&bytes, 8)
			collection, err := collection_make(bytes[:])
			if !testing.expect(t, err == nil) {
				return
			}
			testing.expect_value(t, collection_len(&collection), 2)
			font0, err0 := collection_get(&collection, 0)
			if testing.expect(t, err0 == nil) {
				testing.expect_value(t, sfnt_version_of(&font0), 0x4F54544F)
			}
			font1, err1 := collection_get(&collection, 1)
			if testing.expect(t, err1 == nil) {
				testing.expect_value(t, sfnt_version_of(&font1), font_types.TT_SFNT_VERSION)
			}
			testing.expect_value(t, count_fonts(bytes[:]), 2)
			first, first_err := font_ref_from_index(bytes[:], 0)
			if testing.expect(t, first_err == nil) {
				testing.expect_value(t, sfnt_version_of(&first), 0x4F54544F)
			}
			// A missing extended list is malformed, not a legacy fallback.
			for len_ in extended_start ..< first_directory {
				_, short_err := collection_make(bytes[:len_])
				testing.expect(t, short_err != nil)
			}
			empty := slice.clone(bytes[:])
			defer delete(empty)
			put_u32(empty[extended_start:extended_start + 4], 0)
			empty_collection, empty_err := collection_make(empty)
			if testing.expect(t, empty_err == nil) {
				testing.expect(t, collection_is_empty(&empty_collection))
			}
			huge := slice.clone(bytes[:])
			defer delete(huge)
			put_u32(huge[extended_start:extended_start + 4], max(u32))
			_, huge_err := collection_make(huge)
			testing.expect(t, huge_err != nil)
		}
	}
}

@(test)
port__tests__font_ref_fonts_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	ahem, ahem_ok := read_ahem(t)
	if !ahem_ok {
		return
	}
	defer delete(ahem)
	ttc, ttc_ok := read_ttc(t)
	if !ttc_ok {
		return
	}
	defer delete(ttc)
	testing.expect_value(t, count_fonts(ahem), 1)
	testing.expect_value(t, count_fonts(ttc), 2)
	testing.expect_value(t, count_fonts(transmute([]u8)string("NOT_A_FONT")), 0)
}

@(test)
port__tests__ttc_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	ttc, ttc_ok := read_ttc(t)
	if !ttc_ok {
		return
	}
	defer delete(ttc)
	it := font_ref_fonts(ttc)
	for idx := 0;; idx += 1 {
		font, err := font_ref_fonts_next(&it) or_break
		if !testing.expect(t, err == nil) {
			return
		}
		index, ok := font_ref_ttc_index(&font)
		testing.expect(t, ok && index == u32(idx))
	}
	ahem, ahem_ok := read_ahem(t)
	if !ahem_ok {
		return
	}
	defer delete(ahem)
	font, err := font_ref_make(ahem)
	if !testing.expect(t, err == nil) {
		return
	}
	_, ok := font_ref_ttc_index(&font)
	testing.expect(t, !ok)
}

@(test)
port__tests__unsorted_table_directory :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Tables of the lengths the offsets below imply: a `CFF2`, a `post`, a
	// `GDEF` and a `GPOS`.
	cff2_data: [57]u8
	post_data: [32]u8
	gdef_data: [32]u8
	gpos_data: [20]u8

	font_data: [dynamic]u8
	defer delete(font_data)
	be_u32(&font_data, font_types.TT_SFNT_VERSION)
	be_u16(&font_data, 4) // num tables
	be_u16(&font_data, 64) // search range
	be_u16(&font_data, 2) // entry selector
	be_u16(&font_data, 0) // range shift

	be_tag(&font_data, font_types.Tag{'p', 'o', 's', 't'})
	be_u32(&font_data, 0) // checksum
	be_u32(&font_data, 76) // offset
	be_u32(&font_data, u32(len(post_data)))

	be_tag(&font_data, font_types.Tag{'G', 'P', 'O', 'S'})
	be_u32(&font_data, 0) // checksum
	be_u32(&font_data, 108) // offset
	be_u32(&font_data, u32(len(gpos_data)))

	be_tag(&font_data, font_types.Tag{'G', 'D', 'E', 'F'})
	be_u32(&font_data, 0) // checksum
	be_u32(&font_data, 128) // offset
	be_u32(&font_data, u32(len(gdef_data)))

	be_tag(&font_data, font_types.Tag{'C', 'F', 'F', '2'})
	be_u32(&font_data, 0) // checksum
	be_u32(&font_data, 160) // offset
	be_u32(&font_data, u32(len(cff2_data)))

	append(&font_data, ..post_data[:])
	append(&font_data, ..gpos_data[:])
	append(&font_data, ..gdef_data[:])
	append(&font_data, ..cff2_data[:])

	font, err := font_ref_make(font_data[:])
	if !testing.expect(t, err == nil) {
		return
	}

	testing.expect(t, !font.table_directory_sorted)

	_, has_cff2 := font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', '2'})
	testing.expect(t, has_cff2)
	_, has_gdef := font_ref_table_data(&font, font_types.Tag{'G', 'D', 'E', 'F'})
	testing.expect(t, has_gdef)
	_, has_gpos := font_ref_table_data(&font, font_types.Tag{'G', 'P', 'O', 'S'})
	testing.expect(t, has_gpos)
	_, has_post := font_ref_table_data(&font, font_types.Tag{'p', 'o', 's', 't'})
	testing.expect(t, has_post)
}

// ---- font_data.rs ----

@(test)
port__font_data__tests__how_does_big_endian_work_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := font_data_default_format_1_u16_table_data()
	v16, err16 := font_data_read_at(data, u16, 0)
	testing.expect(t, err16 == nil && v16 == 1)

	v8, err8 := font_data_read_at(font_data_default_format_1_u8_table_data(), u8, 0)
	testing.expect(t, err8 == nil && v8 == 1)
}

// ---- read.rs ----

@(private = "package")
Dummy_Var_Size :: struct {}

// impl(VarSize)
@(private = "package")
dummy_var_size_read_len_at :: proc(
	$T: typeid,
	data: Font_Data,
	pos: int,
) -> (
	len_: int,
	ok: bool,
) where T ==
	Dummy_Var_Size {
	v, err := font_data_read_at(data, u16, pos)
	if err != nil {
		return 0, false
	}
	return int(v), true
}

// Avoid fuzzer timeout when we have a VarSizeArray with a large count
// that contains a 0 length element.
// See <https://github.com/harfbuzz/harfrust/issues/203>
@(test)
port__read__tests__total_var_size_with_zero_length_element :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Array that appears to have 4 var size elements totalling
	// 26 bytes in length but the zero length 3rd element makes the
	// final one inaccessible.
	PAYLOAD_NOT_SIZE :: u16(1)
	buf: [dynamic]u8
	defer delete(buf)
	for v in ([?]u16{2, 4, PAYLOAD_NOT_SIZE, 0, 20}) {
		be_u16(&buf, v)
	}
	total_len, err := var_size_total_len_for_count(Dummy_Var_Size, Font_Data{buf[:]}, max(int))
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, total_len, 6)
}

// ---- array.rs ----

// The bound must admit every array that can actually be built, and must
// keep `start + len * item_len` representable in the cases that cannot.
@(test)
port__array__tests__representable_len_bound :: proc(t: ^testing.T) {
	testkit.begin(t)
	// ordinary arrays are unaffected
	testing.expect_value(t, representable_len(0, 4, 10), 10)
	testing.expect_value(t, representable_len(100, 4, 10), 10)
	// a zero stride has no offsets to overflow
	testing.expect_value(t, representable_len(max(int), 0, 10), 10)

	// exactly at the limit
	testing.expect_value(t, representable_len(0, 1, max(int)), max(int))
	testing.expect_value(t, representable_len(2, 1, max(int)), max(int) - 2)
	testing.expect_value(t, representable_len(max(int), 1, 5), 0)

	// and the bound it promises actually holds
	for c in ([?][3]int{{0, 4, 10}, {100, 4, 10}, {max(int), 1, 5}, {max(int) - 8, 4, 100}, {max(int) / 2, 3, max(int)}}) {
		start, item_len, len_ := c[0], c[1], c[2]
		bounded := representable_len(start, item_len, len_)
		testing.expect(t, bounded <= len_)
		off, mul_overflow := intrinsics.overflow_mul(bounded, item_len)
		_, add_overflow := intrinsics.overflow_add(off, start)
		testing.expectf(
			t,
			!mul_overflow && !add_overflow,
			"start %d item_len %d len %d -> %d",
			start,
			item_len,
			len_,
			bounded,
		)
	}
}

// A u32 length, then the item's bytes.
@(private = "package")
Var_Len_Item_Fixed_Header :: struct {
	length: font_types.Big_Endian(u32),
}

@(private = "package")
Var_Len_Item :: struct {
	data: font_types.Table_Data(Var_Len_Item_Fixed_Header),
}

@(private = "package")
VAR_LEN_ITEM_MIN_SIZE :: size_of(u32)

// impl(FontRead)
@(private = "package")
var_len_item_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Var_Len_Item {
	table := table_data_read(Var_Len_Item_Fixed_Header, data, VAR_LEN_ITEM_MIN_SIZE) or_return
	return Var_Len_Item{data = table}, nil
}

@(private = "package")
var_len_item_data :: proc(self: ^Var_Len_Item) -> []u8 {
	offset_data := Font_Data{self.data.data}
	start := size_of(u32)
	end := start + usize_saturating_sub(len(offset_data.bytes), start)
	bytes, err := font_data_read_array(offset_data, u8, Range(int){start, end})
	if err != nil {
		return nil
	}
	return bytes
}

// impl(VarSize)
@(private = "package")
var_len_item_read_len_at :: proc(
	$T: typeid,
	data: Font_Data,
	pos: int,
) -> (
	len_: int,
	ok: bool,
) where T ==
	Var_Len_Item {
	length, err := font_data_read_at(data, u32, pos)
	if err != nil {
		return 0, false
	}
	return int(length), true
}

// HB/HarfRuzz test "shlana_9_006" has a morx table containing a chain
// with a length of 0. This caused the VarLenArray iterator to loop
// indefinitely.
@(test)
port__array__tests__var_len_iter_with_zero_length_item :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Create a buffer containing three elements where the last
	// has zero length
	buf: [dynamic]u8
	defer delete(buf)
	be_u32(&buf, 8)
	be_zeros(&buf, 4)
	be_u32(&buf, 18)
	be_zeros(&buf, 14)
	be_u32(&buf, 0)
	arr, err := font_read_read(Var_Len_Array(Var_Len_Item), Font_Data{buf[:]})
	if !testing.expect(t, err == nil) {
		return
	}
	// Ensure we don't iterate forever and only read two elements (the
	// take() exists so that the test fails rather than hanging if the
	// code regresses in the future)
	it := var_len_array_iter(&arr)
	count := 0
	for _ in 0 ..< 10 {
		_, _, ok := var_len_array_iter_next(&it)
		if !ok {
			break
		}
		count += 1
	}
	testing.expect_value(t, count, 2)
}

@(test)
port__array__tests__var_len_iter_same_as_get :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	be_u32(&buf, 4)
	append(&buf, 1, 2, 3, 4)
	be_u32(&buf, 2)
	append(&buf, 5, 6)
	be_u32(&buf, 3)
	append(&buf, 7, 8, 9)
	arr, err := font_read_read(Var_Len_Array(Var_Len_Item), Font_Data{buf[:]})
	if !testing.expect(t, err == nil) {
		return
	}
	iter_items: [dynamic]Var_Len_Item
	defer delete(iter_items)
	it := var_len_array_iter(&arr)
	for {
		item, item_err, ok := var_len_array_iter_next(&it)
		if !ok {
			break
		}
		if !testing.expect(t, item_err == nil) {
			return
		}
		append(&iter_items, item)
	}
	get_items: [dynamic]Var_Len_Item
	defer delete(get_items)
	for i in 0 ..< len(iter_items) {
		item, item_err, ok := var_len_array_get(&arr, i)
		if !testing.expect(t, ok && item_err == nil) {
			return
		}
		append(&get_items, item)
	}
	testing.expect_value(t, len(iter_items), len(get_items))
	for i in 0 ..< min(len(iter_items), len(get_items)) {
		testing.expect(t, slice.equal(var_len_item_data(&iter_items[i]), var_len_item_data(&get_items[i])))
	}
}

// ---- mem.rs ----

@(test)
port__mem__tests__every_bucket_hands_back_the_size_asked_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A block from a larger bucket is trimmed to the request, so a caller
	// carving it into typed slices reads none of the slack.
	for size in ([?]int{0, 1, 512, 513, 4096, 16384, 16385, 40000}) {
		got := with_scratch(size, proc(block: []u8, _: ^testing.T) -> int {
				return len(block)
			}, t)
		testing.expect_value(t, got, size)
	}
}

@(test)
port__mem__tests__a_block_arrives_zeroed :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A caller may write every field before reading it, but carving a
	// block into typed slices reads it as those types first.
	for size in ([?]int{8, 700, 20000}) {
		zeroed := with_scratch(size, proc(block: []u8, _: ^testing.T) -> bool {
				for byte in block {
					if byte != 0 {
						return false
					}
				}
				return true
			}, t)
		testing.expect(t, zeroed)
	}
}

@(test)
port__mem__tests__a_block_is_carved_into_aligned_slices :: proc(t: ^testing.T) {
	testkit.begin(t)
	_ = with_scratch(
		64,
		proc(block: []u8, t: ^testing.T) -> struct{} {
			first, rest, ok := take_slice(u32, block, 3)
			if !testing.expect(t, ok) {
				return {}
			}
			testing.expect_value(t, len(first), 3)
			testing.expect_value(t, uintptr(raw_data(first)) % align_of(u32), 0)
			second, rest2, ok2 := take_slice(u16, rest, 5)
			if !testing.expect(t, ok2) {
				return {}
			}
			testing.expect_value(t, len(second), 5)
			testing.expect_value(t, uintptr(raw_data(second)) % align_of(u16), 0)
			// Three `u32` and five `u16` leave 42 of the 64 bytes, less
			// whatever aligning the second slice cost.
			testing.expectf(t, len(rest2) <= 42, "%d left", len(rest2))
			first[0] = 7
			second[4] = 9
			return {}
		},
		t,
	)
}

@(test)
port__mem__tests__an_empty_slice_takes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A caller whose slice is unused still asks for it, so asking for
	// none of something is an answer rather than a failure.
	block: [4]u8
	taken, rest, ok := take_slice(u64, block[:], 0)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, len(taken) == 0)
	testing.expect_value(t, len(rest), 4)
}

// A block whose first byte is deliberately not aligned for `i32`.
unaligned :: proc(t: ^testing.T, block: []u8) -> []u8 {
	base := uintptr(raw_data(block))
	offset := 1 if base % align_of(i32) == 0 else 0
	shifted := block[offset:]
	testing.expect(t, uintptr(raw_data(shifted)) % align_of(i32) != 0)
	return shifted
}

@(test)
port__mem__tests__an_unaligned_block_is_aligned_before_anything_is_taken :: proc(t: ^testing.T) {
	testkit.begin(t)
	block: [40]u8
	taken, _, ok := take_slice(i32, unaligned(t, block[:]), 8)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, uintptr(raw_data(taken)) % align_of(i32), 0)
}

@(test)
port__mem__tests__aligning_comes_out_of_the_block :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 40 bytes hold ten `i32`, but not once some of them have gone to
	// aligning the first.
	block: [40]u8
	_, _, ok := take_slice(i32, unaligned(t, block[:]), 10)
	testing.expect(t, !ok)
}

@(test)
port__mem__tests__a_block_too_small_for_what_is_asked_refuses :: proc(t: ^testing.T) {
	testkit.begin(t)
	block: [8]u8
	_, _, ok3 := take_slice(u32, block[:], 3)
	testing.expect(t, !ok3)
	// What one slice takes is gone for the next, padding included, so a
	// block holding two of something holds neither twice.
	first, rest, ok1 := take_slice(u32, block[:], 1)
	if !testing.expect(t, ok1) {
		return
	}
	testing.expect_value(t, len(first), 1)
	_, _, ok2 := take_slice(u32, rest, 2)
	testing.expect(t, !ok2)
	// Nor can it hold a count that is not a size at all.
	_, _, ok_max := take_slice(u32, block[:], max(int))
	testing.expect(t, !ok_max)
}

// ---- model/glyph/outline/path.rs ----

@(test)
port__model__glyph__outline__path__tests__transform_sink_moves_every_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Scale x by 2, shear y by x, and move by (10, 20).
	transform := font_types.matrix_from_elements([6]f32{2.0, 1.0, 0.0, 1.0, 10.0, 20.0})
	path: [dynamic]Path_Element
	defer delete(path)
	inner := dynamic_path_sink_make(&path)
	sink := path_transform_sink_make(&inner.path_sink, transform)
	path_sink_move_to(&sink.path_sink, 1.0, 2.0)
	path_sink_line_to(&sink.path_sink, 3.0, 4.0)
	path_sink_quad_to(&sink.path_sink, 1.0, 0.0, 0.0, 1.0)
	path_sink_curve_to(&sink.path_sink, 1.0, 1.0, 2.0, 2.0, 3.0, 3.0)
	path_sink_close(&sink.path_sink)
	testing.expect(t, sink.transform == transform)
	expected := [?]Path_Element {
		Path_Element_Move_To{x = 12.0, y = 23.0},
		Path_Element_Line_To{x = 16.0, y = 27.0},
		Path_Element_Quad_To{cx0 = 12.0, cy0 = 21.0, x = 10.0, y = 21.0},
		Path_Element_Curve_To{cx0 = 12.0, cy0 = 22.0, cx1 = 14.0, cy1 = 24.0, x = 16.0, y = 26.0},
		Path_Element_Close{},
	}
	testing.expect(t, slice.equal(path[:], expected[:]))
}

@(test)
port__model__glyph__outline__path__control_bounds_cover_every_control_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	sink := path_control_bounds_sink_make()
	_, has_bounds := sink.bounds.?
	testing.expect(t, !has_bounds)
	path_sink_move_to(&sink.path_sink, 1, 2)
	path_sink_quad_to(&sink.path_sink, -3, 5, 0, 0)
	path_sink_curve_to(&sink.path_sink, 7, -1, 2, 2, 1, 1)
	path_sink_close(&sink.path_sink)
	bounds, ok := sink.bounds.?
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, bounds == font_types.Bounding_Box(f32){x_min = -3, y_min = -1, x_max = 7, y_max = 5})

	null := path_null_sink_make()
	path_sink_move_to(&null.path_sink, 1, 2)
	path_sink_close(&null.path_sink)

	path: [dynamic]Path_Element
	defer delete(path)
	inner := dynamic_path_sink_make(&path)
	transform := path_transform_sink_make(&inner.path_sink, font_types.matrix_from_elements([6]f32{1, 0, 0, 1, 0, 0}))
	testing.expect(t, transform.sink == &inner.path_sink)
}

// ---- Instantiations through test types ----

// A fixed-size record of two u16, read through `FontRead` and positioned
// through `impl_font_read_at`.
@(private = "package")
Test_Pair :: struct {
	a: u16,
	b: u16,
}

// impl(ComputeSize)
@(private = "package")
test_pair_compute_size :: proc($T: typeid, _: struct{}) -> (size: int, err: Read_Error) where T == Test_Pair {
	return 2 * size_of(u16), nil
}

// impl(FontRead)
@(private = "package")
test_pair_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Test_Pair {
	a := font_data_read_at(data, u16, 0) or_return
	b := font_data_read_at(data, u16, 2) or_return
	return Test_Pair{a, b}, nil
}

// impl(FontReadAt)
@(private = "package")
test_pair_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Test_Pair {
	return impl_font_read_at(T, data, offset, args)
}

// A top-level table: the whole of its data.
@(private = "package")
Test_Table :: struct {
	data: Font_Data,
}

// impl(TopLevelTable)
@(private = "package")
test_table_tag :: proc($T: typeid) -> font_types.Tag where T == Test_Table {
	return font_types.Tag{'t', 'e', 's', 't'}
}

// impl(FontRead)
@(private = "package")
test_table_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Test_Table {
	return Test_Table{data}, nil
}

@(test)
port__array__computed_array_reads_each_item_at_its_position :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{0xFF, 0, 1, 0, 2, 0, 3, 0, 4, 0xEE}
	data := Font_Data{bytes}
	no_args: struct{}
	arr, err := computed_array_make(Test_Pair, data, Range(int){1, 9}, no_args)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, arr.len, 2)
	testing.expect(t, !computed_array_is_empty(&arr))
	second, second_err := computed_array_get(&arr, 1)
	testing.expect(t, second_err == nil && second == Test_Pair{3, 4})
	_, past_err := computed_array_get(&arr, 2)
	testing.expect(t, past_err != nil)
	it := computed_array_iter(&arr)
	n := 0
	for {
		item, item_err, ok := computed_array_iter_next(&it)
		if !ok {
			break
		}
		testing.expect(t, item_err == nil && item == Test_Pair{u16(2 * n + 1), u16(2 * n + 2)})
		n += 1
	}
	testing.expect_value(t, n, 2)
	_, bad_range := computed_array_make(Test_Pair, data, Range(int){4, 11}, no_args)
	testing.expect(t, bad_range != nil)

	cursor := font_data_cursor(data)
	cursor_advance(&cursor, u8)
	pair, pair_err := cursor_read_at_with_args(&cursor, Test_Pair, no_args)
	testing.expect(t, pair_err == nil && pair == Test_Pair{1, 2})
	rest, rest_err := cursor_read_computed_array(&cursor, Test_Pair, 1, no_args)
	testing.expect(t, rest_err == nil && rest.len == 1)
	pos, pos_err := cursor_position(&cursor)
	testing.expect(t, pos_err == nil && pos == 9)
	last, last_err := cursor_read(&cursor, u8)
	testing.expect(t, last_err == nil && last == 0xEE)
	testing.expect(t, cursor_is_empty(&cursor))
	_, empty_err := cursor_read(&cursor, u8)
	testing.expect(t, empty_err != nil)
}

@(test)
port__font_data__reads_check_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{0, 1, 0, 2, 0, 3}
	data := Font_Data{bytes}
	be, be_err := font_data_read_be_at(data, u16, 2)
	testing.expect(t, be_err == nil && font_types.big_endian_get(be) == 2)
	_, oob := font_data_read_at(data, u32, 4)
	testing.expect(t, oob != nil)
	array, array_err := font_data_read_array(data, font_types.Big_Endian(u16), Range(int){0, 6})
	testing.expect(t, array_err == nil && len(array) == 3)
	_, uneven := font_data_read_array(data, font_types.Big_Endian(u16), Range(int){0, 5})
	testing.expect(t, uneven != nil)
	ref, ref_err := font_data_read_ref_at(data, font_types.Big_Endian(u16), 4)
	testing.expect(t, ref_err == nil && font_types.big_endian_get(ref^) == 3)
	slice_u16, slice_err := font_data_read_with_args(data, []font_types.Big_Endian(u16), Range(int){2, 6}, u16(2))
	testing.expect(t, slice_err == nil && len(slice_u16) == 2)

	cursor := font_data_cursor(data)
	first, first_err := cursor_read_be(&cursor, u16)
	testing.expect(t, first_err == nil && font_types.big_endian_get(first) == 1)
	pairs, pairs_err := cursor_read_array(&cursor, font_types.Big_Endian(u16), 2)
	testing.expect(t, pairs_err == nil && len(pairs) == 2)
	testing.expect_value(t, cursor_remaining_bytes(&cursor), 0)
	_, has_rest := cursor_remaining(cursor)
	testing.expect(t, has_rest)
}

@(test)
port__offset_array__offsets_resolve_from_the_enclosing_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two u16 offsets (to 6 and null), then a table of two bytes.
	bytes := []u8{0, 6, 0, 0, 0xAA, 0xBB, 0xCC, 0xDD}
	data := Font_Data{bytes}
	offsets, err := font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), Range(int){0, 4})
	if !testing.expect(t, err == nil) {
		return
	}
	arr := array_of_offsets_make(Font_Data, offsets, data)
	testing.expect_value(t, array_of_offsets_len(&arr), 2)
	testing.expect(t, !array_of_offsets_is_empty(&arr))
	first, first_err := array_of_offsets_get(&arr, 0)
	testing.expect(t, first_err == nil && len(first.bytes) == 2)
	_, null_err := array_of_offsets_get(&arr, 1)
	_, is_null := null_err.(Read_Error_Null_Offset)
	testing.expect(t, is_null)
	_, index_err := array_of_offsets_get(&arr, 2)
	testing.expect(t, index_err == Read_Error(Read_Error_Invalid_Collection_Index(2)))
	it := array_of_offsets_iter(&arr)
	n := 0
	for {
		_, _, ok := array_of_offsets_iter_next(&it)
		if !ok {
			break
		}
		n += 1
	}
	testing.expect_value(t, n, 2)
	as_nullable := array_of_offsets_iter_as_nullable(&arr)
	somes := 0
	for {
		_, _, some, ok := array_of_offsets_iter_as_nullable_next(&as_nullable)
		if !ok {
			break
		}
		if some {
			somes += 1
		}
	}
	testing.expect_value(t, somes, 1)

	nullable, nullable_err := font_data_read_array(
		data,
		font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
		Range(int){0, 4},
	)
	if !testing.expect(t, nullable_err == nil) {
		return
	}
	nullable_arr := array_of_nullable_offsets_make(Font_Data, nullable, data)
	testing.expect_value(t, array_of_nullable_offsets_len(&nullable_arr), 2)
	testing.expect(t, !array_of_nullable_offsets_is_empty(&nullable_arr))
	_, second_err, second_some := array_of_nullable_offsets_get(&nullable_arr, 1)
	testing.expect(t, second_err == nil && !second_some)
	nullable_it := array_of_nullable_offsets_iter(&nullable_arr)
	present := 0
	for {
		_, _, some, ok := array_of_nullable_offsets_iter_next(&nullable_it)
		if !ok {
			break
		}
		if some {
			present += 1
		}
	}
	testing.expect_value(t, present, 1)
}

@(test)
port__table_provider__expect_table_reads_the_tagged_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data: [dynamic]u8
	defer delete(font_data)
	be_u32(&font_data, font_types.TT_SFNT_VERSION)
	be_u16(&font_data, 1)
	be_zeros(&font_data, 6)
	be_tag(&font_data, font_types.Tag{'t', 'e', 's', 't'})
	be_u32(&font_data, 0)
	be_u32(&font_data, 28)
	be_u32(&font_data, 3)
	append(&font_data, 1, 2, 3)
	font, err := font_ref_make(font_data[:])
	if !testing.expect(t, err == nil) {
		return
	}
	table, table_err := table_provider_expect_table(&font, Test_Table)
	testing.expect(t, table_err == nil && len(table.data.bytes) == 3)
	_, missing := table_provider_expect_data_for_tag(&font, font_types.Tag{'z', 'z', 'z', 'z'})
	testing.expect(t, missing == Read_Error(Read_Error_Table_Is_Missing(font_types.Tag{'z', 'z', 'z', 'z'})))
}

@(test)
port__mem__with_scratch_hands_the_result_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	Env :: struct {
		seen: int,
	}
	env := Env{}
	got := with_scratch(100, proc(block: []u8, env: ^Env) -> int {
			env.seen = len(block)
			return 42
		}, &env)
	testing.expect_value(t, got, 42)
	testing.expect_value(t, env.seen, 100)
}

// ---- Goldens (testdata/README.md) ----

// `Some(1)` or `None`, as the oracle writes it.
write_opt_u32 :: proc(b: ^strings.Builder, value: u32, ok: bool) {
	if ok {
		fmt.sbprintf(b, "Some(%d)", value)
	} else {
		strings.write_string(b, "None")
	}
}

// The summary of one parse of (a truncated copy of) a file.
write_summary :: proc(b: ^strings.Builder, data: []u8) {
	file, file_err := file_make(data)
	if file_err != nil {
		strings.write_string(b, "error ")
		read_error_format(b, file_err)
	} else {
		switch &f in file {
		case Font_Ref:
			strings.write_string(b, "font")
		case Collection:
			fmt.sbprintf(b, "collection %d", collection_len(&f))
		}
	}
	strings.write_string(b, " |")
	it := font_ref_fonts(data)
	for {
		font, err, ok := font_ref_fonts_next(&it)
		if !ok {
			break
		}
		if err != nil {
			strings.write_string(b, " err:")
			read_error_format(b, err)
			continue
		}
		records := table_directory_table_records(&font.table_directory)
		present := 0
		for r in records {
			if _, found := font_ref_table_data(&font, table_record_tag(r)); found {
				present += 1
			}
		}
		fmt.sbprintf(b, " ok:%d:%d", len(records), present)
	}
}

dump_line_summary :: proc(d: ^Golden_Dump, prefix: string, data: []u8) {
	strings.write_string(&d.text, prefix)
	write_summary(&d.text, data)
	strings.write_byte(&d.text, '\n')
}

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file %d", len(data))
	dump_line_summary(d, "file_ref ", data)
	collection, collection_err := collection_make(data)
	if collection_err == nil {
		golden_line(
			d,
			"collection len %d empty %s",
			collection_len(&collection),
			"true" if collection_is_empty(&collection) else "false",
		)
	} else {
		strings.write_string(&d.text, "collection error ")
		read_error_format(&d.text, collection_err)
		strings.write_byte(&d.text, '\n')
	}
	header, header_err := font_read_read(TTC_Header, Font_Data{data})
	if header_err == nil {
		v := ttc_header_version(&header)
		strings.write_string(&d.text, "ttc_header tag ")
		font_types.tag_format(&d.text, ttc_header_ttc_tag(&header))
		golden_line(d, " version %d.%d num_fonts %d", v.major, v.minor, ttc_header_num_fonts(&header))
		if ttc_header_ttc_tag(&header) == font_types.TTC_HEADER_TAG {
			strings.write_string(&d.text, "ttc_offsets [")
			for o, i in ttc_header_table_directory_offsets(&header) {
				if i > 0 {
					strings.write_string(&d.text, ", ")
				}
				fmt.sbprintf(&d.text, "%d", font_types.big_endian_get(o))
			}
			strings.write_string(&d.text, "]\n")
			strings.write_string(&d.text, "ttc_dsig ")
			write_opt_u32(&d.text, ttc_header_dsig_tag(&header))
			strings.write_byte(&d.text, ' ')
			write_opt_u32(&d.text, ttc_header_dsig_length(&header))
			strings.write_byte(&d.text, ' ')
			write_opt_u32(&d.text, ttc_header_dsig_offset(&header))
			strings.write_byte(&d.text, '\n')
		}
	} else {
		strings.write_string(&d.text, "ttc_header error ")
		read_error_format(&d.text, header_err)
		strings.write_byte(&d.text, '\n')
	}
	count := u32(count_fonts(data))
	golden_line(d, "fonts %d", count)
	// Truncation lengths: the start of the file, each member's directory,
	// and the bytes around each table's end; plus the whole file.
	cuts: [dynamic]int
	defer delete(cuts)
	for n in 0 ..= min(64, len(data)) {
		append(&cuts, n)
	}
	for idx in 0 ..= count {
		font, font_err := font_ref_from_index(data, idx)
		if font_err != nil {
			fmt.sbprintf(&d.text, "font %d error ", idx)
			read_error_format(&d.text, font_err)
			strings.write_byte(&d.text, '\n')
			continue
		}
		dir := &font.table_directory
		dir_start := int(uintptr(raw_data(table_directory_offset_data(dir).bytes)) - uintptr(raw_data(data)))
		range := table_directory_table_records_byte_range(dir)
		records := table_directory_table_records(dir)
		fmt.sbprintf(&d.text, "font %d ttc_index ", idx)
		write_opt_u32(&d.text, font_ref_ttc_index(&font))
		golden_line(
			d,
			" sfnt 0x%08X num_tables %d search_range %d entry_selector %d range_shift %d at %d records %d..%d %d",
			table_directory_sfnt_version(dir),
			table_directory_num_tables(dir),
			table_directory_search_range(dir),
			table_directory_entry_selector(dir),
			table_directory_range_shift(dir),
			dir_start,
			range.start,
			range.end,
			len(records),
		)
		dir_end := intrinsics.saturating_add(dir_start, range.end)
		for n in dir_start ..= min(dir_end, len(data)) {
			append(&cuts, n)
		}
		for rec in records {
			found, has := font_ref_table_data(&font, table_record_tag(rec))
			strings.write_string(&d.text, "table ")
			font_types.tag_format(&d.text, table_record_tag(rec))
			fmt.sbprintf(
				&d.text,
				" checksum 0x%08X offset %d length %d data ",
				table_record_checksum(rec),
				table_record_offset(rec),
				table_record_length(rec),
			)
			if has {
				golden_line(d, "%d sum 0x%08X", len(found.bytes), compute_checksum(found.bytes))
			} else {
				golden_line(d, "None sum None")
			}
			end := int(table_record_offset(rec)) + int(table_record_length(rec))
			for n in ([?]int{int(table_record_offset(rec)), usize_saturating_sub(end, 1), end}) {
				if n <= len(data) {
					append(&cuts, n)
				}
			}
		}
		missing, missing_err := table_provider_expect_data_for_tag(&font, font_types.Tag{'z', 'z', 'z', 'z'})
		if missing_err == nil {
			golden_line(d, "missing data %d", len(missing.bytes))
		} else {
			strings.write_string(&d.text, "missing error ")
			read_error_format(&d.text, missing_err)
			strings.write_byte(&d.text, '\n')
		}
	}
	append(&cuts, len(data))
	slice.sort(cuts[:])
	unique := slice.unique(cuts[:])
	for n in unique {
		dump_line_summary(d, fmt.tprintf("trunc %d ", n), data[:n])
	}
}

@(test)
port__lib__directories_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("lib/%s.directory.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
	}
}

@(test)
port__read__read_errors_display_as_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	read_errors := [?]Read_Error {
		Read_Error_Out_Of_Bounds{},
		Read_Error_Invalid_Format(-5),
		Read_Error_Invalid_Format(max(i64)),
		Read_Error_Invalid_Format(min(i64)),
		Read_Error_Invalid_Sfnt(0x0001_0000),
		Read_Error_Invalid_Sfnt(0xDEAD_BEEF),
		Read_Error_Invalid_Ttc(font_types.Tag{'t', 't', 'c', 'g'}),
		Read_Error_Invalid_Ttc(font_types.Tag{0, 1, 0xFF, ' '}),
		Read_Error_Invalid_Collection_Index(7),
		Read_Error_Invalid_Collection_Index(max(u32)),
		Read_Error_Invalid_Array_Len{},
		Read_Error_Validation_Error{},
		Read_Error_Null_Offset{},
		Read_Error_Table_Is_Missing(font_types.Tag{'h', 'e', 'a', 'd'}),
		Read_Error_Table_Is_Missing(font_types.Tag{'a', 0x7F, '{', '}'}),
		Read_Error_Malformed_Data("bad 'quote' and \\ backslash"),
	}
	for e in read_errors {
		strings.write_string(&d.text, "read_error ")
		read_error_format(&d.text, e)
		strings.write_string(&d.text, " | model ")
		error_format(&d.text, error_from_read_error(e))
		strings.write_byte(&d.text, '\n')
	}
	for e in ([?]Error{.Malformed, .Missing_Resource, .Invalid_Operation, .Limit_Exceeded, .Insufficient_Memory}) {
		strings.write_string(&d.text, "error ")
		error_format(&d.text, e)
		strings.write_byte(&d.text, '\n')
	}
	golden_expect(t, "lib/errors.txt", strings.to_string(d.text))
}
