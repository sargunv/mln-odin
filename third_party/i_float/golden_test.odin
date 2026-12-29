#+test
#+private file
package mln_third_party_i_float

// Replays the inputs of testdata/adapter.txt and testdata/int.txt through this
// package and compares every result with the oracle's, bit for bit
// (testdata/README.md).

import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// One golden row: its tab-separated fields and a cursor over them.
Row :: struct {
	fields: []string,
	next:   int,
	bad:    bool,
}

next_field :: proc(r: ^Row) -> string {
	if r.next >= len(r.fields) {
		r.bad = true
		return ""
	}
	field := r.fields[r.next]
	r.next += 1
	return field
}

next_i64 :: proc(r: ^Row) -> i64 {
	v, ok := strconv.parse_i64_of_base(next_field(r), 10)
	if !ok {
		r.bad = true
	}
	return v
}

next_u64 :: proc(r: ^Row) -> u64 {
	v, ok := strconv.parse_u64_of_base(next_field(r), 10)
	if !ok {
		r.bad = true
	}
	return v
}

next_i32 :: proc(r: ^Row) -> i32 {
	v := next_i64(r)
	if i64(i32(v)) != v {
		r.bad = true
	}
	return i32(v)
}

next_bool :: proc(r: ^Row) -> bool {
	switch next_field(r) {
	case "1":
		return true
	case "0":
		return false
	}
	r.bad = true
	return false
}

// An f64 written as the 16 hex digits of its bits.
next_f64 :: proc(r: ^Row) -> f64 {
	field := next_field(r)
	bits, ok := strconv.parse_u64_of_base(field, 16)
	if !ok || len(field) != 16 {
		r.bad = true
	}
	return transmute(f64)bits
}

// An optional integer: `-` when the oracle's method would panic.
next_maybe_i64 :: proc(r: ^Row) -> (v: i64, ok: bool) {
	if r.next < len(r.fields) && r.fields[r.next] == "-" {
		r.next += 1
		return 0, false
	}
	return next_i64(r), true
}

next_point :: proc(r: ^Row) -> Int_Point {
	x := next_i32(r)
	y := next_i32(r)
	return Int_Point{x, y}
}

