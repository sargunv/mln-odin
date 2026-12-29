#+test
package mln_third_party_mlt_core

// Streams round-trip, and match those of mlt-core's stream writers
// (testdata/encoder02_README.md).

import "core:fmt"
import "core:math/rand"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support"

import "mln:support/testkit"

// Use `enc` for all integer streams, plain string encoding, and plain vertices.
//
// The result owns its captures; the `Encoder` it is given frees them.
@(private)
explicit_encoder_all :: proc(enc: Int_Encoder, allocator := context.allocator) -> Explicit_Encoder {
	return Explicit_Encoder {
		vertex_buffer_type = .Plain,
		force_stream = {call = proc(env: rawptr, ctx: ^Stream_Ctx) -> bool {return false}},
		get_int_encoder = support.closure_create(
			enc,
			proc(env: rawptr, ctx: ^Stream_Ctx) -> Int_Encoder {return (^Int_Encoder)(env)^},
			allocator = allocator,
		),
		get_str_encoding = {call = proc(env: rawptr, name: string) -> Str_Encoding {return .Plain}},
		get_float_encoding = {call = proc(env: rawptr, name: string) -> Float_Encoding {return .None}},
	}
}

@(private = "file")
PROPTEST_CASES :: 256

@(private = "file")
roundtrip_stream :: proc(
	t: ^testing.T,
	buffer: ^[dynamic]u8,
	stream: ^Encoded_Stream,
	loc := #caller_location,
) -> Raw_Stream {
	clear(buffer)
	write_err := dynamic_write_stream(buffer, stream)
	testing.expectf(t, write_err == nil, "%v", write_err, loc = loc)
	hint := logical_encoding_kind(stream.meta.encoding.logical)
	p := parser_default()
	rest, parsed, err := parse_stream(buffer[:], hint, &p)
	return assert_empty(t, rest, parsed, err, loc)
}

// Returns memory from the context allocator; free with `delete`.
@(private = "file")
roundtrip_stream_u32s :: proc(t: ^testing.T, wire: []u8, loc := #caller_location) -> []u32 {
	p := parser_default()
	rest, stream, parse_err := parse_stream(wire, .Int, &p)
	parsed_stream := assert_empty(t, rest, stream, parse_err, loc)

	decoder := decoder_default()
	defer decoder_destroy(&decoder)
	values, err := raw_stream_decode_ints(u32, parsed_stream, &decoder)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	if len(values) != 0 {
		testing.expect(t, decoder.budget.bytes_used > 0, "decoder should consume bytes after decode", loc = loc)
	}
	return values[:]
}

@(private = "file")
make_logical_val :: proc(t: ^testing.T, logical_encoding: Logical_Encoding, num_values: int) -> Logical_Value {
	stream_type: Stream_Type
	switch logical_encoding_kind(logical_encoding) {
	case .Vertex:
		stream_type = Dictionary_Type.Vertex
	case .Int, .Bool, .Float:
		stream_type = Dictionary_Type.None
	}
	meta, err := stream_meta_new2(stream_type, logical_encoding, Physical_Encoding_Var_Int{}, num_values)
	testing.expectf(t, err == nil, "%v", err)
	return Logical_Value{meta = meta}
}

// Test case for stream decoding tests
@(private = "file")
Stream_Test_Case :: struct {
	meta:                       Stream_Meta,
	data:                       []u8,
	// Expected contents of the physical decode buffer.
	expected_u32_logical_value: Maybe([]u32),
}

// Generator function that creates a set of test cases for stream decoding
@(private = "file")
generate_stream_test_cases :: proc() -> [2]Stream_Test_Case {
	@(static, rodata)
	DATA := [4]u8{0x04, 0x03, 0x02, 0x01}
	@(static, rodata)
	EXPECTED_VARINT := [4]u32{4, 3, 2, 1}
	@(static, rodata)
	EXPECTED_ENCODED := [1]u32{0x0102_0304}
	return {
		// Basic VarInt test case
		{
			meta = Stream_Meta {
				stream_type = Dictionary_Type.None,
				encoding = Int_Encoding {
					logical = Int_Logical(Int_Logical_None{}),
					physical = Physical_Encoding_Var_Int{},
				},
				num_values = 4,
			},
			data = DATA[:],
			expected_u32_logical_value = EXPECTED_VARINT[:],
		},
		// Basic Encoded test case
		{
			meta = Stream_Meta{stream_type = Dictionary_Type.None, encoding = int_encoding_none(.Int), num_values = 1},
			data = DATA[:],
			expected_u32_logical_value = EXPECTED_ENCODED[:],
		},
	}
}

@(private = "file")
create_stream_from_test_case :: proc(test_case: ^Stream_Test_Case) -> Raw_Stream {
	return Raw_Stream{meta = test_case.meta, data = test_case.data}
}

@(test)
port__encoder__stream__tests__test_decode_bits_u32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_cases := generate_stream_test_cases()

	for &test_case in test_cases {
		if expected_buf, ok := test_case.expected_u32_logical_value.?; ok {
			stream := create_stream_from_test_case(&test_case)
			buf: [dynamic]u32
			defer delete(buf)
			d := decoder_default()
			defer decoder_destroy(&d)
			err := raw_stream_decode_bits(&stream, &buf, &d)
			testing.expectf(t, err == nil, "Should successfully decode u32 values: %v", err)
			testing.expectf(
				t,
				slice.equal(buf[:], expected_buf),
				"Should produce decoded u32 values correctly: %v != %v",
				buf[:],
				expected_buf,
			)
		}
	}
}

