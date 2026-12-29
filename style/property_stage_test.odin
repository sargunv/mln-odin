#+test
#+private file
package mln_style

// Each test's sets are package-private and named for what the test checks, so
// that derive_gen's `<file>_derived.odin` reaches them.

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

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

// Free the result with `property_evaluation_parameters_destroy`.
parameters_at :: proc(zoom: f64, millis: u64) -> Property_Evaluation_Parameters {
	now := time.tick_add(start(), time.Duration(millis) * time.Millisecond)
	zoom_history := ZOOM_HISTORY_DEFAULT
	_ = zoom_history_update(&zoom_history, zoom, now)
	return property_evaluation_parameters_with_zoom_history(zoom_history, now, 0)
}

// Free the result with `transition_parameters_destroy`.
one_second_transition :: proc() -> Transition_Parameters {
	return Transition_Parameters{now = start(), transition = Property_Transition{duration = time.Second}}
}

constant :: proc(value: f32) -> Transitionable_Value(Property_Value(f32)) {
	return {value = Property_Value(f32)(value)}
}

// derive(PropertySet(paint))
@(private = "package")
Opacity :: struct($S: Stage = .Transitionable) {
	opacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:"1.0"`,
}

@(test)
property__stage__tests__a_paint_value_goes_from_its_prior_value_to_its_new_one_over_its_transition :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		millis:  u64,
		opacity: f32,
	}
	for c in ([?]Case{{500, 0.5}, {1000, 0.0}}) {
		prior := Opacity(.Transitionable) {
			opacity = constant(1.0),
		}
		defer opacity_destroy(&prior)
		paint := Opacity(.Transitionable) {
			opacity = constant(0.0),
		}
		defer opacity_destroy(&paint)
		transition := one_second_transition()
		defer transition_parameters_destroy(&transition)
		transitioning := opacity_transitioned(&paint, &transition, opacity_untransitioned(&prior))
		defer opacity_destroy(&transitioning)

		params := parameters_at(10.0, c.millis)
		defer property_evaluation_parameters_destroy(&params)
		possibly_evaluated := opacity_evaluate(&transitioning, &params)
		defer opacity_destroy(&possibly_evaluated)

		expected := Evaluated(f32)(c.opacity)
		testing.expectf(
			t,
			evaluated_equal(&possibly_evaluated.opacity, &expected),
			"%d ms: %v",
			c.millis,
			possibly_evaluated.opacity,
		)
	}
}

@(test)
property__stage__tests__a_paint_set_has_a_transition_until_its_transition_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	prior := Opacity(.Transitionable) {
		opacity = constant(1.0),
	}
	defer opacity_destroy(&prior)
	paint := Opacity(.Transitionable) {
		opacity = constant(0.0),
	}
	defer opacity_destroy(&paint)
	transition := one_second_transition()
	defer transition_parameters_destroy(&transition)
	transitioning := opacity_transitioned(&paint, &transition, opacity_untransitioned(&prior))
	defer opacity_destroy(&transitioning)

	halfway := parameters_at(10.0, 500)
	defer property_evaluation_parameters_destroy(&halfway)
	halfway_evaluated := opacity_evaluate(&transitioning, &halfway)
	opacity_destroy(&halfway_evaluated)
	testing.expect(t, opacity_has_transition(&transitioning))

	ended := parameters_at(10.0, 1000)
	defer property_evaluation_parameters_destroy(&ended)
	ended_evaluated := opacity_evaluate(&transitioning, &ended)
	opacity_destroy(&ended_evaluated)
	testing.expect(t, !opacity_has_transition(&transitioning))
}

@(test)
property__stage__tests__an_untransitioned_paint_set_has_no_transition :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint := Opacity(.Transitionable) {
		opacity = constant(0.0),
	}
	defer opacity_destroy(&paint)

	transitioning := opacity_untransitioned(&paint)
	defer opacity_destroy(&transitioning)

	testing.expect(t, !opacity_has_transition(&transitioning))
}

// derive(PropertySet(paint))
@(private = "package")
Constants_Mask_Paint :: struct($S: Stage = .Transitionable) {
	width:   intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"1.0"`,
	opacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"constant" default:"1.0"`,
	color:   intrinsics.type_field_type(Of(Color), STAGE[S]) `property:"data_driven" default:"COLOR_BLACK"`,
}

@(test)
property__stage__tests__a_paint_set_s_constants_mask_clears_the_bit_of_a_value_that_reads_the_feature :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	paint := Constants_Mask_Paint(.Transitionable) {
		width = constant(2.0),
		opacity = constant(0.5),
		color = {value = parsed(Color, `["to-color", ["get", "color"]]`)},
	}
	defer constants_mask_paint_destroy(&paint)

	transitioning := constants_mask_paint_untransitioned(&paint)
	defer constants_mask_paint_destroy(&transitioning)
	params := parameters_at(10.0, 0)
	defer property_evaluation_parameters_destroy(&params)
	possibly_evaluated := constants_mask_paint_evaluate(&transitioning, &params)
	defer constants_mask_paint_destroy(&possibly_evaluated)

	testing.expect_value(t, constants_mask_paint_constants_mask(&possibly_evaluated), 0b01)
}

@(test)
property__stage__tests__a_paint_set_of_constants_crosses_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint := Opacity(.Transitionable) {
		opacity = constant(0.25),
	}
	defer opacity_destroy(&paint)

	// Through this package's `wire_write` and `wire_read` groups, which have
	// the set's procs.
	w := mln_wire.writer_make()
	wire_write(&paint, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	if !testing.expect_value(t, err, nil) {
		return
	}

	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	back, back_ok := wire_read(Opacity(.Transitionable), &r)
	defer opacity_destroy(&back)
	testing.expect(t, back_ok)
	testing.expect_value(t, len(r.bytes), 0)
	expected := Opacity(.Transitionable) {
		opacity = constant(0.25),
	}
	defer opacity_destroy(&expected)
	testing.expect(t, opacity_equal(&back, &expected))
}

@(test)
property__stage__tests__an_evaluated_paint_set_crosses_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint := Opacity(.Transitionable) {
		opacity = constant(0.25),
	}
	defer opacity_destroy(&paint)
	transitioning := opacity_untransitioned(&paint)
	defer opacity_destroy(&transitioning)
	params := parameters_at(10.0, 0)
	defer property_evaluation_parameters_destroy(&params)
	possibly_evaluated := opacity_evaluate(&transitioning, &params)
	defer opacity_destroy(&possibly_evaluated)

	w := mln_wire.writer_make()
	wire_write(&possibly_evaluated, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	if !testing.expect_value(t, err, nil) {
		return
	}

	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	back, back_ok := wire_read(Opacity(.Possibly_Evaluated), &r)
	defer opacity_destroy(&back)
	testing.expect(t, back_ok)
	testing.expect_value(t, len(r.bytes), 0)
	expected := Evaluated(f32)(f32(0.25))
	testing.expect(t, evaluated_equal(&back.opacity, &expected))
}

// derive(PropertySet(layout))
@(private = "package")
Wire_Layout :: struct($S: Stage = .Unevaluated) {
	miter_limit: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"2.0"`,
}

