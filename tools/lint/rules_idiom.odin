package mln_tools_lint

import "core:fmt"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:os"
import "core:slice"
import "core:strings"

// Production code: not a test, a program's code included.
production_code :: proc(f: ^File) -> bool {
	return !f.is_test
}

// The files whose contract is the text that another program prints, so that they may name it: the float and string
// formatting, io errors, the tracing record format, serde_json's errors. And the C API's types, whose comments are the
// headers'.
@(private = "file", rodata)
port_prose_files := [?]string {
	"ffi/c/abi_generated.odin",
	"support/io_error.odin",
	"support/log_capture.odin",
	"support/rust_fmt.odin",
	"third_party/serde_json/error.odin",
}

@(private = "file")
port_prose_excepted :: proc(f: ^File) -> bool {
	path := strings.concatenate({f.pkg.key, "/", f.name}, context.temp_allocator)
	return slice.contains(port_prose_files[:], path)
}

@(private = "file")
is_word_byte :: proc(b: u8) -> bool {
	return b == '_' || b >= '0' && b <= '9' || b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z'
}

// Is `word` in `text` with no letter, digit or `_` on either side?
@(private = "file")
contains_word :: proc(text, word: string) -> bool {
	at := 0
	for {
		i := strings.index(text[at:], word)
		if i < 0 {
			return false
		}
		first, end := at + i, at + i + len(word)
		if (first == 0 || !is_word_byte(text[first - 1])) && (end == len(text) || !is_word_byte(text[end])) {
			return true
		}
		at = end
	}
}

// What of a comment line tells where the code came from instead of what it does, "" when nothing.
@(private = "file")
port_prose_in :: proc(line: string) -> string {
	for word in ([4]string{"Rust", "ported", "Port of", "port of"}) {
		if contains_word(line, word) {
			return word
		}
	}
	return ""
}

// One finding for each line of a comment that tells where the code came from.
check_port_prose :: proc(f: ^File) {
	if port_prose_excepted(f) {
		return
	}
	for group in f.node.comments {
		for tok in group.list {
			pos := tok.pos
			text := tok.text
			for line in strings.split_lines_iterator(&text) {
				if what := port_prose_in(line); what != "" {
					report(
						f,
						pos,
						.Port_Prose,
						"the comment says `%s`: say what the code does, not where it comes from (rust_files.tsv has that)",
						what,
					)
				}
				pos.line += 1
				pos.column = 1
			}
		}
	}
}

// Does `name` have the part `rust` between underscores or ends?
@(private = "file")
has_origin_part :: proc(name: string) -> bool {
	rest := strings.to_lower(name, context.temp_allocator)
	for part in strings.split_iterator(&rest, "_") {
		if part == "rust" {
			return true
		}
	}
	return false
}

@(private = "file")
check_origin_name :: proc(f: ^File, decl: ^ast.Value_Decl) {
	if !production_code(f) || port_prose_excepted(f) {
		return
	}
	for name_expr in decl.names {
		if name := ident_name(name_expr); has_origin_part(name) {
			report(f, name_expr.pos, .Port_Prose, "`%s` is named for Rust: name it for what it is", name)
		}
	}
}

// The package-level rules of this file.
check_idiom_decl :: proc(f: ^File, decl: ^ast.Value_Decl) {
	check_origin_name(f, decl)
	check_static_getter(f, decl)
	if f.pkg.key == "support" && production_code(f) {
		for name_expr in decl.names {
			if ident_name(name_expr) == "Unit" {
				report(f, name_expr.pos, .Unit, "an empty type is `struct {{}}` where it is used, without a name")
			}
		}
	}
}

// A struct field has a name: never `_0`, `_1`.
check_positional_fields :: proc(f: ^File, n: ^ast.Struct_Type) {
	if n.fields == nil {
		return
	}
	for field in n.fields.list {
		for name_expr in field.names {
			name := ident_name(name_expr)
			if len(name) < 2 || name[0] != '_' {
				continue
			}
			digits := true
			for c in name[1:] {
				digits &&= c >= '0' && c <= '9'
			}
			if digits {
				report(f, name_expr.pos, .Positional_Field, "a field has a name that says what it is, not `%s`", name)
			}
		}
	}
}

