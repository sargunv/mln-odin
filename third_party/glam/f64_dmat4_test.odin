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

// Golden replay (testdata/README.md): every row's inputs through this package,
// its outputs compared bit for bit with the oracle's. Two NaNs match whatever
// their payload and sign (README.md says why).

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

// Runs `row` over every data line of `testdata/<file>`.
replay :: proc(t: ^testing.T, file: string, row: proc(r: ^Replay) -> bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", file}, context.temp_allocator))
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
			testing.expectf(t, r.next == len(r.ins), "%s:%d: %d inputs left unread", file, line, len(r.ins) - r.next)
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

// Whether two tokens are a NaN of the token's width: 16 hex digits for an
// f64, 8 for an f32.
is_nan_token :: proc(tok: string) -> bool {
	bits := strconv.parse_u64_of_base(tok, 16) or_return
	switch len(tok) {
	case 16:
		x := transmute(f64)bits
		return x != x
	case 8:
		x := transmute(f32)u32(bits)
		return x != x
	}
	return false
}

tokens_match :: proc(expected, got: []string) -> bool {
	if len(expected) != len(got) {
		return false
	}
	for e, i in expected {
		if testkit.golden_text(got[i], e) {
			continue
		}
		if !(len(e) == len(got[i]) && is_nan_token(e) && is_nan_token(got[i])) {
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

in_f64 :: proc(r: ^Replay) -> f64 {
	tok := in_token(r)
	bits, ok := strconv.parse_u64_of_base(tok, 16)
	testing.expectf(r.t, ok && len(tok) == 16, "%s:%d: bad f64 token %q", r.file, r.line, tok)
	return transmute(f64)bits
}

in_index :: proc(r: ^Replay, n: int) -> int {
	tok := in_token(r)
	index, ok := strconv.parse_u64_of_base(tok, 16)
	testing.expectf(r.t, ok && len(tok) == 16 && index < u64(n), "%s:%d: bad index token %q", r.file, r.line, tok)
	return int(index) if index < u64(n) else 0
}

in_v2 :: proc(r: ^Replay) -> [2]f64 {
	x := in_f64(r)
	y := in_f64(r)
	return {x, y}
}

in_v3 :: proc(r: ^Replay) -> [3]f64 {
	x := in_f64(r)
	y := in_f64(r)
	z := in_f64(r)
	return {x, y, z}
}

in_v4 :: proc(r: ^Replay) -> [4]f64 {
	x := in_f64(r)
	y := in_f64(r)
	z := in_f64(r)
	w := in_f64(r)
	return {x, y, z, w}
}

in_q :: proc(r: ^Replay) -> quaternion256 {
	v := in_v4(r)
	return quaternion(x = v.x, y = v.y, z = v.z, w = v.w)
}

// A matrix's elements in column-major order.
in_m2 :: proc(r: ^Replay) -> matrix[2, 2]f64 {
	x_axis := in_v2(r)
	y_axis := in_v2(r)
	return d_mat2_from_cols(x_axis, y_axis)
}

in_m3 :: proc(r: ^Replay) -> matrix[3, 3]f64 {
	x_axis := in_v3(r)
	y_axis := in_v3(r)
	z_axis := in_v3(r)
	return d_mat3_from_cols(x_axis, y_axis, z_axis)
}

in_m4 :: proc(r: ^Replay) -> matrix[4, 4]f64 {
	x_axis := in_v4(r)
	y_axis := in_v4(r)
	z_axis := in_v4(r)
	w_axis := in_v4(r)
	return d_mat4_from_cols(x_axis, y_axis, z_axis, w_axis)
}

out_hex :: proc(r: ^Replay, bits_: u64, digits: int) {
	hex := "0123456789abcdef"
	buf: [16]u8
	bits_ := bits_
	for i := digits - 1; i >= 0; i -= 1 {
		buf[i] = hex[bits_ & 0xf]
		bits_ >>= 4
	}
	append(&r.outs, strings.clone(string(buf[:digits]), context.temp_allocator))
}

out_f64 :: proc(r: ^Replay, x: f64) {
	out_hex(r, transmute(u64)x, 16)
}

out_f32 :: proc(r: ^Replay, x: f32) {
	out_hex(r, u64(transmute(u32)x), 8)
}

out_bool :: proc(r: ^Replay, x: bool) {
	append(&r.outs, "true" if x else "false")
}

out_v2 :: proc(r: ^Replay, v: [2]f64) {
	out_f64(r, v.x)
	out_f64(r, v.y)
}

out_v3 :: proc(r: ^Replay, v: [3]f64) {
	out_f64(r, v.x)
	out_f64(r, v.y)
	out_f64(r, v.z)
}

out_v4 :: proc(r: ^Replay, v: [4]f64) {
	out_f64(r, v.x)
	out_f64(r, v.y)
	out_f64(r, v.z)
	out_f64(r, v.w)
}

out_m2 :: proc(r: ^Replay, m: matrix[2, 2]f64) {
	out_v2(r, m[0])
	out_v2(r, m[1])
}

out_m3 :: proc(r: ^Replay, m: matrix[3, 3]f64) {
	out_v3(r, m[0])
	out_v3(r, m[1])
	out_v3(r, m[2])
}

out_m4 :: proc(r: ^Replay, m: matrix[4, 4]f64) {
	for x in d_mat4_to_cols_array(m) {
		out_f64(r, x)
	}
}

out_m4_f32 :: proc(r: ^Replay, m: matrix[4, 4]f32) {
	for col in 0 ..< 4 {
		for row in 0 ..< 4 {
			out_f32(r, m[row, col])
		}
	}
}

out_none :: proc(r: ^Replay) {
	append(&r.outs, "none")
}

dmat_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "dmat2_determinant":
		out_f64(r, d_mat2_determinant(in_m2(r)))
	case "dmat2_inverse":
		out_m2(r, d_mat2_inverse(in_m2(r)))
	case "dmat2_is_finite":
		out_bool(r, d_mat2_is_finite(in_m2(r)))
	case "dmat2_mul_vec2":
		m := in_m2(r)
		out_v2(r, d_mat2_mul_vec2(m, in_v2(r)))
	case "dmat3_from_rotation_x":
		out_m3(r, d_mat3_from_rotation_x(in_f64(r)))
	case "dmat3_from_rotation_y":
		out_m3(r, d_mat3_from_rotation_y(in_f64(r)))
	case "dmat3_from_rotation_z":
		out_m3(r, d_mat3_from_rotation_z(in_f64(r)))
	case "dmat3_inverse_or_zero":
		out_m3(r, d_mat3_inverse_or_zero(in_m3(r)))
	case "dmat3_is_finite":
		out_bool(r, d_mat3_is_finite(in_m3(r)))
	case "dmat3_mul_vec3":
		m := in_m3(r)
		out_v3(r, d_mat3_mul_vec3(m, in_v3(r)))
	case "dmat3_mul_mat3":
		a := in_m3(r)
		out_m3(r, d_mat3_mul_mat3(a, in_m3(r)))
	case "dmat3_row":
		m := in_m3(r)
		out_v3(r, d_mat3_row(m, in_index(r, 3)))
	case "dmat3_transpose":
		out_m3(r, d_mat3_transpose(in_m3(r)))
	case "dmat4_as_mat4":
		out_m4_f32(r, d_mat4_as_mat4(in_m4(r)))
	case "dmat4_col":
		m := in_m4(r)
		out_v4(r, m[in_index(r, 4)])
	case "dmat4_row":
		m := in_m4(r)
		out_v4(r, d_mat4_row(m, in_index(r, 4)))
	case "dmat4_set_row":
		m := in_m4(r)
		index := in_index(r, 4)
		d_mat4_set_row(&m, index, in_v4(r))
		out_m4(r, m)
	case "dmat4_to_cols_array":
		for x in d_mat4_to_cols_array(in_m4(r)) {
			out_f64(r, x)
		}
	case "dmat4_from_quat":
		out_m4(r, d_mat4_from_quat(in_q(r)))
	case "dmat4_from_rotation_x":
		out_m4(r, d_mat4_from_rotation_x(in_f64(r)))
	case "dmat4_from_rotation_y":
		out_m4(r, d_mat4_from_rotation_y(in_f64(r)))
	case "dmat4_from_rotation_z":
		out_m4(r, d_mat4_from_rotation_z(in_f64(r)))
	case "dmat4_from_scale":
		out_m4(r, d_mat4_from_scale(in_v3(r)))
	case "dmat4_from_translation":
		out_m4(r, d_mat4_from_translation(in_v3(r)))
	case "dmat4_inverse":
		out_m4(r, d_mat4_inverse(in_m4(r)))
	case "dmat4_try_inverse":
		inverse, ok := d_mat4_try_inverse(in_m4(r))
		if ok {
			out_m4(r, inverse)
		} else {
			out_none(r)
		}
	case "dmat4_is_finite":
		out_bool(r, d_mat4_is_finite(in_m4(r)))
	case "dmat4_mul_vec4":
		m := in_m4(r)
		out_v4(r, d_mat4_mul_vec4(m, in_v4(r)))
	case "dmat4_mul_mat4":
		a := in_m4(r)
		out_m4(r, d_mat4_mul_mat4(a, in_m4(r)))
	case "dmat4_mul_scalar":
		m := in_m4(r)
		s := in_f64(r)
		product := d_mat4_mul_scalar(m, s)
		testing.expectf(
			r.t,
			product == s * m || d_mat4_is_nan(product),
			"%s:%d: `s * m` differs from d_mat4_mul_scalar",
			r.file,
			r.line,
		)
		out_m4(r, product)
	case "dmat4_project_point3":
		m := in_m4(r)
		out_v3(r, d_mat4_project_point3(m, in_v3(r)))
	case "dmat4_transform_point3":
		m := in_m4(r)
		out_v3(r, d_mat4_transform_point3(m, in_v3(r)))
	case "opengl_perspective":
		fov := in_f64(r)
		aspect := in_f64(r)
		near := in_f64(r)
		far := in_f64(r)
		out_m4(r, opengl_perspective(fov, aspect, near, far))
	case "opengl_orthographic":
		left := in_f64(r)
		right := in_f64(r)
		bottom := in_f64(r)
		top := in_f64(r)
		near := in_f64(r)
		far := in_f64(r)
		out_m4(r, opengl_orthographic(left, right, bottom, top, near, far))
	case:
		return false
	}
	return true
}

@(test)
port__f64__dmat__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "dmat.tsv", dmat_row)
}

