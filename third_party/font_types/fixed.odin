package mln_third_party_font_types

// Fixed-point numerical types. Each is a distinct integer that holds the bits:
// `+`, `-` and unary `-` work on the bits and wrap, but Odin's `*` and `/` are
// not the fixed-point product and quotient, which are named procs.

import "base:intrinsics"
import "core:math"
import "core:strings"

// 16-bit signed fixed point number with 14 bits of fraction.
F2_Dot14 :: distinct i16

// Minimum value.
F2_DOT14_MIN :: F2_Dot14(min(i16))

// Maximum value.
F2_DOT14_MAX :: F2_Dot14(max(i16))

// This type's smallest representable value
F2_DOT14_EPSILON :: F2_Dot14(1)

// Representation of 0.0.
F2_DOT14_ZERO :: F2_Dot14(0)

// Representation of 1.0.
F2_DOT14_ONE :: F2_Dot14(1 << 14)

// Representation of -1.0.
F2_DOT14_NEG_ONE :: F2_Dot14(-1 << 14)

@(private)
F2_DOT14_INT_MASK :: i16(-1 << 14)
@(private)
F2_DOT14_ROUND :: i16(1 << (14 - 1))
@(private)
F2_DOT14_FRACT_BITS :: 14

// Returns the nearest integer value.
f2_dot14_round :: #force_inline proc(self: F2_Dot14) -> F2_Dot14 {
	return F2_Dot14((i16(self) + F2_DOT14_ROUND) & F2_DOT14_INT_MASK)
}

// Returns the absolute value of the number; the minimum stays as it is.
f2_dot14_abs :: #force_inline proc(self: F2_Dot14) -> F2_Dot14 {
	bits := i16(self)
	return F2_Dot14(-bits if bits < 0 else bits)
}

// Returns the largest integer less than or equal to the number.
f2_dot14_floor :: #force_inline proc(self: F2_Dot14) -> F2_Dot14 {
	return F2_Dot14(i16(self) & F2_DOT14_INT_MASK)
}

// Returns the fractional part of the number.
f2_dot14_fract :: #force_inline proc(self: F2_Dot14) -> F2_Dot14 {
	return F2_Dot14(i16(self) - i16(f2_dot14_floor(self)))
}

// Saturating addition.
f2_dot14_saturating_add :: #force_inline proc(self, other: F2_Dot14) -> F2_Dot14 {
	return F2_Dot14(intrinsics.saturating_add(i16(self), i16(other)))
}

// Checked addition: `ok` is false on overflow.
f2_dot14_checked_add :: #force_inline proc(self, other: F2_Dot14) -> (value: F2_Dot14, ok: bool) {
	inner, overflow := intrinsics.overflow_add(i16(self), i16(other))
	if overflow {
		return
	}
	return F2_Dot14(inner), true
}

// Saturating subtraction.
f2_dot14_saturating_sub :: #force_inline proc(self, other: F2_Dot14) -> F2_Dot14 {
	return F2_Dot14(intrinsics.saturating_sub(i16(self), i16(other)))
}

// The representation of this number as a big-endian byte array.
f2_dot14_to_be_bytes :: #force_inline proc(self: F2_Dot14) -> [2]u8 {
	return transmute([2]u8)i16be(self)
}

// 16-bit signed fixed point number with 12 bits of fraction.
F4_Dot12 :: distinct i16

// Minimum value.
F4_DOT12_MIN :: F4_Dot12(min(i16))

// Maximum value.
F4_DOT12_MAX :: F4_Dot12(max(i16))

// This type's smallest representable value
F4_DOT12_EPSILON :: F4_Dot12(1)

// Representation of 0.0.
F4_DOT12_ZERO :: F4_Dot12(0)

// Representation of 1.0.
F4_DOT12_ONE :: F4_Dot12(1 << 12)

// Representation of -1.0.
F4_DOT12_NEG_ONE :: F4_Dot12(-1 << 12)

@(private)
F4_DOT12_INT_MASK :: i16(-1 << 12)
@(private)
F4_DOT12_ROUND :: i16(1 << (12 - 1))
@(private)
F4_DOT12_FRACT_BITS :: 12

// Returns the nearest integer value.
f4_dot12_round :: #force_inline proc(self: F4_Dot12) -> F4_Dot12 {
	return F4_Dot12((i16(self) + F4_DOT12_ROUND) & F4_DOT12_INT_MASK)
}

// Returns the absolute value of the number; the minimum stays as it is.
f4_dot12_abs :: #force_inline proc(self: F4_Dot12) -> F4_Dot12 {
	bits := i16(self)
	return F4_Dot12(-bits if bits < 0 else bits)
}

// Returns the largest integer less than or equal to the number.
f4_dot12_floor :: #force_inline proc(self: F4_Dot12) -> F4_Dot12 {
	return F4_Dot12(i16(self) & F4_DOT12_INT_MASK)
}