// `support.Unit`.
check_unit_selector :: proc(f: ^File, n: ^ast.Selector_Expr) {
	if production_code(f) && n.field.name == "Unit" && import_path(f, n.expr) == "mln:support" {
		report(
			f,
			n.pos,
			.Unit,
			"`support.Unit` says nothing: leave the argument or the result out, or write `struct {{}}` for a type argument",
		)
	}
}

// `struct {}{}`.
check_unit_literal :: proc(f: ^File, n: ^ast.Comp_Lit) {
	if !production_code(f) || n.type == nil || len(n.elems) != 0 {
		return
	}
	t, ok := n.type.derived_expr.(^ast.Struct_Type)
	if ok && (t.fields == nil || len(t.fields.list) == 0) {
		report(
			f,
			n.pos,
			.Unit,
			"no `struct {{}}{{}}`: a value without a content isn't passed (`{{}}` where a type needs one)",
		)
	}
}

// The rules about the parameters and results of a proc type, a literal's included.
check_idiom_proc_type :: proc(f: ^File, n: ^ast.Proc_Type) {
	if !production_code(f) {
		return
	}
	if f.pkg.key != "support" && n.params != nil && len(n.params.list) > 0 && n.params.list[0].type != nil {
		ptr, ok := n.params.list[0].type.derived_expr.(^ast.Pointer_Type)
		if ok && is_named_type(f, ptr.elem, "mln:support", "support", "Arc") {
			report(
				f,
				n.pos,
				.Unit,
				"a proc that takes `^support.Arc` casts by hand: give `support.arc_create_destroy` a destroy proc of the type",
			)
		}
	}
	if n.results == nil {
		return
	}
	at := 0
	for field in n.results.list {
		for name_expr in field.names {
			if at >= 1 && ident_name(name_expr) == "some" {
				report(f, name_expr.pos, .Some_Ok, "a result that says whether there is a value is `ok`, not `some`")
			}
			at += 1
		}
	}
}

// Is `e` made of literals only: no call but a conversion to a builtin type?
@(private = "file")
is_literal_value :: proc(e: ^ast.Expr) -> bool {
	#partial switch n in e.derived_expr {
	case ^ast.Basic_Lit, ^ast.Comp_Lit, ^ast.Implicit_Selector_Expr:
	case ^ast.Unary_Expr:
		return n.op.kind != .And && is_literal_value(n.expr)
	case:
		return false
	}
	found := false
	each_node(e, proc(node: ^ast.Node, found: ^bool) {
			#partial switch n in node.derived {
			case ^ast.Call_Expr:
				found^ ||= !is_builtin_number(ident_name(n.expr))
			case ^ast.Unary_Expr:
				found^ ||= n.op.kind == .And
			case ^ast.Slice_Expr:
				found^ = true
			}
		}, &found)
	return !found
}

@(private = "file")
is_builtin_number :: proc(name: string) -> bool {
	return slice.contains(int_types[:], name) || slice.contains(float_types[:], name)
}

// The package-level variable of `f`'s package that `e` is, or is the address or the whole slice of; "" for none.
@(private = "file")
whole_variable :: proc(f: ^File, expr: ^ast.Expr) -> string {
	e := ast.unparen_expr(expr)
	#partial switch n in e.derived_expr {
	case ^ast.Unary_Expr:
		if n.op.kind == .And {
			e = ast.unparen_expr(n.expr)
		}
	case ^ast.Slice_Expr:
		if n.low == nil && n.high == nil {
			e = ast.unparen_expr(n.expr)
		}
	}
	name := ident_name(e)
	return name if name != "" && is_variable(f, name) else ""
}