// The bound of the approximate comparisons below.
F32_EPSILON :: f64(1.1920929e-07)

// `angle` degrees in radians.
deg :: proc(angle: f64) -> f64 {
	return angle * (math.PI / 180.0)
}

// The rotation by `angle`.
d_mat2_from_angle :: proc(angle: f64) -> matrix[2, 2]f64 {
	sin, cos := support.sin_cos(angle)
	return d_mat2_from_cols({cos, sin}, {-sin, cos})
}

d_mat2_from_diagonal :: proc(diagonal: [2]f64) -> matrix[2, 2]f64 {
	return d_mat2_from_cols({diagonal.x, 0.0}, {0.0, diagonal.y})
}

d_mat2_mul_mat2 :: proc(m, rhs: matrix[2, 2]f64) -> matrix[2, 2]f64 {
	return d_mat2_from_cols(d_mat2_mul_vec2(m, rhs[0]), d_mat2_mul_vec2(m, rhs[1]))
}

d_mat3_from_diagonal :: proc(diagonal: [3]f64) -> matrix[3, 3]f64 {
	return d_mat3_from_cols({diagonal.x, 0.0, 0.0}, {0.0, diagonal.y, 0.0}, {0.0, 0.0, diagonal.z})
}

d_mat4_from_diagonal :: proc(diagonal: [4]f64) -> matrix[4, 4]f64 {
	return d_mat4_from_cols(
		{diagonal.x, 0.0, 0.0, 0.0},
		{0.0, diagonal.y, 0.0, 0.0},
		{0.0, 0.0, diagonal.z, 0.0},
		{0.0, 0.0, 0.0, diagonal.w},
	)
}

