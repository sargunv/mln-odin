#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

DATA :: Dictionary_Type.None
VERTEX :: Dictionary_Type.Vertex

// Place two techniques into the logical fields of the encoding byte.
logical_bits :: proc(primary: Logical_Technique, secondary: Logical_Technique) -> u8 {
	return u8(primary) | (u8(secondary) >> LOGICAL2_SHIFT)
}

meta :: proc(
	stream_type: Stream_Type,
	logical: Logical_Encoding,
	physical: Physical_Encoding,
	num: u32,
) -> Stream_Meta {
	return Stream_Meta {
		stream_type = stream_type,
		encoding = Int_Encoding{logical = logical, physical = physical},
		num_values = num,
	}
}

must_morton :: proc(bits_: u32, shift: u32) -> Morton {
	m, err := morton_make(bits_, shift)
	assert(err == nil)
	return m
}

error_text :: proc(err: Mlt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, err)
	return strings.to_string(b)
}

encoding_byte_values :: proc(t: ^testing.T, meta: Stream_Meta, expected: u8) {
	meta := meta
	buf := make([dynamic]u8)
	defer delete(buf)
	err := write_stream_meta(&meta, &buf, false, 0)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, buf[1], expected)
}

@(test)
port__decoder__stream__header01__tests__encoding_byte_values__case_1_none_varint :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoding_byte_values(t, meta(DATA, Int_Logical(Int_Logical_None{}), Physical_Encoding_Var_Int{}, 5), 0x02)
}

@(test)
port__decoder__stream__header01__tests__encoding_byte_values__case_2_none_raw :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoding_byte_values(t, meta(DATA, Int_Logical(Int_Logical_None{}), Physical_Encoding_None{}, 5), 0x00)
}

@(test)
port__decoder__stream__header01__tests__encoding_byte_values__case_3_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoding_byte_values(t, meta(DATA, Int_Logical(Int_Logical_Delta{}), Physical_Encoding_Var_Int{}, 5), 0x22)
}

@(test)
port__decoder__stream__header01__tests__encoding_byte_values__case_4_cw_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoding_byte_values(
		t,
		meta(VERTEX, Vertex_Logical(Vertex_Logical_Componentwise_Delta{}), Physical_Encoding_Var_Int{}, 5),
		0x42,
	)
}

header_roundtrip :: proc(t: ^testing.T, meta: Stream_Meta) {
	meta := meta
	payload: [16]u8 = 1
	buf := make([dynamic]u8)
	defer delete(buf)
	byte_length := u32(len(payload))
	err := write_stream_meta(&meta, &buf, false, byte_length)
	testing.expectf(t, err == nil, "%v", err)
	append(&buf, ..payload[:])

	hint := logical_encoding_kind(meta.encoding.logical)
	p := parser_default()
	rest, stream, parse_err := parse_stream(buf[:], hint, &p)
	testing.expectf(t, parse_err == nil, "%v", parse_err)
	testing.expect_value(t, len(rest), 0)
	testing.expect(t, stream.meta == meta)
	testing.expect(t, slice.equal(stream.data, payload[:]))
}

@(test)
port__decoder__stream__header01__tests__header_roundtrip__case_1_none_varint :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_roundtrip(t, meta(DATA, Int_Logical(Int_Logical_None{}), Physical_Encoding_Var_Int{}, 5))
}

@(test)
port__decoder__stream__header01__tests__header_roundtrip__case_2_none_raw :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_roundtrip(t, meta(DATA, Int_Logical(Int_Logical_None{}), Physical_Encoding_None{}, 5))
}

@(test)
port__decoder__stream__header01__tests__header_roundtrip__case_3_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_roundtrip(t, meta(DATA, Int_Logical(Int_Logical_Delta{}), Physical_Encoding_Var_Int{}, 5))
}

@(test)
port__decoder__stream__header01__tests__header_roundtrip__case_4_cw_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_roundtrip(
		t,
		meta(VERTEX, Vertex_Logical(Vertex_Logical_Componentwise_Delta{}), Physical_Encoding_Var_Int{}, 5),
	)
}

@(test)
port__decoder__stream__header01__tests__header_roundtrip__case_5_bool_raw :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_roundtrip(t, meta(DATA, Bool_Logical(Bool_Logical_None{}), Physical_Encoding_None{}, 5))
}

