package mln_tools_derive_gen

// Reading a package: parsing its files, its markers, tags and impls.

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:slice"
import "core:strings"

// A file to analyze: its path and contents.
Input :: struct {
	path: string,
	src:  string,
}

// Whether a file name is one this tool writes.
is_output_name :: proc(name: string) -> bool {
	return strings.has_suffix(name, "_derived.odin") || strings.has_suffix(name, "_traits_generated.odin")
}

// The `.odin` files of `dir` this tool reads, by name. Outputs are left out.
read_package_inputs :: proc(
	dir: string,
	diags: ^[dynamic]Diag,
) -> (
	inputs: [dynamic]Input,
	outputs: [dynamic]string,
	ok: bool,
) {
	entries, err := os.read_all_directory_by_path(dir, context.allocator)
	if err != nil {
		append(diags, Diag{path = dir, message = fmt.aprintf("cannot read the directory: %v", err)})
		return
	}
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	for entry in entries {
		if entry.type == .Directory || !strings.has_suffix(entry.name, ".odin") {
			continue
		}
		path := join(dir, entry.name)
		if is_output_name(entry.name) {
			append(&outputs, path)
			continue
		}
		data, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			append(diags, Diag{path = path, message = fmt.aprintf("cannot read the file: %v", read_err)})
			return
		}
		append(&inputs, Input{path, string(data)})
	}
	return inputs, outputs, true
}

// The path from the root, with `/` on every system.
absolute_path :: proc(path: string) -> (absolute: string, err: os.Error) {
	absolute = os.get_absolute_path(path, context.allocator) or_return
	return os.replace_path_separators(absolute, '/', context.allocator)
}

join :: proc(dir, name: string) -> string {
	if dir == "" || dir == "." {
		return name
	}
	if strings.has_suffix(dir, "/") {
		return strings.concatenate({dir, name})
	}
	return strings.concatenate({dir, "/", name})
}

@(thread_local)
@(private)
parse_sink: ^[dynamic]Diag

parse_error_handler :: proc(pos: tokenizer.Pos, format: string, args: ..any) {
	if parse_sink != nil {
		append(parse_sink, Diag{pos.file, pos.line, pos.column, fmt.aprintf(format, ..args)})
	}
}

parse_warning_handler :: proc(pos: tokenizer.Pos, format: string, args: ..any) {}

error_at :: proc(pkg: ^Package, path: string, pos: tokenizer.Pos, format: string, args: ..any) {
	append(pkg.diags, Diag{path, pos.line, pos.column, fmt.aprintf(format, ..args)})
}

text_of :: proc(src: ^Source, node: ^ast.Node) -> string {
	return src.src[node.pos.offset:node.end.offset]
}

// Parses and reads the markers of the files of one package. `root` is the `mln` collection's
// directory ("" leaves imports unread); `cache` holds the imported packages read so far.
analyze :: proc(
	dir: string,
	inputs: []Input,
	root: string,
	cache: ^map[string]^Package,
	diags: ^[dynamic]Diag,
	read_imports := true,
) -> ^Package {
	pkg := new(Package)
	pkg.dir = dir
	pkg.root = root
	pkg.diags = diags
	for input in inputs {
		src := new(Source)
		src.path = input.path
		src.name = base_name(input.path)
		src.src = input.src
		src.file = new(ast.File)
		src.file.src = input.src
		src.file.fullpath = input.path
		p := parser.default_parser()
		p.err = parse_error_handler
		p.warn = parse_warning_handler
		before := len(diags)
		previous := parse_sink
		parse_sink = diags
		parsed := parser.parse_file(&p, src.file)
		parse_sink = previous
		if !parsed || len(diags) > before {
			if len(diags) == before {
				append(diags, Diag{path = input.path, line = 1, column = 1, message = "does not parse"})
			}
			pkg.parse_failed = true
			continue
		}
		if pkg.clause == "" {
			pkg.clause = src.file.pkg_name
		} else if src.file.pkg_name != pkg.clause {
			error_at(
				pkg,
				src.path,
				src.file.pkg_token.pos,
				"package `%s` here, `%s` in the other files",
				src.file.pkg_name,
				pkg.clause,
			)
			pkg.parse_failed = true
			continue
		}
		read_file_tags(src)
		read_imports_of(src)
		append(&pkg.sources, src)
	}
	for src in pkg.sources {
		read_decls(pkg, src)
	}
	read_union_impls(pkg)
	if read_imports {
		read_foreign(pkg, cache)
	}
	return pkg
}

