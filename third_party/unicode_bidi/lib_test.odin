#+test
#+private file
package mln_third_party_unicode_bidi

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

Initial_Text_Info_Case :: struct {
	// text
	text:       string,
	// expected bidi classes per utf-8 byte
	classes:    []Bidi_Class,
	// expected paragraph-info for utf-8
	paragraphs: []Paragraph_Info,
}

@(test)
port__lib__tests__test_initial_text_info :: proc(t: ^testing.T) {
	testkit.begin(t)
	tests := []Initial_Text_Info_Case {
		{"a1", {.L, .EN}, {{range = {0, 2}, level = LTR_LEVEL}}},
		// Arabic, space, Hebrew
		{"\u0639 \u05D0", {.AL, .AL, .WS, .R, .R}, {{range = {0, 5}, level = RTL_LEVEL}}},
		// SMP characters from Kharoshthi, Cuneiform, Adlam:
		{
			"\U00010A00\U00012000\U0001E900",
			{.R, .R, .R, .R, .L, .L, .L, .L, .R, .R, .R, .R},
			{{range = {0, 12}, level = RTL_LEVEL}},
		},
		{"a\u2029b", {.L, .B, .B, .B, .L}, {{range = {0, 4}, level = LTR_LEVEL}, {range = {4, 5}, level = LTR_LEVEL}}},
		// U+2068 FSI, U+2069 PDI
		{"\u2068א\u2069a", {.RLI, .RLI, .RLI, .R, .R, .PDI, .PDI, .PDI, .L}, {{range = {0, 9}, level = LTR_LEVEL}}},
	}

	for c in tests {
		info := initial_info_make(c.text, nil)
		defer initial_info_destroy(&info)
		testing.expect_value(t, info.text, c.text)
		testing.expectf(
			t,
			slice.equal(info.original_classes[:], c.classes),
			"%q: original_classes %v, want %v",
			c.text,
			info.original_classes[:],
			c.classes,
		)
		testing.expectf(
			t,
			slice.equal(info.paragraphs[:], c.paragraphs),
			"%q: paragraphs %v, want %v",
			c.text,
			info.paragraphs[:],
			c.paragraphs,
		)
	}
}

Process_Text_Case :: struct {
	text:             string,
	// base level
	default_level:    Maybe(Level),
	levels:           []Level,
	original_classes: []Bidi_Class,
	paragraphs:       []Paragraph_Info,
}

