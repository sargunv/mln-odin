#+test
#+private file
package mln_third_party_fast_mvt

// Tests of the wire reader, the eager reader, the values and the geometry
// decoder, each under a heading, on tiles built by hand. golden_test.odin
// covers the lazy reader.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import buffa "mln:third_party/buffa"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// Writes `value` as a varint at the end of `buf`.
encode_uint32 :: proc(value: u32, buf: ^[dynamic]u8) {
	value := value
	for value >= 0x80 {
		append(buf, u8(value & 0x7f) | 0x80)
		value >>= 7
	}
	append(buf, u8(value))
}

// The number of varints in `payload`, decoding each one as the generated decoder does.
decode_each :: proc(payload: []u8) -> (count: u32, err: buffa.Decode_Error) {
	cur := payload
	for len(cur) != 0 {
		_ = buffa.decode_uint32(&cur) or_return
		count += 1
	}
	return count, nil
}

// The values of the packed field `bytes`, in temp memory; fails the test when the field does not
// check.
decode :: proc(t: ^testing.T, bytes_: []u8, loc := #caller_location) -> []u32 {
	count, err := check_varints(bytes_)
	testing.expect_value(t, err, nil, loc = loc)
	it := Packed_U32 {
		bytes     = bytes_,
		remaining = int(count),
	}
	values := make([dynamic]u32, context.temp_allocator)
	for value in packed_u32_next(&it) {
		append(&values, value)
	}
	testing.expect_value(t, len(values), int(count), loc = loc)
	return values[:]
}

expect_values :: proc(t: ^testing.T, got: []u32, expected: []u32, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, expected), "got %v, expected %v", got, expected, loc = loc)
}

// The asserts compare `(value, err)` pairs: two errors are equal when the
// errors are, whatever the values beside them.

@(test)
port__reader__wire__tests__packed_varints_decode_like_uint32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_values(t, decode(t, {}), {})
	expect_values(t, decode(t, {0, 1, 0x7f}), {0, 1, 0x7f})
	expect_values(t, decode(t, {0x80, 0x01, 0xac, 0x02}), {128, 300})
	expect_values(t, decode(t, {0xff, 0xff, 0xff, 0xff, 0x0f}), {max(u32)})
	// Longer varints keep their low 32 bits, as for a negative `int32` written as `uint32`.
	minus_one := []u8{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01}
	expect_values(t, decode(t, minus_one), {max(u32)})
	expect_values(t, decode(t, {0x80, 0x80, 0x80, 0x80, 0x80, 0x01, 5}), {0, 5})
}

// Runs of continuation bytes of every length up to too long, at every offset from the bytes
// `check_varints` samples, ended or not, check as decoding each varint does.
@(test)
port__reader__wire__tests__packed_varint_checks_match_decoding_each :: proc(t: ^testing.T) {
	testkit.begin(t)
	lasts := [5]Maybe(u8){nil, 0x00, 0x01, 0x02, 0x7f}
	for before in 0 ..< 10 {
		for run in 0 ..< 12 {
			for last in lasts {
				for after in 0 ..< 3 {
					payload := make([dynamic]u8, context.temp_allocator)
					for _ in 0 ..< before {
						append(&payload, 0x01)
					}
					for _ in 0 ..< run {
						append(&payload, 0xff)
					}
					if l, ok := last.?; ok {
						append(&payload, l)
					}
					for _ in 0 ..< after {
						append(&payload, 0x01)
					}
					checked, checked_err := check_varints(payload[:])
					decoded, decoded_err := decode_each(payload[:])
					testing.expectf(
						t,
						checked_err == decoded_err && (checked_err != nil || checked == decoded),
						"%x: got (%v, %v), expected (%v, %v)",
						payload[:],
						checked,
						checked_err,
						decoded,
						decoded_err,
					)
				}
			}
		}
	}
}

