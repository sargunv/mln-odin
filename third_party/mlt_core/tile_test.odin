#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

merge_kinds :: proc(t: ^testing.T, a, b, expected: Prop_Kind) {
	testing.expect_value(t, prop_kind_merge(a, b), expected)
	testing.expect_value(t, prop_kind_merge(b, a), expected)
}

@(test)
port__tile__tests__merge_kinds__case_1_same_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .I32, .I32, .I32)
}

@(test)
port__tile__tests__merge_kinds__case_2_signed_widths :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .I8, .I32, .I64)
}

@(test)
port__tile__tests__merge_kinds__case_3_unsigned_widths :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .U8, .U32, .U64)
}

@(test)
port__tile__tests__merge_kinds__case_4_signed_with_unsigned :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .I64, .U64, .I64)
}

@(test)
port__tile__tests__merge_kinds__case_5_small_signed_with_unsigned :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .I8, .U8, .I64)
}

@(test)
port__tile__tests__merge_kinds__case_6_floats :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .F32, .F64, .F64)
}

@(test)
port__tile__tests__merge_kinds__case_7_int_with_float :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .U8, .F32, .F64)
}

@(test)
port__tile__tests__merge_kinds__case_8_bool_with_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .Bool, .I64, .Str)
}

@(test)
port__tile__tests__merge_kinds__case_9_str_with_float :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_kinds(t, .Str, .F64, .Str)
}

// `expected` borrows its string.
coerce_to_kind :: proc(t: ^testing.T, value: Prop_Value_Ref, kind: Prop_Kind, expected: Prop_Value) {
	expected := expected
	got := prop_value_ref_coerce(value, kind)
	defer prop_value_destroy(&got)
	testing.expectf(t, prop_value_equal(&got, &expected), "got %v, expected %v", got, expected)
}

@(test)
port__tile__tests__coerce_to_kind__case_01_same_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i32(-3), .I32, Prop_Value_I32(-3))
}

@(test)
port__tile__tests__coerce_to_kind__case_02_widen_signed :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i8(-3), .I64, Prop_Value_I64(-3))
}

@(test)
port__tile__tests__coerce_to_kind__case_03_unsigned_into_signed :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u64(7), .I64, Prop_Value_I64(7))
}

@(test)
port__tile__tests__coerce_to_kind__case_04_u64_above_i64_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, max(u64), .I64, Prop_Value_I64(nil))
}

@(test)
port__tile__tests__coerce_to_kind__case_05_negative_into_u64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i64(-1), .U64, Prop_Value_U64(nil))
}

@(test)
port__tile__tests__coerce_to_kind__case_06_narrowing_out_of_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i32(300), .U8, Prop_Value_U8(nil))
}

@(test)
port__tile__tests__coerce_to_kind__case_07_f32_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, f32(0.5), .F64, Prop_Value_F64(0.5))
}

@(test)
port__tile__tests__coerce_to_kind__case_08_int_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i64(-2), .F64, Prop_Value_F64(-2.0))
}

@(test)
port__tile__tests__coerce_to_kind__case_09_u64_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u64(1) << 63, .F64, Prop_Value_F64(9.223_372_036_854_776e18))
}

@(test)
port__tile__tests__coerce_to_kind__case_10_bool_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, true, .Str, Prop_Value_Str("true"))
}

@(test)
port__tile__tests__coerce_to_kind__case_11_int_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i64(-12), .Str, Prop_Value_Str("-12"))
}

@(test)
port__tile__tests__coerce_to_kind__case_12_f32_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, f32(1.5), .Str, Prop_Value_Str("1.5"))
}

@(test)
port__tile__tests__coerce_to_kind__case_13_str_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, "a", .Str, Prop_Value_Str("a"))
}

@(test)
port__tile__tests__coerce_to_kind__case_14_str_into_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, "1", .I64, Prop_Value_I64(nil))
}

@(test)
port__tile__tests__coerce_to_kind__case_15_f64_into_f32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, f64(1.0), .F32, Prop_Value_F32(nil))
}

@(test)
port__tile__tests__coerce_to_kind__case_16_u8_into_i8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u8(127), .I8, Prop_Value_I8(127))
}

@(test)
port__tile__tests__coerce_to_kind__case_17_u32_into_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u32(7), .I32, Prop_Value_I32(7))
}

