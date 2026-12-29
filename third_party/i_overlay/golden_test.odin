#+test
#+private file
package mln_third_party_i_overlay

// Replays the rows of testdata/overlay_int.txt, testdata/clip_path.txt and
// testdata/overlay_float.txt through this package and compares every result with
// the oracle's, exactly (testdata/README.md). Tests of the integer overlay and of
// clipping follow.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// ---------------------------------------------------------------------------
// Reading rows

// A cursor over the space-separated tokens of one field.
Tokens :: struct {
	items: []string,
	next:  int,
	bad:   bool,
}

tokens_of :: proc(field: string) -> Tokens {
	return Tokens{items = strings.split(field, " ", context.temp_allocator)}
}

next_token :: proc(tk: ^Tokens) -> string {
	if tk.next >= len(tk.items) {
		tk.bad = true
		return ""
	}
	token := tk.items[tk.next]
	tk.next += 1
	return token
}

next_i64 :: proc(tk: ^Tokens) -> i64 {
	v, ok := strconv.parse_i64_of_base(next_token(tk), 10)
	if !ok {
		tk.bad = true
	}
	return v
}

next_count :: proc(tk: ^Tokens) -> int {
	v := next_i64(tk)
	if v < 0 || v > 1 << 20 {
		tk.bad = true
		return 0
	}
	return int(v)
}

next_i32 :: proc(tk: ^Tokens) -> i32 {
	v := next_i64(tk)
	if i64(i32(v)) != v {
		tk.bad = true
	}
	return i32(v)
}

// An f64 written as the 16 hex digits of its bits.
next_f64 :: proc(tk: ^Tokens) -> f64 {
	token := next_token(tk)
	bits, ok := strconv.parse_u64_of_base(token, 16)
	if !ok || len(token) != 16 {
		tk.bad = true
	}
	return transmute(f64)bits
}

done :: proc(tk: ^Tokens) -> bool {
	return !tk.bad && tk.next == len(tk.items)
}

// `<n> <x> <y>...`, in the temp allocator.
read_contour :: proc(tk: ^Tokens) -> []i_float.Int_Point {
	n := next_count(tk)
	out := make([]i_float.Int_Point, n, context.temp_allocator)
	for i in 0 ..< n {
		x := next_i32(tk)
		y := next_i32(tk)
		out[i] = i_float.Int_Point{x, y}
	}
	return out
}

// `<m>` contours, in the temp allocator.
read_contours :: proc(tk: ^Tokens) -> [][]i_float.Int_Point {
	m := next_count(tk)
	out := make([][]i_float.Int_Point, m, context.temp_allocator)
	for i in 0 ..< m {
		out[i] = read_contour(tk)
	}
	return out
}

// `<k>` shapes as i_shape's arrays, in the temp allocator.
read_int_shapes :: proc(tk: ^Tokens) -> i_shape.Int_Shapes {
	k := next_count(tk)
	shapes := make(i_shape.Int_Shapes, 0, k, context.temp_allocator)
	for _ in 0 ..< k {
		m := next_count(tk)
		shape := make(i_shape.Int_Shape, 0, m, context.temp_allocator)
		for _ in 0 ..< m {
			contour := make(i_shape.Int_Contour, context.temp_allocator)
			append(&contour, ..read_contour(tk))
			append(&shape, contour)
		}
		append(&shapes, shape)
	}
	return shapes
}

read_float_path :: proc(tk: ^Tokens) -> [][2]f64 {
	n := next_count(tk)
	out := make([][2]f64, n, context.temp_allocator)
	for i in 0 ..< n {
		x := next_f64(tk)
		y := next_f64(tk)
		out[i] = {x, y}
	}
	return out
}

read_float_paths :: proc(tk: ^Tokens) -> [][][2]f64 {
	m := next_count(tk)
	out := make([][][2]f64, m, context.temp_allocator)
	for i in 0 ..< m {
		out[i] = read_float_path(tk)
	}
	return out
}

// ---------------------------------------------------------------------------
// Writing results as the oracle does

