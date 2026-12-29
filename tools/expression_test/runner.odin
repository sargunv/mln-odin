package mln_tools_expression_test

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// How one test went. Free it with `test_run_output_destroy`.
Test_Run_Output :: struct {
	id:               string, // Owned.
	passed:           bool,
	text:             string, // Owned.
	expression:       string, // Owned.
	serialized:       string, // Owned.
	// When the test fails only because some inputs evaluate differently,
	// their indices in the fixture's `inputs`; empty otherwise.
	failed_inputs:    [dynamic]int, // Owned.
	// The inputs whose typed evaluation (`mln_style.expr_evaluate_typed`)
	// disagrees with `mln_style.expr_evaluate`, described.
	typed_mismatches: [dynamic]string, // Owned, with its strings.
	allocator:        runtime.Allocator, // Of the strings and arrays above.
}

// An output that didn't pass, whose strings and arrays come from `allocator`.
@(private, require_results)
test_run_output_default :: proc(allocator: runtime.Allocator) -> Test_Run_Output {
	return Test_Run_Output {
		failed_inputs = make([dynamic]int, allocator),
		typed_mismatches = make([dynamic]string, allocator),
		allocator = allocator,
	}
}

test_run_output_destroy :: proc(self: ^Test_Run_Output) {
	delete(self.id, self.allocator)
	delete(self.text, self.allocator)
	delete(self.expression, self.allocator)
	delete(self.serialized, self.allocator)
	delete(self.failed_inputs)
	for mismatch in self.typed_mismatches {
		delete(mismatch, self.allocator)
	}
	delete(self.typed_mismatches)
	self^ = {}
}

// The tests of a run, by how they ended. Free it with `test_stats_destroy`.
Test_Stats :: struct {
	passed:  [dynamic]Test_Run_Output, // Owned, with its items.
	failed:  [dynamic]Test_Run_Output, // Owned, with its items.
	// Tests that didn't parse or panicked.
	errored: [dynamic]Test_Run_Output, // Owned, with its items.
}

test_stats_destroy :: proc(self: ^Test_Stats) {
	for tests in ([?][dynamic]Test_Run_Output{self.passed, self.failed, self.errored}) {
		support.destroy_all(tests[:], test_run_output_destroy)
		delete(tests)
	}
	self^ = {}
}

