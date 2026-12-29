#+test
#+private file
package mln_third_party_glam

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// Golden replay (testdata/f32/README.md): every row's inputs through this
// package, its outputs compared bit for bit with the oracle's. Two NaNs match
// whatever their payload and sign (README.md says why).

Replay :: struct {
	t:        ^testing.T,
	file:     string,
	line:     int,
	method:   string,
	ins:      []string,
	next:     int,
	outs:     [dynamic]string,
	failures: int,
	rows:     int,
}

MAX_REPORTED_FAILURES :: 20

// Runs `row` over every data line of `testdata/f32/<file>`.
replay :: proc(t: ^testing.T, file: string, row: proc(r: ^Replay) -> bool) {
	path := testkit.package_file(strings.concatenate({"testdata/f32/", file}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "reading %s: %v", path, err) {
		return
	}
	defer delete(data)
	r := Replay {
		t    = t,
		file = file,
	}
	text := string(data)
	line := 0
	for len(text) > 0 {
		end := strings.index_byte(text, '\n')
		current := text
		if end < 0 {
			text = ""
		} else {
			current = text[:end]
			text = text[end + 1:]
		}
		line += 1
		if len(current) == 0 || current[0] == '#' {
			continue
		}
		fields := strings.split(current, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 3, "%s:%d: expected 3 tab-separated fields", file, line) {
			r.failures += 1
			break
		}
		r.line = line
		r.method = fields[0]
		r.ins = strings.split(fields[1], " ", context.temp_allocator)
		r.next = 0
		r.outs = make([dynamic]string, context.temp_allocator)
		r.rows += 1
		if !row(&r) {
			testing.expectf(t, false, "%s:%d: unknown method %q", file, line, r.method)
			r.failures += 1
		} else {
			expected := strings.split(fields[2], " ", context.temp_allocator)
			if !tokens_match(expected, r.outs[:]) {
				r.failures += 1
				if r.failures <= MAX_REPORTED_FAILURES {
					testing.expectf(
						t,
						false,
						"%s:%d: %s(%s): glam gives %s, this package %s",
						file,
						line,
						r.method,
						fields[1],
						fields[2],
						strings.join(r.outs[:], " ", context.temp_allocator),
					)
				}
			}
		}
		runtime.free_all(context.temp_allocator)
	}
	testing.expectf(t, r.failures == 0, "%s: %d of %d rows differ from glam", file, r.failures, r.rows)
	testing.expectf(t, r.rows > 0, "%s: no rows", file)
}

// Token equality, except that two f32 tokens (8 hex digits) that are both
// NaN match.
tokens_match :: proc(expected, got: []string) -> bool {
	if len(expected) != len(got) {
		return false
	}
	for e, i in expected {
		if testkit.golden_text(got[i], e) {
			continue
		}
		a, a_ok := strconv.parse_u64_of_base(e, 16)
		b, b_ok := strconv.parse_u64_of_base(got[i], 16)
		if !(a_ok && b_ok && len(e) == 8 && len(got[i]) == 8) {
			return false
		}
		x := transmute(f32)u32(a)
		y := transmute(f32)u32(b)
		if !(x != x && y != y) {
			return false
		}
	}
	return true
}

in_token :: proc(r: ^Replay) -> string {
	if r.next >= len(r.ins) {
		testing.expectf(r.t, false, "%s:%d: too few inputs", r.file, r.line)
		return ""
	}
	tok := r.ins[r.next]
	r.next += 1
	return tok
}

in_f32 :: proc(r: ^Replay) -> f32 {
	tok := in_token(r)
	bits, ok := strconv.parse_u64_of_base(tok, 16)
	testing.expectf(r.t, ok && len(tok) == 8, "%s:%d: bad f32 token %q", r.file, r.line, tok)
	return transmute(f32)u32(bits)
}

in_u64 :: proc(r: ^Replay) -> u64 {
	tok := in_token(r)
	bits, ok := strconv.parse_u64_of_base(tok, 16)
	testing.expectf(r.t, ok && len(tok) == 16, "%s:%d: bad 64-bit token %q", r.file, r.line, tok)
	return bits
}

in_i64 :: proc(r: ^Replay) -> i64 {
	return i64(in_u64(r)) // two's complement bits
}

in_index :: proc(r: ^Replay) -> int {
	return int(in_u64(r))
}

in_v2 :: proc(r: ^Replay) -> [2]f32 {
	x := in_f32(r)
	y := in_f32(r)
	return {x, y}
}

in_v3 :: proc(r: ^Replay) -> [3]f32 {
	x := in_f32(r)
	y := in_f32(r)
	z := in_f32(r)
	return {x, y, z}
}

in_v4 :: proc(r: ^Replay) -> [4]f32 {
	x := in_f32(r)
	y := in_f32(r)
	z := in_f32(r)
	w := in_f32(r)
	return {x, y, z, w}
}

in_q :: proc(r: ^Replay) -> quaternion128 {
	return quat_from_vec4(in_v4(r))
}

// A 3x3 matrix as its 9 elements in column-major order.
in_m3 :: proc(r: ^Replay) -> matrix[3, 3]f32 {
	x := in_v3(r)
	y := in_v3(r)
	z := in_v3(r)
	return mat3_from_cols(x, y, z)
}

// A 4x4 matrix as its 16 elements in column-major order.
in_m4 :: proc(r: ^Replay) -> matrix[4, 4]f32 {
	a: [16]f32
	for i in 0 ..< 16 {
		a[i] = in_f32(r)
	}
	return mat4_from_cols_array(a)
}

in_iv2 :: proc(r: ^Replay) -> [2]i64 {
	x := in_i64(r)
	y := in_i64(r)
	return {x, y}
}

out_hex :: proc(r: ^Replay, bits_: u64, digits: int) {
	hex := "0123456789abcdef"
	buf: [16]u8
	b := bits_
	for i := digits - 1; i >= 0; i -= 1 {
		buf[i] = hex[b & 0xf]
		b >>= 4
	}
	append(&r.outs, strings.clone(string(buf[:digits]), context.temp_allocator))
}

out_f32 :: proc(r: ^Replay, x: f32) {
	out_hex(r, u64(transmute(u32)x), 8)
}

out_i64 :: proc(r: ^Replay, x: i64) {
	out_hex(r, u64(x), 16) // two's complement bits
}

out_bool :: proc(r: ^Replay, x: bool) {
	append(&r.outs, "true" if x else "false")
}

out_v2 :: proc(r: ^Replay, v: [2]f32) {
	out_f32(r, v.x)
	out_f32(r, v.y)
}

out_v3 :: proc(r: ^Replay, v: [3]f32) {
	out_f32(r, v.x)
	out_f32(r, v.y)
	out_f32(r, v.z)
}

out_v4 :: proc(r: ^Replay, v: [4]f32) {
	out_f32(r, v.x)
	out_f32(r, v.y)
	out_f32(r, v.z)
	out_f32(r, v.w)
}

out_q :: proc(r: ^Replay, q: quaternion128) {
	out_v4(r, vec4_from_quat(q))
}

out_m3 :: proc(r: ^Replay, m: matrix[3, 3]f32) {
	c := mat3_cols(m)
	out_v3(r, c[0])
	out_v3(r, c[1])
	out_v3(r, c[2])
}

out_m4 :: proc(r: ^Replay, m: matrix[4, 4]f32) {
	for x in mat4_to_cols_array(m) {
		out_f32(r, x)
	}
}

out_iv2 :: proc(r: ^Replay, v: [2]i64) {
	out_i64(r, v.x)
	out_i64(r, v.y)
}

out_none :: proc(r: ^Replay) {
	append(&r.outs, "none")
}

vec2_golden_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "abs":
		out_v2(r, linalg.abs(in_v2(r)))
	case "ceil":
		out_v2(r, vec2_ceil(in_v2(r)))
	case "distance":
		a := in_v2(r)
		out_f32(r, linalg.distance(a, in_v2(r)))
	case "distance_squared":
		a := in_v2(r)
		out_f32(r, linalg.length2(a - in_v2(r)))
	case "dot":
		a := in_v2(r)
		out_f32(r, linalg.dot(a, in_v2(r)))
	case "from_angle":
		out_v2(r, vec2_from_angle(in_f32(r)))
	case "to_angle":
		out_f32(r, vec2_to_angle(in_v2(r)))
	case "is_finite":
		out_bool(r, vec2_is_finite(in_v2(r)))
	case "length":
		out_f32(r, linalg.length(in_v2(r)))
	case "length_recip":
		out_f32(r, vec2_length_recip(in_v2(r)))
	case "length_squared":
		out_f32(r, linalg.length2(in_v2(r)))
	case "max":
		a := in_v2(r)
		out_v2(r, vec2_max(a, in_v2(r)))
	case "min":
		a := in_v2(r)
		out_v2(r, vec2_min(a, in_v2(r)))
	case "normalize_or":
		a := in_v2(r)
		out_v2(r, vec2_normalize_or(a, in_v2(r)))
	case "normalize_or_zero":
		out_v2(r, vec2_normalize_or_zero(in_v2(r)))
	case "perp":
		out_v2(r, vec2_perp(in_v2(r)))
	case "perp_dot":
		a := in_v2(r)
		out_f32(r, linalg.cross(a, in_v2(r)))
	case "rotate":
		a := in_v2(r)
		out_v2(r, vec2_rotate(a, in_v2(r)))
	case "round":
		out_v2(r, vec2_round(in_v2(r)))
	case:
		return false
	}
	return true
}

