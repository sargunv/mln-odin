package mln_support

import "base:intrinsics"
import "core:math"
import "core:slice"
import "core:sys/llvm"

// Arithmetic whose exact bits matter, since expected images and golden files
// pin them, for what core:math does otherwise or not at all. numeric_test.odin
// checks it, and the choices below, against testdata/numeric_libm.golden.
//
// What to call for the rest:
// - core:math has the right `sqrt`, `sin`, `cos`, `pow`, `exp`, `mod`,
//   `to_degrees`, `to_radians` and `copy_sign`.
// - math.odin has the logarithms, `exp2`, `expm1`, `tan`, the inverse and
//   hyperbolic functions, `hypot`, `cbrt` and `fmod`: core:math's give other
//   bits.
// - `a * b + c` with one rounding is `intrinsics.fused_mul_add`; core:math's
//   `fmuladd` may round twice.
// - The sine and the cosine of one argument are `sin_cos` below.
// - `floor`, `ceil`, `trunc` and `round` are the ones below. The fraction of
//   `x` is `x - trunc(x)`.

// The greatest integer that is not over `x`. This and the three below are one
// instruction where the processor has it; core:math's work on the bits of `x`.
floor :: proc {
	llvm.floor_f32,
	llvm.floor_f64,
}

// The least integer that is not under `x`.
ceil :: proc {
	llvm.ceil_f32,
	llvm.ceil_f64,
}

// `x` without its fraction.
trunc :: proc {
	llvm.trunc_f32,
	llvm.trunc_f64,
}

// The integer nearest to `x`; a half goes away from zero. Wasm has no such
// instruction, and LLVM would call a C library's `round`.
when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 {
	// lint: core-math (it needs no C library)
	round :: proc {
		math.round_f32,
		math.round_f64,
	}
} else {
	round :: proc {
		llvm.round_f32,
		llvm.round_f64,
	}
}

@(private = "file", default_calling_convention = "none")
foreign _ {
	@(link_name = "llvm.fptosi.sat.i64.f64")
	saturating_i64 :: proc(x: f64) -> i64 ---
	@(link_name = "llvm.fptoui.sat.i64.f64")
	saturating_u64 :: proc(x: f64) -> u64 ---
}

// The integer nearest to `x`; a half goes to the even one.
@(require_results)
round_ties_even :: proc "contextless" (x: f64) -> f64 {
	// From here on, every float is an integer.
	INTEGERS :: f64(1 << 52)
	if abs(x) >= INTEGERS {
		return x
	}
	shift := math.copy_sign(INTEGERS, x)
	return (x + shift) - shift
}

// The integer `x`, truncated toward zero, or the bound of `T` that it is past;
// 0 for NaN. An Odin conversion of a float that doesn't fit is undefined.
@(require_results)
saturating_cast :: proc "contextless" ($T: typeid, x: $F) -> T where intrinsics.type_is_integer(T),
	size_of(T) <= size_of(i64),
	intrinsics.type_is_float(F) {
	when size_of(T) < size_of(i64) {
		return T(clamp(saturating_i64(f64(x)), i64(min(T)), i64(max(T))))
	} else when intrinsics.type_is_unsigned(T) {
		return T(saturating_u64(f64(x)))
	} else {
		return T(saturating_i64(f64(x)))
	}
}

// The product, or the bound of `T` on the side the true product lies
// (base:intrinsics has only `saturating_add` and `saturating_sub`).
@(require_results)
saturating_mul :: proc "contextless" (a, b: $T) -> T where intrinsics.type_is_integer(T) {
	product, overflow := intrinsics.overflow_mul(a, b)
	if !overflow {
		return product
	}
	return min(T) if (a < 0) != (b < 0) else max(T)
}

// `x` as a `T`; not ok, and 0, when it is out of `T`'s range.
@(require_results)
try_int_cast :: proc "contextless" ($T: typeid, x: $S) -> (value: T, ok: bool) where intrinsics.type_is_integer(T),
	intrinsics.type_is_integer(S) {
	value = T(x)
	if S(value) != x || (value < 0) != (x < 0) {
		return 0, false
	}
	return value, true
}

