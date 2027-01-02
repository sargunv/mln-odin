#+test
#+private file
package mln_style

import "core:fmt"
import "core:slice"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The layer `json` describes, or the reason it is refused: exactly one of
// `layer` and `message` is set. Free the layer with `layer_destroy` and the
// message with `delete`.
convert :: proc(json_: string) -> (layer: Layer, message: Maybe(string)) {
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	error: Convertible_Error
	ok: bool
	layer, ok = convert_layer(registry, &convertible, &error)
	if !ok {
		return {}, error.message
	}
	convertible_error_destroy(&error)
	return layer, nil
}

// `json`, a symbol layer on the source `s` with the layout members `layout`.
// Returns memory from `context.temp_allocator`.
symbol :: proc(layout: string) -> string {
	return fmt.tprintf(`{{"id": "symbol", "type": "symbol", "source": "s", "layout": {{%s}}}}`, layout)
}

// The sorted keys of the object `value`. Borrows `value`'s keys; the slice
// is from `context.temp_allocator`.
keys :: proc(t: ^testing.T, value: ^Feature_Value) -> []string {
	object, ok := value.(^Value_Object)
	if !ok {
		testing.fail_now(t, fmt.tprintf("%v isn't an object", value^))
	}
	keys := slice.clone(sorted_map_keys(object), context.temp_allocator)
	slice.sort(keys)
	return keys
}

// The collision groups property of a symbol layer that sets `groups` in its
// layout. Free it with `property_value_destroy`.
collision_groups :: proc(t: ^testing.T, groups: string) -> Property_Value([dynamic]string) {
	json := symbol(fmt.tprintf(`"org.maplibre.mlnrs:symbol-collision-groups": %s`, groups))
	registry := style_registry_experimental_builtins()
	defer support.arc_release(registry)
	value := parse_json(json)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	layer, ok := convert_layer(registry, &convertible, &error)
	if !ok {
		testing.fail_now(t, error.message)
	}
	defer layer_destroy(&layer)
	property := erased_layer_style_collision_groups(layer.style)
	if property == nil {
		testing.fail_now(t, "a symbol layer has collision groups")
	}
	return property_value_clone(property)
}

@(test)
layer__convert__tests__a_symbol_layer_is_in_the_collision_groups_its_layout_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		layer, message := convert(symbol(""))
		if m, failed := message.?; failed {
			testing.fail_now(t, m)
		}
		defer layer_destroy(&layer)
		undefined: Property_Value([dynamic]string) = Property_Value_Undefined{}
		property := erased_layer_style_collision_groups(layer.style)
		testing.expect(t, property != nil && property_value_equal(property, &undefined))
	}
	{
		groups := collision_groups(t, `["pins", "labels"]`)
		defer property_value_destroy(&groups)
		constant := slice.clone_to_dynamic([]string{"pins", "labels"})
		defer delete(constant)
		expected: Property_Value([dynamic]string) = constant
		testing.expect(t, property_value_equal(&groups, &expected))
	}
	{
		groups := collision_groups(t, "[]")
		defer property_value_destroy(&groups)
		empty: [dynamic]string
		expected: Property_Value([dynamic]string) = empty
		testing.expect(t, property_value_equal(&groups, &expected))
	}
	{
		groups := collision_groups(t, `["literal", ["pins"]]`)
		defer property_value_destroy(&groups)
		constant := slice.clone_to_dynamic([]string{"pins"})
		defer delete(constant)
		expected: Property_Value([dynamic]string) = constant
		testing.expect(t, property_value_equal(&groups, &expected))
	}

	{
		groups := collision_groups(t, `["step", ["zoom"], ["literal", ["pins"]], 10, ["literal", ["default"]]]`)
		defer property_value_destroy(&groups)
		testing.expect(t, property_value_is_expression(&groups))
	}
	{
		groups := collision_groups(t, `["global-state", "groups"]`)
		defer property_value_destroy(&groups)
		testing.expect(t, property_value_is_expression(&groups))
	}

	registry := style_registry_experimental_builtins()
	defer support.arc_release(registry)
	for invalid_value in ([]string{`"pins"`, `["get", "groups"]`}) {
		invalid := parse_json(symbol(fmt.tprintf(`"org.maplibre.mlnrs:symbol-collision-groups": %s`, invalid_value)))
		defer serde_json.value_destroy(&invalid)
		convertible := convertible_from_t(&invalid)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		layer, ok := convert_layer(registry, &convertible, &error)
		testing.expectf(t, !ok, "%s", invalid_value)
		if ok {
			layer_destroy(&layer)
		}
	}
}

