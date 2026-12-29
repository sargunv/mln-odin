#+test
#+private file
package mln_tools_style_codegen

import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Expects the expression of `value` as a `type` to be `want`. `value`'s arrays
// are temp memory.
expect_value_expr :: proc(
	t: ^testing.T,
	value: serde_json.Value,
	type: Evaluated_Type,
	want: string,
	loc := #caller_location,
) {
	context.allocator = context.temp_allocator
	value := value
	type := type
	expr, some, err := value_expr(&value, &type)
	testing.expect_value(t, err, nil, loc)
	testing.expect(t, some, "None", loc = loc)
	testing.expect_value(t, expr, want, loc)
}

@(test)
defaults__tests__floats_are_the_nearest_f32_to_the_decimal :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_value_expr(t, f64(0.85), Evaluated_Type_Float{}, "0.85")
	expect_value_expr(t, u64(1), Evaluated_Type_Float{}, "1.0")
}

@(test)
defaults__tests__transparent_colors_are_the_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_value_expr(t, "rgba(0, 0, 0, 0)", Evaluated_Type_Color{}, "Color{}")
	expect_value_expr(t, "#000", Evaluated_Type_Color{}, "COLOR_BLACK")
}

@(test)
defaults__tests__padding_takes_one_or_four_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	one := serde_json.json_array(u64(2), allocator = context.temp_allocator)
	expect_value_expr(t, one, Evaluated_Type_Padding{}, "padding_uniform(2.0)")
	four := serde_json.json_array(u64(1), u64(2), u64(3), u64(4), allocator = context.temp_allocator)
	expect_value_expr(t, four, Evaluated_Type_Padding{}, "Padding{1.0, 2.0, 3.0, 4.0}")
}

// A layer's properties come sorted by name, without `visibility`.
@(test)
port__spec__a_layer_s_properties_are_sorted :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	spec, load_err := load(
		`{
			"layer": {"type": {"values": {"fill": {}}}},
			"layout_fill": {"visibility": {}, "b-x": {"type": "number"}, "a-x": {"type": "string"}},
			"paint_fill": {"fill-color": {"type": "color", "default": "#000"}}
		}`,
	)
	testing.expect_value(t, load_err, nil)
	layers_, err := layers(&spec)
	testing.expect_value(t, err, nil)
	if !testing.expect_value(t, len(layers_), 1) do return
	layer := &layers_[0]
	testing.expect_value(t, layer.kind, "fill")
	if !testing.expect_value(t, len(layer.layout_properties), 2) do return
	testing.expect_value(t, layer.layout_properties[0].name, "a-x")
	testing.expect_value(t, layer.layout_properties[1].name, "b-x")
	// `load` adds the layer's lighting mix.
	if !testing.expect_value(t, len(layer.paint_properties), 2) do return
	testing.expect_value(t, layer.paint_properties[1].name, "org.maplibre.mlnrs:fill-lighting-mix")
	expr, expr_err := default_expr(&layer.paint_properties[0])
	testing.expect_value(t, expr_err, nil)
	testing.expect_value(t, expr, "COLOR_BLACK")
}

// A spec the generator can't use is an error that says why.
@(test)
port__lib__a_bad_spec_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	cases := [?][2]string {
		{`{`, "v8.json: EOF while parsing an object at line 1 column 1"},
		{`3`, `cannot access key "layout_symbol" in JSON number`},
		{`{"layout_symbol": []}`, `cannot access key "org.maplibre.mlnrs:symbol-collision-groups" in JSON array`},
		{`{}`, "spec has no layer.type.values"},
		{`{"layer": {"type": {"values": {"fill": {}}}}}`, "spec has no layout_fill"},
		{`{"layer": {"type": {"values": {"fill-extrusion": {}}}}}`, "spec has no paint_fill-extrusion"},
		{`{"layer": {"type": {"values": {"fill": {}}}}, "layout_fill": {"a": 1}}`, "layout_fill.a is not an object"},
		{`{"layer": {"type": {"values": {"fill": {}}}}, "layout_fill": {}, "paint_fill": {"a": {}}}`, "a: no type"},
		{
			`{"layer": {"type": {"values": {"fill": {}}}}, "layout_fill": {}, "paint_fill": {"a": {"type": "x"}}}`,
			"unknown type x for a",
		},
		{
			`{"layer": {"type": {"values": {"fill": {}}}}, "layout_fill": {},
				"paint_fill": {"a": {"type": "color", "default": "gren"}}}`,
			`Could not parse CSS color "gren"`,
		},
		{`{"layer": {"type": {"values": {"fill": {}}}}, "layout_fill": {}, "paint_fill": {}}`, "spec has no sky"},
	}
	for c in cases {
		files, err := generate(c[0])
		testing.expect_value(t, err.? or_else "no error", c[1])
		testing.expect_value(t, len(files), 0)
	}
}