// Returns the fractional part of the number.
f4_dot12_fract :: #force_inline proc(self: F4_Dot12) -> F4_Dot12 {
	return F4_Dot12(i16(self) - i16(f4_dot12_floor(self)))
}

// Saturating addition.
f4_dot12_saturating_add :: #force_inline proc(self, other: F4_Dot12) -> F4_Dot12 {
	return F4_Dot12(intrinsics.saturating_add(i16(self), i16(other)))
}

// Checked addition: `ok` is false on overflow.
f4_dot12_checked_add :: #force_inline proc(self, other: F4_Dot12) -> (value: F4_Dot12, ok: bool) {
	inner, overflow := intrinsics.overflow_add(i16(self), i16(other))
	if overflow {
		return
	}
	return F4_Dot12(inner), true
}

// Saturating subtraction.
f4_dot12_saturating_sub :: #force_inline proc(self, other: F4_Dot12) -> F4_Dot12 {
	return F4_Dot12(intrinsics.saturating_sub(i16(self), i16(other)))
}

// The representation of this number as a big-endian byte array.
f4_dot12_to_be_bytes :: #force_inline proc(self: F4_Dot12) -> [2]u8 {
	return transmute([2]u8)i16be(self)
}

// 16-bit signed fixed point number with 10 bits of fraction.
F6_Dot10 :: distinct i16

// Minimum value.
F6_DOT10_MIN :: F6_Dot10(min(i16))

// Maximum value.
F6_DOT10_MAX :: F6_Dot10(max(i16))

// This type's smallest representable value
F6_DOT10_EPSILON :: F6_Dot10(1)

// Representation of 0.0.
F6_DOT10_ZERO :: F6_Dot10(0)

// Representation of 1.0.
F6_DOT10_ONE :: F6_Dot10(1 << 10)

// Representation of -1.0.
F6_DOT10_NEG_ONE :: F6_Dot10(-1 << 10)

@(private)
F6_DOT10_INT_MASK :: i16(-1 << 10)
@(private)
F6_DOT10_ROUND :: i16(1 << (10 - 1))
@(private)
F6_DOT10_FRACT_BITS :: 10

// Returns the nearest integer value.
f6_dot10_round :: #force_inline proc(self: F6_Dot10) -> F6_Dot10 {
	return F6_Dot10((i16(self) + F6_DOT10_ROUND) & F6_DOT10_INT_MASK)
}

// Returns the absolute value of the number; the minimum stays as it is.
f6_dot10_abs :: #force_inline proc(self: F6_Dot10) -> F6_Dot10 {
	bits := i16(self)
	return F6_Dot10(-bits if bits < 0 else bits)
}

// Returns the largest integer less than or equal to the number.
f6_dot10_floor :: #force_inline proc(self: F6_Dot10) -> F6_Dot10 {
	return F6_Dot10(i16(self) & F6_DOT10_INT_MASK)
}

// Returns the fractional part of the number.
f6_dot10_fract :: #force_inline proc(self: F6_Dot10) -> F6_Dot10 {
	return F6_Dot10(i16(self) - i16(f6_dot10_floor(self)))
}

// Saturating addition.
f6_dot10_saturating_add :: #force_inline proc(self, other: F6_Dot10) -> F6_Dot10 {
	return F6_Dot10(intrinsics.saturating_add(i16(self), i16(other)))
}

// Checked addition: `ok` is false on overflow.
f6_dot10_checked_add :: #force_inline proc(self, other: F6_Dot10) -> (value: F6_Dot10, ok: bool) {
	inner, overflow := intrinsics.overflow_add(i16(self), i16(other))
	if overflow {
		return
	}
	return F6_Dot10(inner), true
}

// Saturating subtraction.
f6_dot10_saturating_sub :: #force_inline proc(self, other: F6_Dot10) -> F6_Dot10 {
	return F6_Dot10(intrinsics.saturating_sub(i16(self), i16(other)))
}

// The representation of this number as a big-endian byte array.
f6_dot10_to_be_bytes :: #force_inline proc(self: F6_Dot10) -> [2]u8 {
	return transmute([2]u8)i16be(self)
}

// 32-bit signed fixed point number with 16 bits of fraction.
Fixed :: distinct i32

// Minimum value.
FIXED_MIN :: Fixed(min(i32))

// Maximum value.
FIXED_MAX :: Fixed(max(i32))

// This type's smallest representable value
FIXED_EPSILON :: Fixed(1)

// Representation of 0.0.
FIXED_ZERO :: Fixed(0)

// Representation of 1.0.
FIXED_ONE :: Fixed(1 << 16)

// Representation of -1.0.
FIXED_NEG_ONE :: Fixed(-1 << 16)

@(private)
FIXED_INT_MASK :: i32(-1 << 16)
@(private)
FIXED_ROUND :: i32(1 << (16 - 1))
@(private)
FIXED_FRACT_BITS :: 16