d_mat4_is_nan :: proc(m: matrix[4, 4]f64) -> bool {
	return d_vec4_is_nan(m[0]) || d_vec4_is_nan(m[1]) || d_vec4_is_nan(m[2]) || d_vec4_is_nan(m[3])
}

NAN :: 0h7ff8_0000_0000_0000
INFINITY :: 0h7ff0_0000_0000_0000
NEG_INFINITY :: 0hfff0_0000_0000_0000
// The smallest normal f64.
F64_MIN_POSITIVE :: 0h0010_0000_0000_0000

D_VEC2_X :: [2]f64{1, 0}
D_VEC2_Y :: [2]f64{0, 1}
D_VEC2_NEG_X :: [2]f64{-1, 0}
D_VEC4_Z :: [4]f64{0, 0, 1, 0}
D_VEC4_W :: [4]f64{0, 0, 0, 1}
D_MAT3_ZERO :: matrix[3, 3]f64{}
D_MAT4_ZERO :: matrix[4, 4]f64{}
D_MAT4_IDENTITY :: linalg.MATRIX4F64_IDENTITY
D_QUAT_IDENTITY :: linalg.QUATERNIONF64_IDENTITY
D_MAT2_NAN :: matrix[2, 2]f64{
	NAN, NAN,
	NAN, NAN,
}
D_MAT3_NAN :: matrix[3, 3]f64{
	NAN, NAN, NAN,
	NAN, NAN, NAN,
	NAN, NAN, NAN,
}
D_MAT2_IDENTITY :: (matrix[2, 2]f64)(1)
D_MAT2_ZERO :: matrix[2, 2]f64{}
D_MAT3_IDENTITY :: (matrix[3, 3]f64)(1)

// Column major.
ARRAY1X16 :: [16]f64{1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0}

array4x4 :: proc() -> matrix[4, 4]f64 {
	return d_mat4_from_cols(
		{1.0, 2.0, 3.0, 4.0},
		{5.0, 6.0, 7.0, 8.0},
		{9.0, 10.0, 11.0, 12.0},
		{13.0, 14.0, 15.0, 16.0},
	)
}

array3x3 :: proc() -> matrix[3, 3]f64 {
	return d_mat3_from_cols({1.0, 2.0, 3.0}, {4.0, 5.0, 6.0}, {7.0, 8.0, 9.0})
}

// matrix[2, 2]f64

@(test)
port__mat2__dmat2__test_mat2_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !d_mat2_is_finite(D_MAT2_NAN))
}

@(test)
port__mat2__dmat2__test_mat2_mul :: proc(t: ^testing.T) {
	testkit.begin(t)
	mat_a := d_mat2_from_angle(deg(90.0))

	res_a := d_mat2_mul_vec2(mat_a, D_VEC2_Y)
	testkit.expect_abs_diff_eq(t, [2]f64{-1.0, 0.0}, res_a, F32_EPSILON)

	res_a = d_mat2_mul_vec2(mat_a, D_VEC2_Y)
	testkit.expect_abs_diff_eq(t, [2]f64{-1.0, 0.0}, res_a, F32_EPSILON)

	res_a = d_mat2_mul_vec2(mat_a, D_VEC2_Y)
	testkit.expect_abs_diff_eq(t, [2]f64{-1.0, 0.0}, res_a, F32_EPSILON)

	res_a = d_mat2_mul_vec2(mat_a, D_VEC2_Y)
	testkit.expect_abs_diff_eq(t, [2]f64{-1.0, 0.0}, res_a, F32_EPSILON)

	res_b := d_mat2_mul_vec2(mat_a, D_VEC2_X)
	testkit.expect_abs_diff_eq(t, [2]f64{0.0, 1.0}, res_b, F32_EPSILON)

	res_b = d_mat2_mul_vec2(mat_a, D_VEC2_X)
	testkit.expect_abs_diff_eq(t, [2]f64{0.0, 1.0}, res_b, F32_EPSILON)

	res_b = d_mat2_mul_vec2(mat_a, D_VEC2_X)
	testkit.expect_abs_diff_eq(t, [2]f64{0.0, 1.0}, res_b, F32_EPSILON)

	res_b = d_mat2_mul_vec2(mat_a, D_VEC2_X)
	testkit.expect_abs_diff_eq(t, [2]f64{0.0, 1.0}, res_b, F32_EPSILON)
}

