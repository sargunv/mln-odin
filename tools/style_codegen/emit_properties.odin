package mln_tools_style_codegen

// Each error of this file is a spec the generator can't use.

import "core:fmt"
import "core:slice"
import "core:strings"

import "mln:support"
import serde_json "mln:third_party/serde_json"

// A property's kind in its `property` tag.
@(private = "file")
Kind :: enum {
	Constant,
	Data_Driven,
	Cross_Faded,
	Cross_Faded_Data_Driven,
	Cross_Faded_Or_Data_Driven,
	Color_Ramp,
}

// The kind's name in the `property` tag, or "" for `constant`, which the tag
// leaves out.
@(private = "file")
kind_attribute :: proc(self: Kind) -> string {
	@(static, rodata)
	attributes := [Kind]string {
		.Constant                   = "",
		.Data_Driven                = "data_driven",
		.Cross_Faded                = "cross_faded",
		.Cross_Faded_Data_Driven    = "cross_faded_data_driven",
		.Cross_Faded_Or_Data_Driven = "cross_faded_or_data_driven",
		.Color_Ramp                 = "color_ramp",
	}
	return attributes[self]
}

// The kind of a property, and its value type.
@(private = "file")
kind_and_type :: proc(property: ^Property, scope: Scope) -> (kind: Kind, type: string, err: Maybe(string)) {
	if is_color_ramp(property) {
		return .Color_Ramp, "Color", nil
	}
	switch scope {
	case .Layout:
		kind = .Data_Driven if is_data_driven(property) else .Constant
	case .Paint:
		switch property_property_type(property).? or_else "" {
		case "data-driven":
			kind = .Data_Driven
		case "cross-faded-data-driven":
			t := evaluated_type(property) or_return
			_, is_image := t.(Evaluated_Type_Image)
			kind = .Cross_Faded_Data_Driven if is_image else .Cross_Faded_Or_Data_Driven
		case "cross-faded":
			kind = .Cross_Faded
		case:
			kind = .Constant
		}
	}
	t := evaluated_type(property) or_return
	return kind, evaluated_type_text(&t), nil
}

// Layout properties read only from `.Unevaluated` (for example during
// placement), never evaluated into tile buckets.
@(private = "file")
UNEVALUATED_LAYOUT :: [1]string{"symbol-collision-groups"}

// The names a field can't have as they are: Odin's keywords, and builtins and
// predeclared types.
@(private = "file")
ODIN_KEYWORDS :: [?]string {
	"asm",
	"auto_cast",
	"bit_set",
	"bit_field",
	"break",
	"case",
	"cast",
	"context",
	"continue",
	"defer",
	"distinct",
	"do",
	"dynamic",
	"else",
	"enum",
	"fallthrough",
	"for",
	"foreign",
	"if",
	"import",
	"in",
	"map",
	"matrix",
	"not_in",
	"or_break",
	"or_continue",
	"or_else",
	"or_return",
	"package",
	"proc",
	"return",
	"struct",
	"switch",
	"transmute",
	"typeid",
	"union",
	"using",
	"when",
	"where",
	"len",
	"cap",
	"min",
	"max",
	"size_of",
	"align_of",
	"offset_of",
	"type_of",
	"type_info_of",
	"typeid_of",
	"string",
	"rune",
	"any",
}

// A flag's name, and whether the property has it.
@(private = "file")
Flag :: struct {
	name: string,
	set:  bool,
}

// The property's name as a string literal; one that needs escaping is an
// error.
@(private = "file")
quoted_name :: proc(property: ^Property) -> (literal: string, err: Maybe(string)) {
	literal, err = string_literal(property.name)
	if err != nil {
		b := strings.builder_make()
		strings.write_string(&b, "property name ")
		support.write_rust_debug_str(&b, property.name)
		strings.write_string(&b, " needs escaping")
		return "", strings.to_string(b)
	}
	return literal, nil
}

