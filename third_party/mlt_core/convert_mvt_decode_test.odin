#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import fast_mvt "mln:third_party/fast_mvt"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

POINT_AT_1_1 :: []u64{9, 2, 2}

expect_error_text :: proc(t: ^testing.T, err: Mlt_Error, expected: string, loc := #caller_location) {
	if !testing.expect(t, err != nil, "expected an error", loc = loc) {
		return
	}
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, err)
	testing.expect_value(t, strings.to_string(b), expected, loc)
}

destroy_layers :: proc(layers: ^[dynamic]Tile_Layer) {
	support.destroy_all(layers[:], tile_layer_destroy)
	delete(layers^)
	layers^ = nil
}

expect_props :: proc(t: ^testing.T, got: []Prop_Value, expected: []Prop_Value, loc := #caller_location) {
	if !testing.expectf(
		t,
		len(got) == len(expected),
		"%d properties, expected %d",
		len(got),
		len(expected),
		loc = loc,
	) {
		return
	}
	for i in 0 ..< len(got) {
		testing.expectf(
			t,
			prop_value_equal(&got[i], &expected[i]),
			"property %d: got %v, expected %v",
			i,
			got[i],
			expected[i],
			loc = loc,
		)
	}
}

expect_names :: proc(t: ^testing.T, got: []string, expected: []string, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(expected), "%v, expected %v", got, expected, loc = loc) {
		return
	}
	for i in 0 ..< len(got) {
		testing.expect_value(t, got[i], expected[i], loc)
	}
}

malformed_tags_are_reported :: proc(t: ^testing.T, tags: []u32, expected: string) {
	data := mvt_with_tags(tags)
	defer delete(data)
	layers, err := mvt_to_tile_layers(data[:])
	defer destroy_layers(&layers)
	// "malformed tags must error"
	expect_error_text(t, err, expected)
}

@(test)
port__convert__mvt__decode__tests__malformed_tags_are_reported__case_1_key_index_past_the_key_list :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	malformed_tags_are_reported(t, {5, 0}, "MVT error: invalid key index 5")
}

@(test)
port__convert__mvt__decode__tests__malformed_tags_are_reported__case_2_value_index_past_the_value_list :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	malformed_tags_are_reported(t, {0, 9}, "MVT error: invalid value index 9")
}

@(test)
port__convert__mvt__decode__tests__malformed_tags_are_reported__case_3_odd_tag_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	malformed_tags_are_reported(t, {0}, "MVT error: invalid feature tags length: 1")
}

a_column_takes_the_type_that_holds_every_value :: proc(
	t: ^testing.T,
	values: []fast_mvt.Mvt_Value,
	expected: []Prop_Value,
) {
	got := single_column(t, values)
	defer {
		support.destroy_list(&got, prop_value_destroy)
	}
	expect_props(t, got[:], expected)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_01_signed_then_unsigned :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{fast_mvt.Mvt_Value_S_Int(-1), u64(7)},
		{Prop_Value_I64(-1), Prop_Value_I64(7)},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_02_unsigned_then_signed :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{u64(7), fast_mvt.Mvt_Value_S_Int(-1)},
		{Prop_Value_I64(7), Prop_Value_I64(-1)},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_03_int_then_sint :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{fast_mvt.Mvt_Value_Int(min(i64)), fast_mvt.Mvt_Value_S_Int(3)},
		{Prop_Value_I64(min(i64)), Prop_Value_I64(3)},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_04_unsigned_only :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{u64(7), max(u64)},
		{Prop_Value_U64(7), Prop_Value_U64(max(u64))},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_05_float_only :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(t, {f32(1.5)}, {Prop_Value_F32(1.5)})
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_06_float_then_double :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(t, {f32(1.5), f64(2.5)}, {Prop_Value_F64(1.5), Prop_Value_F64(2.5)})
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_07_double_then_float :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(t, {f64(2.5), f32(1.5)}, {Prop_Value_F64(2.5), Prop_Value_F64(1.5)})
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_08_double_then_int :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{f64(2.5), fast_mvt.Mvt_Value_Int(-3)},
		{Prop_Value_F64(2.5), Prop_Value_F64(-3.0)},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_09_sint_then_float :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{fast_mvt.Mvt_Value_S_Int(-3), f32(1.5)},
		{Prop_Value_F64(-3.0), Prop_Value_F64(1.5)},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_10_uint_then_float :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(t, {u64(7), f32(1.5)}, {Prop_Value_F64(7.0), Prop_Value_F64(1.5)})
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_11_unsigned_signed_then_double :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{max(u64), fast_mvt.Mvt_Value_S_Int(-1), f64(0.5)},
		{
			// `max(u64)` rounds to 2^64.
			Prop_Value_F64(f64(1 << 64)),
			Prop_Value_F64(-1.0),
			Prop_Value_F64(0.5),
		},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_12_bool_only :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(t, {true, false}, {Prop_Value_Bool(true), Prop_Value_Bool(false)})
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_13_string_only :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(t, {"x"}, {Prop_Value_Str("x")})
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_14_bool_then_int :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{true, fast_mvt.Mvt_Value_Int(5)},
		{Prop_Value_Str("true"), Prop_Value_Str("5")},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_15_double_then_string :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(t, {f64(1.5), "x"}, {Prop_Value_Str("1.5"), Prop_Value_Str("x")})
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_16_null_between_bools :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(
		t,
		{true, fast_mvt.Mvt_Value_Null{}, false},
		{Prop_Value_Bool(true), Prop_Value_Bool(nil), Prop_Value_Bool(false)},
	)
}

