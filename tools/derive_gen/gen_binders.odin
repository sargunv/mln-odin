package mln_tools_derive_gen

// What `derive(PaintPropertyBinders(..))` writes: the procs of a layer type's
// binders of its data-driven paint properties, and the table that generic code
// reaches them through.

import "core:odin/ast"
import "core:strings"

Binder :: struct {
	field:      string,
	type_text:  string,
	// `<qualifier.><binder_snake>` of the binder type, the prefix of its procs.
	procs:      string,
	// The binder type's arguments, which its constructor takes first.
	type_args:  string,
	attributes: [dynamic]string,
	// `<proc>(<arguments>)` of the paint properties' proc that returns the
	// binder's value; empty for the property of the field's name.
	getter:     string,
}

Binder_Set :: struct {
	decl:    ^Type_Decl,
	props:   string,
	binders: [dynamic]Binder,
}

BUFFER_FIELD :: "interleaved_vertex_buffer"
FEATURES_FIELD :: "features"

BINDERS_METHODS :: []string {
	"make",
	"repaint",
	"replace_rows",
	"vertices",
	"populate",
	"write_row",
	"feature_state",
	"depends_on_feature_state",
	"is_dynamic",
	"step",
}

binders_procs :: proc(decl: ^Type_Decl) -> []string {
	snake := odin_snake(decl.name)
	names: [dynamic]string
	for method in BINDERS_METHODS {
		append(&names, strings.concatenate({snake, "_", method}))
	}
	for method in ([]string{"uniforms", "paint", "bind_paint", "clone", "destroy"}) {
		append(&names, strings.concatenate({snake, "_", method}))
	}
	if decl.binders_format == .Rows {
		append(&names, strings.concatenate({snake, "_source_rows"}))
		append(&names, strings.concatenate({snake, "_source_rows_for"}))
	}
	if decl.binders_format != .Vertices {
		append(&names, strings.concatenate({snake, "_row_uniforms"}))
	}
	append(&names, strings.concatenate({snake, "_type"}))
	return names[:]
}

parse_binders :: proc(pkg: ^Package, decl: ^Type_Decl) -> (set: Binder_Set, ok: bool) {
	src := decl.source
	set.decl = decl
	set.props = decl.binders_props
	st, is_struct := decl.value.derived_expr.(^ast.Struct_Type)
	if !is_struct || st.poly_params != nil {
		error_at(
			pkg,
			src.path,
			decl.marker_pos,
			"`derive(PaintPropertyBinders(..))` is for a struct without parameters",
		)
		return
	}
	leading := 0
	for field in st.fields.list {
		for name in field.names {
			ident := name.derived_expr.(^ast.Ident) or_continue
			switch leading {
			case 0:
				leading += 1
				if ident.name != FEATURES_FIELD || last_name(field.type) != "Row_Features" {
					error_at(pkg, src.path, ident.pos, "the binders' first field is `features: Row_Features`")
					return
				}
				continue
			case 1:
				leading += 1
				if ident.name != BUFFER_FIELD || last_name(field.type) != "Interleaved_Vertex_Buffer" {
					error_at(
						pkg,
						src.path,
						ident.pos,
						"the binders' second field is `interleaved_vertex_buffer: Interleaved_Vertex_Buffer`",
					)
					return
				}
				continue
			}
			b := Binder {
				field     = ident.name,
				type_text = text_of(src, field.type),
			}
			callee := field.type
			args: []^ast.Expr
			if call, is_call := field.type.derived_expr.(^ast.Call_Expr); is_call {
				callee = call.expr
				args = call.args
			}
			#partial switch c in callee.derived_expr {
			case ^ast.Ident:
				b.procs = odin_snake(c.name)
			case ^ast.Selector_Expr:
				b.procs = strings.concatenate({text_of(src, c.expr), ".", odin_snake(c.field.name)})
			case:
				error_at(
					pkg,
					src.path,
					field.type.pos,
					"a binder's type is a named binder type: `Paint_Property_Binder(T)`",
				)
				return
			}
			arg_texts: [dynamic]string
			for arg in args {
				append(&arg_texts, text_of(src, arg))
			}
			b.type_args = strings.join(arg_texts[:], ", ")
			tags := field_tags(pkg, src, field) or_return
			value, found := tag_value(pkg, src, field, tags, "attributes")
			if !found {
				error_at(
					pkg,
					src.path,
					ident.pos,
					"a binder needs the attributes a program reads its values from: `attributes:\"a,b\"`",
				)
				return
			}
			for raw in strings.split(value, ",", context.temp_allocator) {
				attribute := strings.trim_space(raw)
				if attribute == "" || strings.contains_any(attribute, "\"\\") {
					error_at(
						pkg,
						src.path,
						field.tag.pos,
						"expected `attributes:\"a,b\"`, a comma-separated list of names",
					)
					return
				}
				append(&b.attributes, attribute)
			}
			if getter, has_getter := tag_value(pkg, src, field, tags, "value"); has_getter {
				if open := strings.index_byte(getter, '('); open <= 0 || !strings.has_suffix(getter, ")") {
					error_at(pkg, src.path, field.tag.pos, "expected `value:\"<proc>(<arguments>)\"`")
					return
				}
				b.getter = getter
			}
			append(&set.binders, b)
		}
	}
	if len(set.binders) == 0 {
		error_at(pkg, src.path, decl.pos, "a binders struct has at least one binder after `interleaved_vertex_buffer`")
		return
	}
	return set, true
}

