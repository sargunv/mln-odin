package mln_style

import "core:strings"
import "core:time"
import "mln:support"
@(require) import mln_wire "mln:wire"

// A transition's timing: the style's default transition, as its root
// `transition` sets it, or a property's own, as a layer's `*-transition`
// sets it. The style's default fills in what a property's own leaves unset.
// derive(Wire)
Property_Transition :: struct {
	duration: Maybe(time.Duration) `wire:"with=mln_wire.maybe"`,
	delay:    Maybe(time.Duration) `wire:"with=mln_wire.maybe"`,
}

// Writes `PropertyTransition { duration: Some(1s), delay: None }`.
@(private)
property_transition_debug_format :: proc(b: ^strings.Builder, self: ^Property_Transition) {
	strings.write_string(b, "PropertyTransition { duration: ")
	support.write_rust_debug_maybe(b, self.duration, support.write_rust_debug_duration)
	strings.write_string(b, ", delay: ")
	support.write_rust_debug_maybe(b, self.delay, support.write_rust_debug_duration)
	strings.write_string(b, " }")
}

// This transition, with `defaults` for what it leaves unset.
@(private)
@(require_results)
property_transition_merged :: proc(self: ^Property_Transition, defaults: ^Property_Transition) -> Property_Transition {
	return Property_Transition {
		duration = self.duration if self.duration != nil else defaults.duration,
		delay = self.delay if self.delay != nil else defaults.delay,
	}
}

@(private)
@(require_results)
property_transition_is_defined :: proc(self: ^Property_Transition) -> bool {
	return self.duration != nil || self.delay != nil
}

// The transition as style JSON: an object of the whole milliseconds that it
// sets. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private)
@(require_results)
property_transition_serialize :: proc(self: ^Property_Transition, allocator := context.allocator) -> Feature_Value {
	result := value_object_make(allocator)
	// Whole milliseconds, as integers.
	millis :: proc(duration: time.Duration) -> Feature_Value {
		return i64(duration / time.Millisecond)
	}
	if duration, ok := self.duration.?; ok {
		sorted_map_insert(&result, strings.clone("duration", allocator), millis(duration))
	}
	if delay, ok := self.delay.?; ok {
		sorted_map_insert(&result, strings.clone("delay", allocator), millis(delay))
	}
	return feature_value_from_object(result, allocator)
}

// How the style's transitions run, as the host sets it. A style can't set
// these: its edits keep them, and the map that shows a style keeps them for
// the next style that loads.
Host_Transition_Settings :: struct {
	// The curve that eases the property transitions;
	// `DEFAULT_STYLE_TRANSITION_EASE` when nil.
	easing:                Maybe(Cubic_Bezier_Interpolator),
	// Whether symbols fade in and out as their placements change.
	placement_transitions: bool,
}

// The default easing, with placement transitions.
HOST_TRANSITION_SETTINGS_DEFAULT :: Host_Transition_Settings {
	placement_transitions = true,
}

// A change of the style's global state, across which the values that read it
// transition from what they showed before.
//
// Free one with `global_state_change_destroy`.
Global_State_Change :: struct {
	// The state before the change, which transitions already running keep reading.
	prior_state:  ^Shared_Global_State_Map, // Strong.
	// The keys whose values differ between the prior and the current state.
	changed_keys: ^Shared_Sorted_Set(string), // Strong.
	// Whether the global state is all that changed, so only the values that
	// read a changed key start a new transition.
	state_only:   bool,
}

// The copy has its own references to the state and the keys.
@(require_results)
global_state_change_clone :: proc(self: ^Global_State_Change) -> Global_State_Change {
	return Global_State_Change {
		prior_state = support.arc_clone(self.prior_state),
		changed_keys = support.arc_clone(self.changed_keys),
		state_only = self.state_only,
	}
}

// Releases the state and the keys.
global_state_change_destroy :: proc(self: ^Global_State_Change) {
	support.arc_release(self.prior_state)
	support.arc_release(self.changed_keys)
	self^ = {}
}

// How the values that change start their transitions. Free one with
// `transition_parameters_destroy`.
Transition_Parameters :: struct {
	// When the transitions start; nil starts them ended.
	now:                 Maybe(time.Tick),
	transition:          Property_Transition,
	// The host's `easing` (`Host_Transition_Settings`).
	easing:              Maybe(Cubic_Bezier_Interpolator),
	// Set when the global state changed since the last transition.
	global_state_change: Maybe(Global_State_Change), // Owned.
}

// The copy has its own references to the global-state change's state and keys.
@(require_results)
transition_parameters_clone :: proc(self: ^Transition_Parameters) -> Transition_Parameters {
	parameters := self^
	if change, ok := &self.global_state_change.?; ok {
		parameters.global_state_change = global_state_change_clone(change)
	}
	return parameters
}

transition_parameters_destroy :: proc(self: ^Transition_Parameters) {
	if change, ok := &self.global_state_change.?; ok {
		global_state_change_destroy(change)
	}
	self^ = {}
}

// `number` milliseconds, truncated to whole milliseconds; a negative
// number, below the style spec's minimum of 0, gives zero, as does NaN.
@(private = "file")
whole_milliseconds :: proc(number: f32) -> time.Duration {
	millis := support.saturating_cast(u64, number)
	// Past `time.Duration`'s 292 years, the longest one.
	if millis > u64(max(time.Duration) / time.Millisecond) {
		return max(time.Duration)
	}
	return time.Duration(millis) * time.Millisecond
}

// Converts an object of an optional `duration` and `delay`, in milliseconds;
// for anything else `ok` is false, with why in `error`.
// impl(Converter)
property_transition_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	Property_Transition {
	if !convertible_is_object(value) {
		convertible_error_set(error, "transition must be an object")
		return
	}

	if duration, has_duration := convertible_object_member(value, "duration"); has_duration {
		number, is_number := convertible_to_number(&duration)
		if !is_number {
			convertible_error_set(error, "duration must be a number")
			return {}, false
		}
		result.duration = whole_milliseconds(number)
	}

	if delay, has_delay := convertible_object_member(value, "delay"); has_delay {
		number, is_number := convertible_to_number(&delay)
		if !is_number {
			convertible_error_set(error, "delay must be a number")
			return {}, false
		}
		result.delay = whole_milliseconds(number)
	}

	return result, true
}
