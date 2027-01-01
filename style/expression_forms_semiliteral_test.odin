#+test
#+private file
package mln_style

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Elements that are neither expressions nor literals, and elements that
// don't make the type or the top-level zoom a property needs.
@(test)
expression__forms__semiliteral__tests__invalid_elements_are_parse_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	for json in ([]string{`["semiliteral", [[1, 2]]]`, `["semiliteral", [{}]]`}) {
		document, err := serde_json.from_str(json)
		if err != nil {
			testing.fail_now(t, json)
		}
		defer serde_json.value_destroy(&document)
		functions := functions_with_builtins()
		ctx := parsing_context_make(functions)
		support.arc_release(functions)
		defer parsing_context_destroy(&ctx)
		convertible := convertible_from_t(&document)
		expression, parsed := parsing_context_parse_expression(&ctx, &convertible, nil)
		if parsed {
			support.arc_release(expression)
		}
		testing.expectf(t, !parsed, "%s", json)
		testing.expectf(t, parsing_context_has_errors(&ctx), "%s", json)
	}
	for json in ([]string{`["semiliteral", [1]]`, `["semiliteral", [["zoom"], 1]]`}) {
		document, err := serde_json.from_str(json)
		if err != nil {
			testing.fail_now(t, json)
		}
		defer serde_json.value_destroy(&document)
		functions := functions_with_builtins()
		ctx := parsing_context_with_expected(functions, type_array_n(Type_Number{}, 2))
		support.arc_release(functions)
		defer parsing_context_destroy(&ctx)
		convertible := convertible_from_t(&document)
		expression, parsed := parsing_context_parse_layer_property_expression(&ctx, &convertible)
		if parsed {
			support.arc_release(expression)
		}
		testing.expectf(t, !parsed, "%s", json)
	}
}

@(test)
expression__forms__semiliteral__tests__evaluation_fails_with_the_first_failing_element :: proc(t: ^testing.T) {
	testkit.begin(t)
	document, err := serde_json.from_str(`["semiliteral", [["number", ["get", "x"]], ["error", "second"]]]`)
	if err != nil {
		testing.fail_now(t, "the document doesn't parse")
	}
	defer serde_json.value_destroy(&document)
	functions := functions_with_builtins()
	ctx := parsing_context_make(functions)
	support.arc_release(functions)
	convertible := convertible_from_t(&document)
	expression, parsed := parsing_context_parse_expression(&ctx, &convertible, nil)
	parsing_context_destroy(&ctx)
	if !parsed {
		testing.fail_now(t, "the expression doesn't parse")
	}
	defer support.arc_release(expression)
	feature := feature_default(f64, Property_Map, nil, proc(properties: ^Property_Map) {
		sorted_map_destroy(properties)
	})
	defer feature_destroy(&feature)
	value, error := evaluate_feature(&expression.expr, 0.0, &feature, nil)
	if error == nil {
		expression_value_destroy(&value)
		testing.fail_now(t, "the expression evaluates")
	}
	message := evaluation_error_message(error)
	testing.expectf(t, strings.contains(message, "number") && !strings.contains(message, "second"), "%s", message)
}

// The type a row of the golden names. Free it with `type_destroy`.
golden_type :: proc(name: string) -> (type: Type, ok: bool) {
	switch name {
	case "number":
		return Type(Type_Number{}), true
	case "string":
		return Type(Type_String{}), true
	case "boolean":
		return Type(Type_Boolean{}), true
	case "color":
		return Type(Type_Color{}), true
	case "value":
		return Type(Type_Value{}), true
	case "array":
		return type_array(Type_Value{}), true
	case "array<number, 2>":
		return type_array_n(Type_Number{}, 2), true
	case "array<string, 0>":
		return type_array_n(Type_String{}, 0), true
	case "image":
		return Type(Type_Image{}), true
	case "formatted":
		return Type(Type_Formatted{}), true
	case "numberArray":
		return Type(Type_Number_Array{}), true
	case "colorArray":
		return Type(Type_Color_Array{}), true
	case "padding":
		return Type(Type_Padding{}), true
	case "projectionDefinition":
		return Type(Type_Projection_Definition{}), true
	case "variableAnchorOffsetCollection":
		return Type(Type_Variable_Anchor_Offset_Collection{}), true
	}
	return {}, false
}

