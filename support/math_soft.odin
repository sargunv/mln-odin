package mln_support

import "base:intrinsics"

// `x * y + z` with one rounding and `x % y`, in integers. WebAssembly has no
// instruction for them, so LLVM calls the C library's `fma` and `fmod`: in the
// browser, those at the end.

when ODIN_OS == .JS || ODIN_TEST {
	// `x * y + z`, rounded once, to the nearest float and to an even one of two.
	@(private, require_results)
	soft_fma :: proc "contextless" (x, y, z: $F) -> F where F == f64 || F == f32 {
		product := x * y
		// Zeros, infinities and NaNs lose nothing in two steps.
		if x == 0 || y == 0 || !is_finite(x) || !is_finite(y) || !is_finite(z) {
			return product + z if is_finite(z) || !is_finite(x) || !is_finite(y) else z
		}
		if z == 0 {
			return product
		}
		mx, x_exponent := float_parts(x)
		my, y_exponent := float_parts(y)
		mz, z_exponent := float_parts(z)

		// Both terms with their highest bit at `TOP`: a product has 106 bits at
		// most, so 20 below it are zeros.
		TOP :: 125
		large := u128(mx) * u128(my)
		small := u128(mz)
		large_exponent, small_exponent := x_exponent + y_exponent, z_exponent
		shift := TOP - (127 - int(intrinsics.count_leading_zeros(large)))
		large, large_exponent = large << uint(shift), large_exponent - shift
		shift = TOP - (127 - int(intrinsics.count_leading_zeros(small)))
		small, small_exponent = small << uint(shift), small_exponent - shift

		negative := (x < 0) != (y < 0)
		small_negative := z < 0
		if small_exponent > large_exponent || small_exponent == large_exponent && small > large {
			large, small = small, large
			large_exponent, small_exponent = small_exponent, large_exponent
			negative, small_negative = small_negative, negative
		}
		if distance := uint(large_exponent - small_exponent); distance >= 128 {
			small = 1
		} else if distance > 0 {
			// The lowest bit stands for all that the shift drops. Dropping any takes a
			// distance of 20, so the difference keeps its highest bits.
			small = small >> distance | u128(small << (128 - distance) != 0)
		}
		sum := large + small if negative == small_negative else large - small
		return float_from_parts(F, negative, sum, large_exponent)
	}

	// The remainder of `x / y`, exact, with the sign of `x`: NaN for an infinite `x`
	// or a zero `y`.
	@(private, require_results)
	soft_fmod :: proc "contextless" (x, y: $F) -> F where F == f64 || F == f32 {
		if !is_finite(x) || y != y || y == 0 {
			return (x * y) / (x * y)
		}
		if abs(x) < abs(y) {
			return x
		}
		rest, exponent := float_parts(x)
		divisor, divisor_exponent := float_parts(y)
		// 11 bits of quotient at a time: `rest` stays under 2^53.
		for exponent > divisor_exponent && rest != 0 {
			shift := min(exponent - divisor_exponent, 11)
			rest = (rest << uint(shift)) % divisor
			exponent -= shift
		}
		// `x` is not under `y`, so its lowest bit isn't either.
		rest %= divisor
		if rest == 0 {
			return -F(0) if x < 0 else 0
		}
		return float_from_parts(F, x < 0, u128(rest), exponent)
	}

	// A finite float as an integer and a power of two: `abs(x)` is
	// `mantissa * 2^exponent`.
	@(private = "file")
	float_parts :: proc "contextless" (x: $F) -> (mantissa: u64, exponent: int) {
		when F == f64 {
			bits := transmute(u64)x
			FRACTION, EXPONENT, LOWEST :: 52, 0x7ff, -1074
		} else {
			bits := u64(transmute(u32)x)
			FRACTION, EXPONENT, LOWEST :: 23, 0xff, -149
		}
		mantissa = bits & (1 << FRACTION - 1)
		biased := int(bits >> FRACTION) & EXPONENT
		if biased == 0 {
			return mantissa, LOWEST
		}
		return mantissa | 1 << FRACTION, LOWEST + biased - 1
	}

	// `mantissa * 2^exponent`, rounded to the nearest float and to an even one of
	// two; 0 for a zero `mantissa`.
	@(private = "file")
	float_from_parts :: proc "contextless" ($F: typeid, negative: bool, mantissa: u128, exponent: int) -> F {
		when F == f64 {
			U :: u64
			FRACTION, EXPONENT, LOWEST :: 52, 0x7ff, -1074
		} else {
			U :: u32
			FRACTION, EXPONENT, LOWEST :: 23, 0xff, -149
		}
		if mantissa == 0 {
			return 0
		}
		length := 128 - int(intrinsics.count_leading_zeros(mantissa))
		// The lowest bit that a float of this size, or a subnormal one, has.
		lowest := max(exponent + length - (FRACTION + 1), LOWEST)
		kept: U
		if drop := lowest - exponent; drop <= 0 {
			kept = U(mantissa << uint(-drop))
		} else if drop <= 127 {
			kept = U(mantissa >> uint(drop))
			dropped := mantissa & (u128(1) << uint(drop) - 1)
			half := u128(1) << uint(drop - 1)
			if dropped > half || dropped == half && kept & 1 == 1 {
				kept += 1 // may carry into the next power of two
			}
		}
		// The highest bit of `kept` adds the 1 that `lowest` leaves off.
		biased := lowest - LOWEST
		if biased >= EXPONENT - 1 {
			biased, kept = EXPONENT, 0 // infinity
		}
		bits := U(biased) << FRACTION + kept
		if negative {
			bits |= 1 << (8 * size_of(U) - 1)
		}
		return transmute(F)bits
	}
}

when ODIN_OS == .JS {
	@(export, private = "file")
	fma :: proc "c" (x, y, z: f64) -> f64 {
		return soft_fma(x, y, z)
	}

	@(export, private = "file")
	fmaf :: proc "c" (x, y, z: f32) -> f32 {
		return soft_fma(x, y, z)
	}

	@(export, private = "file")
	fmod :: proc "c" (x, y: f64) -> f64 {
		return soft_fmod(x, y)
	}

	@(export, private = "file")
	fmodf :: proc "c" (x, y: f32) -> f32 {
		return soft_fmod(x, y)
	}
}
