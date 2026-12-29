package mln_third_party_skrifa

// Fixed point math helpers that are specific to TrueType hinting.
//
// These are implemented in terms of font_types types when possible. It
// likely makes sense to use more strongly typed fixed point values
// in the future.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

@(private)
floor :: proc(x: i32) -> i32 {
	return x &~ 63
}

@(private)
round :: proc(x: i32) -> i32 {
	return floor(x + 32)
}

@(private)
ceil :: proc(x: i32) -> i32 {
	return floor(x + 63)
}

@(private = "file")
floor_pad :: proc(x: i32, n: i32) -> i32 {
	return x &~ (n - 1)
}

@(private)
round_pad :: proc(x: i32, n: i32) -> i32 {
	return floor_pad(x + n / 2, n)
}

@(private)
mul :: #force_inline proc(a: i32, b: i32) -> i32 {
	return i32(font_types.fixed_mul(font_types.Fixed(a), font_types.Fixed(b)))
}

@(private)
div :: proc(a: i32, b: i32) -> i32 {
	return i32(font_types.fixed_div(font_types.Fixed(a), font_types.Fixed(b)))
}

// Fixed point multiply and divide: a * b / divisor
@(private)
mul_div :: proc(a: i32, b: i32, divisor: i32) -> i32 {
	return i32(font_types.fixed_mul_div(font_types.Fixed(a), font_types.Fixed(b), font_types.Fixed(divisor)))
}

// Fixed point multiply and divide without rounding: a * b / divisor
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/base/ftcalc.c#L200>
@(private)
mul_div_no_round :: proc(a: i32, b: i32, divisor: i32) -> i32 {
	sign := 1
	// Each conversion sign-extends.
	au := u64(a)
	bu := u64(b)
	divisor_u := u64(divisor)
	if a < 0 {
		au = 0 - au
		sign = -1
	}
	if b < 0 {
		bu = 0 - bu
		sign = -sign
	}
	if divisor < 0 {
		divisor_u = 0 - divisor_u
		sign = -sign
	}
	result := i32((au * bu) / divisor_u if divisor_u > 0 else 0x7FFFFFFF)
	return -result if sign < 0 else result
}

// Multiplication for 2.14 fixed point.
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L1234>
@(private)
mul14 :: proc(a: i32, b: i32) -> i32 {
	v := i64(a) * i64(b)
	v += 0x2000 + (v >> 63)
	return i32(v >> 14)
}

// Normalize a vector in 2.14 fixed point.
//
// Follows <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/base/ftcalc.c#L800>
@(private)
normalize14 :: proc(x: i32, y: i32) -> font_types.Point(i32) {
	sx, sy := i32(1), i32(1)
	ux := u32(x)
	uy := u32(y)
	if x < 0 {
		ux = 0 - ux
		sx = -sx
	}
	if y < 0 {
		uy = 0 - uy
		sy = -sy
	}
	if ux == 0 {
		return {0, sy * 0x10000 / 4 if uy > 0 else 0}
	}
	if uy == 0 {
		return {sx * 0x10000 / 4, 0}
	}
	length := ux + (uy >> 1) if ux > uy else uy + (ux >> 1)
	shift := i32(intrinsics.count_leading_zeros(length))
	shift -= 15 + (1 if length >= (u32(0xAAAAAAAA) >> u32(shift)) else 0)
	if shift > 0 {
		s := u32(shift)
		ux <<= s
		uy <<= s
		length = ux + (uy >> 1) if ux > uy else uy + (ux >> 1)
	} else {
		s := u32(-shift)
		ux >>= s
		uy >>= s
		length >>= s
	}
	b := 0x10000 - i32(length)
	nx := i32(ux)
	ny := i32(uy)
	z: i32
	u: u32
	v: u32
	for {
		u = u32(nx + ((nx * b) >> 16))
		v = u32(ny + ((ny * b) >> 16))
		z = -i32(u * u + v * v) / 0x200
		z = z * ((0x10000 + b) >> 8) / 0x10000
		b += z
		if z <= 0 {
			break
		}
	}
	return {i32(u) * sx / 4, i32(v) * sy / 4}
}
