#+test
#+private file
package mln_style

@(require) import "base:runtime" // feature: spatial-expressions
import "core:fmt"
import "core:math"
@(require) import "core:mem" // feature: spatial-expressions
@(require) import "core:os" // feature: spatial-expressions
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"

// The style's JSON-text entry points, which a map's API calls: what they
// read back, and the error kind and message of each input they refuse.

EMPTY_GEOJSON_SOURCE :: `{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}`
DEM_SOURCE :: `{"type":"raster-dem","tiles":["https://example.com/dem/{z}/{x}/{y}.png"],"tileSize":256}`
// The calls of testdata/style-style-02/json_calls.txt.
JSON_CALLS :: 2501
DOTS :: `{"id":"dots","type":"circle","source":"points"}`

loaded_style :: proc() -> Style {
	style := style_make(style_registry_with_builtins())
	style_load_json(&style, `{"version":8,"sources":{},"layers":[]}`)
	return style
}

// A loaded style with the GeoJSON source `points` and the circle layer `dots`
// on it. An error fails the test.
style_with_dots :: proc(t: ^testing.T, loc := #caller_location) -> Style {
	style := loaded_style()
	style_add_source_json(&style, "points", EMPTY_GEOJSON_SOURCE)
	expect_ok(t, style_add_layer_json(&style, DOTS, nil), loc)
	return style
}

// Checks that a call failed with `kind`, and with `message` in its text.
assert_fails :: proc(t: ^testing.T, error: Error, kind: Error_Kind, message: string, loc := #caller_location) {
	if error == nil {
		testing.fail_now(t, "the call should fail", loc)
	}
	testing.expectf(t, error.kind == kind, "%v != %v: %s", error.kind, kind, error.message, loc = loc)
	testing.expectf(
		t,
		strings.contains(error.message, message),
		"%q doesn't contain %q",
		error.message,
		message,
		loc = loc,
	)
}

// The JSON text of the layer's property, in temp memory. An error fails the
// test.
property :: proc(
	t: ^testing.T,
	style: ^Style,
	layer_id: string,
	name: string,
	loc := #caller_location,
) -> Maybe(string) {
	json, err := style_layer_property_json(style, layer_id, name, context.temp_allocator)
	expect_ok(t, err, loc)
	return json
}

// An error fails the test.
set_property :: proc(
	t: ^testing.T,
	style: ^Style,
	layer_id: string,
	name: string,
	json_: string,
	loc := #caller_location,
) {
	expect_ok(t, style_set_layer_property_json(style, layer_id, name, json_), loc)
}

// An error fails the test, with its message.
expect_ok :: proc(t: ^testing.T, err: Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// Nil fails the test.
expect_layer :: proc(t: ^testing.T, layer: ^Layer, loc := #caller_location) -> ^Layer {
	if layer == nil {
		testing.fail_now(t, "called `Option::unwrap()` on a `None` value", loc)
	}
	return layer
}

// Nil fails the test.
expect_json :: proc(t: ^testing.T, text: string, ok: bool, loc := #caller_location) -> string {
	if !ok {
		testing.fail_now(t, "called `Option::unwrap()` on a `None` value", loc)
	}
	return text
}

@(test)
style__json__tests__proposed_roof_shapes_require_opt_in_for_constants_and_feature_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	SHAPE :: "fill-extrusion-roof-shape"
	evaluate :: proc(t: ^testing.T, style: ^Style, name: string) -> Fill_Extrusion_Roof_Shape_Type {
		feature := stub_geometry_tile_feature_make(property_map({{"shape", name}}))
		defer stub_geometry_tile_feature_destroy(&feature)
		context_ := Evaluation_Context {
			feature = &feature.geometry_tile_feature,
		}
		layout := &style_of(Fill_Extrusion, expect_layer(t, style_layer(style, "roofs"))).layout
		expression := property_value_as_expression(&layout.fill_extrusion_roof_shape)
		if expression == nil {
			testing.fail_now(t, "the shape should be an expression")
		}
		return property_expression_evaluate(expression, &context_, Fill_Extrusion_Roof_Shape_Type.Flat)
	}
	Opt_In_Case :: struct {
		registry: ^Style_Registry,
		expected: Fill_Extrusion_Roof_Shape_Type,
		json:     string,
	}
	for c in ([?]Opt_In_Case{{style_registry_with_builtins(), .Flat, `"flat"`}, {style_registry_experimental_builtins(), .Onion, `"onion"`}}) {
		style := style_make(c.registry)
		defer style_destroy(&style)
		style_add_source_json(&style, "points", EMPTY_GEOJSON_SOURCE)
		expect_ok(
			t,
			style_add_layer_json(
				&style,
				`{"id":"roofs","type":"fill-extrusion","source":"points","layout":{"fill-extrusion-roof-shape":"onion"}}`,
				nil,
			),
		)
		testing.expect_value(t, property(t, &style, "roofs", SHAPE), Maybe(string)(c.json))
		set_property(t, &style, "roofs", SHAPE, `["literal","onion"]`)
		testing.expect_value(t, property(t, &style, "roofs", SHAPE), Maybe(string)(c.json))
		set_property(t, &style, "roofs", SHAPE, `["get","shape"]`)
		testing.expect_value(t, evaluate(t, &style, "onion"), c.expected)
		testing.expect_value(t, evaluate(t, &style, "gabled"), Fill_Extrusion_Roof_Shape_Type.Gabled)
		testing.expect_value(t, evaluate(t, &style, "unknown"), Fill_Extrusion_Roof_Shape_Type.Flat)
		set_property(t, &style, "roofs", SHAPE, `{"type":"identity","property":"shape","default":"gabled"}`)
		testing.expect_value(
			t,
			evaluate(t, &style, "onion"),
			Fill_Extrusion_Roof_Shape_Type.Gabled if c.expected == .Flat else .Onion,
		)
	}
}

@(test)
style__json__tests__line_pitch_alignment_needs_the_experimental_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	ALIGNMENT :: "org.maplibre.mlnrs:line-pitch-alignment"
	layer := `{"id":"flight","type":"line","source":"points",
        "layout":{"org.maplibre.mlnrs:line-pitch-alignment":"viewport"}}`
	with_dots := style_with_dots(t)
	defer style_destroy(&with_dots)
	assert_fails(t, style_add_layer_json(&with_dots, layer, nil), .Invalid_Argument, "experimental")

	experimental := style_make(style_registry_experimental_builtins())
	defer style_destroy(&experimental)
	style_add_source_json(&experimental, "points", EMPTY_GEOJSON_SOURCE)
	expect_ok(t, style_add_layer_json(&experimental, layer, nil))
	testing.expect_value(t, property(t, &experimental, "flight", ALIGNMENT), Maybe(string)(`"viewport"`))
}

