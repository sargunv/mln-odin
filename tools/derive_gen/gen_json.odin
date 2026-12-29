package mln_tools_derive_gen

// What `derive(Json)` writes: the procs that write a type as JSON and read it
// back.

import "core:odin/ast"
import "core:slice"
import "core:strings"

// A field's `json` and `default` tags.
Json_Field :: struct {
	name:      string, // the field
	key:       string, // its name in JSON
	field:     ^ast.Field,
	optional:  bool,
	omitempty: bool,
	path:      bool,
	flatten:   bool,
	allocator: bool, // a stored `runtime.Allocator`, which is not in the JSON
	with:      string,
	default:   string,
}

Json_Ctx :: struct {
	o:    ^Out,
	decl: ^Type_Decl,
	ok:   bool,
}

Json_Variant_Kind :: enum {
	Unit,
	Struct,
	Distinct,
	Payload,
}

Json_Variant :: struct {
	key:       string, // its name in JSON
	kind:      Json_Variant_Kind,
	type_text: string, // as the union spells it
	type:      ^ast.Expr, // the payload, or the distinct type's base
	source:    ^Source,
	fields:    []Json_Field, // a struct's
}

// The scalars that a field may have, with how `serde_json` reads and writes them.
Json_Scalar :: struct {
	name:       string,
	read:       string,
	write:      string,
	write_cast: string, // the type that the writer takes, where it is another
}
JSON_SCALARS :: []Json_Scalar {
	{"bool", "read_bool", "serializer_bool", ""},
	{"u8", "read_u8", "serializer_u64", "u64"},
	{"u32", "read_u32", "serializer_u64", "u64"},
	{"u64", "read_u64", "serializer_u64", ""},
	{"int", "read_count", "serializer_u64", "u64"},
	{"i64", "read_i64", "serializer_i64", ""},
	{"f32", "read_f32", "serializer_f32", ""},
	{"f64", "read_f64", "serializer_f64", ""},
	{"string", "read_string", "serializer_str", ""},
}

json_scalar :: proc(name: string) -> (scalar: Json_Scalar, ok: bool) {
	for s in JSON_SCALARS {
		if s.name == name {
			return s, true
		}
	}
	return
}

json_fail :: proc(jc: ^Json_Ctx, src: ^Source, node: ^ast.Node, format: string, args: ..any) {
	error_at(jc.o.pkg, src.path, node.pos, format, ..args)
	jc.ok = false
}

// A struct's fields that are in its JSON, and its stored allocator.
json_fields :: proc(jc: ^Json_Ctx, src: ^Source, st: ^ast.Struct_Type) -> []Json_Field {
	pkg := jc.o.pkg
	fields: [dynamic]Json_Field
	for field in st.fields.list {
		tags, tags_ok := field_tags(pkg, src, field)
		if !tags_ok {
			jc.ok = false
			continue
		}
		options, tagged := tag_value(pkg, src, field, tags[:], "json")
		if options == "-" {
			continue
		}
		default, _ := tag_value(pkg, src, field, tags[:], "default")
		for name in field.names {
			ident := name.derived_expr.(^ast.Ident) or_continue
			f := Json_Field {
				name      = ident.name,
				key       = ident.name,
				field     = field,
				default   = default,
				optional  = default != "",
				allocator = !tagged && is_allocator_type(field.type),
			}
			if tagged {
				read_json_options(jc, src, &f, options)
			}
			append(&fields, f)
		}
	}
	return fields[:]
}

read_json_options :: proc(jc: ^Json_Ctx, src: ^Source, f: ^Json_Field, options: string) {
	for item, i in strings.split(options, ",") {
		option := strings.trim_space(item)
		if i == 0 {
			if option != "" {
				f.key = option
			}
			continue
		}
		key, _, argument := strings.partition(option, "=")
		switch {
		case option == "optional":
			f.optional = true
		case option == "omitempty":
			f.omitempty = true
		case option == "path":
			f.path = true
		case option == "flatten":
			f.flatten = true
		case key == "with" && argument != "":
			f.with = argument
		case:
			json_fail(
				jc,
				src,
				f.field,
				"expected `json:\"<name>\"` with `optional`, `omitempty`, `path`, `flatten` or `with=<prefix>` after it, not `%s`",
				option,
			)
		}
	}
}

// `Maybe(T)`'s `T`.
json_maybe :: proc(type: ^ast.Expr) -> (payload: ^ast.Expr, ok: bool) {
	call := type.derived_expr.(^ast.Call_Expr) or_return
	callee := call.expr.derived_expr.(^ast.Ident) or_return
	if callee.name != "Maybe" || len(call.args) != 1 {
		return
	}
	return call.args[0], true
}

json_dynamic :: proc(type: ^ast.Expr) -> (elem: ^ast.Expr, ok: bool) {
	array := type.derived_expr.(^ast.Dynamic_Array_Type) or_return
	return array.elem, true
}

