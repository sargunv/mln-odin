#+test
#+private file
package mln_style

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Three images, of which a coalesce passes over the first two. The test fails
// when it doesn't parse. Release the expression with `support.arc_release`.
coalesce :: proc(t: ^testing.T) -> (expression: ^Shared_Expr, ok: bool) {
	document := serde_json.json_array(
		"coalesce",
		serde_json.json_array("image", "late"),
		serde_json.json_array("image", ""),
		serde_json.json_array("image", "fallback"),
	)
	defer serde_json.value_destroy(&document)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	ctx := parsing_context_with_expected(functions, Type_Image{})
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&document)
	expression, ok = parsing_context_parse_expression(&ctx, &convertible, nil)
	testing.expect(t, ok)
	return
}

// The test fails when the evaluation does.
evaluate :: proc(t: ^testing.T, expression: ^Expr, available: ^Sorted_Set(string), unavailable: ^Unavailable_Images) {
	cx := Evaluation_Context {
		zoom               = 0.0,
		available_images   = available,
		unavailable_images = unavailable,
	}
	value, err := expr_evaluate(expression, &cx)
	defer expression_value_destroy(&value)
	testing.expect(t, err == nil)
}

@(test)
expression__forms__image__tests__records_the_named_images_coalesce_passes_over_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	available := sorted_set_from_slice([]string{"fallback"}, nil)
	defer sorted_set_destroy(&available)
	unavailable := unavailable_images_make()
	defer unavailable_images_destroy(&unavailable)
	{
		expression, ok := coalesce(t)
		defer support.arc_release(expression)
		if !ok {
			return
		}
		evaluate(t, &expression.expr, &available, &unavailable)
	}
	{
		expression, ok := coalesce(t)
		defer support.arc_release(expression)
		if !ok {
			return
		}
		evaluate(t, &expression.expr, &available, &unavailable)
	}
	ids := unavailable.ids
	unavailable = {}
	defer sorted_set_destroy(&ids)
	items := sorted_set_iter(&ids)
	testing.expect_value(t, len(items), 1)
	if len(items) == 1 {
		testing.expect_value(t, items[0], "late")
	}
}

@(test)
expression__forms__image__tests__records_nothing_without_available_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	unavailable := unavailable_images_make()
	defer unavailable_images_destroy(&unavailable)
	{
		expression, ok := coalesce(t)
		defer support.arc_release(expression)
		if !ok {
			return
		}
		evaluate(t, &expression.expr, nil, &unavailable)
	}
	ids := unavailable.ids
	unavailable = {}
	defer sorted_set_destroy(&ids)
	testing.expect(t, sorted_set_is_empty(&ids))
}

@(test)
expression__forms__image__tests__collectors_record_only_their_own_evaluations :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second := unavailable_images_make(), unavailable_images_make()
	defer unavailable_images_destroy(&first)
	defer unavailable_images_destroy(&second)
	{
		expression, ok := coalesce(t)
		defer support.arc_release(expression)
		if !ok {
			return
		}
		empty := sorted_set_make(string, nil)
		defer sorted_set_destroy(&empty)
		evaluate(t, &expression.expr, &empty, &first)
	}
	{
		expression, ok := coalesce(t)
		defer support.arc_release(expression)
		if !ok {
			return
		}
		empty := sorted_set_make(string, nil)
		defer sorted_set_destroy(&empty)
		evaluate(t, &expression.expr, &empty, nil)
	}
	first_ids := first.ids
	first = {}
	defer sorted_set_destroy(&first_ids)
	testing.expect_value(t, sorted_set_len(&first_ids), 2)
	second_ids := second.ids
	second = {}
	defer sorted_set_destroy(&second_ids)
	testing.expect(t, sorted_set_is_empty(&second_ids))
}

// A copy of `e` read from the wire. Release it with `support.arc_release`.
wire_copy :: proc(t: ^testing.T, e: ^Expr) -> ^Shared_Expr {
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	w := mln_wire.writer_make()
	expr_write(e, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes_[:],
		context_ = parts[:],
	}
	read, ok := shared_expr_read(&r)
	testing.expectf(t, err == nil && ok && len(r.bytes) == 0, "%v, %s", err, mln_wire.reader_error(&r))
	return read
}

// `json` parsed. Release it with `support.arc_release`.
parsed :: proc(t: ^testing.T, json_: string) -> ^Shared_Expr {
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	expression, ok := create_expression_from_str(json_, functions)
	testing.expect(t, ok, json_)
	return expression
}