@(test)
property__stage__tests__a_layout_set_of_constants_crosses_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Wire_Layout(.Unevaluated) {
		miter_limit = Property_Value(f32)(f32(4.0)),
	}
	defer wire_layout_destroy(&layout)

	w := mln_wire.writer_make()
	wire_write(&layout, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	if !testing.expect_value(t, err, nil) {
		return
	}

	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	back, back_ok := wire_read(Wire_Layout(.Unevaluated), &r)
	defer wire_layout_destroy(&back)
	testing.expect(t, back_ok)
	testing.expect_value(t, len(r.bytes), 0)
	expected := Wire_Layout(.Unevaluated) {
		miter_limit = Property_Value(f32)(f32(4.0)),
	}
	defer wire_layout_destroy(&expected)
	testing.expect(t, wire_layout_equal(&back, &expected))
}

// derive(PropertySet(paint))
@(private = "package")
Cross_Faded_Image_Paint :: struct($S: Stage = .Transitionable) {
	pattern: intrinsics.type_field_type(
		Of(Expression_Image),
		STAGE[S],
	) `property:"cross_faded" default:"Expression_Image{}"`,
}

@(test)
property__stage__tests__a_cross_faded_image_fades_from_the_lower_integer_zoom_s_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint := Cross_Faded_Image_Paint(.Transitionable) {
		pattern = {value = parsed(Expression_Image, `["step", ["zoom"], "low", 10, "high"]`)},
	}
	defer cross_faded_image_paint_destroy(&paint)

	transitioning := cross_faded_image_paint_untransitioned(&paint)
	defer cross_faded_image_paint_destroy(&transitioning)
	params := parameters_at(10.5, 0)
	defer property_evaluation_parameters_destroy(&params)
	possibly_evaluated := cross_faded_image_paint_evaluate(&transitioning, &params)
	defer cross_faded_image_paint_destroy(&possibly_evaluated)

	faded := Evaluated(Expression_Image)(
	Faded(Expression_Image){from = expression_image_make("low"), to = expression_image_make("high")},
	)
	defer evaluated_destroy(&faded)
	testing.expectf(t, evaluated_equal(&possibly_evaluated.pattern, &faded), "%v", possibly_evaluated.pattern)
}

