#+test
#+private file
package mln_third_party_read_fonts

// The oracle synthesizes the VARC fonts of these tests,
// testdata/varc-01/synth-varc-*.ttf, and asserts what they hold: U+6868's glyph
// and its components 2, 5 and 7, the sparse regions 0, 2 and 38, the four
// variation data and their delta sets, the conditions of formats 1 to 5 and the
// two axis index lists (testdata/varc-01/README.md).

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

CJK_6868 :: "synth-varc-cjk.ttf"
CONDITIONALS :: "synth-varc-conditionals.ttf"

// The bytes of a file of testdata/varc-01/; free them with `delete`.
read_varc_testdata :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/varc-01/", name}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The font in `data` and its VARC table; fails the test when either does not
// read.
font_varc :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (font: Font_Ref, table: Varc, ok: bool) {
	err: Read_Error
	font, err = font_ref_make(data)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	table, err = table_provider_expect_table(&font, Varc)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	return font, table, true
}

// Every condition of the condition list; fails the test when one does not read.
// Returns temp memory.
varc_conditions :: proc(t: ^testing.T, self: ^Varc, loc := #caller_location) -> (conditions: []Condition) {
	conditions_list := make([dynamic]Condition, context.temp_allocator)
	list, err, ok := varc_condition_list(self)
	if !testing.expectf(t, ok, "A condition list is present", loc = loc) {
		return conditions_list[:]
	}
	if !testing.expectf(t, err == nil, "We could read the condition list", loc = loc) {
		return conditions_list[:]
	}
	array := condition_list_conditions(&list)
	it := array_of_offsets_iter(&array)
	i := 0
	for c, c_err in array_of_offsets_iter_next(&it) {
		if !testing.expectf(t, c_err == nil, "condition %d %s", i, error_text(c_err), loc = loc) {
			return conditions_list[:]
		}
		append(&conditions_list, c)
		i += 1
	}
	return conditions_list[:]
}

// The number of the table's axis index lists.
varc_axis_indices_count :: proc(self: ^Varc) -> (count: int, err: Read_Error) {
	axis_indices_list, list_err, ok := varc_axis_indices_list(self)
	if !ok {
		return 0, nil
	}
	if list_err != nil {
		return 0, list_err
	}
	return int(v2_index_count(&axis_indices_list)), nil
}

round6 :: proc(v: f32) -> f32 {
	return math.round(v * 1_000_000.0) / 1_000_000.0
}

coord :: font_types.f2_dot14_from_f32

assert_close :: proc(t: ^testing.T, actual: f32, expected: f32, loc := #caller_location) {
	diff := abs(actual - expected)
	testing.expectf(t, diff <= 1e-6, "expected %v, got %v, diff %v", expected, actual, diff, loc = loc)
}

// The table's offset and length; `ok` is false (and the test fails) when the
// font has no such table.
sfnt_table_range :: proc(
	t: ^testing.T,
	data: []u8,
	tag: [4]u8,
	loc := #caller_location,
) -> (
	offset: int,
	length: int,
	ok: bool,
) {
	font, err := font_ref_make(data)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	for rec in table_directory_table_records(&font.table_directory) {
		if table_record_tag(rec) == font_types.Tag(tag) {
			return int(table_record_offset(rec)), int(table_record_length(rec)), true
		}
	}
	tag := tag
	testing.expectf(t, false, "missing table %q", string(tag[:]), loc = loc)
	return
}

write_be_u32 :: proc(dst: []u8, value: u32) {
	copy(dst, []u8{u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)})
}

read_be_u32 :: proc(src: []u8) -> u32 {
	return u32(src[0]) << 24 | u32(src[1]) << 16 | u32(src[2]) << 8 | u32(src[3])
}

// The uint32var encoding of `value`, in temp memory.
encode_u32_var :: proc(value: u32) -> []u8 {
	if value < 0x80 {
		return slice_of({u8(value)})
	}
	if value < 0x4000 {
		return slice_of({0x80 | u8(value >> 8), u8(value)})
	}
	if value < 0x20_0000 {
		return slice_of({0xC0 | u8(value >> 16), u8(value >> 8), u8(value)})
	}
	if value < 0x1000_0000 {
		return slice_of({0xE0 | u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)})
	}
	return slice_of({0xF0, u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)})
}

// A temp-memory copy of `bytes`.
slice_of :: proc(bytes_: []u8) -> []u8 {
	out := make([]u8, len(bytes_), context.temp_allocator)
	copy(out, bytes_)
	return out
}

error_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

is_out_of_bounds :: proc(err: Read_Error) -> bool {
	_, ok := err.(Read_Error_Out_Of_Bounds)
	return ok
}

// The values a packed deltas iterator yields, in temp memory.
deltas_values :: proc(deltas: ^Packed_Deltas) -> []i32 {
	out := make([dynamic]i32, context.temp_allocator)
	it := packed_deltas_iter(deltas)
	for {
		v := delta_run_iter_next(&it) or_break
		append(&out, v)
	}
	return out[:]
}

// A transform's matrix, each element through `round6`.
rounded_elements :: proc(transform: Decomposed_Transform) -> [6]f32 {
	transform := transform
	m := font_types.matrix_map(decomposed_transform_matrix(&transform), round6)
	return font_types.matrix_elements(&m)
}

@(test)
port__tables__varc__tests__sparse_region_axis_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := [?]u8 {
		0,
		0,
		0,
		2,
		0,
		0,
		0,
		12,
		0,
		0,
		0,
		18,
		0,
		1,
		0,
		0,
		0,
		16,
		0,
		2,
		0,
		0,
		0,
		10,
		0,
		0,
		0,
		18,
		0,
		0,
		0,
		0,
		0x40,
		0,
		0x40,
		0,
		0,
		1,
		0xC0,
		0,
		0xC0,
		0,
		0,
		0,
	}
	list, err := font_read_read(Sparse_Variation_Region_List, Font_Data{data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	regions := sparse_variation_region_list_regions(&list)
	first, first_err := array_of_offsets_get(&regions, 0)
	second, second_err := array_of_offsets_get(&regions, 1)
	if !testing.expect_value(t, first_err, nil) || !testing.expect_value(t, second_err, nil) {
		return
	}
	testing.expect_value(t, sparse_variation_region_compute_scalar_f32(&first, {coord(0.5)}), 0.5)
	testing.expect_value(t, sparse_variation_region_compute_scalar_f32(&second, {coord(0.5), coord(-1.0)}), 0.5)
	axes := sparse_variation_region_axis_coordinates(&second)
	axis, axis_err := array_of_offsets_get(&axes, 1)
	if !testing.expect_value(t, axis_err, nil) {
		return
	}
	testing.expect_value(t, sparse_region_axis_coordinates_axis_index(&axis), 1)
}

@(test)
port__tables__varc__tests__sparse_region_count_uint32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := u32(0x10000)
	offset := 4 + count * 4
	bytes := make([dynamic]u8)
	defer delete(bytes)
	append(&bytes, u8(count >> 24), u8(count >> 16), u8(count >> 8), u8(count))
	for _ in 0 ..< count {
		append(&bytes, u8(offset >> 24), u8(offset >> 16), u8(offset >> 8), u8(offset))
	}
	append(&bytes, 0, 0)
	list, err := font_read_read(Sparse_Variation_Region_List, Font_Data{bytes[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, sparse_variation_region_list_region_count(&list), count)
	regions := sparse_variation_region_list_regions(&list)
	region, region_err := array_of_offsets_get(&regions, 0xFFFF)
	if !testing.expect_value(t, region_err, nil) {
		return
	}
	testing.expect_value(t, sparse_variation_region_region_axis_count(&region), 0)
}

@(test)
port__tables__varc__tests__invalid_sparse_axis_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := [?]u8{0, 1, 0xFF, 0xFF, 0xFF, 0xFF}
	region, err := font_read_read(Sparse_Variation_Region, Font_Data{data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, sparse_variation_region_compute_scalar_f32(&region, {coord(1.0)}), 0.0)
}

@(test)
port__tables__varc__tests__delta_set_index_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := [?]u8 {
		1,
		0,
		2,
		0,
		0,
		0,
		1,
		0,
		0,
		0,
		19,
		0xDE,
		0xAD,
		0xBE,
		0xEF,
		0xDE,
		0xAD,
		0xBE,
		0xEF,
		0,
		0,
		0,
		2,
		1,
		1,
		5,
		5,
		1,
		1,
		0xFE,
		0x80,
	}
	table, err := font_read_read(Multi_Item_Variation_Data, Font_Data{data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, u32(multi_item_variation_data_delta_sets_offset(&table)), 19)
	set0, set0_err := multi_item_variation_data_delta_set(&table, 0)
	if !testing.expect_value(t, set0_err, nil) {
		return
	}
	values := deltas_values(&set0)
	testing.expectf(t, slice_equal(values, []i32{1, -2, 0}), "%v != [1, -2, 0]", values)
	set1, set1_err := multi_item_variation_data_delta_set(&table, 1)
	if !testing.expect_value(t, set1_err, nil) {
		return
	}
	testing.expect_value(t, len(deltas_values(&set1)), 0)
}

slice_equal :: proc(a, b: []$T) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
port__tables__varc__tests__truncated_delta_set_index_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := [?]u8{1, 0, 1, 0, 0, 0, 0}
	table, err := font_read_read(Multi_Item_Variation_Data, Font_Data{data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect(t, multi_item_variation_data_delta_sets_offset(&table) == 0)
	_, sets_err := multi_item_variation_data_delta_sets(&table)
	_, is_null := sets_err.(Read_Error_Null_Offset)
	testing.expect(t, is_null)
}

@(test)
port__tables__varc__tests__read_cjk_0x6868 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(data)
	_, table, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}
	_, err := varc_coverage(&table) // should have coverage
	testing.expect_value(t, err, nil)
}

@(test)
port__tables__varc__tests__identify_all_conditional_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(data)
	_, table, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}

	// We should have all 5 condition types in order
	formats := make([dynamic]u16, context.temp_allocator)
	for &c in varc_conditions(t, &table) {
		append(&formats, condition_format(&c))
	}
	testing.expectf(t, slice_equal(formats[:], []u16{1, 2, 3, 4, 5}), "[1, 2, 3, 4, 5] != %v", formats)
}