// A global state whose `c` is `color`. Release it with `support.arc_release`.
shared_state :: proc(color: string) -> ^Shared_Global_State_Map {
	state := sorted_map_make(string, Feature_Value, value_object_destroy_key, value_object_destroy_value)
	sorted_map_insert(&state, strings.clone("c"), Feature_Value(strings.clone(color)))
	return support.arc_create(Shared_Global_State_Map{global_state_map = state}, shared_global_state_map_destroy)
}

// An override takes the evaluated section's color, else its default's: a
// constant, or an expression that reads the evaluation's global state, else
// the one captured for it. It compares, copies and crosses the wire by value.
@(test)
port__expression__forms__format_section_override__a_section_goes_before_the_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	constant :: proc(color: Color, property: string) -> ^Shared_Expr {
		return shared_expr_create(format_section_override_expr_make(color, property))
	}
	// `["to-color", ["global-state", "c"]]`, with the state `captured`, which it
	// takes.
	by_state :: proc(t: ^testing.T, captured: ^Shared_Global_State_Map, json_: string) -> ^Shared_Expr {
		default := Override_Default_Expression {
			expression            = parsed(t, json_),
			captured_global_state = captured,
		}
		defer support.arc_release(default.expression)
		defer support.arc_release(captured)
		return shared_expr_create(format_section_override_expr_make(default, "text-color"))
	}
	BY_STATE :: `["to-color", ["global-state", "c"]]`
	expressions := [?]^Shared_Expr {
		constant(COLOR_RED, "text-color"),
		constant(COLOR_BLUE, "text-color"),
		constant(COLOR_RED, "text-halo-color"),
		by_state(t, nil, BY_STATE),
		by_state(t, shared_state("red"), BY_STATE),
		by_state(t, shared_state("blue"), BY_STATE),
		by_state(t, shared_state("red"), `["to-color", ["global-state", "c"], "blue"]`),
	}
	defer for e in expressions {
		support.arc_release(e)
	}
	colors := [?]Maybe(Color){COLOR_RED, COLOR_BLUE, COLOR_RED, nil, COLOR_RED, COLOR_BLUE, COLOR_RED}
	other_state := shared_state("lime")
	defer support.arc_release(other_state)
	for e, i in expressions {
		copy := shared_expr_create(e.expr)
		defer support.arc_release(copy)
		read := wire_copy(t, &e.expr)
		defer support.arc_release(read)
		for other, j in expressions {
			testing.expectf(t, expr_equal(&copy.expr, &other.expr) == (i == j), "%d, %d", i, j)
			testing.expectf(t, expr_equal(&read.expr, &other.expr) == (i == j), "%d, %d on the wire", i, j)
		}

		// No section, then sections without and with the property.
		cx := Evaluation_Context {
			zoom = 0,
		}
		for with_section in ([]bool{false, true}) {
			section := expression_value_from_object(object_type_make())
			defer expression_value_destroy(&section)
			sorted_map_insert(section.(^Object_Type), strings.clone("other"), Expression_Value(COLOR_BLACK))
			if with_section {
				cx.formatted_section = &section
			}
			color, err := expr_eval_color(&read.expr, &cx)
			expected, some := colors[i].?
			testing.expectf(t, (err == nil) == some && (!some || color == expected), "%d: %v", i, color)
			with_state := cx
			with_state.global_state = &other_state.global_state_map
			color, err = expr_eval_color(&read.expr, &with_state)
			testing.expectf(t, err == nil && color == (COLOR_GREEN if i > 2 else expected), "%d: %v", i, color)
		}
		name := expr_as_format_section_override(&e.expr).property_name
		section := expression_value_from_object(object_type_make())
		defer expression_value_destroy(&section)
		sorted_map_insert(section.(^Object_Type), strings.clone(name), Expression_Value(COLOR_BLACK))
		cx.formatted_section = &section
		color, err := expr_eval_color(&read.expr, &cx)
		testing.expectf(t, err == nil && color == COLOR_BLACK, "%d: %v", i, color)
		hit, _ := sorted_map_get(section.(^Object_Type), name)
		hit^ = true
		_, err = expr_eval_color(&read.expr, &cx)
		testing.expect_value(
			t,
			evaluation_error_message(err),
			"Expected value to be of type color, but found boolean instead.",
		)
	}

	serialized := expr_serialize(&expressions[4].expr, context.temp_allocator)
	json_ := value_to_json(&serialized, context.temp_allocator)
	testing.expect_value(
		t,
		serde_json.to_string(json_, context.temp_allocator),
		`["format-section-override",["to-color",["global-state","c"]]]`,
	)
}