@(test)
port__tile__tests__coerce_to_kind__case_18_i32_into_u32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i32(7), .U32, Prop_Value_U32(7))
}

@(test)
port__tile__tests__coerce_to_kind__case_19_i8_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i8(-1), .F64, Prop_Value_F64(-1.0))
}

@(test)
port__tile__tests__coerce_to_kind__case_20_u8_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u8(1), .F64, Prop_Value_F64(1.0))
}

@(test)
port__tile__tests__coerce_to_kind__case_21_i32_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i32(-3), .F64, Prop_Value_F64(-3.0))
}

@(test)
port__tile__tests__coerce_to_kind__case_22_u32_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u32(3), .F64, Prop_Value_F64(3.0))
}

@(test)
port__tile__tests__coerce_to_kind__case_23_bool_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, true, .F64, Prop_Value_F64(nil))
}

@(test)
port__tile__tests__coerce_to_kind__case_24_str_into_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, "1.5", .F64, Prop_Value_F64(nil))
}

@(test)
port__tile__tests__coerce_to_kind__case_25_i8_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i8(-8), .Str, Prop_Value_Str("-8"))
}

@(test)
port__tile__tests__coerce_to_kind__case_26_u8_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u8(8), .Str, Prop_Value_Str("8"))
}

@(test)
port__tile__tests__coerce_to_kind__case_27_i32_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, i32(-32), .Str, Prop_Value_Str("-32"))
}

@(test)
port__tile__tests__coerce_to_kind__case_28_u32_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u32(32), .Str, Prop_Value_Str("32"))
}

@(test)
port__tile__tests__coerce_to_kind__case_29_u64_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, u64(64), .Str, Prop_Value_Str("64"))
}

@(test)
port__tile__tests__coerce_to_kind__case_30_f64_into_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	coerce_to_kind(t, f64(0.25), .Str, Prop_Value_Str("0.25"))
}

// `expected` borrows its string.
ref_into_owned_keeps_kind :: proc(t: ^testing.T, value: Prop_Value_Ref, kind: Prop_Kind, expected: Prop_Value) {
	expected := expected
	testing.expect_value(t, prop_value_ref_kind(value), kind)
	got := prop_value_from_prop_value_ref(value)
	defer prop_value_destroy(&got)
	testing.expectf(t, prop_value_equal(&got, &expected), "got %v, expected %v", got, expected)
}

@(test)
port__tile__tests__ref_into_owned_keeps_kind__case_1_bool :: proc(t: ^testing.T) {
	testkit.begin(t)
	ref_into_owned_keeps_kind(t, true, .Bool, Prop_Value_Bool(true))
}

@(test)
port__tile__tests__ref_into_owned_keeps_kind__case_2_u8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	ref_into_owned_keeps_kind(t, u8(1), .U8, Prop_Value_U8(1))
}

@(test)
port__tile__tests__ref_into_owned_keeps_kind__case_3_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	ref_into_owned_keeps_kind(t, "x", .Str, Prop_Value_Str("x"))
}

// Takes ownership of `properties`' values (strings from the context
// allocator). Free the feature with `tile_feature_destroy`.
point_feature :: proc(properties: []Prop_Value) -> Tile_Feature {
	feature := tile_feature_make(geo_types.Geometry(i32)(geo_types.point_make(i32(0), i32(0))))
	append(&feature.properties, ..properties)
	return feature
}

// `err`'s message, in temp memory.
error_text :: proc(err: Mlt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, err)
	return strings.to_string(b)
}

@(test)
port__tile__tests__tile_layer_constructor_rejects_empty_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, err := tile_layer_make("", 4096)
	defer tile_layer_destroy(&layer)
	_, ok := err.(Mlt_Error_Missing_Layer_Name)
	testing.expectf(t, ok, "got %v", err)
}

@(test)
port__tile__tests__tile_layer_constructor_rejects_zero_extent :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, err := tile_layer_make("layer", 0)
	defer tile_layer_destroy(&layer)
	e, ok := err.(Mlt_Error_Invalid_Extent)
	testing.expectf(t, ok && e == 0, "got %v", err)
}

@(test)
port__tile__tests__add_property_rejects_duplicate_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, err := tile_layer_make("layer", 4096)
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, err, nil)
	_, add_err := tile_layer_add_property(&layer, "name", .Str)
	testing.expect_value(t, add_err, nil)
	_, again := tile_layer_add_property(&layer, "name", .Str)
	testing.expect(t, again != nil)
	testing.expect_value(
		t,
		error_text(again),
		"duplicate column name name: the property column repeats the property column",
	)
}

