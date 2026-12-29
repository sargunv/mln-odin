#+test
#+private file
package mln_engine

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
camera__feel__tests__detent_zero_width_or_strength_is_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	zero_strength := DETENT_BEARING
	zero_strength.strength = 0.0
	zero_strength.snap_tolerance = 0.0
	zero_width := DETENT_BEARING
	zero_width.width = 0.0
	zero_width.snap_tolerance = 0.0
	snap_only := DETENT_BEARING
	snap_only.width = 0.0
	snap_only.strength = 0.0
	detents := [3]Detent{DETENT_DISABLED, zero_strength, zero_width}
	for &detent in detents {
		testing.expect(t, !detent_has_resistance(&detent))
		testing.expect(t, !detent_has_snap(&detent))
		testing.expect(t, !detent_is_enabled(&detent))
		testing.expect(t, detent_is_valid(&detent))
		testkit.expect_abs_diff_eq(t, detent_filter(&detent, -5.0, 10.0, true), 5.0, epsilon = 1e-12)
	}
	testing.expect(t, !detent_has_resistance(&snap_only))
	testing.expect(t, detent_has_snap(&snap_only))
	testing.expect(t, detent_is_enabled(&snap_only))
	testkit.expect_abs_diff_eq(t, detent_filter(&snap_only, -5.0, 10.0, true), 5.0, epsilon = 1e-12)
}

@(test)
camera__feel__tests__detent_is_step_size_invariant_and_invertible :: proc(t: ^testing.T) {
	testkit.begin(t)
	for strength in ([4]f64{0.25, 0.5, 0.9, 1.0}) {
		detent := DETENT_BEARING
		detent.strength = strength
		start := f64(-20.0)
		total := f64(65.0)
		one_step := detent_filter(&detent, start, total, true)
		many_steps := start
		for _ in 0 ..< 150 {
			next := detent_filter(&detent, many_steps, total / 150.0, true)
			testing.expectf(t, next > many_steps, "must stay strictly monotonic at strength %v", strength)
			many_steps = next
		}
		testkit.expect_abs_diff_eq(t, many_steps, one_step, epsilon = 1e-9)
		// Total absorbed debt crossing the full displayed `±width` well once
		// is `2 * (raw_w - width) = s * width / (1 - s / 2)`.
		total_debt := strength * detent.width / (1.0 - 0.5 * strength)
		testkit.expect_abs_diff_eq(t, one_step, start + total - total_debt, epsilon = 1e-9)
		// Reversing returns to the exact starting point.
		testkit.expect_abs_diff_eq(t, detent_filter(&detent, one_step, -total, true), start, epsilon = 1e-9)
	}
}

@(test)
camera__feel__tests__detent_gain_dips_at_center_and_matches_displayed_width :: proc(t: ^testing.T) {
	testkit.begin(t)
	detent := DETENT_BEARING
	EPS :: f64(1e-4)
	gain_at :: proc(detent: ^Detent, x: f64) -> f64 {
		return (detent_filter(detent, x, EPS, true) - x) / EPS
	}
	testkit.expect_abs_diff_eq(t, gain_at(&detent, 0.0), 1.0 - detent.strength, epsilon = 1e-4)

	// Strictly below 1.0 inside the configured displayed ±12° well, including
	// past ±9° (where a raw-space well would have ended early).
	for deg in ([6]f64{-11.0, -10.0, -9.0, 9.0, 10.0, 11.0}) {
		gain := gain_at(&detent, deg)
		testing.expectf(
			t,
			gain > 1.0 - detent.strength && gain < f64(1.0) - f64(1e-3),
			"gain at %v° was %v",
			deg,
			gain,
		)
		testkit.expect_abs_diff_eq(t, detent_gain(&detent, deg, true), gain, epsilon = 1e-3)
	}
	// Smoothly reaches 1.0 at and beyond the ±12° displayed edge.
	for deg in ([4]f64{-20.0, -12.0, 12.0, 20.0}) {
		testkit.expect_abs_diff_eq(t, gain_at(&detent, deg), 1.0, epsilon = 1e-4)
		testkit.expect_abs_diff_eq(t, detent_gain(&detent, deg, true), 1.0, epsilon = 1e-9)
	}
}