write_contour :: proc(b: ^strings.Builder, c_: []i_float.Int_Point) {
	fmt.sbprintf(b, "%d", len(c_))
	for p in c_ {
		fmt.sbprintf(b, " %d %d", p.x, p.y)
	}
}

write_contours :: proc(b: ^strings.Builder, s: []i_shape.Int_Contour) {
	fmt.sbprintf(b, "%d", len(s))
	for c in s {
		strings.write_byte(b, ' ')
		write_contour(b, c[:])
	}
}

write_shapes :: proc(b: ^strings.Builder, s: []i_shape.Int_Shape) {
	fmt.sbprintf(b, "%d", len(s))
	for shape in s {
		strings.write_byte(b, ' ')
		write_contours(b, shape[:])
	}
}

write_f64 :: proc(b: ^strings.Builder, x: f64) {
	fmt.sbprintf(b, "%016x", transmute(u64)x)
}

write_float_path :: proc(b: ^strings.Builder, c_: [][2]f64) {
	fmt.sbprintf(b, "%d", len(c_))
	for p in c_ {
		strings.write_byte(b, ' ')
		write_f64(b, p[0])
		strings.write_byte(b, ' ')
		write_f64(b, p[1])
	}
}

write_float_shapes :: proc(b: ^strings.Builder, s: []i_shape.Shape) {
	fmt.sbprintf(b, "%d", len(s))
	for shape in s {
		strings.write_byte(b, ' ')
		fmt.sbprintf(b, "%d", len(shape))
		for c in shape {
			strings.write_byte(b, ' ')
			write_float_path(b, c[:])
		}
	}
}

// The oracle writes results longer than this as their FNV-1a 64 digest.
MAX_INLINE :: 2048

fnv :: proc(text: string) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for i in 0 ..< len(text) {
		h ~= u64(text[i])
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

// Whether `got` is the result the oracle wrote as `want`.
same_result :: proc(got, want: string) -> bool {
	if len(got) > MAX_INLINE {
		return want == fmt.tprintf("fnv:%016x", fnv(got))
	}
	return got == want
}

// ---------------------------------------------------------------------------
// Replay

Replay :: struct {
	t:          ^testing.T,
	path:       string,
	line:       int,
	checked:    int,
	mismatches: int,
}

expect_row :: proc(rp: ^Replay, ok: bool, what: string) {
	rp.checked += 1
	if ok {
		return
	}
	rp.mismatches += 1
	if rp.mismatches <= MAX_REPORTED {
		testing.expectf(rp.t, false, "%s:%d: %s", rp.path, rp.line, what)
	}
}

finish :: proc(rp: ^Replay) {
	testing.expectf(rp.t, rp.mismatches == 0, "%s: %d of %d checks differ", rp.path, rp.mismatches, rp.checked)
	testing.expectf(rp.t, rp.checked > 0, "%s: no rows checked", rp.path)
}

read_golden :: proc(t: ^testing.T, name: string) -> (text: string, path: string, ok: bool) {
	path = testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return "", path, false
	}
	return string(data), path, true
}

parse_index :: proc(field: string, count: int) -> (v: int, ok: bool) {
	n, parsed := strconv.parse_int(field, 10)
	if !parsed || n < 0 || n >= count {
		return 0, false
	}
	return n, true
}

overlay_rules := [7]Overlay_Rule{.Subject, .Clip, .Intersect, .Union, .Difference, .Inverse_Difference, .Xor}
fill_rules := [4]Fill_Rule{.Even_Odd, .Non_Zero, .Positive, .Negative}
clip_rules := [4]Clip_Rule {
	{invert = false, boundary_included = false},
	{invert = false, boundary_included = true},
	{invert = true, boundary_included = false},
	{invert = true, boundary_included = true},
}

solver_of :: proc(index: int) -> Solver {
	switch index {
	case 0:
		return solver_list
	case 1:
		return solver_tree
	case 2:
		return solver_frag
	}
	return solver_auto
}