@(private = "file")
test_decode_i32 :: proc(t: ^testing.T, logical_encoding: Logical_Encoding, input_data: []u32, expected: []i32) {
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := logical_value_decode_i32(make_logical_val(t, logical_encoding, len(input_data)), input_data, &d)
	defer delete(result)
	testing.expect(t, err == nil, "should decode successfully")
	testing.expectf(t, slice.equal(result[:], expected), "should match expected output: %v != %v", result[:], expected)
}

// ZigZag pairs: [(0,0),(2,4),(2,4)] -> [(0,0),(1,2),(1,2)]
// Delta: [(0,0),(1,2),(1,2)] -> [(0,0),(1,2),(2,4)]
@(test)
port__encoder__stream__tests__test_decode_i32__case_1_componentwise_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_decode_i32(t, Vertex_Logical(Vertex_Logical_Componentwise_Delta{}), {0, 0, 2, 4, 2, 4}, {0, 0, 1, 2, 2, 4})
}

// ZigZag: [0,1,2,1,2] -> [0,-1,1,-1,1]
// Delta: [0,-1,1,-1,1] -> [0,-1,0,-1,0]
@(test)
port__encoder__stream__tests__test_decode_i32__case_2_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_decode_i32(t, Int_Logical(Int_Logical_Delta{}), {0, 1, 2, 1, 2}, {0, -1, 0, -1, 0})
}

// RLE: [3,2] [0,2] -> [0,0,0,2,2]
// ZigZag: [0,0,0,2,2] -> [0,0,0,1,1]
// Delta: [0,0,0,1,1] -> [0,0,0,1,2]
@(test)
port__encoder__stream__tests__test_decode_i32__case_3_delta_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_decode_i32(
		t,
		Int_Logical(Int_Logical_Delta_Rle(Rle_Meta{runs = 2, num_rle_values = 5})),
		{3, 2, 0, 2},
		{0, 0, 0, 1, 2},
	)
}

@(test)
port__encoder__stream__tests__test_decode_i32__case_4_delta_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_decode_i32(t, Int_Logical(Int_Logical_Delta{}), {}, {})
}

@(private = "file")
test_decode_u32 :: proc(t: ^testing.T, logical_encoding: Logical_Encoding, input_data: []u32, expected: []u32) {
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := logical_value_decode_u32(make_logical_val(t, logical_encoding, len(input_data)), input_data, &d)
	defer delete(result)
	testing.expect(t, err == nil, "should decode successfully")
	testing.expectf(t, slice.equal(result[:], expected), "should match expected output: %v != %v", result[:], expected)
}

@(test)
port__encoder__stream__tests__test_decode_u32__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_decode_u32(t, Int_Logical(Int_Logical_None{}), {}, {})
}

@(test)
port__encoder__stream__tests__test_decode_u32__case_2_new_encoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_decode_u32(t, Int_Logical(Int_Logical_None{}), {10, 20, 30, 40}, {10, 20, 30, 40})
}

@(test)
port__encoder__stream__tests__test_decode_u32__case_3_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_decode_u32(
		t,
		Int_Logical(Int_Logical_Rle(Rle_Meta{runs = 3, num_rle_values = 6})),
		{3, 2, 1, 10, 20, 30},
		{10, 10, 10, 20, 20, 30},
	)
}

// ZigZag: [0,2,2,2,2] -> [0,1,1,1,1]
// Delta: [0,1,1,1,1] -> [0,1,2,3,4]
@(test)
port__encoder__stream__tests__test_decode_u32__case_4_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_decode_u32(t, Int_Logical(Int_Logical_Delta{}), {0, 2, 2, 2, 2}, {0, 1, 2, 3, 4})
}

@(private = "file")
test_fastpfor_roundtrip :: proc(t: ^testing.T, values: []u32) {
	enc := encoder_explicit(explicit_encoder_all(INT_ENCODER_FASTPFOR))
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	ctx := stream_ctx_prop_data("test")
	err := codecs_write_int_stream(&codecs, values, &ctx, &enc)
	testing.expectf(t, err == nil, "%v", err)
	decoded_values := roundtrip_stream_u32s(t, enc.data[:])
	defer delete(decoded_values, context.allocator)
	testing.expectf(t, slice.equal(decoded_values, values), "%v != %v", decoded_values, values)
}

@(test)
port__encoder__stream__tests__test_fastpfor_roundtrip__case_1_basic :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_fastpfor_roundtrip(t, {1, 2, 3, 4, 5, 100, 1000})
}

@(test)
port__encoder__stream__tests__test_fastpfor_roundtrip__case_2_large :: proc(t: ^testing.T) {
	testkit.begin(t)
	values: [256]u32
	slice.fill(values[:], 1_000_000)
	test_fastpfor_roundtrip(t, values[:])
}

@(test)
port__encoder__stream__tests__test_fastpfor_roundtrip__case_3_edge_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_fastpfor_roundtrip(t, {0, 1, 2, 4, 8, 16, 1024, 65535, 1_000_000_000, max(u32)})
}

@(test)
port__encoder__stream__tests__test_fastpfor_roundtrip__case_4_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_fastpfor_roundtrip(t, {})
}

// Auto-encode `values` (no explicit override) under `cfg` and return the
// physical encoding the competition selected.
@(private = "file")
auto_physical :: proc(t: ^testing.T, values: []u32, cfg: Encoder_Config) -> Physical_Encoding {
	enc := encoder_make(cfg)
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	ctx := stream_ctx_prop_data("test")
	err := codecs_write_int_stream(&codecs, values, &ctx, &enc)
	testing.expectf(t, err == nil, "%v", err)
	p := parser_default()
	rest, stream, parse_err := parse_stream(enc.data[:], .Int, &p)
	parsed := assert_empty(t, rest, stream, parse_err)
	return parsed.meta.encoding.physical
}

