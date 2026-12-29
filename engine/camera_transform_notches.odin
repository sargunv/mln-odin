package mln_engine

import "base:intrinsics"
import "core:slice"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Feedback from the axes a gesture actually moves.

// One tracker per axis, by `camera_axis_index`.
@(private)
Notch_Tracker :: distinct [3]Axis_Tracker

@(private)
Axis_Tracker :: struct {
	// Offsets from the last sampled value to the edges of the band already
	// visited. All grids on an axis share the same capture and rearm radii.
	disarmed:   [2]f64,
	last_value: Maybe(f64),
	last_event: Maybe(time.Tick),
}

// The first notch that the move from `from` to `to` reaches or crosses, as its
// value and its kind.
@(private)
axis_tracker_sample :: proc(
	self: ^Axis_Tracker,
	axis: Camera_Axis,
	notches: []Notch,
	from: f64,
	to: f64,
	now: time.Tick,
) -> (
	value: f64,
	kind: u32,
	ok: bool,
) {
	circular := camera_axis_circular(axis)
	travel := periodic_grid_signed_delta(circular, from, to)
	if travel == 0.0 {
		return 0, 0, false
	}
	// An unsampled camera jump invalidates the band from the earlier pose,
	// while keeping the axis's cooldown intact.
	if prev, sampled := self.last_value.?; sampled && abs(periodic_grid_signed_delta(circular, prev, from)) > 1e-9 {
		self.disarmed = {}
	}
	self.last_value = to
	capture := f64(0.02) if axis == .Zoom else 1.0
	low := support.min_num(self.disarmed[0], -capture)
	high := support.max_num(self.disarmed[1], capture)
	// Move the band with the camera, rearming points more than two
	// capture radii away, even during cooldown.
	self.disarmed = {
		support.clamp_nan(low - travel, -2.0 * capture, -capture),
		support.clamp_nan(high - travel, capture, 2.0 * capture),
	}
	// At most one notch per axis in 50 ms.
	if last, notched := self.last_event.?;
	   notched && intrinsics.saturating_sub(now._nsec, last._nsec) < i64(50 * time.Millisecond) {
		return 0, 0, false
	}
	begin, end: f64
	if travel > 0.0 {
		begin, end = from + high, from + travel + capture
	} else {
		begin, end = from + low, from + travel - capture
	}
	if (travel > 0.0 && end <= begin) || (travel < 0.0 && end >= begin) {
		return 0, 0, false
	}
	for notch in notches {
		grid := periodic_grid_make(notch.spacing, notch.offset, circular) or_continue
		first := periodic_grid_first_after(&grid, begin, end) or_continue
		self.last_event = now
		return first, notch.kind, true
	}
	return 0, 0, false
}

@(private)
notch_tracker_reset :: proc(self: ^Notch_Tracker) {
	for &tracker in self {
		tracker.disarmed = {}
		tracker.last_value = nil
	}
}

// Takes ownership of `notches` on every path. nil is success; the error lives
// in temp memory, and the transform then keeps the notches it has.
@(private, require_results)
transform_set_notches :: proc(self: ^Transform, notches: Camera_Notches) -> mln_style.Error {
	notches := notches
	if err := camera_notches_validate(&notches); err != nil {
		camera_notches_destroy(&notches)
		return err
	}
	old := self.notches
	before := [3][]Notch{old.zoom[:], old.bearing[:], old.pitch[:]}
	after := [3][]Notch{notches.zoom[:], notches.bearing[:], notches.pitch[:]}
	for &tracker, i in self.notch_tracker {
		if !slice.equal(before[i], after[i]) {
			tracker.disarmed = {}
			tracker.last_value = nil
		}
	}
	self.notches = support.arc_create(notches, camera_notches_destroy, self.allocator)
	support.arc_release(old)
	return nil
}

// The camera's value on each axis, by `camera_axis_index`.
@(private)
transform_axis_values :: proc(self: ^Transform) -> [3]f64 {
	values: [3]f64
	for axis, i in CAMERA_AXIS_ALL {
		values[i] = axis_state_value(axis, &self.state)
	}
	return values
}

@(private)
transform_sample_notches :: proc(self: ^Transform, start: [3]f64, parts: Camera_Parts, source: Notch_Source) {
	grids := [3][]Notch{self.notches.zoom[:], self.notches.bearing[:], self.notches.pitch[:]}
	driven := [3]bool{parts.zoom, parts.bearing, parts.pitch}
	first_now: Maybe(time.Tick)
	for axis, k in CAMERA_AXIS_ALL {
		i := camera_axis_index(axis)
		if !driven[k] || len(grids[i]) == 0 {
			continue
		}
		now, ok := first_now.?
		if !ok {
			now = transform_clock_now(self)
			first_now = now
		}
		to := axis_state_value(axis, &self.state)
		value, kind, hit := axis_tracker_sample(&self.notch_tracker[i], axis, grids[i], start[i], to, now)
		if hit {
			append(&self.events, Camera_Notch{axis = axis, value = value, kind = kind, source = source})
		}
	}
}
