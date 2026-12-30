#+test
#+private file
package mln_style

import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// `json` converted as the value of a `T` property, or why it doesn't convert
// (the message lives in temp memory). Returns memory from `allocator`; free it
// with `property_value_destroy`.
convert_json :: proc(
	$T: typeid,
	json_: string,
	allow_data_expressions: bool,
	allocator := context.allocator,
) -> (
	value: Property_Value(T),
	err: Maybe(string),
) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	parsed := parse_json(json_)
	defer serde_json.value_destroy(&parsed)
	convertible := convertible_from_t(&parsed)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	converted, ok := convert_property_value(
		T,
		&convertible,
		&error,
		Parse_Options {
			allow_data_expressions = allow_data_expressions,
			convert_tokens = false,
			interpolated = value_converter_interpolated(T),
		},
		functions,
		allocator,
	)
	if !ok {
		return {}, strings.clone(error.message, context.temp_allocator)
	}
	return converted, nil
}

@(test)
property__convert__tests__a_constant_expression_becomes_a_constant :: proc(t: ^testing.T) {
	testkit.begin(t)
	converted, err := convert_json([2]f32, `["literal", [1, 2]]`, false)
	defer property_value_destroy(&converted)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	constant := property_value_as_constant(&converted)
	testing.expect(t, constant != nil && constant^ == [2]f32{1.0, 2.0})
}

// A number expression that evaluates to NaN or infinity takes the property's
// default, whether it folds to a constant or reads the feature.
@(test)
property__convert__tests__non_finite_takes_the_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := stub_geometry_tile_feature_make(
		property_map(
			{{"x", Feature_Value(f64(-1.0))}, {"zero", Feature_Value(f64(0.0))}, {"huge", Feature_Value(f64(100.0))}},
		),
	)
	defer stub_geometry_tile_feature_destroy(&feature)
	context_ := Evaluation_Context {
		feature = &feature.geometry_tile_feature,
	}
	cases := [?]string {
		`["sqrt", -1]`,
		`["sqrt", ["get", "x"]]`,
		`["/", 1, 0]`,
		`["/", -1, 0]`,
		`["/", 1, ["get", "zero"]]`,
		`["^", 10, 100]`,
		`["^", 10, ["get", "huge"]]`,
	}
	for json in cases {
		converted, err := convert_json(f32, json, true)
		defer property_value_destroy(&converted)
		if error, failed := err.?; failed {
			testing.expectf(t, false, "%s: %s", json, error)
			return
		}
		expression := property_value_as_expression(&converted)
		if !testing.expectf(t, expression != nil, "%s", json) {
			return
		}
		testing.expectf(t, property_expression_evaluate(expression, &context_, 16.0) == 16.0, "%s", json)
	}
}

@(test)
property__convert__tests__an_invalid_value_is_refused_with_a_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		json:  string,
		error: string,
	} {
		{`{"stops":[]}`, "function must have at least one stop"},
		{`{"stops":[1]}`, "function stop must be an array"},
		{`{"stops":[[]]}`, "function stop must have two elements"},
		{`{"stops":[[0,1,2]]}`, "function stop must have two elements"},
		{`{"stops":[[0,"x"]]}`, "Expected number but found string instead."},
		{"{}", "function value must specify stops"},
		{"[]", "value must be a number"},
		{`{"stops":[[0,0]],"base":false}`, "function base must be a number"},
		{`{"stops":[[0,0]],"default":"x"}`, `wrong type for "default": value must be a number`},
		{`["get", "x"]`, "data expressions not supported"},
	}
	for c in cases {
		converted, err := convert_json(f32, c.json, false)
		property_value_destroy(&converted)
		error, failed := err.?
		testing.expectf(t, failed && error == c.error, "%s: %v, expected %s", c.json, err, c.error)
	}
	accepted, accepted_err := convert_json(f32, `{"stops":[[-1,-1]]}`, false)
	defer property_value_destroy(&accepted)
	testing.expect(t, accepted_err == nil)
}