// A context that expects the type a row of the golden names. Free it with
// `parsing_context_destroy`.
golden_context :: proc(functions: ^Functions, expected_name: string) -> Parsing_Context {
	if expected, ok := golden_type(expected_name); ok {
		return parsing_context_with_expected(functions, expected)
	}
	return parsing_context_make(functions)
}

golden_text :: proc(row: serde_json.Value, name: string) -> string {
	return serde_json.value_index(row, name).(string) or_else ""
}

// Whether an evaluation gave what `results` has for state `i`:
// `{"value": <its stringify>}` or `{"error": <its message>}`.
expect_result :: proc(
	t: ^testing.T,
	results: serde_json.Value,
	i: int,
	value: ^Expression_Value,
	err: Evaluation_Error,
	what, name: string,
) {
	if lacks_locale_services(evaluation_error_message(err)) {
		return
	}
	list, _ := results.(serde_json.Array)
	result := list[0] if len(list) == 1 else list[i]
	if message, failed := serde_json.value_index(result, "error").(string); failed {
		testing.expectf(
			t,
			evaluation_error_message(err) == message,
			"%s of %s for state %d: %q, want %q",
			what,
			name,
			i,
			evaluation_error_message(err),
			message,
		)
		return
	}
	text := stringify(value, context.temp_allocator)
	testing.expectf(
		t,
		err == nil && testkit.golden_text(text, golden_text(result, "value")),
		"%s of %s for state %d: %s (%q), want %s",
		what,
		name,
		i,
		text,
		evaluation_error_message(err),
		golden_text(result, "value"),
	)
}

expect_row :: proc(t: ^testing.T, functions: ^Functions, states: []Feature_State, row: serde_json.Value) {
	expected_name := golden_text(row, "expected")
	document := serde_json.value_index(row, "document")
	name := fmt.tprintf("%s as %s", serde_json.to_string(document, context.temp_allocator), expected_name)

	ctx := golden_context(functions, expected_name)
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&document)
	e, ok := parsing_context_parse_expression(&ctx, &convertible, nil)
	defer support.arc_release(e)
	reported := parsing_context_combined_errors(&ctx, context.temp_allocator)
	if errors, failed := serde_json.value_index(row, "errors").(string); failed {
		testing.expectf(t, !ok && reported == errors, "%s: %q, want %q", name, reported, errors)
		return
	}
	if !testing.expectf(t, ok, "%s: %s", name, reported) {
		return
	}

	b := strings.builder_make(context.temp_allocator)
	expr_debug_format(&b, &e.expr)
	testing.expectf(
		t,
		testkit.golden_text(strings.to_string(b), golden_text(row, "debug")),
		"%s: %s",
		name,
		strings.to_string(b),
	)
	ty := expr_ty(&e.expr, context.temp_allocator)
	testing.expectf(t, type_to_string(&ty, context.temp_allocator) == golden_text(row, "type"), "%s: type", name)
	strings.builder_reset(&b)
	dependencies_format(&b, e.expr.deps)
	testing.expectf(t, strings.to_string(b) == golden_text(row, "dependencies"), "%s: dependencies", name)

	outputs := expr_possible_outputs(&e.expr)
	texts := make(serde_json.Array, context.temp_allocator)
	for &output in outputs {
		if value, has_value := &output.?; has_value {
			append(&texts, serde_json.Value(stringify(value, context.temp_allocator)))
			expression_value_destroy(value)
		} else {
			append(&texts, nil)
		}
	}
	delete(outputs, context.allocator)
	testing.expectf(
		t,
		serde_json.to_string(texts, context.temp_allocator) ==
		serde_json.to_string(serde_json.value_index(row, "outputs"), context.temp_allocator),
		"%s: possible outputs",
		name,
	)

	// The typed evaluation runs on a clone's wire copy.
	copy_ := shared_expr_create(e.expr)
	defer support.arc_release(copy_)
	w := mln_wire.writer_make()
	expr_write(&copy_.expr, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes_[:],
		context_ = parts[:],
	}
	read, read_ok := shared_expr_read(&r)
	defer support.arc_release(read)
	if !testing.expectf(t, write_err == nil && read_ok, "%s: %v, %s", name, write_err, mln_wire.reader_error(&r)) {
		return
	}
	// A NaN literal equals nothing.
	same := expr_equal(&e.expr, &e.expr)
	testing.expectf(
		t,
		expr_equal(&copy_.expr, &e.expr) == same && expr_equal(&read.expr, &e.expr) == same,
		"%s: its copies",
		name,
	)
	strings.builder_reset(&b)
	expr_debug_format(&b, &read.expr)
	testing.expectf(t, testkit.golden_text(strings.to_string(b), golden_text(row, "debug")), "%s: its wire copy", name)

	images := sorted_set_make(string, nil)
	defer sorted_set_destroy(&images)
	sorted_set_insert(&images, "here")
	for &state, i in states {
		cx := Evaluation_Context {
			zoom             = 3.5,
			feature_state    = &state,
			available_images = &images,
		}
		value, err := expr_evaluate(&e.expr, &cx)
		expect_result(t, serde_json.value_index(row, "evaluated"), i, &value, err, "the value", name)
		expression_value_destroy(&value)
		typed, typed_err := expr_evaluate_typed(&read.expr, &cx)
		expect_result(t, serde_json.value_index(row, "typed"), i, &typed, typed_err, "the typed value", name)
		expression_value_destroy(&typed)
	}
}