@(test)
port__mat2__dmat2__test_mat2_mul_vec2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := d_mat2_from_angle(deg(90.0))
	testkit.expect_abs_diff_eq(t, D_VEC2_NEG_X, d_mat2_mul_vec2(m, D_VEC2_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC2_NEG_X, d_mat2_mul_vec2(m, D_VEC2_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC2_NEG_X, d_mat2_mul_vec2(m, D_VEC2_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC2_NEG_X, d_mat2_mul_vec2(m, D_VEC2_Y), F32_EPSILON)

	testkit.expect_abs_diff_eq(t, D_VEC2_NEG_X, d_mat2_mul_vec2(m, D_VEC2_Y), F32_EPSILON)
}

@(test)
port__mat2__dmat2__test_from_diagonal :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := d_mat2_from_diagonal({2, 4})
	testing.expect_value(t, d_mat2_from_cols({2, 0}, {0, 4}), m)
	testkit.expect_abs_diff_eq(t, d_mat2_mul_vec2(m, {1.0, 1.0}), [2]f64{2.0, 4.0}, F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC2_X * 2.0, m[0], F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC2_Y * 4.0, m[1], F32_EPSILON)
}

@(test)
port__mat2__dmat2__test_mat2_det :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, 0.0, d_mat2_determinant(D_MAT2_ZERO))
	testing.expect_value(t, 1.0, d_mat2_determinant(D_MAT2_IDENTITY))
	testing.expect_value(t, 1.0, d_mat2_determinant(d_mat2_from_angle(deg(90.0))))
	testing.expect_value(t, 1.0, d_mat2_determinant(d_mat2_from_angle(deg(180.0))))
	testing.expect_value(t, 1.0, d_mat2_determinant(d_mat2_from_angle(deg(270.0))))
	testing.expect_value(t, 2.0 * 2.0, d_mat2_determinant(d_mat2_from_diagonal({2.0, 2.0})))
	testing.expect_value(t, 1.0 * 4.0 - 2.0 * 3.0, d_mat2_determinant(d_mat2_from_cols({1.0, 2.0}, {3.0, 4.0})))
}

@(test)
port__mat2__dmat2__test_mat2_inverse :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, D_MAT2_IDENTITY, d_mat2_inverse(D_MAT2_IDENTITY))

	rot := d_mat2_from_angle(deg(90.0))
	rot_inv := d_mat2_inverse(rot)
	testkit.expect_abs_diff_eq(t, D_MAT2_IDENTITY, d_mat2_mul_mat2(rot, rot_inv), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_MAT2_IDENTITY, d_mat2_mul_mat2(rot_inv, rot), F32_EPSILON)

	scale := d_mat2_from_diagonal({4.0, 5.0})
	scale_inv := d_mat2_inverse(scale)
	testkit.expect_abs_diff_eq(t, D_MAT2_IDENTITY, d_mat2_mul_mat2(scale, scale_inv), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_MAT2_IDENTITY, d_mat2_mul_mat2(scale_inv, scale), F32_EPSILON)

	m := d_mat2_mul_mat2(scale, rot)
	m_inv := d_mat2_inverse(m)
	testkit.expect_abs_diff_eq(t, D_MAT2_IDENTITY, d_mat2_mul_mat2(m, m_inv), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_MAT2_IDENTITY, d_mat2_mul_mat2(m_inv, m), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m_inv, d_mat2_mul_mat2(rot_inv, scale_inv), F32_EPSILON)
}

@(test)
port__mat2__dmat2__test_mat2_is_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, d_mat2_is_finite(D_MAT2_IDENTITY))
	testing.expect(t, !d_mat2_is_finite(D_MAT2_IDENTITY * INFINITY))
	testing.expect(t, !d_mat2_is_finite(D_MAT2_IDENTITY * NEG_INFINITY))
	testing.expect(t, !d_mat2_is_finite(D_MAT2_IDENTITY * NAN))
}

// matrix[3, 3]f64

@(test)
port__mat3__dmat3__test_inverse_tiny_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A subnormal determinant makes `1.0 / det` overflow to infinity; the
	// fallible inverse reports this instead of returning inf.
	tiny: f64 = F64_MIN_POSITIVE / 8.0
	m := d_mat3_from_diagonal({tiny, 1.0, 1.0})
	testing.expect_value(t, d_mat3_inverse_or_zero(m), D_MAT3_ZERO)
}