// A proc without parameters only returns a package variable, its address, or a literal.
@(private = "file")
check_static_getter :: proc(f: ^File, decl: ^ast.Value_Decl) {
	if !production_code(f) || decl.is_mutable {
		return
	}
	for name_expr, i in decl.names {
		if i >= len(decl.values) {
			break
		}
		lit := decl.values[i].derived_expr.(^ast.Proc_Lit) or_continue
		if lit.type == nil || lit.body == nil || is_c_proc(lit.type) {
			continue
		}
		if lit.type.params != nil && len(lit.type.params.list) > 0 {
			continue
		}
		body := lit.body.derived_stmt.(^ast.Block_Stmt) or_continue
		if len(body.stmts) != 1 {
			continue
		}
		ret := body.stmts[0].derived_stmt.(^ast.Return_Stmt) or_continue
		if len(ret.results) != 1 {
			continue
		}
		name := ident_name(name_expr)
		if variable := whole_variable(f, ret.results[0]); variable != "" {
			report(
				f,
				name_expr.pos,
				.Static_Getter,
				"`%s` only returns the variable `%s`: give that the getter's visibility and use it",
				name,
				variable,
			)
		} else if is_literal_value(ret.results[0]) && !returns_dynamic_array(lit.type) {
			report(f, name_expr.pos, .Static_Getter, "`%s` only returns a literal: make it a constant", name)
		}
	}
}

// A dynamic array has no constants.
@(private = "file")
returns_dynamic_array :: proc(t: ^ast.Proc_Type) -> bool {
	if t.results == nil || len(t.results.list) != 1 {
		return false
	}
	type := t.results.list[0].type
	if type == nil {
		return false
	}
	_, ok := type.derived_expr.(^ast.Dynamic_Array_Type)
	return ok
}

@(private = "file")
is_c_proc :: proc(t: ^ast.Proc_Type) -> bool {
	convention := t.calling_convention.(string) or_return
	return unquote(convention) == "c"
}

// `error_x(fmt.tprintf(..))`, with nothing else: a second argument is an allocator, or the error that the text introduces.
check_error_format :: proc(f: ^File, n: ^ast.Call_Expr) {
	if !production_code(f) || len(n.args) != 1 {
		return
	}
	name := ""
	#partial switch c in ast.unparen_expr(n.expr).derived_expr {
	case ^ast.Ident:
		name = c.name
	case ^ast.Selector_Expr:
		name = c.field.name
	}
	if !strings.contains(name, "error_") {
		return
	}
	call, ok := ast.unparen_expr(n.args[0]).derived_expr.(^ast.Call_Expr)
	if !ok {
		return
	}
	s, is_selector := call.expr.derived_expr.(^ast.Selector_Expr)
	if is_selector && s.field.name == "tprintf" && import_path(f, s.expr) == "core:fmt" {
		report(
			f,
			n.pos,
			.Error_Format,
			"`%s(fmt.tprintf(..))` is the `f` proc of the error: it takes the format",
			name,
		)
	}
}

// `context.allocator = ` in library code: only as the first statement of a proc, after the declarations that find the
// object whose allocator it is, or in a `"c"` proc, which has no context of its caller's.
check_context_allocator :: proc(f: ^File, lit: ^ast.Proc_Lit, n: ^ast.Assign_Stmt) {
	if !lib_code(f) || lit == nil {
		return
	}
	sets := false
	for lhs in n.lhs {
		s := lhs.derived_expr.(^ast.Selector_Expr) or_continue
		implicit := s.expr.derived_expr.(^ast.Implicit) or_continue
		sets ||= implicit.tok.text == "context" && s.field.name == "allocator"
	}
	if !sets || lit.type != nil && is_c_proc(lit.type) {
		return
	}
	if body, ok := lit.body.derived_stmt.(^ast.Block_Stmt); ok {
		for stmt in body.stmts {
			if assign, is_assign := stmt.derived_stmt.(^ast.Assign_Stmt); is_assign && assign == n {
				return
			}
			if !finds_object(stmt) {
				break
			}
		}
	}
	report(
		f,
		n.pos,
		.Context_Allocator,
		"`context.allocator` is set in a proc's first statement or in a `\"c\"` proc: pass the allocator to what allocates",
	)
}

// Whether `stmt` declares a local as a field, `allocator := self.allocator`, or as the object that holds an interface,
// `self := container_of(..)`.
@(private = "file")
finds_object :: proc(stmt: ^ast.Stmt) -> bool {
	decl := stmt.derived_stmt.(^ast.Value_Decl) or_return
	if len(decl.values) != 1 {
		return false
	}
	#partial switch value in decl.values[0].derived_expr {
	case ^ast.Selector_Expr:
		return true
	case ^ast.Call_Expr:
		return ident_name(value.expr) == "container_of"
	}
	return false
}

