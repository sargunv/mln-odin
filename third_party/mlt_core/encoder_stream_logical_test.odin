#+test
#+private file
package mln_third_party_mlt_core

import "core:math/rand"
import "core:slice"
import "core:testing"

import "mln:support/testkit"

PROPTEST_CASES :: 256

// One case of the `test_<T>_logical_roundtrip` tests.
logical_roundtrip :: proc(t: ^testing.T, $T: typeid) {
	values := make([]T, rand.int_max(100), context.temp_allocator)
	for &v in values {
		v = T(rand.uint64())
	}
	logical := rand.choice_enum(Logical_Encoder)

	enc := encoder_explicit(explicit_encoder_all(int_encoder_varint_with(logical)))
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	ctx := stream_ctx_prop_data("test")
	write_err := codecs_write_int_stream(&codecs, values, &ctx, &enc)
	testing.expectf(t, write_err == nil, "%v", write_err)
	p := parser_default()
	rest, stream, parse_err := parse_stream(enc.data[:], .Int, &p)
	parsed := assert_empty(t, rest, stream, parse_err)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, decode_err := raw_stream_decode_ints(T, parsed, &d)
	defer delete(decoded)
	testing.expectf(t, decode_err == nil, "%v", decode_err)
	testing.expectf(t, slice.equal(decoded[:], values), "%v != %v", decoded[:], values)
}

@(test)
port__encoder__stream__logical__tests__test_u32_logical_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		logical_roundtrip(t, u32)
	})
}

@(test)
port__encoder__stream__logical__tests__test_i32_logical_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		logical_roundtrip(t, i32)
	})
}

@(test)
port__encoder__stream__logical__tests__test_u64_logical_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		logical_roundtrip(t, u64)
	})
}

@(test)
port__encoder__stream__logical__tests__test_i64_logical_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		logical_roundtrip(t, i64)
	})
}

// The tests below decode `apply_rle`'s output with `rle_meta_decode`.

// Up to 99 values drawn from few distinct ones, so runs form; in temp memory.
draw_runs :: proc($T: typeid) -> []T {
	out := make([]T, rand.int_max(100), context.temp_allocator)
	for &v in out {
		v = T(rand.int_max(3)) * (max(T) / 2)
	}
	return out
}

apply_rle_round_trips :: proc(t: ^testing.T, data: []$T) {
	target := make([dynamic]T)
	defer delete(target)
	// `apply_rle` clears what `target` held.
	append(&target, 42)
	meta, err := apply_rle(data, len(data), .Split, &target)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, meta.num_rle_values, u32(len(data)))
	testing.expect_value(t, len(target), 2 * int(meta.runs))

	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, decode_err := rle_meta_decode(meta, target[:], &d)
	defer delete(decoded)
	testing.expectf(t, decode_err == nil, "%v", decode_err)
	testing.expect(t, slice.equal(decoded[:], data))
}

@(test)
port__encoder__stream__logical__apply_rle_split_round_trips_u32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		apply_rle_round_trips(t, draw_runs(u32))
	})
}

@(test)
port__encoder__stream__logical__apply_rle_split_round_trips_u64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		apply_rle_round_trips(t, draw_runs(u64))
	})
}

@(test)
port__encoder__stream__logical__apply_rle_splits_runs_from_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	target := make([dynamic]u32)
	defer delete(target)
	meta, err := apply_rle([]u32{5, 5, 5, 9, 1, 1}, 6, .Split, &target)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, meta, Rle_Meta{runs = 3, num_rle_values = 6})
	testing.expect(t, slice.equal(target[:], []u32{3, 1, 2, 5, 9, 1}))
}
