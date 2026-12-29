package mln_plugins_particles

// How far a layer's particles have travelled and spun, kept as running totals
// so that a change to their motion, such as a transition of `particle-speed`,
// moves them smoothly from where they are.

import "core:math"
import "mln:support"

// The period of every total the shader reads, in lattice boxes, turns, or
// seconds. The shader rounds each particle's coefficient on a total to a
// multiple of `1 / WRAP`, so adding `WRAP` to a total moves every particle by
// a whole number of boxes or turns, which it can't show. Wrapping keeps the
// totals small enough for the shader's `f32` however long the map runs.
@(private)
WRAP :: f64(256.0)

// How fast a layer's particles move, from its evaluated properties.
@(private)
Rates :: struct {
	// East, north, and up velocity along the mean travel axis, in logical
	// pixels per second.
	axis_px_s:    [3]f64,
	// Speed along each particle's own random direction, in logical pixels per
	// second.
	scatter_px_s: f64,
	// Turns per second of a particle with the fastest spin.
	spin_turns_s: f64,
}

@(private)
rates_make :: proc(props: ^Overlay_Props) -> Rates {
	direction := math.to_radians(f64(props.direction_deg))
	elevation := math.to_radians(f64(props.elevation_deg))
	direction_sin, direction_cos := support.sin_cos(direction)
	elevation_sin, elevation_cos := support.sin_cos(elevation)
	speed := f64(props.speed)
	scatter := scatter_share(f64(props.spread_deg))
	along := speed * (1.0 - scatter)
	return {
		axis_px_s = {
			along * direction_sin * elevation_cos,
			along * direction_cos * elevation_cos,
			along * elevation_sin,
		},
		scatter_px_s = speed * scatter,
		spin_turns_s = f64(props.spin_deg_s) / 360.0,
	}
}

// The share of a particle's velocity along its own random unit direction `e`
// rather than the mean axis, for a `particle-spread` half-width in degrees.
//
// A velocity `(1 - s) * axis + s * e` points at most `asin(s / (1 - s))` from
// the axis, so up to 90° the share makes that angle the spread. Past 90°, the
// share grows linearly until particles at 180° scatter in every direction.
// The velocity stays linear in the share, which lets a spread transition
// smoothly; particles that point away from the axis move slower.
@(private, require_results)
scatter_share :: proc(spread_deg: f64) -> f64 {
	spread := support.clamp_nan(spread_deg, 0.0, 180.0)
	if spread <= 90.0 {
		sin := math.sin(math.to_radians(spread))
		return sin / (1.0 + sin)
	}
	return 0.5 + 0.5 * (spread - 90.0) / 90.0
}

// The simulation time of one frame.
@(private)
Sim_Time :: union #no_nil {
	Sim_Time_Clock,
	Sim_Time_Fixed,
}

// Nanoseconds on the frame clock since the shared clock origin.
@(private)
Sim_Time_Clock :: struct {
	elapsed_ns: i64,
}

// A fixed time in seconds, from `particle-time` or a map without a frame
// clock.
@(private)
Sim_Time_Fixed :: struct {
	secs: f64,
}

// The time `particle-time` fixes, else the frame clock's, else `0`.
@(private)
sim_time_make :: proc(fixed_s: Maybe(f32), elapsed_ns: Maybe(i64)) -> Sim_Time {
	if secs, ok := fixed_s.?; ok {
		return Sim_Time_Fixed{secs = f64(secs)}
	}
	if elapsed, ok := elapsed_ns.?; ok {
		return Sim_Time_Clock{elapsed_ns = elapsed}
	}
	return Sim_Time_Fixed{}
}

// The totals the shader reads for one frame.
@(private)
Totals :: struct {
	// The rates the layer moves at in this frame, which set its streaks'
	// tails.
	rates:       Rates,
	// Distance travelled along the mean axis, east, north, and up, in lattice
	// boxes, in `[0, WRAP)`.
	axis_box:    [3]f64,
	// Distance travelled along each particle's own direction, in lattice
	// boxes, in `[0, WRAP)`.
	scatter_box: f64,
	// Turns spun by a particle with the fastest spin, in `[0, WRAP)`.
	spin_turns:  f64,
	// How much of each particle's random starting angle shows, from `0` to
	// `1` over the layer's first turn, so a layer that starts spinning turns
	// its particles from upright rather than jumping to random angles.
	spin_settle: f64,
	// The turbulence clock in seconds, in `[0, WRAP)`.
	wander_s:    f64,
}

// The totals of particles that moved at `rates` for all of `secs`.
@(private)
totals_after :: proc(rates: Rates, secs, box_px: f64) -> Totals {
	totals := Totals {
		rates    = rates,
		wander_s = support.rem_euclid(secs, WRAP),
	}
	totals_add(&totals, rates, secs, box_px)
	return totals
}

@(private = "file")
totals_add :: proc(self: ^Totals, rates: Rates, secs, box_px: f64) {
	for &total, i in self.axis_box {
		total = support.rem_euclid(total + rates.axis_px_s[i] * secs / box_px, WRAP)
	}
	self.scatter_box = support.rem_euclid(self.scatter_box + rates.scatter_px_s * secs / box_px, WRAP)
	turns := rates.spin_turns_s * secs
	self.spin_turns = support.rem_euclid(self.spin_turns + turns, WRAP)
	self.spin_settle = support.min_num(self.spin_settle + turns, 1.0)
}

// One layer's running totals. The zero value has not moved yet.
@(private)
Travel :: struct {
	// The clock reading and rates of the last frame on the frame clock, or
	// nil when the next frame starts over.
	last:   Maybe(Travel_Last),
	totals: Totals,
}

// A clock reading in nanoseconds and the rates of its frame.
@(private)
Travel_Last :: struct {
	elapsed_ns: i64,
	rates:      Rates,
}

// Advances the totals to `time` and returns them, with `rates` as the
// layer's motion from now on.
//
// The engine evaluates a layer again whenever its properties change, so
// between two frames a layer kept the rates of the first, and adding
// those over the gap is exact. A layer's first frame on the clock starts
// as though it had always moved at its rates since the shared clock
// origin, so layers with the same motion stay in step whenever each was
// added. A fixed time uses that closed form too, and the clock starts
// over from it when the time is no longer fixed.
@(private)
travel_advance :: proc(self: ^Travel, rates: Rates, time_: Sim_Time, box_px: f64) -> Totals {
	box := support.max_num(box_px, 1e-6)
	switch t in time_ {
	case Sim_Time_Fixed:
		self.last = nil
		self.totals = totals_after(rates, t.secs, box)
	case Sim_Time_Clock:
		if last, ok := self.last.?; ok && t.elapsed_ns >= last.elapsed_ns {
			totals_add(&self.totals, last.rates, f64(t.elapsed_ns - last.elapsed_ns) * 1e-9, box)
		} else {
			self.totals = totals_after(rates, f64(t.elapsed_ns) * 1e-9, box)
		}
		self.totals.rates = rates
		self.totals.wander_s = wrapped_secs(t.elapsed_ns)
		self.last = Travel_Last{t.elapsed_ns, rates}
	}
	return self.totals
}

// `elapsed_ns` in seconds, in `[0, WRAP)`, wrapped before it becomes a float
// so it stays exact however long the clock runs.
@(private = "file")
wrapped_secs :: proc(elapsed_ns: i64) -> f64 {
	wrap_ns := support.saturating_cast(i64, WRAP) * 1_000_000_000
	return f64(support.rem_euclid(elapsed_ns, wrap_ns)) * 1e-9
}
