package mln_tools_derive_gen

// What `derive(UniformBlock)` writes: the layout of a uniform block, and the
// checks that its members are where the shading languages read them.

import "core:odin/ast"
import "core:strings"

// A member's type in the table and the alignment the shading languages give it.
Member_Kind :: struct {
	ty:    string, // the `ty` value: `Member_Type_Float{}`, or `int(N)` for `[N][4]f32`
	align: int,
}

member_kind :: proc(o: ^Out, src: ^Source, type: ^ast.Expr) -> (kind: Member_Kind, ok: bool) {
	unit :: proc(o: ^Out, name: string, align: int) -> Member_Kind {
		return {strings.concatenate({api(o, .Gfx, name), "{}"}), align}
	}
	#partial switch t in type.derived_expr {
	case ^ast.Paren_Expr:
		return member_kind(o, src, t.expr)
	case ^ast.Ident:
		switch t.name {
		case "f32":
			return unit(o, "Member_Type_Float", 4), true
		case "i32":
			return unit(o, "Member_Type_Int", 4), true
		case "u32":
			return unit(o, "Member_Type_Uint", 4), true
		}
	case ^ast.Matrix_Type:
		if text_of(src, t.row_count) == "4" && text_of(src, t.column_count) == "4" && text_of(src, t.elem) == "f32" {
			return unit(o, "Member_Type_Mat4", 16), true
		}
	case ^ast.Array_Type:
		if t.len == nil {
			return
		}
		n := text_of(src, t.len)
		if text_of(src, t.elem) == "f32" {
			switch n {
			case "2":
				return unit(o, "Member_Type_Vec2", 8), true
			case "3":
				return unit(o, "Member_Type_Vec3", 16), true
			case "4":
				return unit(o, "Member_Type_Vec4", 16), true
			case "16":
				return unit(o, "Member_Type_Mat4", 16), true
			}
			return
		}
		if n == "4" && text_of(src, t.elem) == "u32" {
			return unit(o, "Member_Type_Uvec4", 16), true
		}
		if inner, is_array := t.elem.derived_expr.(^ast.Array_Type);
		   is_array && inner.len != nil && text_of(src, inner.len) == "4" && text_of(src, inner.elem) == "f32" {
			return {strings.concatenate({"int(", n, ")"}), 16}, true
		}
	}
	return
}

emit_uniform_block :: proc(o: ^Out, decl: ^Type_Decl) {
	src := decl.source
	pkg := o.pkg
	st, is_struct := decl.value.derived_expr.(^ast.Struct_Type)
	if !is_struct {
		error_at(pkg, src.path, decl.marker_pos, "`derive(UniformBlock)` is for a struct")
		return
	}
	if st.poly_params != nil {
		error_at(pkg, src.path, decl.pos, "a uniform block has no parameters")
		return
	}
	if st.align == nil || strings.trim(text_of(src, st.align), "() ") != "16" {
		error_at(pkg, src.path, decl.pos, "a uniform block is `struct #align(16)`")
		return
	}
	Member :: struct {
		field: string,
		text:  string, // the name in the table
		kind:  Member_Kind,
	}
	members: [dynamic]Member
	ok := true
	for field in st.fields.list {
		kind, kind_ok := member_kind(o, src, field.type)
		if !kind_ok {
			error_at(
				pkg,
				src.path,
				field.type.pos,
				"`%s` isn't a uniform block member type: `f32`, `i32`, `u32`, `[2]f32`, `[3]f32`, `[4]f32`, `[4]u32`, `[16]f32`, `matrix[4, 4]f32` or `[N][4]f32`",
				text_of(src, field.type),
			)
			ok = false
			continue
		}
		for name in field.names {
			ident := name.derived_expr.(^ast.Ident) or_continue
			text := debug_field_name(pkg, src, field, ident.name)
			append(&members, Member{field = ident.name, text = text, kind = kind})
		}
	}
	if !ok {
		return
	}
	if len(members) == 0 {
		error_at(pkg, src.path, decl.pos, "a uniform block has at least one member")
		return
	}
	name := decl.name
	text := debug_name(name)
	snake := odin_snake(name)
	attr := private_attribute(decl.visibility, src.is_test)
	use_alias(o, "intrinsics")
	start_decl(o, "")
	ln(o, 0, "// Each member is where every shading language reads it, and there is no padding.")
	for m in members {
		ln(
			o,
			0,
			"#assert(offset_of(",
			name,
			", ",
			m.field,
			") % ",
			itoa(m.kind.align),
			" == 0, \"",
			text,
			"::",
			m.text,
			" is at an offset that the shading languages don't align it to\")",
		)
	}
	ln(o, 0, "#assert(size_of(", name, ") % 16 == 0, \"", text, " is a multiple of 16 bytes\")")
	ln(
		o,
		0,
		"#assert(!intrinsics.type_struct_has_implicit_padding(",
		name,
		"), \"",
		text,
		" has padding: name the gap's members `pad*`\")",
	)
	block := api(o, .Gfx, "Block")
	start_decl(o, strings.concatenate({snake, "_block"}))
	ln(o, 0, "// The layout of `", name, "`.")
	ln(o, 0, attr != "" ? "@(rodata, private)" : "@(rodata)")
	ln(o, 0, snake, "_block := ", block, " {")
	ln(o, 1, "name    = \"", text, "\",")
	ln(o, 1, "size    = size_of(", name, "),")
	ln(o, 1, "members = {")
	for m in members {
		ln(
			o,
			2,
			"{name = \"",
			m.text,
			"\", ty = ",
			m.kind.ty,
			", offset = int(offset_of(",
			name,
			", ",
			m.field,
			"))},",
		)
	}
	ln(o, 1, "},")
	ln(o, 0, "}")
}
