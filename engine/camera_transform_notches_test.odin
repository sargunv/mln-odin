#+test
#+private file
package mln_engine

import "base:runtime"
import "core:math"
import "core:slice"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// Free it with `probe_destroy`.
Probe :: struct {
	axis:    Camera_Axis,
	notches: [dynamic]Notch, // Owned.
	last:    f64,
	start:   time.Tick,
	tracker: Axis_Tracker,
}

probe_make :: proc(axis: Camera_Axis, notches: []Notch, last: f64, allocator := context.allocator) -> Probe {
	return {
		axis = axis,
		notches = slice.clone_to_dynamic(notches, allocator),
		last = last,
		start = mln_style.clock_now(nil),
	}
}

probe_destroy :: proc(self: ^Probe) {
	delete(self.notches)
	self^ = {}
}

probe_to :: proc(self: ^Probe, to, ms: f64) -> (value: f64, kind: u32, ok: bool) {
	from := self.last
	self.last = to
	// The nearest nanosecond.
	elapsed := time.Duration(support.saturating_cast(i64, math.round(ms / 1000.0 * 1e9)))
	return axis_tracker_sample(&self.tracker, self.axis, self.notches[:], from, to, time.tick_add(self.start, elapsed))
}

expect_hit :: proc(t: ^testing.T, probe: ^Probe, to, ms: f64, value: f64, kind: u32, loc := #caller_location) {
	hit_value, hit_kind, ok := probe_to(probe, to, ms)
	testing.expect(t, ok, "no notch", loc = loc)
	testing.expect_value(t, hit_value, value, loc = loc)
	testing.expect_value(t, hit_kind, kind, loc = loc)
}

expect_silent :: proc(t: ^testing.T, probe: ^Probe, to, ms: f64, loc := #caller_location) {
	value, kind, ok := probe_to(probe, to, ms)
	testing.expectf(t, !ok, "notch %v of kind %v", value, kind, loc = loc)
}

ZERO :: [1]Notch{NOTCH_NORTH}

@(test)
camera__transform__notches__tests__starting_at_a_notch_is_silent_and_jitter_requires_leaving_before_reentry :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	zero := ZERO
	edge := probe_make(.Bearing, zero[:], 1.0)
	defer probe_destroy(&edge)
	expect_silent(t, &edge, -5.0, 0.0)
	probe := probe_make(.Bearing, zero[:], 0.0)
	defer probe_destroy(&probe)
	expect_silent(t, &probe, 0.5, 0.0)
	expect_silent(t, &probe, -0.5, 100.0)
	expect_silent(t, &probe, -3.0, 200.0)
	expect_hit(t, &probe, -0.5, 300.0, 0.0, 0)
	expect_silent(t, &probe, 0.5, 400.0)
	expect_silent(t, &probe, -0.5, 500.0)
}

@(test)
camera__transform__notches__tests__crossings_between_samples_report_in_both_directions_across_north :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	zero := ZERO
	probe := probe_make(.Bearing, zero[:], 355.0)
	defer probe_destroy(&probe)
	expect_hit(t, &probe, 5.0, 0.0, 0.0, 0)
	expect_hit(t, &probe, 355.0, 100.0, 0.0, 0)
	// Bearings past a turn are the same notches.
	expect_hit(t, &probe, 725.0, 200.0, 0.0, 0)
}

@(test)
camera__transform__notches__tests__offsets_and_layered_notches_report_the_first_listed_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	notches := [3]Notch {
		{spacing = 360.0, offset = 32.0, kind = 1},
		{spacing = 90.0, offset = 32.0, kind = 2},
		{spacing = 15.0, offset = 32.0, kind = 3},
	}
	probe := probe_make(.Bearing, notches[:], 28.0)
	defer probe_destroy(&probe)
	expect_hit(t, &probe, 34.0, 0.0, 32.0, 1)
	expect_hit(t, &probe, 49.0, 100.0, 47.0, 3)
	expect_hit(t, &probe, 124.0, 200.0, 122.0, 2)
}

@(test)
camera__transform__notches__tests__fast_moves_coalesce_crossings_without_replaying_suppressed_ones :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	zero := ZERO
	probe := probe_make(.Bearing, zero[:], -5.0)
	defer probe_destroy(&probe)
	expect_hit(t, &probe, 5.0, 0.0, 0.0, 0)
	expect_silent(t, &probe, 0.5, 10.0)
	expect_silent(t, &probe, -0.5, 100.0)
	expect_silent(t, &probe, -5.0, 200.0)
	expect_hit(t, &probe, 5.0, 300.0, 0.0, 0)
}

// Bearings and turns stay in their ranges, [0°, 360°) and [-180°, 180°),
// where rounding would put them at the excluded end.
@(test)
camera__transform__notches__tests__bearings_and_turns_stay_in_their_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	for c_ in ([5][2]f64{{0.0, 0.0}, {370.0, 10.0}, {-10.0, 350.0}, {-1e-16, 0.0}, {360.0, 0.0}}) {
		bearing, normalized := c_[0], c_[1]
		grid, ok := periodic_grid_make(360.0, bearing, true)
		testing.expectf(t, ok, "%v", bearing)
		first, found := periodic_grid_first_after(&grid, normalized - 1.0, normalized + 1.0)
		testing.expectf(t, found && first == normalized, "%v: %v", bearing, first)
	}
	for c_ in ([5][3]f64{{10.0, 20.0, 10.0}, {350.0, 10.0, 20.0}, {10.0, 350.0, -20.0}, {0.0, 180.0, -180.0}, {180.000_000_000_000_03, 0.0, -180.0}}) {
		from, to, turn := c_[0], c_[1], c_[2]
		delta := periodic_grid_signed_delta(true, from, to)
		testing.expectf(t, delta == turn, "%v to %v: %v", from, to, delta)
	}
}

@(test)
camera__transform__notches__tests__bearing_notches_lie_every_spacing_from_the_offset_within_one_turn :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// From -358°: 2°, 92°, 182° and 272°.
	probe := probe_make(.Bearing, {{spacing = 90.0, offset = -358.0, kind = 0}}, 80.0)
	defer probe_destroy(&probe)
	expect_hit(t, &probe, 100.0, 0.0, 92.0, 0)
	// A spacing that doesn't divide the circle: 0° and 270° only, so 180°
	// and 540° aren't notches.
	undivided := probe_make(.Bearing, {{spacing = 270.0, offset = 0.0, kind = 0}}, 170.0)
	defer probe_destroy(&undivided)
	expect_silent(t, &undivided, 190.0, 0.0)
	expect_hit(t, &undivided, 275.0, 100.0, 270.0, 0)
}

