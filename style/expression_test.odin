#+test
package mln_style

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// The expression module's contracts across its forms and functions that
// the expression suite (tools/expression-test) can't show: the test files
// `expression_tests_equality.odin`, `expression_tests_evaluate.odin` and
// `expression_tests_parse.odin`.

// `json` parsed as an expression of any type, or its first error. The
// expression is from `context.allocator` (release it with
// `support.arc_release`); the
// error lives in temp memory.
@(private)
parse_expression :: proc(json_: ^serde_json.Value) -> (expr: ^Shared_Expr, err: Maybe(string)) {
	functions := functions_with_builtins()
	ctx := parsing_context_make(functions)
	support.arc_release(functions)
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(json_)
	parsed, ok := parsing_context_parse_expression(&ctx, &convertible, nil)
	if !ok {
		errors := parsing_context_errors(&ctx, context.temp_allocator)
		if len(errors) == 0 {
			return {}, "failed to parse"
		}
		return {}, errors[0].message
	}
	return parsed, nil
}

// The type a row of the golden names.
@(private = "file")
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
	case "object":
		return Type(Type_Object{}), true
	case "value":
		return Type(Type_Value{}), true
	case "array<number, 2>":
		return type_array_n(Type_Number{}, 2), true
	case "formatted":
		return Type(Type_Formatted{}), true
	case "image":
		return Type(Type_Image{}), true
	case "padding":
		return Type(Type_Padding{}), true
	case "number-array":
		return Type(Type_Number_Array{}), true
	case "color-array":
		return Type(Type_Color_Array{}), true
	case "projection-definition":
		return Type(Type_Projection_Definition{}), true
	case "variable-anchor-offset-collection":
		return Type(Type_Variable_Anchor_Offset_Collection{}), true
	}
	return {}, false
}

// The string member `name` of a row; "" when it has none.
@(private = "file")
golden_text :: proc(row: serde_json.Value, name: string) -> string {
	return serde_json.value_index(row, name).(string) or_else ""
}

// `e`'s `Debug`, in temp memory.
@(private = "file")
golden_debug :: proc(e: ^Expr) -> string {
	b := strings.builder_make(context.temp_allocator)
	expr_debug_format(&b, e)
	return strings.to_string(b)
}

// Whether an evaluation gave what a row's `result` has: `{"value": <its
// stringify>}` or `{"error": <its message>}`.
@(private = "file")
expect_golden_result :: proc(
	t: ^testing.T,
	result: serde_json.Value,
	value: ^Expression_Value,
	err: Evaluation_Error,
	what, document: string,
) {
	if lacks_locale_services(evaluation_error_message(err)) {
		return
	}
	if message, failed := serde_json.value_index(result, "error").(string); failed {
		testing.expectf(t, evaluation_error_message(err) == message, "%s of %s: %q", what, document, err)
		return
	}
	text := stringify(value, context.temp_allocator)
	testing.expectf(
		t,
		err == nil && testkit.golden_text(text, golden_text(result, "value")),
		"%s of %s: %s, %q",
		what,
		document,
		text,
		evaluation_error_message(err),
	)
}

// The parsing, constant folding, annotation, serialization, analysis,
// hashing and evaluation of expressions against mln-rs's (see the golden's
// README), and that a clone and a copy through the wire are the same
// expression.
@(test)
port__expression__parses_and_evaluates_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-expression-core-01/expressions.jsonl")
	text, read_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	rows := 0
	rest := string(text)
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row, json_err := serde_json.from_str(line, context.temp_allocator)
		if !testing.expect(t, json_err == nil, line) {
			return
		}
		rows += 1
		if has_left_out_operator(line) {
			continue
		}
		expect_golden_row(t, functions, row)
	}
	testing.expect_value(t, rows, 767)
}