// derive(PropertySet(paint))
@(private = "package")
Dash_Array_Paint :: struct($S: Stage = .Transitionable) {
	dasharray: intrinsics.type_field_type(
		Of([dynamic]f32),
		STAGE[S],
	) `property:"cross_faded_or_data_driven" default:"{}"`,
}

@(test)
property__stage__tests__a_dash_array_that_doesnt_read_the_feature_cross_fades :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint := Dash_Array_Paint(.Transitionable) {
		dasharray = {value = parsed([dynamic]f32, `["step", ["zoom"], ["literal", [1, 2]], 10, ["literal", [3, 4]]]`)},
	}
	defer dash_array_paint_destroy(&paint)

	transitioning := dash_array_paint_untransitioned(&paint)
	defer dash_array_paint_destroy(&transitioning)
	params := parameters_at(10.5, 0)
	defer property_evaluation_parameters_destroy(&params)
	possibly_evaluated := dash_array_paint_evaluate(&transitioning, &params)
	defer dash_array_paint_destroy(&possibly_evaluated)

	faded := Evaluated([dynamic]f32)(
	Faded([dynamic]f32){from = slice.clone_to_dynamic([]f32{1.0, 2.0}), to = slice.clone_to_dynamic([]f32{3.0, 4.0})},
	)
	defer evaluated_destroy(&faded)
	testing.expectf(t, evaluated_equal(&possibly_evaluated.dasharray, &faded), "%v", possibly_evaluated.dasharray)
}

@(test)
property__stage__tests__a_derived_value_takes_no_room_as_the_style_sets_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, size_of(intrinsics.type_field_type(Derived(f32), STAGE[Stage.Transitionable])), 0)
}

// derive(PropertySet(paint))
@(private = "package")
Integer_Zoom_Derived_Width :: struct($S: Stage = .Transitionable) {
	width:       intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"1.0"`,
	floor_width: intrinsics.type_field_type(
		Derived(f32),
		STAGE[S],
	) `property:"integer_zoom,derived_from=width" default:"1.0"`,
}

@(test)
property__stage__tests__an_integer_zoom_value_derived_from_another_evaluates_its_source_at_the_integer_zoom_below :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	paint := Integer_Zoom_Derived_Width(.Transitionable) {
		width = {value = parsed(f32, `["step", ["zoom"], 1, 10.5, 2]`)},
	}
	defer integer_zoom_derived_width_destroy(&paint)

	transitioning := integer_zoom_derived_width_untransitioned(&paint)
	defer integer_zoom_derived_width_destroy(&transitioning)
	params := parameters_at(10.7, 0)
	defer property_evaluation_parameters_destroy(&params)
	possibly_evaluated := integer_zoom_derived_width_evaluate(&transitioning, &params)
	defer integer_zoom_derived_width_destroy(&possibly_evaluated)

	two := Evaluated(f32)(f32(2.0))
	testing.expect(t, evaluated_equal(&possibly_evaluated.width, &two))
	one := Evaluated(f32)(f32(1.0))
	testing.expect(t, evaluated_equal(&possibly_evaluated.floor_width, &one))
}

// derive(PropertySet(paint))
@(private = "package")
Derived_Transition_Width :: struct($S: Stage = .Transitionable) {
	width:       intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"1.0"`,
	floor_width: intrinsics.type_field_type(
		Derived(f32),
		STAGE[S],
	) `property:"integer_zoom,derived_from=width" default:"1.0"`,
}