@(test)
camera__transform__notches__tests__zoom_and_pitch_report_their_notches_without_wrapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	levels := [1]Notch{{spacing = 1.0, offset = 0.0, kind = 4}}
	zoom := probe_make(.Zoom, levels[:], 12.5)
	defer probe_destroy(&zoom)
	expect_hit(t, &zoom, 13.2, 0.0, 13.0, 4)
	// Back across it, from more than 0.04 levels away, reports it again.
	expect_hit(t, &zoom, 13.0, 100.0, 13.0, 4)
	expect_silent(t, &zoom, 13.03, 200.0)
	expect_silent(t, &zoom, 12.99, 300.0)
	expect_hit(t, &zoom, 12.0, 400.0, 12.0, 4)
	// Within 0.02 levels reaches a notch.
	expect_silent(t, &zoom, 11.5, 500.0)
	expect_hit(t, &zoom, 11.015, 600.0, 11.0, 4)

	flat := [1]Notch{{spacing = 90.0, offset = 0.0, kind = 5}}
	pitch := probe_make(.Pitch, flat[:], 20.0)
	defer probe_destroy(&pitch)
	expect_hit(t, &pitch, 0.5, 0.0, 0.0, 5)
	past_a_turn := probe_make(.Pitch, flat[:], 300.0)
	defer probe_destroy(&past_a_turn)
	expect_hit(t, &past_a_turn, 370.0, 0.0, 360.0, 5)
}

@(test)
camera__transform__notches__tests__dense_pitch_grids_report_the_first_notch_beyond_the_starting_band :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	grid := [1]Notch{{spacing = 0.02, offset = 0.0, kind = 6}}
	up := probe_make(.Pitch, grid[:], 10.0)
	defer probe_destroy(&up)
	expect_hit(t, &up, 12.0, 0.0, 11.02, 6)
	down := probe_make(.Pitch, grid[:], 12.0)
	defer probe_destroy(&down)
	expect_hit(t, &down, 10.0, 0.0, 10.98, 6)

	// Sub-ULP spacing finds the next representable notch in both directions,
	// even when `offset` is far from the silent edge.
	for offset in ([2]f64{11.0, 90.0}) {
		sub_ulp := [1]Notch{{spacing = 1e-16, offset = offset, kind = 7}}
		dense_up := probe_make(.Pitch, sub_ulp[:], 10.0)
		defer probe_destroy(&dense_up)
		up_value, up_kind, up_ok := probe_to(&dense_up, 12.0, 0.0)
		testing.expect(t, up_ok, "forward sub-ULP notch")
		testing.expect_value(t, up_kind, 7)
		testing.expectf(t, up_value > 11.0 && up_value <= 13.0, "offset %v: %v", offset, up_value)

		dense_down := probe_make(.Pitch, sub_ulp[:], 12.0)
		defer probe_destroy(&dense_down)
		down_value, down_kind, down_ok := probe_to(&dense_down, 10.0, 0.0)
		testing.expect(t, down_ok, "reverse sub-ULP notch")
		testing.expect_value(t, down_kind, 7)
		testing.expectf(t, down_value >= 9.0 && down_value < 11.0, "offset %v: %v", offset, down_value)
	}

	// Reverse moves starting 1 ULP past a decimal-offset notch still hit it.
	fractional := [1]Notch{{spacing = 1.0, offset = 0.1, kind = 9}}
	rev := probe_make(.Pitch, fractional[:], 5.100_000_000_000_000_5)
	defer probe_destroy(&rev)
	expect_hit(t, &rev, 5.05, 0.0, 4.1, 9)
}

@(test)
camera__transform__notches__tests__an_unsampled_jump_rebases_the_silent_band_without_clearing_cooldown :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	grid := [1]Notch{{spacing = 90.0, offset = 0.0, kind = 8}}
	probe := probe_make(.Bearing, grid[:], 10.0)
	defer probe_destroy(&probe)
	expect_silent(t, &probe, 15.0, 0.0)
	// An unsampled camera command jumps to 91.5°; turning back into 90°'s
	// capture range must not be suppressed by the earlier band from 10°..15°.
	probe.last = 91.5
	expect_hit(t, &probe, 90.5, 10.0, 90.0, 8)
	// Cooldown still holds after another unsampled jump within 50 ms.
	probe.last = 181.5
	expect_silent(t, &probe, 180.5, 30.0)
	probe.last = 271.5
	expect_hit(t, &probe, 270.5, 65.0, 270.0, 8)
}

@(test)
camera__transform__notches__tests__tiny_spacings_stay_bounded__case_1_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	tiny_spacings_stay_bounded(.Zoom, 20.5)
}

@(test)
camera__transform__notches__tests__tiny_spacings_stay_bounded__case_2_bearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	tiny_spacings_stay_bounded(.Bearing, 170.0)
}

tiny_spacings_stay_bounded :: proc(axis: Camera_Axis, end: f64) {
	// Even with tiny spacing a long move examines a bounded number of notches.
	probe := probe_make(axis, {{spacing = 1e-12, offset = 0.0, kind = 1}}, 0.5)
	defer probe_destroy(&probe)
	probe_to(&probe, end, 0.0)
}

@(test)
camera__transform__notches__tests__an_axis_without_notches_reports_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	probe := probe_make(.Zoom, nil, 10.5)
	defer probe_destroy(&probe)
	expect_silent(t, &probe, 11.5, 0.0)
}

@(test)
camera__transform__notches__tests__set_notches_rejects_invalid_grid_and_preserves_existing :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	flat := NOTCH_NORTH
	flat.spacing = 0.0
	invalid := CAMERA_NOTCHES_NONE
	invalid.bearing = slice.clone_to_dynamic([]Notch{flat}, context.allocator)
	testing.expect(t, transform_set_notches(&transform, invalid) != nil)
	default_ := camera_notches_default()
	defer camera_notches_destroy(&default_)
	testing.expect(t, camera_notches_equal(transform.notches, &default_))
}

// The transform's own values

// A set of fields contains another where it has all of it, and intersects it
// where it has any.
@(test)
port__camera_transform__fields_contain_all_and_intersect_any :: proc(t: ^testing.T) {
	testkit.begin(t)
	zoom_and_roll := Camera_Fields{.Zoom, .Roll}
	testing.expect(t, !(CAMERA_FIELDS_POSITION <= zoom_and_roll))
	testing.expect(t, zoom_and_roll & CAMERA_FIELDS_POSITION != {})
	testing.expect(t, CAMERA_FIELDS_POSITION <= (zoom_and_roll | {.Center}))
	testing.expect(t, zoom_and_roll & {.Center, .Fov} == {})
	zoom_and_roll -= CAMERA_FIELDS_POSITION
	testing.expect_value(t, zoom_and_roll, Camera_Fields{.Roll})
}