// The first condition of the given format; `ok` is false when there is none.
find_condition :: proc(t: ^testing.T, table: ^Varc, format: u16) -> (found: Condition, ok: bool) {
	for &c in varc_conditions(t, table) {
		if condition_format(&c) == format {
			return c, true
		}
	}
	return
}

@(test)
port__tables__varc__tests__read_condition_format1_axis_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(data)
	_, table, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}
	found, _ := find_condition(t, &table, 1)
	condition, ok := found.(Condition_Format1)
	if !testing.expectf(t, ok, "No such item") {
		return
	}

	testing.expect_value(t, condition_format1_axis_index(&condition), 0)
	testing.expect_value(t, font_types.f2_dot14_to_f32(condition_format1_filter_range_min_value(&condition)), 0.5)
	testing.expect_value(t, font_types.f2_dot14_to_f32(condition_format1_filter_range_max_value(&condition)), 1.0)
}

@(test)
port__tables__varc__tests__read_condition_format2_variable_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(data)
	_, table, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}
	found, _ := find_condition(t, &table, 2)
	condition, ok := found.(Condition_Format2)
	if !testing.expectf(t, ok, "No such item") {
		return
	}

	testing.expect_value(t, condition_format2_default_value(&condition), 1)
	testing.expect_value(t, condition_format2_var_index(&condition), 2)
}

// The formats of a list of child conditions; fails the test when one does not
// read. Returns temp memory.
child_formats :: proc(t: ^testing.T, array: ^Array_Of_Offsets(Condition, font_types.Offset24, struct {})) -> []u16 {
	out := make([dynamic]u16, context.temp_allocator)
	it := array_of_offsets_iter(array)
	for {
		c, err := array_of_offsets_iter_next(&it) or_break
		testing.expect_value(t, err, nil)
		append(&out, condition_format(&c))
	}
	return out[:]
}

@(test)
port__tables__varc__tests__read_condition_format3_and :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(data)
	_, table, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}
	found, _ := find_condition(t, &table, 3)
	condition, ok := found.(Condition_Format3)
	if !testing.expectf(t, ok, "No such item") {
		return
	}

	// Should reference a format 1 and a format 2
	children := condition_format3_conditions(&condition)
	formats := child_formats(t, &children)
	testing.expectf(t, slice_equal(formats, []u16{1, 2}), "[1, 2] != %v", formats)
}

@(test)
port__tables__varc__tests__read_condition_format4_or :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(data)
	_, table, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}
	found, _ := find_condition(t, &table, 4)
	condition, ok := found.(Condition_Format4)
	if !testing.expectf(t, ok, "No such item") {
		return
	}

	// Should reference a format 1 and a format 2
	children := condition_format4_conditions(&condition)
	formats := child_formats(t, &children)
	testing.expectf(t, slice_equal(formats, []u16{1, 2}), "[1, 2] != %v", formats)
}

@(test)
port__tables__varc__tests__read_condition_format5_negate :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(data)
	_, table, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}
	found, _ := find_condition(t, &table, 5)
	condition, ok := found.(Condition_Format5)
	if !testing.expectf(t, ok, "No such item") {
		return
	}

	// Should reference a format 1
	child, err := condition_format5_condition(&condition)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, condition_format(&child), 1)
}

@(test)
port__tables__varc__tests__read_axis_indices_list :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(data)
	_, table, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}
	count, count_err := varc_axis_indices_count(&table)
	testing.expect_value(t, count_err, nil)
	testing.expect_value(t, count, 2)
	indices, err := varc_axis_indices(&table, 1)
	if !testing.expect_value(t, err, nil) {
		return
	}
	values := deltas_values(&indices)
	testing.expectf(t, slice_equal(values, []i32{2, 3, 4, 5, 6}), "[2, 3, 4, 5, 6] != %v", values)
}

@(test)
port__tables__varc__tests__compute_sparse_region_scalar_handles_boundaries_and_products :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(data)
	_, varc, varc_ok := font_varc(t, data)
	if !varc_ok {
		return
	}
	store, store_err, ok := varc_multi_var_store(&varc)
	if !testing.expect(t, ok) || !testing.expect_value(t, store_err, nil) {
		return
	}
	regions, regions_err := multi_item_variation_store_region_list(&store)
	if !testing.expect_value(t, regions_err, nil) {
		return
	}
	region_list := sparse_variation_region_list_regions(&regions)

	axis0_region, err0 := array_of_offsets_get(&region_list, 0)
	if !testing.expect_value(t, err0, nil) {
		return
	}
	assert_close(t, sparse_variation_region_compute_scalar_f32(&axis0_region, {coord(1.0)}), 1.0)
	assert_close(t, sparse_variation_region_compute_scalar_f32(&axis0_region, {coord(0.5)}), 0.5)
	assert_close(t, sparse_variation_region_compute_scalar_f32(&axis0_region, {font_types.F2_DOT14_ZERO}), 0.0)
	assert_close(t, sparse_variation_region_compute_scalar_f32(&axis0_region, {}), 0.0)
	assert_close(t, sparse_variation_region_compute_scalar_f32(&axis0_region, {coord(-0.25)}), 0.0)

	axis0_axis1_region, err2 := array_of_offsets_get(&region_list, 2)
	if !testing.expect_value(t, err2, nil) {
		return
	}
	assert_close(t, sparse_variation_region_compute_scalar_f32(&axis0_axis1_region, {coord(0.5), coord(0.25)}), 0.125)
}

@(test)
port__tables__varc__tests__axis_indices_offset_out_of_bounds_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(bytes)
	varc_offset, varc_len, range_ok := sfnt_table_range(t, bytes, {'V', 'A', 'R', 'C'})
	if !range_ok {
		return
	}
	// axis_indices_list_offset is the 5th u32 in the VARC header.
	axis_indices_offset := varc_offset + 16
	write_be_u32(bytes[axis_indices_offset:axis_indices_offset + 4], intrinsics.saturating_add(u32(varc_len), 8))

	_, table, varc_ok := font_varc(t, bytes)
	if !varc_ok {
		return
	}
	_, err := varc_axis_indices(&table, 0)
	testing.expect(t, is_out_of_bounds(err))
}

@(test)
port__tables__varc__tests__var_composite_glyphs_offset_out_of_bounds_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(bytes)
	varc_offset, varc_len, range_ok := sfnt_table_range(t, bytes, {'V', 'A', 'R', 'C'})
	if !range_ok {
		return
	}
	// var_composite_glyphs_offset is the 6th u32 in the VARC header.
	glyphs_offset := varc_offset + 20
	write_be_u32(bytes[glyphs_offset:glyphs_offset + 4], intrinsics.saturating_add(u32(varc_len), 8))

	_, table, varc_ok := font_varc(t, bytes)
	if !varc_ok {
		return
	}
	_, err := varc_glyph(&table, 0)
	testing.expect(t, is_out_of_bounds(err))
}

