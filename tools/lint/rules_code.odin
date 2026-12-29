package mln_tools_lint

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:os"
import "core:slice"
import "core:strings"

// Walks one file's declarations with the chain of nodes above the current one.
Walker :: struct {
	l:      ^Lint,
	file:   ^File,
	stack:  [dynamic]^ast.Node,
	scopes: [dynamic]^Scope,
}

// The names a proc literal declares (parameters, results, locals), with the
// kind of each.
Scope :: struct {
	lit:  ^ast.Proc_Lit,
	name: string, // the name the literal is declared as, "" when anonymous
	vars: map[string]Var,
}

walk_file :: proc(l: ^Lint, f: ^File) {
	w := Walker {
		l    = l,
		file = f,
	}
	v := ast.Visitor {
		visit = walker_visit,
		data  = &w,
	}
	for decl in f.node.decls {
		ast.walk(&v, decl)
	}
}

@(private = "file")
walker_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	w := (^Walker)(v.data)
	if node == nil {
		top := pop(&w.stack)
		if _, is_lit := top.derived.(^ast.Proc_Lit); is_lit {
			pop(&w.scopes)
		}
		return nil
	}
	append(&w.stack, node)
	f := w.file
	if node.end.line > (f.extents[node.pos.line] or_else 0) {
		f.extents[node.pos.line] = node.end.line
	}
	if lib_code(f) && (.No_Bounds_Check in node.state_flags || .No_Type_Assert in node.state_flags) {
		report(
			f,
			node.pos,
			.No_Bounds_Check,
			"library code keeps bounds and type-assertion checks; remove `#no_bounds_check`/`#no_type_assert`",
		)
	}
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		enter_proc(w, n)
	case ^ast.Proc_Type:
		check_allocator_error(w, n)
		check_idiom_proc_type(f, n)
	case ^ast.Struct_Type:
		check_positional_fields(f, n)
	case ^ast.Comp_Lit:
		check_unit_literal(f, n)
	case ^ast.Assign_Stmt:
		scope := current_scope(w)
		check_context_allocator(f, scope.lit if scope != nil else nil, n)
		check_variable_write(w.l, f, n, proc(name: string, w: ^Walker) -> bool {
				for s in w.scopes {
					if name in s.vars {
						return true
					}
				}
				return false
			}, w)
	case ^ast.Call_Expr:
		check_call(w, n)
		check_error_format(f, n)
	case ^ast.Type_Cast:
		check_type_cast(w, n)
	case ^ast.Selector_Expr:
		check_selector(w, n)
		check_unit_selector(f, n)
	case ^ast.Type_Assertion:
		check_type_assertion(w, n)
	case ^ast.Value_Decl:
		check_value_decl(w, n)
		check_signature_decl(f, n)
	case ^ast.Field:
		check_signature_field(f, n)
	}
	return v
}

@(private = "file")
enter_proc :: proc(w: ^Walker, lit: ^ast.Proc_Lit) {
	s := new(Scope)
	s.lit = lit
	s.vars = make(map[string]Var)
	if len(w.stack) >= 2 {
		if vd, ok := w.stack[len(w.stack) - 2].derived.(^ast.Value_Decl); ok {
			for value, i in vd.values {
				if p, is_lit := value.derived_expr.(^ast.Proc_Lit); is_lit && p == lit && i < len(vd.names) {
					s.name = ident_name(vd.names[i])
				}
			}
		}
	}
	append(&w.scopes, s)
	check_arc_reset(w.file, s.name, lit)
	if lit.type != nil {
		for list in ([2]^ast.Field_List{lit.type.params, lit.type.results}) {
			if list == nil {
				continue
			}
			for field in list.list {
				// A foreign declaration's parameters bind nothing.
				for name in field.names {
					if lit.body != nil {
						check_reserved_name(w.file, name, "parameter")
					}
				}
				v := Var{type_kind(w.file, field.type), field.type}
				if field.type == nil {
					v = {expr_kind(w, field.default_value), expr_type(w, field.default_value)}
				}
				for name in field.names {
					var_add(&s.vars, ident_name(name), v)
				}
			}
		}
	}
	if lit.body != nil {
		v := ast.Visitor {
			visit = scope_scan_visit,
			data  = w,
		}
		ast.walk(&v, lit.body)
	}
	if lib_code(w.file) && (.No_Bounds_Check in lit.tags || lit.type != nil && .No_Bounds_Check in lit.type.tags) {
		report(w.file, lit.pos, .No_Bounds_Check, "library code keeps bounds checks; remove `#no_bounds_check`")
	}
}

