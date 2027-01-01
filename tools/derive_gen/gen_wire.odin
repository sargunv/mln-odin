package mln_tools_derive_gen

// What `derive(Wire)` writes: the procs that write a type in the wire encoding
// and read it back.

import "core:odin/ast"
import "core:slice"
import "core:strings"

// What generates one type's Wire procs.
Wire_Ctx :: struct {
	o:       ^Out,
	decl:    ^Type_Decl,
	// The type parameters of a polymorphic struct, which go through the package's groups.
	poly:    []string,
	ok:      bool,
	// Numbers the sequence lengths a read proc declares.
	serial:  int,
	// How a read gives up: `return` and `or_return`, or, in a read that destroys what it read
	// (`read_open`), `break read` and `or_break read`.
	fail:    string,
	or_fail: string,
}

wire_ctx :: proc(o: ^Out, decl: ^Type_Decl) -> Wire_Ctx {
	return {o = o, decl = decl, ok = true, fail = "return", or_fail = "or_return"}
}

// The names of a struct's type parameters.
poly_names :: proc(params: ^ast.Field_List) -> []string {
	names: [dynamic]string
	if params == nil {
		return names[:]
	}
	for field in params.list {
		for name in field.names {
			#partial switch n in name.derived_expr {
			case ^ast.Poly_Type:
				append(&names, n.type.name)
			case ^ast.Ident:
				append(&names, n.name)
			}
		}
	}
	return names[:]
}

// `Name($A, $B)` for a polymorphic struct, else `Name`.
poly_pattern :: proc(name: string, poly: []string) -> string {
	if len(poly) == 0 {
		return name
	}
	b := strings.builder_make()
	strings.write_string(&b, name)
	strings.write_byte(&b, '(')
	for p, i in poly {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_byte(&b, '$')
		strings.write_string(&b, p)
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}

wire_fail :: proc(wc: ^Wire_Ctx, src: ^Source, node: ^ast.Node, format: string, args: ..any) {
	error_at(wc.o.pkg, src.path, node.pos, format, ..args)
	wc.ok = false
}

// The write and read proc names of a leaf type, or ok = false.
Leaf :: struct {
	write, read: string,
}

Encoding :: enum {
	Leaf,
	Generic,
	Maybe,
	Dynamic,
	Slice,
	Array,
}

// How a type is encoded, following this package's aliases.
classify :: proc(
	wc: ^Wire_Ctx,
	src: ^Source,
	type: ^ast.Expr,
	depth := 0,
) -> (
	enc: Encoding,
	leaf: Leaf,
	elem: ^ast.Expr,
	elem_src: ^Source,
	ok: bool,
) {
	o := wc.o
	elem_src = src
	#partial switch t in type.derived_expr {
	case ^ast.Paren_Expr:
		return classify(wc, src, t.expr, depth)
	case ^ast.Ident:
		if slice.contains(wc.poly, t.name) {
			return .Generic, {}, nil, src, true
		}
		if slice.contains(WIRE_PRIMITIVES, t.name) {
			prefix := qual(o, .Wire)
			return .Leaf,
				{strings.concatenate({prefix, t.name, "_write"}), strings.concatenate({prefix, t.name, "_read"})},
				nil,
				src,
				true
		}
		if slice.contains(PRIMITIVES, t.name) {
			wire_fail(wc, src, type, "`%s` has no `Wire` encoding: use `wire:\"with=..\"`", t.name)
			return
		}
		snake := odin_snake(t.name)
		leaf = {strings.concatenate({snake, "_write"}), strings.concatenate({snake, "_read"})}
		if write, for_union := o.pkg.union_impls[{"wire_write", t.name}]; for_union {
			return .Leaf, {write, o.pkg.union_impls[{"wire_read", t.name}]}, nil, src, true
		}
		top, found := visible_decl(o.pkg, t.name, src)
		if found && top.value != nil && is_alias(top.value) && depth < 16 {
			// An alias with procs of its own (`Raster_Image :: ^Shared_Image`) is encoded by them.
			if !has_proc(o.pkg, leaf.write) || !has_proc(o.pkg, leaf.read) {
				return classify(wc, top.source, top.value, depth + 1)
			}
		}
		return .Leaf, leaf, nil, src, true
	case ^ast.Selector_Expr:
		alias := t.expr.derived_expr.(^ast.Ident) or_break
		use_alias(o, alias.name)
		snake := odin_snake(t.field.name)
		write, read := strings.concatenate({snake, "_write"}), strings.concatenate({snake, "_read"})
		if imported, known := o.pkg.imported[alias.name]; known {
			if name, for_union := imported.union_impls[{"wire_write", t.field.name}]; for_union {
				write, read = name, imported.union_impls[{"wire_read", t.field.name}]
			}
		}
		return .Leaf,
			{strings.concatenate({alias.name, ".", write}), strings.concatenate({alias.name, ".", read})},
			nil,
			src,
			true
	case ^ast.Call_Expr:
		if callee, is_ident := t.expr.derived_expr.(^ast.Ident);
		   is_ident && callee.name == "Maybe" && len(t.args) == 1 {
			return .Maybe, {}, t.args[0], src, true
		}
		// A type computed from the type parameters (`intrinsics.type_field_type(Of(f32),
		// STAGE[S])`): the package's groups resolve it once it is instantiated.
		if callee, is_selector := t.expr.derived_expr.(^ast.Selector_Expr); is_selector {
			if base, is_ident := callee.expr.derived_expr.(^ast.Ident); is_ident && base.name == "intrinsics" {
				return .Generic, {}, nil, src, true
			}
		}
		enc, leaf, _, _, ok = classify(wc, src, t.expr, depth)
		if ok && enc != .Leaf {
			wire_fail(wc, src, type, "no `Wire` encoding for `%s`: use `wire:\"with=..\"`", text_of(src, type))
			ok = false
		}
		return
	case ^ast.Dynamic_Array_Type:
		return .Dynamic, {}, t.elem, src, true
	case ^ast.Array_Type:
		return t.len == nil ? .Slice : .Array, {}, t.elem, src, true
	case ^ast.Pointer_Type, ^ast.Multi_Pointer_Type:
		wire_fail(wc, src, type, "a pointer field needs `wire:\"with=..\"`")
		return
	case ^ast.Map_Type:
		wire_fail(wc, src, type, "a map field needs `wire:\"with=..\"`, which says the order of its entries")
		return
	}
	wire_fail(wc, src, type, "no `Wire` encoding for `%s`: use `wire:\"with=..\"`", text_of(src, type))
	return
}