// A roof shape that the spec doesn't have is a flat roof, as a constant and
// as what an expression gives a feature, rather than an error.
@(test)
property__convert__tests__a_roof_shape_the_spec_lacks_is_flat :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The constant `json` converts to, nil when it converts to an expression,
	// or why it doesn't convert (in temp memory).
	constant :: proc(json_: string) -> (shape: Maybe(Fill_Extrusion_Roof_Shape_Type), err: Maybe(string)) {
		converted, converted_err := convert_json(Fill_Extrusion_Roof_Shape_Type, json_, true)
		defer property_value_destroy(&converted)
		if converted_err != nil {
			return nil, converted_err
		}
		if value := property_value_as_constant(&converted); value != nil {
			return value^, nil
		}
		return nil, nil
	}
	gabled, gabled_err := constant(`"gabled"`)
	testing.expect_value(t, gabled_err, nil)
	testing.expect_value(t, gabled, Maybe(Fill_Extrusion_Roof_Shape_Type)(.Gabled))
	onion, onion_err := constant(`"onion"`)
	testing.expect_value(t, onion_err, nil)
	testing.expect_value(t, onion, Maybe(Fill_Extrusion_Roof_Shape_Type)(.Flat))
	number, number_err := constant("3")
	testing.expect_value(t, number_err, Maybe(string)("value must be a string"))
	testing.expect_value(t, number, nil)

	by_feature, by_feature_err := convert_json(Fill_Extrusion_Roof_Shape_Type, `["get", "shape"]`, true)
	defer property_value_destroy(&by_feature)
	if !testing.expectf(t, by_feature_err == nil, "%v", by_feature_err) {
		return
	}
	// What `by_feature` gives a feature whose `shape` is `name`.
	shape :: proc(
		t: ^testing.T,
		by_feature: ^Property_Value(Fill_Extrusion_Roof_Shape_Type),
		name: string,
	) -> Fill_Extrusion_Roof_Shape_Type {
		feature := stub_geometry_tile_feature_make(property_map({{"shape", Feature_Value(name)}}))
		defer stub_geometry_tile_feature_destroy(&feature)
		context_ := Evaluation_Context {
			feature = &feature.geometry_tile_feature,
		}
		expression := property_value_as_expression(by_feature)
		if !testing.expect(t, expression != nil) {
			return .Flat
		}
		return property_expression_evaluate(expression, &context_, Fill_Extrusion_Roof_Shape_Type.Flat)
	}
	testing.expect_value(t, shape(t, &by_feature, "hipped"), Fill_Extrusion_Roof_Shape_Type.Hipped)
	testing.expect_value(t, shape(t, &by_feature, "onion"), Fill_Extrusion_Roof_Shape_Type.Flat)
}

// A formatted property's identity function formats the property it reads.
@(test)
property__convert__tests__a_formatted_identity_function_formats_the_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	converted, err := convert_json(Formatted, `{"property": "name", "type": "identity"}`, true)
	defer property_value_destroy(&converted)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	expression := property_value_as_expression(&converted)
	if !testing.expect(t, expression != nil) {
		return
	}
	serialized := expr_serialize(&expression.base.expression.expr)
	defer feature_value_destroy(&serialized)
	expected_expression := format(dsl_get(literal_str("name")))
	expected := expr_serialize(&expected_expression)
	defer feature_value_destroy(&expected)
	testing.expectf(t, feature_value_equal(&serialized, &expected), "%v, expected %v", serialized, expected)
}

