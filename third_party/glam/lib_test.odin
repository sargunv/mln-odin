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
		if !(a_ok && b_ok && len(e) == 16 && len(got[i]) == 16) {
			return false
		}
		x := transmute(f64)a
		y := transmute(f64)b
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

in_f64 :: proc(r: ^Replay) -> f64 {
	tok := in_token(r)
	bits, ok := strconv.parse_u64_of_base(tok, 16)
	testing.expectf(r.t, ok && len(tok) == 16, "%s:%d: bad f64 token %q", r.file, r.line, tok)
	return transmute(f64)bits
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
	return d_quat_from_vec4(in_v4(r))
}

in_euler_rot :: proc(r: ^Replay) -> Euler_Rot {
	tok := in_token(r)
	index, ok := strconv.parse_u64_of_base(tok, 16)
	testing.expectf(r.t, ok && index <= u64(max(Euler_Rot)), "%s:%d: bad EulerRot token %q", r.file, r.line, tok)
	return Euler_Rot(index)
}

out_f64 :: proc(r: ^Replay, x: f64) {
	digits := "0123456789abcdef"
	buf: [16]u8
	bits := transmute(u64)x
	for i := 15; i >= 0; i -= 1 {
		buf[i] = digits[bits & 0xf]
		bits >>= 4
	}
	append(&r.outs, strings.clone(string(buf[:]), context.temp_allocator))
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

out_q :: proc(r: ^Replay, q: quaternion256) {
	out_v4(r, d_quat_to_array(q))
}

out_none :: proc(r: ^Replay) {
	append(&r.outs, "none")
}

dvec2_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "abs":
		out_v2(r, linalg.abs(in_v2(r)))
	case "clamp_length_max":
		v := in_v2(r)
		out_v2(r, d_vec2_clamp_length_max(v, in_f64(r)))
	case "distance":
		a := in_v2(r)
		out_f64(r, linalg.distance(a, in_v2(r)))
	case "distance_squared":
		a := in_v2(r)
		out_f64(r, linalg.length2(a - in_v2(r)))
	case "dot":
		a := in_v2(r)
		out_f64(r, linalg.dot(a, in_v2(r)))
	case "element_sum":
		out_f64(r, d_vec2_element_sum(in_v2(r)))
	case "from_angle":
		out_v2(r, d_vec2_from_angle(in_f64(r)))
	case "is_finite":
		out_bool(r, d_vec2_is_finite(in_v2(r)))
	case "length":
		out_f64(r, linalg.length(in_v2(r)))
	case "length_recip":
		out_f64(r, d_vec2_length_recip(in_v2(r)))
	case "length_squared":
		out_f64(r, linalg.length2(in_v2(r)))
	case "lerp":
		a := in_v2(r)
		b := in_v2(r)
		out_v2(r, linalg.lerp(a, b, in_f64(r)))
	case "max":
		a := in_v2(r)
		out_v2(r, d_vec2_max(a, in_v2(r)))
	case "max_element":
		out_f64(r, d_vec2_max_element(in_v2(r)))
	case "midpoint":
		a := in_v2(r)
		out_v2(r, d_vec2_midpoint(a, in_v2(r)))
	case "min":
		a := in_v2(r)
		out_v2(r, d_vec2_min(a, in_v2(r)))
	case "normalize":
		out_v2(r, d_vec2_normalize(in_v2(r)))
	case "normalize_or":
		a := in_v2(r)
		out_v2(r, d_vec2_normalize_or(a, in_v2(r)))
	case "normalize_or_zero":
		out_v2(r, d_vec2_normalize_or_zero(in_v2(r)))
	case "perp":
		out_v2(r, d_vec2_perp(in_v2(r)))
	case "perp_dot":
		a := in_v2(r)
		out_f64(r, linalg.cross(a, in_v2(r)))
	case "rotate":
		a := in_v2(r)
		out_v2(r, d_vec2_rotate(a, in_v2(r)))
	case "round":
		out_v2(r, d_vec2_round(in_v2(r)))
	case "try_normalize":
		if n, ok := d_vec2_try_normalize(in_v2(r)); ok {
			out_v2(r, n)
		} else {
			out_none(r)
		}
	case:
		return false
	}
	return true
}

dvec3_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "abs":
		out_v3(r, linalg.abs(in_v3(r)))
	case "cross":
		a := in_v3(r)
		out_v3(r, linalg.cross(a, in_v3(r)))
	case "dot":
		a := in_v3(r)
		out_f64(r, linalg.dot(a, in_v3(r)))
	case "is_finite":
		out_bool(r, d_vec3_is_finite(in_v3(r)))
	case "is_nan":
		out_bool(r, d_vec3_is_nan(in_v3(r)))
	case "length":
		out_f64(r, linalg.length(in_v3(r)))
	case "length_recip":
		out_f64(r, d_vec3_length_recip(in_v3(r)))
	case "length_squared":
		out_f64(r, linalg.length2(in_v3(r)))
	case "lerp":
		a := in_v3(r)
		b := in_v3(r)
		out_v3(r, linalg.lerp(a, b, in_f64(r)))
	case "max":
		a := in_v3(r)
		out_v3(r, d_vec3_max(a, in_v3(r)))
	case "min":
		a := in_v3(r)
		out_v3(r, d_vec3_min(a, in_v3(r)))
	case "normalize":
		out_v3(r, d_vec3_normalize(in_v3(r)))
	case "round":
		out_v3(r, d_vec3_round(in_v3(r)))
	case "try_normalize":
		if n, ok := d_vec3_try_normalize(in_v3(r)); ok {
			out_v3(r, n)
		} else {
			out_none(r)
		}
	case:
		return false
	}
	return true
}

dvec4_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "dot":
		a := in_v4(r)
		out_f64(r, linalg.dot(a, in_v4(r)))
	case "is_finite":
		out_bool(r, d_vec4_is_finite(in_v4(r)))
	case "is_nan":
		out_bool(r, d_vec4_is_nan(in_v4(r)))
	case "length":
		out_f64(r, linalg.length(in_v4(r)))
	case "length_recip":
		out_f64(r, d_vec4_length_recip(in_v4(r)))
	case "length_squared":
		out_f64(r, linalg.length2(in_v4(r)))
	case "normalize":
		out_v4(r, d_vec4_normalize(in_v4(r)))
	case "round":
		out_v4(r, d_vec4_round(in_v4(r)))
	case:
		return false
	}
	return true
}