@(private = "file")
single_value_u32_picks_smaller_physical :: proc(t: ^testing.T, v: u32, expected_physical: Physical_Encoding) {
	enc := encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	ctx := stream_ctx_prop_data("test")
	values := [1]u32{v}
	err := codecs_write_int_stream(&codecs, values[:], &ctx, &enc)
	testing.expectf(t, err == nil, "%v", err)

	p := parser_default()
	rest, stream, parse_err := parse_stream(enc.data[:], .Int, &p)
	parsed := assert_empty(t, rest, stream, parse_err)
	testing.expect_value(t, parsed.meta.encoding.logical, Logical_Encoding(Int_Logical(Int_Logical_None{})))
	testing.expect_value(t, parsed.meta.encoding.physical, expected_physical)
	testing.expect_value(t, parsed.meta.num_values, 1)
	decoded := roundtrip_stream_u32s(t, enc.data[:])
	defer delete(decoded, context.allocator)
	testing.expectf(t, slice.equal(decoded, values[:]), "%v != %v", decoded, values[:])
}

@(test)
port__encoder__stream__tests__single_value_u32_picks_smaller_physical__case_1_u32_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_u32_picks_smaller_physical(t, 0, Physical_Encoding_Var_Int{})
}

@(test)
port__encoder__stream__tests__single_value_u32_picks_smaller_physical__case_2_u32_small :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_u32_picks_smaller_physical(t, 5, Physical_Encoding_Var_Int{})
}

@(test)
port__encoder__stream__tests__single_value_u32_picks_smaller_physical__case_3_u32_two_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_u32_picks_smaller_physical(t, 1000, Physical_Encoding_Var_Int{})
}

@(test)
port__encoder__stream__tests__single_value_u32_picks_smaller_physical__case_4_u32_boundary_lo :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_u32_picks_smaller_physical(t, (1 << 28) - 1, Physical_Encoding_Var_Int{})
}

@(test)
port__encoder__stream__tests__single_value_u32_picks_smaller_physical__case_5_u32_boundary_hi :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_u32_picks_smaller_physical(t, 1 << 28, Physical_Encoding_None{})
}

@(test)
port__encoder__stream__tests__single_value_u32_picks_smaller_physical__case_6_u32_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_u32_picks_smaller_physical(t, max(u32), Physical_Encoding_None{})
}

@(private = "file")
single_value_i32_picks_smaller_physical :: proc(t: ^testing.T, v: i32, expected_physical: Physical_Encoding) {
	enc := encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	ctx := stream_ctx_prop_data("test")
	values := [1]i32{v}
	err := codecs_write_int_stream(&codecs, values[:], &ctx, &enc)
	testing.expectf(t, err == nil, "%v", err)

	p := parser_default()
	rest, stream, parse_err := parse_stream(enc.data[:], .Int, &p)
	parsed := assert_empty(t, rest, stream, parse_err)
	testing.expect_value(t, parsed.meta.encoding.logical, Logical_Encoding(Int_Logical(Int_Logical_None{})))
	testing.expect_value(t, parsed.meta.encoding.physical, expected_physical)
}

@(test)
port__encoder__stream__tests__single_value_i32_picks_smaller_physical__case_1_i32_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_i32_picks_smaller_physical(t, 0, Physical_Encoding_Var_Int{})
}

@(test)
port__encoder__stream__tests__single_value_i32_picks_smaller_physical__case_2_i32_neg_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_i32_picks_smaller_physical(t, -1, Physical_Encoding_Var_Int{})
}

@(test)
port__encoder__stream__tests__single_value_i32_picks_smaller_physical__case_3_i32_small_neg :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_i32_picks_smaller_physical(t, -1000, Physical_Encoding_Var_Int{})
}

@(test)
port__encoder__stream__tests__single_value_i32_picks_smaller_physical__case_4_i32_large_pos :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_i32_picks_smaller_physical(t, max(i32), Physical_Encoding_None{})
}

@(test)
port__encoder__stream__tests__single_value_i32_picks_smaller_physical__case_5_i32_large_neg :: proc(t: ^testing.T) {
	testkit.begin(t)
	single_value_i32_picks_smaller_physical(t, min(i32), Physical_Encoding_None{})
}

// `Encoder_Config.allow_fastpfor` gates `FastPFOR` selection in the auto path.
@(test)
port__encoder__stream__tests__allow_fastpfor_gates_fastpfor_selection :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 12-bit pseudo-random values: not sequential and not run-heavy.
	// FastPFOR bit-packing beats VarInt here, so it wins the competition when allowed.
	values := make([]u32, 2000)
	defer delete(values)
	for &v, i in values {
		v = u32(i) * 2_654_435_761 % 4096
	}

	on := encoder_config_with_fastpfor(encoder_config_from_profile(Profile_Native(.Cellular4_G)), true)
	off := encoder_config_with_fastpfor(encoder_config_from_profile(Profile_Native(.Cellular4_G)), false)

	fastpfor := Physical_Encoding(Fast_PFor_Kind.Block256_Be)
	testing.expectf(
		t,
		auto_physical(t, values, on) == fastpfor,
		"FastPFOR should win for this data when allow_fastpfor = true",
	)
	testing.expectf(
		t,
		auto_physical(t, values, off) != fastpfor,
		"allow_fastpfor = false must prevent FastPFOR from being selected",
	)
}