// Adds the locals a proc body declares to the innermost scope, in order, so a
// local's kind can come from earlier ones. Nested literals get their own scope.
@(private = "file")
scope_scan_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return nil
	}
	w := (^Walker)(v.data)
	s := w.scopes[len(w.scopes) - 1]
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Value_Decl:
		for name, i in n.names {
			v: Var
			if n.type != nil {
				v = {type_kind(w.file, n.type), n.type}
			} else if len(n.values) == len(n.names) {
				v = {expr_kind(w, n.values[i]), expr_type(w, n.values[i])}
			}
			var_add(&s.vars, ident_name(name), v)
		}
	case ^ast.Range_Stmt:
		// `for v, i in array` and `for k, v in map`.
		container := expr_type(w, n.expr)
		first: Var
		second := Var {
			kind = .Int,
		}
		m: ^ast.Map_Type
		if resolved := resolve_type(w.file, container); resolved != nil {
			m, _ = resolved.derived_expr.(^ast.Map_Type)
		}
		if m != nil {
			first = {type_kind(w.file, m.key), m.key}
			second = {type_kind(w.file, m.value), m.value}
		} else if elem := elem_type(w.file, container); elem != nil {
			first = {type_kind(w.file, elem), elem}
		} else if expr_kind(w, n.expr) == .Float_Elems {
			first.kind = .Float
		}
		for val, i in n.vals {
			var_add(&s.vars, ident_name(val), first if i == 0 else second)
		}
	}
	return v
}

@(private = "file")
current_scope :: proc(w: ^Walker) -> ^Scope {
	return w.scopes[len(w.scopes) - 1] if len(w.scopes) > 0 else nil
}

// The name of the nearest enclosing named proc, "" at file scope.
@(private = "file")
enclosing_proc_name :: proc(w: ^Walker) -> string {
	#reverse for s in w.scopes {
		if s.name != "" {
			return s.name
		}
	}
	return ""
}

// Records the procs `pkg` passes as the destructor of a pthread key whose
// expression names its scratch arena: `pthread_key_create(&scratch_key, d)`.
collect_scratch_key_destructors :: proc(pkg: ^Package) {
	pkg.scratch_key_destructors = make(map[string]struct{})
	for f in pkg.files {
		if f.node == nil {
			continue
		}
		for decl in f.node.decls {
			each_node(decl, proc(node: ^ast.Node, pkg: ^Package) {
					call, ok := node.derived.(^ast.Call_Expr)
					if !ok || len(call.args) != 2 {
						return
					}
					callee := ast.unparen_expr(call.expr)
					name := ""
					#partial switch c in callee.derived_expr {
					case ^ast.Selector_Expr:
						name = c.field.name
					case ^ast.Ident:
						name = c.name
					}
					if name != "pthread_key_create" || !mentions_scratch(call.args[0]) {
						return
					}
					if d := ident_name(ast.unparen_expr(call.args[1])); d != "" {
						pkg.scratch_key_destructors[d] = {}
					}
				}, pkg)
		}
	}
}

@(private = "file")
mentions_scratch :: proc(e: ^ast.Expr) -> bool {
	found := false
	each_node(e, proc(node: ^ast.Node, found: ^bool) {
			if id, ok := node.derived.(^ast.Ident); ok && strings.contains(id.name, "scratch") {
				found^ = true
			}
		}, &found)
	return found
}

// May the code at the walker's position call `runtime.default_context()`?
// Exactly in support's `thread_context` and ffi/c's `entry_context`,
// `library_context`, `ensure_runtime` and scratch-key destructor.
@(private = "file")
default_context_allowed :: proc(w: ^Walker) -> bool {
	name := enclosing_proc_name(w)
	switch w.file.pkg.key {
	case "support":
		return name == "thread_context"
	case "ffi/c":
		switch name {
		case "entry_context", "library_context", "ensure_runtime":
			return true
		}
		return name != "" && name in w.file.pkg.scratch_key_destructors
	}
	return false
}

