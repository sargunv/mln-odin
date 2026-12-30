#+test
#+private file
package mln_style

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Parameters at the zoom 0, `elapsed` after the start, reading
// `global_state` (nil: none). Takes ownership of `global_state`; free the
// result with `property_evaluation_parameters_destroy`.
parameters :: proc(elapsed: time.Duration, global_state: ^Shared_Global_State_Map) -> Property_Evaluation_Parameters {
	zoom_history := ZOOM_HISTORY_DEFAULT
	_ = zoom_history_update(&zoom_history, 0.0, time.tick_add(start(), elapsed))
	params := property_evaluation_parameters_with_zoom_history(zoom_history, time.tick_add(start(), elapsed), 0)
	params.global_state = global_state
	return params
}

evaluate :: proc(property: ^Transitioning_Value(Property_Value(f32)), elapsed: time.Duration) -> f32 {
	params := parameters(elapsed, nil)
	defer property_evaluation_parameters_destroy(&params)
	evaluated := transitioning_value_evaluate(property, .Plain, &params, f32(0.0))
	defer evaluated_destroy(&evaluated)
	return evaluated_uniform(&evaluated)
}

ms :: proc(millis: u64) -> time.Duration {
	return time.Duration(millis) * time.Millisecond
}

// A constant set with `options` after a constant 0. Free it with
// `transitioning_value_destroy`.
from_zero_to_one :: proc(options: Property_Transition) -> Transitioning_Value(Property_Value(f32)) {
	options := options
	zero := transitioning_value_with_prior(
		Property_Value(f32)(f32(0.0)),
		Transitioning_Value(Property_Value(f32)){},
		&options,
		nil,
		start(),
	)
	return transitioning_value_with_prior(Property_Value(f32)(f32(1.0)), zero, &options, nil, start())
}

@(test)
property__set__tests__a_constant_transitions_after_its_delay_easing_in_and_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	unset: Transitioning_Value(Property_Value(f32))
	defer transitioning_value_destroy(&unset)
	testing.expect_value(t, evaluate(&unset, 0), 0.0)

	untransitioned_ := Property_Transition{}
	undelayed := Property_Transition {
		duration = ms(1000),
	}
	delayed := undelayed
	delayed.delay = ms(1000)
	Case :: struct {
		options: Property_Transition,
		elapsed: u64,
		value:   f32,
	}
	cases := [?]Case {
		{untransitioned_, 0, 1.0},
		{undelayed, 0, 0.0},
		{undelayed, 500, 0.5},
		{undelayed, 1500, 1.0},
		{delayed, 500, 0.0},
		{delayed, 612, 0.0},
		{delayed, 1500, 0.5},
		{delayed, 2500, 1.0},
	}
	for c in cases {
		property := from_zero_to_one(c.options)
		defer transitioning_value_destroy(&property)
		value := evaluate(&property, ms(c.elapsed))
		testing.expectf(t, value == c.value, "%v after %d ms: %v, expected %v", c.options, c.elapsed, value, c.value)
	}
}

