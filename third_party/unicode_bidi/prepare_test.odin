#+test
#+private file
package mln_third_party_unicode_bidi

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// Finds the level runs in a paragraph.
//
// <http://www.unicode.org/reports/tr9/#BD7>
//
// `compute` finds them too, while it computes the levels.
//
// Returns memory from `allocator`.
level_runs :: proc(
	levels: []Level,
	original_classes: []Bidi_Class,
	allocator := context.allocator,
) -> [dynamic]Level_Run {
	assert(len(levels) == len(original_classes))

	runs := make([dynamic]Level_Run, allocator)
	if len(levels) == 0 {
		return runs
	}

	current_run_level := levels[0]
	current_run_start := 0
	for i in 1 ..< len(levels) {
		if !removed_by_x9(original_classes[i]) && levels[i] != current_run_level {
			// End the last run and start a new one.
			append(&runs, Level_Run{current_run_start, i})
			current_run_level = levels[i]
			current_run_start = i
		}
	}
	append(&runs, Level_Run{current_run_start, len(levels)})

	return runs
}

// Compares the positions of two runs lexicographically.
range_iter_cmp :: proc(a, b: Level_Run) -> slice.Ordering {
	a_empty := a.start >= a.end
	b_empty := b.start >= b.end
	switch {
	case a_empty && b_empty:
		return .Equal
	case a_empty:
		return .Less
	case b_empty:
		return .Greater
	case a.start != b.start:
		return .Less if a.start < b.start else .Greater
	case a.end != b.end:
		// The shorter range is a prefix of the longer.
		return .Less if a.end < b.end else .Greater
	}
	return .Equal
}

// By their first runs.
sort_sequences :: proc(sequences: []Isolating_Run_Sequence) {
	slice.sort_by(sequences, proc(a, b: Isolating_Run_Sequence) -> bool {
		return range_iter_cmp(a.runs[0], b.runs[0]) == .Less
	})
}

destroy_sequences :: proc(sequences: ^[dynamic]Isolating_Run_Sequence) {
	support.destroy_all(sequences[:], isolating_run_sequence_destroy)
	delete(sequences^)
}

sequences_runs_equal :: proc(sequences: []Isolating_Run_Sequence, expected: [][]Level_Run) -> bool {
	if len(sequences) != len(expected) {
		return false
	}
	for sequence, i in sequences {
		if !slice.equal(sequence.runs[:], expected[i]) {
			return false
		}
	}
	return true
}

expect_sequence :: proc(
	t: ^testing.T,
	sequence: Isolating_Run_Sequence,
	runs: []Level_Run,
	sos, eos: Bidi_Class,
	loc := #caller_location,
) {
	expected := Isolating_Run_Sequence {
		runs = slice.clone_to_dynamic(runs, context.temp_allocator),
		sos  = sos,
		eos  = eos,
	}
	testing.expectf(
		t,
		isolating_run_sequence_equal(sequence, expected),
		"got %v, want %v",
		sequence,
		expected,
		loc = loc,
	)
}

@(test)
port__prepare__tests__test_level_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty := level_runs([]Level{}, []Bidi_Class{})
	defer delete(empty)
	testing.expect(t, slice.equal(empty[:], []Level_Run{}))
	classes := [8]Bidi_Class {
		0 ..< 8 = .L,
	}
	runs := level_runs([]Level{0, 0, 0, 1, 1, 2, 0, 0}, classes[:])
	defer delete(runs)
	testing.expectf(t, slice.equal(runs[:], []Level_Run{{0, 3}, {3, 5}, {5, 6}, {6, 8}}), "runs %v", runs[:])
}