same_bits :: proc(a, b: f64) -> bool {
	return transmute(u64)a == transmute(u64)b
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
		testing.expectf(rp.t, false, "%s:%d: %s differs from i_float: %s", rp.path, rp.line_no, what, rp.row)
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

// Compares an adapter with the fields of an `iter` or `rect` row: `invalid` is
// the zero adapter.
expect_adapter :: proc(rp: ^Replay, row: ^Row, a: ^Float_Point_Adapter) -> (valid: bool) {
	switch next_field(row) {
	case "invalid":
		expect_row(rp, a^ == Float_Point_Adapter{}, "zero adapter for invalid input")
		return false
	case "ok":
		dir := next_f64(row)
		inv := next_f64(row)
		offset := [2]f64{next_f64(row), next_f64(row)}
		rect := Float_Rect{next_f64(row), next_f64(row), next_f64(row), next_f64(row)}
		if row.bad {
			return false
		}
		expect_row(rp, same_bits(a.dir_scale, dir), "dir_scale")
		expect_row(rp, same_bits(a.inv_scale, inv), "inv_scale")
		got_offset := a.offset
		expect_row(rp, same_bits(got_offset[0], offset[0]) && same_bits(got_offset[1], offset[1]), "offset")
		got_rect := &a.rect
		expect_row(
			rp,
			same_bits(got_rect.min_x, rect.min_x) &&
			same_bits(got_rect.max_x, rect.max_x) &&
			same_bits(got_rect.min_y, rect.min_y) &&
			same_bits(got_rect.max_y, rect.max_y),
			"rect",
		)
		return true
	}
	row.bad = true
	return false
}

@(test)
port__golden__adapter_matches_i_float :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, path, ok := read_golden(t, "testdata/adapter.txt")
	if !ok {
		return
	}
	rp := Replay {
		t    = t,
		path = path,
	}
	points := make([dynamic][2]f64, context.temp_allocator)
	adapter: Float_Point_Adapter
	have_adapter := false
	for line in strings.split_lines_iterator(&text) {
		rp.line_no += 1
		rp.row = line
		if line == "" || line[0] == '#' {
			continue
		}
		row := Row {
			fields = strings.split(line, "\t", context.temp_allocator),
			next   = 1,
		}
		switch row.fields[0] {
		case "cloud":
			_ = next_field(&row) // the set's name
			clear(&points)
			have_adapter = false
		case "point":
			p := [2]f64{next_f64(&row), next_f64(&row)}
			append(&points, p)
		case "iter":
			label := next_field(&row)
			if label == "conservative" {
				adapter = float_point_adapter_with_iter_conservative(points[:])
			} else {
				bits, bits_ok := strconv.parse_u64_of_base(label, 10)
				if !bits_ok {
					row.bad = true
					break
				}
				adapter = float_point_adapter_with_iter_and_coordinate_bits(points[:], u32(bits))
			}
			have_adapter = expect_adapter(&rp, &row, &adapter)
		case "rect":
			bits := next_u64(&row)
			rect := Float_Rect{next_f64(&row), next_f64(&row), next_f64(&row), next_f64(&row)}
			if row.bad {
				break
			}
			adapter = float_point_adapter_with_coordinate_bits(rect, u32(bits))
			have_adapter = expect_adapter(&rp, &row, &adapter)
		case "convert":
			p := [2]f64{next_f64(&row), next_f64(&row)}
			want_int := next_point(&row)
			want_float := [2]f64{next_f64(&row), next_f64(&row)}
			if row.bad || !have_adapter {
				row.bad = true
				break
			}
			got_int := float_point_adapter_float_to_int(&adapter, p)
			expect_row(&rp, got_int == want_int, "float_to_int")
			got_float := float_point_adapter_int_to_float(&adapter, want_int)
			expect_row(
				&rp,
				same_bits(got_float[0], want_float[0]) && same_bits(got_float[1], want_float[1]),
				"int_to_float",
			)
		case "sqr":
			value := next_f64(&row)
			want := next_i64(&row)
			if row.bad || !have_adapter {
				row.bad = true
				break
			}
			expect_row(&rp, float_point_adapter_round_sqr_len_to_int(&adapter, value) == want, "round_sqr_len_to_int")
		case:
			row.bad = true
		}
		if row.bad || row.next != len(row.fields) {
			testing.expectf(t, false, "%s:%d: malformed row: %s", path, rp.line_no, line)
			return
		}
	}
	finish(&rp)
}

// The kinds of testdata/int.txt rows.
Int_Kind :: enum {
	Point,
	Vector,
	Tri,
	Contain,
	Rect,
	Mul,
	Add,
	Sub,
	Cmp,
	Div,
	I32,
	I64,
	U64,
	F64,
}

@(rodata)
int_kind_names := [Int_Kind]string {
	.Point   = "point",
	.Vector  = "vector",
	.Tri     = "tri",
	.Contain = "contain",
	.Rect    = "rect",
	.Mul     = "mul",
	.Add     = "add",
	.Sub     = "sub",
	.Cmp     = "cmp",
	.Div     = "div",
	.I32     = "i32",
	.I64     = "i64",
	.U64     = "u64",
	.F64     = "f64",
}

ordering_of :: proc(v: i64) -> slice.Ordering {
	return .Less if v < 0 else .Greater if v > 0 else .Equal
}