// Seconds are cut to whole nanoseconds, up to `max(u64)` of them; past what
// `time.Duration` holds, they are its maximum.
@(test)
port__camera_transform__nanos_from_secs_ends_where_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_present(t, nanos_from_secs(1.5), 1500 * time.Millisecond)
	expect_present(t, nanos_from_secs(2.9e-9), 2)
	expect_present(t, nanos_from_secs(0.0), 0)
	expect_present(t, nanos_from_secs(1e10), max(time.Duration))
	for seconds in ([4]f64{-1e-9, 1.9e10, math.INF_F64, math.nan_f64()}) {
		expect_absent(t, nanos_from_secs(seconds))
	}
}

// A new padding that keeps the center moves the pixel that a rubber band holds
// by as much as the focal point, where the pixel shows no location to follow, as
// one that isn't finite doesn't on the globe.
@(test)
port__camera_transform__a_held_pixel_without_a_location_moves_with_the_focal_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	transform.gesture.elastic_anchor = Screen_Coordinate{100.0, math.nan_f64()}
	left := Edge_Insets {
		top    = 0.0,
		left   = 50.0,
		bottom = 0.0,
		right  = 0.0,
	}
	transform_set_padding(&transform, &left, .Center)
	anchor := transform.gesture.elastic_anchor.? or_else {}
	testing.expect_value(t, anchor.x, 125.0)
	transform.gesture.elastic_anchor = Screen_Coordinate{math.nan_f64(), 100.0}
	left_and_bottom := Edge_Insets {
		top    = 0.0,
		left   = 50.0,
		bottom = 30.0,
		right  = 0.0,
	}
	transform_set_padding(&transform, &left_and_bottom, .Center)
	anchor = transform.gesture.elastic_anchor.? or_else {}
	testing.expect_value(t, anchor.y, 85.0)
}

// A tilt about a pixel beside the center fades to one about the center from
// 2.5 times the horizon's cosine down to it: halfway between them, it is about
// the pixel halfway to the center.
@(test)
port__camera_transform__a_pivot_fades_to_the_center_near_the_horizon :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := Transform {
		state     = transform_state_default(),
		allocator = context.allocator,
	}
	defer transform_state_destroy(&transform.state)
	transform_state_set_size(&transform.state, {512, 512})
	transform_state_set_pitch(&transform.state, support.acos(1.75 * math.cos(max_mercator_horizon_angle())))
	beside := Screen_Coordinate{266.0, 256.0}
	pivot, pivots := transform_conditioned_flat_pivot_anchor(&transform, &beside, 0.0, false, true)
	testing.expect(t, pivots)
	testkit.expect_abs_diff_eq(t, pivot.x, 261.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, pivot.y, 256.0, epsilon = 1e-6)
}

// Golden tests

// Of camera_transform.odin and its anchor, terrain and notch files.
//
// Each `_match_rust` test runs pseudo-random views, transforms and operations
// and compares, per function or operation, the hash of the bits of what it
// answers with the one that the oracle printed for them.

// The generator of the operations that the oracle draws too.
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

// FNV-1a of an operation's results.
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

hash_bool :: proc(h: ^Hash, value: bool) {
	hash_u64(h, u64(value))
}

hash_maybe :: proc(h: ^Hash, value: f64, ok: bool) {
	hash_bool(h, ok)
	hash_f64s(h, value if ok else 0.0)
}

hash_text :: proc(h: ^Hash, value: string) {
	for i in 0 ..< len(value) {
		hash_u64(h, u64(value[i]))
	}
}

hash_lat_lng :: proc(h: ^Hash, l: mln_style.Lat_Lng) {
	hash_f64s(h, l.lat, l.lon)
}

// A location, or the error's text.
hash_place :: proc(h: ^Hash, l: mln_style.Lat_Lng, err: mln_style.Error) {
	if err != nil {
		hash_text(h, err.message)
	} else {
		hash_lat_lng(h, l)
	}
}

hash_pose :: proc(h: ^Hash, p: ^Pose) {
	hash_f64s(h, p.focus.x, p.focus.y, p.center_point.x, p.center_point.y, p.center_altitude)
	hash_f64s(h, p.scale, p.bearing, p.pitch, p.roll, p.fov)
}

hash_state :: proc(h: ^Hash, s: ^Transform_State) {
	params := view_params(&s.view)
	hash_u64(h, s.revision)
	hash_pose(h, &params.pose)
	hash_f64s(h, params.projection.transition)
	hash_text(h, mln_style.map_projection_name(&params.projection.from))
	hash_u64(h, u64(params.size.width))
	hash_u64(h, u64(params.size.height))
	hash_f64s(h, params.padding.top, params.padding.left, params.padding.bottom, params.padding.right)
	hash_maybe(h, params.terrain_min_elevation.? or_else 0.0, params.terrain_min_elevation != nil)
	trial, tries := transform_state_terrain_trial(s)
	hash_bool(h, tries)
	if tries {
		transform_state_destroy(&trial)
	}
}

hash_camera :: proc(h: ^Hash, c_: Camera_Options) {
	center, ok := c_.center.?
	hash_bool(h, ok)
	if ok {
		hash_lat_lng(h, center)
	}
	for value in ([6]Maybe(f64){c_.zoom, c_.bearing, c_.pitch, c_.roll, c_.fov, c_.center_altitude}) {
		hash_maybe(h, value.? or_else 0.0, value != nil)
	}
}

hash_motion :: proc(h: ^Hash, m: Camera_Motion_State) {
	hash_bool(h, m.gesture_in_progress)
	hash_bool(h, m.transition_in_progress)
}

hash_change :: proc(h: ^Hash, c_: Camera_Change) {
	hash_u64(h, u64(c_.mode))
	hash_u64(h, u64(c_.source))
	for part in ([4]bool{c_.parts.pan, c_.parts.zoom, c_.parts.bearing, c_.parts.pitch}) {
		hash_bool(h, part)
	}
	hash_bool(h, c_.gesture_in_progress)
	hash_bool(h, c_.transition_in_progress)
}