@(private = "file")
expect_golden_row :: proc(t: ^testing.T, functions: ^Functions, row: serde_json.Value) {
	expected_name := golden_text(row, "expected")
	document := serde_json.value_index(row, "document")
	name := fmt.tprintf("%s as %s", serde_json.to_string(document, context.temp_allocator), expected_name)

	ctx: Parsing_Context
	if expected, ok := golden_type(expected_name); ok {
		ctx = parsing_context_with_expected(functions, expected)
	} else {
		ctx = parsing_context_make(functions)
	}
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&document)
	e: ^Shared_Expr
	ok: bool
	if serde_json.value_index(row, "layer").(bool) or_else false {
		e, ok = parsing_context_parse_layer_property_expression(&ctx, &convertible)
	} else {
		e, ok = parsing_context_parse_expression(&ctx, &convertible, nil)
	}
	defer support.arc_release(e)
	reported := parsing_context_combined_errors(&ctx, context.temp_allocator)
	if lacks_locale_services(reported) {
		return
	}
	if errors, failed := serde_json.value_index(row, "errors").(string); failed {
		testing.expectf(t, !ok && reported == errors, "%s: %q, want %q", name, reported, errors)
		return
	}
	if !testing.expectf(t, ok, "%s: %s", name, reported) {
		return
	}

	debug := golden_debug(&e.expr)
	testing.expectf(t, testkit.golden_text(debug, golden_text(row, "debug")), "%s: %s", name, debug)
	ty := expr_ty(&e.expr)
	defer type_destroy(&ty)
	testing.expectf(t, type_to_string(&ty, context.temp_allocator) == golden_text(row, "type"), "%s: type", name)
	testing.expectf(t, expr_has_type(&e.expr, &ty), "%s: has_type", name)
	if operator, has_operator := serde_json.value_index(row, "operator").(string); has_operator {
		testing.expectf(t, expr_operator(&e.expr) == operator, "%s: operator", name)
	}
	dependencies := strings.builder_make(context.temp_allocator)
	dependencies_format(&dependencies, e.expr.deps)
	testing.expectf(
		t,
		strings.to_string(dependencies) == golden_text(row, "dependencies"),
		"%s: %s",
		name,
		strings.to_string(dependencies),
	)
	hasher := support.hasher_make()
	expr_hash_structure(&e.expr, &hasher)
	hash := fmt.tprintf("%016x", support.hasher_finish(&hasher))
	testing.expectf(t, testkit.golden_text(hash, golden_text(row, "hash"), hashes = true), "%s: hash", name)

	outputs := expr_possible_outputs(&e.expr)
	defer {
		for &output in outputs {
			if value, is_known := &output.?; is_known {
				expression_value_destroy(value)
			}
		}
		delete(outputs, context.allocator)
	}
	texts := make(serde_json.Array, context.temp_allocator)
	for &output in outputs {
		if value, is_known := &output.?; is_known {
			append(&texts, serde_json.Value(stringify(value, context.temp_allocator)))
		} else {
			append(&texts, nil)
		}
	}
	testing.expectf(
		t,
		testkit.golden_text(
			serde_json.to_string(texts, context.temp_allocator),
			serde_json.to_string(serde_json.value_index(row, "outputs"), context.temp_allocator),
		),
		"%s: possible outputs",
		name,
	)

	if evaluated := serde_json.value_index(row, "evaluated"); evaluated != nil {
		cx := Evaluation_Context {
			zoom = 3.5,
		}
		value, err := expr_evaluate(&e.expr, &cx)
		defer expression_value_destroy(&value)
		expect_golden_result(t, evaluated, &value, err, "the value", name)
		typed, typed_err := expr_evaluate_typed(&e.expr, &cx)
		defer expression_value_destroy(&typed)
		expect_golden_result(t, serde_json.value_index(row, "typed"), &typed, typed_err, "the typed value", name)
		borrowed, borrowed_err := expr_evaluate_ref(&e.expr, &cx)
		expect_golden_result(t, evaluated, &borrowed, borrowed_err, "the borrowed value", name)
	}

	// A NaN literal equals nothing.
	same := expr_equal(&e.expr, &e.expr)
	testing.expectf(t, same || strings.contains(debug, "NaN"), "%s: it equals itself", name)
	copy_ := shared_expr_create(e.expr)
	defer support.arc_release(copy_)
	testing.expectf(t, expr_equal(&copy_.expr, &e.expr) == same, "%s: its clone equals it", name)
	testing.expectf(t, copy_.expr.deps == e.expr.deps && golden_debug(&copy_.expr) == debug, "%s: its clone", name)

	w := mln_wire.writer_make()
	expr_write(&e.expr, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	if !testing.expectf(t, write_err == nil, "%s: %v", name, write_err) {
		return
	}
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes_[:],
		context_ = parts[:],
	}
	read, read_ok := shared_expr_read(&r)
	defer support.arc_release(read)
	if !testing.expectf(t, read_ok, "%s: %s", name, mln_wire.reader_error(&r)) {
		return
	}
	testing.expectf(t, len(r.bytes) == 0, "%s: bytes left", name)
	testing.expectf(t, expr_equal(&read.expr, &e.expr) == same, "%s: its wire copy equals it", name)
	testing.expectf(t, read.expr.deps == e.expr.deps && golden_debug(&read.expr) == debug, "%s: its wire copy", name)
	// Every shorter message fails to read, and frees what it read.
	for n := 0; n < len(bytes_); n += max(1, len(bytes_) / 16) {
		short := mln_wire.Reader {
			bytes    = bytes_[:n],
			context_ = parts[:],
		}
		cut, cut_ok := shared_expr_read(&short)
		support.arc_release(cut)
		testing.expectf(t, !cut_ok, "%s: read %d of %d bytes", name, n, len(bytes_))
	}
}

