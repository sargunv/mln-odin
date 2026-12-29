package mln_tools_lint

import "core:odin/ast"
import "core:strings"

// The names of the base, core and vendor packages that the collection imports,
// and `support` and `testkit`.
@(private, rodata)
reserved_imports := [?]string {
	"slice",
	"strings",
	"sync",
	"time",
	"mem",
	"fmt",
	"runtime",
	"testing",
	"intrinsics",
	"math",
	"libc",
	"os",
	"posix",
	"handle_map",
	"small_array",
	"rbtree",
	"queue",
	"priority_queue",
	"xxhash",
	"strconv",
	"filepath",
	"linalg",
	"unicode",
	"utf8",
	"utf16",
	"bits",
	"io",
	"bytes",
	"reflect",
	"chan",
	"datetime",
	"dynlib",
	"rand",
	"net",
	"sha2",
	"parser",
	"regex",
	"png",
	"jpeg",
	"thread",
	"log",
	"c",
	"hash",
	"sort",
	"bufio",
	"base64",
	"hex",
	"json",
	"testkit",
	"support",
	"NS",
	"CF",
	"CG",
	"CT",
	"MTL",
	"CA",
	"AV",
	"CM",
}

// The names locals, parameters and package-level names of `pkg` never take:
// reserved_imports and the names its files import `mln:` packages by.
collect_reserved_names :: proc(pkg: ^Package) {
	pkg.reserved = make(map[string]struct{})
	for name in reserved_imports {
		pkg.reserved[name] = {}
	}
	for f in pkg.files {
		for name, path in f.imports {
			if strings.has_prefix(path, "mln:") {
				pkg.reserved[name] = {}
			}
		}
	}
}

// Reports `name_expr` when it declares a reserved name:
// `what` is "parameter" (a proc literal's parameter or named result) or
// "package-level name". Locals are not checked yet.
check_reserved_name :: proc(f: ^File, name_expr: ^ast.Expr, what: string) {
	name := ident_name(name_expr)
	if name == "" || name == "_" || name not_in f.pkg.reserved {
		return
	}
	report(f, name_expr.pos, .Reserved_Name, "%s `%s` is a reserved name (an import's): write `%s_`", what, name, name)
}

// The rules about package-level declarations: reserved names, public variables,
// plugin `register` signatures and those of rules_idiom.odin. Foreign blocks are left out: their names are the C library's.
check_package_decls :: proc(f: ^File) {
	each_package_decl(f, proc(f: ^File, decl: ^ast.Value_Decl) {
		for name_expr in decl.names {
			check_reserved_name(f, name_expr, "package-level name")
		}
		check_public_variable(f, decl)
		check_plugin_register(f, decl)
		check_idiom_decl(f, decl)
	})
}

// A package variable is public only when nothing writes it: `@(rodata)`, or
// where rodata can't be, because its initializer has the address of another
// variable or calls a proc, in which case its comment says "Not written after
// start" (`check_variable_write` refuses the writes).
@(private = "file")
check_public_variable :: proc(f: ^File, decl: ^ast.Value_Decl) {
	if !decl.is_mutable || f.private {
		return
	}
	if _, private := has_attribute(decl.attributes[:], "private"); private {
		return
	}
	if _, read_only := has_attribute(decl.attributes[:], "rodata");
	   read_only || has_variable_address(f, decl) || says_not_written(f, decl) {
		return
	}
	for name_expr in decl.names {
		name := ident_name(name_expr)
		if name == "" || name == "_" {
			continue
		}
		report(
			f,
			name_expr.pos,
			.Public_Variable,
			"package variable `%s` is public and may be written: make it `@(rodata)`, or `@(private)`",
			name,
		)
	}
}

// A plugin's `register` takes the registrar as `^mln_plugin.Plugin_Registrar`,
// never a generic `$R`.
@(private = "file")
check_plugin_register :: proc(f: ^File, decl: ^ast.Value_Decl) {
	for name_expr, i in decl.names {
		name := ident_name(name_expr)
		if name != "register" && !strings.has_suffix(name, "_register") || i >= len(decl.values) {
			continue
		}
		lit := decl.values[i].derived_expr.(^ast.Proc_Lit) or_continue
		if lit.type == nil || lit.type.params == nil {
			continue
		}
		for field in lit.type.params.list {
			if field.type == nil {
				continue
			}
			registrar := false
			for param in field.names {
				registrar ||= ident_name(param) == "registrar"
			}
			registrar ||= mentions_ident(field.type, "Plugin_Registrar") || is_bare_poly(field.type)
			if registrar && !is_plugin_registrar_ptr(f, field.type) {
				report(
					f,
					field.type.pos,
					.Plugin_Register,
					"`%s` takes the registrar as `^mln_plugin.Plugin_Registrar` (the host's interface), never a generic `$R`",
					name,
				)
			}
		}
	}
}

// Is `t` `^<plugin_sdk>.Plugin_Registrar` (`^Plugin_Registrar` inside plugin_sdk)?
@(private = "file")
is_plugin_registrar_ptr :: proc(f: ^File, t: ^ast.Expr) -> bool {
	ptr := t.derived_expr.(^ast.Pointer_Type) or_return
	return is_named_type(f, ptr.elem, "mln:plugin_sdk", "plugin_sdk", "Plugin_Registrar")
}