@(test)
port__mat3__dmat3__test_inverse_cofactor_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The determinant and its reciprocal are finite, but a cofactor
	// overflows, so the resulting inverse is not finite.
	a: f64 = math.sqrt(f64(math.F64_MAX)) * 2.0
	m := d_mat3_from_diagonal({a, a, 1.0 / a})
	testing.expect_value(t, d_mat3_inverse_or_zero(m), D_MAT3_ZERO)
}

@(test)
port__mat3__dmat3__test_mat3_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !d_mat3_is_finite(D_MAT3_NAN))
}

@(test)
port__mat3__dmat3__test_mat3_accessors :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := D_MAT3_ZERO
	m[0] = {1.0, 2.0, 3.0}
	m[1] = {4.0, 5.0, 6.0}
	m[2] = {7.0, 8.0, 9.0}
	testing.expect_value(t, array3x3(), m)
	testing.expect_value(t, [3]f64{1.0, 2.0, 3.0}, m[0])
	testing.expect_value(t, [3]f64{4.0, 5.0, 6.0}, m[1])
	testing.expect_value(t, [3]f64{7.0, 8.0, 9.0}, m[2])

	testing.expect_value(t, [3]f64{1.0, 2.0, 3.0}, m[0])
	testing.expect_value(t, [3]f64{4.0, 5.0, 6.0}, m[1])
	testing.expect_value(t, [3]f64{7.0, 8.0, 9.0}, m[2])

	testing.expect_value(t, [3]f64{1.0, 4.0, 7.0}, d_mat3_row(m, 0))
	testing.expect_value(t, [3]f64{2.0, 5.0, 8.0}, d_mat3_row(m, 1))
	testing.expect_value(t, [3]f64{3.0, 6.0, 9.0}, d_mat3_row(m, 2))

	m[0] = m[0].zyx
	m[1] = m[1].zyx
	m[2] = m[2].zyx
	testing.expect_value(t, [3]f64{3.0, 2.0, 1.0}, m[0])
	testing.expect_value(t, [3]f64{6.0, 5.0, 4.0}, m[1])
	testing.expect_value(t, [3]f64{9.0, 8.0, 7.0}, m[2])
}

@(test)
port__mat3__dmat3__test_mat3_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The same matrix in row major order is [1.0, 4.0, 7.0, 2.0, 5.0, 8.0, 3.0,
	// 6.0, 9.0].
	m := array3x3()

	// rows are just the columns of the transpose
	mt := d_mat3_transpose(m)
	testing.expect_value(t, d_mat3_row(m, 0), mt[0])
	testing.expect_value(t, d_mat3_row(m, 1), mt[1])
	testing.expect_value(t, d_mat3_row(m, 2), mt[2])
}

@(test)
port__mat3__dmat3__test_mat3_from_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := array3x3()
	b := d_mat3_from_cols({1.0, 2.0, 3.0}, {4.0, 5.0, 6.0}, {7.0, 8.0, 9.0})
	testing.expect_value(t, a, b)
	c := d_mat3_from_cols({1.0, 2.0, 3.0}, {4.0, 5.0, 6.0}, {7.0, 8.0, 9.0})
	testing.expect_value(t, a, c)
}

@(test)
port__mat3__dmat3__test_mat3_transpose :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := d_mat3_from_cols({1.0, 2.0, 3.0}, {4.0, 5.0, 6.0}, {7.0, 8.0, 9.0})
	mt := d_mat3_transpose(m)
	testing.expect_value(t, [3]f64{1.0, 4.0, 7.0}, mt[0])
	testing.expect_value(t, [3]f64{2.0, 5.0, 8.0}, mt[1])
	testing.expect_value(t, [3]f64{3.0, 6.0, 9.0}, mt[2])
}

@(test)
port__mat3__dmat3__test_mat3_inverse :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, D_MAT3_ZERO, d_mat3_inverse_or_zero(D_MAT3_ZERO))
	testing.expect_value(t, D_MAT3_IDENTITY, d_mat3_inverse_or_zero(D_MAT3_IDENTITY))
}

@(test)
port__mat3__dmat3__test_mat3_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	m0 := array3x3()
	m0x2 := d_mat3_from_cols({2.0, 4.0, 6.0}, {8.0, 10.0, 12.0}, {14.0, 16.0, 18.0})
	m0_neg := d_mat3_from_cols({-1.0, -2.0, -3.0}, {-4.0, -5.0, -6.0}, {-7.0, -8.0, -9.0})

	testing.expect_value(t, m0x2, m0 * 2.0)
	testing.expect_value(t, m0x2, 2.0 * m0)
	testing.expect_value(t, m0x2, m0 + m0)
	testing.expect_value(t, D_MAT3_ZERO, m0 - m0)
	testing.expect_value(t, m0_neg, -m0)

	testkit.expect_abs_diff_eq(t, m0, d_mat3_mul_mat3(m0, D_MAT3_IDENTITY), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat3_mul_mat3(m0, D_MAT3_IDENTITY), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat3_mul_mat3(D_MAT3_IDENTITY, m0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat3_mul_mat3(D_MAT3_IDENTITY, m0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat3_mul_mat3(D_MAT3_IDENTITY, m0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat3_mul_mat3(D_MAT3_IDENTITY, m0), F32_EPSILON)

	m1 := m0
	m1 *= 2.0
	testing.expect_value(t, m0x2, m1)

	m1 = m0
	m1 += m0
	testing.expect_value(t, m0x2, m1)

	m1 = m0
	m1 -= m0
	testing.expect_value(t, D_MAT3_ZERO, m1)

	m1 = D_MAT3_IDENTITY
	m1 = d_mat3_mul_mat3(m1, m0)
	testing.expect_value(t, m0, m1)
}

@(test)
port__mat3__dmat3__test_mat3_is_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, d_mat3_is_finite(D_MAT3_IDENTITY))
	testing.expect(t, !d_mat3_is_finite(D_MAT3_IDENTITY * INFINITY))
	testing.expect(t, !d_mat3_is_finite(D_MAT3_IDENTITY * NEG_INFINITY))
	testing.expect(t, !d_mat3_is_finite(D_MAT3_IDENTITY * NAN))
}