// Whether `pkg` or the package it imports as `alias` declares `name`.
declares :: proc(pkg: ^Package, alias: string, name: string) -> bool {
	if alias == "" || alias == pkg.clause {
		return name in pkg.decls
	}
	imported := pkg.imported[alias] or_return
	return name in imported.decls
}

emit_binders :: proc(o: ^Out, set: ^Binder_Set) {
	decl := set.decl
	src := decl.source
	name := decl.name
	snake := odin_snake(name)
	attr := private_attribute(decl.visibility, src.is_test)
	props := set.props
	use_aliases_in(o, src, props)
	use_aliases_in(o, src, name)
	buffer := strings.concatenate({"&self.", BUFFER_FIELD})
	base :: proc(b: Binder, owner: string) -> string {
		return strings.concatenate({"&", owner, ".", b.field, ".", BINDER_BASE_FIELD})
	}
	// The address of the value of `b` in `owner`, a pointer to the properties.
	value_of :: proc(b: Binder, props: string, owner: string) -> string {
		if b.getter == "" {
			return strings.concatenate({"&", owner, ".", b.field})
		}
		type_name, _, _ := strings.partition(props, "(")
		dot := strings.last_index_byte(type_name, '.')
		name, _, arguments := strings.partition(b.getter, "(")
		prefix := strings.concatenate({type_name[:dot + 1], odin_snake(type_name[dot + 1:]), "_", name})
		return strings.concatenate({prefix, "(", owner, ", ", arguments})
	}
	for b in set.binders {
		use_aliases_in(o, src, b.type_text)
	}

	start_decl(o, strings.concatenate({snake, "_make"}))
	ln(o, 0, "// The binders of `properties`' values at zoom `z`.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_make :: proc(properties: ^", props, ", z: f32) -> (result: ", name, ") {")
	engine := api_aliases[.Engine]
	if declares(o.pkg, engine, "row_features_default") {
		ln(o, 1, "result.", FEATURES_FIELD, " = ", qual(o, .Engine), "row_features_default()")
	}
	if declares(o.pkg, engine, "interleaved_vertex_buffer_default") {
		ln(o, 1, "result.", BUFFER_FIELD, " = ", qual(o, .Engine), "interleaved_vertex_buffer_default()")
	}
	for b in set.binders {
		args := b.type_args != "" ? strings.concatenate({b.type_args, ", "}) : ""
		ln(o, 1, "result.", b.field, " = ", b.procs, "_make(", args, value_of(b, props, "properties"), ", z)")
	}
	pad :: proc(o: ^Out, depth: int) {
		ln(
			o,
			depth,
			api(o, .Engine, "interleaved_vertex_buffer_extend_vertex_format"),
			"(&result.",
			BUFFER_FIELD,
			", 0, ",
			api(o, .Engine, "ROW_ALIGNMENT"),
			")",
		)
	}
	switch decl.binders_format {
	case .Vertices:
		for b in set.binders {
			ln(
				o,
				1,
				api(o, .Engine, "paint_property_binder_base_set_interleaved"),
				"(",
				base(b, "result"),
				", &result.",
				BUFFER_FIELD,
				")",
			)
		}
	case .Rows:
		ln(o, 1, "source_only := ", snake, "_source_rows(&result)")
		for b in set.binders {
			ln(o, 1, b.procs, "_set_row_field(&result.", b.field, ", &result.", BUFFER_FIELD, ", source_only)")
		}
		pad(o, 1)
	case .Fixed_Rows:
		for b, i in set.binders {
			last := i == len(set.binders) - 1
			ln(
				o,
				i == 0 ? 1 : 2,
				i == 0 ? "if !" : "!",
				api(o, .Style, "evaluated_is_constant"),
				"(",
				value_of(b, props, "properties"),
				")",
				last ? " {" : " ||",
			)
		}
		for b in set.binders {
			ln(o, 2, b.procs, "_set_fixed_row_field(&result.", b.field, ", &result.", BUFFER_FIELD, ")")
		}
		pad(o, 2)
		ln(o, 1, "}")
	}
	ln(o, 1, "return")
	ln(o, 0, "}")

	if decl.binders_format == .Rows {
		start_decl(o, strings.concatenate({snake, "_source_rows"}))
		ln(o, 0, "// Whether each row holds one stop per field, as no property changes with the zoom too.")
		emit_attr(o, attr)
		ln(o, 0, snake, "_source_rows :: proc(self: ^", name, ") -> bool {")
		for b, i in set.binders {
			last := i == len(set.binders) - 1
			ln(
				o,
				i == 0 ? 1 : 2,
				i == 0 ? "return !" : "!",
				b.procs,
				"_is_interpolated(&self.",
				b.field,
				")",
				last ? "" : " &&",
			)
		}
		ln(o, 0, "}")

		start_decl(o, strings.concatenate({snake, "_source_rows_for"}))
		ln(o, 0, "// Whether the rows of binders of `paint`'s values hold one stop per field.")
		emit_attr(o, attr)
		ln(o, 0, snake, "_source_rows_for :: proc(paint: ^", props, ") -> bool {")
		for b in set.binders {
			progress := api(o, .Style, "evaluated_transition_progress")
			ln(o, 1, "if _, animates := ", progress, "(", value_of(b, props, "paint"), "); !animates &&")
			ln(o, 1, "   !", api(o, .Style, "evaluated_is_zoom_constant"), "(", value_of(b, props, "paint"), ") {")
			ln(o, 2, "return false")
			ln(o, 1, "}")
		}
		ln(o, 1, "return true")
		ln(o, 0, "}")
	}

	start_decl(o, strings.concatenate({snake, "_repaint"}))
	ln(o, 0, "// Binders of `paint`'s values with rows of the same features, or not ok where layout owns what")
	ln(o, 0, "// the values need.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_repaint :: proc(self: ^",
		name,
		", paint: ^",
		props,
		", tile: ^",
		api(o, .Engine, "Repaint_Tile"),
		") -> (next: ",
		name,
		", ok: bool) {",
	)
	ln(o, 1, "next = ", snake, "_make(paint, tile.zoom)")
	ln(o, 1, "rows, next_rows := ", buffer, ", &next.", BUFFER_FIELD)
	ln(o, 1, "repaint: {")
	ln(o, 2, "if rows.stride == 0 && next_rows.stride != 0 && rows.vertex_count == 0 {")
	ln(o, 3, "break repaint")
	ln(o, 2, "}")
	for b, i in set.binders {
		last := i == len(set.binders) - 1
		ln(
			o,
			i == 0 ? 2 : 3,
			i == 0 ? "if !" : "!",
			api(o, .Engine, "paint_property_binder_base_repopulates"),
			"(",
			base(b, "next"),
			")",
			last ? " {" : " ||",
		)
	}
	ln(o, 3, "break repaint")
	ln(o, 2, "}")
	ln(
		o,
		2,
		api(o, .Engine, "row_features_visit"),
		"(&self.",
		FEATURES_FIELD,
		", tile, ",
		snake,
		"_write_row, &next) or_break repaint",
	)
	ln(o, 2, "if tile.states != nil && ", snake, "_depends_on_feature_state(&next) {")
	ln(o, 3, snake, "_feature_state(&next, tile.states, tile.layer)")
	ln(o, 2, "}")
	ln(o, 2, "return next, true")
	ln(o, 1, "}")
	ln(o, 1, snake, "_destroy(&next)")
	ln(o, 1, "return {}, false")
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_replace_rows"}))
	ln(
		o,
		0,
		"// Takes ownership of `next`, the binders that `",
		snake,
		"_repaint` made, and keeps the rows' features.",
	)
	emit_attr(o, attr)
	ln(o, 0, snake, "_replace_rows :: proc(self: ^", name, ", next: ", name, ") {")
	ln(o, 1, "next := next")
	ln(o, 1, "next.", FEATURES_FIELD, ", self.", FEATURES_FIELD, " = self.", FEATURES_FIELD, ", next.", FEATURES_FIELD)
	ln(o, 1, snake, "_destroy(self)")
	ln(o, 1, "self^ = next")
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_vertices"}))
	ln(o, 0, "// The paint values' vertices. Borrowed.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_vertices :: proc(self: ^", name, ") -> ^", api(o, .Engine, "Interleaved_Vertex_Buffer"), " {")
	ln(o, 1, "return ", buffer)
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_populate"}))
	ln(o, 0, "// Writes the values of `cx.feature` up to vertex `cx.length`.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_populate :: proc(self: ^", name, ", cx: ^", api(o, .Engine, "Populate_Context"), ") {")
	ln(o, 1, api(o, .Engine, "row_features_record"), "(&self.", FEATURES_FIELD, ", cx)")
	ln(o, 1, snake, "_write_row(self, cx)")
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_write_row"}))
	ln(o, 0, "// Writes the values as `", snake, "_populate` does, without recording the feature.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_write_row :: proc(self: ^", name, ", cx: ^", api(o, .Engine, "Populate_Context"), ") {")
	ln(o, 1, "{")
	ln(o, 2, "buffer := ", buffer)
	ln(o, 2, "added := (cx.length - buffer.vertex_count) * buffer.stride")
	ln(o, 2, "data := ", api(o, .Engine, "geometry_list_values"), "(&buffer.shared_vertex_vector)")
	ln(o, 2, "if len(data) + added > cap(data) {")
	ln(o, 3, "// The features come one at a time: grow in steps.")
	ln(o, 3, "reserve(data, max(len(data) + added, 2 * cap(data)))")
	ln(o, 2, "}")
	ln(o, 2, "resize(data, len(data) + added)")
	ln(o, 1, "}")
	for b in set.binders {
		ln(o, 1, api(o, .Engine, "paint_property_binder_base_populate"), "(", base(b, "self"), ", ", buffer, ", cx)")
	}
	ln(o, 1, "self.", BUFFER_FIELD, ".vertex_count += cx.length - self.", BUFFER_FIELD, ".vertex_count")
	ln(o, 1, "// The render thread copies the vector when it builds draws.")
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_feature_state"}))
	ln(o, 0, "// Updates the values of the features whose state changed.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_feature_state :: proc(self: ^",
		name,
		", states: ^",
		api(o, .Engine, "Feature_States"),
		", layer: ^",
		api(o, .Engine, "Tile_Layer"),
		") {",
	)
	ln(o, 1, "// Values that moved to the render thread don't depend on feature state.")
	ln(o, 1, "if ", api(o, .Engine, "geometry_list_is_moved"), "(&self.", BUFFER_FIELD, ".shared_vertex_vector) {")
	ln(o, 2, "return")
	ln(o, 1, "}")
	for b in set.binders {
		ln(
			o,
			1,
			api(o, .Engine, "paint_property_binder_base_update_vectors"),
			"(",
			base(b, "self"),
			", ",
			buffer,
			", states, layer)",
		)
	}
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_depends_on_feature_state"}))
	ln(o, 0, "// Whether a value depends on feature state.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_depends_on_feature_state :: proc(self: ^", name, ") -> bool {")
	for b, i in set.binders {
		call := strings.concatenate(
			{api(o, .Engine, "paint_property_binder_base_depends_on_feature_state"), "(", base(b, "self"), ")"},
		)
		last := i == len(set.binders) - 1
		ln(o, i == 0 ? 1 : 2, i == 0 ? "return " : "", call, last ? "" : " ||")
	}
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_is_dynamic"}))
	ln(o, 0, "// Whether time or feature state can change a value in place.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_is_dynamic :: proc(self: ^", name, ") -> bool {")
	for b, i in set.binders {
		is_dynamic := api(o, .Engine, "paint_property_binder_base_is_dynamic")
		last := i == len(set.binders) - 1
		ln(o, i == 0 ? 1 : 2, i == 0 ? "return " : "", is_dynamic, "(", base(b, "self"), ")", last ? "" : " ||")
	}
	ln(o, 0, "}")

	paint_step := api(o, .Engine, "Paint_Step")
	start_decl(o, strings.concatenate({snake, "_step"}))
	ln(o, 0, "// Advances the values' transitions to `paint`'s in the rows as they are.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_step :: proc(self: ^", name, ", paint: ^", props, ") -> (step: ", paint_step, ") {")
	for b in set.binders {
		advance := api(o, .Engine, "paint_property_binder_base_step")
		ln(o, 1, "{")
		ln(o, 2, "value := ", value_of(b, props, "paint"))
		ln(o, 2, "erased := any{value, typeid_of(type_of(value^))}")
		ln(o, 2, "step = max(step, ", advance, "(", base(b, "self"), ", erased, ", buffer, "))")
		ln(o, 1, "}")
	}
	ln(o, 1, "return")
	ln(o, 0, "}")

	is_constant := api(o, .Style, "evaluated_is_constant")
	start_decl(o, strings.concatenate({snake, "_uniforms"}))
	ln(o, 0, "// The properties of `evaluated` that a program reads from uniforms where every data-driven")
	ln(o, 0, "// one has values per vertex: the constant ones.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_uniforms :: proc(evaluated: ^", props, ") -> (uniforms: ", api(o, .Engine, "Uniforms"), ") {")
	for b in set.binders {
		ln(o, 1, "if ", is_constant, "(", value_of(b, props, "evaluated"), ") {")
		for attribute in b.attributes {
			ln(o, 2, api(o, .Engine, "uniforms_insert"), "(&uniforms, \"", attribute, "\")")
		}
		ln(o, 1, "}")
	}
	ln(o, 1, "return")
	ln(o, 0, "}")

	if decl.binders_format != .Vertices {
		start_decl(o, strings.concatenate({snake, "_row_uniforms"}))
		ln(o, 0, "// The properties of `evaluated` that a program reads from uniforms rather than from the rows. A")
		ln(o, 0, "// tile can still have constant binders while its layer's paint changes. Checks for populated rows")
		ln(o, 0, "// without building attribute descriptions for values that the shader fetches by index.")
		emit_attr(o, attr)
		ln(
			o,
			0,
			snake,
			"_row_uniforms :: proc(self: ^",
			name,
			", evaluated: ^",
			props,
			") -> (uniforms: ",
			api(o, .Engine, "Uniforms"),
			") {",
		)
		for b in set.binders {
			ln(o, 1, "if ", is_constant, "(", value_of(b, props, "evaluated"), ") ||")
			ln(
				o,
				1,
				"   ",
				api(o, .Engine, "paint_property_binder_base_binder_vertex_count"),
				"(",
				base(b, "self"),
				", ",
				buffer,
				") == 0 {",
			)
			for attribute in b.attributes {
				ln(o, 2, api(o, .Engine, "uniforms_insert"), "(&uniforms, \"", attribute, "\")")
			}
			ln(o, 1, "}")
		}
		ln(o, 1, "return")
		ln(o, 0, "}")
	}

	start_decl(o, strings.concatenate({snake, "_paint"}))
	ln(o, 0, "// How a program reads the values of `evaluated`'s data-driven properties in `vertices`,")
	ln(o, 0, "// and which of the properties it reads from uniforms.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_paint :: proc(self: ^",
		name,
		", evaluated: ^",
		props,
		", vertices: ^",
		api(o, .Engine, "Vertex_Buffer"),
		") -> ",
		api(o, .Engine, "Paint_Attributes"),
		" {",
	)
	ln(o, 1, "read: [dynamic]", api(o, .Engine, "Vertex_Attribute"))
	ln(o, 1, "uniforms: ", api(o, .Engine, "Uniforms"))
	for b in set.binders {
		list := strings.builder_make()
		for attribute, i in b.attributes {
			if i > 0 {
				strings.write_string(&list, ", ")
			}
			strings.write_byte(&list, '"')
			strings.write_string(&list, attribute)
			strings.write_byte(&list, '"')
		}
		ln(
			o,
			1,
			api(o, .Engine, "bind_paint_property"),
			"(",
			base(b, "self"),
			", ",
			buffer,
			", []string{",
			strings.to_string(list),
			"}, ",
			is_constant,
			"(",
			value_of(b, props, "evaluated"),
			"), &read, &uniforms)",
		)
	}
	ln(o, 1, "return ", api(o, .Engine, "paint_attributes"), "(", buffer, ", vertices, read, uniforms)")
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_bind_paint"}))
	ln(o, 0, "// Uploads or reuses the paint vertex buffer for `geometry` and returns its bound attributes.")
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_bind_paint :: proc(self: ^",
		name,
		", res: ^",
		api(o, .Engine, "Resources"),
		", geometry: ^",
		api(o, .Engine, "Bucket_Geometry"),
		", evaluated: ^",
		props,
		") -> ",
		api(o, .Engine, "Paint_Attributes"),
		" {",
	)
	ln(
		o,
		1,
		"paint, has_paint := ",
		api(o, .Engine, "paint_vertices"),
		"(res, geometry, ",
		buffer,
		", ",
		snake,
		"_is_dynamic(self))",
	)
	ln(o, 1, "defer if has_paint {")
	ln(o, 2, api(o, .Engine, "vertex_buffer_destroy"), "(&paint)")
	ln(o, 1, "}")
	ln(o, 1, "return ", snake, "_paint(self, evaluated, &paint if has_paint else nil)")
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_clone"}))
	ln(o, 0, "// A deep copy, in memory from `allocator`.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_clone :: proc(self: ^", name, ", allocator := context.allocator) -> (out: ", name, ") {")
	ln(
		o,
		1,
		"out.",
		FEATURES_FIELD,
		" = ",
		qual(o, .Engine),
		"row_features_clone(&self.",
		FEATURES_FIELD,
		", allocator)",
	)
	ln(o, 1, "out.", BUFFER_FIELD, " = ", qual(o, .Engine), "interleaved_vertex_buffer_clone(", buffer, ", allocator)")
	for b in set.binders {
		ln(o, 1, "out.", b.field, " = ", b.procs, "_clone(&self.", b.field, ", allocator)")
	}
	ln(o, 1, "return")
	ln(o, 0, "}")

	start_decl(o, strings.concatenate({snake, "_destroy"}))
	ln(o, 0, "// Frees the binders and their vertices, in declaration order.")
	emit_attr(o, attr)
	ln(o, 0, snake, "_destroy :: proc(self: ^", name, ") {")
	ln(o, 1, qual(o, .Engine), "row_features_destroy(&self.", FEATURES_FIELD, ")")
	ln(o, 1, qual(o, .Engine), "interleaved_vertex_buffer_destroy(", buffer, ")")
	for b in set.binders {
		ln(o, 1, b.procs, "_destroy(&self.", b.field, ")")
	}
	ln(o, 0, "}")

	// Its `write` and `read` are the Wire procs the derive writes after these.
	table := strings.concatenate({snake, "_type"})
	reader := api(o, .Wire, "Reader")
	start_decl(o, table)
	ln(o, 0, "// The table that generic code reaches the binders through.")
	ln(o, 0, "@(private, rodata)")
	ln(o, 0, table, " := ", api(o, .Engine, "Paint_Binders_Type"), "(", name, ", ", props, ") {")
	fields := [][2]string {
		{"new", "_make"},
		{"repaint", "_repaint"},
		{"replace_rows", "_replace_rows"},
		{"vertices", "_vertices"},
		{"populate", "_populate"},
		{"feature_state", "_feature_state"},
		{"depends_on_feature_state", "_depends_on_feature_state"},
		{"is_dynamic", "_is_dynamic"},
		{"step", "_step"},
		{"clone", "_clone"},
		{"destroy", "_destroy"},
		{"write", "_write"},
	}
	width := len("depends_on_feature_state")
	for f in fields {
		ln(o, 1, f[0], strings.repeat(" ", width - len(f[0])), " = ", snake, f[1], ",")
	}
	ln(
		o,
		1,
		"read",
		strings.repeat(" ", width - len("read")),
		" = proc(r: ^",
		reader,
		") -> (value: ",
		name,
		", ok: bool) {return ",
		snake,
		"_read(",
		name,
		", r)},",
	)
	ln(o, 0, "}")
}