@(rodata, private = "file")
panic_procs := [?]string {
	"panic",
	"panic_contextless",
	"panicf",
	"ensure",
	"ensure_contextless",
	"ensuref",
	"unreachable",
	"unimplemented",
}

@(rodata, private = "file")
load_directives := [?]string{"load", "load_or", "load_hash", "load_directory"}

@(private = "file")
check_call :: proc(w: ^Walker, n: ^ast.Call_Expr) {
	f := w.file
	lib := lib_code(f)
	lib_or_test := lib_or_test_code(f)
	callee := ast.unparen_expr(n.expr)
	#partial switch c in callee.derived_expr {
	case ^ast.Ident:
		if lib && slice.contains(panic_procs[:], c.name) {
			report(f, n.pos, .Panic, "library code never calls `%s`; return an error or a checked fallback", c.name)
		}
		if lib_or_test && len(n.args) == 1 && is_int_type(f, callee) && expr_kind(w, n.args[0]) == .Float {
			report(
				f,
				n.pos,
				.Float_To_Int,
				"raw float→int conversion `%s(..)` is undefined out of range; use `support.saturating_cast(%s, x)` (Rust's `as`)",
				c.name,
				c.name,
			)
		}
	case ^ast.Selector_Expr:
		if lib_or_test && len(n.args) == 1 && is_int_type(f, callee) && expr_kind(w, n.args[0]) == .Float {
			report(
				f,
				n.pos,
				.Float_To_Int,
				"raw float→int conversion `c.%s(..)` is undefined out of range; use `support.saturating_cast`",
				c.field.name,
			)
		}
		path := import_path(f, c.expr)
		name := c.field.name
		switch path {
		case "base:runtime", "core:fmt":
			if lib && slice.contains(panic_procs[:], name) {
				report(f, n.pos, .Panic, "library code never calls `%s`; return an error or a checked fallback", name)
			}
		}
		switch path {
		case "core:fmt":
			if lib && (strings.has_prefix(name, "print") || strings.has_prefix(name, "eprint")) {
				report(f, n.pos, .Stderr, "library code never prints (`fmt.%s`); log with `support.log_event`", name)
			}
			if lib_or_test && strings.contains(name, "print") {
				check_format(w, n, name)
			}
		case "base:runtime":
			if lib && strings.has_prefix(name, "print") {
				report(
					f,
					n.pos,
					.Stderr,
					"library code never prints (`runtime.%s`); log with `support.log_event`",
					name,
				)
			}
		case "core:c/libc":
			switch name {
			case "printf", "fprintf", "puts", "fputs", "perror", "putchar", "vprintf", "vfprintf":
				if lib {
					report(
						f,
						n.pos,
						.Stderr,
						"library code never prints (`libc.%s`); log with `support.log_event`",
						name,
					)
				}
			}
		}
	case ^ast.Basic_Directive:
		if lib && c.name == "panic" {
			report(
				f,
				n.pos,
				.Panic,
				"library code never uses `#panic`; a platform gate's else arm is a stub returning `Unsupported`",
			)
		}
		if slice.contains(load_directives[:], c.name) {
			check_load(w, n, c.name)
		}
	}
}

@(private = "file")
check_type_cast :: proc(w: ^Walker, n: ^ast.Type_Cast) {
	f := w.file
	if lib_or_test_code(f) && n.tok.kind == .Cast && is_int_type(f, n.type) && expr_kind(w, n.expr) == .Float {
		report(
			f,
			n.pos,
			.Float_To_Int,
			"raw float→int conversion `cast(..)` is undefined out of range; use `support.saturating_cast` (Rust's `as`)",
		)
	}
}

@(rodata, private = "file")
banned_math := [?]string {
	"ln",
	"log",
	"log2",
	"log10",
	"exp2",
	"log1p",
	"atan",
	"atan2",
	"tan",
	"asin",
	"acos",
	"hypot",
	"cbrt",
	"sinh",
	"cosh",
	"tanh",
	"asinh",
	"acosh",
	"atanh",
}