// Test roundtrip: write -> parse -> equality for stream serialization
@(private = "file")
test_stream_roundtrip :: proc(
	t: ^testing.T,
	stream_type: Stream_Type,
	num_values: u32,
	logical_encoding: Logical_Encoding,
	physical_encoding: Physical_Encoding,
	data_bytes: []u8,
	is_bool: bool,
) {
	stream := Encoded_Stream {
		meta = Stream_Meta {
			stream_type = stream_type,
			encoding = Int_Encoding{logical = logical_encoding, physical = physical_encoding},
			num_values = num_values,
		},
		data = slice.clone_to_dynamic(data_bytes),
	}
	defer encoded_stream_destroy(&stream)

	// Write to buffer
	buffer: [dynamic]u8
	defer delete(buffer)
	write_err: Mlt_Error
	if is_bool {
		write_err = dynamic_write_boolean_stream(&buffer, &stream)
	} else {
		write_err = dynamic_write_stream(&buffer, &stream)
	}
	testing.expectf(t, write_err == nil, "%v", write_err)

	// Parse back
	hint := logical_encoding_kind(stream.meta.encoding.logical)
	p := parser_default()
	rest: []u8
	raw: Raw_Stream
	parse_err: Mlt_Error
	if is_bool {
		rest, raw, parse_err = parse_bool_stream(buffer[:], &p)
	} else {
		rest, raw, parse_err = parse_stream(buffer[:], hint, &p)
	}
	parsed := assert_empty(t, rest, raw, parse_err)

	testing.expectf(t, parsed.meta == stream.meta, "metadata mismatch: %v != %v", parsed.meta, stream.meta)
	testing.expectf(t, slice.equal(stream.data[:], parsed.data), "data mismatch")
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_01_new_encoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Dictionary_Type.None,
		2,
		Int_Logical(Int_Logical_None{}),
		Physical_Encoding_None{},
		{0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_02_new_encoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Dictionary_Type.Vertex,
		2,
		Vertex_Logical(Vertex_Logical_Componentwise_Delta{}),
		Physical_Encoding_None{},
		{0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_03_new_encoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Offset_Type.Vertex,
		3,
		Int_Logical(Int_Logical_None{}),
		Physical_Encoding_None{},
		{0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_04_varint :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Dictionary_Type.None,
		4,
		Int_Logical(Int_Logical_None{}),
		Physical_Encoding_Var_Int{},
		{0x0A, 0x14, 0x1E, 0x28},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_05_varint :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Dictionary_Type.None,
		5,
		Int_Logical(Int_Logical_Delta{}),
		Physical_Encoding_Var_Int{},
		{0x00, 0x02, 0x02, 0x02, 0x02},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_06_varint :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Length_Type.Var_Binary,
		3,
		Int_Logical(Int_Logical_Delta{}),
		Physical_Encoding_Var_Int{},
		{0x00, 0x02, 0x02},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_07_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Dictionary_Type.None,
		6,
		Int_Logical(Int_Logical_Rle(Rle_Meta{runs = 3, num_rle_values = 6})),
		Physical_Encoding_Var_Int{},
		{0x03, 0x02, 0x01, 0x0A, 0x14, 0x1E},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_08_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Dictionary_Type.None,
		4,
		Int_Logical(Int_Logical_Delta_Rle(Rle_Meta{runs = 2, num_rle_values = 5})),
		Physical_Encoding_Var_Int{},
		{0x03, 0x02, 0x00, 0x02},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_09_morton :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Dictionary_Type.Morton,
		4,
		Vertex_Logical(Morton{bits = 16, shift = 0}),
		Physical_Encoding_Var_Int{},
		{0x01, 0x02, 0x03, 0x04},
		false,
	)
}

@(test)
port__encoder__stream__tests__test_stream_roundtrip__case_10_boolean :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_stream_roundtrip(
		t,
		Stream_Type_Present{},
		16,
		Bool_Logical(Rle_Meta{runs = 2, num_rle_values = 2}),
		Physical_Encoding_Var_Int{},
		{0xFF, 0x00},
		true,
	)
}

@(test)
port__encoder__stream__tests__test_morton_parse_rejects_too_many_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	stream := Encoded_Stream {
		meta = Stream_Meta {
			stream_type = Dictionary_Type.Morton,
			encoding = Int_Encoding {
				logical = Vertex_Logical(Morton{bits = 17, shift = 0}),
				physical = Physical_Encoding_Var_Int{},
			},
			num_values = 1,
		},
		data = slice.clone_to_dynamic([]u8{0}),
	}
	defer encoded_stream_destroy(&stream)
	buffer: [dynamic]u8
	defer delete(buffer)
	write_err := dynamic_write_stream(&buffer, &stream)
	testing.expectf(t, write_err == nil, "%v", write_err)

	p := parser_default()
	_, _, err := parse_stream(buffer[:], .Int, &p)
	testing.expectf(t, err != nil, "expected an error")
	bits, ok := err.(Mlt_Error_Invalid_Morton_Bits)
	testing.expectf(t, ok && bits == 17, "%v", err)
}

