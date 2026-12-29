package mln_tools_style_codegen

import "core:fmt"
import "core:strings"

import serde_json "mln:third_party/serde_json"

// The field spelling of a property name (`line-gap-width` ->
// `line_gap_width`).
@(private, require_results)
snake :: proc(s: string) -> string {
	replaced, _ := strings.replace_all(s, "-", "_")
	return replaced
}

// The evaluated type of a property.
@(private)
Evaluated_Type :: union #no_nil {
	Evaluated_Type_Bool,
	Evaluated_Type_Float,
	Evaluated_Type_Double,
	Evaluated_Type_String,
	Evaluated_Type_Color,
	Evaluated_Type_Number_Array,
	Evaluated_Type_Color_Array,
	Evaluated_Type_Padding,
	Evaluated_Type_Image,
	Evaluated_Type_Formatted,
	Evaluated_Type_Variable_Anchor_Offset_Collection,
	Evaluated_Type_Position,
	Evaluated_Type_Rotation,
	Evaluated_Type_Enum,
	Evaluated_Type_Array,
	Evaluated_Type_Vector,
}

@(private)
Evaluated_Type_Bool :: struct {}
@(private)
Evaluated_Type_Float :: struct {}
@(private)
Evaluated_Type_Double :: struct {}
@(private)
Evaluated_Type_String :: struct {}
@(private)
Evaluated_Type_Color :: struct {}
@(private)
Evaluated_Type_Number_Array :: struct {}
@(private)
Evaluated_Type_Color_Array :: struct {}
@(private)
Evaluated_Type_Padding :: struct {}
@(private)
Evaluated_Type_Image :: struct {}
@(private)
Evaluated_Type_Formatted :: struct {}
@(private)
Evaluated_Type_Variable_Anchor_Offset_Collection :: struct {}
@(private)
Evaluated_Type_Position :: struct {}
@(private)
Evaluated_Type_Rotation :: struct {}

// The Odin name of an enum of style's types_enums.odin, e.g. `Line_Cap_Type`.
@(private)
Evaluated_Type_Enum :: distinct string

// A list of any length: its element type.
@(private)
Evaluated_Type_Vector :: struct {
	item: ^Evaluated_Type,
}

// A fixed-length array: its element type and length.
@(private)
Evaluated_Type_Array :: struct {
	item:  ^Evaluated_Type,
	count: int,
}

// The type as the generated code spells it: `[2]f32`, `[dynamic]string`,
// `Expression_Image`.
@(private, require_results)
evaluated_type_text :: proc(self: ^Evaluated_Type) -> string {
	switch &v in self {
	case Evaluated_Type_Bool:
		return "bool"
	case Evaluated_Type_Float:
		return "f32"
	case Evaluated_Type_Double:
		return "f64"
	case Evaluated_Type_String:
		return "string"
	case Evaluated_Type_Color:
		return "Color"
	case Evaluated_Type_Number_Array:
		return "Number_Array"
	case Evaluated_Type_Color_Array:
		return "Color_Array"
	case Evaluated_Type_Padding:
		return "Padding"
	case Evaluated_Type_Image:
		return "Expression_Image"
	case Evaluated_Type_Formatted:
		return "Formatted"
	case Evaluated_Type_Variable_Anchor_Offset_Collection:
		return "Variable_Anchor_Offset_Collection"
	case Evaluated_Type_Position:
		return "Position"
	case Evaluated_Type_Rotation:
		return "Rotation"
	case Evaluated_Type_Enum:
		return string(v)
	case Evaluated_Type_Array:
		return fmt.tprintf("[%d]%s", v.count, evaluated_type_text(v.item))
	case Evaluated_Type_Vector:
		return fmt.tprintf("[dynamic]%s", evaluated_type_text(v.item))
	}
	return ""
}

// Appends the named (non-primitive) types this type mentions, for the
// `import` lines.
@(private)
evaluated_type_named_types :: proc(self: ^Evaluated_Type, out: ^[dynamic]string) {
	#partial switch &v in self {
	case Evaluated_Type_Bool, Evaluated_Type_Float, Evaluated_Type_Double, Evaluated_Type_String:
	case Evaluated_Type_Array:
		evaluated_type_named_types(v.item, out)
	case Evaluated_Type_Vector:
		evaluated_type_named_types(v.item, out)
	case:
		append(out, evaluated_type_text(self))
	}
}

// What a property's type depends on. An array's element type is the type
// `value` with the array's name and no other fields.
@(private = "file")
Type_Query :: struct {
	name:   string,
	kind:   string,
	value:  Maybe(string),
	length: Maybe(int),
	period: ^serde_json.Value, // nil: none.
	units:  Maybe(string),
	light:  bool,
}

