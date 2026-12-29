#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

@(test)
port__decoder__stream__logical__tests__test_decode_rle_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	rle := Rle_Meta {
		runs           = 0,
		num_rle_values = 0,
	}
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := rle_meta_decode(rle, []u32{}, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(decoded), 0)
}

@(test)
port__decoder__stream__logical__tests__test_decode_rle_invalid_stream_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Valid RLE for runs=2 needs 4 elements (2 run lengths + 2 values). Only 3 provided.
	rle := Rle_Meta {
		runs           = 2,
		num_rle_values = 3,
	}
	data := [?]u32{1, 2, 3}
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := rle_meta_decode(rle, data[:], &d)
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e.actual == 3 && e.expected == 4, "%v", err)
}

value :: proc(logical: Logical_Encoding) -> Logical_Value {
	encoding := Int_Encoding {
		logical  = logical,
		physical = Physical_Encoding_Var_Int{},
	}
	return Logical_Value{meta = Stream_Meta{stream_type = Dictionary_Type.None, encoding = encoding, num_values = 2}}
}

@(test)
port__decoder__stream__logical__tests__a_raw_u64_stream_passes_through :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := logical_value_decode_u64(value(Int_Logical(Int_Logical_None{})), {7, 9}, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(decoded[:], []u64{7, 9}))
}

a_decoder_rejects_an_encoding_of_another_kind :: proc(t: ^testing.T, logical: Logical_Encoding, target: string) {
	v := value(logical)
	d := decoder_default()
	defer decoder_destroy(&d)
	err: Mlt_Error
	switch target {
	case "u32":
		out: [dynamic]u32
		out, err = logical_value_decode_u32(v, {}, &d)
		delete(out)
	case "i64":
		out: [dynamic]i64
		out, err = logical_value_decode_i64(v, {}, &d)
		delete(out)
	case "u64":
		out: [dynamic]u64
		out, err = logical_value_decode_u64(v, {}, &d)
		delete(out)
	case:
		out: [dynamic]i32
		out, err = logical_value_decode_i32(v, {}, &d)
		delete(out)
	}
	e, ok := err.(Mlt_Error_Unsupported_Logical_Encoding)
	testing.expectf(t, ok && e.encoding == logical && e.used_for == target, "%v", err)
}

@(test)
port__decoder__stream__logical__tests__a_decoder_rejects_an_encoding_of_another_kind__case_1_i32_bool :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_decoder_rejects_an_encoding_of_another_kind(t, Bool_Logical(Bool_Logical_None{}), "i32")
}

@(test)
port__decoder__stream__logical__tests__a_decoder_rejects_an_encoding_of_another_kind__case_2_i32_float :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_decoder_rejects_an_encoding_of_another_kind(t, Float_Logical(Float_Logical_None{}), "i32")
}

@(test)
port__decoder__stream__logical__tests__a_decoder_rejects_an_encoding_of_another_kind__case_3_u32_vertex :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_decoder_rejects_an_encoding_of_another_kind(t, Vertex_Logical(Vertex_Logical_None{}), "u32")
}

@(test)
port__decoder__stream__logical__tests__a_decoder_rejects_an_encoding_of_another_kind__case_4_i64_bool :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_decoder_rejects_an_encoding_of_another_kind(t, Bool_Logical(Bool_Logical_None{}), "i64")
}

@(test)
port__decoder__stream__logical__tests__a_decoder_rejects_an_encoding_of_another_kind__case_5_u64_float :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_decoder_rejects_an_encoding_of_another_kind(t, Float_Logical(Float_Logical_None{}), "u64")
}