// Returns the nearest integer value.
fixed_round :: #force_inline proc(self: Fixed) -> Fixed {
	return Fixed((i32(self) + FIXED_ROUND) & FIXED_INT_MASK)
}

// Returns the absolute value of the number; the minimum stays as it is.
fixed_abs :: #force_inline proc(self: Fixed) -> Fixed {
	bits := i32(self)
	return Fixed(-bits if bits < 0 else bits)
}

// Returns the largest integer less than or equal to the number.
fixed_floor :: #force_inline proc(self: Fixed) -> Fixed {
	return Fixed(i32(self) & FIXED_INT_MASK)
}

// Returns the fractional part of the number.
fixed_fract :: #force_inline proc(self: Fixed) -> Fixed {
	return Fixed(i32(self) - i32(fixed_floor(self)))
}

// Saturating addition.
fixed_saturating_add :: #force_inline proc(self, other: Fixed) -> Fixed {
	return Fixed(intrinsics.saturating_add(i32(self), i32(other)))
}

// Checked addition: `ok` is false on overflow.
fixed_checked_add :: #force_inline proc(self, other: Fixed) -> (value: Fixed, ok: bool) {
	inner, overflow := intrinsics.overflow_add(i32(self), i32(other))
	if overflow {
		return
	}
	return Fixed(inner), true
}

// Saturating subtraction.
fixed_saturating_sub :: #force_inline proc(self, other: Fixed) -> Fixed {
	return Fixed(intrinsics.saturating_sub(i32(self), i32(other)))
}

// The representation of this number as a big-endian byte array.
fixed_to_be_bytes :: #force_inline proc(self: Fixed) -> [4]u8 {
	return transmute([4]u8)i32be(self)
}

// 32-bit signed fixed point number with 6 bits of fraction.
F26_Dot6 :: distinct i32

// Minimum value.
F26_DOT6_MIN :: F26_Dot6(min(i32))

// Maximum value.
F26_DOT6_MAX :: F26_Dot6(max(i32))

// This type's smallest representable value
F26_DOT6_EPSILON :: F26_Dot6(1)

// Representation of 0.0.
F26_DOT6_ZERO :: F26_Dot6(0)

// Representation of 1.0.
F26_DOT6_ONE :: F26_Dot6(1 << 6)

// Representation of -1.0.
F26_DOT6_NEG_ONE :: F26_Dot6(-1 << 6)

@(private)
F26_DOT6_INT_MASK :: i32(-1 << 6)
@(private)
F26_DOT6_ROUND :: i32(1 << (6 - 1))
@(private)
F26_DOT6_FRACT_BITS :: 6

// Creates a new fixed point value from the underlying bit representation.
f26_dot6_from_bits :: #force_inline proc(bits_: i32) -> F26_Dot6 {
	return F26_Dot6(bits_)
}

// Returns the underlying bit representation of the value.
f26_dot6_to_bits :: #force_inline proc(self: F26_Dot6) -> i32 {
	return i32(self)
}

// Returns the nearest integer value.
f26_dot6_round :: #force_inline proc(self: F26_Dot6) -> F26_Dot6 {
	return F26_Dot6((i32(self) + F26_DOT6_ROUND) & F26_DOT6_INT_MASK)
}

// Returns the absolute value of the number; the minimum stays as it is.
f26_dot6_abs :: #force_inline proc(self: F26_Dot6) -> F26_Dot6 {
	bits := i32(self)
	return F26_Dot6(-bits if bits < 0 else bits)
}

// Returns the largest integer less than or equal to the number.
f26_dot6_floor :: #force_inline proc(self: F26_Dot6) -> F26_Dot6 {
	return F26_Dot6(i32(self) & F26_DOT6_INT_MASK)
}

// Returns the fractional part of the number.
f26_dot6_fract :: #force_inline proc(self: F26_Dot6) -> F26_Dot6 {
	return F26_Dot6(i32(self) - i32(f26_dot6_floor(self)))
}

// Saturating addition.
f26_dot6_saturating_add :: #force_inline proc(self, other: F26_Dot6) -> F26_Dot6 {
	return F26_Dot6(intrinsics.saturating_add(i32(self), i32(other)))
}

// Checked addition: `ok` is false on overflow.
f26_dot6_checked_add :: #force_inline proc(self, other: F26_Dot6) -> (value: F26_Dot6, ok: bool) {
	inner, overflow := intrinsics.overflow_add(i32(self), i32(other))
	if overflow {
		return
	}
	return F26_Dot6(inner), true
}

// Saturating subtraction.
f26_dot6_saturating_sub :: #force_inline proc(self, other: F26_Dot6) -> F26_Dot6 {
	return F26_Dot6(intrinsics.saturating_sub(i32(self), i32(other)))
}

// The representation of this number as a big-endian byte array.
f26_dot6_to_be_bytes :: #force_inline proc(self: F26_Dot6) -> [4]u8 {
	return transmute([4]u8)i32be(self)
}

