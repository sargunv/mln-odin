#+test
#+private file
package mln_style

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// A property of `scope` named `name` (copied) with `default` and the
// defaults of the other fields. Takes ownership of `default`; free the
// result with `dynamic_property_desc_destroy`.
prop :: proc(name: string, scope: Property_Scope, default: Dynamic_Default) -> Dynamic_Property_Desc {
	default := default
	transitions := scope == .Paint && dynamic_default_default_transitions(&default)
	return Dynamic_Property_Desc {
		name = strings.clone(name),
		scope = scope,
		data_driven = false,
		default = default,
		attribute = nil,
		paint_lays_out = false,
		resource = nil,
		transitions = transitions,
	}
}

// An `Enum` default of `variants` (copied).
enum_default :: proc(variants: []string, default: u32) -> Dynamic_Default {
	owned := make([dynamic]string, 0, len(variants))
	for variant in variants {
		append(&owned, strings.clone(variant))
	}
	return Dynamic_Default_Enum{variants = owned, default = default}
}

// A geometry layer type named "test:dynamic" with `properties`. Takes
// ownership of `properties`.
base_desc :: proc(properties: [dynamic]Dynamic_Property_Desc) -> Dynamic_Layer_Desc {
	return Dynamic_Layer_Desc {
		info = Layer_Type_Info{name = "test:dynamic", source = .Geometry, from_json = true},
		properties = properties,
		reports_content_elevation = false,
	}
}

// The property descriptions as a list. Takes ownership of `items`.
props :: proc(items: ..Dynamic_Property_Desc) -> [dynamic]Dynamic_Property_Desc {
	return slice.clone_to_dynamic(items)
}

Validation_Case :: struct {
	label:    string,
	desc:     Dynamic_Layer_Desc,
	expected: Dynamic_Layer_Error,
}

@(test)
layer__dynamic__tests__validation_rejects_invalid_descriptors :: proc(t: ^testing.T) {
	testkit.begin(t)
	too_many_props := make([dynamic]Dynamic_Property_Desc, 0, MAX_DYNAMIC_PROPERTIES + 1)
	for i in 0 ..= MAX_DYNAMIC_PROPERTIES {
		append(&too_many_props, prop(fmt.tprintf("p-%d", i), .Layout, f32(0.0)))
	}
	too_many_dd := make([dynamic]Dynamic_Property_Desc, 0, MAX_DYNAMIC_DATA_DRIVEN_PAINT + 1)
	for i in 0 ..= MAX_DYNAMIC_DATA_DRIVEN_PAINT {
		append(
			&too_many_dd,
			Dynamic_Property_Desc {
				name = fmt.aprintf("dd-%d", i),
				scope = .Paint,
				data_driven = true,
				default = f32(0.0),
				attribute = nil,
				paint_lays_out = false,
				resource = nil,
				transitions = true,
			},
		)
	}
	resource :: proc(scope: Property_Scope, default: Dynamic_Default) -> Dynamic_Property_Desc {
		d := prop("model", scope, default)
		d.data_driven = true
		d.resource = Resource_Spec {
			usage = {.Draw},
			kind  = 0,
		}
		return d
	}
	invalid_resource :: proc(reason: string) -> Dynamic_Layer_Error {
		return Dynamic_Layer_Error_Invalid_Resource{property = "model", reason = reason}
	}

	attribute_not_data_driven := prop("radius", .Paint, f32(1.0))
	attribute_not_data_driven.attribute = "a_r"
	attribute_unsupported := prop("label", .Paint, strings.clone("x"))
	attribute_unsupported.data_driven = true
	attribute_unsupported.attribute = "a_label"
	attribute_empty := prop("radius", .Paint, f32(1.0))
	attribute_empty.data_driven = true
	attribute_empty.attribute = ""
	attribute_duplicate_a := prop("radius", .Paint, f32(1.0))
	attribute_duplicate_a.data_driven = true
	attribute_duplicate_a.attribute = "a_val"
	attribute_duplicate_b := prop("width", .Paint, f32(2.0))
	attribute_duplicate_b.data_driven = true
	attribute_duplicate_b.attribute = "a_val"
	resource_empty_usage := resource(.Layout, strings.clone(""))
	resource_empty_usage.resource = Resource_Spec {
		usage = {},
		kind  = 0,
	}
	resource_layout_reads := resource(.Paint, strings.clone(""))
	resource_layout_reads.data_driven = false
	resource_layout_reads.resource = Resource_Spec {
		usage = {.Draw, .Layout},
		kind  = 0,
	}
	resource_attribute := resource(.Layout, strings.clone(""))
	resource_attribute.attribute = "a_model"
	layout_transitions := prop("size", .Layout, f32(1.0))
	layout_transitions.transitions = true
	layout_lays_out := prop("size", .Layout, f32(1.0))
	layout_lays_out.paint_lays_out = true
	resource_transitions := resource(.Paint, strings.clone(""))
	resource_transitions.data_driven = false
	resource_transitions.transitions = true

	cases := [22]Validation_Case {
		{
			"empty layer name",
			Dynamic_Layer_Desc {
				info = Layer_Type_Info{name = "", source = .None, from_json = true},
				properties = make([dynamic]Dynamic_Property_Desc),
				reports_content_elevation = false,
			},
			Dynamic_Layer_Error_Empty_Layer_Name{},
		},
		{
			"empty property name",
			base_desc(props(prop("", .Paint, f32(1.0)))),
			Dynamic_Layer_Error_Empty_Property_Name{},
		},
		{
			"duplicate property name across scopes",
			base_desc(props(prop("radius", .Paint, f32(1.0)), prop("radius", .Layout, f32(2.0)))),
			Dynamic_Layer_Error_Duplicate_Property_Name("radius"),
		},
		{
			"transition name collision",
			base_desc(props(prop("radius", .Paint, f32(1.0)), prop("radius-transition", .Layout, f32(2.0)))),
			Dynamic_Layer_Error_Transition_Name_Collision("radius-transition"),
		},
		{
			"too many properties",
			base_desc(too_many_props),
			Dynamic_Layer_Error_Too_Many_Properties(MAX_DYNAMIC_PROPERTIES + 1),
		},
		{
			"too many data-driven paint properties",
			base_desc(too_many_dd),
			Dynamic_Layer_Error_Too_Many_Data_Driven_Paint_Properties(MAX_DYNAMIC_DATA_DRIVEN_PAINT + 1),
		},
		{
			"empty enum variants",
			base_desc(props(prop("mode", .Paint, enum_default({}, 0)))),
			Dynamic_Layer_Error_Empty_Enum_Variants("mode"),
		},
		{
			"duplicate enum variant",
			base_desc(props(prop("mode", .Paint, enum_default({"a", "a"}, 0)))),
			Dynamic_Layer_Error_Duplicate_Enum_Variant{property = "mode", variant = "a"},
		},
		{
			"enum default out of range",
			base_desc(props(prop("mode", .Paint, enum_default({"a", "b"}, 2)))),
			Dynamic_Layer_Error_Invalid_Enum_Default{property = "mode", default = 2, count = 2},
		},
		{
			"attribute on non-data-driven property",
			base_desc(props(attribute_not_data_driven)),
			Dynamic_Layer_Error_Invalid_Attribute {
				property = "radius",
				reason = "attributes require a data-driven paint property",
			},
		},
		{
			"attribute on unsupported type",
			base_desc(props(attribute_unsupported)),
			Dynamic_Layer_Error_Invalid_Attribute {
				property = "label",
				reason = "attributes are not supported on String or LatLng paint properties",
			},
		},
		{
			"empty attribute name",
			base_desc(props(attribute_empty)),
			Dynamic_Layer_Error_Invalid_Attribute{property = "radius", reason = "attribute name must not be empty"},
		},
		{
			"duplicate attribute name",
			base_desc(props(attribute_duplicate_a, attribute_duplicate_b)),
			Dynamic_Layer_Error_Duplicate_Attribute_Name("a_val"),
		},
		{
			"layout property with transitions enabled",
			base_desc(props(layout_transitions)),
			Dynamic_Layer_Error_Invalid_Layout_Property {
				property = "size",
				reason = "layout properties do not support transitions",
			},
		},
		{
			"layout property that lays out paint",
			base_desc(props(layout_lays_out)),
			Dynamic_Layer_Error_Invalid_Layout_Property {
				property = "size",
				reason = "layout properties cannot set paint_lays_out",
			},
		},
		{
			"resource with empty usage",
			base_desc(props(resource_empty_usage)),
			invalid_resource("resource properties must name at least one stage"),
		},
		{
			"resource that isn't a string",
			base_desc(props(resource(.Layout, f32(0.0)))),
			invalid_resource("resource properties hold a URL string"),
		},
		{
			"data-driven resource in paint",
			base_desc(props(resource(.Paint, strings.clone("")))),
			invalid_resource("paint resource properties name one file for the layer"),
		},
		{
			"resource in paint that layout reads",
			base_desc(props(resource_layout_reads)),
			invalid_resource("only drawing reads a paint resource property"),
		},
		{
			"resource on a layer without geometry",
			Dynamic_Layer_Desc {
				info = Layer_Type_Info{name = "test:dynamic", source = .Raster, from_json = true},
				properties = props(resource(.Layout, strings.clone(""))),
				reports_content_elevation = false,
			},
			invalid_resource("layout resource properties need a geometry layer"),
		},
		{
			"resource with an attribute",
			base_desc(props(resource_attribute)),
			invalid_resource("resource properties take no attribute and don't lay out paint"),
		},
		{
			"resource with transitions enabled",
			base_desc(props(resource_transitions)),
			invalid_resource("resource properties do not support transitions"),
		},
	}

	for &c in cases {
		layer_type, err := dynamic_style_layer_type_create(c.desc)
		if !testing.expectf(t, err != nil, "case: %s", c.label) {
			support.arc_release(layer_type)
			continue
		}
		testing.expectf(t, dynamic_layer_error_equal(err, c.expected), "case: %s", c.label)
	}
}