@(test)
port__lib__tests__test_process_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	tests := []Process_Text_Case {
		{"", RTL_LEVEL, {}, {}, {}},
		{"abc123", LTR_LEVEL, {0, 0, 0, 0, 0, 0}, {.L, .L, .L, .EN, .EN, .EN}, {{range = {0, 6}, level = LTR_LEVEL}}},
		{
			"abc \u05D0\u05D1\u05D2",
			LTR_LEVEL,
			{0, 0, 0, 0, 1, 1, 1, 1, 1, 1},
			{.L, .L, .L, .WS, .R, .R, .R, .R, .R, .R},
			{{range = {0, 10}, level = LTR_LEVEL}},
		},
		{
			"abc \u05D0\u05D1\u05D2",
			RTL_LEVEL,
			{2, 2, 2, 1, 1, 1, 1, 1, 1, 1},
			{.L, .L, .L, .WS, .R, .R, .R, .R, .R, .R},
			{{range = {0, 10}, level = RTL_LEVEL}},
		},
		{
			"\u05D0\u05D1\u05D2 abc",
			LTR_LEVEL,
			{1, 1, 1, 1, 1, 1, 0, 0, 0, 0},
			{.R, .R, .R, .R, .R, .R, .WS, .L, .L, .L},
			{{range = {0, 10}, level = LTR_LEVEL}},
		},
		{
			"\u05D0\u05D1\u05D2 abc",
			nil,
			{1, 1, 1, 1, 1, 1, 1, 2, 2, 2},
			{.R, .R, .R, .R, .R, .R, .WS, .L, .L, .L},
			{{range = {0, 10}, level = RTL_LEVEL}},
		},
		{
			"\u063A2\u0638 \u05D02\u05D2",
			LTR_LEVEL,
			{1, 1, 2, 1, 1, 1, 1, 1, 2, 1, 1},
			{.AL, .AL, .EN, .AL, .AL, .WS, .R, .R, .EN, .R, .R},
			{{range = {0, 11}, level = LTR_LEVEL}},
		},
		{
			"a א.\nג",
			nil,
			{0, 0, 1, 1, 0, 0, 1, 1},
			{.L, .WS, .R, .R, .CS, .B, .R, .R},
			{{range = {0, 6}, level = LTR_LEVEL}, {range = {6, 8}, level = RTL_LEVEL}},
		},
		// BidiTest:69635 (AL ET EN)
		{
			"\u060B\u20CF\u06F9",
			nil,
			{1, 1, 1, 1, 1, 2, 2},
			{.AL, .AL, .ET, .ET, .ET, .EN, .EN},
			{{range = {0, 7}, level = RTL_LEVEL}},
		},
	}

	for c in tests {
		info := bidi_info_make(c.text, c.default_level)
		defer bidi_info_destroy(&info)
		testing.expect_value(t, info.text, c.text)
		testing.expectf(
			t,
			slice.equal(info.levels[:], c.levels),
			"%q: levels %v, want %v",
			c.text,
			info.levels[:],
			c.levels,
		)
		testing.expectf(
			t,
			slice.equal(info.original_classes[:], c.original_classes),
			"%q: original_classes %v, want %v",
			c.text,
			info.original_classes[:],
			c.original_classes,
		)
		testing.expectf(
			t,
			slice.equal(info.paragraphs[:], c.paragraphs),
			"%q: paragraphs %v, want %v",
			c.text,
			info.paragraphs[:],
			c.paragraphs,
		)
	}
}

// The levels that `bidi_info_reordered_levels` gives each paragraph of `text`,
// as a line, one per byte. In temp memory.
reordered_levels_for_paras :: proc(text: string) -> [][]Level {
	bidi_info := bidi_info_make(text, nil)
	defer bidi_info_destroy(&bidi_info)
	out := make([][]Level, len(bidi_info.paragraphs), context.temp_allocator)
	for &para, i in bidi_info.paragraphs {
		levels, _ := bidi_info_reordered_levels(&bidi_info, &para, para.range, context.temp_allocator)
		out[i] = levels[:]
	}
	return out
}

// The levels that `bidi_info_reordered_levels` gives each paragraph of `text`,
// as a line, one per character. In temp memory.
reordered_levels_per_char_for_paras :: proc(text: string) -> [][]Level {
	bidi_info := bidi_info_make(text, nil)
	defer bidi_info_destroy(&bidi_info)
	out := make([][]Level, len(bidi_info.paragraphs), context.temp_allocator)
	for &para, p in bidi_info.paragraphs {
		levels, _ := bidi_info_reordered_levels(&bidi_info, &para, para.range, context.temp_allocator)
		per_char := make([dynamic]Level, context.temp_allocator)
		for _, i in bidi_info.text {
			append(&per_char, levels[i])
		}
		out[p] = per_char[:]
	}
	return out
}

levels_equal :: proc(a, b: [][]Level) -> bool {
	if len(a) != len(b) {
		return false
	}
	for x, i in a {
		if !slice.equal(x, b[i]) {
			return false
		}
	}
	return true
}

// Whether each level is the number that `b` spells; `"x"` stands for any.
levels_match :: proc(a: [][]Level, b: [][]string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for x, i in a {
		if len(x) != len(b[i]) {
			return false
		}
		for level, j in x {
			if b[i][j] != "x" && b[i][j] != fmt.tprint(u8(level)) {
				return false
			}
		}
	}
	return true
}