@(test)
port__convert__mvt__decode__tests__a_column_takes_the_type_that_holds_every_value__case_17_null_only :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_column_takes_the_type_that_holds_every_value(t, {fast_mvt.Mvt_Value_Null{}}, {Prop_Value_Str(nil)})
}

@(test)
port__convert__mvt__decode__tests__an_unsigned_value_past_i64_max_clashes_with_its_signed_column :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	data := mvt_with_values({fast_mvt.Mvt_Value_S_Int(-1), max(u64)})
	defer delete(data)
	layers, err := mvt_to_tile_layers(data[:])
	defer destroy_layers(&layers)
	// "the string fallback leaves the column mixed"
	expect_error_text(t, err, "property 0 kind mismatch: expected I64, got Str")
}

@(test)
port__convert__mvt__decode__tests__missing_properties_become_typed_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []fast_mvt.Mvt_Value{fast_mvt.Mvt_Value_Int(1), u64(2), f32(1.5), f64(2.5), true, "x"}
	messages := make([dynamic][dynamic]u8, 0, len(values))
	defer {
		for m in messages {
			delete(m)
		}
		delete(messages)
	}
	for &v in values {
		append(&messages, value_message(&v))
	}
	every_key := make([dynamic]u32)
	defer delete(every_key)
	for i in u32(0) ..< 6 {
		append(&every_key, i, i)
	}
	body := layer_body(
		transmute([]u8)string("l"),
		4096,
		{"i", "u", "f", "d", "b", "s"},
		messages[:],
		{{nil, every_key[:], POINT_AT_1_1}, {nil, {}, POINT_AT_1_1}},
	)
	data := mvt_tile({body})
	delete(body)
	defer delete(data)

	layers := both_paths(t, data[:])
	defer destroy_layers(&layers)
	if len(layers) != 1 {
		testing.expectf(t, false, "expected one layer, got %d", len(layers))
		return
	}
	layer := &layers[0]
	expect_names(t, layer.property_names[:], {"i", "u", "f", "d", "b", "s"})
	expect_props(
		t,
		layer.features[0].properties[:],
		{
			Prop_Value_I64(1),
			Prop_Value_U64(2),
			Prop_Value_F32(1.5),
			Prop_Value_F64(2.5),
			Prop_Value_Bool(true),
			Prop_Value_Str("x"),
		},
	)
	expect_props(
		t,
		layer.features[1].properties[:],
		{
			Prop_Value_I64(nil),
			Prop_Value_U64(nil),
			Prop_Value_F32(nil),
			Prop_Value_F64(nil),
			Prop_Value_Bool(nil),
			Prop_Value_Str(nil),
		},
	)
}

@(test)
port__convert__mvt__decode__tests__column_order_follows_first_use_not_the_key_list :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []fast_mvt.Mvt_Value{"1", "2", "3"}
	messages := make([dynamic][dynamic]u8, 0, len(values))
	defer {
		for m in messages {
			delete(m)
		}
		delete(messages)
	}
	for &v in values {
		append(&messages, value_message(&v))
	}
	body := layer_body(
		transmute([]u8)string("l"),
		4096,
		{"b", "a", "c"},
		messages[:],
		{{nil, {2, 2, 0, 0}, POINT_AT_1_1}, {nil, {1, 1}, POINT_AT_1_1}},
	)
	data := mvt_tile({body})
	delete(body)
	defer delete(data)

	layers := both_paths(t, data[:])
	defer destroy_layers(&layers)
	if len(layers) != 1 {
		testing.expectf(t, false, "expected one layer, got %d", len(layers))
		return
	}
	layer := &layers[0]
	expect_names(t, layer.property_names[:], {"c", "b", "a"})
	expect_props(t, layer.features[0].properties[:], {Prop_Value_Str("3"), Prop_Value_Str("1"), Prop_Value_Str(nil)})
	expect_props(t, layer.features[1].properties[:], {Prop_Value_Str(nil), Prop_Value_Str(nil), Prop_Value_Str("2")})
}