@(test)
port__golden__overlay_matches_i_overlay :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, path, ok := read_golden(t, "testdata/overlay_int.txt")
	if !ok {
		return
	}
	rp := Replay {
		t    = t,
		path = path,
	}
	case_id := ""
	subj, clip: [][]i_float.Int_Point
	have_case := false
	b := strings.builder_make(context.temp_allocator)
	lines := strings.split_lines(text, context.temp_allocator)
	for line, i in lines {
		rp.line = i + 1
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		switch fields[0] {
		case "case":
			if len(fields) != 4 {
				expect_row(&rp, false, "bad case row")
				have_case = false
				continue
			}
			subj_tk := tokens_of(fields[2])
			subj = read_contours(&subj_tk)
			clip_tk := tokens_of(fields[3])
			clip = read_contours(&clip_tk)
			have_case = done(&subj_tk) && done(&clip_tk)
			case_id = fields[1]
			expect_row(&rp, have_case, "bad case inputs")
		case "overlay":
			if len(fields) != 7 || !have_case || fields[1] != case_id {
				expect_row(&rp, false, "overlay row without its case")
				continue
			}
			solver, s_ok := parse_index(fields[2], 4)
			clockwise, c_ok := parse_index(fields[3], 2)
			rule, r_ok := parse_index(fields[4], 7)
			fill, f_ok := parse_index(fields[5], 4)
			if !(s_ok && c_ok && r_ok && f_ok) {
				expect_row(&rp, false, "bad overlay row")
				continue
			}
			capacity := 0
			for c in subj {capacity += len(c)}
			for c in clip {capacity += len(c)}
			options := Int_Overlay_Options {
				output_direction = .Clockwise if clockwise == 1 else .Counter_Clockwise,
			}
			overlay := overlay_make_custom(capacity, options, solver_of(solver))
			for c in subj {
				overlay_add_path_iter(&overlay, c, .Subject)
			}
			for c in clip {
				overlay_add_path_iter(&overlay, c, .Clip)
			}
			result := overlay_overlay(&overlay, overlay_rules[rule], fill_rules[fill])
			strings.builder_reset(&b)
			write_shapes(&b, result[:])
			got := strings.to_string(b)
			expect_row(
				&rp,
				same_result(got, fields[6]),
				fmt.tprintf("%s solver %d rule %d fill %d: got %.200s", case_id, solver, rule, fill, got),
			)
			i_shape.int_shapes_destroy(&result)
			overlay_destroy(&overlay)
		case:
			expect_row(&rp, false, "unknown row")
		}
	}
	finish(&rp)
}

@(test)
port__golden__clip_path_matches_i_overlay :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, path, ok := read_golden(t, "testdata/clip_path.txt")
	if !ok {
		return
	}
	rp := Replay {
		t    = t,
		path = path,
	}
	case_id := ""
	shapes: i_shape.Int_Shapes
	have_case := false
	b := strings.builder_make(context.temp_allocator)
	lines := strings.split_lines(text, context.temp_allocator)
	for line, i in lines {
		rp.line = i + 1
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		switch fields[0] {
		case "case":
			if len(fields) != 3 {
				expect_row(&rp, false, "bad case row")
				have_case = false
				continue
			}
			tk := tokens_of(fields[2])
			shapes = read_int_shapes(&tk)
			have_case = done(&tk)
			case_id = fields[1]
			expect_row(&rp, have_case, "bad case inputs")
		case "clip":
			if len(fields) != 7 || !have_case || fields[1] != case_id {
				expect_row(&rp, false, "clip row without its case")
				continue
			}
			fill, f_ok := parse_index(fields[3], 4)
			clip_rule, c_ok := parse_index(fields[4], 4)
			tk := tokens_of(fields[5])
			clip_path := read_contour(&tk)
			if !(f_ok && c_ok && done(&tk)) {
				expect_row(&rp, false, "bad clip row")
				continue
			}
			result := int_clip_clip_path(shapes[:], clip_path, fill_rules[fill], clip_rules[clip_rule])
			strings.builder_reset(&b)
			write_contours(&b, result[:])
			got := strings.to_string(b)
			expect_row(
				&rp,
				same_result(got, fields[6]),
				fmt.tprintf("%s#%s fill %d clip rule %d: got %.200s", case_id, fields[2], fill, clip_rule, got),
			)
			destroy_paths(&result)
		case:
			expect_row(&rp, false, "unknown row")
		}
	}
	finish(&rp)
}