dquat_row :: proc(r: ^Replay) -> bool {
	switch r.method {
	case "from_axis_angle":
		axis := in_v3(r)
		out_q(r, d_quat_from_axis_angle(axis, in_f64(r)))
	case "from_euler":
		order := in_euler_rot(r)
		a := in_f64(r)
		b := in_f64(r)
		c := in_f64(r)
		out_q(r, d_quat_from_euler(order, a, b, c))
	case "conjugate":
		out_q(r, d_quat_conjugate(in_q(r)))
	case "inverse":
		out_q(r, d_quat_inverse(in_q(r)))
	case "dot":
		a := in_q(r)
		out_f64(r, d_quat_dot(a, in_q(r)))
	case "length":
		out_f64(r, d_quat_length(in_q(r)))
	case "length_squared":
		out_f64(r, d_quat_length_squared(in_q(r)))
	case "normalize":
		out_q(r, d_quat_normalize(in_q(r)))
	case "is_finite":
		out_bool(r, d_quat_is_finite(in_q(r)))
	case "is_nan":
		out_bool(r, d_quat_is_nan(in_q(r)))
	case "slerp":
		a := in_q(r)
		b := in_q(r)
		out_q(r, d_quat_slerp(a, b, in_f64(r)))
	case "mul_quat":
		a := in_q(r)
		out_q(r, d_quat_mul_quat(a, in_q(r)))
	case "mul_vec3":
		a := in_q(r)
		out_v3(r, d_quat_mul_vec3(a, in_v3(r)))
	case "mul_f64":
		a := in_q(r)
		out_q(r, d_quat_mul_f64(a, in_f64(r)))
	case "add":
		a := in_q(r)
		out_q(r, d_quat_add(a, in_q(r)))
	case "neg":
		out_q(r, d_quat_neg(in_q(r)))
	case:
		return false
	}
	return true
}

@(test)
port__f64__dvec2__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "dvec2.tsv", dvec2_row)
}

@(test)
port__f64__dvec3__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "dvec3.tsv", dvec3_row)
}

@(test)
port__f64__dvec4__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "dvec4.tsv", dvec4_row)
}

@(test)
port__f64__dquat__matches_glam :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "dquat.tsv", dquat_row)
}

// The bound of the approximate comparisons below.
F32_EPSILON :: f64(1.1920929e-07)

// `angle` degrees in radians.
deg :: proc(angle: f64) -> f64 {
	return angle * (math.PI / 180.0)
}

from_rotation_x :: proc(angle: f64) -> quaternion256 {
	s, c := support.sin_cos(angle * 0.5)
	return d_quat_from_xyzw(s, 0.0, 0.0, c)
}

from_rotation_y :: proc(angle: f64) -> quaternion256 {
	s, c := support.sin_cos(angle * 0.5)
	return d_quat_from_xyzw(0.0, s, 0.0, c)
}

from_rotation_z :: proc(angle: f64) -> quaternion256 {
	s, c := support.sin_cos(angle * 0.5)
	return d_quat_from_xyzw(0.0, 0.0, s, c)
}

quat_is_normalized :: proc(q: quaternion256) -> bool {
	return abs(d_quat_length_squared(q) - 1.0) <= 2e-4
}

vec2_is_normalized :: proc(v: [2]f64) -> bool {
	return abs(linalg.length2(v) - 1.0) <= 2e-4
}

D_VEC2_ZERO :: [2]f64{}
D_VEC2_ONE :: [2]f64{1, 1}
D_VEC2_Y :: [2]f64{0, 1}
D_VEC2_INFINITY :: [2]f64{math.INF_F64, math.INF_F64}
D_VEC2_NEG_INFINITY :: [2]f64{math.NEG_INF_F64, math.NEG_INF_F64}
D_VEC3_X :: linalg.VECTOR3F64_X_AXIS
D_VEC3_Y :: linalg.VECTOR3F64_Y_AXIS
D_VEC3_Z :: linalg.VECTOR3F64_Z_AXIS
D_QUAT_IDENTITY :: linalg.QUATERNIONF64_IDENTITY

D_QUAT_NAN :: [4]f64{0h7ff8_0000_0000_0000, 0h7ff8_0000_0000_0000, 0h7ff8_0000_0000_0000, 0h7ff8_0000_0000_0000}

D_VEC2_NAN :: [2]f64{0h7ff8_0000_0000_0000, 0h7ff8_0000_0000_0000}

expect_quat_eq :: proc(t: ^testing.T, a, b: quaternion256, loc := #caller_location) {
	testing.expect_value(t, d_quat_to_array(a), d_quat_to_array(b), loc)
}

// Euler rotations

@(test)
port__euler__test_euler_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, Euler_Rot.YXZ, EULER_ROT_DEFAULT)
}

// The indices of the axes of `order`, first to last.
axis_order :: proc(order: Euler_Rot) -> (int, int, int) {
	switch order {
	case .XYZ:
		return 0, 1, 2
	case .XYX:
		return 0, 1, 0
	case .XZY:
		return 0, 2, 1
	case .XZX:
		return 0, 2, 0
	case .YZX:
		return 1, 2, 0
	case .YZY:
		return 1, 2, 1
	case .YXZ:
		return 1, 0, 2
	case .YXY:
		return 1, 0, 1
	case .ZXY:
		return 2, 0, 1
	case .ZXZ:
		return 2, 0, 2
	case .ZYX:
		return 2, 1, 0
	case .ZYZ:
		return 2, 1, 2
	case .ZYX_Ex:
		return 2, 1, 0
	case .XYX_Ex:
		return 0, 1, 0
	case .YZX_Ex:
		return 1, 2, 0
	case .XZX_Ex:
		return 0, 2, 0
	case .XZY_Ex:
		return 0, 2, 1
	case .YZY_Ex:
		return 1, 2, 1
	case .ZXY_Ex:
		return 2, 0, 1
	case .YXY_Ex:
		return 1, 0, 1
	case .YXZ_Ex:
		return 1, 0, 2
	case .ZXZ_Ex:
		return 2, 0, 2
	case .XYZ_Ex:
		return 0, 1, 2
	case .ZYZ_Ex:
		return 2, 1, 2
	}
	return 0, 0, 0
}