@(test)
camera__feel__tests__circular_detent_with_non_divisor_spacing_matches_modulo_360 :: proc(t: ^testing.T) {
	testkit.begin(t)
	detent := DETENT_DISABLED
	detent.spacing = 200.0
	detent.offset = 0.0
	detent.width = 10.0
	detent.strength = 0.5
	// Starting at -1° and 359° must advance by the exact same displayed delta.
	a := detent_filter(&detent, -1.0, 20.0, true) - (-1.0)
	b := detent_filter(&detent, 359.0, 20.0, true) - 359.0
	testkit.expect_abs_diff_eq(t, a, b, epsilon = 1e-9)
	// Step-size invariance across the 360° seam.
	one := detent_filter(&detent, 185.0, 200.0, true)
	many := f64(185.0)
	for _ in 0 ..< 200 {
		many = detent_filter(&detent, many, 1.0, true)
	}
	testkit.expect_abs_diff_eq(t, many, one, epsilon = 1e-9)
}

@(test)
camera__feel__tests__detent_validation_rejects_out_of_range_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Each is a valid detent but for one field.
	bad: [12]Detent
	for &detent in bad do detent = DETENT_BEARING
	bad[0].spacing = 0.0
	bad[1].spacing = -10.0
	bad[2].offset = math.nan_f64()
	bad[3].width = -1.0
	bad[4] = DETENT_DISABLED
	bad[4].spacing = 15.0
	bad[4].width = -1.0
	bad[5] = DETENT_DISABLED
	bad[5].offset = 1.0
	bad[6].strength = -0.1
	bad[7].strength = 1.1
	bad[8].strength = math.INF_F64
	bad[9].snap_tolerance = -0.1
	bad[10].snap_tolerance = math.nan_f64()
	bad[11] = DETENT_DISABLED
	bad[11].snap_duration = 100 * time.Millisecond
	for &detent in bad {
		testing.expectf(t, detent_validate(&detent) != nil, "%v", detent)
	}
	// Extreme valid subnormal spacing falls back cleanly instead of producing NaN.
	tiny := DETENT_DISABLED
	tiny.spacing = f64(0h0010_0000_0000_0000) // The least normal value.
	tiny.offset = 0.0
	tiny.width = 0.15
	tiny.strength = 0.5
	testkit.expect_abs_diff_eq(t, detent_filter(&tiny, 12.0, 0.5, false), 12.5, epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, detent_gain(&tiny, 12.0, false), 1.0, epsilon = 1e-12)
}

// The port__camera_vocabulary__* tests run the camera's options, limits, spring
// and detents over pseudo-random inputs, and compare a hash of every result's
// bits with the oracle's.

Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

// Mostly in the range, sometimes on its ends or not finite.
rng_wild :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	switch rng_below(r, 80) {
	case 0:
		return math.nan_f64()
	case 1:
		return math.INF_F64
	case 2:
		return math.NEG_INF_F64
	case 3:
		return 0.0
	case 4:
		return math.copy_sign(f64(0.0), -1.0)
	case 5:
		return lo
	case 6:
		return hi
	}
	return rng_f64(r, lo, hi)
}

// One of few values, so that two draws are often equal.
rng_few :: proc(r: ^Rng) -> (value: f64, ok: bool) {
	switch rng_below(r, 24) {
	case 0:
		return 0, false
	case 1:
		return math.nan_f64(), true
	case 2:
		return math.copy_sign(f64(0.0), -1.0), true
	case 3:
		return 1.0, true
	}
	return 0.0, true
}

rng_millis :: proc(r: ^Rng, n: u64, unit := time.Millisecond) -> time.Duration {
	return time.Duration(rng_below(r, n)) * unit
}

// FNV-1a of the results.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for value in values {
		hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
	}
}

hash_maybe :: proc(h: ^Hash, v: f64, some: bool) {
	hash_u64(h, u64(some))
	if some {
		hash_f64s(h, v)
	}
}

hash_text :: proc(h: ^Hash, text: string) {
	for i in 0 ..< len(text) {
		h^ = (h^ ~ Hash(text[i])) * 0x100000001b3
	}
	hash_u64(h, u64(len(text)))
}

hash_error :: proc(h: ^Hash, err: mln_style.Error) {
	text := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&text, err)
	hash_text(h, strings.to_string(text))
}

hash_spring :: proc(h: ^Hash, spring: Spring) {
	hash_u64(h, u64(spring.response))
	hash_f64s(h, spring.damping_ratio)
}