@(rodata, private = "file")
clock_reads := [?]string{"now", "tick_now", "sleep", "since", "tick_since", "tick_lap_time"}

// The code that may read the clock: style's time.odin, testkit, the bench, and
// support's `receiver_recv_timeout` for its deadline. Programs are outside the
// rule; `// lint: clock (<reason>)` covers the rest.
@(private = "file")
clock_exempt :: proc(w: ^Walker) -> bool {
	f := w.file
	key := f.pkg.key
	return(
		key == "style" && f.name == "time.odin" ||
		key == "support/testkit" ||
		key == "tools/bench" ||
		strings.has_prefix(key, "tools/bench/") ||
		key == "support" && !f.is_test && enclosing_proc_name(w) == "receiver_recv_timeout" \
	)
}

@(private = "file")
check_selector :: proc(w: ^Walker, n: ^ast.Selector_Expr) {
	f := w.file
	path := import_path(f, n.expr)
	if path == "" {
		return
	}
	name := n.field.name
	lib := lib_code(f)
	lib_or_test := lib_or_test_code(f)
	switch path {
	case "core:math":
		if lib_or_test && slice.contains(banned_math[:], strip_float_suffix(name)) {
			report(
				f,
				n.pos,
				.Core_Math,
				"core:math's `%s` differs from libm in the last bits; call `libc.%s` (Rust's float methods call libm)",
				name,
				libc_name(name),
			)
		}
		if lib && slice.contains(support_rounding[:], strip_float_suffix(name)) {
			report(
				f,
				n.pos,
				.Core_Math,
				"core:math's `%s` works on the float's bits; `support.%s` is an instruction",
				name,
				strip_float_suffix(name),
			)
		}
	case "core:time":
		if lib_or_test && slice.contains(clock_reads[:], name) && !clock_exempt(w) {
			report(
				f,
				n.pos,
				.Clock,
				"`time.%s` reads the system clock; read time through style's `clock_now(clock)`, and wait on events in tests",
				name,
			)
		}
	case "base:runtime":
		if lib && name == "default_context" && !default_context_allowed(w) {
			report(
				f,
				n.pos,
				.Default_Context,
				"`runtime.default_context()` only in `support.thread_context` and ffi/c's `entry_context`, `library_context`, `ensure_runtime` and scratch-key destructor; set `context` from one of them",
			)
		}
	case "core:os", "core:c/libc":
		if lib && (name == "stderr" || name == "stdout") {
			report(f, n.pos, .Stderr, "library code never writes to `%s`; log with `support.log_event`", name)
		}
	}
}

// The libc name of a core:math proc: `atan2_f32` → `atan2f`, `ln` → `log`.
@(private = "file")
libc_name :: proc(name: string) -> string {
	base := strip_float_suffix(name)
	if base == "ln" {
		base = "log"
	}
	if strings.has_suffix(name, "_f32") || strings.has_suffix(name, "_f32le") || strings.has_suffix(name, "_f32be") {
		return strings.concatenate({base, "f"})
	}
	return base
}

@(private = "file")
check_type_assertion :: proc(w: ^Walker, n: ^ast.Type_Assertion) {
	f := w.file
	if !lib_code(f) {
		return
	}
	i := len(w.stack) - 2
	// `(x.(T))` and `&x.(T)` keep the assertion's values.
	for i >= 0 {
		#partial switch p in w.stack[i].derived {
		case ^ast.Paren_Expr:
			i -= 1
			continue
		case ^ast.Unary_Expr:
			if p.op.kind == .And {
				i -= 1
				continue
			}
		}
		break
	}
	if i < 0 {
		return
	}
	child := rawptr(w.stack[i + 1])
	two_valued := false
	#partial switch p in w.stack[i].derived {
	case ^ast.Value_Decl:
		two_valued = len(p.names) >= 2
	case ^ast.Assign_Stmt:
		two_valued = len(p.lhs) >= 2
	case ^ast.Or_Else_Expr:
		two_valued = rawptr(p.x) == child
	case ^ast.Or_Return_Expr, ^ast.Or_Branch_Expr:
		two_valued = true
	case ^ast.Return_Stmt:
		s := current_scope(w)
		two_valued = len(p.results) == 1 && s != nil && result_count(s.lit) >= 2
	}
	if !two_valued {
		report(
			f,
			n.pos,
			.Type_Assert,
			"a single-value type assertion panics on a mismatch; write `v, ok := x.(T)` (or `or_else`/`or_return`) and handle the failure",
		)
	}
}