// Length-delimited fields of every length class, whole or cut short, are borrowed as buffa
// borrows them.
@(test)
port__reader__wire__tests__bytes_are_read_like_borrow_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	for length in ([]u32{0, 1, 127, 128, 300}) {
		field := make([dynamic]u8, context.temp_allocator)
		encode_uint32(length, &field)
		for _ in 0 ..< length {
			append(&field, 7)
		}
		append(&field, 0)
		for end in ([]int{len(field), len(field) - 2}) {
			read, borrowed := field[:end], field[:end]
			read_result, read_err := read_bytes(&read)
			borrowed_result, borrowed_err := buffa.borrow_bytes(&borrowed)
			testing.expectf(
				t,
				read_err == borrowed_err && (read_err != nil || slice.equal(read_result, borrowed_result)),
				"%s: got (%v, %v), expected (%v, %v)",
				fmt.tprintf("%d %d", length, end),
				read_result,
				read_err,
				borrowed_result,
				borrowed_err,
			)
			testing.expect(t, slice.equal(read, borrowed))
		}
	}
}

// Writes a field's tag at the end of `buf`.
put_tag :: proc(field: u32, wire_type: buffa.Wire_Type, buf: ^[dynamic]u8) {
	encode_uint32(field << 3 | u32(wire_type), buf)
}

put_varint :: proc(field: u32, value: u32, buf: ^[dynamic]u8) {
	put_tag(field, .Varint, buf)
	encode_uint32(value, buf)
}

put_bytes :: proc(field: u32, payload: []u8, buf: ^[dynamic]u8) {
	put_tag(field, .Length_Delimited, buf)
	encode_uint32(u32(len(payload)), buf)
	append(buf, ..payload)
}

// buffa's `put_string_field`.
put_string_field :: proc(field: u32, value: string, buf: ^[dynamic]u8) {
	put_bytes(field, transmute([]u8)value, buf)
}

// `values` as one packed record of field `field`, as the generated encoder writes a non-empty
// repeated `uint32` field (an empty one it leaves out).
put_packed :: proc(field: u32, values: []u32, buf: ^[dynamic]u8) {
	if len(values) == 0 {
		return
	}
	payload := make([dynamic]u8, context.temp_allocator)
	for value in values {
		encode_uint32(value, &payload)
	}
	put_bytes(field, payload[:], buf)
}

// A tile of one layer, named `l` and of version 2, followed by `fields`. In temp memory.
tile_of_layer :: proc(fields: []u8) -> []u8 {
	layer := make([dynamic]u8, context.temp_allocator)
	put_string_field(1, "l", &layer)
	put_varint(15, 2, &layer)
	append(&layer, ..fields)
	tile := make([dynamic]u8, context.temp_allocator)
	put_bytes(3, layer[:], &tile)
	return tile[:]
}

// A tile of one layer holding `count` empty length-delimited fields numbered `field`. In temp
// memory.
layer_of_empty_fields :: proc(field: u32, count: int) -> []u8 {
	fields := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< count {
		put_bytes(field, {}, &fields)
	}
	return tile_of_layer(fields[:])
}

// What the tests below give the generated encoder: a value message's field, a feature's and a layer's.
Test_Value :: union {
	string,
	u64,
}

Test_Feature :: struct {
	id:        Maybe(u64),
	tags:      []u32,
	geom_type: Maybe(Geom_Type),
	geometry:  []u32,
}

Test_Layer :: struct {
	version:  u32,
	name:     string,
	features: []Test_Feature,
	keys:     []string,
	// nil is a message with no field set.
	values:   []Test_Value,
	extent:   Maybe(u32),
}