hash_elasticity :: proc(h: ^Hash, elasticity: Camera_Elasticity) {
	for axis in ([4]Axis_Elasticity{elasticity.zoom, elasticity.pitch, elasticity.bearing, elasticity.pan}) {
		hash_f64s(h, axis.max_overscroll, axis.resistance)
		hash_spring(h, axis_elasticity_spring(axis))
	}
}

hash_bearing :: proc(h: ^Hash, bearing: Bearing_Limit) {
	switch limit in bearing {
	case Bearing_Limit_Free:
		hash_u64(h, 0)
	case Bearing_Limit_Locked:
		hash_u64(h, 1)
		hash_f64s(h, limit.bearing)
	case Bearing_Limit_Locked_Below:
		hash_u64(h, 2)
		hash_f64s(h, limit.min_zoom, limit.bearing)
	}
}

hash_limits :: proc(h: ^Hash, limits: ^Camera_Limits) {
	bounds, bounded := limits.bounds.?
	hash_u64(h, u64(bounded))
	if bounded {
		hash_f64s(h, bounds.sw.lat, bounds.sw.lon, bounds.ne.lat, bounds.ne.lon)
	}
	hash_u64(h, u64(limits.constrain_mode))
	hash_f64s(h, limits.min_zoom, limits.max_zoom, limits.min_pitch)
	switch &pitch in limits.max_pitch {
	case f64:
		hash_f64s(h, pitch)
	case Pitch_Limit_Curve:
		hash_f64s(h, pitch.low_zoom, pitch.high_zoom, pitch.low_pitch, pitch.high_pitch)
		for point in pitch.curve.control_points {
			hash_f64s(h, point)
		}
	}
	hash_bearing(h, limits.bearing)
	hash_u64(h, u64(limits.globe_pan_mode))
	hash_elasticity(h, limits.elasticity)
}

hash_detent :: proc(h: ^Hash, d: Detent) {
	hash_f64s(h, d.spacing, d.offset, d.width, d.strength, d.snap_tolerance)
	hash_u64(h, u64(d.snap_duration))
}

hash_decay :: proc(h: ^Hash, decay: Momentum_Decay) {
	switch model in decay.model {
	case Momentum_Decay_Model_Friction:
		hash_u64(h, u64(model.half_life))
		hash_f64s(h, model.stop_speed)
	case Momentum_Decay_Model_Curve:
		hash_f64s(h, model.reference_speed)
		hash_u64(h, u64(model.duration))
		easing := model.easing
		hash_f64s(h, model.exponent, easing.x1, easing.y1, easing.x2, easing.y2)
	}
	hash_f64s(h, decay.min_speed, decay.max_speed, decay.max_distance)
}

expect_hash :: proc(t: ^testing.T, h, expected: Hash, loc := #caller_location) {
	testing.expectf(t, testkit.golden_hash(h, expected), "%x, not %x as in Rust", u64(h), u64(expected), loc = loc)
}

@(test)
port__camera_vocabulary__springs_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x1234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 20_000 {
		spring := Spring {
			response = rng_millis(&r, 1_500_000, time.Microsecond),
		}
		switch rng_below(&r, 4) {
		case 0:
			spring.damping_ratio = 1.0
		case 1:
			spring.damping_ratio = 1.0 + rng_f64(&r, -2e-6, 2e-6)
		case 2:
			spring.damping_ratio = rng_f64(&r, 0.05, 1.0)
		case:
			spring.damping_ratio = rng_wild(&r, -0.1, 4.0)
		}
		hash_error(&h, spring_validate(spring))
		hash_f64s(&h, spring_angular_frequency(spring))
		x0 := rng_wild(&r, -20.0, 20.0)
		v0 := rng_wild(&r, -200.0, 200.0)
		time_ := rng_wild(&r, -0.1, 2.0)
		x, v := spring_sample(spring, x0, v0, time_)
		hash_f64s(&h, x, v, spring_peak_excursion_from_velocity(spring, v0))
		pos_eps := rng_wild(&r, 0.0, 0.1)
		vel_eps := rng_wild(&r, 0.0, 1.0)
		hash_u64(&h, u64(spring_settling_duration(spring, x0, v0, pos_eps, vel_eps)))
		max_overscroll := rng_wild(&r, -0.1, 20.0)
		resistance := rng_wild(&r, -0.1, 1.3)
		hash_f64s(&h, rubber_band(x0, max_overscroll, resistance), rubber_band_inv(x0, max_overscroll, resistance))
		free_all(context.temp_allocator)
	}
	expect_hash(t, h, 0xdd9b7fac9e8807e0)
}