// The parts of a statement list that `check_arc_reset` looks for.
@(private = "file")
Arc_Reset_Search :: struct {
	self:       string,
	reset:      tokenizer.Pos,
	reset_seen: bool,
	put_back:   bool, // `self.arc = ` after the reset
}

// A destroy that ends with `self^ = {}` wipes the header of a type that is behind an Arc, which its last release still
// reads.
check_arc_reset :: proc(f: ^File, name: string, lit: ^ast.Proc_Lit) {
	if !strings.has_suffix(name, "_destroy") && name != "destroy" ||
	   lit.body == nil ||
	   lit.type == nil ||
	   lit.type.params == nil ||
	   len(lit.type.params.list) == 0 {
		return
	}
	param := lit.type.params.list[0]
	if param.type == nil || len(param.names) == 0 {
		return
	}
	ptr, ok := param.type.derived_expr.(^ast.Pointer_Type)
	if !ok || !has_arc_field(f, ptr.elem) {
		return
	}
	s := Arc_Reset_Search {
		self = ident_name(param.names[0]),
	}
	each_node(lit.body, proc(node: ^ast.Node, s: ^Arc_Reset_Search) {
			n, is_assign := node.derived.(^ast.Assign_Stmt)
			if !is_assign || n.op.kind != .Eq {
				return
			}
			for lhs, i in n.lhs {
				#partial switch l in lhs.derived_expr {
				case ^ast.Deref_Expr:
					if ident_name(l.expr) != s.self || i >= len(n.rhs) {
						continue
					}
					if c, is_comp := n.rhs[i].derived_expr.(^ast.Comp_Lit); is_comp && len(c.elems) == 0 {
						s.reset, s.reset_seen, s.put_back = n.pos, true, false
					}
				case ^ast.Selector_Expr:
					s.put_back ||= s.reset_seen && ident_name(l.expr) == s.self && l.field.name == "arc"
				}
			}
		}, &s)
	if s.reset_seen && !s.put_back {
		report(
			f,
			s.reset,
			.Arc_Reset,
			"`%s^ = {{}}` wipes the `arc` that the last release still reads: put it back (`arc := %s.arc; %s^ = {{}}; %s.arc = arc`), or leave the reset out",
			s.self,
			s.self,
			s.self,
			s.self,
		)
	}
}

// Is `type` a struct of the package with a field `arc`?
@(private = "file")
has_arc_field :: proc(f: ^File, type: ^ast.Expr) -> bool {
	t := ast.unparen_expr(type)
	if call, ok := t.derived_expr.(^ast.Call_Expr); ok {
		t = call.expr
	}
	d, known := package_value(f, ident_name(t))
	return known && d.arc
}

// What this file's rules know of a package-level value declaration.
Package_Value :: struct {
	variable:  bool,
	// A variable whose value is the one of its declaration for good: it says `Not written after start.`, or it is public
	// because its initializer has the address of another variable, which `@(rodata)` refuses.
	init_only: bool,
	arc:       bool, // a struct with a field `arc`
}

NOT_WRITTEN :: "Not written after start."

// The declaration that `name` means in `f`: a file-private one of `f` before one of the package.
package_value :: proc(f: ^File, name: string) -> (d: Package_Value, ok: bool) {
	if d, ok = f.values[name]; ok {
		return
	}
	d, ok = f.pkg.values[name]
	return
}

@(private = "file")
is_variable :: proc(f: ^File, name: string) -> bool {
	d, known := package_value(f, name)
	return known && d.variable
}

collect_package_values :: proc(pkg: ^Package) {
	pkg.values = make(map[string]Package_Value)
	scope :: proc(f: ^File, decl: ^ast.Value_Decl) -> (values: ^map[string]Package_Value, public: bool) {
		attr, private := has_attribute(decl.attributes[:], "private")
		if private && is_file_scope(attr) || f.private && f.private_to_file {
			return &f.values, false
		}
		return &f.pkg.values, !private && !f.private
	}
	for f in pkg.files {
		if f.node == nil {
			continue
		}
		f.values = make(map[string]Package_Value)
		each_package_decl(f, proc(f: ^File, decl: ^ast.Value_Decl) {
			values, _ := scope(f, decl)
			for name_expr, i in decl.names {
				if name := ident_name(name_expr); name != "" && name != "_" {
					values[name] = {
						variable = decl.is_mutable,
						arc      = i < len(decl.values) && is_arc_struct(decl.values[i]),
					}
				}
			}
		})
	}
	// The initializers name variables of every file.
	for f in pkg.files {
		if f.node == nil {
			continue
		}
		each_package_decl(f, proc(f: ^File, decl: ^ast.Value_Decl) {
			values, public := scope(f, decl)
			if !decl.is_mutable || !says_not_written(f, decl) && !(public && has_variable_address(f, decl)) {
				return
			}
			for name_expr in decl.names {
				if d, known := &values[ident_name(name_expr)]; known {
					d.init_only = true
				}
			}
		})
	}
}

