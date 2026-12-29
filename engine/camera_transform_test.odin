#+test
package mln_engine

import "core:fmt"
import "core:math"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// The transform's contracts, by what they move: its limits, its
// conversions, the free camera, commands, momentum, gesture deltas, the
// globe and registered projections.
//
// The transform reports each command's end as an event, which the tests find
// by the command's transition id (`End_Log`) right after the call that ended
// it. Commands start at the time that `start_clock` holds the transform's
// clock at, so a test steps them from a start it knows.
//
// The tests are in the `camera_transform_tests_*.odin` files, which share this
// file's helpers. A transform that a helper returns is freed with
// `transform_destroy`.

@(private, require_results)
new_transform :: proc() -> Transform {
	return transform_make(.Height_Only)
}

// A transform of `width` by `height` pixels.
@(private, require_results)
sized :: proc(width, height: u32) -> Transform {
	transform := new_transform()
	err := transform_resize(&transform, {width, height})
	fmt.assertf(err == nil, "%v by %v is no size", width, height)
	return transform
}

// A transform of `width` by `height` pixels with fixed pitch and free bearing
// limits, for tests of orthogonal mechanics at low zoom.
@(private, require_results)
fixed_sized :: proc(width, height: u32) -> Transform {
	transform := sized(width, height)
	err := transform_set_limits(&transform, camera_limits_fixed())
	fmt.assertf(err == nil, "the fixed limits don't fit")
	return transform
}

@(private, require_results)
ll :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lon)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lon)
	return location
}

@(private, require_results)
sc :: proc(x, y: f64) -> Screen_Coordinate {
	return {x, y}
}

@(private, require_results)
insets :: proc(top, left, bottom, right: f64) -> Edge_Insets {
	return {top = top, left = left, bottom = bottom, right = right}
}

@(private, require_results)
center :: proc(transform: ^Transform) -> mln_style.Lat_Lng {
	return view_center(&transform.state.view, .Wrapped)
}

@(private, require_results)
unwrapped_center :: proc(transform: ^Transform) -> mln_style.Lat_Lng {
	return view_center(&transform.state.view, .Unwrapped)
}

@(private, require_results)
bearing_degrees :: proc(transform: ^Transform) -> f64 {
	return mln_style.rad2deg(view_bearing_rad(&transform.state.view))
}

@(private, require_results)
pitch_degrees :: proc(transform: ^Transform) -> f64 {
	return mln_style.rad2deg(view_pitch(&transform.state.view))
}

// Changes the transform's limits by `change`, which is called once. nil is success; the error lives in temp memory.
@(private)
limit :: proc {
	limit_plain,
	limit_data,
}

@(private, require_results)
limit_plain :: proc(transform: ^Transform, change: proc(limits: ^Camera_Limits)) -> mln_style.Error {
	return limit_data(
		transform,
		proc(limits: ^Camera_Limits, change: proc(limits: ^Camera_Limits)) {change(limits)},
		change,
	)
}

@(private, require_results)
limit_data :: proc(transform: ^Transform, change: proc(limits: ^Camera_Limits, data: $D), data: D) -> mln_style.Error {
	limits := transform.state.limits
	change(&limits, data)
	return transform_set_limits(transform, limits)
}

// Starts the commands made after it at the returned time, at which it
// holds the transform's clock.
@(private)
start_clock :: proc(transform: ^Transform) -> time.Tick {
	clock := transform_frame_clock(transform)
	defer transform_frame_clock_destroy(&clock)
	return hold_clock(&clock)
}

// Steps the commands started at `start` to `k` seconds in.
@(private)
run_to :: proc(transform: ^Transform, start: time.Tick, k: f64) {
	elapsed := time.Duration(support.saturating_cast(u64, k * 1000.0)) * time.Millisecond
	transform_update_transitions(transform, time.tick_add(start, elapsed))
}

