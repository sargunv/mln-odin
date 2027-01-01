#+test
#+private file
package mln_style

// Layers cross to a tile worker and serialize to style JSON that converts back.
// The `layer_round_trip` test of tools/render_test sends every layer of the
// render and query suites; these are the layers those suites lack.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// `mln_wire.to_vec` over this package's `wire_write` group, whose procs
// mln_wire's own group doesn't have. The bytes or the error are from
// `context.allocator`.
to_bytes :: proc(value: ^$T) -> (bytes_: [dynamic]u8, err: Maybe(string)) {
	w := mln_wire.writer_make()
	wire_write(value, &w)
	return mln_wire.writer_finish(w)
}

// `mln_wire.from_slice_in` over this package's `wire_read` group. Free `value`
// whatever `err` is, as `mln_wire.from_slice_in` says.
from_slice_in :: proc($T: typeid, bytes_: []u8, context_: mln_wire.Context) -> (value: T, err: mln_wire.Error) {
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = context_,
	}
	read, read_ok := wire_read(T, &r)
	switch {
	case read_ok && len(r.bytes) != 0:
		return read, mln_wire.Error("bytes after the end")
	case read_ok:
		return read, ""
	}
	return {}, mln_wire.reader_error(&r)
}

// The layer `json` converts to; a layer that doesn't convert fails the
// test. Free it with `layer_destroy`.
convert :: proc(t: ^testing.T, json_: ^serde_json.Value) -> Layer {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	registry := style_registry_with_builtins()
	defer support.arc_release(&registry.arc)
	convertible := convertible_from_t(json_)
	converted, ok := convert_layer(registry, &convertible, &error)
	if !ok {
		b := strings.builder_make(context.temp_allocator)
		serde_json.value_format(&b, json_^)
		testing.fail_now(t, fmt.tprintf("%s: %s", strings.to_string(b), error.message))
	}
	return converted
}

// Style data that crosses by its key. Free it with `crossing_destroy`.
// derive(Wire)
@(private = "package")
Crossing :: struct {
	style: ^Erased_Layer_Style `wire:"with=shared_layer_by_key"`, // Strong.
}

@(private = "package")
crossing_destroy :: proc(c_: ^Crossing) {
	erased_layer_style_release(c_.style)
	c_^ = {}
}

// `wire:"with=shared_layer_by_key"`: style data by its key.
@(private = "package")
shared_layer_by_key_write :: proc(style: ^^Erased_Layer_Style, w: ^mln_wire.Writer) {
	mln_wire.by_key_write(&shared_layer_type, style^, w)
}

// A strong reference to the style data read.
@(private = "package")
shared_layer_by_key_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^Erased_Layer_Style {
	return mln_wire.by_key_read(&shared_layer_type, r)
}

// The layer's serialized value, after checking that its style data crosses
// to one that encodes the same, and that the value converts back to a layer
// that serializes the same. Free it with `feature_value_destroy`.
round_trip :: proc(t: ^testing.T, layer: ^Layer) -> Feature_Value {
	serialized := layer_serialize(layer)
	crossing := Crossing{erased_layer_style_retain(layer.style)}
	defer crossing_destroy(&crossing)
	encoded, encode_err := to_bytes(&crossing)
	if message, failed := encode_err.?; failed {
		testing.fail_now(t, message)
	}
	defer delete(encoded)
	registry := style_registry_with_builtins()
	defer support.arc_release(&registry.arc)
	parts := style_registry_parts(registry)
	decoded, decode_err := from_slice_in(Crossing, encoded[:], parts[:])
	defer crossing_destroy(&decoded)
	if decode_err != "" {
		testing.fail_now(t, fmt.tprintf("%v doesn't cross: %s", serialized, decode_err))
	}
	reencoded, reencode_err := to_bytes(&decoded)
	if message, failed := reencode_err.?; failed {
		testing.fail_now(t, message)
	}
	defer delete(reencoded)
	testing.expectf(t, slice.equal(reencoded[:], encoded[:]), "%v", serialized)
	json := value_to_json(&serialized)
	defer serde_json.value_destroy(&json)
	converted := convert(t, &json)
	defer layer_destroy(&converted)
	again := layer_serialize(&converted)
	defer feature_value_destroy(&again)
	// NaN is no value in JSON, so a NaN serializes to null, which converts
	// back to no value.
	text := strings.builder_make(context.temp_allocator)
	feature_value_debug_format(&text, &serialized)
	if !strings.contains(strings.to_string(text), "NaN") {
		testing.expectf(t, feature_value_equal(&serialized, &again), "%v", serialized)
	}
	return serialized
}

