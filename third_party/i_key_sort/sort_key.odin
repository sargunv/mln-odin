// Package i_key_sort sorts slices by one or two integer keys, and then by a
// comparison if one is given: it spreads the elements over bins by key, which is
// faster than comparing them when there are many.
//
// It follows the i_key_sort crate 0.12.0 (MIT), and leaves equal elements in the
// same order as it does.
package mln_third_party_i_key_sort

import "base:intrinsics"

// A key's type is one with a member in the proc groups `sort_key_distance_bits`
// and `sort_key_shifted_distance`, which are generated from this file's
// `impl(SortKey)` marks.

// Returns the number of bits required to represent `self - other`.
// impl(SortKey)
u8_distance_bits :: proc(self, other: u8) -> int {
	assert(self >= other, "distance_bits() requires self >= other")
	return unsigned_bits(self - other)
}

// Returns `(self - other) >> shift`, saturated to the `int` range.
//
// The distance must be shifted before it is converted to `int`.
// impl(SortKey)
u8_shifted_distance :: proc(self, other: u8, shift: int) -> int {
	assert(self >= other, "shifted_distance() requires self >= other")
	return unsigned_shifted(self - other, shift)
}

// Returns the number of bits required to represent `self - other`.
// impl(SortKey)
u32_distance_bits :: proc(self, other: u32) -> int {
	assert(self >= other, "distance_bits() requires self >= other")
	return unsigned_bits(self - other)
}

// Returns `(self - other) >> shift`, saturated to the `int` range.
//
// The distance must be shifted before it is converted to `int`.
// impl(SortKey)
u32_shifted_distance :: proc(self, other: u32, shift: int) -> int {
	assert(self >= other, "shifted_distance() requires self >= other")
	return unsigned_shifted(self - other, shift)
}

// Returns the number of bits required to represent `self - other`.
// impl(SortKey)
u64_distance_bits :: proc(self, other: u64) -> int {
	assert(self >= other, "distance_bits() requires self >= other")
	return unsigned_bits(self - other)
}

// Returns `(self - other) >> shift`, saturated to the `int` range.
//
// The distance must be shifted before it is converted to `int`.
// impl(SortKey)
u64_shifted_distance :: proc(self, other: u64, shift: int) -> int {
	assert(self >= other, "shifted_distance() requires self >= other")
	return unsigned_shifted(self - other, shift)
}

// Returns the number of bits required to represent `self - other`.
// impl(SortKey)
int_distance_bits :: proc(self, other: int) -> int {
	assert(self >= other, "distance_bits() requires self >= other")
	return unsigned_bits(uint(self) - uint(other))
}

// Returns `(self - other) >> shift`, saturated to the `int` range.
//
// The distance must be shifted before it is converted to `int`.
// impl(SortKey)
int_shifted_distance :: proc(self, other: int, shift: int) -> int {
	assert(self >= other, "shifted_distance() requires self >= other")
	return unsigned_shifted(uint(self) - uint(other), shift)
}

// Returns the number of bits required to represent `self - other`.
// impl(SortKey)
i32_distance_bits :: proc(self, other: i32) -> int {
	assert(self >= other, "distance_bits() requires self >= other")
	return unsigned_bits(abs_diff(self, other))
}

// Returns `(self - other) >> shift`, saturated to the `int` range.
//
// The distance must be shifted before it is converted to `int`.
// impl(SortKey)
i32_shifted_distance :: proc(self, other: i32, shift: int) -> int {
	assert(self >= other, "shifted_distance() requires self >= other")
	return unsigned_shifted(abs_diff(self, other), shift)
}

// Returns the number of bits required to represent `self - other`.
// impl(SortKey)
i64_distance_bits :: proc(self, other: i64) -> int {
	assert(self >= other, "distance_bits() requires self >= other")
	return unsigned_bits(abs_diff(self, other))
}

// Returns `(self - other) >> shift`, saturated to the `int` range.
//
// The distance must be shifted before it is converted to `int`.
// impl(SortKey)
i64_shifted_distance :: proc(self, other: i64, shift: int) -> int {
	assert(self >= other, "shifted_distance() requires self >= other")
	return unsigned_shifted(abs_diff(self, other), shift)
}

// The number of bits that `distance` takes.
@(private = "file")
unsigned_bits :: proc(distance: $U) -> int where intrinsics.type_is_unsigned(U) {
	return int(size_of(U) * 8) - int(intrinsics.count_leading_zeros(distance))
}

// `distance >> shift`, saturated to the `int` range; 0 for a shift by the type's
// width or more.
@(private = "file")
unsigned_shifted :: proc(distance: $U, shift: int) -> int where intrinsics.type_is_unsigned(U) {
	if shift < 0 || shift >= size_of(U) * 8 {
		return 0
	}
	shifted := distance >> uint(shift)
	when size_of(U) < size_of(int) {
		return int(shifted)
	} else {
		return int(min(shifted, U(max(int))))
	}
}

// The distance between `a` and `b` in the unsigned type of the same width.
@(private = "file")
abs_diff :: proc(a, b: $I) -> (distance: intrinsics.type_integer_to_unsigned(I)) where intrinsics.type_is_integer(I),
	!intrinsics.type_is_unsigned(I) {
	U :: intrinsics.type_integer_to_unsigned(I)
	// The two's-complement difference is exact in the unsigned type.
	return U(b) - U(a) if a < b else U(a) - U(b)
}