@(private = "file")
result_count :: proc(lit: ^ast.Proc_Lit) -> int {
	if lit.type == nil || lit.type.results == nil {
		return 0
	}
	n := 0
	for field in lit.type.results.list {
		n += max(len(field.names), 1)
	}
	return n
}

@(private = "file")
check_value_decl :: proc(w: ^Walker, n: ^ast.Value_Decl) {
	f := w.file
	if attr, ok := has_attribute(n.attributes[:], "fini"); ok {
		report(f, attr.pos, .Fini, "no package declares `@(fini)`: exit work is the atexit gate's")
	}
	_, is_test := has_attribute(n.attributes[:], "test")
	if is_test {
		check_test_begin(w, n)
	}
}

@(private = "file")
check_test_begin :: proc(w: ^Walker, n: ^ast.Value_Decl) {
	f := w.file
	if len(n.values) != 1 {
		return
	}
	lit, is_lit := n.values[0].derived_expr.(^ast.Proc_Lit)
	if !is_lit || lit.body == nil {
		return
	}
	param := ""
	if lit.type != nil &&
	   lit.type.params != nil &&
	   len(lit.type.params.list) > 0 &&
	   len(lit.type.params.list[0].names) > 0 {
		param = ident_name(lit.type.params.list[0].names[0])
	}
	testkit := import_alias(f, "mln:support/testkit")
	ok := false
	if body, is_block := lit.body.derived_stmt.(^ast.Block_Stmt); is_block && len(body.stmts) > 0 {
		if es, is_expr := body.stmts[0].derived_stmt.(^ast.Expr_Stmt); is_expr {
			if call, is_call := es.expr.derived_expr.(^ast.Call_Expr);
			   is_call && len(call.args) >= 1 && ident_name(call.args[0]) == param {
				#partial switch c in call.expr.derived_expr {
				case ^ast.Selector_Expr:
					ok = testkit != "" && ident_name(c.expr) == testkit && c.field.name == "begin"
				case ^ast.Ident:
					ok = f.pkg.key == "support/testkit" && c.name == "begin"
				}
			}
		}
	}
	if !ok {
		name := ident_name(n.names[0]) if len(n.names) > 0 else "?"
		pos := n.names[0].pos if len(n.names) > 0 else n.pos
		report(
			f,
			pos,
			.Test_Begin,
			"the first statement of `@(test)` proc `%s` is `testkit.begin(%s)` (the hang timeout)",
			name,
			param if param != "" else "t",
		)
	}
}

@(private = "file")
mentions_name :: proc(e: ^ast.Expr, name: string) -> (pos: tokenizer.Pos, found: bool) {
	Search :: struct {
		name:  string,
		pos:   tokenizer.Pos,
		found: bool,
	}
	s := Search {
		name = name,
	}
	each_node(e, proc(node: ^ast.Node, s: ^Search) {
			#partial switch n in node.derived {
			case ^ast.Ident:
				if n.name == s.name && !s.found {
					s.pos, s.found = n.pos, true
				}
			case ^ast.Selector_Expr:
				if n.field.name == s.name && !s.found {
					s.pos, s.found = n.pos, true
				}
			}
		}, &s)
	return s.pos, s.found
}