// The tile of `layers`, as the generated encoder writes it. In temp memory.
encode_tile :: proc(layers: []Test_Layer) -> []u8 {
	tile := make([dynamic]u8, context.temp_allocator)
	for layer in layers {
		buf := make([dynamic]u8, context.temp_allocator)
		put_string_field(1, layer.name, &buf)
		for feature in layer.features {
			message := make([dynamic]u8, context.temp_allocator)
			if id, ok := feature.id.?; ok {
				put_tag(1, .Varint, &message)
				encode_uint64(id, &message)
			}
			put_packed(2, feature.tags, &message)
			if geom_type, ok := feature.geom_type.?; ok {
				put_varint(3, u32(geom_type), &message)
			}
			put_packed(4, feature.geometry, &message)
			put_bytes(2, message[:], &buf)
		}
		for key in layer.keys {
			put_string_field(3, key, &buf)
		}
		for value in layer.values {
			message := make([dynamic]u8, context.temp_allocator)
			switch v in value {
			case string:
				put_string_field(1, v, &message)
			case u64:
				put_tag(5, .Varint, &message)
				encode_uint64(v, &message)
			}
			put_bytes(4, message[:], &buf)
		}
		if extent, ok := layer.extent.?; ok {
			put_varint(5, extent, &buf)
		}
		put_varint(15, layer.version, &buf)
		put_bytes(3, buf[:], &tile)
	}
	return tile[:]
}

encode_uint64 :: proc(value: u64, buf: ^[dynamic]u8) {
	value := value
	for value >= 0x80 {
		append(buf, u8(value & 0x7f) | 0x80)
		value >>= 7
	}
	append(buf, u8(value))
}

// The first feature of the first layer, for tests that only need one.
first_feature :: proc(reader: ^Mvt_Reader) -> Mvt_Feature_Ref {
	layers := mvt_reader_layers(reader)
	layer, _ := mvt_reader_layers_next(&layers)
	features := mvt_layer_ref_features(layer)
	feature, _ := mvt_layer_ref_features_next(&features)
	return feature
}

// The values a packed cursor has left, in temp memory.
collect :: proc(it: Packed_U32) -> []u32 {
	it := it
	values := make([dynamic]u32, context.temp_allocator)
	for value in packed_u32_next(&it) {
		append(&values, value)
	}
	return values[:]
}

// The error's text (`mvt_error_format`), in temp memory.
error_text :: proc(err: Mvt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mvt_error_format(&b, err)
	return strings.to_string(b)
}

@(test)
port__reader__wire__tests__memory_budget_limits_the_number_of_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	most := (buffa.DEFAULT_ELEMENT_MEMORY_LIMIT - COUNTED_SIZE_OF_LAYER_DATA) / COUNTED_SIZE_OF_FEATURE_DATA
	bytes := layer_of_empty_fields(2, most)
	tile, err := tile_data_decode(bytes)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(tile.features), most)
	tile_data_destroy(&tile)
	tile, err = tile_data_decode(layer_of_empty_fields(2, most + 1))
	_, exceeded := err.(buffa.Decode_Error_Element_Memory_Limit_Exceeded)
	testing.expectf(t, exceeded, "expected ElementMemoryLimitExceeded, got %v", err)
	tile_data_destroy(&tile)
}