@(test)
port__golden__float_overlay_matches_i_overlay :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, path, ok := read_golden(t, "testdata/overlay_float.txt")
	if !ok {
		return
	}
	rp := Replay {
		t    = t,
		path = path,
	}
	case_id := ""
	subj: [][][2]f64
	clip: [][2]f64
	have_case := false
	b := strings.builder_make(context.temp_allocator)
	lines := strings.split_lines(text, context.temp_allocator)
	for line, i in lines {
		rp.line = i + 1
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		switch fields[0] {
		case "case":
			if len(fields) != 4 {
				expect_row(&rp, false, "bad case row")
				have_case = false
				continue
			}
			subj_tk := tokens_of(fields[2])
			subj = read_float_paths(&subj_tk)
			clip_tk := tokens_of(fields[3])
			clip = read_float_path(&clip_tk)
			have_case = done(&subj_tk) && done(&clip_tk)
			case_id = fields[1]
			expect_row(&rp, have_case, "bad case inputs")
		case "float":
			if len(fields) != 5 || !have_case || fields[1] != case_id {
				expect_row(&rp, false, "float row without its case")
				continue
			}
			rule, r_ok := parse_index(fields[2], 7)
			fill, f_ok := parse_index(fields[3], 4)
			if !(r_ok && f_ok) {
				expect_row(&rp, false, "bad float row")
				continue
			}
			result := single_float_overlay_overlay(subj, clip, overlay_rules[rule], fill_rules[fill])
			strings.builder_reset(&b)
			write_float_shapes(&b, result[:])
			got := strings.to_string(b)
			expect_row(
				&rp,
				same_result(got, fields[4]),
				fmt.tprintf("%s rule %d fill %d: got %.200s", case_id, rule, fill, got),
			)
			i_shape.shapes_destroy(&result)
		case:
			expect_row(&rp, false, "unknown row")
		}
	}
	finish(&rp)
}

destroy_paths :: proc(paths: ^i_shape.Int_Paths) {
	for path in paths {
		delete(path)
	}
	delete(paths^)
	paths^ = nil
}

// ---------------------------------------------------------------------------
// The integer overlay

overlay_of_subj :: proc(subj: [][]i_float.Int_Point) -> Overlay {
	capacity := 0
	for c in subj {
		capacity += len(c)
	}
	overlay := overlay_make(capacity)
	for c in subj {
		overlay_add_path_iter(&overlay, c, .Subject)
	}
	return overlay
}

// The area of a contour, a shape and a shape list.
contour_area :: proc(c_: []i_float.Int_Point) -> i64 {
	return i_shape.unsafe_area(c_) / 2
}

shapes_area :: proc(shapes: []i_shape.Int_Shape) -> i64 {
	s: i64 = 0
	for shape in shapes {
		for c in shape {
			s += i_shape.unsafe_area(c[:])
		}
	}
	return s / 2
}

// Runs `overlay_of_subj(subj)` with the subject rule.
subject_of :: proc(subj: [][]i_float.Int_Point, fill_rule: Fill_Rule) -> i_shape.Int_Shapes {
	overlay := overlay_of_subj(subj)
	defer overlay_destroy(&overlay)
	return overlay_overlay(&overlay, .Subject, fill_rule)
}

@(test)
port__core__overlay__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{0, 0}, {10, 0}, {10, 10}, {0, 10}}}

	result := subject_of(subj, .Even_Odd)
	defer i_shape.int_shapes_destroy(&result)

	if !testing.expect_value(t, len(result), 1) {return}
	shape := result[0]
	if !testing.expect_value(t, len(shape), 1) {return}
	testing.expect_value(t, len(shape[0]), 4)
	testing.expect_value(t, contour_area(shape[0][:]), 100)
}