vec3_golden_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "cross":
		a := in_v3(r)
		out_v3(r, linalg.cross(a, in_v3(r)))
	case "dot":
		a := in_v3(r)
		out_f32(r, linalg.dot(a, in_v3(r)))
	case "from_slice":
		n := in_index(r)
		s := make([]f32, n, context.temp_allocator)
		for i in 0 ..< n {
			s[i] = in_f32(r)
		}
		v, ok := vec3_from_slice(s)
		testing.expectf(r.t, ok, "%s:%d: from_slice of %d elements refused", r.file, r.line, n)
		out_v3(r, v)
	case "is_finite":
		out_bool(r, vec3_is_finite(in_v3(r)))
	case "length":
		out_f32(r, linalg.length(in_v3(r)))
	case "length_recip":
		out_f32(r, vec3_length_recip(in_v3(r)))
	case "length_squared":
		out_f32(r, linalg.length2(in_v3(r)))
	case "try_normalize":
		if n, ok := vec3_try_normalize(in_v3(r)); ok {
			out_v3(r, n)
		} else {
			out_none(r)
		}
	case:
		return false
	}
	return true
}

vec4_golden_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "dot":
		a := in_v4(r)
		out_f32(r, vec4_dot(a, in_v4(r)))
	case "length":
		out_f32(r, vec4_length(in_v4(r)))
	case "length_recip":
		out_f32(r, vec4_length_recip(in_v4(r)))
	case "length_squared":
		out_f32(r, vec4_length_squared(in_v4(r)))
	case "normalize":
		out_v4(r, vec4_normalize(in_v4(r)))
	case:
		return false
	}
	return true
}

mat3_golden_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "from_cols":
		x := in_v3(r)
		y := in_v3(r)
		z := in_v3(r)
		out_m3(r, mat3_from_cols(x, y, z))
	case "determinant":
		out_f32(r, mat3_determinant(in_m3(r)))
	case "from_mat4":
		out_m3(r, mat3_from_mat4(in_m4(r)))
	case "from_rotation_z":
		out_m3(r, mat3_from_rotation_z(in_f32(r)))
	case "inverse":
		out_m3(r, mat3_inverse(in_m3(r)))
	case "is_finite":
		out_bool(r, mat3_is_finite(in_m3(r)))
	case "mul_vec3":
		m := in_m3(r)
		out_v3(r, mat3_mul_vec3(m, in_v3(r)))
	case "transpose":
		out_m3(r, mat3_transpose(in_m3(r)))
	case "neg":
		out_m3(r, mat3_neg(in_m3(r)))
	case:
		return false
	}
	return true
}

