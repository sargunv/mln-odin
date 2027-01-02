package mln_tools_derive_gen

// What `derive(PropertySet)` writes: the procs of a set of paint or layout
// properties, through the stages of their values, and the table of the
// properties.

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:slice"
import "core:strings"

Field_Type :: enum {
	Of,
	Map_Of,
	Unevaluated,
	Color_Ramp,
	Derived,
}

Kind :: enum {
	Constant,
	Data_Driven,
	Integer_Zoom,
	Cross_Faded,
	Cross_Faded_Data_Driven,
	Cross_Faded_Or_Data_Driven,
	Color_Ramp,
}

@(private)
kind_names := [Kind]string {
	.Constant                   = "constant",
	.Data_Driven                = "data_driven",
	.Integer_Zoom               = "integer_zoom",
	.Cross_Faded                = "cross_faded",
	.Cross_Faded_Data_Driven    = "cross_faded_data_driven",
	.Cross_Faded_Or_Data_Driven = "cross_faded_or_data_driven",
	.Color_Ramp                 = "color_ramp",
}

// The `Evaluation` constant that evaluates a property of a kind.
@(private)
evaluations := [Kind]string {
	.Constant                   = ".Plain",
	.Data_Driven                = ".Plain",
	.Color_Ramp                 = ".Plain",
	.Integer_Zoom               = ".Integer_Zoom",
	.Cross_Faded                = ".Cross_Faded",
	.Cross_Faded_Data_Driven    = ".Cross_Faded_Per_Feature",
	.Cross_Faded_Or_Data_Driven = ".Cross_Faded_Or_Per_Feature",
}

TABLE_FLAGS :: []string{"tokens", "overridable", "elevation"}

kind_data_driven :: proc(k: Kind) -> bool {
	#partial switch k {
	case .Data_Driven, .Integer_Zoom, .Cross_Faded_Data_Driven, .Cross_Faded_Or_Data_Driven:
		return true
	}
	return false
}

Property :: struct {
	field:        string,
	node:         ^ast.Field,
	name_pos:     tokenizer.Pos,
	name:         string, // style-spec name
	kind:         Kind,
	default:      string,
	field_type:   Field_Type,
	value_type:   string,
	source:       string, // derived_from
	flags:        [dynamic]string,
	interpolated: Maybe(bool),
}

Property_Set :: struct {
	decl:       ^Type_Decl,
	scope:      Scope,
	stage:      string,
	properties: [dynamic]Property,
}

set_error :: proc(pkg: ^Package, decl: ^Type_Decl, pos: tokenizer.Pos, format: string, args: ..any) {
	error_at(pkg, decl.source.path, pos, format, ..args)
}

// Reads and checks a property set; the first error ends it.
parse_property_set :: proc(pkg: ^Package, decl: ^Type_Decl) -> (set: Property_Set, ok: bool) {
	set.decl = decl
	// read_scope reported a set without one.
	set.scope = decl.scope.? or_return
	st, is_struct := decl.value.derived_expr.(^ast.Struct_Type)
	if !is_struct {
		set_error(pkg, decl, decl.pos, "a property set is a struct")
		return
	}
	stage_parameter(pkg, &set, st) or_return
	for field in st.fields.list {
		for name in field.names {
			ident := name.derived_expr.(^ast.Ident) or_continue
			append(&set.properties, read_property(pkg, &set, field, ident) or_return)
		}
	}
	if len(set.properties) == 0 {
		set_error(pkg, decl, decl.pos, "a property set has at least one property")
		return
	}
	check_sources(pkg, &set) or_return
	data_driven := 0
	for p in set.properties {
		if kind_data_driven(p.kind) {
			data_driven += 1
			if data_driven == 65 {
				set_error(pkg, decl, p.name_pos, "a property set has at most 64 data-driven properties")
				return
			}
		}
	}
	styled := 0
	for p, i in set.properties {
		if p.source != "" {
			continue
		}
		styled += 1
		if styled == 257 {
			set_error(pkg, decl, p.name_pos, "a property set has at most 256 properties")
			return
		}
		for other in set.properties[:i] {
			if other.source == "" && other.name == p.name {
				set_error(pkg, decl, p.name_pos, "a second property named `%s`", p.name)
				return
			}
		}
	}
	if set.scope == .Paint {
		for p in set.properties {
			if p.source != "" || !strings.has_suffix(p.name, "-transition") {
				continue
			}
			base := strings.trim_suffix(p.name, "-transition")
			for other in set.properties {
				if other.source == "" && other.name == base {
					set_error(pkg, decl, p.name_pos, "property `%s` collides with `%s`'s transition", p.name, base)
					return
				}
			}
		}
	}
	for &p in set.properties {
		if p.source != "" {
			continue
		}
		if _, given := p.interpolated.?; !given {
			value, found := lookup_interpolated(pkg, p.field_type == .Color_Ramp ? color_type(pkg) : p.value_type)
			if !found {
				set_error(
					pkg,
					decl,
					p.name_pos,
					"can't tell whether `%s` interpolates: no `// impl(ValueConverter)` proc `<t>_interpolated` of `%s` returns a constant here or in an imported package; give `interpolated=true` or `interpolated=false`",
					p.field,
					p.value_type,
				)
				return
			}
			p.interpolated = value
		}
	}
	return set, true
}

// The text naming style's Color from this package.
color_type :: proc(pkg: ^Package) -> string {
	alias := api_aliases[.Style]
	return pkg.clause == alias ? "Color" : strings.concatenate({alias, ".Color"})
}