// An identity function's `default` replaces a feature value that doesn't
// convert to the property's type, not only a missing one.
@(test)
property__convert__tests__an_identity_default_replaces_a_value_that_doesnt_convert :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := stub_geometry_tile_feature_make(property_map({{"p", Feature_Value("bogus")}}))
	defer stub_geometry_tile_feature_destroy(&feature)
	context_ := Evaluation_Context {
		feature = &feature.geometry_tile_feature,
	}

	join, join_err := convert_json(Line_Join_Type, `{"type": "identity", "property": "p", "default": "bevel"}`, true)
	defer property_value_destroy(&join)
	if !testing.expectf(t, join_err == nil, "%v", join_err) {
		return
	}
	join_expression := property_value_as_expression(&join)
	if !testing.expect(t, join_expression != nil) {
		return
	}
	testing.expect_value(
		t,
		property_expression_evaluate(join_expression, &context_, Line_Join_Type.Miter),
		Line_Join_Type.Bevel,
	)

	default_json := parse_json(`["left", [1, 2]]`)
	defer serde_json.value_destroy(&default_json)
	default_convertible := convertible_from_t(&default_json)
	default_error: Convertible_Error
	defer convertible_error_destroy(&default_error)
	default, default_ok := conversion_convert(Variable_Anchor_Offset_Collection, &default_convertible, &default_error)
	defer variable_anchor_offset_collection_destroy(&default)
	offsets, offsets_err := convert_json(
		Variable_Anchor_Offset_Collection,
		`{"type": "identity", "property": "p", "default": ["left", [1, 2]]}`,
		true,
	)
	defer property_value_destroy(&offsets)
	if !testing.expectf(t, offsets_err == nil, "%v", offsets_err) {
		return
	}
	offsets_expression := property_value_as_expression(&offsets)
	if !testing.expect(t, offsets_expression != nil) {
		return
	}
	evaluated := property_expression_evaluate(offsets_expression, &context_, Variable_Anchor_Offset_Collection{})
	defer variable_anchor_offset_collection_destroy(&evaluated)
	testing.expect(t, default_ok && variable_anchor_offset_collection_equal(&evaluated, &default))
}