// Whether a declaration's value is a type alias (not a type of its own).
is_alias :: proc(value: ^ast.Expr) -> bool {
	#partial switch _ in value.derived_expr {
	case ^ast.Struct_Type,
	     ^ast.Union_Type,
	     ^ast.Enum_Type,
	     ^ast.Distinct_Type,
	     ^ast.Bit_Set_Type,
	     ^ast.Proc_Lit,
	     ^ast.Proc_Group,
	     ^ast.Basic_Lit,
	     ^ast.Comp_Lit,
	     ^ast.Binary_Expr,
	     ^ast.Unary_Expr:
		return false
	case ^ast.Dynamic_Array_Type,
	     ^ast.Array_Type,
	     ^ast.Call_Expr,
	     ^ast.Ident,
	     ^ast.Selector_Expr,
	     ^ast.Map_Type,
	     ^ast.Pointer_Type,
	     ^ast.Matrix_Type:
		return true
	}
	return false
}

// Statements writing the value at `lv` (addressable) of `type`.
write_value :: proc(wc: ^Wire_Ctx, src: ^Source, lv: string, type: ^ast.Expr, depth: int, indent: int) {
	enc, leaf, elem, elem_src, ok := classify(wc, src, type)
	if !ok {
		return
	}
	o := wc.o
	d := itoa(depth)
	switch enc {
	case .Leaf:
		ln(o, indent, leaf.write, "(", address_of(lv), ", w)")
	case .Generic:
		ln(o, indent, "wire_write(", address_of(lv), ", w)")
	case .Maybe:
		ln(o, indent, "if p", d, ", has", d, " := &", lv, ".?; has", d, " {")
		ln(o, indent + 1, api(o, .Wire, "writer_push"), "(w, 1)")
		write_value(wc, elem_src, strings.concatenate({"p", d, "^"}), elem, depth + 1, indent + 1)
		ln(o, indent, "} else {")
		ln(o, indent + 1, api(o, .Wire, "writer_push"), "(w, 0)")
		ln(o, indent, "}")
	case .Dynamic, .Slice, .Array:
		if enc != .Array {
			ln(o, indent, api(o, .Wire, "write_varint"), "(w, u64(len(", lv, ")))")
		}
		ln(o, indent, "for &item", d, " in ", lv, " {")
		write_value(wc, elem_src, strings.concatenate({"item", d}), elem, depth + 1, indent + 1)
		ln(o, indent, "}")
	}
}

// `&lv`, or the pointer that `lv` dereferences.
address_of :: proc(lv: string) -> string {
	if strings.has_suffix(lv, "^") {
		return lv[:len(lv) - 1]
	}
	return strings.concatenate({"&", lv})
}