// Whether values of a type interpolate, from the `_interpolated` procs marked
// `// impl(ValueConverter)` of this package or of the package a qualified name
// names; a bare name no local impl covers (a primitive, `[dynamic]f32`) also
// reads the imported packages' impls. An alias of the package is followed to
// its type (`Circle_Pitch_Scale_Type :: Translate_Anchor_Type`), `[N]T` reads
// T's, and a generic impl reads every type its key matches (`$T:
// typeid/[dynamic]$E`).
lookup_interpolated :: proc(pkg: ^Package, type_text: string, depth := 0) -> (value: bool, found: bool) {
	if depth > 16 {
		return
	}
	key, _ := strings.remove_all(type_text, " ")
	if dot := strings.index_byte(key, '.'); dot > 0 && is_identifier(key[:dot]) {
		imported := pkg.imported[key[:dot]] or_return
		return lookup_interpolated(imported, key[dot + 1:], depth + 1)
	}
	if value, found = pkg.interpolated[key]; found {
		return
	}
	if top, declared := pkg.decls[key]; declared && top.value != nil && is_alias(top.value) {
		return lookup_interpolated(pkg, text_of(top.source, top.value), depth + 1)
	}
	// `[N]T` reads T's.
	if strings.has_prefix(key, "[") {
		if close := strings.index_byte(key, ']'); close > 1 {
			if _, is_count := parse_int(key[1:close]); is_count {
				return lookup_interpolated(pkg, key[close + 1:], depth + 1)
			}
		}
	}
	if value, found = lookup_generic_interpolated(pkg, key); found {
		return
	}
	aliases, _ := slice.map_keys(pkg.imported)
	slice.sort(aliases)
	for alias in aliases {
		imported := pkg.imported[alias]
		if value, found = imported.interpolated[key]; found {
			return
		}
		if value, found = lookup_generic_interpolated(imported, key); found {
			return
		}
	}
	return
}

// The constant of the first generic impl (by key) whose key, one type parameter between a
// prefix and a suffix (`[dynamic]$E`), matches `key`.
lookup_generic_interpolated :: proc(pkg: ^Package, key: string) -> (value: bool, found: bool) {
	patterns: [dynamic]string
	for pattern in pkg.interpolated {
		if strings.count(pattern, "$") == 1 {
			append(&patterns, pattern)
		}
	}
	slice.sort(patterns[:])
	for pattern in patterns {
		dollar := strings.index_byte(pattern, '$')
		end := dollar + 1
		for end < len(pattern) && is_name_byte(pattern[end]) && pattern[end] != '.' {
			end += 1
		}
		prefix, suffix := pattern[:dollar], pattern[end:]
		if end > dollar + 1 &&
		   len(key) > len(prefix) + len(suffix) &&
		   strings.has_prefix(key, prefix) &&
		   strings.has_suffix(key, suffix) {
			return pkg.interpolated[pattern], true
		}
	}
	return
}

stage_parameter :: proc(pkg: ^Package, set: ^Property_Set, st: ^ast.Struct_Type) -> bool {
	decl := set.decl
	src := decl.source
	expected := set.scope == .Paint ? ".Transitionable" : ".Unevaluated"
	scope_name := set.scope == .Paint ? "paint" : "layout"
	message := "a property set has one parameter, the stage: `($S: Stage = .Transitionable)` for paint or `($S: Stage = .Unevaluated)` for layout"
	params := st.poly_params
	if params == nil || len(params.list) == 0 {
		set_error(pkg, decl, decl.pos, message)
		return false
	}
	count := 0
	for field in params.list {
		count += len(field.names)
	}
	param := params.list[0]
	if count != 1 || param.type == nil {
		set_error(pkg, decl, params.list[len(params.list) - 1].pos, message)
		return false
	}
	names := poly_names(params)
	if !strings.has_suffix(text_of(src, param.type), "Stage") {
		set_error(pkg, decl, param.pos, message)
		return false
	}
	set.stage = names[0]
	if param.default_value == nil {
		set_error(
			pkg,
			decl,
			param.pos,
			"a %s set's stage parameter needs a default: `($%s: Stage = %s)`",
			scope_name,
			set.stage,
			expected,
		)
		return false
	}
	if text_of(src, param.default_value) != expected {
		set_error(
			pkg,
			decl,
			param.default_value.pos,
			"a %s set's stage parameter defaults to `%s`",
			scope_name,
			expected,
		)
		return false
	}
	return true
}

// The last name of an identifier or selector, `pkg.Name` → `Name`.
last_name :: proc(expr: ^ast.Expr) -> string {
	#partial switch e in expr.derived_expr {
	case ^ast.Ident:
		return e.name
	case ^ast.Selector_Expr:
		return e.field.name
	}
	return ""
}

// What a field's type, `type_field_type(Of(T) | .., STAGE[S])`, holds.
property_field_type :: proc(
	pkg: ^Package,
	set: ^Property_Set,
	field: ^ast.Field,
) -> (
	ft: Field_Type,
	value_type: string,
	ok: bool,
) {
	src := set.decl.source
	call, is_call := field.type.derived_expr.(^ast.Call_Expr)
	if is_call && last_name(call.expr) == "type_field_type" && len(call.args) == 2 {
		index, is_index := call.args[1].derived_expr.(^ast.Index_Expr)
		stage_ok := is_index && last_name(index.expr) == "STAGE" && last_name(index.index) == set.stage
		table := call.args[0]
		if stage_ok {
			if inner, is_inner := table.derived_expr.(^ast.Call_Expr); is_inner && len(inner.args) == 1 {
				value_type = text_of(src, inner.args[0])
				switch last_name(inner.expr) {
				case "Of":
					return .Of, value_type, true
				case "Map_Of":
					return .Map_Of, value_type, true
				case "Unevaluated":
					return .Unevaluated, value_type, true
				case "Derived":
					return .Derived, value_type, true
				}
			} else if last_name(table) == "Color_Ramp" {
				return .Color_Ramp, color_type(pkg), true
			}
		}
	}
	s := set.stage
	set_error(
		pkg,
		set.decl,
		field.type.pos,
		"expected `type_field_type(Of(T), STAGE[%s])`, `Map_Of(T)`, `Unevaluated(T)`, `Color_Ramp` or `Derived(T)` in place of `Of(T)`",
		s,
	)
	return
}