// A property's `interpolated` decides whether a zoom function without a
// type blends or steps, and a scalar coerces to `numberArray` and
// `colorArray` but not to `line-dasharray`.
@(test)
property__convert__tests__array_properties_interpolate_and_coerce_as_their_spec_says :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Sets the property `name` of `layer` from style JSON; why it fails, its
	// message in temp memory.
	set :: proc(layer: ^Layer, name: string, json_: string) -> Maybe(Convertible_Error) {
		value := parse_json(json_)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		return layer_set_property(layer, name, &convertible, nil)
	}

	// Hillshade's numberArray and colorArray coerce scalars and interpolate.
	hillshade := new_layer("hillshade", "h", "dem")
	defer layer_destroy(&hillshade)
	hillshade_cases := [?]struct {
		property: string,
		json:     string,
	} {
		{"hillshade-illumination-direction", "180"},
		{"hillshade-illumination-altitude", `["interpolate", ["linear"], ["zoom"], 0, 10, 10, 50]`},
		{"hillshade-highlight-color", `"#ff0000"`},
		{"hillshade-shadow-color", `{"stops": [[0, ["black", "white"]], [10, ["white", "black"]]]}`},
	}
	for c in hillshade_cases {
		testing.expectf(t, set(&hillshade, c.property, c.json) == nil, "%s: %s", c.property, c.json)
	}
	paint := &style_of(Hillshade, &hillshade).paint
	expected_direction := number_array_make(slice.clone_to_dynamic([]f32{180.0}))
	defer number_array_destroy(&expected_direction)
	direction := property_value_as_constant(&paint.hillshade_illumination_direction.value)
	testing.expect(t, direction != nil && number_array_equal(direction, &expected_direction))
	altitude_expression := property_value_as_expression(&paint.hillshade_illumination_altitude.value)
	if !testing.expect(t, altitude_expression != nil) {
		return
	}
	altitude_context := Evaluation_Context {
		zoom = 5.0,
	}
	altitude := property_expression_evaluate(altitude_expression, &altitude_context, Number_Array{})
	defer number_array_destroy(&altitude)
	expected_altitude := number_array_make(slice.clone_to_dynamic([]f32{30.0}))
	defer number_array_destroy(&expected_altitude)
	testing.expectf(t, number_array_equal(&altitude, &expected_altitude), "%v", altitude)
	gray := color_rgba(0.5, 0.5, 0.5, 1.0)
	shadow_expression := property_value_as_expression(&paint.hillshade_shadow_color.value)
	if !testing.expect(t, shadow_expression != nil) {
		return
	}
	shadow_context := Evaluation_Context {
		zoom = 5.0,
	}
	shadow := property_expression_evaluate(shadow_expression, &shadow_context, Color_Array{})
	defer color_array_destroy(&shadow)
	expected_shadow := color_array_make(slice.clone_to_dynamic([]Color{gray, gray}))
	defer color_array_destroy(&expected_shadow)
	testing.expectf(t, color_array_equal(&shadow, &expected_shadow), "%v", shadow)

	// A property that doesn't interpolate steps through a zoom function
	// without a type and refuses an exponential one, and `line-dasharray`
	// refuses a bare number.
	line := new_layer("line", "l", "src")
	defer layer_destroy(&line)
	testing.expect(t, set(&line, "line-dasharray", "2") != nil)
	line_cases := [?]struct {
		property: string,
		stops:    string,
	}{{"line-dasharray", `[[0, [1, 1]], [10, [4, 4]]]`}, {"line-sort-key", "[[0, 0], [10, 10]]"}}
	for c in line_cases {
		exponential := strings.concatenate({`{"type": "exponential", "stops": `, c.stops, "}"}, context.temp_allocator)
		testing.expectf(
			t,
			set(&line, c.property, exponential) != nil,
			"%s refuses an exponential function",
			c.property,
		)
		stepped := strings.concatenate({`{"stops": `, c.stops, "}"}, context.temp_allocator)
		testing.expectf(
			t,
			set(&line, c.property, stepped) == nil,
			"%s steps through a function without a type",
			c.property,
		)
	}
	line_style := style_of(Line, &line)
	dasharray_expression := property_value_as_expression(&line_style.paint.line_dasharray.value)
	if !testing.expect(t, dasharray_expression != nil) {
		return
	}
	dasharray_context := Evaluation_Context {
		zoom = 5.0,
	}
	dasharray := property_expression_evaluate(dasharray_expression, &dasharray_context, [dynamic]f32{})
	defer delete(dasharray)
	testing.expectf(t, slice.equal(dasharray[:], []f32{1.0, 1.0}), "%v", dasharray)
	sort_key_expression := property_value_as_expression(&line_style.layout.line_sort_key)
	if !testing.expect(t, sort_key_expression != nil) {
		return
	}
	sort_key_context := Evaluation_Context {
		zoom = 5.0,
	}
	testing.expect_value(t, property_expression_evaluate(sort_key_expression, &sort_key_context, -1.0), 0.0)

	// The arrays' implicit coercions keep their operators' names, and an
	// interpolated colorArray keeps its exact colors through serializing and
	// parsing again.
	global, global_err := convert_json(Number_Array, `["global-state", "altitude"]`, false)
	defer property_value_destroy(&global)
	if !testing.expectf(t, global_err == nil, "%v", global_err) {
		return
	}
	global_expression := property_value_as_expression(&global)
	if !testing.expect(t, global_expression != nil) {
		return
	}
	testing.expect_value(t, expr_operator(&global_expression.base.expression.expr), "to-number-array")
	global_colors, global_colors_err := convert_json(Color_Array, `["global-state", "highlight"]`, false)
	defer property_value_destroy(&global_colors)
	if !testing.expectf(t, global_colors_err == nil, "%v", global_colors_err) {
		return
	}
	global_colors_expression := property_value_as_expression(&global_colors)
	if !testing.expect(t, global_colors_expression != nil) {
		return
	}
	testing.expect_value(t, expr_operator(&global_colors_expression.base.expression.expr), "to-color-array")
	interpolated, interpolated_err := convert_json(
		Color_Array,
		`["interpolate", ["linear"], ["zoom"], 0, ["rgba", 127.5, 127.5, 127.5, 1], 10, "white"]`,
		false,
	)
	defer property_value_destroy(&interpolated)
	if !testing.expectf(t, interpolated_err == nil, "%v", interpolated_err) {
		return
	}
	interpolated_expression := property_value_as_expression(&interpolated)
	if !testing.expect(t, interpolated_expression != nil) {
		return
	}
	before_context := Evaluation_Context {
		zoom = 0.0,
	}
	before := property_expression_evaluate(interpolated_expression, &before_context, Color_Array{})
	defer color_array_destroy(&before)
	serialized := expr_serialize(&interpolated_expression.base.expression.expr)
	defer feature_value_destroy(&serialized)
	serialized_convertible := convertible_from_t(&serialized)
	reparse_error: Convertible_Error
	defer convertible_error_destroy(&reparse_error)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	reparsed, reparsed_ok := convert_property_value(
		Color_Array,
		&serialized_convertible,
		&reparse_error,
		Parse_Options{allow_data_expressions = false, convert_tokens = false, interpolated = true},
		functions,
	)
	defer property_value_destroy(&reparsed)
	if !testing.expectf(t, reparsed_ok, "%s", reparse_error.message) {
		return
	}
	expected_before := color_array_make(slice.clone_to_dynamic([]Color{gray}))
	defer color_array_destroy(&expected_before)
	testing.expectf(t, color_array_equal(&before, &expected_before), "%v", before)
	reparsed_expression := property_value_as_expression(&reparsed)
	if !testing.expect(t, reparsed_expression != nil) {
		return
	}
	after_context := Evaluation_Context {
		zoom = 0.0,
	}
	after := property_expression_evaluate(reparsed_expression, &after_context, Color_Array{})
	defer color_array_destroy(&after)
	testing.expectf(t, color_array_equal(&after, &before), "%v, expected %v", after, before)
}