@(test)
port__camera_vocabulary__limits_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rng_axis :: proc(r: ^Rng) -> Axis_Elasticity {
		axis: Axis_Elasticity
		if rng_below(r, 3) != 0 {
			axis.max_overscroll = rng_wild(r, -0.05, 20.0)
		}
		axis.resistance = rng_wild(r, -0.01, 1.01)
		axis.response = rng_millis(r, 100, 10 * time.Millisecond)
		axis.damping_ratio = rng_wild(r, -0.02, 3.0)
		return axis
	}
	r, h := Rng(0x2234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 100_000 {
		limits: Camera_Limits
		switch rng_below(&r, 3) {
		case 0:
			limits = camera_limits_default()
		case 1:
			limits = camera_limits_fixed()
		case:
			limits = camera_limits_widest()
		}
		if rng_below(&r, 2) == 0 {
			limits.min_zoom = rng_wild(&r, -3.0, 20.0)
		}
		if rng_below(&r, 2) == 0 {
			limits.max_zoom = rng_wild(&r, 10.0, 30.0)
		}
		if rng_below(&r, 2) == 0 {
			limits.min_pitch = rng_wild(&r, -10.0, 30.0)
		}
		switch rng_below(&r, 5) {
		case 0:
		case 1:
			limits.max_pitch = rng_wild(&r, 20.0, 200.0)
		case 2:
			limits.max_pitch = pitch_limit_default_with_max(rng_wild(&r, 0.0, 90.0))
		case:
			curve: Pitch_Limit_Curve
			curve.low_zoom = rng_wild(&r, 0.0, 6.0)
			curve.high_zoom = rng_wild(&r, 5.0, 20.0)
			curve.low_pitch = rng_wild(&r, -5.0, 40.0)
			curve.high_pitch = rng_wild(&r, 30.0, 200.0)
			x1 := rng_f64(&r, 0.0, 1.0)
			y1 := rng_f64(&r, -0.5, 1.5)
			x2 := rng_f64(&r, 0.0, 1.0)
			y2 := rng_f64(&r, -0.5, 1.5)
			valid: bool
			curve.curve, valid = mln_style.cubic_bezier_interpolator_make_checked(x1, y1, x2, y2)
			testing.expect(t, valid)
			limits.max_pitch = curve
		}
		switch rng_below(&r, 4) {
		case 0:
		case 1:
			limits.bearing = Bearing_Limit_Free{}
		case 2:
			limits.bearing = Bearing_Limit_Locked {
				bearing = rng_wild(&r, -720.0, 720.0),
			}
		case:
			min_zoom := rng_wild(&r, 0.0, 10.0)
			limits.bearing = Bearing_Limit_Locked_Below {
				min_zoom = min_zoom,
				bearing  = 90.0 * (f64(rng_below(&r, 17)) - 8.0),
			}
		}
		switch rng_below(&r, 4) {
		case 0:
			limits.bounds = mln_style.LAT_LNG_BOUNDS_INFINITE
		case 1:
			limits.bounds = mln_style.lat_lng_bounds_empty()
		case 2:
			corners: [2]mln_style.Lat_Lng
			for &corner in corners {
				lat := rng_f64(&r, -90.0, 90.0)
				lon := rng_f64(&r, -180.0, 180.0)
				corner = mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
			}
			limits.bounds = mln_style.lat_lng_bounds_hull(corners[0], corners[1])
		}
		if rng_below(&r, 3) == 0 {
			limits.elasticity.zoom = rng_axis(&r)
			limits.elasticity.pitch = AXIS_ELASTICITY_DEFAULT_PITCH
			limits.elasticity.bearing = rng_axis(&r)
			limits.elasticity.pan = AXIS_ELASTICITY_NONE
		}
		zoom := rng_wild(&r, -1.0, 22.0)
		ground := Ground_Zoom(zoom)
		hash_f64s(
			&h,
			camera_limits_max_pitch_at(&limits, zoom),
			pitch_limit_min(limits.max_pitch),
			camera_limits_max_pitch_rad(&limits),
			camera_limits_min_pitch_rad(&limits),
			camera_limits_max_pitch_rad_at(&limits, ground),
		)
		hash_maybe(&h, bearing_limit_locked_bearing_at(limits.bearing, zoom))
		hash_maybe(&h, bearing_limit_locked_bearing_rad_at(limits.bearing, ground))
		hash_maybe(&h, bearing_limit_locked_bearing(limits.bearing))
		hash_u64(&h, u64(camera_elasticity_is_enabled(limits.elasticity)))
		hash_f64s(&h, axis_elasticity_max_overscroll_rad(limits.elasticity.zoom))
		validated, err := camera_limits_validated(limits)
		if err == nil {
			hash_limits(&h, &validated)
		} else {
			hash_error(&h, err)
		}
		free_all(context.temp_allocator)
	}
	expect_hash(t, h, 0xbb9af30620c680b7)
}