// matrix[4, 4]f64

@(test)
port__mat4__dmat4__test_inverse_tiny_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A subnormal determinant makes `1.0 / det` overflow to infinity; the
	// fallible inverse reports this instead of returning inf.
	tiny: f64 = F64_MIN_POSITIVE / 8.0
	m := d_mat4_from_diagonal({tiny, 1.0, 1.0, 1.0})
	_, ok := d_mat4_try_inverse(m)
	testing.expect(t, !ok)
}

@(test)
port__mat4__dmat4__test_inverse_cofactor_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The determinant and its reciprocal are finite, but a 3x3 minor
	// cofactor overflows, so the resulting inverse is not finite.
	a: f64 = math.sqrt(f64(math.F64_MAX)) * 2.0
	m := d_mat4_from_diagonal({a, a, 1.0 / a, 1.0})
	_, ok := d_mat4_try_inverse(m)
	testing.expect(t, !ok)
}

@(test)
port__mat4__dmat4__test_const :: proc(t: ^testing.T) {
	testkit.begin(t)
	M0 :: proc() -> matrix[4, 4]f64 {
		return d_mat4_from_cols(
			{1.0, 2.0, 3.0, 4.0},
			{5.0, 6.0, 7.0, 8.0},
			{9.0, 10.0, 11.0, 12.0},
			{13.0, 14.0, 15.0, 16.0},
		)
	}

	testing.expect_value(t, ARRAY1X16, d_mat4_to_cols_array(M0()))
}

@(test)
port__mat4__dmat4__test_mat4_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		D_MAT4_IDENTITY,
		d_mat4_from_cols({1.0, 0.0, 0.0, 0.0}, {0.0, 1.0, 0.0, 0.0}, {0.0, 0.0, 1.0, 0.0}, {0.0, 0.0, 0.0, 1.0}),
	)
	identity := D_MAT4_IDENTITY
	testing.expect_value(t, identity, d_mat4_mul_mat4(identity, identity))
	testing.expect_value(t, identity, d_mat4_from_diagonal({1, 1, 1, 1}))
}

@(test)
port__mat4__dmat4__test_mat4_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan := matrix[4, 4]f64{
		NAN, NAN, NAN, NAN,
		NAN, NAN, NAN, NAN,
		NAN, NAN, NAN, NAN,
		NAN, NAN, NAN, NAN,
	}
	testing.expect(t, !d_mat4_is_finite(nan))
}

@(test)
port__mat4__dmat4__test_mat4_accessors :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := D_MAT4_ZERO
	m[0] = {1.0, 2.0, 3.0, 4.0}
	m[1] = {5.0, 6.0, 7.0, 8.0}
	m[2] = {9.0, 10.0, 11.0, 12.0}
	m[3] = {13.0, 14.0, 15.0, 16.0}
	testing.expect_value(t, array4x4(), m)
	testing.expect_value(t, [4]f64{1.0, 2.0, 3.0, 4.0}, m[0])
	testing.expect_value(t, [4]f64{5.0, 6.0, 7.0, 8.0}, m[1])
	testing.expect_value(t, [4]f64{9.0, 10.0, 11.0, 12.0}, m[2])
	testing.expect_value(t, [4]f64{13.0, 14.0, 15.0, 16.0}, m[3])

	testing.expect_value(t, [4]f64{1.0, 2.0, 3.0, 4.0}, m[0])
	testing.expect_value(t, [4]f64{5.0, 6.0, 7.0, 8.0}, m[1])
	testing.expect_value(t, [4]f64{9.0, 10.0, 11.0, 12.0}, m[2])
	testing.expect_value(t, [4]f64{13.0, 14.0, 15.0, 16.0}, m[3])

	testing.expect_value(t, [4]f64{1.0, 5.0, 9.0, 13.0}, d_mat4_row(m, 0))
	testing.expect_value(t, [4]f64{2.0, 6.0, 10.0, 14.0}, d_mat4_row(m, 1))
	testing.expect_value(t, [4]f64{3.0, 7.0, 11.0, 15.0}, d_mat4_row(m, 2))
	testing.expect_value(t, [4]f64{4.0, 8.0, 12.0, 16.0}, d_mat4_row(m, 3))

	m[0] = m[0].wzyx
	m[1] = m[1].wzyx
	m[2] = m[2].wzyx
	m[3] = m[3].wzyx
	testing.expect_value(t, [4]f64{4.0, 3.0, 2.0, 1.0}, m[0])
	testing.expect_value(t, [4]f64{8.0, 7.0, 6.0, 5.0}, m[1])
	testing.expect_value(t, [4]f64{12.0, 11.0, 10.0, 9.0}, m[2])
	testing.expect_value(t, [4]f64{16.0, 15.0, 14.0, 13.0}, m[3])
}