// Fields given in several packed and unpacked records read as their
// concatenation: the records below concatenate to tags `[0, offset, 1, 1 -
// offset]` and geometry `[17, 4, 6, 2, 2]`.
@(test)
port__reader__wire__tests__split_packed_fields_are_joined :: proc(t: ^testing.T) {
	testkit.begin(t)
	packed :: proc(field: u32, values: []u32, buf: ^[dynamic]u8) {
		payload := make([dynamic]u8, context.temp_allocator)
		for value in values {
			encode_uint32(value, &payload)
		}
		put_bytes(field, payload[:], buf)
	}
	fields := make([dynamic]u8, context.temp_allocator)
	put_string_field(3, "a", &fields)
	put_string_field(3, "b", &fields)
	string_ := make([dynamic]u8, context.temp_allocator)
	put_string_field(1, "x", &string_)
	put_bytes(4, string_[:], &fields)
	uint_ := make([dynamic]u8, context.temp_allocator)
	put_varint(5, 5, &uint_)
	put_bytes(4, uint_[:], &fields)
	// Two features, so that joined bytes of one do not run into those of the other.
	for offset in ([]u32{0, 1}) {
		feature := make([dynamic]u8, context.temp_allocator)
		packed(2, {0, offset}, &feature)
		packed(4, {17, 4}, &feature)
		put_varint(2, 1, &feature)
		put_varint(4, 6, &feature)
		packed(2, {}, &feature)
		packed(4, {}, &feature)
		packed(2, {1 - offset}, &feature)
		packed(4, {2, 2}, &feature)
		put_varint(3, 1, &feature)
		put_bytes(2, feature[:], &fields)
	}
	tile := tile_of_layer(fields[:])

	expected_tags := [2][]u32{{0, 0, 1, 1}, {0, 1, 1, 0}}
	expected_geometry := []u32{17, 4, 6, 2, 2}
	reader, err := mvt_reader_make(tile)
	testing.expect_value(t, err, nil)
	defer mvt_reader_destroy(&reader)
	layers := mvt_reader_layers(&reader)
	layer, _ := mvt_reader_layers_next(&layers)
	features := mvt_layer_ref_features(layer)
	for proto in 0 ..< 2 {
		feature, ok := mvt_layer_ref_features_next(&features)
		testing.expect(t, ok)
		expect_values(t, collect(mvt_feature_ref_tags(feature)), expected_tags[proto])
		expect_values(t, collect(tile_data_geometry(feature.tile, feature.feature)), expected_geometry)
		geometry, geometry_err := mvt_feature_ref_geometry(feature)
		testing.expect_value(t, geometry_err, nil)
		points := make([dynamic]geo_types.Point(i32))
		append(&points, geo_types.point_make(i32(2), 3), geo_types.point_make(i32(3), 4))
		expected := Mvt_Geometry(geo_types.Multi_Point(i32){points})
		testing.expect(t, geo_types.geometry_equal(&geometry, &expected))
		geo_types.geometry_destroy(&geometry)
		geo_types.geometry_destroy(&expected)
	}
	lazy, lazy_err := mvt_lazy_reader_make(tile)
	testing.expect_value(t, lazy_err, nil)
	defer mvt_lazy_reader_destroy(&lazy)
	lazy_layer, decode_err := mvt_lazy_layer_entry_decode(lazy.layers[0])
	testing.expect_value(t, decode_err, nil)
	defer mvt_lazy_layer_destroy(&lazy_layer)
	lazy_features := mvt_lazy_layer_features(&lazy_layer)
	for proto in 0 ..< 2 {
		feature, feature_err, ok := mvt_lazy_layer_features_next(&lazy_features)
		testing.expect(t, ok)
		testing.expect_value(t, feature_err, nil)
		expect_values(t, collect(mvt_lazy_feature_tags(&feature)), expected_tags[proto])
		expect_values(t, collect(mvt_lazy_feature_geometry_commands(&feature)), expected_geometry)
		mvt_lazy_feature_destroy(&feature)
	}
	expected_properties := [2][2]struct {
		key:   string,
		value: Mvt_Value_Ref,
	}{{{"a", "x"}, {"b", u64(5)}}, {{"a", u64(5)}, {"b", "x"}}}
	features = mvt_layer_ref_features(layer)
	for expected in expected_properties {
		feature, _ := mvt_layer_ref_features_next(&features)
		properties := mvt_feature_ref_properties(feature)
		testing.expect_value(t, mvt_property_iter_len(properties), 2)
		for property in expected {
			key, value, property_err, ok := mvt_property_iter_next(&properties)
			testing.expect(t, ok)
			testing.expect_value(t, property_err, nil)
			testing.expect_value(t, key, property.key)
			testing.expect_value(t, value, property.value)
		}
	}
}

// ---------------------------------------------------------------------------
// The eager reader: tiles

@(test)
port__reader__tile__tests__invalid_versions_and_geometry_types_are_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := encode_tile({{version = 4, name = "bad"}})
	reader, err := mvt_reader_make(bytes)
	e, ok := err.(Mvt_Error_Unsupported_Version)
	testing.expectf(t, ok && e.version == 4, "expected UnsupportedVersion { version: 4, .. }, got %v", err)
	mvt_reader_destroy(&reader)

	feature := Test_Feature {
		geom_type = .Unknown,
		geometry  = {9, 0, 0},
	}
	bytes = encode_tile({{version = 2, name = "geometry", features = {feature}}})
	reader, err = mvt_reader_make(bytes)
	testing.expect_value(t, err, nil)
	defer mvt_reader_destroy(&reader)
	geometry, geometry_err := mvt_feature_ref_geometry(first_feature(&reader))
	_, invalid := geometry_err.(Mvt_Error_Invalid_Geometry)
	testing.expectf(t, invalid, "expected InvalidGeometry, got %v", geometry_err)
	geo_types.geometry_destroy(&geometry)
}