// Release the result with `support.arc_release`.
all_types_layer_type :: proc(t: ^testing.T) -> ^Dynamic_Style_Layer_Type {
	p_float := prop("p-float", .Paint, f32(4.0))
	p_float.data_driven = true
	p_float.attribute = "a_radius"
	p_color := prop("p-color", .Paint, COLOR_RED)
	p_color.data_driven = true
	p_color.attribute = "a_color"
	lat_lng, lat_lng_err := lat_lng_make(10.0, 20.0)
	if lat_lng_err != nil {
		testing.fail_now(t, "LatLng::new(10.0, 20.0) failed")
	}
	p_enum := prop("p-enum", .Paint, enum_default({"flat", "raised"}, 0))
	p_enum.data_driven = true
	p_layout_paint := prop("p-layout-paint", .Paint, f32(1.0))
	p_layout_paint.paint_lays_out = true
	layer_type, err := dynamic_style_layer_type_create(
		Dynamic_Layer_Desc {
			info = Layer_Type_Info{name = "test:all-types", source = .Geometry, from_json = true},
			properties = props(
				p_float,
				prop("p-bool", .Paint, false),
				p_color,
				prop("p-vec2", .Paint, [2]f32{1.0, 2.0}),
				prop("p-latlng", .Paint, lat_lng),
				prop("p-rot", .Paint, rotation_make(0.0)),
				prop("p-str", .Paint, strings.clone("hi")),
				p_enum,
				p_layout_paint,
				prop("l-size", .Layout, f32(8.0)),
			),
			reports_content_elevation = false,
		},
	)
	if err != nil {
		testing.fail_now(t, "DynamicStyleLayerType::new failed")
	}
	return layer_type
}

// A registry of the builtin functions and `layer_type`. A strong reference;
// release it with `support.arc_release`.
registry_with :: proc(layer_type: ^Dynamic_Style_Layer_Type) -> ^Style_Registry {
	// Another strong reference to the type, by its interface.
	types := [1]^Erased_Style_Layer_Type{erased_style_layer_type_retain(&layer_type.erased_style_layer_type)}
	return support.arc_create(
		style_registry_make(functions_with_builtins(), types[:], {}, {}, {}),
		style_registry_destroy,
	)
}

values_equal :: proc(a, b: []Dynamic_Value($S)) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if !dynamic_value_equal(&a[i], &b[i]) {
			return false
		}
	}
	return true
}

// The style of `json_`; fails the test if it has none. Free the style with
// `style_destroy`.
style_from_json_or_fail :: proc(t: ^testing.T, registry: ^Style_Registry, json_: string) -> Style {
	style, err := style_from_json(registry, json_)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	return style
}

// The style data of the layer `id`; fails the test if it isn't a dynamic
// layer's. A strong reference; release it with `support.arc_release`.
recover_layer :: proc(t: ^testing.T, style: ^Style, id: string) -> ^Dynamic_Layer_Style {
	layer := style_layer(style, id)
	if layer == nil {
		testing.fail_now(t, "no such layer")
	}
	dyn_style := dynamic_layer_style_recover(layer.style)
	if dyn_style == nil {
		testing.fail_now(t, "not a dynamic layer")
	}
	return dyn_style
}

// The member `key` of `object` when it is an object. Borrows `object`.
object_member :: proc(object: ^Value_Object, key: string) -> (member: ^Value_Object, ok: bool) {
	value := sorted_map_get(object, key) or_return
	member, ok = value^.(^Value_Object)
	return
}

// The kind of the erased style's property `name`.
property_kind :: proc(style: ^Erased_Layer_Style, name: string) -> Kind {
	property := erased_layer_style_property(style, name)
	defer style_property_destroy(&property)
	return property.kind
}

@(test)
layer__dynamic__tests__style_json_parsing_serialization_wire_and_layout_diff_work_for_dynamic_layers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer_type := all_types_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	style_json := `{
        "version": 8,
        "sources": {},
        "layers": [{
            "id": "dyn-1",
            "type": "test:all-types",
            "source": "src",
            "layout": { "l-size": 12 },
            "paint": {
                "p-float": 10,
                "p-float-transition": { "duration": 200 },
                "p-bool": true,
                "p-color": "#00ff00",
                "p-vec2": [3, 4],
                "p-latlng": [45, -122],
                "p-rot": 90,
                "p-str": "hello",
                "p-enum": "raised"
            }
        }]
    }`
	style := style_from_json_or_fail(t, registry, style_json)
	defer style_destroy(&style)
	layer := style_layer(&style, "dyn-1")
	if layer == nil {
		testing.fail_now(t, "no layer dyn-1")
	}
	dyn_style := dynamic_layer_style_recover(layer.style)
	if dyn_style == nil {
		testing.fail_now(t, "dyn-1 is not a dynamic layer")
	}
	defer support.arc_release(dyn_style)
	testing.expect_value(t, dyn_style.layer_type.info.name, "test:all-types")
	{
		scope, slot, transition, ok := dynamic_style_layer_type_resolve(layer_type, "p-float")
		testing.expect(t, ok && scope == .Paint && slot == 0 && !transition)
	}
	{
		scope, slot, transition, ok := dynamic_style_layer_type_resolve(layer_type, "l-size")
		testing.expect(t, ok && scope == .Layout && slot == 0 && !transition)
	}

	// Property readback & serialization.
	erased := &dyn_style.erased_layer_style
	testing.expect(t, property_kind(erased, "p-float") != .Undefined)
	testing.expect(t, property_kind(erased, "p-float-transition") != .Undefined)
	testing.expect_value(t, property_kind(erased, "unknown"), Kind.Undefined)

	serialized := value_object_make()
	defer sorted_map_destroy(&serialized)
	erased_layer_style_serialize_properties(erased, &serialized)
	paint_obj, paint_is_object := object_member(&serialized, "paint")
	if !paint_is_object {
		testing.fail_now(t, "expected serialized paint object")
	}
	testing.expect(t, sorted_map_contains_key(paint_obj, "p-float"))
	testing.expect(t, sorted_map_contains_key(paint_obj, "p-float-transition"))
	testing.expect(t, sorted_map_contains_key(paint_obj, "p-enum"))
	layout_obj, layout_is_object := object_member(&serialized, "layout")
	if !layout_is_object {
		testing.fail_now(t, "expected serialized layout object")
	}
	testing.expect(t, sorted_map_contains_key(layout_obj, "l-size"))

	// copy_without_paint resets paint while preserving layout.
	no_paint := erased_layer_style_copy_without_paint(erased, "dyn-copy")
	defer erased_layer_style_release(no_paint)
	no_paint_dyn := dynamic_layer_style_recover(no_paint)
	if no_paint_dyn == nil {
		testing.fail_now(t, "the copy is not a dynamic layer")
	}
	defer support.arc_release(no_paint_dyn)
	testing.expect_value(t, no_paint_dyn.base.id, "dyn-copy")
	testing.expect_value(t, property_kind(&no_paint_dyn.erased_layer_style, "p-float"), Kind.Undefined)
	testing.expect(t, property_kind(&no_paint_dyn.erased_layer_style, "l-size") != .Undefined)

	// Wire roundtrip.
	w := mln_wire.writer_make()
	erased_layer_style_write(erased, &w)
	bytes, write_err := mln_wire.writer_finish(w)
	if write_err != nil {
		testing.fail_now(t, write_err.?)
	}
	defer delete(bytes)
	r := mln_wire.Reader {
		bytes = bytes[:],
	}
	decoded, decoded_ok := erased_style_layer_type_read_style(&layer_type.erased_style_layer_type, &r)
	if !decoded_ok {
		testing.fail_now(t, "read_style failed")
	}
	defer erased_layer_style_release(decoded)
	decoded_dyn := dynamic_layer_style_recover(decoded)
	if decoded_dyn == nil {
		testing.fail_now(t, "the decoded style is not a dynamic layer")
	}
	defer support.arc_release(decoded_dyn)
	testing.expect(t, values_equal(decoded_dyn.layout[:], dyn_style.layout[:]))
	testing.expect(t, values_equal(decoded_dyn.paint[:], dyn_style.paint[:]))

	// Invalid enum constant is rejected.
	bad_enum := `{
        "version": 8,
        "sources": {},
        "layers": [{
            "id": "dyn-bad",
            "type": "test:all-types",
            "source": "src",
            "paint": { "p-enum": "invalid-variant" }
        }]
    }`
	bad_style := style_from_json_or_fail(t, registry, bad_enum)
	defer style_destroy(&bad_style)
	bad_layer := style_layer(&bad_style, "dyn-bad")
	if bad_layer == nil {
		testing.fail_now(t, "no layer dyn-bad")
	}
	testing.expect_value(t, property_kind(bad_layer.style, "p-enum"), Kind.Undefined)

	// layout_difference reacts to layout, data-driven paint, and paint_lays_out, not plain paint.
	updated := layer_clone(layer)
	defer layer_destroy(&updated)
	json_false: serde_json.Value = false
	convertible_false := convertible_from_t(&json_false)
	testing.expect(t, layer_set_property(&updated, "p-bool", &convertible_false, nil) == nil)
	testing.expect(t, !erased_layer_style_layout_difference(erased, updated.style))

	json_five: serde_json.Value = f64(5.0)
	convertible_five := convertible_from_t(&json_five)
	testing.expect(t, layer_set_property(&updated, "p-layout-paint", &convertible_five, nil) == nil)
	testing.expect(t, erased_layer_style_layout_difference(erased, updated.style))

	dd_updated := layer_clone(layer)
	defer layer_destroy(&dd_updated)
	json_get := parse_json(`["get", "r"]`)
	defer serde_json.value_destroy(&json_get)
	convertible_get := convertible_from_t(&json_get)
	testing.expect(t, layer_set_property(&dd_updated, "p-float", &convertible_get, nil) == nil)
	testing.expect(t, erased_layer_style_layout_difference(erased, dd_updated.style))

	// The source and the source layer are what the tiles lay out.
	Moved_Case :: struct {
		name:  string,
		value: string,
	}
	for c in ([2]Moved_Case{{"source", "other"}, {"source-layer", "water"}}) {
		moved := layer_clone(layer)
		defer layer_destroy(&moved)
		json_value: serde_json.Value = c.value
		convertible_value := convertible_from_t(&json_value)
		testing.expect(t, layer_set_property(&moved, c.name, &convertible_value, nil) == nil)
		testing.expectf(t, erased_layer_style_layout_difference(erased, moved.style), "%s", c.name)
	}

	// Scope mismatches are rejected for dynamic layer properties too.
	scoped := layer_clone(layer)
	defer layer_destroy(&scoped)
	json_duration := parse_json(`{"duration": 100}`)
	defer serde_json.value_destroy(&json_duration)
	convertible_duration := convertible_from_t(&json_duration)
	json_twelve: serde_json.Value = f64(12.0)
	convertible_twelve := convertible_from_t(&json_twelve)
	testing.expect(t, layer_set_property(&scoped, "p-bool", &convertible_false, Property_Scope.Layout) != nil)
	testing.expect(
		t,
		layer_set_property(&scoped, "p-float-transition", &convertible_duration, Property_Scope.Layout) != nil,
	)
	testing.expect(t, layer_set_property(&scoped, "l-size", &convertible_twelve, Property_Scope.Paint) != nil)
	testing.expect(t, layer_set_property(&scoped, "p-bool", &convertible_false, Property_Scope.Paint) == nil)
	testing.expect(t, layer_set_property(&scoped, "l-size", &convertible_twelve, Property_Scope.Layout) == nil)
}

