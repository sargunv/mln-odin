#+test
#+private file
package mln_third_party_i_float

import "base:intrinsics"
import "core:testing"

import "mln:support/testkit"

// A reference implementation over `u128`.
U_Int_Product128 :: struct {
	value: u128,
}

u_int_product128_multiply :: proc(a, b: u64) -> U_Int_Product128 {
	return U_Int_Product128{value = u128(a) * u128(b)}
}

u_int_product128_divide_with_rounding :: proc(self: U_Int_Product128, divisor: u64) -> u64 {
	assert(divisor > 0)
	assert(divisor < U64_LAST_BIT)

	divisor := u128(divisor)
	result := self.value / divisor
	remainder := self.value - result * divisor
	if remainder >= ((divisor >> 1) + (divisor & 1)) {
		return u64(result + 1)
	}
	return u64(result)
}

next_random :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 7
	state^ ~= state^ >> 9
	state^ ~= state^ << 8
	return state^
}

@(test)
port__int__number__product_uint__tests__test_composite_from_uint :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := composite_u_int_product_from_uint(7)

	testing.expect_value(t, value.high, 0)
	testing.expect_value(t, value.low, 7)
}

@(test)
port__int__number__product_uint__tests__test_composite_checked_add_carries_between_halves :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Composite_U_Int_Product {
		high = 7,
		low  = U64_MAX,
	}
	b := composite_u_int_product_from_uint(1)

	sum, ok := composite_u_int_product_checked_add(a, b)
	testing.expect(t, ok)
	testing.expect_value(t, sum, Composite_U_Int_Product{high = 8, low = 0})
}

@(test)
port__int__number__product_uint__tests__test_composite_checked_add_reports_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	max_ := Composite_U_Int_Product {
		high = U64_MAX,
		low  = U64_MAX,
	}

	_, ok := composite_u_int_product_checked_add(max_, composite_u_int_product_from_uint(1))
	testing.expect_value(t, ok, false)
}

@(test)
port__int__number__product_uint__tests__test_composite_checked_sub_borrows_between_halves :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Composite_U_Int_Product {
		high = 8,
		low  = 0,
	}
	b := composite_u_int_product_from_uint(1)

	difference, ok := composite_u_int_product_checked_sub(a, b)
	testing.expect(t, ok)
	testing.expect_value(t, difference, Composite_U_Int_Product{high = 7, low = U64_MAX})
	_, ok = composite_u_int_product_checked_sub(b, a)
	testing.expect_value(t, ok, false)
}

@(test)
port__int__number__product_uint__tests__test_composite_divide_rounding_up_with_high_part :: proc(t: ^testing.T) {
	testkit.begin(t)
	a: u64 = 0x3d92_38da_8840_c619
	b: u64 = 0x8e9e_5a83_c12f_0e93
	divisor: u64 = 0x29a0_9376_2663_471b

	composite := composite_u_int_product_multiply(a, b)
	reference := u_int_product128_multiply(a, b)

	testing.expect_value(
		t,
		composite_u_int_product_divide_with_rounding(composite, divisor),
		u_int_product128_divide_with_rounding(reference, divisor),
	)
}

@(test)
port__int__number__product_uint__tests__test_composite_divide_matches_u128_reference :: proc(t: ^testing.T) {
	testkit.begin(t)
	for i in u64(1) ..< 1024 {
		a := (i * 0x9e37_79b9_7f4a_7c15 + 0x0123_4567_89ab_cdef) & (U64_LAST_BIT - 1)
		b := (i * 0xbf58_476d_1ce4_e5b9 + 0x0fed_cba9_8765_4321) & (U64_LAST_BIT - 1)

		composite := composite_u_int_product_multiply(a, b)
		reference := u_int_product128_multiply(a, b)
		divisor := composite.high + (i & 0xffff) + 1

		testing.expect(t, divisor > composite.high)
		testing.expect(t, divisor < U64_LAST_BIT)
		testing.expect_value(
			t,
			composite_u_int_product_divide_with_rounding(composite, divisor),
			u_int_product128_divide_with_rounding(reference, divisor),
		)
	}
}

@(test)
port__int__number__product_uint__tests__test_composite_divide_matches_u128_reference_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	state: u64 = 0x4d59_5df4_d0f3_3173

	for _ in 0 ..< 10_000 {
		a := next_random(&state) & (U64_LAST_BIT - 1)
		b := next_random(&state) & (U64_LAST_BIT - 1)
		composite := composite_u_int_product_multiply(a, b)
		reference := u_int_product128_multiply(a, b)

		offset := (next_random(&state) & 0xffff) + 1
		divisor := composite.high + offset

		testing.expect(t, divisor > composite.high)
		testing.expect(t, divisor < U64_LAST_BIT)
		testing.expect_value(
			t,
			composite_u_int_product_divide_with_rounding(composite, divisor),
			u_int_product128_divide_with_rounding(reference, divisor),
		)
	}
}