// Keys that compare equal are one key, and the range that covers an interval.
@(test)
port__expression__stops__finds_and_covers_stops :: proc(t: ^testing.T) {
	testkit.begin(t)
	number :: proc(n: f64) -> Expr {
		return expr_literal(Expression_Value(n))
	}
	stops := stops_make(context.temp_allocator)
	testing.expect(t, len(stops.keys) == 0)
	none := covering_stops(&stops, 0, 1)
	testing.expect(t, math.is_nan(none.min) && math.is_nan(none.max))
	testing.expect(t, stops_emplace(&stops, 5, number(50)))
	testing.expect(t, stops_emplace(&stops, 0, number(0)))
	testing.expect(t, stops_emplace(&stops, 10, number(100)))
	// Taken keys, -0 being 0: the value is dropped.
	testing.expect(t, !stops_emplace(&stops, 5, number(51)))
	testing.expect(t, !stops_emplace(&stops, math.copy_sign(f64(0), -1), number(1)))
	testing.expect_value(t, len(stops.keys), 3)
	testing.expect_value(t, stops.keys[1], 5)

	testing.expect_value(t, stops_lower_bound(&stops, 5), 1)
	testing.expect_value(t, stops_upper_bound(&stops, 5), 2)
	testing.expect_value(t, stops_lower_bound(&stops, 11), 3)
	testing.expect_value(t, stops_upper_bound(&stops, -1), 0)
	testing.expect_value(t, stops_lower_bound(&stops, math.nan_f64()), 0)
	testing.expect_value(t, stops_upper_bound(&stops, math.nan_f64()), 3)

	testing.expect_value(t, covering_stops(&stops, 3, 7), Range(f64){0, 10})
	testing.expect_value(t, covering_stops(&stops, 5, 5), Range(f64){5, 5})
	testing.expect_value(t, covering_stops(&stops, -3, -1), Range(f64){0, 0})
	testing.expect_value(t, covering_stops(&stops, 12, 20), Range(f64){10, 10})

	copy_ := stops_clone(&stops, context.temp_allocator)
	testing.expect(t, stops_equal(&copy_, &stops))
	stops_insert_or_assign(&copy_, 5, number(52))
	testing.expect_value(t, len(copy_.keys), 3)
	testing.expect(t, !stops_equal(&copy_, &stops))
	stops_insert_or_assign(&copy_, 7, number(70))
	outputs := [?]f64{0, 52, 70, 100}
	keys := [?]f64{0, 5, 7, 10}
	it := stops_iter(&copy_)
	for key, output in stops_iter_next(&it) {
		i := it.index - 1
		testing.expect_value(t, key, keys[i])
		testing.expect_value(t, expr_literal_value(output).(f64), outputs[i])
	}
	testing.expect_value(t, it.index, len(keys))
}

