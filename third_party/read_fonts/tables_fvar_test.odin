#+test
#+private file
package mln_third_party_read_fonts

// The oracle writes the fonts, testdata/axis-tables-01/standin-*.ttf, to hold
// what the tests check.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// ---- helpers ----

// The bytes of `testdata/axis-tables-01/<name>` (free them with `delete`).
read_axes_testdata :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/axis-tables-01/", name}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The font of a stand-in; `ok` is false (and the test failed) when it can't be
// read.
standin_font :: proc(
	t: ^testing.T,
	name: string,
	loc := #caller_location,
) -> (
	font: Font_Ref,
	bytes_: []u8,
	ok: bool,
) {
	bytes_ = read_axes_testdata(t, name, loc) or_return
	err: Read_Error
	font, err = font_ref_make(bytes_)
	if !testing.expectf(t, err == nil, "%s: %v", name, err, loc = loc) {
		delete(bytes_)
		return {}, nil, false
	}
	return font, bytes_, true
}

VAZIRMATN_VAR :: "standin-vazirmatn-var.ttf"
AVAR2_CHECKER :: "standin-avar2-checker.ttf"
AMSTELVAR_AVAR2_A :: "standin-amstelvar-avar2-a.ttf"
CVAR :: "standin-cvar.ttf"
HVAR_WITH_TRUNCATED_ADVANCE_INDEX_MAP :: "standin-hvar-truncated-advance-index-map.ttf"
CFF2_FONT :: "standin-cff2-vvar.ttf"

f2 :: font_types.f2_dot14_from_f32

fixed :: font_types.fixed_from_f64

be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

be_f2_dot14 :: proc(b: ^[dynamic]u8, v: font_types.F2_Dot14) {
	be_u16(b, u16(i16(v)))
}

// ---- fvar::tests ----

@(test)
port__tables__fvar__tests__axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	testing.expect_value(t, fvar_axis_count(&fvar), 1)
	axes, axes_err := fvar_axes(&fvar)
	if !testing.expect_value(t, axes_err, nil) {
		return
	}
	if !testing.expect(t, len(axes) > 0) {
		return
	}
	wght := axes[0]
	testing.expect_value(t, variation_axis_record_axis_tag(wght), font_types.Tag{'w', 'g', 'h', 't'})
	testing.expect_value(t, variation_axis_record_min_value(wght), fixed(100.0))
	testing.expect_value(t, variation_axis_record_default_value(wght), fixed(400.0))
	testing.expect_value(t, variation_axis_record_max_value(wght), fixed(900.0))
	testing.expect_value(t, variation_axis_record_flags(wght), 0)
	testing.expect_value(t, variation_axis_record_axis_name_id(wght), font_types.Name_Id(257))
}

@(test)
port__tables__fvar__tests__instances :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	testing.expect_value(t, fvar_instance_count(&fvar), 9)
	// There are 9 instances equally spaced from 100.0 to 900.0
	// with name id monotonically increasing starting at 258.
	instances, instances_err := fvar_instances(&fvar)
	if !testing.expect_value(t, instances_err, nil) {
		return
	}
	for i in 0 ..< 9 {
		value := 100.0 * f64(i + 1)
		name_id := font_types.Name_Id(258 + u16(i))
		instance, err := computed_array_get(&instances, i)
		if !testing.expect_value(t, err, nil) {
			return
		}
		if !testing.expect_value(t, len(instance.coordinates), 1) {
			return
		}
		testing.expect_value(t, font_types.big_endian_get(instance.coordinates[0]), fixed(value))
		testing.expect_value(t, instance.subfamily_name_id, name_id)
		testing.expect_value(t, instance.post_script_name_id, nil)
	}
}

@(test)
port__tables__fvar__tests__normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	axes, axes_err := fvar_axes(&fvar)
	if !testing.expect_value(t, axes_err, nil) {
		return
	}
	if !testing.expect(t, len(axes) > 0) {
		return
	}
	axis := axes[0]
	values := [?]f64{100.0, 220.0, 250.0, 400.0, 650.0, 900.0}
	expected := [?]f64{-1.0, -0.60001, -0.5, 0.0, 0.5, 1.0}
	for value, i in values {
		testing.expect_value(t, variation_axis_record_normalize(&axis, fixed(value)), fixed(expected[i]))
	}
}

@(test)
port__tables__fvar__tests__normalize_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// From: https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=69787
	// & https://oss-fuzz.com/testcase?key=6159008335986688
	// fvar entry triggering overflow:
	// min: -26335.87451171875 def 8224.12548828125 max 8224.12548828125
	test_case := [?]u8 {
		79,
		84,
		84,
		79,
		0,
		1,
		32,
		32,
		255,
		32,
		32,
		32,
		102,
		118,
		97,
		114,
		32,
		32,
		32,
		32,
		0,
		0,
		0,
		28,
		0,
		0,
		0,
		41,
		32,
		0,
		0,
		0,
		0,
		1,
		32,
		32,
		0,
		2,
		32,
		32,
		32,
		32,
		0,
		0,
		32,
		32,
		32,
		32,
		32,
		0,
		0,
		0,
		0,
		153,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
		32,
	}
	font, font_err := font_ref_make(test_case[:])
	if !testing.expect_value(t, font_err, nil) {
		return
	}
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	axes, axes_err := fvar_axes(&fvar)
	if !testing.expect_value(t, axes_err, nil) {
		return
	}
	if !testing.expect(t, len(axes) > 1) {
		return
	}
	axis := axes[1]
	// The subtraction must not overflow.
	testing.expect_value(t, variation_axis_record_normalize(&axis, fixed(0.0)), fixed(-0.2509765625))
}

@(test)
port__tables__fvar__tests__normalize_user_coords_uses_indexed_path_for_large_axis_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	axis := Variation_Axis_Record {
		axis_tag      = font_types.big_endian_from(font_types.Tag{'w', 'g', 'h', 't'}),
		min_value     = font_types.big_endian_from(fixed(-1.0)),
		default_value = font_types.big_endian_from(font_types.FIXED_ZERO),
		max_value     = font_types.big_endian_from(font_types.FIXED_ONE),
		flags         = font_types.big_endian_from(u16(0)),
		axis_name_id  = font_types.big_endian_from(font_types.Name_Id(1)),
	}
	axes := make([]Variation_Axis_Record, MAX_NORMALIZE_QUADRATIC_AXES + 1)
	defer delete(axes)
	slice.fill(axes, axis)
	coords := make([]font_types.Fixed, len(axes))
	defer delete(coords)
	normalize_user_coords(axes, {{font_types.Tag{'w', 'g', 'h', 't'}, fixed(0.5)}}, coords)
	all_half := true
	for coord in coords {
		all_half &&= coord == fixed(0.5)
	}
	testing.expect(t, all_half)
}

@(test)
port__tables__fvar__tests__normalize_user_coords_handles_duplicate_tags_in_indexed_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	wght_axis := Variation_Axis_Record {
		axis_tag      = font_types.big_endian_from(font_types.Tag{'w', 'g', 'h', 't'}),
		min_value     = font_types.big_endian_from(fixed(-1.0)),
		default_value = font_types.big_endian_from(font_types.FIXED_ZERO),
		max_value     = font_types.big_endian_from(font_types.FIXED_ONE),
		flags         = font_types.big_endian_from(u16(0)),
		axis_name_id  = font_types.big_endian_from(font_types.Name_Id(1)),
	}
	wdth_axis := Variation_Axis_Record {
		axis_tag      = font_types.big_endian_from(font_types.Tag{'w', 'd', 't', 'h'}),
		min_value     = font_types.big_endian_from(fixed(-1.0)),
		default_value = font_types.big_endian_from(font_types.FIXED_ZERO),
		max_value     = font_types.big_endian_from(font_types.FIXED_ONE),
		flags         = font_types.big_endian_from(u16(0)),
		axis_name_id  = font_types.big_endian_from(font_types.Name_Id(2)),
	}
	axes := make([]Variation_Axis_Record, MAX_NORMALIZE_QUADRATIC_AXES + 2)
	defer delete(axes)
	for &axis, i in axes {
		axis = wght_axis if i % 2 == 0 else wdth_axis
	}
	coords := make([]font_types.Fixed, len(axes))
	defer delete(coords)
	normalize_user_coords(axes, {{font_types.Tag{'w', 'g', 'h', 't'}, fixed(0.25)}}, coords)
	for coord, i in coords {
		if i % 2 == 0 {
			testing.expect_value(t, coord, fixed(0.25))
		} else {
			testing.expect_value(t, coord, font_types.FIXED_ZERO)
		}
	}
}

@(test)
port__tables__fvar__tests__user_to_normalized :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, bytes_ok := read_axes_testdata(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	font, font_err := font_ref_from_index(bytes, 0)
	if !testing.expect_value(t, font_err, nil) {
		return
	}
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	avar, avar_err := table_provider_expect_table(&font, Avar)
	avar_ptr: ^Avar = &avar if avar_err == nil else nil
	wght := font_types.Tag{'w', 'g', 'h', 't'}
	axes, axes_err := fvar_axes(&fvar)
	if !testing.expect_value(t, axes_err, nil) {
		return
	}
	if !testing.expect(t, len(axes) > 0) {
		return
	}
	axis := axes[0]
	normalized_coords: [1]font_types.F2_Dot14
	// avar table maps 0.8 to 0.83875
	avar_user :=
		font_types.fixed_to_f32(variation_axis_record_default_value(axis)) +
		(font_types.fixed_to_f32(variation_axis_record_max_value(axis)) -
				font_types.fixed_to_f32(variation_axis_record_default_value(axis))) *
			0.8
	avar_normalized: f32 = 0.83875
	// odinfmt: disable
	cases := [?][2]f32{
		// (user, normalized)
		{-1000.0, -1.0},
		{100.0, -1.0},
		{200.0, -0.5},
		{400.0, 0.0},
		{900.0, 1.0},
		{avar_user, avar_normalized},
		{1251.5, 1.0},
	}
	// odinfmt: enable
	for c in cases {
		user, normalized := c[0], c[1]
		fvar_user_to_normalized(&fvar, avar_ptr, {{wght, fixed(f64(user))}}, normalized_coords[:])
		testing.expect_value(t, normalized_coords[0], f2(normalized))
	}
}