@(test)
style__json__tests__roof_orientation_is_skipped_on_load_and_refused_on_edit_by_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	DIRECTION :: "fill-extrusion-roof-direction"
	ORIENTATION :: "org.maplibre.mlnrs:fill-extrusion-roof-orientation"
	layer := `{"id":"roofs","type":"fill-extrusion","source":"points","layout":{
        "org.maplibre.mlnrs:fill-extrusion-roof-orientation":"across","fill-extrusion-roof-shape":"gabled"}}`

	standard := style_make(style_registry_with_builtins())
	defer style_destroy(&standard)
	style_load_json(
		&standard,
		strings.concatenate(
			{`{"version":8,"sources":{"points":`, EMPTY_GEOJSON_SOURCE, `},"layers":[`, layer, `]}`},
			context.temp_allocator,
		),
	)
	testing.expect_value(t, property(t, &standard, "roofs", "fill-extrusion-roof-shape"), Maybe(string)(`"gabled"`))
	testing.expect_value(t, property(t, &standard, "roofs", ORIENTATION), nil)
	assert_fails(
		t,
		style_set_layer_property_json(&standard, "roofs", ORIENTATION, `"across"`),
		.Invalid_Argument,
		"experimental",
	)
	testing.expect_value(t, property(t, &standard, "roofs", ORIENTATION), nil)
	{
		with_dots := style_with_dots(t)
		defer style_destroy(&with_dots)
		assert_fails(t, style_add_layer_json(&with_dots, layer, nil), .Invalid_Argument, "experimental")
	}

	// `fill-extrusion-roof-direction` is a standard numeric property regardless of opt-in.
	set_property(t, &standard, "roofs", DIRECTION, "90")
	testing.expect_value(t, property(t, &standard, "roofs", DIRECTION), Maybe(string)("90.0"))
	for string_ in ([?]string{`"along"`, `"across"`}) {
		assert_fails(
			t,
			style_set_layer_property_json(&standard, "roofs", DIRECTION, string_),
			.Invalid_Argument,
			"value must be a number",
		)
	}

	experimental := style_make(style_registry_experimental_builtins())
	defer style_destroy(&experimental)
	style_add_source_json(&experimental, "points", EMPTY_GEOJSON_SOURCE)
	expect_ok(t, style_add_layer_json(&experimental, layer, nil))
	testing.expect_value(t, property(t, &experimental, "roofs", ORIENTATION), Maybe(string)(`"across"`))
	testing.expect(t, members_is_empty(layer_members(expect_layer(t, style_layer(&experimental, "roofs")))))
	roofs := layer_clone(expect_layer(t, style_layer(&experimental, "roofs")))
	{
		with_dots := style_with_dots(t)
		defer style_destroy(&with_dots)
		assert_fails(t, style_add_layer(&with_dots, roofs, nil), .Invalid_Argument, "experimental")
	}

	Orientation_Case :: struct {
		json:     string,
		expected: string,
	}
	for c in ([?]Orientation_Case{{`"along"`, `"along"`}, {`"across"`, `"across"`}, {`"sideways"`, `"along"`}}) {
		set_property(t, &experimental, "roofs", ORIENTATION, c.json)
		testing.expect_value(t, property(t, &experimental, "roofs", ORIENTATION), Maybe(string)(c.expected))
	}
	assert_fails(
		t,
		style_set_layer_property_json(&experimental, "roofs", ORIENTATION, "4"),
		.Invalid_Argument,
		ORIENTATION,
	)
	assert_fails(
		t,
		style_set_layer_property_json(&experimental, "roofs", ORIENTATION, `["feature-state","orientation"]`),
		.Invalid_Argument,
		"feature-state",
	)
	for string_ in ([?]string{`"along"`, `"across"`}) {
		assert_fails(
			t,
			style_set_layer_property_json(&experimental, "roofs", DIRECTION, string_),
			.Invalid_Argument,
			"value must be a number",
		)
	}

	set_property(t, &experimental, "roofs", ORIENTATION, `["get","orientation"]`)
	set_property(t, &experimental, "roofs", DIRECTION, `["get","direction"]`)
	evaluate :: proc(
		t: ^testing.T,
		style: ^Style,
		props: []Property_Map_Entry,
	) -> (
		orientation: Fill_Extrusion_Roof_Orientation_Type,
		direction: f32,
	) {
		feature := stub_geometry_tile_feature_make(property_map(props))
		defer stub_geometry_tile_feature_destroy(&feature)
		context_ := Evaluation_Context {
			feature = &feature.geometry_tile_feature,
		}
		layout := &style_of(Fill_Extrusion, expect_layer(t, style_layer(style, "roofs"))).layout
		orientation_expression := property_value_as_expression(&layout.fill_extrusion_roof_orientation)
		direction_expression := property_value_as_expression(&layout.fill_extrusion_roof_direction)
		if orientation_expression == nil || direction_expression == nil {
			testing.fail_now(t, "called `Option::unwrap()` on a `None` value")
		}
		return property_expression_evaluate(
			orientation_expression,
			&context_,
			Fill_Extrusion_Roof_Orientation_Type.Along,
		), property_expression_evaluate(direction_expression, &context_, NO_NUMBER)
	}
	{
		orientation, direction := evaluate(t, &experimental, {{"orientation", "across"}})
		testing.expect_value(t, orientation, Fill_Extrusion_Roof_Orientation_Type.Across)
		testing.expect_value(t, direction, NO_NUMBER)
	}
	{
		orientation, direction := evaluate(t, &experimental, {{"orientation", "sideways"}, {"direction", f64(90.0)}})
		testing.expect_value(t, orientation, Fill_Extrusion_Roof_Orientation_Type.Along)
		testing.expect_value(t, direction, 90.0)
	}
	{
		orientation, direction := evaluate(t, &experimental, {{"direction", "across"}})
		testing.expect_value(t, orientation, Fill_Extrusion_Roof_Orientation_Type.Along)
		testing.expect_value(t, direction, NO_NUMBER)
	}

	set_property(t, &experimental, "roofs", ORIENTATION, "null")
	testing.expect_value(t, property(t, &experimental, "roofs", ORIENTATION), nil)
}

@(test)
style__json__tests__text_language_needs_the_experimental_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	LANGUAGE :: "org.maplibre.mlnrs:text-language"
	layer := `{"id":"labels","type":"symbol","source":"points",
        "layout":{"org.maplibre.mlnrs:text-language":"zh-Hans"}}`
	{
		with_dots := style_with_dots(t)
		defer style_destroy(&with_dots)
		assert_fails(t, style_add_layer_json(&with_dots, layer, nil), .Invalid_Argument, "experimental")
	}

	experimental := style_make(style_registry_experimental_builtins())
	defer style_destroy(&experimental)
	style_add_source_json(&experimental, "points", EMPTY_GEOJSON_SOURCE)
	expect_ok(t, style_add_layer_json(&experimental, layer, nil))
	testing.expect_value(t, property(t, &experimental, "labels", LANGUAGE), Maybe(string)(`"zh-Hans"`))
}

