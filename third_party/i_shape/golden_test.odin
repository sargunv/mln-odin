#+test
#+private file
package mln_third_party_i_shape

// Replays the inputs of testdata/simplify.txt, testdata/area.txt and
// testdata/to_float.txt through this package and compares every result with the
// oracle's, exactly (testdata/README.md). Tests of small shapes follow.

import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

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

// `<n> <x> <y>...`. Returns memory from `allocator`.
read_contour :: proc(tk: ^Tokens, allocator := context.allocator) -> Int_Contour {
	n := next_count(tk)
	c := make(Int_Contour, 0, n, allocator)
	for _ in 0 ..< n {
		x := next_i32(tk)
		y := next_i32(tk)
		append(&c, i_float.Int_Point{x, y})
	}
	return c
}

// `<m> <contour>...`. Returns memory from `allocator`.
read_shape :: proc(tk: ^Tokens, allocator := context.allocator) -> Int_Shape {
	m := next_count(tk)
	s := make(Int_Shape, 0, m, allocator)
	for _ in 0 ..< m {
		append(&s, read_contour(tk, allocator))
	}
	return s
}

// `<k> <shape>...`. Returns memory from `allocator`.
read_shapes :: proc(tk: ^Tokens, allocator := context.allocator) -> Int_Shapes {
	k := next_count(tk)
	s := make(Int_Shapes, 0, k, allocator)
	for _ in 0 ..< k {
		append(&s, read_shape(tk, allocator))
	}
	return s
}

read_path :: proc(tk: ^Tokens, allocator := context.allocator) -> Path {
	n := next_count(tk)
	p := make(Path, 0, n, allocator)
	for _ in 0 ..< n {
		x := next_f64(tk)
		y := next_f64(tk)
		append(&p, [2]f64{x, y})
	}
	return p
}

read_float_shape :: proc(tk: ^Tokens, allocator := context.allocator) -> Shape {
	m := next_count(tk)
	s := make(Shape, 0, m, allocator)
	for _ in 0 ..< m {
		append(&s, read_path(tk, allocator))
	}
	return s
}

read_float_shapes :: proc(tk: ^Tokens, allocator := context.allocator) -> Shapes {
	k := next_count(tk)
	s := make(Shapes, 0, k, allocator)
	for _ in 0 ..< k {
		append(&s, read_float_shape(tk, allocator))
	}
	return s
}

// Whether the field holds exactly one token sequence, all consumed.
done :: proc(tk: ^Tokens) -> bool {
	return !tk.bad && tk.next == len(tk.items)
}

contour_equal :: proc(a, b: []i_float.Int_Point) -> bool {
	if len(a) != len(b) {
		return false
	}
	for p, i in a {
		if p != b[i] {
			return false
		}
	}
	return true
}

shape_equal :: proc(a, b: []Int_Contour) -> bool {
	if len(a) != len(b) {
		return false
	}
	for c, i in a {
		if !contour_equal(c[:], b[i][:]) {
			return false
		}
	}
	return true
}

shapes_equal :: proc(a, b: []Int_Shape) -> bool {
	if len(a) != len(b) {
		return false
	}
	for s, i in a {
		if !shape_equal(s[:], b[i][:]) {
			return false
		}
	}
	return true
}

same_bits :: proc(a, b: f64) -> bool {
	return transmute(u64)a == transmute(u64)b
}

path_same_bits :: proc(a, b: [][2]f64) -> bool {
	if len(a) != len(b) {
		return false
	}
	for p, i in a {
		if !same_bits(p[0], b[i][0]) || !same_bits(p[1], b[i][1]) {
			return false
		}
	}
	return true
}

float_shape_same_bits :: proc(a, b: []Contour) -> bool {
	if len(a) != len(b) {
		return false
	}
	for c, i in a {
		if !path_same_bits(c[:], b[i][:]) {
			return false
		}
	}
	return true
}