// ---------------------------------------------------------------------------
// The eager reader: features

@(test)
port__reader__feature__tests__empty_geometries_keep_declared_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := Test_Layer {
		version = 2,
		name    = "empty",
		extent  = DEFAULT_EXTENT,
	}
	expected_points := Mvt_Geometry(geo_types.Multi_Point(i32){})
	expected_lines := Mvt_Geometry(geo_types.Multi_Line_String(i32){})
	expected_polygons := Mvt_Geometry(geo_types.Multi_Polygon(i32){})
	cases := [3]struct {
		geom_type: Geom_Type,
		expected:  ^Mvt_Geometry,
	}{{.Point, &expected_points}, {.Linestring, &expected_lines}, {.Polygon, &expected_polygons}}
	for c in cases {
		layer.features = {{geom_type = c.geom_type, geometry = {}}}
		bytes := encode_tile({layer})
		reader, err := mvt_reader_make(bytes)
		testing.expect_value(t, err, nil)
		geometry, geometry_err := mvt_feature_ref_geometry(first_feature(&reader))
		testing.expect_value(t, geometry_err, nil)
		testing.expectf(t, geo_types.geometry_equal(&geometry, c.expected), "%v: got %v", c.geom_type, geometry)
		geo_types.geometry_destroy(&geometry)
		mvt_reader_destroy(&reader)
	}

	layer.features = {{geom_type = .Unknown, geometry = {}}}
	bytes := encode_tile({layer})
	reader, err := mvt_reader_make(bytes)
	testing.expect_value(t, err, nil)
	defer mvt_reader_destroy(&reader)
	feature := first_feature(&reader)
	testing.expect(t, !mvt_feature_ref_has_properties(feature))
	geometry, geometry_err := mvt_feature_ref_geometry(feature)
	_, invalid := geometry_err.(Mvt_Error_Invalid_Geometry)
	testing.expectf(t, invalid, "expected InvalidGeometry, got %v", geometry_err)
	geo_types.geometry_destroy(&geometry)
}

// ---------------------------------------------------------------------------
// Properties

// A tile of one feature with `tags`, in a layer of one key and one value. In temp memory.
tile_with_tags :: proc(tags: []u32) -> []u8 {
	return encode_tile({{version = 2, name = "tags", keys = {"k"}, values = {nil}, features = {{tags = tags}}}})
}

@(test)
port__reader__property__tests__property_iterator_len_counts_a_malformed_trailing_tag :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := tile_with_tags({0, 0, 0, 0, 0})
	reader, err := mvt_reader_make(bytes)
	testing.expect_value(t, err, nil)
	defer mvt_reader_destroy(&reader)
	properties := mvt_feature_ref_properties(first_feature(&reader))
	testing.expect_value(t, mvt_property_iter_len(properties), 3)
	count := 0
	for {
		_, _, _, ok := mvt_property_iter_next(&properties)
		if !ok {
			break
		}
		count += 1
	}
	testing.expect_value(t, count, 3)
}

@(test)
port__reader__property__tests__property_iterator_reports_malformed_tags :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [3]struct {
		tags:     []u32,
		expected: string,
	}{{{0}, "invalid feature tags length: 1"}, {{1, 0}, "invalid key index 1"}, {{0, 1}, "invalid value index 1"}}
	for c in cases {
		bytes := tile_with_tags(c.tags)
		reader, err := mvt_reader_make(bytes)
		testing.expect_value(t, err, nil)
		properties := mvt_feature_ref_properties(first_feature(&reader))
		_, _, property_err, ok := mvt_property_iter_next(&properties)
		testing.expect(t, ok)
		testing.expect(t, property_err != nil)
		testing.expect_value(t, error_text(property_err), c.expected)
		mvt_reader_destroy(&reader)
	}
}