is_intrinsic :: proc(order: Euler_Rot) -> bool {
	switch order {
	case .XYZ, .XYX, .XZY, .XZX, .YZX, .YZY, .YXZ, .YXY, .ZXY, .ZXZ, .ZYX, .ZYZ:
		return true
	case .ZYX_Ex, .XYX_Ex, .YZX_Ex, .XZX_Ex, .XZY_Ex, .YZY_Ex, .ZXY_Ex, .YXY_Ex, .YXZ_Ex, .ZXZ_Ex, .XYZ_Ex, .ZYZ_Ex:
		return false
	}
	return false
}

// The one of `q` and `-q` whose w is positive, or the identity for a w near 0.
canonical :: proc(q: quaternion256) -> quaternion256 {
	switch {
	case q.w >= 1e-5:
		return q
	case q.w <= -1e-5:
		return d_quat_neg(q)
	case:
		return d_quat_from_xyzw(0.0, 0.0, 0.0, 1.0)
	}
}

E_EPS :: f64(f32(1e-8))

test_euler :: proc(t: ^testing.T, order: Euler_Rot, a, b, c_: i32) {
	AXIS_ANGLE :: [3]proc(_: f64) -> quaternion256{from_rotation_x, from_rotation_y, from_rotation_z}
	axis_angle := AXIS_ANGLE

	a, b, c_ := deg(f64(a)), deg(f64(b)), deg(f64(c_))
	m := d_quat_from_euler(order, a, b, c_)

	o: quaternion256
	{
		i, j, k := axis_order(order)
		if is_intrinsic(order) {
			o = d_quat_mul_quat(d_quat_mul_quat(axis_angle[i](a), axis_angle[j](b)), axis_angle[k](c_))
		} else {
			o = d_quat_mul_quat(d_quat_mul_quat(axis_angle[k](c_), axis_angle[j](b)), axis_angle[i](a))
		}
	}
	testkit.expect_abs_diff_eq(t, canonical(m), canonical(o), E_EPS)
}

test_order_angles :: proc(t: ^testing.T, order: Euler_Rot) {
	STEP :: 15
	for i: i32 = -180; i <= 180; i += STEP {
		for j: i32 = -180; j <= 180; j += STEP {
			for k: i32 = -180; k <= 180; k += STEP {
				test_euler(t, order, i, j, k)
			}
		}
	}
}

@(test)
port__euler__dquat__test_all_euler_orders :: proc(t: ^testing.T) {
	testkit.begin(t)
	orders := [?]Euler_Rot {
		.XYZ,
		.XZY,
		.YZX,
		.YXZ,
		.ZXY,
		.ZYX,
		.XZX,
		.XYX,
		.YXY,
		.YZY,
		.ZYZ,
		.ZXZ,
		.XYZ_Ex,
		.XZY_Ex,
		.YZX_Ex,
		.YXZ_Ex,
		.ZXY_Ex,
		.ZYX_Ex,
		.XZX_Ex,
		.XYX_Ex,
		.YXY_Ex,
		.YZY_Ex,
		.ZYZ_Ex,
		.ZXZ_Ex,
	}
	for order in orders {
		test_order_angles(t, order)
	}
}

// quaternion256

@(test)
port__quat__dquat__test_align :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, 32, size_of(quaternion256))
	testing.expect_value(t, align_of(f64), align_of(quaternion256))
}

@(test)
port__quat__dquat__test_const :: proc(t: ^testing.T) {
	testkit.begin(t)
	Q0 := d_quat_from_xyzw(1.0, 2.0, 3.0, 4.0)
	Q1 := d_quat_from_array([4]f64{1.0, 2.0, 3.0, 4.0})
	testing.expect_value(t, [4]f64{1.0, 2.0, 3.0, 4.0}, d_quat_to_array(Q0))
	testing.expect_value(t, [4]f64{1.0, 2.0, 3.0, 4.0}, d_quat_to_array(Q1))
}

@(test)
port__quat__dquat__test_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, d_quat_is_nan(d_quat_from_vec4(D_QUAT_NAN)))
	testing.expect(t, !d_quat_is_finite(d_quat_from_vec4(D_QUAT_NAN)))
}

@(test)
port__quat__dquat__test_new :: proc(t: ^testing.T) {
	testkit.begin(t)
	ytheta := deg(45.0)
	q0 := from_rotation_y(ytheta)

	v1 := [4]f64{0.0, math.sin(ytheta * 0.5), 0.0, math.cos(ytheta * 0.5)}
	expect_quat_eq(t, q0, d_quat_from_vec4(v1))
	q1 := d_quat_from_vec4(v1)
	testing.expect_value(t, v1, d_quat_to_array(q1))

	expect_quat_eq(t, q0, d_quat_from_xyzw(v1.x, v1.y, v1.z, v1.w))

	a1 := d_quat_to_array(q1)
	testing.expect_value(t, [4]f64{v1.x, v1.y, v1.z, v1.w}, a1)

	expect_quat_eq(t, q1, d_quat_from_array(a1))

	testing.expect_value(t, a1, d_quat_to_array(q0))
}

@(test)
port__quat__dquat__test_funcs :: proc(t: ^testing.T) {
	testkit.begin(t)
	q0 := d_quat_from_euler(.YXZ, deg(45.0), deg(180.0), deg(90.0))
	testing.expect(t, quat_is_normalized(q0))
	testkit.expect_abs_diff_eq(t, d_quat_length_squared(q0), 1.0, F32_EPSILON)
	testkit.expect_abs_diff_eq(t, d_quat_length(q0), 1.0, F32_EPSILON)
	testkit.expect_abs_diff_eq(t, q0, d_quat_normalize(q0), F32_EPSILON)

	testkit.expect_abs_diff_eq(t, d_quat_dot(q0, q0), 1.0, F32_EPSILON)
	testkit.expect_abs_diff_eq(t, d_quat_dot(q0, q0), 1.0, F32_EPSILON)

	q1 := d_quat_from_vec4(d_quat_to_array(q0) * 2.0)
	testing.expect(t, !quat_is_normalized(q1))
	testkit.expect_abs_diff_eq(t, d_quat_length_squared(q1), 4.0, 1.0e-6)
	testkit.expect_abs_diff_eq(t, d_quat_length(q1), 2.0, F32_EPSILON)
	testkit.expect_abs_diff_eq(t, q0, d_quat_normalize(q1), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, d_quat_dot(q0, q1), 2.0, 1.0e-6)
}