// Statements reading a value of `type` into `lv`, giving up (`wc.fail`) on failure.
read_value :: proc(wc: ^Wire_Ctx, src: ^Source, lv: string, type: ^ast.Expr, depth: int, indent: int) {
	enc, leaf, elem, elem_src, ok := classify(wc, src, type)
	if !ok {
		return
	}
	o := wc.o
	d := itoa(depth)
	switch enc {
	case .Leaf:
		ln(o, indent, lv, " = ", leaf.read, "(type_of(", lv, "), r) ", wc.or_fail)
	case .Generic:
		ln(o, indent, lv, " = wire_read(type_of(", lv, "), r) ", wc.or_fail)
	case .Maybe:
		ln(o, indent, "switch ", api(o, .Wire, "reader_byte"), "(r) ", wc.or_fail, " {")
		ln(o, indent, "case 0:")
		ln(o, indent, "case 1:")
		// The payload's type, Maybe(T)'s one variant, without a type assertion.
		use_alias(o, "intrinsics")
		ln(o, indent + 1, "p", d, ": intrinsics.type_variant_type_of(type_of(", lv, "), 0)")
		ln(o, indent + 1, lv, " = p", d)
		ln(o, indent + 1, "if q", d, ", has", d, " := &", lv, ".?; has", d, " {")
		read_value(wc, elem_src, strings.concatenate({"q", d, "^"}), elem, depth + 1, indent + 2)
		ln(o, indent + 1, "}")
		ln(o, indent, "case:")
		ln(o, indent + 1, api(o, .Wire, "reader_fail"), "(r, \"invalid option\")")
		ln(o, indent + 1, wc.fail)
		ln(o, indent, "}")
	case .Dynamic, .Slice:
		n := strings.concatenate({"len", itoa(wc.serial)})
		wc.serial += 1
		ln(o, indent, n, " := ", api(o, .Wire, "reader_length"), "(r) ", wc.or_fail)
		ln(o, indent, lv, " = make(type_of(", lv, "), ", n, ")")
		ln(o, indent, "for &item", d, " in ", lv, " {")
		read_value(wc, elem_src, strings.concatenate({"item", d}), elem, depth + 1, indent + 1)
		ln(o, indent, "}")
	case .Array:
		ln(o, indent, "for &item", d, " in ", lv, " {")
		read_value(wc, elem_src, strings.concatenate({"item", d}), elem, depth + 1, indent + 1)
		ln(o, indent, "}")
	}
}

// A struct field's statements, honoring its `wire` tag.
write_field :: proc(wc: ^Wire_Ctx, src: ^Source, f: Wire_Field, lv: string, indent: int) {
	switch {
	case f.skip:
	case f.with != "":
		use_qualifier_of(wc.o, f.with)
		ln(wc.o, indent, f.with, "_write(&", lv, ", w)")
	case:
		write_value(wc, src, lv, f.field.type, 0, indent)
	}
}

read_field :: proc(wc: ^Wire_Ctx, src: ^Source, f: Wire_Field, lv: string, indent: int) {
	switch {
	case f.skip:
		switch {
		case f.default != "":
			use_qualifier_of(wc.o, f.default)
			ln(wc.o, indent, lv, " = ", f.default, "()")
		case f.allocator:
			// What the read allocates from.
			ln(wc.o, indent, lv, " = context.allocator")
		}
	case f.with != "":
		use_qualifier_of(wc.o, f.with)
		ln(wc.o, indent, lv, " = ", f.with, "_read(type_of(", lv, "), r) ", wc.or_fail)
	case:
		read_value(wc, src, lv, f.field.type, 0, indent)
	}
}

use_qualifier_of :: proc(o: ^Out, path: string) {
	if i := strings.index_byte(path, '.'); i > 0 {
		use_alias(o, path[:i])
	}
}

// The fields of a struct type with their options.
struct_fields :: proc(wc: ^Wire_Ctx, src: ^Source, st: ^ast.Struct_Type) -> []Wire_Field {
	fields: [dynamic]Wire_Field
	for field in st.fields.list {
		for name in field.names {
			ident := name.derived_expr.(^ast.Ident) or_continue
			f, ok := wire_options(wc.o.pkg, src, field, ident.name)
			if !ok {
				wc.ok = false
				continue
			}
			// A stored allocator isn't written, and a read stores the allocator
			// it reads with, unless a `default` says otherwise.
			if is_allocator_type(field.type) && f.with == "" {
				f.skip = true
				f.allocator = true
			}
			append(&fields, f)
		}
	}
	return fields[:]
}

// Whether a field's type is `runtime.Allocator` (or core:mem's alias of it).
is_allocator_type :: proc(type: ^ast.Expr) -> bool {
	selector := type.derived_expr.(^ast.Selector_Expr) or_return
	if selector.field.name != "Allocator" {
		return false
	}
	base := selector.expr.derived_expr.(^ast.Ident) or_return
	return base.name == "runtime" || base.name == "mem"
}

// Whether this package declares a proc `name` by hand that a generated file sees, or this run
// generates it.
has_proc :: proc(pkg: ^Package, name: string) -> bool {
	if top, found := visible_decl(pkg, name, nil); found && top.is_proc {
		return true
	}
	return name in pkg.generated_procs
}

// Reports `name`, a proc that the type's derived code calls when it is there, if the type's own
// file declares it but hides it from the generated file: leaving the call out would change what a
// read does.
seen_by_generated :: proc(wc: ^Wire_Ctx, name: string) -> bool {
	src := wc.decl.source
	top, found := visible_decl(wc.o.pkg, name, src)
	if !found || !top.is_proc || top.visibility != .File {
		return true
	}
	error_at(
		wc.o.pkg,
		src.path,
		top.pos,
		"the derived code of `%s` calls `%s`, which can't be `@(private = \"file\")`: use `@(private)`",
		wc.decl.name,
		name,
	)
	wc.ok = false
	return false
}