mat4_golden_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "determinant":
		out_f32(r, mat4_determinant(in_m4(r)))
	case "from_cols_array":
		a: [16]f32
		for i in 0 ..< 16 {
			a[i] = in_f32(r)
		}
		out_m4(r, mat4_from_cols_array(a))
	case "to_cols_array":
		for x in mat4_to_cols_array(in_m4(r)) {
			out_f32(r, x)
		}
	case "from_mat3":
		out_m4(r, mat4_from_mat3(in_m3(r)))
	case "from_rotation_x":
		out_m4(r, mat4_from_rotation_x(in_f32(r)))
	case "from_rotation_y":
		out_m4(r, mat4_from_rotation_y(in_f32(r)))
	case "from_rotation_z":
		out_m4(r, mat4_from_rotation_z(in_f32(r)))
	case "from_scale":
		out_m4(r, mat4_from_scale(in_v3(r)))
	case "from_translation":
		out_m4(r, mat4_from_translation(in_v3(r)))
	case "from_scale_rotation_translation":
		s := in_v3(r)
		q := in_q(r)
		out_m4(r, mat4_from_scale_rotation_translation(s, q, in_v3(r)))
	case "mul_vec4":
		m := in_m4(r)
		out_v4(r, mat4_mul_vec4(m, in_v4(r)))
	case "mul_mat4":
		m := in_m4(r)
		out_m4(r, mat4_mul_mat4(m, in_m4(r)))
	case "row":
		m := in_m4(r)
		index := in_index(r)
		row, ok := mat4_row(m, index)
		testing.expectf(r.t, ok, "%s:%d: row %d refused", r.file, r.line, index)
		out_v4(r, row)
	case "transform_point3":
		m := in_m4(r)
		out_v3(r, mat4_transform_point3(m, in_v3(r)))
	case:
		return false
	}
	return true
}

quat_golden_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "from_xyzw":
		x := in_f32(r)
		y := in_f32(r)
		z := in_f32(r)
		w := in_f32(r)
		out_q(r, quat_from_xyzw(x, y, z, w))
	case "from_vec4":
		out_q(r, quat_from_vec4(in_v4(r)))
	case "length_squared":
		out_f32(r, quat_length_squared(in_q(r)))
	case "normalize":
		out_q(r, quat_normalize(in_q(r)))
	case:
		return false
	}
	return true
}

i64vec2_golden_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "abs":
		out_iv2(r, i64_vec2_abs(in_iv2(r)))
	case "max_element":
		out_i64(r, i64_vec2_max_element(in_iv2(r)))
	case:
		return false
	}
	return true
}

@(test)
port__f32__vec2__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "vec2.tsv", vec2_golden_row)
}

@(test)
port__f32__vec3__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "vec3.tsv", vec3_golden_row)
}

@(test)
port__f32__neon__vec4__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "vec4.tsv", vec4_golden_row)
}

@(test)
port__f32__mat3__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "mat3.tsv", mat3_golden_row)
}

@(test)
port__f32__neon__mat4__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "mat4.tsv", mat4_golden_row)
}

@(test)
port__f32__neon__quat__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "quat.tsv", quat_golden_row)
}

@(test)
port__i64__i64vec2__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "i64vec2.tsv", i64vec2_golden_row)
}

// The bound of the approximate comparisons below.
EPSILON :: f32(math.F32_EPSILON)

// `angle` degrees in radians.
deg :: proc(angle: f32) -> f32 {
	pi := f32(math.PI)
	rads_per_deg := pi / 180.0
	return angle * rads_per_deg
}

// The rotation by `angle` around the x axis.
rotation_x_quat :: proc(angle: f32) -> quaternion128 {
	s, c := support.sin_cos(angle * 0.5)
	return quat_from_xyzw(s, 0.0, 0.0, c)
}

// The rotation by `angle` around the y axis.
rotation_y_quat :: proc(angle: f32) -> quaternion128 {
	s, c := support.sin_cos(angle * 0.5)
	return quat_from_xyzw(0.0, s, 0.0, c)
}

VEC2_ZERO :: [2]f32{}
VEC2_ONE :: [2]f32{1, 1}
VEC2_INFINITY :: [2]f32{math.INF_F32, math.INF_F32}
VEC2_NEG_INFINITY :: [2]f32{math.NEG_INF_F32, math.NEG_INF_F32}
VEC2_X :: [2]f32{1, 0}
VEC2_Y :: [2]f32{0, 1}
VEC3_ZERO :: [3]f32{}
VEC3_ONE :: [3]f32{1, 1, 1}
VEC3_X :: linalg.VECTOR3F32_X_AXIS
VEC3_Y :: linalg.VECTOR3F32_Y_AXIS
VEC3_Z :: linalg.VECTOR3F32_Z_AXIS
MAT3_ZERO :: matrix[3, 3]f32{}
MAT4_IDENTITY :: linalg.MATRIX4F32_IDENTITY
QUAT_IDENTITY :: linalg.QUATERNIONF32_IDENTITY
I64_VEC2_ZERO :: [2]i64{}

NAN_2 :: [2]f32{0h7fc0_0000, 0h7fc0_0000}

// Every element is NaN.
all_nan :: proc(v: [2]f32) -> bool {
	return v.x != v.x && v.y != v.y
}

diagonal_3 :: proc(d: [3]f32) -> matrix[3, 3]f32 {
	return mat3_from_cols({d.x, 0, 0}, {0, d.y, 0}, {0, 0, d.z})
}

IDENTITY_3 :: matrix[3, 3]f32{
	1, 0, 0,
	0, 1, 0,
	0, 0, 1,
}

// `m` times each column of `rhs`.
product_3 :: proc(m, rhs: matrix[3, 3]f32) -> matrix[3, 3]f32 {
	c := mat3_cols(rhs)
	return mat3_from_cols(mat3_mul_vec3(m, c[0]), mat3_mul_vec3(m, c[1]), mat3_mul_vec3(m, c[2]))
}

// Each column scaled.
scaled_3 :: proc(m: matrix[3, 3]f32, s: f32) -> matrix[3, 3]f32 {
	c := mat3_cols(m)
	return mat3_from_cols(c[0] * s, c[1] * s, c[2] * s)
}

// [2]f32

@(test)
port__vec2__vec2__test_vec2_consts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, VEC2_ZERO, [2]f32{0, 0})
	testing.expect_value(t, VEC2_ONE, [2]f32{1, 1})
	testing.expect_value(t, VEC2_X, [2]f32{1, 0})
	testing.expect_value(t, VEC2_Y, [2]f32{0, 1})
}

@(test)
port__vec2__vec2__test_min_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := [2]f32{0, 2}
	b := [2]f32{1, 1}
	testing.expect_value(t, [2]f32{0, 1}, vec2_min(a, b))
	testing.expect_value(t, [2]f32{0, 1}, vec2_min(b, a))
	testing.expect_value(t, [2]f32{1, 2}, vec2_max(a, b))
	testing.expect_value(t, [2]f32{1, 2}, vec2_max(b, a))
}