@(test)
property__stage__tests__a_derived_value_transitions_with_its_source_s_transition_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	prior := Derived_Transition_Width(.Transitionable) {
		width = constant(0.0),
	}
	defer derived_transition_width_destroy(&prior)
	paint := Derived_Transition_Width(.Transitionable) {
		width = Transitionable_Value(Property_Value(f32)) {
			value = Property_Value(f32)(f32(2.0)),
			options = Property_Transition{duration = 2 * time.Second},
		},
	}
	defer derived_transition_width_destroy(&paint)
	transition := one_second_transition()
	defer transition_parameters_destroy(&transition)
	transitioning := derived_transition_width_transitioned(
		&paint,
		&transition,
		derived_transition_width_untransitioned(&prior),
	)
	defer derived_transition_width_destroy(&transitioning)

	// At 1000 ms, a 1 s default transition would have finished (2.0), whereas
	// the 2 s per-property transition is halfway (1.0) for both fields.
	params := parameters_at(10.0, 1000)
	defer property_evaluation_parameters_destroy(&params)
	mid := derived_transition_width_evaluate(&transitioning, &params)
	defer derived_transition_width_destroy(&mid)
	one := Evaluated(f32)(f32(1.0))
	testing.expect(t, evaluated_equal(&mid.width, &one))
	testing.expect(t, evaluated_equal(&mid.floor_width, &one))
}

// derive(PropertySet(layout))
@(private = "package")
Feature_Layout :: struct($S: Stage = .Unevaluated) {
	miter_limit: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"2.0"`,
}

@(test)
property__stage__tests__a_layout_value_that_reads_the_feature_evaluates_for_each_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Feature_Layout(.Unevaluated) {
		miter_limit = parsed(f32, `["get", "miter"]`),
	}
	defer feature_layout_destroy(&layout)
	feature := stub_geometry_tile_feature_make(
		sorted_map_from_slices(
			[]string{strings.clone("miter")},
			[]Feature_Value{f64(7.0)},
			value_object_destroy_key,
			value_object_destroy_value,
		),
	)
	defer stub_geometry_tile_feature_destroy(&feature)

	params := parameters_at(10.0, 0)
	defer property_evaluation_parameters_destroy(&params)
	possibly_evaluated := feature_layout_evaluate(&layout, &params)
	defer feature_layout_destroy(&possibly_evaluated)
	cx := Evaluation_Context {
		zoom    = 10.0,
		feature = &feature.geometry_tile_feature,
	}
	miter_limit := evaluated_evaluate(&possibly_evaluated.miter_limit, &cx)

	testing.expect_value(t, miter_limit, 7.0)
}

// derive(PropertySet(layout))
@(private = "package")
Integer_Zoom_Layout :: struct($S: Stage = .Unevaluated) {
	step: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"integer_zoom" default:"0.0"`,
}

@(test)
property__stage__tests__an_integer_zoom_layout_value_evaluates_at_the_integer_zoom_below :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Integer_Zoom_Layout(.Unevaluated) {
		step = parsed(f32, `["step", ["zoom"], 1, 10.5, 2]`),
	}
	defer integer_zoom_layout_destroy(&layout)

	params := parameters_at(10.7, 0)
	defer property_evaluation_parameters_destroy(&params)
	possibly_evaluated := integer_zoom_layout_evaluate(&layout, &params)
	defer integer_zoom_layout_destroy(&possibly_evaluated)

	one := Evaluated(f32)(f32(1.0))
	testing.expect(t, evaluated_equal(&possibly_evaluated.step, &one))
}