@(test)
port__tables__varc__tests__parse_component_with_missing_translate_data_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	// flags=HAVE_TRANSLATE_X, gid=1, missing FWORD payload.
	data := Font_Data{[]u8{0x10, 0x00, 0x01}}
	cursor := font_data_cursor(data)
	_, err := varc_component_parse(&table, &cursor)
	testing.expect(t, is_out_of_bounds(err))
}

@(test)
port__tables__varc__tests__parse_component_with_invalid_axis_indices_index_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	// flags=HAVE_AXES, gid=1, axis_indices_index=127 (out of range).
	data := Font_Data{[]u8{0x02, 0x00, 0x01, 0x7F}}
	cursor := font_data_cursor(data)
	_, err := varc_component_parse(&table, &cursor)
	testing.expect(t, is_out_of_bounds(err))
}

// Reads the byte that follows the parsed data, and checks it against the
// sentinel.
expect_sentinel :: proc(t: ^testing.T, cursor: ^Cursor, loc := #caller_location) {
	v, err := cursor_read(cursor, u8)
	testing.expect_value(t, err, nil, loc = loc)
	testing.expect_value(t, v, 0xAA, loc = loc)
}

@(test)
port__tables__varc__tests__parse_component_reserved_fields_are_consumed :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	// flags = HAVE_TRANSLATE_X plus two reserved bits.
	flags := u32(0x0001_8010)
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(flags))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, 0x00, 0x07) // translate_x = 7
	append(&bytes, ..encode_u32_var(1)) // reserved payload 1
	append(&bytes, ..encode_u32_var(2)) // reserved payload 2
	append(&bytes, 0xAA) // sentinel
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, component.transform.translate_x, 7.0)
	expect_sentinel(t, &cursor)
}

@(test)
port__tables__varc__tests__parse_component_reserved_fields_truncation_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	// flags = HAVE_TRANSLATE_X plus two reserved bits, but only one reserved payload follows.
	flags := u32(0x0001_8010)
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(flags))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, 0x00, 0x07) // translate_x
	append(&bytes, ..encode_u32_var(1)) // only one reserved payload
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	_, err := varc_component_parse(&table, &cursor)
	testing.expect(t, is_out_of_bounds(err))
}

@(test)
port__tables__varc__tests__parse_component_gid_is_24bit_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_GID_IS_24BIT)))
	append(&bytes, 0x12, 0x34, 0x56)
	append(&bytes, 0xAA) // sentinel
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, u32(component.gid), 0x12_34_56)
	expect_sentinel(t, &cursor)
}

@(test)
port__tables__varc__tests__parse_component_gid_is_24bit_truncation_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_GID_IS_24BIT)))
	append(&bytes, 0x12, 0x34) // truncated uint24
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	_, err := varc_component_parse(&table, &cursor)
	testing.expect(t, is_out_of_bounds(err))
}

@(test)
port__tables__varc__tests__parse_component_with_axes_zero_count_does_not_consume_axis_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	varc_offset, _, range_ok := sfnt_table_range(t, font_bytes, {'V', 'A', 'R', 'C'})
	if !range_ok {
		return
	}
	axis_indices_rel := int(read_be_u32(font_bytes[varc_offset + 16:varc_offset + 20]))
	axis_indices_abs := varc_offset + axis_indices_rel
	// Overwrite axis_indices_list with Index2 { count = 1, off_size = 1, offsets = [1, 1] }.
	// That single item is empty, so count_or_compute() must be zero.
	copy(font_bytes[axis_indices_abs:axis_indices_abs + 7], []u8{0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x01})
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	indices, indices_err := varc_axis_indices(&table, 0)
	if !testing.expect_value(t, indices_err, nil) {
		return
	}
	testing.expect_value(t, packed_deltas_count_or_compute(&indices), 0)

	// flags = HAVE_AXES | HAVE_TRANSLATE_X
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(0x12))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, ..encode_u32_var(0)) // axis_indices_index, count is zero
	append(&bytes, 0x00, 0x05) // translate_x
	append(&bytes, 0xAA) // sentinel
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, component.transform.translate_x, 5.0)
	expect_sentinel(t, &cursor)
}

@(test)
port__tables__varc__tests__parse_component_with_axes_nonzero_count_consumes_axis_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	indices, indices_err := varc_axis_indices(&table, 1)
	if !testing.expect_value(t, indices_err, nil) {
		return
	}
	testing.expect_value(t, packed_deltas_count_or_compute(&indices), 5)

	// flags = HAVE_AXES | HAVE_TRANSLATE_X
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(0x12))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, ..encode_u32_var(1)) // axis_indices_index, count is five
	append(&bytes, 0x04) // one I8 run, count = 5
	append(&bytes, 1, 2, 3, 4, 5) // packed axis values
	append(&bytes, 0x00, 0x09) // translate_x
	append(&bytes, 0xAA) // sentinel
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, component.transform.translate_x, 9.0)
	expect_sentinel(t, &cursor)
}

@(test)
port__tables__varc__tests__parse_component_scale_x_only_applies_to_scale_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_HAVE_SCALE_X)))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, 0x08, 0x00) // scale_x = 2.0 in F6Dot10
	append(&bytes, 0xAA) // sentinel
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, component.transform.scale_x, 2.0)
	testing.expect_value(t, component.transform.scale_y, 2.0)
	expect_sentinel(t, &cursor)
}

@(test)
port__tables__varc__tests__parse_component_scale_x_and_scale_y_are_independent :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	flags := u32(VARC_FLAGS_HAVE_SCALE_X) | u32(VARC_FLAGS_HAVE_SCALE_Y)
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(flags))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, 0x08, 0x00) // scale_x = 2.0
	append(&bytes, 0x0C, 0x00) // scale_y = 3.0
	append(&bytes, 0xAA) // sentinel
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, component.transform.scale_x, 2.0)
	testing.expect_value(t, component.transform.scale_y, 3.0)
	expect_sentinel(t, &cursor)
}

@(test)
port__tables__varc__tests__parse_component_multibyte_condition_and_var_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	flags :=
		u32(VARC_FLAGS_HAVE_CONDITION) |
		u32(VARC_FLAGS_AXIS_VALUES_HAVE_VARIATION) |
		u32(VARC_FLAGS_TRANSFORM_HAS_VARIATION) |
		u32(VARC_FLAGS_HAVE_TRANSLATE_X)
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(flags))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, ..encode_u32_var(0x2345)) // condition_index
	append(&bytes, ..encode_u32_var(0x0123)) // axis_values_var_index
	append(&bytes, ..encode_u32_var(0x0222)) // transform_var_index
	append(&bytes, 0x00, 0x07) // translate_x = 7
	append(&bytes, 0xAA) // sentinel
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, component.condition_index, Maybe(u32)(0x2345))
	testing.expect_value(t, component.axis_values_var_index, Maybe(u32)(0x0123))
	testing.expect_value(t, component.transform_var_index, Maybe(u32)(0x0222))
	testing.expect_value(t, component.transform.translate_x, 7.0)
	expect_sentinel(t, &cursor)
}

@(test)
port__tables__varc__tests__parse_component_truncated_multibyte_condition_index_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_HAVE_CONDITION)))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, 0x81) // truncated uint32var (needs one more byte)
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	_, err := varc_component_parse(&table, &cursor)
	testing.expect(t, is_out_of_bounds(err))
}

@(test)
port__tables__varc__tests__parse_component_axes_with_var_index_and_zero_axis_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	varc_offset, _, range_ok := sfnt_table_range(t, font_bytes, {'V', 'A', 'R', 'C'})
	if !range_ok {
		return
	}
	axis_indices_rel := int(read_be_u32(font_bytes[varc_offset + 16:varc_offset + 20]))
	axis_indices_abs := varc_offset + axis_indices_rel
	// One empty axis-indices entry at index 0.
	copy(font_bytes[axis_indices_abs:axis_indices_abs + 7], []u8{0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x01})
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}

	flags := u32(VARC_FLAGS_HAVE_AXES) | u32(VARC_FLAGS_AXIS_VALUES_HAVE_VARIATION) | u32(VARC_FLAGS_HAVE_TRANSLATE_X)
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(flags))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, ..encode_u32_var(0)) // axis_indices_index => zero-length axis list
	append(&bytes, ..encode_u32_var(0x0123)) // axis_values_var_index
	append(&bytes, 0x00, 0x06) // translate_x = 6
	append(&bytes, 0xAA) // sentinel
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, component.axis_indices_index, Maybe(u32)(0))
	testing.expect(t, varc_component_axis_values(&component) == nil)
	testing.expect_value(t, component.axis_values_var_index, Maybe(u32)(0x0123))
	testing.expect_value(t, component.transform.translate_x, 6.0)
	expect_sentinel(t, &cursor)
}

