package mln_tools_style_codegen

// The Odin expression for a property's default: the spec's `default`
// converted to the property's evaluated type. A property without a default
// gets its type's default value, or no value where something else stands in
// for an unset one (`NO_VALUE`). Defaults that don't fit the type are
// generator errors.

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// The properties without a default that have no value until a style gives
// them one, and whose layer draws something else where they have none: a
// roof's direction is its frame's, its height its shape's pitch's, its
// color its walls', and a draped ground layer's lighting mix inherits
// `light.org.maplibre.mlnrs:ground-lighting-mix`. Their default says so, for
// an unset property and for an expression that gives no value alike.
@(private = "file")
NO_VALUE :: [9]string {
	"fill-extrusion-roof-color",
	"fill-extrusion-roof-direction",
	"fill-extrusion-roof-height",
	"org.maplibre.mlnrs:background-lighting-mix",
	"org.maplibre.mlnrs:fill-lighting-mix",
	"org.maplibre.mlnrs:line-lighting-mix",
	"org.maplibre.mlnrs:raster-lighting-mix",
	"org.maplibre.mlnrs:hillshade-lighting-mix",
	"org.maplibre.mlnrs:color-relief-lighting-mix",
}

// The default of `property`, as an Odin expression of its evaluated type.
@(private, require_results)
default_expr :: proc(property: ^Property) -> (expr: string, err: Maybe(string)) {
	t := evaluated_type(property) or_return
	value := property_default(property)
	if value == nil {
		no_value := NO_VALUE
		if !slice.contains(no_value[:], property.name) {
			return value_initialized(&t), nil
		}
		#partial switch _ in t {
		case Evaluated_Type_Float:
			return "NO_NUMBER", nil
		case Evaluated_Type_Color:
			return "COLOR_NONE", nil
		}
		return "", fmt.tprintf("%s: no value of a %s", property.name, evaluated_type_text(&t))
	}
	ok: bool
	#partial switch _ in t {
	case Evaluated_Type_Number_Array:
		element := Evaluated_Type(Evaluated_Type_Float{})
		expr, ok = value_expr(value, &element) or_return
		if ok {
			expr = fmt.aprintf("number_array_make(slice.clone_to_dynamic([]f32{{%s}}))", expr)
		}
	case Evaluated_Type_Color_Array:
		element := Evaluated_Type(Evaluated_Type_Color{})
		expr, ok = value_expr(value, &element) or_return
		if ok {
			expr = fmt.aprintf("color_array_make(slice.clone_to_dynamic([]Color{{%s}}))", expr)
		}
	case:
		expr, ok = value_expr(value, &t) or_return
	}
	if !ok {
		b := strings.builder_make()
		strings.write_string(&b, property.name)
		strings.write_string(&b, ": default ")
		serde_json.value_format(&b, value^)
		strings.write_string(&b, " is not a ")
		strings.write_string(&b, evaluated_type_text(&t))
		return "", strings.to_string(b)
	}
	return expr, nil
}