// A field of a set: its name, and what follows the name's colon, the type
// and its `property` and `default` tags. `set` aligns the fields.
@(private = "file")
field :: proc(property: ^Property, scope: Scope) -> (name: string, declaration: string, err: Maybe(string)) {
	// An extension's property (`<namespace>:<name>`) is a field named for
	// what follows its namespace, and says its whole name.
	colon := strings.last_index_byte(property.name, ':')
	unqualified := property.name[colon + 1:]
	field_name := snake(unqualified)
	keywords := ODIN_KEYWORDS
	if slice.contains(keywords[:], field_name) {
		return "", "", fmt.tprintf("%s: a field named like an Odin keyword needs a `debug` tag", field_name)
	}
	kind, value_type := kind_and_type(property, scope) or_return
	options := make([dynamic]string)
	if colon >= 0 {
		_ = quoted_name(property) or_return
		append(&options, strings.concatenate({"name=", property.name}))
	}
	if attribute := kind_attribute(kind); attribute != "" {
		append(&options, attribute)
	}
	flags := [?]Flag {
		{"tokens", property_flag(property, "tokens")},
		{"overridable", property_flag(property, "overridable")},
		{"elevation", property_expression_parameter(property, "elevation")},
	}
	for flag in flags {
		if flag.set {
			append(&options, flag.name)
		}
	}
	append(&options, "interpolated=true" if property_interpolated(property) else "interpolated=false")
	table, default: string
	if kind == .Color_Ramp {
		table, default = "Color_Ramp", "Color{}"
	} else {
		t := tokens(value_type) or_return
		unevaluated_layout := UNEVALUATED_LAYOUT
		stage_table := "Of"
		if property_flag(property, "keyed") {
			stage_table = "Map_Of"
		} else if scope == .Layout && slice.contains(unevaluated_layout[:], unqualified) {
			stage_table = "Unevaluated"
		}
		table = fmt.tprintf("%s(%s)", stage_table, t)
		default = tokens(default_expr(property) or_return) or_return
	}
	// The expression's string literals, inside the tag's.
	default, _ = strings.replace_all(default, `"`, `\"`)
	declaration = fmt.aprintf(
		"intrinsics.type_field_type(%s, STAGE[S]) `property:\"%s\" default:\"%s\"`",
		table,
		strings.join(options[:], ","),
		default,
	)
	return field_name, declaration, nil
}

// The struct of a layer type's paint or layout properties, marked
// `// derive(PropertySet(..))`.
@(private = "file")
set :: proc(
	layer_type: string,
	name: string,
	scope: Scope,
	properties: []Property,
) -> (
	text: string,
	err: Maybe(string),
) {
	Field :: struct {
		doc:         string, // "": none.
		name:        string,
		declaration: string,
	}
	fields := make([dynamic]Field, 0, len(properties) + 1)
	has_line_width: bool
	for &property in properties {
		field_name, declaration := field(&property, scope) or_return
		append(&fields, Field{name = field_name, declaration = declaration})
		has_line_width ||= property.name == "line-width"
	}
	if scope == .Paint && has_line_width {
		append(
			&fields,
			Field {
				doc = "`line-width` at the integer zoom below.",
				name = "line_floor_width",
				declaration = "intrinsics.type_field_type(Derived(f32), STAGE[S]) " +
				"`property:\"integer_zoom,derived_from=line_width\" default:\"1.0\"`",
			},
		)
	}
	width: int
	for f in fields {
		width = max(width, len(f.name))
	}
	b := strings.builder_make()
	fmt.sbprintf(&b, "\n// The %s properties of a %s layer.\n", scope_name(scope), layer_type)
	fmt.sbprintf(&b, "// derive(PropertySet(%s))\n", scope_name(scope))
	fmt.sbprintf(&b, "%s :: struct($S: Stage = .%s) {{\n", name, scope_home_stage(scope))
	for f in fields {
		if f.doc != "" {
			fmt.sbprintf(&b, "\t// %s\n", f.doc)
		}
		fmt.sbprintf(&b, "\t%s:", f.name)
		for _ in len(f.name) ..< width {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, " %s,\n", f.declaration)
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b), nil
}