// ---------------------------------------------------------------------------
// Values

// Whether the two have the same variant and value, floats by their bits.
mvt_value_eq :: proc(a, b: Mvt_Value) -> bool {
	switch x in a {
	case string:
		y, ok := b.(string)
		return ok && x == y
	case f32:
		y, ok := b.(f32)
		return ok && transmute(u32)x == transmute(u32)y
	case f64:
		y, ok := b.(f64)
		return ok && transmute(u64)x == transmute(u64)y
	case Mvt_Value_Int:
		y, ok := b.(Mvt_Value_Int)
		return ok && x == y
	case u64:
		y, ok := b.(u64)
		return ok && x == y
	case Mvt_Value_S_Int:
		y, ok := b.(Mvt_Value_S_Int)
		return ok && x == y
	case bool:
		y, ok := b.(bool)
		return ok && x == y
	case Mvt_Value_Null:
		_, ok := b.(Mvt_Value_Null)
		return ok
	}
	return false
}

expect_owned :: proc(t: ^testing.T, value: Mvt_Value_Ref, expected: Mvt_Value, loc := #caller_location) {
	owned := mvt_value_ref_clone(value)
	testing.expectf(t, mvt_value_eq(owned, expected), "got %v, expected %v", owned, expected, loc = loc)
	mvt_value_destroy(&owned)
}

@(test)
port__types__tests__value_ref_into_owned_covers_every_variant :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_owned(t, "x", "x")
	expect_owned(t, f32(1.25), f32(1.25))
	expect_owned(t, f64(2.5), f64(2.5))
	expect_owned(t, Mvt_Value_Ref_Int(-3), Mvt_Value_Int(-3))
	expect_owned(t, u64(4), u64(4))
	expect_owned(t, Mvt_Value_Ref_S_Int(-5), Mvt_Value_S_Int(-5))
	expect_owned(t, true, true)
	expect_owned(t, Mvt_Value_Ref_Null{}, Mvt_Value_Null{})
}

// `value`, whose string `value_try_from_mvt_value` takes, converts to `expected`.
expect_json :: proc(t: ^testing.T, value: Mvt_Value, expected: serde_json.Value, loc := #caller_location) {
	json, err := value_try_from_mvt_value(value)
	testing.expect_value(t, err, Mvt_Json_Value_Error.None, loc = loc)
	testing.expectf(t, serde_json.value_equal(json, expected), "got %v, expected %v", json, expected, loc = loc)
	serde_json.value_destroy(&json)
}

@(test)
port__types__tests_json__mvt_values_convert_to_json_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_json(t, strings.clone("name"), "name")
	expect_json(t, Mvt_Value_Int(-3), i64(-3))
	expect_json(t, u64(4), u64(4))
	expect_json(t, f64(1.5), f64(1.5))
	expect_json(t, f32(2.5), f64(2.5))
	expect_json(t, true, true)
	expect_json(t, Mvt_Value_Null{}, nil)
	_, err := value_try_from_mvt_value(f64(0h7FF8000000000000))
	testing.expect_value(t, err, Mvt_Json_Value_Error.Non_Finite_Float)
}

// ---------------------------------------------------------------------------
// Geometry commands

@(test)
port__geom__tests__parameter_values_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, saturating_add_delta(0, 50), 25)
	testing.expect_value(t, saturating_add_delta(0, 9), -5)
}

@(test)
port__geom__tests__coordinate_overflow_saturates_at_i32_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `encode_parameter(1)` is 2, `encode_parameter(-1)` 1.
	testing.expect_value(t, saturating_add_delta(max(i32), 2), max(i32))
	testing.expect_value(t, saturating_add_delta(min(i32), 1), min(i32))
}

// ---------------------------------------------------------------------------
// The geometry decoder, which reads its commands from a packed field:
// `commands` packs them.

// A command stream of `data`; its bytes are in temp memory.
commands :: proc(data: []u32) -> Commands {
	payload := make([dynamic]u8, context.temp_allocator)
	for value in data {
		encode_uint32(value, &payload)
	}
	return Commands{values = Packed_U32{bytes = payload[:], remaining = len(data)}}
}