@(test)
port__mat4__dmat4__test_mat4_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	// ARRAY1X16 is column major, so the same matrix in row major order is:
	// [1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15, 4, 8, 12, 16].
	m := array4x4()

	m2 := D_MAT4_ZERO
	d_mat4_set_row(&m2, 0, d_mat4_row(m, 0))
	d_mat4_set_row(&m2, 1, d_mat4_row(m, 1))
	d_mat4_set_row(&m2, 2, d_mat4_row(m, 2))
	d_mat4_set_row(&m2, 3, d_mat4_row(m, 3))
	testing.expect_value(t, m, m2)
}

@(test)
port__mat4__dmat4__test_mat4_from_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := array4x4()
	b := d_mat4_from_cols(
		{1.0, 2.0, 3.0, 4.0},
		{5.0, 6.0, 7.0, 8.0},
		{9.0, 10.0, 11.0, 12.0},
		{13.0, 14.0, 15.0, 16.0},
	)
	testing.expect_value(t, a, b)
	c := d_mat4_from_cols(
		{1.0, 2.0, 3.0, 4.0},
		{5.0, 6.0, 7.0, 8.0},
		{9.0, 10.0, 11.0, 12.0},
		{13.0, 14.0, 15.0, 16.0},
	)
	testing.expect_value(t, a, c)
	d := d_mat4_to_cols_array(b)
	testing.expect_value(t, ARRAY1X16, d)
}

@(test)
port__mat4__dmat4__test_mat4_translation :: proc(t: ^testing.T) {
	testkit.begin(t)
	translate := d_mat4_from_translation({1.0, 2.0, 3.0})
	testing.expect_value(
		t,
		d_mat4_from_cols({1.0, 0.0, 0.0, 0.0}, {0.0, 1.0, 0.0, 0.0}, {0.0, 0.0, 1.0, 0.0}, {1.0, 2.0, 3.0, 1.0}),
		translate,
	)
}

@(test)
port__mat4__dmat4__test_from_rotation :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_from_quat(D_QUAT_IDENTITY), F32_EPSILON)
}

@(test)
port__mat4__dmat4__test_mat4_transform3d :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := d_mat4_from_cols({8.0, 0.0, 0.0, 0.0}, {0.0, 4.0, 0.0, 0.0}, {0.0, 0.0, 2.0, 2.0}, {0.0, 0.0, 0.0, 0.0})
	testkit.expect_abs_diff_eq(t, [3]f64{4.0, 2.0, 1.0}, d_mat4_project_point3(m, {2.0, 2.0, 2.0}), F32_EPSILON)
}

@(test)
port__mat4__dmat4__test_from_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := d_mat4_from_scale({2.0, 4.0, 8.0})
	testkit.expect_abs_diff_eq(t, [4]f64{1, 0, 0, 0} * 2.0, m[0], F32_EPSILON)
	testkit.expect_abs_diff_eq(t, [4]f64{0, 1, 0, 0} * 4.0, m[1], F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC4_Z * 8.0, m[2], F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC4_W, m[3], F32_EPSILON)
	testkit.expect_abs_diff_eq(t, d_mat4_transform_point3(m, {1.0, 1.0, 1.0}), [3]f64{2.0, 4.0, 8.0}, F32_EPSILON)
}

@(test)
port__mat4__dmat4__test_mat4_inverse :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		_, ok := d_mat4_try_inverse(D_MAT4_ZERO)
		testing.expect(t, !ok)
	}
	{
		inverse, ok := d_mat4_try_inverse(D_MAT4_IDENTITY)
		testing.expect(t, ok)
		testing.expect_value(t, D_MAT4_IDENTITY, inverse)
	}
	testing.expect_value(t, D_MAT4_IDENTITY, d_mat4_inverse(D_MAT4_IDENTITY))

	rotz := d_mat4_from_rotation_z(deg(90.0))
	{
		_, ok := d_mat4_try_inverse(rotz)
		testing.expect(t, ok)
	}
	rotz_inv := d_mat4_inverse(rotz)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(rotz, rotz_inv), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(rotz_inv, rotz), F32_EPSILON)

	trans := d_mat4_from_translation({1.0, 2.0, 3.0})
	{
		_, ok := d_mat4_try_inverse(trans)
		testing.expect(t, ok)
	}
	trans_inv := d_mat4_inverse(trans)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(trans, trans_inv), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(trans_inv, trans), F32_EPSILON)

	scale := d_mat4_from_scale({4.0, 5.0, 6.0})
	{
		_, ok := d_mat4_try_inverse(scale)
		testing.expect(t, ok)
	}
	scale_inv := d_mat4_inverse(scale)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(scale, scale_inv), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(scale_inv, scale), F32_EPSILON)

	m := d_mat4_mul_mat4(d_mat4_mul_mat4(scale, rotz), trans)
	{
		_, ok := d_mat4_try_inverse(m)
		testing.expect(t, ok)
	}
	m_inv := d_mat4_inverse(m)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(m, m_inv), 1.0e-5)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(m_inv, m), 1.0e-5)
	testkit.expect_abs_diff_eq(t, m_inv, d_mat4_mul_mat4(d_mat4_mul_mat4(trans_inv, rotz_inv), scale_inv), 1.0e-6)

	// Make sure we can invert a "random" matrix:
	m = d_mat4_from_cols(
		{1.0, -0.3, 1.0, 1.0},
		{0.5, 0.6, 0.7, 0.8},
		{-0.9, -0.3, 0.0, 12.0},
		{0.13, 0.14, 0.15, 0.16},
	)
	m_inv = d_mat4_inverse(m)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(m, m_inv), 1.0e-5)
	testkit.expect_abs_diff_eq(t, D_MAT4_IDENTITY, d_mat4_mul_mat4(m_inv, m), 1.0e-5)
}