// The transform's state and motion, and the events that it reported.
hash_transform :: proc(h: ^Hash, transform: ^Transform) {
	hash_state(h, &transform.state)
	hash_u64(h, u64(transmute(u8)transform.moving))
	hash_u64(h, u64(len(transform.tracks)))
	hash_u64(h, transform.next_command)
	hash_motion(h, transform_motion_state(transform))
	hash_motion(h, transform.reported_motion)
	hash_bool(h, transform_is_camera_moving(transform))
	hash_maybe(h, transform.gesture.altitude.? or_else 0.0, transform.gesture.altitude != nil)
	for event in transform_drain_events(transform) {
		switch e in event {
		case Transform_Event_Camera_Will_Change:
			hash_u64(h, 0)
			hash_change(h, Camera_Change(e))
		case Transform_Event_Camera_Is_Changing:
			hash_u64(h, 1)
			hash_motion(h, Camera_Motion_State(e))
		case Transform_Event_Camera_Did_Change:
			hash_u64(h, 2)
			hash_change(h, Camera_Change(e))
		case Camera_Notch:
			hash_u64(h, 3)
			hash_u64(h, u64(camera_axis_index(e.axis)))
			hash_f64s(h, e.value)
			hash_u64(h, u64(e.kind))
			hash_u64(h, u64(e.source))
		case Transform_Event_Camera_Motion_Changed:
			hash_u64(h, 4)
			hash_motion(h, Camera_Motion_State(e))
		case Command_End:
			hash_u64(h, 5)
			hash_u64(h, u64(e.command))
			hash_u64(h, e.transition_id.? or_else max(u64))
			hash_u64(h, u64(e.end.outcome))
			hash_u64(h, e.end.generation)
		}
	}
}

random_insets :: proc(r: ^Rng) -> Edge_Insets {
	if rng_below(r, 2) == 0 {
		return {}
	}
	top := rng_f64(r, 0.0, 100.0)
	left := rng_f64(r, 0.0, 100.0)
	bottom := rng_f64(r, 0.0, 100.0)
	right := rng_f64(r, 0.0, 100.0)
	return {top = top, left = left, bottom = bottom, right = right}
}

random_orientation :: proc(r: ^Rng) -> North_Orientation {
	switch rng_below(r, 12) {
	case 0:
		return .Rightwards
	case 1:
		return .Downwards
	case 2:
		return .Leftwards
	}
	return .Upwards
}

random_pixel :: proc(r: ^Rng, size: mln_style.Size) -> Screen_Coordinate {
	x := rng_f64(r, -0.05, 1.05) * f64(size.width)
	y := rng_f64(r, -0.05, 1.05) * f64(size.height)
	return {x, y}
}

OBLIQUE :: Camera_Projection_Oblique {
	height_offset = {0.3, -0.7},
}

// Takes ownership of `projection`.
random_params :: proc(r: ^Rng, projection: View_Projection) -> View_Params {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	params.projection = projection
	width := u32(100 + rng_below(r, 1500))
	height := u32(100 + rng_below(r, 1200))
	params.size = {0, height} if rng_below(r, 100) == 0 else {width, height}
	params.padding = random_insets(r)
	params.north_orientation = random_orientation(r)
	if rng_below(r, 20) == 0 {
		params.camera_projection = OBLIQUE
	}
	pose := &params.pose
	x := rng_f64(r, -0.7, 0.7)
	y := rng_f64(r, -0.45, 0.45)
	pose.center_point = {x, y}
	if rng_below(r, 3) == 0 {
		pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	if rng_below(r, 4) == 0 {
		pose.scale = zoom_scale(rng_f64(r, -1.0, 5.0))
	} else {
		pose.scale = zoom_scale(rng_f64(r, 4.0, 18.0))
	}
	if rng_below(r, 3) != 0 {
		pose.bearing = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 5) != 0 {
		pose.pitch = rng_f64(r, 1.5, 1.6) if rng_below(r, 8) == 0 else rng_f64(r, -0.2, 1.5)
	}
	if rng_below(r, 4) == 0 {
		pose.roll = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 4) == 0 {
		pose.fov = rng_f64(r, 0.1, 2.0)
	}
	return params
}

// Hills over the world square, `height` meters high at most, drawn south of
// `edge`; the finer data that the eye clears is 25 m higher and lacks where
// the hills are lowest.
Hills :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	height:    f64,
	waves:     f64,
	edge:      f64,
}

@(rodata)
hills_vtable := Elevation_VTable {
	at           = hills_at,
	min_at       = hills_min_at,
	surface_at   = hills_surface_at,
	clearance_at = hills_clearance_at,
	range        = hills_range,
}

hills_hill :: proc(self: ^Hills, x, y: f64) -> f64 {
	across := x * self.waves
	down := y * self.waves
	return (1.0 - abs(2.0 * (across - math.floor(across)) - 1.0)) * (down - math.floor(down))
}

hills_at :: proc(elevation: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	self := container_of(elevation, Hills, "elevation")
	y := 0.5 - location.lat / 180.0
	if y > self.edge {
		return self.height * hills_hill(self, 0.5 + location.lon / 360.0, y), true
	}
	return 0, false
}

hills_min_at :: proc(elevation: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	height := hills_at(elevation, location) or_return
	return 0.5 * height - 50.0, true
}

hills_surface_at :: proc(elevation: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	self := container_of(elevation, Hills, "elevation")
	if world.y > self.edge {
		return self.height * hills_hill(self, world.x, world.y), true
	}
	return 0, false
}

hills_clearance_at :: proc(elevation: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	self := container_of(elevation, Hills, "elevation")
	hill := hills_hill(self, world.x, world.y)
	if world.y > self.edge && hill > 0.05 {
		return self.height * hill + 25.0, true
	}
	return 0, false
}

hills_range :: proc(elevation: ^Elevation) -> (low, high: f64, ok: bool) {
	return 0.0, container_of(elevation, Hills, "elevation").height, true
}

// The caller's to destroy.
random_terrain :: proc(r: ^Rng) -> Maybe(Terrain_Ground) {
	height := rng_f64(r, 0.0, 6000.0)
	waves := zoom_scale(rng_f64(r, 0.0, 12.0))
	edge := rng_f64(r, 0.0, 1.0) if rng_below(r, 3) == 0 else -1.0
	kind := rng_below(r, 6)
	clamped := rng_below(r, 4) != 0
	switch kind {
	case 0, 1:
		return nil
	case 2:
		return Terrain_Ground{elevation = nil, clamped = clamped}
	}
	hills := support.arc_create(Hills{height = height, waves = waves, edge = edge})
	hills.elevation = {
		owner  = &hills.arc,
		vtable = &hills_vtable,
	}
	return Terrain_Ground{elevation = &hills.elevation, clamped = clamped}
}

// The questions of the anchor file, as the oracle's `ASKED` names them.
Question :: enum {
	Curves,
	Frame,
	Clamp,
	Grabbed,
	Plane,
	Sees,
	Moving,
	Panning,
	Zoom_Anchor,
	Pivot_Anchor,
}