@(test)
port__vec2__vec2__test_abs :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, linalg.abs(VEC2_ZERO), VEC2_ZERO)
	testing.expect_value(t, linalg.abs(VEC2_ONE), VEC2_ONE)
	testing.expect_value(t, linalg.abs(-VEC2_ONE), VEC2_ONE)
}

@(test)
port__vec2__vec2__test_dot_signed :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [2]f32{1, 0}
	y := [2]f32{0, 1}
	testing.expect_value(t, f32(1), linalg.dot(x, x))
	testing.expect_value(t, f32(0), linalg.dot(x, y))
	testing.expect_value(t, f32(-1), linalg.dot(x, -x))
}

@(test)
port__vec2__vec2__test_length_squared_signed :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [2]f32{1, 0}
	y := [2]f32{0, 1}
	testing.expect_value(t, f32(9), linalg.length2(-3 * y))
	testing.expect_value(t, f32(2), linalg.length2(x - y))
	testing.expect_value(t, f32(13), linalg.length2(2 * x - -3 * y))
}

@(test)
port__vec2__vec2__test_perp :: proc(t: ^testing.T) {
	testkit.begin(t)
	v1 := [2]f32{1, 2}
	v2 := [2]f32{1, 1}
	v1_perp := [2]f32{-2, 1}

	testing.expect_value(t, v1_perp, vec2_perp(v1))
	testing.expect_value(t, linalg.dot(vec2_perp(v1), v1), 0)
	testing.expect_value(t, linalg.dot(vec2_perp(v2), v2), 0)
	testing.expect_value(t, linalg.dot(vec2_perp(v1), v2), linalg.cross(v1, v2))
}

@(test)
port__vec2__vec2__test_rotate :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, vec2_rotate([2]f32{0, 1}, [2]f32{1, 1}), [2]f32{-1, 1})
}

@(test)
port__vec2__vec2__test_normalize_or :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, vec2_normalize_or({-42.0, 0.0}, VEC2_Y), [2]f32{-1.0, 0.0})
	testing.expect_value(t, vec2_normalize_or({math.sqrt(f32(math.F32_MAX)), 0.0}, VEC2_Y), [2]f32{1.0, 0.0})

	// We expect `normalize_or` to return the fallback value when inputs are very small:
	testing.expect_value(t, vec2_normalize_or({0.0, 0.0}, VEC2_Y), VEC2_Y)
	testing.expect_value(t, vec2_normalize_or({math.F32_MIN, 0.0}, VEC2_Y), VEC2_Y)

	// And when inputs are non-finite:
	testing.expect_value(t, vec2_normalize_or({math.INF_F32, 0.0}, VEC2_Y), VEC2_Y)
	testing.expect_value(t, vec2_normalize_or({math.nan_f32(), 0.0}, VEC2_Y), VEC2_Y)

	// And when inputs are very large:
	testing.expect_value(t, vec2_normalize_or({math.F32_MAX, 0.0}, VEC2_Y), VEC2_Y)
	testing.expect_value(t, vec2_normalize_or({math.F32_MAX, math.F32_MAX}, VEC2_Y), VEC2_Y)
}

@(test)
port__vec2__vec2__test_normalize_or_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, vec2_normalize_or_zero({-42.0, 0.0}), [2]f32{-1.0, 0.0})
	testing.expect_value(t, vec2_normalize_or_zero({math.sqrt(f32(math.F32_MAX)), 0.0}), [2]f32{1.0, 0.0})

	// We expect `normalize_or_zero` to return zero when inputs are very small:
	testing.expect_value(t, vec2_normalize_or_zero({0.0, 0.0}), VEC2_ZERO)
	testing.expect_value(t, vec2_normalize_or_zero({math.F32_MIN, 0.0}), VEC2_ZERO)

	// We expect `normalize_or_zero` to return zero when inputs are non-finite:
	testing.expect_value(t, vec2_normalize_or_zero({math.INF_F32, 0.0}), VEC2_ZERO)
	testing.expect_value(t, vec2_normalize_or_zero({math.nan_f32(), 0.0}), VEC2_ZERO)

	// We expect `normalize_or_zero` to return zero when inputs are very large:
	testing.expect_value(t, vec2_normalize_or_zero({math.F32_MAX, 0.0}), VEC2_ZERO)
	testing.expect_value(t, vec2_normalize_or_zero({math.F32_MAX, math.F32_MAX}), VEC2_ZERO)
}

@(test)
port__vec2__vec2__test_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !vec2_is_finite(NAN_2))
}

@(test)
port__vec2__vec2__test_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [2]f32{1.0, 0.0}
	y := [2]f32{0.0, 1.0}
	testing.expect_value(t, f32(2.0), linalg.length(-2.0 * x))
	testing.expect_value(t, f32(3.0), linalg.length(3.0 * y))
	testing.expect_value(t, math.sqrt(f32(2.0)), linalg.distance(x, y))
	testing.expect_value(t, f32(5.0), linalg.distance(3.0 * x, -4.0 * y))
	testing.expect_value(t, f32(13.0), linalg.distance(-5.0 * x, 12.0 * y))
	testing.expect_value(t, f32(1.0 * 3.0 + 2.0 * 4.0), linalg.dot([2]f32{1.0, 2.0}, [2]f32{3.0, 4.0}))
	testing.expect_value(t, math.sqrt(f32(2.0) * 2.0 + 3.0 * 3.0), linalg.length([2]f32{2.0, 3.0}))
	testing.expect_value(t, 1.0 / math.sqrt(f32(2.0) * 2.0 + 3.0 * 3.0), vec2_length_recip({2.0, 3.0}))
}

@(test)
port__vec2__vec2__test_min_max_mixed_signs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `test_min_max` only uses non-negative integers; cover negative and
	// infinite operands directly.
	a := [2]f32{-3.0, 4.0}
	b := [2]f32{-8.0, math.NEG_INF_F32}
	testing.expect_value(t, [2]f32{-8.0, math.NEG_INF_F32}, vec2_min(a, b))
	testing.expect_value(t, [2]f32{-8.0, math.NEG_INF_F32}, vec2_min(b, a))
	testing.expect_value(t, [2]f32{-3.0, 4.0}, vec2_max(a, b))
	testing.expect_value(t, [2]f32{-3.0, 4.0}, vec2_max(b, a))
}