@(test)
port__decoder__stream__header01__tests__header_roundtrip__case_6_vertex_raw :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_roundtrip(t, meta(VERTEX, Vertex_Logical(Vertex_Logical_None{}), Physical_Encoding_Var_Int{}, 5))
}

@(test)
port__decoder__stream__header01__tests__header_roundtrip__case_7_vertex_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_roundtrip(t, meta(VERTEX, Vertex_Logical(Vertex_Logical_Delta{}), Physical_Encoding_Var_Int{}, 5))
}

@(test)
port__decoder__stream__header01__tests__header_roundtrip__case_8_morton_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_roundtrip(
		t,
		meta(Dictionary_Type.Morton, Vertex_Logical(must_morton(4, 0)), Physical_Encoding_Var_Int{}, 5),
	)
}

rejects_an_encoding_the_kind_does_not_have :: proc(t: ^testing.T, logical: Logical_Combination, hint: Value_Kind) {
	buf := [?]u8{stream_type_to_byte(DATA), u8(logical), 0, 0, 0, 0}
	p := parser_default()
	_, _, err := parse_stream(buf[:], hint, &p)
	_, ok := err.(Mlt_Error_Logical_Encoding_Not_In_Kind)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__decoder__stream__header01__tests__rejects_an_encoding_the_kind_does_not_have__case_1_cw_delta_on_an_int_column :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rejects_an_encoding_the_kind_does_not_have(t, .Componentwise_Delta, .Int)
}

@(test)
port__decoder__stream__header01__tests__rejects_an_encoding_the_kind_does_not_have__case_2_delta_on_a_float_column :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rejects_an_encoding_the_kind_does_not_have(t, .Delta, .Float)
}

@(test)
port__decoder__stream__header01__tests__rejects_an_encoding_the_kind_does_not_have__case_3_morton_on_an_int_column :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rejects_an_encoding_the_kind_does_not_have(t, .Morton_Delta, .Int)
}

@(test)
port__decoder__stream__header01__tests__rejects_an_encoding_the_kind_does_not_have__case_4_rle_on_a_vertex_column :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rejects_an_encoding_the_kind_does_not_have(t, .Rle, .Vertex)
}

rle_header_roundtrip :: proc(t: ^testing.T, plain_rle: bool) {
	run_lengths := [?]u8{2, 3}
	values := [?]u8{10, 20}
	rle := Rle_Meta {
		runs           = u32(len(run_lengths)),
		num_rle_values = u32(run_lengths[0] + run_lengths[1]),
	}
	logical: Logical_Encoding
	if plain_rle {
		logical = Int_Logical(Int_Logical_Rle(rle))
	} else {
		logical = Int_Logical(Int_Logical_Delta_Rle(rle))
	}
	meta := meta(DATA, logical, Physical_Encoding_Var_Int{}, u32(len(run_lengths) + len(values)))
	payload := [?]u8{run_lengths[0], run_lengths[1], values[0], values[1]}
	buf := make([dynamic]u8)
	defer delete(buf)
	byte_length := u32(len(payload))
	err := write_stream_meta(&meta, &buf, false, byte_length)
	testing.expectf(t, err == nil, "%v", err)
	append(&buf, ..payload[:])

	p := parser_default()
	rest, stream, parse_err := parse_stream(buf[:], .Int, &p)
	testing.expectf(t, parse_err == nil, "%v", parse_err)
	testing.expect_value(t, len(rest), 0)
	testing.expect(t, stream.meta == meta)
	testing.expect(t, slice.equal(stream.data, payload[:]))
}

@(test)
port__decoder__stream__header01__tests__rle_header_roundtrip__case_1_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	rle_header_roundtrip(t, true)
}

@(test)
port__decoder__stream__header01__tests__rle_header_roundtrip__case_2_delta_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	rle_header_roundtrip(t, false)
}

combination_holds_both_field_bits :: proc(
	t: ^testing.T,
	combination: Logical_Combination,
	primary: Logical_Technique,
	secondary: Logical_Technique,
) {
	testing.expect_value(t, u8(combination), logical_bits(primary, secondary))
}

@(test)
port__decoder__stream__header01__tests__combination_holds_both_field_bits__case_1_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	combination_holds_both_field_bits(t, .None, .None, .None)
}

@(test)
port__decoder__stream__header01__tests__combination_holds_both_field_bits__case_2_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	combination_holds_both_field_bits(t, .Delta, .Delta, .None)
}

