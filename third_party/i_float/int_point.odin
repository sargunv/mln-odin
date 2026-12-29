package mln_third_party_i_float

import "core:fmt"
import "core:slice"
import "core:strings"

// A two-dimensional integer point.
//
// # Arithmetic range
//
// Point differences use `Int_Vector` and therefore widen each coordinate to
// `i64`. Products of those components are still evaluated in the same wide
// type. A conservative common precondition for `int_point_dot_product`,
// `int_point_cross_product`, `int_point_sqr_length`,
// `int_point_sqr_distance`, and operations on vectors obtained by
// subtracting points is:
//
// ```text
// -2^(32 - 2) < coordinate < 2^(32 - 2)
// ```
//
// Use `int_point_is_in_safe_range` to check this precondition.
//
// This guarantees enough headroom for a point difference and for the sum or
// difference of two products. Arithmetic is unchecked and wraps. Callers may
// use a wider range only when they prove that the intermediate values used by
// their particular algorithm still fit.
Int_Point :: struct {
	x: i32,
	y: i32,
}

INT_POINT_ZERO :: Int_Point{}
INT_POINT_EMPTY :: Int_Point {
	x = I32_MAX,
	y = I32_MAX,
}

// Returns whether both coordinates are in the conservative arithmetic range.
//
// Each coordinate must be strictly between `-2^(32 - 2)` and `2^(32 - 2)`.
// See the type's arithmetic range documentation.
int_point_is_in_safe_range :: proc(self: Int_Point) -> bool {
	LIMIT :: i32(1) << (I32_BITS - 2)
	return self.x > -LIMIT && self.x < LIMIT && self.y > -LIMIT && self.y < LIMIT
}

int_point_cross_product :: proc(self, v: Int_Point) -> i64 {
	return i64(self.x) * i64(v.y) - i64(self.y) * i64(v.x)
}

int_point_dot_product :: proc(self, v: Int_Point) -> i64 {
	return i64(self.x) * i64(v.x) + i64(self.y) * i64(v.y)
}

int_point_sqr_length :: proc(self: Int_Point) -> u64 {
	x := i64(self.x)
	y := i64(self.y)
	return u64(x * x) + u64(y * y)
}

int_point_sqr_distance :: proc(self, other: Int_Point) -> u64 {
	return int_vector_sqr_length(int_point_sub(self, other))
}

// Writes `[x, y]`.
int_point_format :: proc(b: ^strings.Builder, self: Int_Point) {
	fmt.sbprintf(b, "[%d, %d]", self.x, self.y)
}

int_point_from_array2_i32 :: proc(value: [2]i32) -> Int_Point {
	return {value[0], value[1]}
}

// Orders by `x`, then `y`.
int_point_cmp :: proc(self, other: Int_Point) -> slice.Ordering {
	if self.x != other.x {
		return .Less if self.x < other.x else .Greater
	}
	return slice.cmp(self.y, other.y)
}

// The sums wrap.
int_point_add :: proc(self, other: Int_Point) -> Int_Point {
	return {x = self.x + other.x, y = self.y + other.y}
}

// The difference as a wide vector, exact for every pair of points.
int_point_sub :: proc(self, other: Int_Point) -> Int_Vector {
	return {x = i64(self.x) - i64(other.x), y = i64(self.y) - i64(other.y)}
}

// Keeps the low 32 bits of each component.
int_point_from_int_vector :: proc(value: Int_Vector) -> Int_Point {
	return {x = i32(value.x), y = i32(value.y)}
}