base_name :: proc(path: string) -> string {
	i := strings.last_index_byte(path, '/')
	return path[i + 1:]
}

read_file_tags :: proc(src: ^Source) {
	for tag in src.file.tags {
		text := strings.trim_space(strings.trim_prefix(tag.text, "#+"))
		word, _, rest := strings.partition(text, " ")
		switch word {
		case "test":
			src.is_test = true
		case "private":
			src.visibility = strings.trim_space(rest) == "file" ? .File : .Package
		case "build":
			append(&src.build_tags, tag.text)
		}
	}
}

read_imports_of :: proc(src: ^Source) {
	for imp in src.file.imports {
		path := strings.trim(imp.relpath.text, "\"`")
		alias := imp.name.text
		explicit := alias != ""
		if alias == "" {
			_, _, after := strings.partition(path, ":")
			if after == "" {
				after = path
			}
			alias = after[strings.last_index_byte(after, '/') + 1:]
		}
		append(&src.imports, Import{alias, path, imp.pos, explicit})
	}
}

// The visibility an attribute list gives, or the file's.
decl_visibility :: proc(src: ^Source, attributes: []^ast.Attribute) -> Visibility {
	for attr in attributes {
		for elem in attr.elems {
			#partial switch e in elem.derived_expr {
			case ^ast.Ident:
				if e.name == "private" {
					return .Package
				}
			case ^ast.Field_Value:
				if name, ok := e.field.derived_expr.(^ast.Ident); ok && name.name == "private" {
					value := strings.trim(text_of(src, e.value), "\"")
					return value == "file" ? .File : .Package
				}
			}
		}
	}
	return src.visibility
}

read_decls :: proc(pkg: ^Package, src: ^Source) {
	docs_seen: map[^ast.Comment_Group]bool
	defer delete(docs_seen)
	for stmt in src.file.decls {
		read_stmt(pkg, src, stmt, false, &docs_seen)
	}
	// A marker anywhere but directly above a top-level declaration.
	for group in src.file.comments {
		if group in docs_seen {
			continue
		}
		for tok in group.list {
			line := marker_text(tok.text) or_continue
			error_at(
				pkg,
				src.path,
				tok.pos,
				"`%s` is a marker only in the comment block directly above a top-level declaration",
				line,
			)
		}
	}
}

// The marker on a comment line, if it is one: a line that starts `derive(` or `impl(` and
// ends where those parentheses close (or never closes them, a malformed marker). A line that
// goes on after them is prose.
marker_text :: proc(comment: string) -> (line: string, ok: bool) {
	if !strings.has_prefix(comment, "//") {
		return
	}
	line = strings.trim_space(comment[2:])
	if !strings.has_prefix(line, "derive(") && !strings.has_prefix(line, "impl(") {
		return
	}
	depth := 0
	for c, i in line {
		switch c {
		case '(':
			depth += 1
		case ')':
			depth -= 1
			if depth == 0 {
				return line, i == len(line) - 1
			}
		}
	}
	return line, true
}

// The declaration of `name` that the code of `from` sees: the file's own private one, else the
// package's. A nil `from` is a generated file, which sees no file's private ones.
visible_decl :: proc(pkg: ^Package, name: string, from: ^Source) -> (top: ^Top_Decl, found: bool) {
	first := pkg.decls[name] or_return
	for decl := first; decl != nil; decl = decl.hidden {
		if decl.visibility == .File && decl.source == from {
			return decl, true
		}
	}
	if first.visibility == .File {
		return
	}
	return first, true
}

read_stmt :: proc(
	pkg: ^Package,
	src: ^Source,
	stmt: ^ast.Stmt,
	in_when: bool,
	docs_seen: ^map[^ast.Comment_Group]bool,
) {
	#partial switch s in stmt.derived_stmt {
	case ^ast.When_Stmt:
		read_stmt(pkg, src, s.body, true, docs_seen)
		if s.else_stmt != nil {
			read_stmt(pkg, src, s.else_stmt, true, docs_seen)
		}
	case ^ast.Block_Stmt:
		for inner in s.stmts {
			read_stmt(pkg, src, inner, in_when, docs_seen)
		}
	case ^ast.Value_Decl:
		read_value_decl(pkg, src, s, in_when, docs_seen)
	}
}