@(test)
port__vec2__vec2__test_min_max_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The right-hand operand is returned if either value is NaN, on every
	// implementation.
	testing.expect(t, !all_nan(vec2_min(NAN_2, VEC2_ZERO)))
	testing.expect(t, all_nan(vec2_min(VEC2_ZERO, NAN_2)))
	testing.expect(t, all_nan(vec2_min(NAN_2, NAN_2)))
	testing.expect(t, !all_nan(vec2_max(NAN_2, VEC2_ZERO)))
	testing.expect(t, all_nan(vec2_max(VEC2_ZERO, NAN_2)))
	testing.expect(t, all_nan(vec2_max(NAN_2, NAN_2)))
}

@(test)
port__vec2__vec2__test_round :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, vec2_round({1.35, 0.0}).x, 1.0)
	testing.expect_value(t, vec2_round({0.0, 1.5}).y, 2.0)
	testing.expect_value(t, vec2_round({0.0, -15.5}).y, -16.0)
	testing.expect_value(t, vec2_round({0.0, 0.0}).y, 0.0)
	testing.expect_value(t, vec2_round({0.0, 21.1}).y, 21.0)
	testing.expect_value(t, vec2_round({0.0, 11.123}).y, 11.0)
	testing.expect_value(t, vec2_round({0.0, 11.499}).y, 11.0)
	// half-way cases round away from zero, not to the nearest even integer
	testing.expect_value(t, vec2_round({0.5, -0.5}), [2]f32{1.0, -1.0})
	testing.expect_value(t, vec2_round({2.5, -2.5}), [2]f32{3.0, -3.0})
	testing.expect_value(t, vec2_round({math.NEG_INF_F32, math.INF_F32}), [2]f32{math.NEG_INF_F32, math.INF_F32})
	x := vec2_round({math.nan_f32(), 0.0}).x
	testing.expect(t, x != x)
}

@(test)
port__vec2__vec2__test_ceil :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, vec2_ceil({1.35, -1.5}), [2]f32{2.0, -1.0})
	testing.expect_value(t, vec2_ceil({math.INF_F32, math.NEG_INF_F32}), [2]f32{math.INF_F32, math.NEG_INF_F32})
	x := vec2_ceil({math.nan_f32(), 0.0}).x
	testing.expect(t, x != x)
	testing.expect_value(t, vec2_ceil({-2000000.123, 1000000.123}), [2]f32{-2000000.0, 1000001.0})
}

@(test)
port__vec2__vec2__test_is_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, vec2_is_finite({0.0, 0.0}))
	testing.expect(t, vec2_is_finite({-1e-10, 1e10}))
	testing.expect(t, !vec2_is_finite({math.INF_F32, 0.0}))
	testing.expect(t, !vec2_is_finite({0.0, math.nan_f32()}))
	testing.expect(t, !vec2_is_finite({0.0, math.NEG_INF_F32}))
	testing.expect(t, !vec2_is_finite({math.INF_F32, math.NEG_INF_F32}))
	testing.expect(t, !vec2_is_finite(VEC2_INFINITY))
	testing.expect(t, !vec2_is_finite(VEC2_NEG_INFINITY))
}

@(test)
port__vec2__vec2__test_angle_conversion :: proc(t: ^testing.T) {
	testkit.begin(t)
	angle := f32(0.)
	vec := vec2_from_angle(angle)
	testkit.expect_abs_diff_eq(t, vec, [2]f32{1.0, 0.0}, EPSILON)
	testkit.expect_abs_diff_eq(t, vec2_to_angle(vec), angle, EPSILON)

	angle = math.PI / 2
	vec = vec2_from_angle(angle)
	testkit.expect_abs_diff_eq(t, vec, [2]f32{0.0, 1.0}, EPSILON)
	testkit.expect_abs_diff_eq(t, vec2_to_angle(vec), angle, EPSILON)

	angle = math.PI
	vec = vec2_from_angle(angle)
	testkit.expect_abs_diff_eq(t, vec, [2]f32{-1.0, 0.0}, EPSILON)
	// The sign of the angle PI gets flipped and is slightly less precise but correct
	testkit.expect_abs_diff_eq(t, abs(vec2_to_angle(vec)), angle, f32(1e-6))

	angle = -math.PI / 2
	vec = vec2_from_angle(angle)
	testkit.expect_abs_diff_eq(t, vec, [2]f32{0.0, -1.0}, EPSILON)
	testkit.expect_abs_diff_eq(t, vec2_to_angle(vec), angle, EPSILON)
}

// [2]i64

@(test)
port__vec2__i64vec2__test_hmin_hmax :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, i64(2), i64_vec2_max_element({1, 2}))
	testing.expect_value(t, i64(2), i64_vec2_max_element({2, 1}))
}

@(test)
port__vec2__i64vec2__test_abs :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, i64_vec2_abs(I64_VEC2_ZERO), I64_VEC2_ZERO)
	testing.expect_value(t, i64_vec2_abs([2]i64{1, 1}), [2]i64{1, 1})
	testing.expect_value(t, i64_vec2_abs(-[2]i64{1, 1}), [2]i64{1, 1})
}

// [3]f32

@(test)
port__vec3__vec3__test_vec3_consts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, VEC3_ZERO, [3]f32{0, 0, 0})
	testing.expect_value(t, VEC3_ONE, [3]f32{1, 1, 1})
	testing.expect_value(t, VEC3_X, [3]f32{1, 0, 0})
	testing.expect_value(t, VEC3_Y, [3]f32{0, 1, 0})
	testing.expect_value(t, VEC3_Z, [3]f32{0, 0, 1})
}

@(test)
port__vec3__vec3__test_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [3]f32{1, 0, 0}
	y := [3]f32{0, 1, 0}
	z := [3]f32{0, 0, 1}
	testing.expect_value(t, y, linalg.cross(z, x))
	testing.expect_value(t, z, linalg.cross(x, y))
}

@(test)
port__vec3__vec3__test_to_from_slice :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := [3]f32{1, 2, 3}
	a := [3]f32{0, 0, 0}
	a[0], a[1], a[2] = v.x, v.y, v.z
	from, ok := vec3_from_slice(a[:])
	testing.expect(t, ok)
	testing.expect_value(t, v, from)

	b: [17]f32
	b[0], b[1], b[2] = v.x, v.y, v.z
	from, ok = vec3_from_slice(b[:3])
	testing.expect(t, ok)
	testing.expect_value(t, v, from)
	rest: [14]f32
	copy(rest[:], b[3:])
	testing.expect_value(t, [14]f32{}, rest)

	_, ok = vec3_from_slice([]f32{0, 0})
	testing.expect(t, !ok)
}