// A layer of type `kind` whose `section` holds `properties`. Free it with
// `layer_destroy`.
layer :: proc(t: ^testing.T, kind, section, properties: string) -> Layer {
	text := strings.concatenate(
		{`{"id": "l", "type": "`, kind, `", "source": "s", "source-layer": "sl", "`, section, `": `, properties, `}`},
		context.temp_allocator,
	)
	json := parse_json(text)
	defer serde_json.value_destroy(&json)
	return convert(t, &json)
}

// The JSON of property `name` in `section` of a serialized layer. Free it
// with `serde_json.value_destroy`.
property :: proc(t: ^testing.T, serialized: ^Feature_Value, section, name: string) -> serde_json.Value {
	layer_object, ok := serialized.(^Value_Object)
	if !ok {
		testing.fail_now(t, "not an object")
	}
	section_value, has_section := sorted_map_get(layer_object, section)
	if !has_section {
		testing.fail_now(t, fmt.tprintf("no %s", section))
	}
	properties, section_is_object := section_value.(^Value_Object)
	if !section_is_object {
		testing.fail_now(t, fmt.tprintf("no %s", section))
	}
	value, has_value := sorted_map_get(properties, name)
	if !has_value {
		testing.fail_now(t, fmt.tprintf("no %s", name))
	}
	return value_to_json(value)
}

// Legacy functions, NaN and images serialize to the expressions they
// convert to.
@(test)
wire__tests__edge_cases_serialize_to_what_they_convert_to :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		kind, section, properties, name, expected: string,
	} {
		{
			"line",
			"paint",
			`{"line-width": {"property": "class", "type": "categorical", "stops": [["path", 1], ["service", 3]]}}`,
			"line-width",
			`["match", ["get", "class"], "path", 1.0, "service", 3.0, ["error", "replaced with default"]]`,
		},
		{
			"circle",
			"paint",
			`{"circle-color": {"type": "interval", "property": "p", "stops": [[0, "blue"]]}}`,
			"circle-color",
			`["step", ["number", ["get", "p"]], ["rgba", 0.0, 0.0, 255.0, 1.0], 0.0, ["rgba", 0.0, 0.0, 255.0, 1.0]]`,
		},
		// The first stop's output is the base output.
		{
			"symbol",
			"layout",
			`{"text-field": {"type": "categorical", "property": "foo",
                "stops": [[{"value": "bar", "zoom": 0}, "xxx"], [{"value": "bar", "zoom": 2}, "XXX"]]}}`,
			"text-field",
			`["step", ["zoom"],
                ["match", ["get", "foo"], "bar", ["format", "xxx", {}], ["error", "replaced with default"]],
                2.0, ["match", ["get", "foo"], "bar", ["format", "XXX", {}], ["error", "replaced with default"]]]`,
		},
		// A literal image becomes its name.
		{
			"fill-extrusion",
			"paint",
			`{"fill-extrusion-pattern": {"stops": [[0, "a"], [19, "b"]]}}`,
			"fill-extrusion-pattern",
			`["step", ["zoom"], "a", 19.0, "b"]`,
		},
		{"fill", "paint", `{"fill-pattern": ["get", "pattern"]}`, "fill-pattern", `["get", "pattern"]`},
		// JSON has no NaN.
		{"symbol", "layout", `{"text-size": ["sqrt", -1]}`, "text-size", "null"},
	}
	for c in cases {
		converted := layer(t, c.kind, c.section, c.properties)
		defer layer_destroy(&converted)
		serialized := round_trip(t, &converted)
		defer feature_value_destroy(&serialized)
		expected := parse_json(c.expected)
		defer serde_json.value_destroy(&expected)
		got := property(t, &serialized, c.section, c.name)
		defer serde_json.value_destroy(&got)
		testing.expectf(t, serde_json.value_equal(expected, got), "%s", c.properties)
	}
}

// An image that a zoom function names converts back to a runtime constant,
// as the literal was.
@(test)
wire__tests__a_named_image_converts_back_to_a_runtime_constant :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_constant :: proc(t: ^testing.T, layer: ^Layer) -> bool {
		pattern := &style_of(Fill_Extrusion, layer).paint.fill_extrusion_pattern.value
		expression := property_value_as_expression(pattern)
		if expression == nil {
			testing.fail_now(t, "not an expression")
		}
		return expression.inner.base.is_runtime_constant
	}
	extrusion := layer(t, "fill-extrusion", "paint", `{"fill-extrusion-pattern": {"stops": [[0, "a"], [19, "b"]]}}`)
	defer layer_destroy(&extrusion)
	testing.expect(t, runtime_constant(t, &extrusion))
	serialized := round_trip(t, &extrusion)
	defer feature_value_destroy(&serialized)
	json := value_to_json(&serialized)
	defer serde_json.value_destroy(&json)
	again := convert(t, &json)
	defer layer_destroy(&again)
	testing.expect(t, runtime_constant(t, &again))
}