@(test)
port__tables__fvar__tests__avar2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, AVAR2_CHECKER)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	avar, avar_err := table_provider_expect_table(&font, Avar)
	avar_ptr: ^Avar = &avar if avar_err == nil else nil
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	avar_axis := font_types.Tag{'A', 'V', 'A', 'R'}
	avwk_axis := font_types.Tag{'A', 'V', 'W', 'K'}
	normalized_coords: [2]font_types.F2_Dot14
	cases := [?][2][2]f64{{{100.0, 0.0}, {1.0, 1.0}}, {{50.0, 0.0}, {0.5, 0.5}}, {{0.0, 50.0}, {0.0, 0.5}}}
	for c in cases {
		user, expected := c[0], c[1]
		fvar_user_to_normalized(
			&fvar,
			avar_ptr,
			{{avar_axis, fixed(user[0])}, {avwk_axis, fixed(user[1])}},
			normalized_coords[:],
		)
		testing.expect_value(t, normalized_coords[0], f2(f32(expected[0])))
		testing.expect_value(t, normalized_coords[1], f2(f32(expected[1])))
	}
}

@(test)
port__tables__fvar__tests__avar2_no_panic_with_wrong_size_coords_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	// this font has 2 axes
	font, bytes, bytes_ok := standin_font(t, AVAR2_CHECKER)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	avar, avar_err := table_provider_expect_table(&font, Avar)
	avar_ptr: ^Avar = &avar if avar_err == nil else nil
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	// output array too small
	small: [1]font_types.F2_Dot14
	fvar_user_to_normalized(&fvar, avar_ptr, nil, small[:])
	// output array too large
	large: [4]font_types.F2_Dot14
	fvar_user_to_normalized(&fvar, avar_ptr, nil, large[:])
}

@(test)
port__tables__fvar__tests__avar2_preserves_16_16_precision_until_final_rounding :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Quantizing to 2.14 before applying the avar2 delta would produce 0x0002
	// here, but HarfBuzz's 16.16 path produces 0x0001.
	coord := font_types.Fixed(3)
	testing.expect_value(t, font_types.fixed_to_f2dot14(apply_avar2_delta(coord, 0.5)), font_types.F2_Dot14(1))
}

@(test)
port__tables__fvar__tests__avar2_clamps_hidden_axis_for_amstelvar_repro :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, AMSTELVAR_AVAR2_A)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	avar, avar_err := table_provider_expect_table(&font, Avar)
	avar_ptr: ^Avar = &avar if avar_err == nil else nil
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	normalized_coords: [12]font_types.F2_Dot14

	fvar_user_to_normalized(
		&fvar,
		avar_ptr,
		{{font_types.Tag{'w', 'g', 'h', 't'}, fixed(1000.0)}},
		normalized_coords[:],
	)

	testing.expect_value(t, normalized_coords[1], font_types.F2_Dot14(-5370)) // XTRA
	testing.expect_value(t, normalized_coords[2], font_types.F2_DOT14_ONE) // XOPQ clamped from > 1
	testing.expect_value(t, normalized_coords[3], font_types.F2_Dot14(2254)) // YOPQ
	testing.expect_value(t, normalized_coords[11], font_types.F2_DOT14_ONE) // wght
}

// ---- avar::tests ----

value_map :: proc(from, to: f32) -> [2]font_types.F2_Dot14 {
	return {f2(from), f2(to)}
}

// for the purpose of testing it is easier for us to use an array
// instead of a concrete type, since we can write that into BeBuffer
axis_value_map_equal_pair :: proc(self: Axis_Value_Map, other: [2]font_types.F2_Dot14) -> bool {
	return axis_value_map_from_coordinate(self) == other[0] && axis_value_map_to_coordinate(self) == other[1]
}

axis_value_maps_equal_pairs :: proc(maps: []Axis_Value_Map, pairs: [][2]font_types.F2_Dot14) -> bool {
	if len(maps) != len(pairs) {
		return false
	}
	for m, i in maps {
		if !axis_value_map_equal_pair(m, pairs[i]) {
			return false
		}
	}
	return true
}

@(test)
port__tables__avar__tests__segment_maps :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	avar, avar_err := table_provider_expect_table(&font, Avar)
	if !testing.expect_value(t, avar_err, nil) {
		return
	}
	testing.expect_value(t, avar_axis_count(&avar), 1)
	expected_segment_maps := [?][9][2]font_types.F2_Dot14 {
		{
			value_map(-1.0, -1.0),
			value_map(-0.6667, -0.5),
			value_map(-0.3333, -0.25),
			value_map(0.0, 0.0),
			value_map(0.2, 0.3674),
			value_map(0.4, 0.52246),
			value_map(0.6, 0.67755),
			value_map(0.8, 0.83875),
			value_map(1.0, 1.0),
		},
	}
	maps := avar_axis_segment_maps(&avar)
	it := var_len_array_iter(&maps)
	count := 0
	for segment_map, err in var_len_array_iter_next(&it) {
		if !testing.expect_value(t, err, nil) {
			return
		}
		if !testing.expect(t, count < len(expected_segment_maps)) {
			return
		}
		testing.expect(t, axis_value_maps_equal_pairs(segment_map.axis_value_maps, expected_segment_maps[count][:]))
		count += 1
	}
	testing.expect_value(t, count, len(expected_segment_maps))
}

@(test)
port__tables__avar__tests__segment_maps_multi_axis :: proc(t: ^testing.T) {
	testkit.begin(t)
	segment_one_maps := [?][2]font_types.F2_Dot14 {
		value_map(-1.0, -1.0),
		value_map(-0.6667, -0.5),
		value_map(-0.3333, -0.25),
	}
	segment_two_maps := [?][2]font_types.F2_Dot14{value_map(0.8, 0.83875), value_map(1.0, 1.0)}

	data: [dynamic]u8
	defer delete(data)
	be_u32(&data, 0x0001_0000) // MajorMinor::VERSION_1_0
	be_u16(&data, 0) // reserved
	be_u16(&data, 2) // axis count
	// segment map one
	be_u16(&data, 3) // position count
	for m in segment_one_maps {
		be_f2_dot14(&data, m[0])
		be_f2_dot14(&data, m[1])
	}
	// segment map two
	be_u16(&data, 2) // position count
	for m in segment_two_maps {
		be_f2_dot14(&data, m[0])
		be_f2_dot14(&data, m[1])
	}

	avar, avar_err := font_read_read(Avar, Font_Data{data[:]})
	if !testing.expect_value(t, avar_err, nil) {
		return
	}
	maps := avar_axis_segment_maps(&avar)
	it := var_len_array_iter(&maps)
	count := 0
	for _, _ in var_len_array_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 2)
	first, first_err, first_some := var_len_array_get(&maps, 0)
	if !testing.expect(t, first_some && first_err == nil) {
		return
	}
	testing.expect(t, axis_value_maps_equal_pairs(first.axis_value_maps, segment_one_maps[:]))
	second, second_err, second_some := var_len_array_get(&maps, 1)
	if !testing.expect(t, second_some && second_err == nil) {
		return
	}
	testing.expect(t, axis_value_maps_equal_pairs(second.axis_value_maps, segment_two_maps[:]))
}

@(test)
port__tables__avar__tests__piecewise_linear :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	avar, avar_err := table_provider_expect_table(&font, Avar)
	if !testing.expect_value(t, avar_err, nil) {
		return
	}
	maps := avar_axis_segment_maps(&avar)
	segment_map, err, ok := var_len_array_get(&maps, 0)
	if !testing.expect(t, ok && err == nil) {
		return
	}
	coords := [?]f64{-1.0, -0.5, 0.0, 0.5, 1.0}
	expected_result := [?]f64{-1.0, -0.375, 0.0, 0.600006103515625, 1.0}
	for coord, i in coords {
		testing.expect_value(
			t,
			font_types.fixed_to_f64(segment_maps_apply(&segment_map, fixed(coord))),
			expected_result[i],
		)
	}
}

@(test)
port__tables__avar__tests__avar2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, AVAR2_CHECKER)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	avar, avar_err := table_provider_expect_table(&font, Avar)
	if !testing.expect_value(t, avar_err, nil) {
		return
	}
	testing.expect_value(t, avar_version(&avar), font_types.MAJOR_MINOR_VERSION_2_0)
	_, has_index_map_offset := avar_axis_index_map_offset(&avar)
	testing.expect(t, has_index_map_offset)
	_, has_var_store_offset := avar_var_store_offset(&avar)
	testing.expect(t, has_var_store_offset)
	_, _, has_var_store := avar_var_store(&avar)
	testing.expect(t, has_var_store)
}

@(test)
port__tables__avar__tests__piecewise_linear_zero_tie_break_matches_harfbuzz :: proc(t: ^testing.T) {
	testkit.begin(t)
	maps := [?]Axis_Value_Map {
		{
			from_coordinate = font_types.big_endian_from(font_types.F2_DOT14_NEG_ONE),
			to_coordinate = font_types.big_endian_from(font_types.F2_DOT14_NEG_ONE),
		},
		{
			from_coordinate = font_types.big_endian_from(font_types.F2_DOT14_ZERO),
			to_coordinate = font_types.big_endian_from(f2(-0.25)),
		},
		{
			from_coordinate = font_types.big_endian_from(font_types.F2_DOT14_ZERO),
			to_coordinate = font_types.big_endian_from(f2(0.25)),
		},
		{
			from_coordinate = font_types.big_endian_from(font_types.F2_DOT14_ONE),
			to_coordinate = font_types.big_endian_from(font_types.F2_DOT14_ONE),
		},
	}
	segment_map := Segment_Maps {
		position_map_count = font_types.big_endian_from(u16(len(maps))),
		axis_value_maps    = maps[:],
	}
	testing.expect_value(t, segment_maps_apply(&segment_map, font_types.FIXED_ZERO), fixed(0.25))
}

