#+test
#+private file
package mln_third_party_i_overlay

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import i_float "mln:third_party/i_float"

sort_segments :: proc(segments: []Segment(Shape_Count_Boolean)) {
	support.sort_unstable_by_cmp(segments, proc(a, b: Segment(Shape_Count_Boolean)) -> slice.Ordering {
		a, b := a, b
		return segment_cmp(&a, &b)
	})
}

Segment_Pair :: struct {
	x_segment: X_Segment,
	count:     Shape_Count_Boolean,
}

// Returns memory from the temp allocator.
segment_pairs :: proc(segments: []Segment(Shape_Count_Boolean)) -> []Segment_Pair {
	out := make([]Segment_Pair, len(segments), context.temp_allocator)
	for s, i in segments {
		out[i] = Segment_Pair{s.x_segment, s.count}
	}
	return out
}

@(test)
port__split__solver_fragment__tests__collinear_overlap_starts_in_a_later_column :: proc(t: ^testing.T) {
	testkit.begin(t)
	for c in ([][3]i32{{80, 100, 150}, {180, 300, 400}}) {
		start, end, far_end := c[0], c[1], c[2]
		for slope in ([]i32{-1, 0, 1}) {
			segment :: proc(a, b: i_float.Int_Point, count: i32) -> Segment(Shape_Count_Boolean) {
				return Segment(Shape_Count_Boolean) {
					x_segment = X_Segment{a = a, b = b},
					count = Shape_Count_Boolean{subj = count, clip = 0},
				}
			}
			point := proc(x, slope: i32) -> i_float.Int_Point {
				return i_float.Int_Point{x, slope * x}
			}
			padding := [2]Segment(Shape_Count_Boolean) {
				segment(i_float.Int_Point{0, 1000}, i_float.Int_Point{far_end, 1000}, 1),
				segment(i_float.Int_Point{0, 2000}, i_float.Int_Point{far_end, 2000}, 1),
			}
			input := make([dynamic]Segment(Shape_Count_Boolean))
			defer delete(input)
			append(
				&input,
				segment(point(0, slope), point(end, slope), 1),
				segment(point(start, slope), point(far_end, slope), 1),
			)
			append(&input, ..padding[:])
			sort_segments(input[:])
			x_segments := make([]X_Segment, len(input))
			defer delete(x_segments)
			for s, i in input {
				x_segments[i] = s.x_segment
			}
			layout, layout_ok := grid_layout_make(x_segments, len(input))
			if !testing.expect(t, layout_ok) {
				return
			}
			testing.expect(t, grid_layout_index(layout, start) > grid_layout_index(layout, 0))
			expected_segments := make([dynamic]Segment(Shape_Count_Boolean))
			defer delete(expected_segments)
			append(
				&expected_segments,
				segment(point(0, slope), point(start, slope), 1),
				segment(point(start, slope), point(end, slope), 2),
				segment(point(end, slope), point(far_end, slope), 1),
			)
			append(&expected_segments, ..padding[:])
			sort_segments(expected_segments[:])
			expected := segment_pairs(expected_segments[:])
			for solver in ([]Solver{solver_list, solver_tree, solver_frag}) {
				solver := solver
				actual_segments := make([dynamic]Segment(Shape_Count_Boolean))
				defer delete(actual_segments)
				append(&actual_segments, ..input[:])
				split_solver := split_solver_make()
				buffer := sort_buffer_make(Shape_Count_Boolean, context.allocator)
				split_solver_split_segments_with_store(&split_solver, &actual_segments, &solver, &buffer)
				sort_buffer_destroy(&buffer)
				split_solver_destroy(&split_solver)
				actual := segment_pairs(actual_segments[:])
				testing.expectf(
					t,
					slice.equal(actual, expected),
					"%v, slope=%v, start=%v: got %v, expected %v",
					solver.strategy,
					slope,
					start,
					actual,
					expected,
				)
			}
		}
	}
}

