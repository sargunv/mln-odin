#+test
#+private file
package mln_support_testkit

// The cases of the approx crate 0.5.1's own tests.

import "core:math"
import "core:testing"

@(test)
port__approx__relative_eq__test_f32__test_basic :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f32(1.0), f32(1.0)))
	testing.expect(t, !relative_eq(f32(1.0), f32(2.0)))
}

@(test)
port__approx__relative_eq__test_f32__test_big :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f32(100000000.0), f32(100000001.0)))
	testing.expect(t, relative_eq(f32(100000001.0), f32(100000000.0)))
	testing.expect(t, !relative_eq(f32(10000.0), f32(10001.0)))
	testing.expect(t, !relative_eq(f32(10001.0), f32(10000.0)))
}

@(test)
port__approx__relative_eq__test_f32__test_big_neg :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(-f32(100000000.0), -f32(100000001.0)))
	testing.expect(t, relative_eq(-f32(100000001.0), -f32(100000000.0)))
	testing.expect(t, !relative_eq(-f32(10000.0), -f32(10001.0)))
	testing.expect(t, !relative_eq(-f32(10001.0), -f32(10000.0)))
}

@(test)
port__approx__relative_eq__test_f32__test_mid :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f32(1.0000001), f32(1.0000002)))
	testing.expect(t, relative_eq(f32(1.0000002), f32(1.0000001)))
	testing.expect(t, !relative_eq(f32(1.000001), f32(1.000002)))
	testing.expect(t, !relative_eq(f32(1.000002), f32(1.000001)))
}

@(test)
port__approx__relative_eq__test_f32__test_mid_neg :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(-f32(1.0000001), -f32(1.0000002)))
	testing.expect(t, relative_eq(-f32(1.0000002), -f32(1.0000001)))
	testing.expect(t, !relative_eq(-f32(1.000001), -f32(1.000002)))
	testing.expect(t, !relative_eq(-f32(1.000002), -f32(1.000001)))
}

@(test)
port__approx__relative_eq__test_f32__test_small :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f32(0.000010001), f32(0.000010002)))
	testing.expect(t, relative_eq(f32(0.000010002), f32(0.000010001)))
	testing.expect(t, !relative_eq(f32(0.000001002), f32(0.0000001001)))
	testing.expect(t, !relative_eq(f32(0.000001001), f32(0.0000001002)))
}

@(test)
port__approx__relative_eq__test_f32__test_small_neg :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(-f32(0.000010001), -f32(0.000010002)))
	testing.expect(t, relative_eq(-f32(0.000010002), -f32(0.000010001)))
	testing.expect(t, !relative_eq(-f32(0.000001002), -f32(0.0000001001)))
	testing.expect(t, !relative_eq(-f32(0.000001001), -f32(0.0000001002)))
}

@(test)
port__approx__relative_eq__test_f32__test_zero :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f32(0.0), f32(0.0)))
	testing.expect(t, relative_eq(f32(0.0), -f32(0.0)))
	testing.expect(t, relative_eq(-f32(0.0), -f32(0.0)))
	testing.expect(t, !relative_eq(f32(0.000001), f32(0.0)))
	testing.expect(t, !relative_eq(f32(0.0), f32(0.000001)))
	testing.expect(t, !relative_eq(-f32(0.000001), f32(0.0)))
	testing.expect(t, !relative_eq(f32(0.0), -f32(0.000001)))
}

@(test)
port__approx__relative_eq__test_f32__test_epsilon :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f32(0.0), f32(1e-40), epsilon = f32(1e-40)))
	testing.expect(t, relative_eq(f32(1e-40), f32(0.0), epsilon = f32(1e-40)))
	testing.expect(t, relative_eq(f32(0.0), -f32(1e-40), epsilon = f32(1e-40)))
	testing.expect(t, relative_eq(-f32(1e-40), f32(0.0), epsilon = f32(1e-40)))
	testing.expect(t, !relative_eq(f32(1e-40), f32(0.0), epsilon = f32(1e-41)))
	testing.expect(t, !relative_eq(f32(0.0), f32(1e-40), epsilon = f32(1e-41)))
	testing.expect(t, !relative_eq(-f32(1e-40), f32(0.0), epsilon = f32(1e-41)))
	testing.expect(t, !relative_eq(f32(0.0), -f32(1e-40), epsilon = f32(1e-41)))
}