@(test)
style__json__tests__collision_groups_are_skipped_on_load_and_refused_on_edit_by_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	GROUPS :: "org.maplibre.mlnrs:symbol-collision-groups"
	layer := `{"id":"labels","type":"symbol","source":"points","layout":{
        "org.maplibre.mlnrs:symbol-collision-groups":["pins"],"text-size":12}}`
	style := style_make(style_registry_with_builtins())
	defer style_destroy(&style)
	style_load_json(
		&style,
		strings.concatenate(
			{`{"version":8,"sources":{"points":`, EMPTY_GEOJSON_SOURCE, `},"layers":[`, layer, `]}`},
			context.temp_allocator,
		),
	)
	testing.expect_value(t, property(t, &style, "labels", "text-size"), Maybe(string)("12.0"))
	testing.expect_value(t, property(t, &style, "labels", GROUPS), nil)
	assert_fails(
		t,
		style_set_layer_property_json(&style, "labels", GROUPS, `["pins"]`),
		.Invalid_Argument,
		"experimental",
	)
	testing.expect_value(t, property(t, &style, "labels", GROUPS), nil)
	{
		with_dots := style_with_dots(t)
		defer style_destroy(&with_dots)
		assert_fails(t, style_add_layer_json(&with_dots, layer, nil), .Invalid_Argument, "experimental")
	}
	experimental := style_make(style_registry_experimental_builtins())
	defer style_destroy(&experimental)
	style_add_source_json(&experimental, "points", EMPTY_GEOJSON_SOURCE)
	expect_ok(t, style_add_layer_json(&experimental, layer, nil))
	labels := layer_clone(expect_layer(t, style_layer(&experimental, "labels")))
	{
		with_dots := style_with_dots(t)
		defer style_destroy(&with_dots)
		assert_fails(t, style_add_layer(&with_dots, labels, nil), .Invalid_Argument, "experimental")
	}
}

@(test)
style__json__tests__ground_lighting_mix_is_skipped_on_load_and_refused_on_edit_by_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	GROUND_MIX :: "org.maplibre.mlnrs:ground-lighting-mix"
	LINE_MIX :: "org.maplibre.mlnrs:line-lighting-mix"
	SYMBOL_MIX :: "org.maplibre.mlnrs:symbol-lighting-mix"

	DOC ::
		`{"version":8,"light":{"intensity":0.5,"` +
		GROUND_MIX +
		`":0.75},"sources":{"points":` +
		EMPTY_GEOJSON_SOURCE +
		`},"layers":[
            {"id":"route","type":"line","source":"points","paint":{"` +
		LINE_MIX +
		`":0,"line-width":4}},
            {"id":"arrows","type":"symbol","source":"points","paint":{"` +
		SYMBOL_MIX +
		`":1,"icon-opacity":0.9}}
        ]}`

	light_json :: proc(t: ^testing.T, style: ^Style, loc := #caller_location) -> Maybe(string) {
		json, err := style_root_property_json(style, "light", context.temp_allocator)
		expect_ok(t, err, loc)
		return json
	}

	standard := style_make(style_registry_with_builtins())
	defer style_destroy(&standard)
	style_load_json(&standard, DOC)
	testing.expect_value(t, light_json(t, &standard), Maybe(string)(`{"intensity":0.5}`))
	testing.expect_value(t, property(t, &standard, "route", "line-width"), Maybe(string)("4.0"))
	testing.expect_value(t, property(t, &standard, "route", LINE_MIX), nil)
	testing.expect_value(t, property(t, &standard, "arrows", SYMBOL_MIX), nil)

	assert_fails(
		t,
		style_set_root_property_json(&standard, "light", `{"` + GROUND_MIX + `":1}`),
		.Invalid_Argument,
		"experimental",
	)
	assert_fails(
		t,
		style_set_layer_property_json(&standard, "route", LINE_MIX, "0"),
		.Invalid_Argument,
		"experimental",
	)
	assert_fails(
		t,
		style_set_layer_property_json(&standard, "route", LINE_MIX + "-transition", `{"duration":100}`),
		.Invalid_Argument,
		"experimental",
	)
	assert_fails(
		t,
		style_set_layer_property_json(&standard, "arrows", SYMBOL_MIX, "1"),
		.Invalid_Argument,
		"experimental",
	)

	experimental := style_make(style_registry_experimental_builtins())
	defer style_destroy(&experimental)
	style_load_json(&experimental, DOC)
	light, has_light := light_json(t, &experimental).?
	testing.expect(t, strings.contains(expect_json(t, light, has_light), GROUND_MIX))
	testing.expect_value(t, property(t, &experimental, "route", LINE_MIX), Maybe(string)("0.0"))
	testing.expect_value(t, property(t, &experimental, "arrows", SYMBOL_MIX), Maybe(string)("1.0"))
	testing.expect(t, members_is_empty(layer_members(expect_layer(t, style_layer(&experimental, "route")))))

	expect_ok(t, style_set_root_property_json(&experimental, "light", `{"` + GROUND_MIX + `":0.5}`))
	set_property(t, &experimental, "route", LINE_MIX, "0.25")
	testing.expect_value(t, property(t, &experimental, "route", LINE_MIX), Maybe(string)("0.25"))
	set_property(t, &experimental, "route", LINE_MIX, "null")
	testing.expect_value(t, property(t, &experimental, "route", LINE_MIX), nil)
}

@(test)
style__json__tests__planet_light_anchor_and_atmosphere_rim_are_gated_behind_experimental_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	PLANET :: "org.maplibre.mlnrs:planet"
	RIM_BLEND :: "org.maplibre.mlnrs:atmosphere-rim-blend"
	HALO_COLOR :: "org.maplibre.mlnrs:atmosphere-halo-color"
	HALO_SIZE :: "org.maplibre.mlnrs:atmosphere-halo-size"

	DOC ::
		`{"version":8,"light":{"anchor":"` +
		PLANET +
		`","intensity":0.5},"sky":{"atmosphere-blend":0.25,"` +
		RIM_BLEND +
		`":1,"` +
		HALO_COLOR +
		`":"rgba(96, 168, 255, 0.5)","` +
		HALO_SIZE +
		`":0.1},"sources":{},"layers":[]}`

	root_json :: proc(t: ^testing.T, style: ^Style, name: string, loc := #caller_location) -> string {
		json, err := style_root_property_json(style, name, context.temp_allocator)
		expect_ok(t, err, loc)
		return json.? or_else ""
	}

	standard := style_make(style_registry_with_builtins())
	defer style_destroy(&standard)
	style_load_json(&standard, DOC)
	testing.expect_value(t, root_json(t, &standard, "light"), `{"intensity":0.5}`)
	testing.expect_value(t, root_json(t, &standard, "sky"), `{"atmosphere-blend":0.25}`)

	for edit in ([?][2]string{{"light", `{"anchor":"` + PLANET + `"}`}, {"light", `{"anchor":["step",["zoom"],"` + PLANET + `",12,"map"]}`}, {"sky", `{"` + RIM_BLEND + `":1}`}, {"sky", `{"` + HALO_COLOR + `":"#60a8ff"}`}, {"sky", `{"` + HALO_SIZE + `":0.1}`}}) {
		assert_fails(t, style_set_root_property_json(&standard, edit[0], edit[1]), .Invalid_Argument, "experimental")
	}

	experimental := style_make(style_registry_experimental_builtins())
	defer style_destroy(&experimental)
	style_load_json(&experimental, DOC)
	testing.expect(t, strings.contains(root_json(t, &experimental, "light"), PLANET))
	sky := root_json(t, &experimental, "sky")
	testing.expect(t, strings.contains(sky, RIM_BLEND))
	testing.expect(t, strings.contains(sky, HALO_COLOR))
	testing.expect(t, strings.contains(sky, HALO_SIZE))
}