// Steps the commands started at `start` past the end of any of them.
@(private)
run_to_end :: proc(transform: ^Transform, start: time.Tick) {
	transform_update_transitions(transform, time.tick_add(start, 24 * time.Hour))
}

// One second with a linear easing, so a frame at half time is the frame at
// k = 0.5.
@(private, require_results)
linear_second :: proc() -> Animation_Options {
	return {duration = 1000 * time.Millisecond, easing = mln_style.unit_bezier_make(0.0, 0.0, 1.0, 1.0)}
}

// An 800 by 600 globe at `center`.
@(private, require_results)
globe :: proc(center: mln_style.Lat_Lng, zoom, bearing, pitch: f64) -> Transform {
	return globe_of(800, 600, center, zoom, bearing, pitch)
}

// A 512 by 512 globe at `center`, looking straight down.
@(private, require_results)
square_globe :: proc(center: mln_style.Lat_Lng, zoom: f64) -> Transform {
	return globe_of(512, 512, center, zoom, 0.0, 0.0)
}

@(private, require_results)
globe_of :: proc(width, height: u32, center: mln_style.Lat_Lng, zoom, bearing, pitch: f64) -> Transform {
	transform := fixed_sized(width, height)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	transform_jump_to(&transform, &Camera_Options{center = center, zoom = zoom, bearing = bearing, pitch = pitch})
	return transform
}

// Finds the ends of the commands with one transition id among what the
// transform reported.
@(private)
End_Log :: struct {
	transition_id: u64,
	// The ends that `end_log_take_finish` has seen.
	seen:          int,
}

// The next transition id that `end_log_install` gives.
@(private = "file")
end_log_next_id: u64 = 1 << 32 // atomic

// Gives `options` a transition id of its own, unless it has one,
// whose commands' ends the log finds.
@(private, require_results)
end_log_install :: proc(options: ^Animation_Options) -> End_Log {
	transition_id, has_id := options.transition_id.?
	if !has_id {
		transition_id = sync.atomic_add_explicit(&end_log_next_id, 1, .Relaxed)
		options.transition_id = transition_id
	}
	return {transition_id = transition_id, seen = 0}
}

// The ends of the log's commands, oldest first, from `allocator`.
@(private, require_results)
end_log_ends :: proc(self: ^End_Log, transform: ^Transform, allocator := context.temp_allocator) -> []Transition_End {
	ends := make([dynamic]Transition_End, allocator)
	for event in transform.events {
		end := event.(Command_End) or_continue
		if end.transition_id == self.transition_id {
			append(&ends, end.end)
		}
	}
	return ends[:]
}

// How many of the log's commands ended.
@(private, require_results)
end_log_count :: proc(self: ^End_Log, transform: ^Transform) -> int {
	return len(end_log_ends(self, transform))
}

// How the log's one command ended, if it has.
@(private, require_results)
end_log_get :: proc(self: ^End_Log, transform: ^Transform) -> (end: Transition_End, ok: bool) {
	ends := end_log_ends(self, transform)
	fmt.assertf(len(ends) <= 1, "a command ends once")
	if len(ends) == 0 {
		return {}, false
	}
	return ends[0], true
}

// Whether a command of the log ended since the last call.
@(private)
end_log_take_finish :: proc(self: ^End_Log, transform: ^Transform) -> bool {
	count := end_log_count(self, transform)
	seen := self.seen
	self.seen = count
	return count > seen
}

// Animation options, and the log of how their command ended.
@(private, require_results)
record_end :: proc() -> (animation: Animation_Options, ended: End_Log) {
	ended = end_log_install(&animation)
	return animation, ended
}

@(private, require_results)
outcome :: proc(transform: ^Transform, ended: ^End_Log) -> Maybe(Transition_Outcome) {
	end, ok := end_log_get(ended, transform)
	return end.outcome if ok else nil
}