eval_params :: proc(now: time.Tick) -> Property_Evaluation_Parameters {
	parameters := property_evaluation_parameters_make(0.0)
	parameters.now = now
	return parameters
}

// Converts `json_` for `desc`, and says where the value's URL comes from.
url_origin_of :: proc(
	t: ^testing.T,
	desc: ^Dynamic_Property_Desc,
	functions: ^Functions,
	json_: string,
) -> Url_Origin {
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	converted, err := dynamic_property_value_convert(desc, &convertible, functions)
	if err != nil {
		testing.fail_now(t, err.?.message)
	}
	defer dynamic_value_destroy(&converted)
	return dynamic_property_value_url_origin(&converted)
}

@(test)
layer__dynamic__tests__a_string_property_says_where_its_url_comes_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	desc := prop("model", .Paint, strings.clone(""))
	desc.data_driven = true
	defer dynamic_property_desc_destroy(&desc)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	testing.expect_value(t, url_origin_of(t, &desc, functions, `["get", "url"]`), Url_Origin.Tile_Data)
	testing.expect_value(t, url_origin_of(t, &desc, functions, `"car.glb"`), Url_Origin.Style)
	testing.expect_value(
		t,
		url_origin_of(t, &desc, functions, `["match", ["get", "kind"], "car", "car.glb", "truck.glb"]`),
		Url_Origin.Style,
	)
}

// The style data of a layer whose `model` property is the JSON text `model`. A
// strong reference; release it with `support.arc_release`.
paint_resource_style_of :: proc(t: ^testing.T, registry: ^Style_Registry, model: string) -> ^Dynamic_Layer_Style {
	json := fmt.tprintf(
		`{{"version": 8, "sources": {{}}, "transition": {{"duration": 1000}},
                "layers": [{{"id": "l", "type": "test:paint-resource", "paint": {{"model": %s}}}}]}}`,
		model,
	)
	style := style_from_json_or_fail(t, registry, json)
	defer style_destroy(&style)
	return recover_layer(t, &style, "l")
}

@(test)
layer__dynamic__tests__a_paint_resource_switches_urls_at_once_and_cant_follow_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	model := prop("model", .Paint, strings.clone(""))
	model.resource = Resource_Spec {
		usage = {.Draw},
		kind  = 3,
	}
	layer_type, err := dynamic_style_layer_type_create(
		Dynamic_Layer_Desc {
			info = Layer_Type_Info{name = "test:paint-resource", source = .None, from_json = true},
			properties = props(model),
			reports_content_elevation = false,
		},
	)
	if err != nil {
		testing.fail_now(t, "DynamicStyleLayerType::new failed")
	}
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)

	t0 := clock_now(nil)
	parameters := Transition_Parameters {
		now = t0,
		transition = Property_Transition{duration = 1000 * time.Millisecond},
		easing = nil,
		global_state_change = nil,
	}
	defer transition_parameters_destroy(&parameters)
	car := paint_resource_style_of(t, registry, `"car.glb"`)
	defer support.arc_release(car)
	truck := paint_resource_style_of(t, registry, `["step", ["zoom"], "truck.glb", 10, "car.glb"]`)
	defer support.arc_release(truck)
	transitioned := dynamic_layer_style_transitioned_paint(
		truck,
		&parameters,
		dynamic_layer_style_untransitioned_paint(car),
	)
	defer dynamic_transitioning_paint_destroy(&transitioned)
	testing.expect(t, !dynamic_transitioning_paint_has_transition(&transitioned), "the URL switches at once")
	default_evaluated := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default_evaluated)
	evaluated_parameters := eval_params(time.tick_add(t0, 1 * time.Millisecond))
	defer property_evaluation_parameters_destroy(&evaluated_parameters)
	evaluated := dynamic_transitioning_paint_evaluate_with_previous(
		&transitioned,
		layer_type,
		&evaluated_parameters,
		&default_evaluated,
	)
	defer dynamic_evaluated_paint_destroy(&evaluated)
	uniform: Maybe(string)
	if value := dynamic_evaluated_paint_get(&evaluated, 0); value != nil {
		uniform = dynamic_evaluated_uniform_str(value) or_else ""
	}
	testing.expect_value(t, uniform, Maybe(string)("truck.glb"))

	pitched := paint_resource_style_of(t, registry, `["case", [">", ["pitch"], 30], "car.glb", "truck.glb"]`)
	defer support.arc_release(pitched)
	expected: Dynamic_Transitionable = Dynamic_Value_String(.Transitionable){}
	testing.expect(t, dynamic_value_equal(&pitched.paint[0], &expected), "camera URLs are refused")
}

// The uniform float in `slot`, or nil.
uniform_float_at :: proc(eval: ^Dynamic_Evaluated_Paint, slot: int) -> Maybe(f32) {
	if value := dynamic_evaluated_paint_get(eval, slot); value != nil {
		uniform, ok := dynamic_value_uniform_float(value)
		return uniform if ok else nil
	}
	return nil
}

@(test)
layer__dynamic__tests__transitions_constants_mask_and_feature_evaluation_use_held_clock :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := all_types_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	json_a := `{
        "version": 8,
        "sources": {},
        "layers": [{
            "id": "l",
            "type": "test:all-types",
            "source": "s",
            "paint": {
                "p-float": 0,
                "p-float-transition": { "duration": 1000 },
                "p-color": "#ff0000",
                "p-enum": ["get", "mode"]
            }
        }]
    }`
	json_b := `{
        "version": 8,
        "sources": {},
        "layers": [{
            "id": "l",
            "type": "test:all-types",
            "source": "s",
            "paint": {
                "p-float": 100,
                "p-float-transition": { "duration": 1000 },
                "p-color": ["get", "color"],
                "p-enum": ["get", "mode"]
            }
        }]
    }`
	style_a_json := style_from_json_or_fail(t, registry, json_a)
	defer style_destroy(&style_a_json)
	style_a := recover_layer(t, &style_a_json, "l")
	defer support.arc_release(style_a)
	style_b_json := style_from_json_or_fail(t, registry, json_b)
	defer style_destroy(&style_b_json)
	style_b := recover_layer(t, &style_b_json, "l")
	defer support.arc_release(style_b)

	t0 := clock_now(nil)
	default_eval := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default_eval)
	uneval := dynamic_layer_style_untransitioned_paint(style_a)
	params_t0 := eval_params(t0)
	defer property_evaluation_parameters_destroy(&params_t0)
	eval_t0 := dynamic_transitioning_paint_evaluate_with_previous(&uneval, layer_type, &params_t0, &default_eval)
	defer dynamic_evaluated_paint_destroy(&eval_t0)
	testing.expect_value(t, uniform_float_at(&eval_t0, 0), Maybe(f32)(0.0))
	// p-float (dd bit 0) constant, p-color (dd bit 1) constant, p-enum (dd bit 2) data-driven.
	testing.expect_value(t, dynamic_evaluated_paint_constants_mask(&eval_t0, layer_type), 0b011)

	trans_params := Transition_Parameters {
		now = t0,
		transition = Property_Transition{duration = 1000 * time.Millisecond},
		easing = nil,
		global_state_change = nil,
	}
	defer transition_parameters_destroy(&trans_params)
	transitioned := dynamic_layer_style_transitioned_paint(style_b, &trans_params, uneval)
	defer dynamic_transitioning_paint_destroy(&transitioned)
	testing.expect(t, dynamic_transitioning_paint_has_transition(&transitioned))

	// Midpoint at t0 + 500ms -> ~50.0.
	params_mid := eval_params(time.tick_add(t0, 500 * time.Millisecond))
	defer property_evaluation_parameters_destroy(&params_mid)
	eval_mid := dynamic_transitioning_paint_evaluate_with_previous(&transitioned, layer_type, &params_mid, &eval_t0)
	defer dynamic_evaluated_paint_destroy(&eval_mid)
	mid_float, has_mid_float := uniform_float_at(&eval_mid, 0).?
	if !has_mid_float {
		testing.fail_now(t, "no uniform float in slot 0")
	}
	testing.expectf(t, abs(mid_float - 50.0) < 1.0, "expected midpoint near 50, got %v", mid_float)
	// p-color is now data-driven so only bit 0 (p-float) is constant.
	testing.expect_value(t, dynamic_evaluated_paint_constants_mask(&eval_mid, layer_type), 0b001)

	// End of transition at t0 + 1000ms -> 100.0 and no active transition.
	params_end := eval_params(time.tick_add(t0, 1000 * time.Millisecond))
	defer property_evaluation_parameters_destroy(&params_end)
	eval_end := dynamic_transitioning_paint_evaluate_with_previous(&transitioned, layer_type, &params_end, &eval_mid)
	defer dynamic_evaluated_paint_destroy(&eval_end)
	testing.expect_value(t, uniform_float_at(&eval_end, 0), Maybe(f32)(100.0))
	testing.expect(t, !dynamic_transitioning_paint_has_transition(&transitioned))

	// Feature evaluation of p-enum: known variant resolves to index, unknown falls back to default (0).
	props_known := value_object_make()
	_, _ = sorted_map_insert(&props_known, strings.clone("mode"), Feature_Value(strings.clone("raised")))
	f_known := stub_geometry_tile_feature_make(props_known)
	defer stub_geometry_tile_feature_destroy(&f_known)
	ctx_known := Evaluation_Context {
		zoom    = 0.0,
		feature = &f_known.geometry_tile_feature,
	}
	variants := [2]string{"flat", "raised"}
	known_index: Maybe(u32)
	if value := dynamic_evaluated_paint_get(&eval_end, 7); value != nil {
		if index, ok := dynamic_evaluated_evaluate_enum_index(value, &ctx_known, variants[:], 0); ok {
			known_index = index
		}
	}
	testing.expect_value(t, known_index, Maybe(u32)(1))

	props_bad := value_object_make()
	_, _ = sorted_map_insert(&props_bad, strings.clone("mode"), Feature_Value(strings.clone("bogus")))
	f_bad := stub_geometry_tile_feature_make(props_bad)
	defer stub_geometry_tile_feature_destroy(&f_bad)
	ctx_bad := Evaluation_Context {
		zoom    = 0.0,
		feature = &f_bad.geometry_tile_feature,
	}
	bad_index: Maybe(u32)
	if value := dynamic_evaluated_paint_get(&eval_end, 7); value != nil {
		if index, ok := dynamic_evaluated_evaluate_enum_index(value, &ctx_bad, variants[:], 0); ok {
			bad_index = index
		}
	}
	testing.expect_value(t, bad_index, Maybe(u32)(0))
}