points :: proc(data: []u32) -> (Mvt_Geometry, Mvt_Error) {
	c := commands(data)
	return parse_points(&c, context.allocator)
}

linestrings :: proc(data: []u32) -> (Mvt_Geometry, Mvt_Error) {
	c := commands(data)
	return parse_linestrings(&c, context.allocator)
}

polygons :: proc(data: []u32) -> (Mvt_Geometry, Mvt_Error) {
	c := commands(data)
	return parse_polygons(&c, context.allocator)
}

// The result is `Err(MvtError::InvalidGeometry)`; frees a geometry made by mistake.
expect_invalid :: proc(t: ^testing.T, geometry: Mvt_Geometry, err: Mvt_Error, loc := #caller_location) {
	geometry := geometry
	_, invalid := err.(Mvt_Error_Invalid_Geometry)
	testing.expectf(t, invalid, "expected InvalidGeometry, got %v", err, loc = loc)
	geo_types.geometry_destroy(&geometry)
}

@(test)
port__geom_reader__tests__parses_move_only_lines_and_polygons :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry, err := linestrings({9, 4, 6})
	testing.expect_value(t, err, nil)
	line, is_line := geometry.(Mvt_Line_String)
	testing.expectf(t, is_line, "expected line, got %v", geometry)
	testing.expect(t, slice.equal(line.coords[:], []Mvt_Coord{{2, 3}}))
	geo_types.geometry_destroy(&geometry)

	geometry, err = linestrings({9, 4, 6, 9, 2, 2})
	testing.expect_value(t, err, nil)
	lines, is_lines := geometry.(geo_types.Multi_Line_String(i32))
	testing.expectf(t, is_lines, "expected multiline, got %v", geometry)
	testing.expect_value(t, len(lines.lines), 2)
	geo_types.geometry_destroy(&geometry)

	geometry, err = polygons({9, 0, 0, 15})
	testing.expect_value(t, err, nil)
	poly, is_poly := &geometry.(geo_types.Polygon(i32))
	testing.expectf(t, is_poly, "expected polygon, got %v", geometry)
	if is_poly {
		testing.expect(t, slice.equal(poly.exterior.coords[:], []Mvt_Coord{{0, 0}, {0, 0}}))
	}
	geo_types.geometry_destroy(&geometry)
}

@(test)
port__geom_reader__tests__line_and_ring_edge_paths :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A line is not closed.
	geometry, err := linestrings({9, 0, 0, 15})
	expect_invalid(t, geometry, err)
	// A line starts with a `MoveTo` that has all its coordinates.
	for data in ([][]u32{{10, 0, 0}, {17, 0, 0}, {1, 0, 0}}) {
		c := commands(data)
		line, line_err := commands_line(&c, 0)
		expect_invalid(t, line, line_err)
	}
	// A ring ends with a single `ClosePath`.
	for data in ([][]u32{{9, 0, 0}, {9, 0, 0, 8}, {9, 0, 0, 23}}) {
		c := commands(data)
		ring, _, ring_err := commands_ring(&c)
		expect_invalid(t, ring, ring_err)
	}

	geometry, err = polygons({17, 0, 0, 10, 0, 15})
	testing.expect_value(t, err, nil)
	poly, is_poly := &geometry.(geo_types.Polygon(i32))
	testing.expectf(t, is_poly, "expected polygon, got %v", geometry)
	if is_poly {
		testing.expect_value(t, len(poly.exterior.coords), 3)
	}
	geo_types.geometry_destroy(&geometry)
}

