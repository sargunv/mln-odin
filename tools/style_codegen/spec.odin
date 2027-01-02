package mln_tools_style_codegen

import "core:fmt"
import "core:slice"
import "core:strings"

import "mln:support"
import serde_json "mln:third_party/serde_json"

// One layout, paint, light or sky property: the spec entry plus its name.
@(private)
Property :: struct {
	name:  string,
	spec:  serde_json.Object,
	// Whether this is a light property, whose enum types are named
	// `Light_.._Type`.
	light: bool,
}

// The property's `type`. A property without one is an error.
@(private)
property_kind :: proc(self: ^Property) -> (kind: string, err: Maybe(string)) {
	type, _ := serde_json.object_get(self.spec, "type")
	text, ok := serde_json.value_as_str(type)
	if !ok {
		return "", fmt.tprintf("%s: no type", self.name)
	}
	return text, nil
}

// The element type of an array.
@(private)
property_value :: proc(self: ^Property) -> Maybe(string) {
	return property_text(self, "value")
}

// The length of a fixed-length array.
@(private)
property_length :: proc(self: ^Property) -> Maybe(int) {
	value, _ := serde_json.object_get(self.spec, "length")
	n, ok := serde_json.value_as_u64(value)
	if !ok {
		return nil
	}
	return support.try_int_cast(int, n) or_else max(int)
}

// How the property is evaluated: `data-driven`, `cross-faded`, ....
@(private)
property_property_type :: proc(self: ^Property) -> Maybe(string) {
	return property_text(self, "property-type")
}

// Whether the spec sets the boolean `key` true.
@(private, require_results)
property_flag :: proc(self: ^Property, key: string) -> bool {
	value, _ := serde_json.object_get(self.spec, key)
	return serde_json.value_as_bool(value) or_else false
}

// Whether `expression.interpolated` is true in the spec.
@(private, require_results)
property_interpolated :: proc(self: ^Property) -> bool {
	expression, _ := serde_json.object_get(self.spec, "expression")
	return serde_json.value_as_bool(serde_json.value_index(expression, "interpolated")) or_else false
}

// The spec's default, nil if it has none.
@(private, require_results)
property_default :: proc(self: ^Property) -> ^serde_json.Value {
	return serde_json.object_member(&self.spec, "default")
}

// The spec's `period`, nil if it has none.
@(private, require_results)
property_period :: proc(self: ^Property) -> ^serde_json.Value {
	return serde_json.object_member(&self.spec, "period")
}

// Whether the property's expressions may read `parameter`, one of the
// spec's `expression.parameters`.
@(private, require_results)
property_expression_parameter :: proc(self: ^Property, parameter: string) -> bool {
	expression, _ := serde_json.object_get(self.spec, "expression")
	parameters := serde_json.value_index(expression, "parameters").(serde_json.Array) or_return
	for p in parameters {
		if text, ok := p.(string); ok && text == parameter {
			return true
		}
	}
	return false
}

// The spec's `units`.
@(private)
property_units :: proc(self: ^Property) -> Maybe(string) {
	return property_text(self, "units")
}

// The text of `self`'s `key`, nil if it has none.
@(private = "file")
property_text :: proc(self: ^Property, key: string) -> Maybe(string) {
	value, _ := serde_json.object_get(self.spec, key)
	text, ok := serde_json.value_as_str(value)
	if !ok {
		return nil
	}
	return text
}

// Whether a property is a paint or a layout property.
@(private)
Scope :: enum {
	Paint,
	Layout,
}

// `paint` or `layout`, as the `// derive(PropertySet(..))` marker spells it.
@(private)
scope_name :: proc(self: Scope) -> string {
	@(static, rodata)
	names := [Scope]string {
		.Paint  = "paint",
		.Layout = "layout",
	}
	return names[self]
}

// The stage that a set of the scope's properties defaults to: a member of
// style's `Stage`.
@(private)
scope_home_stage :: proc(self: Scope) -> string {
	@(static, rodata)
	stages := [Scope]string {
		.Paint  = "Transitionable",
		.Layout = "Unevaluated",
	}
	return stages[self]
}

