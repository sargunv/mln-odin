#+test
#+private file
package mln_builtins

import "core:math"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

FRAC_PI_2 :: f64(math.PI / 2)

exact_scaled_slope :: proc(exaggeration, slope: f64) -> f64 {
	ln_base := support.ln(1.875 - 1.75 * exaggeration)
	if ln_base == 0.0 {
		return slope
	}
	return support.expm1(ln_base * slope) / support.expm1(ln_base * FRAC_PI_2) * FRAC_PI_2
}

@(test)
layers__hillshade__ubo__tests__standard_slope_curve_follows_the_exponential_scaling_through_a_base_of_one :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for exaggeration in ([?]f32{0.0, 0.25, 0.49, 0.4998, 0.499_999, 0.5, 0.500_001, 0.5003, 0.51, 0.75, 1.0}) {
		ubo := hillshade_tile_props_ubo_make(HILLSHADE_SQUARE_AXES, exaggeration, 0, 1, 0.0)
		for step in 0 ..= 32 {
			slope := FRAC_PI_2 * f64(step) / 32.0
			s := f32(slope)
			scaled := s if ubo.curve_rate == 0.0 else (support.exp2(ubo.curve_rate * s) - 1.0) * ubo.curve_scale
			exact := exact_scaled_slope(f64(exaggeration), slope)
			testing.expectf(
				t,
				abs(f64(scaled) - exact) < 4e-4,
				"exaggeration %v, slope %v: %v != %v",
				exaggeration,
				slope,
				scaled,
				exact,
			)
		}
	}
}