// Asks each question of a transform that holds one random view and ground.
// Takes ownership of `projection`.
ask :: proc(r: ^Rng, h: ^[Question]Hash, projection: View_Projection) {
	params := random_params(r, projection)
	limits := camera_limits_default()
	// The anchors read a transform's state and terrain alone.
	transform := Transform {
		state     = transform_state_from_parts(params, &limits),
		allocator = context.allocator,
	}
	defer transform_state_destroy(&transform.state)
	transform.terrain = random_terrain(r)
	defer if terrain, ok := &transform.terrain.?; ok {
		terrain_ground_destroy(terrain)
	}
	view := &transform.state.view
	size := view_size(view)

	x := rng_f64(r, -10.0, 10.0)
	y := rng_f64(r, -10.0, 10.0)
	z := rng_f64(r, -10.0, 10.0)
	hash_f64s(&h[.Curves], normalize_angle(x, y), saturate_reach(x, y, y + abs(z)), smoothstep(y, z, x))
	hash_f64s(&h[.Curves], anchor_reach_unit(view))

	from := random_pixel(r, size)
	to: Screen_Coordinate
	switch rng_below(r, 4) {
	case 0:
		to = from
	case 1:
		to = view_focal_point(view)
	case 2:
		to = {from.x + rng_f64(r, -30.0, 30.0), from.y + 2.0}
	case:
		to = random_pixel(r, size)
	}
	if rng_below(r, 20) == 0 {
		from = view_focal_point(view)
	}
	height: f64
	switch rng_below(r, 3) {
	case 0:
		height = 0.0
	case 1:
		height = view_center_altitude(view)
	case:
		height = rng_f64(r, -500.0, 9000.0)
	}

	frame := flat_camera_frame_from_view(view)
	u, v := flat_camera_frame_to_unrolled(&frame, &from)
	back := flat_camera_frame_to_screen(&frame, u, v)
	hash_f64s(&h[.Frame], u, v, back.x, back.y, frame.d, frame.sin_p, frame.cos_p)

	clamped := transform_clamp_anchor_height(&transform, height)
	hash_f64s(&h[.Clamp], clamped)
	hash_maybe(&h[.Grabbed], transform_grabbed_height(&transform, &from))
	hash_maybe(&h[.Plane], transform_anchor_plane(&transform, &from, &to))
	hash_f64s(&h[.Plane], transform_anchor_height(&transform, &from, &to))
	hash_bool(&h[.Sees], sees_plane(view, &from, height))
	hash_place(&h[.Moving], transform_center_moving_on_plane(&transform, &from, &to, clamped))
	hash_place(&h[.Panning], transform_center_panning_on_plane(&transform, &from, &to, clamped))
	point, plane_height, anchors := transform_conditioned_zoom_anchor(&transform, &from, height)
	hash_bool(&h[.Zoom_Anchor], anchors)
	if anchors {
		hash_f64s(&h[.Zoom_Anchor], point.x, point.y, plane_height)
	}
	changes_bearing := rng_below(r, 2) == 0
	changes_pitch := rng_below(r, 2) == 0
	pivot, pivots := transform_conditioned_flat_pivot_anchor(&transform, &from, height, changes_bearing, changes_pitch)
	hash_bool(&h[.Pivot_Anchor], pivots)
	if pivots {
		hash_f64s(&h[.Pivot_Anchor], pivot.x, pivot.y)
	}
}

expect_answers :: proc(
	t: ^testing.T,
	expected: [Question]Hash,
	count: int,
	seed: u64,
	make_projection: proc() -> View_Projection,
) {
	r := Rng(seed)
	h: [Question]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< count {
		defer free_all(context.temp_allocator)
		ask(&r, &h, make_projection())
	}
	for hash, question in h {
		testing.expectf(
			t,
			testkit.golden_hash(hash, expected[question]),
			"%v: got %#16x, not %#16x",
			question,
			hash,
			expected[question],
		)
	}
}

// The operations that are hashed apart, as the oracle numbers and prints them.
Operation :: enum {
	Start,
	Resize,
	Frame,
	Limits,
	Resolver,
	Terrain,
	Follow,
	Move,
	Drag,
	Ease,
	Advance,
	Free_Camera,
	Settings,
	Notches,
	Ask,
	Cancel,
	Clear,
}

// The drag in progress and the clock that holds the transform's.
Hand :: struct {
	cursor: Maybe(Screen_Coordinate),
	now:    i64, // In milliseconds past `base`.
	base:   time.Tick,
}

random_place :: proc(r: ^Rng, view: ^View) -> mln_style.Lat_Lng {
	if rng_below(r, 3) != 0 {
		near := view_center(view, .Unwrapped)
		lat := near.lat + rng_f64(r, -60.0, 60.0) / view_scale(view)
		lon := near.lon + rng_f64(r, -90.0, 90.0) / view_scale(view)
		return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
	}
	lat := rng_f64(r, -80.0, 80.0)
	lon := rng_f64(r, -400.0, 400.0)
	return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
}

random_limits :: proc(r: ^Rng) -> Camera_Limits {
	limits: Camera_Limits
	switch rng_below(r, 3) {
	case 0:
		limits = camera_limits_default()
	case 1:
		limits = camera_limits_fixed()
	case:
		limits = camera_limits_widest()
	}
	if rng_below(r, 3) == 0 {
		lat := rng_f64(r, -80.0, 70.0)
		lon := rng_f64(r, -200.0, 170.0)
		high := rng_f64(r, 1.0, 60.0)
		wide := rng_f64(r, 1.0, 200.0)
		sw := mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
		ne := mln_style.lat_lng_saturating(lat + high, lon + wide, .Unwrapped)
		limits.bounds = mln_style.lat_lng_bounds_hull(sw, ne)
	}
	switch rng_below(r, 6) {
	case 0:
		limits.constrain_mode = .None
	case 1:
		limits.constrain_mode = .Width_And_Height
	case 2:
		limits.constrain_mode = .Screen
	case:
		limits.constrain_mode = .Height_Only
	}
	if rng_below(r, 4) == 0 {
		limits.min_zoom = rng_f64(r, 0.0, 7.0)
		limits.max_zoom = limits.min_zoom + rng_f64(r, 0.0, 16.0)
	}
	switch rng_below(r, 6) {
	case 0:
		limits.bearing = Bearing_Limit_Locked {
			bearing = rng_f64(r, -180.0, 180.0),
		}
	case 1:
		limits.bearing = Bearing_Limit_Locked_Below {
			min_zoom = rng_f64(r, 0.0, 12.0),
			bearing  = 0.0,
		}
	case:
		limits.bearing = Bearing_Limit_Free{}
	}
	limits.globe_pan_mode = .Trackball if rng_below(r, 2) == 0 else .Turntable
	limits.elasticity = CAMERA_ELASTICITY_DEFAULT if rng_below(r, 3) == 0 else CAMERA_ELASTICITY_NONE
	return limits
}

