#+test
#+private file
package mln_third_party_mlt_core

import "core:math/rand"
import "core:slice"
import "core:testing"

import "mln:support/testkit"

PROPTEST_CASES :: 256

// Up to 99 random values, in temp memory.
draw_vec :: proc($T: typeid) -> []T {
	out := make([]T, rand.int_max(100), context.temp_allocator)
	for &v in out {
		v = T(rand.uint64())
	}
	return out
}

@(test)
port__codecs__zigzag__tests__test_zigzag_roundtrip_i64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		data := draw_vec(i64)
		encoded := make([dynamic]u64)
		defer delete(encoded)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded, err := decode_zigzag(i64, encode_zigzag(data, &encoded), &d)
		defer delete(decoded)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect(t, slice.equal(data, decoded[:]))
	})
}

@(test)
port__codecs__zigzag__tests__test_delta_roundtrip_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		data := draw_vec(i32)
		if len(data) == 0 {
			return
		}
		encoded := make([dynamic]u32)
		defer delete(encoded)
		encode_zigzag_delta(data, &encoded)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded, err := decode_zigzag_delta(i32, i32, encoded[:], &d)
		defer delete(decoded)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect(t, slice.equal(data, decoded[:]))
	})
}

@(test)
port__codecs__zigzag__tests__test_componentwise_delta_vec2s :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(
		t,
		PROPTEST_CASES,
		proc(t: ^testing.T) {
			data := draw_vec(i32)
			if len(data) <= 1 {
				// Not a list of vertices.
				return
			}
			data_slice := data if len(data) % 2 == 0 else data[:len(data) - 1]
			encoded := make([dynamic]u32)
			defer delete(encoded)
			encoded_data := encode_componentwise_delta_vec2s(data_slice, &encoded)
			d := decoder_default()
			defer decoder_destroy(&d)
			decoded, err := decode_componentwise_delta_vec2s(i32, encoded_data, &d)
			defer delete(decoded)
			testing.expectf(t, err == nil, "%v", err)
			testing.expect(t, slice.equal(data_slice, decoded[:]))
		},
	)
}

@(test)
port__codecs__zigzag__tests__test_encode_zigzag_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	target := make([dynamic]u32)
	defer delete(target)
	testing.expect_value(t, len(encode_zigzag([]i32{}, &target)), 0)
}

@(test)
port__codecs__zigzag__tests__test_encode_zigzag_delta_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	target := make([dynamic]u32)
	defer delete(target)
	encode_zigzag_delta([]i32{}, &target)
	testing.expect_value(t, len(target), 0)
}

@(test)
port__codecs__zigzag__tests__test_decode_zigzag_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoded_u32 := []u32{0, 1, 2, 3, 4, 5, max(u32)}
	expected_i32 := []i32{0, -1, 1, -2, 2, -3, min(i32)}
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded_i32, err := decode_zigzag(i32, encoded_u32, &d)
	defer delete(decoded_i32)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(decoded_i32[:], expected_i32))
}

@(test)
port__codecs__zigzag__tests__test_decode_zigzag_i64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoded_u64 := []u64{0, 1, 2, 3, 4, 5, max(u64)}
	expected_i64 := []i64{0, -1, 1, -2, 2, -3, min(i64)}
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded_i64, err := decode_zigzag(i64, encoded_u64, &d)
	defer delete(decoded_i64)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(decoded_i64[:], expected_i64))
}

@(test)
port__codecs__zigzag__tests__test_decode_zigzag_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := decode_zigzag(i32, []u32{}, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(decoded), 0)
}

@(test)
port__codecs__zigzag__tests__test_decode_zigzag_delta_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := decode_zigzag_delta(i32, i32, []u32{}, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(decoded), 0)
}

@(test)
port__codecs__zigzag__tests__an_odd_length_pair_stream_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_componentwise_delta_vec2s(i32, []u32{0, 1, 2}, &d)
	e, ok := err.(Mlt_Error_Invalid_Pair_Stream_Size)
	testing.expectf(t, ok && e == 3, "%v", err)
}

@(test)
port__codecs__zigzag__tests__zigzag_decoding_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := decode_zigzag(i32, []u32{0, 1}, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__codecs__zigzag__tests__delta_decoding_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := decode_zigzag_delta(i32, i32, []u32{0, 1}, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__codecs__zigzag__tests__pair_decoding_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := decode_componentwise_delta_vec2s(i32, []u32{0, 1}, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__codecs__zigzag__tests__test_decode_componentwise_delta_vec2s :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []u32{1, 2, 3, 4}
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := decode_componentwise_delta_vec2s(i32, values, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(decoded[:], []i32{-1, 1, -3, 3}))
}