@(test)
port__convert__mvt__decode__tests__each_layer_keeps_its_own_name_extent_and_columns :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := two_layer_tile()
	defer delete(data)
	layers := both_paths(t, data[:])
	defer destroy_layers(&layers)
	if !testing.expect_value(t, len(layers), 2) {
		return
	}
	testing.expect_value(t, layers[0].name, "roads")
	testing.expect_value(t, u32(layers[0].extent), 4096)
	expect_names(t, layers[0].property_names[:], {"n"})
	testing.expect_value(t, layers[1].name, "water")
	testing.expect_value(t, u32(layers[1].extent), 512)
	expect_names(t, layers[1].property_names[:], {"z"})
	expect_props(t, layers[0].features[0].properties[:], {Prop_Value_Str("a")})
	expect_props(t, layers[1].features[0].properties[:], {Prop_Value_I64(3)})
}

@(test)
port__convert__mvt__decode__tests__a_layer_without_features_has_no_columns :: proc(t: ^testing.T) {
	testkit.begin(t)
	body := layer_body(transmute([]u8)string("l"), 4096, {}, {}, {})
	data := mvt_tile({body})
	delete(body)
	defer delete(data)
	layers := both_paths(t, data[:])
	defer destroy_layers(&layers)
	if len(layers) != 1 {
		testing.expectf(t, false, "expected one layer, got %d", len(layers))
		return
	}
	layer := &layers[0]
	expect_names(t, layer.property_names[:], {})
	testing.expect_value(t, len(layer.features), 0)
}

@(test)
port__convert__mvt__decode__tests__feature_ids_survive_both_conversions :: proc(t: ^testing.T) {
	testkit.begin(t)
	body := layer_body(transmute([]u8)string("l"), 4096, {}, {}, {{u64(7), {}, POINT_AT_1_1}, {nil, {}, POINT_AT_1_1}})
	data := mvt_tile({body})
	delete(body)
	defer delete(data)
	layers := both_paths(t, data[:])
	defer destroy_layers(&layers)
	if !testing.expect_value(t, len(layers), 1) {
		return
	}
	features := layers[0].features[:]
	if !testing.expect_value(t, len(features), 2) {
		return
	}
	testing.expect_value(t, features[0].id, Maybe(u64)(7))
	testing.expect_value(t, features[1].id, nil)
}

@(test)
port__convert__mvt__decode__tests__a_zero_extent_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	body := layer_body(transmute([]u8)string("l"), 0, {}, {}, {})
	data := mvt_tile({body})
	delete(body)
	defer delete(data)
	layers, err := mvt_to_tile_layers(data[:])
	defer destroy_layers(&layers)
	// "zero extent must error"
	expect_error_text(t, err, "invalid extent: 0")
}

@(test)
port__convert__mvt__decode__tests__a_truncated_geometry_is_reported :: proc(t: ^testing.T) {
	testkit.begin(t)
	body := layer_body(transmute([]u8)string("l"), 4096, {}, {}, {{nil, {}, {9}}})
	data := mvt_tile({body})
	delete(body)
	defer delete(data)
	layers, err := mvt_to_tile_layers(data[:])
	defer destroy_layers(&layers)
	// "truncated geometry must error"
	expect_error_text(t, err, "MVT error: invalid geometry command stream")
}

@(test)
port__convert__mvt__decode__tests__a_layer_without_a_name_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	unnamed := mvt_layer({}, {{}}, transmute([]u8)string("k"), {})
	defer delete(unnamed)
	layers, err := mvt_to_tile_layers(unnamed[:])
	defer destroy_layers(&layers)
	// "borrowed conversion must error"
	expect_error_text(t, err, "MVT error: missing required layer name")
	collection, collection_err := mvt_to_feature_collection(unnamed[:])
	defer feature_collection_destroy(&collection)
	// "feature collection must error"
	expect_error_text(t, collection_err, "MVT error: missing required layer name")

}