@(test)
port__quat__dquat__test_rotation :: proc(t: ^testing.T) {
	testkit.begin(t)
	zero := deg(0.0)
	yaw := deg(30.0)
	pitch := deg(60.0)
	roll := deg(90.0)
	y0 := from_rotation_y(yaw)
	testing.expect(t, quat_is_normalized(y0))
	y1 := d_quat_from_euler(.YXZ, yaw, zero, zero)
	testkit.expect_abs_diff_eq(t, y0, y1, F32_EPSILON)
	y2 := d_quat_from_axis_angle(D_VEC3_Y, yaw)
	testkit.expect_abs_diff_eq(t, y0, y2, F32_EPSILON)

	x0 := from_rotation_x(pitch)
	testing.expect(t, quat_is_normalized(x0))
	x1 := d_quat_from_euler(.YXZ, zero, pitch, zero)
	testkit.expect_abs_diff_eq(t, x0, x1, F32_EPSILON)
	x2 := d_quat_from_axis_angle(D_VEC3_X, pitch)
	testkit.expect_abs_diff_eq(t, x0, x2, F32_EPSILON)

	z0 := from_rotation_z(roll)
	testing.expect(t, quat_is_normalized(z0))
	z1 := d_quat_from_euler(.YXZ, zero, zero, roll)
	testkit.expect_abs_diff_eq(t, z0, z1, F32_EPSILON)
	z2 := d_quat_from_axis_angle(D_VEC3_Z, roll)
	testkit.expect_abs_diff_eq(t, z0, z2, F32_EPSILON)

	yx0 := d_quat_mul_quat(y0, x0)
	testing.expect(t, quat_is_normalized(yx0))
	yx1 := d_quat_from_euler(.YXZ, yaw, pitch, zero)
	testkit.expect_abs_diff_eq(t, yx0, yx1, F32_EPSILON)

	yx0 = d_quat_mul_quat(y0, x0)
	testkit.expect_abs_diff_eq(t, yx0, yx1, F32_EPSILON)
	yx0 = d_quat_mul_quat(y0, x0)
	testkit.expect_abs_diff_eq(t, yx0, yx1, F32_EPSILON)
	yx0 = d_quat_mul_quat(y0, x0)
	testkit.expect_abs_diff_eq(t, yx0, yx1, F32_EPSILON)

	yxz0 := d_quat_mul_quat(d_quat_mul_quat(y0, x0), z0)
	testing.expect(t, quat_is_normalized(yxz0))
	yxz1 := d_quat_from_euler(.YXZ, yaw, pitch, roll)
	testkit.expect_abs_diff_eq(t, yxz0, yxz1, F32_EPSILON)

	// use the conjugate of z0 to remove the rotation from yxz0
	yx2 := d_quat_mul_quat(yxz0, d_quat_conjugate(z0))
	testkit.expect_abs_diff_eq(t, yx0, yx2, F32_EPSILON)

	// test inverse does the same
	yx2 = d_quat_mul_quat(yxz0, d_quat_inverse(z0))
	testkit.expect_abs_diff_eq(t, yx0, yx2, F32_EPSILON)

	x0 = from_rotation_x(pitch)
	x0 = d_quat_mul_quat(x0, x0)
	testkit.expect_abs_diff_eq(t, x0, from_rotation_x(pitch * 2.0), F32_EPSILON)

	x0 = from_rotation_x(pitch)
	x0 = d_quat_mul_quat(x0, x0)
	testkit.expect_abs_diff_eq(t, x0, from_rotation_x(pitch * 2.0), F32_EPSILON)
}