// A layer type's properties.
@(private)
Layer_Spec :: struct {
	kind:              string,
	// Layout properties without `visibility`, sorted.
	layout_properties: []Property,
	// Paint properties, sorted.
	paint_properties:  []Property,
}

// The member `key` of `value`, null if it is new; a null `value` becomes an
// object first. A `value` that isn't an object is an error.
@(private = "file")
index_or_insert :: proc(value: ^serde_json.Value, key: string) -> (member: ^serde_json.Value, err: Maybe(string)) {
	kind: string
	switch &v in value {
	case nil:
		value^ = serde_json.object_make(context.allocator)
	case serde_json.Object:
	case bool:
		kind = "boolean"
	case u64, i64, f64:
		kind = "number"
	case string:
		kind = "string"
	case serde_json.Array:
		kind = "array"
	}
	object, ok := &value.(serde_json.Object)
	if !ok {
		b := strings.builder_make()
		strings.write_string(&b, "cannot access key ")
		support.write_rust_debug_str(&b, key)
		strings.write_string(&b, " in JSON ")
		strings.write_string(&b, kind)
		return nil, strings.to_string(b)
	}
	return serde_json.object_entry_or_insert(object, strings.clone(key), nil), nil
}

// Sets the member `name` of the spec's object `key`.
@(private = "file")
set_property :: proc(spec: ^serde_json.Value, key, name: string, property: serde_json.Value) -> (err: Maybe(string)) {
	object := index_or_insert(spec, key) or_return
	member := index_or_insert(object, name) or_return
	member^ = property
	return nil
}