// Wide-gamut stops and `["rgba", ...]` stops preserve exact interpolation and
// channel values across JSON serialization round-trips on both `color` and
// `colorArray` properties, while `to-string` stays clipped to integer sRGB.
@(test)
property__convert__tests__wide_gamut_and_rgba_stops_round_trip_through_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	ops := [?]string{"interpolate", "interpolate-hcl", "interpolate-lab", "interpolate-oklch", "interpolate-oklab"}
	for op in ops {
		color_json := strings.concatenate(
			{
				`["`,
				op,
				`", ["linear"], ["zoom"], 0, "color(display-p3 0 1 0)", 10, "color(display-p3 -0.1 -0.1 -0.1)"]`,
			},
			context.temp_allocator,
		)
		original, original_err := convert_json(Color, color_json, false)
		defer property_value_destroy(&original)
		if !testing.expectf(t, original_err == nil, "%s: %v", op, original_err) {
			return
		}
		original_expression := property_value_as_expression(&original)
		if !testing.expectf(t, original_expression != nil, "%s", op) {
			return
		}
		serialized := expr_serialize(&original_expression.base.expression.expr)
		defer feature_value_destroy(&serialized)
		serialized_convertible := convertible_from_t(&serialized)
		reparse_error: Convertible_Error
		defer convertible_error_destroy(&reparse_error)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		reparsed, reparsed_ok := convert_property_value(
			Color,
			&serialized_convertible,
			&reparse_error,
			Parse_Options{allow_data_expressions = false, convert_tokens = false, interpolated = true},
			functions,
		)
		defer property_value_destroy(&reparsed)
		if !testing.expectf(t, reparsed_ok, "%s: %s", op, reparse_error.message) {
			return
		}
		reparsed_expression := property_value_as_expression(&reparsed)
		if !testing.expectf(t, reparsed_expression != nil, "%s", op) {
			return
		}
		reserialized := expr_serialize(&reparsed_expression.base.expression.expr)
		defer feature_value_destroy(&reserialized)
		testing.expectf(t, feature_value_equal(&reserialized, &serialized), "%s", op)
		for zoom in ([?]f64{0.0, 5.0, 10.0}) {
			cx := Evaluation_Context {
				zoom = zoom,
			}
			testing.expectf(
				t,
				property_expression_evaluate(reparsed_expression, &cx, Color{}) ==
				property_expression_evaluate(original_expression, &cx, Color{}),
				"%s color at zoom %v",
				op,
				zoom,
			)
		}

		array_json := strings.concatenate(
			{
				`["`,
				op,
				`", ["linear"], ["zoom"], 0, ["literal", ["color(display-p3 0 1 0)", "rgba(9,0,0,0.2)"]], 10, ["literal", ["white", "color(display-p3 0 1 0 / 0)"]]]`,
			},
			context.temp_allocator,
		)
		original_array, original_array_err := convert_json(Color_Array, array_json, false)
		defer property_value_destroy(&original_array)
		if !testing.expectf(t, original_array_err == nil, "%s: %v", op, original_array_err) {
			return
		}
		original_array_expression := property_value_as_expression(&original_array)
		if !testing.expectf(t, original_array_expression != nil, "%s", op) {
			return
		}
		serialized_array := expr_serialize(&original_array_expression.base.expression.expr)
		defer feature_value_destroy(&serialized_array)
		serialized_array_convertible := convertible_from_t(&serialized_array)
		reparse_array_error: Convertible_Error
		defer convertible_error_destroy(&reparse_array_error)
		array_functions := functions_with_builtins()
		defer support.arc_release(array_functions)
		reparsed_array, reparsed_array_ok := convert_property_value(
			Color_Array,
			&serialized_array_convertible,
			&reparse_array_error,
			Parse_Options{allow_data_expressions = false, convert_tokens = false, interpolated = true},
			array_functions,
		)
		defer property_value_destroy(&reparsed_array)
		if !testing.expectf(t, reparsed_array_ok, "%s: %s", op, reparse_array_error.message) {
			return
		}
		reparsed_array_expression := property_value_as_expression(&reparsed_array)
		if !testing.expectf(t, reparsed_array_expression != nil, "%s", op) {
			return
		}
		reserialized_array := expr_serialize(&reparsed_array_expression.base.expression.expr)
		defer feature_value_destroy(&reserialized_array)
		testing.expectf(t, feature_value_equal(&reserialized_array, &serialized_array), "%s", op)
		for zoom in ([?]f64{0.0, 5.0, 10.0}) {
			cx := Evaluation_Context {
				zoom = zoom,
			}
			reparsed_colors := property_expression_evaluate(reparsed_array_expression, &cx, Color_Array{})
			defer color_array_destroy(&reparsed_colors)
			original_colors := property_expression_evaluate(original_array_expression, &cx, Color_Array{})
			defer color_array_destroy(&original_colors)
			testing.expectf(
				t,
				color_array_equal(&reparsed_colors, &original_colors),
				"%s colorArray at zoom %v",
				op,
				zoom,
			)
		}
	}

	// `["rgba", 9, 0, 0, 0.2]` matches `"rgba(9,0,0,0.2)"` bit-for-bit across
	// `ColorArray` round-trips.
	rgba_expr, rgba_expr_err := convert_json(
		Color_Array,
		`["interpolate", ["linear"], ["zoom"], 0, ["rgba", 9, 0, 0, 0.2], 10, "white"]`,
		false,
	)
	defer property_value_destroy(&rgba_expr)
	if !testing.expectf(t, rgba_expr_err == nil, "%v", rgba_expr_err) {
		return
	}
	rgba_color, rgba_color_ok := color_parse("rgba(9,0,0,0.2)")
	if !testing.expect(t, rgba_color_ok) {
		return
	}
	expected := color_array_make(slice.clone_to_dynamic([]Color{rgba_color}))
	defer color_array_destroy(&expected)
	rgba_expression := property_value_as_expression(&rgba_expr)
	if !testing.expect(t, rgba_expression != nil) {
		return
	}
	serialized := expr_serialize(&rgba_expression.base.expression.expr)
	defer feature_value_destroy(&serialized)
	serialized_convertible := convertible_from_t(&serialized)
	reparse_error: Convertible_Error
	defer convertible_error_destroy(&reparse_error)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	reparsed, reparsed_ok := convert_property_value(
		Color_Array,
		&serialized_convertible,
		&reparse_error,
		Parse_Options{allow_data_expressions = false, convert_tokens = false, interpolated = true},
		functions,
	)
	defer property_value_destroy(&reparsed)
	if !testing.expectf(t, reparsed_ok, "%s", reparse_error.message) {
		return
	}
	rgba_context := Evaluation_Context {
		zoom = 0.0,
	}
	rgba_colors := property_expression_evaluate(rgba_expression, &rgba_context, Color_Array{})
	defer color_array_destroy(&rgba_colors)
	testing.expectf(t, color_array_equal(&rgba_colors, &expected), "%v", rgba_colors)
	reparsed_expression := property_value_as_expression(&reparsed)
	if !testing.expect(t, reparsed_expression != nil) {
		return
	}
	reparsed_context := Evaluation_Context {
		zoom = 0.0,
	}
	reparsed_colors := property_expression_evaluate(reparsed_expression, &reparsed_context, Color_Array{})
	defer color_array_destroy(&reparsed_colors)
	testing.expectf(t, color_array_equal(&reparsed_colors, &expected), "%v", reparsed_colors)

	// `to-string` of a `ColorArray` stays sRGB-clipped with integer channels.
	p3_green, p3_green_ok := color_parse("color(display-p3 0 1 0)")
	half_red, half_red_ok := color_parse("rgba(127.4, 0, 0, 0.5)")
	if !testing.expect(t, p3_green_ok && half_red_ok) {
		return
	}
	wide := Expression_Value(color_array_make(slice.clone_to_dynamic([]Color{p3_green, half_red})))
	defer expression_value_destroy(&wide)
	testing.expect_value(t, value_to_string(&wide, context.temp_allocator), `["rgba(0,255,0,1)","rgba(127,0,0,0.5)"]`)
}