// The Odin expression for `value` as a `type`, or not `valid` when it isn't
// one. Its string literals are plain Odin ones; `field` escapes the
// expression for the tag it stands in.
@(private)
value_expr :: proc(
	value: ^serde_json.Value,
	type: ^Evaluated_Type,
) -> (
	expr: string,
	valid: bool,
	err: Maybe(string),
) {
	switch &t in type {
	case Evaluated_Type_Bool:
		on, ok := serde_json.value_as_bool(value^)
		if !ok {
			return "", false, nil
		}
		return "true" if on else "false", true, nil
	case Evaluated_Type_Float:
		number, ok := as_f32(value)
		if !ok {
			return "", false, nil
		}
		return f32_literal(number) or_return, true, nil
	case Evaluated_Type_Double:
		number, ok := serde_json.value_as_f64(value^)
		if !ok {
			return "", false, nil
		}
		return f64_literal(number) or_return, true, nil
	case Evaluated_Type_Rotation:
		number, ok := serde_json.value_as_f64(value^)
		if !ok {
			return "", false, nil
		}
		return fmt.aprintf("rotation_make(%s)", f64_literal(number) or_return), true, nil
	case Evaluated_Type_Enum:
		text, ok := serde_json.value_as_str(value^)
		if !ok {
			return "", false, nil
		}
		return fmt.aprintf(".%s", strings.to_ada_case(text)), true, nil
	case Evaluated_Type_Color:
		text, ok := serde_json.value_as_str(value^)
		if !ok {
			return "", false, nil
		}
		return color_expr(text) or_return, true, nil
	case Evaluated_Type_String,
	     Evaluated_Type_Formatted,
	     Evaluated_Type_Image,
	     Evaluated_Type_Variable_Anchor_Offset_Collection:
		text, ok := serde_json.value_as_str(value^)
		if !ok {
			return "", false, nil
		}
		if text == "" {
			return value_initialized(type), true, nil
		}
		make_: string
		#partial switch _ in type {
		case Evaluated_Type_String:
			make_ = "strings.clone"
		case Evaluated_Type_Formatted:
			make_ = "formatted_from_plain"
		case Evaluated_Type_Image:
			make_ = "expression_image_make"
		case:
			return "", false, nil
		}
		return fmt.aprintf("%s(%s)", make_, string_literal(text) or_return), true, nil
	case Evaluated_Type_Padding:
		values := make([dynamic]f32)
		if items, is_array := &value.(serde_json.Array); is_array {
			for &item in items {
				number, ok := as_f32(&item)
				if !ok {
					return "", false, nil
				}
				append(&values, number)
			}
		} else {
			number, ok := as_f32(value)
			if !ok {
				return "", false, nil
			}
			append(&values, number)
		}
		literals := make([dynamic]string, 0, len(values))
		switch len(values) {
		case 1, 4:
			for number in values {
				append(&literals, f32_literal(number) or_return)
			}
		case:
			return "", false, nil
		}
		list := strings.join(literals[:], ", ")
		if len(values) == 1 {
			return fmt.aprintf("padding_uniform(%s)", list), true, nil
		}
		return fmt.aprintf("Padding{{%s}}", list), true, nil
	case Evaluated_Type_Position, Evaluated_Type_Number_Array, Evaluated_Type_Color_Array:
		return "", false, nil
	case Evaluated_Type_Array:
		items, is_array := &value.(serde_json.Array)
		if !is_array || len(items) != t.count {
			return "", false, nil
		}
		list, ok := item_exprs(items[:], t.item) or_return
		if !ok {
			return "", false, nil
		}
		return fmt.aprintf("{{%s}}", list), true, nil
	case Evaluated_Type_Vector:
		items, is_array := &value.(serde_json.Array)
		if !is_array {
			return "", false, nil
		}
		if len(items) == 0 {
			return "{}", true, nil
		}
		list, ok := item_exprs(items[:], t.item) or_return
		if !ok {
			return "", false, nil
		}
		element := evaluated_type_text(t.item)
		return fmt.aprintf("slice.clone_to_dynamic([]%s{{%s}})", element, list), true, nil
	}
	return "", false, nil
}

// The expressions for `items` as `type`s, joined with commas, or not ok
// when one of them isn't one.
@(private = "file")
item_exprs :: proc(items: []serde_json.Value, type: ^Evaluated_Type) -> (list: string, ok: bool, err: Maybe(string)) {
	exprs := make([dynamic]string, 0, len(items))
	for &item in items {
		expr, valid := value_expr(&item, type) or_return
		if !valid {
			return "", false, nil
		}
		append(&exprs, expr)
	}
	return strings.join(exprs[:], ", "), true, nil
}

