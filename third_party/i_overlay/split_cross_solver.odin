package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"

// Which ends of two collinear, overlapping segments lie strictly inside the
// other segment: the `TARGET_A`, `TARGET_B`, `OTHER_A` and `OTHER_B` bits.
@(private)
Collinear_Mask :: u8

@(private = "file")
TARGET_A: u8 : 0b0001
@(private = "file")
TARGET_B: u8 : 0b0010
@(private = "file")
OTHER_A: u8 : 0b0100
@(private = "file")
OTHER_B: u8 : 0b1000

@(private)
u8_is_target_a :: proc(self: Collinear_Mask) -> bool {
	return self & TARGET_A == TARGET_A
}

@(private)
u8_is_target_b :: proc(self: Collinear_Mask) -> bool {
	return self & TARGET_B == TARGET_B
}

@(private)
u8_is_other_a :: proc(self: Collinear_Mask) -> bool {
	return self & OTHER_A == OTHER_A
}

@(private)
u8_is_other_b :: proc(self: Collinear_Mask) -> bool {
	return self & OTHER_B == OTHER_B
}

@(private = "file")
u8_make :: proc(target_a: bool, target_b: bool, other_a: bool, other_b: bool) -> Collinear_Mask {
	return u8(target_a) | u8(target_b) << 1 | u8(other_a) << 2 | u8(other_b) << 3
}

// Where and how two segments cross.
@(private)
Cross_Result :: struct {
	point:      i_float.Int_Point,
	cross_type: Cross_Type,
	is_round:   bool,
}

// How two segments cross:
// - `Pure`: inside both segments;
// - `Target_End`: at an end of the target, inside the other;
// - `Other_End`: at an end of the other, inside the target;
// - `Overlay`: the segments are collinear and overlap.
@(private)
Cross_Type :: enum u8 {
	Pure,
	Target_End,
	Other_End,
	Overlay,
}

// The crossing of `target` and `other`, snapping a rounded crossing to a
// segment end within `snap`; `ok` is false when they do not cross (an end touching the
// other segment counts as a crossing).
@(private)
cross_solver_cross :: proc(
	target: ^X_Segment,
	other: ^X_Segment,
	snap: Snap_Radius,
) -> (
	cross: Cross_Result,
	ok: bool,
) {
	a0b0a1 := i_float.triangle_clock_direction(target.a, target.b, other.a)
	a0b0b1 := i_float.triangle_clock_direction(target.a, target.b, other.b)

	a1b1a0 := i_float.triangle_clock_direction(other.a, other.b, target.a)
	a1b1b0 := i_float.triangle_clock_direction(other.a, other.b, target.b)

	s := i64(a0b0a1 == 0) + i64(a0b0b1 == 0) + i64(a1b1a0 == 0) + i64(a1b1b0 == 0)

	if s == 4 {
		return {cross_type = .Overlay}, true
	}

	is_not_cross := a0b0a1 == a0b0b1 || a1b1a0 == a1b1b0

	if s > 1 || is_not_cross {
		return
	}

	if s != 0 {
		if a0b0a1 == 0 {
			return {point = other.a, cross_type = .Other_End}, true
		}
		if a0b0b1 == 0 {
			return {point = other.b, cross_type = .Other_End}, true
		}
		if a1b1a0 == 0 {
			return {point = target.a, cross_type = .Target_End}, true
		}
		return {point = target.b, cross_type = .Target_End}, true
	}

	return cross_solver_middle_cross(target, other, snap), true
}

// Which ends of two collinear segments lie strictly inside the other.
@(private)
cross_solver_collinear :: proc(target: ^X_Segment, other: ^X_Segment) -> Collinear_Mask {
	a0 := target.a
	b0 := target.b
	a1 := other.a
	b1 := other.b

	v1 := i_float.int_point_sub(b1, a1)

	aa0 := i_float.i64_signum(i_float.int_vector_dot_product(i_float.int_point_sub(a0, a1), v1))
	ab0 := i_float.i64_signum(i_float.int_vector_dot_product(i_float.int_point_sub(a0, b1), v1))
	ba0 := i_float.i64_signum(i_float.int_vector_dot_product(i_float.int_point_sub(b0, a1), v1))
	bb0 := i_float.i64_signum(i_float.int_vector_dot_product(i_float.int_point_sub(b0, b1), v1))

	aa1 := -aa0
	ab1 := -ba0
	ba1 := -ab0
	bb1 := -bb0

	is_target_a := aa0 == -ab0 && aa0 != 0
	is_target_b := ba0 == -bb0 && ba0 != 0

	is_other_a := aa1 == -ab1 && aa1 != 0
	is_other_b := ba1 == -bb1 && ba1 != 0

	return u8_make(is_target_a, is_target_b, is_other_a, is_other_b)
}