read_value_decl :: proc(
	pkg: ^Package,
	src: ^Source,
	value: ^ast.Value_Decl,
	in_when: bool,
	docs_seen: ^map[^ast.Comment_Group]bool,
) {
	visibility := decl_visibility(src, value.attributes[:])
	for name_expr, i in value.names {
		name := name_expr.derived_expr.(^ast.Ident) or_continue
		if name.name == "_" {
			continue
		}
		top := new(Top_Decl)
		top^ = {
			name       = name.name,
			source     = src,
			pos        = name.pos,
			visibility = visibility,
		}
		if !value.is_mutable && len(value.values) == len(value.names) {
			top.value = value.values[i]
			#partial switch _ in top.value.derived_expr {
			case ^ast.Proc_Lit, ^ast.Proc_Group:
				top.is_proc = true
			}
		}
		first, declared := pkg.decls[name.name]
		switch {
		case !declared:
			pkg.decls[name.name] = top
		case first.visibility == .File && visibility != .File:
			top.hidden = first
			pkg.decls[name.name] = top
		case:
			for first.hidden != nil {
				first = first.hidden
			}
			first.hidden = top
		}
	}
	if value.docs == nil {
		return
	}
	docs_seen[value.docs] = true
	for tok in value.docs.list {
		line := marker_text(tok.text) or_continue
		if in_when {
			error_at(
				pkg,
				src.path,
				tok.pos,
				"a marker can't be inside a `when`: move the declaration to file scope (a gated file uses `#+build`)",
			)
			continue
		}
		if len(value.names) != 1 || len(value.values) != 1 || value.is_mutable {
			error_at(pkg, src.path, tok.pos, "a marker belongs above a single constant declaration (`Name :: ..`)")
			continue
		}
		name := value.names[0].derived_expr.(^ast.Ident) or_continue
		if strings.has_prefix(line, "impl(") {
			read_impl_marker(pkg, src, value, name.name, line, tok.pos)
		} else {
			read_derive_marker(pkg, src, value, name.name, visibility, line, tok.pos)
		}
	}
}

// The items of a marker `head(item, item(args), ..)`: each name and its arguments' text.
Marker_Item :: struct {
	name:     string,
	args:     string,
	has_args: bool,
}

split_marker :: proc(line: string, head: string) -> (items: []Marker_Item, ok: bool) {
	list: [dynamic]Marker_Item
	if !strings.has_prefix(line, head) || !strings.has_suffix(line, ")") {
		return nil, false
	}
	body := line[len(head) + 1:len(line) - 1]
	depth := 0
	start := 0
	parts: [dynamic]string
	for i := 0; i < len(body); i += 1 {
		switch body[i] {
		case '(':
			depth += 1
		case ')':
			depth -= 1
			if depth < 0 {
				return nil, false
			}
		case ',':
			if depth == 0 {
				append(&parts, body[start:i])
				start = i + 1
			}
		}
	}
	if depth != 0 {
		return nil, false
	}
	append(&parts, body[start:])
	for part in parts {
		item := strings.trim_space(part)
		if item == "" {
			return nil, false
		}
		open := strings.index_byte(item, '(')
		if open < 0 {
			if !is_identifier(item) {
				return nil, false
			}
			append(&list, Marker_Item{name = item})
			continue
		}
		if !strings.has_suffix(item, ")") || !is_identifier(strings.trim_space(item[:open])) {
			return nil, false
		}
		append(
			&list,
			Marker_Item{strings.trim_space(item[:open]), strings.trim_space(item[open + 1:len(item) - 1]), true},
		)
	}
	return list[:], true
}

is_identifier :: proc(s: string) -> bool {
	if s == "" {
		return false
	}
	for c, i in s {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '_':
		case '0' ..= '9':
			if i == 0 {
				return false
			}
		case:
			return false
		}
	}
	return true
}

derive_from_name :: proc(name: string) -> (derive: Derive, ok: bool) {
	for derive_name, d in derive_names {
		if derive_name == name {
			return d, true
		}
	}
	return
}