// Whether the expressions of a pair of the golden are equal, both ways.
expect_pair :: proc(t: ^testing.T, functions: ^Functions, row: serde_json.Value) {
	parse :: proc(
		functions: ^Functions,
		row: serde_json.Value,
		side, expected: string,
	) -> (
		expr: ^Shared_Expr,
		ok: bool,
	) {
		ctx := golden_context(functions, golden_text(row, expected))
		defer parsing_context_destroy(&ctx)
		document := serde_json.value_index(row, side)
		convertible := convertible_from_t(&document)
		return parsing_context_parse_expression(&ctx, &convertible, nil)
	}
	name := serde_json.to_string(row, context.temp_allocator)
	left, left_ok := parse(functions, row, "left", "leftExpected")
	defer support.arc_release(left)
	right, right_ok := parse(functions, row, "right", "rightExpected")
	defer support.arc_release(right)
	equal, _ := serde_json.value_index(row, "equal").(bool)
	testing.expectf(t, left_ok && right_ok, "%s: parses", name)
	testing.expectf(
		t,
		expr_equal(&left.expr, &right.expr) == equal && expr_equal(&right.expr, &left.expr) == equal,
		"%s",
		name,
	)
}

// The zoom curve of a layer property's expression of the golden: its errors,
// or its curve's kind, covering stops, stops and interpolation factors.
expect_curve :: proc(t: ^testing.T, functions: ^Functions, row: serde_json.Value) {
	name := serde_json.to_string(row, context.temp_allocator)
	ctx := golden_context(functions, golden_text(row, "expected"))
	defer parsing_context_destroy(&ctx)
	document := serde_json.value_index(row, "layer")
	convertible := convertible_from_t(&document)
	e, ok := parsing_context_parse_layer_property_expression(&ctx, &convertible)
	defer support.arc_release(e)
	reported := parsing_context_combined_errors(&ctx, context.temp_allocator)
	if errors, failed := serde_json.value_index(row, "errors").(string); failed {
		testing.expectf(t, !ok && reported == errors, "%s: %q", name, reported)
		return
	}
	if !testing.expectf(t, ok, "%s: %s", name, reported) {
		return
	}

	curve := find_zoom_curve_checked(&e.expr)
	b := strings.builder_make(context.temp_allocator)
	zoom_curve_debug_format(&b, curve)
	testing.expectf(
		t,
		(strings.to_string(b) if curve != nil else "None") == golden_text(row, "curve"),
		"%s: %s",
		name,
		strings.to_string(b),
	)
	ranges := [?][2]f64{{0, 3}, {-5, -4}, {4, 6}, {5, 5}, {6, 20}, {30, 40}, {-1, 100}}
	covering := make(serde_json.Array, context.temp_allocator)
	for range in ranges {
		covered: Range(f64)
		switch c in curve {
		case ^Interpolate:
			covered = interpolate_covering_stops(c, range[0], range[1])
		case ^Step:
			covered = step_covering_stops(c, range[0], range[1])
		case nil:
			return
		}
		text :: proc(x: f64) -> serde_json.Value {
			b := strings.builder_make(context.temp_allocator)
			support.write_rust_display_f64(&b, x)
			return strings.to_string(b)
		}
		append(
			&covering,
			serde_json.json_array(text(covered.min), text(covered.max), allocator = context.temp_allocator),
		)
	}
	expect_member(t, row, "covering", covering, name)
	interpolate, is_interpolate := curve.(^Interpolate)
	if !is_interpolate {
		return
	}
	stops := make(serde_json.Array, context.temp_allocator)
	it := stops_iter(&interpolate.stops)
	for input, output in stops_iter_next(&it) {
		text := strings.builder_make(context.temp_allocator)
		expr_debug_format(&text, output)
		append(&stops, serde_json.json_array(input, strings.to_string(text), allocator = context.temp_allocator))
	}
	testing.expectf(t, len(stops) == interpolate_stop_count(interpolate), "%s: stop count", name)
	expect_member(t, row, "stops", stops, name)
	factors := make(serde_json.Array, context.temp_allocator)
	for input in ([?]f64{-1, 0, 0.1, 1, 2.75, 4, 5}) {
		append(&factors, serde_json.Value(interpolate_interpolation_factor(interpolate, Range(f64){0, 4}, input)))
	}
	expect_member(t, row, "factors", factors, name)
}

