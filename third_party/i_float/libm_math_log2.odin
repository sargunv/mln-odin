package mln_third_party_i_float

/* origin: FreeBSD /usr/src/lib/msun/src/e_log2.c */
/*
 * ====================================================
 * Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
 *
 * Developed at SunSoft, a Sun Microsystems, Inc. business.
 * Permission to use, copy, modify, and distribute this
 * software is freely granted, provided that this notice
 * is preserved.
 * ====================================================
 */
/*
 * Return the base 2 logarithm of x.  See log.c for most comments.
 *
 * Reduce x to 2^k (1+f) and calculate r = log(1+f) - f + f*f/2
 * as in log.c, then combine and scale in extra precision:
 *    log2(x) = (f - f*f/2 + r)/log(2) + k
 */

// The constants are written as their bit patterns.
@(private = "file")
IVLN2HI :: f64(0h3ff71547_65200000) /* 1.44269504072144627571e+00 */
@(private = "file")
IVLN2LO :: f64(0h3de705fc_2eefa200) /* 1.67517131648865118353e-10 */
@(private = "file")
LG1 :: f64(0h3FE55555_55555593) /* 6.666666666666735130e-01 */
@(private = "file")
LG2 :: f64(0h3FD99999_9997FA04) /* 3.999999999940941908e-01 */
@(private = "file")
LG3 :: f64(0h3FD24924_94229359) /* 2.857142874366239149e-01 */
@(private = "file")
LG4 :: f64(0h3FCC71C5_1D8E78AF) /* 2.222219843214978396e-01 */
@(private = "file")
LG5 :: f64(0h3FC74664_96CB03DE) /* 1.818357216161805012e-01 */
@(private = "file")
LG6 :: f64(0h3FC39A09_D078C69F) /* 1.531383769920937332e-01 */
@(private = "file")
LG7 :: f64(0h3FC2F112_DF3E5244) /* 1.479819860511658591e-01 */

// The base 2 logarithm of `x` (f64).
@(private)
log2 :: proc(x: f64) -> f64 {
	x := x
	x1p54 := transmute(f64)u64(0x4350000000000000) // 0x1p54 === 2 ^ 54

	ui := transmute(u64)x
	hx := u32(ui >> 32)
	k: i32
	if hx < 0x00100000 || (hx >> 31) > 0 {
		if ui << 1 == 0 {
			return -1. / (x * x) /* log(+-0)=-inf */
		}
		if (hx >> 31) > 0 {
			return (x - x) / 0.0 /* log(-#) = NaN */
		}
		/* subnormal number, scale x up */
		k -= 54
		x *= x1p54
		ui = transmute(u64)x
		hx = u32(ui >> 32)
	} else if hx >= 0x7ff00000 {
		return x
	} else if hx == 0x3ff00000 && ui << 32 == 0 {
		return 0.
	}

	/* reduce x into [sqrt(2)/2, sqrt(2)] */
	hx += 0x3ff00000 - 0x3fe6a09e
	k += i32(hx >> 20) - 0x3ff
	hx = (hx & 0x000fffff) + 0x3fe6a09e
	ui = (u64(hx) << 32) | (ui & 0xffffffff)
	x = transmute(f64)ui

	f := x - 1.0
	hfsq := 0.5 * f * f
	s := f / (2.0 + f)
	z := s * s
	w := z * z
	t1 := w * (LG2 + w * (LG4 + w * LG6))
	t2 := z * (LG1 + w * (LG3 + w * (LG5 + w * LG7)))
	r := t2 + t1

	/* hi+lo = f - hfsq + s*(hfsq+R) ~ log(1+f) */
	hi := transmute(f64)(transmute(u64)(f - hfsq) & 0xffffffff_00000000)
	lo := f - hi - hfsq + s * (hfsq + r)

	val_hi := hi * IVLN2HI
	val_lo := (lo + hi) * IVLN2LO + lo * IVLN2HI

	/* spadd(val_hi, val_lo, y), except for not using double_t: */
	y := f64(k)
	w = y + val_hi
	val_lo += (y - w) + val_hi

	return val_lo + w
}