// A filter cleared to null crosses.
@(test)
wire__tests__a_cleared_filter_crosses :: proc(t: ^testing.T) {
	testkit.begin(t)
	fill := layer(t, "fill", "paint", "{}")
	defer layer_destroy(&fill)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	null_value := Feature_Value(Feature_Value_Null{})
	convertible := convertible_from_t(&null_value)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	filter, ok := convert_filter(&convertible, functions, &error)
	if !ok {
		testing.fail_now(t, error.message)
	}
	defer filter_destroy(&filter)
	layer_set_filter(&fill, &filter)
	serialized := round_trip(t, &fill)
	feature_value_destroy(&serialized)
}

// Every layer of the style parser's fixtures that converts crosses.
@(test)
wire__tests__the_style_parser_fixtures_layers_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.crate_file("crates/core/style", "testdata/style_parser")
	entries, dir_err := os.read_directory_by_path(dir, -1, context.allocator)
	if dir_err != nil {
		testing.fail_now(t, fmt.tprintf("%s: %v", dir, dir_err))
	}
	defer os.file_info_slice_delete(entries, context.allocator)
	count := 0
	for entry in entries {
		if !strings.has_suffix(entry.fullpath, ".style.json") {
			continue
		}
		data, read_err := os.read_entire_file(entry.fullpath, context.allocator)
		if read_err != nil {
			testing.fail_now(t, fmt.tprintf("%s: %v", entry.fullpath, read_err))
		}
		defer delete(data)
		style, parse_err := serde_json.from_str(string(data))
		if parse_err != nil {
			continue
		}
		defer serde_json.value_destroy(&style)
		layers, has_layers := serde_json.value_get(style, "layers")
		array, is_array := layers.(serde_json.Array)
		if !has_layers || !is_array {
			continue
		}
		for &json in array {
			error: Convertible_Error
			defer convertible_error_destroy(&error)
			registry := style_registry_with_builtins()
			convertible := convertible_from_t(&json)
			converted, ok := convert_layer(registry, &convertible, &error)
			support.arc_release(&registry.arc)
			if ok {
				serialized := round_trip(t, &converted)
				feature_value_destroy(&serialized)
				layer_destroy(&converted)
				count += 1
			}
		}
	}
	testing.expectf(t, count > 10, "only %d layers", count)
}

// Each kind of expression node crosses to the same expression, with the
// same dependencies.
@(test)
wire__tests__expressions_cross_as_their_nodes :: proc(t: ^testing.T) {
	testkit.begin(t)
	polygon := `{"type": "Polygon", "coordinates": [[[0, 0], [1, 0], [1, 1], [0, 0]]]}`
	expressions := [?]string {
		`["get", "a"]`,
		`["get", "a", ["literal", {"a": 1}]]`,
		`["feature-state", "hover"]`,
		`["interpolate", ["cubic-bezier", 0.1, 0, 0.9, 1], ["zoom"], 0, 1, 10, ["get", "a"]]`,
		`["let", "x", ["get", "a"], ["*", ["var", "x"], 2]]`,
		`["match", ["get", "k"], ["a", "b"], 1, "c", 2, 0]`,
		`["==", ["get", "s"], "x", ["collator", {"case-sensitive": false}]]`,
		`["format", ["get", "name"], {"font-scale": 1.2}]`,
		`["number-format", ["get", "n"], {"locale": "de"}]`,
		`["image", ["get", "icon"]]`,
		strings.concatenate({`["within", `, polygon, `]`}, context.temp_allocator),
		strings.concatenate({`["distance", `, polygon, `]`}, context.temp_allocator),
	}
	for json in expressions {
		if has_left_out_operator(json) {
			continue
		}
		value, parse_err := serde_json.from_str(json)
		if parse_err != nil {
			testing.fail_now(t, json)
		}
		defer serde_json.value_destroy(&value)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		context_ := parsing_context_make(functions)
		defer parsing_context_destroy(&context_)
		convertible := convertible_from_t(&value)
		expression, ok := parsing_context_parse_expression(&context_, &convertible, nil)
		if !ok {
			testing.fail_now(t, fmt.tprintf("%s: %s", json, parsing_context_combined_errors(&context_)))
		}
		defer support.arc_release(expression)
		encoded, encode_err := to_bytes(&expression.expr)
		if message, failed := encode_err.?; failed {
			testing.fail_now(t, message)
		}
		defer delete(encoded)
		registry := style_registry_with_builtins()
		defer support.arc_release(&registry.arc)
		parts := style_registry_parts(registry)
		// A tree is read into temp memory.
		tree_from_slice :: proc(bytes_: []u8, context_: mln_wire.Context) -> (value: Expr, err: mln_wire.Error) {
			context.allocator = context.temp_allocator
			return from_slice_in(Expr, bytes_, context_)
		}
		decoded, decode_err := tree_from_slice(encoded[:], parts[:])
		if decode_err != "" {
			testing.fail_now(t, fmt.tprintf("%s doesn't cross: %s", json, decode_err))
		}
		testing.expectf(t, expr_equal(&decoded, &expression.expr), "%s", json)
		testing.expectf(t, decoded.deps == expression.expr.deps, "%s", json)
		decoded_serialized := expr_serialize(&decoded)
		defer feature_value_destroy(&decoded_serialized)
		expression_serialized := expr_serialize(&expression.expr)
		defer feature_value_destroy(&expression_serialized)
		testing.expectf(t, feature_value_equal(&decoded_serialized, &expression_serialized), "%s", json)
	}
}