@(test)
port__quat__dquat__test_mul_vec3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	qrz := from_rotation_z(deg(90.0))
	testkit.expect_abs_diff_eq(t, D_VEC3_Y, d_quat_mul_vec3(qrz, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Y, d_quat_mul_vec3(qrz, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Y, d_quat_mul_vec3(d_quat_neg(qrz), D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Y, d_quat_mul_vec3(d_quat_neg(qrz), D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(qrz, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(qrz, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(d_quat_neg(qrz), D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(d_quat_neg(qrz), D_VEC3_Y), F32_EPSILON)

	qrx := from_rotation_x(deg(90.0))
	testkit.expect_abs_diff_eq(t, D_VEC3_X, d_quat_mul_vec3(qrx, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_X, d_quat_mul_vec3(qrx, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_X, d_quat_mul_vec3(d_quat_neg(qrx), D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_X, d_quat_mul_vec3(d_quat_neg(qrx), D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(qrx, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(qrx, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(d_quat_neg(qrx), D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(d_quat_neg(qrx), D_VEC3_Y), F32_EPSILON)

	qrxz := d_quat_mul_quat(qrz, qrx)
	testkit.expect_abs_diff_eq(t, D_VEC3_Y, d_quat_mul_vec3(qrxz, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Y, d_quat_mul_vec3(qrxz, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(qrxz, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(qrxz, D_VEC3_Y), F32_EPSILON)

	qrzx := d_quat_mul_quat(qrx, qrz)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(qrzx, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(qrzx, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(qrzx, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(qrzx, D_VEC3_Y), F32_EPSILON)

	mrzx := d_quat_mul_quat(qrx, qrz)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(mrzx, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC3_Z, d_quat_mul_vec3(mrzx, D_VEC3_X), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(mrzx, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(mrzx, D_VEC3_Y), F32_EPSILON)

	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(mrzx, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(mrzx, D_VEC3_Y), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, -D_VEC3_X, d_quat_mul_vec3(mrzx, D_VEC3_Y), F32_EPSILON)
}

@(test)
port__quat__dquat__test_slerp :: proc(t: ^testing.T) {
	testkit.begin(t)
	q0 := from_rotation_y(deg(0.0))
	testkit.expect_abs_diff_eq(t, q0, d_quat_slerp(q0, q0, 0.0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, q0, d_quat_slerp(q0, q0, 1.0), F32_EPSILON)

	q1 := from_rotation_y(deg(90.0))
	testkit.expect_abs_diff_eq(t, q0, d_quat_slerp(q0, q1, 0.0), 1.0e-3)
	testkit.expect_abs_diff_eq(t, q1, d_quat_slerp(q0, q1, 1.0), 1.0e-3)
	testkit.expect_abs_diff_eq(t, from_rotation_y(deg(45.0)), d_quat_slerp(q0, q1, 0.5), 1.0e-3)
}

@(test)
port__quat__dquat__test_slerp_constant_speed :: proc(t: ^testing.T) {
	testkit.begin(t)
	step := 0.01
	s := 0.0
	for s <= 1.0 {
		q0 := from_rotation_y(deg(0.0))
		q1 := from_rotation_y(deg(90.0))
		result := d_quat_slerp(q0, q1, s)
		testkit.expect_abs_diff_eq(t, from_rotation_y(deg(s * 90.0)), result, 1.0e-3)
		testing.expect(t, quat_is_normalized(result))
		s += step
	}
}

@(test)
port__quat__dquat__test_slerp_tau :: proc(t: ^testing.T) {
	testkit.begin(t)
	q1 := D_QUAT_IDENTITY
	q2 := from_rotation_x(math.TAU)
	s := d_quat_slerp(q1, q2, 1.)
	testing.expect(t, d_quat_is_finite(s))
	testing.expect(t, quat_is_normalized(s))
}

@(test)
port__quat__dquat__test_slerp_negative_tau :: proc(t: ^testing.T) {
	testkit.begin(t)
	q1 := D_QUAT_IDENTITY
	q2 := from_rotation_x(-math.TAU)
	s := d_quat_slerp(q1, q2, 1.)
	testing.expect(t, d_quat_is_finite(s))
	testing.expect(t, quat_is_normalized(s))
}

@(test)
port__quat__dquat__test_slerp_pi :: proc(t: ^testing.T) {
	testkit.begin(t)
	q1 := D_QUAT_IDENTITY
	q2 := from_rotation_x(math.PI)
	s := d_quat_slerp(q1, q2, 1.)
	testing.expect(t, d_quat_is_finite(s))
	testing.expect(t, quat_is_normalized(s))
}

@(test)
port__quat__dquat__test_slerp_negative_pi :: proc(t: ^testing.T) {
	testkit.begin(t)
	q1 := D_QUAT_IDENTITY
	q2 := from_rotation_x(-math.PI)
	s := d_quat_slerp(q1, q2, 1.)
	testing.expect(t, d_quat_is_finite(s))
	testing.expect(t, quat_is_normalized(s))
}

@(test)
port__quat__dquat__test_slerp_extrapolate :: proc(t: ^testing.T) {
	testkit.begin(t)
	q0 := from_rotation_y(deg(0.0))
	q1 := from_rotation_y(deg(90.0))
	result := d_quat_slerp(q0, q1, -0.5)
	testkit.expect_abs_diff_eq(t, from_rotation_y(deg(-45.0)), result, 1.0e-3)
	testing.expect(t, quat_is_normalized(result))
	result = d_quat_slerp(q0, q1, 1.5)
	testkit.expect_abs_diff_eq(t, from_rotation_y(deg(135.0)), result, 1.0e-3)
	testing.expect(t, quat_is_normalized(result))
}

@(test)
port__quat__dquat__test_slerp_near_parallel :: proc(t: ^testing.T) {
	testkit.begin(t)
	q0 := from_rotation_y(deg(0.0))
	angle := 0.5
	q1 := from_rotation_y(deg(angle))
	mid := d_quat_slerp(q0, q1, 0.5)
	testkit.expect_abs_diff_eq(t, from_rotation_y(deg(angle * 0.5)), mid, 1.0e-6)
	testing.expect(t, quat_is_normalized(mid))
}

@(test)
port__quat__dquat__test_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	identity := D_QUAT_IDENTITY
	testing.expect(t, quat_is_normalized(identity))
	expect_quat_eq(t, identity, d_quat_from_xyzw(0.0, 0.0, 0.0, 1.0))
	expect_quat_eq(t, identity, d_quat_mul_quat(identity, identity))
	q := d_quat_from_euler(.YXZ, deg(10.0), deg(-10.0), deg(45.0))
	expect_quat_eq(t, q, d_quat_mul_quat(q, identity))
	expect_quat_eq(t, q, d_quat_mul_quat(identity, q))
	expect_quat_eq(t, identity, d_quat_neg(d_quat_neg(identity)))
}

@(test)
port__quat__dquat__test_elements :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := 1.0
	y := 2.0
	z := 3.0
	w := 4.0

	a := d_quat_from_xyzw(x, y, z, w)
	testing.expect(t, a.x == x)
	testing.expect(t, a.y == y)
	testing.expect(t, a.z == z)
	testing.expect(t, a.w == w)

	testing.expect_value(t, [3]f64{1.0, 2.0, 3.0}, [3]f64{a.x, a.y, a.z})
}

@(test)
port__quat__dquat__test_addition :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := d_quat_from_xyzw(1.0, 2.0, 3.0, 4.0)
	b := d_quat_from_xyzw(5.0, 6.0, 7.0, -9.0)
	result := d_quat_from_xyzw(6.0, 8.0, 10.0, -5.0)
	expect_quat_eq(t, d_quat_add(a, b), result)
	expect_quat_eq(t, d_quat_add(a, b), result)
	expect_quat_eq(t, d_quat_add(a, b), result)
	expect_quat_eq(t, d_quat_add(a, b), result)

	c := a
	c = d_quat_add(c, b)
	expect_quat_eq(t, c, result)

	c = a
	c = d_quat_add(c, b)
	expect_quat_eq(t, c, result)
}

@(test)
port__quat__dquat__test_scalar_multiplication :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := d_quat_from_xyzw(1.0, 2.0, 3.0, 4.0)
	result := d_quat_from_xyzw(2.0, 4.0, 6.0, 8.0)
	expect_quat_eq(t, d_quat_mul_f64(a, 2.0), result)
	expect_quat_eq(t, d_quat_mul_f64(a, 2.0), result)
	expect_quat_eq(t, d_quat_mul_f64(a, 2.0), result)
	expect_quat_eq(t, d_quat_mul_f64(a, 2.0), result)

	b := a
	b = d_quat_mul_f64(b, 2.0)
	expect_quat_eq(t, b, result)

	b = a
	b = d_quat_mul_f64(b, 2.0)
	expect_quat_eq(t, b, result)
}

@(test)
port__quat__dquat__test_is_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, d_quat_is_finite(d_quat_from_xyzw(0.0, 0.0, 0.0, 0.0)))
	testing.expect(t, d_quat_is_finite(d_quat_from_xyzw(-1e-10, 1.0, 1e10, 42.0)))
	testing.expect(t, !d_quat_is_finite(d_quat_from_xyzw(math.INF_F64, 0.0, 0.0, 0.0)))
	testing.expect(t, !d_quat_is_finite(d_quat_from_xyzw(0.0, math.nan_f64(), 0.0, 0.0)))
	testing.expect(t, !d_quat_is_finite(d_quat_from_xyzw(0.0, 0.0, math.NEG_INF_F64, 0.0)))
	testing.expect(t, !d_quat_is_finite(d_quat_from_xyzw(0.0, 0.0, 0.0, math.nan_f64())))
}

@(test)
port__quat__dquat__test_to_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, d_quat_to_array(d_quat_from_xyzw(1.0, 2.0, 3.0, 4.0)) == [4]f64{1.0, 2.0, 3.0, 4.0})
}

// [2]f64

@(test)
port__vec2__dvec2__test_min_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := [2]f64{0, 2}
	b := [2]f64{1, 1}
	testing.expect_value(t, [2]f64{0, 1}, d_vec2_min(a, b))
	testing.expect_value(t, [2]f64{0, 1}, d_vec2_min(b, a))
	testing.expect_value(t, [2]f64{1, 2}, d_vec2_max(a, b))
	testing.expect_value(t, [2]f64{1, 2}, d_vec2_max(b, a))
}

@(test)
port__vec2__dvec2__test_abs :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, linalg.abs(D_VEC2_ZERO), D_VEC2_ZERO)
	testing.expect_value(t, linalg.abs(D_VEC2_ONE), D_VEC2_ONE)
	testing.expect_value(t, linalg.abs(-D_VEC2_ONE), D_VEC2_ONE)
}

@(test)
port__vec2__dvec2__test_dot_signed :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [2]f64{1, 0}
	y := [2]f64{0, 1}
	testing.expect_value(t, 1.0, linalg.dot(x, x))
	testing.expect_value(t, 0.0, linalg.dot(x, y))
	testing.expect_value(t, -1.0, linalg.dot(x, -x))
}

@(test)
port__vec2__dvec2__test_length_squared_signed :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [2]f64{1, 0}
	y := [2]f64{0, 1}
	testing.expect_value(t, 9.0, linalg.length2(-3 * y))
	testing.expect_value(t, 2.0, linalg.length2(x - y))
	testing.expect_value(t, 13.0, linalg.length2(2 * x - -3 * y))
}

@(test)
port__vec2__dvec2__test_perp :: proc(t: ^testing.T) {
	testkit.begin(t)
	v1 := [2]f64{1, 2}
	v2 := [2]f64{1, 1}
	v1_perp := [2]f64{-2, 1}

	testing.expect_value(t, v1_perp, d_vec2_perp(v1))
	testing.expect_value(t, linalg.dot(d_vec2_perp(v1), v1), 0)
	testing.expect_value(t, linalg.dot(d_vec2_perp(v2), v2), 0)
	testing.expect_value(t, linalg.dot(d_vec2_perp(v1), v2), linalg.cross(v1, v2))
}

@(test)
port__vec2__dvec2__test_rotate :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, d_vec2_rotate([2]f64{0, 1}, [2]f64{1, 1}), [2]f64{-1, 1})
}

@(test)
port__vec2__dvec2__test_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, d_vec2_normalize({-42.0, 0.0}), [2]f64{-1.0, 0.0})
	testing.expect_value(t, d_vec2_normalize({math.sqrt(math.F64_MAX), 0.0}), [2]f64{1.0, 0.0})
}

@(test)
port__vec2__dvec2__test_normalize_no_glam_assert :: proc(t: ^testing.T) {
	testkit.begin(t)
	// We expect not to be able to normalize small numbers:
	testing.expect(t, !d_vec2_is_finite(d_vec2_normalize({0.0, 0.0})))
	testing.expect(t, !d_vec2_is_finite(d_vec2_normalize({math.F64_MIN, 0.0})))

	// We expect not to be able to normalize non-finite vectors:
	testing.expect(t, !d_vec2_is_finite(d_vec2_normalize({math.INF_F64, 0.0})))
	testing.expect(t, !d_vec2_is_finite(d_vec2_normalize({math.nan_f64(), 0.0})))
}

@(test)
port__vec2__dvec2__test_try_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, testkit.maybe(d_vec2_try_normalize({-42.0, 0.0})), Maybe([2]f64)([2]f64{-1.0, 0.0}))
	testing.expect_value(
		t,
		testkit.maybe(d_vec2_try_normalize({math.sqrt(math.F64_MAX), 0.0})),
		Maybe([2]f64)([2]f64{1.0, 0.0}),
	)

	// `try_normalize` fails when inputs are very small:
	testing.expect_value(t, testkit.maybe(d_vec2_try_normalize({0.0, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(d_vec2_try_normalize({math.F64_MIN, 0.0})), nil)

	// `try_normalize` fails when inputs are non-finite:
	testing.expect_value(t, testkit.maybe(d_vec2_try_normalize({math.INF_F64, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(d_vec2_try_normalize({math.nan_f64(), 0.0})), nil)

	// `try_normalize` fails when inputs are very large:
	testing.expect_value(t, testkit.maybe(d_vec2_try_normalize({math.F64_MAX, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(d_vec2_try_normalize({math.F64_MAX, math.F64_MAX})), nil)
}

@(test)
port__vec2__dvec2__test_normalize_or :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, d_vec2_normalize_or({-42.0, 0.0}, D_VEC2_Y), [2]f64{-1.0, 0.0})
	testing.expect_value(t, d_vec2_normalize_or({math.sqrt(math.F64_MAX), 0.0}, D_VEC2_Y), [2]f64{1.0, 0.0})

	// We expect `normalize_or` to return the fallback value when inputs are very small:
	testing.expect_value(t, d_vec2_normalize_or({0.0, 0.0}, D_VEC2_Y), D_VEC2_Y)
	testing.expect_value(t, d_vec2_normalize_or({math.F64_MIN, 0.0}, D_VEC2_Y), D_VEC2_Y)

	// And when inputs are non-finite:
	testing.expect_value(t, d_vec2_normalize_or({math.INF_F64, 0.0}, D_VEC2_Y), D_VEC2_Y)
	testing.expect_value(t, d_vec2_normalize_or({math.nan_f64(), 0.0}, D_VEC2_Y), D_VEC2_Y)

	// And when inputs are very large:
	testing.expect_value(t, d_vec2_normalize_or({math.F64_MAX, 0.0}, D_VEC2_Y), D_VEC2_Y)
	testing.expect_value(t, d_vec2_normalize_or({math.F64_MAX, math.F64_MAX}, D_VEC2_Y), D_VEC2_Y)
}

@(test)
port__vec2__dvec2__test_normalize_or_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, d_vec2_normalize_or_zero({-42.0, 0.0}), [2]f64{-1.0, 0.0})
	testing.expect_value(t, d_vec2_normalize_or_zero({math.sqrt(math.F64_MAX), 0.0}), [2]f64{1.0, 0.0})

	// We expect `normalize_or_zero` to return zero when inputs are very small:
	testing.expect_value(t, d_vec2_normalize_or_zero({0.0, 0.0}), D_VEC2_ZERO)
	testing.expect_value(t, d_vec2_normalize_or_zero({math.F64_MIN, 0.0}), D_VEC2_ZERO)

	// We expect `normalize_or_zero` to return zero when inputs are non-finite:
	testing.expect_value(t, d_vec2_normalize_or_zero({math.INF_F64, 0.0}), D_VEC2_ZERO)
	testing.expect_value(t, d_vec2_normalize_or_zero({math.nan_f64(), 0.0}), D_VEC2_ZERO)

	// We expect `normalize_or_zero` to return zero when inputs are very large:
	testing.expect_value(t, d_vec2_normalize_or_zero({math.F64_MAX, 0.0}), D_VEC2_ZERO)
	testing.expect_value(t, d_vec2_normalize_or_zero({math.F64_MAX, math.F64_MAX}), D_VEC2_ZERO)
}

@(test)
port__vec2__dvec2__test_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [2]f64{1.0, 0.0}
	y := [2]f64{0.0, 1.0}
	testing.expect_value(t, 2.0, linalg.length(-2.0 * x))
	testing.expect_value(t, 3.0, linalg.length(3.0 * y))
	testing.expect_value(t, math.sqrt(f64(2.0)), linalg.distance(x, y))
	testing.expect_value(t, 5.0, linalg.distance(3.0 * x, -4.0 * y))
	testing.expect_value(t, 13.0, linalg.distance(-5.0 * x, 12.0 * y))
	testing.expect_value(t, x, d_vec2_normalize(2.0 * x))
	testing.expect_value(t, 1.0 * 3.0 + 2.0 * 4.0, linalg.dot([2]f64{1.0, 2.0}, [2]f64{3.0, 4.0}))
	testing.expect_value(t, math.sqrt(f64(2.0) * 2.0 + 3.0 * 3.0), linalg.length([2]f64{2.0, 3.0}))
	testing.expect_value(t, 1.0 / math.sqrt(f64(2.0) * 2.0 + 3.0 * 3.0), d_vec2_length_recip({2.0, 3.0}))
	testing.expect(t, vec2_is_normalized(d_vec2_normalize({2.0, 3.0})))
	testing.expect_value(t, [2]f64{2.0, 3.0} / math.sqrt(f64(2.0) * 2.0 + 3.0 * 3.0), d_vec2_normalize({2.0, 3.0}))
}

@(test)
port__vec2__dvec2__test_min_max_mixed_signs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `test_min_max` only uses non-negative integers; cover negative and
	// infinite operands directly.
	a := [2]f64{-3.0, 4.0}
	b := [2]f64{-8.0, math.NEG_INF_F64}
	testing.expect_value(t, [2]f64{-8.0, math.NEG_INF_F64}, d_vec2_min(a, b))
	testing.expect_value(t, [2]f64{-8.0, math.NEG_INF_F64}, d_vec2_min(b, a))
	testing.expect_value(t, [2]f64{-3.0, 4.0}, d_vec2_max(a, b))
	testing.expect_value(t, [2]f64{-3.0, 4.0}, d_vec2_max(b, a))

	v := [2]f64{-2.0, 3.0}
	testing.expect_value(t, 3.0, d_vec2_max_element(v))
}

// Every element is NaN.
all_nan :: proc(v: [2]f64) -> bool {
	return v.x != v.x && v.y != v.y
}

@(test)
port__vec2__dvec2__test_min_max_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The right-hand operand is returned if either value is NaN, on every
	// implementation.
	testing.expect(t, !all_nan(d_vec2_min(D_VEC2_NAN, D_VEC2_ZERO)))
	testing.expect(t, all_nan(d_vec2_min(D_VEC2_ZERO, D_VEC2_NAN)))
	testing.expect(t, all_nan(d_vec2_min(D_VEC2_NAN, D_VEC2_NAN)))
	testing.expect(t, !all_nan(d_vec2_max(D_VEC2_NAN, D_VEC2_ZERO)))
	testing.expect(t, all_nan(d_vec2_max(D_VEC2_ZERO, D_VEC2_NAN)))
	testing.expect(t, all_nan(d_vec2_max(D_VEC2_NAN, D_VEC2_NAN)))
}

@(test)
port__vec2__dvec2__test_min_max_element_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := [2]f64{2.0, math.nan_f64()}
	m := d_vec2_max_element(v)
	testing.expect(t, m != m)

	// The reduction order is not part of the contract, but it decides
	// whether a NaN survives. Pinning it catches a backend that starts
	// reducing in a different order.
	v = [2]f64{math.nan_f64(), 1.0}
	testing.expect_value(t, 1.0, d_vec2_max_element(v))
}

@(test)
port__vec2__dvec2__test_round :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, d_vec2_round({1.35, 0.0}).x, 1.0)
	testing.expect_value(t, d_vec2_round({0.0, 1.5}).y, 2.0)
	testing.expect_value(t, d_vec2_round({0.0, -15.5}).y, -16.0)
	testing.expect_value(t, d_vec2_round({0.0, 0.0}).y, 0.0)
	testing.expect_value(t, d_vec2_round({0.0, 21.1}).y, 21.0)
	testing.expect_value(t, d_vec2_round({0.0, 11.123}).y, 11.0)
	testing.expect_value(t, d_vec2_round({0.0, 11.499}).y, 11.0)
	// half-way cases round away from zero, not to the nearest even integer
	testing.expect_value(t, d_vec2_round({0.5, -0.5}), [2]f64{1.0, -1.0})
	testing.expect_value(t, d_vec2_round({2.5, -2.5}), [2]f64{3.0, -3.0})
	testing.expect_value(t, d_vec2_round({math.NEG_INF_F64, math.INF_F64}), [2]f64{math.NEG_INF_F64, math.INF_F64})
	x := d_vec2_round({math.nan_f64(), 0.0}).x
	testing.expect(t, x != x)
}