// 64-bit signed fixed point number with 16 bits of fraction.
F48_Dot16 :: distinct i64

// Minimum value.
F48_DOT16_MIN :: F48_Dot16(min(i64))

// Maximum value.
F48_DOT16_MAX :: F48_Dot16(max(i64))

// This type's smallest representable value
F48_DOT16_EPSILON :: F48_Dot16(1)

// Representation of 0.0.
F48_DOT16_ZERO :: F48_Dot16(0)

// Representation of 1.0.
F48_DOT16_ONE :: F48_Dot16(1 << 16)

// Representation of -1.0.
F48_DOT16_NEG_ONE :: F48_Dot16(-1 << 16)

@(private)
F48_DOT16_INT_MASK :: i64(-1 << 16)
@(private)
F48_DOT16_ROUND :: i64(1 << (16 - 1))
@(private)
F48_DOT16_FRACT_BITS :: 16

// Returns the nearest integer value.
f48_dot16_round :: #force_inline proc(self: F48_Dot16) -> F48_Dot16 {
	return F48_Dot16((i64(self) + F48_DOT16_ROUND) & F48_DOT16_INT_MASK)
}

// Returns the absolute value of the number; the minimum stays as it is.
f48_dot16_abs :: #force_inline proc(self: F48_Dot16) -> F48_Dot16 {
	bits := i64(self)
	return F48_Dot16(-bits if bits < 0 else bits)
}

// Returns the largest integer less than or equal to the number.
f48_dot16_floor :: #force_inline proc(self: F48_Dot16) -> F48_Dot16 {
	return F48_Dot16(i64(self) & F48_DOT16_INT_MASK)
}

// Returns the fractional part of the number.
f48_dot16_fract :: #force_inline proc(self: F48_Dot16) -> F48_Dot16 {
	return F48_Dot16(i64(self) - i64(f48_dot16_floor(self)))
}

// Saturating addition.
f48_dot16_saturating_add :: #force_inline proc(self, other: F48_Dot16) -> F48_Dot16 {
	return F48_Dot16(intrinsics.saturating_add(i64(self), i64(other)))
}

// Checked addition: `ok` is false on overflow.
f48_dot16_checked_add :: #force_inline proc(self, other: F48_Dot16) -> (value: F48_Dot16, ok: bool) {
	inner, overflow := intrinsics.overflow_add(i64(self), i64(other))
	if overflow {
		return
	}
	return F48_Dot16(inner), true
}

// Saturating subtraction.
f48_dot16_saturating_sub :: #force_inline proc(self, other: F48_Dot16) -> F48_Dot16 {
	return F48_Dot16(intrinsics.saturating_sub(i64(self), i64(other)))
}

// The representation of this number as a big-endian byte array.
f48_dot16_to_be_bytes :: #force_inline proc(self: F48_Dot16) -> [8]u8 {
	return transmute([8]u8)i64be(self)
}

// Multiplies `self` by `a` and divides the product by `b`.
fixed_mul_div :: proc(self: Fixed, a, b: Fixed) -> Fixed {
	sign := 1
	su := u64(i32(self))
	au := u64(i32(a))
	bu := u64(i32(b))
	if self < 0 {
		su = 0 - su
		sign = -1
	}
	if a < 0 {
		au = 0 - au
		sign = -sign
	}
	if b < 0 {
		bu = 0 - bu
		sign = -sign
	}
	result := (su * au + (bu >> 1)) / bu if bu > 0 else 0x7FFFFFFF
	if sign < 0 {
		return Fixed(-i32(result))
	}
	return Fixed(i32(result))
}

// The product, rounded to nearest with ties away from zero, through a 64-bit
// intermediate.
fixed_mul :: #force_inline proc(self, other: Fixed) -> Fixed {
	ab := i64(self) * i64(other)
	return Fixed(i32((ab + 0x8000 - (1 if ab < 0 else 0)) >> 16))
}

// The quotient rounded to nearest; division by zero gives the largest magnitude
// with the dividend's sign.
fixed_div :: proc(self, other: Fixed) -> Fixed {
	sign := (self < 0) != (other < 0)
	au := u64(unsigned_abs_i32(i32(self)))
	bu := u64(unsigned_abs_i32(i32(other)))
	q := u32(((au << 16) + (bu >> 1)) / bu) if bu != 0 else 0x7FFFFFFF
	if sign {
		return Fixed(-i32(q))
	}
	return Fixed(i32(q))
}

// The product, rounded to nearest with ties away from zero, through a 64-bit
// intermediate.
f26_dot6_mul :: #force_inline proc(self, other: F26_Dot6) -> F26_Dot6 {
	ab := i64(self) * i64(other)
	return F26_Dot6(i32((ab + 32 - (1 if ab < 0 else 0)) >> 6))
}