read_property :: proc(
	pkg: ^Package,
	set: ^Property_Set,
	field: ^ast.Field,
	ident: ^ast.Ident,
) -> (
	p: Property,
	ok: bool,
) {
	decl := set.decl
	src := decl.source
	p.field = ident.name
	p.node = field
	p.name_pos = ident.pos
	tag_pos := field.tag.text != "" ? field.tag.pos : ident.pos
	tags := field_tags(pkg, src, field) or_return
	kind: Maybe(Kind)
	name: Maybe(string)
	table_attribute := false
	default_given := false
	for tag in tags {
		switch tag.key {
		case "default":
			if default_given {
				set_error(pkg, decl, tag_pos, "a second `default`")
				return
			}
			default_given = true
			p.default = tag.value
		case "property":
			for raw in strings.split(tag.value, ",", context.temp_allocator) {
				option := strings.trim_space(raw)
				if option == "" {
					continue
				}
				key, sep, value := strings.partition(option, "=")
				key = strings.trim_space(key)
				value = strings.trim_space(value)
				if key == "name" || key == "interpolated" || slice.contains(TABLE_FLAGS, key) {
					table_attribute = true
				}
				switch {
				case key == "name" && sep != "":
					if _, given := name.?; given {
						set_error(pkg, decl, tag_pos, "a second `name`")
						return
					}
					name = value
				case key == "interpolated" && sep != "":
					if _, given := p.interpolated.?; given {
						set_error(pkg, decl, tag_pos, "a second `interpolated`")
						return
					}
					if value != "true" && value != "false" {
						set_error(pkg, decl, tag_pos, "expected `interpolated=true` or `interpolated=false`")
						return
					}
					p.interpolated = value == "true"
				case key == "derived_from" && sep != "":
					if p.source != "" {
						set_error(pkg, decl, tag_pos, "a second `derived_from`")
						return
					}
					p.source = value
				case slice.contains(TABLE_FLAGS, key) && sep == "":
					if slice.contains(p.flags[:], key) {
						set_error(pkg, decl, tag_pos, "a second `%s`", key)
						return
					}
					append(&p.flags, key)
				case:
					found := false
					for kind_name, k in kind_names {
						if kind_name != key || sep != "" {
							continue
						}
						found = true
						if _, given := kind.?; given {
							set_error(pkg, decl, tag_pos, "a second kind")
							return
						}
						kind = k
					}
					if !found {
						set_error(
							pkg,
							decl,
							tag_pos,
							"unknown property option `%s`: expected `name=..`, `interpolated=..`, `derived_from=..`, `tokens`, `overridable`, `elevation` or a kind: `constant`, `data_driven`, `integer_zoom`, `cross_faded`, `cross_faded_data_driven`, `cross_faded_or_data_driven` or `color_ramp`",
							option,
						)
						return
					}
				}
			}
		}
	}
	if !default_given {
		set_error(pkg, decl, ident.pos, "a property needs a `default` tag")
		return
	}
	p.field_type, p.value_type = property_field_type(pkg, set, field) or_return
	ft := p.field_type
	given_kind, has_kind := kind.?
	switch {
	case ft == .Color_Ramp && (!has_kind || given_kind == .Color_Ramp):
		p.kind = .Color_Ramp
	case ft == .Color_Ramp:
		set_error(pkg, decl, tag_pos, "a `Color_Ramp` field is a `color_ramp` property")
		return
	case has_kind && given_kind == .Color_Ramp:
		set_error(pkg, decl, field.type.pos, "a `color_ramp` property is a `Color_Ramp` field")
		return
	case ft == .Unevaluated && has_kind && given_kind != .Constant:
		set_error(pkg, decl, tag_pos, "an `Unevaluated(T)` field is a `constant` property")
		return
	case:
		p.kind = has_kind ? given_kind : .Constant
	}
	switch {
	case ft == .Derived && p.source == "":
		set_error(pkg, decl, ident.pos, "a `Derived(T)` field needs `derived_from=..`")
		return
	case ft != .Derived && p.source != "":
		set_error(pkg, decl, tag_pos, "only a `Derived(T)` field is derived from another")
		return
	case ft == .Derived && table_attribute:
		set_error(
			pkg,
			decl,
			tag_pos,
			"a derived value isn't a style property: it has no `name`, `interpolated`, `tokens`, `overridable` or `elevation`",
		)
		return
	}
	switch {
	case set.scope == .Layout && ft == .Map_Of:
		set_error(pkg, decl, field.type.pos, "a layout set has no `Map_Of(T)` field")
		return
	case set.scope == .Layout && ft == .Color_Ramp:
		set_error(pkg, decl, field.type.pos, "a layout set has no `Color_Ramp` field")
		return
	case set.scope == .Layout && ft == .Derived:
		set_error(pkg, decl, field.type.pos, "a layout set has no `Derived(T)` field")
		return
	case set.scope == .Paint && ft == .Unevaluated:
		set_error(pkg, decl, field.type.pos, "a paint set has no `Unevaluated(T)` field")
		return
	}
	if given_name, has_name := name.?; has_name {
		p.name = given_name
	} else {
		p.name, _ = strings.replace_all(p.field, "_", "-")
	}
	return p, true
}

// Each `derived_from` names an `Of(T)` field of the set with the same value type.
check_sources :: proc(pkg: ^Package, set: ^Property_Set) -> bool {
	for p in set.properties {
		if p.source == "" {
			continue
		}
		pos := p.node.tag.pos
		found := false
		for other in set.properties {
			if other.field != p.source {
				continue
			}
			found = true
			if other.field_type != .Of {
				set_error(pkg, set.decl, pos, "a value is derived from an `Of(T)` field")
				return false
			}
			a, _ := strings.remove_all(other.value_type, " ")
			b, _ := strings.remove_all(p.value_type, " ")
			if a != b {
				set_error(
					pkg,
					set.decl,
					pos,
					"`%s` is a `%s` derived from `%s`, a `%s`: a derived value has its source's type",
					p.field,
					p.value_type,
					p.source,
					other.value_type,
				)
				return false
			}
		}
		if !found {
			set_error(pkg, set.decl, pos, "no field `%s` in this set", p.source)
			return false
		}
	}
	return true
}

// The names of the procs a set generates (for groups and for `has_proc`).
property_set_procs :: proc(set: ^Property_Set, snake: string) -> []string {
	names: [dynamic]string
	for p in set.properties {
		append(&names, default_name(p, snake))
	}
	common :=
		set.scope == .Paint ? []string{"transitioned", "untransitioned", "dependencies", "has_transition", "evaluate", "evaluate_with_previous", "collect_global_state_refs", "collect_host_function_refs", "constants_mask", "has_same_constants", "has_feature_transition", "same_for_layout", "table", "table_of", "field", "write", "read", "equal", "clone", "destroy"} : []string{"evaluate", "dependencies", "collect_global_state_refs", "collect_host_function_refs", "constants_mask", "table", "table_of", "field", "write", "read", "equal", "clone", "destroy"}
	for name in common {
		append(&names, strings.concatenate({snake, "_", name}))
	}
	return names[:]
}

