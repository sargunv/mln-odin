#+test
#+private file
package mln_third_party_mlt_core

import "core:testing"

import "mln:support/testkit"

// What `presence_coding_read` gives with an unlimited budget: the error's text, or the
// bytes that follow the payload and how many of the bits are set.
read :: proc(input: []u8, count: u32, coding: Presence_Coding) -> (rest: []u8, ones: int, text: string) {
	budget := Mem_Budget {
		max_bytes = max(u32),
	}
	bits: Bit_Slice
	err: Mlt_Error
	rest, bits, err = presence_coding_read(input, count, coding, &budget)
	defer bit_slice_destroy(&bits)
	return rest, bit_slice_count_ones(&bits, bits.len), error_text(err)
}

expect_rejected :: proc(
	t: ^testing.T,
	input: []u8,
	count: u32,
	coding: Presence_Coding,
	text: string,
	loc := #caller_location,
) {
	_, _, read_text := read(input, count, coding)
	testing.expect_value(t, read_text, text, loc = loc)
	_, _, split_err := presence_coding_split(input, count, coding)
	testing.expect_value(t, error_text(split_err), text, loc = loc)
}

@(test)
port__codecs__presence_coding__tests__a_run_past_the_bytes_the_mask_covers_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := error_text(Mlt_Error_Presence_Run_Overflow(16))
	// A repeat, a literal and a second run.
	expect_rejected(t, {0x00, 0xFF}, 16, .Byte_Rle, text)
	expect_rejected(t, {0xFD, 1, 2, 3}, 16, .Byte_Rle, text)
	expect_rejected(t, {0xFF, 7, 0x00, 0xFF}, 16, .Byte_Rle, text)
}

@(test)
port__codecs__presence_coding__tests__a_truncated_payload_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A repeat without its value, a literal short of its bytes, and too few runs.
	expect_rejected(t, {0x00}, 24, .Byte_Rle, "buffer underflow: needed 1 bytes, but only 0 remain")
	expect_rejected(t, {0xFE, 1}, 16, .Byte_Rle, "buffer underflow: needed 2 bytes, but only 1 remain")
	expect_rejected(t, {0xFF, 7}, 16, .Byte_Rle, "buffer underflow: needed 1 bytes, but only 0 remain")
}

@(test)
port__codecs__presence_coding__tests__a_short_bitmap_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rejected(t, {0}, 9, .Bitmap, error_text(Mlt_Error_Unable_To_Take(2)))
}

@(test)
port__codecs__presence_coding__tests__byte_rle_hands_back_the_input_after_its_last_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	rest, ones, text := read({0x00, 0xFF, 0xAA, 0xBB}, 24, .Byte_Rle)
	testing.expect_value(t, text, "")
	testing.expect_value(t, ones, 24)
	testing.expect(t, len(rest) == 2 && rest[0] == 0xAA && rest[1] == 0xBB)
}

@(test)
port__codecs__presence_coding__tests__bits_past_the_count_in_the_last_byte_are_ignored :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, ones, text := read({0x00, 0xFF}, 20, .Byte_Rle)
	testing.expect_value(t, text, "")
	testing.expect_value(t, ones, 20)
}

@(test)
port__codecs__presence_coding__tests__popcount_ignores_padding_bits_past_the_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_all_set :: proc(
		t: ^testing.T,
		payload: []u8,
		count: u32,
		coding: Presence_Coding,
		loc := #caller_location,
	) {
		ones, err := presence_coding_popcount(payload, count, coding)
		testing.expect_value(t, error_text(err), "", loc = loc)
		testing.expect_value(t, ones, count, loc = loc)
	}
	expect_all_set(t, {0b1111_1111}, 3, .Bitmap)
	expect_all_set(t, {0x01, 0xFF}, 27, .Byte_Rle)
	expect_all_set(t, {0xFE, 0xFF, 0xFF}, 11, .Byte_Rle)
}

@(test)
port__codecs__presence_coding__tests__byte_rle_naming_more_bits_than_its_bytes_expand_to_is_rejected_unbudgeted :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	budget := Mem_Budget {
		max_bytes = max(u32),
	}
	_, _, err := presence_coding_read({0x00}, max(u32), .Byte_Rle, &budget)
	testing.expect_value(t, error_text(err), "4294967295 byte-RLE presence bits need more than the 1 bytes left")
	testing.expect_value(t, budget.bytes_used, 0)
}

@(test)
port__codecs__presence_coding__tests__a_refused_budget_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	budget := Mem_Budget {
		max_bytes = 0,
	}
	_, _, err := presence_coding_read({0xFF, 0}, 8, .Byte_Rle, &budget)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%s", error_text(err))
}