@(test)
port__camera_vocabulary__detents_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x3234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 100_000 {
		detent: Detent
		switch rng_below(&r, 4) {
		case 0:
			detent.spacing = 360.0
		case 1:
			detent.spacing = 360.0 / f64(1 + rng_below(&r, 12))
		case 2:
			detent.spacing = rng_f64(&r, 0.1, 400.0)
		case:
			detent.spacing = rng_wild(&r, -1.0, 90.0)
		}
		if rng_below(&r, 2) != 0 {
			detent.offset = rng_wild(&r, -400.0, 400.0)
		}
		detent.width = rng_wild(&r, -1.0, 200.0) if rng_below(&r, 4) == 0 else rng_wild(&r, -0.1, 15.0)
		switch rng_below(&r, 4) {
		case 0:
			detent.strength = 1.0
		case 1:
			detent.strength = 0.5
		case:
			detent.strength = rng_wild(&r, -0.05, 1.05)
		}
		detent.snap_tolerance = rng_wild(&r, -0.5, 10.0)
		hash_error(&h, detent_validate(&detent))
		hash_u64(
			&h,
			u64(detent_has_resistance(&detent)) |
			u64(detent_has_snap(&detent)) << 1 |
			u64(detent_is_enabled(&detent)) << 2,
		)
		circular := rng_below(&r, 2) == 0
		current: f64
		switch rng_below(&r, 3) {
		case 0:
			current = rng_wild(&r, -800.0, 800.0)
		case 1:
			current = detent.offset + rng_f64(&r, -1.0, 1.0) * detent.width
		case:
			stop := detent.offset + (f64(rng_below(&r, 9)) - 4.0) * detent.spacing
			current = stop + rng_f64(&r, -2.0, 2.0)
		}
		delta := rng_wild(&r, -700.0, 700.0) if rng_below(&r, 3) == 0 else rng_f64(&r, -3.0, 3.0)
		hash_f64s(&h, detent_filter(&detent, current, delta, circular), detent_gain(&detent, current, circular))
		free_all(context.temp_allocator)
	}
	expect_hash(t, h, 0x2bd589816d626ca5)
}

@(test)
port__camera_vocabulary__momenta_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rng_decay :: proc(r: ^Rng) -> Momentum_Decay {
		decay: Momentum_Decay
		if rng_below(r, 2) == 0 {
			friction: Momentum_Decay_Model_Friction
			friction.half_life = rng_millis(r, 30)
			friction.stop_speed = rng_wild(r, -0.1, 10.0)
			decay.model = friction
		} else {
			curve: Momentum_Decay_Model_Curve
			curve.reference_speed = rng_wild(r, -1.0, 1000.0)
			curve.duration = rng_millis(r, 30)
			curve.exponent = rng_wild(r, -1.1, 1.0)
			curve.easing.x1 = rng_wild(r, -0.02, 1.02)
			curve.easing.y1 = rng_wild(r, -0.02, 1.02)
			curve.easing.x2 = rng_wild(r, -0.02, 1.02)
			curve.easing.y2 = rng_wild(r, -0.02, 1.02)
			decay.model = curve
		}
		decay.min_speed = rng_wild(r, -1.0, 100.0)
		decay.max_speed = rng_wild(r, -1.0, 100.0)
		decay.max_distance = rng_wild(r, -1.0, 100.0)
		return decay
	}
	r, h := Rng(0x4234_5678_9abc_def1), HASH_START
	axes := CAMERA_AXIS_ALL
	for _ in 0 ..< 50_000 {
		momentum := CAMERA_MOMENTUM_DEFAULT
		switch rng_below(&r, 6) {
		case 0:
			momentum.pan = rng_decay(&r)
		case 1:
			momentum.zoom = rng_decay(&r)
		case 2:
			momentum.bearing = rng_decay(&r)
		case 3:
			momentum.pitch = rng_decay(&r)
		case 4:
			momentum.zoom = nil
		case:
			momentum = CAMERA_MOMENTUM_NONE
		}
		hash_error(&h, camera_momentum_validate(&momentum))
		decay, ok := camera_momentum_get(&momentum, axes[rng_below(&r, 3)])
		hash_u64(&h, u64(ok))
		if ok {
			hash_decay(&h, decay)
		}
		free_all(context.temp_allocator)
	}
	hash_decay(&h, MOMENTUM_DECAY_DEFAULT)
	hash_decay(&h, MOMENTUM_DECAY_PAN)
	hash_decay(&h, MOMENTUM_DECAY_ZOOM)
	hash_decay(&h, MOMENTUM_DECAY_BEARING)
	hash_decay(&h, MOMENTUM_DECAY_PITCH)
	hash_decay(&h, MOMENTUM_DECAY_ANDROID_FLING)
	expect_hash(t, h, 0x6764bc4fc6b35b49)
}