// Does a `private` attribute say `private = "file"`?
@(private = "file")
is_file_scope :: proc(attr: ^ast.Attribute) -> bool {
	for elem in attr.elems {
		fv := elem.derived_expr.(^ast.Field_Value) or_continue
		if ident_name(fv.field) != "private" {
			continue
		}
		lit := fv.value.derived_expr.(^ast.Basic_Lit) or_return
		return unquote(lit.tok.text) == "file"
	}
	return false
}

@(private = "file")
is_arc_struct :: proc(type: ^ast.Expr) -> bool {
	n := type.derived_expr.(^ast.Struct_Type) or_return
	if n.fields == nil {
		return false
	}
	for field in n.fields.list {
		for name_expr in field.names {
			if ident_name(name_expr) == "arc" {
				return true
			}
		}
	}
	return false
}

// Does the comment above the declaration or behind its first or last line say `Not written after start.`?
says_not_written :: proc(f: ^File, decl: ^ast.Value_Decl) -> bool {
	for line in ([2]int{decl.pos.line, decl.end.line}) {
		if line >= 1 && line <= len(f.lines) && strings.contains(f.lines[line - 1], NOT_WRITTEN) {
			return true
		}
	}
	#reverse for line in f.lines[:clamp(decl.pos.line - 1, 0, len(f.lines))] {
		text := strings.trim_space(line)
		if !strings.has_prefix(text, "//") && !strings.has_prefix(text, "@") {
			return false
		}
		if strings.contains(text, NOT_WRITTEN) {
			return true
		}
	}
	return false
}

// Does an initializer of `decl` take the address of a variable of its package or of another one, or a slice of one?
has_variable_address :: proc(f: ^File, decl: ^ast.Value_Decl) -> bool {
	Search :: struct {
		f:     ^File,
		found: bool,
	}
	s := Search {
		f = f,
	}
	for value in decl.values {
		each_node(value, proc(node: ^ast.Node, s: ^Search) {
				of: ^ast.Expr
				#partial switch n in node.derived {
				case ^ast.Unary_Expr:
					if n.op.kind == .And {
						of = n.expr
					}
				case ^ast.Slice_Expr:
					of = n.expr
				}
				if of == nil {
					return
				}
				root, _ := root_variable(of)
				#partial switch r in root.derived_expr {
				case ^ast.Ident:
					s.found ||= is_variable(s.f, r.name)
				case ^ast.Selector_Expr:
					s.found ||= strings.has_prefix(import_path(s.f, r.expr), "mln:")
				}
			}, &s)
	}
	return s.found
}

// What `e` is a part of, by fields and indexes: an identifier, or `package.name`, whose `e` is the import. `through` when
// a `^` lies between, so that `e` is not a part of the variable.
@(private = "file")
root_variable :: proc(e: ^ast.Expr) -> (root: ^ast.Expr, through: bool) {
	root = ast.unparen_expr(e)
	for {
		#partial switch n in root.derived_expr {
		case ^ast.Selector_Expr:
			if ident_name(n.expr) != "" {
				return root, through
			}
			root = ast.unparen_expr(n.expr)
		case ^ast.Index_Expr:
			root = ast.unparen_expr(n.expr)
		case ^ast.Deref_Expr:
			through = true
			root = ast.unparen_expr(n.expr)
		case:
			return root, through
		}
	}
}

// A write that only the other package's declarations can judge.
Foreign_Write :: struct {
	f:    ^File,
	pos:  tokenizer.Pos,
	pkg:  string, // "gfx"
	name: string,
}