@(test)
port__convert__mvt__decode__tests__unreadable_tile_bytes_are_reported :: proc(t: ^testing.T) {
	testkit.begin(t)
	bad := []u8{0xff}
	layers, err := mvt_to_tile_layers(bad)
	defer destroy_layers(&layers)
	_, is_mvt := err.(Mlt_Error_Mvt)
	testing.expect(t, is_mvt)
	collection, collection_err := mvt_to_feature_collection(bad)
	defer feature_collection_destroy(&collection)
	_, is_mvt = collection_err.(Mlt_Error_Mvt)
	testing.expect(t, is_mvt)
}

@(test)
port__convert__mvt__decode__tests__an_empty_tile_holds_no_layers_and_no_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers, err := mvt_to_tile_layers({})
	defer destroy_layers(&layers)
	testing.expect_value(t, err, nil) // "convert"
	testing.expect_value(t, len(layers), 0)
	collection, collection_err := mvt_to_feature_collection({})
	defer feature_collection_destroy(&collection)
	testing.expect_value(t, collection_err, nil) // "convert"
	testing.expect_value(t, collection.ty, "FeatureCollection")
	testing.expect_value(t, len(collection.features), 0)
}

@(test)
port__convert__mvt__decode__tests__every_feature_carries_its_own_layer_name_and_extent :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := two_layer_tile()
	defer delete(data)
	collection, err := mvt_to_feature_collection(data[:])
	defer feature_collection_destroy(&collection)
	testing.expect_value(t, err, nil) // "convert"
	//   {"type":"Feature","properties":{"_extent":4096,"_layer":"roads","n":"a"},"geometry":{"type":"Point","coordinates":[1,1]}},
	//   {"type":"Feature","properties":{"_extent":512,"_layer":"water","z":3},"geometry":{"type":"Point","coordinates":[1,1]}}]}
	testing.expect_value(t, collection.ty, "FeatureCollection")
	if !testing.expect_value(t, len(collection.features), 2) {
		return
	}
	expected_properties := [2]string {
		`{"_extent":4096,"_layer":"roads","n":"a"}`,
		`{"_extent":512,"_layer":"water","z":3}`,
	}
	for &f, i in collection.features {
		testing.expect_value(t, f.ty, "Feature")
		testing.expect_value(t, f.id, nil)
		b := strings.builder_make(context.temp_allocator)
		serde_json.value_format(&b, serde_json.Value(f.properties))
		testing.expect_value(t, strings.to_string(b), expected_properties[i])
		point, is_point := f.geometry.(geo_types.Point(i32))
		testing.expect(t, is_point)
		testing.expect_value(t, point.coord, [2]i32{1, 1})
	}
}

@(test)
port__convert__mvt__decode__tests__a_non_finite_double_cannot_become_geojson :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := mvt_with_values({math.nan_f64()})
	defer delete(data)
	collection, err := mvt_to_feature_collection(data[:])
	defer feature_collection_destroy(&collection)
	// "NaN must error"
	expect_error_text(t, err, "MVT JSON value error: non-finite float cannot be represented as JSON")
}

// Convert a one-column tile and return that column's value per feature.
//
// Returns memory from the context allocator: destroy each value and delete the array.
single_column :: proc(t: ^testing.T, values: []fast_mvt.Mvt_Value) -> [dynamic]Prop_Value {
	data := mvt_with_values(values)
	defer delete(data)
	layers := both_paths(t, data[:])
	defer destroy_layers(&layers)
	out := make([dynamic]Prop_Value)
	if len(layers) != 1 {
		testing.expectf(t, false, "expected one layer, got %d", len(layers))
		return out
	}
	layer := &layers[0]
	expect_names(t, layer.property_names[:], {"k"})
	for &feat in layer.features {
		append(&out, prop_value_clone(&feat.properties[0]))
	}
	return out
}

// Convert `data`, which must succeed.
//
// Returns memory from the context allocator; free it with `destroy_layers`.
both_paths :: proc(t: ^testing.T, data: []u8) -> [dynamic]Tile_Layer {
	from_ref, err := mvt_to_tile_layers(data)
	testing.expect_value(t, err, nil) // "borrowed conversion"
	return from_ref
}

// Two layers of one point feature each, differing in name, extent, key and value type.
two_layer_tile :: proc() -> [dynamic]u8 {
	a := fast_mvt.Mvt_Value("a")
	three := fast_mvt.Mvt_Value(fast_mvt.Mvt_Value_Int(3))
	a_message := value_message(&a)
	defer delete(a_message)
	three_message := value_message(&three)
	defer delete(three_message)
	roads := layer_body(transmute([]u8)string("roads"), 4096, {"n"}, {a_message}, {{nil, {0, 0}, POINT_AT_1_1}})
	defer delete(roads)
	water := layer_body(transmute([]u8)string("water"), 512, {"z"}, {three_message}, {{nil, {0, 0}, POINT_AT_1_1}})
	defer delete(water)
	return mvt_tile({roads, water})
}