// The type of the items of a list, `[dynamic]T` or `[]T`.
json_list :: proc(type: ^ast.Expr) -> (elem: ^ast.Expr, ok: bool) {
	if array, is_array := type.derived_expr.(^ast.Array_Type); is_array {
		return array.elem, array.len == nil
	}
	return json_dynamic(type)
}

// Whether `type` is serde_json's `Value`.
json_is_value :: proc(type: ^ast.Expr) -> bool {
	selector := type.derived_expr.(^ast.Selector_Expr) or_return
	if selector.field.name != "Value" {
		return false
	}
	base := selector.expr.derived_expr.(^ast.Ident) or_return
	return base.name == api_aliases[.Serde_Json]
}

// The declaration of a type of this package, through its aliases but those that have JSON procs of
// their own.
json_named :: proc(jc: ^Json_Ctx, src: ^Source, type: ^ast.Expr) -> (name: string, top: ^Top_Decl, ok: bool) {
	pkg := jc.o.pkg
	type, src := type, src
	for _ in 0 ..< 16 {
		ident := type.derived_expr.(^ast.Ident) or_return
		if slice.contains(PRIMITIVES, ident.name) {
			return
		}
		top = visible_decl(pkg, ident.name, src) or_return
		snake := odin_snake(ident.name)
		if top.value == nil ||
		   !is_alias(top.value) ||
		   has_proc(pkg, strings.concatenate({snake, "_from_json"})) ||
		   has_proc(pkg, strings.concatenate({snake, "_to_json"})) {
			return ident.name, top, true
		}
		type, src = top.value, top.source
	}
	return
}

// The snake name of an enum that derives its JSON names.
json_enum :: proc(jc: ^Json_Ctx, src: ^Source, type: ^ast.Expr) -> (snake: string, ok: bool) {
	name, top := json_named(jc, src, type) or_return
	if top.value == nil {
		return
	}
	_ = top.value.derived_expr.(^ast.Enum_Type) or_return
	decl := jc.o.pkg.types[name]
	return odin_snake(name), decl != nil && .Json in decl.derives
}

// The proc that has a name and reads a `type`, such as `serde_json.read_f64`; "" for a type without one.
json_named_reader :: proc(jc: ^Json_Ctx, src: ^Source, type: ^ast.Expr, f: Json_Field) -> string {
	o := jc.o
	if f.with != "" {
		return json_with(jc, f, "_from_json")
	}
	if json_is_value(type) {
		return api(o, .Serde_Json, "read_value")
	}
	if ident, is_ident := type.derived_expr.(^ast.Ident); is_ident {
		if scalar, ok := json_scalar(ident.name); ok {
			return api(o, .Serde_Json, f.path && scalar.name == "string" ? "read_path" : scalar.read)
		}
	}
	if name, _, ok := json_named(jc, src, type); ok {
		return strings.concatenate({odin_snake(name), "_from_json"})
	}
	if array, is_array := type.derived_expr.(^ast.Array_Type); is_array && array.len != nil {
		if strings.trim_space(text_of(src, array.len)) == "2" && text_of(src, array.elem) == "f64" {
			return api(o, .Serde_Json, "read_vector2f64")
		}
	}
	return ""
}

// The proc that reads a `type`: one with a name, or a literal of one; "" for a type without JSON.
json_reader :: proc(jc: ^Json_Ctx, src: ^Source, type: ^ast.Expr, f: Json_Field) -> string {
	o := jc.o
	if reader := json_named_reader(jc, src, type, f); reader != "" {
		return reader
	}
	expr := json_read_expr(jc, src, type, f)
	if expr == "" {
		return ""
	}
	use_aliases_in(o, src, text_of(src, type))
	use_alias(o, "runtime")
	source, err := api(o, .Serde_Json, "Source"), api(o, .Serde_Json, "Error")
	return strings.concatenate(
		{
			"proc(value: ",
			source,
			", allocator: runtime.Allocator) -> (",
			text_of(src, type),
			", ",
			err,
			") {return ",
			expr,
			"}",
		},
	)
}

json_with :: proc(jc: ^Json_Ctx, f: Json_Field, suffix: string) -> string {
	use_qualifier_of(jc.o, f.with)
	return strings.concatenate({f.with, suffix})
}

// The call that frees `x`, a pointer to a value of the type `name`; "" when nothing does.
json_destroy_call :: proc(jc: ^Json_Ctx, name, x: string) -> string {
	destroy := strings.concatenate({odin_snake(name), "_destroy"})
	top, found := visible_decl(jc.o.pkg, destroy, nil)
	if !found || !top.is_proc {
		if hidden, declared := jc.o.pkg.decls[destroy]; declared && hidden.source == jc.decl.source {
			error_at(
				jc.o.pkg,
				hidden.source.path,
				hidden.pos,
				"the derived code of `%s` calls `%s`, which can't be `@(private = \"file\")`: use `@(private)`",
				jc.decl.name,
				destroy,
			)
			jc.ok = false
		}
		return ""
	}
	return strings.concatenate({destroy, "(", x, json_takes_allocator(top) ? ", allocator)" : ")"})
}

