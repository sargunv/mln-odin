#+test
#+private file
package mln_third_party_mlt_core

import "core:math/rand"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// The text of `err`, in temp memory.
text_of :: proc(err: Mlt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, err)
	return strings.to_string(b)
}

// The expected rest and value, or the error.
Varint_Expected :: struct {
	rest:  []u8,
	value: u32,
	err:   Mlt_Error,
}

test_varint_parsing :: proc(t: ^testing.T, bytes_: []u8, expected: Varint_Expected) {
	rest, value, err := parse_varint(u32, bytes_)
	switch {
	case err == nil && expected.err == nil:
		testing.expect(t, slice.equal(rest, expected.rest), "rest")
		testing.expect_value(t, value, expected.value)
	case err != nil && expected.err != nil:
		testing.expect_value(t, text_of(err), text_of(expected.err))
	case:
		testing.fail_now(t, "Unexpected result")
	}
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_01_trailing_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x80, 0x01, 0x42}, {rest = {0x42}, value = 128})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_02_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x00}, {rest = {}, value = 0})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_03_max_single_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x7F}, {rest = {}, value = 127})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_04_min_two_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x80, 0x01}, {rest = {}, value = 128})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_05_max_two_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0xFF, 0x7F}, {rest = {}, value = 16383})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_06_min_three_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x80, 0x80, 0x01}, {rest = {}, value = 16384})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_07_non_canonical_two :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x82, 0x00}, {err = Mlt_Error_Non_Canonical_Var_Int{}})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_08_non_canonical_three_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x80, 0x80, 0x00}, {err = Mlt_Error_Non_Canonical_Var_Int{}})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_09_single_byte_with_trailing :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x01, 0x02, 0x03}, {rest = {2, 3}, value = 1})
}

@(test)
port__codecs__varint__tests__test_varint_parsing__case_10_underflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_varint_parsing(t, {0x80, 0x80, 0x80}, {err = Mlt_Error_Buffer_Underflow{4, 3}})
}

@(test)
port__codecs__varint__tests__test_parse_varint_vec :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	buf_tmp := make([]u8, 10)
	defer delete(buf_tmp)
	for v in ([]u32{1, 2, 3}) {
		written := var_int_encode_var(v, buf_tmp)
		append(&buf, ..buf_tmp[0:written])
	}
	d := decoder_default()
	defer decoder_destroy(&d)
	remaining, values, err := parse_varint_list(u32, buf[:], 3, &d)
	defer delete(values)
	testing.expectf(t, err == nil, "parse_varint_vec failed: %v", err)
	testing.expect_value(t, len(remaining), 0)
	testing.expect(t, slice.equal(values[:], []u32{1, 2, 3}))
}

parse_varint_vec_matches_value_by_value_parsing :: proc(t: ^testing.T, values: []u32) {
	buf := make([dynamic]u8)
	defer delete(buf)
	for v in values {
		tmp: [10]u8
		written := var_int_encode_var(v, tmp[:])
		append(&buf, ..tmp[:written])
	}
	append(&buf, 0x7F, 0x7F)
	count := u32(len(values))
	d := decoder_default()
	defer decoder_destroy(&d)
	rest, parsed, err := parse_varint_list(u32, buf[:], count, &d)
	defer delete(parsed)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(parsed[:], values))
	testing.expect(t, slice.equal(rest, []u8{0x7F, 0x7F}))
}

@(test)
port__codecs__varint__tests__parse_varint_vec_matches_value_by_value_parsing__case_1_all_single_byte_aligned :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	parse_varint_vec_matches_value_by_value_parsing(t, {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16})
}

@(test)
port__codecs__varint__tests__parse_varint_vec_matches_value_by_value_parsing__case_2_multi_byte_first :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	parse_varint_vec_matches_value_by_value_parsing(t, {300, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11})
}

@(test)
port__codecs__varint__tests__parse_varint_vec_matches_value_by_value_parsing__case_3_multi_byte_inside_a_window :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	parse_varint_vec_matches_value_by_value_parsing(t, {1, 2, 3, 70_000, 5, 6, 7, 8, 9, 10, 11, 12})
}

@(test)
port__codecs__varint__tests__parse_varint_vec_matches_value_by_value_parsing__case_4_multi_byte_last :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	parse_varint_vec_matches_value_by_value_parsing(t, {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, max(u32)})
}

@(test)
port__codecs__varint__tests__parse_varint_vec_matches_value_by_value_parsing__case_5_shorter_than_a_window :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	parse_varint_vec_matches_value_by_value_parsing(t, {1, 2, 3})
}