@(require_results)
test_stats_test_count :: proc(self: ^Test_Stats) -> int {
	return len(self.passed) + len(self.failed) + len(self.errored)
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
simple_diff :: proc(result, expected: ^mln_style.Feature_Value, allocator := context.allocator) -> string {
	result_tokens := strings.split(to_json(result, context.temp_allocator), "\n", context.temp_allocator)
	expected_tokens := strings.split(to_json(expected, context.temp_allocator), "\n", context.temp_allocator)
	max_length := max(len(result_tokens), len(expected_tokens))
	diff := strings.builder_make(allocator)
	flush :: proc(tokens: []string, pos: int, out: ^strings.Builder, separator: string) {
		for token in tokens[pos:] {
			strings.write_string(out, separator)
			strings.write_string(out, token)
			strings.write_byte(out, '\n')
		}
	}

	for i in 0 ..< max_length {
		if len(result_tokens) <= i {
			flush(expected_tokens, i, &diff, "-")
			break
		}

		if len(expected_tokens) <= i {
			flush(result_tokens, i, &diff, "+")
			break
		}

		if result_tokens[i] == expected_tokens[i] {
			fmt.sbprintf(&diff, "%s\n", result_tokens[i])
		} else {
			fmt.sbprintf(&diff, "-%s\n+%s\n", expected_tokens[i], result_tokens[i])
		}
	}
	return strings.to_string(diff)
}

// The indices of the inputs whose outputs differ from the expected ones. Not ok
// when the outputs don't line up with them, as when only one of the two is nil.
// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
differing_inputs :: proc(
	outputs, expected: ^mln_style.Feature_Value,
	is_color: bool,
	allocator := context.allocator,
) -> (
	inputs: []int,
	ok: bool,
) {
	if outputs == nil || expected == nil {
		return nil, outputs == expected
	}
	actual_values := (&outputs.([dynamic]mln_style.Feature_Value)) or_return
	expected_values := (&expected.([dynamic]mln_style.Feature_Value)) or_return
	if len(actual_values) != len(expected_values) {
		return nil, false
	}
	equal := color_output_equal if is_color else deep_equal
	differing := make([dynamic]int, allocator)
	for &value, i in actual_values {
		if !equal(&value, &expected_values[i]) {
			append(&differing, i)
		}
	}
	return differing[:], true
}

// Replaces `actual`, a string from `allocator`, with a copy of `expected`
// from it when both name an array type.
@(private = "file")
rewrite_roundtripped_type :: proc(expected: string, actual: ^string, allocator: runtime.Allocator) {
	if strings.has_prefix(expected, "array") && strings.has_prefix(actual^, "array") {
		delete(actual^, allocator)
		actual^ = strings.clone(expected, allocator)
	}
}

// Whether a typed evaluation agrees with the value one: the same value
// wherever that is a value of the expression's type (NaN equal to NaN),
// the same error for an error, and an error for a value of another type.
@(private = "file", require_results)
typed_agrees :: proc(expression: ^mln_style.Expr, value, typed: ^mln_style.Evaluation_Result) -> bool {
	switch {
	case value.err == nil && typed.err == nil:
		if mln_style.expression_value_equal(&value.value, &typed.value) {
			return true
		}
		a, a_number := value.value.(f64)
		b, b_number := typed.value.(f64)
		return a_number && b_number && math.is_nan(a) && math.is_nan(b)
	case value.err == nil && typed.err != nil:
		value_type := mln_style.type_of_(&value.value, context.temp_allocator)
		expression_type := mln_style.expr_ty(expression, context.temp_allocator)
		return !mln_style.type_equal(&value_type, &expression_type)
	case value.err != nil && typed.err != nil:
		return mln_style.evaluation_error_equal(value.err, typed.err)
	}
	return false
}

// Writes `Ok(Number(1.0))` or `Err(EvaluationError("..."))`.
@(private = "file")
evaluation_result_debug_format :: proc(b: ^strings.Builder, result: ^mln_style.Evaluation_Result) {
	if result.err != nil {
		strings.write_string(b, "Err(")
		mln_style.evaluation_error_debug_format(b, result.err)
	} else {
		strings.write_string(b, "Ok(")
		mln_style.expression_value_debug_format(b, &result.value)
	}
	strings.write_byte(b, ')')
}

// Evaluates `expression` for each input, recording the outputs in `result`
// and the inputs whose typed evaluation disagrees in `typed_mismatches`.
// What it records is from `result.allocator` and the allocator of
// `typed_mismatches`.
@(private = "file")
evaluate_expression :: proc(
	data_inputs: []Input,
	global_state: ^mln_style.Global_State_Map,
	expression: ^mln_style.Expr,
	result: ^Test_Result,
	typed_mismatches: ^[dynamic]string,
) {
	allocator := result.allocator
	outputs := make([dynamic]mln_style.Feature_Value, allocator)
	for &input, i in data_inputs {
		camera: Maybe(mln_style.Camera_Context)
		if input.pitch != nil || input.bearing != nil {
			camera = mln_style.Camera_Context {
				zoom    = input.zoom.? or_else 0.0,
				pitch   = input.pitch.? or_else 0.0,
				bearing = input.bearing.? or_else 0.0,
			}
		}
		canonical, _ := &input.canonical.?
		feature_state, _ := &input.feature_state.?
		cx := mln_style.Evaluation_Context {
			zoom                 = input.zoom,
			color_ramp_parameter = input.heatmap_density,
			available_images     = &input.available_images,
			canonical            = canonical,
			feature_state        = feature_state,
			global_state         = global_state,
			camera               = camera,
			distance_from_camera = input.distance_from_camera,
			elevation            = input.elevation,
		}
		view := mln_style.geo_json_feature_placed(&input.feature, cx)
		defer mln_style.geo_json_feature_destroy(&view)
		cx = mln_style.evaluation_context_with_geo_json_feature(cx, &view)
		evaluation_result, typed: mln_style.Evaluation_Result
		evaluation_result.value, evaluation_result.err = mln_style.expr_evaluate(expression, &cx, allocator)
		typed.value, typed.err = mln_style.expr_evaluate_typed(expression, &cx, allocator)
		defer mln_style.expression_value_destroy(&typed.value, allocator)
		defer mln_style.expression_value_destroy(&evaluation_result.value, allocator)
		if !typed_agrees(expression, &evaluation_result, &typed) {
			b := strings.builder_make(typed_mismatches.allocator)
			fmt.sbprintf(&b, "input %d: evaluate ", i)
			evaluation_result_debug_format(&b, &evaluation_result)
			strings.write_string(&b, ", typed ")
			evaluation_result_debug_format(&b, &typed)
			append(typed_mismatches, strings.to_string(b))
		}
		if evaluation_result.err != nil {
			error := value_object_make(allocator)
			message := mln_style.evaluation_error_message(evaluation_result.err)
			value_object_set(&error, "error", mln_style.feature_value_from_string(message, allocator))
			append(&outputs, mln_style.feature_value_from_object(error, allocator))
		} else {
			append(&outputs, expression_value_to_value(&evaluation_result.value, allocator))
		}
	}
	maybe_value_set(&result.outputs, outputs, allocator)
}

// Runs the test `data`, whose `result` and `recompiled` it fills.
//
// Fails where `parse_expression` or `to_document` does; the error text lives in
// temp memory. Returns memory from `allocator`; free it with
// `test_run_output_destroy`.
@(private, require_results)
run_expression_test :: proc(
	data: ^Test_Data,
	id: string,
	allocator := context.allocator,
) -> (
	output: Test_Run_Output,
	err: Maybe(string),
) {
	output = test_run_output_default(allocator)
	output.id = strings.clone(id, allocator)
	null: mln_style.Feature_Value = mln_style.Feature_Value_Null{}

	// Parse expression
	document_expression := serde_json.value_index(data.document, "expression")
	spec, _ := &data.spec.?
	parsed_expression, parsed, parse_err := parse_expression(&document_expression, spec, &data.result, allocator)
	if parse_err != nil {
		test_run_output_destroy(&output)
		return {}, parse_err
	}
	defer support.arc_release(parsed_expression)
	output.expression = to_json(value_or(maybe_value_as_ref(&data.result.expression), &null), allocator)

	// Evaluate expression
	if parsed {
		evaluate_expression(
			data.inputs[:],
			&data.global_state,
			&parsed_expression.expr,
			&data.result,
			&output.typed_mismatches,
		)
		serialized := value_or(maybe_value_as_ref(&data.result.serialized), &null)
		output.serialized = to_json(serialized, allocator)

		// round trip
		document, document_err := to_document(serialized, allocator)
		if document_err != nil {
			test_run_output_destroy(&output)
			return {}, document_err
		}
		defer serde_json.value_destroy(&document, allocator)
		recompiled_expression, recompiled, recompile_err := parse_expression(
			&document,
			spec,
			&data.recompiled,
			allocator,
		)
		if recompile_err != nil {
			test_run_output_destroy(&output)
			return {}, recompile_err
		}
		if recompiled {
			defer support.arc_release(recompiled_expression)
			evaluate_expression(
				data.inputs[:],
				&data.global_state,
				&recompiled_expression.expr,
				&data.recompiled,
				&output.typed_mismatches,
			)
			rewrite_roundtripped_type(
				data.expected.compiled.serialized_type,
				&data.recompiled.compiled.serialized_type,
				data.recompiled.compiled.allocator,
			)
		}
	}

	// The fixtures hold every number to 6 significant figures; colors here also
	// absorb the rounding of mln-rs's f32 channels (`color_output_equal`).
	is_color :=
		data.expected.compiled.serialized_type == "color" || data.expected.compiled.serialized_type == "colorArray"
	result_outputs := maybe_value_as_ref(&data.result.outputs)
	expected_outputs := maybe_value_as_ref(&data.expected.outputs)
	recompiled_outputs := maybe_value_as_ref(&data.recompiled.outputs)
	result_serialized := maybe_value_as_ref(&data.result.serialized)
	expected_serialized := maybe_value_as_ref(&data.expected.serialized)
	compile_ok := compiled_equal(&data.result.compiled, &data.expected.compiled)
	eval_diff, eval_comparable := differing_inputs(result_outputs, expected_outputs, is_color, context.temp_allocator)
	eval_ok := compile_ok && eval_comparable && len(eval_diff) == 0

	recompile_ok := true
	round_trip_ok := true
	serialization_ok := true
	round_trip_diff: []int
	round_trip_comparable := true

	if data.expected.compiled.success {
		// The style spec's tests don't expect a serialization; mln-rs's own
		// may.
		serialization_ok =
			compile_ok && (expected_serialized == nil || deep_equal_opt(result_serialized, expected_serialized))
		recompile_ok = compile_ok && compiled_equal(&data.recompiled.compiled, &data.expected.compiled)
		round_trip_diff, round_trip_comparable = differing_inputs(
			recompiled_outputs,
			expected_outputs,
			is_color,
			context.temp_allocator,
		)
		round_trip_ok = recompile_ok && round_trip_comparable && len(round_trip_diff) == 0
	}

	output.passed = compile_ok && eval_ok && recompile_ok && round_trip_ok && serialization_ok
	only_inputs := compile_ok && recompile_ok && serialization_ok && eval_comparable && round_trip_comparable
	if !output.passed && only_inputs {
		append(&output.failed_inputs, ..eval_diff)
		append(&output.failed_inputs, ..round_trip_diff)
		support.sort_unstable(output.failed_inputs[:])
		resize(&output.failed_inputs, len(slice.unique(output.failed_inputs[:])))
	}

	text := strings.builder_make(allocator)
	if !compile_ok {
		result_compiled := compiled_to_value(&data.result.compiled, context.temp_allocator)
		expected_compiled := compiled_to_value(&data.expected.compiled, context.temp_allocator)
		write_difference(&text, "Compiled expression difference:", &result_compiled, &expected_compiled)
	}

	if compile_ok && !serialization_ok {
		write_difference(
			&text,
			"Serialized expression difference:",
			value_or(expected_serialized, &null),
			value_or(result_serialized, &null),
		)
	}

	if compile_ok && !recompile_ok {
		recompiled_compiled := compiled_to_value(&data.recompiled.compiled, context.temp_allocator)
		expected_compiled := compiled_to_value(&data.expected.compiled, context.temp_allocator)
		write_difference(&text, "Recompiled expression difference:", &recompiled_compiled, &expected_compiled)
	}

	if compile_ok && !eval_ok {
		write_difference(
			&text,
			"Expression outputs difference:",
			value_or(expected_outputs, &null),
			value_or(result_outputs, &null),
		)
	}

	if recompile_ok && !round_trip_ok {
		write_difference(
			&text,
			"Roundtripped through serialize expression outputs difference:",
			value_or(expected_outputs, &null),
			value_or(recompiled_outputs, &null),
		)
	}
	output.text = strings.to_string(text)

	return output, nil
}

// Writes the title and the diff, each with a line's end.
@(private = "file")
write_difference :: proc(text: ^strings.Builder, title: string, result, expected: ^mln_style.Feature_Value) {
	fmt.sbprintf(text, "%s\n%s\n", title, simple_diff(result, expected, context.temp_allocator))
}

@(private = "file", require_results)
value_or :: proc(value, default_: ^mln_style.Feature_Value) -> ^mln_style.Feature_Value {
	return value if value != nil else default_
}
