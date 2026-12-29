#+test
#+private file
package mln_third_party_regex

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// All the sequences of `[start, end]`. Returns memory from the temp
// allocator.
collect :: proc(start, end: rune) -> []Utf8_Sequence {
	it := utf8_sequences_make(start, end)
	defer utf8_sequences_destroy(&it)
	seqs := make([dynamic]Utf8_Sequence, context.temp_allocator)
	for {
		seq := utf8_sequences_next(&it) or_break
		append(&seqs, seq)
	}
	return seqs[:]
}

never_accepts_surrogate_codepoints :: proc(t: ^testing.T, start, end: rune) {
	seqs := collect(start, end)
	for cp in u32(0xD800) ..< 0xE000 {
		buf := encode_surrogate(cp)
		for r in seqs {
			if utf8_sequence_matches(r, buf[:]) {
				testing.expectf(
					t,
					false,
					"Sequence (%X, %X) contains range %v, which matches surrogate code point %X with encoded bytes %v",
					u32(start),
					u32(end),
					r,
					cp,
					buf,
				)
				return
			}
		}
	}
}

@(test)
port__utf8__tests__codepoints_no_surrogates :: proc(t: ^testing.T) {
	testkit.begin(t)
	never_accepts_surrogate_codepoints(t, '\u0000', '\uFFFF')
	never_accepts_surrogate_codepoints(t, '\u0000', '\U0010FFFF')
	never_accepts_surrogate_codepoints(t, '\u0000', '\U0010FFFE')
	never_accepts_surrogate_codepoints(t, '\u0080', '\U0010FFFF')
	never_accepts_surrogate_codepoints(t, '\uD7FF', '\uE000')
}

@(test)
port__utf8__tests__single_codepoint_one_sequence :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Tests that every range of scalar values that contains a single
	// scalar value is recognized by one sequence of byte ranges.
	for i in u32(0x0) ..= 0x0010_FFFF {
		if 0xD800 <= i && i <= 0xDFFF {
			continue
		}
		c := rune(i)
		it := utf8_sequences_make(c, c)
		n := 0
		for {
			_ = utf8_sequences_next(&it) or_break
			n += 1
		}
		utf8_sequences_destroy(&it)
		if n != 1 {
			testing.expectf(t, false, "U+%X: %d sequences, want 1", i, n)
			return
		}
	}
}

expect_seqs :: proc(t: ^testing.T, got: []Utf8_Sequence, want: []Utf8_Sequence, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "%d sequences, want %d", len(got), len(want), loc = loc) {
		return
	}
	for i in 0 ..< len(got) {
		testing.expectf(
			t,
			utf8_sequence_cmp(got[i], want[i]) == .Equal,
			"sequence %d: %v, want %v",
			i,
			got[i],
			want[i],
			loc = loc,
		)
	}
}

@(test)
port__utf8__tests__bmp :: proc(t: ^testing.T) {
	testkit.begin(t)
	seqs := collect('\u0000', '\uFFFF')
	expect_seqs(
		t,
		seqs,
		{
			Utf8_Range{0x0, 0x7F},
			[2]Utf8_Range{{0xC2, 0xDF}, {0x80, 0xBF}},
			[3]Utf8_Range{{0xE0, 0xE0}, {0xA0, 0xBF}, {0x80, 0xBF}},
			[3]Utf8_Range{{0xE1, 0xEC}, {0x80, 0xBF}, {0x80, 0xBF}},
			[3]Utf8_Range{{0xED, 0xED}, {0x80, 0x9F}, {0x80, 0xBF}},
			[3]Utf8_Range{{0xEE, 0xEF}, {0x80, 0xBF}, {0x80, 0xBF}},
		},
	)
}

expect_ranges :: proc(t: ^testing.T, got: []Utf8_Range, want: []Utf8_Range, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "%v, want %v", got, want, loc = loc) {
		return
	}
	for i in 0 ..< len(got) {
		testing.expectf(t, got[i] == want[i], "%v, want %v", got, want, loc = loc)
	}
}

@(test)
port__utf8__tests__reverse :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		s: Utf8_Sequence = Utf8_Range{0xA, 0xB}
		utf8_sequence_reverse(&s)
		expect_ranges(t, utf8_sequence_as_slice(&s), {Utf8_Range{0xA, 0xB}})
	}
	{
		s: Utf8_Sequence = [2]Utf8_Range{{0xA, 0xB}, {0xB, 0xC}}
		utf8_sequence_reverse(&s)
		expect_ranges(t, utf8_sequence_as_slice(&s), {Utf8_Range{0xB, 0xC}, Utf8_Range{0xA, 0xB}})
	}
	{
		s: Utf8_Sequence = [3]Utf8_Range{{0xA, 0xB}, {0xB, 0xC}, {0xC, 0xD}}
		utf8_sequence_reverse(&s)
		expect_ranges(
			t,
			utf8_sequence_as_slice(&s),
			{Utf8_Range{0xC, 0xD}, Utf8_Range{0xB, 0xC}, Utf8_Range{0xA, 0xB}},
		)
	}
	{
		s: Utf8_Sequence = [4]Utf8_Range{{0xA, 0xB}, {0xB, 0xC}, {0xC, 0xD}, {0xD, 0xE}}
		utf8_sequence_reverse(&s)
		expect_ranges(
			t,
			utf8_sequence_as_slice(&s),
			{Utf8_Range{0xD, 0xE}, Utf8_Range{0xC, 0xD}, Utf8_Range{0xB, 0xC}, Utf8_Range{0xA, 0xB}},
		)
	}
}

encode_surrogate :: proc(cp: u32) -> [3]u8 {
	TAG_CONT :: 0b1000_0000
	TAG_THREE_B :: 0b1110_0000

	assert(0xD800 <= cp && cp < 0xE000)
	dst: [3]u8
	dst[0] = u8(cp >> 12 & 0x0F) | TAG_THREE_B
	dst[1] = u8(cp >> 6 & 0x3F) | TAG_CONT
	dst[2] = u8(cp & 0x3F) | TAG_CONT
	return dst
}

// ---- utf8_sequences.tsv ----

// The lines of a testdata file, without the final newline's empty line.
// Returns memory from the temp allocator.
read_lines :: proc(t: ^testing.T, name: string) -> (lines: []string, ok: bool) {
	path := testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, false
	}
	text := strings.trim_suffix(string(data), "\n")
	return strings.split(text, "\n", context.temp_allocator), true
}

@(test)
port__utf8__sequences_match_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/nfa/utf8_sequences.tsv")
	if !ok {
		return
	}
	reported := 0
	for line, n in lines {
		fields := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 3, "line %d: %d fields", n + 1, len(fields)) {
			return
		}
		start, start_ok := strconv.parse_uint(fields[0], 16)
		end, end_ok := strconv.parse_uint(fields[1], 16)
		if !testing.expectf(t, start_ok && end_ok, "line %d: bad range", n + 1) {
			return
		}
		b := strings.builder_make(context.temp_allocator)
		seqs := collect(rune(start), rune(end))
		for &seq, i in seqs {
			if i > 0 {
				strings.write_byte(&b, ' ')
			}
			for r, j in utf8_sequence_as_slice(&seq) {
				if j > 0 {
					strings.write_byte(&b, ',')
				}
				fmt.sbprintf(&b, "%02x-%02x", r.start, r.end)
			}
		}
		got := strings.to_string(b)
		if got != fields[2] {
			reported += 1
			testing.expectf(t, false, "line %d (%s-%s): got %s, want %s", n + 1, fields[0], fields[1], got, fields[2])
			if reported >= MAX_REPORTED {
				return
			}
		}
	}
}