// Whether a destroy takes the allocator after the value.
json_takes_allocator :: proc(top: ^Top_Decl) -> bool {
	lit := top.value.derived_expr.(^ast.Proc_Lit) or_return
	if lit.type.params == nil {
		return false
	}
	count := 0
	for field in lit.type.params.list {
		count += len(field.names)
	}
	return count > 1
}

// The proc that frees a list's item when a later one fails to read; "nil" for one that owns nothing,
// and for a string, which `read_list` frees itself.
json_item_destroy :: proc(jc: ^Json_Ctx, src: ^Source, type: ^ast.Expr, f: Json_Field) -> string {
	if json_is_value(type) {
		return api(jc.o, .Serde_Json, "value_destroy")
	}
	name, _, named := json_named(jc, src, type)
	if !named {
		ident, ok := type.derived_expr.(^ast.Ident)
		if json_owns(jc, src, type) && !(ok && ident.name == "string") {
			json_fail(
				jc,
				src,
				type,
				"a `%s` in a list needs a type with a name, whose destroy frees it",
				text_of(src, type),
			)
		}
		return "nil"
	}
	call := json_destroy_call(jc, name, "item")
	switch {
	case call == "":
		return "nil"
	case strings.has_suffix(call, ", allocator)"):
		return call[:strings.index_byte(call, '(')]
	}
	use_alias(jc.o, "runtime")
	return strings.concatenate({"proc(item: ^", text_of(src, type), ", _: runtime.Allocator) {", call, "}"})
}

// The expression that reads a `type` from `value`, with its error; "" for one without.
json_read_expr :: proc(jc: ^Json_Ctx, src: ^Source, type: ^ast.Expr, f: Json_Field) -> string {
	o := jc.o
	if payload, ok := json_maybe(type); ok {
		reader := json_reader(jc, src, payload, f)
		if reader == "" {
			return ""
		}
		return strings.concatenate({api(o, .Serde_Json, "read_maybe"), "(value, ", reader, ", allocator)"})
	}
	if elem, is_list := json_list(type); is_list {
		reader := json_reader(jc, src, elem, f)
		if reader == "" {
			return ""
		}
		destroy := json_item_destroy(jc, src, elem, f)
		_, is_dynamic := json_dynamic(type)
		return strings.concatenate(
			{
				api(o, .Serde_Json, is_dynamic ? "read_list" : "read_slice"),
				"(value, ",
				reader,
				", ",
				destroy,
				", allocator)",
			},
		)
	}
	if pointer, is_pointer := type.derived_expr.(^ast.Pointer_Type); is_pointer {
		reader := json_reader(jc, src, pointer.elem, f)
		if reader == "" {
			return ""
		}
		return strings.concatenate({api(o, .Serde_Json, "read_box"), "(value, ", reader, ", allocator)"})
	}
	if f.with == "" {
		if snake, is_enum := json_enum(jc, src, type); is_enum {
			return strings.concatenate({api(o, .Serde_Json, "read_enum"), "(value, &", json_names_of(snake), ")"})
		}
		if ident, is_ident := type.derived_expr.(^ast.Ident); is_ident && ident.name != "string" {
			if scalar, ok := json_scalar(ident.name); ok {
				return strings.concatenate({api(o, .Serde_Json, scalar.read), "(value)"})
			}
		}
	}
	if f.with != "" {
		return strings.concatenate({json_with(jc, f, "_from_json"), "(value, allocator)"})
	}
	array, is_array := type.derived_expr.(^ast.Array_Type)
	if !is_array {
		reader := json_named_reader(jc, src, type, f)
		return reader == "" ? "" : strings.concatenate({reader, "(value, allocator)"})
	}
	n := strings.trim_space(text_of(src, array.len))
	if n == "2" && text_of(src, array.elem) == "f64" {
		return strings.concatenate({api(o, .Serde_Json, "read_vector2f64"), "(value)"})
	}
	reader := json_reader(jc, src, array.elem, f)
	if reader == "" {
		return ""
	}
	return strings.concatenate(
		{api(o, .Serde_Json, "read_array"), "(value, \"an array of length ", n, "\", ", n, ", ", reader, ")"},
	)
}

// Reads `value` into `lv`, its error into `r.err`.
json_read_value :: proc(jc: ^Json_Ctx, src: ^Source, lv: string, type: ^ast.Expr, f: Json_Field, indent: int) {
	o := jc.o
	if expr := json_read_expr(jc, src, type, f); expr != "" {
		ln(o, indent, lv, ", r.err = ", expr)
		return
	}
	json_fail(jc, src, type, "no JSON for `%s`: use `json:\",with=<prefix>\"`", text_of(src, type))
}