// Orders all floats, by IEEE 754's totalOrder: -NaN < -inf < .. < -0 < +0 < ..
// < inf < NaN.
@(require_results)
total_cmp :: proc "contextless" (a, b: $F) -> slice.Ordering where F == f64 || F == f32 {
	when F == f64 {
		x := transmute(i64)a
		y := transmute(i64)b
		x ~= i64(u64(x >> 63) >> 1)
		y ~= i64(u64(y >> 63) >> 1)
	} else {
		x := transmute(i32)a
		y := transmute(i32)b
		x ~= i32(u32(x >> 31) >> 1)
		y ~= i32(u32(y >> 31) >> 1)
	}
	return .Less if x < y else .Greater if x > y else .Equal
}

// Whether a float, or each component of a vector, is neither NaN nor infinite.
is_finite :: proc {
	is_finite_f32,
	is_finite_f64,
	is_finite_vector,
}

is_finite_f32 :: proc "contextless" (x: f32) -> bool {
	return x - x == 0
}

is_finite_f64 :: proc "contextless" (x: f64) -> bool {
	return x - x == 0
}

is_finite_vector :: proc "contextless" (v: [$N]$F) -> bool where F == f32 || F == f64 {
	for x in v {
		if !is_finite(x) {
			return false
		}
	}
	return true
}

// `x` between `lo` and `hi`; NaN stays NaN and `-0.0` stays `-0.0` (the builtin
// `clamp` returns `lo` for NaN and `+0.0` for `clamp(-0.0, 0.0, _)`). `lo` is
// not over `hi`, and neither is NaN.
@(require_results)
clamp_nan :: proc "contextless" (x, lo, hi: $F) -> F where intrinsics.type_is_float(F) {
	x := x
	if x < lo {
		x = lo
	}
	if x > hi {
		x = hi
	}
	return x
}

// The greater of two floats, IEEE 754-2019's maximumNumber: a NaN operand,
// quiet or signaling, yields the other operand. `max_num(-0.0, 0.0)` is `0.0`
// on arm64, and either zero elsewhere. The builtin `max` agrees except on a
// signaling NaN (only ever made from raw bits, such as a tile's float field): at
// run time it returns NaN, and constant folding may return the other operand.
//
// Not LLVM's `maximumnum`: its optimizer makes infinity of the least of some
// numbers that a loop finds starting from infinity.
@(require_results)
max_num :: proc "contextless" (x, y: $F) -> F where intrinsics.type_is_float(F) {
	if x != x {
		return y
	}
	if y != y {
		return x
	}
	return max(x, y)
}

// The lesser of two floats, IEEE 754-2019's minimumNumber; see `max_num`.
@(require_results)
min_num :: proc "contextless" (x, y: $F) -> F where intrinsics.type_is_float(F) {
	if x != x {
		return y
	}
	if y != y {
		return x
	}
	return min(x, y)
}

// The least non-negative remainder of `x / m`. An integer `m` must not be zero,
// and `x / m` must not overflow. For floats it is `x % m`, plus `|m|` when that
// is negative.
@(require_results)
rem_euclid :: proc "contextless" (x, m: $T) -> T where intrinsics.type_is_numeric(T) {
	when intrinsics.type_is_float(T) {
		r := math.mod(x, m)
		return r + abs(m) if r < 0 else r
	} else when intrinsics.type_is_unsigned(T) {
		return x % m
	} else {
		r := x % m
		if r < 0 {
			// Wraps for the least `m`, whose magnitude doesn't fit.
			return r + (-m if m < 0 else m)
		}
		return r
	}
}

// The quotient that goes with `rem_euclid`: `x == m * div_euclid(x, m) +
// rem_euclid(x, m)`, exactly for integers.
@(require_results)
div_euclid :: proc "contextless" (x, m: $T) -> T where intrinsics.type_is_numeric(T) {
	when intrinsics.type_is_float(T) {
		q := trunc(x / m)
		if math.mod(x, m) < 0 {
			return q - 1 if m > 0 else q + 1
		}
		return q
	} else when intrinsics.type_is_unsigned(T) {
		return x / m
	} else {
		q := x / m
		if x % m < 0 {
			return q - 1 if m > 0 else q + 1
		}
		return q
	}
}

// `a / b` rounded up, for `a` not negative and `b` positive. `(a + b - 1) / b`
// can overflow.
@(require_results)
div_ceil :: proc "contextless" (a, b: $T) -> T where intrinsics.type_is_integer(T) {
	return a / b + T(a % b != 0)
}

