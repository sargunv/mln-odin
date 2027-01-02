#+test
#+private file
package mln_style

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The JSON of `token_string_expression(source)`. Returns temp memory.
tokens :: proc(source: string) -> string {
	expression := token_string_expression(source, context.temp_allocator)
	json := value_to_json(&expression, context.temp_allocator)
	return serde_json.to_string(json, context.temp_allocator)
}

// A `{token}` reads the feature property of that name; unclosed braces
// stay text.
@(test)
property__function__tests__token_strings_become_property_lookups :: proc(t: ^testing.T) {
	testkit.begin(t)
	for text in ([?]string{"", "{", "{token"}) {
		testing.expectf(t, !has_tokens(text), "%s", text)
	}
	// (text, expression)
	cases := [?]struct {
		text:       string,
		expression: string,
	} {
		{"{token}", `["to-string",["get","token"]]`},
		{"token {token}", `["concat","token ",["get","token"]]`},
		{"{token} token", `["concat",["get","token"]," token"]`},
		{"{token} {token}", `["concat",["get","token"]," ",["get","token"]]`},
		{"{token} {token", `["concat",["get","token"]," ","{token"]`},
		{"{token {token}", `["concat","{token ",["get","token"]]`},
	}
	for c in cases {
		testing.expectf(t, has_tokens(c.text), "%s", c.text)
		testing.expect_value(t, tokens(c.text), c.expression)
	}
}

// The type a row of the golden names. Free it with `type_destroy`.
golden_type :: proc(name: string) -> (ty: Type, ok: bool) {
	switch name {
	case "number":
		return Type_Number{}, true
	case "string":
		return Type_String{}, true
	case "boolean":
		return Type_Boolean{}, true
	case "color":
		return Type_Color{}, true
	case "colorArray":
		return Type_Color_Array{}, true
	case "numberArray":
		return Type_Number_Array{}, true
	case "padding":
		return Type_Padding{}, true
	case "formatted":
		return Type_Formatted{}, true
	case "array<number, 2>":
		return type_array_n(Type_Number{}, 2), true
	case "array<string>":
		return type_array(Type_String{}), true
	case "array<boolean>":
		return type_array(Type_Boolean{}), true
	case "array<color>":
		return type_array(Type_Color{}), true
	}
	return
}

// The expression that `function_expression` writes for each of the golden's
// legacy functions, or its error, against the oracle's (see the golden's
// README).
@(test)
port__property__function__legacy_functions_become_the_expressions_rust_writes :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-property-03/functions.jsonl")
	text, read_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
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
		type_name, _ := serde_json.value_index(row, "type").(string)
		ty, ty_ok := golden_type(type_name)
		defer type_destroy(&ty)
		interpolated, interpolated_ok := serde_json.value_index(row, "interpolated").(bool)
		convert_tokens, convert_tokens_ok := serde_json.value_index(row, "convert_tokens").(bool)
		if !testing.expect(t, ty_ok && interpolated_ok && convert_tokens_ok, line) {
			return
		}
		document := serde_json.value_index(row, "function")
		function := convertible_from_t(&document)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		value, ok := function_expression(&function, &ty, interpolated, convert_tokens, &error)
		defer feature_value_destroy(&value)
		if message, failed := serde_json.value_index(row, "error").(string); failed {
			testing.expectf(t, !ok && error.message == message, "%s: %q", line, error.message)
			continue
		}
		json := serde_json.to_string(value_to_json(&value, context.temp_allocator), context.temp_allocator)
		expected := serde_json.to_string(serde_json.value_index(row, "expression"), context.temp_allocator)
		testing.expectf(t, ok && json == expected, "%s: %s (%q)", line, json, error.message)
	}
	testing.expect_value(t, rows, 698)
}

// Which inputs an expression may read depends on where its property is: its
// scope, whether it is data-driven or cross-faded, and whether it gives the
// elevation.
@(test)
port__property__convert__a_property_takes_the_inputs_its_place_allows :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_make()
	testing.expect(t, register_builtin_functions(&functions) == nil)
	// `["test:tile"]`: a number that depends on the tile, as only an
	// extension's function does.
	overloads := make([dynamic]Overload_Spec)
	append(
		&overloads,
		Overload_Spec {
			result = Type_Number{},
			params = Params(make([dynamic]Type)),
			dependencies = {.Tile},
			eval = Eval_Number(proc(_: []Expr, _: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
					return 1, nil
				}),
		},
	)
	testing.expect(t, functions_add(&functions, "test:tile", overloads) == nil)
	shared := support.arc_create(functions, functions_destroy)
	defer support.arc_release(shared)

	paint := Property_Info {
		name  = "test",
		scope = .Paint,
	}
	layout := Property_Info {
		name  = "test",
		scope = .Layout,
	}
	data_driven, cross_faded, elevated, driven_layout := paint, paint, paint, layout
	data_driven.data_driven = true
	cross_faded.data_driven, cross_faded.cross_faded = true, true
	elevated.elevation = true
	driven_layout.data_driven = true
	infos := [?]Property_Info{paint, data_driven, cross_faded, elevated, layout, driven_layout}

	DATA :: "data expressions not supported"
	CAMERA :: "camera expressions are only supported in non-data-driven paint properties"
	TILE :: "tile expressions not supported"
	STATE :: `"feature-state" expressions not supported`
	ELEVATION :: `"elevation" expressions not supported`
	// An expression, and its error for each of `infos` ("": none).
	Case :: struct {
		json:   string,
		errors: [6]string,
	}
	cases := [?]Case {
		{`["+", 1, 2]`, {}},
		{`["get", "a"]`, {DATA, "", "", DATA, DATA, ""}},
		{`["pitch"]`, {"", "", CAMERA, "", CAMERA, CAMERA}},
		{`["test:tile"]`, {TILE, "", "", TILE, "", ""}},
		{`["feature-state", "a"]`, {DATA, "", STATE, DATA, DATA, STATE}},
		{`["elevation"]`, {ELEVATION, ELEVATION, ELEVATION, "", ELEVATION, ELEVATION}},
		// The camera can't be read with what waits for the tile, and is checked
		// before it.
		{`["+", ["pitch"], ["get", "a"]]`, {DATA, CAMERA, CAMERA, DATA, DATA, CAMERA}},
		{`["+", ["pitch"], ["test:tile"]]`, {CAMERA, CAMERA, CAMERA, CAMERA, CAMERA, CAMERA}},
		{`["+", ["pitch"], ["elevation"]]`, {ELEVATION, ELEVATION, ELEVATION, CAMERA, ELEVATION, ELEVATION}},
		{
			`["case", [">", ["pitch"], 1], ["image", "a"], ["image", "b"]]`,
			{CAMERA, CAMERA, CAMERA, CAMERA, CAMERA, CAMERA},
		},
	}
	for c in cases {
		for info, i in infos {
			info := info
			json := parse_json(c.json)
			defer serde_json.value_destroy(&json)
			convertible := convertible_from_t(&json)
			parsed, err := parse_property_for_info(
				&convertible,
				proc(_: runtime.Allocator) -> Type {return Type_Value{}},
				proc(_: ^Convertible, _: ^Convertible_Error, _: runtime.Allocator) -> Maybe(Expression_Value) {
					return nil
				},
				&info,
				shared,
				false,
			)
			defer parsed_destroy(&parsed)
			defer if e, failed := &err.?; failed {
				convertible_error_destroy(e)
			}
			message := err.?.message if err != nil else ""
			testing.expectf(t, message == c.errors[i], "%s for info %d: %q, want %q", c.json, i, message, c.errors[i])
		}
	}
}