@(test)
port__approx__relative_eq__test_f32__test_max :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f32(math.F32_MAX), f32(math.F32_MAX)))
	testing.expect(t, !relative_eq(f32(math.F32_MAX), -f32(math.F32_MAX)))
	testing.expect(t, !relative_eq(-f32(math.F32_MAX), f32(math.F32_MAX)))
	testing.expect(t, !relative_eq(f32(math.F32_MAX), f32(math.F32_MAX) / 2.0))
	testing.expect(t, !relative_eq(f32(math.F32_MAX), -f32(math.F32_MAX) / 2.0))
	testing.expect(t, !relative_eq(-f32(math.F32_MAX), f32(math.F32_MAX) / 2.0))
}

@(test)
port__approx__relative_eq__test_f32__test_infinity :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(math.inf_f32(1), math.inf_f32(1)))
	testing.expect(t, relative_eq(math.inf_f32(-1), math.inf_f32(-1)))
	testing.expect(t, !relative_eq(math.inf_f32(-1), math.inf_f32(1)))
}

@(test)
port__approx__relative_eq__test_f32__test_zero_infinity :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, !relative_eq(f32(0), math.inf_f32(1)))
	testing.expect(t, !relative_eq(f32(0), math.inf_f32(-1)))
}

@(test)
port__approx__relative_eq__test_f32__test_nan :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, !relative_eq(math.nan_f32(), math.nan_f32()))
	testing.expect(t, !relative_eq(math.nan_f32(), 0.0))
	testing.expect(t, !relative_eq(-0.0, math.nan_f32()))
	testing.expect(t, !relative_eq(math.nan_f32(), -0.0))
	testing.expect(t, !relative_eq(0.0, math.nan_f32()))
	testing.expect(t, !relative_eq(math.nan_f32(), math.inf_f32(1)))
	testing.expect(t, !relative_eq(math.inf_f32(1), math.nan_f32()))
	testing.expect(t, !relative_eq(math.nan_f32(), math.inf_f32(-1)))
	testing.expect(t, !relative_eq(math.inf_f32(-1), math.nan_f32()))
	testing.expect(t, !relative_eq(math.nan_f32(), f32(math.F32_MAX)))
	testing.expect(t, !relative_eq(f32(math.F32_MAX), math.nan_f32()))
	testing.expect(t, !relative_eq(math.nan_f32(), -f32(math.F32_MAX)))
	testing.expect(t, !relative_eq(-f32(math.F32_MAX), math.nan_f32()))
	testing.expect(t, !relative_eq(math.nan_f32(), f32(math.F32_MIN)))
	testing.expect(t, !relative_eq(f32(math.F32_MIN), math.nan_f32()))
	testing.expect(t, !relative_eq(math.nan_f32(), -f32(math.F32_MIN)))
	testing.expect(t, !relative_eq(-f32(math.F32_MIN), math.nan_f32()))
}

@(test)
port__approx__relative_eq__test_f32__test_opposite_signs :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, !relative_eq(f32(1.000000001), -f32(1.0)))
	testing.expect(t, !relative_eq(-f32(1.0), f32(1.000000001)))
	testing.expect(t, !relative_eq(-f32(1.000000001), f32(1.0)))
	testing.expect(t, !relative_eq(f32(1.0), -f32(1.000000001)))
	testing.expect(t, relative_eq(10.0 * f32(math.F32_MIN), 10.0 * -f32(math.F32_MIN)))
}

@(test)
port__approx__relative_eq__test_f32__test_close_to_zero :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f32(math.F32_MIN), f32(math.F32_MIN)))
	testing.expect(t, relative_eq(f32(math.F32_MIN), -f32(math.F32_MIN)))
	testing.expect(t, relative_eq(-f32(math.F32_MIN), f32(math.F32_MIN)))
	testing.expect(t, relative_eq(f32(math.F32_MIN), f32(0.0)))
	testing.expect(t, relative_eq(f32(0.0), f32(math.F32_MIN)))
	testing.expect(t, relative_eq(-f32(math.F32_MIN), f32(0.0)))
	testing.expect(t, relative_eq(f32(0.0), -f32(math.F32_MIN)))
	testing.expect(t, !relative_eq(f32(0.000001), -f32(math.F32_MIN)))
	testing.expect(t, !relative_eq(f32(0.000001), f32(math.F32_MIN)))
	testing.expect(t, !relative_eq(f32(math.F32_MIN), f32(0.000001)))
	testing.expect(t, !relative_eq(-f32(math.F32_MIN), f32(0.000001)))
}

@(test)
port__approx__relative_eq__test_f64__test_basic :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f64(1.0), f64(1.0)))
	testing.expect(t, !relative_eq(f64(1.0), f64(2.0)))
}

