#+test
#+private file
package mln_support

import "base:intrinsics"
import "core:testing"
import "mln:support/testkit"

// The next number of a fixed sequence that looks random.
next :: proc(state: ^u64) -> u64 {
	state^ += 0x9e37_79b9_7f4a_7c15
	z := state^
	z = (z ~ (z >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

// Every kind of float: any bits, and a few significant ones near 1, near the
// largest and among the subnormal ones.
some_float :: proc($F: typeid, state: ^u64) -> F {
	when F == f64 {
		U, FRACTION, ONE :: u64, 52, 0x3ff
	} else {
		U, FRACTION, ONE :: u32, 23, 0x7f
	}
	bits := U(next(state))
	choice := next(state)
	fraction := bits & (1 << FRACTION - 1)
	if choice & 8 != 0 {
		// Few bits, for ties and exact results.
		fraction &= ~U(0) << uint(FRACTION - 1 - choice >> 8 % 8)
	}
	sign := bits & (1 << (8 * size_of(U) - 1))
	switch choice % 8 {
	case 0, 1:
		return transmute(F)bits
	case 2:
		return transmute(F)(sign | fraction) // subnormal, or zero
	case 3:
		return transmute(F)(sign | U(2 * ONE - U(choice >> 16 % 4)) << FRACTION | fraction)
	}
	return transmute(F)(sign | U(ONE - 4 + U(choice >> 16 % 60) / 7) << FRACTION | fraction)
}

expect_same_bits :: proc(t: ^testing.T, got, want: $F, what: string, args: ..F) -> bool {
	same := got == want && (1 / got == 1 / want) || got != got && want != want
	if same {
		return true
	}
	when F == f64 {
		return testing.expectf(
			t,
			false,
			"%s of %x: %x, not %x",
			what,
			transmute([]u64)args,
			transmute(u64)got,
			transmute(u64)want,
		)
	} else {
		return testing.expectf(
			t,
			false,
			"%s of %x: %x, not %x",
			what,
			transmute([]u32)args,
			transmute(u32)got,
			transmute(u32)want,
		)
	}
}

compare :: proc(t: ^testing.T, $F: typeid) {
	state := u64(1)
	for _ in 0 ..< 500_000 {
		a, b, c := some_float(F, &state), some_float(F, &state), some_float(F, &state)
		if next(&state) % 4 == 0 {
			c = -a * b // the sum is the product's rounding error
		}
		expect_same_bits(t, soft_fma(a, b, c), intrinsics.fused_mul_add(a, b, c), "soft_fma", a, b, c) or_break
		expect_same_bits(t, soft_fmod(a, b), fmod(a, b), "soft_fmod", a, b) or_break
	}
}

@(test)
port__math_soft__is_the_c_library_s_to_the_bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	compare(t, f64)
	compare(t, f32)
}