field :: proc(number: u32, wire: u32) -> u8 {
	v := (number << 3) | wire
	assert(v <= u32(max(u8)), "small field number")
	return u8(v)
}

varint :: proc(value: u64, out: ^[dynamic]u8) {
	value := value
	for {
		byte_ := u8(value & 0x7f) // masked
		value >>= 7
		if value == 0 {
			append(out, byte_)
			return
		}
		append(out, byte_ | 0x80)
	}
}

packed :: proc(number: u32, values: []u64, out: ^[dynamic]u8) {
	body := make([dynamic]u8)
	defer delete(body)
	for value in values {
		varint(value, &body)
	}
	append(out, field(number, 2))
	varint(u64(len(body)), out)
	append(out, ..body[:])
}

bytes_ :: proc(number: u32, body: []u8, out: ^[dynamic]u8) {
	append(out, field(number, 2))
	varint(u64(len(body)), out)
	append(out, ..body)
}

// One `Value` message, its field number picking the type the reader infers.
value_message :: proc(value: ^fast_mvt.Mvt_Value) -> [dynamic]u8 {
	out := make([dynamic]u8)
	switch v in value {
	case string:
		bytes_(1, transmute([]u8)v, &out)
	case f32:
		append(&out, field(2, 5))
		le := transmute([4]u8)u32le(transmute(u32)v)
		append(&out, ..le[:])
	case f64:
		append(&out, field(3, 1))
		le := transmute([8]u8)u64le(transmute(u64)v)
		append(&out, ..le[:])
	case fast_mvt.Mvt_Value_Int:
		append(&out, field(4, 0))
		varint(u64(i64(v)), &out)
	case u64:
		append(&out, field(5, 0))
		varint(v, &out)
	case fast_mvt.Mvt_Value_S_Int:
		append(&out, field(6, 0))
		varint(i64_encode(i64(v)), &out)
	case bool:
		append(&out, field(7, 0))
		varint(u64(v), &out)
	case fast_mvt.Mvt_Value_Null:
	// A `Value` with no field set is what the reader reports as `Null`.
	}
	return out
}

// Tile of one layer holding one point feature per `values` entry, all under key `k`.
mvt_with_values :: proc(values: []fast_mvt.Mvt_Value) -> [dynamic]u8 {
	tags := make([dynamic][]u32, 0, len(values))
	defer {
		for tag in tags {
			delete(tag)
		}
		delete(tags)
	}
	for i in 0 ..< len(values) {
		assert(i <= int(max(u32)), "small")
		v := u32(i)
		tag := make([]u32, 2)
		tag[0], tag[1] = 0, v
		append(&tags, tag)
	}
	messages := make([dynamic][dynamic]u8, 0, len(values))
	defer {
		for m in messages {
			delete(m)
		}
		delete(messages)
	}
	for &v in values {
		append(&messages, value_message(&v))
	}
	return mvt_layer(transmute([]u8)string("l"), tags[:], transmute([]u8)string("k"), messages[:])
}

// Minimal hand-written MVT tile with one point feature carrying `tags`.
mvt_with_tags :: proc(tags: []u32) -> [dynamic]u8 {
	return mvt_layer(transmute([]u8)string("l"), {tags}, transmute([]u8)string("k"), {})
}

Feature_Spec :: struct {
	id:       Maybe(u64),
	tags:     []u32,
	geometry: []u64,
}

// Tile of one default-extent layer with a single key and one point feature per tag list.
mvt_layer :: proc(name: []u8, feature_tags: [][]u32, key: []u8, values: [][dynamic]u8) -> [dynamic]u8 {
	features := make([dynamic]Feature_Spec, 0, len(feature_tags))
	defer delete(features)
	for tags in feature_tags {
		append(&features, Feature_Spec{nil, tags, POINT_AT_1_1})
	}
	body := layer_body(name, 4096, {string(key)}, values, features[:])
	defer delete(body)
	return mvt_tile({body})
}

mvt_tile :: proc(layers: [][dynamic]u8) -> [dynamic]u8 {
	tile := make([dynamic]u8)
	for layer in layers {
		bytes_(3, layer[:], &tile)
	}
	return tile
}

