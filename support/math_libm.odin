#+build !js
package mln_support

when ODIN_OS == .Windows {
	foreign import libm "system:libucrt.lib"
} else when ODIN_OS == .Darwin {
	foreign import libm "system:System"
} else {
	foreign import libm "system:m"
}

// The C library's procedures, for the groups in math.odin.
@(private, default_calling_convention = "c")
foreign libm {
	@(link_name = "acos", require_results)
	acos_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "acosf", require_results)
	acos_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "asin", require_results)
	asin_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "asinf", require_results)
	asin_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "atan", require_results)
	atan_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "atanf", require_results)
	atan_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "tan", require_results)
	tan_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "tanf", require_results)
	tan_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "acosh", require_results)
	acosh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "acoshf", require_results)
	acosh_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "asinh", require_results)
	asinh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "asinhf", require_results)
	asinh_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "cosh", require_results)
	cosh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "coshf", require_results)
	cosh_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "sinh", require_results)
	sinh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "sinhf", require_results)
	sinh_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "tanh", require_results)
	tanh_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "tanhf", require_results)
	tanh_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "exp2", require_results)
	exp2_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "exp2f", require_results)
	exp2_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "expm1", require_results)
	expm1_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "expm1f", require_results)
	expm1_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "log", require_results)
	ln_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "logf", require_results)
	ln_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "log10", require_results)
	log10_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "log10f", require_results)
	log10_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "log1p", require_results)
	log1p_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "log1pf", require_results)
	log1p_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "log2", require_results)
	log2_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "log2f", require_results)
	log2_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "cbrt", require_results)
	cbrt_f64 :: proc(x: f64) -> f64 ---
	@(link_name = "cbrtf", require_results)
	cbrt_f32 :: proc(x: f32) -> f32 ---
	@(link_name = "atan2", require_results)
	atan2_f64 :: proc(y, x: f64) -> f64 ---
	@(link_name = "atan2f", require_results)
	atan2_f32 :: proc(y, x: f32) -> f32 ---
	@(link_name = "hypot", require_results)
	hypot_f64 :: proc(x, y: f64) -> f64 ---
	@(link_name = "hypotf", require_results)
	hypot_f32 :: proc(x, y: f32) -> f32 ---
	@(link_name = "fmod", require_results)
	fmod_f64 :: proc(x, y: f64) -> f64 ---
	@(link_name = "fmodf", require_results)
	fmod_f32 :: proc(x, y: f32) -> f32 ---
}