// The text of a `Parsing_Error`, and the keys that errors are recorded at.
@(test)
port__expression__parse__errors_name_their_operand :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := parsing_context_without_functions()
	defer parsing_context_destroy(&ctx)
	parsing_context_error(&ctx, "here")
	strings.write_string(&ctx.key, "[2]")
	parsing_context_error_at(&ctx, "child", 1)
	parsing_context_error_at2(&ctx, "grandchild", 1, 12)

	detached := parsing_context_detached(&ctx)
	defer parsing_context_destroy(&detached)
	testing.expect(t, !parsing_context_has_errors(&detached))
	parsing_context_error(&detached, "detached")
	parsing_context_append_errors(&ctx, &detached)
	testing.expect(t, !parsing_context_has_errors(&detached))
	testing.expect_value(
		t,
		parsing_context_combined_errors(&ctx, context.temp_allocator),
		"here\n[2][1]: child\n[2][1][12]: grandchild\n[2]: detached",
	)

	kept := parsing_error_clone(ctx.errors[1])
	defer parsing_error_destroy(&kept)
	testing.expect(t, parsing_error_equal(kept, ctx.errors[1]))
	testing.expect(t, !parsing_error_equal(kept, ctx.errors[2]))
	testing.expect(t, !parsing_error_equal(kept, nil))
	parsing_context_clear_errors(&ctx)
	testing.expect(t, !parsing_context_has_errors(&ctx))
}

// The text of an `Evaluation_Error`, and a kept copy.
@(test)
port__expression__evaluate__errors_format_and_clone :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := evaluation_error_make("no \"x\"")
	b := strings.builder_make(context.temp_allocator)
	evaluation_error_format(&b, err)
	strings.write_byte(&b, ' ')
	evaluation_error_debug_format(&b, err)
	testing.expect_value(t, strings.to_string(b), `no "x" EvaluationError("no \"x\"")`)
	kept := evaluation_error_clone(err)
	testing.expect(t, evaluation_error_equal(kept, err))
	testing.expect(t, !evaluation_error_equal(kept, evaluation_error_make("other")))
	testing.expect(t, !evaluation_error_equal(kept, nil))
	evaluation_error_destroy(&kept)
	testing.expect(t, kept == nil)
	evaluation_error_destroy(&kept)
}

// An evaluation against a GeoJSON feature reads the feature, `accumulated` and
// the other inputs, and returns the expression's error; the feature that the
// inputs name is ignored, and so is their world.
@(test)
port__expression__evaluate__a_geojson_feature_is_read_or_its_error_returned :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse :: proc(t: ^testing.T, text: string) -> ^Shared_Expr {
		document, json_err := serde_json.from_str(text, context.temp_allocator)
		testing.expect(t, json_err == nil)
		e, err := parse_expression(&document)
		testing.expectf(t, err == nil, "%v", err)
		return e
	}
	feature := feature_default(
		f64,
		Property_Map,
		nil,
		proc(properties: ^Property_Map) {sorted_map_destroy(properties)},
	)
	feature.properties = value_object_make()
	defer feature_destroy(&feature)
	sorted_map_insert(&feature.properties, strings.clone("x"), Feature_Value(f64(2)))

	number := parse(t, `["+", ["number", ["get", "x"]], ["zoom"]]`)
	defer support.arc_release(number)
	other: Geo_JSON_Feature
	params := Evaluation_Context {
		zoom    = 0.5,
		feature = &other.geometry_tile_feature,
	}
	value, err := evaluate_feature_with_context(&number.expr, &feature, params)
	testing.expect(t, err == nil && value.(f64) == 2.5)
	at_no_zoom := Evaluation_Context{}
	_, err = evaluate_feature_with_context(&number.expr, &feature, at_no_zoom)
	testing.expect_value(
		t,
		evaluation_error_message(err),
		"The 'zoom' expression is unavailable in the current evaluation context.",
	)

	sum := parse(t, `["+", ["number", ["accumulated"]], ["number", ["get", "x"]]]`)
	defer support.arc_release(sum)
	accumulated := Feature_Value(u64(3))
	value, err = evaluate_accumulated(&sum.expr, &accumulated, &feature)
	testing.expect(t, err == nil && value.(f64) == 5)
	_, err = evaluate_accumulated(&sum.expr, nil, &feature)
	testing.expect_value(
		t,
		evaluation_error_message(err),
		"The 'accumulated' expression is unavailable in the current evaluation context.",
	)

	world_mapping := world_mapping_make(support.arc_create(crs_identity(), crs_destroy))
	defer world_mapping_destroy(&world_mapping)
	cx := params
	cx.world = &world_mapping
	{
		view := geo_json_feature_placed(&feature, cx)
		defer geo_json_feature_destroy(&view)
		feature_cx := evaluation_context_with_geo_json_feature(cx, &view)
		testing.expect(t, evaluation_context_world(&feature_cx) == &mercator)
	}
	testing.expect(t, evaluation_context_world(&cx) == &world_mapping)
}