// The group of each trait method a set implements: PaintSet / LayoutSet, Wire.
property_set_impls :: proc(decl: ^Type_Decl, snake: string, impls: ^[dynamic]Impl) {
	add :: proc(impls: ^[dynamic]Impl, group, name, key: string) {
		append(impls, Impl{group = group, name = name, type_key = key})
	}
	key := decl.name
	if decl.scope == .Paint {
		pairs := [][2]string {
			{"paint_set_table", "table_of"},
			{"paint_set_field", "field"},
			{"paint_set_untransitioned", "untransitioned"},
			{"paint_set_transitioned", "transitioned"},
			{"paint_set_evaluate_with_previous", "evaluate_with_previous"},
			{"paint_set_has_transition", "has_transition"},
			{"paint_set_dependencies", "dependencies"},
			{"paint_set_evaluated_dependencies", "dependencies"},
			{"paint_set_constants_mask", "constants_mask"},
			{"paint_set_has_same_constants", "has_same_constants"},
			{"paint_set_has_feature_transition", "has_feature_transition"},
			{"paint_set_same_for_layout", "same_for_layout"},
			{"paint_set_collect_evaluated_global_state_refs", "collect_global_state_refs"},
			{"paint_set_collect_evaluated_host_function_refs", "collect_host_function_refs"},
		}
		for pair in pairs {
			add(impls, pair[0], strings.concatenate({snake, "_", pair[1]}), key)
		}
	} else {
		pairs := [][2]string {
			{"layout_set_table", "table_of"},
			{"layout_set_field", "field"},
			{"layout_set_dependencies", "dependencies"},
			{"layout_set_collect_global_state_refs", "collect_global_state_refs"},
			{"layout_set_collect_host_function_refs", "collect_host_function_refs"},
		}
		for pair in pairs {
			add(impls, pair[0], strings.concatenate({snake, "_", pair[1]}), key)
		}
	}
	add(impls, "wire_write", strings.concatenate({snake, "_write"}), key)
	add(impls, "wire_read", strings.concatenate({snake, "_read"}), key)
}

// The style generic that holds a field at a stage, or "" where the stage holds
// nothing: the prefix of its procs.
holder :: proc(ft: Field_Type, stage: string) -> string {
	switch stage {
	case "Transitionable":
		#partial switch ft {
		case .Of, .Color_Ramp:
			return "transitionable_value"
		case .Map_Of:
			return "transitionable_map"
		}
	case "Transitioning":
		#partial switch ft {
		case .Of, .Color_Ramp, .Derived:
			return "transitioning_value"
		case .Map_Of:
			return "transitioning_map"
		}
	case "Possibly_Evaluated":
		#partial switch ft {
		case .Of, .Color_Ramp, .Derived:
			return "evaluated"
		case .Map_Of:
			return "evaluated_map"
		}
	case "Unevaluated":
		#partial switch ft {
		case .Of, .Unevaluated:
			return "property_value"
		}
	}
	return ""
}

// The StyleValue a field's value is: `property_value` or `color_ramp_property_value`.
style_value :: proc(ft: Field_Type) -> string {
	return ft == .Color_Ramp ? "color_ramp_property_value" : "property_value"
}

emit_property_set :: proc(o: ^Out, set: ^Property_Set) {
	decl := set.decl
	snake := odin_snake(decl.name)
	attr := private_attribute(decl.visibility, decl.source.is_test)
	use_aliases_in(o, decl.source, decl.name)
	for p in set.properties {
		name := default_name(p, snake)
		start_decl(o, name)
		ln(o, 0, "// The default of `", p.name, "`.")
		emit_attr(o, attr)
		use_aliases_in(o, decl.source, p.value_type)
		use_aliases_in(o, decl.source, p.default)
		if is_constant(p.default, p.value_type) {
			ln(o, 0, name, ": ", p.value_type, " : ", p.default)
			continue
		}
		ln(o, 0, name, " :: proc() -> ", p.value_type, " {")
		ln(o, 1, "return ", p.default)
		ln(o, 0, "}")
	}
	switch set.scope {
	case .Paint:
		emit_paint(o, set, snake, attr)
	case .Layout:
		emit_layout(o, set, snake, attr)
	}
}

// The declaration that a property's default is: `CIRCLE_PAINT_DEFAULT_CIRCLE_RADIUS`, a constant, or
// `text_layout_default_text_font`, a proc that makes the value.
default_name :: proc(p: Property, snake: string) -> string {
	name := strings.concatenate({snake, "_default_", p.field})
	return screaming(name) if is_constant(p.default, p.value_type) else name
}

// `p`'s default as an argument.
default_value :: proc(p: Property, snake: string) -> string {
	name := default_name(p, snake)
	return name if is_constant(p.default, p.value_type) else strings.concatenate({name, "()"})
}

// Whether `expression` is a constant of the type `type`: a literal, an enum's member, the
// name of a constant, or a literal of a struct or an array of these.
is_constant :: proc(expression: string, type: string) -> bool {
	if strings.contains(type, "[dynamic]") || strings.contains(type, "map[") {
		return false
	}
	text := strings.trim_space(expression)
	brace := strings.index_byte(text, '{')
	if brace >= 0 {
		if !strings.has_suffix(text, "}") || strings.contains_any(text[:brace], "(^") {
			return false
		}
		if strings.contains(text[:brace], "[]") || strings.contains(text[:brace], "[dynamic]") {
			return false
		}
		inside := text[brace + 1:len(text) - 1]
		if strings.contains_any(inside, "{}\"") {
			return false
		}
		for item in strings.split(inside, ",", context.temp_allocator) {
			value := item[strings.index_byte(item, '=') + 1:]
			if strings.trim_space(item) != "" && !is_constant(value, "") {
				return false
			}
		}
		return true
	}
	switch text {
	case "true", "false", "nil":
		return true
	case "":
		return false
	}
	if text[0] == '"' {
		return strings.index_byte(text[1:], '"') == len(text) - 2
	}
	if text[0] == '.' && len(text) > 1 && !(text[1] >= '0' && text[1] <= '9') {
		return is_identifier(text[1:])
	}
	if text[0] == '-' || text[0] == '.' || (text[0] >= '0' && text[0] <= '9') {
		return !strings.contains_any(text, "()")
	}
	// A constant's name, of this package or another.
	name := text[strings.last_index_byte(text, '.') + 1:]
	return is_identifier(name) && name == strings.to_upper(name, context.temp_allocator)
}