// What a transform draws in, by the zoom: `kind` as the oracle's `transforms`
// counts them. The caller's to destroy.
make_resolver :: proc(kind: int, transition: f64) -> Projection_Resolver {
	resolver: Projection_Resolver
	switch kind {
	case 0:
		resolver = view_projection_mercator()
	case 1:
		resolver = view_projection_vertical_perspective()
	case 2:
		between, err := view_projection_between(
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
			transition,
		)
		assert(err == nil)
		resolver = between
	case:
		resolver = Projection_Resolver_By_Zoom(
			support.arc_closure_from_proc(proc(_: rawptr, zoom: f64, _: runtime.Allocator) -> View_Projection {
					return view_projection_vertical_perspective() if zoom < 5.0 else view_projection_mercator()
				}),
		)
	}
	return resolver
}

random_animation :: proc(r: ^Rng) -> Animation_Options {
	animation: Animation_Options
	if rng_below(r, 3) != 0 {
		animation.duration = time.Duration(rng_below(r, 1500)) * time.Millisecond
	}
	if rng_below(r, 3) == 0 {
		animation.transition_id = u64(rng_below(r, 4))
	}
	return animation
}

random_camera :: proc(r: ^Rng, view: ^View) -> Camera_Options {
	camera: Camera_Options
	if rng_below(r, 2) == 0 {
		camera.center = random_place(r, view)
	}
	if rng_below(r, 2) == 0 {
		if rng_below(r, 3) == 0 {
			camera.zoom = rng_f64(r, -1.0, 20.0)
		} else {
			camera.zoom = view_zoom(view) + rng_f64(r, -1.5, 1.5)
		}
	}
	if rng_below(r, 3) == 0 {
		camera.bearing = rng_f64(r, -200.0, 200.0)
	}
	if rng_below(r, 3) == 0 {
		camera.pitch = rng_f64(r, 0.0, 85.0)
	}
	if rng_below(r, 8) == 0 {
		camera.roll = rng_f64(r, -180.0, 180.0)
	}
	if rng_below(r, 8) == 0 {
		camera.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	if rng_below(r, 4) == 0 {
		camera.anchor = random_pixel(r, view_size(view))
	}
	return camera
}

// The grids of a setting; one in ten sets has a grid that isn't valid. The
// caller's to destroy.
random_notches :: proc(r: ^Rng) -> Camera_Notches {
	notches := Camera_Notches {
		zoom    = make([dynamic]Notch),
		bearing = make([dynamic]Notch),
		pitch   = make([dynamic]Notch),
	}
	if rng_below(r, 2) == 0 {
		append(&notches.zoom, Notch{spacing = 0.25, offset = 0.1, kind = 1})
		append(&notches.zoom, Notch{spacing = 1.0, offset = 0.0, kind = 2})
	}
	if rng_below(r, 2) == 0 {
		append(&notches.bearing, Notch{spacing = 15.0, offset = 0.0, kind = 3})
	}
	if rng_below(r, 2) == 0 {
		append(&notches.pitch, Notch{spacing = 5.0, offset = 0.0, kind = 4})
	}
	if rng_below(r, 10) == 0 {
		append(&notches.pitch, Notch{spacing = -1.0, offset = 0.0, kind = 5})
	}
	return notches
}

// One step of a drag: a delta that holds the cursor, sometimes with a pinch,
// and its phase.
drag :: proc(transform: ^Transform, r: ^Rng, h: ^Hash, hand: ^Hand) {
	delta: Camera_Delta
	cursor, began := hand.cursor.?
	if !began {
		cursor = random_pixel(r, view_size(&transform.state.view))
	}
	x := rng_f64(r, -40.0, 40.0)
	y := rng_f64(r, -40.0, 40.0)
	to := Screen_Coordinate{cursor.x + x, cursor.y + y}
	if rng_below(r, 6) != 0 {
		delta.offset = Screen_Coordinate{x, y}
	}
	if rng_below(r, 3) == 0 {
		delta.scale = rng_f64(r, 0.8, 1.25)
	}
	if rng_below(r, 3) == 0 {
		delta.bearing = rng_f64(r, -10.0, 10.0)
	}
	if rng_below(r, 3) == 0 {
		delta.pitch = rng_f64(r, -10.0, 10.0)
	}
	moves := delta.offset != nil || delta.scale != nil || delta.bearing != nil || delta.pitch != nil
	if moves && rng_below(r, 5) != 0 {
		delta.anchor = to
	}
	delta.discrete = rng_below(r, 8) == 0
	hand.cursor = to
	delta.phase = .Update if began else .Begin
	switch rng_below(r, 8) {
	case 0:
		hand.cursor = nil
		delta.phase = .End
		if rng_below(r, 2) == 0 {
			release := CAMERA_RELEASE_DEFAULT
			release.pan = {x * 30.0, y * 30.0}
			release.zoom = rng_f64(r, -3.0, 3.0)
			release.bearing = rng_f64(r, -90.0, 90.0)
			release.pitch = rng_f64(r, -60.0, 60.0)
			release.pan_anchor = to
			release.zoom_anchor = to
			release.inferred = rng_below(r, 2) == 0
			delta.release = release
		}
	case 1:
		hand.cursor = nil
		delta.phase = .Cancel
	}
	id, err := transform_apply_camera_delta(transform, &delta)
	hash_bool(h, err == .None)
	if err == .None {
		hash_u64(h, u64(id))
	}
}

step :: proc(transform: ^Transform, op: Operation, r: ^Rng, h: ^Hash, hand: ^Hand, fixed: Maybe(int)) {
	size := view_size(&transform.state.view)
	switch op {
	case .Start:
	case .Resize:
		width := u32(1 + rng_below(r, 2000))
		height := u32(1 + rng_below(r, 1500))
		resized := mln_style.Size{0, height} if rng_below(r, 20) == 0 else mln_style.Size{width, height}
		hash_bool(h, transform_resize(transform, resized) == nil)
	case .Frame:
		padding := random_insets(r)
		if rng_below(r, 20) == 0 {
			padding.top = -1.0
		}
		keep: Padding_Keep = .Center if rng_below(r, 2) == 0 else .Picture
		transform_set_frame(transform, &padding, keep, random_orientation(r))
	case .Limits:
		limits := random_limits(r)
		animation := random_animation(r)
		animated := (animation.duration.? or_else 0) != 0
		camera, moves, err := transform_limit_destination(transform, &limits, animated)
		hash_bool(h, err == nil)
		if err == nil {
			hash_bool(h, moves)
			if moves {
				hash_camera(h, camera)
				hash_u64(h, u64(transform_ease_to_limits(transform, &camera, &animation)))
			}
		}
	case .Resolver:
		kind := fixed.? or_else rng_below(r, 4)
		transition := rng_f64(r, 0.0, 1.0)
		transform_set_projection(transform, make_resolver(kind, transition))
	case .Terrain:
		transform_set_terrain(transform, random_terrain(r))
	case .Follow:
		hash_bool(h, transform_follow_terrain(transform))
	case .Move:
		x := rng_f64(r, -300.0, 300.0)
		y := rng_f64(r, -300.0, 300.0)
		offset := Screen_Coordinate{x, y}
		switch rng_below(r, 40) {
		case 0:
			offset.x = math.nan_f64()
		case 1:
			offset.y = math.INF_F64
		case 2:
			offset = {0.0, 0.0}
		}
		anchor: Maybe(Screen_Coordinate)
		if rng_below(r, 2) == 0 {
			anchor = random_pixel(r, size)
		}
		animation := random_animation(r)
		// The command counts when it fails, too.
		_, err := transform_move_by_with_anchor(transform, &offset, anchor, &animation)
		hash_u64(h, transform.next_command)
		hash_text(h, err.message if err != nil else "ok")
	case .Drag:
		drag(transform, r, h, hand)
	case .Ease:
		camera := random_camera(r, &transform.state.view)
		animation := random_animation(r)
		id: Camera_Command_Id
		switch rng_below(r, 3) {
		case 0:
			id = transform_jump_to(transform, &camera)
		case 1:
			id = transform_update_camera(transform, &{mode = .Ease, camera = camera, animation = animation})
		case:
			id = transform_update_camera(transform, &{mode = .Fly, camera = camera, animation = animation})
		}
		hash_u64(h, u64(id))
	case .Advance:
		hand.now += i64(rng_below(r, 700))
		now := time.tick_add(hand.base, time.Duration(hand.now) * time.Millisecond)
		transform_frame_clock_hold(&transform.frame_time, now)
		transform_update_transitions(transform, now)
	case .Free_Camera:
		options: Free_Camera_Options
		if rng_below(r, 2) == 0 {
			x := rng_f64(r, -0.5, 1.5)
			y := rng_f64(r, 0.0, 1.0)
			options.position = [3]f64{x, y, math.exp(rng_f64(r, -7.0, 0.0))}
		}
		if rng_below(r, 2) == 0 {
			x := rng_f64(r, -0.3, 0.3)
			y := rng_f64(r, -0.3, 0.3)
			z := rng_f64(r, -1.0, 1.0)
			w := rng_f64(r, -1.0, 1.0)
			options.orientation = glam.d_quat_from_xyzw(x, y, z, w)
		}
		transform_set_free_camera_options(transform, &options)
	case .Settings:
		transform_set_north_orientation(transform, random_orientation(r))
		transform_set_center_clamped_to_ground(transform, rng_below(r, 2) == 0)
		offset := random_insets(r)
		transform_set_frustum_offset(transform, &offset)
		oblique := rng_below(r, 10) == 0
		transform_set_camera_projection(transform, OBLIQUE if oblique else Camera_Projection_Perspective{})
		detents := CAMERA_DETENTS_DEFAULT
		switch rng_below(r, 4) {
		case 0:
			detents = {DETENT_ZOOM, DETENT_BEARING, DETENT_PITCH}
		case 1:
			detents = {DETENT_ZOOM, DETENT_BEARING, DETENT_PITCH}
			detents.zoom.spacing = -1.0
		}
		hash_bool(h, transform_set_detents(transform, detents) == nil)
		hash_f64s(h, transform.detents.zoom.spacing)
		momentum := CAMERA_MOMENTUM_DEFAULT
		if rng_below(r, 4) == 0 {
			momentum.zoom = nil
		}
		hash_bool(h, transform_set_momentum(transform, &momentum) == nil)
		hash_bool(h, transform.momentum.zoom != nil)
	case .Notches:
		hash_bool(h, transform_set_notches(transform, random_notches(r)) == nil)
		hash_u64(h, u64(len(transform.notches.zoom)))
		hash_u64(h, u64(len(transform.notches.pitch)))
		values := transform_axis_values(transform)
		hash_f64s(h, ..values[:])
	case .Ask:
		zoom := rng_f64(r, 0.0, 20.0)
		at_zoom := transform_at_zoom(transform, zoom)
		defer transform_state_destroy(&at_zoom)
		hash_state(h, &at_zoom)
		query := transform_for_query(transform)
		defer transform_destroy(&query)
		hash_state(h, &query.state)
		hash_camera(h, transform_camera_options(transform))
		point := random_pixel(r, size)
		height := rng_f64(r, -300.0, 4000.0)
		hash_place(h, transform_screen_coordinate_to_lat_lng(transform, &point, .Wrapped))
		hash_place(h, transform_screen_coordinate_to_lat_lng_at(transform, &point, height, .Unwrapped))
		location := random_place(r, &transform.state.view)
		shown := transform_lat_lng_to_screen_coordinate(transform, &location)
		hash_f64s(h, shown.x, shown.y)
		hash_bool(h, transform_is_globe_trackball(transform))
		hash_maybe(h, transform_latch_bearing_lock(transform))
		hash_bool(h, transform_globe_on_screen(transform))
		hash_bool(h, transform_clamped(transform))
		hash_bool(h, transform_gesture_holds_altitude(transform))
	case .Cancel:
		if rng_below(r, 2) == 0 {
			transform_cancel_transitions(transform)
		} else {
			hash_bool(h, transform_cancel_transitions_with_id(transform, u64(rng_below(r, 4))))
		}
	case .Clear:
		if rng_below(r, 2) == 0 {
			hash_bool(h, transform_stand_on_ground(transform))
		}
		transform_keep_clear_of_ground(transform)
		transform_update_bearing_lock(transform)
		transform_sync_motion_state(transform)
	}
}

STEPS :: 24

// The oracle's `transforms`: `fixed` is the kind of resolver that every
// transform has, nil for one drawn each time.
expect_transforms :: proc(t: ^testing.T, expected: [Operation]Hash, count: int, fixed: Maybe(int), seed: u64) {
	r := Rng(seed)
	h: [Operation]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< count {
		defer free_all(context.temp_allocator)
		transform := transform_make(.Screen if rng_below(&r, 4) == 0 else .Height_Only)
		defer transform_destroy(&transform)
		hand := Hand {
			base = mln_style.clock_now(nil),
		}
		transform_frame_clock_hold(&transform.frame_time, hand.base)
		hash_transform(&h[.Start], &transform)
		for op in ([6]Operation{.Resize, .Frame, .Resolver, .Terrain, .Limits, .Ease}) {
			step(&transform, op, &r, &h[op], &hand, fixed)
			hash_transform(&h[op], &transform)
		}
		for _ in 0 ..< STEPS {
			drawn := rng_below(&r, 24)
			op: Operation
			switch drawn {
			case 0 ..< 16:
				op = Operation(1 + drawn)
			case 16, 17:
				op = .Move
			case 18 ..< 21:
				op = .Drag
			case 21:
				op = .Follow
			case:
				op = .Advance
			}
			step(&transform, op, &r, &h[op], &hand, fixed)
			hash_transform(&h[op], &transform)
		}
	}
	for hash, op in h {
		testing.expectf(t, testkit.golden_hash(hash, expected[op]), "%v: got %#16x, not %#16x", op, hash, expected[op])
	}
}

@(test)
port__camera_transform__anchors_of_mercator_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Question]Hash {
		.Curves       = 0x0524b6477943b740,
		.Frame        = 0x02d5ac7cfbe16012,
		.Clamp        = 0xf025303f1948edad,
		.Grabbed      = 0x5a4ef84cc6f65eb2,
		.Plane        = 0x856912ad6bfbba20,
		.Sees         = 0x702bb5b387c21f05,
		.Moving       = 0xad632bb0542d9936,
		.Panning      = 0xc90beae30ab9c17b,
		.Zoom_Anchor  = 0x1df0f7f41ab6abbb,
		.Pivot_Anchor = 0x4fec109da128dc13,
	}
	expect_answers(
		t,
		expected,
		20_000,
		0x1234_5678_9abc_def1,
		proc() -> View_Projection {return view_projection_mercator()},
	)
}