@(private = "file")
check_allocator_error :: proc(w: ^Walker, n: ^ast.Proc_Type) {
	f := w.file
	if !lib_or_test_code(f) {
		return
	}
	// An allocator proc returns Allocator_Error by definition.
	if n.params != nil {
		for field in n.params.list {
			if field.type != nil {
				if _, found := mentions_name(field.type, "Allocator_Mode"); found {
					return
				}
			}
		}
	}
	for list in ([2]^ast.Field_List{n.params, n.results}) {
		if list == nil {
			continue
		}
		for field in list.list {
			if field.type == nil {
				continue
			}
			if pos, found := mentions_name(field.type, "Allocator_Error"); found {
				report(
					f,
					pos,
					.Allocator_Error,
					"signatures never carry `Allocator_Error`: allocation failure aborts, as in Rust (`try_reserve` → `support.fallible_scope`)",
				)
			}
		}
	}
}

// The `%` verbs and unformatted arguments of an fmt call: floats print through
// support's procs and enums by their debug names, not as fmt prints them.
@(private = "file")
check_format :: proc(w: ^Walker, n: ^ast.Call_Expr, name: string) {
	f := w.file
	formatted := strings.contains(name, "printf")
	first := 0
	switch {
	case strings.has_prefix(name, "sb"),
	     strings.has_prefix(name, "b"),
	     strings.has_prefix(name, "w"),
	     strings.has_prefix(name, "f"):
		first = 1
	}
	if first >= len(n.args) {
		return
	}
	if !formatted {
		for arg in n.args[first:] {
			check_format_arg(w, arg, 'v')
		}
		return
	}
	lit, ok := n.args[first].derived_expr.(^ast.Basic_Lit)
	if !ok || lit.tok.kind != .String {
		return
	}
	format := unquote(lit.tok.text)
	arg := first + 1
	for i := 0; i < len(format); i += 1 {
		if format[i] != '%' {
			continue
		}
		i += 1
		if i < len(format) && format[i] == '%' {
			continue
		}
		indexed := false
		for i < len(format) && strings.index_byte("+-# 0123456789.*[]", format[i]) >= 0 {
			if format[i] == '*' {
				arg += 1
			}
			if format[i] == '[' {
				indexed = true
			}
			i += 1
		}
		if i >= len(format) {
			break
		}
		verb := format[i]
		switch verb {
		case 'f', 'F', 'e', 'E', 'g', 'G', 'h', 'H':
			report(
				f,
				lit.pos,
				.Fmt_Verb,
				"`%%%c` prints a float as Odin does, not as Rust does; use `support.write_rust_display_f64/_f32` or `write_rust_debug_*`",
				verb,
			)
		case 'v', 'w':
			if !indexed && arg < len(n.args) {
				check_format_arg(w, n.args[arg], verb)
			}
		}
		arg += 1
	}
}

@(private = "file")
check_format_arg :: proc(w: ^Walker, arg: ^ast.Expr, verb: u8) {
	if _, named := arg.derived_expr.(^ast.Field_Value); named {
		return
	}
	switch expr_kind(w, arg) {
	case .Float:
		report(
			w.file,
			arg.pos,
			.Fmt_Verb,
			"`%%%c` of a float prints Odin's text, not Rust's; use `support.write_rust_display_f64/_f32` or `write_rust_debug_*`",
			verb,
		)
	case .Enum:
		report(
			w.file,
			arg.pos,
			.Fmt_Verb,
			"`%%%c` of an enum prints the Odin member name; print its debug name: `<enum>_debug_names[x]`, which derive_gen writes",
			verb,
		)
	case .Unknown, .Int, .Float_Elems, .Mixed:
	}
}