@(test)
layer__dynamic__tests__transitions_disabled_snaps_immediately_and_reports_content_elevation :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type, err := dynamic_style_layer_type_create(
		Dynamic_Layer_Desc {
			info = Layer_Type_Info{name = "test:snap-and-elev", source = .Geometry, from_json = true},
			properties = props(
				Dynamic_Property_Desc {
					name = strings.clone("snap-val"),
					scope = .Paint,
					data_driven = false,
					default = f32(0.0),
					attribute = nil,
					paint_lays_out = false,
					resource = nil,
					transitions = false,
				},
				Dynamic_Property_Desc {
					name = strings.clone("smooth-val"),
					scope = .Paint,
					data_driven = false,
					default = f32(0.0),
					attribute = nil,
					paint_lays_out = false,
					resource = nil,
					transitions = true,
				},
			),
			reports_content_elevation = true,
		},
	)
	if err != nil {
		testing.fail_now(t, "DynamicStyleLayerType::new failed")
	}
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	style_a := style_from_json_or_fail(
		t,
		registry,
		`{"version":8,"sources":{},"layers":[{"id":"l","type":"test:snap-and-elev","source":"s","paint":{"snap-val":0,"smooth-val":0}}]}`,
	)
	defer style_destroy(&style_a)
	style_b := style_from_json_or_fail(
		t,
		registry,
		`{"version":8,"sources":{},"layers":[{"id":"l","type":"test:snap-and-elev","source":"s","paint":{"snap-val":100,"smooth-val":100}}]}`,
	)
	defer style_destroy(&style_b)
	layer_a := style_layer(&style_a, "l")
	if layer_a == nil {
		testing.fail_now(t, "no layer l")
	}
	testing.expect(t, erased_layer_style_reports_bucket_elevation(layer_a.style))

	dyn_a := dynamic_layer_style_recover(layer_a.style)
	if dyn_a == nil {
		testing.fail_now(t, "l is not a dynamic layer")
	}
	defer support.arc_release(dyn_a)
	dyn_b := recover_layer(t, &style_b, "l")
	defer support.arc_release(dyn_b)

	t0 := clock_now(nil)
	default_eval := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default_eval)
	uneval := dynamic_layer_style_untransitioned_paint(dyn_a)
	params_t0 := eval_params(t0)
	defer property_evaluation_parameters_destroy(&params_t0)
	eval_t0 := dynamic_transitioning_paint_evaluate_with_previous(&uneval, layer_type, &params_t0, &default_eval)
	defer dynamic_evaluated_paint_destroy(&eval_t0)

	trans_params := Transition_Parameters {
		now = t0,
		transition = Property_Transition{duration = 1000 * time.Millisecond},
		easing = nil,
		global_state_change = nil,
	}
	defer transition_parameters_destroy(&trans_params)
	transitioned := dynamic_layer_style_transitioned_paint(dyn_b, &trans_params, uneval)
	defer dynamic_transitioning_paint_destroy(&transitioned)
	params_mid := eval_params(time.tick_add(t0, 500 * time.Millisecond))
	defer property_evaluation_parameters_destroy(&params_mid)
	eval_mid := dynamic_transitioning_paint_evaluate_with_previous(&transitioned, layer_type, &params_mid, &eval_t0)
	defer dynamic_evaluated_paint_destroy(&eval_mid)
	// `snap-val` has transitions: false, so it snaps to 100 immediately.
	testing.expect_value(t, uniform_float_at(&eval_mid, 0), Maybe(f32)(100.0))
	// `smooth-val` interpolates to ~50 at midpoint.
	smooth_mid, has_smooth_mid := uniform_float_at(&eval_mid, 1).?
	if !has_smooth_mid {
		testing.fail_now(t, "no uniform float in slot 1")
	}
	testing.expectf(t, abs(smooth_mid - 50.0) < 1.0, "expected midpoint near 50, got %v", smooth_mid)
}

// Release the result with `support.arc_release`.
map_layer_type :: proc(t: ^testing.T) -> ^Dynamic_Style_Layer_Type {
	part_colors_inner := new(Dynamic_Default)
	part_colors_inner^ = COLOR_NONE
	part_opacity_inner := new(Dynamic_Default)
	part_opacity_inner^ = f32(1.0)
	part_mode_inner := new(Dynamic_Default)
	part_mode_inner^ = enum_default({"flat", "lit"}, 1)
	layer_type, err := dynamic_style_layer_type_create(
		Dynamic_Layer_Desc {
			info = Layer_Type_Info{name = "test:color-map", source = .Geometry, from_json = true},
			properties = props(
				Dynamic_Property_Desc {
					name = strings.clone("part-colors"),
					scope = .Paint,
					data_driven = true,
					default = part_colors_inner,
					attribute = "part_color",
					paint_lays_out = false,
					resource = nil,
					transitions = true,
				},
				Dynamic_Property_Desc {
					name = strings.clone("part-opacity"),
					scope = .Paint,
					data_driven = true,
					default = part_opacity_inner,
					attribute = "part_opacity",
					paint_lays_out = false,
					resource = nil,
					transitions = true,
				},
				Dynamic_Property_Desc {
					name = strings.clone("part-mode"),
					scope = .Paint,
					data_driven = false,
					default = part_mode_inner,
					attribute = nil,
					paint_lays_out = false,
					resource = nil,
					transitions = false,
				},
			),
			reports_content_elevation = false,
		},
	)
	if err != nil {
		testing.fail_now(t, "DynamicStyleLayerType::new failed")
	}
	return layer_type
}

MAP_STYLE_A :: `{
    "version": 8,
    "sources": {},
    "layers": [{
        "id": "l",
        "type": "test:color-map",
        "source": "s",
        "paint": {
            "part-colors": {
                "body": "#ff0000",
                "glass": "rgba(0, 0, 255, 0.5)",
                "trim": ["get", "trim_color"],
                "accent": ["to-color", ["global-state", "accent"]],
                "ignored": null
            },
            "part-opacity": {
                "glass": 1.0,
                "fade": 0.2
            },
            "part-mode": {
                "top": "flat"
            }
        }
    }]
}`

MAP_STYLE_B_CONST_EDIT :: `{
    "version": 8,
    "sources": {},
    "layers": [{
        "id": "l",
        "type": "test:color-map",
        "source": "s",
        "paint": {
            "part-colors": {
                "body": "#0000ff",
                "trim": ["get", "trim_color"],
                "added": "#00ff00"
            },
            "part-opacity": {
                "glass": 1.0
            }
        }
    }]
}`

map_descriptor_rejects_invalid_configurations :: proc(
	t: ^testing.T,
	scope: Property_Scope,
	inner_default: Dynamic_Default,
	paint_lays_out: bool,
) {
	inner := new(Dynamic_Default)
	inner^ = inner_default
	layer_type, err := dynamic_style_layer_type_create(
		Dynamic_Layer_Desc {
			info = Layer_Type_Info{name = "test:bad-map", source = .Geometry, from_json = true},
			properties = props(
				Dynamic_Property_Desc {
					name = strings.clone("bad-map"),
					scope = scope,
					data_driven = false,
					default = inner,
					attribute = nil,
					paint_lays_out = paint_lays_out,
					resource = nil,
					transitions = false,
				},
			),
			reports_content_elevation = false,
		},
	)
	if !testing.expect(t, err != nil) {
		support.arc_release(layer_type)
		return
	}
	_, ok := err.(Dynamic_Layer_Error_Invalid_Map_Property)
	testing.expect(t, ok)
}

@(test)
layer__dynamic__tests__map_descriptor_rejects_invalid_configurations__case_1_layout_scope :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_descriptor_rejects_invalid_configurations(t, .Layout, COLOR_NONE, false)
}

@(test)
layer__dynamic__tests__map_descriptor_rejects_invalid_configurations__case_2_nested_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	nested := new(Dynamic_Default)
	nested^ = f32(1.0)
	map_descriptor_rejects_invalid_configurations(t, .Paint, nested, false)
}

@(test)
layer__dynamic__tests__map_descriptor_rejects_invalid_configurations__case_3_paint_lays_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_descriptor_rejects_invalid_configurations(t, .Paint, f32(1.0), true)
}

map_property_rejects_invalid_values :: proc(t: ^testing.T, prop_name: string, value: string, expected_substr: string) {
	value_json := parse_json(value)
	defer serde_json.value_destroy(&value_json)
	layer_type := map_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	style := style_from_json_or_fail(
		t,
		registry,
		`{"version":8,"sources":{},"layers":[{"id":"l","type":"test:color-map","source":"s","paint":{"part-colors":"#ff0000"}}]}`,
	)
	defer style_destroy(&style)
	found := style_layer(&style, "l")
	if found == nil {
		testing.fail_now(t, "no layer l")
	}
	layer := layer_clone(found)
	defer layer_destroy(&layer)
	testing.expect_value(t, property_kind(layer.style, "part-colors"), Kind.Undefined)

	convertible := convertible_from_t(&value_json)
	err, failed := layer_set_property(&layer, prop_name, &convertible, Property_Scope.Paint).?
	if !failed {
		testing.fail_now(t, "invalid map property value must fail")
	}
	testing.expectf(t, strings.contains(err.message, expected_substr), "unexpected error: %s", err.message)
}

@(test)
layer__dynamic__tests__map_property_rejects_invalid_values__case_1_non_object :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_property_rejects_invalid_values(t, "part-colors", `"#ff0000"`, "object")
}

