#+test
#+private file
package mln_third_party_fastpfor

import "core:math/rand"
import "core:slice"
import "core:testing"

import "mln:support/testkit"

verify_u32_roundtrip :: proc(t: ^testing.T, input: []u32, loc := #caller_location) {
	encoded := make([]u32, len(input) * 2 + 1)
	defer delete(encoded)
	input_offset: u32 = 0
	output_offset: u32 = 0

	err := variable_byte_compress_into_slice(input, u32(len(input)), &input_offset, encoded, &output_offset)
	testing.expectf(t, err == nil, "Failed to compress: %v", err, loc = loc)

	encoded_len := output_offset
	decoded := make([]u32, len(input))
	defer delete(decoded)
	input_offset = 0
	output_offset = 0

	err = variable_byte_decompress_from_u32_slice(encoded, encoded_len, &input_offset, decoded, &output_offset)
	testing.expectf(t, err == nil, "Failed to uncompress: %v", err, loc = loc)

	testing.expectf(t, len(input) == int(output_offset), "Decoded length mismatch", loc = loc)
	testing.expectf(t, slice.equal(input, decoded[:len(input)]), "Decoded data mismatch", loc = loc)
}

// Encode, decode with the expected length, assert round-trip.
roundtrip :: proc(t: ^testing.T, data: []u32, loc := #caller_location) {
	compressed := make([dynamic]u32)
	defer delete(compressed)
	testing.expect_value(t, variable_byte_encode(data, &compressed), nil, loc = loc)

	decompressed := make([dynamic]u32)
	defer delete(decompressed)
	testing.expect_value(t, variable_byte_decode(compressed[:], &decompressed, u32(len(data))), nil, loc = loc)
	testing.expect(t, slice.equal(decompressed[:], data), loc = loc)
}

// The words, in `allocator`.
compress :: proc(data: []u32, allocator := context.allocator) -> (compressed: []u32, err: Fast_PFor_Error) {
	list := make([dynamic]u32, allocator)
	err = variable_byte_encode(data, &list)
	return list[:], err
}

// The values, in `allocator`.
decompress :: proc(
	compressed: []u32,
	expected_len: Maybe(u32),
	allocator := context.allocator,
) -> (
	decompressed: [dynamic]u32,
	err: Fast_PFor_Error,
) {
	decompressed = make([dynamic]u32, allocator)
	err = variable_byte_decode(compressed, &decompressed, expected_len)
	return
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_empty_int_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_single_small_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {5})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_single_large_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {10_878_508})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_boundary_values_7bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {0, 127})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_boundary_values_14bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {128, 16383})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_boundary_values_21bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {16384, 2_097_151})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_boundary_values_28bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {2_097_152, 268_435_455})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_boundary_values_32bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {268_435_456, max(u32)})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_increasing_sequence :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := make([dynamic]u32)
	defer delete(input)
	for i in 0 ..< u32(1000) {
		append(&input, i)
	}
	verify_u32_roundtrip(t, input[:])
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_max_and_min :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {0, max(u32)})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_powers_of_two :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := make([dynamic]u32)
	defer delete(input)
	for i in 0 ..< u32(31) {
		append(&input, u32(1) << i)
	}
	verify_u32_roundtrip(t, input[:])
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_mixed_sizes :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := []u32 {
		5, // 1 byte
		200, // 2 bytes
		20_000, // 3 bytes
		2_000_000, // 4 bytes
		200_000_000, // 5 bytes
	}
	verify_u32_roundtrip(t, input)
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_all_same_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	input: [100]u32
	slice.fill(input[:], 42)
	verify_u32_roundtrip(t, input[:])
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_alternating_small_large :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := make([dynamic]u32)
	defer delete(input)
	for i in 0 ..< 50 {
		if i % 2 == 0 {
			append(&input, 1)
		} else {
			append(&input, max(u32))
		}
	}
	verify_u32_roundtrip(t, input[:])
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_random_numbers_small :: proc(t: ^testing.T) {
	testkit.begin(t)
	seed := rand.uint64()
	rng := seed
	input := make([dynamic]u32)
	defer delete(input)

	for _ in 0 ..< 1000 {
		rng = rng * 6364136223846793005 + 1
		append(&input, u32(rng % u64(max(u32))))
	}

	verify_u32_roundtrip(t, input[:])
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_fuzz_case_regression :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Regression test from fuzzing: input [0x00a6002c]
	verify_u32_roundtrip(t, {0x00a6002c})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_sequential_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {1, 2, 3, 4, 5, 6, 7, 8, 9, 10})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_sparse_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	verify_u32_roundtrip(t, {0, 1000000, 2000000, 3000000, 4000000})
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_variable_byte_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	roundtrip(t, {1, 2, 3})
}