// Writes the value `lv` of `type`. `f.with` writes a list's items or a `Maybe`'s value, else the value.
json_write_value :: proc(
	jc: ^Json_Ctx,
	src: ^Source,
	lv: string,
	type: ^ast.Expr,
	f: Json_Field,
	depth: int,
	indent: int,
) {
	o := jc.o
	number := depth == 0 ? "" : itoa(depth)
	if payload, ok := json_maybe(type); ok {
		value := strings.concatenate({"value", number})
		ln(o, indent, "if ", value, ", ok", number, " := &", lv, ".?; ok", number, " {")
		json_write_single(jc, src, strings.concatenate({value, "^"}), payload, f, depth, indent + 1)
		ln(o, indent, "} else {")
		ln(o, indent + 1, api(o, .Serde_Json, "serializer_null"), "(s)")
		ln(o, indent, "}")
		return
	}
	elem, is_list := json_list(type)
	if array, is_array := type.derived_expr.(^ast.Array_Type); is_array && array.len != nil {
		elem, is_list = array.elem, true
	}
	if is_list {
		item := strings.concatenate({"item", number})
		ln(o, indent, api(o, .Serde_Json, "serializer_begin_array"), "(s)")
		ln(o, indent, "for &", item, " in ", lv, " {")
		ln(o, indent + 1, api(o, .Serde_Json, "serializer_element"), "(s)")
		json_write_single(jc, src, item, elem, f, depth, indent + 1)
		ln(o, indent, "}")
		ln(o, indent, api(o, .Serde_Json, "serializer_end_array"), "(s)")
		return
	}
	json_write_single(jc, src, lv, type, f, depth, indent)
}

json_write_single :: proc(
	jc: ^Json_Ctx,
	src: ^Source,
	lv: string,
	type: ^ast.Expr,
	f: Json_Field,
	depth: int,
	indent: int,
) {
	o := jc.o
	if f.with != "" {
		ln(o, indent, json_with(jc, f, "_to_json"), "(", address_of(lv), ", s)")
		return
	}
	if json_is_value(type) {
		ln(o, indent, api(o, .Serde_Json, "serializer_value"), "(s, ", lv, ")")
		return
	}
	if ident, is_ident := type.derived_expr.(^ast.Ident); is_ident {
		if scalar, ok := json_scalar(ident.name); ok {
			value := scalar.write_cast == "" ? lv : strings.concatenate({scalar.write_cast, "(", lv, ")"})
			ln(o, indent, api(o, .Serde_Json, scalar.write), "(s, ", value, ")")
			return
		}
	}
	if snake, ok := json_enum(jc, src, type); ok {
		ln(o, indent, api(o, .Serde_Json, "serializer_str"), "(s, ", json_names_of(snake), "[", lv, "])")
		return
	}
	if name, _, ok := json_named(jc, src, type); ok {
		ln(o, indent, odin_snake(name), "_to_json(", address_of(lv), ", s)")
		return
	}
	if pointer, is_pointer := type.derived_expr.(^ast.Pointer_Type); is_pointer {
		json_write_single(jc, src, strings.concatenate({lv, "^"}), pointer.elem, f, depth, indent)
		return
	}
	_, is_maybe := json_maybe(type)
	_, is_dynamic := json_dynamic(type)
	_, is_array := type.derived_expr.(^ast.Array_Type)
	if is_maybe || is_dynamic || is_array {
		json_write_value(jc, src, lv, type, f, depth + 1, indent)
		return
	}
	json_fail(jc, src, type, "no JSON for `%s`: use `json:\",with=<prefix>\"`", text_of(src, type))
}

// The members of an open object for the fields of `self`, a struct's name with its dot.
json_write_members :: proc(jc: ^Json_Ctx, src: ^Source, self: string, fields: []Json_Field, indent: int) {
	o := jc.o
	for f in fields {
		if f.allocator {
			continue
		}
		type := f.field.type
		lv := strings.concatenate({self, f.name})
		if f.flatten {
			name, _, ok := json_named(jc, src, type)
			if !ok {
				json_fail(jc, src, type, "only a tagged union of this package is flattened")
				continue
			}
			ln(o, indent, odin_snake(name), "_members_to_json(&", lv, ", s)")
			continue
		}
		at := indent
		payload, is_maybe := json_maybe(type)
		if f.omitempty {
			ident, is_ident := type.derived_expr.(^ast.Ident)
			_, is_list := json_list(type)
			switch {
			case is_maybe:
				ln(o, at, "if value, ok := &", lv, ".?; ok {")
			case is_ident && ident.name == "bool":
				ln(o, at, "if ", lv, " {")
			case is_list, is_ident && ident.name == "string":
				ln(o, at, "if len(", lv, ") > 0 {")
			case:
				json_fail(jc, src, type, "`omitempty` is for a `Maybe`, a bool, a string or a list")
				continue
			}
			at += 1
		}
		ln(o, at, api(o, .Serde_Json, "serializer_key"), "(s, \"", f.key, "\")")
		if f.omitempty && is_maybe {
			json_write_single(jc, src, "value^", payload, f, 0, at)
		} else {
			json_write_value(jc, src, lv, type, f, 0, at)
		}
		if f.omitempty {
			ln(o, indent, "}")
		}
	}
}