// Is `e` the type `name` of the package imported as `path` (whose package key
// is `key`): `alias.name`, or `name` inside that package?
is_named_type :: proc(f: ^File, e: ^ast.Expr, path, key, name: string) -> bool {
	if e == nil {
		return false
	}
	#partial switch n in ast.unparen_expr(e).derived_expr {
	case ^ast.Selector_Expr:
		return n.field.name == name && import_path(f, n.expr) == path
	case ^ast.Ident:
		return n.name == name && f.pkg.key == key
	}
	return false
}

// Is `e` `$R` or `^$R`, a type parameter that stands for the whole argument?
@(private = "file")
is_bare_poly :: proc(e: ^ast.Expr) -> bool {
	type := e
	if ptr, ok := e.derived_expr.(^ast.Pointer_Type); ok {
		type = ptr.elem
	}
	_, is_poly := type.derived_expr.(^ast.Poly_Type)
	return is_poly
}

@(private = "file")
mentions_ident :: proc(e: ^ast.Expr, name: string) -> bool {
	Search :: struct {
		name:  string,
		found: bool,
	}
	s := Search {
		name = name,
	}
	each_node(e, proc(node: ^ast.Node, s: ^Search) {
			#partial switch n in node.derived {
			case ^ast.Ident:
				s.found ||= n.name == s.name
			case ^ast.Selector_Expr:
				s.found ||= n.field.name == s.name
			}
		}, &s)
	return s.found
}

// One parameter of a proc type, flattened: `a, b: T` is two.
@(private = "file")
Param :: struct {
	name: ^ast.Expr,
	type: ^ast.Expr,
}

@(private = "file")
flat_params :: proc(t: ^ast.Proc_Type) -> []Param {
	params := make([dynamic]Param, context.temp_allocator)
	if t == nil || t.params == nil {
		return params[:]
	}
	for field in t.params.list {
		if len(field.names) == 0 {
			append(&params, Param{type = field.type})
		}
		for name in field.names {
			append(&params, Param{name, field.type})
		}
	}
	return params[:]
}

// The index of the first parameter whose type `is`, -1 when none.
@(private = "file")
param_index :: proc(f: ^File, params: []Param, is: proc(f: ^File, t: ^ast.Expr) -> bool) -> int {
	for p, i in params {
		if p.type != nil && is(f, p.type) {
			return i
		}
	}
	return -1
}

// `^support.Hasher` (`^Hasher` inside support).
@(private = "file")
is_hasher_ptr :: proc(f: ^File, t: ^ast.Expr) -> bool {
	ptr := ast.unparen_expr(t).derived_expr.(^ast.Pointer_Type) or_return
	return is_named_type(f, ptr.elem, "mln:support", "support", "Hasher")
}

// `^strings.Builder`, `io.Writer` or `^io.Writer`.
@(private = "file")
is_writer :: proc(f: ^File, t: ^ast.Expr) -> bool {
	e := ast.unparen_expr(t)
	if ptr, ok := e.derived_expr.(^ast.Pointer_Type); ok {
		e = ptr.elem
	}
	return is_named_type(f, e, "core:strings", "", "Builder") || is_named_type(f, e, "core:io", "", "Writer")
}

// `<type>_hash(self, h: ^support.Hasher)` takes the value first, then the
// hasher; so does every hash callback (`hash_k`) such a proc
// takes. `what` names the proc or callback in the message.
check_hash_signature :: proc(f: ^File, t: ^ast.Proc_Type, name_expr: ^ast.Expr, what: string) {
	params := flat_params(t)
	h := param_index(f, params, is_hasher_ptr)
	if h < 0 || h == 1 {
		return
	}
	report(
		f,
		name_expr.pos,
		.Hash_Signature,
		"%s `%s` takes the value it hashes first, then the hasher: `(self, h: ^support.Hasher)`",
		what,
		ident_name(name_expr),
	)
}

// `<type>_format(b: ^strings.Builder, value)` and `_debug_format` take the
// writer first, then the value they write.
check_format_signature :: proc(f: ^File, t: ^ast.Proc_Type, name_expr: ^ast.Expr) {
	params := flat_params(t)
	b := param_index(f, params, is_writer)
	if b < 0 || b == 0 && len(params) >= 2 {
		return
	}
	report(
		f,
		name_expr.pos,
		.Format_Signature,
		"`%s` takes the writer first, then the value it writes: `(b: ^strings.Builder, value)`",
		ident_name(name_expr),
	)
}

// The hash and format signature checks of a declaration at any scope.
check_signature_decl :: proc(f: ^File, decl: ^ast.Value_Decl) {
	for name_expr, i in decl.names {
		if i >= len(decl.values) {
			continue
		}
		lit := decl.values[i].derived_expr.(^ast.Proc_Lit) or_continue
		if lit.type == nil {
			continue
		}
		name := ident_name(name_expr)
		if strings.has_suffix(name, "_hash") {
			check_hash_signature(f, lit.type, name_expr, "hash proc")
		}
		if strings.has_suffix(name, "_format") {
			check_format_signature(f, lit.type, name_expr)
		}
	}
}

// A parameter or field of proc type named `hash`, `hash_<x>` or `<x>_hash` is
// a hash callback: it takes the value first, then the hasher.
check_signature_field :: proc(f: ^File, field: ^ast.Field) {
	if field.type == nil {
		return
	}
	t, ok := ast.unparen_expr(field.type).derived_expr.(^ast.Proc_Type)
	if !ok {
		return
	}
	for name_expr in field.names {
		name := ident_name(name_expr)
		if name == "hash" || strings.has_prefix(name, "hash_") || strings.has_suffix(name, "_hash") {
			check_hash_signature(f, t, name_expr, "hash callback")
		}
	}
}