@(test)
port__tile__tests__from_parts_allows_empty_property_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Real MVT tiles contain empty keys.
	names := make([dynamic]string)
	append(&names, strings.clone(""))
	layer, err := tile_layer_from_parts("layer", 4096, names, make([dynamic]Tile_Feature))
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, err, nil)
}

@(test)
port__tile__tests__from_parts_rejects_duplicate_property_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := make([dynamic]string)
	append(&names, strings.clone("dup"), strings.clone("dup"))
	layer, err := tile_layer_from_parts("layer", 4096, names, make([dynamic]Tile_Feature))
	defer tile_layer_destroy(&layer)
	testing.expect(t, err != nil)
	testing.expect_value(
		t,
		error_text(err),
		"duplicate column name dup: the property column repeats the property column",
	)
}

@(test)
port__tile__tests__push_feature_validates_property_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, err := tile_layer_make("layer", 4096)
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, err, nil)
	_, add_err := tile_layer_add_property(&layer, "name", .Str)
	testing.expect_value(t, add_err, nil)
	push_err := tile_layer_push_feature(&layer, point_feature({}))
	e, ok := push_err.(Mlt_Error_Property_Length_Mismatch)
	testing.expectf(t, ok, "got %v", push_err)
	testing.expect_value(t, e, Mlt_Error_Property_Length_Mismatch{expected = 1, actual = 0})
}

@(test)
port__tile__tests__push_feature_validates_property_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, err := tile_layer_make("layer", 4096)
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, err, nil)
	_, add_err := tile_layer_add_property(&layer, "flag", .Bool)
	testing.expect_value(t, add_err, nil)
	first := tile_layer_push_feature(&layer, point_feature({Prop_Value_Bool(true)}))
	testing.expect_value(t, first, nil)
	push_err := tile_layer_push_feature(&layer, point_feature({Prop_Value_I32(1)}))
	e, ok := push_err.(Mlt_Error_Property_Kind_Mismatch)
	testing.expectf(t, ok, "got %v", push_err)
	testing.expect_value(t, e, Mlt_Error_Property_Kind_Mismatch{index = 0, expected = .Bool, actual = .I32})
}

@(test)
port__tile__tests__declared_property_kind_is_enforced_for_first_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, err := tile_layer_make("layer", 4096)
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, err, nil)
	_, add_err := tile_layer_add_property(&layer, "flag", .Bool)
	testing.expect_value(t, add_err, nil)
	push_err := tile_layer_push_feature(&layer, point_feature({Prop_Value_I32(1)}))
	e, ok := push_err.(Mlt_Error_Property_Kind_Mismatch)
	testing.expectf(t, ok, "got %v", push_err)
	testing.expect_value(t, e, Mlt_Error_Property_Kind_Mismatch{index = 0, expected = .Bool, actual = .I32})
}

@(test)
port__tile__tests__with_id_is_new_with_that_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry := geo_types.Geometry(i32)(geo_types.point_make(i32(1), i32(2)))
	expected := tile_feature_make(geo_types.geometry_clone(&geometry))
	defer tile_feature_destroy(&expected)
	expected.id = 7
	got := tile_feature_with_id(geometry, 7)
	defer tile_feature_destroy(&got)
	testing.expect(t, tile_feature_equal(&got, &expected))
}

@(test)
port__tile__tests__from_parts_rejects_a_feature_with_another_property_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := make([dynamic]Tile_Feature)
	append(&features, point_feature({Prop_Value_I32(1)}))
	names := make([dynamic]string)
	append(&names, strings.clone("a"), strings.clone("b"))
	layer, err := tile_layer_from_parts("layer", 4096, names, features)
	defer tile_layer_destroy(&layer)
	e, ok := err.(Mlt_Error_Property_Length_Mismatch)
	testing.expectf(t, ok, "got %v", err)
	testing.expect_value(t, e, Mlt_Error_Property_Length_Mismatch{expected = 2, actual = 1})
}