read_derive_marker :: proc(
	pkg: ^Package,
	src: ^Source,
	value: ^ast.Value_Decl,
	name: string,
	visibility: Visibility,
	line: string,
	pos: tokenizer.Pos,
) {
	items, ok := split_marker(line, "derive")
	if !ok {
		error_at(pkg, src.path, pos, "malformed marker `%s`: expected `derive(Name, ..)`", line)
		return
	}
	decl := pkg.types[name]
	if decl == nil {
		decl = new(Type_Decl)
		decl^ = {
			name       = name,
			source     = src,
			decl       = value,
			value      = value.values[0],
			visibility = visibility,
			pos        = value.names[0].pos,
			marker_pos = pos,
		}
		pkg.types[name] = decl
		append(&src.derived, decl)
	}
	for item in items {
		d, known := derive_from_name(item.name)
		if !known {
			error_at(
				pkg,
				src.path,
				pos,
				"unknown derive `%s`: expected `Wire`, `PropertySet`, `Debug`, `UniformBlock` or `PaintPropertyBinders`",
				item.name,
			)
			continue
		}
		if d in decl.derives {
			error_at(pkg, src.path, pos, "a second `%s`", item.name)
			continue
		}
		decl.derives += {d}
		switch d {
		case .Wire:
			if item.args == "arena" {
				decl.wire_arena = true
			} else if item.has_args {
				key, _, number := strings.partition(item.args, "=")
				index, parsed := parse_int(strings.trim_space(number))
				if strings.trim_space(key) != "default_index" || !parsed {
					error_at(pkg, src.path, pos, "expected `Wire`, `Wire(default_index = <n>)` or `Wire(arena)`")
				}
				decl.default_index = index
			}
		case .Property_Set:
			read_scope(pkg, src, decl, item, pos)
		case .Paint_Property_Binders:
			decl.binders_props = item.args
			if comma := strings.last_index_byte(item.args, ','); comma >= 0 {
				format := strings.trim_space(item.args[comma + 1:])
				if format == "rows" || format == "fixed_rows" {
					decl.binders_props = strings.trim_space(item.args[:comma])
					decl.binders_format = .Rows if format == "rows" else .Fixed_Rows
				}
			}
			if !item.has_args || decl.binders_props == "" {
				error_at(
					pkg,
					src.path,
					pos,
					"expected `PaintPropertyBinders(<paint properties type>)`, with `rows` or `fixed_rows` after the type",
				)
			}
		case .Json:
			if !item.has_args {
				continue
			}
			key, _, member := strings.partition(item.args, "=")
			member = strings.trim_space(member)
			switch {
			case strings.trim_space(key) == "tag" && is_identifier(member):
				decl.json_tag = member
			case item.args == "deny_unknown":
				decl.json_deny_unknown = true
			case:
				error_at(pkg, src.path, pos, "expected `Json`, `Json(tag = <member>)` or `Json(deny_unknown)`")
			}
		case .Debug, .Uniform_Block:
			if item.has_args {
				error_at(pkg, src.path, pos, "`%s` takes no arguments", item.name)
			}
		}
	}
	if .Paint_Property_Binders in decl.derives && .Wire in decl.derives {
		error_at(pkg, src.path, pos, "`PaintPropertyBinders` derives `Wire` itself")
	}
	if visibility == .File {
		error_at(
			pkg,
			src.path,
			decl.pos,
			"a derived type can't be `@(private = \"file\")`: the generated file must see it (use `@(private)`)",
		)
	}
}

read_scope :: proc(pkg: ^Package, src: ^Source, decl: ^Type_Decl, item: Marker_Item, pos: tokenizer.Pos) {
	if !item.has_args {
		error_at(
			pkg,
			src.path,
			decl.pos,
			"a property set needs `derive(PropertySet(paint))` or `derive(PropertySet(layout))`",
		)
		return
	}
	for arg in strings.split(item.args, ",", context.temp_allocator) {
		scope: Scope
		switch strings.trim_space(arg) {
		case "paint":
			scope = .Paint
		case "layout":
			scope = .Layout
		case:
			error_at(pkg, src.path, pos, "expected `paint` or `layout`, not `%s`", strings.trim_space(arg))
			continue
		}
		if _, given := decl.scope.?; given {
			error_at(pkg, src.path, pos, "a second `paint` or `layout`")
			continue
		}
		decl.scope = scope
	}
}

