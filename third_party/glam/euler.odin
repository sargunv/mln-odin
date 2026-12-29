package mln_third_party_glam

import "mln:support"

// Based on Ken Shoemake. 1994. Euler angle conversion. Graphics gems IV.
// Academic Press Professional, Inc., USA, 222–229.

// Euler rotation sequences.
//
// The three elemental rotations may be extrinsic (rotations about the axes xyz
// of the original coordinate system, which is assumed to remain motionless),
// or intrinsic (rotations about the axes of the rotating coordinate system
// XYZ, solidary with the moving body, which changes its orientation after each
// elemental rotation).
Euler_Rot :: enum {
	// Intrinsic three-axis rotation ZYX
	ZYX,
	// Intrinsic three-axis rotation ZXY
	ZXY,
	// Intrinsic three-axis rotation YXZ
	YXZ,
	// Intrinsic three-axis rotation YZX
	YZX,
	// Intrinsic three-axis rotation XYZ
	XYZ,
	// Intrinsic three-axis rotation XZY
	XZY,

	// Intrinsic two-axis rotation ZYZ
	ZYZ,
	// Intrinsic two-axis rotation ZXZ
	ZXZ,
	// Intrinsic two-axis rotation YXY
	YXY,
	// Intrinsic two-axis rotation YZY
	YZY,
	// Intrinsic two-axis rotation XYX
	XYX,
	// Intrinsic two-axis rotation XZX
	XZX,

	// Extrinsic three-axis rotation ZYX
	ZYX_Ex,
	// Extrinsic three-axis rotation ZXY
	ZXY_Ex,
	// Extrinsic three-axis rotation YXZ
	YXZ_Ex,
	// Extrinsic three-axis rotation YZX
	YZX_Ex,
	// Extrinsic three-axis rotation XYZ
	XYZ_Ex,
	// Extrinsic three-axis rotation XZY
	XZY_Ex,

	// Extrinsic two-axis rotation ZYZ
	ZYZ_Ex,
	// Extrinsic two-axis rotation ZXZ
	ZXZ_Ex,
	// Extrinsic two-axis rotation YXY
	YXY_Ex,
	// Extrinsic two-axis rotation YZY
	YZY_Ex,
	// Extrinsic two-axis rotation XYX
	XYX_Ex,
	// Extrinsic two-axis rotation XZX
	XZX_Ex,
}

// Default `YXZ` as yaw (y-axis), pitch (x-axis), roll (z-axis).
EULER_ROT_DEFAULT :: Euler_Rot.YXZ

@(private = "file")
Axis :: enum {
	X,
	Y,
	Z,
}

@(private = "file")
Parity :: enum {
	Odd,
	Even,
}

@(private = "file")
Repeated :: enum {
	No,
	Yes,
}

@(private = "file")
Frame :: enum {
	Relative,
	Static,
}

@(private = "file")
Order :: struct {
	initial_axis:     Axis,
	parity_even:      bool,
	initial_repeated: bool,
	frame_static:     bool,
}

@(private = "file", require_results)
order_make :: proc "contextless" (
	initial_axis: Axis,
	parity: Parity,
	initial_repeated: Repeated,
	frame: Frame,
) -> Order {
	return {
		initial_axis = initial_axis,
		parity_even = parity == .Even,
		initial_repeated = initial_repeated == .Yes,
		frame_static = frame == .Static,
	}
}

@(private = "file", require_results)
order_from_euler :: proc "contextless" (euler: Euler_Rot) -> Order {
	switch euler {
	case .XYZ:
		return order_make(.X, .Even, .No, .Static)
	case .XYX:
		return order_make(.X, .Even, .Yes, .Static)
	case .XZY:
		return order_make(.X, .Odd, .No, .Static)
	case .XZX:
		return order_make(.X, .Odd, .Yes, .Static)
	case .YZX:
		return order_make(.Y, .Even, .No, .Static)
	case .YZY:
		return order_make(.Y, .Even, .Yes, .Static)
	case .YXZ:
		return order_make(.Y, .Odd, .No, .Static)
	case .YXY:
		return order_make(.Y, .Odd, .Yes, .Static)
	case .ZXY:
		return order_make(.Z, .Even, .No, .Static)
	case .ZXZ:
		return order_make(.Z, .Even, .Yes, .Static)
	case .ZYX:
		return order_make(.Z, .Odd, .No, .Static)
	case .ZYZ:
		return order_make(.Z, .Odd, .Yes, .Static)
	case .ZYX_Ex:
		return order_make(.X, .Even, .No, .Relative)
	case .XYX_Ex:
		return order_make(.X, .Even, .Yes, .Relative)
	case .YZX_Ex:
		return order_make(.X, .Odd, .No, .Relative)
	case .XZX_Ex:
		return order_make(.X, .Odd, .Yes, .Relative)
	case .XZY_Ex:
		return order_make(.Y, .Even, .No, .Relative)
	case .YZY_Ex:
		return order_make(.Y, .Even, .Yes, .Relative)
	case .ZXY_Ex:
		return order_make(.Y, .Odd, .No, .Relative)
	case .YXY_Ex:
		return order_make(.Y, .Odd, .Yes, .Relative)
	case .YXZ_Ex:
		return order_make(.Z, .Even, .No, .Relative)
	case .ZXZ_Ex:
		return order_make(.Z, .Even, .Yes, .Relative)
	case .XYZ_Ex:
		return order_make(.Z, .Odd, .No, .Relative)
	case .ZYZ_Ex:
		return order_make(.Z, .Odd, .Yes, .Relative)
	}
	// Only a bad cast gets here: the default order.
	return order_make(.Y, .Odd, .No, .Static)
}

@(private = "file", require_results)
order_next_axis :: proc "contextless" (i: int) -> int {
	return (i + 1) % 3
}

@(private = "file", require_results)
order_prev_axis :: proc "contextless" (i: int) -> int {
	return i - 1 if i > 0 else 2
}

@(private = "file", require_results)
order_angle_order :: proc "contextless" (order: Order) -> (i, j, k: int) {
	i = int(order.initial_axis)
	j = order_next_axis(i) if order.parity_even else order_prev_axis(i)
	k = order_prev_axis(i) if order.parity_even else order_next_axis(i)
	return i, j, k
}

// The quaternion of the rotation sequence `euler` by the angles `a`, `b` and
// `c_` (in radians).
@(require_results)
d_quat_from_euler :: proc "contextless" (euler: Euler_Rot, a, b, c_: f64) -> quaternion256 {
	order := order_from_euler(euler)
	i, j, k := order_angle_order(order)

	angles := [3]f64{a, b, c_} if order.frame_static else [3]f64{c_, b, a}

	if order.parity_even {
		angles.y = -angles.y
	}

	si, ci := support.sin_cos(angles.x * 0.5)
	sj, cj := support.sin_cos(angles.y * 0.5)
	sh, ch := support.sin_cos(angles.z * 0.5)
	cc := ci * ch
	cs := ci * sh
	sc := si * ch
	ss := si * sh

	parity := -1.0 if order.parity_even else 1.0

	q: [4]f64

	if order.initial_repeated {
		q[i] = cj * (cs + sc)
		q[j] = sj * (cc + ss) * parity
		q[k] = sj * (cs - sc)
		q[3] = cj * (cc - ss)
	} else {
		q[i] = cj * sc - sj * cs
		q[j] = (cj * ss + sj * cc) * parity
		q[k] = cj * cs - sj * sc
		q[3] = cj * cc + sj * ss
	}

	return d_quat_from_array(q)
}