@(test)
port__split__solver_fragment__tests__fragments_can_report_a_crossing_outside_their_column :: proc(t: ^testing.T) {
	testkit.begin(t)
	edges := [2]X_Segment {
		{a = i_float.Int_Point{0, 0}, b = i_float.Int_Point{100, 1}},
		{a = i_float.Int_Point{0, 1}, b = i_float.Int_Point{100, 0}},
	}
	layout, layout_ok := grid_layout_make(edges[:], 4)
	if !testing.expect(t, layout_ok) {
		return
	}
	testing.expect_value(t, grid_layout_pos(layout, 1), 32)
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)
	for edge, index in edges {
		fragment_buffer_add_segment(&buffer, index, edge)
	}
	marks := make([dynamic]Line_Mark)
	defer delete(marks)
	// The first column's enclosures overlap, but the rounded crossing at
	// (50, 1) is in a later column. Marks belong to the complete segments.
	testing.expect(t, split_solver_bin_split(snap_radius_make(1), buffer.groups[0][:], &marks))
	if !testing.expect_value(t, len(marks), 2) {
		return
	}
	testing.expect_value(t, marks[0].index, 0)
	testing.expect_value(t, marks[1].index, 1)
	for mark in marks {
		testing.expect_value(t, mark.point, i_float.Int_Point{50, 1})
	}
}

// Exercise the complete splitter so the tests include selection of the border's
// neighboring group, not just on_border_split with an already selected group.
assert_border_split :: proc(t: ^testing.T, edges: [][4]i32, expected_verticals: [][4]i32, loc := #caller_location) {
	// Keep the x range at [0, 8]. With 4..15 edges the column width is 4.
	// These isolated edges do not intersect the geometry under test.
	padding := [2][4]i32{{0, 100, 8, 100}, {0, 102, 8, 102}}
	for dx in ([]i32{-11, 0, 7}) {
		segment := proc(e: [4]i32, dx: i32) -> Segment(Shape_Count_Boolean) {
			return Segment(Shape_Count_Boolean) {
				x_segment = X_Segment{a = i_float.Int_Point{e[0] + dx, e[1]}, b = i_float.Int_Point{e[2] + dx, e[3]}},
				count = SHAPE_COUNT_BOOLEAN_SUBJ_DIRECT,
			}
		}
		input := make([dynamic]Segment(Shape_Count_Boolean))
		defer delete(input)
		for e in edges {
			append(&input, segment(e, dx))
		}
		for e in padding {
			append(&input, segment(e, dx))
		}
		sort_segments(input[:])
		x_segments := make([]X_Segment, len(input))
		defer delete(x_segments)
		for s, i in input {
			x_segments[i] = s.x_segment
		}
		layout, layout_ok := grid_layout_make(x_segments, len(input))
		if !testing.expect(t, layout_ok, loc = loc) {
			return
		}
		testing.expect_value(t, grid_layout_pos(layout, 1), dx + 4, loc = loc)
		testing.expect_value(t, grid_layout_pos(layout, 2), dx + 8, loc = loc)

		expected_segments := make([dynamic]Segment(Shape_Count_Boolean))
		defer delete(expected_segments)
		for e in edges {
			if e[0] != e[2] {
				append(&expected_segments, segment(e, dx))
			}
		}
		for e in expected_verticals {
			append(&expected_segments, segment(e, dx))
		}
		for e in padding {
			append(&expected_segments, segment(e, dx))
		}
		sort_segments(expected_segments[:])
		expected := segment_pairs(expected_segments[:])

		for base in ([]Solver{solver_list, solver_tree, solver_frag}) {
			for multithreading in ([]Maybe(Multithread_Options){nil, base.multithreading}) {
				solver := base
				solver.multithreading = multithreading
				actual_segments := make([dynamic]Segment(Shape_Count_Boolean))
				defer delete(actual_segments)
				append(&actual_segments, ..input[:])
				split_solver := split_solver_make()
				buffer := sort_buffer_make(Shape_Count_Boolean, context.allocator)
				split_solver_split_segments_with_store(&split_solver, &actual_segments, &solver, &buffer)
				sort_buffer_destroy(&buffer)
				split_solver_destroy(&split_solver)
				actual := segment_pairs(actual_segments[:])
				_, has_multithreading := multithreading.?
				testing.expectf(
					t,
					slice.equal(actual, expected),
					"strategy=%v, dx=%v, multithreading=%v: got %v, expected %v",
					solver.strategy,
					dx,
					has_multithreading,
					actual,
					expected,
					loc = loc,
				)
			}
		}
	}
}