// The quotient rounded to nearest; division by zero gives the largest magnitude
// with the dividend's sign.
f26_dot6_div :: proc(self, other: F26_Dot6) -> F26_Dot6 {
	sign := (self < 0) != (other < 0)
	au := u64(unsigned_abs_i32(i32(self)))
	bu := u64(unsigned_abs_i32(i32(other)))
	q := u32(((au << 6) + (bu >> 1)) / bu) if bu != 0 else 0x7FFFFFFF
	if sign {
		return F26_Dot6(-i32(q))
	}
	return F26_Dot6(i32(q))
}

// The magnitude of `x`, also of `min(i32)`: its negation wraps to the same
// bits.
@(private = "file")
unsigned_abs_i32 :: #force_inline proc(x: i32) -> u32 {
	return u32(-x) if x < 0 else u32(x)
}

fixed_mul_assign :: #force_inline proc(self: ^Fixed, rhs: Fixed) {
	self^ = fixed_mul(self^, rhs)
}

fixed_div_assign :: #force_inline proc(self: ^Fixed, rhs: Fixed) {
	self^ = fixed_div(self^, rhs)
}

// `x` as a `T`: saturates at `T`'s bounds, and NaN is 0. A copy of
// `support.saturating_cast`, as this package lies below support and cannot
// import it.
@(private)
saturating_cast :: #force_inline proc($T: typeid, x: $F) -> T where intrinsics.type_is_integer(T),
	intrinsics.type_is_float(F) {
	if x != x {
		return 0
	}
	// `F(min(T))` is exact (a negative power of two); `F(max(T))` rounds up
	// to a power of two, so the comparison catches every float that does not
	// fit.
	if x <= F(min(T)) {
		return min(T)
	}
	if x >= F(max(T)) {
		return max(T)
	}
	return T(x)
}

// Creates a fixed point value from a f32.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
f2_dot14_from_f32 :: #force_inline proc(x: f32) -> F2_Dot14 {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f32(0.5), x)
	return F2_Dot14(saturating_cast(i16, x * f32(F2_DOT14_ONE) + half))
}

// Returns the value as an f32.
//
// This operation is lossless: all representable values can be
// round-tripped.
f2_dot14_to_f32 :: #force_inline proc(self: F2_Dot14) -> f32 {
	int_ := f32((i16(self) & F2_DOT14_INT_MASK) >> F2_DOT14_FRACT_BITS)
	fract := f32(i16(self) & ~F2_DOT14_INT_MASK) / f32(F2_DOT14_ONE)
	return int_ + fract
}

// Writes the shortest decimal that reads back as this value.
f2_dot14_format :: proc(b: ^strings.Builder, self: F2_Dot14) {
	fmt_shortest(i64(self), F2_DOT14_FRACT_BITS, b)
}

f2_dot14_debug_format :: proc(b: ^strings.Builder, self: F2_Dot14) {
	f2_dot14_format(b, self)
}

// Creates a fixed point value from a f32.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
f4_dot12_from_f32 :: #force_inline proc(x: f32) -> F4_Dot12 {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f32(0.5), x)
	return F4_Dot12(saturating_cast(i16, x * f32(F4_DOT12_ONE) + half))
}

// Returns the value as an f32.
//
// This operation is lossless: all representable values can be
// round-tripped.
f4_dot12_to_f32 :: #force_inline proc(self: F4_Dot12) -> f32 {
	int_ := f32((i16(self) & F4_DOT12_INT_MASK) >> F4_DOT12_FRACT_BITS)
	fract := f32(i16(self) & ~F4_DOT12_INT_MASK) / f32(F4_DOT12_ONE)
	return int_ + fract
}

// Writes the shortest decimal that reads back as this value.
f4_dot12_format :: proc(b: ^strings.Builder, self: F4_Dot12) {
	fmt_shortest(i64(self), F4_DOT12_FRACT_BITS, b)
}

f4_dot12_debug_format :: proc(b: ^strings.Builder, self: F4_Dot12) {
	f4_dot12_format(b, self)
}

// Creates a fixed point value from a f32.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
f6_dot10_from_f32 :: #force_inline proc(x: f32) -> F6_Dot10 {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f32(0.5), x)
	return F6_Dot10(saturating_cast(i16, x * f32(F6_DOT10_ONE) + half))
}

// Returns the value as an f32.
//
// This operation is lossless: all representable values can be
// round-tripped.
f6_dot10_to_f32 :: #force_inline proc(self: F6_Dot10) -> f32 {
	int_ := f32((i16(self) & F6_DOT10_INT_MASK) >> F6_DOT10_FRACT_BITS)
	fract := f32(i16(self) & ~F6_DOT10_INT_MASK) / f32(F6_DOT10_ONE)
	return int_ + fract
}

// Writes the shortest decimal that reads back as this value.
f6_dot10_format :: proc(b: ^strings.Builder, self: F6_Dot10) {
	fmt_shortest(i64(self), F6_DOT10_FRACT_BITS, b)
}