// The filters of two tile jobs share an expression, which crosses with the
// first and by its key with the second; the worker's copies share theirs too,
// and a filter without an expression crosses as one.
@(test)
port__wire__a_filters_expression_crosses_once_then_by_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	filter := Filter {
		expression    = shared_expr_create(expr_literal(false)),
		legacy_filter = Feature_Value(false),
		allocator     = context.allocator,
	}
	defer filter_destroy(&filter)
	origin := mln_wire.table_make(Shared_Expression, Shared_Expr, .Origin)
	defer mln_wire.table_destroy(&origin)
	copies := mln_wire.table_make(Shared_Expression, Shared_Expr, .Copies)
	defer mln_wire.table_destroy(&copies)
	cross :: proc(t: ^testing.T, filter: ^Filter, origin, copies: mln_wire.Context) -> (crossed: Filter, bytes_: int) {
		w := mln_wire.writer_make()
		w.context_ = origin
		filter_write(filter, &w)
		encoded, encode_err := mln_wire.writer_finish(w)
		if message, failed := encode_err.?; failed {
			testing.fail_now(t, message)
		}
		defer delete(encoded)
		decoded, decode_err := from_slice_in(Filter, encoded[:], copies)
		testing.expect_value(t, decode_err, "")
		return decoded, len(encoded)
	}
	origin_parts := [?]any{origin}
	copies_parts := [?]any{copies}
	first, first_len := cross(t, &filter, origin_parts[:], copies_parts[:])
	defer filter_destroy(&first)
	second, second_len := cross(t, &filter, origin_parts[:], copies_parts[:])
	defer filter_destroy(&second)
	testing.expect(t, first.expression != filter.expression)
	testing.expect(t, first.expression == second.expression)
	testing.expect(t, second_len < first_len)
	testing.expect(t, filter_equal(&first, &filter))
	serialized := filter_serialize(&second)
	defer feature_value_destroy(&serialized)
	expected := Feature_Value(false)
	testing.expect(t, feature_value_equal(&serialized, &expected))
	unset := Filter{}
	third, _ := cross(t, &unset, origin_parts[:], copies_parts[:])
	defer filter_destroy(&third)
	testing.expect(t, !filter_is_set(&third))
}

// A layer read without a registry, and a message cut short, are errors.
@(test)
port__wire__a_layer_needs_a_registry_to_be_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Written in full (variant 2): the type's name, then its value.
	encoded := [?]u8{2, 4, 'f', 'i', 'l', 'l'}
	r := mln_wire.Reader {
		bytes = encoded[:],
	}
	_, ok := mln_wire.read(&shared_layer_type, &r)
	testing.expect(t, !ok)
	testing.expect_value(t, mln_wire.reader_error(&r), "a layer without a registry to resolve its type against")
	cut := mln_wire.Reader {
		bytes = encoded[:3],
	}
	_, cut_ok := mln_wire.read(&shared_layer_type, &cut)
	testing.expect(t, !cut_ok)
}
