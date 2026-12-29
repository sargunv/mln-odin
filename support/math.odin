package mln_support

// The logarithms, `exp2`, `expm1`, the tangent, the inverse and hyperbolic
// functions, the roots and `fmod`, of `f32` and `f64`. They are the C library's,
// whose last bits the expected images and golden files pin and core:math's
// differ in; in the browser, JavaScript's.
//
// `ln(x) / ln(b)` is the logarithm to base `b`, and `atanh(x)` is
// `0.5 * log1p((2 * x) / (1 - x))`.

acos :: proc {
	acos_f32,
	acos_f64,
}

asin :: proc {
	asin_f32,
	asin_f64,
}

atan :: proc {
	atan_f32,
	atan_f64,
}

tan :: proc {
	tan_f32,
	tan_f64,
}

acosh :: proc {
	acosh_f32,
	acosh_f64,
}

asinh :: proc {
	asinh_f32,
	asinh_f64,
}

cosh :: proc {
	cosh_f32,
	cosh_f64,
}

sinh :: proc {
	sinh_f32,
	sinh_f64,
}

tanh :: proc {
	tanh_f32,
	tanh_f64,
}

// 2 to the power `x`.
exp2 :: proc {
	exp2_f32,
	exp2_f64,
}

// `exp(x) - 1`, exact near 0.
expm1 :: proc {
	expm1_f32,
	expm1_f64,
}

// The natural logarithm.
ln :: proc {
	ln_f32,
	ln_f64,
}

log10 :: proc {
	log10_f32,
	log10_f64,
}

// `log(1 + x)`, exact near 0.
log1p :: proc {
	log1p_f32,
	log1p_f64,
}

log2 :: proc {
	log2_f32,
	log2_f64,
}

// The cube root.
cbrt :: proc {
	cbrt_f32,
	cbrt_f64,
}

// The angle of the point (`x`, `y`), which takes `y` first.
atan2 :: proc {
	atan2_f32,
	atan2_f64,
}

// `sqrt(x * x + y * y)` without overflow.
hypot :: proc {
	hypot_f32,
	hypot_f64,
}

// The remainder of `x / y`, with the sign of `x`.
fmod :: proc {
	fmod_f32,
	fmod_f64,
}