@(test)
port__camera_vocabulary__constants_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := HASH_START
	limits := [3]Camera_Limits{camera_limits_default(), camera_limits_fixed(), camera_limits_widest()}
	for &limit in limits {
		hash_limits(&h, &limit)
	}
	hash_elasticity(&h, CAMERA_ELASTICITY_NONE)
	hash_f64s(&h, PITCH_MIN, PITCH_MAX, DEFAULT_FOV, MIN_ZOOM, MAX_ZOOM, MIN_FIELD_OF_VIEW, MAX_FIELD_OF_VIEW)
	hash_bearing(&h, BEARING_LIMIT_NORTH_UP)
	hash_spring(&h, SPRING_DEFAULT)
	for detent in ([4]Detent{DETENT_DISABLED, DETENT_ZOOM, DETENT_BEARING, DETENT_PITCH}) {
		hash_detent(&h, detent)
	}
	for detents in ([2]Camera_Detents{CAMERA_DETENTS_NONE, CAMERA_DETENTS_DEFAULT}) {
		for axis in CAMERA_AXIS_ALL {
			hash_u64(&h, u64(camera_axis_index(axis)))
			hash_u64(&h, u64(camera_axis_circular(axis)))
			hash_detent(&h, camera_detents_get(detents, axis))
		}
	}
	easing := MOMENTUM_EASING_DEFAULT
	hash_f64s(&h, easing.x1, easing.y1, easing.x2, easing.y2)
	expect_hash(t, h, 0x933ed736ec512a3a)
}

@(test)
port__camera_vocabulary__delta_validation_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rng_point :: proc(r: ^Rng, some: u64) -> Maybe(Screen_Coordinate) {
		if rng_below(r, some) != 0 {
			return nil
		}
		x := rng_wild(r, -9.0, 9.0)
		return Screen_Coordinate{x, rng_wild(r, -9.0, 9.0)}
	}
	rng_one :: proc(r: ^Rng, some: u64) -> Maybe(f64) {
		if rng_below(r, some) != 0 {
			return nil
		}
		return rng_wild(r, -0.1, 4.0)
	}
	r, h := Rng(0x5234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 200_000 {
		delta: Camera_Delta
		delta.offset = rng_point(&r, 2)
		delta.scale = rng_one(&r, 3)
		delta.bearing = rng_one(&r, 4)
		delta.pitch = rng_one(&r, 4)
		delta.anchor = rng_point(&r, 2)
		if rng_below(&r, 3) == 0 {
			release := CAMERA_RELEASE_DEFAULT
			release.pan.x = rng_wild(&r, -9.0, 9.0)
			release.pan.y = rng_wild(&r, -9.0, 9.0)
			release.pan_anchor = rng_point(&r, 4)
			release.zoom = rng_wild(&r, -9.0, 9.0)
			release.zoom_anchor = rng_point(&r, 4)
			release.bearing = rng_wild(&r, -9.0, 9.0)
			release.bearing_anchor = rng_point(&r, 4)
			release.pitch = rng_wild(&r, -9.0, 9.0)
			release.pitch_anchor = rng_point(&r, 4)
			delta.release = release
		}
		if rng_below(&r, 4) == 0 {
			delta.animation.duration = rng_millis(&r, 3)
		}
		delta.animation.velocity = rng_one(&r, 12)
		delta.animation.min_zoom = rng_one(&r, 12)
		if rng_below(&r, 12) == 0 {
			delta.animation.max_duration = rng_millis(&r, 3)
		}
		if rng_below(&r, 12) == 0 {
			delta.animation.easing = mln_style.unit_bezier_make(0.0, 0.0, 0.25, 1.0)
		}
		if rng_below(&r, 4) == 0 {
			delta.animation.transition_id = 7
		}
		delta.phase = .Update if rng_below(&r, 4) == 0 else .End
		text := strings.builder_make(context.temp_allocator)
		camera_error_format(&text, camera_delta_validate(&delta))
		hash_text(&h, strings.to_string(text))
		free_all(context.temp_allocator)
	}
	expect_hash(t, h, 0x4b4cb1ca82bb5ca4)
}