json_attr :: proc(jc: ^Json_Ctx) {
	if !jc.decl.source.is_test {
		ln(jc.o, 0, "@(private)")
	}
}

json_write_header :: proc(jc: ^Json_Ctx, snake, suffix, type: string) {
	name := strings.concatenate({snake, suffix})
	start_decl(jc.o, name)
	json_attr(jc)
	ln(jc.o, 0, name, " :: proc(self: ^", type, ", s: ^", api(jc.o, .Serde_Json, "Serializer"), ") {")
}

// `destroy` frees what the result owns; "" when it says nothing of its own.
json_read_header :: proc(jc: ^Json_Ctx, snake, type: string, owns: bool, destroy: string) {
	o := jc.o
	name := strings.concatenate({snake, "_from_json"})
	start_decl(o, name)
	if owns {
		if destroy != "" {
			ln(o, 0, "// Returns memory from `allocator`; free it with `", destroy, "`.")
		} else {
			ln(o, 0, "// Returns memory from `allocator`.")
		}
	}
	json_attr(jc)
	ln(o, 0, name, " :: proc(")
	ln(o, 1, "source: ", api(o, .Serde_Json, "Source"), ",")
	ln(o, 1, "allocator := context.allocator,")
	ln(o, 0, ") -> (")
	ln(o, 1, "result: ", type, ",")
	ln(o, 1, "err: ", api(o, .Serde_Json, "Error"), ",")
	ln(o, 0, ") {")
}

// Whether a value of `type` owns memory once it is read.
json_owns :: proc(jc: ^Json_Ctx, src: ^Source, type: ^ast.Expr, depth := 0) -> bool {
	#partial switch t in type.derived_expr {
	case ^ast.Ident:
		if slice.contains(PRIMITIVES, t.name) {
			return t.name == "string"
		}
		top, found := visible_decl(jc.o.pkg, t.name, src)
		if !found || top.value == nil || depth > 16 {
			return true
		}
		return json_owns(jc, top.source, top.value, depth + 1)
	case ^ast.Call_Expr:
		payload, ok := json_maybe(type)
		return !ok || json_owns(jc, src, payload, depth)
	case ^ast.Array_Type:
		return t.len == nil || json_owns(jc, src, t.elem, depth)
	case ^ast.Distinct_Type:
		return json_owns(jc, src, t.type, depth)
	case ^ast.Enum_Type:
		return false
	case ^ast.Struct_Type:
		for field in t.fields.list {
			if json_owns(jc, src, field.type, depth + 1) {
				return true
			}
		}
		return false
	case ^ast.Union_Type:
		for variant in t.variants {
			if json_owns(jc, src, variant, depth + 1) {
				return true
			}
		}
		return false
	}
	return true
}

// The body that reads a struct, or a union's variant that is one. `destroy` is the call that frees
// `result` after an error, and "" when that needs none.
json_read_struct :: proc(jc: ^Json_Ctx, src: ^Source, expecting: string, fields: []Json_Field, destroy: string) {
	o := jc.o
	flat: Maybe(Json_Field)
	in_json := 0
	for f in fields {
		in_json += f.allocator || f.flatten ? 0 : 1
		if f.flatten {
			flat = f
		}
	}
	if in_json == 0 {
		json_fail(jc, src, jc.decl.value, "`%s` has no field to read", expecting)
		return
	}
	if _, is_flat := flat.?; is_flat {
		ln(o, 1, "rest := ", api(o, .Serde_Json, "object_make"), "(context.temp_allocator)")
	}
	ln(o, 1, "r := ", api(o, .Serde_Json, "struct_reader_begin"), "(")
	ln(o, 2, "source,")
	ln(o, 2, "\"", expecting, "\",")
	ln(o, 2, "{")
	for f in fields {
		if f.allocator || f.flatten {
			continue
		}
		_, is_maybe := json_maybe(f.field.type)
		kind := f.optional ? ".Optional" : is_maybe ? ".Nullable" : ".Required"
		ln(o, 3, "{\"", f.key, "\", ", kind, "},")
	}
	ln(o, 2, "},")
	if _, is_flat := flat.?; is_flat {
		ln(o, 2, "rest = &rest,")
	}
	if jc.decl.json_deny_unknown {
		ln(o, 2, "deny_unknown = true,")
	}
	ln(o, 1, ") or_return")
	for f in fields {
		type := f.field.type
		elem, ok := json_dynamic(type)
		switch {
		case f.allocator:
			ln(o, 1, "result.", f.name, " = allocator")
		case f.default != "":
			use_aliases_in(o, src, f.default)
			ln(o, 1, "result.", f.name, " = ", f.default)
		case f.optional && ok:
			// The list that is left out has the allocator that it would have had.
			use_aliases_in(o, src, text_of(src, elem))
			ln(o, 1, "result.", f.name, " = make(", text_of(src, type), ", allocator)")
		}
	}
	ln(o, 1, "for field, value in ", api(o, .Serde_Json, "struct_reader_next"), "(&r) {")
	ln(o, 2, "switch field {")
	for f in fields {
		if f.allocator || f.flatten {
			continue
		}
		ln(o, 2, "case \"", f.key, "\":")
		json_read_value(jc, src, strings.concatenate({"result.", f.name}), f.field.type, f, 3)
	}
	ln(o, 2, "}")
	ln(o, 1, "}")
	if f, ok := flat.?; ok {
		reader := json_reader(jc, src, f.field.type, f)
		ln(o, 1, "if r.err == nil {")
		ln(o, 2, "result.", f.name, ", r.err = ", reader, "(", api(o, .Serde_Json, "Content"), "(rest), allocator)")
		ln(o, 1, "}")
	}
	json_read_end(jc, "struct_reader_end", destroy)
}