@(test)
port__tables__varc__tests__parse_component_axes_truncated_i16_payload_detected_on_fetch :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	indices, indices_err := varc_axis_indices(&table, 1)
	if !testing.expect_value(t, indices_err, nil) {
		return
	}
	testing.expect_value(t, packed_deltas_count_or_compute(&indices), 5)

	// flags = HAVE_AXES.
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_HAVE_AXES)))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, ..encode_u32_var(1)) // axis_indices_index => expects 5 values
	append(&bytes, 0x44) // I16 run, count = 5
	append(&bytes, 0x00, 0x01, 0x00, 0x02, 0x00, 0x03) // only 3 i16 values
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	out: [5]f32
	values := varc_component_axis_values(&component)
	if !testing.expect(t, values != nil) {
		return
	}
	fetcher := packed_deltas_fetcher(values)
	testing.expect(t, is_out_of_bounds(packed_delta_fetcher_add_to_f32_scaled(&fetcher, out[:], 1.0)))
}

@(test)
port__tables__varc__tests__parse_component_axes_truncated_i32_payload_detected_on_fetch :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	indices, indices_err := varc_axis_indices(&table, 1)
	if !testing.expect_value(t, indices_err, nil) {
		return
	}
	testing.expect_value(t, packed_deltas_count_or_compute(&indices), 5)

	// flags = HAVE_AXES.
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_HAVE_AXES)))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, ..encode_u32_var(1)) // axis_indices_index => expects 5 values
	append(&bytes, 0xC4) // I32 run, count = 5
	append(
		&bytes,
		0x00,
		0x00,
		0x00,
		0x01, // only 1 i32 value
		0x00,
		0x00,
		0x00,
		0x02,
	)
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	component, err := varc_component_parse(&table, &cursor)
	if !testing.expect_value(t, err, nil) {
		return
	}
	out: [5]f32
	values := varc_component_axis_values(&component)
	if !testing.expect(t, values != nil) {
		return
	}
	fetcher := packed_deltas_fetcher(values)
	testing.expect(t, is_out_of_bounds(packed_delta_fetcher_add_to_f32_scaled(&fetcher, out[:], 1.0)))
}

@(test)
port__tables__varc__tests__parse_component_axes_payload_overshoot_causes_following_field_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	indices, indices_err := varc_axis_indices(&table, 1)
	if !testing.expect_value(t, indices_err, nil) {
		return
	}
	testing.expect_value(t, packed_deltas_count_or_compute(&indices), 5)

	// flags = HAVE_AXES | HAVE_TRANSLATE_X.
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_HAVE_AXES) | u32(VARC_FLAGS_HAVE_TRANSLATE_X)))
	append(&bytes, 0x00, 0x01) // gid
	append(&bytes, ..encode_u32_var(1)) // axis_indices_index => expects 5 values
	append(&bytes, 0x44) // I16 run, count = 5 (needs 10 bytes)
	append(&bytes, 0x00, 0x01, 0x00, 0x02) // too short
	append(&bytes, 0x00, 0x09) // intended translate_x (should be unreachable)
	data := Font_Data{bytes[:]}
	cursor := font_data_cursor(data)

	_, err := varc_component_parse(&table, &cursor)
	testing.expect(t, is_out_of_bounds(err))
}

@(test)
port__tables__varc__tests__generated_condition_varints_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	state := u32(0x1234_5678)
	for _ in 0 ..< 256 {
		// xorshift32
		state ~= state << 13
		state ~= state >> 17
		state ~= state << 5
		value := state

		bytes := make([dynamic]u8, context.temp_allocator)
		append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_HAVE_CONDITION)))
		append(&bytes, 0x00, 0x01) // gid
		append(&bytes, ..encode_u32_var(value))
		append(&bytes, 0xAA) // sentinel
		data := Font_Data{bytes[:]}
		cursor := font_data_cursor(data)

		component, err := varc_component_parse(&table, &cursor)
		if !testing.expect_value(t, err, nil) {
			return
		}
		testing.expect_value(t, component.condition_index, Maybe(u32)(value))
		expect_sentinel(t, &cursor)
	}
}

@(test)
port__tables__varc__tests__generated_axis_values_single_run_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CONDITIONALS)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	indices, indices_err := varc_axis_indices(&table, 1)
	if !testing.expect_value(t, indices_err, nil) {
		return
	}
	testing.expect_value(t, packed_deltas_count_or_compute(&indices), 5)

	state := u32(0xA5A5_5A5A)
	for _ in 0 ..< 128 {
		// xorshift32
		state ~= state << 13
		state ~= state >> 17
		state ~= state << 5
		run_kind := state & 3

		payload := make([dynamic]u8, context.temp_allocator)
		expected: [5]f32
		switch run_kind {
		case 0:
			// I8, count = 5
			append(&payload, 0x04)
			for &out in expected {
				state = state * 1664525 + 1013904223
				v := i8(u8(state >> 24)) % 64
				append(&payload, u8(v))
				out = f32(v)
			}
		case 1:
			// I16, count = 5
			append(&payload, 0x44)
			for &out in expected {
				state = state * 1664525 + 1013904223
				v := i16(u16(state >> 16)) % 2048
				append(&payload, u8(u16(v) >> 8), u8(u16(v)))
				out = f32(v)
			}
		case 2:
			// I32, count = 5
			append(&payload, 0xC4)
			for &out in expected {
				state = state * 1664525 + 1013904223
				v := i32(state) % 1_000_000
				append(&payload, u8(u32(v) >> 24), u8(u32(v) >> 16), u8(u32(v) >> 8), u8(u32(v)))
				out = f32(v)
			}
		case:
			// Zero, count = 5
			append(&payload, 0x84)
		}

		bytes := make([dynamic]u8, context.temp_allocator)
		append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_HAVE_AXES) | u32(VARC_FLAGS_HAVE_TRANSLATE_X)))
		append(&bytes, 0x00, 0x01) // gid
		append(&bytes, ..encode_u32_var(1)) // axis_indices_index => 5 values
		append(&bytes, ..payload[:])
		append(&bytes, 0x00, 0x07) // translate_x
		append(&bytes, 0xAA) // sentinel

		data := Font_Data{bytes[:]}
		cursor := font_data_cursor(data)
		component, err := varc_component_parse(&table, &cursor)
		if !testing.expect_value(t, err, nil) {
			return
		}
		out: [5]f32
		values := varc_component_axis_values(&component)
		if !testing.expect(t, values != nil) {
			return
		}
		fetcher := packed_deltas_fetcher(values)
		if !testing.expect_value(t, packed_delta_fetcher_add_to_f32_scaled(&fetcher, out[:], 1.0), nil) {
			return
		}
		testing.expect_value(t, out, expected)
		testing.expect_value(t, component.transform.translate_x, 7.0)
		expect_sentinel(t, &cursor)
	}
}

@(test)
port__tables__varc__tests__parse_component_truncated_condition_varint_boundaries_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	values := [?]u32{0x80, 0x4000, 0x20_0000, 0x1000_0000}

	for value in values {
		encoded := encode_u32_var(value)
		testing.expect(t, len(encoded) > 1)
		truncated := encoded[:len(encoded) - 1]

		bytes := make([dynamic]u8, context.temp_allocator)
		append(&bytes, ..encode_u32_var(u32(VARC_FLAGS_HAVE_CONDITION)))
		append(&bytes, 0x00, 0x01) // gid
		append(&bytes, ..truncated)
		data := Font_Data{bytes[:]}
		cursor := font_data_cursor(data)

		_, err := varc_component_parse(&table, &cursor)
		testing.expect(t, is_out_of_bounds(err))
	}
}