@(test)
layer__convert__tests__a_layer_reads_its_root_members_and_transitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, message := convert(
		`{"type": "symbol", "id": "symbol", "source": "composite", "source-layer": "landmarks",
            "filter": ["has", "monuments"], "minzoom": 12, "maxzoom": 18}`,
	)
	if m, failed := message.?; failed {
		testing.fail_now(t, m)
	}
	defer layer_destroy(&layer)
	testing.expect_value(t, layer_id(&layer), "symbol")
	testing.expect_value(t, layer_source_id(&layer), "composite")
	testing.expect_value(t, layer_source_layer(&layer), "landmarks")
	testing.expect_value(t, layer_min_zoom(&layer), 12.0)
	testing.expect_value(t, layer_max_zoom(&layer), 18.0)
	filter := layer_filter(&layer)
	defer filter_destroy(&filter)
	serialized := filter_serialize(&filter)
	defer feature_value_destroy(&serialized)
	json := value_to_json(&serialized)
	defer serde_json.value_destroy(&json)
	expected := parse_json(`["has", "monuments"]`)
	defer serde_json.value_destroy(&expected)
	testing.expect(t, serde_json.value_equal(json, expected))

	background, background_message := convert(
		`{"type": "background", "id": "background",
            "paint": {"background-color-transition": {"duration": 400, "delay": 500}}}`,
	)
	if m, failed := background_message.?; failed {
		testing.fail_now(t, m)
	}
	defer layer_destroy(&background)
	options := style_of(Background, &background).paint.background_color.options
	testing.expect_value(t, options.duration, Maybe(time.Duration)(400 * time.Millisecond))
	testing.expect_value(t, options.delay, Maybe(time.Duration)(500 * time.Millisecond))
}

// A layer serializes the members it sets and no defaults, to JSON that
// converts back to the same layer.
@(test)
layer__convert__tests__a_layer_serializes_only_the_members_it_sets :: proc(t: ^testing.T) {
	testkit.begin(t)
	background, background_message := convert(`{"type": "background", "id": "background"}`)
	if m, failed := background_message.?; failed {
		testing.fail_now(t, m)
	}
	defer layer_destroy(&background)
	background_serialized := layer_serialize(&background)
	defer feature_value_destroy(&background_serialized)
	testing.expect(t, slice.equal(keys(t, &background_serialized), []string{"id", "type"}))

	layer, message := convert(
		`{"type": "symbol", "id": "symbol", "source": "composite", "source-layer": "landmarks",
            "filter": ["has", "monuments"], "minzoom": 12, "maxzoom": 18,
            "layout": {
                "visibility": "none",
                "text-field": ["format", "Hello", ["image", ["get", "world"]], "Example",
                               {"text-color": "rgba(128, 255, 39, 1)"}],
                "icon-image": ["image", ["get", "landmark_image"]],
                "text-size": 24
            },
            "paint": {"text-color": "turquoise", "text-color-transition": {"duration": 300, "delay": 100}}}`,
	)
	if m, failed := message.?; failed {
		testing.fail_now(t, m)
	}
	defer layer_destroy(&layer)
	serialized := layer_serialize(&layer)
	defer feature_value_destroy(&serialized)
	testing.expect(
		t,
		slice.equal(
			keys(t, &serialized),
			[]string{"filter", "id", "layout", "maxzoom", "minzoom", "paint", "source", "source-layer", "type"},
		),
	)
	object := serialized.(^Value_Object)
	layout, has_layout := sorted_map_get(object, "layout")
	testing.expect(t, has_layout)
	if has_layout {
		testing.expect(
			t,
			slice.equal(keys(t, layout), []string{"icon-image", "text-field", "text-size", "visibility"}),
		)
	}
	paint, has_paint := sorted_map_get(object, "paint")
	testing.expect(t, has_paint)
	if has_paint {
		testing.expect(t, slice.equal(keys(t, paint), []string{"text-color", "text-color-transition"}))
	}

	json := value_to_json(&serialized)
	defer serde_json.value_destroy(&json)
	text := serde_json.to_string(json)
	defer delete(text)
	again, again_message := convert(text)
	if m, failed := again_message.?; failed {
		testing.fail_now(t, m)
	}
	defer layer_destroy(&again)
	again_serialized := layer_serialize(&again)
	defer feature_value_destroy(&again_serialized)
	testing.expect(t, feature_value_equal(&serialized, &again_serialized))
}