float_shapes_same_bits :: proc(a, b: []Shape) -> bool {
	if len(a) != len(b) {
		return false
	}
	for s, i in a {
		if !float_shape_same_bits(s[:], b[i][:]) {
			return false
		}
	}
	return true
}

// Mismatch bookkeeping of one replay.
Replay :: struct {
	t:          ^testing.T,
	path:       string,
	line_no:    int,
	row:        string,
	checked:    int,
	mismatches: int,
}

// Records one comparison of the current row.
expect_row :: proc(rp: ^Replay, ok: bool, what: string) {
	rp.checked += 1
	if ok {
		return
	}
	rp.mismatches += 1
	if rp.mismatches <= MAX_REPORTED {
		testing.expectf(rp.t, false, "%s:%d: %s differs from i_shape: %.200s", rp.path, rp.line_no, what, rp.row)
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

parse_flag :: proc(field: string) -> (v: bool, ok: bool) {
	switch field {
	case "1":
		return true, true
	case "0":
		return false, true
	}
	return false, false
}

// Whether the row has `count` fields; records a mismatch when not.
has_fields :: proc(rp: ^Replay, fields: []string, count: int) -> bool {
	if len(fields) != count {
		expect_row(rp, false, "row shape")
		return false
	}
	return true
}

replay_contour :: proc(rp: ^Replay, fields: []string) {
	tk := tokens_of(fields[1])
	input := read_contour(&tk)
	defer delete(input)
	expect_row(rp, done(&tk), "input")
	is_simple, ok_simple := parse_flag(fields[2])
	changed, ok_changed := parse_flag(fields[4])
	expect_row(rp, ok_simple && ok_changed, "flags")

	expect_row(rp, int_contour_is_simple(input[:]) == is_simple, "is_simple")

	got := testkit.maybe(int_contour_simplified(input[:]))
	if fields[3] == "-" {
		expect_row(rp, got == nil, "simplified (None)")
	} else {
		want_tk := tokens_of(fields[3])
		want := read_contour(&want_tk)
		defer delete(want)
		expect_row(rp, done(&want_tk), "expected simplified")
		g, some := got.?
		expect_row(rp, some && contour_equal(g[:], want[:]), "simplified")
	}
	if g, ok := got.?; ok {
		delete(g)
	}

	after := slice.clone_to_dynamic(input[:])
	defer delete(after)
	expect_row(rp, int_contour_simplify_contour(&after) == changed, "simplify_contour result")
	after_tk := tokens_of(fields[5])
	want_after := read_contour(&after_tk)
	defer delete(want_after)
	expect_row(rp, done(&after_tk), "expected contour after simplify_contour")
	expect_row(rp, contour_equal(after[:], want_after[:]), "contour after simplify_contour")
}

replay_shape :: proc(rp: ^Replay, fields: []string) {
	tk := tokens_of(fields[1])
	input := read_shape(&tk)
	defer int_shape_destroy(&input)
	expect_row(rp, done(&tk), "input")
	is_simple, ok_simple := parse_flag(fields[2])
	changed, ok_changed := parse_flag(fields[4])
	expect_row(rp, ok_simple && ok_changed, "flags")

	expect_row(rp, int_shape_is_simple(input[:]) == is_simple, "is_simple")

	got := testkit.maybe(int_shape_simplified(input[:]))
	if fields[3] == "-" {
		expect_row(rp, got == nil, "simplified (None)")
	} else {
		want_tk := tokens_of(fields[3])
		want := read_shape(&want_tk)
		defer int_shape_destroy(&want)
		expect_row(rp, done(&want_tk), "expected simplified")
		g, some := got.?
		expect_row(rp, some && shape_equal(g[:], want[:]), "simplified")
	}
	if g, ok := got.?; ok {
		int_shape_destroy(&g)
	}

	after := int_shape_clone(input[:])
	defer int_shape_destroy(&after)
	expect_row(rp, int_shape_simplify_contour(&after) == changed, "simplify_contour result")
	after_tk := tokens_of(fields[5])
	want_after := read_shape(&after_tk)
	defer int_shape_destroy(&want_after)
	expect_row(rp, done(&after_tk), "expected shape after simplify_contour")
	expect_row(rp, shape_equal(after[:], want_after[:]), "shape after simplify_contour")
}

replay_shapes :: proc(rp: ^Replay, fields: []string) {
	tk := tokens_of(fields[1])
	input := read_shapes(&tk)
	defer int_shapes_destroy(&input)
	expect_row(rp, done(&tk), "input")
	is_simple, ok_simple := parse_flag(fields[2])
	changed, ok_changed := parse_flag(fields[4])
	expect_row(rp, ok_simple && ok_changed, "flags")

	expect_row(rp, int_shapes_is_simple(input[:]) == is_simple, "is_simple")

	got := int_shapes_simplified(input[:])
	defer int_shapes_destroy(&got)
	want_tk := tokens_of(fields[3])
	want := read_shapes(&want_tk)
	defer int_shapes_destroy(&want)
	expect_row(rp, done(&want_tk), "expected simplified")
	expect_row(rp, shapes_equal(got[:], want[:]), "simplified")

	after := make(Int_Shapes, 0, len(input))
	defer int_shapes_destroy(&after)
	for shape in input {
		append(&after, int_shape_clone(shape[:]))
	}
	expect_row(rp, int_shapes_simplify_contour(&after) == changed, "simplify_contour result")
	after_tk := tokens_of(fields[5])
	want_after := read_shapes(&after_tk)
	defer int_shapes_destroy(&want_after)
	expect_row(rp, done(&after_tk), "expected shapes after simplify_contour")
	expect_row(rp, shapes_equal(after[:], want_after[:]), "shapes after simplify_contour")
}

replay_reuse :: proc(rp: ^Replay, simplifier: ^Contour_Simplifier, fields: []string) {
	tk := tokens_of(fields[1])
	input := read_contour(&tk)
	defer delete(input)
	expect_row(rp, done(&tk), "input")

	got := testkit.maybe(contour_simplifier_simplify_contour(simplifier, input[:]))
	if fields[2] == "-" {
		expect_row(rp, got == nil, "simplify_contour (None)")
	} else {
		want_tk := tokens_of(fields[2])
		want := read_contour(&want_tk)
		defer delete(want)
		expect_row(rp, done(&want_tk), "expected simplify_contour")
		g, some := got.?
		expect_row(rp, some && contour_equal(g[:], want[:]), "simplify_contour")
	}
	if g, ok := got.?; ok {
		delete(g)
	}
}

@(test)
port__golden__simplify_matches_i_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, path, ok := read_golden(t, "testdata/simplify.txt")
	if !ok {
		return
	}
	rp := Replay {
		t    = t,
		path = path,
	}
	simplifier := contour_simplifier_default()
	defer contour_simplifier_destroy(&simplifier)
	for line in strings.split_lines_iterator(&text) {
		rp.line_no += 1
		rp.row = line
		if line == "" || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		switch fields[0] {
		case "contour":
			if has_fields(&rp, fields, 6) {
				replay_contour(&rp, fields)
			}
		case "shape":
			if has_fields(&rp, fields, 6) {
				replay_shape(&rp, fields)
			}
		case "shapes":
			if has_fields(&rp, fields, 6) {
				replay_shapes(&rp, fields)
			}
		case "reuse":
			if has_fields(&rp, fields, 3) {
				replay_reuse(&rp, &simplifier, fields)
			}
		case:
			expect_row(&rp, false, "row kind")
		}
	}
	finish(&rp)
}

@(test)
port__golden__area_matches_i_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, path, ok := read_golden(t, "testdata/area.txt")
	if !ok {
		return
	}
	rp := Replay {
		t    = t,
		path = path,
	}
	for line in strings.split_lines_iterator(&text) {
		rp.line_no += 1
		rp.row = line
		if line == "" || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		if !has_fields(&rp, fields, 3) {
			continue
		}
		if fields[0] != "area" {
			expect_row(&rp, false, "row kind")
			continue
		}
		tk := tokens_of(fields[1])
		input := read_contour(&tk, context.temp_allocator)
		want_tk := tokens_of(fields[2])
		want := next_i64(&want_tk)
		expect_row(&rp, done(&tk) && done(&want_tk) && len(input) > 0, "row")
		if len(input) > 0 {
			expect_row(&rp, unsafe_area(input[:]) == want, "unsafe_area")
		}
	}
	finish(&rp)
}