// The type that `q` describes. A type the generator doesn't know and an array
// without a value type are errors.
@(private = "file")
evaluated_type_of :: proc(q: ^Type_Query) -> (type: Evaluated_Type, err: Maybe(string)) {
	name := q.name
	if strings.contains(name, "text-variable-anchor-offset") {
		return Evaluated_Type_Variable_Anchor_Offset_Collection{}, nil
	}
	if strings.has_suffix(name, "-translate-anchor") {
		return Evaluated_Type_Enum("Translate_Anchor_Type"), nil
	}
	// `text-rotation-alignment` has its own enum, for `viewport-glyph`.
	if name != "text-rotation-alignment" {
		for suffix in ([3]string{"-rotation-alignment", "-pitch-alignment", "-illumination-alignment"}) {
			if strings.has_suffix(name, suffix) {
				return Evaluated_Type_Enum("Alignment_Type"), nil
			}
		}
	}
	if strings.has_suffix(name, "-layer-blend") {
		return Evaluated_Type_Enum("Layer_Blend_Type"), nil
	}
	if name == "text-anchor" || name == "icon-anchor" {
		return Evaluated_Type_Enum("Symbol_Anchor_Type"), nil
	}
	if strings.contains(name, "position") {
		return Evaluated_Type_Position{}, nil
	}
	switch q.kind {
	case "boolean":
		return Evaluated_Type_Bool{}, nil
	case "number":
		// TODO: Check if 'Rotation' should be used for other properties,
		// such as icon-rotate
		period_is_360: bool
		if q.period != nil {
			period, ok := serde_json.value_as_f64(q.period^)
			period_is_360 = ok && period == 360.0
		}
		if strings.has_suffix(name, "bearing") && period_is_360 && q.units == "degrees" {
			return Evaluated_Type_Rotation{}, nil
		}
		if strings.has_suffix(name, "location") {
			return Evaluated_Type_Double{}, nil
		}
		return Evaluated_Type_Float{}, nil
	case "numberArray":
		return Evaluated_Type_Number_Array{}, nil
	case "colorArray":
		return Evaluated_Type_Color_Array{}, nil
	case "resolvedImage":
		return Evaluated_Type_Image{}, nil
	case "formatted":
		return Evaluated_Type_Formatted{}, nil
	case "string":
		return Evaluated_Type_String{}, nil
	case "enum":
		base := name[strings.last_index_byte(name, ':') + 1:]
		light := "Light_" if q.light else ""
		return Evaluated_Type_Enum(fmt.aprintf("%s%s_Type", light, strings.to_ada_case(base))), nil
	case "color":
		return Evaluated_Type_Color{}, nil
	case "padding":
		return Evaluated_Type_Padding{}, nil
	case "array":
		kind, has_value := q.value.?
		if !has_value {
			return {}, fmt.tprintf("%s: array without a value type", name)
		}
		element := evaluated_type_of(&Type_Query{name = q.name, kind = kind, light = q.light}) or_return
		if n, fixed := q.length.?; fixed {
			return Evaluated_Type_Array{item = new_clone(element), count = n}, nil
		}
		return Evaluated_Type_Vector{new_clone(element)}, nil
	}
	return {}, fmt.tprintf("unknown type %s for %s", q.kind, name)
}

// The evaluated type of `property`. Errors as `evaluated_type_of`.
@(private, require_results)
evaluated_type :: proc(property: ^Property) -> (type: Evaluated_Type, err: Maybe(string)) {
	kind := property_kind(property) or_return
	return evaluated_type_of(
		&Type_Query {
			name = property.name,
			kind = kind,
			value = property_value(property),
			length = property_length(property),
			period = property_period(property),
			units = property_units(property),
			light = property.light,
		},
	)
}

// Whether the property can depend on the feature.
@(private, require_results)
is_data_driven :: proc(property: ^Property) -> bool {
	switch property_property_type(property).? or_else "" {
	case "data-driven", "cross-faded-data-driven":
		return true
	}
	return false
}

@(private, require_results)
is_color_ramp :: proc(property: ^Property) -> bool {
	return property_property_type(property) == "color-ramp"
}

// The import paths (`type_path`) of the value types the properties mention and
// of the core procs their defaults call: `slice.clone_to_dynamic` for a list
// and `strings.clone` for an owned string.
//
// A caller with two sets calls it for each.
@(private)
imports_for :: proc(properties: []Property) -> (paths: []string, err: Maybe(string)) {
	names := make([dynamic]string)
	for &p in properties {
		if is_color_ramp(&p) {
			append(&names, "Color")
			continue
		}
		t := evaluated_type(&p) or_return
		default := property_default(&p)
		if _, is_color_array := t.(Evaluated_Type_Color_Array); is_color_array && default != nil {
			append(&names, "Color")
		}
		evaluated_type_named_types(&t, &names)
		if default != nil {
			default_calls(default, &t, &names)
		}
	}
	list := make([dynamic]string, 0, len(names))
	for name in names {
		append(&list, type_path(name))
	}
	return list[:], nil
}

// Appends the core procs that `value`'s expression as a `type` calls
// (`value_expr` and `default_expr`), once per call.
@(private = "file")
default_calls :: proc(value: ^serde_json.Value, type: ^Evaluated_Type, out: ^[dynamic]string) {
	#partial switch &t in type {
	case Evaluated_Type_Number_Array, Evaluated_Type_Color_Array:
		append(out, "slice.clone_to_dynamic")
	case Evaluated_Type_String:
		if text, ok := value.(string); ok && text != "" {
			append(out, "strings.clone")
		}
	case Evaluated_Type_Array:
		default_item_calls(value, t.item, out)
	case Evaluated_Type_Vector:
		if default_item_calls(value, t.item, out) > 0 {
			append(out, "slice.clone_to_dynamic")
		}
	}
}

// `default_calls` of each item of the array `value`; returns how many it has.
@(private = "file")
default_item_calls :: proc(value: ^serde_json.Value, element: ^Evaluated_Type, out: ^[dynamic]string) -> int {
	items, ok := &value.(serde_json.Array)
	if !ok {
		return 0
	}
	for &item in items {
		default_calls(&item, element, out)
	}
	return len(items)
}

// The import path of a name, `<import path>.<name>`: the core procs in
// `core:slice` and `core:strings`, every other name in `mln:style`.
@(private = "file")
type_path :: proc(name: string) -> string {
	switch name {
	case "slice.clone_to_dynamic", "strings.clone":
		return strings.concatenate({"core:", name})
	}
	return strings.concatenate({"mln:style.", name})
}