@(test)
layer__dynamic__tests__map_property_rejects_invalid_values__case_2_invalid_entry_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_property_rejects_invalid_values(t, "part-colors", `{"body": 123}`, "body")
}

@(test)
layer__dynamic__tests__map_property_rejects_invalid_values__case_3_invalid_enum_variant :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_property_rejects_invalid_values(t, "part-mode", `{"top": "bogus"}`, "bogus")
}

@(test)
layer__dynamic__tests__map_property_layout_diff_tracks_only_data_driven_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := map_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	json_c_dd_edit := `{
        "version": 8,
        "sources": {},
        "layers": [{
            "id": "l",
            "type": "test:color-map",
            "source": "s",
            "paint": {
                "part-colors": {
                    "body": "#0000ff",
                    "trim": ["get", "other_trim"]
                }
            }
        }]
    }`

	style_a := style_from_json_or_fail(t, registry, MAP_STYLE_A)
	defer style_destroy(&style_a)
	style_b := style_from_json_or_fail(t, registry, MAP_STYLE_B_CONST_EDIT)
	defer style_destroy(&style_b)
	style_c := style_from_json_or_fail(t, registry, json_c_dd_edit)
	defer style_destroy(&style_c)
	dyn_a := recover_layer(t, &style_a, "l")
	defer support.arc_release(dyn_a)
	dyn_b := recover_layer(t, &style_b, "l")
	defer support.arc_release(dyn_b)
	dyn_c := recover_layer(t, &style_c, "l")
	defer support.arc_release(dyn_c)

	testing.expect(t, !erased_layer_style_layout_difference(&dyn_a.erased_layer_style, &dyn_b.erased_layer_style))
	testing.expect(t, erased_layer_style_layout_difference(&dyn_b.erased_layer_style, &dyn_c.erased_layer_style))
}

@(test)
layer__dynamic__tests__map_property_serialization_omits_null_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := map_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	style := style_from_json_or_fail(t, registry, MAP_STYLE_A)
	defer style_destroy(&style)
	dyn_a := recover_layer(t, &style, "l")
	defer support.arc_release(dyn_a)

	prop := erased_layer_style_property(&dyn_a.erased_layer_style, "part-colors")
	defer style_property_destroy(&prop)
	testing.expect_value(t, prop.kind, Kind.Expression)
	value := &prop.value
	obj, ok := value.(^Value_Object)
	if !ok {
		testing.fail_now(t, "expected object StyleProperty")
	}
	testing.expect(t, sorted_map_contains_key(obj, "body"))
	testing.expect(t, sorted_map_contains_key(obj, "glass"))
	testing.expect(t, sorted_map_contains_key(obj, "trim"))
	testing.expect(t, !sorted_map_contains_key(obj, "ignored"))
}

// The map in `slot`; fails the test if there is none. Borrows `eval`.
map_at :: proc(t: ^testing.T, eval: ^Dynamic_Evaluated_Paint, slot: int) -> ^Dynamic_Map_Value(.Possibly_Evaluated) {
	value := dynamic_evaluated_paint_get(eval, slot)
	if value == nil {
		testing.fail_now(t, "no value in the slot")
	}
	m := dynamic_evaluated_as_map(value)
	if m == nil {
		testing.fail_now(t, "the value is no map")
	}
	return m
}

// Whether the keys of `m` are `expected`.
keys_equal :: proc(m: ^Dynamic_Map_Value(.Possibly_Evaluated), expected: []string) -> bool {
	keys := dynamic_map_value_keys(m)
	defer {
		for key in keys {
			delete(key)
		}
		delete(keys)
	}
	return slice.equal(keys[:], expected)
}

@(test)
layer__dynamic__tests__map_property_evaluates_color_float_enum_and_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := map_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	style := style_from_json_or_fail(t, registry, MAP_STYLE_A)
	defer style_destroy(&style)
	dyn_a := recover_layer(t, &style, "l")
	defer support.arc_release(dyn_a)

	t0 := clock_now(nil)
	default_eval := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default_eval)
	uneval := dynamic_layer_style_untransitioned_paint(dyn_a)
	defer dynamic_transitioning_paint_destroy(&uneval)
	params_t0 := eval_params(t0)
	defer property_evaluation_parameters_destroy(&params_t0)
	eval_t0 := dynamic_transitioning_paint_evaluate_with_previous(&uneval, layer_type, &params_t0, &default_eval)
	defer dynamic_evaluated_paint_destroy(&eval_t0)

	colors_t0 := map_at(t, &eval_t0, 0)
	testing.expect_value(t, dynamic_map_value_constant_color(colors_t0, "body") or_else Color{}, COLOR_RED)
	testing.expect_value(
		t,
		dynamic_map_value_constant_color(colors_t0, "glass") or_else Color{},
		color_rgba(0.0, 0.0, 1.0, 0.5),
	)
	_, has_trim := dynamic_map_value_constant_color(colors_t0, "trim")
	testing.expect(t, !has_trim)
	testing.expect(t, !dynamic_map_value_is_key_constant(colors_t0, "trim"))
	testing.expect(t, dynamic_map_value_is_key_constant(colors_t0, "body"))
	testing.expect(t, dynamic_map_value_is_key_constant(colors_t0, "missing"))
	_, has_accent := dynamic_map_value_constant_color(colors_t0, "accent")
	testing.expect(t, !has_accent)
	testing.expect(t, keys_equal(colors_t0, {"body", "glass", "trim"}))

	opacity_t0 := map_at(t, &eval_t0, 1)
	testing.expect_value(t, dynamic_map_value_constant_float(opacity_t0, "glass") or_else 0, 1.0)
	testing.expect_value(t, dynamic_map_value_constant_float(opacity_t0, "fade") or_else 0, 0.2)
	_, has_missing := dynamic_map_value_constant_float(opacity_t0, "missing")
	testing.expect(t, !has_missing)
	testing.expect(t, keys_equal(opacity_t0, {"fade", "glass"}))
	testing.expect_value(t, dynamic_map_value_constant_str(map_at(t, &eval_t0, 2), "top") or_else "", "flat")
	testing.expect_value(t, dynamic_evaluated_paint_constants_mask(&eval_t0, layer_type), 0b10)

	gs_params := eval_params(t0)
	defer property_evaluation_parameters_destroy(&gs_params)
	gs := value_object_make()
	_, _ = sorted_map_insert(&gs, strings.clone("accent"), Feature_Value(strings.clone("#00ff00")))
	gs_params.global_state = support.arc_create(
		Shared_Global_State_Map{global_state_map = gs},
		shared_global_state_map_destroy,
	)
	gs_params.global_state_changed = true
	changed_keys := [1]string{strings.clone("accent")}
	gs_params.changed_global_state_keys = support.arc_create(
		Shared_Sorted_Set(string) {
			sorted_set = sorted_set_from_slice(changed_keys[:], proc(key: ^string) {delete(key^)}),
		},
		shared_sorted_set_destroy,
	)
	eval_gs := dynamic_transitioning_paint_evaluate_with_previous(&uneval, layer_type, &gs_params, &eval_t0)
	defer dynamic_evaluated_paint_destroy(&eval_gs)
	testing.expect_value(
		t,
		dynamic_map_value_constant_color(map_at(t, &eval_gs, 0), "accent") or_else Color{},
		COLOR_GREEN,
	)
}

@(test)
layer__dynamic__tests__map_property_per_key_constancy_tracks_individual_key_flips :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := map_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	json_d_extra_dd := `{
        "version": 8,
        "sources": {},
        "layers": [{
            "id": "l",
            "type": "test:color-map",
            "source": "s",
            "paint": {
                "part-colors": {
                    "body": ["get", "body_color"],
                    "trim": ["get", "trim_color"]
                }
            }
        }]
    }`

	style_a := style_from_json_or_fail(t, registry, MAP_STYLE_A)
	defer style_destroy(&style_a)
	style_b := style_from_json_or_fail(t, registry, MAP_STYLE_B_CONST_EDIT)
	defer style_destroy(&style_b)
	style_d := style_from_json_or_fail(t, registry, json_d_extra_dd)
	defer style_destroy(&style_d)
	dyn_a := recover_layer(t, &style_a, "l")
	defer support.arc_release(dyn_a)
	dyn_b := recover_layer(t, &style_b, "l")
	defer support.arc_release(dyn_b)
	dyn_d := recover_layer(t, &style_d, "l")
	defer support.arc_release(dyn_d)

	t0 := clock_now(nil)
	default_eval := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default_eval)
	params := eval_params(t0)
	defer property_evaluation_parameters_destroy(&params)
	uneval_a := dynamic_layer_style_untransitioned_paint(dyn_a)
	defer dynamic_transitioning_paint_destroy(&uneval_a)
	eval_a := dynamic_transitioning_paint_evaluate_with_previous(&uneval_a, layer_type, &params, &default_eval)
	defer dynamic_evaluated_paint_destroy(&eval_a)
	uneval_b := dynamic_layer_style_untransitioned_paint(dyn_b)
	defer dynamic_transitioning_paint_destroy(&uneval_b)
	eval_b := dynamic_transitioning_paint_evaluate_with_previous(&uneval_b, layer_type, &params, &default_eval)
	defer dynamic_evaluated_paint_destroy(&eval_b)
	uneval_d := dynamic_layer_style_untransitioned_paint(dyn_d)
	defer dynamic_transitioning_paint_destroy(&uneval_d)
	eval_d := dynamic_transitioning_paint_evaluate_with_previous(&uneval_d, layer_type, &params, &default_eval)
	defer dynamic_evaluated_paint_destroy(&eval_d)

	testing.expect_value(
		t,
		dynamic_evaluated_paint_constants_mask(&eval_a, layer_type),
		dynamic_evaluated_paint_constants_mask(&eval_b, layer_type),
	)
	testing.expect_value(
		t,
		dynamic_evaluated_paint_constants_mask(&eval_a, layer_type),
		dynamic_evaluated_paint_constants_mask(&eval_d, layer_type),
	)
	testing.expect(t, dynamic_evaluated_paint_has_same_constants(&eval_a, layer_type, &eval_b))
	testing.expect(t, !dynamic_evaluated_paint_has_same_constants(&eval_a, layer_type, &eval_d))
}