@(test)
port__tables__avar__tests__piecewise_linear_before_start_after_leading_duplicate_cap :: proc(t: ^testing.T) {
	testkit.begin(t)
	maps := [?]Axis_Value_Map {
		{
			from_coordinate = font_types.big_endian_from(font_types.F2_DOT14_NEG_ONE),
			to_coordinate = font_types.big_endian_from(font_types.F2_DOT14_NEG_ONE),
		},
		{
			from_coordinate = font_types.big_endian_from(font_types.F2_DOT14_NEG_ONE),
			to_coordinate = font_types.big_endian_from(font_types.F2_DOT14_NEG_ONE),
		},
		{from_coordinate = font_types.big_endian_from(f2(-0.5)), to_coordinate = font_types.big_endian_from(f2(-0.5))},
		{
			from_coordinate = font_types.big_endian_from(font_types.F2_DOT14_ZERO),
			to_coordinate = font_types.big_endian_from(font_types.F2_DOT14_ZERO),
		},
		{
			from_coordinate = font_types.big_endian_from(font_types.F2_DOT14_ONE),
			to_coordinate = font_types.big_endian_from(font_types.F2_DOT14_ONE),
		},
	}
	segment_map := Segment_Maps {
		position_map_count = font_types.big_endian_from(u16(len(maps))),
		axis_value_maps    = maps[:],
	}
	testing.expect_value(t, segment_maps_apply(&segment_map, fixed(-2.0)), fixed(-2.0))
}

// ---- hvar::tests ----

// `v`, or nil if not `ok`, for `expect_value` to compare.
some_delta :: proc(v: font_types.F48_Dot16, ok: bool) -> Maybe(font_types.F48_Dot16) {
	if !ok {
		return nil
	}
	return v
}

@(test)
port__tables__hvar__tests__a_delta_keeps_the_fraction_the_variation_store_computed :: proc(t: ^testing.T) {
	testkit.begin(t)
	// These locations land between whole design units. Rounding is left
	// to a caller, and implementations disagree on how, so the value
	// reported here keeps what the store worked out.
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	hvar, hvar_err := table_provider_expect_table(&font, Hvar)
	if !testing.expect_value(t, hvar_err, nil) {
		return
	}
	gid := font_types.Glyph_Id(1)
	for c in ([?][2]f64{{-1.0, -113.0}, {-0.75, -84.75}, {-0.5, -56.5}}) {
		coord, expected := c[0], c[1]
		coords := [1]font_types.F2_Dot14{f2(f32(coord))}
		testing.expectf(
			t,
			some_delta(hvar_advance_delta(&hvar, gid, coords[:])) ==
			Maybe(font_types.F48_Dot16)(font_types.f48_dot16_from_f64(expected)),
			"at %v",
			coord,
		)
	}
}

@(test)
port__tables__hvar__tests__a_default_location_moves_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	hvar, hvar_err := table_provider_expect_table(&font, Hvar)
	if !testing.expect_value(t, hvar_err, nil) {
		return
	}
	gid := font_types.Glyph_Id(1)
	zero := Maybe(font_types.F48_Dot16)(font_types.F48_DOT16_ZERO)
	testing.expect_value(t, some_delta(hvar_advance_delta(&hvar, gid, nil)), zero)
	testing.expect_value(t, some_delta(hvar_lsb_delta(&hvar, gid, nil)), zero)
	testing.expect_value(t, some_delta(hvar_rsb_delta(&hvar, gid, nil)), zero)
}

// A cached scalar has to give the same delta as computing one.
//
// The cache is an optimization, so a full slice and a short one both
// have to agree with the plain call. Regions are dense, so only what
// `compute_scalars` wrote may be passed back; there is no mark for an
// entry it did not reach.
@(test)
port__tables__hvar__tests__a_cached_scalar_changes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	hvar, hvar_err := table_provider_expect_table(&font, Hvar)
	if !testing.expect_value(t, hvar_err, nil) {
		return
	}
	coords := [1]font_types.F2_Dot14{f2(-0.75)}

	buf: [32]font_types.Fixed
	written := hvar_compute_scalars(&hvar, coords[:], buf[:])
	testing.expect(t, written > 0, "the font varies, so something must be written")

	maxp, maxp_err := table_provider_expect_table(&font, Maxp)
	if !testing.expect_value(t, maxp_err, nil) {
		return
	}
	for raw_gid in 0 ..< maxp_num_glyphs(&maxp) {
		gid := font_types.Glyph_Id(raw_gid)
		plain := some_delta(hvar_advance_delta(&hvar, gid, coords[:]))
		Named_Scalars :: struct {
			name:    string,
			scalars: []font_types.Fixed,
		}
		for c in ([?]Named_Scalars{{"full", buf[:written]}, {"partial", buf[:written / 2]}, {"empty", nil}}) {
			testing.expectf(
				t,
				some_delta(hvar_advance_delta_with_scalars(&hvar, gid, coords[:], c.scalars)) == plain,
				"%s cache disagreed at %v",
				c.name,
				gid,
			)
		}
	}
}

// `compute_scalars` reports how many entries it wrote, and writes no
// more than the slice holds.
@(test)
port__tables__hvar__tests__compute_scalars_reports_what_it_wrote :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	hvar, hvar_err := table_provider_expect_table(&font, Hvar)
	if !testing.expect_value(t, hvar_err, nil) {
		return
	}
	coords := [1]font_types.F2_Dot14{f2(-0.75)}
	big: [32]font_types.Fixed
	all := hvar_compute_scalars(&hvar, coords[:], big[:])
	// A slice too small for the store takes what fits and says so.
	small: [1]font_types.Fixed
	testing.expect_value(t, hvar_compute_scalars(&hvar, coords[:], small[:]), min(all, 1))
	testing.expect_value(t, small[0], big[0])
	// And nothing is written into an empty slice.
	testing.expect_value(t, hvar_compute_scalars(&hvar, coords[:], nil), 0)
}

@(test)
port__tables__hvar__tests__a_mapping_the_font_does_not_state_is_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	// This font maps advances but neither side bearing.
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	hvar, hvar_err := table_provider_expect_table(&font, Hvar)
	if !testing.expect_value(t, hvar_err, nil) {
		return
	}
	gid := font_types.Glyph_Id(1)
	coords := [1]font_types.F2_Dot14{f2(-0.75)}
	_, advance_ok := hvar_advance_delta(&hvar, gid, coords[:])
	testing.expect(t, advance_ok)
	testing.expect_value(t, some_delta(hvar_lsb_delta(&hvar, gid, coords[:])), nil)
	testing.expect_value(t, some_delta(hvar_rsb_delta(&hvar, gid, coords[:])), nil)
}

@(test)
port__tables__hvar__tests__advance_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAZIRMATN_VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	hvar, hvar_err := table_provider_expect_table(&font, Hvar)
	if !testing.expect_value(t, hvar_err, nil) {
		return
	}
	gid_a := font_types.Glyph_Id(1)
	// The odd quarters are what the store computed; the rounded form of
	// this accessor reported -85 and -56 for them.
	for c in ([?][2]f64{{-1.0, -113.0}, {-0.75, -84.75}, {-0.5, -56.5}, {0.0, 0.0}, {0.5, 29.5}, {1.0, 59.0}}) {
		coord, expected := c[0], c[1]
		coords := [1]font_types.F2_Dot14{f2(f32(coord))}
		testing.expectf(
			t,
			some_delta(hvar_advance_delta(&hvar, gid_a, coords[:])) ==
			Maybe(font_types.F48_Dot16)(font_types.f48_dot16_from_f64(expected)),
			"at %v",
			coord,
		)
	}
}

@(test)
port__tables__hvar__tests__advance_deltas_from_hvar_with_truncated_adv_index_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, HVAR_WITH_TRUNCATED_ADVANCE_INDEX_MAP)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	maxp, maxp_err := table_provider_expect_table(&font, Maxp)
	if !testing.expect_value(t, maxp_err, nil) {
		return
	}
	num_glyphs := maxp_num_glyphs(&maxp)
	hvar, hvar_err := table_provider_expect_table(&font, Hvar)
	if !testing.expect_value(t, hvar_err, nil) {
		return
	}
	mapping, mapping_err, mapping_some := hvar_advance_width_mapping(&hvar)
	if !testing.expect(t, mapping_some) {
		return
	}
	adv_index_map, is_format0 := mapping.(Delta_Set_Index_Map_Format0)
	if !testing.expect(
		t,
		mapping_err == nil && is_format0,
		"Expected DeltaSetIndexMap::Format0 for hvar.advance_width_mapping()",
	) {
		return
	}
	testing.expect(t, delta_set_index_map_format0_map_count(&adv_index_map) < num_glyphs)
	testing.expect_value(t, num_glyphs, 24)
	testing.expect_value(t, delta_set_index_map_format0_map_count(&adv_index_map), 15)
	last_mapped_gid := delta_set_index_map_format0_map_count(&adv_index_map) - 1
	// We expect the last 10 glyphs to have the same advance width delta as
	// the last mapped glyph. Crucially, the accessor should answer for
	// them rather than reporting the glyph as out of bounds.
	for idx in last_mapped_gid ..< num_glyphs {
		gid := font_types.Glyph_Id(u32(idx))
		coords := [1]font_types.F2_Dot14{f2(1.0)}
		testing.expect_value(
			t,
			some_delta(hvar_advance_delta(&hvar, gid, coords[:])),
			Maybe(font_types.F48_Dot16)(font_types.f48_dot16_from_f64(100.0)),
		)
	}
}

// ---- vvar::tests ----

@(test)
port__tables__vvar__tests__a_default_location_moves_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, CFF2_FONT)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	vvar, vvar_err := table_provider_expect_table(&font, Vvar)
	if !testing.expect_value(t, vvar_err, nil) {
		return
	}
	gid := font_types.Glyph_Id(1)
	testing.expect_value(
		t,
		some_delta(vvar_advance_delta(&vvar, gid, nil)),
		Maybe(font_types.F48_Dot16)(font_types.F48_DOT16_ZERO),
	)
}

