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
port__codecs__rle__tests__test_rle_roundtrip_u32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		data := draw_vec(u32)
		runs, vals := encode_rle(data)
		defer delete(vals, context.allocator)
		combined := slice.clone_to_dynamic(runs)
		defer delete(combined)
		append(&combined, ..vals[:])
		num_runs := u32(len(runs))
		delete(runs, context.allocator)
		num_rle_values := u32(len(data))
		rle := Rle_Meta {
			runs           = num_runs,
			num_rle_values = num_rle_values,
		}
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded, err := rle_meta_decode(rle, combined[:], &d)
		defer delete(decoded)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect(t, slice.equal(data, decoded[:]))
	})
}

@(test)
port__codecs__rle__tests__test_byte_rle_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		data := draw_vec(u8)
		encoded := make([dynamic]u8)
		defer delete(encoded)
		buf := encode_byte_rle(data, &encoded)
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded, err := decode_byte_rle(buf, len(data), &d)
		defer delete(decoded)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect(t, slice.equal(data, decoded[:]))
	})
}

@(test)
port__codecs__rle__tests__test_encode_rle_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	runs, vals := encode_rle([]u8{})
	defer delete(runs, context.allocator)
	defer delete(vals, context.allocator)
	testing.expect_value(t, len(runs), 0)
	testing.expect_value(t, len(vals), 0)
}

@(test)
port__codecs__rle__tests__test_encode_byte_rle_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	testing.expect_value(t, len(encode_byte_rle({}, &buf)), 0)
}

@(test)
port__codecs__rle__tests__test_decode_byte_rle_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := decode_byte_rle({}, 0, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(decoded), 0)
}

@(test)
port__codecs__rle__tests__a_truncated_literal_run_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_byte_rle({0xFF}, 1, &d)
	e, ok := err.(Mlt_Error_Buffer_Underflow)
	testing.expectf(t, ok && e.needed == 1 && e.remaining == 0, "%v", err)
}

@(test)
port__codecs__rle__tests__a_repeating_run_without_its_value_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_byte_rle({0x00}, 3, &d)
	e, ok := err.(Mlt_Error_Buffer_Underflow)
	testing.expectf(t, ok && e.needed == 1 && e.remaining == 0, "%v", err)
}

@(test)
port__codecs__rle__tests__a_run_overshooting_the_declared_length_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_byte_rle({0x00, 0x41}, 1, &d)
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e.actual == 3 && e.expected == 1, "%v", err)
}

@(test)
port__codecs__rle__tests__decoding_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := decode_byte_rle({0x00, 0x41}, 3, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}