// `decompress_from_u32_slice` returns `OutputBufferTooSmall` when the
// output buffer is exhausted mid-stream (fast path, ≥10 bytes remaining).
@(test)
port__rust__integer_compression__variable_byte__tests__test_decompress_output_too_small_fast_path :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Encode 16 values so the fast path (≥10 bytes) is exercised.
	input: [16]u32
	for &v, i in input {
		v = u32(i)
	}
	encoded := make([]u32, len(input) * 2 + 1)
	defer delete(encoded)
	in_off: u32 = 0
	out_off: u32 = 0
	testing.expect_value(
		t,
		variable_byte_compress_into_slice(input[:], u32(len(input)), &in_off, encoded, &out_off),
		nil,
	)
	encoded_len := out_off

	// Output buffer with room for only 4 values — must error.
	tiny_out: [4]u32
	in_off = 0
	out_off = 0
	result := variable_byte_decompress_from_u32_slice(encoded, encoded_len, &in_off, tiny_out[:], &out_off)
	_, ok := result.(Fast_PFor_Error_Output_Buffer_Too_Small)
	testing.expectf(t, ok, "expected OutputBufferTooSmall, got %v", result)
}

// `decompress_from_u32_slice` returns `OutputBufferTooSmall` when the
// output buffer is exhausted in the slow path (<10 bytes remaining).
@(test)
port__rust__integer_compression__variable_byte__tests__test_decompress_output_too_small_slow_path :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Encode 2 values so only the slow path is exercised (< 10 bytes).
	input := []u32{1, 2}
	encoded := make([]u32, len(input) * 2 + 1)
	defer delete(encoded)
	in_off: u32 = 0
	out_off: u32 = 0
	testing.expect_value(t, variable_byte_compress_into_slice(input, u32(len(input)), &in_off, encoded, &out_off), nil)
	encoded_len := out_off

	// Zero-capacity output — must error.
	in_off = 0
	out_off = 0
	result := variable_byte_decompress_from_u32_slice(encoded, encoded_len, &in_off, {}, &out_off)
	_, ok := result.(Fast_PFor_Error_Output_Buffer_Too_Small)
	testing.expectf(t, ok, "expected OutputBufferTooSmall, got %v", result)
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_anylen_decode_with_expected_len_ok :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := []u32{1, 2, 3}
	encoded, err := compress(data)
	defer delete(encoded, context.allocator)
	testing.expect_value(t, err, nil)
	decoded, decode_err := decompress(encoded, 3)
	defer delete(decoded)
	testing.expect_value(t, decode_err, nil)
	testing.expect(t, slice.equal(decoded[:], data))
}

@(test)
port__rust__integer_compression__variable_byte__tests__test_anylen_decode_expected_len_mismatch_errors :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// expected_len must be >= actual to avoid OutputBufferTooSmall; use a larger
	// value to exercise the is_decoded_mismatch path.
	encoded, err := compress({1, 2, 3})
	defer delete(encoded, context.allocator)
	testing.expect_value(t, err, nil)
	decoded, decode_err := decompress(encoded, 10)
	defer delete(decoded)
	testing.expect(t, decode_err != nil)
}
