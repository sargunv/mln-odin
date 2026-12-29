#+test
#+private file
package mln_third_party_fastpfor

import "core:slice"
import "core:testing"

import "mln:support/testkit"

// Encode `data` with a fresh `Composite_Codec`, decode with the expected
// length, assert round-trip.
roundtrip_composite :: proc(t: ^testing.T, data: []u32, loc := #caller_location) {
	encoder := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&encoder)
	compressed := make([dynamic]u32)
	defer delete(compressed)
	testing.expect_value(t, fast_pfor_codec_encode(&encoder, data, &compressed), nil, loc = loc)

	decoder := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&decoder)
	decompressed := make([dynamic]u32)
	defer delete(decompressed)
	testing.expect_value(
		t,
		fast_pfor_codec_decode(&decoder, compressed[:], &decompressed, u32(len(data))),
		nil,
		loc = loc,
	)
	testing.expect(t, slice.equal(decompressed[:], data), loc = loc)
}

// Encode `data`, decode with `expected_len`, assert round-trip.
roundtrip_expected :: proc(t: ^testing.T, data: []u32, expected_len: Maybe(u32), loc := #caller_location) {
	encoder := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&encoder)
	compressed := make([dynamic]u32)
	defer delete(compressed)
	testing.expect_value(t, fast_pfor_codec_encode(&encoder, data, &compressed), nil, loc = loc)

	decoder := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&decoder)
	decompressed := make([dynamic]u32)
	defer delete(decompressed)
	testing.expect_value(
		t,
		fast_pfor_codec_decode(&decoder, compressed[:], &decompressed, expected_len),
		nil,
		loc = loc,
	)
	testing.expect(t, slice.equal(decompressed[:], data), loc = loc)
}

// The words, in `allocator`.
compress :: proc(data: []u32, allocator := context.allocator) -> (compressed: []u32, err: Fast_PFor_Error) {
	list := make([dynamic]u32, allocator)
	codec := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&codec)
	err = fast_pfor_codec_encode(&codec, data, &list)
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
	codec := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&codec)
	err = fast_pfor_codec_decode(&codec, compressed, &decompressed, expected_len)
	return
}

// `0..n` as `u32`s, in `allocator`.
iota :: proc(n: int, allocator := context.allocator) -> []u32 {
	data := make([dynamic]u32, allocator)
	for i in 0 ..< n {
		append(&data, u32(i))
	}
	return data[:]
}

@(test)
port__rust__composite__tests__test_fastpfor256_vbyte_exact_two_blocks :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := iota(512)
	defer delete(data, context.allocator)
	roundtrip_composite(t, data)
}

@(test)
port__rust__composite__tests__test_fastpfor256_vbyte_with_remainder :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := iota(600)
	defer delete(data, context.allocator)
	roundtrip_composite(t, data)
}

@(test)
port__rust__composite__tests__test_empty_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	roundtrip_composite(t, {})
}

@(test)
port__rust__composite__tests__test_decode_truly_empty_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Decoding a zero-length slice (not even a header word) must succeed with empty output.
	out, err := decompress({}, nil)
	defer delete(out)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(out), 0)
}

@(test)
port__rust__composite__tests__test_decode_empty_input_with_expected_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Empty input with expected_len=0 must succeed.
	out, err := decompress({}, 0)
	defer delete(out)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(out), 0)
}

// Encoding empty input produces a single `[0]` header word.
@(test)
port__rust__composite__tests__test_empty_input_encodes_to_one_zero_word :: proc(t: ^testing.T) {
	testkit.begin(t)

	rust256, err := compress({})
	defer delete(rust256, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expectf(
		t,
		slice.equal(rust256, []u32{0}),
		"FastPForSequential32x256: empty input must produce [0], got %v",
		rust256,
	)

}

@(test)
port__rust__composite__tests__test_decode_empty_input_with_nonzero_expected_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Empty input: max_decompressed_len(0) == 0, so any expected_len > 0 fails
	// with ExpectedCountExceedsMax before decoding begins.
	out, err := decompress({}, 5)
	defer delete(out)
	testing.expect(t, err != nil)
}

@(test)
port__rust__composite__tests__test_decode_huge_n_blocks_header_returns_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A corrupt header claiming ~1.6 M blocks must return an error rather than
	// attempting a multi-gigabyte allocation. Regression: the bytes [0x04,
	// 0x35, 0x19], u32 LE 0x00193504 = 1_651_460, once made the decoder
	// allocate ~2.5 GB.
	input := []u32{0x0019_3504} // n_blocks = 1_651_460, rest is empty
	out, err := decompress(input, nil)
	defer delete(out)
	testing.expect(t, err != nil)
}

@(test)
port__rust__composite__tests__test_sub_block_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := iota(10)
	defer delete(data, context.allocator)
	roundtrip_composite(t, data)
}

@(test)
port__rust__composite__tests__test_decode_with_expected_len :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := iota(600)
	defer delete(data, context.allocator)
	roundtrip_expected(t, data, 600)
}

@(test)
port__rust__composite__tests__test_decode_expected_len_mismatch_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := iota(100)
	defer delete(data, context.allocator)
	encoded, err := compress(data)
	defer delete(encoded, context.allocator)
	testing.expect_value(t, err, nil)
	out, decode_err := decompress(encoded, 50)
	defer delete(out)
	testing.expect(t, decode_err != nil)
}

@(test)
port__rust__composite__tests__test_decode_expected_len_exceeds_max_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := iota(10)
	defer delete(data, context.allocator)
	encoded, err := compress(data)
	defer delete(encoded, context.allocator)
	testing.expect_value(t, err, nil)
	huge := u32(max_decompressed_len(len(encoded)) + 1)
	out, decode_err := decompress(encoded, huge)
	defer delete(out)
	testing.expect(t, decode_err != nil)
}