@(test)
port__vec2__dvec2__test_lerp :: proc(t: ^testing.T) {
	testkit.begin(t)
	v0 := [2]f64{-1.0, -1.0}
	v1 := [2]f64{1.0, 1.0}
	testkit.expect_abs_diff_eq(t, v0, linalg.lerp(v0, v1, 0.0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, v1, linalg.lerp(v0, v1, 1.0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, D_VEC2_ZERO, linalg.lerp(v0, v1, 0.5), F32_EPSILON)
}

@(test)
port__vec2__dvec2__test_lerp_big_difference :: proc(t: ^testing.T) {
	testkit.begin(t)
	v0 := [2]f64{-1e30, -1e30}
	v1 := [2]f64{16.0, 16.0}
	testkit.expect_abs_diff_eq(t, v0, linalg.lerp(v0, v1, 0.0), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, v1, linalg.lerp(v0, v1, 1.0), F32_EPSILON)
}

@(test)
port__vec2__dvec2__test_midpoint :: proc(t: ^testing.T) {
	testkit.begin(t)
	v0 := [2]f64{-1.0, -1.0}
	v1 := [2]f64{1.0, 1.0}
	v2 := [2]f64{-1.5, 0.0}
	testkit.expect_abs_diff_eq(t, D_VEC2_ZERO, d_vec2_midpoint(v0, v1), F32_EPSILON)
	testkit.expect_abs_diff_eq(t, [2]f64{-0.25, 0.5}, d_vec2_midpoint(v1, v2), F32_EPSILON)
}

@(test)
port__vec2__dvec2__test_is_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, d_vec2_is_finite({0.0, 0.0}))
	testing.expect(t, d_vec2_is_finite({-1e-10, 1e10}))
	testing.expect(t, !d_vec2_is_finite({math.INF_F64, 0.0}))
	testing.expect(t, !d_vec2_is_finite({0.0, math.nan_f64()}))
	testing.expect(t, !d_vec2_is_finite({0.0, math.NEG_INF_F64}))
	testing.expect(t, !d_vec2_is_finite({math.INF_F64, math.NEG_INF_F64}))
	testing.expect(t, !d_vec2_is_finite(D_VEC2_INFINITY))
	testing.expect(t, !d_vec2_is_finite(D_VEC2_NEG_INFINITY))
}