f6_dot10_debug_format :: proc(b: ^strings.Builder, self: F6_Dot10) {
	f6_dot10_format(b, self)
}

// Creates a fixed point value from a f64.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
f48_dot16_from_f64 :: #force_inline proc(x: f64) -> F48_Dot16 {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f64(0.5), x)
	return F48_Dot16(saturating_cast(i64, x * f64(F48_DOT16_ONE) + half))
}

// Returns the value as an f64.
//
// This operation is lossless: all representable values can be
// round-tripped.
f48_dot16_to_f64 :: #force_inline proc(self: F48_Dot16) -> f64 {
	int_ := f64((i64(self) & F48_DOT16_INT_MASK) >> F48_DOT16_FRACT_BITS)
	fract := f64(i64(self) & ~F48_DOT16_INT_MASK) / f64(F48_DOT16_ONE)
	return int_ + fract
}

// Writes the shortest decimal that reads back as this value.
f48_dot16_format :: proc(b: ^strings.Builder, self: F48_Dot16) {
	fmt_shortest(i64(self), F48_DOT16_FRACT_BITS, b)
}

// Creates a fixed point value from a f64.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
f2_dot14_from_f64 :: #force_inline proc(x: f64) -> F2_Dot14 {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f64(0.5), x)
	return F2_Dot14(saturating_cast(i16, x * f64(F2_DOT14_ONE) + half))
}

// Returns the value as an f64.
//
// This operation is lossless: all representable values can be
// round-tripped.
f2_dot14_to_f64 :: #force_inline proc(self: F2_Dot14) -> f64 {
	int_ := f64((i16(self) & F2_DOT14_INT_MASK) >> F2_DOT14_FRACT_BITS)
	fract := f64(i16(self) & ~F2_DOT14_INT_MASK) / f64(F2_DOT14_ONE)
	return int_ + fract
}

// Creates a fixed point value from a f64.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
f4_dot12_from_f64 :: #force_inline proc(x: f64) -> F4_Dot12 {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f64(0.5), x)
	return F4_Dot12(saturating_cast(i16, x * f64(F4_DOT12_ONE) + half))
}

// Returns the value as an f64.
//
// This operation is lossless: all representable values can be
// round-tripped.
f4_dot12_to_f64 :: #force_inline proc(self: F4_Dot12) -> f64 {
	int_ := f64((i16(self) & F4_DOT12_INT_MASK) >> F4_DOT12_FRACT_BITS)
	fract := f64(i16(self) & ~F4_DOT12_INT_MASK) / f64(F4_DOT12_ONE)
	return int_ + fract
}

// Creates a fixed point value from a f64.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
f6_dot10_from_f64 :: #force_inline proc(x: f64) -> F6_Dot10 {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f64(0.5), x)
	return F6_Dot10(saturating_cast(i16, x * f64(F6_DOT10_ONE) + half))
}

// Returns the value as an f64.
//
// This operation is lossless: all representable values can be
// round-tripped.
f6_dot10_to_f64 :: #force_inline proc(self: F6_Dot10) -> f64 {
	int_ := f64((i16(self) & F6_DOT10_INT_MASK) >> F6_DOT10_FRACT_BITS)
	fract := f64(i16(self) & ~F6_DOT10_INT_MASK) / f64(F6_DOT10_ONE)
	return int_ + fract
}

// Creates a fixed point value from a f64.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
fixed_from_f64 :: #force_inline proc(x: f64) -> Fixed {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f64(0.5), x)
	return Fixed(saturating_cast(i32, x * f64(FIXED_ONE) + half))
}

// Returns the value as an f64.
//
// This operation is lossless: all representable values can be
// round-tripped.
fixed_to_f64 :: #force_inline proc(self: Fixed) -> f64 {
	int_ := f64((i32(self) & FIXED_INT_MASK) >> FIXED_FRACT_BITS)
	fract := f64(i32(self) & ~FIXED_INT_MASK) / f64(FIXED_ONE)
	return int_ + fract
}

// Writes the shortest decimal that reads back as this value.
fixed_format :: proc(b: ^strings.Builder, self: Fixed) {
	fmt_shortest(i64(self), FIXED_FRACT_BITS, b)
}

fixed_debug_format :: proc(b: ^strings.Builder, self: Fixed) {
	fixed_format(b, self)
}

// Creates a fixed point value from a f64.
//
// This operation is lossy; the float will be rounded to the nearest
// representable value.
f26_dot6_from_f64 :: #force_inline proc(x: f64) -> F26_Dot6 {
	// Half a step away from zero, as the cast truncates.
	half := math.copy_sign(f64(0.5), x)
	return F26_Dot6(saturating_cast(i32, x * f64(F26_DOT6_ONE) + half))
}

// Returns the value as an f64.
//
// This operation is lossless: all representable values can be
// round-tripped.
f26_dot6_to_f64 :: #force_inline proc(self: F26_Dot6) -> f64 {
	int_ := f64((i32(self) & F26_DOT6_INT_MASK) >> F26_DOT6_FRACT_BITS)
	fract := f64(i32(self) & ~F26_DOT6_INT_MASK) / f64(F26_DOT6_ONE)
	return int_ + fract
}