@(test)
port__split__solver_fragment__tests__border_horizontal_endpoint_from_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Cover both the first internal border and the rightmost border, where
	// the right group contains only the vertical segment.
	for x in ([]i32{4, 8}) {
		assert_border_split(t, {{x, 0, x, 6}, {0, 3, x, 3}}, {{x, 0, x, 3}, {x, 3, x, 6}})
	}
}

@(test)
port__split__solver_fragment__tests__border_sloped_endpoints_at_same_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Rising and falling edges create duplicate marks at (4, 3).
	assert_border_split(t, {{4, 0, 4, 6}, {0, 0, 4, 3}, {0, 6, 4, 3}}, {{4, 0, 4, 3}, {4, 3, 4, 6}})
}

@(test)
port__split__solver_fragment__tests__border_multiple_points_and_verticals :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_border_split(
		t,
		{{4, 0, 4, 3}, {4, 5, 4, 8}, {0, 1, 4, 1}, {0, 2, 4, 2}, {0, 6, 4, 6}, {0, 7, 4, 7}},
		{{4, 0, 4, 1}, {4, 1, 4, 2}, {4, 2, 4, 3}, {4, 5, 4, 6}, {4, 6, 4, 7}, {4, 7, 4, 8}},
	)
}

@(test)
port__split__solver_fragment__tests__border_multiple_columns :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_border_split(
		t,
		{{4, 0, 4, 6}, {8, 0, 8, 6}, {0, 1, 4, 1}, {6, 3, 8, 3}},
		{{4, 0, 4, 1}, {4, 1, 4, 6}, {8, 0, 8, 3}, {8, 3, 8, 6}},
	)
}

@(test)
port__split__solver_fragment__tests__border_shared_ends_and_outside_points_do_not_split :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_border_split(t, {{4, 0, 4, 6}, {0, -1, 4, -1}, {0, 0, 4, 0}, {0, 6, 4, 6}, {0, 7, 4, 7}}, {{4, 0, 4, 6}})
}

@(test)
port__split__solver_fragment__tests__border_endpoint_from_right :: proc(t: ^testing.T) {
	testkit.begin(t)
	// This contact is handled inside the right group by bin_split.
	assert_border_split(t, {{4, 0, 4, 6}, {4, 3, 8, 3}}, {{4, 0, 4, 3}, {4, 3, 4, 6}})
}

@(test)
port__split__solver_fragment__tests__border_first_column_has_no_left_neighbor :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_border_split(t, {{0, 0, 0, 6}, {0, 3, 8, 3}}, {{0, 0, 0, 3}, {0, 3, 0, 6}})
}

// ---------------------------------------------------------------------------
// Replays the rows of testdata/split.txt (testdata/README.md) through this
// package's segment build and splitter, which run every split strategy (list,
// tree, fragments) the solvers pick, and compares every result with the oracle's,
// exactly. The cases are overlay_int.txt's `case` rows and split.txt's own.

// The oracle writes fields longer than this as their FNV-1a 64 digest.
SPLIT_MAX_INLINE :: 512

// At most this many mismatches are reported per test.
SPLIT_MAX_REPORTED :: 20