@(test)
port__vec3__vec3__test_dot_signed :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [3]f32{1, 0, 0}
	y := [3]f32{0, 1, 0}
	z := [3]f32{0, 0, 1}
	testing.expect_value(t, f32(1), linalg.dot(x, x))
	testing.expect_value(t, f32(0), linalg.dot(x, y))
	testing.expect_value(t, f32(-1), linalg.dot(z, -z))
}

@(test)
port__vec3__vec3__test_length_squared_signed :: proc(t: ^testing.T) {
	testkit.begin(t)
	y := [3]f32{0, 1, 0}
	testing.expect_value(t, f32(9), linalg.length2(-3 * y))
	testing.expect_value(t, f32(2 * 2 + 3 * 3 + 4 * 4), linalg.length2([3]f32{2, 3, 4}))
}

@(test)
port__vec3__vec3__test_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan := [3]f32{math.nan_f32(), math.nan_f32(), math.nan_f32()}
	testing.expect(t, !vec3_is_finite(nan))
}

@(test)
port__vec3__vec3__test_funcs :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [3]f32{1.0, 0.0, 0.0}
	y := [3]f32{0.0, 1.0, 0.0}
	z := [3]f32{0.0, 0.0, 1.0}
	testing.expect_value(t, y, linalg.cross(z, x))
	testing.expect_value(t, z, linalg.cross(x, y))
	testing.expect_value(t, f32(2.0), linalg.length(-2.0 * x))
	testing.expect_value(t, f32(3.0), linalg.length(3.0 * y))
	testing.expect_value(t, f32(4.0), linalg.length(-4.0 * z))
	testing.expect_value(
		t,
		f32(1.0 * 4.0 + 2.0 * 5.0 + 3.0 * 6.0),
		linalg.dot([3]f32{1.0, 2.0, 3.0}, [3]f32{4.0, 5.0, 6.0}),
	)
	testing.expect_value(t, math.sqrt(f32(2.0) * 2.0 + 3.0 * 3.0 + 4.0 * 4.0), linalg.length([3]f32{2.0, 3.0, 4.0}))
	testing.expect_value(
		t,
		1.0 / math.sqrt(f32(2.0) * 2.0 + 3.0 * 3.0 + 4.0 * 4.0),
		vec3_length_recip({2.0, 3.0, 4.0}),
	)
}

@(test)
port__vec3__vec3__test_try_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		testkit.maybe(vec3_try_normalize({-42.0, 0.0, 0.0})),
		Maybe([3]f32)([3]f32{-1.0, 0.0, 0.0}),
	)
	testing.expect_value(
		t,
		testkit.maybe(vec3_try_normalize({math.sqrt(f32(math.F32_MAX)), 0.0, 0.0})),
		Maybe([3]f32)([3]f32{1.0, 0.0, 0.0}),
	)

	// `try_normalize` fails when inputs are very small:
	testing.expect_value(t, testkit.maybe(vec3_try_normalize({0.0, 0.0, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(vec3_try_normalize({math.F32_MIN, 0.0, 0.0})), nil)

	// `try_normalize` fails when inputs are non-finite:
	testing.expect_value(t, testkit.maybe(vec3_try_normalize({math.INF_F32, 0.0, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(vec3_try_normalize({math.nan_f32(), 0.0, 0.0})), nil)

	// `try_normalize` fails when inputs are very large:
	testing.expect_value(t, testkit.maybe(vec3_try_normalize({math.F32_MAX, 0.0, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(vec3_try_normalize({math.F32_MAX, math.F32_MAX, 0.0})), nil)
}

@(test)
port__vec3__vec3__test_is_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, vec3_is_finite({0.0, 0.0, 0.0}))
	testing.expect(t, vec3_is_finite({-1e-10, 1.0, 1e10}))
	testing.expect(t, !vec3_is_finite({math.INF_F32, 0.0, 0.0}))
	testing.expect(t, !vec3_is_finite({0.0, math.nan_f32(), 0.0}))
	testing.expect(t, !vec3_is_finite({0.0, 0.0, math.NEG_INF_F32}))
	testing.expect(t, !vec3_is_finite({math.nan_f32(), math.nan_f32(), math.nan_f32()}))
	testing.expect(t, !vec3_is_finite({math.INF_F32, math.INF_F32, math.INF_F32}))
	testing.expect(t, !vec3_is_finite({math.NEG_INF_F32, math.NEG_INF_F32, math.NEG_INF_F32}))
}

// [4]f32

@(test)
port__vec4__vec4__test_funcs :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [4]f32{1.0, 0.0, 0.0, 0.0}
	y := [4]f32{0.0, 1.0, 0.0, 0.0}
	z := [4]f32{0.0, 0.0, 1.0, 0.0}
	w := [4]f32{0.0, 0.0, 0.0, 1.0}
	testing.expect_value(t, f32(2.0), vec4_length(-2.0 * x))
	testing.expect_value(t, f32(3.0), vec4_length(3.0 * y))
	testing.expect_value(t, f32(4.0), vec4_length(-4.0 * z))
	testing.expect_value(t, f32(5.0), vec4_length(-5.0 * w))
	testing.expect_value(t, x, vec4_normalize(2.0 * x))
	v1 := [4]f32{1.0, 2.0, 3.0, 4.0}
	v2 := [4]f32{5.0, 6.0, 7.0, 8.0}
	testing.expect_value(t, f32(1.0 * 5.0 + 2.0 * 6.0 + 3.0 * 7.0 + 4.0 * 8.0), vec4_dot(v1, v2))
	testing.expect_value(
		t,
		math.sqrt(f32(2.0) * 2.0 + 3.0 * 3.0 + 4.0 * 4.0 + 5.0 * 5.0),
		vec4_length({2.0, 3.0, 4.0, 5.0}),
	)
	testing.expect_value(
		t,
		1.0 / math.sqrt(f32(2.0) * 2.0 + 3.0 * 3.0 + 4.0 * 4.0 + 5.0 * 5.0),
		vec4_length_recip({2.0, 3.0, 4.0, 5.0}),
	)
	testkit.expect_abs_diff_eq(
		t,
		[4]f32{2.0, 3.0, 4.0, 5.0} / math.sqrt(f32(2.0) * 2.0 + 3.0 * 3.0 + 4.0 * 4.0 + 5.0 * 5.0),
		vec4_normalize({2.0, 3.0, 4.0, 5.0}),
		EPSILON,
	)
}

@(test)
port__vec4__vec4__test_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, vec4_normalize({-42.0, 0.0, 0.0, 0.0}), [4]f32{-1.0, 0.0, 0.0, 0.0})
	testing.expect_value(t, vec4_normalize({math.sqrt(f32(math.F32_MAX)), 0.0, 0.0, 0.0}), [4]f32{1.0, 0.0, 0.0, 0.0})
}

@(test)
port__vec4__vec4__test_normalize_no_glam_assert :: proc(t: ^testing.T) {
	testkit.begin(t)
	is_finite :: proc(v: [4]f32) -> bool {
		return f32_is_finite(v.x) && f32_is_finite(v.y) && f32_is_finite(v.z) && f32_is_finite(v.w)
	}
	// We expect not to be able to normalize small numbers:
	testing.expect(t, !is_finite(vec4_normalize({0.0, 0.0, 0.0, 0.0})))
	testing.expect(t, !is_finite(vec4_normalize({math.F32_MIN, 0.0, 0.0, 0.0})))

	// We expect not to be able to normalize non-finite vectors:
	testing.expect(t, !is_finite(vec4_normalize({math.INF_F32, 0.0, 0.0, 0.0})))
	testing.expect(t, !is_finite(vec4_normalize({math.nan_f32(), 0.0, 0.0, 0.0})))
}

// matrix[3, 3]f32

@(test)
port__mat3__mat3__test_inverse_cofactor_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The determinant and its reciprocal are finite, but a cofactor
	// overflows, so the resulting inverse is not finite.
	a := math.sqrt(f32(math.F32_MAX)) * 2.0
	m := diagonal_3({a, a, 1.0 / a})
	testing.expect(t, f32_is_finite(mat3_determinant(m)))
	testing.expect(t, f32_is_finite(1.0 / mat3_determinant(m)))
}

@(test)
port__mat3__mat3__test_from_mat4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m4 := mat4_from_cols_array({1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0})
	m3 := mat3_from_mat4(m4)
	testing.expect_value(t, mat3_from_cols({1.0, 2.0, 3.0}, {5.0, 6.0, 7.0}, {9.0, 10.0, 11.0}), m3)
}

@(test)
port__mat3__mat3__test_mat3_transpose :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := mat3_from_cols({1.0, 2.0, 3.0}, {4.0, 5.0, 6.0}, {7.0, 8.0, 9.0})
	mt := mat3_cols(mat3_transpose(m))
	testing.expect_value(t, [3]f32{1.0, 4.0, 7.0}, mt[0])
	testing.expect_value(t, [3]f32{2.0, 5.0, 8.0}, mt[1])
	testing.expect_value(t, [3]f32{3.0, 6.0, 9.0}, mt[2])
}