// Writes the shortest decimal that reads back as this value.
f26_dot6_format :: proc(b: ^strings.Builder, self: F26_Dot6) {
	fmt_shortest(i64(self), F26_DOT6_FRACT_BITS, b)
}

// Format a fixed-point value as the shortest decimal that parses back to it.
//
// The value is exactly `raw / 2^fract_bits`. We pick the fewest fractional
// digits whose nearest decimal is strictly within half a step of it, as
// `fontTools`' `fixedToStr` does, and omit the decimal point for integral
// values.
@(private = "file")
fmt_shortest :: proc(raw: i64, fract_bits: u32, b: ^strings.Builder) {
	one := u128(1) << fract_bits
	magnitude := u128(unsigned_abs_i64(raw))
	pow := u128(1) // 10^places
	for places in u32(0) ..= 5 {
		digits := (2 * magnitude * pow + one) / (2 * one)
		// Rounding leaves `digits * one` within `one / 2` of `magnitude * pow`,
		// so five places always pass, since `one <= 2^16 < 10^5`.
		if abs_diff_u128(digits * one, magnitude * pow) * 2 < pow || places == 5 {
			buf: [32]u8
			if raw < 0 {
				strings.write_byte(b, '-')
			}
			strings.write_string(b, write_decimal(digits, places, &buf))
			return
		}
		pow *= 10
	}
}

// Write `digits / 10^places` as a decimal at the end of `buf` and return it.
@(private = "file")
write_decimal :: proc(digits: u128, places: u32, buf: ^[32]u8) -> string {
	digits := digits
	pos := len(buf)
	written: u32 = 0
	for written <= places || digits != 0 {
		if written == places && places != 0 {
			pos -= 1
			buf[pos] = '.'
		}
		pos -= 1
		buf[pos] = '0' + u8(digits % 10)
		digits /= 10
		written += 1
	}
	return string(buf[pos:])
}

// The magnitude of `x`, also of `min(i64)`: its negation wraps to the same
// bits.
@(private = "file")
unsigned_abs_i64 :: #force_inline proc(x: i64) -> u64 {
	return u64(-x) if x < 0 else u64(x)
}

@(private = "file")
abs_diff_u128 :: #force_inline proc(a, b: u128) -> u128 {
	return a - b if a >= b else b - a
}

// impl(Scalar)
f2_dot14_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == F2_Dot14 {
	return F2_Dot14(transmute(i16be)raw)
}

// impl(Scalar)
f2_dot14_to_raw :: #force_inline proc(self: F2_Dot14) -> [2]u8 {
	return transmute([2]u8)i16be(self)
}

// impl(Scalar)
f4_dot12_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == F4_Dot12 {
	return F4_Dot12(transmute(i16be)raw)
}

// impl(Scalar)
f4_dot12_to_raw :: #force_inline proc(self: F4_Dot12) -> [2]u8 {
	return transmute([2]u8)i16be(self)
}

// impl(Scalar)
f6_dot10_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == F6_Dot10 {
	return F6_Dot10(transmute(i16be)raw)
}

// impl(Scalar)
f6_dot10_to_raw :: #force_inline proc(self: F6_Dot10) -> [2]u8 {
	return transmute([2]u8)i16be(self)
}

// impl(Scalar)
fixed_from_raw :: #force_inline proc($T: typeid, raw: [4]u8) -> T where T == Fixed {
	return Fixed(transmute(i32be)raw)
}

// impl(Scalar)
fixed_to_raw :: #force_inline proc(self: Fixed) -> [4]u8 {
	return transmute([4]u8)i32be(self)
}

// Creates a 16.16 fixed point value from a 32 bit integer.
fixed_from_i32 :: #force_inline proc(i: i32) -> Fixed {
	return Fixed(i << 16)
}

// Converts a 16.16 fixed point value to a 32 bit integer, rounding off
// the fractional bits.
fixed_to_i32 :: #force_inline proc(self: Fixed) -> i32 {
	return (i32(self) + 0x8000) >> 16
}

// Converts a 16.16 to 26.6 fixed point value.
fixed_to_f26dot6 :: #force_inline proc(self: Fixed) -> F26_Dot6 {
	return F26_Dot6((i32(self) + 0x200) >> 10)
}

// Converts a 16.16 to 2.14 fixed point value.
//
// This specific conversion is defined by the spec:
// <https://learn.microsoft.com/en-us/typography/opentype/spec/otvaroverview#coordinate-scales-and-normalization>
//
// "5. Convert the final, normalized 16.16 coordinate value to 2.14 by this method: add 0x00000002,
// and sign-extend shift to the right by 2."
fixed_to_f2dot14 :: #force_inline proc(self: Fixed) -> F2_Dot14 {
	return F2_Dot14(i16((i32(self) + 2) >> 2)) // truncating
}