// Operands of another type, which the parser lets no style give, are read or
// refused as the parsed ones are.
@(test)
port__expression__forms__operands_of_another_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect :: proc(t: ^testing.T, e: Expr, text, error: string) {
		e := e
		cx := Evaluation_Context {
			zoom = 0,
		}
		value, err := expr_evaluate(&e, &cx)
		defer expression_value_destroy(&value)
		testing.expect_value(t, evaluation_error_message(err), error)
		if error == "" {
			testing.expect_value(t, stringify(&value, context.temp_allocator), text)
		}
	}
	text :: proc(s: string) -> Expr {
		return expr_literal(s)
	}
	NOT_A_NUMBER :: "Expected value to be of type number, but found string instead."
	NOT_A_STRING :: "Expected value to be of type string, but found number instead."
	NOT_A_BOOLEAN :: "Expected value to be of type boolean, but found number instead."

	expect(t, image_expression_expr_make(expr_literal(f64(5))), `{"available":false,"name":"5"}`, "")

	formatted :: proc(section: Format_Expression_Section) -> Expr {
		return format_expression_expr_make(slice.clone([]Format_Expression_Section{section}, context.temp_allocator))
	}
	expect(t, formatted({content = text("a"), font_scale = text("b")}), "", NOT_A_NUMBER)
	expect(
		t,
		formatted({content = text("a"), text_font = text("b")}),
		"",
		"Format text-font option must evaluate to an array of strings",
	)
	expect(
		t,
		formatted({content = text("a"), text_color = text("b")}),
		"",
		"Format text-color option must evaluate to Color",
	)
	aligned := formatted({content = text("a"), vertical_align = expr_literal(f64(1))})
	cx := Evaluation_Context {
		zoom = 0,
	}
	value, err := expr_evaluate(&aligned, &cx)
	defer expression_value_destroy(&value)
	sections, is_formatted := value.(Formatted)
	testing.expect(t, err == nil && is_formatted && sections.sections[0].vertical_align == nil)

	when FEATURE_LOCALE {
		collator :: proc(case_sensitive, diacritic_sensitive: Expression_Value, locale: Maybe(Expr)) -> Expr {
			form := Collator_Expression {
				case_sensitive      = expr_literal(case_sensitive),
				diacritic_sensitive = expr_literal(diacritic_sensitive),
				locale              = locale,
			}
			return expr_make(new_clone(form, context.temp_allocator))
		}
		expect(t, collator(f64(1), true, nil), "", NOT_A_BOOLEAN)
		expect(t, collator(true, f64(1), nil), "", NOT_A_BOOLEAN)
		expect(t, collator(f64(1), true, expr_literal(f64(1))), "", NOT_A_STRING)
	}
}

when FEATURE_LOCALE {
	// A collator of literal options is made once: it crosses the wire as one that
	// will be, and one that reads the feature as one that never is.
	@(test)
	port__expression__forms__collator__literal_options_make_one_collator :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
			return
		}
		COLLATORS :: [?]string {
			`["collator", {"locale": "de"}]`,
			`["collator", {"case-sensitive": true, "diacritic-sensitive": true}]`,
			`["collator", {"case-sensitive": ["boolean", ["get", "a"]]}]`,
			`["collator", {"diacritic-sensitive": ["boolean", ["get", "a"]]}]`,
			`["collator", {"locale": ["string", ["get", "a"]]}]`,
		}
		for json_, i in COLLATORS {
			e := parsed(t, json_)
			defer support.arc_release(e)
			read := wire_copy(t, &e.expr)
			defer support.arc_release(read)
			copy := shared_expr_create(e.expr)
			defer support.arc_release(copy)
			for expression in ([]^Expr{&e.expr, &read.expr, &copy.expr}) {
				form, _ := expression.node.(^Collator_Expression)
				testing.expectf(t, (form.constant != nil) == (i < 2), "%s", json_)
			}
			if i >= 2 {
				continue
			}
			// The first evaluation makes the collator that the others share.
			cx := Evaluation_Context {
				zoom = 0,
			}
			first, first_err := expr_evaluate(&e.expr, &cx)
			defer expression_value_destroy(&first)
			second, second_err := expr_evaluate(&e.expr, &cx)
			defer expression_value_destroy(&second)
			testing.expect(t, first_err == nil && second_err == nil)
			testing.expect(t, expression_value_equal(&first, &second))
			made_copy := shared_expr_create(e.expr)
			defer support.arc_release(made_copy)
			third, third_err := expr_evaluate(&made_copy.expr, &cx)
			defer expression_value_destroy(&third)
			testing.expect(t, third_err == nil && expression_value_equal(&first, &third))
		}
	}
}