expect_member :: proc(t: ^testing.T, row: serde_json.Value, member: string, value: serde_json.Value, name: string) {
	text := serde_json.to_string(value, context.temp_allocator)
	expected := serde_json.to_string(serde_json.value_index(row, member), context.temp_allocator)
	testing.expectf(t, testkit.golden_text(text, expected), "%s: %s: %s, want %s", name, member, text, expected)
}

// What the forms parse to, their errors, what they evaluate to against
// feature states, by value and typed, which of them are equal, and the zoom
// curves of layer properties, against mln-rs's (see the golden's README).
@(test)
port__expression__forms__parse_and_evaluate_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-expression-forms-01/forms.jsonl")
	text, read_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	states := make([dynamic]Feature_State)
	defer {
		for &state in states {
			value_object_destroy(&state)
		}
		delete(states)
	}
	rows := 0
	rest := string(text)
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row, json_err := serde_json.from_str(line, context.temp_allocator)
		if !testing.expect(t, json_err == nil, line) {
			return
		}
		rows += 1
		if rows > 1 && has_left_out_operator(line) {
			continue
		}
		if rows > 1 {
			switch {
			case serde_json.value_index(row, "left") != nil:
				expect_pair(t, functions, row)
			case serde_json.value_index(row, "layer") != nil:
				expect_curve(t, functions, row)
			case:
				expect_row(t, functions, states[:], row)
			}
			continue
		}
		list, _ := serde_json.value_index(row, "states").(serde_json.Array)
		for &state in list {
			convertible := convertible_from_t(&state)
			owned, _ := feature_value_into_object(convertible_clone_value(&convertible))
			append(&states, owned)
		}
	}
	testing.expect_value(t, len(states), 15)
	testing.expect_value(t, rows, 2451)
}