@(test)
port__tables__vvar__tests__every_glyph_answers_at_a_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, CFF2_FONT)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	vvar, vvar_err := table_provider_expect_table(&font, Vvar)
	if !testing.expect_value(t, vvar_err, nil) {
		return
	}
	maxp, maxp_err := table_provider_expect_table(&font, Maxp)
	if !testing.expect_value(t, maxp_err, nil) {
		return
	}
	num_glyphs := u32(maxp_num_glyphs(&maxp))
	for coord in ([?]f32{-1.0, -0.4, 0.25, 1.0}) {
		coords := [1]font_types.F2_Dot14{f2(coord)}
		for raw_gid in 0 ..< num_glyphs {
			gid := font_types.Glyph_Id(raw_gid)
			_, ok := vvar_advance_delta(&vvar, gid, coords[:])
			testing.expectf(t, ok, "glyph %v at %v", gid, coord)
		}
	}
}

@(test)
port__tables__vvar__tests__a_mapping_the_font_does_not_state_is_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	// This font maps advance heights and vertical origins, but neither
	// side bearing.
	font, bytes, bytes_ok := standin_font(t, CFF2_FONT)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	vvar, vvar_err := table_provider_expect_table(&font, Vvar)
	if !testing.expect_value(t, vvar_err, nil) {
		return
	}
	gid := font_types.Glyph_Id(1)
	coords := [1]font_types.F2_Dot14{f2(-1.0)}
	_, advance_ok := vvar_advance_delta(&vvar, gid, coords[:])
	testing.expect(t, advance_ok)
	_, v_origin_ok := vvar_v_origin_y_delta(&vvar, gid, coords[:])
	testing.expect(t, v_origin_ok)
	testing.expect_value(t, some_delta(vvar_tsb_delta(&vvar, gid, coords[:])), nil)
	testing.expect_value(t, some_delta(vvar_bsb_delta(&vvar, gid, coords[:])), nil)
}

// ---- mvar::tests ----

// Twelve axes, and an `MVAR` varying several metrics.
VAR :: AMSTELVAR_AVAR2_A

far :: proc() -> [12]font_types.F2_Dot14 {
	coords: [12]font_types.F2_Dot14
	slice.fill(coords[:], f2(1.0))
	return coords
}

@(test)
port__tables__mvar__tests__the_default_location_has_no_instance :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Every delta is zero there, so there is nothing to resolve.
	font, bytes, bytes_ok := standin_font(t, VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	mvar, mvar_err := table_provider_expect_table(&font, Mvar)
	if !testing.expect_value(t, mvar_err, nil) {
		return
	}
	_, ok := mvar_at(&mvar, nil)
	testing.expect(t, !ok)
}

@(test)
port__tables__mvar__tests__an_instance_agrees_with_the_single_metric_accessor :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	mvar, mvar_err := table_provider_expect_table(&font, Mvar)
	if !testing.expect_value(t, mvar_err, nil) {
		return
	}
	coords := far()
	instance, instance_ok := mvar_at(&mvar, coords[:])
	if !testing.expect(t, instance_ok, "a location away from the default") {
		return
	}
	varied := 0
	records := mvar_value_records(&mvar)
	it := computed_array_iter(&records)
	for record, record_err in computed_array_iter_next(&it) {
		testing.expect_value(t, record_err, nil)
		tag := mvar_value_record_value_tag(record)
		exact, exact_ok := mvar_instance_get(&instance, tag)
		if !testing.expect(t, exact_ok, "a tag the table states") {
			return
		}
		rounded, rounded_ok := mvar_metric_delta(&mvar, tag, coords[:])
		if !testing.expect(t, rounded_ok) {
			return
		}
		testing.expectf(t, font_types.f48_dot16_to_i32(exact) == font_types.fixed_to_i32(rounded), "%v", tag_text(tag))
		varied += 1 if exact != font_types.F48_DOT16_ZERO else 0
	}
	testing.expect(t, varied > 0, "no metric moved at the far end of every axis")
}

@(test)
port__tables__mvar__tests__a_tag_the_font_does_not_state_is_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	mvar, mvar_err := table_provider_expect_table(&font, Mvar)
	if !testing.expect_value(t, mvar_err, nil) {
		return
	}
	coords := far()
	instance, instance_ok := mvar_at(&mvar, coords[:])
	if !testing.expect(t, instance_ok) {
		return
	}
	_, ok := mvar_instance_get(&instance, font_types.Tag{'z', 'z', 'z', 'z'})
	testing.expect(t, !ok)
}

@(test)
port__tables__mvar__tests__an_instance_keeps_a_fraction_the_single_accessor_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `metric_delta` reports whole design units; the instance reports
	// what the variation store computed.
	font, bytes, bytes_ok := standin_font(t, VAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	mvar, mvar_err := table_provider_expect_table(&font, Mvar)
	if !testing.expect_value(t, mvar_err, nil) {
		return
	}
	coords: [12]font_types.F2_Dot14
	slice.fill(coords[:], f2(0.37))
	instance, instance_ok := mvar_at(&mvar, coords[:])
	if !testing.expect(t, instance_ok) {
		return
	}
	fractional := false
	records := mvar_value_records(&mvar)
	it := computed_array_iter(&records)
	for record, record_err in computed_array_iter_next(&it) {
		testing.expect_value(t, record_err, nil)
		delta := mvar_instance_get(&instance, mvar_value_record_value_tag(record)) or_continue
		if i64(delta) & 0xFFFF != 0 {
			fractional = true
			break
		}
	}
	testing.expect(t, fractional, "no metric delta carried a fraction")
}

// Builds an `MVAR` with three value records (`hasc`, `hdsc`, `hlgp`, in
// binary tag order) whose stride is `value_record_size`. The spec lets
// that exceed the eight bytes the record defines; the trailing bytes here
// are a nonzero sentinel, so a read that strides by the fixed record size
// instead of `valueRecordSize` lands on them and sees an invalid tag.
//
// The item variation store has one axis and one region peaking at 1.0,
// with one delta per record: 100, -50 and 25. At the far end of the axis
// each metric's delta is therefore its own stored value.
//
// The bytes are in temp memory.
@(private = "file")
mvar_with_stride :: proc(value_record_size: u16) -> []u8 {
	stride := int(value_record_size)
	assert(stride >= size_of(Mvar_Value_Record))
	pad := stride - size_of(Mvar_Value_Record)
	// The fixed header is 12 bytes; the store follows the record array.
	store_offset := 12 + 3 * stride

	buf := make([dynamic]u8, context.temp_allocator)
	be_u32(&buf, 0x0001_0000) // version
	be_u16(&buf, 0) // reserved
	be_u16(&buf, value_record_size)
	be_u16(&buf, 3) // value record count
	be_u16(&buf, u16(store_offset)) // item variation store offset

	for tag, inner in mvar_stride_tags {
		tag := tag
		append(&buf, ..tag[:])
		be_u16(&buf, 0) // delta-set outer index
		be_u16(&buf, u16(inner)) // delta-set inner index
		for _ in 0 ..< pad {
			append(&buf, 0xFF)
		}
	}

	be_u16(&buf, 1) // item variation store format
	be_u32(&buf, 12) // region list offset
	be_u16(&buf, 1) // variation data count
	be_u32(&buf, 22) // variation data offset
	be_u16(&buf, 1) // axis count
	be_u16(&buf, 1) // region count
	// start/peak/end
	be_f2_dot14(&buf, f2(0))
	be_f2_dot14(&buf, f2(1))
	be_f2_dot14(&buf, f2(1))
	be_u16(&buf, 3) // item count
	be_u16(&buf, 1) // word delta count
	be_u16(&buf, 1) // region index count
	be_u16(&buf, 0) // region index
	for delta in mvar_stride_deltas {
		be_u16(&buf, u16(i16(delta)))
	}
	return buf[:]
}

@(private = "file", rodata)
mvar_stride_tags := [3]font_types.Tag{TAGS_HASC, TAGS_HDSC, TAGS_HLGP}

@(private = "file", rodata)
mvar_stride_deltas := [3]i32{100, -50, 25}

@(test)
port__tables__mvar__tests__value_records_honor_the_declared_stride :: proc(t: ^testing.T) {
	testkit.begin(t)
	for stride in ([?]u16{8, 9, 12, 32}) {
		mvar, mvar_err := font_read_read(Mvar, Font_Data{mvar_with_stride(stride)})
		if !testing.expect_value(t, mvar_err, nil) {
			return
		}
		records := mvar_value_records(&mvar)
		testing.expect_value(t, records.len, 3)
		testing.expect_value(t, mvar_value_records_byte_range(&mvar), Range(int){12, 12 + 3 * int(stride)})

		iterated := make([dynamic]Mvar_Value_Record, context.temp_allocator)
		it := computed_array_iter(&records)
		for record, record_err in computed_array_iter_next(&it) {
			testing.expect_value(t, record_err, nil)
			append(&iterated, record)
		}
		if !testing.expect_value(t, len(iterated), 3) {
			return
		}
		for tag, i in mvar_stride_tags {
			record, record_err := computed_array_get(&records, i)
			testing.expect_value(t, record_err, nil)
			testing.expect_value(t, mvar_value_record_value_tag(record), tag)
			testing.expect_value(t, mvar_value_record_delta_set_outer_index(record), 0)
			testing.expect_value(t, mvar_value_record_delta_set_inner_index(record), u16(i))
			testing.expect_value(t, iterated[i], record)
		}
		_, past_err := computed_array_get(&records, 3)
		testing.expect(t, past_err != nil)
	}
}

// Each metric's delta at the far end of the axis, by both accessors.
@(private = "file")
expect_mvar_deltas :: proc(t: ^testing.T, stride: u16, loc := #caller_location) {
	mvar, mvar_err := font_read_read(Mvar, Font_Data{mvar_with_stride(stride)})
	if !testing.expect_value(t, mvar_err, nil, loc = loc) {
		return
	}
	testing.expect_value(t, mvar_value_record_size(&mvar), stride, loc = loc)
	coords := [?]font_types.F2_Dot14{f2(1)}
	instance, instance_ok := mvar_at(&mvar, coords[:])
	if !testing.expect(t, instance_ok, "a location away from the default", loc = loc) {
		return
	}
	for tag, i in mvar_stride_tags {
		rounded, rounded_ok := mvar_metric_delta(&mvar, tag, coords[:])
		testing.expect(t, rounded_ok, loc = loc)
		testing.expect_value(t, font_types.fixed_to_i32(rounded), mvar_stride_deltas[i], loc = loc)
		exact, exact_ok := mvar_instance_get(&instance, tag)
		testing.expect(t, exact_ok, loc = loc)
		testing.expect_value(t, font_types.f48_dot16_to_i32(exact), mvar_stride_deltas[i], loc = loc)
	}
}