emit_wire :: proc(o: ^Out, decl: ^Type_Decl) {
	wc := wire_ctx(o, decl)
	snake := odin_snake(decl.name)
	attr := private_attribute(decl.visibility, decl.source.is_test)
	src := decl.source
	wire_t := api(o, .Wire, "Writer")
	reader_t := api(o, .Wire, "Reader")
	destroy := strings.concatenate({snake, "_destroy"})
	has_destroy := has_proc(o.pkg, destroy)
	if !has_destroy && !seen_by_generated(&wc, destroy) {
		return
	}
	#partial switch t in decl.value.derived_expr {
	case ^ast.Struct_Type:
		wc.poly = poly_names(t.poly_params)
		fields := struct_fields(&wc, src, t)
		start, start_ok := default_start(&wc, snake)
		if !start_ok {
			return
		}
		self_type := poly_pattern(decl.name, wc.poly)
		start_decl(o, strings.concatenate({snake, "_write"}))
		emit_attr(o, attr)
		ln(o, 0, snake, "_write :: proc(self: ^", self_type, ", w: ^", wire_t, ") {")
		for f in fields {
			write_field(&wc, src, f, strings.concatenate({"self.", f.name}), 1)
		}
		ln(o, 0, "}")
		start_decl(o, strings.concatenate({snake, "_read"}))
		emit_attr(o, attr)
		emit_read_header(&wc, snake, reader_t, start.params)
		indent := read_open(&wc, has_destroy)
		if start.call != "" {
			ln(o, indent, "value = ", start.call)
		}
		for f in fields {
			lv := strings.concatenate({"value.", f.name})
			if start.call != "" && !f.skip && f.with == "" {
				if keep, found := container_procs(&wc, src, f.field.type); found {
					read_kept_container(&wc, src, f, lv, keep, indent)
					continue
				}
			}
			read_field(&wc, src, f, lv, indent)
		}
		read_close(&wc, has_destroy, destroy)
	case ^ast.Distinct_Type:
		start_decl(o, strings.concatenate({snake, "_write"}))
		emit_attr(o, attr)
		base := text_of(src, t.type)
		ln(o, 0, snake, "_write :: proc(self: ^", decl.name, ", w: ^", wire_t, ") {")
		write_value(&wc, src, strings.concatenate({"(^", base, ")(self)^"}), t.type, 0, 1)
		ln(o, 0, "}")
		start_decl(o, strings.concatenate({snake, "_read"}))
		emit_attr(o, attr)
		emit_read_header(&wc, snake, reader_t, "")
		indent := read_open(&wc, has_destroy)
		read_value(&wc, src, strings.concatenate({"(^", base, ")(&value)^"}), t.type, 0, indent)
		read_close(&wc, has_destroy, destroy)
	case ^ast.Enum_Type:
		emit_wire_enum(&wc, t)
	case ^ast.Union_Type:
		emit_wire_union(&wc, t, has_destroy, destroy)
	case:
		error_at(
			o.pkg,
			src.path,
			decl.marker_pos,
			"`derive(Wire)` is for a struct, a distinct type, an enum or a union",
		)
	}
}

// The header of `<snake>_read`: `$T: typeid .. where T == X`, or `$V: typeid/X($P..)` for a
// polymorphic type, then the reader and `extra` parameters.
emit_read_header :: proc(wc: ^Wire_Ctx, snake: string, reader_t: string, extra: string) {
	o := wc.o
	name := wc.decl.name
	tail := extra != "" ? strings.concatenate({", ", extra}) : ""
	if len(wc.poly) == 0 {
		ln(
			o,
			0,
			snake,
			"_read :: proc($T: typeid, r: ^",
			reader_t,
			tail,
			") -> (value: T, ok: bool) where T == ",
			name,
			" {",
		)
		return
	}
	t := "T"
	for candidate in ([]string{"T", "V", "W", "X", "Y", "Z"}) {
		if !slice.contains(wc.poly, candidate) {
			t = candidate
			break
		}
	}
	pattern := poly_pattern(name, wc.poly)
	ln(
		o,
		0,
		snake,
		"_read :: proc($",
		t,
		": typeid/",
		pattern,
		", r: ^",
		reader_t,
		tail,
		") -> (value: ",
		t,
		", ok: bool) {",
	)
}

// Opens a read's body and returns its indent. A read of a type with `<type>_destroy` reads in a
// block labelled `read` that it leaves on failure: `read_close` then destroys what it read and
// returns the zero value. (A `defer` can't do it: a deferred change to a named result doesn't
// reach the caller once the results are returned.)
read_open :: proc(wc: ^Wire_Ctx, has_destroy: bool) -> int {
	if !has_destroy {
		return 1
	}
	wc.fail = "break read"
	wc.or_fail = "or_break read"
	ln(wc.o, 1, "read: {")
	return 2
}