// A value set in place of none, for a property whose default is no value,
// shows at once, after its delay, and its transition is over then: there
// was nothing to ease. A value set after it eases from it, before and
// after the first transition would have ended. Unsetting it shows none at
// once.
@(test)
property__set__tests__a_transition_from_or_to_no_value_has_nothing_to_ease :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Property_Transition {
		duration = ms(300),
	}
	at := proc(property: ^Transitioning_Value(Property_Value(f32)), elapsed: u64) -> f32 {
		params := parameters(ms(elapsed), nil)
		defer property_evaluation_parameters_destroy(&params)
		evaluated := transitioning_value_evaluate(property, .Plain, &params, NO_NUMBER)
		defer evaluated_destroy(&evaluated)
		return evaluated_uniform(&evaluated)
	}
	unset: Transitioning_Value(Property_Value(f32))
	ten := transitioning_value_with_prior(Property_Value(f32)(f32(10.0)), unset, &options, nil, start())
	defer transitioning_value_destroy(&ten)
	shown := transitioning_value_clone(&ten)
	defer transitioning_value_destroy(&shown)
	testing.expect_value(t, at(&shown, 150), 10.0)
	testing.expect(t, !transitioning_value_has_transition(&shown))

	delayed := options
	delayed.delay = ms(100)
	late := transitioning_value_with_prior(
		Property_Value(f32)(f32(10.0)),
		Transitioning_Value(Property_Value(f32)){},
		&delayed,
		nil,
		start(),
	)
	defer transitioning_value_destroy(&late)
	testing.expect_value(t, at(&late, 50), NO_NUMBER)
	testing.expect_value(t, at(&late, 100), 10.0)
	testing.expect(t, !transitioning_value_has_transition(&late))

	// Set again halfway through the first transition.
	twenty := transitioning_value_with_prior(
		Property_Value(f32)(f32(20.0)),
		transitioning_value_clone(&ten),
		&options,
		nil,
		time.tick_add(start(), ms(150)),
	)
	defer transitioning_value_destroy(&twenty)
	testing.expect_value(t, at(&twenty, 150), 10.0)
	testing.expect_value(t, at(&twenty, 300), 15.0)
	testing.expect_value(t, at(&twenty, 450), 20.0)

	unset_again := transitioning_value_with_prior(
		Property_Value(f32)(Property_Value_Undefined{}),
		ten,
		&options,
		nil,
		time.tick_add(start(), ms(300)),
	)
	ten = {} // moved
	defer transitioning_value_destroy(&unset_again)
	testing.expect_value(t, at(&unset_again, 450), NO_NUMBER)
	testing.expect(t, !transitioning_value_has_transition(&unset_again))
}

// A value set to what it already is starts no transition, whatever it
// reads, and one it is in runs on as it was.
@(test)
property__set__tests__a_value_set_to_what_it_already_is_transitions_no_further :: proc(t: ^testing.T) {
	testkit.begin(t)
	again := Transition_Parameters {
		now = time.tick_add(start(), ms(500)),
		transition = Property_Transition{duration = ms(1000)},
	}
	defer transition_parameters_destroy(&again)
	values := [?]Property_Value(f32) {
		Property_Value(f32)(f32(1.0)),
		parsed(f32, `["interpolate", ["linear"], ["zoom"], 0, 0, 10, 10]`),
	}
	for value in values {
		set := Transitionable_Value(Property_Value(f32)) {
			value = value,
		}
		defer transitionable_value_destroy(&set)
		params := untransitioned()
		defer transition_parameters_destroy(&params)
		property := transitionable_value_transition(&set, &params, Transitioning_Value(Property_Value(f32)){})
		property = transitionable_value_transition(&set, &again, property)
		defer transitioning_value_destroy(&property)
		testing.expectf(t, !transitioning_value_has_transition(&property), "%v", set)
	}

	property := from_zero_to_one(Property_Transition{duration = ms(1000)})
	defer transitioning_value_destroy(&property)
	testing.expect_value(t, evaluate(&property, ms(500)), 0.5)
	one := Transitionable_Value(Property_Value(f32)) {
		value = Property_Value(f32)(f32(1.0)),
	}
	defer transitionable_value_destroy(&one)
	property = transitionable_value_transition(&one, &again, property)
	testing.expect_value(t, evaluate(&property, ms(500)), 0.5)
	testing.expect_value(t, evaluate(&property, ms(1000)), 1.0)
	testing.expect(t, !transitioning_value_has_transition(&property))
}

// A transition from a value that reads the zoom eases wherever the zoom
// goes, though it starts where its two values are equal.
@(test)
property__set__tests__a_transition_between_values_equal_at_one_zoom_eases_at_another :: proc(t: ^testing.T) {
	testkit.begin(t)
	at := proc(property: ^Transitioning_Value(Property_Value(f32)), zoom: f64, elapsed: u64) -> f32 {
		now := time.tick_add(start(), ms(elapsed))
		zoom_history := ZOOM_HISTORY_DEFAULT
		_ = zoom_history_update(&zoom_history, zoom, now)
		params := property_evaluation_parameters_with_zoom_history(zoom_history, now, 0)
		defer property_evaluation_parameters_destroy(&params)
		evaluated := transitioning_value_evaluate(property, .Plain, &params, f32(0.0))
		defer evaluated_destroy(&evaluated)
		return evaluated_uniform(&evaluated)
	}
	by_zoom := parsed(f32, `["interpolate", ["linear"], ["zoom"], 0, 0, 10, 10]`)
	transition := Property_Transition {
		duration = ms(1000),
	}
	property := transitioning_value_with_prior(
		Property_Value(f32)(f32(0.0)),
		Transitioning_Value(Property_Value(f32)){value = by_zoom},
		&transition,
		nil,
		start(),
	)
	defer transitioning_value_destroy(&property)
	testing.expect_value(t, at(&property, 0.0, 0), 0.0)
	testing.expect_value(t, at(&property, 10.0, 500), 5.0)
}