stage_type :: proc(set: ^Property_Set, stage: string) -> string {
	return strings.concatenate({set.decl.name, "(.", stage, ")"})
}

// `where S == .A || S == .B` over `stages`.
stage_where :: proc(stages: []string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "where ")
	for stage, i in stages {
		if i > 0 {
			strings.write_string(&b, " || ")
		}
		strings.write_string(&b, "S == .")
		strings.write_string(&b, stage)
	}
	return strings.to_string(b)
}

// A `when S == ..` chain over `stages`, calling `body` for each.
emit_stage_when :: proc(
	o: ^Out,
	set: ^Property_Set,
	stages: []string,
	body: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int),
) {
	if len(stages) == 1 {
		body(o, set, stages[0], 1)
		return
	}
	for stage, i in stages {
		switch {
		case i == 0:
			ln(o, 1, "when S == .", stage, " {")
		case i == len(stages) - 1:
			ln(o, 1, "} else {")
		case:
			ln(o, 1, "} else when S == .", stage, " {")
		}
		body(o, set, stage, 2)
	}
	ln(o, 1, "}")
}

// The properties a stage's methods cover: the styled ones at Transitionable, the evaluated
// ones of a layout set at Possibly_Evaluated, else all.
stage_properties :: proc(set: ^Property_Set, stage: string) -> []Property {
	out: [dynamic]Property
	for p in set.properties {
		if holder(p.field_type, stage) != "" {
			append(&out, p)
		}
	}
	return out[:]
}

PAINT_STAGES :: []string{"Transitionable", "Transitioning", "Possibly_Evaluated"}
PAINT_EVALUATED_STAGES :: []string{"Transitioning", "Possibly_Evaluated"}
PAINT_EQUAL_STAGES :: []string{"Transitionable", "Possibly_Evaluated"}
LAYOUT_STAGES :: []string{"Unevaluated", "Possibly_Evaluated"}

// The value of a field whose StyleValue methods a stage calls:
// `&self.f.value` (Transitioning), `&self.f` (Unevaluated).
style_value_arg :: proc(p: Property, stage: string) -> string {
	if stage == "Transitioning" {
		return strings.concatenate({"&self.", p.field, ".value"})
	}
	return strings.concatenate({"&self.", p.field})
}

emit_dependencies_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int) {
	for p in stage_properties(set, stage) {
		if p.field_type == .Map_Of {
			of_map := api(o, .Style, strings.concatenate({holder(p.field_type, stage), "_dependencies"}))
			ln(o, indent, "deps |= ", of_map, "(&self.", p.field, ")")
			continue
		}
		prefix := stage == "Possibly_Evaluated" ? "evaluated" : style_value(p.field_type)
		dependencies := api(o, .Style, strings.concatenate({prefix, "_dependencies"}))
		ln(o, indent, "deps |= ", dependencies, "(", style_value_arg(p, stage), ")")
	}
}

emit_refs_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int, what: string) {
	for p in stage_properties(set, stage) {
		if stage == "Possibly_Evaluated" || p.field_type == .Map_Of {
			collect := api(o, .Style, strings.concatenate({holder(p.field_type, stage), "_collect_", what}))
			ln(o, indent, collect, "(&self.", p.field, ", refs)")
			continue
		}
		refs := api(o, .Style, strings.concatenate({style_value(p.field_type), "_", what}))
		call := strings.concatenate({refs, "(", style_value_arg(p, stage), ")"})
		ln(o, indent, "if property_refs := ", call, "; property_refs != nil {")
		ln(
			o,
			indent + 1,
			api(o, .Style, "sorted_set_extend"),
			"(refs, ",
			api(o, .Style, "sorted_set_iter"),
			"(property_refs))",
		)
		ln(o, indent, "}")
	}
}

emit_global_refs_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int) {
	emit_refs_body(o, set, stage, indent, "global_state_refs")
}

emit_host_refs_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int) {
	emit_refs_body(o, set, stage, indent, "host_function_refs")
}

emit_clone_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int) {
	for p in stage_properties(set, stage) {
		h := holder(p.field_type, stage)
		ln(
			o,
			indent,
			"out.",
			p.field,
			" = ",
			api(o, .Style, strings.concatenate({h, "_clone"})),
			"(&self.",
			p.field,
			", allocator)",
		)
	}
}

emit_destroy_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int) {
	for p in stage_properties(set, stage) {
		h := holder(p.field_type, stage)
		ln(o, indent, api(o, .Style, strings.concatenate({h, "_destroy"})), "(&self.", p.field, ", allocator)")
	}
}

emit_equal_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int) {
	properties := stage_properties(set, stage)
	if len(properties) == 0 {
		ln(o, indent, "return true")
		return
	}
	for p, i in properties {
		call := strings.concatenate(
			{
				api(o, .Style, strings.concatenate({holder(p.field_type, stage), "_equal"})),
				"(&a.",
				p.field,
				", &b.",
				p.field,
				")",
			},
		)
		last := i == len(properties) - 1
		if i == 0 {
			ln(o, indent, "return ", call, last ? "" : " &&")
		} else {
			ln(o, indent + 1, call, last ? "" : " &&")
		}
	}
}

emit_write_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int) {
	for p in wire_properties(set, stage) {
		if h := holder(p.field_type, stage); h != "" {
			ln(o, indent, api(o, .Style, strings.concatenate({h, "_write"})), "(&self.", p.field, ", w)")
		}
	}
}

emit_read_body :: proc(o: ^Out, set: ^Property_Set, stage: string, indent: int) {
	for p in wire_properties(set, stage) {
		if h := holder(p.field_type, stage); h != "" {
			ln(
				o,
				indent,
				"value.",
				p.field,
				" = ",
				api(o, .Style, strings.concatenate({h, "_read"})),
				"(type_of(value.",
				p.field,
				"), r) or_break read",
			)
		}
	}
}