// `value` as the calls that build it (`serde_json.json_array(..)`). The
// outermost array has an element per line. An object is an error: no default
// holds one.
@(private = "file")
json_expr :: proc(value: ^serde_json.Value, depth: int) -> (expr: string, err: Maybe(string)) {
	switch &v in value {
	case nil:
		return "nil", nil
	case bool:
		return "true" if v else "false", nil
	case u64:
		return fmt.aprintf("u64(%d)", v), nil
	case i64:
		return fmt.aprintf("i64(%d)", v), nil
	case f64:
		return fmt.aprintf("f64(%s)", f64_literal(v) or_return), nil
	case string:
		return string_literal(v)
	case serde_json.Array:
		items := make([dynamic]string, 0, len(v))
		for &item in v {
			append(&items, json_expr(&item, depth + 1) or_return)
		}
		b := strings.builder_make()
		if depth == 0 {
			strings.write_string(&b, "serde_json.json_array(\n")
			for item in items {
				fmt.sbprintf(&b, "\t\t%s,\n", item)
			}
			strings.write_string(&b, "\t)")
		} else {
			fmt.sbprintf(&b, "serde_json.json_array(%s)", strings.join(items[:], ", "))
		}
		return strings.to_string(b), nil
	case serde_json.Object:
		return "", "an object default"
	}
	return "", nil
}

// The proc for `heatmap-color`'s default, which the renderer falls back to
// when the style leaves the property undefined.
@(private = "file")
default_heatmap_color :: proc(property: ^Property) -> (text: string, err: Maybe(string)) {
	default := property_default(property)
	if default == nil {
		return "", "heatmap-color has a default"
	}
	if !serde_json.value_is_array(default^) {
		return "", "heatmap-color's default is not an array"
	}
	raw_value := tokens(json_expr(default, 0) or_return) or_return
	return strings.concatenate(
			{
				"\n// The default `heatmap-color`. Returns memory from `allocator`.\n",
				"@(require_results)\n",
				"default_heatmap_color :: proc(allocator := context.allocator) -> Color_Ramp_Property_Value {\n",
				"\terror: Convertible_Error\n",
				"\tdefer convertible_error_destroy(&error)\n",
				"\traw_value := ",
				raw_value,
				"\n\tdefer serde_json.value_destroy(&raw_value)\n",
				"\tfunctions := functions_with_builtins()\n",
				"\tdefer support.arc_release(functions)\n",
				"\tconvertible := convertible_from_t(&raw_value)\n",
				"\tvalue, converted := convert_color_ramp_property_value(&convertible, &error, functions, allocator)\n",
				"\tif !converted {\n",
				"\t\t// Unreachable: the style spec's default converts.\n",
				"\t\treturn {}\n",
				"\t}\n",
				"\treturn value\n",
				"}\n",
			},
		),
		nil
}

// The file of a layer type's property sets.
@(private)
emit :: proc(layer: ^Layer_Spec) -> (text: string, err: Maybe(string)) {
	t := strings.to_ada_case(layer.kind)
	imports := make([dynamic]string)
	append(&imports, "base:intrinsics.type_field_type", "mln:style.Stage", "mln:style.STAGE")
	append(&imports, ..imports_for(layer.paint_properties) or_return)
	append(&imports, ..imports_for(layer.layout_properties) or_return)
	heatmap_color: ^Property // nil: none.
	for &p in layer.paint_properties {
		if p.name == "heatmap-color" {
			heatmap_color = &p
			break
		}
	}
	if heatmap_color != nil {
		append(
			&imports,
			"mln:style.Color_Ramp_Property_Value",
			"mln:style.convert_color_ramp_property_value",
			"mln:style.functions_with_builtins",
			"mln:style.convertible_from_t",
			"mln:style.Convertible_Error",
			"mln:support.arc_release",
			"mln:third_party/serde_json.json_array",
		)
	}

	items := strings.builder_make()
	if len(layer.layout_properties) > 0 {
		name := strings.concatenate({t, "_Layout_Properties"})
		strings.write_string(&items, set(layer.kind, name, .Layout, layer.layout_properties) or_return)
	}
	name := strings.concatenate({t, "_Paint_Properties"})
	strings.write_string(&items, set(layer.kind, name, .Paint, layer.paint_properties) or_return)
	if heatmap_color != nil {
		strings.write_string(&items, default_heatmap_color(heatmap_color) or_return)
	}
	doc := fmt.tprintf(
		"// The style properties of a %s layer; tools/derive_gen writes their sets' procs.\n",
		layer.kind,
	)
	return file(doc, imports[:], strings.to_string(items))
}