json_read_end :: proc(jc: ^Json_Ctx, end, destroy: string) {
	o := jc.o
	if destroy == "" {
		ln(o, 1, api(o, .Serde_Json, end), "(&r) or_return")
	} else {
		ln(o, 1, "if err = ", api(o, .Serde_Json, end), "(&r); err != nil {")
		ln(o, 2, destroy)
		ln(o, 2, "return {}, err")
		ln(o, 1, "}")
	}
	ln(o, 1, "return result, nil")
	ln(o, 0, "}")
}

// The name that a `// json:"name"` line comment on `line` gives.
json_comment_on :: proc(src: ^Source, line: int) -> (name: string, found: bool) {
	comment := line_comment_on(src, line)
	at := strings.index(comment, "json:\"")
	if at < 0 {
		return
	}
	rest := comment[at + len("json:\""):]
	end := strings.index_byte(rest, '"')
	if end <= 0 {
		return
	}
	return rest[:end], true
}

// The table of an enum's or union's names, whose type may end in `_Json` already.
json_names_of :: proc(snake: string) -> string {
	return strings.concatenate({snake, strings.has_suffix(snake, "_json") ? "_names" : "_json_names"})
}

json_names_table :: proc(jc: ^Json_Ctx, snake: string) {
	start_decl(jc.o, json_names_of(snake))
	ln(jc.o, 0, jc.decl.source.is_test ? "@(rodata)" : "@(private, rodata)")
}

emit_json :: proc(o: ^Out, decl: ^Type_Decl) {
	jc := Json_Ctx {
		o    = o,
		decl = decl,
		ok   = true,
	}
	src := decl.source
	snake := odin_snake(decl.name)
	if _, is_union := decl.value.derived_expr.(^ast.Union_Type); decl.json_tag != "" && !is_union {
		error_at(o.pkg, src.path, decl.marker_pos, "`Json(tag = <name>)` is for a union")
		return
	}
	#partial switch t in decl.value.derived_expr {
	case ^ast.Struct_Type:
		if t.poly_params != nil {
			error_at(o.pkg, src.path, decl.marker_pos, "`derive(Json)` of a polymorphic struct")
			return
		}
		fields := json_fields(&jc, src, t)
		json_write_header(&jc, snake, "_to_json", decl.name)
		ln(o, 1, api(o, .Serde_Json, "serializer_begin_object"), "(s)")
		json_write_members(&jc, src, "self.", fields, 1)
		ln(o, 1, api(o, .Serde_Json, "serializer_end_object"), "(s)")
		ln(o, 0, "}")
		owns := json_owns(&jc, src, decl.value)
		destroy := json_destroy_call(&jc, decl.name, "&result")
		json_read_header(&jc, snake, decl.name, owns, json_proc_of(destroy))
		expecting := strings.concatenate({"struct ", debug_name(decl.name)})
		json_read_struct(&jc, src, expecting, fields, destroy)
	case ^ast.Enum_Type:
		emit_json_enum(&jc, t, snake)
	case ^ast.Union_Type:
		emit_json_union(&jc, t, snake)
	case:
		error_at(o.pkg, src.path, decl.marker_pos, "`derive(Json)` is for a struct, an enum or a union")
	}
}

// The name of the proc that `call` calls.
json_proc_of :: proc(call: string) -> string {
	open := strings.index_byte(call, '(')
	return open < 0 ? "" : call[:open]
}