// Evaluating past its end drops the transition.
@(test)
property__set__tests__a_transition_ends_at_its_duration :: proc(t: ^testing.T) {
	testkit.begin(t)
	property := from_zero_to_one(Property_Transition{duration = ms(1000)})
	defer transitioning_value_destroy(&property)
	testing.expect_value(t, evaluate(&property, ms(500)), 0.5)
	testing.expect(t, transitioning_value_has_transition(&property))
	testing.expect_value(t, evaluate(&property, ms(1000)), 1.0)
	testing.expect(t, !transitioning_value_has_transition(&property))
}

// A transition eases with the style's curve, or the default curve, which
// eases in.
@(test)
property__set__tests__a_transition_eases_with_the_styles_curve :: proc(t: ^testing.T) {
	testkit.begin(t)
	transition := Property_Transition {
		duration = ms(1000),
	}
	// (the host's easing, progress after 250 ms)
	Case :: struct {
		easing:   Maybe(Cubic_Bezier_Interpolator),
		expected: f32,
	}
	cases := [?]Case{{nil, 0.0708}, {cubic_bezier_interpolator_make(0.0, 0.0, 0.25, 1.0), 0.5481}}
	for c in cases {
		property := Transitionable_Value(Property_Value(f32)) {
			value = Property_Value(f32)(f32(1.0)),
		}
		defer transitionable_value_destroy(&property)
		prior := Transitioning_Value(Property_Value(f32)) {
			value = Property_Value(f32)(f32(0.0)),
		}
		params := Transition_Parameters {
			now        = start(),
			transition = transition,
		}
		params.easing = c.easing
		defer transition_parameters_destroy(&params)
		transitioning := transitionable_value_transition(&property, &params, prior)
		defer transitioning_value_destroy(&transitioning)
		progress := evaluate(&transitioning, ms(250))
		testing.expectf(t, abs(progress - c.expected) < 1e-3, "%v: %v", c.easing, progress)
	}
}

// During the delay a tile can prepare the rows while showing the old value.
@(test)
property__set__tests__a_transition_to_a_data_driven_value_honors_delay_and_duration :: proc(t: ^testing.T) {
	testkit.begin(t)
	transition := Property_Transition {
		delay    = ms(1000),
		duration = ms(1000),
	}
	zero := Transitioning_Value(Property_Value(f32)) {
		value = Property_Value(f32)(f32(0.0)),
	}
	expression := property_expression_from_expr(f32, dsl_number(get_str("property_name"), nil))
	property := transitioning_value_with_prior(Property_Value(f32)(expression), zero, &transition, nil, start())
	defer transitioning_value_destroy(&property)
	at :: proc(property: ^Transitioning_Value(Property_Value(f32)), elapsed: u64) -> Evaluated(f32) {
		params := parameters(ms(elapsed), nil)
		defer property_evaluation_parameters_destroy(&params)
		return transitioning_value_evaluate(property, .Plain, &params, f32(0.0))
	}
	delayed := at(&property, 500)
	defer evaluated_destroy(&delayed)
	progress, animates := evaluated_transition_progress(&delayed)
	testing.expect(t, animates && progress == 0.0)
	running := at(&property, 1500)
	defer evaluated_destroy(&running)
	progress, animates = evaluated_transition_progress(&running)
	testing.expect(t, animates && progress > 0.0 && progress < 1.0)
	ended := at(&property, 2000)
	defer evaluated_destroy(&ended)
	_, per_feature := ended.(Evaluated_Per_Feature(f32))
	testing.expect(t, per_feature)
}

