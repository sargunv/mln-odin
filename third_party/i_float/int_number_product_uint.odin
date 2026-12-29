package mln_third_party_i_float

import "base:intrinsics"
import "core:slice"

// An exact 128-bit unsigned value, `high * 2^64 + low`: the product of two
// `u64`s and the sums and differences of such products.
Composite_U_Int_Product :: struct {
	high: u64,
	low:  u64,
}

// The sum of three values as (low word, high word).
@(private = "file")
composite_u_int_product_sum :: proc(a, b, d: u64) -> (low: u64, high: u64) {
	s0, overflow0 := intrinsics.overflow_add(a, b)
	s1, overflow1 := intrinsics.overflow_add(s0, d)
	return s1, u64(overflow0) + u64(overflow1)
}

composite_u_int_product_from_uint :: proc(value: u64) -> Composite_U_Int_Product {
	return {high = 0, low = value}
}

// The exact product `a * b`.
composite_u_int_product_multiply :: proc(a, b: u64) -> Composite_U_Int_Product {
	if u64_leading_zeros(a) + u64_leading_zeros(b) >= U64_BITS {
		return {high = 0, low = a * b}
	}

	a1 := a >> U64_HALF_BITS
	a0 := a & U64_HALF_MASK
	b1 := b >> U64_HALF_BITS
	b0 := b & U64_HALF_MASK

	ab00 := a0 * b0
	m_partial, m_high := composite_u_int_product_sum(a0 * b1, a1 * b0, ab00 >> U64_HALF_BITS)
	high := a1 * b1 + (m_partial >> U64_HALF_BITS) + (m_high << U64_HALF_BITS)

	low := (m_partial << U64_HALF_BITS) | (ab00 & U64_HALF_MASK)

	return {high = high, low = low}
}

// Adds two extended-width values; `ok` is false on overflow.
composite_u_int_product_checked_add :: proc(
	self, other: Composite_U_Int_Product,
) -> (
	sum: Composite_U_Int_Product,
	ok: bool,
) {
	low, carry := intrinsics.overflow_add(self.low, other.low)
	high, overflow0 := intrinsics.overflow_add(self.high, other.high)
	overflow1: bool
	high, overflow1 = intrinsics.overflow_add(high, u64(carry))

	if overflow0 || overflow1 {
		return {}, false
	}
	return {high = high, low = low}, true
}

// Subtracts two extended-width values; `ok` is false when the result would be
// negative.
composite_u_int_product_checked_sub :: proc(
	self, other: Composite_U_Int_Product,
) -> (
	difference: Composite_U_Int_Product,
	ok: bool,
) {
	if composite_u_int_product_cmp(self, other) == .Less {
		return {}, false
	}

	borrow := u64(self.low < other.low)
	return {high = self.high - other.high - borrow, low = self.low - other.low}, true
}

// Divides this extended-width value by `divisor` and rounds to the nearest
// integer.
//
// The caller must guarantee that `divisor` is non-zero and its highest bit is
// not set: `0 < divisor < U64_LAST_BIT`. The rounded quotient must fit in
// `u64`.
composite_u_int_product_divide_with_rounding :: proc(self: Composite_U_Int_Product, divisor: u64) -> u64 {
	assert(divisor > 0)
	assert(divisor < U64_LAST_BIT)
	assert(self.high < divisor)

	if self.high == 0 {
		result := self.low / divisor
		remainder := self.low - result * divisor
		half := (divisor >> 1) + (divisor & 1)
		round_up := remainder >= half
		assert(result < U64_MAX || !round_up)

		return result + 1 if round_up else result
	}

	dn := u64_leading_zeros(divisor)
	norm_divisor := divisor << dn
	// `dn` is at least 1 (the divisor's highest bit is clear), so the shift
	// stays below 64.
	norm_dividend_high := (self.high << dn) | (self.low >> (U64_BITS - dn))
	norm_dividend_low := self.low << dn

	quotient: u64

	for _ in 0 ..< U64_BITS {
		bit := norm_dividend_high & U64_LAST_BIT != 0
		norm_dividend_high = (norm_dividend_high << 1) | (norm_dividend_low >> U64_LAST_BIT_INDEX)
		norm_dividend_low <<= 1
		quotient <<= 1
		if norm_dividend_high >= norm_divisor || bit {
			norm_dividend_high = norm_dividend_high - norm_divisor
			quotient |= 1
		}
	}

	// Check remainder for rounding
	remainder := norm_dividend_high >> dn
	half := (divisor >> 1) + (divisor & 1)
	round_up := remainder >= half
	assert(quotient < U64_MAX || !round_up)

	if round_up {
		quotient += 1
	}

	return quotient
}

composite_u_int_product_cmp :: proc(self, other: Composite_U_Int_Product) -> slice.Ordering {
	if self.high != other.high {
		return slice.cmp(self.high, other.high)
	}
	return slice.cmp(self.low, other.low)
}