@(test)
layer__convert__tests__set_property_changes_the_root_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, message := convert(`{"type": "symbol", "id": "symbol", "source": "composite"}`)
	if m, failed := message.?; failed {
		testing.fail_now(t, m)
	}
	defer layer_destroy(&layer)
	properties := [?][2]string {
		{"source", `"composite_2"`},
		{"source-layer", `"poi"`},
		{"minzoom", "1"},
		{"maxzoom", "22"},
	}
	for property in properties {
		name, json := property[0], property[1]
		value := parse_json(json)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		error := layer_set_property(&layer, name, &convertible, nil)
		testing.expectf(t, error == nil, "%s", name)
		if e, failed := error.?; failed {
			convertible_error_destroy(&e)
		}
	}
	testing.expect_value(t, layer_source_id(&layer), "composite_2")
	testing.expect_value(t, layer_source_layer(&layer), "poi")
	testing.expect_value(t, layer_min_zoom(&layer), 1.0)
	testing.expect_value(t, layer_max_zoom(&layer), 22.0)
}

@(test)
layer__convert__tests__an_invalid_layer_is_refused_with_a_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		json:  string,
		error: string,
	} {
		{"[]", "layer must be an object"},
		{`{"type": "background"}`, "layer must have an id"},
		{`{"id": 1, "type": "background"}`, "layer id must be a string"},
		{`{"id": "a"}`, "layer must have a type"},
		{`{"id": "a", "type": "background", "layout": 1}`, "layer 'a': layout must be an object"},
		{`{"id": "a", "type": "background", "paint": 1}`, "layer 'a': paint must be an object"},
		// An array that isn't an expression, such as an array of sections.
		{symbol(`"text-field": [["foo"]]`), "value must be a string"},
		{symbol(`"text-field": [["foo", {"font-scale": 2}], [["image", "bar"]]]`), "value must be a string"},
		{symbol(`"text-field": [1]`), "value must be a string"},
		{symbol(`"icon-image": [["foo"]]`), "value must be a string"},
		// `viewport-glyph` is a value of `text-rotation-alignment` only.
		{symbol(`"text-pitch-alignment": "viewport-glyph"`), "value must be a valid enumeration value"},
		{symbol(`"icon-rotation-alignment": "viewport-glyph"`), "value must be a valid enumeration value"},
		{symbol(`"icon-pitch-alignment": "viewport-glyph"`), "value must be a valid enumeration value"},
		{symbol(`"symbol-height-anchor": "sky"`), "value must be a valid enumeration value"},
		// Properties placed in the wrong scope are rejected.
		{symbol(`"text-color": "red"`), "layer 'symbol' doesn't support property 'text-color'"},
		{
			symbol(`"text-color-transition": {"duration": 100}`),
			"layer 'symbol' doesn't support property 'text-color-transition'",
		},
		{symbol(`"minzoom": 5`), "layer 'symbol' doesn't support property 'minzoom'"},
		{
			`{"id": "symbol", "type": "symbol", "source": "s", "paint": {"text-size": 12}}`,
			"layer 'symbol' doesn't support property 'text-size'",
		},
		{
			`{"id": "symbol", "type": "symbol", "source": "s", "paint": {"visibility": "none"}}`,
			"layer 'symbol' doesn't support property 'visibility'",
		},
		{
			`{"id": "symbol", "type": "symbol", "source": "s", "paint": {"minzoom": 5}}`,
			"layer 'symbol' doesn't support property 'minzoom'",
		},
	}
	for c in cases {
		layer, message := convert(c.json)
		m, failed := message.?
		if !failed {
			layer_destroy(&layer)
			testing.expectf(t, false, "%s: converted", c.json)
			continue
		}
		testing.expectf(t, m == c.error, "%s: %q != %q", c.json, m, c.error)
		delete(m)
	}
	layer, message := convert(symbol(`"text-rotation-alignment": "viewport-glyph"`))
	if m, failed := message.?; failed {
		testing.expectf(t, false, "%s", m)
		delete(m)
	} else {
		layer_destroy(&layer)
	}
}

