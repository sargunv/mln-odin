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
		curve_rate, curve_scale := standard_slope_curve(exaggeration)
		for step in 0 ..= 32 {
			slope := FRAC_PI_2 * f64(step) / 32.0
			s := f32(slope)
			scaled := s if curve_rate == 0.0 else (support.exp2(curve_rate * s) - 1.0) * curve_scale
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

// The shader's polynomial and its square roots give the cosine and sine of the
// slope and the shade of its direction that the trigonometry does.
@(test)
layers__hillshade__ubo__tests__algebraic_standard_hillshade_matches_trig_reference :: proc(t: ^testing.T) {
	testkit.begin(t)
	half_minus_asin_over_pi :: proc(ax: f32) -> f32 {
		p := ((-0.006_888_639 * ax + 0.024_822_189) * ax - 0.067_895_9) * ax + 0.5
		return math.sqrt(1.0 - ax) * p
	}
	slopes := [?][2]f32 {
		{0.0, 0.0},
		{1e-4, 0.0},
		{0.0, -1e-4},
		{0.0, 1.0},
		{0.0, -1.0},
		{1.0, 0.0},
		{-1.0, 0.0},
		{0.3, 0.7},
		{-1.5, 0.8},
		{2.4, -3.1},
		{4.0, -4.0},
		{-0.02, -0.05},
	}
	for exaggeration in ([?]f32{0.0, 0.1, 0.3, 0.5, 0.75, 1.0}) {
		curve_rate, curve_scale := standard_slope_curve(exaggeration)
		for azimuth in ([?]f64{0.0, 45.0, 90.0, 180.0, 270.0, 335.0, -37.5}) {
			az := math.to_radians(azimuth)
			sin_az, cos_az := support.sin_cos(f32(az))
			azimuth_dir := [2]f32{-sin_az, cos_az}
			for d in slopes {
				// The reference, by trigonometry.
				x, y := f64(d.x), f64(d.y)
				slope_ref := support.atan(0.625 * math.sqrt(x * x + y * y))
				scaled_ref := exact_scaled_slope(f64(exaggeration), slope_ref)
				sin_ref, cos_ref := support.sin_cos(scaled_ref)
				aspect_ref := FRAC_PI_2 if y > 0.0 else -FRAC_PI_2
				if x != 0.0 {
					aspect_ref = support.atan2(y, -x)
				}
				turns := (aspect_ref + az + math.PI) / math.PI + 0.5
				shade_ref := abs(turns - 2.0 * support.floor(turns / 2.0) - 1.0)

				// The shader's formula.
				s := d * 0.625
				s2 := s.x * s.x + s.y * s.y
				if s2 <= 0.0 {
					testing.expect(t, abs(1.0 - cos_ref) < 1e-12 && abs(sin_ref) < 1e-12)
					continue
				}
				inv_s := 1.0 / math.sqrt(s2)
				cos_s := 1.0 / math.sqrt(1.0 + s2)
				sin_s := s2 * inv_s * cos_s
				if curve_rate != 0.0 {
					slope := f32(math.PI) * (0.5 - half_minus_asin_over_pi(min(sin_s, 1.0)))
					scaled := (support.exp2(curve_rate * slope) - 1.0) * curve_scale
					sin_s, cos_s = support.sin_cos(scaled)
				}
				sin_phi := clamp((s.x * azimuth_dir.x + s.y * azimuth_dir.y) * inv_s, -1.0, 1.0)
				shade := half_minus_asin_over_pi(abs(sin_phi))
				if sin_phi >= 0.0 {
					shade = 1.0 - shade
				}

				what := [?]any{exaggeration, azimuth, d}
				testing.expectf(t, abs(f64(cos_s) - cos_ref) < 2e-4, "%v: the cosine %v, not %v", what, cos_s, cos_ref)
				testing.expectf(t, abs(f64(sin_s) - sin_ref) < 2e-4, "%v: the sine %v, not %v", what, sin_s, sin_ref)
				testing.expectf(
					t,
					abs(f64(shade) - shade_ref) < 2e-5,
					"%v: the shade %v, not %v",
					what,
					shade,
					shade_ref,
				)
			}
		}
	}
}