@(test)
port__camera_transform__anchors_of_globe_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Question]Hash {
		.Curves       = 0xc53ddb5493ebec5f,
		.Frame        = 0x5ac6bccdb04cefbb,
		.Clamp        = 0x81560dc106764cf0,
		.Grabbed      = 0x56b959d19d897356,
		.Plane        = 0x1e1786ad3b9eecc4,
		.Sees         = 0xcb270e55af459265,
		.Moving       = 0x5dc232f26d0e92c9,
		.Panning      = 0x5dc232f26d0e92c9,
		.Zoom_Anchor  = 0x5659054e1b2d05a6,
		.Pivot_Anchor = 0x121f304246054343,
	}
	expect_answers(
		t,
		expected,
		4_000,
		0x2234_5678_9abc_def1,
		proc() -> View_Projection {return view_projection_vertical_perspective()},
	)
}

@(test)
port__camera_transform__anchors_of_identity_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Question]Hash {
		.Curves       = 0xe335d372207aad9a,
		.Frame        = 0x429c95df34cefd95,
		.Clamp        = 0x38897463a27cf701,
		.Grabbed      = 0x74ad99f65cb74116,
		.Plane        = 0xe5be6ff6f44d3120,
		.Sees         = 0x968dbcff4d99eb84,
		.Moving       = 0xc507626024c4b88f,
		.Panning      = 0x827c4f4077e1f2e3,
		.Zoom_Anchor  = 0x7288dfb9dde96f4e,
		.Pivot_Anchor = 0xd0f0be7d142a3e53,
	}
	expect_answers(t, expected, 4_000, 0x3234_5678_9abc_def1, identity_projection)
}