// Replays the rows of testdata/int.txt whose kind is in `kinds`.
replay_int :: proc(t: ^testing.T, kinds: bit_set[Int_Kind]) {
	text, path, ok := read_golden(t, "testdata/int.txt")
	if !ok {
		return
	}
	rp := Replay {
		t    = t,
		path = path,
	}
	b := strings.builder_make(context.temp_allocator)
	for line in strings.split_lines_iterator(&text) {
		rp.line_no += 1
		rp.row = line
		if line == "" || line[0] == '#' {
			continue
		}
		row := Row {
			fields = strings.split(line, "\t", context.temp_allocator),
			next   = 1,
		}
		kind: Int_Kind
		found := false
		for name, k in int_kind_names {
			if name == row.fields[0] {
				kind = k
				found = true
			}
		}
		if !found {
			testing.expectf(t, false, "%s:%d: malformed row: %s", path, rp.line_no, line)
			return
		}
		if kind not_in kinds {
			continue
		}
		switch kind {
		case .Point:
			a := next_point(&row)
			bp := next_point(&row)
			cross := next_i64(&row)
			dot := next_i64(&row)
			sqr_length := next_u64(&row)
			sqr_distance := next_u64(&row)
			order := next_i64(&row)
			sub := Int_Vector{next_i64(&row), next_i64(&row)}
			add := next_point(&row)
			safe := next_bool(&row)
			display := next_field(&row)
			if row.bad {
				break
			}
			expect_row(&rp, int_point_cross_product(a, bp) == cross, "cross_product")
			expect_row(&rp, int_point_dot_product(a, bp) == dot, "dot_product")
			expect_row(&rp, int_point_sqr_length(a) == sqr_length, "sqr_length")
			expect_row(&rp, int_point_sqr_distance(a, bp) == sqr_distance, "sqr_distance")
			expect_row(&rp, int_point_cmp(a, bp) == ordering_of(order), "cmp")
			expect_row(&rp, int_point_sub(a, bp) == sub, "sub")
			expect_row(&rp, int_point_add(a, bp) == add, "add")
			expect_row(&rp, int_point_is_in_safe_range(a) == safe, "is_in_safe_range")
			strings.builder_reset(&b)
			int_point_format(&b, a)
			expect_row(&rp, strings.to_string(b) == display, "Display")
		case .Vector:
			v := Int_Vector{next_i64(&row), next_i64(&row)}
			w := Int_Vector{next_i64(&row), next_i64(&row)}
			cross := next_i64(&row)
			dot := next_i64(&row)
			sqr_length := next_u64(&row)
			display := next_field(&row)
			if row.bad {
				break
			}
			expect_row(&rp, Int_Vector{v.x, v.y} == v, "new")
			expect_row(&rp, int_vector_cross_product(v, w) == cross, "cross_product")
			expect_row(&rp, int_vector_dot_product(v, w) == dot, "dot_product")
			expect_row(&rp, int_vector_sqr_length(v) == sqr_length, "sqr_length")
			strings.builder_reset(&b)
			int_vector_format(&b, v)
			expect_row(&rp, strings.to_string(b) == display, "Display")
		case .Tri:
			p0 := next_point(&row)
			p1 := next_point(&row)
			p2 := next_point(&row)
			area_two := next_i64(&row)
			is_clockwise := next_bool(&row)
			is_cw_or_line := next_bool(&row)
			is_not_line := next_bool(&row)
			is_line := next_bool(&row)
			clock_direction := next_i64(&row)
			clock_order := next_i64(&row)
			if row.bad {
				break
			}
			expect_row(&rp, triangle_area_two(p0, p1, p2) == area_two, "area_two")
			expect_row(&rp, triangle_is_clockwise(p0, p1, p2) == is_clockwise, "is_clockwise")
			expect_row(&rp, triangle_is_cw_or_line(p0, p1, p2) == is_cw_or_line, "is_cw_or_line")
			expect_row(&rp, triangle_is_not_line(p0, p1, p2) == is_not_line, "is_not_line")
			expect_row(&rp, triangle_is_line(p0, p1, p2) == is_line, "is_line")
			expect_row(&rp, triangle_clock_direction(p0, p1, p2) == clock_direction, "clock_direction")
			expect_row(&rp, triangle_clock_order(p0, p1, p2) == ordering_of(clock_order), "clock_order")
		case .Contain:
			p := next_point(&row)
			p0 := next_point(&row)
			p1 := next_point(&row)
			p2 := next_point(&row)
			is_contain := next_bool(&row)
			is_not_contain := next_bool(&row)
			exclude_borders := next_bool(&row)
			if row.bad {
				break
			}
			expect_row(&rp, triangle_is_contain(p, p0, p1, p2) == is_contain, "is_contain")
			expect_row(&rp, triangle_is_not_contain(p, p0, p1, p2) == is_not_contain, "is_not_contain")
			expect_row(
				&rp,
				triangle_is_contain_exclude_borders(p, p0, p1, p2) == exclude_borders,
				"is_contain_exclude_borders",
			)
		case .Rect:
			a := next_point(&row)
			bp := next_point(&row)
			p := next_point(&row)
			radius := next_i32(&row)
			rect := Int_Rect{next_i32(&row), next_i32(&row), next_i32(&row), next_i32(&row)}
			contains := next_bool(&row)
			exclude_borders := next_bool(&row)
			with_radius := next_bool(&row)
			added := Int_Rect{next_i32(&row), next_i32(&row), next_i32(&row), next_i32(&row)}
			unsafe_added := Int_Rect{next_i32(&row), next_i32(&row), next_i32(&row), next_i32(&row)}
			safe := next_bool(&row)
			width := next_i32(&row)
			height := next_i32(&row)
			if row.bad {
				break
			}
			r := int_rect_with_ab(a, bp)
			expect_row(&rp, r == rect, "with_ab")
			expect_row(&rp, int_rect_contains(r, p) == contains, "contains")
			expect_row(&rp, int_rect_contains_exclude_borders(r, p) == exclude_borders, "contains_exclude_borders")
			expect_row(&rp, int_rect_contains_with_radius(r, p, radius) == with_radius, "contains_with_radius")
			got_added := r
			int_rect_add_point(&got_added, p)
			expect_row(&rp, got_added == added, "add_point")
			got_unsafe_added := r
			int_rect_unsafe_add_point(&got_unsafe_added, p)
			expect_row(&rp, got_unsafe_added == unsafe_added, "unsafe_add_point")
			expect_row(&rp, int_rect_is_in_safe_range(r) == safe, "is_in_safe_range")
			expect_row(&rp, int_rect_width(r) == width, "width")
			expect_row(&rp, int_rect_height(r) == height, "height")
		case .Mul:
			a := next_u64(&row)
			bv := next_u64(&row)
			want := Composite_U_Int_Product{next_u64(&row), next_u64(&row)}
			if row.bad {
				break
			}
			expect_row(&rp, composite_u_int_product_multiply(a, bv) == want, "multiply")
		case .Add, .Sub:
			x := Composite_U_Int_Product {
				high = next_u64(&row),
				low  = next_u64(&row),
			}
			y := Composite_U_Int_Product {
				high = next_u64(&row),
				low  = next_u64(&row),
			}
			want_ok := next_bool(&row)
			want := Composite_U_Int_Product{next_u64(&row), next_u64(&row)}
			if row.bad {
				break
			}
			got: Composite_U_Int_Product
			got_ok: bool
			if kind == .Add {
				got, got_ok = composite_u_int_product_checked_add(x, y)
			} else {
				got, got_ok = composite_u_int_product_checked_sub(x, y)
			}
			expect_row(&rp, got_ok == want_ok, "checked result")
			if want_ok {
				expect_row(&rp, got == want, "checked value")
			}
		case .Cmp:
			x := Composite_U_Int_Product {
				high = next_u64(&row),
				low  = next_u64(&row),
			}
			y := Composite_U_Int_Product {
				high = next_u64(&row),
				low  = next_u64(&row),
			}
			order := next_i64(&row)
			if row.bad {
				break
			}
			expect_row(&rp, composite_u_int_product_cmp(x, y) == ordering_of(order), "cmp")
		case .Div:
			x := Composite_U_Int_Product {
				high = next_u64(&row),
				low  = next_u64(&row),
			}
			divisor := next_u64(&row)
			want := next_u64(&row)
			if row.bad {
				break
			}
			expect_row(&rp, composite_u_int_product_divide_with_rounding(x, divisor) == want, "divide_with_rounding")
		case .I32:
			v := next_i32(&row)
			to_wide := next_i64(&row)
			to_uint := next_u64(&row)
			to_f64 := next_f64(&row)
			to_usize := next_i64(&row)
			ilog2, has_ilog2 := next_maybe_i64(&row)
			if row.bad {
				break
			}
			expect_row(&rp, i64(v) == to_wide, "to_wide")
			expect_row(&rp, u64(v) == to_uint, "to_uint")
			expect_row(&rp, same_bits(f64(v), to_f64), "to_f64")
			expect_row(&rp, i64(int(v)) == to_usize, "to_usize")
			expect_row(&rp, i32(to_wide) == v, "from_wide")
			if has_ilog2 {
				expect_row(&rp, i64(i32_ilog2(v)) == ilog2, "ilog2")
			}
		case .I64:
			v := next_i64(&row)
			unsigned_abs := next_u64(&row)
			signum := next_i64(&row)
			to_uint := next_u64(&row)
			from_wide := next_i32(&row)
			to_f64 := next_f64(&row)
			ilog2, has_ilog2 := next_maybe_i64(&row)
			isqrt, has_isqrt := next_maybe_i64(&row)
			from_uint := next_i64(&row)
			if row.bad {
				break
			}
			expect_row(&rp, i64_unsigned_abs(v) == unsigned_abs, "unsigned_abs")
			expect_row(&rp, i64_signum(v) == signum, "signum")
			expect_row(&rp, u64(v) == to_uint, "to_uint")
			expect_row(&rp, i32(v) == from_wide, "i32 from_wide")
			expect_row(&rp, same_bits(f64(v), to_f64), "to_f64")
			if has_ilog2 {
				expect_row(&rp, i64(i64_ilog2(v)) == ilog2, "ilog2")
			}
			if has_isqrt {
				expect_row(&rp, i64_isqrt(v) == isqrt, "isqrt")
			}
			expect_row(&rp, i64(u64(v)) == from_uint, "from_uint")
		case .U64:
			v := next_u64(&row)
			leading_zeros := next_i64(&row)
			ilog2, has_ilog2 := next_maybe_i64(&row)
			isqrt := next_u64(&row)
			to_f64 := next_f64(&row)
			i32_from_uint_value := next_i32(&row)
			if row.bad {
				break
			}
			expect_row(&rp, i64(u64_leading_zeros(v)) == leading_zeros, "leading_zeros")
			if has_ilog2 {
				expect_row(&rp, i64(u64_ilog2(v)) == ilog2, "ilog2")
			}
			expect_row(&rp, u64_isqrt(v) == isqrt, "isqrt")
			expect_row(&rp, same_bits(f64(v), to_f64), "to_f64")
			expect_row(&rp, i32(v) == i32_from_uint_value, "i32 from_uint")
		case .F64:
			v := next_f64(&row)
			to_i32 := next_i32(&row)
			to_round_i32 := next_i32(&row)
			to_round_i64 := next_i64(&row)
			log2_ := next_f64(&row)
			is_finite := next_bool(&row)
			safe := next_bool(&row)
			from_float := next_i32(&row)
			from_rounded_float := next_i32(&row)
			wide_from_rounded_float := next_i64(&row)
			max_half := next_f64(&row)
			if row.bad {
				break
			}
			expect_row(&rp, f64_to_i32(v) == to_i32, "to_i32")
			expect_row(&rp, f64_to_round_i32(v) == to_round_i32, "to_round_i32")
			expect_row(&rp, f64_to_round_i64(v) == to_round_i64, "to_round_i64")
			expect_row(&rp, same_bits(log2(v), log2_), "log2")
			expect_row(&rp, f64_is_finite(v) == is_finite, "is_finite")
			expect_row(&rp, f64_is_in_safe_range(v) == safe, "is_in_safe_range")
			expect_row(&rp, f64_to_i32(v) == from_float, "i32 from_float")
			expect_row(&rp, f64_to_round_i32(v) == from_rounded_float, "i32 from_rounded_float")
			expect_row(&rp, f64_to_round_i64(v) == wide_from_rounded_float, "i64 from_rounded_float")
			expect_row(&rp, same_bits(support.max_num(v, 0.5), max_half), "max")
		}
		if row.bad || row.next != len(row.fields) {
			testing.expectf(t, false, "%s:%d: malformed row: %s", path, rp.line_no, line)
			return
		}
	}
	finish(&rp)
}

@(test)
port__golden__int_point_vector_and_rect_match_i_float :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_int(t, {.Point, .Vector, .Rect})
}

@(test)
port__golden__triangle_matches_i_float :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_int(t, {.Tri, .Contain})
}

@(test)
port__golden__composite_u_int_product_matches_i_float :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_int(t, {.Mul, .Add, .Sub, .Cmp, .Div})
}

@(test)
port__golden__number_traits_match_i_float :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_int(t, {.I32, .I64, .U64, .F64})
}