// `json` as a value, which a test expects to convert. Free the result with
// `property_value_destroy`.
parsed :: proc($T: typeid, json_: string) -> Property_Value(T) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	convertible := convertible_from_t(&value)
	result, ok := convert_property_value(
		T,
		&convertible,
		&error,
		Parse_Options {
			allow_data_expressions = true,
			convert_tokens = false,
			interpolated = value_converter_interpolated(T),
		},
		functions,
	)
	if !ok {
		fmt.panicf("%s: %s", json_, error.message)
	}
	return result
}

// The `destroy_t` of a set of owned strings.
destroy_string :: proc(s: ^string) {
	delete(s^)
}

// A state whose `width` is `width_`. Release it with `support.arc_release`.
width :: proc(width_: f64) -> ^Shared_Global_State_Map {
	global_state_map := sorted_map_from_slices(
		[]string{strings.clone("width")},
		[]Feature_Value{width_},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	return support.arc_create(
		Shared_Global_State_Map{global_state_map = global_state_map},
		shared_global_state_map_destroy,
	)
}

// A change of `changed_key` from `prior_state`, `elapsed` after the start,
// with a one second transition. Takes ownership of `prior_state`; free the
// result with `transition_parameters_destroy`.
state_change :: proc(
	prior_state: ^Shared_Global_State_Map,
	changed_key: string,
	elapsed: u64,
	state_only: bool,
) -> Transition_Parameters {
	changed_keys := sorted_set_from_slice([]string{strings.clone(changed_key)}, destroy_string)
	return Transition_Parameters {
		now = time.tick_add(start(), ms(elapsed)),
		transition = Property_Transition{duration = ms(1000)},
		easing = nil,
		global_state_change = Global_State_Change {
			prior_state = prior_state,
			changed_keys = support.arc_create(
				Shared_Sorted_Set(string){sorted_set = changed_keys},
				shared_sorted_set_destroy,
			),
			state_only = state_only,
		},
	}
}

// Free the result with `transition_parameters_destroy`.
untransitioned :: proc() -> Transition_Parameters {
	return Transition_Parameters{now = start(), transition = Property_Transition{}}
}

// Takes ownership of `state`.
evaluate_with :: proc(
	property: ^Transitioning_Value(Property_Value(f32)),
	state: ^Shared_Global_State_Map,
	elapsed: u64,
) -> f32 {
	params := parameters(ms(elapsed), state)
	defer property_evaluation_parameters_destroy(&params)
	evaluated := transitioning_value_evaluate(property, .Plain, &params, f32(0.0))
	defer evaluated_destroy(&evaluated)
	return evaluated_uniform(&evaluated)
}

// A global state change transitions a property that reads the changed key
// from the value the prior state gave it; a change back halfway, with or
// without a layer change in the same frame, starts from the value shown.
@(test)
property__set__tests__a_global_state_change_transitions_from_the_value_shown :: proc(t: ^testing.T) {
	testkit.begin(t)
	for state_only in ([?]bool{true, false}) {
		set := Transitionable_Value(Property_Value(f32)) {
			value = parsed(f32, `["global-state", "width"]`),
		}
		defer transitionable_value_destroy(&set)
		params := untransitioned()
		defer transition_parameters_destroy(&params)
		property := transitionable_value_transition(&set, &params, Transitioning_Value(Property_Value(f32)){})
		defer transitioning_value_destroy(&property)
		testing.expect_value(t, evaluate_with(&property, width(0.0), 0), 0.0)

		first := state_change(width(0.0), "width", 0, true)
		defer transition_parameters_destroy(&first)
		property = transitionable_value_transition(&set, &first, property)
		testing.expect_value(t, evaluate_with(&property, width(1.0), 0), 0.0)
		testing.expect_value(t, evaluate_with(&property, width(1.0), 500), 0.5)

		back := state_change(width(1.0), "width", 500, state_only)
		defer transition_parameters_destroy(&back)
		property = transitionable_value_transition(&set, &back, property)
		value := evaluate_with(&property, width(0.0), 500)
		testing.expectf(t, value == 0.5, "state only: %v: %v", state_only, value)
		value = evaluate_with(&property, width(0.0), 2500)
		testing.expectf(t, value == 0.0, "state only: %v: %v", state_only, value)
	}
}

@(test)
property__set__tests__a_global_state_change_leaves_a_property_that_doesnt_read_the_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Transitionable_Value(Property_Value(f32)) {
		value = parsed(f32, `["global-state", "width"]`),
	}
	defer transitionable_value_destroy(&set)
	params := untransitioned()
	defer transition_parameters_destroy(&params)
	property := transitionable_value_transition(&set, &params, Transitioning_Value(Property_Value(f32)){})
	defer transitioning_value_destroy(&property)
	change := state_change(width(0.0), "color", 0, true)
	defer transition_parameters_destroy(&change)
	property = transitionable_value_transition(&set, &change, property)
	testing.expect(t, !transitioning_value_has_transition(&property))
	testing.expect_value(t, evaluate_with(&property, width(1.0), 0), 1.0)

	light: Light_Properties(.Transitionable)
	defer light_properties_destroy(&light)
	property_value_destroy(&light.intensity.value)
	light.intensity.value = parsed(f32, `["global-state", "width"]`)
	transitioning := light_properties_transitioned(&light, &params, light_properties_untransitioned(&light))
	defer light_properties_destroy(&transitioning)
	width_change := state_change(width(0.0), "width", 0, true)
	defer transition_parameters_destroy(&width_change)
	transitioning = light_properties_transitioned(&light, &width_change, transitioning)
	testing.expect(t, transitioning_value_has_transition(&transitioning.intensity))
	testing.expect(t, !transitioning_value_has_transition(&transitioning.color))
}