split_fnv :: proc(text: string) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for i in 0 ..< len(text) {
		h ~= u64(text[i])
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

// Whether `got` is the field the oracle wrote as `want`.
split_same_field :: proc(got, want: string) -> bool {
	if len(got) > SPLIT_MAX_INLINE {
		return want == fmt.tprintf("fnv:%016x", split_fnv(got))
	}
	return got == want
}

// The solvers of the `split` rows, by index (the oracle's `solvers()`).
split_solver_of :: proc(index: int) -> (solver: Solver, ok: bool) {
	switch index {
	case 0:
		return solver_list, true
	case 1:
		return solver_tree, true
	case 2:
		return solver_frag, true
	case 3:
		return solver_auto, true
	case 4:
		return solver_with_strategy_and_precision(.List, PRECISION_MEDIUM_LOW), true
	case 5:
		return solver_with_strategy_and_precision(.Tree, PRECISION_LOW), true
	case 6:
		return solver_with_strategy_and_precision(.Frag, PRECISION_MEDIUM), true
	case 7:
		return solver_with_strategy_and_precision(.Auto, PRECISION_ABSOLUTE), true
	}
	return {}, false
}

// `<m>` contours of `<n> <x> <y>...`, in the temp allocator; `ok` is false
// on malformed text.
split_parse_contours :: proc(field: string) -> (contours: [][]i_float.Int_Point, ok: bool) {
	tokens := strings.split(field, " ", context.temp_allocator)
	next := 0
	read :: proc(tokens: []string, next: ^int) -> (v: i64, ok: bool) {
		if next^ >= len(tokens) {
			return 0, false
		}
		v, ok = strconv.parse_i64_of_base(tokens[next^], 10)
		next^ += 1
		return
	}
	m := read(tokens, &next) or_return
	if m < 0 || m > 1 << 20 {
		return nil, false
	}
	contours = make([][]i_float.Int_Point, m, context.temp_allocator)
	for i in 0 ..< m {
		n := read(tokens, &next) or_return
		if n < 0 || n > 1 << 20 {
			return nil, false
		}
		c := make([]i_float.Int_Point, n, context.temp_allocator)
		for k in 0 ..< n {
			x := read(tokens, &next) or_return
			y := read(tokens, &next) or_return
			c[k] = i_float.Int_Point{i32(x), i32(y)}
		}
		contours[i] = c
	}
	return contours, next == len(tokens)
}

// The oracle's `segments_text`, before the digest.
split_segments_text :: proc(segments: []Segment($C)) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%d", len(segments))
	for s in segments {
		x := s.x_segment
		fmt.sbprintf(&b, " %d %d %d %d %d %d", x.a.x, x.a.y, x.b.x, x.b.y, s.count.subj, s.count.clip)
	}
	return strings.to_string(b)
}

// The oracle's `build`: the segments of every subject then clip contour,
// and the `append_path_iter` results as a string of `0`/`1` (`-` for
// none).
split_build :: proc(
	$C: typeid,
	subj, clip: [][]i_float.Int_Point,
	keep: bool,
) -> (
	segments: [dynamic]Segment(C),
	flags: string,
) {
	segments = make([dynamic]Segment(C))
	b := strings.builder_make(context.temp_allocator)
	for contours, k in ([2][][]i_float.Int_Point{subj, clip}) {
		shape_type: Shape_Type = .Subject if k == 0 else .Clip
		for c in contours {
			filtered := dynamic_append_path_iter(&segments, c, shape_type, keep)
			strings.write_byte(&b, '1' if filtered else '0')
		}
	}
	if strings.builder_len(b) == 0 {
		strings.write_byte(&b, '-')
	}
	return segments, strings.to_string(b)
}

Split_Case :: struct {
	subj: [][]i_float.Int_Point,
	clip: [][]i_float.Int_Point,
}

Split_Replay :: struct {
	t:          ^testing.T,
	path:       string,
	line:       int,
	checked:    int,
	mismatches: int,
}

split_expect_row :: proc(rp: ^Split_Replay, ok: bool, what: string) {
	rp.checked += 1
	if ok {
		return
	}
	rp.mismatches += 1
	if rp.mismatches <= SPLIT_MAX_REPORTED {
		testing.expectf(rp.t, false, "%s:%d: %s", rp.path, rp.line, what)
	}
}

split_read_golden :: proc(t: ^testing.T, name: string) -> (text: string, path: string, ok: bool) {
	path = testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return "", path, false
	}
	return string(data), path, true
}