parse_int :: proc(s: string) -> (n: int, ok: bool) {
	if s == "" {
		return
	}
	for c in s {
		if c < '0' || c > '9' {
			return 0, false
		}
		n = n * 10 + int(c - '0')
	}
	return n, true
}

// The traits of JSON, whose impls are hand-written `<type>_to_json` /
// `<type>_from_json` procs: their groups are named for those procs, not
// `serialize_to_json`.
Serde_Group :: struct {
	trait, group: string,
}
SERDE_GROUPS :: []Serde_Group{{"Serialize", "to_json"}, {"Deserialize", "from_json"}}

read_impl_marker :: proc(
	pkg: ^Package,
	src: ^Source,
	value: ^ast.Value_Decl,
	name: string,
	line: string,
	pos: tokenizer.Pos,
) {
	items, ok := split_marker(line, "impl")
	if !ok || len(items) < 1 || len(items) > 2 || items[0].has_args || (len(items) == 2 && items[1].has_args) {
		error_at(pkg, src.path, pos, "malformed marker `%s`: expected `impl(Trait)` or `impl(Trait, method)`", line)
		return
	}
	lit, is_proc := value.values[0].derived_expr.(^ast.Proc_Lit)
	if !is_proc {
		error_at(pkg, src.path, pos, "`impl(..)` marks a proc")
		return
	}
	trait := items[0].name
	trait_snake := snake_case(trait)
	type_key, prefix, type_ok := impl_type(pkg, src, lit, pos)
	if !type_ok {
		return
	}
	method: string
	if len(items) == 2 {
		method = items[1].name
	} else {
		if !strings.has_prefix(name, prefix) || len(name) == len(prefix) {
			error_at(
				pkg,
				src.path,
				pos,
				"can't find the method of `%s`: it should be `%s<method>`, or name it: `impl(%s, <method>)`",
				name,
				prefix,
				trait,
			)
			return
		}
		method = name[len(prefix):]
		if strings.has_prefix(method, strings.concatenate({trait_snake, "_"}, context.temp_allocator)) {
			method = method[len(trait_snake) + 1:]
		}
	}
	group := method == trait_snake ? method : strings.concatenate({trait_snake, "_", method})
	for serde in SERDE_GROUPS {
		if trait != serde.trait {
			continue
		}
		if method != serde.group {
			error_at(
				pkg,
				src.path,
				pos,
				"`impl(%s)` marks `<type>_%s`, the group `%s`, not `%s`",
				trait,
				serde.group,
				serde.group,
				name,
			)
			return
		}
		group = serde.group
	}
	append(&pkg.impls, Impl{group, name, type_key, variant_bound(lit) != nil})
	if trait == "ValueConverter" && method == "interpolated" {
		if constant, known := bool_body(lit); known {
			pkg.interpolated[type_key] = constant
		}
	}
}

// The type an impl is for: its text (spaces removed) and its procs' name prefix.
impl_type :: proc(
	pkg: ^Package,
	src: ^Source,
	lit: ^ast.Proc_Lit,
	pos: tokenizer.Pos,
) -> (
	key: string,
	prefix: string,
	ok: bool,
) {
	params := lit.type.params
	if params == nil || len(params.list) == 0 {
		error_at(pkg, src.path, pos, "an impl proc takes the type's value or `$T: typeid` first")
		return
	}
	first := params.list[0]
	type_expr := first.type
	if typeid_type, is_typeid := first.type.derived_expr.(^ast.Typeid_Type); is_typeid && len(first.names) > 0 {
		poly, is_poly := first.names[0].derived_expr.(^ast.Poly_Type)
		if !is_poly {
			error_at(pkg, src.path, pos, "an impl proc takes the type's value or `$T: typeid` first")
			return
		}
		type_expr = nil
		for clause in lit.where_clauses {
			bin := clause.derived_expr.(^ast.Binary_Expr) or_continue
			left := bin.left.derived_expr.(^ast.Ident) or_continue
			if bin.op.text == "==" && left.name == poly.type.name {
				type_expr = bin.right
			}
		}
		if type_expr == nil {
			type_expr = variant_bound(lit)
		}
		if type_expr == nil {
			type_expr = typeid_type.specialization
		}
		if type_expr == nil {
			error_at(
				pkg,
				src.path,
				pos,
				"an impl proc that takes `$%s: typeid` needs `where %s == <type>`, `where intrinsics.type_is_variant_of(<union>, %s)` or `$%s: typeid/<type>`",
				poly.type.name,
				poly.type.name,
				poly.type.name,
				poly.type.name,
			)
			return
		}
	} else {
		if pointer, is_pointer := type_expr.derived_expr.(^ast.Pointer_Type); is_pointer {
			type_expr = pointer.elem
		}
		if _, is_poly := type_expr.derived_expr.(^ast.Poly_Type); is_poly {
			if bound := variant_bound(lit); bound != nil {
				type_expr = bound
			}
		}
	}
	snake, snake_ok := type_snake(type_expr)
	if !snake_ok {
		error_at(
			pkg,
			src.path,
			pos,
			"can't name the type `%s` of this impl: name the method, `impl(Trait, method)`",
			text_of(src, type_expr),
		)
		return
	}
	key, _ = strings.remove_all(text_of(src, type_expr), " ")
	return key, strings.concatenate({snake, "_"}), true
}