@(test)
port__core__overlay__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{0, 0}, {5, 0}, {5, 10}, {0, 10}}, {{5, 0}, {10, 0}, {10, 10}, {5, 10}}}

	result := subject_of(subj, .Even_Odd)
	defer i_shape.int_shapes_destroy(&result)

	if !testing.expect_value(t, len(result), 1) {return}
	shape := result[0]
	if !testing.expect_value(t, len(shape), 1) {return}
	testing.expect_value(t, len(shape[0]), 4)
	testing.expect_value(t, contour_area(shape[0][:]), 100)
}

@(test)
port__core__overlay__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{1, 1}, {1, 3}, {3, 3}, {3, 1}}, {{0, 0}, {4, 0}, {4, 4}, {0, 4}}}

	result := subject_of(subj, .Even_Odd)
	defer i_shape.int_shapes_destroy(&result)

	if !testing.expect_value(t, len(result), 1) {return}
	shape := result[0]
	if !testing.expect_value(t, len(shape), 2) {return}
	testing.expect_value(t, len(shape[0]), 4)
	testing.expect_value(t, contour_area(shape[0][:]), 16)
	testing.expect_value(t, len(shape[1]), 4)
	testing.expect_value(t, contour_area(shape[1][:]), -4)
}

// One shape of one contour with `area`.
expect_one_contour_area :: proc(t: ^testing.T, result: i_shape.Int_Shapes, area: i64, loc := #caller_location) {
	if !testing.expect_value(t, len(result), 1, loc = loc) {return}
	shape := result[0]
	if !testing.expect_value(t, len(shape), 1, loc = loc) {return}
	testing.expect_value(t, contour_area(shape[0][:]), area, loc = loc)
}

@(test)
port__core__overlay__tests__test_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{0, 5}, {3, 5}, {3, 7}, {0, 7}}, {{0, 1}, {1, 1}, {1, 6}, {0, 6}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_contour_area(t, result, 10)
}

@(test)
port__core__overlay__tests__test_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point {
		{{5, 5}, {6, 5}, {6, 7}, {5, 7}},
		{{3, 1}, {6, 1}, {6, 6}, {3, 6}},
		{{6, 6}, {7, 6}, {7, 7}, {6, 7}},
	}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_contour_area(t, result, 17)
}

@(test)
port__core__overlay__tests__test_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{0, 1}, {4, 1}, {4, 3}, {0, 3}}, {{4, 0}, {6, 0}, {6, 4}, {4, 4}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_contour_area(t, result, 16)
}

@(test)
port__core__overlay__tests__test_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point {
		{{6, 0}, {7, 0}, {7, 6}, {6, 6}},
		{{3, 2}, {6, 2}, {6, 4}, {3, 4}},
		{{0, 0}, {6, 0}, {6, 3}, {0, 3}},
		{{1, 0}, {3, 0}, {3, 2}, {1, 2}},
	}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_contour_area(t, result, 27)
}

@(test)
port__core__overlay__tests__test_7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{5, 1}, {7, 1}, {7, 7}, {5, 7}}, {{5, 3}, {7, 3}, {7, 5}, {5, 5}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_contour_area(t, result, 12)
}

@(test)
port__core__overlay__tests__test_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{6, 4}, {7, 4}, {7, 5}, {6, 5}}, {{3, 4}, {7, 4}, {7, 5}, {3, 5}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_contour_area(t, result, 4)
}

@(test)
port__core__overlay__tests__test_9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{3, 0}, {6, 0}, {6, 1}, {3, 1}}, {{6, 6}, {7, 6}, {7, 7}, {6, 7}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	if !testing.expect_value(t, len(result), 2) {return}
	testing.expect_value(t, len(result[0]), 1)
	testing.expect_value(t, len(result[1]), 1)
	testing.expect_value(t, shapes_area(result[:]), 4)
}