// Closes the body `read_open` opened, and the proc.
read_close :: proc(wc: ^Wire_Ctx, has_destroy: bool, destroy: string) {
	if !has_destroy {
		ln(wc.o, 1, "return value, true")
		ln(wc.o, 0, "}")
		return
	}
	ln(wc.o, 2, "return value, true")
	ln(wc.o, 1, "}")
	ln(wc.o, 1, destroy, "(&value)")
	ln(wc.o, 1, "return {}, false")
	ln(wc.o, 0, "}")
	wc.fail = "return"
	wc.or_fail = "or_return"
}

// Where a struct's read starts: `call`, the value of its hand-written `<x>_default`, with the
// read's type parameters and the read's `params`, the default's parameters without a default
// value. "" when it has none.
Read_Start :: struct {
	call:   string,
	params: string,
}

default_start :: proc(wc: ^Wire_Ctx, snake: string) -> (start: Read_Start, ok: bool) {
	pkg := wc.o.pkg
	name := strings.concatenate({snake, "_default"})
	if !seen_by_generated(wc, name) {
		return
	}
	top, found := visible_decl(pkg, name, nil)
	if !found || !top.is_proc {
		return start, true
	}
	lit, is_lit := top.value.derived_expr.(^ast.Proc_Lit)
	if !is_lit {
		return start, true
	}
	fail :: proc(wc: ^Wire_Ctx, top: ^Top_Decl, format: string, args: ..any) {
		error_at(wc.o.pkg, top.source.path, top.pos, format, ..args)
		wc.ok = false
	}
	// The default's leading `$T: typeid` parameters, which take the struct's.
	type_params: [dynamic]string
	args: [dynamic]string
	params: [dynamic]string
	if lit.type.params != nil {
		for field in lit.type.params.list {
			if field.type == nil {
				// `name := value`: a parameter with a default, whose type it infers.
				continue
			}
			_, is_typeid := field.type.derived_expr.(^ast.Typeid_Type)
			if is_typeid && len(args) == 0 && len(params) == 0 {
				for n in field.names {
					if poly, is_poly := n.derived_expr.(^ast.Poly_Type); is_poly {
						append(&type_params, poly.type.name)
					}
				}
				continue
			}
			if field.default_value != nil {
				continue
			}
			use_aliases_in(wc.o, top.source, text_of(top.source, field.type))
			for n in field.names {
				ident := n.derived_expr.(^ast.Ident) or_continue
				append(&args, ident.name)
				append(&params, strings.concatenate({ident.name, ": ", text_of(top.source, field.type)}))
			}
		}
	}
	switch {
	case len(wc.poly) > 0 && len(type_params) != len(wc.poly):
		fail(
			wc,
			top,
			"`%s` takes %d type parameters, but the read of `%s` passes its %d",
			name,
			len(type_params),
			wc.decl.name,
			len(wc.poly),
		)
		return
	case len(wc.poly) == 0 && len(type_params) > 1:
		fail(
			wc,
			top,
			"`%s` takes %d type parameters: the read of `%s` passes only `T`",
			name,
			len(type_params),
			wc.decl.name,
		)
		return
	case len(wc.poly) > 0 && len(params) > 0:
		for p, i in type_params {
			if p != wc.poly[i] {
				fail(
					wc,
					top,
					"`%s`'s type parameters are named `%s` where `%s` has `%s`: name them alike, as the read takes `%s`'s other parameters",
					name,
					p,
					wc.decl.name,
					wc.poly[i],
					name,
				)
				return
			}
		}
	}
	call_args: [dynamic]string
	if len(wc.poly) > 0 {
		append(&call_args, ..wc.poly)
	} else if len(type_params) == 1 {
		append(&call_args, "T")
	}
	append(&call_args, ..args[:])
	start.call = strings.concatenate({name, "(", strings.join(call_args[:], ", "), ")"})
	start.params = strings.join(params[:], ", ")
	return start, true
}

// A container field's procs that a read keeps from the struct's default: the
// type's fields of proc type (its order, and the drop procs of its items),
// which a read of the container leaves nil; and the container's destroy, which
// frees the default's.
Kept_Container :: struct {
	procs:   [dynamic]string,
	destroy: string,
}

container_procs :: proc(wc: ^Wire_Ctx, src: ^Source, type: ^ast.Expr) -> (keep: Kept_Container, found: bool) {
	pkg := wc.o.pkg
	owner := pkg
	alias := ""
	expr := type
	for _ in 0 ..< 16 {
		if call, ok := expr.derived_expr.(^ast.Call_Expr); ok {
			expr = call.expr
		}
		name := ""
		#partial switch e in expr.derived_expr {
		case ^ast.Ident:
			name = e.name
		case ^ast.Selector_Expr:
			base := e.expr.derived_expr.(^ast.Ident) or_return
			imported := pkg.imported[base.name] or_return
			owner = imported
			alias = base.name
			name = e.field.name
		case:
			return
		}
		top := owner.decls[name] or_return
		if top.value == nil {
			return
		}
		if is_alias(top.value) {
			expr = top.value
			continue
		}
		st := top.value.derived_expr.(^ast.Struct_Type) or_return
		for field in st.fields.list {
			if _, is_proc := field.type.derived_expr.(^ast.Proc_Type); !is_proc {
				continue
			}
			for n in field.names {
				ident := n.derived_expr.(^ast.Ident) or_continue
				append(&keep.procs, ident.name)
			}
		}
		if len(keep.procs) == 0 {
			return
		}
		destroy := strings.concatenate({odin_snake(name), "_destroy"})
		if d, has := owner.decls[destroy]; has && d.is_proc {
			if alias != "" {
				use_alias(wc.o, alias)
				destroy = strings.concatenate({alias, ".", destroy})
			}
			keep.destroy = destroy
		}
		return keep, true
	}
	return
}