@(test)
port__tile__tests__set_property_rejects_an_unknown_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, err := tile_layer_make("layer", 4096)
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, err, nil)
	key, add_err := tile_layer_add_property(&layer, "a", .I32)
	testing.expect_value(t, add_err, nil)
	feature := point_feature({})
	defer tile_feature_destroy(&feature)
	set_err := tile_feature_set_property(&feature, key, Prop_Value_I32(1))
	e, ok := set_err.(Mlt_Error_Unknown_Property)
	testing.expectf(t, ok, "got %v", set_err)
	testing.expect_value(t, e, Mlt_Error_Unknown_Property{index = 0, count = 0})
}

@(test)
port__tile__tests__set_property_rejects_a_value_of_another_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, err := tile_layer_make("layer", 4096)
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, err, nil)
	key, add_err := tile_layer_add_property(&layer, "a", .I32)
	testing.expect_value(t, add_err, nil)
	feature := point_feature({Prop_Value_I32(nil)})
	defer tile_feature_destroy(&feature)
	set_err := tile_feature_set_property(&feature, key, Prop_Value_Str(strings.clone("x")))
	e, ok := set_err.(Mlt_Error_Property_Kind_Mismatch)
	testing.expectf(t, ok, "got %v", set_err)
	testing.expect_value(t, e, Mlt_Error_Property_Kind_Mismatch{index = 0, expected = .I32, actual = .Str})
}

@(test)
port__tile__tests__builder_uses_declared_property_kind_for_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder, err := tile_layer_builder("layer", 4096)
	defer tile_layer_builder_destroy(&builder)
	testing.expect_value(t, err, nil)
	flag, add_err := tile_layer_builder_add_property(&builder, "flag", .Bool)
	testing.expect_value(t, add_err, nil)
	feature := tile_layer_builder_feature(&builder, geo_types.Geometry(i32)(geo_types.point_make(i32(0), i32(0))))
	defer tile_feature_builder_destroy(&feature)
	_, prop_err := tile_feature_builder_property(&feature, flag, Prop_Value_Bool(true))
	testing.expect_value(t, prop_err, nil)
	testing.expect_value(t, tile_feature_builder_finish(&feature), nil)
	layer := tile_layer_builder_finish(&builder)
	defer tile_layer_destroy(&layer)

	expected := Prop_Value(Prop_Value_Bool(true))
	features := layer.features[:]
	if !testing.expect_value(t, len(features), 1) {
		return
	}
	properties := features[0].properties[:]
	if !testing.expect_value(t, len(properties), 1) {
		return
	}
	testing.expect(t, prop_value_equal(&properties[0], &expected))
}

// The `<call> => <result>` lines of testdata/encoder01.txt whose call starts
// with `op`. Returns the file's bytes, which the lines borrow; free them with
// `delete`.
Golden_Line :: struct {
	args:     string,
	expected: string,
}

read_golden :: proc(t: ^testing.T, op: string) -> (data: []u8, lines: []Golden_Line, ok: bool) {
	path := testkit.package_file("testdata/encoder01.txt")
	read_err: os.Error
	data, read_err = os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return nil, nil, false
	}
	list := make([dynamic]Golden_Line, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		call, _, expected := strings.partition(line, " => ")
		name, _, args := strings.partition(call, " ")
		if name == op {
			append(&list, Golden_Line{args = args, expected = expected})
		}
	}
	return data, list[:], true
}

// The `Prop_Kind` whose lowercase name is `name`.
kind_from_name :: proc(name: string) -> (kind: Prop_Kind, ok: bool) {
	for k in Prop_Kind {
		if prop_kind_static_strs[k] == name {
			return k, true
		}
	}
	return {}, false
}

// A value as the golden writes it: `<kind>:<payload>`, integers in decimal,
// floats as their bits in hex, strings as their bytes in hex. A string
// result is in temp memory.
parse_ref :: proc(text: string) -> (value: Prop_Value_Ref, ok: bool) {
	kind, _, payload := strings.partition(text, ":")
	switch kind {
	case "bool":
		return payload == "true", true
	case "i8":
		return i8(strconv.parse_i64(payload) or_return), true
	case "u8":
		return u8(strconv.parse_u64(payload) or_return), true
	case "i32":
		return i32(strconv.parse_i64(payload) or_return), true
	case "u32":
		return u32(strconv.parse_u64(payload) or_return), true
	case "i64":
		return strconv.parse_i64(payload) or_return, true
	case "u64":
		return strconv.parse_u64(payload) or_return, true
	case "f32":
		return transmute(f32)u32(strconv.parse_u64_of_base(payload, 16) or_return), true
	case "f64":
		return transmute(f64)(strconv.parse_u64_of_base(payload, 16) or_return), true
	case "str":
		bytes := make([]u8, len(payload) / 2, context.temp_allocator)
		for &b, i in bytes {
			b = u8(strconv.parse_u64_of_base(payload[2 * i:][:2], 16) or_return)
		}
		return string(bytes), true
	}
	return {}, false
}