@(test)
port__tables__mvar__tests__a_wide_value_record_size_still_finds_every_record :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Striding by the fixed record size rather than `valueRecordSize`
	// would read every record after the first at the wrong offset and
	// drop its delta.
	expect_mvar_deltas(t, 12)
}

@(test)
port__tables__mvar__tests__the_common_eight_byte_stride_agrees :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The same records at the spec's usual stride, through the same code.
	expect_mvar_deltas(t, 8)
}

@(test)
port__tables__mvar__tests__a_value_record_size_below_the_record_is_malformed :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `valueRecordSize` must be at least the defined record size; a smaller
	// one is rejected without reading past the array or panicking.
	bytes := mvar_with_stride(12)
	for size in u16(0) ..< 8 {
		bytes[6], bytes[7] = 0, u8(size)
		mvar, mvar_err := font_read_read(Mvar, Font_Data{bytes})
		if !testing.expect_value(t, mvar_err, nil) {
			return
		}
		testing.expect_value(t, mvar_value_record_size(&mvar), size)
		records := mvar_value_records(&mvar)
		testing.expect(t, computed_array_is_empty(&records))
		_, record_err := computed_array_get(&records, 0)
		testing.expect(t, record_err != nil)
		it := computed_array_iter(&records)
		_, _, more := computed_array_iter_next(&it)
		testing.expect(t, !more)
		coords := [?]font_types.F2_Dot14{f2(1)}
		_, delta_ok := mvar_metric_delta(&mvar, TAGS_HASC, coords[:])
		testing.expect(t, !delta_ok)
		instance, instance_ok := mvar_at(&mvar, coords[:])
		testing.expect(t, instance_ok)
		_, exact_ok := mvar_instance_get(&instance, TAGS_HASC)
		testing.expect(t, !exact_ok)
	}
}

@(test)
port__tables__mvar__tests__truncated_value_records_are_not_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	// All defined fields are present, but the last record's padding is cut off.
	mvar, mvar_err := font_read_read(Mvar, Font_Data{mvar_with_stride(12)[:12 + 3 * 12 - 1]})
	if !testing.expect_value(t, mvar_err, nil) {
		return
	}
	records := mvar_value_records(&mvar)
	testing.expect(t, computed_array_is_empty(&records))
	coords := [?]font_types.F2_Dot14{f2(1)}
	_, ok := mvar_metric_delta(&mvar, TAGS_HASC, coords[:])
	testing.expect(t, !ok)
}

// ---- cvar::tests ----

@(test)
port__tables__cvar__tests__scaled_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, CVAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	// Elements are ([coords], [deltas]) where deltas are fixed point
	// values.
	// These were generated by fancy printf debugging in FreeType.
	Case :: struct {
		coords: [2]f32,
		deltas: [120]i32,
	}
	// odinfmt: disable
	cases := [?]Case {
		{
			{0.5, 0.5},
			{
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 720896, 3276800, 1179648, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 622592, 0, 1179648, 0, 0, 0, 0, 0, 622592, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0,
			},
		},
		{
			{-0.5, 0.5},
			{
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, -1441792, -2162688, -1277952, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, -917504, 0, -1277952, 0, 0, 0, 0, 0, -720896, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0,
			},
		},
		{
			{0.5, -0.5},
			{
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 1900544, 2621440, 2129920, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 360448, 0, 1015808, 0, 0, 0, 0, 0, 524288, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0,
			},
		},
		{
			{-0.5, -0.5},
			{
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, -1212416, -2293760, -1130496, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, -1097728, 0, -1277952, 0, 0, 0, 0, 0, -737280, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0,
			},
		},
		{
			{-1.0, -1.0},
			{
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, -2490368, -4325376, -2490368, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, -1835008, 0, -2555904, 0, 0, 0, 0, 0, -1441792, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0,
			},
		},
		{
			{1.0, 1.0},
			{
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 1441792, 6553600, 2359296, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 1245184, 0, 2359296, 0, 0, 0, 0, 0, 1245184, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0,
			},
		},
		{
			{-1.0, 1.0},
			{
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, -2883584, -4325376, -2555904, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, -1835008, 0, -2555904, 0, 0, 0, 0, 0, -1441792, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0,
			},
		},
		{
			{1.0, -1.0},
			{
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 5636096, 4456448, 5636096, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 917504, 0, 1703936, 0, 0, 0, 0, 0, 917504, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
				0, 0, 0, 0, 0, 0, 0, 0,
			},
		},
	}
	// odinfmt: enable
	cvar, cvar_err := table_provider_expect_table(&font, Cvar)
	if !testing.expect_value(t, cvar_err, nil) {
		return
	}
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	axis_count := fvar_axis_count(&fvar)
	cvar_data, cvar_data_ok := cvar_variation_data(&cvar, axis_count)
	if !testing.expect(t, cvar_data_ok) {
		return
	}
	for &c in cases {
		coords := [2]font_types.F2_Dot14{f2(c.coords[0]), f2(c.coords[1])}
		deltas: [len(c.deltas)]i32
		tuples := tuple_variation_data_tuples(&cvar_data)
		for tuple in tuple_variation_iter_next(&tuples) {
			tuple := tuple
			scalar := tuple_variation_compute_scalar(&tuple, coords[:]) or_continue
			delta_iter := tuple_variation_deltas(&tuple)
			for delta in tuple_delta_iter_next(&delta_iter) {
				scaled_delta := cvt_delta_apply_scalar(delta, scalar)
				deltas[delta.position] += i32(scaled_delta)
			}
		}
		testing.expect(t, deltas == c.deltas)
	}
}

@(test)
port__tables__cvar__tests__raw_tuple_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, bytes, bytes_ok := standin_font(t, CVAR)
	if !bytes_ok {
		return
	}
	defer delete(bytes)
	cvar, cvar_err := table_provider_expect_table(&font, Cvar)
	if !testing.expect_value(t, cvar_err, nil) {
		return
	}
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expect_value(t, fvar_err, nil) {
		return
	}
	axis_count := fvar_axis_count(&fvar)
	cvar_data, cvar_data_ok := cvar_variation_data(&cvar, axis_count)
	if !testing.expect(t, cvar_data_ok) {
		return
	}
	// An array of slices of (point number, delta) pairs, one for each
	// tuple.
	// These were taken directly from the ttx
	Pair :: struct {
		position: u16,
		value:    i32,
	}
	// odinfmt: disable
	expected := [?][6]Pair {
		{{65, 8}, {66, -8}, {67, 8}, {85, -11}, {87, 0}, {93, -1}},
		{{65, -2}, {66, 8}, {67, -7}, {85, 11}, {87, 0}, {93, 1}},
		{{65, 56}, {66, -24}, {67, 42}, {85, 6}, {87, -10}, {93, -4}},
		{
			{65, -44},
			{66, -66},
			{67, -39},
			{85, -28},
			{87, -39},
			{93, -22},
		},
		{{65, 22}, {66, 100}, {67, 36}, {85, 19}, {87, 36}, {93, 19}},
		{{65, 8}, {66, 0}, {67, 8}, {85, -43}, {87, -49}, {93, -32}},
		{{65, -8}, {66, 0}, {67, -8}, {85, 11}, {87, 9}, {93, 1}},
		{{65, -80}, {66, 0}, {67, -90}, {85, -6}, {87, -47}, {93, 4}},
		{{65, -16}, {66, 0}, {67, -21}, {85, 28}, {87, 39}, {93, 22}},
		{
			{65, -46},
			{66, 0},
			{67, -22},
			{85, -19},
			{87, 35},
			{93, -19},
		},
		{{65, 2}, {66, 0}, {67, 7}, {85, -11}, {87, -9}, {93, -1}},
	}
	// odinfmt: enable
	count := 0
	tuples := tuple_variation_data_tuples(&cvar_data)
	for count < len(expected) {
		tuple := tuple_variation_iter_next(&tuples) or_break
		deltas := make([dynamic]Pair, context.temp_allocator)
		delta_iter := tuple_variation_deltas(&tuple)
		for delta in tuple_delta_iter_next(&delta_iter) {
			append(&deltas, Pair{delta.position, delta.value})
		}
		testing.expectf(t, slice.equal(deltas[:], expected[count][:]), "tuple %d: %v", count, deltas[:])
		count += 1
	}
	testing.expect_value(t, count, len(expected))
}

// ---- golden test: testdata/axis-tables-01 ----

// Variable macOS fonts, dumped after the corpus, used only when their
// SHA-256 matches.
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
	{
		name = "system-sfhebrew.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/SFHebrew.ttf",
		sha256 = "2e69b72734e849f93ca52c560ccf4bd7d70633bd36c7cdb5f8f59cb3b4d91462",
	},
	{
		name = "system-stixtwotext.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/STIXTwoText.ttf",
		sha256 = "7962b8b7811e6a896c9a91a0bccbb5241047770eb24d4997c5cb5fe21d5c0df2",
	},
	{
		name = "system-cjksymbolsfallback.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/CJKSymbolsFallback.ttc",
		sha256 = "289d207d6a8404c6ed7c8a8e88b30cbef6b748bcc2cc34c43ec574493c5b55e3",
	},
}

// The stand-ins and synthesized fonts of testdata/axis-tables-01.
BUILT_FONTS :: [?]string {
	VAZIRMATN_VAR,
	AVAR2_CHECKER,
	AMSTELVAR_AVAR2_A,
	CVAR,
	HVAR_WITH_TRUNCATED_ADVANCE_INDEX_MAP,
	CFF2_FONT,
	"synth-axes-a.ttf",
	"synth-axes-b.ttf",
	"synth-axes-c.ttf",
}

// Glyphs whose deltas are dumped one by one; the rest are hashed.
LISTED_GLYPHS :: 48
// Glyphs whose deltas are hashed, at most.
MAX_GLYPHS :: 4096
// Instances dumped per fvar.
MAX_INSTANCES :: 40
// Tuples dumped per cvar.
MAX_TUPLES :: 40
// Deltas dumped per cvar tuple.
MAX_DELTAS :: 64
// Length of the CVT `cvar_deltas` writes into.
CVT_LEN :: 400