// A CSS color: the named constructors for opaque black and white, the zero
// value for transparent black, else the straight components.
@(private = "file")
color_expr :: proc(s: string) -> (expr: string, err: Maybe(string)) {
	color, ok := mln_style.color_parse_straight(s)
	if !ok {
		b := strings.builder_make()
		strings.write_string(&b, "Could not parse CSS color ")
		support.write_rust_debug_str(&b, s)
		return "", strings.to_string(b)
	}
	switch color {
	case {0.0, 0.0, 0.0, 0.0}:
		return "Color{}", nil
	case {0.0, 0.0, 0.0, 1.0}:
		return "COLOR_BLACK", nil
	case {1.0, 1.0, 1.0, 1.0}:
		return "COLOR_WHITE", nil
	}
	r := f32_literal(f32(color[0])) or_return
	g := f32_literal(f32(color[1])) or_return
	b := f32_literal(f32(color[2])) or_return
	a := f32_literal(f32(color[3])) or_return
	return fmt.aprintf("color_rgba(%s, %s, %s, %s)", r, g, b, a), nil
}

// The f32 nearest the decimal the spec writes (not the f64 nearest it,
// rounded again). `ok` false when `value` isn't a number.
@(private = "file")
as_f32 :: proc(value: ^serde_json.Value) -> (number: f32, ok: bool) {
	#partial switch _ in value {
	case u64, i64, f64:
		// Past the largest f32 this is infinity; core also says that it is out
		// of range.
		number, _ = strconv.parse_f32(serde_json.to_string(value^))
		return number, true
	}
	return 0, false
}

// The value of a type without a default in the spec: the zero value, or an
// enum's `.Undefined`.
@(private = "file")
value_initialized :: proc(type: ^Evaluated_Type) -> string {
	#partial switch &t in type {
	case Evaluated_Type_Bool:
		return "false"
	case Evaluated_Type_Float, Evaluated_Type_Double:
		return "0.0"
	case Evaluated_Type_String:
		return `""`
	case Evaluated_Type_Vector:
		return "{}"
	case Evaluated_Type_Array:
		item := value_initialized(t.item)
		b := strings.builder_make()
		strings.write_byte(&b, '{')
		for i in 0 ..< t.count {
			if i > 0 {
				strings.write_string(&b, ", ")
			}
			strings.write_string(&b, item)
		}
		strings.write_byte(&b, '}')
		return strings.to_string(b)
	case Evaluated_Type_Enum:
		return ".Undefined"
	}
	return strings.concatenate({evaluated_type_text(type), "{}"})
}

// An Odin float literal that denotes exactly `value`: the shortest decimal that
// rounds to it (`0.85`, `1.0`).
@(private = "file")
f32_literal :: proc(value: f32) -> (literal: string, err: Maybe(string)) {
	b := strings.builder_make()
	if !support.is_finite(value) {
		strings.write_string(&b, "non-finite default ")
		support.write_rust_display_f32(&b, value)
		return "", strings.to_string(b)
	}
	support.write_rust_debug_f32(&b, value)
	return strings.to_string(b), nil
}

// An Odin float literal that denotes exactly `value`.
@(private)
f64_literal :: proc(value: f64) -> (literal: string, err: Maybe(string)) {
	b := strings.builder_make()
	if !support.is_finite(value) {
		strings.write_string(&b, "non-finite default ")
		support.write_rust_display_f64(&b, value)
		return "", strings.to_string(b)
	}
	support.write_rust_debug_f64(&b, value)
	return strings.to_string(b), nil
}

// `s` as an Odin string literal; a string that needs escaping is an error.
@(private)
string_literal :: proc(s: string) -> (literal: string, err: Maybe(string)) {
	for c in s {
		if c < ' ' || c > '~' || c == '"' || c == '\\' {
			b := strings.builder_make()
			strings.write_string(&b, "string default ")
			support.write_rust_debug_str(&b, s)
			strings.write_string(&b, " needs escaping")
			return "", strings.to_string(b)
		}
	}
	return strings.concatenate({`"`, s, `"`}), nil
}