// A `VarInt` stream with huge `num_values` but `byte_length=0`.
//
// `Wire: stream_type=0x00 | enc=0x02(VarInt) | num_values=0xd5_ff_d5_ff_03 | byte_length=0x00`
// The memory budget is checked at parse time: `num_values * 8 = ~8 GB > 10 MB limit`.
@(test)
port__encoder__stream__tests__test_varint_stream_huge_num_values_empty_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	// enc_byte = 0x02 -> logical1=0(None), logical2=0(None), physical=2(VarInt)
	// num_values = 0xd5 0xff 0xd5 0xff 0x03 = 1_073_053_653 (valid u32, 5-byte varint)
	// byte_length = 0x00 -> 0 bytes of data
	wire := []u8{0x00, 0x02, 0xd5, 0xff, 0xd5, 0xff, 0x03, 0x00}
	// Parsing must fail: budget reserves num_values * 8 ≈ 8 GB which exceeds the 10 MB limit.
	p := parser_default()
	_, _, result := parse_stream(wire, .Int, &p)
	testing.expect(t, result != nil, "parse must fail when num_values * 8 exceeds the memory budget")
}

// RLE mismatch regression: `num_rle_values` in stream header doesn't equal sum of runs.
//
// `rle_meta_decode` must return an error instead of allocating based on the
// header-declared `num_rle_values` when the actual run sum differs.
@(test)
port__encoder__stream__tests__test_rle_num_rle_values_mismatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	// runs=1, num_rle_values=max(u32) (declared), but the single run has value 1.
	// Sum of runs = 1 ≠ max(u32) -> must error before allocating ~16 GB.
	rle := Rle_Meta {
		runs           = 1,
		num_rle_values = max(u32),
	}
	// data = [run_len=1, value=42] (1 run of length 1 with value 42)
	data := [2]u32{1, 42}
	d := decoder_default()
	defer decoder_destroy(&d)
	out, result := rle_meta_decode(rle, data[:], &d)
	defer delete(out)
	testing.expect(t, result != nil, "must reject mismatched num_rle_values before allocating")
}

// Each field's variants drawn uniformly.
@(private = "file")
draw_int_encoder :: proc() -> Int_Encoder {
	logical := Logical_Encoder(rand.int_max(len(Logical_Encoder)))
	physical := Physical_Encoder(rand.int_max(len(Physical_Encoder)))
	return Int_Encoder{logical = logical, physical = physical}
}

// Redraws until the physical encoder is not FastPFOR.
@(private = "file")
encoding_no_fastpfor :: proc() -> Int_Encoder {
	for {
		v := draw_int_encoder()
		if v.physical != .Fast_PFOR {
			return v
		}
	}
}

// Up to 99 integers, in temp memory.
@(private = "file")
draw_ints :: proc($T: typeid) -> []T {
	out := make([]T, rand.int_max(100), context.temp_allocator)
	for &v in out {
		v = T(rand.uint64())
	}
	return out
}

// Deduplicate strings and return (`offset_indices`, `unique_lengths`).
//
// Both from the context allocator; free with `delete`.
@(private = "file")
dedup_and_get_parts :: proc(t: ^testing.T, values: []string) -> ([]u32, []u32) {
	unique, offset_indices, err := dedup_strings(values)
	testing.expectf(t, err == nil, "%v", err)
	defer delete(unique)
	lengths, lengths_err := strings_to_lengths(unique[:])
	testing.expectf(t, lengths_err == nil, "%v", lengths_err)
	return offset_indices[:], lengths[:]
}

@(private = "file")
test_encode_strings_dict :: proc(t: ^testing.T, values: []string, expected_offsets: []u32, expected_lengths: []u32) {
	offsets, lengths := dedup_and_get_parts(t, values)
	defer delete(offsets, context.allocator)
	defer delete(lengths, context.allocator)
	testing.expectf(t, slice.equal(offsets, expected_offsets), "%v != %v", offsets, expected_offsets)
	testing.expectf(t, slice.equal(lengths, expected_lengths), "%v != %v", lengths, expected_lengths)
}

@(test)
port__encoder__stream__tests__test_encode_strings_dict__case_1_with_duplicates :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_encode_strings_dict(
		t,
		{"apple", "banana", "apple", "cherry", "banana", "apple"},
		{0, 1, 0, 2, 1, 0},
		{5, 6, 6},
	)
}

@(test)
port__encoder__stream__tests__test_encode_strings_dict__case_2_all_unique :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_encode_strings_dict(t, {"a", "b", "c", "d"}, {0, 1, 2, 3}, {1, 1, 1, 1})
}

@(test)
port__encoder__stream__tests__test_encode_strings_dict__case_3_all_same :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_encode_strings_dict(t, {"same", "same", "same", "same"}, {0, 0, 0, 0}, {4})
}

// Writes `values` as an integer stream with `encoding`, and parses the stream
// back; the encoder is returned for the caller to free.
@(private = "file")
write_and_parse :: proc(t: ^testing.T, values: []$T, encoding: Int_Encoder) -> (Encoder, Raw_Stream) {
	enc := encoder_explicit(explicit_encoder_all(encoding))
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	ctx := stream_ctx_prop_data("test")
	err := codecs_write_int_stream(&codecs, values, &ctx, &enc)
	testing.expectf(t, err == nil, "%v", err)
	p := parser_default()
	rest, stream, parse_err := parse_stream(enc.data[:], .Int, &p)
	return enc, assert_empty(t, rest, stream, parse_err)
}

@(test)
port__encoder__stream__tests__test_i8_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		values := draw_ints(i8)
		encoding := draw_int_encoder()
		widened := make([]i32, len(values), context.temp_allocator)
		for v, i in values {
			widened[i] = i32(v)
		}
		enc, parsed_stream := write_and_parse(t, widened, encoding)
		defer encoder_destroy(&enc)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded_values, err := raw_stream_decode_narrow(i8, i32, parsed_stream, &d)
		defer delete(decoded_values)
		testing.expectf(t, err == nil, "%v", err)

		testing.expectf(
			t,
			slice.equal(decoded_values[:], values),
			"%v != %v (%v)",
			decoded_values[:],
			values,
			encoding,
		)
	})
}