// `symbol-height-anchor` takes a constant or a zoom expression, and is
// `ground` where a layer leaves it out.
@(test)
layer__convert__tests__symbol_height_anchor_defaults_to_the_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	evaluate :: proc(t: ^testing.T, layout: string, zoom: f64) -> Symbol_Height_Anchor_Type {
		layer, message := convert(symbol(layout))
		if m, failed := message.?; failed {
			testing.fail_now(t, m)
		}
		defer layer_destroy(&layer)
		parameters := property_evaluation_parameters_make(zoom)
		defer property_evaluation_parameters_destroy(&parameters)
		evaluated := symbol_layout_properties_evaluate(&style_of(Symbol, &layer).layout, &parameters)
		defer symbol_layout_properties_destroy(&evaluated)
		return evaluated_uniform(&evaluated.symbol_height_anchor)
	}
	step :: `"symbol-height-anchor": ["step", ["zoom"], "ground", 12, "absolute"]`
	cases := [?]struct {
		layout:   string,
		zoom:     f64,
		expected: Symbol_Height_Anchor_Type,
	} {
		{"", 10.0, .Ground},
		{`"symbol-height-anchor": "absolute"`, 10.0, .Absolute},
		{step, 10.0, .Ground},
		{step, 13.0, .Absolute},
	}
	for c in cases {
		got := evaluate(t, c.layout, c.zoom)
		testing.expectf(t, got == c.expected, "%s at %v: %v != %v", c.layout, c.zoom, got, c.expected)
	}
}

// `layer_set_property` of the JSON `value`; whether it is refused.
set_refused :: proc(layer: ^Layer, name, value: string, scope: Property_Scope) -> bool {
	json := parse_json(value)
	defer serde_json.value_destroy(&json)
	convertible := convertible_from_t(&json)
	return layer_set_property(layer, name, &convertible, scope) != nil
}

// The layer `json_` describes in a style with experimental features. Free it with
// `layer_destroy`.
convert_experimental :: proc(t: ^testing.T, json_: ^serde_json.Value) -> Layer {
	registry := style_registry_experimental_builtins()
	defer support.arc_release(registry)
	convertible := convertible_from_t(json_)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	layer, ok := convert_layer(registry, &convertible, &error)
	testing.expect(t, ok, error.message)
	return layer
}

// Free the result with `layer_destroy`.
layer_with_section_palette :: proc(t: ^testing.T) -> Layer {
	field :: `["format", "a", {"org.maplibre.mlnrs:text-override-colors":{"4":"#afa"}}, "b", {}]`
	json := parse_json(symbol(`"text-field":` + field))
	defer serde_json.value_destroy(&json)
	layer := convert_experimental(t, &json)
	palette :: `{"4":"blue", "0":["get","cap"], "42":"white"}`
	testing.expect(t, !set_refused(&layer, TEXT_OVERRIDE_COLORS, palette, .Paint))
	return layer
}

// Whether setting `name` to `json_` is refused and leaves the layer as it was.
an_invalid_edit_leaves_the_layer_unchanged :: proc(t: ^testing.T, name, json_: string, scope: Property_Scope) {
	layer := layer_with_section_palette(t)
	defer layer_destroy(&layer)
	before := layer_serialize(&layer)
	defer feature_value_destroy(&before)
	testing.expect(t, set_refused(&layer, name, json_, scope))
	after := layer_serialize(&layer)
	defer feature_value_destroy(&after)
	testing.expect(t, feature_value_equal(&after, &before))
}

@(test)
layer__convert__tests__an_invalid_palette_edit_leaves_the_layer_unchanged__case_1_fourth_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(t, TEXT_OVERRIDE_COLORS, `{"1":"red", "2":"blue", "3":"white"}`, .Paint)
}

@(test)
layer__convert__tests__an_invalid_palette_edit_leaves_the_layer_unchanged__case_2_foreground :: proc(t: ^testing.T) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(t, TEXT_OVERRIDE_COLORS, `{"65535":"red"}`, .Paint)
}

@(test)
layer__convert__tests__an_invalid_palette_edit_leaves_the_layer_unchanged__case_3_leading_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(t, TEXT_OVERRIDE_COLORS, `{"02":"red"}`, .Paint)
}