@(test)
port__mat3__mat3__test_mat3_det :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, f32(0.0), mat3_determinant(MAT3_ZERO))
	testing.expect_value(t, f32(1.0), mat3_determinant(IDENTITY_3))
	testing.expect_value(t, f32(1.0), mat3_determinant(mat3_from_rotation_z(deg(270.0))))
	testing.expect_value(t, f32(2.0 * 2.0 * 2.0), mat3_determinant(diagonal_3({2.0, 2.0, 2.0})))
}

@(test)
port__mat3__mat3__test_mat3_inverse :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, IDENTITY_3, mat3_inverse(IDENTITY_3))

	rotz := mat3_from_rotation_z(deg(90.0))
	rotz_inv := mat3_inverse(rotz)
	testkit.expect_abs_diff_eq(t, IDENTITY_3, product_3(rotz, rotz_inv), EPSILON)
	testkit.expect_abs_diff_eq(t, IDENTITY_3, product_3(rotz_inv, rotz), EPSILON)

	scale := diagonal_3({4.0, 5.0, 6.0})
	scale_inv := mat3_inverse(scale)
	testkit.expect_abs_diff_eq(t, IDENTITY_3, product_3(scale, scale_inv), EPSILON)
	testkit.expect_abs_diff_eq(t, IDENTITY_3, product_3(scale_inv, scale), EPSILON)

	m := product_3(scale, rotz)
	m_inv := mat3_inverse(m)
	testkit.expect_abs_diff_eq(t, IDENTITY_3, product_3(m, m_inv), EPSILON)
	testkit.expect_abs_diff_eq(t, IDENTITY_3, product_3(m_inv, m), EPSILON)
	testkit.expect_abs_diff_eq(t, m_inv, product_3(rotz_inv, scale_inv), EPSILON)
}

@(test)
port__mat3__mat3__test_mat3_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	m0 := mat3_from_cols({1.0, 2.0, 3.0}, {4.0, 5.0, 6.0}, {7.0, 8.0, 9.0})
	m0_neg := mat3_from_cols({-1.0, -2.0, -3.0}, {-4.0, -5.0, -6.0}, {-7.0, -8.0, -9.0})
	testing.expect_value(t, m0_neg, mat3_neg(m0))
}

@(test)
port__mat3__mat3__test_mat3_is_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, mat3_is_finite(IDENTITY_3))
	testing.expect(t, !mat3_is_finite(scaled_3(IDENTITY_3, math.INF_F32)))
	testing.expect(t, !mat3_is_finite(scaled_3(IDENTITY_3, math.NEG_INF_F32)))
	testing.expect(t, !mat3_is_finite(scaled_3(IDENTITY_3, math.nan_f32())))
}

// matrix[4, 4]f32

ARRAY1X16 :: [16]f32{1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0}

@(test)
port__mat4__mat4__test_const :: proc(t: ^testing.T) {
	testkit.begin(t)
	m0 := mat4_from_cols({1.0, 2.0, 3.0, 4.0}, {5.0, 6.0, 7.0, 8.0}, {9.0, 10.0, 11.0, 12.0}, {13.0, 14.0, 15.0, 16.0})
	m1 := mat4_from_cols_array(ARRAY1X16)

	testing.expect_value(t, ARRAY1X16, mat4_to_cols_array(m0))
	testing.expect_value(t, ARRAY1X16, mat4_to_cols_array(m1))
}

@(test)
port__mat4__mat4__test_mat4_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		MAT4_IDENTITY,
		mat4_from_cols_array({1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1.}),
	)
	identity := MAT4_IDENTITY
	testing.expect_value(t, identity, mat4_mul_mat4(identity, identity))
}