// `json`, a zoom expression of a `T` property, and what its serialization
// parses back to. A conversion that fails fails the test, and `ok` is false.
// Returns memory from `allocator`; free each value with
// `property_value_destroy`.
through_json :: proc(
	t: ^testing.T,
	$T: typeid,
	json_: string,
	allocator := context.allocator,
) -> (
	values: [2]Property_Value(T),
	ok: bool,
) {
	original, original_err := convert_json(T, json_, false, allocator)
	if !testing.expectf(t, original_err == nil, "%s: %v", json_, original_err) {
		return
	}
	original_expression := property_value_as_expression(&original)
	if !testing.expectf(t, original_expression != nil, "%s", json_) {
		property_value_destroy(&original, allocator)
		return
	}
	serialized := expr_serialize(&original_expression.base.expression.expr)
	defer feature_value_destroy(&serialized)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	serialized_convertible := convertible_from_t(&serialized)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	reparsed, reparsed_ok := convert_property_value(
		T,
		&serialized_convertible,
		&error,
		Parse_Options {
			allow_data_expressions = false,
			convert_tokens = false,
			interpolated = value_converter_interpolated(T),
		},
		functions,
		allocator,
	)
	if !testing.expectf(t, reparsed_ok, "%v: %s", serialized, error.message) {
		property_value_destroy(&original, allocator)
		return
	}
	return {original, reparsed}, true
}