@(test)
port__tables__varc__tests__read_glyph_6868 :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	font, font_err := font_ref_make(font_bytes)
	if !testing.expect_value(t, font_err, nil) {
		return
	}
	cmap, cmap_err := table_provider_expect_table(&font, Cmap)
	if !testing.expect_value(t, cmap_err, nil) {
		return
	}
	gid, gid_ok := cmap_map_codepoint(&cmap, 0x6868)
	if !testing.expect(t, gid_ok) {
		return
	}
	table, table_err := table_provider_expect_table(&font, Varc)
	if !testing.expect_value(t, table_err, nil) {
		return
	}
	coverage, coverage_err := varc_coverage(&table)
	if !testing.expect_value(t, coverage_err, nil) {
		return
	}
	idx, idx_ok := coverage_table_get(&coverage, gid)
	if !testing.expect(t, idx_ok) {
		return
	}

	glyph, glyph_err := varc_glyph(&table, int(idx))
	if !testing.expect_value(t, glyph_err, nil) {
		return
	}
	gids := make([dynamic]font_types.Glyph_Id, context.temp_allocator)
	it := varc_glyph_components(&glyph)
	for c, err in varc_component_iter_next(&it) {
		if !testing.expect_value(t, err, nil) {
			return
		}
		append(&gids, c.gid)
	}
	expected := []font_types.Glyph_Id {
		font_types.Glyph_Id(font_types.Glyph_Id16(2)),
		font_types.Glyph_Id(font_types.Glyph_Id16(5)),
		font_types.Glyph_Id(font_types.Glyph_Id16(7)),
	}
	testing.expectf(t, slice_equal(expected, gids[:]), "%v != %v", expected, gids)
}

// Expected created using the Python DecomposedTransform
@(test)
port__tables__varc__tests__decomposed_scale_to_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	scale_x := f32(2.0)
	scale_y := f32(3.0)
	transform := DECOMPOSED_TRANSFORM_DEFAULT
	transform.scale_x = scale_x
	transform.scale_y = scale_y
	testing.expect_value(t, [6]f32{scale_x, 0.0, 0.0, scale_y, 0.0, 0.0}, rounded_elements(transform))
}

// Expected created using the Python DecomposedTransform
@(test)
port__tables__varc__tests__decomposed_rotate_to_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := DECOMPOSED_TRANSFORM_DEFAULT
	// Rotation is in multiples of Pi (90 degrees = 0.5 * Pi).
	transform.rotation = 0.5
	testing.expect_value(t, [6]f32{0.0, 1.0, -1.0, 0.0, 0.0, 0.0}, rounded_elements(transform))
}

// Expected created using the Python DecomposedTransform
@(test)
port__tables__varc__tests__decomposed_skew_to_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Skew is in multiples of Pi.
	skew_x := f32(1.0) / 6.0 // 30 degrees
	skew_y := f32(-1.0) / 3.0 // -60 degrees
	PI :: f32(math.PI)
	transform := DECOMPOSED_TRANSFORM_DEFAULT
	transform.skew_x = skew_x
	transform.skew_y = skew_y
	testing.expect_value(
		t,
		[6]f32{1.0, round6(support.tan(skew_y * PI)), round6(support.tan(-skew_x * PI)), 1.0, 0.0, 0.0},
		rounded_elements(transform),
	)
}

// Expected created using the Python DecomposedTransform
@(test)
port__tables__varc__tests__decomposed_scale_rotate_to_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	scale_x := f32(2.0)
	scale_y := f32(3.0)
	transform := DECOMPOSED_TRANSFORM_DEFAULT
	transform.scale_x = scale_x
	transform.scale_y = scale_y
	// 90 degrees = 0.5 * Pi.
	transform.rotation = 0.5
	testing.expect_value(t, [6]f32{0.0, scale_x, -scale_y, 0.0, 0.0, 0.0}, rounded_elements(transform))
}

// Expected created using the Python DecomposedTransform
@(test)
port__tables__varc__tests__decomposed_scale_rotate_translate_to_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := DECOMPOSED_TRANSFORM_DEFAULT
	transform.scale_x = 2.0
	// 90 degrees = 0.5 * Pi.
	transform.rotation = 0.5
	transform.translate_x = 10.0
	transform.translate_y = 20.0
	testing.expect_value(t, [6]f32{0.0, 2.0, -1.0, 0.0, 10.0, 20.0}, rounded_elements(transform))
}

// Expected created using the Python DecomposedTransform
@(test)
port__tables__varc__tests__decomposed_scale_skew_translate_to_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := DECOMPOSED_TRANSFORM_DEFAULT
	transform.scale_x = 2.0
	transform.scale_y = 3.0
	// Angles are in multiples of Pi.
	transform.rotation = f32(1.0) / 6.0 // 30 degrees
	transform.skew_x = f32(1.0) / 6.0 // 30 degrees
	transform.skew_y = f32(1.0) / 3.0 // 60 degrees
	transform.translate_x = 10.0
	transform.translate_y = 20.0
	testing.expect_value(t, [6]f32{-0.866026, 5.5, -2.5, 2.020726, 10.0, 20.0}, rounded_elements(transform))
}

// Expected created using the Python DecomposedTransform
@(test)
port__tables__varc__tests__decomposed_rotate_around_to_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := DECOMPOSED_TRANSFORM_DEFAULT
	transform.scale_x = 2.0
	// 30 degrees = 1/6 * Pi.
	transform.rotation = f32(1.0) / 6.0
	transform.translate_x = 10.0
	transform.translate_y = 20.0
	transform.center_x = 1.0
	transform.center_y = 2.0
	testing.expect_value(t, [6]f32{1.732051, 1.0, -0.5, 0.866025, 10.267949, 19.267949}, rounded_elements(transform))
}

Region_Axis :: struct {
	axis_index: u16,
	start:      f32,
	peak:       f32,
	end:        f32,
}

@(test)
port__tables__varc__tests__read_multivar_store_region_list :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	varstore, store_err, ok := varc_multi_var_store(&table)
	if !testing.expect(t, ok) || !testing.expect_value(t, store_err, nil) {
		return
	}
	region_list, list_err := multi_item_variation_store_region_list(&varstore)
	if !testing.expect_value(t, list_err, nil) {
		return
	}
	regions := sparse_variation_region_list_regions(&region_list)

	sparse_regions := make([dynamic][]Region_Axis, context.temp_allocator)
	it := array_of_offsets_iter(&regions)
	for {
		r, r_err := array_of_offsets_iter_next(&it) or_break
		if !testing.expect_value(t, r_err, nil) {
			return
		}
		axes := make([dynamic]Region_Axis, context.temp_allocator)
		coordinates := sparse_variation_region_axis_coordinates(&r)
		axis_it := array_of_offsets_iter(&coordinates)
		for {
			a, a_err := array_of_offsets_iter_next(&axis_it) or_break
			if !testing.expect_value(t, a_err, nil) {
				return
			}
			append(
				&axes,
				Region_Axis {
					sparse_region_axis_coordinates_axis_index(&a),
					font_types.f2_dot14_to_f32(sparse_region_axis_coordinates_start(&a)),
					font_types.f2_dot14_to_f32(sparse_region_axis_coordinates_peak(&a)),
					font_types.f2_dot14_to_f32(sparse_region_axis_coordinates_end(&a)),
				},
			)
		}
		append(&sparse_regions, axes[:])
	}

	// Check a sampling of the regions
	expected := [3][]Region_Axis {
		{{0, 0.0, 1.0, 1.0}},
		{{0, 0.0, 1.0, 1.0}, {1, 0.0, 1.0, 1.0}},
		{{6, -1.0, -1.0, 0.0}},
	}
	samples := [3]int{0, 2, 38}
	for i, k in samples {
		if !testing.expect(t, i < len(sparse_regions)) {
			return
		}
		testing.expectf(t, slice_equal(expected[k], sparse_regions[i]), "%v != %v", expected[k], sparse_regions[i])
	}
}