@(test)
port__geom_reader__tests__invalid_geometry_streams_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := commands({1})
	coord, coord_err := commands_coord(&c)
	_, invalid := coord_err.(Mvt_Error_Invalid_Geometry)
	testing.expectf(t, invalid, "expected InvalidGeometry, got %v %v", coord, coord_err)
	// A `Move_To` with the largest count.
	move_to_most := u32(1) | 0x1fff_ffff << 3
	geometry, err := points({move_to_most, 0, 0})
	expect_invalid(t, geometry, err)
	geometry, err = points({})
	expect_invalid(t, geometry, err)
	geometry, err = points({17, 1, 2})
	expect_invalid(t, geometry, err)
	geometry, err = points({10, 0, 0})
	expect_invalid(t, geometry, err)
	geometry, err = points({1})
	expect_invalid(t, geometry, err)
	geometry, err = linestrings({})
	expect_invalid(t, geometry, err)
	geometry, err = linestrings({9, 0})
	expect_invalid(t, geometry, err)
	geometry, err = linestrings({9, 0, 0, 18})
	expect_invalid(t, geometry, err)
	geometry, err = polygons({})
	expect_invalid(t, geometry, err)
	geometry, err = polygons({9, 0, 0, 8})
	expect_invalid(t, geometry, err)
}

// The result is `Ok(T)`; frees it.
expect_ok_as :: proc(t: ^testing.T, $T: typeid, geometry: Mvt_Geometry, err: Mvt_Error, loc := #caller_location) {
	geometry := geometry
	_, is_t := geometry.(T)
	testing.expectf(t, err == nil && is_t, "expected Ok(%v), got %v %v", typeid_of(T), geometry, err, loc = loc)
	geo_types.geometry_destroy(&geometry)
}

@(test)
port__geom_reader__tests__single_and_multi_geometries :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry, err := points({9, 2, 4})
	expect_ok_as(t, geo_types.Point(i32), geometry, err)
	// Several `MoveTo` commands of one point each still make one point if there is only one.
	geometry, err = points({1, 9, 2, 4})
	expect_ok_as(t, geo_types.Point(i32), geometry, err)
	geometry, err = points({9, 2, 4, 1})
	expect_ok_as(t, geo_types.Point(i32), geometry, err)
	geometry, err = points({9, 2, 4, 9, 2, 4})
	expect_ok_as(t, geo_types.Multi_Point(i32), geometry, err)
	geometry, err = polygons({9, 0, 0, 26, 20, 0, 0, 20, 19, 0, 15, 9, 0, 0, 15})
	expect_ok_as(t, geo_types.Polygon(i32), geometry, err)
	// A ring turning the other way starts a new polygon.
	square := []u32{9, 0, 0, 26, 20, 0, 0, 20, 19, 0, 15}
	reversed := []u32{9, 0, 0, 26, 0, 20, 20, 0, 0, 19, 15}
	data := slice.concatenate([][]u32{square, reversed, square}, context.temp_allocator)
	geometry, err = polygons(data)
	multi, is_multi := &geometry.(geo_types.Multi_Polygon(i32))
	testing.expectf(
		t,
		err == nil && is_multi && len(multi.polygons) == 2 && len(multi.polygons[0].interiors) == 1,
		"got %v %v",
		geometry,
		err,
	)
	geo_types.geometry_destroy(&geometry)
}

@(test)
port__geom_reader__tests__ring_capacity_includes_closure_without_spare_coordinates :: proc(t: ^testing.T) {
	testkit.begin(t)
	for data in ([][]u32{{9, 0, 0, 26, 20, 0, 0, 20, 19, 0, 15}, {9, 4, 6, 15}, {9, 0, 0, 34, 20, 0, 0, 20, 19, 0, 0, 19, 15}, {17, 0, 0, 2, 2, 10, 4, 4, 15}}) {
		c := commands(data)
		ring, _, err := commands_ring(&c)
		testing.expect_value(t, err, nil)
		testing.expect(t, commands_is_empty(&c))
		testing.expect_value(t, cap(ring.coords), len(ring.coords))
		testing.expect(t, len(ring.coords) > 0 && ring.coords[0] == ring.coords[len(ring.coords) - 1])
		geo_types.line_string_destroy(&ring)
	}
}

@(test)
port__geom_reader__tests__line_capacity_does_not_include_a_closure_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := commands({9, 0, 0, 18, 20, 0, 0, 20})
	line, err := commands_line(&c, 0)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(line.coords), 3)
	testing.expect_value(t, cap(line.coords), 3)
	geo_types.line_string_destroy(&line)
}