// One `Layer` message, each feature given as its id, its tags and its geometry commands.
layer_body :: proc(
	name: []u8,
	extent: u32,
	keys: []string,
	values: [][dynamic]u8,
	features: []Feature_Spec,
) -> [dynamic]u8 {
	layer := make([dynamic]u8)
	append(&layer, field(15, 0))
	varint(2, &layer) // version
	bytes_(1, name, &layer)
	for f in features {
		feat := make([dynamic]u8)
		defer delete(feat)
		if id, ok := f.id.?; ok {
			append(&feat, field(1, 0))
			varint(id, &feat)
		}
		tags := make([dynamic]u64, 0, len(f.tags))
		defer delete(tags)
		for tag in f.tags {
			append(&tags, u64(tag))
		}
		packed(2, tags[:], &feat)
		append(&feat, field(3, 0))
		varint(1, &feat) // POINT
		packed(4, f.geometry, &feat)
		bytes_(2, feat[:], &layer)
	}
	for key in keys {
		bytes_(3, transmute([]u8)key, &layer)
	}
	for value in values {
		bytes_(4, value[:], &layer)
	}
	append(&layer, field(5, 0))
	varint(u64(extent), &layer)
	return layer
}

// ---------------------------------------------------------------------------
// Goldens: testdata/mvt_README.md.

// `bytes` as the dump writes text: printable ASCII but `\`, every other byte
// as `\xNN`.
esc :: proc(b: ^strings.Builder, text: string) {
	for c in transmute([]u8)text {
		if c >= 0x20 && c <= 0x7e && c != '\\' {
			strings.write_byte(b, c)
		} else {
			fmt.sbprintf(b, "\\x%02x", c)
		}
	}
}

dump_coords :: proc(b: ^strings.Builder, coords: [][2]i32) {
	for c, i in coords {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		fmt.sbprintf(b, "%d,%d", c.x, c.y)
	}
}

dump_line :: proc(b: ^strings.Builder, ls: ^geo_types.Line_String(i32)) {
	strings.write_byte(b, '(')
	dump_coords(b, ls.coords[:])
	strings.write_byte(b, ')')
}

dump_polygon :: proc(b: ^strings.Builder, p: ^geo_types.Polygon(i32)) {
	strings.write_byte(b, '(')
	dump_line(b, &p.exterior)
	for &ring in p.interiors {
		dump_line(b, &ring)
	}
	strings.write_byte(b, ')')
}

dump_geometry :: proc(b: ^strings.Builder, g: ^geo_types.Geometry(i32)) {
	switch &v in g {
	case geo_types.Point(i32):
		fmt.sbprintf(b, "point(%d,%d)", v.coord.x, v.coord.y)
	case geo_types.Multi_Point(i32):
		strings.write_string(b, "multipoint(")
		for p, i in v.points {
			if i > 0 {
				strings.write_byte(b, ' ')
			}
			fmt.sbprintf(b, "%d,%d", p.coord.x, p.coord.y)
		}
		strings.write_byte(b, ')')
	case geo_types.Line_String(i32):
		strings.write_string(b, "linestring")
		dump_line(b, &v)
	case geo_types.Multi_Line_String(i32):
		strings.write_string(b, "multilinestring(")
		for &ls in v.lines {
			dump_line(b, &ls)
		}
		strings.write_byte(b, ')')
	case geo_types.Polygon(i32):
		strings.write_string(b, "polygon")
		dump_polygon(b, &v)
	case geo_types.Multi_Polygon(i32):
		strings.write_string(b, "multipolygon(")
		for &p in v.polygons {
			dump_polygon(b, &p)
		}
		strings.write_byte(b, ')')
	case geo_types.Line(i32), geo_types.Geometry_Collection(i32), geo_types.Rect(i32), geo_types.Triangle(i32):
		strings.write_string(b, "other")
	}
}