@(test)
port__tables__varc__tests__read_multivar_store_delta_sets :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes, read_ok := read_varc_testdata(t, CJK_6868)
	if !read_ok {
		return
	}
	defer delete(font_bytes)
	_, table, varc_ok := font_varc(t, font_bytes)
	if !varc_ok {
		return
	}
	varstore, store_err, ok := varc_multi_var_store(&table)
	if !testing.expect(t, ok) || !testing.expect_value(t, store_err, nil) {
		return
	}
	Counts :: struct {
		region_index_count: u16,
		delta_sets:         u32,
	}
	counts := make([dynamic]Counts, context.temp_allocator)
	data := multi_item_variation_store_variation_data(&varstore)
	it := array_of_offsets_iter(&data)
	for {
		d, d_err := array_of_offsets_iter_next(&it) or_break
		if !testing.expect_value(t, d_err, nil) {
			return
		}
		sets, sets_err := multi_item_variation_data_delta_sets(&d)
		if !testing.expect_value(t, sets_err, nil) {
			return
		}
		append(&counts, Counts{multi_item_variation_data_region_index_count(&d), v2_index_count(&sets)})
	}
	expected := []Counts{{3, 6}, {33, 6}, {10, 5}, {25, 8}}
	testing.expectf(t, slice_equal(expected, counts[:]), "%v != %v", expected, counts)

	first, first_err := array_of_offsets_get(&data, 0)
	if !testing.expect_value(t, first_err, nil) {
		return
	}
	set, set_err := multi_item_variation_data_delta_set(&first, 5)
	if !testing.expect_value(t, set_err, nil) {
		return
	}
	values := deltas_values(&set)
	testing.expectf(t, slice_equal([]i32{-1, 33, 0, 0, 0, 0}, values), "[-1, 33, 0, 0, 0, 0] != %v", values)
}

// ---- golden tests (testdata/varc-01/README.md) ----

// Components dumped per glyph, at most.
MAX_COMPONENTS :: 64
// Items dumped per Index2 or offset array, at most.
MAX_ITEMS :: 64

// The synthesized fonts, in the order the oracle writes them.
synth_fonts := [?]string {
	"synth-varc-cjk.ttf",
	"synth-varc-conditionals.ttf",
	"synth-varc-edges.ttf",
	"synth-varc-empty.ttf",
	"synth-varc-null.ttf",
}

opt_u32 :: proc(v: Maybe(u32)) -> string {
	if x, ok := v.?; ok {
		return fmt.tprintf("Some(%d)", x)
	}
	return "None"
}

range_text :: proc(r: Range(int)) -> string {
	return fmt.tprintf("%d..%d", r.start, r.end)
}

int_list :: proc(values: []$T) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for v, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", v)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// Floats as their bits, but every NaN as `NaN`: its sign and payload depend on
// how the compiler orders the arithmetic.
f32_list :: proc(values: []f32) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for v, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		if math.is_nan(v) {
			strings.write_string(&b, "NaN")
		} else {
			golden_f32(&b, v)
		}
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

f64_list :: proc(values: []f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for v, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		if math.is_nan(v) {
			strings.write_string(&b, "NaN")
		} else {
			golden_f64(&b, v)
		}
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

err_text :: proc(err: Read_Error) -> string {
	return fmt.tprintf("Err(%s)", error_text(err))
}

// Values each axis takes in the grid, as F2Dot14 bits.
grid_values := [9]i16{-16384, -8192, -1, 1, 4096, 8192, 12288, 16383, 16384}

// The oracle's `coords_grid`, in temp memory.
coords_grid :: proc() -> [][]font_types.F2_Dot14 {
	n :: 7
	out := make([dynamic][]font_types.F2_Dot14, context.temp_allocator)
	append(&out, []font_types.F2_Dot14{})
	append(&out, make([]font_types.F2_Dot14, n, context.temp_allocator))
	for axis in 0 ..< n {
		for v in grid_values {
			c := make([]font_types.F2_Dot14, n, context.temp_allocator)
			c[axis] = font_types.F2_Dot14(v)
			append(&out, c)
		}
	}
	for v in ([?]i16{8192, -8192}) {
		c := make([]font_types.F2_Dot14, n, context.temp_allocator)
		for &x in c {
			x = font_types.F2_Dot14(v)
		}
		append(&out, c)
	}
	mixed := make([]font_types.F2_Dot14, n, context.temp_allocator)
	for v, i in ([?]i16{8192, 4096, -8192, 16384, -16384, 12288, -12288}) {
		mixed[i] = font_types.F2_Dot14(v)
	}
	append(&out, mixed)
	return out[:]
}

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	file, file_err := file_make(data)
	if file_err != nil {
		golden_line(d, "file %s", err_text(file_err))
		return
	}
	it := file_fonts(&file)
	i := 0
	for {
		font, err := file_fonts_next(&it) or_break
		if err != nil {
			golden_line(d, "font %d %s", i, err_text(err))
		} else {
			golden_line(d, "font %d", i)
			varc, varc_err := table_provider_expect_table(&font, Varc)
			if varc_err != nil {
				golden_line(d, "varc %s", err_text(varc_err))
			} else {
				dump_varc(d, &varc)
			}
		}
		i += 1
	}
}

dump_cuts :: proc(d: ^Golden_Dump, data: []u8) {
	font, font_err := font_ref_make(data)
	if font_err != nil {
		return
	}
	table, ok := font_ref_table_data(&font, VARC_TAG)
	if !ok {
		return
	}
	bytes := table.bytes
	n := len(bytes)
	cuts := [?]int{0, 1, 12, 23, 24, 25, 40, n / 4, n / 3, n / 2, n * 2 / 3, n * 3 / 4, max(n - 9, 0), max(n - 1, 0)}
	for cut in cuts {
		if cut > n {
			continue
		}
		golden_line(d, "cut %d", cut)
		varc, err := font_read_read(Varc, Font_Data{bytes[:cut]})
		if err != nil {
			golden_line(d, "varc %s", err_text(err))
		} else {
			dump_varc(d, &varc)
		}
	}
}

dump_varc :: proc(d: ^Golden_Dump, varc: ^Varc) {
	version := varc_version(varc)
	golden_line(
		d,
		"varc version %d.%d min_byte_range %s",
		version.major,
		version.minor,
		range_text(varc_min_byte_range(varc)),
	)
	golden_line(
		d,
		"offsets coverage=%d multi_var_store=%d condition_list=%d axis_indices_list=%d var_composite_glyphs=%d",
		u32(varc_coverage_offset(varc)),
		u32(varc_multi_var_store_offset(varc).offset),
		u32(varc_condition_list_offset(varc).offset),
		u32(varc_axis_indices_list_offset(varc).offset),
		u32(varc_var_composite_glyphs_offset(varc)),
	)
	if coverage, err := varc_coverage(varc); err != nil {
		golden_line(d, "coverage %s", err_text(err))
	} else {
		gids := make([dynamic]u32, context.temp_allocator)
		it := coverage_table_iter(&coverage)
		for len(gids) < MAX_ITEMS {
			g := coverage_table_iter_next(&it) or_break
			append(&gids, u32(g))
		}
		golden_line(d, "coverage %s", int_list(gids[:]))
	}
	if list, err, ok := varc_condition_list(varc); !ok {
		golden_line(d, "condition_list None")
	} else if err != nil {
		golden_line(d, "condition_list %s", err_text(err))
	} else {
		dump_condition_list(d, &list)
	}
	axis_count := 0
	if index, err, ok := varc_axis_indices_list(varc); !ok {
		golden_line(d, "axis_indices_list None")
	} else if err != nil {
		golden_line(d, "axis_indices_list %s", err_text(err))
	} else {
		golden_line(d, "axis_indices_list count=%d", v2_index_count(&index))
		axis_count = min(int(v2_index_count(&index)), MAX_ITEMS)
	}
	for i in 0 ..= axis_count {
		if deltas, err := varc_axis_indices(varc, i); err != nil {
			golden_line(d, "axis_indices %d %s", i, err_text(err))
		} else {
			golden_line(d, "axis_indices %d %s", i, deltas_text(&deltas))
		}
	}
	if store, err, ok := varc_multi_var_store(varc); !ok {
		golden_line(d, "multi_var_store None")
	} else if err != nil {
		golden_line(d, "multi_var_store %s", err_text(err))
	} else {
		dump_store(d, &store)
	}
	glyph_count := 0
	if index, err := varc_var_composite_glyphs(varc); err != nil {
		golden_line(d, "var_composite_glyphs %s", err_text(err))
	} else {
		golden_line(d, "var_composite_glyphs count=%d", v2_index_count(&index))
		glyph_count = min(int(v2_index_count(&index)), MAX_ITEMS)
	}
	for i in 0 ..= glyph_count {
		glyph, err := varc_glyph(varc, i)
		if err != nil {
			golden_line(d, "glyph %d %s", i, err_text(err))
			continue
		}
		golden_line(d, "glyph %d", i)
		it := varc_glyph_components(&glyph)
		for k in 0 ..< MAX_COMPONENTS {
			c, c_err := varc_component_iter_next(&it) or_break
			if c_err != nil {
				golden_line(d, "  component %d %s", k, err_text(c_err))
			} else {
				dump_component(d, k, &c)
			}
		}
	}
}