@(test)
port__encoder__stream__tests__test_u8_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		values := draw_ints(u8)
		encoding := draw_int_encoder()
		widened := make([]u32, len(values), context.temp_allocator)
		for v, i in values {
			widened[i] = u32(v)
		}
		enc, parsed_stream := write_and_parse(t, widened, encoding)
		defer encoder_destroy(&enc)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded_values, err := raw_stream_decode_narrow(u8, u32, parsed_stream, &d)
		defer delete(decoded_values)
		testing.expectf(t, err == nil, "%v", err)

		testing.expectf(
			t,
			slice.equal(decoded_values[:], values),
			"%v != %v (%v)",
			decoded_values[:],
			values,
			encoding,
		)
	})
}

@(test)
port__encoder__stream__tests__test_u32_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		values := draw_ints(u32)
		encoding := draw_int_encoder()
		enc := encoder_explicit(explicit_encoder_all(encoding))
		defer encoder_destroy(&enc)
		codecs := codecs_default()
		defer codecs_destroy(&codecs)
		ctx := stream_ctx_prop_data("test")
		err := codecs_write_int_stream(&codecs, values, &ctx, &enc)
		testing.expectf(t, err == nil, "%v", err)
		decoded_values := roundtrip_stream_u32s(t, enc.data[:])
		defer delete(decoded_values, context.allocator)
		testing.expectf(t, slice.equal(decoded_values, values), "%v != %v (%v)", decoded_values, values, encoding)
	})
}

@(test)
port__encoder__stream__tests__test_i32_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		values := draw_ints(i32)
		encoding := draw_int_encoder()
		enc, parsed_stream := write_and_parse(t, values, encoding)
		defer encoder_destroy(&enc)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded_values, err := raw_stream_decode_ints(i32, parsed_stream, &d)
		defer delete(decoded_values)
		testing.expectf(t, err == nil, "%v", err)

		testing.expectf(
			t,
			slice.equal(decoded_values[:], values),
			"%v != %v (%v)",
			decoded_values[:],
			values,
			encoding,
		)
	})
}

@(test)
port__encoder__stream__tests__test_u64_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		values := draw_ints(u64)
		encoding := encoding_no_fastpfor()
		enc, parsed_stream := write_and_parse(t, values, encoding)
		defer encoder_destroy(&enc)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded_values, err := raw_stream_decode_ints(u64, parsed_stream, &d)
		defer delete(decoded_values)
		testing.expectf(t, err == nil, "%v", err)

		testing.expectf(
			t,
			slice.equal(decoded_values[:], values),
			"%v != %v (%v)",
			decoded_values[:],
			values,
			encoding,
		)
	})
}

@(test)
port__encoder__stream__tests__test_i64_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		values := draw_ints(i64)
		encoding := encoding_no_fastpfor()
		enc, parsed_stream := write_and_parse(t, values, encoding)
		defer encoder_destroy(&enc)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded_values, err := raw_stream_decode_ints(i64, parsed_stream, &d)
		defer delete(decoded_values)
		testing.expectf(t, err == nil, "%v", err)

		testing.expectf(
			t,
			slice.equal(decoded_values[:], values),
			"%v != %v (%v)",
			decoded_values[:],
			values,
			encoding,
		)
	})
}

// Up to 99 floats of any bit pattern, NaNs and infinities included, in temp
// memory.
@(private = "file")
draw_floats :: proc($T: typeid, $B: typeid) -> []T {
	out := make([]T, rand.int_max(100), context.temp_allocator)
	for &v in out {
		v = transmute(T)B(rand.uint64())
	}
	return out
}

@(private = "file")
test_float_roundtrip :: proc(t: ^testing.T, values: []$T) {
	owned_stream, encode_err := encoded_stream_encode_floats(values)
	defer encoded_stream_destroy(&owned_stream)
	testing.expectf(t, encode_err == nil, "%v", encode_err)

	buf: [dynamic]u8
	defer delete(buf)
	parsed_stream := roundtrip_stream(t, &buf, &owned_stream)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded_values, err := raw_stream_decode_floats(T, parsed_stream, &d)
	defer delete(decoded_values)
	testing.expectf(t, err == nil, "%v", err)

	testing.expect_value(t, len(decoded_values), len(values))
	for i in 0 ..< min(len(decoded_values), len(values)) {
		when T == f32 {
			v1, v2 := transmute(u32)decoded_values[i], transmute(u32)values[i]
		} else {
			v1, v2 := transmute(u64)decoded_values[i], transmute(u64)values[i]
		}
		testing.expectf(t, v1 == v2, "despite being semantically equal, the values are not actually equal")
	}
}

@(test)
port__encoder__stream__tests__test_f32_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		test_float_roundtrip(t, draw_floats(f32, u32))
	})
}

@(test)
port__encoder__stream__tests__test_f64_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		test_float_roundtrip(t, draw_floats(f64, u64))
	})
}

// ---------------------------------------------------------------------------
// The golden comparison: testdata/encoder02.txt, one `<op> <args> =>
// <result>` per line (testdata/encoder02_README.md).