// Equality is `==` or an `_equal`: a NaN differs from itself and -0.0 equals
// 0.0 also inside a `Maybe` or a union.
@(test)
port__camera_vocabulary__equality_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	is_one :: proc(v: f64) -> bool {
		return transmute(u64)v == transmute(u64)f64(1.0)
	}
	rng_options :: proc(r: ^Rng) -> Camera_Settings_Options {
		options: Camera_Settings_Options
		if _, ok := rng_few(r); ok {
			options.bounds = mln_style.LAT_LNG_BOUNDS_WORLD
		}
		if v, ok := rng_few(r); ok {
			options.max_zoom = v
		}
		if v, ok := rng_few(r); ok {
			options.max_pitch = 0.0 if is_one(v) else pitch_limit_default_with_max(v)
		}
		if v, ok := rng_few(r); ok {
			limit: Bearing_Limit = Bearing_Limit_Locked {
				bearing = v,
			}
			options.bearing = Bearing_Limit_Free{} if is_one(v) else limit
		}
		if v, ok := rng_few(r); ok {
			elasticity := CAMERA_ELASTICITY_NONE
			elasticity.pan.resistance = v
			options.elasticity = elasticity
		}
		if v, ok := rng_few(r); ok {
			detents := CAMERA_DETENTS_NONE
			detents.pitch = DETENT_PITCH
			detents.pitch.offset = v
			options.detents = detents
		}
		if v, ok := rng_few(r); ok {
			notch := NOTCH_NORTH
			notch.offset = v
			options.notches = Camera_Notches {
				zoom = slice.clone_to_dynamic([]Notch{notch}),
			}
		}
		if v, ok := rng_few(r); ok {
			decay := MOMENTUM_DECAY_ANDROID_FLING
			decay.min_speed = v
			options.momentum = Camera_Momentum {
				zoom = decay,
			}
		}
		if v, ok := rng_few(r); ok {
			options.animation = Animation_Options {
				velocity = v,
			}
		}
		return options
	}
	rng_update :: proc(r: ^Rng) -> Camera_Update {
		update: Camera_Update
		if v, ok := rng_few(r); ok {
			update.camera.zoom = v
		}
		if v, ok := rng_few(r); ok {
			update.camera.anchor = Screen_Coordinate{1.0, v}
		}
		if v, ok := rng_few(r); ok {
			update.camera.fov = v
		}
		if v, ok := rng_few(r); ok {
			update.animation.min_zoom = v
		}
		return update
	}
	rng_delta :: proc(r: ^Rng) -> Camera_Delta {
		delta: Camera_Delta
		if v, ok := rng_few(r); ok {
			delta.offset = Screen_Coordinate{v, 1.0}
		}
		if v, ok := rng_few(r); ok {
			release := CAMERA_RELEASE_DEFAULT
			release.zoom = v
			if anchor, anchored := rng_few(r); anchored {
				release.zoom_anchor = Screen_Coordinate{anchor, anchor}
			}
			delta.release = release
		}
		return delta
	}
	r, h := Rng(0x6234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 100_000 {
		a, b := rng_options(&r), rng_options(&r)
		hash_u64(&h, u64(camera_settings_options_equal(&a, &b)))
		hash_u64(
			&h,
			u64(camera_settings_options_has_limit_change(&a)) | u64(camera_settings_options_has_feel_change(&a)) << 1,
		)
		hash_error(&h, camera_settings_options_validate_feel(&a))
		camera_settings_options_destroy(&a)
		camera_settings_options_destroy(&b)
		update_a, update_b := rng_update(&r), rng_update(&r)
		hash_u64(&h, u64(update_a == update_b))
		delta_a, delta_b := rng_delta(&r), rng_delta(&r)
		hash_u64(&h, u64(delta_a == delta_b))
		free_all(context.temp_allocator)
	}
	expect_hash(t, h, 0xf2d94ee92c1f14a8)
}