@(test)
port__lib__tests__test_reordered_levels_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	//                |---------------|
	s := "\u202aA\u202c\u202aA\u202c"
	range := support.Range(int){4, 11}
	testing.expect(
		t,
		range.start <= range.end &&
		range.end <= len(s) &&
		support.is_char_boundary(s, range.start) &&
		support.is_char_boundary(s, range.end),
	)

	bidi := bidi_info_make(s, nil)
	defer bidi_info_destroy(&bidi)
	levels, runs, ok := bidi_info_visual_runs(&bidi, &bidi.paragraphs[0], range)
	defer delete(levels)
	defer delete(runs)
	testing.expect(t, ok)

	for run in runs {
		// should be valid slice of s
		testing.expectf(
			t,
			run.start <= run.end &&
			run.end <= len(s) &&
			support.is_char_boundary(s, run.start) &&
			support.is_char_boundary(s, run.end),
			"run %v is not a slice of s",
			run,
		)
	}
}

@(test)
port__lib__tests__test_reordered_levels :: proc(t: ^testing.T) {
	testkit.begin(t)
	Levels_Case :: struct {
		text:     string,
		levels:   [][]Level,
		per_char: [][]Level,
	}
	tests := []Levels_Case {
		// BidiTest:946 (LRI PDI)
		{"\u2067\u2069", {{0, 0, 0, 0, 0, 0}}, {{0, 0}}},
		// BidiTest:69635 (AL ET EN)
		{"\u060B\u20CF\u06F9", {{1, 1, 1, 1, 1, 2, 2}}, {{1, 1, 2}}},
	}

	for c in tests {
		got := reordered_levels_for_paras(c.text)
		testing.expectf(t, levels_equal(got, c.levels), "%q: %v, want %v", c.text, got, c.levels)
		got_per_char := reordered_levels_per_char_for_paras(c.text)
		testing.expectf(t, levels_equal(got_per_char, c.per_char), "%q: %v, want %v", c.text, got_per_char, c.per_char)
	}

	Levels_Text_Case :: struct {
		text:     string,
		levels:   [][]string,
		per_char: [][]string,
	}
	text_tests := []Levels_Text_Case {
		// BidiTest:291284 (AN RLI PDF R)
		{"\u0605\u2067\u202C\u0590", {{"2", "2", "0", "0", "0", "x", "x", "x", "1", "1"}}, {{"2", "0", "x", "1"}}},
	}

	for c in text_tests {
		got := reordered_levels_for_paras(c.text)
		testing.expectf(t, levels_match(got, c.levels), "%q: %v, want %v", c.text, got, c.levels)
		got_per_char := reordered_levels_per_char_for_paras(c.text)
		testing.expectf(t, levels_match(got_per_char, c.per_char), "%q: %v, want %v", c.text, got_per_char, c.per_char)
	}

	text := "aa טֶ"
	bidi_info := bidi_info_make(text, nil)
	defer bidi_info_destroy(&bidi_info)
	levels, ok := bidi_info_reordered_levels(&bidi_info, &bidi_info.paragraphs[0], {3, 7})
	defer delete(levels)
	testing.expect(t, ok)
	want := []Level{0, 0, 0, 1, 1, 1, 1}
	testing.expectf(t, slice.equal(levels[:], want), "%v, want %v", levels[:], want)

}

@(test)
port__lib__tests__test_paragraph_info_len :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := "hello world"
	bidi_info := bidi_info_make(text, nil)
	defer bidi_info_destroy(&bidi_info)
	testing.expect_value(t, len(bidi_info.paragraphs), 1)
	testing.expect_value(t, paragraph_info_len(&bidi_info.paragraphs[0]), len(text))

	text2 := "How are you"
	whole_text := fmt.tprintf("%s\n%s", text, text2)
	bidi_info2 := bidi_info_make(whole_text, nil)
	defer bidi_info_destroy(&bidi_info2)
	testing.expect_value(t, len(bidi_info2.paragraphs), 2)

	// The first paragraph include the paragraph separator.
	// TODO: investigate if the paragraph separator character
	// should not be part of any paragraph.
	testing.expect_value(t, paragraph_info_len(&bidi_info2.paragraphs[0]), len(text) + 1)
	testing.expect_value(t, paragraph_info_len(&bidi_info2.paragraphs[1]), len(text2))

}