// From <http://www.unicode.org/reports/tr9/#BD13>
@(test)
port__prepare__tests__test_isolating_run_sequences :: proc(t: ^testing.T) {
	testkit.begin(t)

	{
		// == Example 1 ==
		// text1·RLE·text2·PDF·RLE·text3·PDF·text4
		// index        0    1  2    3    4  5    6  7
		classes := []Bidi_Class{.L, .RLE, .L, .PDF, .RLE, .L, .PDF, .L}
		levels := []Level{0, 1, 1, 1, 1, 1, 1, 0}
		para_level := LTR_LEVEL
		runs := level_runs(levels, classes, context.temp_allocator)
		sequences := isolating_run_sequences(para_level, classes, levels, runs[:], false)
		defer destroy_sequences(&sequences)
		sort_sequences(sequences[:])
		testing.expectf(
			t,
			sequences_runs_equal(sequences[:], [][]Level_Run{{{0, 2}}, {{2, 7}}, {{7, 8}}}),
			"sequences %v",
			sequences[:],
		)
	}

	{
		// == Example 2 ==
		// text1·RLI·text2·PDI·RLI·text3·PDI·text4
		// index        0    1  2    3    4  5    6  7
		classes := []Bidi_Class{.L, .RLI, .L, .PDI, .RLI, .L, .PDI, .L}
		levels := []Level{0, 0, 1, 0, 0, 1, 0, 0}
		para_level := LTR_LEVEL
		runs := level_runs(levels, classes, context.temp_allocator)
		sequences := isolating_run_sequences(para_level, classes, levels, runs[:], true)
		defer destroy_sequences(&sequences)
		sort_sequences(sequences[:])
		testing.expectf(
			t,
			sequences_runs_equal(sequences[:], [][]Level_Run{{{0, 2}, {3, 5}, {6, 8}}, {{2, 3}}, {{5, 6}}}),
			"sequences %v",
			sequences[:],
		)
	}

	{
		// == Example 3 ==
		// text1·RLI·text2·LRI·text3·RLE·text4·PDF·text5·PDI·text6·PDI·text7
		// index        0    1  2    3  4    5  6    7  8    9  10  11  12
		classes := []Bidi_Class{.L, .RLI, .L, .LRI, .L, .RLE, .L, .PDF, .L, .PDI, .L, .PDI, .L}
		levels := []Level{0, 0, 1, 1, 2, 3, 3, 3, 2, 1, 1, 0, 0}
		para_level := LTR_LEVEL
		runs := level_runs(levels, classes, context.temp_allocator)
		sequences := isolating_run_sequences(para_level, classes, levels, runs[:], true)
		defer destroy_sequences(&sequences)
		sort_sequences(sequences[:])
		testing.expectf(
			t,
			sequences_runs_equal(
				sequences[:],
				[][]Level_Run{{{0, 2}, {11, 13}}, {{2, 4}, {9, 11}}, {{4, 6}}, {{6, 8}}, {{8, 9}}},
			),
			"sequences %v",
			sequences[:],
		)
	}
}