// The least multiple of `m` that is at least `x`, for `x` not negative and `m`
// positive. Wraps where it is past `T`'s range.
@(require_results)
next_multiple_of :: proc "contextless" (x, m: $T) -> T where intrinsics.type_is_integer(T) {
	r := x % m
	return x if r == 0 else x + (m - r)
}

// `x` to the power `n`: square-and-multiply over the bits of `|n|`, then one
// reciprocal when `n < 0`. Not `math.pow(x, F(n))`, which rounds differently.
@(require_results)
powi :: proc "contextless" (x: $F, n: i32) -> F where F == f64 || F == f32 {
	a := x
	recip := n < 0
	p := u32(n) if n >= 0 else u32(0) - u32(n) // Wraps: abs(min(i32)) fits in u32.
	mul := F(1)
	for {
		if p & 1 != 0 {
			mul *= a
		}
		p >>= 1
		if p == 0 {
			break
		}
		a *= a
	}
	return 1 / mul if recip else mul
}

// NaN for NaN, else 1 with the sign of `x`: `-0.0` gives `-1.0` (core:math's
// `sign` gives 0 for zeros).
@(require_results)
signum :: proc "contextless" (x: $F) -> F where intrinsics.type_is_float(F) {
	if x != x {
		return x
	}
	return -1 if math.sign_bit(x) else 1
}

// `(a + b) / 2` without overflow.
@(require_results)
midpoint :: proc "contextless" (a, b: $F) -> F where F == f64 || F == f32 {
	when F == f64 {
		HI :: max(f64) * 0.5
		if abs(a) <= HI && abs(b) <= HI {
			return (a + b) * 0.5
		}
		return (a * 0.5) + (b * 0.5)
	} else {
		// Exact in f64, then one rounding to f32.
		return f32((f64(a) + f64(b)) * 0.5)
	}
}

// The least float greater than `x`. NaN and +inf stay.
@(require_results)
next_up :: proc "contextless" (x: $F) -> F where F == f64 || F == f32 {
	when F == f64 {
		U :: u64
	} else {
		U :: u32
	}
	SIGN :: U(1) << (8 * size_of(U) - 1)
	bits := transmute(U)x
	if x != x || math.is_inf(x, 1) {
		return x
	}
	magnitude := bits & ~SIGN
	if magnitude == 0 {
		return transmute(F)U(1) // the least positive subnormal
	}
	return transmute(F)(bits + 1 if bits == magnitude else bits - 1)
}

// The greatest float less than `x`. NaN and -inf stay.
@(require_results)
next_down :: proc "contextless" (x: $F) -> F where F == f64 || F == f32 {
	when F == f64 {
		U :: u64
	} else {
		U :: u32
	}
	SIGN :: U(1) << (8 * size_of(U) - 1)
	bits := transmute(U)x
	if x != x || math.is_inf(x, -1) {
		return x
	}
	magnitude := bits & ~SIGN
	if magnitude == 0 {
		return transmute(F)(SIGN | 1) // the greatest negative subnormal
	}
	return transmute(F)(bits - 1 if bits == magnitude else bits + 1)
}

// The sine and the cosine of `x`, on Apple's platforms from one call of
// `__sincos_stret` or `__sincosf_stret`, which rounds some arguments
// differently from separate calls of `sin` and `cos`. An optimizing compiler
// makes the same call of a sine and a cosine of one argument, and the images
// that the render tests expect were drawn with it.
@(require_results)
sin_cos :: proc "contextless" (x: $F) -> (sin: F, cos: F) where F == f64 || F == f32 {
	when ODIN_OS == .Darwin {
		when F == f64 {
			r := sincos_stret(x)
		} else {
			r := sincosf_stret(x)
		}
		return r.sin, r.cos
	} else {
		return math.sin(x), math.cos(x)
	}
}

when ODIN_OS == .Darwin {
	// `struct { double sin, cos; }` and `struct { float sin, cos; }`, returned
	// in registers.
	@(private = "file")
	Sincos_Result :: struct($F: typeid) {
		sin: F,
		cos: F,
	}

	foreign import libsystem "system:System"

	@(private = "file", default_calling_convention = "c")
	foreign libsystem {
		@(link_name = "__sincos_stret")
		sincos_stret :: proc(x: f64) -> Sincos_Result(f64) ---
		@(link_name = "__sincosf_stret")
		sincosf_stret :: proc(x: f32) -> Sincos_Result(f32) ---
	}
}