@(test)
port__int__number__product_uint__tests__test_basic :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(2, 3)
	testing.expect_value(t, result.high, 0)
	testing.expect_value(t, result.low, 6)
}

@(test)
port__int__number__product_uint__tests__test_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0x1_0000_0000, 0x1_0000_0000)
	testing.expect_value(t, result.high, 1)
	testing.expect_value(t, result.low, 0)
}

@(test)
port__int__number__product_uint__tests__test_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF)
	testing.expect_value(t, result.high, 0xFFFF_FFFF_FFFF_FFFE)
	testing.expect_value(t, result.low, 1)
}

@(test)
port__int__number__product_uint__tests__test_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0, 1234567890)
	testing.expect_value(t, result.high, 0)
	testing.expect_value(t, result.low, 0)
}

@(test)
port__int__number__product_uint__tests__test_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(1, 1234567890)
	testing.expect_value(t, result.high, 0)
	testing.expect_value(t, result.low, 1234567890)
}

@(test)
port__int__number__product_uint__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0xFFFF_0000_FFFF_FFFF, 0xFFFF_FFFF_0000_FFFF)
	testing.expect_value(t, result.high, 0xFFFF_0000_0001_FFFC)
	testing.expect_value(t, result.low, 0x1_FFFF_FFFF_0001)
}

@(test)
port__int__number__product_uint__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0x825e0a1f447a9d0f, 0xbeae05eb50b368cd)
	testing.expect_value(t, result.high, 0x611a6a71c1b2333b)
	testing.expect_value(t, result.low, 0x967f7971277add03)
}

@(test)
port__int__number__product_uint__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0xa40f0cc4738525b, 0xc4339113aff1fb8)
	testing.expect_value(t, result.high, 0x7dbc91bf17af89)
	testing.expect_value(t, result.low, 0x76583e40a9193668)
}

@(test)
port__int__number__product_uint__tests__test_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0x013d10e9cab6d9101, 0x0ac718b6798f0cc2b)
	testing.expect_value(t, result.high, 0xd593fe33e37ff5f)
	testing.expect_value(t, result.low, 0xc8adf423a3e4272b)
}

@(test)
port__int__number__product_uint__tests__test_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0xfb1d552bec078d70, 0xcf842b7995bb80d0)
	testing.expect_value(t, result.high, 0xcb8e5da39f8b7104)
	testing.expect_value(t, result.low, 0xcbf4a27a0daaeb00)
}

@(test)
port__int__number__product_uint__tests__test_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0x38f44d557e6d9bc0, 0xb5f343ebf6828e7f)
	testing.expect_value(t, result.high, 0x287ad9af49e2acce)
	testing.expect_value(t, result.low, 0x86a08a1e1c44c440)
}

@(test)
port__int__number__product_uint__tests__test_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0x5522e2b50ba73069, 0x13bdc5312abbf74)
	testing.expect_value(t, result.high, 0x690b32901dff58)
	testing.expect_value(t, result.low, 0xcab645dabd034694)
}

@(test)
port__int__number__product_uint__tests__test_7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0xfa2d1b0f09047b2a, 0xb0d6f746db94b662)
	testing.expect_value(t, result.high, 0xacd115f5b8cb70b0)
	testing.expect_value(t, result.low, 0xf7144b9ac58f0214)
}

@(test)
port__int__number__product_uint__tests__test_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0x24346c19605512a6, 0x6ccd292ea2c6cb3)
	testing.expect_value(t, result.high, 0xf63216842b6cea)
	testing.expect_value(t, result.low, 0xaec56ab92fe21212)
}

@(test)
port__int__number__product_uint__tests__test_9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0xe9ffe90c7f3adc66, 0xebc8a042d873cba1)
	testing.expect_value(t, result.high, 0xd7854d59960a17c4)
	testing.expect_value(t, result.low, 0xbc51dd72c29b7e26)
}

@(test)
port__int__number__product_uint__tests__test_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := composite_u_int_product_multiply(0x22e0c81bc93e3a9, 0xa036a6c01e0db3)
	testing.expect_value(t, result.high, 0x15d3ef338213a)
	testing.expect_value(t, result.low, 0x65039ef3cbc5c42b)
}