// From <http://www.unicode.org/reports/tr9/#X10>
@(test)
port__prepare__tests__test_isolating_run_sequences_sos_and_eos :: proc(t: ^testing.T) {
	testkit.begin(t)

	{
		// == Example 1 ==
		// text1·RLE·text2·LRE·text3·PDF·text4·PDF·RLE·text5·PDF·text6
		// index        0    1  2    3  4    5  6    7    8  9   10  11
		classes := []Bidi_Class{.L, .RLE, .L, .LRE, .L, .PDF, .L, .PDF, .RLE, .L, .PDF, .L}
		levels := []Level{0, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 0}
		para_level := LTR_LEVEL
		runs := level_runs(levels, classes, context.temp_allocator)
		sequences := isolating_run_sequences(para_level, classes, levels, runs[:], false)
		defer destroy_sequences(&sequences)
		sort_sequences(sequences[:])
		if !testing.expectf(t, len(sequences) >= 5, "sequences %v", sequences[:]) {
			return
		}

		// text1
		expect_sequence(t, sequences[0], []Level_Run{{0, 2}}, .L, .R)

		// text2
		expect_sequence(t, sequences[1], []Level_Run{{2, 4}}, .R, .L)

		// text3
		expect_sequence(t, sequences[2], []Level_Run{{4, 6}}, .L, .L)

		// text4 text5
		expect_sequence(t, sequences[3], []Level_Run{{6, 11}}, .L, .R)

		// text6
		expect_sequence(t, sequences[4], []Level_Run{{11, 12}}, .R, .L)
	}

	{
		// == Example 2 ==
		// text1·RLI·text2·LRI·text3·PDI·text4·PDI·RLI·text5·PDI·text6
		// index        0    1  2    3  4    5  6    7    8  9   10  11
		classes := []Bidi_Class{.L, .RLI, .L, .LRI, .L, .PDI, .L, .PDI, .RLI, .L, .PDI, .L}
		levels := []Level{0, 0, 1, 1, 2, 1, 1, 0, 0, 1, 0, 0}
		para_level := LTR_LEVEL
		runs := level_runs(levels, classes, context.temp_allocator)
		sequences := isolating_run_sequences(para_level, classes, levels, runs[:], true)
		defer destroy_sequences(&sequences)
		sort_sequences(sequences[:])
		if !testing.expectf(t, len(sequences) >= 4, "sequences %v", sequences[:]) {
			return
		}

		// text1·RLI·PDI·RLI·PDI·text6
		expect_sequence(t, sequences[0], []Level_Run{{0, 2}, {7, 9}, {10, 12}}, .L, .L)

		// text2·LRI·PDI·text4
		expect_sequence(t, sequences[1], []Level_Run{{2, 4}, {5, 7}}, .R, .R)

		// text3
		expect_sequence(t, sequences[2], []Level_Run{{4, 5}}, .L, .L)

		// text5
		expect_sequence(t, sequences[3], []Level_Run{{9, 10}}, .R, .R)
	}
}

@(test)
port__prepare__tests__test_removed_by_x9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	rem_classes := []Bidi_Class{.RLE, .LRE, .RLO, .LRO, .PDF, .BN}
	not_classes := []Bidi_Class{.L, .RLI, .AL, .LRI, .PDI}
	for x in rem_classes {
		testing.expect_value(t, removed_by_x9(x), true)
	}
	for x in not_classes {
		testing.expect_value(t, removed_by_x9(x), false)
	}
}

@(test)
port__prepare__tests__test_not_removed_by_x9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	non_x9_classes := []Bidi_Class {
		.L,
		.R,
		.AL,
		.EN,
		.ES,
		.ET,
		.AN,
		.CS,
		.NSM,
		.B,
		.S,
		.WS,
		.ON,
		.LRI,
		.RLI,
		.FSI,
		.PDI,
	}
	for x in non_x9_classes {
		testing.expect_value(t, not_removed_by_x9(x), true)
	}
}

// At most this many mismatches are reported per test.
STAGES_MAX_REPORTED :: 20