@(test)
port__lib__lines_rust_panics_on_are_not_ok :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := "ab \u05D0"
	bidi_info := bidi_info_make(text, nil)
	defer bidi_info_destroy(&bidi_info)
	para := &bidi_info.paragraphs[0]
	Line_Case :: struct {
		line: support.Range(int),
		// Whether both procs succeed.
		ok:   bool,
	}
	lines := []Line_Case {
		{{0, 5}, true},
		// Past the text's end.
		{{0, 6}, false},
		{{6, 6}, false},
		// Reversed.
		{{3, 2}, false},
		// Inside a character.
		{{4, 5}, false},
		{{0, 4}, false},
	}
	for c in lines {
		levels, ok := bidi_info_reordered_levels(&bidi_info, para, c.line)
		testing.expectf(t, ok == c.ok, "reordered_levels %v: ok %v", c.line, ok)
		testing.expectf(t, ok || levels == nil, "reordered_levels %v: levels %v", c.line, levels)
		delete(levels)
		runs_levels, runs, runs_ok := bidi_info_visual_runs(&bidi_info, para, c.line)
		testing.expectf(t, runs_ok == c.ok, "visual_runs %v: ok %v", c.line, runs_ok)
		testing.expectf(
			t,
			runs_ok || (runs_levels == nil && runs == nil),
			"visual_runs %v: %v %v",
			c.line,
			runs_levels,
			runs,
		)
		delete(runs_levels)
		delete(runs)
	}
	// An empty line in the text has one empty run; at the text's end it has no
	// level.
	levels, runs, ok := bidi_info_visual_runs(&bidi_info, para, {2, 2})
	defer delete(levels)
	defer delete(runs)
	testing.expect(t, ok)
	testing.expectf(t, slice.equal(runs[:], []Level_Run{{2, 2}}), "runs %v", runs[:])
	_, _, ok_end := bidi_info_visual_runs(&bidi_info, para, {5, 5})
	testing.expect(t, !ok_end)
}

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// A line `write_case` asks `visual_runs` for: the paragraph's index and the
// line's byte range.
Line_Query :: struct {
	para:  int,
	range: support.Range(int),
}