// Packed deltas: `count_or_compute` and the values its iterator yields.
deltas_text :: proc(deltas: ^Packed_Deltas) -> string {
	values := make([dynamic]i32, context.temp_allocator)
	it := packed_deltas_iter(deltas)
	for len(values) < 256 {
		v := delta_run_iter_next(&it) or_break
		append(&values, v)
	}
	return fmt.tprintf("count=%d %s", packed_deltas_count_or_compute(deltas), int_list(values[:]))
}

dump_condition_list :: proc(d: ^Golden_Dump, list: ^Condition_List) {
	golden_line(
		d,
		"condition_list count=%d min_byte_range %s",
		condition_list_condition_count(list),
		range_text(condition_list_min_byte_range(list)),
	)
	conditions := condition_list_conditions(list)
	for i in 0 ..= min(array_of_offsets_len(&conditions), MAX_ITEMS) {
		if c, err := array_of_offsets_get(&conditions, i); err != nil {
			golden_line(d, "  condition %d %s", i, err_text(err))
		} else {
			golden_line(d, "  condition %d %s", i, condition_text(&c, 3))
		}
	}
}

// A condition: its format and fields, and its children down to `depth`.
condition_text :: proc(c_: ^Condition, depth: u32) -> string {
	switch &c_ in c_ {
	case Condition_Format1:
		return fmt.tprintf(
			"format=1 axis=%d min=%d max=%d",
			condition_format1_axis_index(&c_),
			i16(condition_format1_filter_range_min_value(&c_)),
			i16(condition_format1_filter_range_max_value(&c_)),
		)
	case Condition_Format2:
		return fmt.tprintf(
			"format=2 default=%d var_index=%d",
			condition_format2_default_value(&c_),
			condition_format2_var_index(&c_),
		)
	case Condition_Format3:
		children := condition_format3_conditions(&c_)
		return fmt.tprintf(
			"format=3 count=%d %s",
			condition_format3_condition_count(&c_),
			children_text(&children, depth),
		)
	case Condition_Format4:
		children := condition_format4_conditions(&c_)
		return fmt.tprintf(
			"format=4 count=%d %s",
			condition_format4_condition_count(&c_),
			children_text(&children, depth),
		)
	case Condition_Format5:
		child, err := condition_format5_condition(&c_)
		return fmt.tprintf("format=5 %s", child_list_text({child}, {err}, depth))
	}
	return ""
}

children_text :: proc(children: ^Array_Of_Offsets(Condition, font_types.Offset24, struct {}), depth: u32) -> string {
	values := make([dynamic]Condition, context.temp_allocator)
	errs := make([dynamic]Read_Error, context.temp_allocator)
	it := array_of_offsets_iter(children)
	for len(values) < MAX_ITEMS {
		c, err := array_of_offsets_iter_next(&it) or_break
		append(&values, c)
		append(&errs, err)
	}
	return child_list_text(values[:], errs[:], depth)
}