// Pattern images are laid out into tiles, not interpolated, so a state
// change applies at once.
@(test)
property__set__tests__a_global_state_change_switches_a_pattern_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Transitionable_Value(Property_Value(Expression_Image)) {
		value = parsed(Expression_Image, `["image", ["global-state", "pattern"]]`),
	}
	defer transitionable_value_destroy(&set)
	params := untransitioned()
	defer transition_parameters_destroy(&params)
	property := transitionable_value_transition(&set, &params, Transitioning_Value(Property_Value(Expression_Image)){})
	defer transitioning_value_destroy(&property)
	global_state_map := sorted_map_from_slices(
		[]string{strings.clone("pattern")},
		[]Feature_Value{strings.clone("a")},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	prior_state := support.arc_create(
		Shared_Global_State_Map{global_state_map = global_state_map},
		shared_global_state_map_destroy,
	)
	change := state_change(prior_state, "pattern", 0, true)
	defer transition_parameters_destroy(&change)
	property = transitionable_value_transition(&set, &change, property)
	testing.expect(t, !transitioning_value_has_transition(&property))
}

// `json_` as a map value; a failure fails the test. Free the result with
// `property_map_value_destroy`.
converted_map :: proc(t: ^testing.T, json_: string) -> Property_Map_Value(f32) {
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	convertible := convertible_from_t(&value)
	info := Property_Info {
		name        = "map",
		scope       = .Paint,
		data_driven = true,
	}
	result, err := property_map_value_convert(f32, &convertible, &info, functions)
	testing.expectf(t, err == nil, "%s: %v", json_, err)
	return result
}

// A map keeps the values its object gives, without its `null`s, and frees
// them (map.rs has no tests of its own).
@(test)
port__property__map__converts_an_object_of_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	undefined := converted_map(t, `null`)
	defer property_map_value_destroy(&undefined)
	testing.expect(t, property_map_value_is_undefined(&undefined))

	value := converted_map(t, `{"b": ["get", "x"], "a": 1, "c": null}`)
	defer property_map_value_destroy(&value)
	entries := property_map_value_entries(&value)
	if !testing.expect(t, entries != nil) {
		return
	}
	testing.expectf(t, slice.equal(sorted_map_keys(entries), []string{"a", "b"}), "%v", sorted_map_keys(entries))
	testing.expect(t, property_map_value_is_data_driven(&value))
	testing.expect_value(t, property_map_value_dependencies(&value), Dependencies{.Feature})
	style_property := property_map_value_style_property(&value)
	defer style_property_destroy(&style_property)
	testing.expect_value(t, style_property.kind, Kind.Expression)

	copied := property_map_value_clone(&value)
	defer property_map_value_destroy(&copied)
	testing.expect(t, property_map_value_equal(&copied, &value))
	testing.expect(t, !property_map_value_equal(&undefined, &value))

	// A constant's edit doesn't differ in what the features read.
	edited := converted_map(t, `{"a": 2, "b": ["get", "x"]}`)
	defer property_map_value_destroy(&edited)
	testing.expect(t, !property_map_value_equal(&edited, &value))
	testing.expect(t, !property_map_value_has_data_driven_property_difference(&edited, &value))
	testing.expect(t, property_map_value_has_data_driven_property_difference(&undefined, &value))
}