// Writes the rows of `bidi.tsv` for `text`, as the oracle does: the case, the
// classes and levels of `bidi_info_make`, its paragraphs, and the result of
// `bidi_info_visual_runs` for each line of `queries`, or, when it is nil, for
// each paragraph and its halves (testdata/README.md).
write_case :: proc(
	b: ^strings.Builder,
	label: string,
	default_level: Maybe(Level),
	text: string,
	queries: []Line_Query,
) {
	fmt.sbprintf(b, "case\t%s\t", label)
	if level, ok := default_level.?; ok {
		fmt.sbprintf(b, "%d", u8(level))
	} else {
		strings.write_string(b, "none")
	}
	strings.write_byte(b, '\t')
	for c, i in text {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		fmt.sbprintf(b, "%x", u32(c))
	}
	strings.write_byte(b, '\n')

	info := bidi_info_make(text, default_level)
	defer bidi_info_destroy(&info)
	strings.write_string(b, "classes\t")
	write_rle(b, info.original_classes[:])
	strings.write_string(b, "\nlevels\t")
	write_rle(b, info.levels[:])
	strings.write_byte(b, '\n')
	for para in info.paragraphs {
		fmt.sbprintf(b, "para\t%d\t%d\t%d\n", para.range.start, para.range.end, u8(para.level))
	}

	lines := make([dynamic]Line_Query)
	defer delete(lines)
	if queries != nil {
		append(&lines, ..queries)
	} else {
		for para, p in info.paragraphs {
			append(&lines, Line_Query{p, para.range})
			// The halves, split at character `n / 2` of `n`.
			n := 0
			for _ in text[para.range.start:para.range.end] {
				n += 1
			}
			if n >= 2 {
				split := para.range.start
				k := 0
				for _, i in text[para.range.start:para.range.end] {
					if k == n / 2 {
						split = para.range.start + i
						break
					}
					k += 1
				}
				append(&lines, Line_Query{p, {para.range.start, split}}, Line_Query{p, {split, para.range.end}})
			}
		}
	}
	for q in lines {
		fmt.sbprintf(b, "line\t%d\t%d\t%d\t", q.para, q.range.start, q.range.end)
		if q.para < 0 || q.para >= len(info.paragraphs) {
			strings.write_string(b, "no paragraph\n")
			continue
		}
		levels, runs, ok := bidi_info_visual_runs(&info, &info.paragraphs[q.para], q.range)
		defer delete(levels)
		defer delete(runs)
		if !ok {
			strings.write_string(b, "panic\n")
			continue
		}
		write_rle(b, levels[:])
		strings.write_byte(b, '\t')
		for run, i in runs {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			fmt.sbprintf(b, "%d-%d", run.start, run.end)
		}
		strings.write_byte(b, '\n')
	}
}

// Run-length encoding: `value*count` items separated by commas, a level by
// its number and a class by its name.
write_rle :: proc(b: ^strings.Builder, values: []$T) {
	for i := 0; i < len(values); {
		j := i + 1
		for j < len(values) && values[j] == values[i] {
			j += 1
		}
		if i > 0 {
			strings.write_byte(b, ',')
		}
		when T == Level {
			fmt.sbprintf(b, "%d*%d", u8(values[i]), j - i)
		} else {
			fmt.sbprintf(b, "%v*%d", values[i], j - i)
		}
		i = j
	}
}

// The text of a `case` row's code points, in temp memory; false when they
// are malformed.
parse_text :: proc(field: string) -> (text: string, ok: bool) {
	b := strings.builder_make(context.temp_allocator)
	if field == "" {
		return "", true
	}
	for cp in strings.split(field, " ", context.temp_allocator) {
		v := strconv.parse_u64(cp, 16) or_return
		strings.write_rune(&b, rune(v))
	}
	return strings.to_string(b), true
}

parse_level :: proc(field: string) -> (level: Maybe(Level), ok: bool) {
	if field == "none" {
		return nil, true
	}
	v := strconv.parse_u64(field, 10) or_return
	return Level(v), true
}