@(test)
port__golden__to_float_matches_i_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, path, ok := read_golden(t, "testdata/to_float.txt")
	if !ok {
		return
	}
	rp := Replay {
		t    = t,
		path = path,
	}
	adapter: i_float.Float_Point_Adapter
	have_adapter := false
	for line in strings.split_lines_iterator(&text) {
		rp.line_no += 1
		rp.row = line
		if line == "" || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		switch fields[0] {
		case "adapter":
			if len(fields) != 6 {
				expect_row(&rp, false, "row shape")
				have_adapter = false
				continue
			}
			tk := tokens_of(strings.join(fields[2:], " ", context.temp_allocator))
			rect := i_float.Float_Rect {
				min_x = next_f64(&tk),
				max_x = next_f64(&tk),
				min_y = next_f64(&tk),
				max_y = next_f64(&tk),
			}
			expect_row(&rp, done(&tk), "rect")
			adapter = i_float.float_point_adapter_make_conservative(rect)
			have_adapter = done(&tk)
		case "path":
			if len(fields) != 3 || !have_adapter {
				expect_row(&rp, false, "row shape")
				continue
			}
			tk := tokens_of(fields[1])
			input := read_contour(&tk)
			defer delete(input)
			want_tk := tokens_of(fields[2])
			want := read_path(&want_tk)
			defer delete(want)
			expect_row(&rp, done(&tk) && done(&want_tk), "row")
			got := int_path_to_float(input[:], &adapter)
			defer delete(got)
			expect_row(&rp, path_same_bits(got[:], want[:]), "path to_float")
		case "shape":
			if len(fields) != 3 || !have_adapter {
				expect_row(&rp, false, "row shape")
				continue
			}
			tk := tokens_of(fields[1])
			input := read_shape(&tk)
			defer int_shape_destroy(&input)
			want_tk := tokens_of(fields[2])
			want := read_float_shape(&want_tk)
			defer shape_destroy(&want)
			expect_row(&rp, done(&tk) && done(&want_tk), "row")
			got := int_shape_to_float(input[:], &adapter)
			defer shape_destroy(&got)
			expect_row(&rp, float_shape_same_bits(got[:], want[:]), "shape to_float")
		case "shapes":
			if len(fields) != 3 || !have_adapter {
				expect_row(&rp, false, "row shape")
				continue
			}
			tk := tokens_of(fields[1])
			input := read_shapes(&tk)
			defer int_shapes_destroy(&input)
			want_tk := tokens_of(fields[2])
			want := read_float_shapes(&want_tk)
			defer shapes_destroy(&want)
			expect_row(&rp, done(&tk) && done(&want_tk), "row")
			got := int_shapes_to_float(input[:], &adapter)
			defer shapes_destroy(&got)
			expect_row(&rp, float_shapes_same_bits(got[:], want[:]), "shapes to_float")
		case:
			expect_row(&rp, false, "row kind")
		}
	}
	finish(&rp)
}