@(test)
port__approx__relative_eq__test_f64__test_big :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f64(10000000000000000.0), f64(10000000000000001.0)))
	testing.expect(t, relative_eq(f64(10000000000000001.0), f64(10000000000000000.0)))
	testing.expect(t, !relative_eq(f64(1000000000000000.0), f64(1000000000000001.0)))
	testing.expect(t, !relative_eq(f64(1000000000000001.0), f64(1000000000000000.0)))
}

@(test)
port__approx__relative_eq__test_f64__test_big_neg :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(-f64(10000000000000000.0), -f64(10000000000000001.0)))
	testing.expect(t, relative_eq(-f64(10000000000000001.0), -f64(10000000000000000.0)))
	testing.expect(t, !relative_eq(-f64(1000000000000000.0), -f64(1000000000000001.0)))
	testing.expect(t, !relative_eq(-f64(1000000000000001.0), -f64(1000000000000000.0)))
}

@(test)
port__approx__relative_eq__test_f64__test_mid :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f64(1.0000000000000001), f64(1.0000000000000002)))
	testing.expect(t, relative_eq(f64(1.0000000000000002), f64(1.0000000000000001)))
	testing.expect(t, !relative_eq(f64(1.000000000000001), f64(1.000000000000002)))
	testing.expect(t, !relative_eq(f64(1.000000000000002), f64(1.000000000000001)))
}

@(test)
port__approx__relative_eq__test_f64__test_mid_neg :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(-f64(1.0000000000000001), -f64(1.0000000000000002)))
	testing.expect(t, relative_eq(-f64(1.0000000000000002), -f64(1.0000000000000001)))
	testing.expect(t, !relative_eq(-f64(1.000000000000001), -f64(1.000000000000002)))
	testing.expect(t, !relative_eq(-f64(1.000000000000002), -f64(1.000000000000001)))
}

@(test)
port__approx__relative_eq__test_f64__test_small :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f64(0.0000000100000001), f64(0.0000000100000002)))
	testing.expect(t, relative_eq(f64(0.0000000100000002), f64(0.0000000100000001)))
	testing.expect(t, !relative_eq(f64(0.0000000100000001), f64(0.0000000010000002)))
	testing.expect(t, !relative_eq(f64(0.0000000100000002), f64(0.0000000010000001)))
}

@(test)
port__approx__relative_eq__test_f64__test_small_neg :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(-f64(0.0000000100000001), -f64(0.0000000100000002)))
	testing.expect(t, relative_eq(-f64(0.0000000100000002), -f64(0.0000000100000001)))
	testing.expect(t, !relative_eq(-f64(0.0000000100000001), -f64(0.0000000010000002)))
	testing.expect(t, !relative_eq(-f64(0.0000000100000002), -f64(0.0000000010000001)))
}

@(test)
port__approx__relative_eq__test_f64__test_zero :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f64(0.0), f64(0.0)))
	testing.expect(t, relative_eq(f64(0.0), -f64(0.0)))
	testing.expect(t, relative_eq(-f64(0.0), -f64(0.0)))
	testing.expect(t, !relative_eq(f64(0.000000000000001), f64(0.0)))
	testing.expect(t, !relative_eq(f64(0.0), f64(0.000000000000001)))
	testing.expect(t, !relative_eq(-f64(0.000000000000001), f64(0.0)))
	testing.expect(t, !relative_eq(f64(0.0), -f64(0.000000000000001)))
}

@(test)
port__approx__relative_eq__test_f64__test_epsilon :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f64(0.0), f64(1e-40), epsilon = f64(1e-40)))
	testing.expect(t, relative_eq(f64(1e-40), f64(0.0), epsilon = f64(1e-40)))
	testing.expect(t, relative_eq(f64(0.0), -f64(1e-40), epsilon = f64(1e-40)))
	testing.expect(t, relative_eq(-f64(1e-40), f64(0.0), epsilon = f64(1e-40)))
	testing.expect(t, !relative_eq(f64(1e-40), f64(0.0), epsilon = f64(1e-41)))
	testing.expect(t, !relative_eq(f64(0.0), f64(1e-40), epsilon = f64(1e-41)))
	testing.expect(t, !relative_eq(-f64(1e-40), f64(0.0), epsilon = f64(1e-41)))
	testing.expect(t, !relative_eq(f64(0.0), -f64(1e-40), epsilon = f64(1e-41)))
}