// The golden's random strings: xorshift64.
xorshift64 :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(test)
port__lib__visual_runs_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/bidi.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	rows := strings.split_lines(strings.trim_suffix(string(data), "\n"), context.temp_allocator)

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	expected := strings.builder_make()
	defer strings.builder_destroy(&expected)
	versions := 0
	cases := 0
	mismatches := 0
	alphabet: [dynamic]rune
	defer delete(alphabet)
	state: u64
	random_count, chunk_size, len_bound := 0, 0, u64(0)
	next_random := 0
	hashes := 0
	for i := 0; i < len(rows); {
		row := rows[i]
		if row == "" || row[0] == '#' {
			i += 1
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		switch fields[0] {
		case "version":
			testing.expect_value(t, len(fields), 4)
			major, _ := strconv.parse_u64(fields[1], 10)
			minor, _ := strconv.parse_u64(fields[2], 10)
			update, _ := strconv.parse_u64(fields[3], 10)
			testing.expect_value(t, UNICODE_VERSION, Unicode_Version{major, minor, update})
			versions += 1
			i += 1
		case "case":
			// The case's rows run to the next case or the random strings.
			end := i + 1
			for end < len(rows) &&
			    !strings.has_prefix(rows[end], "case\t") &&
			    !strings.has_prefix(rows[end], "alphabet\t") {
				end += 1
			}
			if !testing.expectf(t, len(fields) == 4, "line %d: malformed case %q", i + 1, row) {
				return
			}
			text, ok_text := parse_text(fields[3])
			level, ok_level := parse_level(fields[2])
			if !testing.expectf(t, ok_text && ok_level, "line %d: malformed case %q", i + 1, row) {
				return
			}
			queries := make([dynamic]Line_Query, context.temp_allocator)
			strings.builder_reset(&expected)
			for r in rows[i:end] {
				strings.write_string(&expected, r)
				strings.write_byte(&expected, '\n')
				if !strings.has_prefix(r, "line\t") {
					continue
				}
				f := strings.split(r, "\t", context.temp_allocator)
				p, _ := strconv.parse_int(f[1], 10)
				start, _ := strconv.parse_int(f[2], 10)
				stop, _ := strconv.parse_int(f[3], 10)
				append(&queries, Line_Query{p, {start, stop}})
			}
			strings.builder_reset(&b)
			write_case(&b, fields[1], level, text, queries[:])
			cases += 1
			got := strings.to_string(b)
			want := strings.to_string(expected)
			if got != want {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					got_lines := strings.split_lines(got, context.temp_allocator)
					want_lines := strings.split_lines(want, context.temp_allocator)
					for k in 0 ..< max(len(got_lines), len(want_lines)) {
						g := got_lines[k] if k < len(got_lines) else "<none>"
						w := want_lines[k] if k < len(want_lines) else "<none>"
						if g != w {
							testing.expectf(
								t,
								false,
								"line %d (%s %q): got %q, the crate's %q",
								i + 1 + k,
								fields[1],
								text,
								g,
								w,
							)
							break
						}
					}
				}
			}
			i = end
		case "alphabet":
			for cp in strings.split(fields[1], " ", context.temp_allocator) {
				v, _ := strconv.parse_u64(cp, 16)
				append(&alphabet, rune(v))
			}
			i += 1
		case "random":
			testing.expect_value(t, len(fields), 5)
			state, _ = strconv.parse_u64(fields[1], 16)
			random_count, _ = strconv.parse_int(fields[2], 10)
			chunk_size, _ = strconv.parse_int(fields[3], 10)
			len_bound, _ = strconv.parse_u64(fields[4], 10)
			i += 1
		case "hash":
			testing.expect_value(t, len(fields), 5)
			chunk, _ := strconv.parse_int(fields[1], 10)
			first, _ := strconv.parse_int(fields[2], 10)
			count, _ := strconv.parse_int(fields[3], 10)
			want, _ := strconv.parse_u64(fields[4], 16)
			if !testing.expectf(
				t,
				first == next_random && first == chunk * chunk_size && len(alphabet) > 0,
				"line %d: hash row out of order %q",
				i + 1,
				row,
			) {
				return
			}
			strings.builder_reset(&b)
			text := strings.builder_make()
			for k in first ..< first + count {
				n := xorshift64(&state) % len_bound
				default_level: Maybe(Level)
				switch xorshift64(&state) % 3 {
				case 0:
					default_level = nil
				case 1:
					default_level = LTR_LEVEL
				case:
					default_level = RTL_LEVEL
				}
				strings.builder_reset(&text)
				for _ in 0 ..< n {
					strings.write_rune(&text, alphabet[xorshift64(&state) % u64(len(alphabet))])
				}
				write_case(&b, fmt.tprintf("random:%d", k), default_level, strings.to_string(text), nil)
			}
			strings.builder_destroy(&text)
			next_random = first + count
			got := hash.fnv64a(b.buf[:])
			hashes += 1
			if got != want {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"random strings %d..<%d: FNV-1a %016x, the crate's %016x",
						first,
						first + count,
						got,
						want,
					)
				}
			}
			i += 1
		case:
			testing.expectf(t, false, "line %d: unknown row %q", i + 1, row)
			return
		}
	}
	testing.expect_value(t, versions, 1)
	testing.expect(t, cases > 3000)
	testing.expect_value(t, next_random, random_count)
	testing.expect(t, hashes > 0)
	testing.expect_value(t, mismatches, 0)
}