// Reads a container field into a local, gives it the default's procs, frees the default's
// container and stores the local.
read_kept_container :: proc(
	wc: ^Wire_Ctx,
	src: ^Source,
	f: Wire_Field,
	lv: string,
	keep: Kept_Container,
	indent: int,
) {
	o := wc.o
	local := strings.concatenate({"field", itoa(wc.serial)})
	wc.serial += 1
	ln(o, indent, "{")
	ln(o, indent + 1, local, ": type_of(", lv, ")")
	read_value(wc, src, local, f.field.type, 0, indent + 1)
	for p in keep.procs {
		ln(o, indent + 1, local, ".", p, " = ", lv, ".", p)
	}
	if keep.destroy != "" {
		ln(o, indent + 1, keep.destroy, "(&", lv, ")")
	}
	ln(o, indent + 1, lv, " = ", local)
	ln(o, indent, "}")
}

emit_attr :: proc(o: ^Out, attr: string) {
	if attr != "" {
		ln(o, 0, attr)
	}
}

// An enum's members, and whether any has an explicit value.
enum_members :: proc(t: ^ast.Enum_Type) -> (names: []^ast.Ident, explicit: bool) {
	list: [dynamic]^ast.Ident
	for field in t.fields {
		#partial switch f in field.derived_expr {
		case ^ast.Ident:
			append(&list, f)
		case ^ast.Field_Value:
			name := f.field.derived_expr.(^ast.Ident) or_continue
			append(&list, name)
			explicit = true
		}
	}
	return list[:], explicit
}

emit_wire_enum :: proc(wc: ^Wire_Ctx, t: ^ast.Enum_Type) {
	o := wc.o
	decl := wc.decl
	snake := odin_snake(decl.name)
	attr := private_attribute(decl.visibility, decl.source.is_test)
	members, explicit := enum_members(t)
	start_decl(o, strings.concatenate({snake, "_write"}))
	emit_attr(o, attr)
	ln(o, 0, snake, "_write :: proc(self: ^", decl.name, ", w: ^", api(o, .Wire, "Writer"), ") {")
	if !explicit {
		ln(o, 1, api(o, .Wire, "write_tag"), "(w, u32(self^))")
	} else {
		ln(o, 1, "switch self^ {")
		for m, i in members {
			ln(o, 1, "case .", m.name, ":")
			ln(o, 2, api(o, .Wire, "write_tag"), "(w, ", itoa(i), ")")
		}
		ln(o, 1, "}")
	}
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
		decl.name,
		" {",
	)
	ln(o, 1, "tag := ", api(o, .Wire, "reader_tag"), "(r) or_return")
	if !explicit {
		ln(o, 1, "if tag >= ", itoa(len(members)), " {")
		ln(o, 2, api(o, .Wire, "reader_fail_tag"), "(r)")
		ln(o, 2, "return")
		ln(o, 1, "}")
		ln(o, 1, "return T(tag), true")
	} else {
		ln(o, 1, "switch tag {")
		for m, i in members {
			ln(o, 1, "case ", itoa(i), ":")
			ln(o, 2, "value = .", m.name)
		}
		ln(o, 1, "case:")
		ln(o, 2, api(o, .Wire, "reader_fail_tag"), "(r)")
		ln(o, 2, "return")
		ln(o, 1, "}")
		ln(o, 1, "return value, true")
	}
	ln(o, 0, "}")
}

Variant_Kind :: enum {
	Payload,
	Struct,
	Distinct,
	// `^T // Owned.`, which writes its `T`.
	Box,
}

Variant :: struct {
	type_text:  string,
	kind:       Variant_Kind,
	type:       ^ast.Expr, // the payload, the distinct's base, or the box's `T`
	source:     ^Source,
	fields:     []Wire_Field, // a struct variant's
	rust_index: int,
	// A payload's `// wire:"with=p"`.
	with:       string,
	// `// wire:"when=<FEATURE>"`: the constant that a build without the variant's
	// procs has as false.
	when_:      string,
}

// The text of the line comment on `line` of `src`, without its `//`; "" when there is none.
line_comment_on :: proc(src: ^Source, line: int) -> string {
	for group in src.file.comments {
		for tok in group.list {
			if tok.pos.line == line && strings.has_prefix(tok.text, "//") {
				return strings.trim_space(tok.text[2:])
			}
		}
	}
	return ""
}

