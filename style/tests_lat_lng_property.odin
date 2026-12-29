#+test
#+private file
package mln_style

// A `LatLng` as a property's value: parsed from `[longitude, latitude]`,
// written back the same way, crossing the wire and transitioning the short
// way around.

import "base:intrinsics"
import "core:slice"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// derive(PropertySet(paint))
@(private = "package")
Position_Properties :: struct($S: Stage = .Transitionable) {
	position: intrinsics.type_field_type(Of(Lat_Lng), STAGE[S]) `default:"Lat_Lng{}"`,
}

// The location; an invalid one fails the test.
lat_lng :: proc(t: ^testing.T, lat, lon: f64, loc := #caller_location) -> Lat_Lng {
	value, err := lat_lng_make(lat, lon)
	testing.expect(t, err == nil, "LatLng::new failed", loc = loc)
	return value
}

// The set with `position` as a constant transitioning by `options`. Free it
// with `position_properties_destroy`.
set :: proc(position: Lat_Lng, options: Property_Transition) -> Position_Properties(.Transitionable) {
	return Position_Properties(.Transitionable) {
		position = Transitionable_Value(Property_Value(Lat_Lng)) {
			value = Property_Value(Lat_Lng)(position),
			options = options,
		},
	}
}

// The value `json` converts to, or the conversion's error. Free the value with
// `property_value_destroy` and the error with `convertible_error_destroy`.
lat_lng_property_convert :: proc(json_: string) -> (value: Property_Value(Lat_Lng), err: Maybe(Convertible_Error)) {
	error: Convertible_Error
	parsed := parse_json(json_)
	defer serde_json.value_destroy(&parsed)
	convertible := convertible_from_t(&parsed)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	result, ok := convert_property_value(
		Lat_Lng,
		&convertible,
		&error,
		Parse_Options{allow_data_expressions = false, convert_tokens = false, interpolated = true},
		functions,
	)
	if !ok {
		return {}, error
	}
	convertible_error_destroy(&error)
	return result, nil
}

// The value `json` converts to; an error fails the test, and the value is then
// undefined. Free the value with `property_value_destroy`.
convert_or_fail :: proc(
	t: ^testing.T,
	json_: string,
	loc := #caller_location,
) -> (
	value: Property_Value(Lat_Lng),
	ok: bool,
) {
	converted, err := lat_lng_property_convert(json_)
	if error, failed := err.?; failed {
		testing.expectf(t, false, "%s: %s", json_, error.message, loc = loc)
		convertible_error_destroy(&error)
		return converted, false
	}
	return converted, true
}

// Whether `json` doesn't convert.
convert_is_err :: proc(json_: string) -> bool {
	converted, err := lat_lng_property_convert(json_)
	defer property_value_destroy(&converted)
	error, failed := err.?
	convertible_error_destroy(&error)
	return failed
}

@(test)
tests__lat_lng_property__converts_and_writes_longitude_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	value, value_ok := convert_or_fail(t, "[170, 10]")
	defer property_value_destroy(&value)
	if !value_ok {
		return
	}
	constant := property_value_as_constant(&value)
	testing.expect(t, constant != nil && constant^ == lat_lng(t, 10.0, 170.0))
	style_property := property_value_style_property(&value)
	defer style_property_destroy(&style_property)
	written: Feature_Value = slice.clone_to_dynamic([]Feature_Value{f64(170.0), f64(10.0)})
	defer feature_value_destroy(&written)
	testing.expect(t, feature_value_equal(&style_property.value, &written))

	literal, literal_ok := convert_or_fail(t, `["literal", [170, 10]]`)
	defer property_value_destroy(&literal)
	if !literal_ok {
		return
	}
	literal_constant := property_value_as_constant(&literal)
	testing.expect(t, literal_constant != nil && literal_constant^ == lat_lng(t, 10.0, 170.0))
	by_zoom_value, by_zoom_ok := convert_or_fail(
		t,
		`["step", ["zoom"], ["literal", [170, 10]], 5, ["literal", [-170, -10]]]`,
	)
	defer property_value_destroy(&by_zoom_value)
	if !by_zoom_ok {
		return
	}
	by_zoom := property_value_as_expression(&by_zoom_value)
	if !testing.expect(t, by_zoom != nil, "a zoom expression") {
		return
	}
	cx := Evaluation_Context {
		zoom = 6.0,
	}
	evaluated := property_expression_evaluate(by_zoom, &cx, Lat_Lng{})
	testing.expect_value(t, evaluated, lat_lng(t, -10.0, -170.0))

	testing.expect(t, convert_is_err("[0, 91]"))
	testing.expect(t, convert_is_err("[0]"))
}

@(test)
tests__lat_lng_property__crosses_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := set(lat_lng(t, -33.9, 151.2), Property_Transition{})
	defer position_properties_destroy(&properties)

	// Through this package's `wire_write` and `wire_read` groups, which hold
	// the set's procs.
	w := mln_wire.writer_make()
	wire_write(&properties, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	if !testing.expect_value(t, err, nil) {
		return
	}
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	decoded, decoded_ok := wire_read(Position_Properties(.Transitionable), &r)
	defer position_properties_destroy(&decoded)
	if !testing.expect(t, decoded_ok) {
		return
	}
	testing.expect_value(t, len(r.bytes), 0)
	testing.expect(t, position_properties_equal(&decoded, &properties))
}

@(test)
tests__lat_lng_property__transitions_across_the_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	start := start()
	// Free the result with `property_evaluation_parameters_destroy`.
	parameters :: proc(start: time.Tick, elapsed: time.Duration) -> Property_Evaluation_Parameters {
		zoom_history := ZOOM_HISTORY_DEFAULT
		_ = zoom_history_update(&zoom_history, 0.0, time.tick_add(start, elapsed))
		return property_evaluation_parameters_with_zoom_history(zoom_history, time.tick_add(start, elapsed), 0)
	}

	from := set(lat_lng(t, 0.0, 170.0), Property_Transition{})
	defer position_properties_destroy(&from)
	to := set(lat_lng(t, 0.0, -170.0), Property_Transition{duration = time.Second, delay = nil})
	defer position_properties_destroy(&to)
	transition := Transition_Parameters {
		now        = start,
		transition = Property_Transition{},
	}
	transitioning := position_properties_transitioned(&to, &transition, position_properties_untransitioned(&from))
	transition_parameters_destroy(&transition)
	defer position_properties_destroy(&transitioning)

	// Partway, it's between the two by way of 180, not 0.
	midway_parameters := parameters(start, 500 * time.Millisecond)
	midway_evaluated := position_properties_evaluate(&transitioning, &midway_parameters)
	midway := evaluated_uniform(&midway_evaluated.position)
	position_properties_destroy(&midway_evaluated)
	property_evaluation_parameters_destroy(&midway_parameters)
	testing.expectf(t, abs(midway.lon) > 170.0, "%v", midway)
	ended_parameters := parameters(start, time.Second)
	ended_evaluated := position_properties_evaluate(&transitioning, &ended_parameters)
	ended := evaluated_uniform(&ended_evaluated.position)
	position_properties_destroy(&ended_evaluated)
	property_evaluation_parameters_destroy(&ended_parameters)
	testing.expect_value(t, ended, lat_lng(t, 0.0, -170.0))
}