// Malformed text (bytes that are not UTF-8, sequences cut short) and lines
// anywhere, even inside characters or past the text, neither crash nor leak:
// `bidi_info_make` gives one class and one level per byte and paragraphs that
// tile the text, and `bidi_info_visual_runs` either returns runs that tile the
// line (an empty line has one empty run) or `ok = false`.
@(test)
port__lib__malformed_text_and_lines_do_not_crash :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Bytes that steer the algorithm: strong, weak and neutral classes,
	// explicit controls, isolates, brackets, paragraph separators, and bytes
	// that start, continue or cannot appear in UTF-8.
	pieces := []string {
		"a",
		"\u05D0",
		"\u0627",
		"1",
		"\u0661",
		" ",
		"(",
		")",
		"[",
		"]",
		"\n",
		"\u2029",
		"\u202A",
		"\u202B",
		"\u202C",
		"\u202D",
		"\u202E",
		"\u2066",
		"\u2067",
		"\u2068",
		"\u2069",
		"\u0300",
		"\xE2",
		"\xE2\x81",
		"\x80",
		"\xBF",
		"\xC0",
		"\xFF",
		"\xF0\x9F\x98",
		"\xED\xA0\x80",
	}
	state: u64 = 0x9E3779B97F4A7C15
	next :: proc(x: ^u64) -> u64 {
		x^ ~= x^ << 13
		x^ ~= x^ >> 7
		x^ ~= x^ << 17
		return x^
	}
	for _ in 0 ..< 3000 {
		b := strings.builder_make(context.temp_allocator)
		n := int(next(&state) % 24)
		for _ in 0 ..< n {
			strings.write_string(&b, pieces[next(&state) % u64(len(pieces))])
		}
		text := strings.to_string(b)
		default_level: Maybe(Level)
		switch next(&state) % 3 {
		case 1:
			default_level = LTR_LEVEL
		case 2:
			default_level = RTL_LEVEL
		}
		info := bidi_info_make(text, default_level)
		defer bidi_info_destroy(&info)
		if !testing.expectf(
			t,
			len(info.levels) == len(text) && len(info.original_classes) == len(text),
			"%q: %d levels, %d classes",
			text,
			len(info.levels),
			len(info.original_classes),
		) {
			return
		}
		end := 0
		for &para in info.paragraphs {
			testing.expectf(t, para.range.start == end, "%q: paragraph %v after %d", text, para.range, end)
			end = para.range.end
			lines := [?]support.Range(int) {
				para.range,
				{para.range.start, para.range.start + int(next(&state) % u64(len(text) + 2))},
				{int(next(&state) % u64(len(text) + 2)), int(next(&state) % u64(len(text) + 2))},
			}
			for line in lines {
				levels, runs, ok := bidi_info_visual_runs(&info, &para, line)
				defer delete(levels)
				defer delete(runs)
				if !ok {
					continue
				}
				covered := 0
				for run in runs {
					covered += run.end - run.start
					testing.expectf(
						t,
						line.start <= run.start &&
						run.start <= run.end &&
						run.end <= line.end &&
						(run.start < run.end || line.start == line.end),
						"%q: run %v outside line %v",
						text,
						run,
						line,
					)
				}
				testing.expectf(
					t,
					covered == line.end - line.start || (line.start == line.end && covered == 0),
					"%q: runs %v do not tile line %v",
					text,
					runs,
					line,
				)
			}
		}
		testing.expectf(t, end == len(text), "%q: paragraphs end at %d", text, end)
	}
}