// An entry that doesn't convert fails the map, with its key in the message,
// and frees the entries before it.
@(test)
port__property__map__names_the_entry_that_does_not_convert :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	info := Property_Info {
		name  = "map",
		scope = .Paint,
	}
	Case :: struct {
		json, prefix: string,
	}
	for c in ([?]Case{{`[1]`, "value must be an object"}, {`{"a": 1, "b": "x"}`, "b: "}}) {
		value := parse_json(c.json)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		_, err := property_map_value_convert(f32, &convertible, &info, functions)
		failure, failed := err.?
		testing.expectf(t, failed && strings.has_prefix(failure.message, c.prefix), "%s: %v", c.json, err)
	}
}

// Each key eases on its own; a key left with no value goes once it shows
// none.
@(test)
port__property__map__transitions_each_key_on_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_entries :: proc(
		t: ^testing.T,
		transitioning: ^Transitioning_Map(f32),
		previous: ^Evaluated_Map(f32),
		elapsed: u64,
		omit_default: bool,
		keys: []string,
		values: []f32,
		loc := #caller_location,
	) {
		params := parameters(ms(elapsed), nil)
		defer property_evaluation_parameters_destroy(&params)
		default := f32(0.0)
		evaluated := transitioning_map_evaluate_with_previous(
			transitioning,
			.Plain,
			&params,
			&default,
			omit_default,
			previous,
		)
		evaluated_keys := evaluated_map_keys(&evaluated)
		defer {
			for key in evaluated_keys {
				delete(key)
			}
			delete(evaluated_keys)
		}
		testing.expectf(t, slice.equal(evaluated_keys[:], keys), "%d ms: %v", elapsed, evaluated_keys, loc = loc)
		for key, i in keys {
			constant, ok := evaluated_map_constant(&evaluated, key)
			testing.expectf(t, ok && constant == values[i], "%s: %v, %v", key, constant, ok, loc = loc)
		}
		testing.expect(t, evaluated_map_is_constant(&evaluated), loc = loc)
		evaluated_map_destroy(previous)
		previous^ = evaluated
	}
	previous := evaluated_map_default(f32)
	defer evaluated_map_destroy(&previous)
	first := Transitionable_Map(f32) {
		value = converted_map(t, `{"a": 0, "b": 4}`),
	}
	defer transitionable_map_destroy(&first)
	transitioning := transitionable_map_untransitioned(&first)
	defer transitioning_map_destroy(&transitioning)
	testing.expect(t, !transitioning_map_has_transition(&transitioning))
	expect_entries(t, &transitioning, &previous, 0, false, {"a", "b"}, {0.0, 4.0})
	expect_entries(t, &transitioning, &previous, 0, true, {"b"}, {4.0})

	second := Transitionable_Map(f32) {
		value = converted_map(t, `{"a": 2, "c": 3}`),
	}
	defer transitionable_map_destroy(&second)
	params := Transition_Parameters {
		now = start(),
		transition = Property_Transition{duration = ms(1000)},
	}
	defer transition_parameters_destroy(&params)
	transitioning = transitionable_map_transition(&second, &params, transitioning)
	copied := transitioning_map_clone(&transitioning)
	defer transitioning_map_destroy(&copied)
	testing.expect(t, transitioning_map_has_transition(&copied))
	expect_entries(t, &transitioning, &previous, 500, false, {"a", "b", "c"}, {1.0, 2.0, 1.5})
	expect_entries(t, &transitioning, &previous, 1000, false, {"a", "c"}, {2.0, 3.0})
	testing.expect(t, !transitioning_map_has_transition(&transitioning))
	testing.expect_value(t, sorted_map_len(&transitioning.entries), 2)
	expect_entries(t, &copied, &previous, 500, false, {"a", "b", "c"}, {1.0, 2.0, 1.5})
}