// Runs `run` over every golden line whose op is in `ops`, comparing its
// result exactly, each line with an arena as the context allocator; returns
// how many lines ran.
@(private)
encoder02_golden_run :: proc(
	t: ^testing.T,
	ops: []string,
	run: proc(t: ^testing.T, op: string, args: string) -> string,
) -> int {
	path := testkit.package_file("testdata/encoder02.txt")
	data, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return 0
	}
	defer delete(data)

	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {
		return 0
	}
	defer virtual.arena_destroy(&arena)

	text := string(data)
	lines := 0
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		call, _, expected := strings.partition(line, " => ")
		op, _, args := strings.partition(call, " ")
		if !slice.contains(ops, op) {
			continue
		}
		lines += 1
		context.allocator = virtual.arena_allocator(&arena)
		got := run(t, op, args)
		if got != expected {
			shown := call if len(call) <= 300 else call[:300]
			testing.expectf(t, false, "%s\n  got      %.300s\n  expected %.300s", shown, got, expected)
		}
		virtual.arena_free_all(&arena)
	}
	return lines
}

// Bytes as the golden writes them: `~` when empty, lowercase hex up to 512
// bytes, else `#<len>:<FNV-1a 64 as 16 hex digits>`. In the context allocator.
@(private)
encoder02_golden_bytes :: proc(bytes_: []u8) -> string {
	if len(bytes_) == 0 {
		return "~"
	}
	if len(bytes_) > 512 {
		h := u64(0xcbf2_9ce4_8422_2325)
		for b in bytes_ {
			h ~= u64(b)
			h *= 0x0000_0100_0000_01b3
		}
		return fmt.aprintf("#%d:%016x", len(bytes_), h)
	}
	return encoder02_golden_hex(bytes_)
}

// Lowercase hex, in the context allocator.
@(private)
encoder02_golden_hex :: proc(bytes_: []u8) -> string {
	digits := "0123456789abcdef"
	out := make([]u8, 2 * len(bytes_))
	for b, i in bytes_ {
		out[2 * i] = digits[b >> 4]
		out[2 * i + 1] = digits[b & 0xf]
	}
	return string(out)
}

// Hex back to bytes, in the context allocator.
@(private)
encoder02_golden_unhex :: proc(s: string) -> []u8 {
	out := make([]u8, len(s) / 2)
	for i in 0 ..< len(out) {
		v, _ := strconv.parse_u64_of_base(s[2 * i:2 * i + 2], 16)
		out[i] = u8(v)
	}
	return out
}

// An error as the golden writes it: `!` and its message.
@(private)
encoder02_golden_error :: proc(err: Mlt_Error) -> string {
	b := strings.builder_make()
	strings.write_byte(&b, '!')
	mlt_error_format(&b, err)
	return strings.to_string(b)
}

// Comma-separated decimals, `.` for none, in the context allocator.
@(private)
encoder02_golden_list :: proc(values: []$T) -> string {
	if len(values) == 0 {
		return "."
	}
	b := strings.builder_make()
	for v, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprint(&b, v)
	}
	return strings.to_string(b)
}

// A string list: `.` for none, else comma-separated hex of each string's
// bytes, `~` for an empty one. In the context allocator.
@(private)
encoder02_golden_strings :: proc(s: string) -> []string {
	if s == "." {
		return nil
	}
	parts := strings.split(s, ",")
	for &p in parts {
		p = "" if p == "~" else string(encoder02_golden_unhex(p))
	}
	return parts
}

// `encoder02_golden_strings`' inverse.
@(private)
encoder02_golden_strings_text :: proc(values: []string) -> string {
	if len(values) == 0 {
		return "."
	}
	b := strings.builder_make()
	for v, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, "~" if len(v) == 0 else encoder02_golden_hex(transmute([]u8)v))
	}
	return strings.to_string(b)
}

// The oracle's xorshift64.
@(private = "file")
golden_rng_next :: proc(x: ^u64) -> u64 {
	v := x^
	v ~= v << 13
	v ~= v >> 7
	v ~= v << 17
	x^ = v
	return v
}

@(private = "file")
golden_mask :: proc(bits_: u64) -> u64 {
	return max(u64) if bits_ >= 64 else (u64(1) << bits_) - 1
}

// The values a spec names, as `i64` bit patterns (the README's generators).
// In the context allocator.
@(private)
encoder02_golden_values :: proc(spec: string) -> []i64 {
	parts := strings.split(spec, ":")
	num :: proc(s: string) -> i64 {
		v, _ := strconv.parse_i64(s)
		return v
	}
	out: [dynamic]i64
	switch parts[0] {
	case "rand":
		rng := u64(num(parts[1]))
		bits := u64(num(parts[3]))
		for _ in 0 ..< num(parts[2]) {
			append(&out, i64(golden_rng_next(&rng) & golden_mask(bits)))
		}
	case "srand":
		rng := u64(num(parts[1]))
		bits := u64(num(parts[3]))
		for _ in 0 ..< num(parts[2]) {
			append(&out, i64(golden_rng_next(&rng) & golden_mask(bits)) - (i64(1) << (bits - 1)))
		}
	case "seq":
		start, step := num(parts[1]), num(parts[2])
		for i in 0 ..< num(parts[3]) {
			append(&out, start + i * step)
		}
	case "runs":
		rng := u64(num(parts[1]))
		n, bits, maxrun := int(num(parts[2])), u64(num(parts[3])), u64(num(parts[4]))
		for len(out) < n {
			v := i64(golden_rng_next(&rng) & golden_mask(bits))
			run := 1 + golden_rng_next(&rng) % maxrun
			for _ in 0 ..< run {
				if len(out) < n {
					append(&out, v)
				}
			}
		}
	case ".":
	case:
		for s in strings.split(spec, ",") {
			append(&out, num(s))
		}
	}
	return out[:]
}