// A padding and a transition between two projections are arrays in JSON,
// which an expression takes for a call unless `literal` holds them.
@(test)
property__convert__tests__padding_and_projection_literals_round_trip_through_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	paddings, paddings_ok := through_json(
		t,
		Padding,
		`["step", ["zoom"], ["literal", [4, 4, 4, 4]], 10, ["literal", [2, 1]]]`,
	)
	defer property_value_destroy(&paddings[0])
	defer property_value_destroy(&paddings[1])
	if !paddings_ok {
		return
	}
	original_padding := property_value_as_expression(&paddings[0])
	reparsed_padding := property_value_as_expression(&paddings[1])
	if !testing.expect(t, original_padding != nil && reparsed_padding != nil) {
		return
	}
	padding_cases := [?]struct {
		zoom:    f64,
		padding: Padding,
	}{{0.0, padding_uniform(4.0)}, {10.0, Padding{top = 2.0, right = 1.0, bottom = 2.0, left = 1.0}}}
	for c in padding_cases {
		cx := Evaluation_Context {
			zoom = c.zoom,
		}
		testing.expectf(
			t,
			property_expression_evaluate(original_padding, &cx, Padding{}) == c.padding,
			"zoom %v",
			c.zoom,
		)
		testing.expectf(
			t,
			property_expression_evaluate(reparsed_padding, &cx, Padding{}) == c.padding,
			"zoom %v",
			c.zoom,
		)
	}

	projections, projections_ok := through_json(
		t,
		Projection_Definition,
		`["step", ["zoom"], ["literal", ["mercator", "vertical-perspective", 0.5]], 10, "mercator"]`,
	)
	defer property_value_destroy(&projections[0])
	defer property_value_destroy(&projections[1])
	if !projections_ok {
		return
	}
	original_projection := property_value_as_expression(&projections[0])
	reparsed_projection := property_value_as_expression(&projections[1])
	if !testing.expect(t, original_projection != nil && reparsed_projection != nil) {
		return
	}
	between := projection_definition_between("mercator", "vertical-perspective", 0.5)
	projection_cases := [?]struct {
		zoom:       f64,
		projection: Projection_Definition,
	}{{0.0, between}, {10.0, projection_definition_make("mercator")}}
	for &c in projection_cases {
		defer projection_definition_destroy(&c.projection)
		cx := Evaluation_Context {
			zoom = c.zoom,
		}
		default := projection_definition_make("vertical-perspective")
		original := property_expression_evaluate(original_projection, &cx, projection_definition_clone(&default))
		defer projection_definition_destroy(&original)
		testing.expectf(t, projection_definition_equal(&original, &c.projection), "zoom %v", c.zoom)
		reparsed := property_expression_evaluate(reparsed_projection, &cx, default)
		defer projection_definition_destroy(&reparsed)
		testing.expectf(t, projection_definition_equal(&reparsed, &c.projection), "zoom %v", c.zoom)
	}
}

