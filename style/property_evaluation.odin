package mln_style

import "core:math"
import "core:time"
import "mln:support"

// What evaluating a property reads of the frame: the zoom, the time, the
// global state and the `Zoom_History` behind cross-fades.

// derive(Wire)
Crossfade_Parameters :: struct {
	from_scale: f32,
	to_scale:   f32,
	t:          f32,
}

// Free one with `property_evaluation_parameters_destroy`.
Property_Evaluation_Parameters :: struct {
	z:                          f64,
	// The time to evaluate transitions at; nil evaluates them as ended.
	now:                        Maybe(time.Tick),
	zoom_history:               Zoom_History,
	default_fade_duration:      time.Duration,

	// The style's current global state, used to evaluate `global-state` expressions.
	global_state:               ^Shared_Global_State_Map, // Strong. nil: none.

	// The global-state properties that changed since the last evaluation;
	// nil means the changed keys are unknown (treat all as changed).
	changed_global_state_keys:  ^Shared_Sorted_Set(string), // Strong. nil: none.

	// Camera and viewport state for expressions with `Dependency.Camera`.
	camera:                     Maybe(Camera_Context),

	// Canonical tile ID when evaluating tile-scoped layout properties.
	canonical:                  Maybe(Canonical_Tile_ID),

	// Host-dependent expression function names invalidated since the last
	// evaluation; nil means all host functions were invalidated.
	invalidated_host_functions: ^Shared_Sorted_Set(string), // Strong. nil: none.
	zoom_changed:               bool,
	camera_changed:             bool,
	host_changed:               bool,
	layer_changed:              bool,
	has_crossfade:              bool,
	global_state_changed:       bool,
}

property_evaluation_parameters_destroy :: proc(self: ^Property_Evaluation_Parameters) {
	support.arc_release(self.global_state)
	support.arc_release(self.changed_global_state_keys)
	support.arc_release(self.invalidated_host_functions)
	self^ = {}
}

@(require_results)
property_evaluation_parameters_make :: proc(z: f64) -> Property_Evaluation_Parameters {
	return {
		z = z,
		zoom_history = ZOOM_HISTORY_DEFAULT,
		zoom_changed = true,
		camera_changed = true,
		has_crossfade = true,
	}
}

@(require_results)
property_evaluation_parameters_with_zoom_history :: proc(
	zoom_history: Zoom_History,
	now: Maybe(time.Tick),
	default_fade_duration: time.Duration,
) -> Property_Evaluation_Parameters {
	parameters := property_evaluation_parameters_make(zoom_history.last_zoom)
	parameters.now = now
	parameters.zoom_history = zoom_history
	parameters.default_fade_duration = default_fade_duration
	return parameters
}

@(require_results)
property_evaluation_parameters_crossfade_parameters :: proc(
	self: ^Property_Evaluation_Parameters,
) -> Crossfade_Parameters {
	fraction := f32(self.z - math.floor(self.z))
	// The share of the fade since the zoom last crossed an integer.
	t: f32 = 1.0
	now, has_now := self.now.?
	last, has_last := self.zoom_history.last_integer_zoom_time.?
	if self.default_fade_duration != 0 && has_now && has_last {
		t = support.min_num(
			div_duration_f32(saturating_duration_since(now, last), self.default_fade_duration),
			f32(1.0),
		)
	}

	if self.z > self.zoom_history.last_integer_zoom {
		return {from_scale = 2.0, to_scale = 1.0, t = fraction + (1.0 - fraction) * t}
	}
	return {from_scale = 0.5, to_scale = 1.0, t = 1.0 - (1.0 - t) * fraction}
}

// How long `now` is after `earlier`, zero when it is before.
@(private = "file")
saturating_duration_since :: proc(now, earlier: time.Tick) -> time.Duration {
	return max(time.tick_diff(earlier, now), 0)
}

// `self / rhs`, each as `f32` nanoseconds with its seconds and its rest
// converted apart.
@(private = "file")
div_duration_f32 :: proc(self, rhs: time.Duration) -> f32 {
	nanos :: proc(d: time.Duration) -> f32 {
		return f32(d / time.Second) * f32(1_000_000_000) + f32(d % time.Second)
	}
	return nanos(self) / nanos(rhs)
}

// What `zoom_history_update` recorded of a map's zoom. Begins as
// `ZOOM_HISTORY_DEFAULT`.
Zoom_History :: struct {
	last_zoom:              f64,
	last_floor_zoom:        f64,
	last_integer_zoom:      f64,
	// When the zoom last crossed an integer; nil for long ago.
	last_integer_zoom_time: Maybe(time.Tick),
	first:                  bool,
}

// Zoom 0, with no zoom recorded yet.
ZOOM_HISTORY_DEFAULT :: Zoom_History {
	first = true,
}

// Whether what cross-fades still does at `now`, for a cross-fade of
// `duration` from when the zoom last crossed an integer.
@(require_results)
zoom_history_cross_fading :: proc(self: ^Zoom_History, now: Maybe(time.Tick), duration: time.Duration) -> bool {
	now_, has_now := now.?
	crossed, has_crossed := self.last_integer_zoom_time.?
	return has_now && has_crossed && saturating_duration_since(now_, crossed) < duration
}

// Records zoom `z` at `now`, or at no time in particular for nil.
zoom_history_update :: proc(self: ^Zoom_History, z: f64, now: Maybe(time.Tick)) -> bool {
	floor_z := math.floor(z)

	if self.first {
		self.first = false
		self.last_integer_zoom = floor_z
		self.last_integer_zoom_time = nil
		self.last_zoom = z
		self.last_floor_zoom = floor_z
		return true
	}

	if self.last_floor_zoom > floor_z {
		self.last_integer_zoom = floor_z + 1.0
		self.last_integer_zoom_time = now
	} else if self.last_floor_zoom < floor_z {
		self.last_integer_zoom = floor_z
		self.last_integer_zoom_time = now
	}

	if z != self.last_zoom {
		self.last_zoom = z
		self.last_floor_zoom = floor_z
		return true
	}

	return false
}