// The fields a stage's Wire writes: a paint set's styled ones at Transitionable, else all.
wire_properties :: proc(set: ^Property_Set, stage: string) -> []Property {
	out: [dynamic]Property
	for p in set.properties {
		if set.scope == .Paint && stage == "Transitionable" && p.source != "" {
			continue
		}
		append(&out, p)
	}
	return out[:]
}

emit_clone_destroy :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string, stages: []string) {
	start_decl(o, strings.concatenate({snake, "_equal"}))
	ln(o, 0, "// Whether the values are equal, field by field.")
	emit_attr(o, attr)
	// The stages whose values compare: a value in transition doesn't.
	equal := set.scope == .Paint ? PAINT_EQUAL_STAGES : LAYOUT_STAGES
	ln(o, 0, snake, "_equal :: proc(a, b: ^", set.decl.name, "($S)) -> bool ", stage_where(equal), " {")
	emit_stage_when(o, set, equal, emit_equal_body)
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_clone"}))
	ln(o, 0, "// A deep copy, in memory from `allocator`.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_clone :: proc(self: ^",
		set.decl.name,
		"($S), allocator := context.allocator) -> (out: ",
		set.decl.name,
		"(S)) ",
		stage_where(stages),
		" {",
	)
	emit_stage_when(o, set, stages, emit_clone_body)
	ln(o, 1, "return")
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_destroy"}))
	ln(o, 0, "// Frees what the values own, which came from `allocator`.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_destroy :: proc(self: ^",
		set.decl.name,
		"($S), allocator := context.allocator) ",
		stage_where(stages),
		" {",
	)
	emit_stage_when(o, set, stages, emit_destroy_body)
	ln(o, 0, "}")
}

emit_wire_stages :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string, first: string) {
	name := set.decl.name
	stages := []string{first, "Possibly_Evaluated"}
	start_decl(o, strings.concatenate({snake, "_write"}))
	ln(o, 0, "// Writes a set of the first stage or of `.Possibly_Evaluated`: the fields in order.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_write :: proc(self: ^",
		name,
		"($S), w: ^",
		api(o, .Wire, "Writer"),
		") ",
		stage_where(stages),
		" {",
	)
	emit_stage_when(o, set, stages, emit_write_body)
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_read"}))
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_read :: proc($T: typeid, r: ^",
		api(o, .Wire, "Reader"),
		") -> (value: T, ok: bool) where T == ",
		stage_type(set, first),
		" || T == ",
		stage_type(set, "Possibly_Evaluated"),
		" {",
	)
	// A failed read destroys what it read and returns the zero value, explicitly: a deferred
	// change to a named result doesn't reach the caller.
	ln(o, 1, "read: {")
	ln(o, 2, "when T == ", stage_type(set, first), " {")
	emit_read_body(o, set, first, 3)
	ln(o, 2, "} else {")
	emit_read_body(o, set, "Possibly_Evaluated", 3)
	ln(o, 2, "}")
	ln(o, 2, "return value, true")
	ln(o, 1, "}")
	ln(o, 1, snake, "_destroy(&value)")
	ln(o, 1, "return {}, false")
	ln(o, 0, "}")
}

emit_constants_mask :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string) {
	start_decl(o, strings.concatenate({snake, "_constants_mask"}))
	ln(o, 0, "// Bit i is set when the i-th data-driven property is the same for every feature.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_constants_mask :: proc(self: ^", stage_type(set, "Possibly_Evaluated"), ") -> (mask: u64) {")
	bit := 0
	for p in stage_properties(set, "Possibly_Evaluated") {
		if !kind_data_driven(p.kind) {
			continue
		}
		constant := api(o, .Style, strings.concatenate({holder(p.field_type, "Possibly_Evaluated"), "_is_constant"}))
		ln(o, 1, "mask |= u64(", constant, "(&self.", p.field, ")) << ", itoa(bit))
		bit += 1
	}
	ln(o, 1, "return")
	ln(o, 0, "}")
}

emit_has_same_constants :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string) {
	start_decl(o, strings.concatenate({snake, "_has_same_constants"}))
	ln(o, 0, "// Whether each property, and each entry of a keyed one, has a row per feature in both or neither.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_has_same_constants :: proc(a, b: ^", stage_type(set, "Possibly_Evaluated"), ") -> bool {")
	for p in set.properties {
		if p.field_type == .Map_Of {
			same := api(o, .Style, "evaluated_map_non_constant_keys_eq")
			ln(o, 1, "if !", same, "(&a.", p.field, ", &b.", p.field, ") {")
			ln(o, 2, "return false")
			ln(o, 1, "}")
		}
	}
	ln(o, 1, "return ", snake, "_constants_mask(a) == ", snake, "_constants_mask(b)")
	ln(o, 0, "}")
}

emit_has_feature_transition :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string) {
	start_decl(o, strings.concatenate({snake, "_has_feature_transition"}))
	ln(o, 0, "// Whether any value blends the features' values on its way to another.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_has_feature_transition :: proc(self: ^", stage_type(set, "Possibly_Evaluated"), ") -> bool {")
	for p in stage_properties(set, "Possibly_Evaluated") {
		if !kind_data_driven(p.kind) {
			continue
		}
		if p.field_type == .Map_Of {
			ln(o, 1, "if ", api(o, .Style, "evaluated_map_has_feature_transition"), "(&self.", p.field, ") {")
			ln(o, 2, "return true")
			ln(o, 1, "}")
			continue
		}
		progress := api(o, .Style, "evaluated_transition_progress")
		ln(o, 1, "if _, ok := ", progress, "(&self.", p.field, "); ok {")
		ln(o, 2, "return true")
		ln(o, 1, "}")
	}
	ln(o, 1, "return false")
	ln(o, 0, "}")
}