@(test)
port__mat4__dmat4__test_mat4_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	m0 := array4x4()
	m0x2 := d_mat4_from_cols(
		{2.0, 4.0, 6.0, 8.0},
		{10.0, 12.0, 14.0, 16.0},
		{18.0, 20.0, 22.0, 24.0},
		{26.0, 28.0, 30.0, 32.0},
	)
	m0_neg := d_mat4_from_cols(
		{-1.0, -2.0, -3.0, -4.0},
		{-5.0, -6.0, -7.0, -8.0},
		{-9.0, -10.0, -11.0, -12.0},
		{-13.0, -14.0, -15.0, -16.0},
	)

	testing.expect_value(t, m0x2, m0 * 2.0)
	testing.expect_value(t, m0x2, d_mat4_mul_scalar(m0, 2.0))

	testing.expect_value(t, m0x2, 2.0 * m0)

	testing.expect_value(t, m0x2, m0 + m0)

	testing.expect_value(t, D_MAT4_ZERO, m0 - m0)

	testing.expect_value(t, m0_neg, -m0)

	testkit.expect_abs_diff_eq(t, m0, d_mat4_mul_mat4(m0, D_MAT4_IDENTITY), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat4_mul_mat4(m0, D_MAT4_IDENTITY), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat4_mul_mat4(D_MAT4_IDENTITY, m0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat4_mul_mat4(D_MAT4_IDENTITY, m0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat4_mul_mat4(D_MAT4_IDENTITY, m0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, m0, d_mat4_mul_mat4(D_MAT4_IDENTITY, m0), F32_EPSILON)

	m1 := m0
	m1 *= 2.0
	testing.expect_value(t, m0x2, m1)

	m1 = m0
	m1 += m0
	testing.expect_value(t, m0x2, m1)

	m1 = m0
	m1 -= m0
	testing.expect_value(t, D_MAT4_ZERO, m1)

	m1 = D_MAT4_IDENTITY
	d_mat4_mul_assign(&m1, m0)
	testing.expect_value(t, m0, m1)
}

@(test)
port__mat4__dmat4__test_mat4_is_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, d_mat4_is_finite(D_MAT4_IDENTITY))
	testing.expect(t, !d_mat4_is_finite(D_MAT4_IDENTITY * INFINITY))
	testing.expect(t, !d_mat4_is_finite(D_MAT4_IDENTITY * NEG_INFINITY))
	testing.expect(t, !d_mat4_is_finite(D_MAT4_IDENTITY * NAN))
}

@(test)
port__mat4__mat4__test_as :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, matrix[4, 4]f32{
			1.0, 5.0, 9.0, 13.0,
			2.0, 6.0, 10.0, 14.0,
			3.0, 7.0, 11.0, 15.0,
			4.0, 8.0, 12.0, 16.0,
		}, d_mat4_as_mat4(array4x4()))
}

// Projections

@(test)
port__camera__dcamera__proj_rh__test_transform_opengl_perspective :: proc(t: ^testing.T) {
	testkit.begin(t)
	fov := deg(90.0)
	p := opengl_perspective(fov, 2.0, 5.0, 15.0)
	original := [3]f64{5.0, 5.0, -15.0}
	projected := d_mat4_mul_vec4(p, {original.x, original.y, original.z, 1.0})
	testkit.expect_abs_diff_eq(t, projected, [4]f64{2.5, 5.0, 15.0, 15.0}, 1.0e-6)
}

@(test)
port__camera__dcamera__proj_rh__test_transform_opengl_orthographic :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := opengl_orthographic(0.0, 10.0, 0.0, 10.0, 1.0, 10.0)
	projected := d_mat4_mul_vec4(p, {0.0, 0.0, -1.0, 1.0})
	testkit.expect_abs_diff_eq(t, projected, [4]f64{-1.0, -1.0, -1.0, 1.0}, 1.0e-6)

	projected = d_mat4_mul_vec4(p, {10.0, 10.0, -10.0, 1.0})
	testkit.expect_abs_diff_eq(t, projected, [4]f64{1.0, 1.0, 1.0, 1.0}, 1.0e-6)
}