// One shape of one contour, with `area` over the whole result.
expect_one_shape_area :: proc(t: ^testing.T, result: i_shape.Int_Shapes, area: i64, loc := #caller_location) {
	if !testing.expect_value(t, len(result), 1, loc = loc) {return}
	testing.expect_value(t, len(result[0]), 1, loc = loc)
	testing.expect_value(t, shapes_area(result[:]), area, loc = loc)
}

@(test)
port__core__overlay__tests__test_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{6, 0}, {7, 0}, {7, 6}, {6, 6}}, {{6, 3}, {7, 3}, {7, 5}, {6, 5}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_shape_area(t, result, 6)
}

@(test)
port__core__overlay__tests__test_11 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{3, 4}, {6, 4}, {6, 5}, {3, 5}}, {{0, 2}, {4, 2}, {4, 5}, {0, 5}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_shape_area(t, result, 14)
}

@(test)
port__core__overlay__tests__test_12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{2, 0}, {5, 0}, {5, 5}, {2, 5}}, {{0, 0}, {5, 0}, {5, 5}, {0, 5}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_shape_area(t, result, 25)
}

@(test)
port__core__overlay__tests__test_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{0, 0}, {5, 0}, {5, 5}, {0, 5}}, {{0, 0}, {5, 0}, {5, 5}, {0, 5}}}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_shape_area(t, result, 25)
}

@(test)
port__core__overlay__tests__test_14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point {
		{{0, 0}, {0, 2}, {2, 0}},
		{{0, 0}, {2, 0}, {0, -2}},
		{{0, 0}, {0, -2}, {-2, 0}},
		{{0, 0}, {-2, 0}, {0, 2}},
	}

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	expect_one_shape_area(t, result, 8)
}

@(test)
port__core__overlay__tests__test_empty_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj: [][]i_float.Int_Point

	result := subject_of(subj, .Non_Zero)
	defer i_shape.int_shapes_destroy(&result)

	testing.expect_value(t, len(result), 0)
}

// ---------------------------------------------------------------------------
// Clipping

clip_line :: proc(
	shape: Int_Shape_Resource,
	line: Int_Line,
	fill_rule: Fill_Rule,
	clip_rule: Clip_Rule,
) -> i_shape.Int_Paths {
	overlay := string_overlay_from_shape(shape)
	string_overlay_add_string_line(&overlay, line)
	return string_overlay_clip_string_lines(overlay, fill_rule, clip_rule)
}

@(test)
port__string__clip__tests__test_empty_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	path: []i_float.Int_Point
	result_0 := clip_line(path, {{0, 0}, {0, 0}}, .Non_Zero, Clip_Rule{invert = false, boundary_included = false})
	defer destroy_paths(&result_0)

	result_1 := clip_line(path, {{0, 0}, {10, 0}}, .Non_Zero, Clip_Rule{invert = true, boundary_included = false})
	defer destroy_paths(&result_1)

	testing.expect(t, len(result_0) == 0)
	testing.expect_value(t, len(result_1), 1)
}

@(test)
port__string__clip__tests__test_simple :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := []i_float.Int_Point{{-10, -10}, {-10, 10}, {10, 10}, {10, -10}}

	result_0 := clip_line(path, {{0, -15}, {0, 15}}, .Non_Zero, Clip_Rule{invert = false, boundary_included = false})
	defer destroy_paths(&result_0)

	result_1 := clip_line(path, {{0, -15}, {0, 15}}, .Non_Zero, Clip_Rule{invert = true, boundary_included = false})
	defer destroy_paths(&result_1)

	testing.expect_value(t, len(result_0), 1)
	testing.expect_value(t, len(result_1), 2)
}