dump_value :: proc(b: ^strings.Builder, v: Prop_Value) {
	switch x in v {
	case Prop_Value_Bool:
		strings.write_string(b, "bool:")
		if y, ok := x.?; ok {
			strings.write_string(b, y ? "true" : "false")
		} else {
			strings.write_string(b, "none")
		}
	case Prop_Value_I8:
		strings.write_string(b, "i8:")
		if y, ok := x.?; ok {fmt.sbprintf(b, "%d", y)} else {strings.write_string(b, "none")}
	case Prop_Value_U8:
		strings.write_string(b, "u8:")
		if y, ok := x.?; ok {fmt.sbprintf(b, "%d", y)} else {strings.write_string(b, "none")}
	case Prop_Value_I32:
		strings.write_string(b, "i32:")
		if y, ok := x.?; ok {fmt.sbprintf(b, "%d", y)} else {strings.write_string(b, "none")}
	case Prop_Value_U32:
		strings.write_string(b, "u32:")
		if y, ok := x.?; ok {fmt.sbprintf(b, "%d", y)} else {strings.write_string(b, "none")}
	case Prop_Value_I64:
		strings.write_string(b, "i64:")
		if y, ok := x.?; ok {fmt.sbprintf(b, "%d", y)} else {strings.write_string(b, "none")}
	case Prop_Value_U64:
		strings.write_string(b, "u64:")
		if y, ok := x.?; ok {fmt.sbprintf(b, "%d", y)} else {strings.write_string(b, "none")}
	case Prop_Value_F32:
		strings.write_string(b, "f32:")
		if y, ok := x.?; ok {fmt.sbprintf(b, "%08x", transmute(u32)y)} else {strings.write_string(b, "none")}
	case Prop_Value_F64:
		strings.write_string(b, "f64:")
		if y, ok := x.?; ok {fmt.sbprintf(b, "%016x", transmute(u64)y)} else {strings.write_string(b, "none")}
	case Prop_Value_Str:
		strings.write_string(b, "str:")
		if y, ok := x.?; ok {
			for c in transmute([]u8)y {
				fmt.sbprintf(b, "%02x", c)
			}
		} else {
			strings.write_string(b, "none")
		}
	}
}

dump_error :: proc(b: ^strings.Builder, err: Mlt_Error) {
	text := strings.builder_make(context.temp_allocator)
	mlt_error_format(&text, err)
	esc(b, strings.to_string(text))
}

// The oracle's dump of `data`, lines in temp memory.
dump :: proc(data: []u8) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)

	layers, err := mvt_to_tile_layers(data)
	if err != nil {
		strings.write_string(&b, "tile_layers !")
		dump_error(&b, err)
		append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
	} else {
		append(&out, fmt.tprintf("tile_layers ok %d", len(layers)))
		for &layer, i in layers {
			strings.builder_reset(&b)
			fmt.sbprintf(&b, "layer %d ", i)
			esc(&b, layer.name)
			fmt.sbprintf(
				&b,
				" extent %d columns %d features %d",
				u32(layer.extent),
				len(layer.property_names),
				len(layer.features),
			)
			append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
			for name, j in layer.property_names {
				strings.builder_reset(&b)
				fmt.sbprintf(&b, "column %d ", j)
				esc(&b, name)
				fmt.sbprintf(&b, " %s", prop_kind_debug_names[layer.property_kinds[j]])
				append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
			}
			for &f, k in layer.features {
				strings.builder_reset(&b)
				fmt.sbprintf(&b, "feature %d id ", k)
				if id, ok := f.id.?; ok {
					fmt.sbprintf(&b, "%d", id)
				} else {
					strings.write_byte(&b, '-')
				}
				strings.write_string(&b, " geom ")
				dump_geometry(&b, &f.geometry)
				strings.write_string(&b, " props")
				for v in f.properties {
					strings.write_byte(&b, ' ')
					dump_value(&b, v)
				}
				append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
			}
		}
	}
	destroy_layers(&layers)

	strings.builder_reset(&b)
	collection, collection_err := mvt_to_feature_collection(data)
	defer feature_collection_destroy(&collection)
	if collection_err != nil {
		strings.write_string(&b, "features !")
		dump_error(&b, collection_err)
		append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
		return out[:]
	}
	fmt.sbprintf(&b, "features ok %d type ", len(collection.features))
	esc(&b, collection.ty)
	append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
	for &f, k in collection.features {
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "feature %d type ", k)
		esc(&b, f.ty)
		strings.write_string(&b, " id ")
		if id, ok := f.id.?; ok {
			fmt.sbprintf(&b, "%d", id)
		} else {
			strings.write_byte(&b, '-')
		}
		if z, ok := f.z.?; ok {
			fmt.sbprintf(&b, " z %d", len(z))
		} else {
			strings.write_string(&b, " z -")
		}
		strings.write_string(&b, " geom ")
		dump_geometry(&b, &f.geometry)
		strings.write_string(&b, " props ")
		serde_json.value_format(&b, serde_json.Value(f.properties))
		append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
	}
	return out[:]
}