emit_json_enum :: proc(jc: ^Json_Ctx, t: ^ast.Enum_Type, snake: string) {
	o := jc.o
	src := jc.decl.source
	members, explicit := enum_members(t)
	if explicit || len(members) == 0 {
		error_at(
			o.pkg,
			src.path,
			jc.decl.marker_pos,
			"`derive(Json)` of an enum without members, or whose members have values",
		)
		return
	}
	width := 0
	for m in members {
		width = max(width, len(m.name))
	}
	json_names_table(jc, snake)
	ln(o, 0, json_names_of(snake), " := [", jc.decl.name, "]string {")
	for m in members {
		name, given := json_comment_on(src, m.pos.line)
		if !given {
			name = odin_snake(m.name)
		}
		ln(o, 1, ".", m.name, strings.repeat(" ", width - len(m.name)), " = \"", name, "\",")
	}
	ln(o, 0, "}")
	json_write_header(jc, snake, "_to_json", jc.decl.name)
	ln(o, 1, api(o, .Serde_Json, "serializer_str"), "(s, ", json_names_of(snake), "[self^])")
	ln(o, 0, "}")
	json_read_header(jc, snake, jc.decl.name, false, "")
	ln(o, 1, "return ", api(o, .Serde_Json, "read_enum"), "(source, &", json_names_of(snake), ")")
	ln(o, 0, "}")
}

json_variants :: proc(jc: ^Json_Ctx, t: ^ast.Union_Type) -> []Json_Variant {
	o := jc.o
	src := jc.decl.source
	prefix := strings.concatenate({jc.decl.name, "_"})
	variants := make([]Json_Variant, len(t.variants))
	for v, i in t.variants {
		variant := &variants[i]
		variant^ = {
			kind      = .Payload,
			type_text = text_of(src, v),
			type      = v,
			source    = src,
		}
		use_aliases_in(o, src, variant.type_text)
		given: bool
		variant.key, given = json_comment_on(src, v.pos.line)
		ident, ok := v.derived_expr.(^ast.Ident)
		if !ok || !strings.has_prefix(ident.name, prefix) {
			if !given {
				json_fail(jc, src, v, "name this variant with a line comment, `// json:\"name\"`")
			}
			continue
		}
		if !given {
			variant.key = odin_snake(ident.name[len(prefix):])
		}
		top, found := visible_decl(o.pkg, ident.name, src)
		if !found || top.value == nil {
			continue
		}
		#partial switch vt in top.value.derived_expr {
		case ^ast.Struct_Type:
			variant.source = top.source
			variant.fields = json_fields(jc, top.source, vt)
			variant.kind = len(vt.fields.list) == 0 ? .Unit : .Struct
		case ^ast.Distinct_Type:
			variant.kind = .Distinct
			variant.source = top.source
			variant.type = vt.type
		}
	}
	return variants
}