// A name of an extension's (`<namespace>:<name>`) that a layer's type has a
// property of is that property, not a member of the layer.
@(test)
style__json__tests__a_layer_types_namespaced_property_is_not_a_member :: proc(t: ^testing.T) {
	testkit.begin(t)
	GROUPS :: "org.maplibre.mlnrs:symbol-collision-groups"
	style := style_make(style_registry_experimental_builtins())
	defer style_destroy(&style)
	style_load_json(&style, `{"version":8,"sources":{},"layers":[]}`)
	style_add_source_json(&style, "points", EMPTY_GEOJSON_SOURCE)
	expect_ok(t, style_add_layer_json(&style, `{"id":"labels","type":"symbol","source":"points"}`, nil))
	testing.expect_value(t, property(t, &style, "labels", GROUPS), nil)

	set_property(t, &style, "labels", GROUPS, `["pins"]`)
	testing.expect_value(t, property(t, &style, "labels", GROUPS), Maybe(string)(`["pins"]`))
	testing.expect(t, members_is_empty(layer_members(expect_layer(t, style_layer(&style, "labels")))))
	assert_fails(t, style_set_layer_property_json(&style, "labels", GROUPS, "4"), .Invalid_Argument, GROUPS)

	set_property(t, &style, "labels", GROUPS, "null")
	testing.expect_value(t, property(t, &style, "labels", GROUPS), nil)
}

@(test)
style__json__tests__missing_style_ids_report_not_found :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := loaded_style()
	defer style_destroy(&style)
	assert_fails(
		t,
		style_set_layer_property_json(&style, "absent-layer", "circle-radius", "4"),
		.Not_Found,
		`layer "absent-layer" does not exist`,
	)
	_, absent_err := style_layer_property_json(&style, "absent-layer", "circle-radius", context.temp_allocator)
	assert_fails(t, absent_err, .Not_Found, `layer "absent-layer" does not exist`)
	assert_fails(
		t,
		style_add_layer_json(&style, `{"id":"paper","type":"background"}`, "absent-layer"),
		.Not_Found,
		`before_layer_id "absent-layer" does not exist`,
	)
	assert_fails(
		t,
		style_add_layer_json(&style, `{"id":"hillshade","type":"hillshade","source":"absent-source"}`, nil),
		.Not_Found,
		`layer "hillshade" uses source "absent-source", which does not exist`,
	)
	testing.expect_value(t, layer_list_len(style.layers), 0)
	_, has_absent := style_layer_json(&style, "absent-layer", context.temp_allocator)
	testing.expect(t, !has_absent)
}

@(test)
style__json__tests__layers_go_below_the_before_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_with_dots(t)
	defer style_destroy(&style)
	expect_ok(t, style_add_layer_json(&style, `{"id":"paper","type":"background"}`, "dots"))
	expect_ok(t, style_add_layer_json(&style, `{"id":"top","type":"background"}`, nil))
	ids := make([dynamic]string, context.temp_allocator)
	layers := style_layers(&style)
	for layer in style_layers_next(&layers) {
		append(&ids, strings.clone(layer_id(layer), context.temp_allocator))
	}
	testing.expectf(t, slice.equal(ids[:], []string{"paper", "dots", "top"}), "%v", ids)
}

@(test)
style__json__tests__malformed_layers_are_invalid_arguments :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_with_dots(t)
	defer style_destroy(&style)
	assert_fails(t, style_add_layer_json(&style, `{"id":`, nil), .Invalid_Argument, "style layer is not valid JSON")
	assert_fails(
		t,
		style_add_layer_json(&style, `{"id":"odd","type":"no-such-layer-type"}`, nil),
		.Invalid_Argument,
		"style layer: ",
	)
	testing.expect_value(t, layer_list_len(style.layers), 1)
}

// A hillshade layer requires a raster DEM source, and a circle layer can't
// draw one. A layer ID is taken once.
@(test)
style__json__tests__a_layer_requires_a_source_that_supports_its_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := loaded_style()
	defer style_destroy(&style)
	style_add_source_json(&style, "dem", DEM_SOURCE)
	style_add_source_json(&style, "points", EMPTY_GEOJSON_SOURCE)

	hillshade := `{"id":"hillshade","type":"hillshade","source":"dem"}`
	expect_ok(t, style_add_layer_json(&style, hillshade, nil))
	layer := expect_layer(t, style_layer(&style, "hillshade"))
	testing.expect_value(t, layer_info(layer).name, "hillshade")
	testing.expect_value(t, layer_source_id(layer), "dem")
	assert_fails(t, style_add_layer_json(&style, hillshade, nil), .Already_Exists, `layer "hillshade" already exists`)

	assert_fails(
		t,
		style_add_layer_json(&style, `{"id":"on-points","type":"hillshade","source":"points"}`, nil),
		.Invalid_Argument,
		`source "points" does not support hillshade layer "on-points"`,
	)
	assert_fails(
		t,
		style_add_layer_json(&style, `{"id":"dots","type":"circle","source":"dem"}`, nil),
		.Invalid_Argument,
		`source "dem" does not support circle layer "dots"`,
	)
	testing.expect_value(t, layer_list_len(style.layers), 1)
}

// A bad property name or value on a live layer is an invalid argument that
// leaves the layer as it was.
@(test)
style__json__tests__layer_properties_and_filters_round_trip_through_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_with_dots(t)
	defer style_destroy(&style)

	testing.expect_value(t, property(t, &style, "dots", "circle-radius"), nil)
	set_property(t, &style, "dots", "circle-radius", "4")
	testing.expect_value(t, property(t, &style, "dots", "circle-radius"), Maybe(string)("4.0"))
	set_property(t, &style, "dots", "circle-color", `"#ff0000"`)
	testing.expect_value(t, property(t, &style, "dots", "circle-color"), Maybe(string)(`"rgba(255,0,0,1)"`))

	assert_fails(
		t,
		style_set_layer_property_json(&style, "dots", "fill-color", `"#00ff00"`),
		.Invalid_Argument,
		`property "fill-color" of layer "dots"`,
	)
	assert_fails(
		t,
		style_set_layer_property_json(&style, "dots", "circle-radius", `{"radius":`),
		.Invalid_Argument,
		`property "circle-radius" of layer "dots" is not valid JSON`,
	)
	assert_fails(
		t,
		style_set_layer_property_json(&style, "dots", "circle-radius", `"big"`),
		.Invalid_Argument,
		`property "circle-radius" of layer "dots": `,
	)
	testing.expect_value(t, property(t, &style, "dots", "circle-radius"), Maybe(string)("4.0"))
	// A name the layer type lacks reads as unset rather than failing.
	testing.expect_value(t, property(t, &style, "dots", "fill-color"), nil)

	testing.expect_value(t, property(t, &style, "dots", "filter"), nil)
	filter := `["==",["get","kind"],"park"]`
	set_property(t, &style, "dots", "filter", filter)
	testing.expect_value(t, property(t, &style, "dots", "filter"), Maybe(string)(filter))
	set_property(t, &style, "dots", "filter", "null")
	testing.expect_value(t, property(t, &style, "dots", "filter"), nil)

	set_property(t, &style, "dots", "circle-radius", "null")
	testing.expect_value(t, property(t, &style, "dots", "circle-radius"), nil)
}