@(private = "file")
check_load :: proc(w: ^Walker, n: ^ast.Call_Expr, directive: string) {
	f := w.file
	l := w.l
	if len(n.args) == 0 {
		return
	}
	lit, ok := n.args[0].derived_expr.(^ast.Basic_Lit)
	if !ok || lit.tok.kind != .String {
		return
	}
	rel := unquote(lit.tok.text)
	target, _ := os.clean_path(join(os.dir(f.abs), rel), context.allocator)
	if !os.exists(target) {
		report(f, lit.pos, .Load_Path, "`#%s` path %q does not exist", directive, rel)
		return
	}
	// The package's own golden data is the one thing loaded from the Odin tree.
	if is_inside(target, join(f.pkg.abs, "testdata")) {
		return
	}
	// So is MSL that the crate's build.rs generates, checked in beside its file.
	if directive == "load" && os.dir(target) == f.pkg.abs && strings.has_suffix(target, ".metal") {
		for rust in f.sources {
			if crate_includes_generated(rust, os.base(target)) {
				return
			}
		}
	}
	// So are the packs of Vulkan modules that tools/spirv compiles.
	if directive == "load" && is_inside(target, l.collection) && strings.has_suffix(target, ".br") {
		return
	}
	if is_inside(target, l.collection) && !is_inside(target, l.repo) {
		report(
			f,
			lit.pos,
			.Load_Path,
			"`#%s` path %q points at a file of this tree; load the one of mln-rs in upstream/",
			directive,
			rel,
		)
		return
	}
	if directive == "load_directory" {
		return
	}
	named := ""
	for rust in f.sources {
		if !strings.has_suffix(rust, ".rs") {
			continue
		}
		if crate_includes(rust, target) {
			return
		}
		named = rust
	}
	if named != "" {
		report(
			f,
			lit.pos,
			.Load_Path,
			"%s does not `include_str!`/`include_bytes!` %q; `#load` the file the Rust code names",
			strings.trim_prefix(named, strings.concatenate({l.repo, "/"})),
			rel,
		)
	}
}

// Is `path` `dir` or below it?
is_inside :: proc(path, dir: string) -> bool {
	return strings.has_prefix(path, dir) && (len(path) == len(dir) || path[len(dir)] == '/')
}

// Does the crate source `rust` include `name` from its build.rs's output,
// `include_str!(concat!(env!("OUT_DIR"), "/<name>"))`?
crate_includes_generated :: proc(rust, name: string) -> bool {
	data, err := os.read_entire_file(rust, context.allocator)
	if err != nil {
		return false
	}
	src := strings.join(strings.fields(string(data)), "")
	return strings.contains(src, strings.concatenate({`include_str!(concat!(env!("OUT_DIR"),"/`, name, `"))`}))
}

// Does the crate source `rust` name `target` in an `include_str!` or
// `include_bytes!`? A literal path resolves against the source's directory,
// `env!("CARGO_MANIFEST_DIR")` against its crate's. An include built by a macro
// matches when the source mentions the target's name.
crate_includes :: proc(rust, target: string) -> bool {
	data, err := os.read_entire_file(rust, context.allocator)
	if err != nil {
		return false
	}
	src := string(data)
	dynamic_include := false
	for macro in ([2]string{"include_str!", "include_bytes!"}) {
		rest := src
		for {
			at := strings.index(rest, macro)
			if at < 0 {
				break
			}
			rest = rest[at + len(macro):]
			open := strings.index_byte(rest, '(')
			if open < 0 {
				break
			}
			depth := 0
			end := open
			for end < len(rest) {
				switch rest[end] {
				case '(':
					depth += 1
				case ')':
					depth -= 1
				}
				if depth == 0 {
					break
				}
				end += 1
			}
			args := rest[open + 1:min(end, len(rest))]
			path := strings.builder_make()
			manifest := false
			s := args
			for {
				q := strings.index_byte(s, '"')
				if q < 0 {
					break
				}
				close := strings.index_byte(s[q + 1:], '"')
				if close < 0 {
					break
				}
				piece := s[q + 1:q + 1 + close]
				if piece == "CARGO_MANIFEST_DIR" {
					manifest = true
				} else {
					strings.write_string(&path, piece)
				}
				s = s[q + close + 2:]
			}
			if strings.contains(args, "$") || strings.contains(args, "OUT_DIR") {
				dynamic_include = true
				continue
			}
			base := crate_dir(rust) if manifest else os.dir(rust)
			resolved, _ := os.clean_path(join(base, strings.to_string(path)), context.allocator)
			if resolved == target {
				return true
			}
		}
	}
	return dynamic_include && strings.contains(src, os.stem(target))
}

// The directory of the nearest Cargo.toml above `path`.
@(private = "file")
crate_dir :: proc(path: string) -> string {
	dir := os.dir(path)
	for {
		if os.is_file(join(dir, "Cargo.toml")) {
			return dir
		}
		parent := os.dir(dir)
		if parent == dir || parent == "" {
			return os.dir(path)
		}
		dir = parent
	}
}