@(test)
port__approx__relative_eq__test_f64__test_max :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f64(math.F64_MAX), f64(math.F64_MAX)))
	testing.expect(t, !relative_eq(f64(math.F64_MAX), -f64(math.F64_MAX)))
	testing.expect(t, !relative_eq(-f64(math.F64_MAX), f64(math.F64_MAX)))
	testing.expect(t, !relative_eq(f64(math.F64_MAX), f64(math.F64_MAX) / 2.0))
	testing.expect(t, !relative_eq(f64(math.F64_MAX), -f64(math.F64_MAX) / 2.0))
	testing.expect(t, !relative_eq(-f64(math.F64_MAX), f64(math.F64_MAX) / 2.0))
}

@(test)
port__approx__relative_eq__test_f64__test_infinity :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(math.inf_f64(1), math.inf_f64(1)))
	testing.expect(t, relative_eq(math.inf_f64(-1), math.inf_f64(-1)))
	testing.expect(t, !relative_eq(math.inf_f64(-1), math.inf_f64(1)))
}

@(test)
port__approx__relative_eq__test_f64__test_nan :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, !relative_eq(math.nan_f64(), math.nan_f64()))
	testing.expect(t, !relative_eq(math.nan_f64(), 0.0))
	testing.expect(t, !relative_eq(-0.0, math.nan_f64()))
	testing.expect(t, !relative_eq(math.nan_f64(), -0.0))
	testing.expect(t, !relative_eq(0.0, math.nan_f64()))
	testing.expect(t, !relative_eq(math.nan_f64(), math.inf_f64(1)))
	testing.expect(t, !relative_eq(math.inf_f64(1), math.nan_f64()))
	testing.expect(t, !relative_eq(math.nan_f64(), math.inf_f64(-1)))
	testing.expect(t, !relative_eq(math.inf_f64(-1), math.nan_f64()))
	testing.expect(t, !relative_eq(math.nan_f64(), f64(math.F64_MAX)))
	testing.expect(t, !relative_eq(f64(math.F64_MAX), math.nan_f64()))
	testing.expect(t, !relative_eq(math.nan_f64(), -f64(math.F64_MAX)))
	testing.expect(t, !relative_eq(-f64(math.F64_MAX), math.nan_f64()))
	testing.expect(t, !relative_eq(math.nan_f64(), f64(math.F64_MIN)))
	testing.expect(t, !relative_eq(f64(math.F64_MIN), math.nan_f64()))
	testing.expect(t, !relative_eq(math.nan_f64(), -f64(math.F64_MIN)))
	testing.expect(t, !relative_eq(-f64(math.F64_MIN), math.nan_f64()))
}

@(test)
port__approx__relative_eq__test_f64__test_opposite_signs :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, !relative_eq(f64(1.000000001), -f64(1.0)))
	testing.expect(t, !relative_eq(-f64(1.0), f64(1.000000001)))
	testing.expect(t, !relative_eq(-f64(1.000000001), f64(1.0)))
	testing.expect(t, !relative_eq(f64(1.0), -f64(1.000000001)))
	testing.expect(t, relative_eq(10.0 * f64(math.F64_MIN), 10.0 * -f64(math.F64_MIN)))
}

@(test)
port__approx__relative_eq__test_f64__test_close_to_zero :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq(f64(math.F64_MIN), f64(math.F64_MIN)))
	testing.expect(t, relative_eq(f64(math.F64_MIN), -f64(math.F64_MIN)))
	testing.expect(t, relative_eq(-f64(math.F64_MIN), f64(math.F64_MIN)))
	testing.expect(t, relative_eq(f64(math.F64_MIN), f64(0.0)))
	testing.expect(t, relative_eq(f64(0.0), f64(math.F64_MIN)))
	testing.expect(t, relative_eq(-f64(math.F64_MIN), f64(0.0)))
	testing.expect(t, relative_eq(f64(0.0), -f64(math.F64_MIN)))
	testing.expect(t, !relative_eq(f64(0.000000000000001), -f64(math.F64_MIN)))
	testing.expect(t, !relative_eq(f64(0.000000000000001), f64(math.F64_MIN)))
	testing.expect(t, !relative_eq(f64(math.F64_MIN), f64(0.000000000000001)))
	testing.expect(t, !relative_eq(-f64(math.F64_MIN), f64(0.000000000000001)))
}

@(test)
port__approx__relative_eq__test_slice__test_f32__test_basic :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq([]f32{1.0, 2.0}, []f32{1.0, 2.0}))
	testing.expect(t, !relative_eq([]f32{1.0, 2.0}, []f32{2.0, 1.0}))
}

@(test)
port__approx__relative_eq__test_slice__test_f64__test_basic :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, relative_eq([]f64{1.0, 2.0}, []f64{1.0, 2.0}))
	testing.expect(t, !relative_eq([]f64{1.0, 2.0}, []f64{2.0, 1.0}))
}