// A `Property_Info` literal.
@(private = "file")
property_info :: proc(property: ^Property, scope: Scope) -> (text: string, err: Maybe(string)) {
	flags := [?]Flag {
		{"data_driven", is_data_driven(property)},
		{"tokens", property_flag(property, "tokens")},
		{"overridable", property_flag(property, "overridable")},
		{"cross_faded", property_property_type(property) == "cross-faded-data-driven"},
		{"interpolated", property_interpolated(property)},
		{"elevation", property_expression_parameter(property, "elevation")},
	}
	b := strings.builder_make()
	scope_member := ".Paint" if scope == .Paint else ".Layout"
	fmt.sbprintf(&b, "{{name = %s, scope = %s", quoted_name(property) or_return, scope_member)
	for flag in flags {
		if flag.set {
			fmt.sbprintf(&b, ", %s = true", flag.name)
		}
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b), nil
}

// Appends a table's row of `SPEC_TABLES`.
@(private = "file")
spec_table_row :: proc(
	rows: ^strings.Builder,
	owner: string,
	owner_type: string,
	paint: []Property,
	layout: []Property,
) -> (
	err: Maybe(string),
) {
	fmt.sbprintf(rows, "\t{{\n\t\towner = %s,\n", string_literal(owner) or_return)
	fmt.sbprintf(
		rows,
		"\t\ttable = proc() -> ^Property_Table {{return properties_table(%s)}},\n\t\tproperties = {{\n",
		owner_type,
	)
	for &p in paint {
		fmt.sbprintf(rows, "\t\t\t%s,\n", property_info(&p, .Paint) or_return)
	}
	for &p in layout {
		fmt.sbprintf(rows, "\t\t\t%s,\n", property_info(&p, .Layout) or_return)
	}
	strings.write_string(rows, "\t\t},\n\t},\n")
	return nil
}

// The file of `SPEC_TABLES`: each property table's owner, its table and the
// spec's properties in slot order (paint, then layout).
@(private)
emit_spec_tables :: proc(
	layers_: []Layer_Spec,
	light: []Property,
	sky: []Property,
) -> (
	text: string,
	err: Maybe(string),
) {
	rows := strings.builder_make()
	for &layer in layers_ {
		owner_type := fmt.tprintf("Layer_Style(%s)", strings.to_ada_case(layer.kind))
		spec_table_row(&rows, layer.kind, owner_type, layer.paint_properties, layer.layout_properties) or_return
	}
	spec_table_row(&rows, "light", "Light", light, nil) or_return
	spec_table_row(&rows, "sky", "Sky", sky, nil) or_return

	items := fmt.tprintf(
		"\n// An owner of properties, its table, and the spec's properties in slot order: paint, then layout.\n" +
		"// The table is behind a proc, as a constant can't call `properties_table`.\n" +
		"@(private)\n" +
		"Spec_Tables_Entry :: struct {{\n" +
		"\towner:      string,\n" +
		"\ttable:      proc() -> ^Property_Table,\n" +
		"\tproperties: []Property_Info,\n" +
		"}}\n\n" +
		"@(private)\n" +
		"SPEC_TABLES :: [%d]Spec_Tables_Entry {{\n%s}}\n",
		len(layers_) + 2,
		strings.to_string(rows),
	)
	doc := "// The style spec's properties of each property table, for the tests in layers_table_test.odin.\n"
	return file(doc, nil, items, test = true)
}