// Parses the style spec and adds the experimental style properties.
//
// An object of the spec that the experimental properties go into is added where
// it is missing or null; a value there that isn't an object is an error.
@(private)
load :: proc(text: string) -> (spec: serde_json.Value, err: Maybe(string)) {
	parse_err: serde_json.Error
	spec, parse_err = serde_json.from_str(text)
	if parse_err != nil {
		b := strings.builder_make()
		strings.write_string(&b, "v8.json: ")
		serde_json.error_format(&b, parse_err)
		return nil, strings.to_string(b)
	}

	symbol_collision_groups := serde_json.json_object(
		{"type", "array"},
		{"value", "string"},
		{"default", serde_json.json_array("default")},
		{"property-type", "data-constant"},
		{"expression", serde_json.json_object({"interpolated", false}, {"parameters", serde_json.json_array("zoom")})},
		{
			"doc",
			"The collision groups the layer is in, by name. Its symbols collide with those of the layers that share a group with it.",
		},
	)
	set_property(
		&spec,
		"layout_symbol",
		"org.maplibre.mlnrs:symbol-collision-groups",
		symbol_collision_groups,
	) or_return

	text_language := serde_json.json_object(
		{"type", "string"},
		{"default", ""},
		{"property-type", "data-driven"},
		{
			"expression",
			serde_json.json_object({"interpolated", false}, {"parameters", serde_json.json_array("zoom", "feature")}),
		},
		{
			"doc",
			"The BCP 47 language tag of the label, used to select localized glyph forms when shaping text. An empty string uses the map's text language.",
		},
	)
	set_property(&spec, "layout_symbol", "org.maplibre.mlnrs:text-language", text_language) or_return

	roof_orientation := serde_json.json_object(
		{"type", "enum"},
		{
			"values",
			serde_json.json_object(
				{
					"along",
					serde_json.json_object(
						{"doc", "Aligns the roof ridge with the longest axis of the building footprint."},
					),
				},
				{
					"across",
					serde_json.json_object(
						{
							"doc",
							"Aligns the roof ridge perpendicular to the longest axis of the building footprint (along its shorter axis).",
						},
					),
				},
			),
		},
		{"default", "along"},
		{
			"doc",
			"Controls how the roof ridge is oriented relative to the building footprint when `fill-extrusion-roof-direction` is omitted. Matches OSM `roof:orientation` and Overture Maps `roof_orientation`. Unknown values fall back to `along`. Ignored when `fill-extrusion-roof-direction` is set, and has no effect on non-directional shapes (`flat`, `hipped`, `mansard`, `quadruple_saltbox`, `pyramidal`, `cone`, `dome`, `onion`). Without a direction, `side_hipped` falls back to `hipped` and `side_half_hipped` to `half_hipped`.",
		},
		{
			"expression",
			serde_json.json_object({"interpolated", false}, {"parameters", serde_json.json_array("zoom", "feature")}),
		},
		{"property-type", "data-driven"},
	)
	set_property(
		&spec,
		"layout_fill-extrusion",
		"org.maplibre.mlnrs:fill-extrusion-roof-orientation",
		roof_orientation,
	) or_return

	line_pitch_alignment := serde_json.json_object(
		{"type", "enum"},
		{
			"values",
			serde_json.json_object(
				{"map", serde_json.json_object({"doc", "The width of the line follows the map plane."})},
				{
					"viewport",
					serde_json.json_object(
						{"doc", "The width of the line follows the screen normal to its projected path."},
					),
				},
			),
		},
		{"default", "map"},
		{"doc", "Orientation of lines with source heights. Other lines stay aligned to the map."},
		{"expression", serde_json.json_object({"interpolated", false}, {"parameters", serde_json.json_array("zoom")})},
		{"property-type", "data-constant"},
	)
	set_property(&spec, "layout_line", "org.maplibre.mlnrs:line-pitch-alignment", line_pitch_alignment) or_return

	ground_lighting_mix := lighting_mix(
		"Default lighting mix applied to draped ground layers (0 = unlit, 1 = fully lit by ambient and directional light).",
		u64(0),
	)
	set_property(&spec, "light", "org.maplibre.mlnrs:ground-lighting-mix", ground_lighting_mix) or_return

	atmosphere_rim_blend := serde_json.json_object(
		{"type", "number"},
		{"property-type", "data-constant"},
		{"minimum", u64(0)},
		{"maximum", u64(1)},
		{"expression", interpolated_by_zoom()},
		{"transition", true},
		{
			"doc",
			"Physical Rayleigh atmosphere visibility along the planet's limb and outer shell (0 = hidden, 1 = full). Inherits `atmosphere-blend` when unset.",
		},
	)
	set_property(&spec, "sky", "org.maplibre.mlnrs:atmosphere-rim-blend", atmosphere_rim_blend) or_return

	atmosphere_halo_color := serde_json.json_object(
		{"type", "color"},
		{"property-type", "data-constant"},
		{"default", "rgba(0, 0, 0, 0)"},
		{"expression", interpolated_by_zoom()},
		{"transition", true},
		{"doc", "Soft atmospheric halo glow color around the globe's limb."},
	)
	set_property(&spec, "sky", "org.maplibre.mlnrs:atmosphere-halo-color", atmosphere_halo_color) or_return

	atmosphere_halo_size := serde_json.json_object(
		{"type", "number"},
		{"property-type", "data-constant"},
		{"default", 0.08},
		{"minimum", u64(0)},
		{"maximum", 0.5},
		{"expression", interpolated_by_zoom()},
		{"transition", true},
		{"doc", "Extent of the soft outer atmospheric halo in planet radii."},
	)
	set_property(&spec, "sky", "org.maplibre.mlnrs:atmosphere-halo-size", atmosphere_halo_size) or_return

	for kind in ([?]string{"background", "fill", "line", "raster", "hillshade", "color-relief"}) {
		mix := lighting_mix(
			"How strongly global lighting affects this layer (0 = unlit, 1 = fully lit). Inherits `light.org.maplibre.mlnrs:ground-lighting-mix` when unset.",
			nil,
		)
		name := fmt.tprintf("org.maplibre.mlnrs:%s-lighting-mix", kind)
		set_property(&spec, fmt.tprintf("paint_%s", kind), name, mix) or_return
	}

	for kind in ([?]string{"circle", "heatmap", "symbol"}) {
		mix := lighting_mix("How strongly global lighting affects this layer (0 = unlit, 1 = fully lit).", u64(0))
		name := fmt.tprintf("org.maplibre.mlnrs:%s-lighting-mix", kind)
		set_property(&spec, fmt.tprintf("paint_%s", kind), name, mix) or_return
	}

	text_override_colors := serde_json.json_object(
		{"type", "color"},
		{"keyed", true},
		{"overridable", true},
		{"default", "#000000"},
		{"property-type", "data-driven"},
		{
			"expression",
			serde_json.json_object(
				{"interpolated", true},
				{"parameters", serde_json.json_array("zoom", "feature", "feature-state")},
			),
		},
		{"transition", true},
		{"doc", "Overrides by CPAL entry index. Each entry accepts a color or color expression."},
	)
	set_property(&spec, "paint_symbol", "org.maplibre.mlnrs:text-override-colors", text_override_colors) or_return

	return spec, nil
}