@(test)
port__vec2__dvec2__test_clamp_length_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Too long gets shortened
	testing.expect_value(t, d_vec2_clamp_length_max({12.0, 16.0}, 10.0), [2]f64{6.0, 8.0}) // shortened to length 10.0
	// Not too long is unchanged
	testing.expect_value(t, d_vec2_clamp_length_max({2.0, 1.0}, 5.0), [2]f64{2.0, 1.0}) // unchanged
}

// [3]f64

@(test)
port__vec3__dvec3__test_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [3]f64{1, 0, 0}
	y := [3]f64{0, 1, 0}
	z := [3]f64{0, 0, 1}
	testing.expect_value(t, y, linalg.cross(z, x))
	testing.expect_value(t, z, linalg.cross(x, y))
}

@(test)
port__vec3__dvec3__test_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, d_vec3_normalize({-42.0, 0.0, 0.0}), [3]f64{-1.0, 0.0, 0.0})
	testing.expect_value(t, d_vec3_normalize({math.sqrt(math.F64_MAX), 0.0, 0.0}), [3]f64{1.0, 0.0, 0.0})
}

@(test)
port__vec3__dvec3__test_normalize_no_glam_assert :: proc(t: ^testing.T) {
	testkit.begin(t)
	// We expect not to be able to normalize small numbers:
	testing.expect(t, !d_vec3_is_finite(d_vec3_normalize({0.0, 0.0, 0.0})))
	testing.expect(t, !d_vec3_is_finite(d_vec3_normalize({math.F64_MIN, 0.0, 0.0})))

	// We expect not to be able to normalize non-finite vectors:
	testing.expect(t, !d_vec3_is_finite(d_vec3_normalize({math.INF_F64, 0.0, 0.0})))
	testing.expect(t, !d_vec3_is_finite(d_vec3_normalize({math.nan_f64(), 0.0, 0.0})))
}

