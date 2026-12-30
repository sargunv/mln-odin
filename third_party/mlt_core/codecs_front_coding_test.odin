#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

expect_entries :: proc(
	t: ^testing.T,
	lengths: []u32,
	suffixes: string,
	corpus: string,
	entry_lengths: []u32,
	loc := #caller_location,
) {
	d := decoder_default()
	defer decoder_destroy(&d)
	got_corpus, got_lengths, err := front_decode(lengths, transmute([]u8)suffixes, &d)
	defer delete(got_corpus)
	defer delete(got_lengths)
	testing.expectf(t, err == nil, "%s", error_text(err), loc = loc)
	testing.expect_value(t, string(got_corpus[:]), corpus, loc = loc)
	testing.expectf(t, slice.equal(got_lengths[:], entry_lengths), "%v", got_lengths, loc = loc)
}


@(test)
port__codecs__front_coding__tests__front_coded_entries_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	// No entries, one, and one that repeats its predecessor.
	expect_entries(t, {}, "", "", {})
	expect_entries(t, {0, 9}, "amsterdam", "amsterdam", {9})
	expect_entries(t, {0, 3, 3, 0}, "dup", "dupdup", {3, 3})
	// A prefix that its successor shares further.
	expect_entries(t, {0, 3, 8, 3, 5, 9}, "san jose del cabo", "sansan josesan jose del cabo", {3, 8, 17})
	// A prefix that ends inside a character: neither suffix is UTF-8 on its own.
	expect_entries(t, {0, 2, 3, 1}, "a\u00e9\xaa", "a\u00e9a\u00ea", {3, 3})
}

@(test)
port__codecs__front_coding__tests__decode_rejects_a_prefix_longer_than_its_predecessor :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, _, err := front_decode({0, 9, 2, 1}, {'a', 'b', 'c'}, &d)
	e, ok := err.(Mlt_Error_Front_Coded_Prefix_Too_Long)
	testing.expectf(t, ok && e == {1, 9, 2}, "%s", error_text(err))
}

@(test)
port__codecs__front_coding__tests__decode_rejects_a_suffix_running_past_the_blob :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, _, err := front_decode({0, 0, 2, 9}, {'a', 'b'}, &d)
	e, ok := err.(Mlt_Error_Front_Coded_Suffix_Out_Of_Bounds)
	testing.expectf(t, ok && e == {1, 9, 0}, "%s", error_text(err))
}

@(test)
port__codecs__front_coding__tests__decode_rejects_suffix_bytes_after_the_last_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, _, err := front_decode({0, 0, 2, 1}, {'a', 'b', 'c', 'd'}, &d)
	e, ok := err.(Mlt_Error_Front_Coded_Trailing_Suffix_Bytes)
	testing.expectf(t, ok && e == 1, "%s", error_text(err))
}

@(test)
port__codecs__front_coding__tests__decode_rejects_an_odd_lengths_stream :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, _, err := front_decode({0, 1, 2}, {}, &d)
	e, ok := err.(Mlt_Error_Front_Coded_Odd_Length_Count)
	testing.expectf(t, ok && e == 3, "%s", error_text(err))
}

@(test)
port__codecs__front_coding__tests__decode_charges_every_copied_prefix :: proc(t: ^testing.T) {
	testkit.begin(t)
	ENTRIES :: 1000
	lengths: [2 * ENTRIES]u32
	for &length in lengths[1:ENTRIES] {
		length = 64
	}
	lengths[ENTRIES] = 64
	suffix: [64]u8
	slice.fill(suffix[:], 'a')
	d := decoder_with_max_size(64 * ENTRIES - 1)
	defer decoder_destroy(&d)
	_, _, err := front_decode(lengths[:], suffix[:], &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%s", error_text(err))
}

@(test)
port__codecs__front_coding__tests__decode_rejects_a_corpus_that_is_not_utf8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, _, err := front_decode({0, 1}, {0xFF}, &d)
	_, ok := err.(Mlt_Error_From_Utf8)
	testing.expectf(t, ok, "%s", error_text(err))
}