// An assignment to a variable that keeps the value of its declaration. `is_local` tells a name that a scope declares.
check_variable_write :: proc(
	l: ^Lint,
	f: ^File,
	n: ^ast.Assign_Stmt,
	is_local: proc(name: string, data: ^$D) -> bool,
	data: ^D,
) {
	for lhs in n.lhs {
		root, through := root_variable(lhs)
		if through {
			continue
		}
		name := ident_name(root)
		if s, ok := root.derived_expr.(^ast.Selector_Expr); ok {
			name = ident_name(ast.unparen_expr(s.expr))
			if path := f.imports[name] or_else ""; path != "" && !is_local(name, data) {
				if strings.has_prefix(path, "mln:") {
					key := path[len("mln:"):]
					append(&l.foreign_writes, Foreign_Write{f, n.pos, key, s.field.name})
				}
				continue
			}
		}
		if name == "" || is_local(name, data) {
			continue
		}
		if d, known := package_value(f, name); known && d.init_only {
			report(
				f,
				n.pos,
				.Public_Variable,
				"`%s` is never written after start: its declaration has its value",
				name,
			)
		}
	}
}

// Reports the writes of other packages' variables, once every package is read.
check_foreign_writes :: proc(l: ^Lint) {
	for w in l.foreign_writes {
		if d, known := l.values[w.pkg][w.name]; known && d.init_only {
			append(
				&l.findings,
				Finding {
					path = w.f.path,
					line = w.pos.line,
					column = w.pos.column,
					rule = .Public_Variable,
					message = fmt.aprintf(
						"`%s` of %s is never written after start: its declaration has its value",
						w.name,
						w.pkg,
					),
				},
			)
		}
	}
}

FILE_MAP_NAME :: "rust_files.tsv"
// The paths of all of mln-rs's files, some of which `Lint.repo` has copies of.
UPSTREAM_FILES_NAME :: "files.txt"

// The rows of `<collection>/rust_files.tsv` up to its first empty line: where the code of an Odin file comes from.
// Every row's Odin file exists, and so does a source that is a path of mln-rs, in `l.repo` or in the list there of all of
// mln-rs's files; a copy of a license file that the table of crates below names exists too.
file_map_load :: proc(l: ^Lint, collection: string) {
	l.sources = make(map[string][dynamic]string)
	path := join(collection, FILE_MAP_NAME)
	data, err := os.read_entire_file(join(l.collection, FILE_MAP_NAME), context.allocator)
	if err != nil {
		return
	}
	stale :: proc(l: ^Lint, path: string, line: int, format: string, args: ..any) {
		append(
			&l.findings,
			Finding{path = path, line = line, column = 1, rule = .File_Map, message = fmt.aprintf(format, ..args)},
		)
	}
	in_mln_rs: map[string]struct{}
	if list, list_err := os.read_entire_file(join(l.repo, UPSTREAM_FILES_NAME), context.allocator); list_err == nil {
		for name in strings.split_lines(string(list)) {
			in_mln_rs[name] = {}
		}
	}
	crates := false
	for line, i in strings.split_lines(string(data)) {
		if line == "" {
			crates = true
			continue
		}
		if line[0] == '#' {
			continue
		}
		cells := strings.split(line, "\t")
		switch {
		case crates:
			if len(cells) < 4 {
				stale(l, path, i + 1, "a crate's row is `crate version license license_files note`")
				continue
			}
			if cells[0] == "crate" {
				continue
			}
			for file in strings.fields(cells[3]) {
				if !os.is_file(join(l.collection, file)) {
					stale(l, path, i + 1, "the license file %s does not exist", file)
				}
			}
		case len(cells) < 2:
			stale(l, path, i + 1, "a file's row is `odin_file source license`")
		case cells[0] == "odin_file":
		case:
			file, source := cells[0], cells[1]
			if !os.is_file(join(l.collection, file)) {
				stale(l, path, i + 1, "%s does not exist: remove its rows, or rename them with it", file)
			}
			// `crate version path` is not of mln-rs.
			if strings.contains(source, " ") {
				continue
			}
			rust := join(l.repo, source)
			if source not_in in_mln_rs && !os.exists(rust) {
				stale(l, path, i + 1, "%s does not exist in mln-rs", source)
				continue
			}
			sources := l.sources[file] or_else make([dynamic]string)
			append(&sources, rust)
			l.sources[file] = sources
		}
	}
}