@(test)
port__codecs__varint__tests__parse_varint_vec_all_reads_every_varint_to_the_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	tmp := make([]u8, 10)
	defer delete(tmp)
	for v in ([]u32{1, 300, 70_000}) {
		written := var_int_encode_var(v, tmp)
		append(&buf, ..tmp[:written])
	}
	d := decoder_default()
	defer decoder_destroy(&d)
	values, err := parse_varint_list_all(u32, buf[:], &d)
	defer delete(values)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(values[:], []u32{1, 300, 70_000}))
}

@(test)
port__codecs__varint__tests__parse_varint_vec_all_accepts_an_empty_stream :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	values, err := parse_varint_list_all(u32, {}, &d)
	defer delete(values)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(values), 0)
}

@(test)
port__codecs__varint__tests__a_truncated_varint_in_a_counted_vec_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, _, err := parse_varint_list(u32, {0x80}, 1, &d)
	e, ok := err.(Mlt_Error_Buffer_Underflow)
	testing.expectf(t, ok && e.needed == 2 && e.remaining == 1, "%v", err)
}

@(test)
port__codecs__varint__tests__a_truncated_varint_in_an_unbounded_stream_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := parse_varint_list_all(u32, {0x80}, &d)
	e, ok := err.(Mlt_Error_Buffer_Underflow)
	testing.expectf(t, ok && e.needed == 2 && e.remaining == 1, "%v", err)
}

@(test)
port__codecs__varint__tests__a_counted_vec_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, _, err := parse_varint_list(u32, {1, 2}, 2, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__codecs__varint__tests__an_unbounded_stream_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := parse_varint_list_all(u32, {1, 2}, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}

HEGEL_CASES :: 100

// Up to `max_size` random bytes, in temp memory.
draw_bytes :: proc(max_size: int) -> []u8 {
	out := make([]u8, rand.int_max(max_size + 1), context.temp_allocator)
	for &b in out {
		b = u8(rand.uint32())
	}
	return out
}

@(test)
port__codecs__varint__tests__properties__u32_varint_parses_back_and_leaves_exactly_the_trailing_bytes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		value := rand.uint32()
		trailing := draw_bytes(8)
		bytes := var_int_encode_var_bytes(value)
		defer delete(bytes)
		append(&bytes, ..trailing)
		rest, parsed, err := parse_varint(u32, bytes[:])
		testing.expectf(t, err == nil, "canonical varint parses: %v", err)
		testing.expect_value(t, parsed, value)
		testing.expect(t, slice.equal(rest, trailing))
	})
}

@(test)
port__codecs__varint__tests__properties__u64_varint_parses_back_and_leaves_exactly_the_trailing_bytes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		value := rand.uint64()
		trailing := draw_bytes(8)
		bytes := var_int_encode_var_bytes(value)
		defer delete(bytes)
		append(&bytes, ..trailing)
		rest, parsed, err := parse_varint(u64, bytes[:])
		testing.expectf(t, err == nil, "canonical varint parses: %v", err)
		testing.expect_value(t, parsed, value)
		testing.expect(t, slice.equal(rest, trailing))
	})
}

@(test)
port__codecs__varint__tests__properties__u32_varint_padded_with_a_zero_terminator_group_is_rejected :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		value := rand.uint32()
		padding := rand.int_range(1, 4)
		bytes := var_int_encode_var_bytes(value)
		defer delete(bytes)
		bytes[len(bytes) - 1] |= 0x80
		for _ in 0 ..< padding - 1 {
			append(&bytes, 0x80)
		}
		append(&bytes, 0x00)
		_, _, err := parse_varint(u32, bytes[:])
		testing.expect(t, err != nil)
	})
}

@(test)
port__codecs__varint__tests__properties__u64_varint_padded_with_a_zero_terminator_group_is_rejected :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		value := rand.uint64()
		padding := rand.int_range(1, 4)
		bytes := var_int_encode_var_bytes(value)
		defer delete(bytes)
		bytes[len(bytes) - 1] |= 0x80
		for _ in 0 ..< padding - 1 {
			append(&bytes, 0x80)
		}
		append(&bytes, 0x00)
		_, _, err := parse_varint(u64, bytes[:])
		testing.expect(t, err != nil)
	})
}

@(test)
port__codecs__varint__tests__properties__parsing_arbitrary_bytes_as_a_varint_never_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		bytes := draw_bytes(16)
		_, _, _ = parse_varint(u64, bytes)
		_, _, _ = parse_varint(u32, bytes)
	})
}