@(private = "file")
cross_solver_middle_cross :: proc(target: ^X_Segment, other: ^X_Segment, snap: Snap_Radius) -> Cross_Result {
	p := cross_solver_cross_point(target, other)

	target_dir := i_float.int_point_sub(target.b, target.a)
	other_dir := i_float.int_point_sub(other.b, other.a)
	target_cross := i_float.int_vector_cross_product(target_dir, i_float.int_point_sub(p, target.a))
	other_cross := i_float.int_vector_cross_product(other_dir, i_float.int_point_sub(p, other.a))
	if target_cross == 0 && other_cross == 0 {
		return {point = p, cross_type = .Pure}
	}

	ra0 := i_float.int_point_sqr_distance(target.a, p)
	rb0 := i_float.int_point_sqr_distance(target.b, p)
	ra1 := i_float.int_point_sqr_distance(other.a, p)
	rb1 := i_float.int_point_sqr_distance(other.b, p)
	r0 := min(ra0, rb0)
	r1 := min(ra1, rb1)
	nearest := min(r0, r1)
	if nearest <= snap.radius_squared &&
	   (nearest == 0 || !snap_radius_is_near_grid(snap, target_dir, other_dir, target_cross, other_cross)) {
		if r0 <= r1 {
			return {point = target.a if ra0 < rb0 else target.b, cross_type = .Target_End, is_round = true}
		}
		return {point = other.a if ra1 < rb1 else other.b, cross_type = .Other_End, is_round = true}
	}

	return {point = p, cross_type = .Pure, is_round = true}
}

@(private = "file")
cross_solver_divide_round_half_toward_zero :: proc(numerator: i64, divisor: i64) -> i64 {
	d := i_float.i64_unsigned_abs(divisor)
	quotient := (i_float.i64_unsigned_abs(numerator) + ((d - 1) >> 1)) / d
	return i_float.i64_signum(numerator) * i_float.i64_signum(divisor) * i64(quotient)
}

// The crossing point of two segments that are not parallel, rounded to the
// nearest integer point.
@(private)
cross_solver_cross_point :: proc(target: ^X_Segment, other: ^X_Segment) -> i_float.Int_Point {
	// The segments are not parallel. Coordinate differences are at most
	// `max(i32)` in magnitude, and sums and differences of two products fit in
	// `i64`. The intersection remains within the segment bounds, including
	// after integer rounding.

	// Classic approach:

	// let dxA = a0.x - a1.x
	// let dyB = b0.y - b1.y
	// let dyA = a0.y - a1.y
	// let dxB = b0.x - b1.x
	//
	// let xyA = a0.x * a1.y - a0.y * a1.x
	// let xyB = b0.x * b1.y - b0.y * b1.x
	//
	// overflow is possible!
	// let kx = xyA * dxB - dxA * xyB
	//
	// overflow is possible!
	// let ky = xyA * dyB - dyA * xyB
	//
	// let divider = dxA * dyB - dyA * dxB
	//
	// let x = kx / divider
	// let y = ky / divider
	//
	// return IntPoint(x, y)

	// offset approach
	// move all picture by -a0. Point a0 will be equal (0, 0)

	// move a0.x to 0
	// move all by a0.x
	a0x := i64(target.a.x)
	a0y := i64(target.a.y)

	a1x := i64(target.b.x) - a0x
	b0x := i64(other.a.x) - a0x
	b1x := i64(other.b.x) - a0x

	// move a0.y to 0
	// move all by a0.y
	a1y := i64(target.b.y) - a0y
	b0y := i64(other.a.y) - a0y
	b1y := i64(other.b.y) - a0y

	dy_b := b0y - b1y
	dx_b := b0x - b1x

	// let xyA = 0
	xy_b := b0x * b1y - b0y * b1x

	x0, y0: i64

	// a1y and a1x cannot be zero simultaneously, because we will get edge a0<>a1 zero length and it is impossible

	if a1x == 0 {
		// dxB is not zero because it will be parallel case and it's impossible
		y0 = cross_solver_divide_round_half_toward_zero(xy_b, dx_b)
	} else if a1y == 0 {
		// dyB is not zero because it will be parallel case and it's impossible
		x0 = cross_solver_divide_round_half_toward_zero(-xy_b, dy_b)
	} else {
		// divider
		div := a1y * dx_b - a1x * dy_b

		// calculate result sign
		s := i_float.i64_signum(div) * i_float.i64_signum(xy_b)
		sx := i_float.i64_signum(a1x) * s
		sy := i_float.i64_signum(a1y) * s

		// use custom u128 bit math with rounding
		uxy_b := i_float.i64_unsigned_abs(xy_b)
		udiv := i_float.i64_unsigned_abs(div)

		kx := i_float.composite_u_int_product_multiply(i_float.i64_unsigned_abs(a1x), uxy_b)
		ky := i_float.composite_u_int_product_multiply(i_float.i64_unsigned_abs(a1y), uxy_b)

		ux := i_float.composite_u_int_product_divide_with_rounding(kx, udiv)
		uy := i_float.composite_u_int_product_divide_with_rounding(ky, udiv)

		x0 = sx * i64(ux)
		y0 = sy * i64(uy)
	}

	return {i32(x0 + a0x), i32(y0 + a0y)}
}