identity_projection :: proc() -> View_Projection {
	return view_projection_single(mln_style.map_projection_identity())
}

@(test)
port__camera_transform__flat_transforms_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start       = 0x0a3490e3678e82e5,
		.Resize      = 0xe1569372f47530cc,
		.Frame       = 0x1311e5f9bc98061b,
		.Limits      = 0xbad4dd54c21cf263,
		.Resolver    = 0x62a0deb93478ee03,
		.Terrain     = 0x4ebb1e33974c9afb,
		.Follow      = 0xa9f47b3e5ef23dd4,
		.Move        = 0x388bf4cebcd4572f,
		.Drag        = 0x07175dac3eea1560,
		.Ease        = 0xe5ab9840c7aa4ca5,
		.Advance     = 0xcaaf0bd06fdf1c24,
		.Free_Camera = 0x08397df023ca94d9,
		.Settings    = 0x274a65b95ddbe389,
		.Notches     = 0xb9f618ad19218610,
		.Ask         = 0xa08447605948378d,
		.Cancel      = 0x324cba4c141d9654,
		.Clear       = 0x7167d892cd60c1c9,
	}
	expect_transforms(t, expected, 4_000, 0, 0x4234_5678_9abc_def1)
}

@(test)
port__camera_transform__round_transforms_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start       = 0x0a3490e3678e82e5,
		.Resize      = 0x2249afdc9cecb926,
		.Frame       = 0xcf8e5eb84e719854,
		.Limits      = 0xf496c04fbecbd442,
		.Resolver    = 0x5de940a369ea8d93,
		.Terrain     = 0x614f656250b00d79,
		.Follow      = 0x8e0b75e8959422a5,
		.Move        = 0xbd1e2972a4a25004,
		.Drag        = 0x031abc0ff9dc689d,
		.Ease        = 0x89540035bf2c629a,
		.Advance     = 0x66d79cc192678a48,
		.Free_Camera = 0x79326d021ad5a6ed,
		.Settings    = 0xbf97b15f0245c4ca,
		.Notches     = 0x44c4b1ab65d5671f,
		.Ask         = 0x0a5641e5b6884467,
		.Cancel      = 0x4f93f404aa8e2dd4,
		.Clear       = 0x47a5319f25f91e26,
	}
	expect_transforms(t, expected, 4_000, 1, 0x5234_5678_9abc_def1)
}

@(test)
port__camera_transform__mixed_transforms_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start       = 0xe51883466dd0e085,
		.Resize      = 0xebd23b0392990d1e,
		.Frame       = 0xda169922fc420bfb,
		.Limits      = 0x6e2d71382fdf79b3,
		.Resolver    = 0x321b16fae1d56b07,
		.Terrain     = 0x734e3b76699b7223,
		.Follow      = 0x6fdca12151094f13,
		.Move        = 0xd55557ee4e15c528,
		.Drag        = 0xafdb5099e96865fe,
		.Ease        = 0x51b76d4692cdcfc7,
		.Advance     = 0x33e21849cfc04094,
		.Free_Camera = 0xeb5e7de05db115dd,
		.Settings    = 0x163434f931cdb946,
		.Notches     = 0xbf4e21bac841a739,
		.Ask         = 0xdcb9c6e56d8de5e5,
		.Cancel      = 0x7738162e449dca30,
		.Clear       = 0xfdb3062ebe75c827,
	}
	expect_transforms(t, expected, 6_000, nil, 0x6234_5678_9abc_def1)
}