@(test)
layer__convert__tests__an_invalid_palette_edit_leaves_the_layer_unchanged__case_4_invalid_key_even_when_null :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(t, TEXT_OVERRIDE_COLORS, `{"00":null}`, .Paint)
}

@(test)
layer__convert__tests__an_invalid_palette_edit_leaves_the_layer_unchanged__case_5_invalid_color :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(t, TEXT_OVERRIDE_COLORS, `{"0":4}`, .Paint)
}

@(test)
layer__convert__tests__an_invalid_palette_edit_leaves_the_layer_unchanged__case_6_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(t, TEXT_OVERRIDE_COLORS, "[]", .Paint)
}

@(test)
layer__convert__tests__an_invalid_section_palette_leaves_the_layer_unchanged__case_1_fourth_index :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(
		t,
		"text-field",
		`["format", "X", {"org.maplibre.mlnrs:text-override-colors":{"5":"red"}}]`,
		.Layout,
	)
}

@(test)
layer__convert__tests__an_invalid_section_palette_leaves_the_layer_unchanged__case_2_leading_zero :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(
		t,
		"text-field",
		`["format", "X", {"org.maplibre.mlnrs:text-override-colors":{"00":"red"}}]`,
		.Layout,
	)
}

@(test)
layer__convert__tests__an_invalid_section_palette_leaves_the_layer_unchanged__case_3_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	an_invalid_edit_leaves_the_layer_unchanged(
		t,
		"text-field",
		`["format", ["image", "X"], {"org.maplibre.mlnrs:text-override-colors":{"4":"red"}}]`,
		.Layout,
	)
}

@(test)
layer__convert__tests__a_palette_round_trip_preserves_layer_and_section_overrides :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := layer_with_section_palette(t)
	defer layer_destroy(&layer)
	before := layer_serialize(&layer)
	defer feature_value_destroy(&before)
	registry := style_registry_experimental_builtins()
	defer support.arc_release(registry)
	convertible := convertible_from_t(&before)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	copy, ok := convert_layer(registry, &convertible, &error)
	testing.expect(t, ok, error.message)
	defer layer_destroy(&copy)
	after := layer_serialize(&copy)
	defer feature_value_destroy(&after)
	testing.expect(t, feature_value_equal(&after, &before))
}

@(test)
layer__convert__tests__changing_palette_values_reuses_layout_but_removing_an_index_invalidates_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer := layer_with_section_palette(t)
	defer layer_destroy(&layer)
	before := support.arc_clone(layer.style)
	defer erased_layer_style_release(before)
	needs_layout :: proc(t: ^testing.T, layer: ^Layer, before: ^Erased_Layer_Style, json_: string) -> bool {
		testing.expect(t, !set_refused(layer, TEXT_OVERRIDE_COLORS, json_, .Paint))
		return erased_layer_style_relayout_difference(layer.style, before)
	}
	testing.expect(t, !needs_layout(t, &layer, before, `{"0":"green","42":"red","4":"pink"}`))
	testing.expect(t, needs_layout(t, &layer, before, `{"0":"green"}`))
}

@(test)
layer__convert__tests__a_section_palette_requires_experimental_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, message := convert(
		symbol(`"text-field":["format", "a", {"org.maplibre.mlnrs:text-override-colors":{"4":"red"}}]`),
	)
	m, failed := message.?
	testing.expect(t, failed)
	delete(m)
	layer_destroy(&layer)
}

@(test)
layer__convert__tests__palette_paint_and_its_transition_require_experimental_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	for c in ([?][2]string{{"", `{"0":"green"}`}, {"-transition", `{"duration":120}`}}) {
		suffix, value := c[0], c[1]
		text := fmt.tprintf(
			`{{"id":"color","type":"symbol","source":"s","paint":{{"org.maplibre.mlnrs:text-override-colors%s":%s}}}}`,
			suffix,
			value,
		)
		refused, message := convert(text)
		m, failed := message.?
		testing.expect(t, failed, suffix)
		delete(m)
		layer_destroy(&refused)
		json := parse_json(text)
		defer serde_json.value_destroy(&json)
		layer := convert_experimental(t, &json)
		defer layer_destroy(&layer)
		property := layer_property(&layer, fmt.tprintf("org.maplibre.mlnrs:text-override-colors%s", suffix))
		defer style_property_destroy(&property)
		_, is_object := property.value.(^Value_Object)
		testing.expect(t, is_object, suffix)
	}
}