@(test)
style__json__tests__root_properties_match_serialization_and_null_resets_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_with_dots(t)
	defer style_destroy(&style)
	testing.expect_value(t, property(t, &style, "dots", "source"), Maybe(string)(`"points"`))
	testing.expect_value(t, property(t, &style, "dots", "source-layer"), nil)

	for name in ([?]string{"minzoom", "maxzoom"}) {
		testing.expect_value(t, property(t, &style, "dots", name), nil)
		set_property(t, &style, "dots", name, "4.5")
		testing.expect_value(t, property(t, &style, "dots", name), Maybe(string)("4.5"))
		set_property(t, &style, "dots", name, "null")
		testing.expect_value(t, property(t, &style, "dots", name), nil)
	}
	layer := expect_layer(t, style_layer(&style, "dots"))
	testing.expect_value(t, layer_min_zoom(layer), math.inf_f64(-1))
	testing.expect_value(t, layer_max_zoom(layer), math.inf_f64(1))
	json := expect_json(t, style_layer_json(&style, "dots", context.temp_allocator))
	testing.expectf(t, !strings.contains(json, "minzoom") && !strings.contains(json, "maxzoom"), "%s", json)
}

// The layer's JSON is the whole layer as it stands after later edits, and
// adds back as the same layer.
@(test)
style__json__tests__layer_json_serializes_the_current_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := loaded_style()
	defer style_destroy(&style)
	expect_ok(
		t,
		style_add_layer_json(&style, `{"id":"paper","type":"background","paint":{"background-color":"#ff0000"}}`, nil),
	)
	set_property(t, &style, "paper", "minzoom", "2.0")

	json := expect_json(t, style_layer_json(&style, "paper", context.temp_allocator))
	for part in ([?]string{`"id":"paper"`, `"type":"background"`, `"background-color":"rgba(255,0,0,1)"`, `"minzoom":2.0`}) {
		testing.expectf(t, strings.contains(json, part), "%s doesn't contain %s", json, part)
	}

	expect_ok(t, style_apply(&style, Edit_Remove_Layer(strings.clone("paper"))))
	expect_ok(t, style_add_layer_json(&style, json, nil))
	testing.expect_value(t, expect_json(t, style_layer_json(&style, "paper", context.temp_allocator)), json)
}

// A layer's source and source layer change only on layer types that take a
// source. The source need not exist yet, and an empty source layer clears
// it.
@(test)
style__json__tests__source_bindings_change_only_on_layers_that_take_a_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_with_dots(t)
	defer style_destroy(&style)
	expect_ok(t, style_add_layer_json(&style, `{"id":"paper","type":"background"}`, nil))

	set_property(t, &style, "dots", "source", `"not-yet-added"`)
	testing.expect_value(t, layer_source_id(expect_layer(t, style_layer(&style, "dots"))), "not-yet-added")
	testing.expect_value(t, property(t, &style, "dots", "source"), Maybe(string)(`"not-yet-added"`))
	set_property(t, &style, "dots", "source-layer", `"pois"`)
	testing.expect_value(t, property(t, &style, "dots", "source-layer"), Maybe(string)(`"pois"`))
	set_property(t, &style, "dots", "source-layer", `""`)
	testing.expect_value(t, property(t, &style, "dots", "source-layer"), nil)

	assert_fails(
		t,
		style_set_layer_property_json(&style, "paper", "source", `"points"`),
		.Invalid_Argument,
		`background layer "paper" does not take a source`,
	)
	assert_fails(
		t,
		style_set_layer_property_json(&style, "paper", "source-layer", `"pois"`),
		.Invalid_Argument,
		`background layer "paper" does not take a source-layer`,
	)
	testing.expect_value(t, property(t, &style, "paper", "source"), nil)
	testing.expect_value(t, property(t, &style, "paper", "source-layer"), nil)
}

// A layer's visibility reads back as the layer's JSON writes it: "visible"
// is the default and reads back as no value.
@(test)
style__json__tests__layer_visibility_round_trips_through_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_with_dots(t)
	defer style_destroy(&style)
	testing.expect_value(t, property(t, &style, "dots", "visibility"), nil)
	Visibility_Case :: struct {
		json:     string,
		expected: Maybe(string),
	}
	for c in ([?]Visibility_Case{{`"none"`, `"none"`}, {`"visible"`, nil}, {`["global-state","shown"]`, `["string",["global-state","shown"]]`}, {"null", nil}}) {
		set_property(t, &style, "dots", "visibility", c.json)
		got := property(t, &style, "dots", "visibility")
		testing.expectf(t, got == c.expected, "%v != %v: after setting %s", got, c.expected, c.json)
	}
}

@(test)
style__json__tests__the_style_light_round_trips_through_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := loaded_style()
	defer style_destroy(&style)
	light := `{"anchor":"viewport","intensity":0.5}`
	expect_ok(t, style_set_root_property_json(&style, "light", light))
	{
		json, err := style_root_property_json(&style, "light", context.temp_allocator)
		expect_ok(t, err)
		testing.expect_value(t, json, Maybe(string)(light))
	}

	assert_fails(
		t,
		style_set_root_property_json(&style, "light", `{"anchor":7}`),
		.Invalid_Argument,
		`style root property "light"`,
	)
	assert_fails(
		t,
		style_set_root_property_json(&style, "light", "{"),
		.Invalid_Argument,
		`style root property "light" is not valid JSON`,
	)
	{
		json, err := style_root_property_json(&style, "light", context.temp_allocator)
		expect_ok(t, err)
		testing.expect_value(t, json, Maybe(string)(light))
	}

	expect_ok(t, style_set_root_property_json(&style, "light", "null"))
	{
		json, err := style_root_property_json(&style, "light", context.temp_allocator)
		expect_ok(t, err)
		testing.expect_value(t, json, nil)
	}
}