@(test)
layer__dynamic__tests__map_property_transitions_interpolate_and_snap_per_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := map_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	style_a := style_from_json_or_fail(t, registry, MAP_STYLE_A)
	defer style_destroy(&style_a)
	style_b := style_from_json_or_fail(t, registry, MAP_STYLE_B_CONST_EDIT)
	defer style_destroy(&style_b)
	dyn_a := recover_layer(t, &style_a, "l")
	defer support.arc_release(dyn_a)
	dyn_b := recover_layer(t, &style_b, "l")
	defer support.arc_release(dyn_b)

	t0 := clock_now(nil)
	default_eval := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default_eval)
	uneval := dynamic_layer_style_untransitioned_paint(dyn_a)
	params_t0 := eval_params(t0)
	defer property_evaluation_parameters_destroy(&params_t0)
	eval_t0 := dynamic_transitioning_paint_evaluate_with_previous(&uneval, layer_type, &params_t0, &default_eval)
	defer dynamic_evaluated_paint_destroy(&eval_t0)

	trans_params := Transition_Parameters {
		now = t0,
		transition = Property_Transition{duration = 1000 * time.Millisecond},
		easing = nil,
		global_state_change = nil,
	}
	defer transition_parameters_destroy(&trans_params)
	transitioned := dynamic_layer_style_transitioned_paint(dyn_b, &trans_params, uneval)
	defer dynamic_transitioning_paint_destroy(&transitioned)
	testing.expect(t, dynamic_transitioning_paint_has_transition(&transitioned))

	params_mid := eval_params(time.tick_add(t0, 500 * time.Millisecond))
	defer property_evaluation_parameters_destroy(&params_mid)
	eval_mid := dynamic_transitioning_paint_evaluate_with_previous(&transitioned, layer_type, &params_mid, &eval_t0)
	defer dynamic_evaluated_paint_destroy(&eval_mid)
	body_mid, has_body_mid := dynamic_map_value_constant_color(map_at(t, &eval_mid, 0), "body")
	if !has_body_mid {
		testing.fail_now(t, "no constant body color")
	}
	rgba := color_straight_rgba(body_mid)
	r, b := rgba[0], rgba[2]
	testing.expectf(t, r > 0.2 && r < 0.8 && b > 0.2 && b < 0.8, "expected midpoint red->blue, got %v", body_mid)
	_, has_glass_mid := dynamic_map_value_constant_color(map_at(t, &eval_mid, 0), "glass")
	testing.expect(t, !has_glass_mid)
	testing.expect_value(
		t,
		dynamic_map_value_constant_color(map_at(t, &eval_mid, 0), "added") or_else Color{},
		COLOR_GREEN,
	)
	fade_mid, has_fade_mid := dynamic_map_value_constant_float(map_at(t, &eval_mid, 1), "fade")
	if !has_fade_mid {
		testing.fail_now(t, "no constant fade")
	}
	testing.expectf(t, abs(fade_mid - 0.6) < 0.05, "expected fade midpoint ~0.6, got %v", fade_mid)

	params_end := eval_params(time.tick_add(t0, 1000 * time.Millisecond))
	defer property_evaluation_parameters_destroy(&params_end)
	eval_end := dynamic_transitioning_paint_evaluate_with_previous(&transitioned, layer_type, &params_end, &eval_mid)
	defer dynamic_evaluated_paint_destroy(&eval_end)
	testing.expect_value(
		t,
		dynamic_map_value_constant_color(map_at(t, &eval_end, 0), "body") or_else Color{},
		COLOR_BLUE,
	)
	_, has_fade_end := dynamic_map_value_constant_float(map_at(t, &eval_end, 1), "fade")
	testing.expect(t, !has_fade_end)
	testing.expect_value(t, dynamic_map_value_constant_float(map_at(t, &eval_end, 1), "glass") or_else 0, 1.0)
	testing.expect(t, !dynamic_transitioning_paint_has_transition(&transitioned))
}

@(test)
layer__dynamic__tests__map_property_style_and_evaluated_paint_round_trip_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := map_layer_type(t)
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	style := style_from_json_or_fail(t, registry, MAP_STYLE_A)
	defer style_destroy(&style)
	dyn_a := recover_layer(t, &style, "l")
	defer support.arc_release(dyn_a)

	t0 := clock_now(nil)
	default_eval := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default_eval)
	params := eval_params(t0)
	defer property_evaluation_parameters_destroy(&params)
	uneval_a := dynamic_layer_style_untransitioned_paint(dyn_a)
	defer dynamic_transitioning_paint_destroy(&uneval_a)
	eval_a := dynamic_transitioning_paint_evaluate_with_previous(&uneval_a, layer_type, &params, &default_eval)
	defer dynamic_evaluated_paint_destroy(&eval_a)

	writer := mln_wire.writer_make()
	erased_layer_style_write(&dyn_a.erased_layer_style, &writer)
	dynamic_evaluated_paint_write(&eval_a, &writer)
	bytes, write_err := mln_wire.writer_finish(writer)
	if write_err != nil {
		testing.fail_now(t, write_err.?)
	}
	defer delete(bytes)
	parts := style_registry_parts(registry)
	reader := mln_wire.Reader {
		bytes    = bytes[:],
		context_ = parts[:],
	}
	decoded_style, decoded_ok := erased_style_layer_type_read_style(&layer_type.erased_style_layer_type, &reader)
	if !decoded_ok {
		testing.fail_now(t, "read_style failed")
	}
	defer erased_layer_style_release(decoded_style)
	decoded_eval, decoded_eval_ok := dynamic_evaluated_paint_read(Dynamic_Evaluated_Paint, &reader)
	if !decoded_eval_ok {
		testing.fail_now(t, "DynamicEvaluatedPaint::read failed")
	}
	defer dynamic_evaluated_paint_destroy(&decoded_eval)
	testing.expect_value(t, len(reader.bytes), 0)
	decoded_dyn := dynamic_layer_style_recover(decoded_style)
	if decoded_dyn == nil {
		testing.fail_now(t, "the decoded style is not a dynamic layer")
	}
	defer support.arc_release(decoded_dyn)
	testing.expect(t, values_equal(decoded_dyn.paint[:], dyn_a.paint[:]))
	testing.expect(t, dynamic_evaluated_paint_equal(&decoded_eval, &eval_a))
}

// Copies of the descriptions are equal to them and own their memory.
@(test)
port__layer_dynamic__a_copied_description_is_equal_and_owns_its_memory :: proc(t: ^testing.T) {
	testkit.begin(t)
	inner := new(Dynamic_Default)
	inner^ = enum_default({"flat", "lit"}, 1)
	url := prop("model", .Layout, strings.clone("car.glb"))
	url.resource = Resource_Spec {
		usage = {.Layout},
		kind  = 3,
	}
	desc := base_desc(props(prop("mode", .Paint, enum_default({"a", "b"}, 0)), prop("part-mode", .Paint, inner), url))
	copied := dynamic_layer_desc_clone(&desc)
	defer dynamic_layer_desc_destroy(&copied)
	testing.expect_value(t, len(copied.properties), 3)
	for &property, i in copied.properties {
		testing.expect(t, dynamic_property_desc_equal(&property, &desc.properties[i]))
		testing.expect_value(t, dynamic_property_desc_equal(&property, &desc.properties[0]), i == 0)
	}
	dynamic_layer_desc_destroy(&desc)
	testing.expect_value(t, copied.properties[2].name, "model")
	testing.expect_value(t, copied.properties[2].default.(string), "car.glb")

	layer_type, err := dynamic_style_layer_type_create(dynamic_layer_desc_clone(&copied))
	testing.expect(t, err == nil)
	defer support.arc_release(layer_type)
	testing.expect(t, dynamic_style_layer_type_lays_out_resources(layer_type))
}

// The text of each error, from a copy that owns its strings.
@(test)
port__layer_dynamic__an_error_reads_as_its_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		err:  Dynamic_Layer_Error,
		text: string,
	}
	cases := [?]Case {
		{Dynamic_Layer_Error_Empty_Layer_Name{}, "dynamic layer type name must not be empty"},
		{
			Dynamic_Layer_Error_Too_Many_Properties(257),
			"dynamic layer type has 257 properties, exceeding the limit of 256",
		},
		{
			Dynamic_Layer_Error_Too_Many_Data_Driven_Paint_Properties(65),
			"dynamic layer type has 65 data-driven paint properties, exceeding the limit of 64",
		},
		{Dynamic_Layer_Error_Empty_Property_Name{}, "dynamic property name must not be empty"},
		{Dynamic_Layer_Error_Duplicate_Property_Name("a"), "duplicate dynamic property name 'a'"},
		{
			Dynamic_Layer_Error_Transition_Name_Collision("a-transition"),
			"property 'a-transition' collides with a paint property transition name",
		},
		{Dynamic_Layer_Error_Empty_Enum_Variants("a"), "enum property 'a' must declare at least one variant"},
		{
			Dynamic_Layer_Error_Duplicate_Enum_Variant{property = "a", variant = "b"},
			"enum property 'a' has duplicate variant 'b'",
		},
		{
			Dynamic_Layer_Error_Invalid_Enum_Default{property = "a", default = 2, count = 1},
			"enum property 'a' default 2 is out of range for 1 variants",
		},
		{
			Dynamic_Layer_Error_Invalid_Attribute{property = "a", reason = "why"},
			"invalid attribute on property 'a': why",
		},
		{Dynamic_Layer_Error_Duplicate_Attribute_Name("a"), "duplicate paint attribute name 'a'"},
		{Dynamic_Layer_Error_Invalid_Resource{property = "a", reason = "why"}, "invalid resource property 'a': why"},
		{
			Dynamic_Layer_Error_Invalid_Layout_Property{property = "a", reason = "why"},
			"invalid layout property 'a': why",
		},
		{Dynamic_Layer_Error_Invalid_Map_Property{property = "a", reason = "why"}, "invalid map property 'a': why"},
	}
	for c in cases {
		kept := dynamic_layer_error_clone(c.err)
		defer dynamic_layer_error_destroy(&kept)
		testing.expect(t, dynamic_layer_error_equal(kept, c.err))
		b := strings.builder_make(context.temp_allocator)
		dynamic_layer_error_format(&b, kept)
		testing.expect_value(t, strings.to_string(b), c.text)
	}
}