@(test)
port__string__clip__tests__test_boundary :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := []i_float.Int_Point{{-10, -10}, {-10, 10}, {10, 10}, {10, -10}}

	result_0 := clip_line(
		path,
		{{-10, -15}, {-10, 15}},
		.Non_Zero,
		Clip_Rule{invert = false, boundary_included = false},
	)
	defer destroy_paths(&result_0)

	result_1 := clip_line(
		path,
		{{-10, -15}, {-10, 15}},
		.Non_Zero,
		Clip_Rule{invert = false, boundary_included = true},
	)
	defer destroy_paths(&result_1)

	testing.expect_value(t, len(result_0), 0)
	testing.expect_value(t, len(result_1), 1)
}

@(test)
port__string__clip__tests__test_complex :: proc(t: ^testing.T) {
	testkit.begin(t)
	rect := []i_float.Int_Point{{-10, -10}, {-10, 10}, {10, 10}, {10, -10}}

	path := []i_float.Int_Point {
		{-20, 10},
		{-20, 0},
		{0, 0},
		{0, 10},
		{5, 10},
		{20, -5},
		{5, -5},
		{0, -10},
		{-5, -5},
		{-15, -15},
	}

	result_0 := int_clip_clip_path(rect, path, .Non_Zero, Clip_Rule{invert = false, boundary_included = false})
	defer destroy_paths(&result_0)

	result_1 := int_clip_clip_path(rect, path, .Non_Zero, Clip_Rule{invert = false, boundary_included = true})
	defer destroy_paths(&result_1)

	testing.expect_value(t, len(result_0), 3)
	testing.expect_value(t, len(result_1), 2)
}

@(test)
port__string__clip__tests__test_tiny_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := []i_float.Int_Point{{-1, 0}, {1, 0}, {0, 1}}

	result_0 := clip_line(path, {{0, -1}, {0, 2}}, .Non_Zero, Clip_Rule{invert = false, boundary_included = false})
	defer destroy_paths(&result_0)

	result_1 := clip_line(path, {{0, -1}, {0, 2}}, .Non_Zero, Clip_Rule{invert = true, boundary_included = false})
	defer destroy_paths(&result_1)

	testing.expect_value(t, len(result_0), 1)
	testing.expect_value(t, len(result_1), 2)
}

@(test)
port__string__clip__tests__test_shared_vertices_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := []i_float.Int_Point{{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}

	result_0 := clip_line(path, {{-1, -1}, {1, -1}}, .Non_Zero, Clip_Rule{invert = false, boundary_included = false})
	defer destroy_paths(&result_0)

	result_1 := clip_line(path, {{-1, -1}, {1, -1}}, .Non_Zero, Clip_Rule{invert = false, boundary_included = true})
	defer destroy_paths(&result_1)

	testing.expect_value(t, len(result_0), 0)
	testing.expect_value(t, len(result_1), 1)
}

@(test)
port__string__clip__tests__test_shared_vertices_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	contour := []i_float.Int_Point{{-2, -2}, {2, -2}, {3, 0}, {-3, 0}}

	path := []i_float.Int_Point{{-4, 1}, {-2, -2}, {2, -2}, {4, 1}}

	result_0 := int_clip_clip_path(contour, path, .Non_Zero, Clip_Rule{invert = false, boundary_included = false})
	defer destroy_paths(&result_0)

	result_1 := int_clip_clip_path(contour, path, .Non_Zero, Clip_Rule{invert = false, boundary_included = true})
	defer destroy_paths(&result_1)

	testing.expect_value(t, len(result_0), 0)
	testing.expect_value(t, len(result_1), 1)
}

@(test)
port__string__clip__tests__test_sliding_intersection :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := []i_float.Int_Point{{0, 0}, {2, 0}, {2, 2}, {1, 0}, {0, 2}}

	result_0 := clip_line(path, {{-3, 2}, {3, 2}}, .Non_Zero, Clip_Rule{invert = false, boundary_included = false})
	defer destroy_paths(&result_0)

	result_1 := clip_line(path, {{-3, 2}, {3, 2}}, .Non_Zero, Clip_Rule{invert = false, boundary_included = false})
	defer destroy_paths(&result_1)

	testing.expect_value(t, len(result_0), 0)
	testing.expect_value(t, len(result_1), 0)
}