// derive(PropertySet(layout))
@(private = "package")
Global_State_Layout :: struct($S: Stage = .Unevaluated) {
	sort_key: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"0.0"`,
}

@(test)
property__stage__tests__a_layout_value_reads_the_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Global_State_Layout(.Unevaluated) {
		sort_key = parsed(f32, `["global-state", "key"]`),
	}
	defer global_state_layout_destroy(&layout)
	params := parameters_at(10.0, 0)
	defer property_evaluation_parameters_destroy(&params)
	global_state_map := sorted_map_from_slices(
		[]string{strings.clone("key")},
		[]Feature_Value{f64(3.0)},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	params.global_state = support.arc_create(
		Shared_Global_State_Map{global_state_map = global_state_map},
		shared_global_state_map_destroy,
	)

	possibly_evaluated := global_state_layout_evaluate(&layout, &params)
	defer global_state_layout_destroy(&possibly_evaluated)

	three := Evaluated(f32)(f32(3.0))
	testing.expect(t, evaluated_equal(&possibly_evaluated.sort_key, &three))
}

// derive(PropertySet(layout))
@(private = "package")
Constants_Mask_Layout :: struct($S: Stage = .Unevaluated) {
	miter_limit: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"2.0"`,
	offset:      intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"constant" default:"0.0"`,
	sort_key:    intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"0.0"`,
}

@(test)
property__stage__tests__a_layout_set_s_constants_mask_clears_the_bit_of_a_value_that_reads_the_feature :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layout := Constants_Mask_Layout(.Unevaluated) {
		miter_limit = parsed(f32, `["get", "miter"]`),
		offset      = Property_Value(f32)(f32(1.0)),
		sort_key    = Property_Value(f32)(f32(1.0)),
	}
	defer constants_mask_layout_destroy(&layout)

	params := parameters_at(10.0, 0)
	defer property_evaluation_parameters_destroy(&params)
	possibly_evaluated := constants_mask_layout_evaluate(&layout, &params)
	defer constants_mask_layout_destroy(&possibly_evaluated)

	testing.expect_value(t, constants_mask_layout_constants_mask(&possibly_evaluated), 0b10)
}

// The properties of the paint set `P`, in slot order. Panics if the table
// doesn't join. Free the result with `delete`.
paint_entries :: proc($P: typeid) -> []Property_Info {
	layout := SET_TABLE_EMPTY
	table, err := property_table_joined(paint_set_table(P), &layout)
	if message, failed := err.?; failed {
		fmt.panicf("%s", message)
	}
	return collect_entries(&table)
}

// The properties of the layout set `L`, in slot order. Panics if the table
// doesn't join. Free the result with `delete`.
layout_entries :: proc($L: typeid) -> []Property_Info {
	paint := SET_TABLE_EMPTY
	table, err := property_table_joined(&paint, layout_set_table(L))
	if message, failed := err.?; failed {
		fmt.panicf("%s", message)
	}
	return collect_entries(&table)
}

// The entries of a table, paint and layout, as a list.
collect_entries :: proc(table: ^Property_Table) -> []Property_Info {
	entries: [dynamic]Property_Info
	it := property_table_iter(table)
	for info in property_table_iter_next(&it) {
		append(&entries, info^)
	}
	return entries[:]
}

// derive(PropertySet(paint))
@(private = "package")
Field_Name_Paint :: struct($S: Stage = .Transitionable) {
	line_gap_width: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"constant" default:"1.0"`,
}

@(test)
property__stage__tests__a_property_s_name_is_its_field_s_with_each_underscore_a_dash :: proc(t: ^testing.T) {
	testkit.begin(t)
	entries := paint_entries(Field_Name_Paint(.Transitionable))
	defer delete(entries, context.allocator)
	expected := []Property_Info{property_info_interpolated(Property_Info{name = "line-gap-width", scope = .Paint})}
	testing.expectf(t, slice.equal(entries, expected), "%v", entries)
}

// derive(PropertySet(paint))
@(private = "package")
Name_Attribute_Paint :: struct($S: Stage = .Transitionable) {
	light_intensity: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"name=intensity,constant" default:"0.5"`,
}

@(test)
property__stage__tests__the_name_attribute_gives_a_property_s_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	entries := paint_entries(Name_Attribute_Paint(.Transitionable))
	defer delete(entries, context.allocator)
	expected := []Property_Info{property_info_interpolated(Property_Info{name = "intensity", scope = .Paint})}
	testing.expectf(t, slice.equal(entries, expected), "%v", entries)
}