@(test)
style__json__tests__global_state_reads_back_defaults_and_set_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_make(style_registry_with_builtins())
	defer style_destroy(&style)
	style_load_json(&style, `{"version":8,"sources":{},"layers":[],"state":{"theme":{"default":"light"}}}`)
	testing.expect_value(t, style_global_state_json(&style, context.temp_allocator), `{"theme":"light"}`)

	expect_ok(t, style_set_global_state_property_json(&style, "theme", `["dark",{"enabled":true}]`))
	testing.expect_value(
		t,
		style_global_state_json(&style, context.temp_allocator),
		`{"theme":["dark",{"enabled":true}]}`,
	)
	assert_fails(
		t,
		style_set_global_state_property_json(&style, "theme", "{not json"),
		.Invalid_Argument,
		"not valid JSON",
	)
	testing.expect_value(
		t,
		style_global_state_json(&style, context.temp_allocator),
		`{"theme":["dark",{"enabled":true}]}`,
	)
	expect_ok(t, style_set_global_state_property_json(&style, "theme", "null"))
	testing.expect_value(t, style_global_state_json(&style, context.temp_allocator), `{"theme":"light"}`)
}

// The root property's JSON text, in temp memory. An error fails the test.
root_property :: proc(t: ^testing.T, style: ^Style, name: string, loc := #caller_location) -> Maybe(string) {
	json, err := style_root_property_json(style, name, context.temp_allocator)
	expect_ok(t, err, loc)
	return json
}

@(test)
style__json__tests__the_light_and_the_transition_change_and_reset :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := loaded_style()
	defer style_destroy(&style)
	testing.expect_value(t, root_property(t, &style, "light"), nil)
	// A style without a transition gets the default duration.
	testing.expect_value(t, root_property(t, &style, "transition"), Maybe(string)(`{"duration":300}`))

	expect_ok(t, style_set_root_property_json(&style, "light", `{"intensity":0.5,"anchor":"viewport"}`))
	testing.expect_value(t, root_property(t, &style, "light"), Maybe(string)(`{"anchor":"viewport","intensity":0.5}`))

	// The host's settings, which the style can't set, outlast its edits.
	easing, made := cubic_bezier_interpolator_make_checked(0.0, 0.0, 0.25, 1.0)
	testing.expect(t, made)
	host := Host_Transition_Settings {
		easing                = easing,
		placement_transitions = false,
	}
	expect_ok(t, style_apply(&style, host))
	expect_ok(t, style_set_root_property_json(&style, "transition", `{"delay":50,"duration":300}`))
	testing.expect_value(t, root_property(t, &style, "transition"), Maybe(string)(`{"duration":300,"delay":50}`))
	testing.expect_value(t, style.host_transition_settings, host)
	assert_fails(t, style_set_root_property_json(&style, "transition", "{"), .Invalid_Argument, "not valid JSON")

	expect_ok(t, style_set_root_property_json(&style, "light", "null"))
	expect_ok(t, style_set_root_property_json(&style, "transition", "null"))
	testing.expect_value(t, root_property(t, &style, "light"), nil)
	testing.expect_value(t, root_property(t, &style, "transition"), Maybe(string)(`{"duration":300}`))
	testing.expect_value(t, style.host_transition_settings, host)
}

@(test)
style__json__tests__the_sky_and_the_projection_change_and_reset :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := loaded_style()
	defer style_destroy(&style)
	testing.expect_value(t, root_property(t, &style, "sky"), nil)
	testing.expect_value(t, root_property(t, &style, "projection"), nil)

	expect_ok(t, style_set_root_property_json(&style, "sky", `{"sky-color":"#ff0000","atmosphere-blend":0.5}`))
	testing.expect_value(
		t,
		root_property(t, &style, "sky"),
		Maybe(string)(`{"sky-color":"rgba(255,0,0,1)","atmosphere-blend":0.5}`),
	)
	expect_ok(t, style_set_root_property_json(&style, "projection", `{"type":"globe"}`))
	testing.expect_value(t, root_property(t, &style, "projection"), Maybe(string)(`{"type":"globe"}`))
	{
		evaluated := projection_evaluate(style.projection, 0.0)
		defer projection_definition_destroy(&evaluated)
		expected := projection_definition_make(Projection_Name(PROJECTION_NAME_VERTICAL_PERSPECTIVE))
		defer projection_definition_destroy(&expected)
		testing.expect(t, projection_definition_equal(&evaluated, &expected))
	}

	assert_fails(
		t,
		style_set_root_property_json(&style, "projection", `{"type":"cylinder"}`),
		.Invalid_Argument,
		`style root property "projection"`,
	)
	assert_fails(
		t,
		style_set_root_property_json(&style, "sky", `{"sky-color":7}`),
		.Invalid_Argument,
		`style root property "sky"`,
	)
	testing.expect_value(t, root_property(t, &style, "projection"), Maybe(string)(`{"type":"globe"}`))

	expect_ok(t, style_set_root_property_json(&style, "sky", "null"))
	expect_ok(t, style_set_root_property_json(&style, "projection", "null"))
	testing.expect(t, style.sky == nil)
	testing.expect_value(t, root_property(t, &style, "projection"), nil)
}

@(test)
style__json__tests__a_sky_without_properties_reads_as_an_empty_object :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := loaded_style()
	defer style_destroy(&style)
	testing.expect_value(t, root_property(t, &style, "sky"), nil)
	style_load_json(&style, `{"version":8,"sources":{},"layers":[],"sky":{}}`)
	testing.expect_value(t, root_property(t, &style, "sky"), Maybe(string)("{}"))
	expect_ok(t, style_set_root_property_json(&style, "sky", "null"))
	testing.expect_value(t, root_property(t, &style, "sky"), nil)
	expect_ok(t, style_set_root_property_json(&style, "sky", "{}"))
	testing.expect_value(t, root_property(t, &style, "sky"), Maybe(string)("{}"))
}

@(test)
style__json__tests__a_registered_projection_reads_back_by_its_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := loaded_style()
	defer style_destroy(&style)
	expect_ok(t, style_set_root_property_json(&style, "projection", `{"type":"EPSG:3413"}`))
	testing.expect_value(t, root_property(t, &style, "projection"), Maybe(string)(`{"type":"EPSG:3413"}`))
	testing.expect_value(t, projection_plain_name(style.projection) or_else "", "EPSG:3413")

	expect_ok(t, style_set_root_property_json(&style, "projection", `{"type":"mercator"}`))
	testing.expect_value(t, root_property(t, &style, "projection"), Maybe(string)(`{"type":"mercator"}`))
	testing.expect_value(t, projection_plain_name(style.projection) or_else "", "mercator")
}