// What style code asks of a parsed expression: the operand and the literal of
// an equality, the key of a property read, and an `interpolate` or `format`.
@(test)
port__expression__reads_out_the_node_that_it_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	with :: proc(t: ^testing.T, text: string, check: proc(t: ^testing.T, e: ^Expr), loc := #caller_location) {
		json, json_err := serde_json.from_str(text)
		defer serde_json.value_destroy(&json)
		testing.expect(t, json_err == nil, text, loc = loc)
		e, err := parse_expression(&json)
		defer support.arc_release(e)
		testing.expectf(t, err == nil, "%v", err, loc = loc)
		if err == nil {
			check(t, &e.expr)
		}
	}
	equality :: proc(t: ^testing.T, e: ^Expr) {
		operand, literal, ok := expr_as_equality(e)
		if testing.expect(t, ok) {
			key, is_get := expr_as_property_get(operand)
			testing.expect(t, is_get && key == "x")
			testing.expect(t, (expression_value_as_str(literal) or_else "") == "a")
		}
	}
	with(t, `["==", ["get", "x"], "a"]`, equality)
	with(t, `["==", "a", ["get", "x"]]`, equality)
	for text in ([]string{`["==", ["get", "x"], ["get", "y"]]`, `["!=", ["get", "x"], "a"]`, `["<", ["get", "x"], "a"]`, `["==", ["get", "x"], "a", ["collator", {}]]`, `["get", "x"]`}) {
		if has_left_out_operator(text) {
			continue
		}
		with(t, text, proc(t: ^testing.T, e: ^Expr) {
			_, _, ok := expr_as_equality(e)
			testing.expect(t, !ok, golden_debug(e))
		})
	}
	for text in ([]string{`["get", ["get", "x"]]`, `["get", "x", ["literal", {"x": 1}]]`, `["feature-state", "x"]`, `["has", "x"]`, `["string", ["get", "x"]]`}) {
		with(t, text, proc(t: ^testing.T, e: ^Expr) {
			_, ok := expr_as_property_get(e)
			testing.expect(t, !ok, golden_debug(e))
			testing.expect(t, expr_as_interpolate(e) == nil && expr_as_format(e) == nil)
			testing.expect(t, expr_as_format_section_override(e) == nil)
		})
	}
	with(t, `["interpolate", ["linear"], ["zoom"], 0, 1, 1, 2]`, proc(t: ^testing.T, e: ^Expr) {
		testing.expect(t, expr_as_interpolate(e) != nil && expr_as_format(e) == nil)
	})
	with(t, `["format", ["get", "x"], {}]`, proc(t: ^testing.T, e: ^Expr) {
		testing.expect(t, expr_as_interpolate(e) == nil && expr_as_format(e) != nil)
	})
}