// ---- text of values ----

error_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

range_text :: proc(r: Range(int)) -> string {
	return fmt.tprintf("%d..%d", r.start, r.end)
}

tag_text :: proc(tag: font_types.Tag) -> string {
	b := strings.builder_make(context.temp_allocator)
	font_types.tag_format(&b, tag)
	return strings.to_string(b)
}

opt_delta :: proc(v: Maybe(font_types.F48_Dot16)) -> string {
	if d, ok := v.?; ok {
		return fmt.tprintf("%d", i64(d))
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

fixed_list :: proc(values: []font_types.Fixed) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", i32(c))
	}
	return strings.to_string(b)
}

f2_values_text :: proc(values: []font_types.Big_Endian(font_types.F2_Dot14)) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", i16(font_types.big_endian_get(c)))
	}
	return strings.to_string(b)
}

// FNV-1a (64-bit): per value a 0 byte for nil, or 1 and its eight little-endian
// bytes.
Fnv :: struct {
	h: u64,
}

fnv_make :: proc() -> Fnv {
	return Fnv{0xcbf2_9ce4_8422_2325}
}

fnv_byte :: proc(f: ^Fnv, b: u8) {
	f.h ~= u64(b)
	f.h *= 0x0000_0100_0000_01b3
}

fnv_opt :: proc(f: ^Fnv, v: Maybe(i64)) {
	if x, ok := v.?; ok {
		fnv_byte(f, 1)
		u := u64(x)
		for i in 0 ..< 8 {
			fnv_byte(f, u8(u >> (8 * uint(i))))
		}
	} else {
		fnv_byte(f, 0)
	}
}

// The normalized coordinate sets every dump visits, for `axis_count` axes.
// Returns memory from the temp allocator.
coord_sets :: proc(axis_count: int) -> [][]font_types.F2_Dot14 {
	values := [5]f32{-1.0, -0.5, 0.0, 0.3, 1.0}
	sets := make([dynamic][]font_types.F2_Dot14, context.temp_allocator)
	append(&sets, []font_types.F2_Dot14{})
	for v in values {
		set := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
		slice.fill(set, f2(v))
		append(&sets, set)
	}
	for axis in 0 ..< min(axis_count, 4) {
		for v in ([4]f32{-1.0, -0.37, 0.61, 1.0}) {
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
	last := make([]font_types.F2_Dot14, 1, context.temp_allocator)
	last[0] = f2(0.7)
	append(&sets, last)
	return sets[:]
}

// User values tried on an axis: around and between its bounds. Returns
// memory from the temp allocator.
user_values :: proc(axis: Variation_Axis_Record) -> []font_types.Fixed {
	min_ := font_types.fixed_to_f64(variation_axis_record_min_value(axis))
	def := font_types.fixed_to_f64(variation_axis_record_default_value(axis))
	max_ := font_types.fixed_to_f64(variation_axis_record_max_value(axis))
	floats := [?]f64 {
		min_ - 1.0,
		min_,
		(min_ + def) / 2.0,
		def - 0.3,
		def,
		def + 0.7,
		(def + max_) / 3.0,
		max_,
		max_ + 25.0,
	}
	v := make([]font_types.Fixed, len(floats) + 2, context.temp_allocator)
	for x, i in floats {
		v[i] = fixed(x)
	}
	v[len(floats)] = font_types.Fixed(min(i32))
	v[len(floats) + 1] = font_types.Fixed(max(i32))
	return v
}

// Normalized coordinates tried on a segment map.
map_coords :: proc() -> []font_types.Fixed {
	floats := [?]f64{-2.0, -1.0, -0.8, -0.6667, -0.5, -0.25, -0.1, 0.0, 0.1, 0.2, 0.33, 0.5, 0.6, 0.8, 0.95, 1.0, 1.5}
	v := make([]font_types.Fixed, len(floats) + 4, context.temp_allocator)
	for x, i in floats {
		v[i] = fixed(x)
	}
	n := len(floats)
	v[n] = font_types.f2_dot14_to_fixed(f2(-0.6667))
	v[n + 1] = font_types.Fixed(i32(font_types.f2_dot14_to_fixed(f2(0.8))) + 1)
	v[n + 2] = font_types.Fixed(min(i32))
	v[n + 3] = font_types.Fixed(max(i32))
	return v
}

// ---- the dumps ----

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	font, font_err := font_ref_from_index(data, 0)
	if font_err != nil {
		golden_line(d, "font: %s", error_text(font_err))
		return
	}
	axis_count := dump_fvar(d, &font)
	dump_avar(d, &font)
	num_glyphs: u32
	if maxp, err := table_provider_expect_table(&font, Maxp); err == nil {
		num_glyphs = u32(maxp_num_glyphs(&maxp))
	}
	golden_line(d, "maxp num_glyphs %d", num_glyphs)
	sets := coord_sets(int(axis_count))
	dump_hvar(d, &font, num_glyphs, sets)
	dump_vvar(d, &font, num_glyphs, sets)
	dump_mvar(d, &font, sets)
	dump_cvar(d, &font, axis_count, sets)
}

dump_fvar :: proc(d: ^Golden_Dump, font: ^Font_Ref) -> u16 {
	fvar, fvar_err := table_provider_expect_table(font, Fvar)
	if fvar_err != nil {
		golden_line(d, "fvar: %s", error_text(fvar_err))
		return 0
	}
	v := fvar_version(&fvar)
	golden_line(
		d,
		"fvar version %d.%d offset %d axis_count %d axis_size %d instance_count %d instance_size %d min %s bytes %d",
		v.major,
		v.minor,
		u32(fvar_axis_instance_arrays_offset(&fvar)),
		fvar_axis_count(&fvar),
		fvar_axis_size(&fvar),
		fvar_instance_count(&fvar),
		fvar_instance_size(&fvar),
		range_text(fvar_min_byte_range(&fvar)),
		len(fvar_min_table_bytes(&fvar)),
	)
	if arrays, err := fvar_axis_instance_arrays(&fvar); err == nil {
		golden_line(
			d,
			"arrays axes %s instances %s min %s",
			range_text(axis_instance_arrays_axes_byte_range(&arrays)),
			range_text(axis_instance_arrays_instances_byte_range(&arrays)),
			range_text(axis_instance_arrays_min_byte_range(&arrays)),
		)
	} else {
		golden_line(d, "arrays: %s", error_text(err))
	}
	axes, axes_err := fvar_axes(&fvar)
	if axes_err != nil {
		golden_line(d, "axes: %s", error_text(axes_err))
		axes = nil
	}
	golden_line(d, "axes %d", len(axes))
	for &axis, i in axes {
		golden_line(
			d,
			"axis %d %s min %d default %d max %d flags %d name %d",
			i,
			tag_text(variation_axis_record_axis_tag(axis)),
			i32(variation_axis_record_min_value(axis)),
			i32(variation_axis_record_default_value(axis)),
			i32(variation_axis_record_max_value(axis)),
			variation_axis_record_flags(axis),
			u16(variation_axis_record_axis_name_id(axis)),
		)
		values := user_values(axis)
		normalized := make([]font_types.Fixed, len(values), context.temp_allocator)
		for value, j in values {
			normalized[j] = variation_axis_record_normalize(&axis, value)
		}
		golden_line(d, "  normalize %s -> %s", fixed_list(values), fixed_list(normalized))
	}
	if instances, err := fvar_instances(&fvar); err == nil {
		golden_line(d, "instances %d", instances.len)
		for i in 0 ..< min(instances.len, MAX_INSTANCES) + 1 {
			r, r_err := computed_array_get(&instances, i)
			if r_err != nil {
				golden_line(d, "instance %d: %s", i, error_text(r_err))
				continue
			}
			coords := make([]font_types.Fixed, len(r.coordinates), context.temp_allocator)
			for c, j in r.coordinates {
				coords[j] = font_types.big_endian_get(c)
			}
			ps := "none"
			if id, ok := r.post_script_name_id.?; ok {
				ps = fmt.tprintf("%d", u16(id))
			}
			golden_line(
				d,
				"instance %d subfamily %d flags %d coords %s ps %s",
				i,
				u16(r.subfamily_name_id),
				r.flags,
				fixed_list(coords),
				ps,
			)
		}
	} else {
		golden_line(d, "instances: %s", error_text(err))
	}
	avar, avar_err := table_provider_expect_table(font, Avar)
	dump_user_to_normalized(d, &fvar, axes, nil, "plain")
	if avar_err == nil {
		dump_user_to_normalized(d, &fvar, axes, &avar, "avar")
	}
	return fvar_axis_count(&fvar)
}

dump_user_to_normalized :: proc(
	d: ^Golden_Dump,
	fvar: ^Fvar,
	axes: []Variation_Axis_Record,
	avar: ^Avar,
	label: string,
) {
	n := len(axes)
	run :: proc(d: ^Golden_Dump, fvar: ^Fvar, avar: ^Avar, what: string, user: []Fvar_User_Coord, len_: int) {
		out := make([]font_types.F2_Dot14, len_, context.temp_allocator)
		slice.fill(out, font_types.F2_Dot14(0x1234))
		fvar_user_to_normalized(fvar, avar, user, out)
		golden_line(d, "  %s -> %s", what, coords_text(out))
	}
	golden_line(d, "user_to_normalized %s", label)
	run(d, fvar, avar, "none", nil, n)
	for axis in axes[:min(len(axes), 16)] {
		tag := variation_axis_record_axis_tag(axis)
		for v in user_values(axis) {
			user := [1]Fvar_User_Coord{{tag, v}}
			run(d, fvar, avar, fmt.tprintf("%s %d", tag_text(tag), i32(v)), user[:], n)
		}
	}
	mins := make([]Fvar_User_Coord, n, context.temp_allocator)
	maxs := make([]Fvar_User_Coord, n, context.temp_allocator)
	for a, i in axes {
		mins[i] = {variation_axis_record_axis_tag(a), variation_axis_record_min_value(a)}
		maxs[i] = {variation_axis_record_axis_tag(a), variation_axis_record_max_value(a)}
	}
	run(d, fvar, avar, "all min", mins, n)
	run(d, fvar, avar, "all max", maxs, n)
	mixed := make([dynamic]Fvar_User_Coord, context.temp_allocator)
	#reverse for m in maxs {
		append(&mixed, m)
	}
	append(&mixed, Fvar_User_Coord{font_types.Tag{'z', 'z', 'z', 'z'}, font_types.FIXED_ONE})
	if len(axes) > 0 {
		first := axes[0]
		append(&mixed, Fvar_User_Coord{variation_axis_record_axis_tag(first), variation_axis_record_min_value(first)})
	}
	run(d, fvar, avar, "mixed", mixed[:], n)
	run(d, fvar, avar, "max short", maxs, max(n - 1, 0))
	run(d, fvar, avar, "max long", maxs, n + 2)
}