// A transform 1000 px square at zoom 8 over null island.
@(private, require_results)
zoom_8 :: proc() -> Transform {
	transform := sized(1000, 1000)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 8.0})
	return transform
}

@(private, require_results)
change :: proc(mode: Camera_Change_Mode, source: Camera_Change_Source) -> Camera_Change {
	return {mode = mode, source = source, parts = {}}
}

@(private, require_results)
moving :: proc(mode: Camera_Change_Mode, source: Camera_Change_Source, parts: Camera_Parts) -> Camera_Change {
	return {mode = mode, source = source, parts = parts}
}

@(private, require_results)
with_motion :: proc(change: Camera_Change, gesture_in_progress, transition_in_progress: bool) -> Camera_Change {
	change := change
	change.gesture_in_progress = gesture_in_progress
	change.transition_in_progress = transition_in_progress
	return change
}

@(private)
PAN :: Camera_Parts {
	pan     = true,
	zoom    = false,
	bearing = false,
	pitch   = false,
}

// A kind of event, 'w' or 'd', and its change.
@(private)
Take_Changes_Result :: struct {
	kind:   rune,
	change: Camera_Change,
}

// Takes the will-change ('w') and did-change ('d') events that the
// transform reported, with their changes, and leaves the others. The list is
// from `allocator`.
@(private)
take_changes :: proc(transform: ^Transform, allocator := context.temp_allocator) -> []Take_Changes_Result {
	changes := make([dynamic]Take_Changes_Result, allocator)
	kept := 0
	for event in transform.events {
		#partial switch change in event {
		case Transform_Event_Camera_Will_Change:
			append(&changes, Take_Changes_Result{'w', Camera_Change(change)})
		case Transform_Event_Camera_Did_Change:
			append(&changes, Take_Changes_Result{'d', Camera_Change(change)})
		case:
			transform.events[kept] = event
			kept += 1
		}
	}
	resize(&transform.events, kept)
	return changes[:]
}

// The friction decay rate per second for a half-life.
@(private, require_results)
friction_rate :: proc(half_life: time.Duration) -> f64 {
	return math.LN2 / time.duration_seconds(half_life)
}

@(private, require_results)
friction :: proc(half_life: time.Duration, stop_speed: f64) -> Momentum_Decay {
	decay := MOMENTUM_DECAY_DEFAULT
	decay.model = Momentum_Decay_Model_Friction {
		half_life  = half_life,
		stop_speed = stop_speed,
	}
	return decay
}

// A curve at an even speed, `reference_speed` units per second for
// `duration` at that speed, whatever the release.
@(private, require_results)
even :: proc(reference_speed: f64, duration: time.Duration) -> Momentum_Decay {
	easing := Momentum_Easing {
		x1 = f64(1.0) / f64(3.0),
		y1 = f64(1.0) / f64(3.0),
		x2 = f64(2.0) / f64(3.0),
		y2 = f64(2.0) / f64(3.0),
	}
	decay := MOMENTUM_DECAY_DEFAULT
	decay.model = Momentum_Decay_Model_Curve {
		reference_speed = reference_speed,
		duration        = duration,
		exponent        = 0.0,
		easing          = easing,
	}
	return decay
}

// A glide from `velocity` that slows by `friction`.
@(private, require_results)
tests_glide :: proc(velocity: $T, decay: Momentum_Decay) -> Momentum_Glide(T) {
	return {velocity = velocity, decay = decay}
}

// A glide from `velocity` with the default friction rather than a part's
// own.
@(private, require_results)
plain :: proc(velocity: $T) -> Momentum_Glide(T) {
	return tests_glide(velocity, MOMENTUM_DECAY_DEFAULT)
}

// A momentum that only pans, from `velocity` by `decay`.
@(private, require_results)
panning :: proc(velocity: Screen_Coordinate, decay: Momentum_Decay) -> Momentum_Plan {
	return {pan = tests_glide(velocity, decay)}
}