// `["elevation"]` reads in the properties whose spec gives it, and fails in
// the others, which have no elevation to give it.
@(test)
property__convert__tests__only_the_properties_that_give_the_elevation_read_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	color :: `["interpolate", ["linear"], ["elevation"], 0, "#000000", 10, "#ffffff"]`
	cases := [?]struct {
		layer_type: string,
		name:       string,
		json:       string,
		reads:      bool,
	} {
		{"fill-extrusion", "fill-extrusion-color", color, true},
		{"color-relief", "color-relief-color", color, true},
		{"fill-extrusion", "fill-extrusion-height", `["elevation"]`, false},
		{"fill", "fill-color", color, false},
		{"line", "line-gradient", color, false},
		{"heatmap", "heatmap-color", color, false},
	}
	for c in cases {
		layer := new_layer(c.layer_type, c.layer_type, "source")
		defer layer_destroy(&layer)
		value := parse_json(c.json)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		error := layer_set_property(&layer, c.name, &convertible, nil)
		if c.reads {
			testing.expectf(t, error == nil, "%s: %v", c.name, error)
		} else {
			message: Maybe(string)
			if e, failed := error.?; failed {
				message = e.message
			}
			testing.expectf(
				t,
				message == Maybe(string)(`"elevation" expressions not supported`),
				"%s: %v",
				c.name,
				message,
			)
		}
	}
}
