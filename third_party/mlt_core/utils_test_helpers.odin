#+test
package mln_third_party_mlt_core

// Shared helpers for unit tests.

import "base:runtime"
import "core:strings"
import "core:testing"

// Assert that `len`/`size_hint` equal the number of items actually left, at every
// position reachable by consuming from the front, the back, or both alternately.
//
// `make_iter` must produce a fresh iterator over `expected` on each call.
@(private)
assert_size_hint_exact :: proc(
	t: ^testing.T,
	expected: []Maybe($T),
	make_iter: proc(data: ^$D) -> Presence_Opt_Iter(T),
	data: ^D,
	loc := #caller_location,
) {
	check :: proc(t: ^testing.T, iter: ^Presence_Opt_Iter($T), left: int, loc: runtime.Source_Code_Location) {
		testing.expect_value(t, presence_opt_iter_len(iter), left, loc)
		lower, upper := presence_opt_iter_size_hint(iter)
		upper_value, has_upper := upper.?
		testing.expectf(
			t,
			lower == left && has_upper && upper_value == left,
			"size_hint: (%v, %v) != (%v, Some(%v))",
			lower,
			upper,
			left,
			left,
			loc = loc,
		)
	}

	count := len(expected)

	for taken in 0 ..= count {
		iter := make_iter(data)
		for _ in 0 ..< taken {
			_, ok := presence_opt_iter_next(&iter)
			testing.expect(t, ok, "front item", loc = loc)
		}
		check(t, &iter, count - taken, loc)
		rest := collect(&iter)
		testing.expectf(t, maybe_slices_equal(rest, expected[taken:]), "%v != %v", rest, expected[taken:], loc = loc)
	}

	for taken in 0 ..= count {
		iter := make_iter(data)
		for _ in 0 ..< taken {
			_, ok := presence_opt_iter_next_back(&iter)
			testing.expect(t, ok, "back item", loc = loc)
		}
		check(t, &iter, count - taken, loc)
		rest := collect(&iter)
		testing.expectf(
			t,
			maybe_slices_equal(rest, expected[:count - taken]),
			"%v != %v",
			rest,
			expected[:count - taken],
			loc = loc,
		)
	}

	iter := make_iter(data)
	left := count
	check(t, &iter, left, loc)
	for left > 0 {
		_, ok := presence_opt_iter_next(&iter)
		testing.expect(t, ok, "front item", loc = loc)
		left -= 1
		check(t, &iter, left, loc)
		if left > 0 {
			_, ok = presence_opt_iter_next_back(&iter)
			testing.expect(t, ok, "back item", loc = loc)
			left -= 1
			check(t, &iter, left, loc)
		}
	}
	_, front_ok := presence_opt_iter_next(&iter)
	testing.expect(t, !front_ok, "next is none", loc = loc)
	_, back_ok := presence_opt_iter_next_back(&iter)
	testing.expect(t, !back_ok, "next_back is none", loc = loc)
	check(t, &iter, 0, loc)
}

// What is left of the iterator, in temp memory.
@(private)
collect :: proc(iter: ^Presence_Opt_Iter($T)) -> []Maybe(T) {
	out := make([dynamic]Maybe(T), context.temp_allocator)
	for value in presence_opt_iter_next(iter) {
		append(&out, value)
	}
	return out[:]
}

@(private)
maybe_slices_equal :: proc(a, b: []Maybe($T)) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// Default decoder for decoding in tests. Free with `decoder_destroy`.
@(private)
dec :: proc() -> Decoder {
	return decoder_default()
}

// Decoder whose memory budget is exhausted, so every charged allocation fails.
// Free with `decoder_destroy`.
@(private)
starved_dec :: proc() -> Decoder {
	return decoder_with_max_size(0)
}

// Default parser for parsing in tests.
@(private)
parser_ :: proc() -> Parser {
	return parser_default()
}

// Expects success with no bytes left, and returns the value.
@(private)
assert_empty :: proc(t: ^testing.T, rest: []u8, value: $T, err: Mlt_Error, loc := #caller_location) -> T {
	testing.expectf(t, err == nil, "unexpected error: %v", err, loc = loc)
	testing.expectf(t, len(rest) == 0, "%d bytes remain", len(rest), loc = loc)
	return value
}

// The layer's `Layer01`, failing the test on another tag.
//
// Takes ownership of `layer`.
@(private)
into_layer01 :: proc(t: ^testing.T, layer: Layer, loc := #caller_location) -> Layer01 {
	layer := layer
	v, ok := layer_into_layer01(layer)
	if !ok {
		testing.fail_now(t, "expected a Tag01 layer", loc)
	}
	return v
}

// Test-only shorthand for a layer's shared columns, dropping any a version adds.
//
// Takes ownership of `self`; an unknown layer owns nothing.
@(private)
layer_into_layer01 :: proc(self: Layer) -> (layer: Layer01, ok: bool) {
	switch v in self {
	case Layer01:
		return v, true
	case Layer02:
		return v.layer, true
	case Unknown:
		return {}, false
	}
	return {}, false
}

// The line count and hash that the golden row `key` has when v2 is read, as
// testdata/v2_outcomes.tsv records them; not ok when the row's own are right.
@(private)
v2_outcome :: proc(key: string) -> (outcome: string, ok: bool) #optional_ok {
	when FEATURE_UNSTABLE_V2 {
		rows := #load("testdata/v2_outcomes.tsv", string)
		for row in strings.split_lines_iterator(&rows) {
			if strings.has_prefix(row, key) && len(row) > len(key) && row[len(key)] == '\t' {
				return row[len(key) + 1:], true
			}
		}
	}
	return "", false
}

// `err` as its text, in temp memory; empty for none.
@(private)
error_text :: proc(err: Mlt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	if err != nil {
		mlt_error_format(&b, err)
	}
	return strings.to_string(b)
}