// The union `U` of a proc's clause `where intrinsics.type_is_variant_of(U, E)`: the proc is for each of
// the union's types.
variant_bound :: proc(lit: ^ast.Proc_Lit) -> ^ast.Expr {
	for clause in lit.where_clauses {
		call := clause.derived_expr.(^ast.Call_Expr) or_continue
		selector := call.expr.derived_expr.(^ast.Selector_Expr) or_continue
		if selector.field.name == "type_is_variant_of" && len(call.args) == 2 {
			return call.args[0]
		}
	}
	return nil
}

// Notes the impls of a union's types under each of them.
read_union_impls :: proc(pkg: ^Package) {
	for impl in pkg.impls {
		if !impl.for_variants {
			continue
		}
		top := pkg.decls[impl.type_key]
		if top == nil || top.value == nil {
			continue
		}
		types := top.value.derived_expr.(^ast.Union_Type) or_continue
		constant, known := pkg.interpolated[impl.type_key]
		for variant in types.variants {
			type := text_of(top.source, variant)
			pkg.union_impls[{impl.group, type}] = impl.name
			if known {
				pkg.interpolated[type] = constant
			}
		}
	}
}

// `return true` or `return false`, the whole body.
bool_body :: proc(lit: ^ast.Proc_Lit) -> (value: bool, ok: bool) {
	block := lit.body.derived_stmt.(^ast.Block_Stmt) or_return
	if len(block.stmts) != 1 {
		return
	}
	ret := block.stmts[0].derived_stmt.(^ast.Return_Stmt) or_return
	if len(ret.results) != 1 {
		return
	}
	ident := ret.results[0].derived_expr.(^ast.Ident) or_return
	return ident.name == "true", ident.name == "true" || ident.name == "false"
}

// Reads the packages that the hand-written non-test files import from `mln:` (when the
// collection root is known) or by a relative path.
read_foreign :: proc(pkg: ^Package, cache: ^map[string]^Package) {
	for src in pkg.sources {
		if src.is_test {
			continue
		}
		for imp in src.imports {
			if imp.alias in pkg.imported {
				continue
			}
			dir := import_dir(pkg.dir, pkg.root, imp.path)
			if dir == "" || dir == pkg.dir {
				continue
			}
			imported, cached := cache[dir]
			if !cached {
				imported_diags := new([dynamic]Diag)
				inputs, _, read_ok := read_package_inputs(dir, imported_diags)
				if read_ok {
					imported = analyze(dir, inputs[:], pkg.root, cache, imported_diags, read_imports = false)
				} else {
					imported = new(Package)
					imported.dir = dir
					imported.diags = imported_diags
					imported.parse_failed = true
				}
				cache[dir] = imported
			}
			if imported.parse_failed {
				first := len(imported.diags) > 0 ? diag_string(imported.diags[0]) : "no files"
				append(
					pkg.diags,
					Diag {
						src.path,
						imp.pos.line,
						imp.pos.column,
						fmt.aprintf("can't read the imported package `%s`: %s", imp.path, first),
					},
				)
				continue
			}
			pkg.imported[imp.alias] = imported
		}
	}
}

diag_string :: proc(d: Diag) -> string {
	if d.line == 0 {
		return fmt.tprintf("%s: %s", d.path, d.message)
	}
	return fmt.tprintf("%s:%d:%d: %s", d.path, d.line, d.column, d.message)
}