fnv :: proc(lines: []string) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for line in lines {
		for c in transmute([]u8)line {
			h ~= u64(c)
			h *= 0x0000_0100_0000_01b3
		}
		h ~= u64('\n')
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

// The lines of `testdata/<name>` but comments and blank ones, in temp memory.
read_lines :: proc(t: ^testing.T, name: string) -> []string {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	lines := make([dynamic]string, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		append(&lines, line)
	}
	return lines[:]
}

// `text` as bytes, in temp memory; ok = false for malformed hex.
unhex :: proc(text: string) -> (out: []u8, ok: bool) {
	if len(text) % 2 != 0 {
		return nil, false
	}
	out = make([]u8, len(text) / 2, context.temp_allocator)
	for i in 0 ..< len(out) {
		v := strconv.parse_u64_of_base(text[2 * i:2 * i + 2], 16) or_return
		out[i] = u8(v)
	}
	return out, true
}

expect_dump :: proc(t: ^testing.T, name: string, data: []u8, expected: []string) {
	got := dump(data)
	for i in 0 ..< min(len(got), len(expected)) {
		if got[i] != expected[i] {
			testing.expectf(t, false, "%s: line %d: got %q, expected %q", name, i, got[i], expected[i])
			return
		}
	}
	testing.expectf(t, len(got) == len(expected), "%s: %d lines, expected %d", name, len(got), len(expected))
}

@(test)
port__convert__mvt__decode__cases_convert_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	lines := read_lines(t, "mvt_cases.txt")
	if lines == nil {
		return
	}
	cases := 0
	i := 0
	for i < len(lines) {
		fields := strings.split(lines[i], " ", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 3 && fields[0] == "case", "line %d: %s", i, lines[i]) {
			return
		}
		data, ok := unhex(fields[2])
		if !testing.expectf(t, ok, "%s: bad hex", fields[1]) {
			return
		}
		j := i + 1
		for j < len(lines) && !strings.has_prefix(lines[j], "case ") {
			j += 1
		}
		expect_dump(t, fields[1], data, lines[i + 1:j])
		cases += 1
		i = j
	}
	testing.expect_value(t, cases, 51)
}

// A corpus file and its bytes, mutated by a row's op; free with `delete`.
mutate :: proc(t: ^testing.T, data: []u8, op: string, a: int, b: u8) -> (out: []u8, ok: bool) {
	list := make([dynamic]u8, 0, len(data) + 1)
	append(&list, ..data)
	switch op {
	case "cut":
		if a < len(list) {
			resize(&list, a)
		}
	case "set":
		if a < len(list) {
			list[a] = b
		}
	case "del":
		if a < len(list) {
			ordered_remove(&list, a)
		}
	case "ins":
		inject_at(&list, min(a, len(list)), b)
	case:
		testing.expectf(t, false, "unknown op %s", op)
		delete(list)
		return nil, false
	}
	return list[:], true
}

@(test)
port__convert__mvt__decode__corpus_converts_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	rows := read_lines(t, "mvt.tsv")
	if rows == nil {
		return
	}
	for row in rows {
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 6, "%s: %d columns", row, len(fields)) {
			return
		}
		data, ok := testkit.read_crate_file(t, "", fields[0])
		if !ok {
			continue
		}
		lines := dump(data)
		first_features := ""
		for line in lines {
			if strings.has_prefix(line, "features ") {
				first_features = line
				break
			}
		}
		got := fmt.tprintf("%d\t%s\t%s\t%d\t%016x", len(data), lines[0], first_features, len(lines), fnv(lines))
		delete(data)
		expected := strings.join(fields[1:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", fields[0], got, expected)
	}
	testing.expect_value(t, len(rows), 78)
}

@(test)
port__convert__mvt__decode__mutated_corpus_converts_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	rows := read_lines(t, "mvt_mutations.tsv")
	if rows == nil {
		return
	}
	for row in rows {
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 6, "%s: %d columns", row, len(fields)) {
			return
		}
		a, a_ok := strconv.parse_int(fields[2], 10)
		b, b_ok := strconv.parse_u64_of_base(fields[3], 10)
		if !testing.expectf(t, a_ok && b_ok, "%s: bad operands", row) {
			return
		}
		data, ok := testkit.read_crate_file(t, "", fields[0])
		if !ok {
			continue
		}
		mutated, mutated_ok := mutate(t, data, fields[1], a, u8(b))
		delete(data)
		if !mutated_ok {
			return
		}
		lines := dump(mutated)
		delete(mutated, context.allocator)
		got := fmt.tprintf("%d\t%016x", len(lines), fnv(lines))
		expected := strings.join(fields[4:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", row, got, expected)
	}
	testing.expect_value(t, len(rows), 624)
}