@(test)
style__json__tests__the_projection_reads_the_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	globe := projection_definition_make(Projection_Name(PROJECTION_NAME_VERTICAL_PERSPECTIVE))
	defer projection_definition_destroy(&globe)
	mercator := projection_definition_make(Projection_Name(PROJECTION_NAME_MERCATOR))
	defer projection_definition_destroy(&mercator)
	style := style_make(style_registry_with_builtins())
	defer style_destroy(&style)
	style_load_json(
		&style,
		`{"version":8,"sources":{},"layers":[],
            "state":{"projectionType":{"default":"vertical-perspective"},"theme":{"default":"light"}},
            "projection":{"type":["global-state","projectionType"]}}`,
	)
	expect_projection(t, &style, &globe)

	{
		before := support.arc_clone(style.projection)
		defer support.arc_release(before)
		expect_ok(t, style_set_global_state_property_json(&style, "projectionType", `"mercator"`))
		expect_projection(t, &style, &mercator)
		testing.expectf(t, before != style.projection, "a new projection, for the map to notice")
	}

	{
		before := support.arc_clone(style.projection)
		defer support.arc_release(before)
		expect_ok(t, style_set_global_state_property_json(&style, "theme", `"dark"`))
		testing.expectf(t, before == style.projection, "a property the projection doesn't read")
	}

	expect_ok(t, style_set_global_state_property_json(&style, "projectionType", "null"))
	expect_projection(t, &style, &globe)

	expect_ok(t, style_set_global_state_property_json(&style, "projectionType", `"mercator"`))
	expect_ok(t, style_set_root_property_json(&style, "projection", `{"type":["global-state","projectionType"]}`))
	expect_projection(t, &style, &mercator)

	expect_ok(
		t,
		style_set_root_property_json(&style, "state", `{"projectionType":{"default":"vertical-perspective"}}`),
	)
	expect_projection(t, &style, &globe)
}

// Checks the style's projection at zoom 0.
expect_projection :: proc(t: ^testing.T, style: ^Style, expected: ^Projection_Definition, loc := #caller_location) {
	evaluated := projection_evaluate(style.projection, 0.0)
	defer projection_definition_destroy(&evaluated)
	testing.expect(t, projection_definition_equal(&evaluated, expected), loc = loc)
}

@(test)
style__json__tests__the_terrain_changes_resets_and_reads_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem_style :: proc(terrain: string) -> string {
		return strings.concatenate(
			{
				`{"version":8,"sources":{"dem":`,
				DEM_SOURCE,
				`,"points":`,
				EMPTY_GEOJSON_SOURCE,
				`},"layers":[],"terrain":`,
				terrain,
				`}`,
			},
			context.temp_allocator,
		)
	}
	style := style_make(style_registry_with_builtins())
	defer style_destroy(&style)
	style_load_json(&style, dem_style(`{"source":"dem"}`))
	testing.expect_value(t, root_property(t, &style, "terrain"), Maybe(string)(`{"source":"dem","exaggeration":1.0}`))
	style_load_json(&style, dem_style(`{"source":"dem","exaggeration":0.3}`))
	testing.expect_value(t, root_property(t, &style, "terrain"), Maybe(string)(`{"source":"dem","exaggeration":0.3}`))

	expect_ok(t, style_set_root_property_json(&style, "terrain", `{"source":"dem","exaggeration":2.5}`))
	testing.expect_value(t, root_property(t, &style, "terrain"), Maybe(string)(`{"source":"dem","exaggeration":2.5}`))
	Terrain_Case :: struct {
		json:    string,
		message: string,
	}
	for c in ([?]Terrain_Case{{`{"source":"points"}`, "not a raster-dem source"}, {`{"exaggeration":2}`, "must have a source"}, {`{"source":3}`, "source must be a string"}, {`{"source":"dem","exaggeration":"high"}`, "exaggeration must be a number"}, {`{"source":"dem","exaggeration":-1}`, "exaggeration must be at least 0"}, {"[]", "terrain must be an object"}}) {
		assert_fails(t, style_set_root_property_json(&style, "terrain", c.json), .Invalid_Argument, c.message)
	}
	testing.expect_value(t, root_property(t, &style, "terrain"), Maybe(string)(`{"source":"dem","exaggeration":2.5}`))

	expect_ok(t, style_set_root_property_json(&style, "terrain", "null"))
	testing.expect_value(t, root_property(t, &style, "terrain"), nil)

	// A terrain that the style dropped as it loaded doesn't read back.
	style_load_json(&style, dem_style(`{"source":"points"}`))
	testing.expect_value(t, root_property(t, &style, "terrain"), nil)
}

@(test)
style__json__tests__a_new_state_resets_every_global_state_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_make(style_registry_with_builtins())
	defer style_destroy(&style)
	style_load_json(&style, `{"version":8,"sources":{},"layers":[],"state":{"theme":{"default":"light"}}}`)
	testing.expect_value(t, root_property(t, &style, "state"), Maybe(string)(`{"theme":{"default":"light"}}`))
	expect_ok(t, style_set_global_state_property_json(&style, "theme", `"dark"`))

	expect_ok(t, style_set_root_property_json(&style, "state", `{"theme":{"default":"sepia"},"scale":{"default":2}}`))
	testing.expect_value(t, style_global_state_json(&style, context.temp_allocator), `{"scale":2,"theme":"sepia"}`)
	testing.expect_value(
		t,
		root_property(t, &style, "state"),
		Maybe(string)(`{"scale":{"default":2},"theme":{"default":"sepia"}}`),
	)
	assert_fails(
		t,
		style_set_root_property_json(&style, "state", `{"theme":"sepia"}`),
		.Invalid_Argument,
		`state property "theme" must be an object`,
	)

	expect_ok(t, style_set_root_property_json(&style, "state", "null"))
	testing.expect_value(t, root_property(t, &style, "state"), nil)
	testing.expect_value(t, style_global_state_json(&style, context.temp_allocator), "{}")
}

@(test)
style__json__tests__other_root_properties_read_as_loaded_and_reject_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_make(style_registry_with_builtins())
	defer style_destroy(&style)
	style_load_json(&style, `{"version":8,"name":"plain","sources":{},"layers":[],"zoom":3}`)
	testing.expect_value(t, root_property(t, &style, "version"), Maybe(string)("8"))
	testing.expect_value(t, root_property(t, &style, "name"), Maybe(string)(`"plain"`))
	testing.expect_value(t, root_property(t, &style, "zoom"), Maybe(string)("3"))
	testing.expect_value(t, root_property(t, &style, "sprite"), nil)

	Change_Case :: struct {
		name:  string,
		value: string,
	}
	for c in ([?]Change_Case{{"zoom", "4"}, {"sprite", `"sprite"`}, {"glyphs", `"{fontstack}"`}}) {
		assert_fails(
			t,
			style_set_root_property_json(&style, c.name, c.value),
			.Unsupported,
			strings.concatenate({`"`, c.name, `"`}, context.temp_allocator),
		)
	}
	testing.expect_value(t, root_property(t, &style, "zoom"), Maybe(string)("3"))

	for name in ([?]string{"layers", "sources", "Light", "fog"}) {
		assert_fails(
			t,
			style_set_root_property_json(&style, name, "{}"),
			.Invalid_Argument,
			"not a style root property",
		)
		_, read_err := style_root_property_json(&style, name, context.temp_allocator)
		assert_fails(t, read_err, .Invalid_Argument, "not a style root property")
	}
}