// Collects the `case` rows of `text` whose id starts with `prefix`.
split_collect_cases :: proc(rp: ^Split_Replay, text: string, prefix: string, cases: ^map[string]Split_Case) {
	for line in strings.split_lines(text, context.temp_allocator) {
		if !strings.has_prefix(line, "case\t") {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		if len(fields) != 4 || !strings.has_prefix(fields[1], prefix) {
			continue
		}
		subj, subj_ok := split_parse_contours(fields[2])
		clip, clip_ok := split_parse_contours(fields[3])
		if !subj_ok || !clip_ok {
			split_expect_row(rp, false, fmt.tprintf("malformed case %s", fields[1]))
			continue
		}
		cases[fields[1]] = Split_Case{subj, clip}
	}
}

// Replays one `build` (no solver) or `split` row for the count `C`.
split_replay_row :: proc(
	rp: ^Split_Replay,
	$C: typeid,
	c_: Split_Case,
	id: string,
	keep: bool,
	solver: Maybe(Solver),
	want_flags_or_any: string,
	want_segments: string,
) {
	segments, flags := split_build(C, c_.subj, c_.clip, keep)
	defer delete(segments)
	solver, is_split := solver.?
	if !is_split {
		split_expect_row(
			rp,
			split_same_field(flags, want_flags_or_any),
			fmt.tprintf("%s: build flags %s, want %s", id, flags, want_flags_or_any),
		)
	} else {
		split_solver := split_solver_make()
		defer split_solver_destroy(&split_solver)
		buffer := sort_buffer_make(C, context.allocator)
		defer sort_buffer_destroy(&buffer)
		any_ := split_solver_split_segments_with_store(&split_solver, &segments, &solver, &buffer)
		got_any := "1" if any_ else "0"
		split_expect_row(
			rp,
			got_any == want_flags_or_any,
			fmt.tprintf("%s: split %v returned %s, want %s", id, solver.strategy, got_any, want_flags_or_any),
		)
	}
	got := split_segments_text(segments[:])
	split_expect_row(
		rp,
		split_same_field(got, want_segments),
		fmt.tprintf(
			"%s: segments %s, want %s",
			id,
			got if len(got) <= SPLIT_MAX_INLINE else "(digest)",
			want_segments,
		),
	)
}

// Replays the rows of split.txt whose case id starts with `prefix`.
split_golden :: proc(t: ^testing.T, prefix: string) {
	overlay_text, _, overlay_ok := split_read_golden(t, "testdata/overlay_int.txt")
	split_text, path, split_ok := split_read_golden(t, "testdata/split.txt")
	if !overlay_ok || !split_ok {
		return
	}
	rp := Split_Replay {
		t    = t,
		path = path,
	}
	cases := make(map[string]Split_Case, context.temp_allocator)
	split_collect_cases(&rp, overlay_text, prefix, &cases)
	split_collect_cases(&rp, split_text, prefix, &cases)

	for line, i in strings.split_lines(split_text, context.temp_allocator) {
		rp.line = i + 1
		fields := strings.split(line, "\t", context.temp_allocator)
		is_build := fields[0] == "build"
		if !is_build && fields[0] != "split" {
			continue
		}
		if len(fields) < 2 || !strings.has_prefix(fields[1], prefix) {
			continue
		}
		if len(fields) != (6 if is_build else 7) {
			split_expect_row(&rp, false, "malformed row")
			continue
		}
		id := fields[1]
		c, have_case := cases[id]
		if !have_case {
			split_expect_row(&rp, false, fmt.tprintf("no case %s", id))
			continue
		}
		keep := fields[3] == "1"
		solver: Maybe(Solver)
		if !is_build {
			index, index_ok := strconv.parse_int(fields[4], 10)
			s, solver_ok := split_solver_of(index)
			if !index_ok || !solver_ok {
				split_expect_row(&rp, false, "bad solver")
				continue
			}
			solver = s
		}
		want_flags_or_any := fields[4] if is_build else fields[5]
		want_segments := fields[len(fields) - 1]
		switch fields[2] {
		case "0":
			split_replay_row(&rp, Shape_Count_Boolean, c, id, keep, solver, want_flags_or_any, want_segments)
		case "1":
			split_replay_row(&rp, Shape_Count_String, c, id, keep, solver, want_flags_or_any, want_segments)
		case:
			split_expect_row(&rp, false, "bad count")
		}
	}
	testing.expectf(t, rp.mismatches == 0, "%s: %d of %d checks differ", path, rp.mismatches, rp.checked)
	testing.expectf(t, rp.checked > 0, "%s: no rows checked", path)
}

@(test)
port__split__split_golden__boolean :: proc(t: ^testing.T) {
	testkit.begin(t)
	split_golden(t, "boolean/")
}

@(test)
port__split__split_golden__grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	split_golden(t, "grid/")
}

@(test)
port__split__split_golden__rect :: proc(t: ^testing.T) {
	testkit.begin(t)
	split_golden(t, "rect/")
}

@(test)
port__split__split_golden__tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	split_golden(t, "tile/")
}

@(test)
port__split__split_golden__large :: proc(t: ^testing.T) {
	testkit.begin(t)
	split_golden(t, "large/")
}

@(test)
port__split__split_golden__synthetic :: proc(t: ^testing.T) {
	testkit.begin(t)
	split_golden(t, "split/")
}