dump_avar :: proc(d: ^Golden_Dump, font: ^Font_Ref) {
	avar, avar_err := table_provider_expect_table(font, Avar)
	if avar_err != nil {
		golden_line(d, "avar: %s", error_text(avar_err))
		return
	}
	v := avar_version(&avar)
	golden_line(
		d,
		"avar version %d.%d axis_count %d maps %s index_map_offset %s store_offset %s min %s bytes %d",
		v.major,
		v.minor,
		avar_axis_count(&avar),
		range_text(avar_axis_segment_maps_byte_range(&avar)),
		range_text(avar_axis_index_map_offset_byte_range(&avar)),
		range_text(avar_var_store_offset_byte_range(&avar)),
		range_text(avar_min_byte_range(&avar)),
		len(avar_min_table_bytes(&avar)),
	)
	maps := avar_axis_segment_maps(&avar)
	it := var_len_array_iter(&maps)
	for i := 0; i < 80; i += 1 {
		segment_map, err := var_len_array_iter_next(&it) or_break
		if err != nil {
			golden_line(d, "map %d: %s", i, error_text(err))
			continue
		}
		pairs := strings.builder_make(context.temp_allocator)
		for m, j in segment_map.axis_value_maps {
			if j > 0 {
				strings.write_byte(&pairs, ',')
			}
			fmt.sbprintf(&pairs, "%d:%d", i16(axis_value_map_from_coordinate(m)), i16(axis_value_map_to_coordinate(m)))
		}
		golden_line(
			d,
			"map %d count %d [%s]",
			i,
			segment_maps_position_map_count(&segment_map),
			strings.to_string(pairs),
		)
		coords := map_coords()
		applied := make([]font_types.Fixed, len(coords), context.temp_allocator)
		for c, j in coords {
			applied[j] = segment_maps_apply(&segment_map, c)
		}
		golden_line(d, "  apply %s -> %s", fixed_list(coords), fixed_list(applied))
	}
	for i in ([4]int{0, 1, 3, 200}) {
		segment_map, err, ok := var_len_array_get(&maps, i)
		switch {
		case !ok:
			golden_line(d, "get %d none", i)
		case err != nil:
			golden_line(d, "get %d: %s", i, error_text(err))
		case:
			golden_line(d, "get %d count %d", i, segment_maps_position_map_count(&segment_map))
		}
	}
	offset_text :: proc(offset: font_types.Nullable(font_types.Offset32), ok: bool) -> string {
		if ok {
			return fmt.tprintf("%d", u32(offset.offset))
		}
		return "none"
	}
	golden_line(
		d,
		"index_map_offset %s store_offset %s",
		offset_text(avar_axis_index_map_offset(&avar)),
		offset_text(avar_var_store_offset(&avar)),
	)
	index_map, index_map_err, index_map_some := avar_axis_index_map(&avar)
	switch {
	case !index_map_some:
		golden_line(d, "index_map none")
	case index_map_err != nil:
		golden_line(d, "index_map: %s", error_text(index_map_err))
	case:
		entries := strings.builder_make(context.temp_allocator)
		for i in 0 ..< u32(12) {
			if i > 0 {
				strings.write_byte(&entries, ',')
			}
			if ix, err := delta_set_index_map_get(&index_map, i); err == nil {
				fmt.sbprintf(&entries, "%d:%d", ix.outer, ix.inner)
			} else {
				strings.write_string(&entries, error_text(err))
			}
		}
		golden_line(d, "index_map %s", strings.to_string(entries))
	}
	store, store_err, store_some := avar_var_store(&avar)
	switch {
	case !store_some:
		golden_line(d, "store none")
	case store_err != nil:
		golden_line(d, "store: %s", error_text(store_err))
	case:
		golden_line(d, "store format %d", item_variation_store_format(&store))
	}
}

mapping_text :: proc(m: Delta_Set_Index_Map, err: Read_Error, ok: bool) -> string {
	m := m
	if !ok {
		return "none"
	}
	if err != nil {
		return error_text(err)
	}
	switch &v in m {
	case Delta_Set_Index_Map_Format0:
		return fmt.tprintf("format0 count %d", delta_set_index_map_format0_map_count(&v))
	case Delta_Set_Index_Map_Format1:
		return fmt.tprintf("format1 count %d", delta_set_index_map_format1_map_count(&v))
	}
	return ""
}

store_text :: proc(s: Item_Variation_Store, err: Read_Error) -> string {
	s := s
	if err != nil {
		return error_text(err)
	}
	return fmt.tprintf("format %d", item_variation_store_format(&s))
}

// One accessor of HVAR or VVAR: its delta per glyph at a location, with the
// location's scalars (none: plain).
Delta_Accessor :: struct($T: typeid) {
	name: string,
	f:    proc(
		table: ^T,
		glyph_id: font_types.Glyph_Id,
		coords: []font_types.F2_Dot14,
		scalars: []font_types.Fixed,
	) -> (
		delta: font_types.F48_Dot16,
		ok: bool,
	),
}

// One accessor of HVAR or VVAR: its delta per glyph at each location, plain
// and with the location's scalars (all, half, none).
dump_deltas :: proc(
	d: ^Golden_Dump,
	sets: [][]font_types.F2_Dot14,
	num_glyphs: u32,
	table: ^$T,
	compute_scalars: proc(table: ^T, coords: []font_types.F2_Dot14, out: []font_types.Fixed) -> int,
	accessors: []Delta_Accessor(T),
) {
	for coords in sets {
		buf: [512]font_types.Fixed
		slice.fill(buf[:], font_types.Fixed(0x5555))
		written := compute_scalars(table, coords, buf[:])
		golden_line(d, "at %s scalars %d [%s]", coords_text(coords), written, fixed_list(buf[:min(written, 24)]))
		for accessor in accessors {
			h := fnv_make()
			listed := strings.builder_make(context.temp_allocator)
			count := min(num_glyphs + 2, MAX_GLYPHS)
			for raw_gid in 0 ..< count {
				gid := font_types.Glyph_Id(raw_gid)
				plain := some_delta(accessor.f(table, gid, coords, nil))
				for scalars in ([2][]font_types.Fixed{buf[:written], buf[:written / 2]}) {
					with := some_delta(accessor.f(table, gid, coords, scalars))
					if with != plain {
						gid_text := strings.builder_make(context.temp_allocator)
						font_types.glyph_id_format(&gid_text, gid)
						golden_line(
							d,
							"  %s %s scalars differ: %s %s",
							accessor.name,
							strings.to_string(gid_text),
							opt_delta(plain),
							opt_delta(with),
						)
					}
				}
				bits: Maybe(i64)
				if v, ok := plain.?; ok {
					bits = i64(v)
				}
				fnv_opt(&h, bits)
				if raw_gid < LISTED_GLYPHS {
					if raw_gid > 0 {
						strings.write_byte(&listed, ',')
					}
					strings.write_string(&listed, opt_delta(plain))
				}
			}
			for raw_gid in ([3]u32{0x1_0000, 0x10_0000, max(u32)}) {
				bits: Maybe(i64)
				if v, ok := accessor.f(table, font_types.Glyph_Id(raw_gid), coords, nil); ok {
					bits = i64(v)
				}
				fnv_opt(&h, bits)
			}
			golden_line(d, "  %s hash %016x [%s]", accessor.name, h.h, strings.to_string(listed))
		}
	}
}

dump_hvar :: proc(d: ^Golden_Dump, font: ^Font_Ref, num_glyphs: u32, sets: [][]font_types.F2_Dot14) {
	hvar, hvar_err := table_provider_expect_table(font, Hvar)
	if hvar_err != nil {
		golden_line(d, "HVAR: %s", error_text(hvar_err))
		return
	}
	v := hvar_version(&hvar)
	golden_line(
		d,
		"HVAR version %d.%d store %s advance %s lsb %s rsb %s min %s",
		v.major,
		v.minor,
		store_text(hvar_item_variation_store(&hvar)),
		mapping_text(hvar_advance_width_mapping(&hvar)),
		mapping_text(hvar_lsb_mapping(&hvar)),
		mapping_text(hvar_rsb_mapping(&hvar)),
		range_text(hvar_min_byte_range(&hvar)),
	)
	accessors := [?]Delta_Accessor(Hvar) {
		{"advance", hvar_advance_delta_with_scalars},
		{"lsb", hvar_lsb_delta_with_scalars},
		{"rsb", hvar_rsb_delta_with_scalars},
	}
	dump_deltas(d, sets, num_glyphs, &hvar, hvar_compute_scalars, accessors[:])
	g := font_types.Glyph_Id(1)
	c := sets[len(sets) / 2]
	golden_line(
		d,
		"plain advance %s lsb %s rsb %s",
		opt_delta(some_delta(hvar_advance_delta(&hvar, g, c))),
		opt_delta(some_delta(hvar_lsb_delta(&hvar, g, c))),
		opt_delta(some_delta(hvar_rsb_delta(&hvar, g, c))),
	)
}