// `parse_ref`'s format, in temp memory.
ref_text :: proc(value: Prop_Value_Ref) -> string {
	switch v in value {
	case bool:
		return fmt.tprintf("bool:%v", v)
	case i8:
		return fmt.tprintf("i8:%d", v)
	case u8:
		return fmt.tprintf("u8:%d", v)
	case i32:
		return fmt.tprintf("i32:%d", v)
	case u32:
		return fmt.tprintf("u32:%d", v)
	case i64:
		return fmt.tprintf("i64:%d", v)
	case u64:
		return fmt.tprintf("u64:%d", v)
	case f32:
		return fmt.tprintf("f32:%08x", transmute(u32)v)
	case f64:
		return fmt.tprintf("f64:%016x", transmute(u64)v)
	case string:
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "str:")
		for c in transmute([]u8)v {
			fmt.sbprintf(&b, "%02x", c)
		}
		return strings.to_string(b)
	}
	return ""
}

// A value as the golden writes it, `<kind>:none` for a null. In temp memory.
value_text :: proc(value: ^Prop_Value) -> string {
	if r, ok := prop_value_ref(value); ok {
		return ref_text(r)
	}
	return fmt.tprintf("%s:none", prop_kind_static_strs[prop_kind_from_prop_value(value)])
}

// `prop_value_ref_coerce` of every value of the corpus to every kind.
@(test)
port__tile__coerce_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "coerce")
	defer delete(data)
	if !ok {
		return
	}
	for line in lines {
		ref_arg, _, kind_arg := strings.partition(line.args, " ")
		value, value_ok := parse_ref(ref_arg)
		kind, kind_ok := kind_from_name(kind_arg)
		if !testing.expectf(t, value_ok && kind_ok, "bad golden line: coerce %s", line.args) {
			continue
		}
		got := prop_value_ref_coerce(value, kind)
		text := value_text(&got)
		prop_value_destroy(&got)
		testing.expectf(
			t,
			text == line.expected,
			"coerce %s\n  got      %s\n  expected %s",
			line.args,
			text,
			line.expected,
		)
	}
	testing.expect_value(t, len(lines), 740)
}

// `stored_ring_len` of open, closed and degenerate rings.
@(test)
port__tile__stored_ring_len_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "ring")
	defer delete(data)
	if !ok {
		return
	}
	for line in lines {
		ring := geo_types.Line_String(i32) {
			coords = make([dynamic][2]i32, context.temp_allocator),
		}
		if line.args != "." {
			points := line.args
			for point in strings.split_iterator(&points, ",") {
				x_text, _, y_text := strings.partition(point, ":")
				x, x_ok := strconv.parse_i64(x_text)
				y, y_ok := strconv.parse_i64(y_text)
				testing.expectf(t, x_ok && y_ok, "bad golden line: ring %s", line.args)
				append(&ring.coords, [2]i32{i32(x), i32(y)})
			}
		}
		got := fmt.tprintf("%d", stored_ring_len(&ring))
		testing.expectf(
			t,
			got == line.expected,
			"ring %s\n  got      %s\n  expected %s",
			line.args,
			got,
			line.expected,
		)
	}
	testing.expect_value(t, len(lines), 7)
}

// `ok`, or `!` and `err`'s text, in temp memory.
result_text :: proc(err: Mlt_Error) -> string {
	if err == nil {
		return "ok"
	}
	return fmt.tprintf("!%s", error_text(err))
}

