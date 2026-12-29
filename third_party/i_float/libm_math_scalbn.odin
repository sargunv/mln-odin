package mln_third_party_i_float

// Scale the exponent.
//
// From N3220:
//
// > The scalbn and scalbln functions compute `x * b^n`, where `b = FLT_RADIX` if the return type
// > of the function is a standard floating type, or `b = 10` if the return type of the function
// > is a decimal floating type. A range error occurs for some finite x, depending on n.
// >
// > [...]
// >
// > * `scalbn(±0, n)` returns `±0`.
// > * `scalbn(x, 0)` returns `x`.
// > * `scalbn(±∞, n)` returns `±∞`.
// >
// > If the calculation does not overflow or underflow, the returned value is exact and
// > independent of the current rounding direction mode.
@(private)
scalbn :: proc(x: f64, n: i32) -> f64 {
	x, n := x, n

	// Bits including the implicit bit
	sig_total_bits :: F64_SIG_BITS + 1

	// Maximum and minimum values when biased
	exp_max :: F64_EXP_MAX
	exp_min :: F64_EXP_MIN

	// 2 ^ Emax, maximum positive with null significand (0x1p1023 for f64)
	f_exp_max := f64_from_parts(false, F64_EXP_BIAS << 1, 0)

	// 2 ^ Emin, minimum positive normal with null significand (0x1p-1022 for f64)
	f_exp_min := f64_from_parts(false, 1, 0)

	// 2 ^ sig_total_bits, moltiplier to normalize subnormals (0x1p53 for f64)
	f_pow_subnorm := f64_from_parts(false, sig_total_bits + F64_EXP_BIAS, 0)

	/*
	 * The goal is to multiply `x` by a scale factor that applies `n`. However, there are cases
	 * where `2^n` is not representable by `F` but the result should be, e.g. `x = 2^Emin` with
	 * `n = -EMin + 2` (one out of range of 2^Emax). To get around this, reduce the magnitude of
	 * the final scale operation by prescaling by the max/min power representable by `F`.
	 */

	if n > exp_max {
		// Worse case positive `n`: `x`  is the minimum subnormal value, the result is `F::MAX`.
		// This can be reached by three scaling multiplications (two here and one final).
		#assert(-exp_min + i32(F64_SIG_BITS) + exp_max <= exp_max * 3)

		x *= f_exp_max
		n -= exp_max
		if n > exp_max {
			x *= f_exp_max
			n = min(n - exp_max, exp_max)
		}
	} else if n < exp_min {
		// When scaling toward 0, the prescaling is limited to a value that does not allow `x` to
		// go subnormal. This avoids double rounding.

		// `mul` s.t. `!(x * mul).is_subnormal() ∀ x`
		mul := f_exp_min * f_pow_subnorm
		add :: -exp_min - i32(sig_total_bits)

		// Worse case negative `n`: `x`  is the maximum positive value, the result is `F::MIN`.
		// This must be reachable by three scaling multiplications (two here and one final).
		#assert(-exp_min + i32(F64_SIG_BITS) + exp_max <= add * 2 + -exp_min)

		x *= mul
		n += add

		if n < exp_min {
			x *= mul
			n = max(n + add, exp_min)
		}
	}

	scale := f64_from_parts(false, u32(i32(F64_EXP_BIAS) + n), 0)
	return x * scale
}

// The layout of an f64.
@(private = "file")
F64_SIG_BITS :: u32(52)
@(private = "file")
F64_EXP_SAT :: u32(1 << (64 - F64_SIG_BITS - 1)) - 1
@(private = "file")
F64_EXP_BIAS :: F64_EXP_SAT >> 1
@(private = "file")
F64_EXP_MAX :: i32(F64_EXP_BIAS)
@(private = "file")
F64_EXP_MIN :: -(F64_EXP_MAX - 1)
@(private = "file")
F64_SIG_MASK :: u64(1 << F64_SIG_BITS) - 1

// The value with the given sign, biased exponent and significand.
@(private = "file")
f64_from_parts :: proc(negative: bool, exponent: u32, significand: u64) -> f64 {
	bits := (u64(negative) << (64 - 1)) | (u64(exponent & F64_EXP_SAT) << F64_SIG_BITS) | (significand & F64_SIG_MASK)
	return transmute(f64)bits
}