@(test)
port__decoder__stream__header01__tests__combination_holds_both_field_bits__case_3_delta_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	combination_holds_both_field_bits(t, .Delta_Rle, .Delta, .Rle)
}

@(test)
port__decoder__stream__header01__tests__combination_holds_both_field_bits__case_4_cw_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	combination_holds_both_field_bits(t, .Componentwise_Delta, .Componentwise_Delta, .None)
}

@(test)
port__decoder__stream__header01__tests__combination_holds_both_field_bits__case_5_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	combination_holds_both_field_bits(t, .Rle, .Rle, .None)
}

@(test)
port__decoder__stream__header01__tests__combination_holds_both_field_bits__case_6_morton_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	combination_holds_both_field_bits(t, .Morton_Delta, .Morton, .Delta)
}

write_rejects_a_v2_logical_encoding :: proc(t: ^testing.T, logical: Logical_Encoding, expected: string) {
	meta := meta(DATA, logical, Physical_Encoding_Var_Int{}, 4)
	buf := make([dynamic]u8)
	defer delete(buf)
	err := write_stream_meta(&meta, &buf, false, 0)
	testing.expectf(t, err != nil, "expected an error")
	testing.expect_value(t, error_text(err), expected)
}

@(test)
port__decoder__stream__header01__tests__write_rejects_a_v2_logical_encoding__case_1_delta2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	write_rejects_a_v2_logical_encoding(
		t,
		Int_Logical(Int_Logical_Delta2{}),
		"unsupported logical encoding Int(Delta2) for v1, which has no second-order deltas",
	)
}

@(test)
port__decoder__stream__header01__tests__write_rejects_a_v2_logical_encoding__case_2_predicted :: proc(t: ^testing.T) {
	testkit.begin(t)
	write_rejects_a_v2_logical_encoding(
		t,
		Vertex_Logical(Vertex_Logical_Predicted{}),
		"unsupported logical encoding Vertex(Predicted) for v1, which has no predicted vertices",
	)
}

@(test)
port__decoder__stream__header01__tests__write_rejects_a_v2_logical_encoding__case_3_self_delimited_byte_rle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	write_rejects_a_v2_logical_encoding(
		t,
		Bool_Logical(Bool_Logical_Self_Delimited_Byte_Rle{}),
		"unsupported logical encoding Bool(SelfDelimitedByteRle) for v1, whose byte-RLE bool streams carry header counts",
	)
}

@(test)
port__decoder__stream__header01__tests__a_vertex_stream_of_an_odd_word_count_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := [?]u8{stream_type_to_byte(VERTEX), u8(Logical_Combination.Componentwise_Delta), 5, 0}
	p := parser_default()
	_, _, err := parse_stream(buf[:], .Vertex, &p)
	testing.expect_value(t, error_text(err), "a vertex stream of 5 words does not hold whole vertices of 2 words")
}

@(test)
port__decoder__stream__header01__tests__rle_runs_that_miss_their_total_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	payload := [?]u8{2, 3, 10, 20}
	buf := [?]u8 {
		stream_type_to_byte(DATA),
		u8(Logical_Combination.Rle) | u8(Physical_Field.Var_Int),
		4,
		4,
		2,
		6,
		payload[0],
		payload[1],
		payload[2],
		payload[3],
	}
	p := parser_default()
	_, _, err := parse_stream(buf[:], .Int, &p)
	testing.expect_value(t, error_text(err), "decodable stream size expected 6, got 5")
}

rejects_invalid_logical_combination :: proc(t: ^testing.T, primary: Logical_Technique, secondary: Logical_Technique) {
	enc_byte := logical_bits(primary, secondary)
	buf := [?]u8{0, enc_byte, 0, 0}
	p := parser_default()
	_, _, err := parse_stream(buf[:], .Vertex, &p)
	_, ok := err.(Mlt_Error_Invalid_Logical_Encodings)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__decoder__stream__header01__tests__rejects_invalid_logical_combination__case_1_cw_delta_rle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rejects_invalid_logical_combination(t, .Componentwise_Delta, .Rle)
}

@(test)
port__decoder__stream__header01__tests__rejects_invalid_logical_combination__case_2_plain_morton :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rejects_invalid_logical_combination(t, .Morton, .None)
}

@(test)
port__decoder__stream__header01__tests__rejects_invalid_logical_combination__case_3_morton_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	rejects_invalid_logical_combination(t, .Morton, .Rle)
}