// derive(PropertySet(layout))
@(private = "package")
Value_Type_Interpolated_Layout :: struct($S: Stage = .Unevaluated) {
	line_miter_limit: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"constant" default:"2.0"`,
	line_cap:         intrinsics.type_field_type(Of(Line_Cap_Type), STAGE[S]) `property:"constant" default:".Butt"`,
}

@(test)
property__stage__tests__a_property_is_interpolated_as_its_value_type_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	entries := layout_entries(Value_Type_Interpolated_Layout(.Unevaluated))
	defer delete(entries, context.allocator)
	expected := []Property_Info {
		property_info_interpolated(Property_Info{name = "line-miter-limit", scope = .Layout}),
		Property_Info{name = "line-cap", scope = .Layout},
	}
	testing.expectf(t, slice.equal(entries, expected), "%v", entries)
}

// derive(PropertySet(layout))
@(private = "package")
Interpolated_False_Layout :: struct($S: Stage = .Unevaluated) {
	line_sort_key: intrinsics.type_field_type(
		Of(f32),
		STAGE[S],
	) `property:"data_driven,interpolated=false" default:"0.0"`,
}

@(test)
property__stage__tests__interpolated_false_overrides_the_value_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	entries := layout_entries(Interpolated_False_Layout(.Unevaluated))
	defer delete(entries, context.allocator)
	expected := []Property_Info{property_info_data_driven(Property_Info{name = "line-sort-key", scope = .Layout})}
	testing.expectf(t, slice.equal(entries, expected), "%v", entries)
}

// derive(PropertySet(paint))
@(private = "package")
Flags_Paint :: struct($S: Stage = .Transitionable) {
	text_opacity: intrinsics.type_field_type(
		Of(f32),
		STAGE[S],
	) `property:"tokens,overridable,elevation,interpolated=false" default:"1.0"`,
}

@(test)
property__stage__tests__the_tokens_overridable_and_elevation_attributes_set_their_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	entries := paint_entries(Flags_Paint(.Transitionable))
	defer delete(entries, context.allocator)
	expected := []Property_Info {
		property_info_elevation(
			property_info_overridable(property_info_tokens(Property_Info{name = "text-opacity", scope = .Paint})),
		),
	}
	testing.expectf(t, slice.equal(entries, expected), "%v", entries)
}

// derive(PropertySet(paint))
@(private = "package")
Cross_Faded_Table_Paint :: struct($S: Stage = .Transitionable) {
	background_pattern: intrinsics.type_field_type(
		Of(Expression_Image),
		STAGE[S],
	) `property:"cross_faded" default:"Expression_Image{}"`,
	fill_pattern:       intrinsics.type_field_type(
		Of(Expression_Image),
		STAGE[S],
	) `property:"cross_faded_data_driven" default:"Expression_Image{}"`,
	line_dasharray:     intrinsics.type_field_type(
		Of([dynamic]f32),
		STAGE[S],
	) `property:"cross_faded_or_data_driven" default:"{}"`,
}

@(test)
property__stage__tests__a_cross_faded_property_that_can_read_the_feature_is_cross_faded_in_the_table :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	entries := paint_entries(Cross_Faded_Table_Paint(.Transitionable))
	defer delete(entries, context.allocator)
	expected := []Property_Info {
		Property_Info{name = "background-pattern", scope = .Paint},
		property_info_cross_faded(property_info_data_driven(Property_Info{name = "fill-pattern", scope = .Paint})),
		property_info_cross_faded(property_info_data_driven(Property_Info{name = "line-dasharray", scope = .Paint})),
	}
	testing.expectf(t, slice.equal(entries, expected), "%v", entries)
}

// derive(PropertySet(paint))
@(private = "package")
Derived_Table_Paint :: struct($S: Stage = .Transitionable) {
	line_width:       intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"1.0"`,
	line_floor_width: intrinsics.type_field_type(
		Derived(f32),
		STAGE[S],
	) `property:"integer_zoom,derived_from=line_width" default:"1.0"`,
}

@(test)
property__stage__tests__a_derived_value_has_no_entry_in_the_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	entries := paint_entries(Derived_Table_Paint(.Transitionable))
	defer delete(entries, context.allocator)
	expected := []Property_Info {
		property_info_interpolated(property_info_data_driven(Property_Info{name = "line-width", scope = .Paint})),
	}
	testing.expectf(t, slice.equal(entries, expected), "%v", entries)
}