// The parser makes no coalesce of a type whose first operand is only a value,
// so these are built: a null operand is passed over, one of another type
// fails, and nothing but nulls is a null of the wrong type.
@(test)
port__expression__forms__coalesce__a_typed_coalesce_passes_over_null_operands :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	x := parse_json(`["feature-state", "x"]`)
	defer serde_json.value_destroy(&x)
	ctx := parsing_context_make(functions)
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&x)
	arg, ok := parsing_context_parse_expression(&ctx, &convertible, nil)
	defer support.arc_release(arg)
	if !testing.expect(t, ok) {
		return
	}
	args := []Expr{arg.expr, arg.expr, expr_literal(f64(5))}
	e := coalesce_expr_make(Type_Number{}, args)
	as_value := coalesce_expr_make(Type_Value{}, args)
	testing.expect(t, !expr_equal(&e, &as_value))
	only_nulls := coalesce_expr_make(Type_Number{}, args[:1])

	state := sorted_map_make(string, Feature_Value, nil, nil)
	defer sorted_map_destroy(&state)
	cx := Evaluation_Context {
		zoom          = 0,
		feature_state = &state,
	}
	value, err := expr_eval_num(&e, &cx)
	testing.expectf(t, err == nil && value == 5, "%v", value)
	_, err = expr_eval_num(&only_nulls, &cx)
	WRONG_TYPE :: "Expected value to be of type number, but found "
	testing.expect_value(t, evaluation_error_message(err), WRONG_TYPE + "null instead.")

	sorted_map_insert(&state, "x", Feature_Value(u64(3)))
	value, err = expr_eval_num(&e, &cx)
	testing.expectf(t, err == nil && value == 3, "%v", value)
	sorted_map_insert(&state, "x", Feature_Value("a"))
	_, err = expr_eval_num(&e, &cx)
	testing.expect_value(t, evaluation_error_message(err), WRONG_TYPE + "string instead.")
}

// What no style JSON parses to: a literal image is written as its id, and a
// `var` equals one of the same name bound to an equal expression.
@(test)
port__expression__forms__literal__an_image_is_written_as_its_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	literal := expr_literal(expression_image_make("a", context.temp_allocator))
	serialized := expr_serialize(&literal)
	defer feature_value_destroy(&serialized)
	id, is_string := serialized.(string)
	testing.expect(t, is_string && id == "a")

	one, two := shared_expr_create(expr_literal(f64(1))), shared_expr_create(expr_literal(f64(2)))
	defer support.arc_release(one)
	defer support.arc_release(two)
	a := Var{"a", one}
	testing.expect(t, var_equal(&a, &Var{"a", one}))
	testing.expect(t, !var_equal(&a, &Var{"b", one}))
	testing.expect(t, !var_equal(&a, &Var{"a", two}))
}

// Only an integer in the range of an `i64` selects an integer label.
@(test)
port__expression__forms__match___an_integer_label_is_an_integer_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	label :: proc(input: Expression_Value) -> Maybe(i64) {
		input := input
		value, ok := i64_from_input(i64, &input)
		return value if ok else nil
	}
	testing.expect_value(t, label(f64(-3)), Maybe(i64)(-3))
	testing.expect_value(t, label(f64(-0.0)), Maybe(i64)(0))
	testing.expect_value(t, label(f64(-9223372036854775808)), Maybe(i64)(min(i64)))
	for input in ([]f64{0.5, 9223372036854775808, 1e300, math.nan_f64(), math.INF_F64, math.NEG_INF_F64}) {
		testing.expectf(t, label(input) == nil, "%v", input)
	}
	testing.expect(t, label("1") == nil)
}