// Builds an `Int_Contour` from `[x, y]` pairs. Returns memory from `context.allocator`.
int_path :: proc(points: [][2]i32) -> Int_Contour {
	c := make(Int_Contour, 0, len(points))
	for p in points {
		append(&c, i_float.Int_Point{p[0], p[1]})
	}
	return c
}

int_shape :: proc(contours: [][][2]i32) -> Int_Shape {
	s := make(Int_Shape, 0, len(contours))
	for c in contours {
		append(&s, int_path(c))
	}
	return s
}

int_shapes :: proc(shapes: [][][][2]i32) -> Int_Shapes {
	s := make(Int_Shapes, 0, len(shapes))
	for shape in shapes {
		append(&s, int_shape(shape))
	}
	return s
}

@(test)
port__int__path__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	contour := int_path(
		{
			{-314572800, 209715200},
			{-314572800, -209715200},
			{-209715200, -314572800},
			{209715200, -314572800},
			{314572800, -209715200},
			{314572800, 209715200},
			{209715200, 314572800},
			{-209715200, 314572800},
		},
	)
	defer delete(contour)

	area: i64 = unsafe_area(contour[:])
	abs_area := int(u64(abs(area)) >> 1)
	testing.expect(t, area > 0)
	testing.expect(t, abs_area > 1)
}

