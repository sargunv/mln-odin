package mln_engine

import "core:c/libc"
import "core:math"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Closed-form harmonic spring and invertible rubber-band resistance for
// interactive elastic camera limits.

// Closed-form damped harmonic oscillator parameterized by natural period
// (`response`) and `damping_ratio` (`1.0` = critically damped, `< 1.0` =
// underdamped, `> 1.0` = overdamped).
//
// The default is `SPRING_DEFAULT`, not the zero value.
Spring :: struct {
	// Undamped natural period (`T = 2π / ω₀`). Must be positive.
	response:      time.Duration,
	// Damping ratio (`ζ`). `1.0` settles as quickly as possible without
	// overshoot. Must be finite and positive.
	damping_ratio: f64,
}

// Critically damped 320 ms spring, matching snappy touch rubber-band settle.
SPRING_DEFAULT :: Spring {
	response      = 320 * time.Millisecond,
	damping_ratio = 1.0,
}

// Validates that `response` is positive and `damping_ratio` is finite and
// positive. nil is success; the error lives in temp memory.
@(private, require_results)
spring_validate :: proc(self: Spring) -> mln_style.Error {
	if self.response <= 0 || !support.is_finite(self.damping_ratio) || self.damping_ratio <= 0.0 {
		return mln_style.error_invalid_argument("spring response and damping ratio must be finite and positive")
	}
	return nil
}

// Undamped angular frequency `ω₀ = 2π / response` in rad/s.
@(require_results)
spring_angular_frequency :: proc(self: Spring) -> f64 {
	secs := time.duration_seconds(self.response)
	return 0.0 if secs <= 0.0 || !support.is_finite(secs) else math.TAU / secs
}

// Evaluates displacement `x(t)` and velocity `v(t)` around target `0` at
// elapsed time `t` (in seconds), starting from initial displacement `x0`
// and initial velocity `v0` (units/sec).
@(require_results)
spring_sample :: proc(self: Spring, x0, v0, t: f64) -> (x, v: f64) {
	if !support.is_finite(x0) || !support.is_finite(v0) || !support.is_finite(t) || t <= 0.0 {
		return x0, v0
	}
	w0 := spring_angular_frequency(self)
	zeta := self.damping_ratio
	if w0 <= 0.0 || !support.is_finite(zeta) || zeta <= 0.0 {
		return 0.0, 0.0
	}

	if abs(zeta - 1.0) < 1e-6 {
		// Critically damped: x(t) = (x0 + (v0 + w0*x0)*t) * e^(-w0*t)
		b := v0 + w0 * x0
		decay := math.exp(-w0 * t)
		x = (x0 + b * t) * decay
		v = (v0 - w0 * b * t) * decay
	} else if zeta < 1.0 {
		// Underdamped: x(t) = e^(-zeta*w0*t) * (A*cos(wd*t) + B*sin(wd*t))
		wd := w0 * math.sqrt(1.0 - zeta * zeta)
		a := x0
		b := (v0 + zeta * w0 * x0) / wd
		decay := math.exp(-zeta * w0 * t)
		sin, cos := support.sin_cos(wd * t)
		x = decay * (a * cos + b * sin)
		v = decay * ((b * wd - zeta * w0 * a) * cos - (a * wd + zeta * w0 * b) * sin)
	} else {
		// Overdamped: x(t) = c1*e^(r1*t) + c2*e^(r2*t)
		alpha := w0 * math.sqrt(zeta * zeta - 1.0)
		r1 := -zeta * w0 + alpha
		r2 := -zeta * w0 - alpha
		c1 := (v0 - r2 * x0) / (r1 - r2)
		c2 := x0 - c1
		e1 := math.exp(r1 * t)
		e2 := math.exp(r2 * t)
		x = c1 * e1 + c2 * e2
		v = c1 * r1 * e1 + c2 * r2 * e2
	}
	return x, v
}

// Peak displacement magnitude reached when entering the spring at `x0 = 0`
// with initial velocity `v0` (e.g. a momentum wall-hit).
@(require_results)
spring_peak_excursion_from_velocity :: proc(self: Spring, v0: f64) -> f64 {
	speed := abs(v0)
	w0 := spring_angular_frequency(self)
	zeta := self.damping_ratio
	if !support.is_finite(speed) || speed == 0.0 || w0 <= 0.0 || !support.is_finite(zeta) || zeta <= 0.0 {
		return 0.0
	}
	t_peak: f64
	if abs(zeta - 1.0) < 1e-6 {
		t_peak = 1.0 / w0
	} else if zeta < 1.0 {
		wd := w0 * math.sqrt(1.0 - zeta * zeta)
		t_peak = libc.acos(zeta) / wd
	} else {
		alpha := w0 * math.sqrt(zeta * zeta - 1.0)
		r1 := -zeta * w0 + alpha
		r2 := -zeta * w0 - alpha
		t_peak = libc.log(r2 / r1) / (r1 - r2)
	}
	x, _ := spring_sample(self, 0.0, speed, t_peak)
	return abs(x)
}