@(test)
style__json__tests__add_layer_json_accepts_any_source_kind_on_every_source_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type, layer_type_err := dynamic_style_layer_type_create(
		Dynamic_Layer_Desc {
			info = Layer_Type_Info{name = "test:any-source", source = .Any, from_json = true},
			properties = make([dynamic]Dynamic_Property_Desc),
			reports_content_elevation = false,
		},
	)
	if layer_type_err != nil {
		testing.fail_now(t, "called `Result::unwrap()` on an `Err` value")
	}
	// The type's own face, whose strong reference moves into the registry.
	any_type: ^Erased_Style_Layer_Type = &layer_type.erased_style_layer_type
	layer_types := [1]^Erased_Style_Layer_Type{any_type}
	source_types := [2]^Erased_Style_Source_Type {
		style_source_entry(Geo_Json_Source_Type),
		style_source_entry(Raster_Dem_Source_Type),
	}
	registry := support.arc_create(
		style_registry_make(functions_with_builtins(), layer_types[:], source_types[:], {}, {}),
		style_registry_destroy,
	)

	style := style_make(registry)
	defer style_destroy(&style)
	style_load_json(&style, `{"version":8,"sources":{},"layers":[]}`)
	style_add_source_json(&style, "points", EMPTY_GEOJSON_SOURCE)
	style_add_source_json(&style, "dem", DEM_SOURCE)

	expect_ok(t, style_add_layer_json(&style, `{"id":"any-geo","type":"test:any-source","source":"points"}`, nil))
	expect_ok(t, style_add_layer_json(&style, `{"id":"any-dem","type":"test:any-source","source":"dem"}`, nil))
	testing.expect_value(t, layer_list_len(style.layers), 2)
}

// `style_add_layer` refuses a layer below one that the style lacks, as
// `style_add_layer_json` does before it gets there.
@(test)
port__style__json__a_layer_goes_below_a_layer_the_style_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_with_dots(t)
	defer style_destroy(&style)
	assert_fails(
		t,
		style_add_layer(&style, new_layer("background", "paper", ""), "absent-layer"),
		.Not_Found,
		`before_layer_id "absent-layer" does not exist`,
	)
	testing.expect_value(t, layer_list_len(style.layers), 1)
	expect_ok(t, style_add_layer(&style, new_layer("background", "paper", ""), "dots"))
	index, found := layer_list_index_of(style.layers, "paper")
	testing.expect(t, found && index == 0)
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// What the JSON-text calls answer to a script of them, against what mln-rs
	// answers (testdata/style-style-02/README.md): the texts they read back and the
	// kind and message of each error. The script sets a `within` filter.
	@(test)
	port__style__json__answers_as_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := testkit.package_file("testdata/style-style-02/json_calls.txt")
		golden, read_err := os.read_entire_file(path, context.allocator)
		defer delete(golden)
		if read_err != nil {
			testing.fail_now(t, path)
		}
		// The style's memory comes from an allocator of its own, and a call leaves
		// nothing in its caller's but the answer.
		styles, callers: mem.Tracking_Allocator
		mem.tracking_allocator_init(&styles, context.allocator)
		defer mem.tracking_allocator_destroy(&styles)
		mem.tracking_allocator_init(&callers, context.allocator)
		defer mem.tracking_allocator_destroy(&callers)
		defer testing.expect_value(t, len(styles.allocation_map), 0)
		styles_allocator := mem.tracking_allocator(&styles)
		style := style_make(style_registry_with_builtins(styles_allocator), styles_allocator)
		defer style_destroy(&style)
		context.allocator = mem.tracking_allocator(&callers)
		calls, wrong := 0, 0
		rest := string(golden)
		for call in strings.split_lines_iterator(&rest) {
			expected, ok := strings.split_lines_iterator(&rest)
			if !testing.expect(t, ok && strings.has_prefix(expected, "= "), call) {
				return
			}
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			answer := json_call(&style, strings.split(call, "\t", context.temp_allocator))
			defer delete(answer)
			if !testing.expectf(
				t,
				len(callers.allocation_map) == (1 if answer != "" else 0),
				"%s\n  leaves memory with its caller",
				call,
			) {
				return
			}
			if answer != expected[2:] {
				testing.expectf(t, false, "%s\n  answers %s\n  not     %s", call, answer, expected[2:])
				wrong += 1
				if wrong == 20 {
					return
				}
			}
			calls += 1
		}
		testing.expect_value(t, calls, JSON_CALLS)
	}
}

// Runs one call of the script, an operation and its arguments, and returns
// its answer as the oracle prints it, from `context.allocator`.
json_call :: proc(style: ^Style, call: []string) -> string {
	unit :: proc(err: Error) -> string {
		if err != nil {
			return fmt.aprintf("%s %s", error_kind_debug_names[err.kind], err.message)
		}
		return strings.clone("ok")
	}
	read :: proc(json_: Maybe(string), err: Error) -> string {
		if err != nil {
			return unit(err)
		}
		return json_.? or_else strings.clone("none")
	}
	argument :: proc(call: []string, index: int) -> Maybe(string) {
		return call[index] if index < len(call) else nil
	}
	answer: string
	switch call[0] {
	case "new":
		allocator := style.allocator
		style_destroy(style)
		registry :=
			style_registry_experimental_builtins(allocator) if call[1] == "experimental" else style_registry_with_builtins(allocator)
		style^ = style_make(registry, allocator)
		answer = strings.clone("ok")
	case "load":
		style_load_json(style, call[1])
		answer = strings.clone("ok")
	case "source":
		style_add_source_json(style, call[1], call[2])
		answer = strings.clone("ok")
	case "add":
		answer = unit(style_add_layer_json(style, call[1], argument(call, 2)))
	case "move":
		answer = unit(style_move_layer(style, call[1], argument(call, 2)))
	case "layers":
		ids := make([dynamic]string, context.temp_allocator)
		layers := style_layers(style)
		for layer in style_layers_next(&layers) {
			append(&ids, layer_id(layer))
		}
		answer = strings.join(ids[:], " ")
	case "layer":
		answer = style_layer_json(style, call[1]) or_else strings.clone("none")
	case "set":
		answer = unit(style_set_layer_property_json(style, call[1], call[2], call[3]))
	case "get":
		answer = read(style_layer_property_json(style, call[1], call[2]))
	case "set-root":
		answer = unit(style_set_root_property_json(style, call[1], call[2]))
	case "get-root":
		answer = read(style_root_property_json(style, call[1]))
	case "transition":
		// In nanoseconds, finer than style JSON sets one.
		nanoseconds :: proc(text: string) -> Maybe(time.Duration) {
			value, ok := strconv.parse_i64(text)
			return time.Duration(value) if ok else nil
		}
		answer = unit(
			style_apply(style, Property_Transition{duration = nanoseconds(call[1]), delay = nanoseconds(call[2])}),
		)
	case "set-state":
		answer = unit(style_set_global_state_property_json(style, call[1], call[2]))
	case "state":
		answer = style_global_state_json(style)
	case:
		answer = strings.clone("no such operation")
	}
	return answer
}