@(test)
port__int__area__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	square := int_path({{-1, -1}, {1, -1}, {1, 1}, {-1, 1}})
	defer delete(square)

	area := unsafe_area(square[:])
	testing.expect_value(t, area, i64(8))
}

@(test)
port__path_test__tests__test_no_degenerates :: proc(t: ^testing.T) {
	testkit.begin(t)
	origin := int_path({{0, 0}, {0, 1}, {1, 1}, {1, 0}})
	defer delete(origin)

	path, ok := int_contour_simplified(origin[:])
	defer delete(path)

	testing.expect(t, ok)
	testing.expectf(t, contour_equal(path[:], origin[:]), "The path and origin are not equal!")
}

@(test)
port__path_test__tests__test_degenerates :: proc(t: ^testing.T) {
	testkit.begin(t)
	origin := int_path({{0, 0}, {0, 1024}, {1024, 1024}, {1024, 0}})
	defer delete(origin)

	incorrect := int_path({{0, 0}, {0, 1024}, {0, 1024}, {512, 1024}, {1024, 1024}, {1024, 1024}, {1024, 0}})
	defer delete(incorrect)

	path, ok := int_contour_simplified(incorrect[:])
	defer delete(path)

	testing.expect(t, ok)
	testing.expectf(t, contour_equal(path[:], origin[:]), "The path and origin are not equal!")
}

@(test)
port__path_test__tests__test_degenerates_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	incorrect := int_path({{0, 0}, {0, 512}, {0, 1}})
	defer delete(incorrect)

	path := testkit.maybe(int_contour_simplified(incorrect[:]))
	if p, some := path.?; some {
		delete(p)
	}

	testing.expect(t, path == nil)
}

@(test)
port__path_test__tests__test_degenerates_shape_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	shape := int_shape(
		{
			{{-10, -10}, {-10, 10}, {10, 10}, {-10, 10}, {-10, -10}, {10, -10}},
			{{-5, -5}, {5, -5}, {5, 5}, {-5, 5}},
			{{-5, -5}, {5, -5}, {5, 5}, {-5, 5}},
		},
	)
	defer int_shape_destroy(&shape)

	simple := testkit.maybe(int_shape_simplified(shape[:]))
	if s, some := simple.?; some {
		int_shape_destroy(&s)
	}
	testing.expect(t, simple == nil)
}

@(test)
port__path_test__tests__test_degenerates_shape_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	shape := int_shape({{{-10, -10}, {-10, 10}, {10, 10}, {10, -10}}, {{-5, -5}, {5, -5}, {5, 5}, {-5, 5}}})
	defer int_shape_destroy(&shape)

	simple, ok := int_shape_simplified(shape[:])
	defer int_shape_destroy(&simple)
	testing.expect(t, ok)
	testing.expect_value(t, len(simple), 2)
}