// Finite settling duration after which displacement stays within `pos_eps`
// and velocity stays within `vel_eps`.
@(require_results)
spring_settling_duration :: proc(self: Spring, x0, v0, pos_eps, vel_eps: f64) -> time.Duration {
	MAX_SETTLE_SECS :: f64(8.0)
	STEP_SECS :: f64(1.0) / f64(60.0)

	// `secs` is at most `MAX_SETTLE_SECS`.
	from_secs :: proc(secs: f64) -> time.Duration {
		duration, _ := support.duration_try_from_secs_f64(secs)
		return duration
	}

	if !support.is_finite(x0) || !support.is_finite(v0) {
		return 0
	}
	x_eps := support.max_num(pos_eps, 1e-9)
	v_eps := support.max_num(vel_eps, 1e-9)
	if abs(x0) <= x_eps && abs(v0) <= v_eps {
		return 0
	}
	w0 := spring_angular_frequency(self)
	zeta := self.damping_ratio
	if w0 <= 0.0 || !support.is_finite(zeta) || zeta <= 0.0 {
		return 0
	}

	// Slowest decay rate governs the envelope tail.
	slow_rate: f64
	if zeta < 1.0 {
		slow_rate = zeta * w0
	} else if abs(zeta - 1.0) < 1e-6 {
		slow_rate = w0
	} else {
		slow_rate = w0 * (zeta - math.sqrt(zeta * zeta - 1.0))
	}
	// Peak scale of position and velocity envelopes so we can step until
	// the oscillator has decayed past both thresholds (including at least
	// half an oscillation check window for underdamped springs).
	lookahead := f64(0.0)
	if zeta < 1.0 {
		wd := w0 * math.sqrt(1.0 - zeta * zeta)
		lookahead = support.min_num(math.PI / wd, 0.5)
	}
	t := STEP_SECS
	max_t := MAX_SETTLE_SECS
	if slow_rate > 0.0 {
		max_t = support.min_num(MAX_SETTLE_SECS, 20.0 / slow_rate + lookahead)
	}
	for t < max_t {
		x, v := spring_sample(self, x0, v0, t)
		if abs(x) <= x_eps && abs(v) <= v_eps {
			// For underdamped springs, confirm it stays settled at the
			// next quarter- and half-period too so we don't stop on a zero
			// crossing with large velocity (already guarded by v_eps) or
			// a peak just barely below eps.
			if lookahead == 0.0 {
				return from_secs(t)
			}
			quarter, _ := spring_sample(self, x0, v0, t + lookahead * 0.5)
			if abs(quarter) <= x_eps {
				half, _ := spring_sample(self, x0, v0, t + lookahead)
				if abs(half) <= x_eps {
					return from_secs(t)
				}
			}
		}
		t += STEP_SECS
	}
	return from_secs(support.max_num(max_t, STEP_SECS))
}

// Signed invertible rubber-band resistance:
// `y(x) = sign(x) * (|x| * d * c) / (d + c * |x|)`.
//
// Maps any finite raw pull `pull` past a resting limit into `(-d, d)` with
// initial slope `c` at `0` and asymptotic cap `d = max_overscroll`. Returns
// `0.0` when elasticity is disabled (`max_overscroll <= 0` or `resistance <= 0`).
@(require_results)
rubber_band :: proc(pull, max_overscroll, resistance: f64) -> f64 {
	if !support.is_finite(pull) ||
	   !support.is_finite(max_overscroll) ||
	   !support.is_finite(resistance) ||
	   max_overscroll <= 0.0 ||
	   resistance <= 0.0 ||
	   pull == 0.0 {
		return 0.0
	}
	x := abs(pull)
	d := max_overscroll
	c := support.min_num(resistance, 1.0)
	y := (x * d * c) / (d + c * x)
	return math.copy_sign(y, pull)
}

// Exact signed inverse of `rubber_band`:
// `x(u) = sign(u) * (|u| * d) / (c * (d - |u|))`.
//
// Used when grabbing an overscrolled camera mid-bounce so gesture tracking
// resumes from `u` with zero jump. Clamps `|displayed|` slightly inside
// `max_overscroll` so it always returns a finite pull.
@(require_results)
rubber_band_inv :: proc(displayed, max_overscroll, resistance: f64) -> f64 {
	if !support.is_finite(displayed) ||
	   !support.is_finite(max_overscroll) ||
	   !support.is_finite(resistance) ||
	   max_overscroll <= 0.0 ||
	   resistance <= 0.0 ||
	   displayed == 0.0 {
		return 0.0
	}
	d := max_overscroll
	c := support.min_num(resistance, 1.0)
	// Keep strictly below the asymptote `d` so the inverse stays finite.
	u := support.min_num(abs(displayed), d * (f64(1.0) - f64(1e-6)))
	x := (u * d) / (c * (d - u))
	return math.copy_sign(x, displayed)
}