// At most `MAX_AXIS_NOTCHES` on each axis, zoom first, and every notch valid.
@(test)
port__camera_vocabulary__notches_validate_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error :: proc(t: ^testing.T, notches: ^Camera_Notches, expected: string, loc := #caller_location) {
		text := strings.builder_make(context.temp_allocator)
		mln_style.error_format(&text, camera_notches_validate(notches))
		testing.expect_value(t, strings.to_string(text), expected, loc = loc)
	}
	notches := camera_notches_default()
	defer camera_notches_destroy(&notches)
	expect_error(t, &notches, "")
	for _ in 0 ..< MAX_AXIS_NOTCHES {
		append(&notches.pitch, NOTCH_NORTH)
	}
	expect_error(t, &notches, "")
	append(&notches.pitch, NOTCH_NORTH)
	expect_error(t, &notches, "too many notches on a camera axis")
	notches.bearing[0].spacing = 0.0
	expect_error(t, &notches, "a notch needs positive spacing and finite offset")
	notches.bearing[0] = Notch {
		spacing = 1.0,
		offset  = math.INF_F64,
	}
	expect_error(t, &notches, "a notch needs positive spacing and finite offset")
}

// A ground that is `location`'s latitude high, and draws the height x + y at a
// point of the world.
Test_Ground :: struct {
	using arc:       support.Arc,
	using elevation: Elevation,
	dropped:         ^int, // Borrowed: valid while the test runs.
}

ground_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return location.lat, true
}

ground_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return -1.0, true
}

ground_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return world.x + world.y, true
}

ground_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return 1.0, 2.0, true
}

@(rodata)
ground_defaults_vtable := Elevation_VTable {
	at         = ground_at,
	min_at     = ground_min_at,
	surface_at = ground_surface_at,
	range      = ground_range,
}

@(rodata)
ground_overrides_vtable := Elevation_VTable {
	at = ground_at,
	ground_at = proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {return 0, false},
	min_at = ground_min_at,
	surface_at = ground_surface_at,
	clearance_at = proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {return 7.0, true},
	range = ground_range,
}

// The default answers where an implementation has no proc of its own, and its
// own does otherwise; the last reference destroys the implementation.
@(test)
port__camera__elevation__default_methods_and_references :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped := 0
	ground := support.arc_create(Test_Ground{dropped = &dropped}, proc(self: ^Test_Ground) {
		self.dropped^ += 1
	})
	ground.elevation = {
		owner  = &ground.arc,
		vtable = &ground_defaults_vtable,
	}
	elevation := &ground.elevation
	location := mln_style.lat_lng_saturating(12.0, 34.0, .Unwrapped)
	expect_present(t, elevation_at(elevation, location), 12.0)
	expect_present(t, elevation_ground_at(elevation, location), 12.0)
	expect_present(t, elevation_min_at(elevation, location), -1.0)
	expect_present(t, elevation_surface_at(elevation, {0.25, 0.5}), 0.75)
	expect_present(t, elevation_clearance_at(elevation, {0.25, 0.5}), 0.75)
	low, high, ok := elevation_range(elevation)
	testing.expect(t, low == 1.0 && high == 2.0 && ok)
	world := elevation_world(elevation)
	defer mln_style.world_mapping_destroy(&world)
	testing.expect(t, mln_style.world_mapping_equal(world, mln_style.mercator))

	ground.vtable = &ground_overrides_vtable
	expect_absent(t, elevation_ground_at(elevation, location))
	expect_present(t, elevation_clearance_at(elevation, {0.25, 0.5}), 7.0)

	testing.expect(t, elevation_retain(elevation) == elevation)
	elevation_release(elevation)
	testing.expect_value(t, dropped, 0)
	elevation_release(elevation)
	testing.expect_value(t, dropped, 1)
	testing.expect(t, elevation_retain(nil) == nil)
	elevation_release(nil)
}