@(test)
port__vec3__dvec3__test_try_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		testkit.maybe(d_vec3_try_normalize({-42.0, 0.0, 0.0})),
		Maybe([3]f64)([3]f64{-1.0, 0.0, 0.0}),
	)
	testing.expect_value(
		t,
		testkit.maybe(d_vec3_try_normalize({math.sqrt(math.F64_MAX), 0.0, 0.0})),
		Maybe([3]f64)([3]f64{1.0, 0.0, 0.0}),
	)

	// `try_normalize` fails when inputs are very small:
	testing.expect_value(t, testkit.maybe(d_vec3_try_normalize({0.0, 0.0, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(d_vec3_try_normalize({math.F64_MIN, 0.0, 0.0})), nil)

	// `try_normalize` fails when inputs are non-finite:
	testing.expect_value(t, testkit.maybe(d_vec3_try_normalize({math.INF_F64, 0.0, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(d_vec3_try_normalize({math.nan_f64(), 0.0, 0.0})), nil)

	// `try_normalize` fails when inputs are very large:
	testing.expect_value(t, testkit.maybe(d_vec3_try_normalize({math.F64_MAX, 0.0, 0.0})), nil)
	testing.expect_value(t, testkit.maybe(d_vec3_try_normalize({math.F64_MAX, math.F64_MAX, 0.0})), nil)
}

// [4]f64

@(test)
port__vec4__dvec4__test_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, d_vec4_normalize({-42.0, 0.0, 0.0, 0.0}), [4]f64{-1.0, 0.0, 0.0, 0.0})
	testing.expect_value(t, d_vec4_normalize({math.sqrt(math.F64_MAX), 0.0, 0.0, 0.0}), [4]f64{1.0, 0.0, 0.0, 0.0})
}

@(test)
port__vec4__dvec4__test_normalize_no_glam_assert :: proc(t: ^testing.T) {
	testkit.begin(t)
	// We expect not to be able to normalize small numbers:
	testing.expect(t, !d_vec4_is_finite(d_vec4_normalize({0.0, 0.0, 0.0, 0.0})))
	testing.expect(t, !d_vec4_is_finite(d_vec4_normalize({math.F64_MIN, 0.0, 0.0, 0.0})))

	// We expect not to be able to normalize non-finite vectors:
	testing.expect(t, !d_vec4_is_finite(d_vec4_normalize({math.INF_F64, 0.0, 0.0, 0.0})))
	testing.expect(t, !d_vec4_is_finite(d_vec4_normalize({math.nan_f64(), 0.0, 0.0, 0.0})))
}