// The `wire:"with=p"` and the `wire:"when=FEATURE"` of a union variant's line comment,
// empty without one.
variant_options :: proc(wc: ^Wire_Ctx, src: ^Source, v: ^ast.Expr) -> (with, when_: string, ok: bool) {
	comment := line_comment_on(src, v.pos.line)
	at := strings.index(comment, "wire:\"")
	if at < 0 {
		return "", "", true
	}
	rest := comment[at + len("wire:\""):]
	end := strings.index_byte(rest, '"')
	option := end < 0 ? "" : strings.trim_space(rest[:end])
	key, _, argument := strings.partition(option, "=")
	argument = strings.trim_space(argument)
	switch key = strings.trim_space(key); {
	case key == "with" && argument != "":
		return argument, "", true
	case key == "when" && argument != "":
		return "", argument, true
	}
	wire_fail(
		wc,
		src,
		v,
		"a union variant takes `// wire:\"with=<prefix>\"` or `// wire:\"when=<FEATURE>\"`, not `wire:\"%s\"`",
		option,
	)
	return
}

union_variants :: proc(wc: ^Wire_Ctx, t: ^ast.Union_Type, has_destroy: bool) -> (variants: []Variant) {
	list: [dynamic]Variant
	o := wc.o
	decl := wc.decl
	src := decl.source
	n := len(t.variants)
	k := decl.default_index
	if k >= n {
		error_at(o.pkg, src.path, decl.marker_pos, "`default_index = %d` but `%s` has %d variants", k, decl.name, n)
		wc.ok = false
		k = 0
	}
	prefix := strings.concatenate({decl.name, "_"})
	for v, i in t.variants {
		// The procs' `case`s spell the variant as the union does.
		use_aliases_in(o, src, text_of(src, v))
		variant := Variant {
			type_text = text_of(src, v),
			kind      = .Payload,
			type      = v,
			source    = src,
		}
		switch {
		case i == 0:
			variant.rust_index = k
		case i <= k:
			variant.rust_index = i - 1
		case:
			variant.rust_index = i
		}
		variant.with, variant.when_ = variant_options(wc, src, v) or_continue
		if variant.with != "" {
			append(&list, variant)
			continue
		}
		if pointer, ok := v.derived_expr.(^ast.Pointer_Type); ok {
			switch {
			case !strings.contains(line_comment_on(src, v.pos.line), "Owned"):
				wire_fail(
					wc,
					src,
					v,
					"a `^T` variant is owned, and marked `// Owned.`; a shared or a borrowed one needs `// wire:\"with=<prefix>\"`",
				)
			case !has_destroy && !decl.wire_arena:
				wire_fail(
					wc,
					src,
					v,
					"a union with a `^T` variant needs `%s_destroy`, which frees the box a failed read made",
					odin_snake(decl.name),
				)
			}
			variant.kind = .Box
			variant.type = pointer.elem
			append(&list, variant)
			continue
		}
		// `<Union>_<Variant>`, or `<Union>_<Variant>(S)` for a polymorphic variant struct.
		name_expr := v
		call, is_call := v.derived_expr.(^ast.Call_Expr)
		if is_call {
			name_expr = call.expr
		}
		if ident, is_ident := name_expr.derived_expr.(^ast.Ident); is_ident && strings.has_prefix(ident.name, prefix) {
			if top, found := visible_decl(o.pkg, ident.name, src); found && top.value != nil {
				#partial switch vt in top.value.derived_expr {
				case ^ast.Struct_Type:
					variant.kind = .Struct
					variant.source = top.source
					variant.fields = struct_fields(wc, top.source, vt)
				case ^ast.Distinct_Type:
					if is_call {
						break
					}
					variant.kind = .Distinct
					variant.source = top.source
					variant.type = vt.type
				}
			}
		}
		append(&list, variant)
	}
	return list[:]
}