// The oracle's script of layer checks, each step's name and result.
@(test)
port__tile__layer_checks_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "layer")
	defer delete(data)
	if !ok {
		return
	}
	got := make([dynamic]Golden_Line, context.temp_allocator)
	step :: proc(got: ^[dynamic]Golden_Line, name: string, err: Mlt_Error) {
		append(got, Golden_Line{args = name, expected = result_text(err)})
	}
	point :: proc() -> geo_types.Geometry(i32) {
		return geo_types.point_make(i32(1), i32(2))
	}

	{
		l, err := tile_layer_make("", 4096)
		step(&got, "new_empty_name", err)
		tile_layer_destroy(&l)
	}
	{
		l, err := tile_layer_make("l", 0)
		step(&got, "new_zero_extent", err)
		tile_layer_destroy(&l)
	}
	{
		l, err := tile_layer_make("l", 1)
		step(&got, "new", err)
		tile_layer_destroy(&l)
	}
	layer, layer_err := tile_layer_make("l", 4096)
	defer tile_layer_destroy(&layer)
	testing.expect_value(t, layer_err, nil)
	{
		_, err := tile_layer_add_property(&layer, "a", .I32)
		step(&got, "add_a", err)
	}
	{
		_, err := tile_layer_add_property(&layer, "", .Str)
		step(&got, "add_empty", err)
	}
	{
		_, err := tile_layer_add_property(&layer, "a", .Bool)
		step(&got, "add_a_again", err)
	}
	step(&got, "push_none", tile_layer_push_feature(&layer, tile_feature_make(point())))
	b, b_err := tile_layer_builder("b", 4096)
	defer tile_layer_builder_destroy(&b)
	testing.expect_value(t, b_err, nil)
	flag, flag_err := tile_layer_builder_add_property(&b, "flag", .Bool)
	testing.expect_value(t, flag_err, nil)
	fb := tile_layer_builder_feature(&b, point())
	defer tile_feature_builder_destroy(&fb)
	{
		_, err := tile_feature_builder_property(&fb, flag, Prop_Value_I32(1))
		step(&got, "builder_wrong_kind", err)
	}
	{
		_, err := tile_feature_builder_property(&fb, flag, Prop_Value_Bool(nil))
		step(&got, "builder_right_kind", err)
	}
	step(&got, "builder_finish", tile_feature_builder_finish(&fb))
	other := tile_feature_make(point())
	defer tile_feature_destroy(&other)
	step(&got, "set_unknown_key", tile_feature_set_property(&other, flag, Prop_Value_Bool(true)))

	if !testing.expect_value(t, len(lines), len(got)) {
		return
	}
	for line, i in lines {
		testing.expect_value(t, got[i].args, line.args)
		testing.expectf(
			t,
			got[i].expected == line.expected,
			"layer %s\n  got      %s\n  expected %s",
			line.args,
			got[i].expected,
			line.expected,
		)
	}
	testing.expect_value(t, len(lines), 11)
}

// ---------------------------------------------------------------------------
// Copies and equality of the tile model.

// A layer of two features, one of each column kind that owns memory and one
// that does not.
two_features :: proc(t: ^testing.T, loc := #caller_location) -> Tile_Layer {
	builder, err := tile_layer_builder("layer", 4096)
	testing.expect_value(t, err, nil, loc = loc)
	name, name_err := tile_layer_builder_add_property(&builder, "name", .Str)
	testing.expect_value(t, name_err, nil, loc = loc)
	rank, rank_err := tile_layer_builder_add_property(&builder, "rank", .F64)
	testing.expect_value(t, rank_err, nil, loc = loc)
	{
		feature := tile_layer_builder_feature(&builder, geo_types.Geometry(i32)(geo_types.point_make(i32(1), i32(2))))
		tile_feature_builder_id(&feature, 7)
		_, prop_err := tile_feature_builder_property(&feature, name, Prop_Value_Str(strings.clone("x")))
		testing.expect_value(t, prop_err, nil, loc = loc)
		_, prop_err = tile_feature_builder_property(&feature, rank, Prop_Value_F64(1.5))
		testing.expect_value(t, prop_err, nil, loc = loc)
		testing.expect_value(t, tile_feature_builder_finish(&feature), nil, loc = loc)
	}
	line := geo_types.line_string_from_iter([][2]i32{{0, 0}, {5, 5}})
	feature := tile_layer_builder_feature(&builder, line)
	testing.expect_value(t, tile_feature_builder_finish(&feature), nil, loc = loc)
	return tile_layer_builder_finish(&builder)
}

