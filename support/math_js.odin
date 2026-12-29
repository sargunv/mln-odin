package mln_support

// What a page's JavaScript gives the module as its imports `mln_math`:
// `Math`'s functions of these names, and `exp2`, which is `x => 2 ** x`.
foreign import mln_math "mln_math"

@(private, default_calling_convention = "c")
foreign mln_math {
	@(link_name = "acos", require_results)
	acos_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "asin", require_results)
	asin_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "atan", require_results)
	atan_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "tan", require_results)
	tan_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "acosh", require_results)
	acosh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "asinh", require_results)
	asinh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "cosh", require_results)
	cosh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "sinh", require_results)
	sinh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "tanh", require_results)
	tanh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "exp2", require_results)
	exp2_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "expm1", require_results)
	expm1_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "log", require_results)
	ln_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "log10", require_results)
	log10_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "log1p", require_results)
	log1p_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "log2", require_results)
	log2_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "cbrt", require_results)
	cbrt_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "atan2", require_results)
	atan2_f64 :: proc(y, x: f64) -> f64 ---
	@(link_name = "hypot", require_results)
	hypot_f64 :: proc(x, y: f64) -> f64 ---
}

@(private, require_results)
acos_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(acos_f64(f64(x)))
}

@(private, require_results)
asin_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(asin_f64(f64(x)))
}

@(private, require_results)
atan_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(atan_f64(f64(x)))
}

@(private, require_results)
tan_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(tan_f64(f64(x)))
}

@(private, require_results)
acosh_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(acosh_f64(f64(x)))
}

@(private, require_results)
asinh_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(asinh_f64(f64(x)))
}

@(private, require_results)
cosh_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(cosh_f64(f64(x)))
}

@(private, require_results)
sinh_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(sinh_f64(f64(x)))
}

@(private, require_results)
tanh_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(tanh_f64(f64(x)))
}

@(private, require_results)
exp2_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(exp2_f64(f64(x)))
}

@(private, require_results)
expm1_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(expm1_f64(f64(x)))
}

@(private, require_results)
ln_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(ln_f64(f64(x)))
}

@(private, require_results)
log10_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(log10_f64(f64(x)))
}

@(private, require_results)
log1p_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(log1p_f64(f64(x)))
}

@(private, require_results)
log2_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(log2_f64(f64(x)))
}

@(private, require_results)
cbrt_f32 :: proc "contextless" (x: f32) -> f32 {
	return f32(cbrt_f64(f64(x)))
}

@(private, require_results)
atan2_f32 :: proc "contextless" (y, x: f32) -> f32 {
	return f32(atan2_f64(f64(y), f64(x)))
}

@(private, require_results)
hypot_f32 :: proc "contextless" (x, y: f32) -> f32 {
	return f32(hypot_f64(f64(x), f64(y)))
}

@(private, require_results)
fmod_f32 :: proc "contextless" (x, y: f32) -> f32 {
	return soft_fmod(x, y)
}

@(private, require_results)
fmod_f64 :: proc "contextless" (x, y: f64) -> f64 {
	return soft_fmod(x, y)
}