child_list_text :: proc(children: []Condition, errs: []Read_Error, depth: u32) -> string {
	if depth == 0 {
		return "[...]"
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for &c, i in children {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		if errs[i] != nil {
			strings.write_string(&b, err_text(errs[i]))
		} else {
			fmt.sbprintf(&b, "(%s)", condition_text(&c, depth - 1))
		}
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

dump_store :: proc(d: ^Golden_Dump, store: ^Multi_Item_Variation_Store) {
	golden_line(
		d,
		"multi_var_store format=%d region_list_offset=%d variation_data_count=%d min_byte_range %s",
		multi_item_variation_store_format(store),
		u32(multi_item_variation_store_region_list_offset(store)),
		multi_item_variation_store_variation_data_count(store),
		range_text(multi_item_variation_store_min_byte_range(store)),
	)
	if list, err := multi_item_variation_store_region_list(store); err != nil {
		golden_line(d, "  region_list %s", err_text(err))
	} else {
		dump_region_list(d, &list)
	}
	data := multi_item_variation_store_variation_data(store)
	for i in 0 ..= min(array_of_offsets_len(&data), MAX_ITEMS) {
		if v, err := array_of_offsets_get(&data, i); err != nil {
			golden_line(d, "  variation_data %d %s", i, err_text(err))
		} else {
			dump_variation_data(d, i, &v)
		}
	}
}

dump_region_list :: proc(d: ^Golden_Dump, list: ^Sparse_Variation_Region_List) {
	golden_line(
		d,
		"  region_list count=%d min_byte_range %s",
		sparse_variation_region_list_region_count(list),
		range_text(sparse_variation_region_list_min_byte_range(list)),
	)
	grid := coords_grid()
	regions := sparse_variation_region_list_regions(list)
	for i in 0 ..= min(array_of_offsets_len(&regions), MAX_ITEMS) {
		if region, err := array_of_offsets_get(&regions, i); err != nil {
			golden_line(d, "    region %d %s", i, err_text(err))
		} else {
			dump_region(d, i, &region, grid)
		}
	}
}

dump_region :: proc(d: ^Golden_Dump, i: int, region: ^Sparse_Variation_Region, grid: [][]font_types.F2_Dot14) {
	b := strings.builder_make(context.temp_allocator)
	coordinates := sparse_variation_region_axis_coordinates(region)
	it := array_of_offsets_iter(&coordinates)
	for k in 0 ..< MAX_ITEMS {
		a, err := array_of_offsets_iter_next(&it) or_break
		if k > 0 {
			strings.write_byte(&b, ',')
		}
		if err != nil {
			strings.write_string(&b, err_text(err))
		} else {
			fmt.sbprintf(
				&b,
				"(%d,%d,%d,%d)",
				sparse_region_axis_coordinates_axis_index(&a),
				i16(sparse_region_axis_coordinates_start(&a)),
				i16(sparse_region_axis_coordinates_peak(&a)),
				i16(sparse_region_axis_coordinates_end(&a)),
			)
		}
	}
	golden_line(
		d,
		"    region %d axis_count=%d axes=[%s]",
		i,
		sparse_variation_region_region_axis_count(region),
		strings.to_string(b),
	)
	scalars := make([dynamic]f32, context.temp_allocator)
	for c in grid {
		append(&scalars, sparse_variation_region_compute_scalar_f32(region, c))
	}
	golden_line(d, "      scalars %s", f32_list(scalars[:]))
}

dump_variation_data :: proc(d: ^Golden_Dump, i: int, data: ^Multi_Item_Variation_Data) {
	indices := make([dynamic]u16, context.temp_allocator)
	for v in multi_item_variation_data_region_indices(data) {
		append(&indices, font_types.big_endian_get(v))
	}
	golden_line(
		d,
		"  variation_data %d format=%d region_index_count=%d region_indices=%s delta_sets_offset=%d min_byte_range %s",
		i,
		multi_item_variation_data_format(data),
		multi_item_variation_data_region_index_count(data),
		int_list(indices[:]),
		u32(multi_item_variation_data_delta_sets_offset(data)),
		range_text(multi_item_variation_data_min_byte_range(data)),
	)
	count := 0
	if index, err := multi_item_variation_data_delta_sets(data); err != nil {
		golden_line(d, "    delta_sets %s", err_text(err))
	} else {
		golden_line(d, "    delta_sets count=%d", v2_index_count(&index))
		count = min(int(v2_index_count(&index)), MAX_ITEMS)
	}
	for j in 0 ..= count {
		if deltas, err := multi_item_variation_data_delta_set(data, j); err != nil {
			golden_line(d, "    delta_set %d %s", j, err_text(err))
		} else {
			golden_line(d, "    delta_set %d %s", j, deltas_text(&deltas))
		}
	}
}

dump_component :: proc(d: ^Golden_Dump, k: int, c_: ^Varc_Component) {
	flags := strings.builder_make(context.temp_allocator)
	varc_flags_debug_format(&flags, c_.flags)
	golden_line(
		d,
		"  component %d flags=0x%08x (%s) gid=%d condition=%s axis_indices_index=%s axis_values_var_index=%s transform_var_index=%s",
		k,
		u32(c_.flags),
		strings.to_string(flags),
		u32(c_.gid),
		opt_u32(c_.condition_index),
		opt_u32(c_.axis_indices_index),
		opt_u32(c_.axis_values_var_index),
		opt_u32(c_.transform_var_index),
	)
	values := varc_component_axis_values(c_)
	if values == nil {
		golden_line(d, "    axis_values None")
	} else {
		golden_line(d, "    axis_values %s", deltas_text(values))
		n := min(packed_deltas_count_or_compute(values), 256)
		out32 := make([]f32, n, context.temp_allocator)
		for &v in out32 {
			v = 0.5
		}
		fetcher32 := packed_deltas_fetcher(values)
		r32 := packed_delta_fetcher_add_to_f32_scaled(&fetcher32, out32, 1.0)
		out64 := make([]f64, n, context.temp_allocator)
		for &v in out64 {
			v = 0.25
		}
		fetcher64 := packed_deltas_fetcher(values)
		r64 := packed_delta_fetcher_add_to_f64_scaled(&fetcher64, out64, 0.5)
		golden_line(d, "    fetch_f32 %s %s", "Ok" if r32 == nil else err_text(r32), f32_list(out32))
		golden_line(d, "    fetch_f64 %s %s", "Ok" if r64 == nil else err_text(r64), f64_list(out64))
	}
	golden_line(d, "    transform %s", transform_text(&c_.transform))
}

// A transform's nine fields and its matrix's six elements.
transform_text :: proc(t: ^Decomposed_Transform) -> string {
	fields := [9]f32 {
		t.translate_x,
		t.translate_y,
		t.rotation,
		t.scale_x,
		t.scale_y,
		t.skew_x,
		t.skew_y,
		t.center_x,
		t.center_y,
	}
	m := decomposed_transform_matrix(t)
	elements := font_types.matrix_elements(&m)
	return fmt.tprintf("%s matrix %s", f32_list(fields[:]), f32_list(elements[:]))
}

// The oracle's `synth()`: `synth.txt`.
synth :: proc(d: ^Golden_Dump) {
	debug :: proc(f: Varc_Flags) -> string {
		b := strings.builder_make(context.temp_allocator)
		varc_flags_debug_format(&b, f)
		return strings.to_string(b)
	}
	all := VARC_FLAGS_ALL
	golden_line(d, "all 0x%08x %s", u32(all), debug(all))
	empty := Varc_Flags(0)
	golden_line(d, "empty 0x%08x %s is_empty=%v", u32(empty), debug(empty), varc_flags_is_empty(empty))
	samples := [12]u32 {
		0,
		1,
		0x12,
		0x0001_8010,
		0x7FFF,
		0x8000,
		0xFFFF_8000,
		0xFFFF_FFFF,
		0x1000,
		0x6000,
		0x0F00,
		0x00F0,
	}
	for bits in samples {
		f := varc_flags_from_bits_truncate(bits)
		checked: Maybe(u32)
		if v, ok := varc_flags_from_bits(bits); ok {
			checked = u32(v)
		}
		other := varc_flags_from_bits_truncate(0x0000_0F12)
		inserted := f
		varc_flags_insert(&inserted, other)
		removed := f
		varc_flags_remove(&removed, other)
		toggled := f
		varc_flags_toggle(&toggled, other)
		golden_line(
			d,
			"flags 0x%08x truncate=0x%08x from_bits=%s debug=%s is_empty=%v intersects=%v contains=%v contains_back=%v",
			bits,
			u32(f),
			opt_u32(checked),
			debug(f),
			varc_flags_is_empty(f),
			varc_flags_intersects(f, other),
			varc_flags_contains(f, other),
			varc_flags_contains(other, f),
		)
		golden_line(
			d,
			"  ops intersection=0x%08x union=0x%08x difference=0x%08x not=0x%08x xor=0x%08x sub=0x%08x insert=0x%08x remove=0x%08x toggle=0x%08x",
			u32(varc_flags_intersection(f, other)),
			u32(varc_flags_union(f, other)),
			u32(varc_flags_difference(f, other)),
			u32(varc_flags_not(f)),
			u32(f ~ other),
			u32(varc_flags_sub(f, other)),
			u32(inserted),
			u32(removed),
			u32(toggled),
		)
		golden_line(d, "  fmt binary=%b octal=%o lower=%x upper=%X", u32(f), u32(f), u32(f), u32(f))
	}
	for &t in synth_transforms() {
		golden_line(d, "transform %s", transform_text(&t))
	}
}

transform_from :: proc(values: [9]f32) -> Decomposed_Transform {
	t := DECOMPOSED_TRANSFORM_DEFAULT
	t.translate_x = values[0]
	t.translate_y = values[1]
	t.rotation = values[2]
	t.scale_x = values[3]
	t.scale_y = values[4]
	t.skew_x = values[5]
	t.skew_y = values[6]
	t.center_x = values[7]
	t.center_y = values[8]
	return t
}

// The oracle's `synth_transforms`, in temp memory.
synth_transforms :: proc() -> []Decomposed_Transform {
	NAN := math.nan_f32()
	INF := math.inf_f32(1)
	out := make([dynamic]Decomposed_Transform, context.temp_allocator)
	append(&out, DECOMPOSED_TRANSFORM_DEFAULT)
	base := [9]f32{0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0}
	cases := [?][9]f32 {
		{0.0, 0.0, 0.0, 2.0, 3.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.5, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, f32(1.0) / 6.0, f32(-1.0) / 3.0, 0.0, 0.0},
		{0.0, 0.0, 0.5, 2.0, 3.0, 0.0, 0.0, 0.0, 0.0},
		{10.0, 20.0, 0.5, 2.0, 1.0, 0.0, 0.0, 0.0, 0.0},
		{10.0, 20.0, f32(1.0) / 6.0, 2.0, 3.0, f32(1.0) / 6.0, f32(1.0) / 3.0, 0.0, 0.0},
		{10.0, 20.0, f32(1.0) / 6.0, 2.0, 1.0, 0.0, 0.0, 1.0, 2.0},
		{-7.5, 3.25, -0.75, -1.5, 0.25, 0.125, -0.0625, -3.0, 100.0},
		{0.0, 0.0, 1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, -1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, 2.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, 0.5, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.25, 0.0, 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, math.copy_sign_f32(0, -1), 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 5.0, 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.0, -5.0},
		{
			0.0,
			0.0,
			math.copy_sign_f32(0, -1),
			1.0,
			1.0,
			math.copy_sign_f32(0, -1),
			math.copy_sign_f32(0, -1),
			0.0,
			0.0,
		},
		{0.0, 0.0, 0.0, 1.0, 2.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0},
		{32767.0, -32768.0, 7.999756, 31.999023, -32.0, 7.999756, -8.0, -32768.0, 32767.0},
		{NAN, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, NAN, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.0, NAN, 1.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, NAN, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, NAN, NAN},
		{INF, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, -INF, 0.0},
		{0.0, 0.0, INF, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0},
		{0.0, 0.0, 0.0, 1.0, 1.0, 0.5, 0.5, 0.0, 0.0},
		{1e-30, 1e30, 1e-7, 1e7, 1e-7, 1e-7, 1e-7, 1e30, -1e-30},
	}
	for c in cases {
		append(&out, transform_from(c))
	}
	// Each field alone at a few values.
	values := [5]f32{-2.5, -0.3, 0.1, 0.7, 1.9}
	for field in 0 ..< 9 {
		for v in values {
			c := base
			c[field] = v
			append(&out, transform_from(c))
		}
	}
	// F4Dot12 and F6Dot10 steps, as components decode them.
	state := u32(0x2468_ACE1)
	for _ in 0 ..< 48 {
		c: [9]f32
		for &v, i in c {
			state ~= state << 13
			state ~= state >> 17
			state ~= state << 5
			bits := i16(u16(state))
			switch i {
			case 0, 1, 7, 8:
				v = f32(bits)
			case 3, 4:
				v = f32(bits) / 1024.0
			case:
				v = f32(bits) / 4096.0
			}
		}
		append(&out, transform_from(c))
	}
	return out[:]
}

@(test)
port__tables__varc__goldens_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		d := golden_dump_make()
		defer golden_dump_destroy(&d)
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("varc-01/%s.varc.txt", entry.name), strings.to_string(d.text))
		free_all(context.temp_allocator)
	}
}

@(test)
port__tables__varc__synthesized_goldens_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for name in synth_fonts {
		data := read_varc_testdata(t, name) or_continue
		defer delete(data)
		d := golden_dump_make()
		defer golden_dump_destroy(&d)
		dump_file(&d, data)
		dump_cuts(&d, data)
		golden_expect(t, fmt.tprintf("varc-01/%s.varc.txt", name), strings.to_string(d.text))
		free_all(context.temp_allocator)
	}
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	synth(&d)
	golden_expect(t, "varc-01/synth.txt", strings.to_string(d.text))
}