@(test)
port__tile__a_cloned_layer_equals_its_source_until_a_part_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := two_features(t)
	defer tile_layer_destroy(&layer)

	differs :: proc(
		t: ^testing.T,
		layer: ^Tile_Layer,
		what: string,
		edit: proc(copy_: ^Tile_Layer),
		loc := #caller_location,
	) {
		copy_ := tile_layer_clone(layer)
		defer tile_layer_destroy(&copy_)
		testing.expectf(t, tile_layer_equal(&copy_, layer), "%s: a clone is equal", what, loc = loc)
		edit(&copy_)
		testing.expectf(t, !tile_layer_equal(&copy_, layer), "%s", what, loc = loc)
		testing.expectf(t, !tile_layer_equal(layer, &copy_), "%s, the other way", what, loc = loc)
	}
	differs(t, &layer, "name", proc(l: ^Tile_Layer) {
		delete(l.name, l.allocator)
		l.name = strings.clone("other", l.allocator)
	})
	differs(t, &layer, "extent", proc(l: ^Tile_Layer) {l.extent = Extent(512)})
	differs(t, &layer, "column name", proc(l: ^Tile_Layer) {
		delete(l.property_names[1], l.allocator)
		l.property_names[1] = strings.clone("rang", l.allocator)
	})
	differs(t, &layer, "column names", proc(l: ^Tile_Layer) {delete(pop(&l.property_names), l.allocator)})
	differs(t, &layer, "column kind", proc(l: ^Tile_Layer) {l.property_kinds[1] = .F32})
	differs(t, &layer, "column kinds", proc(l: ^Tile_Layer) {pop(&l.property_kinds)})
	differs(t, &layer, "features", proc(l: ^Tile_Layer) {
		last := pop(&l.features)
		tile_feature_destroy(&last)
	})
	differs(t, &layer, "id", proc(l: ^Tile_Layer) {l.features[0].id = 8})
	differs(t, &layer, "no id", proc(l: ^Tile_Layer) {l.features[0].id = nil})
	differs(t, &layer, "geometry", proc(l: ^Tile_Layer) {
		(&l.features[1].geometry.(geo_types.Line_String(i32))).coords[1].x = 6
	})
	differs(t, &layer, "values", proc(l: ^Tile_Layer) {pop(&l.features[0].properties)})
	differs(t, &layer, "string", proc(l: ^Tile_Layer) {
		prop_value_destroy(&l.features[0].properties[0], l.allocator)
		l.features[0].properties[0] = Prop_Value_Str(strings.clone("y", l.allocator))
	})
	differs(t, &layer, "null", proc(l: ^Tile_Layer) {
		prop_value_destroy(&l.features[0].properties[0], l.allocator)
	})
	differs(t, &layer, "number", proc(l: ^Tile_Layer) {l.features[0].properties[1] = Prop_Value_F64(1.25)})
	// A null `F64` is not a null `F32`.
	differs(t, &layer, "kind of a null", proc(l: ^Tile_Layer) {l.features[1].properties[1] = Prop_Value_F32(nil)})
	// A NaN equals nothing, not even itself.
	nan := Prop_Value(Prop_Value_F64(transmute(f64)u64(0x7ff8_0000_0000_0000)))
	testing.expect(t, !prop_value_equal(&nan, &nan))
	zero, negative := Prop_Value(Prop_Value_F64(0.0)), Prop_Value(Prop_Value_F64(-0.0))
	testing.expect(t, prop_value_equal(&zero, &negative))
}

@(test)
port__tile__a_column_added_after_features_is_null_in_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := two_features(t)
	defer tile_layer_destroy(&layer)
	key, err := tile_layer_add_property(&layer, "late", .I32)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, int(key), 2)
	for &feature in layer.features {
		properties := feature.properties[:]
		if testing.expect_value(t, len(properties), 3) {
			testing.expect_value(t, properties[2], Prop_Value(Prop_Value_I32(nil)))
		}
	}
	testing.expect_value(t, tile_feature_set_property(&layer.features[0], key, Prop_Value_I32(5)), nil)
	// A value for a column the feature does not have is freed.
	unknown := tile_feature_set_property(&layer.features[0], Property_Key(9), Prop_Value_Str(strings.clone("x")))
	testing.expect_value(t, unknown, Mlt_Error(Mlt_Error_Unknown_Property{index = 9, count = 3}))
	// A second value replaces the first, whose string is freed.
	testing.expect_value(
		t,
		tile_feature_set_property(&layer.features[0], Property_Key(0), Prop_Value_Str(strings.clone("z"))),
		nil,
	)
	testing.expect_value(t, layer.features[0].properties[0], Prop_Value(Prop_Value_Str("z")))
}