// The `expression` of a property that interpolates by zoom.
@(private = "file")
interpolated_by_zoom :: proc() -> serde_json.Value {
	return serde_json.json_object({"interpolated", true}, {"parameters", serde_json.json_array("zoom")})
}

// The spec of a property that mixes lighting in, from 0 to 1. A nil `default`
// is none.
@(private = "file")
lighting_mix :: proc(doc: string, default: serde_json.Value) -> serde_json.Value {
	property := serde_json.json_object(
		{"type", "number"},
		{"property-type", "data-constant"},
		{"minimum", u64(0)},
		{"maximum", u64(1)},
		{"expression", interpolated_by_zoom()},
		{"transition", true},
		{"doc", doc},
	)
	if object, ok := &property.(serde_json.Object); ok && default != nil {
		serde_json.object_insert(object, strings.clone("default"), default)
	}
	return property
}

// The properties under `key`, in the spec's order.
@(private = "file")
spec_properties :: proc(
	spec: ^serde_json.Value,
	key: string,
	skip_visibility: bool,
) -> (
	properties: []Property,
	err: Maybe(string),
) {
	object, ok := serde_json.value_index(spec^, key).(serde_json.Object)
	if !ok {
		return nil, fmt.tprintf("spec has no %s", key)
	}
	result := make([dynamic]Property)
	for member in object {
		if skip_visibility && member.key == "visibility" {
			continue
		}
		value, is_object := member.value.(serde_json.Object)
		if !is_object {
			return nil, fmt.tprintf("%s.%s is not an object", key, member.key)
		}
		append(&result, Property{name = member.key, spec = value})
	}
	return result[:], nil
}

// `spec_properties`, sorted by name, so that their order doesn't depend on the spec's.
@(private = "file")
properties_of :: proc(
	spec: ^serde_json.Value,
	key: string,
	skip_visibility: bool,
) -> (
	properties: []Property,
	err: Maybe(string),
) {
	properties = spec_properties(spec, key, skip_visibility) or_return
	slice.sort_by(properties, proc(a, b: Property) -> bool {return a.name < b.name})
	return properties, nil
}

// The properties of the layer type `kind`.
@(private = "file")
layer_spec_of :: proc(spec: ^serde_json.Value, kind: string) -> (layer: Layer_Spec, err: Maybe(string)) {
	layer.kind = kind
	layer.layout_properties = properties_of(spec, fmt.tprintf("layout_%s", kind), true) or_return
	layer.paint_properties = properties_of(spec, fmt.tprintf("paint_%s", kind), false) or_return
	return layer, nil
}

// Each layer type's properties, in the spec's order of layer types.
@(private)
layers :: proc(spec: ^serde_json.Value) -> (layers_: []Layer_Spec, err: Maybe(string)) {
	types := serde_json.value_index(serde_json.value_index(serde_json.value_index(spec^, "layer"), "type"), "values")
	object, ok := types.(serde_json.Object)
	if !ok {
		return nil, "spec has no layer.type.values"
	}
	result := make([dynamic]Layer_Spec)
	for member in object {
		append(&result, layer_spec_of(spec, member.key) or_return)
	}
	return result[:], nil
}

// The light's properties, in the spec's order.
@(private)
light_properties :: proc(spec: ^serde_json.Value) -> (properties: []Property, err: Maybe(string)) {
	properties = spec_properties(spec, "light", false) or_return
	for &p in properties {
		p.light = true
	}
	return properties, nil
}

// The sky's properties, in the spec's order.
@(private)
sky_properties :: proc(spec: ^serde_json.Value) -> (properties: []Property, err: Maybe(string)) {
	return spec_properties(spec, "sky", false)
}