@(test)
port__path_test__tests__test_degenerates_shape_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	shape := int_shape({{{-10, -10}, {-10, 10}, {10, 10}, {10, -10}}, {{-5, -5}, {5, -5}, {-5, -5}}})
	defer int_shape_destroy(&shape)

	simple, ok := int_shape_simplified(shape[:])
	defer int_shape_destroy(&simple)

	testing.expect(t, ok)
	testing.expect_value(t, len(simple), 1)
}

@(test)
port__path_test__tests__test_degenerates_shapes_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	shapes := int_shapes(
		{
			{
				{{-10, -10}, {-10, 10}, {10, 10}, {-10, 10}, {-10, -10}, {10, -10}},
				{{-5, -5}, {5, -5}, {5, 5}, {-5, 5}},
				{{-5, -5}, {5, -5}, {5, 5}, {-5, 5}},
			},
			{{{-10, -10}, {-10, 10}, {10, 10}, {10, -10}}},
		},
	)
	defer int_shapes_destroy(&shapes)

	simple := int_shapes_simplified(shapes[:])
	defer int_shapes_destroy(&simple)
	testing.expect_value(t, len(simple), 1)
}

@(test)
port__path_test__tests__test_degenerates_shapes_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	shapes := int_shapes(
		{
			{
				{{-10, -10}, {-10, 10}, {10, 10}, {-10, 10}, {-10, -10}, {10, -10}},
				{{-5, -5}, {5, -5}, {5, 5}, {-5, 5}},
				{{-5, -5}, {5, -5}, {5, 5}, {-5, 5}},
			},
			{
				{{-10, -10}, {-10, 10}, {10, 10}, {-10, 10}, {-10, -10}, {10, -10}},
				{{-5, -5}, {5, -5}, {5, 5}, {-5, 5}},
				{{-5, -5}, {5, -5}, {5, 5}, {-5, 5}},
			},
		},
	)
	defer int_shapes_destroy(&shapes)

	simple := int_shapes_simplified(shapes[:])
	defer int_shapes_destroy(&simple)
	testing.expect(t, len(simple) == 0)
}

@(test)
port__path_test__tests__test_area_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := int_path({{0, 0}, {0, 1}, {1, 1}, {1, 0}})
	defer delete(path)

	area_1 := unsafe_area(path[:])
	slice.reverse(path[:])

	area_2 := unsafe_area(path[:])

	testing.expect_value(t, area_1, i64(-2))
	testing.expect_value(t, area_2, i64(2))
}

// The in-place procs drop what they remove: a shape whose holes collapse, a
// shape list whose shapes collapse among empty ones, and a contour that
// collapses, all freed without leaks under the test allocator.
@(test)
port__int__simple__simplify_contour_frees_removed_contours :: proc(t: ^testing.T) {
	testkit.begin(t)
	shape := int_shape({{{0, 0}, {4, 0}, {4, 4}, {0, 4}}, {{1, 1}, {2, 1}, {3, 1}}, {{1, 1}, {2, 1}, {2, 2}}, {}})
	defer int_shape_destroy(&shape)
	testing.expect(t, int_shape_simplify_contour(&shape))
	testing.expect_value(t, len(shape), 2)

	shapes := int_shapes(
		{{}, {{{0, 0}, {1, 0}, {2, 0}}}, {{{0, 0}, {4, 0}, {4, 4}, {4, 4}, {0, 4}}, {{1, 1}, {1, 1}}}},
	)
	defer int_shapes_destroy(&shapes)
	testing.expect(t, int_shapes_simplify_contour(&shapes))
	testing.expect_value(t, len(shapes), 1)
	testing.expect_value(t, len(shapes[0]), 1)
	testing.expect_value(t, len(shapes[0][0]), 4)

	contour := int_path({{0, 0}, {1, 1}, {2, 2}, {0, 0}})
	defer delete(contour)
	testing.expect(t, int_contour_simplify_contour(&contour))
	testing.expect_value(t, len(contour), 0)
}