emit_same_for_layout :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string) {
	start_decl(o, strings.concatenate({snake, "_same_for_layout"}))
	ln(o, 0, "// Whether a tile laid out with `a` matches `b`, of the same layer style.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_same_for_layout :: proc(a, b: ^", stage_type(set, "Possibly_Evaluated"), ") -> bool {")
	for p in stage_properties(set, "Possibly_Evaluated") {
		if !kind_data_driven(p.kind) {
			continue
		}
		suffix := p.kind == .Cross_Faded_Data_Driven ? "_same_for_pattern_layout" : "_same_for_layout"
		same := api(o, .Style, strings.concatenate({holder(p.field_type, "Possibly_Evaluated"), suffix}))
		ln(o, 1, "if !", same, "(&a.", p.field, ", &b.", p.field, ") {")
		ln(o, 2, "return false")
		ln(o, 1, "}")
	}
	ln(o, 1, "return true")
	ln(o, 0, "}")
}

emit_methods :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string, stages, evaluated_stages: []string) {
	name := set.decl.name
	start_decl(o, strings.concatenate({snake, "_dependencies"}))
	ln(o, 0, "// The combined dependencies of the values.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_dependencies :: proc(self: ^",
		name,
		"($S)) -> (deps: ",
		api(o, .Style, "Dependencies"),
		") ",
		stage_where(stages),
		" {",
	)
	emit_stage_when(o, set, stages, emit_dependencies_body)
	ln(o, 1, "return")
	ln(o, 0, "}")
	refs := strings.concatenate({api(o, .Style, "Sorted_Set"), "(string)"})
	start_decl(o, strings.concatenate({snake, "_collect_global_state_refs"}))
	ln(o, 0, "// Adds the global-state keys that the values read to `refs`.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_collect_global_state_refs :: proc(self: ^",
		name,
		"($S), refs: ^",
		refs,
		") ",
		stage_where(evaluated_stages),
		" {",
	)
	emit_stage_when(o, set, evaluated_stages, emit_global_refs_body)
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_collect_host_function_refs"}))
	ln(o, 0, "// Adds the host functions that the values call to `refs`.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_collect_host_function_refs :: proc(self: ^",
		name,
		"($S), refs: ^",
		refs,
		") ",
		stage_where(evaluated_stages),
		" {",
	)
	emit_stage_when(o, set, evaluated_stages, emit_host_refs_body)
	ln(o, 0, "}")
	emit_constants_mask(o, set, snake, attr)
	if set.scope == .Paint {
		emit_has_same_constants(o, set, snake, attr)
		emit_has_feature_transition(o, set, snake, attr)
		emit_same_for_layout(o, set, snake, attr)
	}
}

emit_table :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string) {
	styled: [dynamic]Property
	for p in set.properties {
		if p.source == "" {
			append(&styled, p)
		}
	}
	by_name := make([]int, len(styled))
	for &slot, i in by_name {
		slot = i
	}
	// Stable, by name.
	for i in 1 ..< len(by_name) {
		for j := i; j > 0 && styled[by_name[j]].name < styled[by_name[j - 1]].name; j -= 1 {
			by_name[j], by_name[j - 1] = by_name[j - 1], by_name[j]
		}
	}
	first := set.scope == .Paint ? "Transitionable" : "Unevaluated"
	table := strings.concatenate({snake, "_table"})
	start_decl(o, table)
	ln(o, 0, "// The set's properties, by slot.")
	ln(o, 0, attr != "" ? "@(rodata, private)" : "@(rodata)")
	ln(o, 0, table, " := ", api(o, .Style, "Set_Table"), " {")
	ln(o, 1, "properties = {")
	scope := set.scope == .Paint ? ".Paint" : ".Layout"
	for p in styled {
		b := strings.builder_make()
		strings.write_string(&b, "{name = \"")
		strings.write_string(&b, p.name)
		strings.write_string(&b, "\", scope = ")
		strings.write_string(&b, scope)
		if kind_data_driven(p.kind) {
			strings.write_string(&b, ", data_driven = true")
		}
		if p.kind == .Cross_Faded_Data_Driven || p.kind == .Cross_Faded_Or_Data_Driven {
			strings.write_string(&b, ", cross_faded = true")
		}
		for flag in p.flags {
			strings.write_string(&b, ", ")
			strings.write_string(&b, flag)
			strings.write_string(&b, " = true")
		}
		if p.interpolated.? or_else false {
			strings.write_string(&b, ", interpolated = true")
		}
		strings.write_string(&b, "},")
		ln(o, 2, strings.to_string(b))
	}
	ln(o, 1, "},")
	slots := strings.builder_make()
	for slot, i in by_name {
		if i > 0 {
			strings.write_string(&slots, ", ")
		}
		strings.write_string(&slots, itoa(slot))
	}
	ln(o, 1, "by_name = {", strings.to_string(slots), "},")
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_table_of"}))
	ln(o, 0, "// The table of the set `T`, for code generic over it.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_table_of :: proc($T: typeid) -> ^",
		api(o, .Style, "Set_Table"),
		" where T == ",
		stage_type(set, first),
		" {",
	)
	ln(o, 1, "return &", table)
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_field"}))
	paint := set.scope == .Paint
	what := paint ? "field and transition options" : "field"
	ln(o, 0, "// The ", what, " of the property in `slot` of the table. Borrowed.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_field :: proc(self: ^",
		stage_type(set, first),
		", slot: int) -> (field: ",
		api(o, .Style, "Style_Value_Field"),
		paint ? strings.concatenate({", transition: ^", api(o, .Style, "Property_Transition")}) : "",
		", ok: bool) {",
	)
	ln(o, 1, "switch slot {")
	for p, slot in styled {
		ln(o, 1, "case ", itoa(slot), ":")
		if paint {
			ln(
				o,
				2,
				"field, transition = ",
				api(o, .Style, strings.concatenate({holder(p.field_type, "Transitionable"), "_as_property_field"})),
				"(&self.",
				p.field,
				")",
			)
		} else {
			ln(o, 2, "field = ", api(o, .Style, "as_style_value_field"), "(&self.", p.field, ")")
		}
	}
	ln(o, 1, "case:")
	ln(o, 2, "return")
	ln(o, 1, "}")
	ln(o, 1, "return field, ", paint ? "transition, " : "", "true")
	ln(o, 0, "}")
}