@(test)
port__tile__builders_like_a_layer_copy_its_columns_and_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := two_features(t)
	defer tile_layer_destroy(&layer)
	builder := tile_layer_builder_like(&layer)
	defer tile_layer_builder_destroy(&builder)
	keys, err := tile_layer_builder_add_properties_like(&builder, &layer)
	defer delete(keys)
	testing.expect_value(t, err, nil)
	if !testing.expect_value(t, len(keys), 2) {
		return
	}
	for &feature in layer.features {
		row := tile_layer_builder_feature_like(&builder, &feature)
		defer tile_feature_builder_destroy(&row)
		testing.expect_value(t, row.feature.properties[0], Prop_Value(Prop_Value_Str(nil)))
		for key, i in keys {
			value := prop_value_clone(&feature.properties[i])
			_, prop_err := tile_feature_builder_property(&row, key, value)
			testing.expect_value(t, prop_err, nil)
		}
		testing.expect_value(t, tile_feature_builder_finish(&row), nil)
	}
	again, again_err := tile_layer_builder_add_properties_like(&builder, &layer)
	testing.expect(t, again == nil)
	testing.expect_value(
		t,
		error_text(again_err),
		"duplicate column name name: the property column repeats the property column",
	)

	// Only the second column repeats a name.
	half, half_err := tile_layer_builder("half", 512)
	defer tile_layer_builder_destroy(&half)
	testing.expect_value(t, half_err, nil)
	_, half_err = tile_layer_builder_add_property(&half, "rank", .I32)
	testing.expect_value(t, half_err, nil)
	again, again_err = tile_layer_builder_add_properties_like(&half, &layer)
	testing.expect(t, again == nil && again_err != nil)

	// An unfinished feature frees its values.
	row := tile_layer_builder_feature_like(&builder, &layer.features[1])
	_, prop_err := tile_feature_builder_property(&row, keys[0], Prop_Value_Str(strings.clone("dropped")))
	testing.expect_value(t, prop_err, nil)
	tile_feature_builder_destroy(&row)

	copy_ := tile_layer_builder_finish(&builder)
	defer tile_layer_destroy(&copy_)
	testing.expect(t, tile_layer_equal(&copy_, &layer))
}

@(test)
port__tile__from_parts_checks_the_layers_name_and_extent :: proc(t: ^testing.T) {
	testkit.begin(t)
	parts :: proc() -> (names: [dynamic]string, features: [dynamic]Tile_Feature) {
		append(&names, strings.clone("a"))
		append(&features, point_feature({Prop_Value_Str(strings.clone("x"))}))
		return
	}
	names, features := parts()
	_, err := tile_layer_from_parts("", 4096, names, features)
	_, ok := err.(Mlt_Error_Missing_Layer_Name)
	testing.expectf(t, ok, "got %v", err)
	names, features = parts()
	_, err = tile_layer_from_parts("l", 0, names, features)
	_, ok = err.(Mlt_Error_Invalid_Extent)
	testing.expectf(t, ok, "got %v", err)

	// A value past the layer's columns reads as none.
	layer := two_features(t)
	defer tile_layer_destroy(&layer)
	testing.expect(t, testkit.maybe(tile_layer_property(&layer, 0, 1)) != nil)
	testing.expect(t, testkit.maybe(tile_layer_property(&layer, 0, 2)) == nil)
}

@(test)
port__tile__vertex_moves_clone_and_compare_by_their_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	order :: proc(values: []int) -> Vertex_Moves {
		out := make([dynamic]int)
		append(&out, ..values)
		return out
	}
	moved, other, shorter := order({1, 0, 2}), order({1, 2, 0}), order({1, 0})
	defer vertex_moves_destroy(&moved)
	defer vertex_moves_destroy(&other)
	defer vertex_moves_destroy(&shorter)
	kept := Vertex_Moves(Vertex_Moves_Kept{})
	copy_ := vertex_moves_clone(&moved)
	defer vertex_moves_destroy(&copy_)
	kept_copy := vertex_moves_clone(&kept)
	testing.expect(t, vertex_moves_equal(&copy_, &moved))
	testing.expect(t, vertex_moves_equal(&kept_copy, &kept))
	testing.expect(t, !vertex_moves_equal(&moved, &other))
	testing.expect(t, !vertex_moves_equal(&moved, &shorter))
	testing.expect(t, !vertex_moves_equal(&moved, &kept))
	testing.expect(t, !vertex_moves_equal(&kept, &moved))
}