emit_wire_union :: proc(wc: ^Wire_Ctx, t: ^ast.Union_Type, has_destroy: bool, destroy: string) {
	o := wc.o
	decl := wc.decl
	snake := odin_snake(decl.name)
	attr := private_attribute(decl.visibility, decl.source.is_test)
	wc.poly = poly_names(t.poly_params)
	optional := t.kind != .no_nil
	if t.kind != .Normal && t.kind != .no_nil {
		error_at(
			o.pkg,
			decl.source.path,
			decl.marker_pos,
			"a `derive(Wire)` union is `#no_nil`, or plain where nil is a value",
		)
		return
	}
	variants := union_variants(wc, t, has_destroy)
	if !wc.ok {
		return
	}
	start_decl(o, strings.concatenate({snake, "_write"}))
	emit_attr(o, attr)
	ln(
		o,
		0,
		snake,
		"_write :: proc(self: ^",
		poly_pattern(decl.name, wc.poly),
		", w: ^",
		api(o, .Wire, "Writer"),
		") {",
	)
	if optional {
		ln(o, 1, "if self^ == nil {")
		ln(o, 2, api(o, .Wire, "writer_push"), "(w, 0)")
		ln(o, 2, "return")
		ln(o, 1, "}")
		ln(o, 1, api(o, .Wire, "writer_push"), "(w, 1)")
	}
	ln(o, 1, "switch &v in self {")
	for v in variants {
		ln(o, 1, "case ", v.type_text, ":")
		indent := 2
		if v.when_ != "" {
			ln(o, indent, "when ", v.when_, " {")
			indent += 1
		}
		ln(o, indent, api(o, .Wire, "write_tag"), "(w, ", itoa(v.rust_index), ")")
		switch {
		case v.with != "":
			use_qualifier_of(o, v.with)
			ln(o, indent, v.with, "_write(&v, w)")
		case v.kind == .Struct:
			for f in v.fields {
				write_field(wc, v.source, f, strings.concatenate({"v.", f.name}), indent)
			}
		case v.kind == .Distinct:
			base := strings.concatenate({"(^", text_of(v.source, v.type), ")(&v)^"})
			write_value(wc, v.source, base, v.type, 0, indent)
		case v.kind == .Box:
			// `v` is the box, and `v^` the value that is written.
			write_value(wc, v.source, "v^", v.type, 0, indent)
		case:
			write_value(wc, v.source, "v", v.type, 0, indent)
		}
		if v.when_ != "" {
			ln(o, indent - 1, "}")
		}
	}
	ln(o, 1, "}")
	ln(o, 0, "}")
	start_decl(o, strings.concatenate({snake, "_read"}))
	emit_attr(o, attr)
	emit_read_header(wc, snake, api(o, .Wire, "Reader"), "")
	indent := read_open(wc, has_destroy)
	if optional {
		ln(o, indent, "switch ", api(o, .Wire, "reader_byte"), "(r) ", wc.or_fail, " {")
		ln(o, indent, "case 0:")
		ln(o, indent + 1, "return nil, true")
		ln(o, indent, "case 1:")
		ln(o, indent, "case:")
		ln(o, indent + 1, api(o, .Wire, "reader_fail"), "(r, \"invalid option\")")
		ln(o, indent + 1, wc.fail)
		ln(o, indent, "}")
	}
	ln(o, indent, "switch ", api(o, .Wire, "reader_tag"), "(r) ", wc.or_fail, " {")
	for index in 0 ..< len(variants) {
		v: Variant
		for candidate in variants {
			if candidate.rust_index == index {
				v = candidate
			}
		}
		ln(o, indent, "case ", itoa(index), ":")
		if v.when_ == "" {
			emit_read_variant(wc, v, indent + 1)
			continue
		}
		ln(o, indent + 1, "when ", v.when_, " {")
		emit_read_variant(wc, v, indent + 2)
		ln(o, indent + 1, "} else {")
		ln(o, indent + 2, api(o, .Wire, "reader_fail_tag"), "(r)")
		ln(o, indent + 2, wc.fail)
		ln(o, indent + 1, "}")
	}
	ln(o, indent, "case:")
	ln(o, indent + 1, api(o, .Wire, "reader_fail_tag"), "(r)")
	ln(o, indent + 1, wc.fail)
	ln(o, indent, "}")
	read_close(wc, has_destroy, destroy)
}

// The read of a union's variant into `value`.
emit_read_variant :: proc(wc: ^Wire_Ctx, v: Variant, indent: int) {
	o := wc.o
	if v.kind == .Box && v.with == "" {
		// The box is the union's before it is filled, so a failed read frees it.
		elem := text_of(v.source, v.type)
		use_aliases_in(o, v.source, elem)
		ln(o, indent, "variant := new(", elem, ")")
		ln(o, indent, "value = variant")
		read_value(wc, v.source, "variant^", v.type, 0, indent)
		return
	}
	ln(o, indent, "variant: ", v.type_text)
	ln(o, indent, "value = variant")
	if v.with == "" && v.kind == .Struct && !has_read_fields(v.fields) {
		return
	}
	ln(o, indent, "if v, is := &value.(", v.type_text, "); is {")
	if v.with != "" {
		use_qualifier_of(o, v.with)
		ln(o, indent + 1, "v^ = ", v.with, "_read(type_of(v^), r) ", wc.or_fail)
		ln(o, indent, "}")
		return
	}
	#partial switch v.kind {
	case .Struct:
		for f in v.fields {
			read_field(wc, v.source, f, strings.concatenate({"v.", f.name}), indent + 1)
		}
	case .Distinct:
		read_value(
			wc,
			v.source,
			strings.concatenate({"(^", text_of(v.source, v.type), ")(v)^"}),
			v.type,
			0,
			indent + 1,
		)
	case .Payload:
		read_value(wc, v.source, "v^", v.type, 0, indent + 1)
	}
	ln(o, indent, "}")
}

// Whether reading these fields reads or sets anything.
has_read_fields :: proc(fields: []Wire_Field) -> bool {
	for f in fields {
		if !f.skip || f.default != "" {
			return true
		}
	}
	return false
}