// Converts a 16.16 fixed point value to a single precision floating
// point value.
//
// This operation is lossy. Use `fixed_to_f64` for a lossless conversion.
fixed_to_f32 :: #force_inline proc(self: Fixed) -> f32 {
	SCALE_FACTOR :: f32(1.0 / 65536.0)
	return f32(i32(self)) * SCALE_FACTOR
}

// Converts a 16.16 to a 48.16 fixed point value.
//
// This conversion is exact.
fixed_to_f48dot16 :: #force_inline proc(self: Fixed) -> F48_Dot16 {
	return F48_Dot16(i64(self))
}

// Applies an item variation delta, returning the varied value as a
// single precision floating point number.
//
// A delta for a 16.16 valued target is a raw integer count of the
// target's own quantum, so the accumulated 48.16 delta is scaled by
// 1/65536 on application. The result is intentionally not rounded
// back to 16.16.
fixed_apply_delta :: #force_inline proc(self: Fixed, delta: F48_Dot16) -> f32 {
	return fixed_to_f32(self) + f32(f48_dot16_to_f64(delta) / 65536.0)
}

// Multiplies by a 32 bit integer, producing the product as a 48.16 fixed point
// value.
//
// This is the shape of variation delta accumulation: a raw integer delta scaled
// by a 16.16 scalar. The product of two 32 bit values is at most 2^62, so it
// cannot overflow.
fixed_mul_i32 :: #force_inline proc(self: Fixed, value: i32) -> F48_Dot16 {
	return F48_Dot16(i64(self) * i64(value))
}

// Creates a 26.6 fixed point value from a 32 bit integer.
f26_dot6_from_i32 :: #force_inline proc(i: i32) -> F26_Dot6 {
	return F26_Dot6(i << 6)
}

// Converts a 26.6 fixed point value to a 32 bit integer, rounding off
// the fractional bits.
f26_dot6_to_i32 :: #force_inline proc(self: F26_Dot6) -> i32 {
	return (i32(self) + 32) >> 6
}

// Converts a 26.6 fixed point value to a single precision floating
// point value.
//
// This operation is lossy. Use `f26_dot6_to_f64` for a lossless conversion.
f26_dot6_to_f32 :: #force_inline proc(self: F26_Dot6) -> f32 {
	SCALE_FACTOR :: f32(1.0 / 64.0)
	return f32(i32(self)) * SCALE_FACTOR
}

// Creates a 48.16 fixed point value from a 64 bit integer.
f48_dot16_from_i64 :: #force_inline proc(i: i64) -> F48_Dot16 {
	return F48_Dot16(i << 16)
}

// Creates a 48.16 fixed point value from a 32 bit integer.
f48_dot16_from_i32 :: #force_inline proc(i: i32) -> F48_Dot16 {
	return F48_Dot16(i64(i) << 16)
}

// Converts a 48.16 fixed point value to a 64 bit integer, rounding off
// the fractional bits.
f48_dot16_to_i64 :: #force_inline proc(self: F48_Dot16) -> i64 {
	return (i64(self) + 0x8000) >> 16
}

// Converts a 48.16 fixed point value to a 32 bit integer, rounding off
// the fractional bits.
//
// This truncates the integral bits if the value is too large to fit.
f48_dot16_to_i32 :: #force_inline proc(self: F48_Dot16) -> i32 {
	return i32(f48_dot16_to_i64(self)) // truncating
}

// Converts a 48.16 fixed point value to a single precision floating
// point value.
//
// This operation is lossy.
f48_dot16_to_f32 :: #force_inline proc(self: F48_Dot16) -> f32 {
	SCALE_FACTOR :: f64(1.0 / 65536.0)
	return f32(f64(i64(self)) * SCALE_FACTOR)
}

// Converts a 48.16 to a 16.16 fixed point value.
//
// The fractional bits carry over exactly; this truncates the integral
// bits if the value is too large to fit.
f48_dot16_to_fixed :: #force_inline proc(self: F48_Dot16) -> Fixed {
	return Fixed(i32(self)) // truncating
}

// Applies an item variation delta, returning the varied value as a
// single precision floating point number.
//
// A delta for a 2.14 valued target is a raw integer count of the
// target's own quantum, so the accumulated 48.16 delta is scaled by
// one quarter of one percent -- 1/16384 -- on application. The result
// is intentionally not rounded back to 2.14.
f2_dot14_apply_delta :: #force_inline proc(self: F2_Dot14, delta: F48_Dot16) -> f32 {
	return f2_dot14_to_f32(self) + f32(f48_dot16_to_f64(delta) / 16384.0)
}

// Converts a 2.14 to 16.16 fixed point value.
f2_dot14_to_fixed :: #force_inline proc(self: F2_Dot14) -> Fixed {
	return Fixed(i32(self) * 4)
}