dump_vvar :: proc(d: ^Golden_Dump, font: ^Font_Ref, num_glyphs: u32, sets: [][]font_types.F2_Dot14) {
	vvar, vvar_err := table_provider_expect_table(font, Vvar)
	if vvar_err != nil {
		golden_line(d, "VVAR: %s", error_text(vvar_err))
		return
	}
	v := vvar_version(&vvar)
	golden_line(
		d,
		"VVAR version %d.%d store %s advance %s tsb %s bsb %s vorg %s min %s",
		v.major,
		v.minor,
		store_text(vvar_item_variation_store(&vvar)),
		mapping_text(vvar_advance_height_mapping(&vvar)),
		mapping_text(vvar_tsb_mapping(&vvar)),
		mapping_text(vvar_bsb_mapping(&vvar)),
		mapping_text(vvar_v_org_mapping(&vvar)),
		range_text(vvar_min_byte_range(&vvar)),
	)
	accessors := [?]Delta_Accessor(Vvar) {
		{"advance", vvar_advance_delta_with_scalars},
		{"tsb", vvar_tsb_delta_with_scalars},
		{"bsb", vvar_bsb_delta_with_scalars},
		{"vorg", vvar_v_origin_y_delta_with_scalars},
	}
	dump_deltas(d, sets, num_glyphs, &vvar, vvar_compute_scalars, accessors[:])
	g := font_types.Glyph_Id(1)
	c := sets[len(sets) / 2]
	golden_line(
		d,
		"plain advance %s tsb %s bsb %s vorg %s",
		opt_delta(some_delta(vvar_advance_delta(&vvar, g, c))),
		opt_delta(some_delta(vvar_tsb_delta(&vvar, g, c))),
		opt_delta(some_delta(vvar_bsb_delta(&vvar, g, c))),
		opt_delta(some_delta(vvar_v_origin_y_delta(&vvar, g, c))),
	)
}

// The MVAR tags every dump asks for: those of `TAGS_*`, then "zzzz" and
// "    ".
@(rodata)
mvar_tags := [?]font_types.Tag {
	{'h', 'a', 's', 'c'},
	{'h', 'd', 's', 'c'},
	{'h', 'l', 'g', 'p'},
	{'h', 'c', 'l', 'a'},
	{'h', 'c', 'l', 'd'},
	{'v', 'a', 's', 'c'},
	{'v', 'd', 's', 'c'},
	{'v', 'l', 'g', 'p'},
	{'h', 'c', 'r', 's'},
	{'h', 'c', 'r', 'n'},
	{'h', 'c', 'o', 'f'},
	{'v', 'c', 'r', 's'},
	{'v', 'c', 'r', 'n'},
	{'v', 'c', 'o', 'f'},
	{'x', 'h', 'g', 't'},
	{'c', 'p', 'h', 't'},
	{'s', 'b', 'x', 'o'},
	{'s', 'b', 'y', 'o'},
	{'s', 'b', 'x', 's'},
	{'s', 'b', 'y', 's'},
	{'s', 'p', 'x', 'o'},
	{'s', 'p', 'y', 'o'},
	{'s', 'p', 'x', 's'},
	{'s', 'p', 'y', 's'},
	{'s', 't', 'r', 's'},
	{'s', 't', 'r', 'o'},
	{'u', 'n', 'd', 's'},
	{'u', 'n', 'd', 'o'},
	{'g', 's', 'p', '0'},
	{'g', 's', 'p', '1'},
	{'g', 's', 'p', '2'},
	{'g', 's', 'p', '3'},
	{'g', 's', 'p', '4'},
	{'g', 's', 'p', '5'},
	{'g', 's', 'p', '6'},
	{'g', 's', 'p', '7'},
	{'g', 's', 'p', '8'},
	{'g', 's', 'p', '9'},
	{'z', 'z', 'z', 'z'},
	{' ', ' ', ' ', ' '},
}

dump_mvar :: proc(d: ^Golden_Dump, font: ^Font_Ref, sets: [][]font_types.F2_Dot14) {
	mvar, mvar_err := table_provider_expect_table(font, Mvar)
	if mvar_err != nil {
		golden_line(d, "MVAR: %s", error_text(mvar_err))
		return
	}
	v := mvar_version(&mvar)
	store := "none"
	if s, s_err, ok := mvar_item_variation_store(&mvar); ok {
		store = store_text(s, s_err)
	}
	golden_line(
		d,
		"MVAR version %d.%d record_size %d count %d store_offset %d store %s min %s",
		v.major,
		v.minor,
		mvar_value_record_size(&mvar),
		mvar_value_record_count(&mvar),
		u32(mvar_item_variation_store_offset(&mvar).offset),
		store,
		range_text(mvar_min_byte_range(&mvar)),
	)
	records := strings.builder_make(context.temp_allocator)
	value_records := mvar_value_records(&mvar)
	for i in 0 ..< value_records.len {
		r := computed_array_get(&value_records, i) or_continue
		if i > 0 {
			strings.write_byte(&records, ',')
		}
		fmt.sbprintf(
			&records,
			"%s:%d:%d",
			tag_text(mvar_value_record_value_tag(r)),
			mvar_value_record_delta_set_outer_index(r),
			mvar_value_record_delta_set_inner_index(r),
		)
	}
	golden_line(d, "records [%s]", strings.to_string(records))
	for coords in sets {
		instance, has_instance := mvar_at(&mvar, coords)
		parts := strings.builder_make(context.temp_allocator)
		first := true
		for tag in mvar_tags {
			exact := "-"
			if has_instance {
				exact = opt_delta(some_delta(mvar_instance_get(&instance, tag)))
			}
			rounded := "none"
			if value, ok := mvar_metric_delta(&mvar, tag, coords); ok {
				rounded = fmt.tprintf("%d", i32(value))
			}
			if exact != "none" && exact != "-" || rounded != "none" {
				if !first {
					strings.write_byte(&parts, ' ')
				}
				first = false
				fmt.sbprintf(&parts, "%s=%s/%s", tag_text(tag), exact, rounded)
			}
		}
		golden_line(
			d,
			"at %s instance %s %s",
			coords_text(coords),
			"some" if has_instance else "none",
			strings.to_string(parts),
		)
	}
}

dump_cvar :: proc(d: ^Golden_Dump, font: ^Font_Ref, axis_count: u16, sets: [][]font_types.F2_Dot14) {
	cvar, cvar_err := table_provider_expect_table(font, Cvar)
	if cvar_err != nil {
		golden_line(d, "cvar: %s", error_text(cvar_err))
		return
	}
	v := cvar_version(&cvar)
	data_text: string
	if data, err := cvar_data(&cvar); err == nil {
		data_text = fmt.tprintf("%d", len(data.bytes))
	} else {
		data_text = error_text(err)
	}
	count := cvar_tuple_variation_count(&cvar)
	golden_line(
		d,
		"cvar version %d.%d count %d shared %v data_offset %d data %s headers %s min %s",
		v.major,
		v.minor,
		tuple_variation_count_count(count),
		tuple_variation_count_shared_point_numbers(count),
		u32(cvar_data_offset(&cvar)),
		data_text,
		range_text(cvar_tuple_variation_headers_byte_range(&cvar)),
		range_text(cvar_min_byte_range(&cvar)),
	)
	for axes in ([2]u16{axis_count, axis_count + 1}) {
		var_data, ok := cvar_variation_data(&cvar, axes)
		if !ok {
			golden_line(d, "variation_data %d none", axes)
			continue
		}
		golden_line(d, "variation_data %d", axes)
		tuples := tuple_variation_data_tuples(&var_data)
		for i in 0 ..< MAX_TUPLES {
			tuple := tuple_variation_iter_next(&tuples) or_break
			peak := tuple_variation_peak(&tuple)
			inter := "none"
			start, has_start := tuple_variation_intermediate_start(&tuple)
			end, has_end := tuple_variation_intermediate_end(&tuple)
			if has_start && has_end {
				inter = fmt.tprintf("[%s]..[%s]", f2_values_text(start.values), f2_values_text(end.values))
			}
			deltas := strings.builder_make(context.temp_allocator)
			delta_iter := tuple_variation_deltas(&tuple)
			for j in 0 ..< MAX_DELTAS {
				delta := tuple_delta_iter_next(&delta_iter) or_break
				if j > 0 {
					strings.write_byte(&deltas, ',')
				}
				fmt.sbprintf(&deltas, "%d:%d", delta.position, delta.value)
			}
			golden_line(
				d,
				"tuple %d peak [%s] inter %s deltas [%s]",
				i,
				f2_values_text(peak.values),
				inter,
				strings.to_string(deltas),
			)
			scalars := strings.builder_make(context.temp_allocator)
			for c, j in sets {
				if j > 0 {
					strings.write_byte(&scalars, ',')
				}
				if s, s_ok := tuple_variation_compute_scalar(&tuple, c); s_ok {
					fmt.sbprintf(&scalars, "%d", i32(s))
				} else {
					strings.write_string(&scalars, "none")
				}
			}
			golden_line(d, "  scalars %s", strings.to_string(scalars))
		}
	}
	for coords in sets {
		cvt: [CVT_LEN]i32
		r := cvar_deltas(&cvar, axis_count, coords, cvt[:])
		nonzero := strings.builder_make(context.temp_allocator)
		first := true
		for value, i in cvt {
			if value == 0 {
				continue
			}
			if !first {
				strings.write_byte(&nonzero, ',')
			}
			first = false
			fmt.sbprintf(&nonzero, "%d:%d", i, value)
		}
		golden_line(
			d,
			"deltas at %s %s [%s]",
			coords_text(coords),
			"some" if r else "none",
			strings.to_string(nonzero),
		)
	}
	// A CVT too short for the deltas: only the entries it holds change.
	short := [3]i32{7, 7, 7}
	coords := make([]font_types.F2_Dot14, int(axis_count), context.temp_allocator)
	slice.fill(coords, f2(1.0))
	r := cvar_deltas(&cvar, axis_count, coords, short[:])
	golden_line(d, "deltas short %s [%d,%d,%d]", "some" if r else "none", short[0], short[1], short[2])
}

@(test)
port__tables__axis_tables_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	entries := make([dynamic]Golden_Entry, context.allocator)
	defer delete(entries)
	append(&entries, ..golden_corpus[:])
	append(&entries, ..extra_fonts[:])
	for entry in entries {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("axis-tables-01/%s.axes.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
	for name in BUILT_FONTS {
		data := read_axes_testdata(t, name) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("axis-tables-01/%s.axes.txt", name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}