// `populate_resource_urls`: the URLs that the style alone names, the default
// among them where a value can fall back to it.
@(test)
port__layer_dynamic__resource_urls_are_those_the_style_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	model := prop("model", .Layout, strings.clone("default.glb"))
	model.data_driven = true
	model.resource = Resource_Spec {
		usage = RESOURCE_USE_ALL,
		kind  = 0,
	}
	layer_type, type_err := dynamic_style_layer_type_create(
		base_desc(props(model, prop("label", .Layout, strings.clone("not a URL")))),
	)
	testing.expect(t, type_err == nil)
	defer support.arc_release(layer_type)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	type := &layer_type.erased_style_layer_type

	Case :: struct {
		model: string,
		urls:  []string,
	}
	cases := [?]Case {
		{`null`, {"default.glb"}},
		{`"car.glb"`, {"car.glb"}},
		{`""`, {}},
		{`["match", ["get", "kind"], "car", "car.glb", "truck.glb"]`, {"car.glb", "default.glb", "truck.glb"}},
		{`["get", "url"]`, {"default.glb"}},
	}
	for c in cases {
		style := erased_style_layer_type_create(type, "l", "s")
		defer erased_layer_style_release(style)
		value := parse_json(c.model)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		err := erased_style_layer_type_set_property(type, &style, "model", nil, &convertible, functions)
		testing.expectf(t, err == nil, "%s", c.model)
		urls := sorted_set_make(string, value_object_destroy_key)
		defer sorted_set_destroy(&urls)
		erased_layer_style_populate_resource_urls(style, &urls)
		testing.expectf(t, slice.equal(sorted_set_iter(&urls), c.urls), "%s: %v", c.model, sorted_set_iter(&urls))
	}
}

// A change of a shared style copies it, and an unchanged value leaves the
// shared one alone (`make_dynamic_unique`).
@(test)
port__layer_dynamic__a_shared_style_is_copied_only_when_it_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := all_types_layer_type(t)
	defer support.arc_release(layer_type)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	type := &layer_type.erased_style_layer_type
	style := erased_style_layer_type_create(type, "l", "s")
	defer erased_layer_style_release(style)
	shared := erased_layer_style_retain(style)
	defer erased_layer_style_release(shared)

	undefined := parse_json(`null`)
	convertible_undefined := convertible_from_t(&undefined)
	for name in ([?]string{"p-float", "p-float-transition", "l-size"}) {
		// A null transition isn't an object, so only it fails.
		err := erased_style_layer_type_set_property(type, &style, name, nil, &convertible_undefined, functions)
		testing.expect_value(t, err != nil, name == "p-float-transition")
		testing.expect(t, style == shared)
	}

	options := parse_json(`{"duration": 100}`)
	defer serde_json.value_destroy(&options)
	convertible_options := convertible_from_t(&options)
	err := erased_style_layer_type_set_property(
		type,
		&style,
		"p-float-transition",
		nil,
		&convertible_options,
		functions,
	)
	testing.expect(t, err == nil)
	testing.expect(t, style != shared)
	testing.expect(t, property_kind(style, "p-float-transition") == .Transition)
	testing.expect(t, property_kind(shared, "p-float-transition") == .Undefined)
}

// A style that is cut short, or that another type wrote, is refused, and what
// was read of it is freed.
@(test)
port__layer_dynamic__a_malformed_style_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type := all_types_layer_type(t)
	defer support.arc_release(layer_type)
	type := &layer_type.erased_style_layer_type
	style := erased_style_layer_type_create(type, "layer", "source")
	defer erased_layer_style_release(style)
	text := parse_json(`"some text"`)
	defer serde_json.value_destroy(&text)
	convertible := convertible_from_t(&text)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	testing.expect(t, erased_style_layer_type_set_property(type, &style, "p-str", nil, &convertible, functions) == nil)
	w := mln_wire.writer_make()
	erased_layer_style_write(style, &w)
	bytes, write_err := mln_wire.writer_finish(w)
	testing.expect(t, write_err == nil)
	defer delete(bytes)
	for len_ in 0 ..< len(bytes) {
		r := mln_wire.Reader {
			bytes = bytes[:len_],
		}
		_, ok := erased_style_layer_type_read_style(type, &r)
		testing.expectf(t, !ok, "%d of %d bytes", len_, len(bytes))
	}

	Case :: struct {
		properties: [dynamic]Dynamic_Property_Desc,
		message:    string,
	}
	other_kinds := make([dynamic]Dynamic_Property_Desc)
	for i in 0 ..< 9 {
		append(&other_kinds, prop(fmt.tprintf("p-%d", i), .Paint, false))
	}
	append(&other_kinds, prop("l-size", .Layout, f32(8.0)))
	cases := [?]Case {
		{props(prop("p", .Paint, f32(0.0))), "dynamic layer style property count mismatch"},
		{other_kinds, "dynamic layer style property type mismatch"},
	}
	for c in cases {
		other, err := dynamic_style_layer_type_create(base_desc(c.properties))
		testing.expect(t, err == nil)
		defer support.arc_release(other)
		r := mln_wire.Reader {
			bytes = bytes[:],
		}
		_, ok := erased_style_layer_type_read_style(&other.erased_style_layer_type, &r)
		testing.expect(t, !ok)
		testing.expect_value(t, string(mln_wire.reader_error(&r)), c.message)
	}
}

// The Debug text of a style, and of a value of each kind at each stage, is the
// oracle's (testdata/style-layer-dynamic-01/README.md).
@(test)
port__layer_dynamic__values_print_as_rust_prints_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	Kind_Default :: struct {
		name:    string,
		default: Dynamic_Default,
	}
	lat_lng, lat_lng_err := lat_lng_make(10.0, 20.5)
	testing.expect(t, lat_lng_err == nil)
	kinds := [?]Kind_Default {
		{"float", f32(4.0)},
		{"bool", true},
		{"color", COLOR_RED},
		{"vec2", [2]f32{1.0, 2.5}},
		{"latlng", lat_lng},
		{"rotation", rotation_make(30.0)},
		{"string", strings.clone(`h"i`)},
		{"enum", enum_default({"flat", "lit"}, 1)},
	}
	properties: [dynamic]Dynamic_Property_Desc
	for &kind in kinds {
		append(
			&properties,
			prop(fmt.tprintf("a-%s", kind.name), .Layout, dynamic_default_clone(&kind.default)),
			prop(fmt.tprintf("z-%s", kind.name), .Paint, dynamic_default_clone(&kind.default)),
			prop(fmt.tprintf("m-%s", kind.name), .Paint, new_clone(kind.default)),
		)
	}
	for &property in properties {
		property.data_driven = true
	}
	desc := base_desc(properties)
	desc.info.name = "test:print"
	layer_type, type_err := dynamic_style_layer_type_create(desc)
	if !testing.expect(t, type_err == nil) {
		return
	}
	defer support.arc_release(layer_type)
	registry := registry_with(layer_type)
	defer support.arc_release(registry)
	default := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default)

	show :: proc(b: ^strings.Builder, stage: string, values: []Dynamic_Value($S)) {
		fmt.sbprintf(b, "  %s\n", stage)
		for &value in values {
			strings.write_string(b, "    ")
			dynamic_value_debug_format(b, &value)
			strings.write_byte(b, '\n')
		}
	}
	read :: proc(t: ^testing.T, name: string) -> string {
		path := testkit.package_file(
			strings.concatenate({"testdata/style-layer-dynamic-01/", name}, context.temp_allocator),
		)
		data, err := os.read_entire_file(path, context.temp_allocator)
		testing.expectf(t, err == nil, "%s: %v", path, err)
		return string(data)
	}

	b := strings.builder_make(context.temp_allocator)
	prior: Maybe(Dynamic_Transitioning_Paint)
	defer if last, ok := &prior.?; ok {
		dynamic_transitioning_paint_destroy(last)
	}
	for line, i in strings.split_lines(strings.trim_suffix(read(t, "debug.txt"), "\n"), context.temp_allocator) {
		fmt.sbprintf(&b, "# %d\n  ", i + 1)
		document := parse_json(line[2:])
		defer serde_json.value_destroy(&document)
		convertible := convertible_from_t(&document)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		layer, ok := convert_layer(registry, &convertible, &error)
		if !testing.expect(t, ok, error.message) {
			return
		}
		defer layer_destroy(&layer)
		style := dynamic_layer_style_recover_ref(layer.style)
		dynamic_layer_style_debug_format(&b, style)
		strings.write_byte(&b, '\n')
		untransitioned := dynamic_layer_style_untransitioned_paint(style)
		show(&b, "untransitioned", untransitioned.values[:])

		parameters := property_evaluation_parameters_make(3.25)
		defer property_evaluation_parameters_destroy(&parameters)
		parameters.now = time.Tick{i64(5250 * time.Millisecond)}
		state_json := parse_json(`{"w":2,"name":"blue"}`)
		defer serde_json.value_destroy(&state_json)
		state_convertible := convertible_from_t(&state_json)
		state, _ := feature_value_into_object(convertible_clone_value(&state_convertible))
		parameters.global_state = support.arc_create(
			Shared_Global_State_Map{global_state_map = state},
			shared_global_state_map_destroy,
		)
		evaluated := dynamic_transitioning_paint_evaluate_with_previous(
			&untransitioned,
			layer_type,
			&parameters,
			&default,
		)
		defer dynamic_evaluated_paint_destroy(&evaluated)
		show(&b, "evaluated", evaluated.values[:])

		if last, has_prior := &prior.?; has_prior {
			transition := Property_Transition {
				duration = 1500 * time.Millisecond,
				delay    = 250 * time.Microsecond,
			}
			without_clock := Transition_Parameters {
				now        = nil,
				transition = transition,
			}
			defer transition_parameters_destroy(&without_clock)
			ended := dynamic_layer_style_transitioned_paint(
				style,
				&without_clock,
				dynamic_transitioning_paint_clone(last),
			)
			defer dynamic_transitioning_paint_destroy(&ended)
			show(&b, "transitioned without a clock", ended.values[:])

			with_clock := Transition_Parameters {
				now        = time.Tick{i64(5 * time.Second)},
				transition = transition,
			}
			defer transition_parameters_destroy(&with_clock)
			transitioned := dynamic_layer_style_transitioned_paint(style, &with_clock, last^)
			prior = nil
			defer dynamic_transitioning_paint_destroy(&transitioned)
			show(&b, "transitioned", transitioned.values[:])
			between := dynamic_transitioning_paint_evaluate_with_previous(
				&transitioned,
				layer_type,
				&parameters,
				&evaluated,
			)
			defer dynamic_evaluated_paint_destroy(&between)
			show(&b, "evaluated in transition", between.values[:])
			show(&b, "transitioned, once evaluated", transitioned.values[:])
		}
		prior = untransitioned
	}
	strings.write_string(&b, "# faded\n  ")
	images := Evaluated(Expression_Image)(Faded(Expression_Image){{image_id = "a"}, {image_id = "b"}})
	evaluated_debug_format(&b, &images)
	strings.write_string(&b, "\n  ")
	dashes := Evaluated([dynamic]f32)(Faded([dynamic]f32){from = slice.clone_to_dynamic([]f32{1.0, 0.5})})
	defer evaluated_destroy(&dashes)
	evaluated_debug_format(&b, &dashes)
	strings.write_byte(&b, '\n')

	expected := strings.split_lines(read(t, "debug.golden.txt"), context.temp_allocator)
	actual := strings.split_lines(strings.to_string(b), context.temp_allocator)
	testing.expect_value(t, len(actual), len(expected))
	for line, i in actual[:min(len(actual), len(expected))] {
		if !testing.expectf(t, line == expected[i], "line %d:\n%s\nnot Rust's\n%s", i + 1, line, expected[i]) {
			break
		}
	}
}