// Writes the rows of `stages.tsv` for `text`, as the oracle does: the case,
// then for each paragraph of `initial_info_make` the result of each stage
// (testdata/README.md).
write_stages_case :: proc(b: ^strings.Builder, label: string, default_level: Maybe(Level), text: string) {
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

	info := initial_info_make(text, default_level)
	defer initial_info_destroy(&info)
	processing_classes := slice.clone(info.original_classes[:])
	defer delete(processing_classes)
	for para in info.paragraphs {
		start, end := para.range.start, para.range.end
		para_text := text[start:end]
		original_classes := info.original_classes[start:end]
		para_processing_classes := processing_classes[start:end]
		levels := make([]Level, end - start)
		defer delete(levels)
		slice.fill(levels, para.level)
		// `Initial_Info_Ext`'s flag: the paragraph holds an isolate initiator.
		has_isolate_controls := false
		for c in original_classes {
			if c == .RLI || c == .LRI || c == .FSI {
				has_isolate_controls = true
				break
			}
		}
		fmt.sbprintf(b, "para\t%d\t%d\t%d\t%d\n", start, end, u8(para.level), 1 if has_isolate_controls else 0)

		level_runs, explicit_ok := compute(para_text, para.level, original_classes, levels, para_processing_classes)
		if !explicit_ok {
			strings.write_string(b, "explicit\tnot ok\n")
		}
		strings.write_string(b, "explicit\t")
		stages_write_rle(b, levels)
		strings.write_byte(b, '\t')
		stages_write_rle(b, para_processing_classes)
		strings.write_byte(b, '\t')
		stages_write_runs(b, level_runs[:])
		strings.write_byte(b, '\n')

		sequences := isolating_run_sequences(para.level, original_classes, levels, level_runs[:], has_isolate_controls)
		defer destroy_sequences(&sequences)
		for &sequence, k in sequences {
			fmt.sbprintf(b, "seq\t%d\t", k)
			stages_write_runs(b, sequence.runs[:])
			fmt.sbprintf(b, "\t%v\t%v\n", sequence.sos, sequence.eos)
		}
		for &sequence, k in sequences {
			resolve_weak(para_text, &sequence, para_processing_classes)
			fmt.sbprintf(b, "weak\t%d\t", k)
			stages_write_rle(b, para_processing_classes)
			strings.write_byte(b, '\n')
			resolve_neutral(para_text, &sequence, levels, original_classes, para_processing_classes)
			fmt.sbprintf(b, "neutral\t%d\t", k)
			stages_write_rle(b, para_processing_classes)
			strings.write_byte(b, '\n')
		}

		max_level, ok := resolve_levels(para_processing_classes, levels)
		strings.write_string(b, "resolved\t")
		stages_write_rle(b, levels)
		if ok {
			fmt.sbprintf(b, "\t%d\n", u8(max_level))
		} else {
			strings.write_string(b, "\tnot ok\n")
		}
	}
}

// Run-length encoding: `value*count` items separated by commas, a level by
// its number and a class by its name.
stages_write_rle :: proc(b: ^strings.Builder, values: []$T) {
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

// Level runs as `start-end` ranges separated by commas.
stages_write_runs :: proc(b: ^strings.Builder, runs: []Level_Run) {
	for run, i in runs {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%d-%d", run.start, run.end)
	}
}

// The text of a row's code points, in temp memory; false when they are
// malformed.
stages_parse_text :: proc(field: string) -> (text: string, ok: bool) {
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

stages_parse_level :: proc(field: string) -> (level: Maybe(Level), ok: bool) {
	if field == "none" {
		return nil, true
	}
	v := strconv.parse_u64(field, 10) or_return
	return Level(v), true
}

// The golden's random strings: xorshift64.
stages_xorshift64 :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(test)
port__prepare__stages_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/stages.tsv")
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
			text, ok_text := stages_parse_text(fields[3])
			level, ok_level := stages_parse_level(fields[2])
			if !testing.expectf(t, ok_text && ok_level, "line %d: malformed case %q", i + 1, row) {
				return
			}
			strings.builder_reset(&expected)
			for r in rows[i:end] {
				strings.write_string(&expected, r)
				strings.write_byte(&expected, '\n')
			}
			strings.builder_reset(&b)
			{
				// The stages' scratch lives in temp memory until the case ends.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				write_stages_case(&b, fields[1], level, text)
			}
			cases += 1
			got := strings.to_string(b)
			want := strings.to_string(expected)
			if got != want {
				mismatches += 1
				if mismatches <= STAGES_MAX_REPORTED {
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
				n := stages_xorshift64(&state) % len_bound
				default_level: Maybe(Level)
				switch stages_xorshift64(&state) % 3 {
				case 0:
					default_level = nil
				case 1:
					default_level = LTR_LEVEL
				case:
					default_level = RTL_LEVEL
				}
				strings.builder_reset(&text)
				for _ in 0 ..< n {
					strings.write_rune(&text, alphabet[stages_xorshift64(&state) % u64(len(alphabet))])
				}
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				write_stages_case(&b, fmt.tprintf("random:%d", k), default_level, strings.to_string(text))
			}
			strings.builder_destroy(&text)
			next_random = first + count
			got := hash.fnv64a(b.buf[:])
			hashes += 1
			if got != want {
				mismatches += 1
				if mismatches <= STAGES_MAX_REPORTED {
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