// derive(PropertySet(paint))
@(private = "package")
Slots_Paint :: struct($S: Stage = .Transitionable) {
	line_width:   intrinsics.type_field_type(Of(f32), STAGE[S]) `default:"1.0"`,
	line_blur:    intrinsics.type_field_type(Of(f32), STAGE[S]) `default:"0.0"`,
	line_opacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:"1.0"`,
}

@(test)
property__stage__tests__a_set_s_table_finds_each_property_by_name_in_its_field_s_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := SET_TABLE_EMPTY
	table, err := property_table_joined(paint_set_table(Slots_Paint(.Transitionable)), &layout)
	if !testing.expect_value(t, err, nil) {
		return
	}

	Case :: struct {
		name: string,
		slot: int,
	}
	for c in ([?]Case{{"line-width", 0}, {"line-blur", 1}, {"line-opacity", 2}}) {
		slot, found := property_table_find(&table, c.name, nil)
		testing.expectf(t, found && slot == c.slot, "%s: %v, %v", c.name, slot, found)
	}
}

// How many times the default ran of the set of
// `an_unevaluated_layout_property_skips_bucket_evaluation_and_wire`. No other
// test reads or writes it.
@(private = "package")
unevaluated_layout_default_calls: int

// The default of `Unevaluated_Layout`'s
// `groups`, which counts its calls. Free the result with `delete` of each
// string, then of the array.
@(private = "package")
counted_default_groups :: proc() -> [dynamic]string {
	sync.atomic_add_explicit(&unevaluated_layout_default_calls, 1, .Relaxed)
	groups := make([dynamic]string)
	append(&groups, strings.clone("default"))
	return groups
}

// derive(PropertySet(layout))
@(private = "package")
Unevaluated_Layout :: struct($S: Stage = .Unevaluated) {
	groups: intrinsics.type_field_type(Unevaluated([dynamic]string), STAGE[S]) `default:"counted_default_groups()"`,
}

@(test)
property__stage__tests__an_unevaluated_layout_property_skips_bucket_evaluation_and_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	pins := make([dynamic]string)
	append(&pins, strings.clone("pins"))
	layout := Unevaluated_Layout(.Unevaluated) {
		groups = Property_Value([dynamic]string)(pins),
	}
	defer unevaluated_layout_destroy(&layout)

	w := mln_wire.writer_make()
	wire_write(&layout, &w)
	unevaluated_bytes, unevaluated_err := mln_wire.writer_finish(w)
	defer delete(unevaluated_bytes)
	if !testing.expect_value(t, unevaluated_err, nil) {
		return
	}
	r := mln_wire.Reader {
		bytes = unevaluated_bytes[:],
	}
	back, back_ok := wire_read(Unevaluated_Layout(.Unevaluated), &r)
	defer unevaluated_layout_destroy(&back)
	testing.expect(t, back_ok)
	testing.expect_value(t, len(r.bytes), 0)
	testing.expect(t, unevaluated_layout_equal(&back, &layout))

	params := parameters_at(10.0, 0)
	defer property_evaluation_parameters_destroy(&params)
	evaluated := unevaluated_layout_evaluate(&layout, &params)
	defer unevaluated_layout_destroy(&evaluated)
	testing.expect_value(t, sync.atomic_load_explicit(&unevaluated_layout_default_calls, .Relaxed), 0)

	w = mln_wire.writer_make()
	wire_write(&evaluated, &w)
	evaluated_bytes, evaluated_err := mln_wire.writer_finish(w)
	defer delete(evaluated_bytes)
	if !testing.expect_value(t, evaluated_err, nil) {
		return
	}
	testing.expect_value(t, len(evaluated_bytes), 0)
	r = {
		bytes = evaluated_bytes[:],
	}
	evaluated_back, evaluated_back_ok := wire_read(Unevaluated_Layout(.Possibly_Evaluated), &r)
	defer unevaluated_layout_destroy(&evaluated_back)
	testing.expect(t, evaluated_back_ok)
	testing.expect(t, unevaluated_layout_equal(&evaluated_back, &evaluated))
}