@(test)
port__mat4__mat4__test_mat4_from_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := mat4_from_cols({1.0, 2.0, 3.0, 4.0}, {5.0, 6.0, 7.0, 8.0}, {9.0, 10.0, 11.0, 12.0}, {13.0, 14.0, 15.0, 16.0})
	d := mat4_to_cols_array(b)
	f := mat4_from_cols_array(d)
	testing.expect_value(t, b, f)
}

@(test)
port__mat4__mat4__test_mat4_translation :: proc(t: ^testing.T) {
	testkit.begin(t)
	translate := mat4_from_translation({1.0, 2.0, 3.0})
	testing.expect_value(
		t,
		mat4_from_cols({1.0, 0.0, 0.0, 0.0}, {0.0, 1.0, 0.0, 0.0}, {0.0, 0.0, 1.0, 0.0}, {1.0, 2.0, 3.0, 1.0}),
		translate,
	)
}

@(test)
port__mat4__mat4__test_from_mat3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m3 := mat3_from_cols({1.0, 2.0, 3.0}, {4.0, 5.0, 6.0}, {7.0, 8.0, 9.0})
	m4 := mat4_from_mat3(m3)
	testing.expect_value(
		t,
		mat4_from_cols({1.0, 2.0, 3.0, 0.0}, {4.0, 5.0, 6.0, 0.0}, {7.0, 8.0, 9.0, 0.0}, {0.0, 0.0, 0.0, 1.0}),
		m4,
	)
}

@(test)
port__mat4__mat4__test_mat4_transform3d :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := mat4_from_scale_rotation_translation({0.5, 1.5, 2.0}, rotation_x_quat(deg(90.0)), {1.0, 2.0, 3.0})

	result3 := mat4_transform_point3(m, VEC3_Y)
	testkit.expect_abs_diff_eq(t, [3]f32{1.0, 2.0, 4.5}, result3, f32(1.0e-6))
	y := VEC3_Y
	testkit.expect_abs_diff_eq(t, result3, mat4_mul_vec4(m, [4]f32{y.x, y.y, y.z, 1.0}).xyz, EPSILON)
}

@(test)
port__mat4__mat4__test_from_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := mat4_from_scale({2.0, 4.0, 8.0})
	c := mat4_cols(m)
	testkit.expect_abs_diff_eq(t, [4]f32{1, 0, 0, 0} * 2.0, c[0], EPSILON)
	testkit.expect_abs_diff_eq(t, [4]f32{0, 1, 0, 0} * 4.0, c[1], EPSILON)
	testkit.expect_abs_diff_eq(t, [4]f32{0, 0, 1, 0} * 8.0, c[2], EPSILON)
	testkit.expect_abs_diff_eq(t, [4]f32{0, 0, 0, 1}, c[3], EPSILON)
	testkit.expect_abs_diff_eq(t, mat4_transform_point3(m, {1.0, 1.0, 1.0}), [3]f32{2.0, 4.0, 8.0}, EPSILON)
}

@(test)
port__mat4__mat4__test_mat4_det :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, f32(0.0), mat4_determinant(matrix[4, 4]f32{}))
	testing.expect_value(t, f32(1.0), mat4_determinant(MAT4_IDENTITY))
	testing.expect_value(t, f32(1.0), mat4_determinant(mat4_from_rotation_x(deg(90.0))))
	testing.expect_value(t, f32(1.0), mat4_determinant(mat4_from_rotation_y(deg(180.0))))
	testing.expect_value(t, f32(1.0), mat4_determinant(mat4_from_rotation_z(deg(270.0))))
	testing.expect_value(t, f32(2.0 * 2.0 * 2.0), mat4_determinant(mat4_from_scale({2.0, 2.0, 2.0})))
	testing.expect_value(
		t,
		f32(1.0),
		mat4_determinant(
			mat4_from_cols({0.0, 0.0, 0.0, 1.0}, {1.0, 0.0, 0.0, 0.0}, {0.0, 0.0, 1.0, 0.0}, {0.0, 1.0, 0.0, 0.0}),
		),
	)
}

@(test)
port__mat4__mat4__test_mat4_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	m0 := mat4_from_cols_array(ARRAY1X16)

	testkit.expect_abs_diff_eq(t, m0, mat4_mul_mat4(m0, MAT4_IDENTITY), EPSILON)
	testkit.expect_abs_diff_eq(t, m0, mat4_mul_mat4(m0, MAT4_IDENTITY), EPSILON)
	testkit.expect_abs_diff_eq(t, m0, mat4_mul_mat4(MAT4_IDENTITY, m0), EPSILON)
}

// quaternion128

@(test)
port__quat__quat__test_new :: proc(t: ^testing.T) {
	testkit.begin(t)
	ytheta := deg(45.0)
	q0 := rotation_y_quat(ytheta)

	s, c := support.sin_cos(ytheta * 0.5)
	v1 := [4]f32{0.0, s, 0.0, c}
	testing.expect_value(t, vec4_from_quat(q0), vec4_from_quat(quat_from_vec4(v1)))
	q1 := quat_from_vec4(v1)
	testing.expect_value(t, v1, vec4_from_quat(q1))

	testing.expect_value(t, vec4_from_quat(q0), vec4_from_quat(quat_from_xyzw(v1.x, v1.y, v1.z, v1.w)))
}

@(test)
port__quat__quat__test_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	identity := QUAT_IDENTITY
	testkit.expect_abs_diff_eq(t, quat_length_squared(identity), 1.0, f32(2e-4))
	testing.expect_value(t, vec4_from_quat(identity), vec4_from_quat(quat_from_xyzw(0.0, 0.0, 0.0, 1.0)))
}

@(test)
port__quat__quat__test_funcs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The f64 quaternion of the same angles, rounded to f32: the asserts are
	// approximate.
	d := d_quat_from_euler(.YXZ, f64(deg(45.0)), f64(deg(180.0)), f64(deg(90.0)))
	q0 := quat_from_xyzw(f32(d.x), f32(d.y), f32(d.z), f32(d.w))
	testkit.expect_abs_diff_eq(t, quat_length_squared(q0), 1.0, EPSILON)
	testkit.expect_abs_diff_eq(t, vec4_from_quat(q0), vec4_from_quat(quat_normalize(q0)), EPSILON)

	q1 := quat_from_vec4(vec4_from_quat(q0) * 2.0)
	testkit.expect_abs_diff_eq(t, quat_length_squared(q1), 4.0, f32(1.0e-6))
	testkit.expect_abs_diff_eq(t, vec4_from_quat(q0), vec4_from_quat(quat_normalize(q1)), EPSILON)
}