// The bools a spec names (the README's generators), in the context allocator.
@(private = "file")
golden_bools :: proc(spec: string) -> []bool {
	parts := strings.split(spec, ":")
	num :: proc(s: string) -> u64 {
		v, _ := strconv.parse_u64(s)
		return v
	}
	out: [dynamic]bool
	switch parts[0] {
	case "brand":
		rng := num(parts[1])
		for _ in 0 ..< num(parts[2]) {
			append(&out, golden_rng_next(&rng) & 1 == 1)
		}
	case "bruns":
		rng := num(parts[1])
		n, maxrun := int(num(parts[2])), num(parts[3])
		for len(out) < n {
			v := golden_rng_next(&rng) & 1 == 1
			run := 1 + golden_rng_next(&rng) % maxrun
			for _ in 0 ..< run {
				if len(out) < n {
					append(&out, v)
				}
			}
		}
	case ".":
	case:
		for c in transmute([]u8)spec {
			append(&out, c == '1')
		}
	}
	return out[:]
}

@(private = "file")
golden_encoder :: proc(config: string) -> Encoder {
	switch config {
	case "native":
		return encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
	case "nofastpfor":
		return encoder_make(
			encoder_config_with_fastpfor(encoder_config_from_profile(Profile_Native(.Cellular4_G)), false),
		)
	case "web":
		return encoder_make(encoder_config_from_profile(Profile_Web(.Cellular4_G)))
	}
	parts := strings.split(config, ":")
	logical: Logical_Encoder
	switch parts[1] {
	case "none":
		logical = .None
	case "delta":
		logical = .Delta
	case "rle":
		logical = .Rle
	case "delta-rle":
		logical = .Delta_Rle
	}
	physical: Physical_Encoder
	switch parts[2] {
	case "none":
		physical = .None
	case "varint":
		physical = .Var_Int
	case "fastpfor":
		physical = .Fast_PFOR
	}
	return encoder_explicit(explicit_encoder_all(Int_Encoder{logical = logical, physical = physical}))
}

@(private = "file")
golden_convert :: proc($T: typeid, values: []i64) -> []T {
	out := make([]T, len(values))
	for v, i in values {
		out[i] = T(v)
	}
	return out
}

@(private = "file")
golden_write_int :: proc(ty: string, config: string, values: []i64) -> string {
	enc := golden_encoder(config)
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	ctx := stream_ctx_prop_data("test")
	err: Mlt_Error
	switch ty {
	case "u8":
		err = codecs_write_int_stream(&codecs, golden_convert(u8, values), &ctx, &enc)
	case "i8":
		err = codecs_write_int_stream(&codecs, golden_convert(i8, values), &ctx, &enc)
	case "u32":
		err = codecs_write_int_stream(&codecs, golden_convert(u32, values), &ctx, &enc)
	case "i32":
		err = codecs_write_int_stream(&codecs, golden_convert(i32, values), &ctx, &enc)
	case "u64":
		err = codecs_write_int_stream(&codecs, golden_convert(u64, values), &ctx, &enc)
	case "i64":
		err = codecs_write_int_stream(&codecs, golden_convert(i64, values), &ctx, &enc)
	}
	if err != nil {
		return encoder02_golden_error(err)
	}
	return encoder02_golden_bytes(enc.data[:])
}

@(private = "file")
golden_floats :: proc($T: typeid, $B: typeid, spec: string) -> []T {
	if spec == "." {
		return nil
	}
	parts := strings.split(spec, ",")
	out := make([]T, len(parts))
	for p, i in parts {
		v, _ := strconv.parse_u64_of_base(p, 16)
		out[i] = transmute(T)B(v)
	}
	return out
}

@(private = "file")
golden_stream_line :: proc(t: ^testing.T, op: string, args: string) -> string {
	switch op {
	case "int":
		ty, _, rest := strings.partition(args, " ")
		config, _, spec := strings.partition(rest, " ")
		return golden_write_int(ty, config, encoder02_golden_values(spec))
	case "bool":
		kind, _, spec := strings.partition(args, " ")
		enc := encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
		defer encoder_destroy(&enc)
		codecs := codecs_default()
		defer codecs_destroy(&codecs)
		stream_type: Stream_Type = Stream_Type_Present{} if kind == "present" else Dictionary_Type.None
		if err := codecs_write_bool_stream(&codecs, golden_bools(spec), stream_type, &enc); err != nil {
			return encoder02_golden_error(err)
		}
		return encoder02_golden_bytes(enc.data[:])
	case "float":
		ty, _, spec := strings.partition(args, " ")
		enc := encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
		defer encoder_destroy(&enc)
		codecs := codecs_default()
		defer codecs_destroy(&codecs)
		ctx := stream_ctx_prop_data("f")
		err: Mlt_Error
		if ty == "f32" {
			err = codecs_write_float_stream(&codecs, golden_floats(f32, u32, spec), &ctx, &enc)
		} else {
			err = codecs_write_float_stream(&codecs, golden_floats(f64, u64, spec), &ctx, &enc)
		}
		if err != nil {
			return encoder02_golden_error(err)
		}
		return encoder02_golden_bytes(enc.data[:])
	case "dedup":
		unique, indices, err := dedup_strings(encoder02_golden_strings(args))
		if err != nil {
			return encoder02_golden_error(err)
		}
		return fmt.aprintf("%s %s", encoder02_golden_strings_text(unique[:]), encoder02_golden_list(indices[:]))
	}
	return "?"
}

// Integer, bool and float streams and string deduplication, over edge cases,
// generated data and the streams of real tiles, match what mlt-core writes.
@(test)
port__encoder__stream__streams_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder02_golden_run(t, {"int", "bool", "float", "dedup"}, golden_stream_line)
	testing.expect_value(t, lines, 5112 + 118 + 8 + 118)
}