emit_paint :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string) {
	t := stage_type(set, "Transitionable")
	tg := stage_type(set, "Transitioning")
	pe := stage_type(set, "Possibly_Evaluated")
	start_decl(o, strings.concatenate({snake, "_transitioned"}))
	ln(o, 0, "// The set's values in transition from `prior`. Takes ownership of `prior`.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_transitioned :: proc(self: ^",
		t,
		", parameters: ^",
		api(o, .Style, "Transition_Parameters"),
		", prior: ",
		tg,
		") -> (out: ",
		tg,
		") {",
	)
	for p in set.properties {
		source := p.source != "" ? p.source : p.field
		ln(
			o,
			1,
			"out.",
			p.field,
			" = ",
			api(
				o,
				.Style,
				p.field_type == .Map_Of ? "transitionable_map_transition_rows" : "transitionable_value_transition",
			),
			"(&self.",
			source,
			", parameters, prior.",
			p.field,
			")",
		)
	}
	ln(o, 1, "return")
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_untransitioned"}))
	ln(o, 0, "// The set's values, with nothing to transition from.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_untransitioned :: proc(self: ^", t, ") -> (out: ", tg, ") {")
	for p in set.properties {
		if p.field_type == .Map_Of {
			ln(
				o,
				1,
				"out.",
				p.field,
				" = ",
				api(o, .Style, "transitionable_map_untransitioned"),
				"(&self.",
				p.field,
				")",
			)
			continue
		}
		source := p.source != "" ? p.source : p.field
		source_type := p.field_type
		for other in set.properties {
			if other.field == source {
				source_type = other.field_type
			}
		}
		clone := api(o, .Style, strings.concatenate({style_value(source_type), "_clone"}))
		ln(o, 1, "out.", p.field, " = {value = ", clone, "(&self.", source, ".value)}")
	}
	ln(o, 1, "return")
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_has_transition"}))
	ln(o, 0, "// Whether a value is still in transition.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_has_transition :: proc(self: ^", tg, ") -> bool {")
	for p, i in set.properties {
		has := api(o, .Style, strings.concatenate({holder(p.field_type, "Transitioning"), "_has_transition"}))
		call := strings.concatenate({has, "(&self.", p.field, ")"})
		last := i == len(set.properties) - 1
		if i == 0 {
			ln(o, 1, "return ", call, last ? "" : " ||")
		} else {
			ln(o, 2, call, last ? "" : " ||")
		}
	}
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_evaluate"}))
	ln(o, 0, "// Evaluates each property at a zoom.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_evaluate :: proc(self: ^",
		tg,
		", parameters: ^",
		api(o, .Style, "Property_Evaluation_Parameters"),
		") -> (out: ",
		pe,
		") {",
	)
	for p in set.properties {
		ln(
			o,
			1,
			"out.",
			p.field,
			" = ",
			api(
				o,
				.Style,
				p.field_type == .Map_Of ? "transitioning_map_evaluate_rows" : "transitioning_value_evaluate",
			),
			"(&self.",
			p.field,
			", ",
			evaluations[p.kind],
			", parameters, ",
			default_value(p, snake),
			p.field_type == .Map_Of ? ", nil)" : ")",
		)
	}
	ln(o, 1, "return")
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_evaluate_with_previous"}))
	ln(o, 0, "// Evaluates each property, or copies its value from `previous` where it can't have changed.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_evaluate_with_previous :: proc(self: ^",
		tg,
		", parameters: ^",
		api(o, .Style, "Property_Evaluation_Parameters"),
		", previous: ^",
		pe,
		") -> (out: ",
		pe,
		") {",
	)
	for p in set.properties {
		ln(
			o,
			1,
			"out.",
			p.field,
			" = ",
			api(
				o,
				.Style,
				p.field_type == .Map_Of ? "transitioning_map_evaluate_rows" : "transitioning_value_evaluate_with_previous",
			),
			"(&self.",
			p.field,
			", ",
			evaluations[p.kind],
			", parameters, ",
			default_value(p, snake),
			", &previous.",
			p.field,
			")",
		)
	}
	ln(o, 1, "return")
	ln(o, 0, "}")
	emit_methods(o, set, snake, attr, PAINT_EVALUATED_STAGES, PAINT_EVALUATED_STAGES)
	emit_table(o, set, snake, attr)
	emit_wire_stages(o, set, snake, attr, "Transitionable")
	emit_clone_destroy(o, set, snake, attr, PAINT_STAGES)
}

emit_layout :: proc(o: ^Out, set: ^Property_Set, snake: string, attr: string) {
	u := stage_type(set, "Unevaluated")
	pe := stage_type(set, "Possibly_Evaluated")
	start_decl(o, strings.concatenate({snake, "_evaluate"}))
	ln(o, 0, "// Evaluates each property at a zoom.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_evaluate :: proc(self: ^",
		u,
		", parameters: ^",
		api(o, .Style, "Property_Evaluation_Parameters"),
		") -> (out: ",
		pe,
		") {",
	)
	for p in stage_properties(set, "Possibly_Evaluated") {
		ln(
			o,
			1,
			"out.",
			p.field,
			" = ",
			api(o, .Style, "property_value_evaluate"),
			"(&self.",
			p.field,
			", ",
			evaluations[p.kind],
			", parameters, ",
			default_value(p, snake),
			")",
		)
	}
	ln(o, 1, "return")
	ln(o, 0, "}")
	emit_methods(o, set, snake, attr, LAYOUT_STAGES, LAYOUT_STAGES)
	emit_table(o, set, snake, attr)
	emit_wire_stages(o, set, snake, attr, "Unevaluated")
	emit_clone_destroy(o, set, snake, attr, LAYOUT_STAGES)
}

// Marks the import aliases that copied source text names (`alias.` after a non-name byte).
use_aliases_in :: proc(o: ^Out, src: ^Source, text: string) {
	check :: proc(o: ^Out, alias, text: string) {
		needle := strings.concatenate({alias, "."}, context.temp_allocator)
		start := 0
		for {
			i := strings.index(text[start:], needle)
			if i < 0 {
				return
			}
			at := start + i
			if at == 0 || !is_name_byte(text[at - 1]) {
				use_alias(o, alias)
				return
			}
			start = at + 1
		}
	}
	for imp in src.imports {
		check(o, imp.alias, text)
	}
	for other in o.pkg.sources {
		for imp in other.imports {
			check(o, imp.alias, text)
		}
	}
}

is_name_byte :: proc(ch: u8) -> bool {
	return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '.'
}