emit_json_union :: proc(jc: ^Json_Ctx, t: ^ast.Union_Type, snake: string) {
	o := jc.o
	decl := jc.decl
	src := decl.source
	tagged := decl.json_tag != ""
	if t.kind != .no_nil || t.poly_params != nil {
		error_at(o.pkg, src.path, decl.marker_pos, "a `derive(Json)` union is `#no_nil`, and not polymorphic")
		return
	}
	variants := json_variants(jc, t)
	if !jc.ok {
		return
	}
	names := json_names_of(snake)
	json_names_table(jc, snake)
	quoted: [dynamic]string
	reads_payload := false
	for v in variants {
		append(&quoted, strings.concatenate({"\"", v.key, "\""}))
		reads_payload ||= v.kind != .Unit
		if tagged && v.kind != .Struct {
			error_at(o.pkg, src.path, decl.marker_pos, "every variant of a tagged union is a struct with fields")
			return
		}
	}
	ln(o, 0, names, " := [?]string{", strings.join(quoted[:], ", "), "}")

	json_write_header(jc, snake, "_to_json", decl.name)
	if tagged {
		ln(o, 1, api(o, .Serde_Json, "serializer_begin_object"), "(s)")
		ln(o, 1, snake, "_members_to_json(self, s)")
		ln(o, 1, api(o, .Serde_Json, "serializer_end_object"), "(s)")
		ln(o, 0, "}")
		json_write_header(jc, snake, "_members_to_json", decl.name)
		ln(o, 1, api(o, .Serde_Json, "serializer_key"), "(s, \"", decl.json_tag, "\")")
	}
	ln(o, 1, reads_payload ? "switch &v in self {" : "switch _ in self {")
	for v in variants {
		ln(o, 1, "case ", v.type_text, ":")
		if tagged || v.kind == .Unit {
			ln(o, 2, api(o, .Serde_Json, "serializer_str"), "(s, \"", v.key, "\")")
			if tagged {
				json_write_members(jc, v.source, "v.", v.fields, 2)
			}
			continue
		}
		ln(o, 2, api(o, .Serde_Json, "serializer_begin_object"), "(s)")
		ln(o, 2, api(o, .Serde_Json, "serializer_key"), "(s, \"", v.key, "\")")
		#partial switch v.kind {
		case .Struct:
			ln(o, 2, api(o, .Serde_Json, "serializer_begin_object"), "(s)")
			json_write_members(jc, v.source, "v.", v.fields, 2)
			ln(o, 2, api(o, .Serde_Json, "serializer_end_object"), "(s)")
		case .Distinct:
			base := strings.concatenate({"(^", text_of(v.source, v.type), ")(&v)^"})
			json_write_value(jc, v.source, base, v.type, {}, 0, 2)
		case .Payload:
			json_write_value(jc, v.source, "v", v.type, {}, 0, 2)
		}
		ln(o, 2, api(o, .Serde_Json, "serializer_end_object"), "(s)")
	}
	ln(o, 1, "}")
	ln(o, 0, "}")

	owns := json_owns(jc, src, decl.value)
	destroy := json_destroy_call(jc, decl.name, "&result")
	json_read_header(jc, snake, decl.name, owns, json_proc_of(destroy))
	if tagged {
		ln(o, 1, "index, content := ", api(o, .Serde_Json, "read_tagged"), "(")
		ln(o, 2, "source,")
		ln(o, 2, "\"", decl.json_tag, "\",")
		ln(o, 2, "\"internally tagged enum ", debug_name(decl.name), "\",")
		ln(o, 2, names, "[:],")
		ln(o, 1, ") or_return")
		ln(o, 1, "switch index {")
		for v, i in variants {
			ln(o, 1, "case ", itoa(i), ": // ", v.key)
			ln(o, 2, "result = ", odin_snake(v.type_text), "_from_json(content, allocator) or_return")
		}
		ln(o, 1, "}")
		ln(o, 1, "return result, nil")
		ln(o, 0, "}")
	} else {
		ln(o, 1, "r := ", api(o, .Serde_Json, "variant_reader_begin"), "(source, ", names, "[:]) or_return")
		ln(o, 1, "switch r.index {")
		for v, i in variants {
			ln(o, 1, "case ", itoa(i), ": // ", v.key)
			if v.kind == .Unit {
				ln(o, 2, api(o, .Serde_Json, "variant_reader_unit"), "(&r)")
				ln(o, 2, "result = ", v.type_text, "{}")
				continue
			}
			what := v.kind == .Struct ? "struct variant" : "newtype variant"
			ln(o, 2, "if value, ok := ", api(o, .Serde_Json, "variant_reader_value"), "(&r, \"", what, "\"); ok {")
			#partial switch v.kind {
			case .Struct:
				ln(o, 3, "result, r.err = ", odin_snake(v.type_text), "_from_json(value, allocator)")
			case .Distinct:
				use_aliases_in(o, v.source, text_of(v.source, v.type))
				ln(o, 3, "payload: ", text_of(v.source, v.type))
				json_read_value(jc, v.source, "payload", v.type, {}, 3)
				ln(o, 3, "result = ", v.type_text, "(payload)")
			case .Payload:
				json_read_value(jc, v.source, "result", v.type, {}, 3)
			}
			ln(o, 2, "}")
		}
		ln(o, 1, "}")
		json_read_end(jc, "variant_reader_end", owns ? destroy : "")
	}

	for v in variants {
		if v.kind != .Struct {
			continue
		}
		variant_owns := json_owns(jc, v.source, v.type)
		undo := json_destroy_call(jc, v.type_text, "&result")
		if undo == "" && variant_owns && destroy != "" {
			// The union's destroy frees its variant.
			undo, _ = strings.replace(destroy, "&result", "&failed", 1)
			undo = strings.concatenate({"failed := ", decl.name, "(result)\n\t\t", undo})
		}
		json_read_header(jc, odin_snake(v.type_text), v.type_text, variant_owns, "")
		expecting := strings.concatenate(
			{"struct variant ", debug_name(decl.name), "::", debug_name(v.type_text[len(decl.name) + 1:])},
		)
		json_read_struct(jc, v.source, expecting, v.fields, undo)
	}
}

// The declarations that `derive(Json)` writes for a type.
json_procs :: proc(decl: ^Type_Decl, names: ^[dynamic]string) {
	snake := odin_snake(decl.name)
	append(names, strings.concatenate({snake, "_to_json"}), strings.concatenate({snake, "_from_json"}))
	#partial switch t in decl.value.derived_expr {
	case ^ast.Enum_Type:
		append(names, json_names_of(snake))
	case ^ast.Union_Type:
		append(names, json_names_of(snake))
		if decl.json_tag != "" {
			append(names, strings.concatenate({snake, "_members_to_json"}))
		}
	}
}