// A form gives back the references that its evaluated operands share, which
// temp memory alone never would: here a registered projection's name, which
// only a value built outside style JSON holds.
@(test)
port__expression__forms__an_evaluated_operand_is_released :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `[projection, 1]`, evaluated anew each time.
	list :: proc(projection: ^Projection_Definition) -> Expr {
		elements := slice.clone([]Expr{expr_literal(projection^), expr_literal(f64(1))}, context.temp_allocator)
		return expr_make(new_clone(Semiliteral{elements}, context.temp_allocator))
	}
	keep :: proc(node: Node) -> ^Shared_Expr {
		return shared_expr_create(expr_make(node))
	}
	number :: proc(n: f64) -> Expr {
		return expr_literal(n)
	}
	projection := projection_definition_make("test:projection")
	defer projection_definition_destroy(&projection)
	labels := sorted_map_from_slices([]string{"a"}, []Expr{number(2)}, nil, nil)
	defer sorted_map_destroy(&labels)
	expressions := [?]^Shared_Expr {
		keep(&At{number(1), list(&projection)}),
		keep(&In{number(1), list(&projection)}),
		keep(&In{list(&projection), list(&projection)}),
		keep(&Index_Of{keyword = number(1), input = list(&projection)}),
		keep(&Index_Of{keyword = list(&projection), input = list(&projection)}),
		keep(new_clone(list(&projection), context.temp_allocator)),
		keep(&Slice{input = list(&projection), from_index = number(1)}),
		shared_expr_create(match_expr_make(Type_Number{}, list(&projection), labels, number(3))),
	}
	texts := [?]string{"1", "true", "", "1", "", "2", "[1]", "3"}
	cx := Evaluation_Context {
		zoom = 0,
	}
	for e, i in expressions {
		value, err := expr_evaluate(&e.expr, &cx)
		text := stringify(&value, context.temp_allocator) if err == nil else ""
		testing.expectf(t, text == texts[i], "%d: %s", i, text)
		expression_value_destroy(&value)
	}
	// The memory check fails the test if a reference to the name is left.
	for e in expressions {
		support.arc_release(e)
	}
}

// A curve without stops or with outputs of another type, which only another
// process could send, is an error.
@(test)
port__expression__forms__a_malformed_curve_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	step := step_expr_make(Type_Number{}, expr_literal(f64(1)), stops_make(context.temp_allocator))
	interpolate := expr_make(
		&Interpolate {
			ty = Type_Number{},
			interpolator = Exponential_Interpolator{base = 1},
			color_space = .Rgb,
			input = expr_literal(f64(1)),
			stops = stops_make(context.temp_allocator),
			output = .Number,
		},
	)
	cx := Evaluation_Context {
		zoom = 0,
	}
	_, err := expr_eval_num(&step, &cx)
	testing.expect_value(t, evaluation_error_message(err), "No stops in step curve.")
	_, err = expr_eval_num(&interpolate, &cx)
	testing.expect_value(t, evaluation_error_message(err), "No stops in exponential curve.")

	curve := expr_as_interpolate(&interpolate)
	WRONG_TYPE :: "Expected value to be of type number, but found string instead."
	stops_emplace(&curve.stops, 0, expr_literal("a"))
	stops_emplace(&curve.stops, 2, expr_literal(f64(1)))
	_, err = expr_evaluate(&interpolate, &cx)
	testing.expect_value(t, evaluation_error_message(err), WRONG_TYPE)
	curve.stops = stops_make(context.temp_allocator)
	stops_emplace(&curve.stops, 0, expr_literal(f64(1)))
	stops_emplace(&curve.stops, 2, expr_literal("a"))
	_, err = expr_evaluate(&interpolate, &cx)
	testing.expect_value(t, evaluation_error_message(err), WRONG_TYPE)
}

// Solving a curve at `x` is its factor at `x` between 0 and 1.
@(test)
port__expression__interpolator__a_curve_solves_to_its_factor :: proc(t: ^testing.T) {
	testkit.begin(t)
	curve := CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT
	for x in ([]f64{0, 0.1, 0.3, 0.5, 0.77, 1}) {
		factor := cubic_bezier_interpolator_interpolation_factor(&curve, {0, 1}, x)
		testing.expect_value(t, cubic_bezier_interpolator_solve(&curve, x), factor)
	}
}