// The limits themselves are valid, and a map's inner default and a resource's
// flags are checked as any property's.
@(test)
port__layer_dynamic__the_limits_are_valid_and_inner_defaults_are_checked :: proc(t: ^testing.T) {
	testkit.begin(t)
	most := make([dynamic]Dynamic_Property_Desc)
	for i in 0 ..< MAX_DYNAMIC_PROPERTIES {
		property := prop(fmt.tprintf("p-%d", i), .Paint, f32(0.0))
		property.data_driven = i < MAX_DYNAMIC_DATA_DRIVEN_PAINT
		append(&most, property)
	}
	desc := base_desc(most)
	defer dynamic_layer_desc_destroy(&desc)
	testing.expect(t, validate_dynamic_layer_desc(&desc) == nil)

	inner :: proc(default: Dynamic_Default) -> [dynamic]Dynamic_Property_Desc {
		return props(prop("m", .Paint, new_clone(default)))
	}
	laid_out := prop("model", .Paint, strings.clone(""))
	laid_out.data_driven = false
	laid_out.transitions = false
	laid_out.resource = Resource_Spec{{.Draw}, 0}
	laid_out.paint_lays_out = true
	Case :: struct {
		properties: [dynamic]Dynamic_Property_Desc,
		expected:   Dynamic_Layer_Error,
	}
	cases := [?]Case {
		{inner(enum_default({}, 0)), Dynamic_Layer_Error_Empty_Enum_Variants("m")},
		{inner(enum_default({"a", "a"}, 0)), Dynamic_Layer_Error_Duplicate_Enum_Variant{"m", "a"}},
		{inner(enum_default({"a"}, 1)), Dynamic_Layer_Error_Invalid_Enum_Default{"m", 1, 1}},
		{
			props(laid_out),
			Dynamic_Layer_Error_Invalid_Resource {
				"model",
				"resource properties take no attribute and don't lay out paint",
			},
		},
	}
	for c in cases {
		layer_type, err := dynamic_style_layer_type_create(base_desc(c.properties))
		testing.expectf(t, dynamic_layer_error_equal(err, c.expected), "%v, not %v", err, c.expected)
		support.arc_release(layer_type)
	}
}

// A type changes the style data of its own layers only, in place when nothing
// shares it.
@(test)
port__layer_dynamic__a_type_changes_only_its_own_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	json := parse_json("3")
	defer serde_json.value_destroy(&json)
	value := convertible_from_t(&json)
	layer_type := all_types_layer_type(t)
	defer support.arc_release(layer_type)
	twin := all_types_layer_type(t)
	defer support.arc_release(twin)
	line := style_entry(&line_style_layer_type)
	defer erased_style_layer_type_release(line)
	own := &layer_type.erased_style_layer_type
	other_types := [?]^Erased_Style_Layer_Type{&twin.erased_style_layer_type, line}

	for other in other_types {
		style := erased_style_layer_type_create(own, "l", "s")
		defer erased_layer_style_release(style)
		err := erased_style_layer_type_set_property(other, &style, "p-float", nil, &value, functions)
		_, unknown := err.(Set_Property_Error_Unknown)
		testing.expect(t, unknown)
		testing.expect(t, erased_style_layer_type_make_base_unique(other, &style) == nil)

		theirs := erased_style_layer_type_create(other, "l", "s")
		defer erased_layer_style_release(theirs)
		err = erased_style_layer_type_set_property(own, &theirs, "p-float", nil, &value, functions)
		_, unknown = err.(Set_Property_Error_Unknown)
		testing.expect(t, unknown)
		testing.expect(t, erased_style_layer_type_make_base_unique(own, &theirs) == nil)
		testing.expect(t, erased_layer_style_layout_difference(style, theirs))
		testing.expect(t, erased_layer_style_layout_difference(theirs, style))
	}
	testing.expect(t, dynamic_layer_style_recover(nil) == nil)

	style := erased_style_layer_type_create(own, "l", "s")
	defer erased_layer_style_release(style)
	before := style
	testing.expect(t, erased_style_layer_type_set_property(own, &style, "p-float", nil, &value, functions) == nil)
	testing.expect(t, erased_style_layer_type_make_base_unique(own, &style) != nil && style == before)
}

// Values of different kinds are unequal, transition from nothing and evaluate
// to the default; what a proc was given is freed.
@(test)
port__layer_dynamic__values_of_different_kinds_do_not_mix :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	text_json, map_json := parse_json(`"text"`), parse_json(`{"a": "text"}`)
	defer serde_json.value_destroy(&text_json)
	defer serde_json.value_destroy(&map_json)
	text_value, map_value := convertible_from_t(&text_json), convertible_from_t(&map_json)
	// One type whose slots hold a string, a map of strings and a map of enums,
	// and one with other kinds in the same slots.
	properties := props(
		prop("s", .Paint, strings.clone("d")),
		prop("m", .Paint, new_clone(Dynamic_Default(strings.clone("d")))),
		prop("e", .Paint, new_clone(enum_default({"text", "b"}, 1))),
	)
	for &property in properties {
		property.transitions = true
	}
	layer_type, err := dynamic_style_layer_type_create(base_desc(properties))
	testing.expect(t, err == nil)
	defer support.arc_release(layer_type)
	others, others_err := dynamic_style_layer_type_create(
		base_desc(
			props(
				prop("s", .Paint, enum_default({"text", "b"}, 1)),
				prop("m", .Paint, new_clone(enum_default({"text", "b"}, 1))),
				prop("e", .Paint, strings.clone("d")),
				prop("f", .Paint, f32(1.0)),
			),
		),
	)
	testing.expect(t, others_err == nil)
	defer support.arc_release(others)
	types := [2]^Dynamic_Style_Layer_Type{layer_type, others}
	styles: [2]^Erased_Layer_Style
	for type, i in types {
		erased := &type.erased_style_layer_type
		styles[i] = erased_style_layer_type_create(erased, "l", "s")
		for &property in type.paint_properties[:] {
			_, is_map := property.default.(^Dynamic_Default)
			value := &map_value if is_map else &text_value
			if property.name != "f" {
				set_err := erased_style_layer_type_set_property(
					erased,
					&styles[i],
					property.name,
					nil,
					value,
					functions,
				)
				testing.expect(t, set_err == nil, property.name)
			}
		}
	}
	defer for style in styles {
		erased_layer_style_release(style)
	}
	a, b := dynamic_layer_style_recover_ref(styles[0]), dynamic_layer_style_recover_ref(styles[1])

	for slot in 0 ..< len(a.paint) {
		testing.expect(t, !dynamic_value_equal(&a.paint[slot], &b.paint[slot]))
		testing.expect(t, dynamic_transitionable_value_differs(&a.paint[slot], &b.paint[slot]))
		testing.expect(t, dynamic_transitionable_has_data_driven_property_difference(&a.paint[slot], &b.paint[slot]))
	}
	parameters := Transition_Parameters {
		now = start(),
		transition = Property_Transition{duration = time.Second},
	}
	transitioning := dynamic_layer_style_transitioned_paint(
		a,
		&parameters,
		dynamic_layer_style_untransitioned_paint(b),
	)
	defer dynamic_transitioning_paint_destroy(&transitioning)
	testing.expect(t, !dynamic_transitioning_paint_has_transition(&transitioning))
	frame := property_evaluation_parameters_make(0.0)
	defer property_evaluation_parameters_destroy(&frame)
	defaults := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&defaults)
	evaluated := dynamic_transitioning_paint_evaluate_with_previous(&transitioning, layer_type, &frame, &defaults)
	defer dynamic_evaluated_paint_destroy(&evaluated)
	testing.expect_value(t, dynamic_evaluated_uniform_str(&evaluated.values[0]) or_else "", "text")
	for slot in 1 ..< 3 {
		text, ok := dynamic_map_value_constant_str(dynamic_evaluated_as_map(&evaluated.values[slot]), "a")
		testing.expect(t, ok && text == "text")
	}

	// `a`'s values evaluated for the other type take that type's defaults.
	other_defaults := dynamic_style_layer_type_default_evaluated_paint(others)
	defer dynamic_evaluated_paint_destroy(&other_defaults)
	mixed := dynamic_transitioning_paint_evaluate_with_previous(&transitioning, others, &frame, &other_defaults)
	defer dynamic_evaluated_paint_destroy(&mixed)
	testing.expect_value(t, len(mixed.values), 3)
	for slot in 0 ..< 3 {
		testing.expect(t, dynamic_value_equal(&mixed.values[slot], &other_defaults.values[slot]))
		testing.expect(t, !dynamic_value_equal(&mixed.values[slot], &evaluated.values[slot]))
	}
	testing.expect(t, dynamic_evaluated_paint_get(&mixed, 3) == nil && dynamic_evaluated_paint_get(&mixed, -1) == nil)
	// The values of one less slot have the same constants up to there.
	testing.expect(t, !dynamic_evaluated_paint_has_same_constants(&mixed, others, &other_defaults))
	testing.expect(t, dynamic_evaluated_paint_has_same_constants(&mixed, others, &mixed))
}
