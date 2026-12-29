package mln_tools_lint

import "core:odin/ast"
import "core:slice"
import "core:strings"

// What the lint knows of an expression's type without a type checker: enough
// to see float→int conversions and float or enum format arguments.
Kind :: enum u8 {
	Unknown,
	Float,
	Int,
	Enum,
	Float_Elems, // an array, slice, matrix or vector of floats: an element is a Float
	Mixed, // in a name table only: declared with different kinds; reads as Unknown
}

@(private, rodata)
float_types := [?]string{"f16", "f32", "f64", "f16le", "f16be", "f32le", "f32be", "f64le", "f64be"}

@(private, rodata)
int_types := [?]string {
	"int",
	"uint",
	"uintptr",
	"byte",
	"rune",
	"i8",
	"i16",
	"i32",
	"i64",
	"i128",
	"u8",
	"u16",
	"u32",
	"u64",
	"u128",
	"i16le",
	"i32le",
	"i64le",
	"i128le",
	"u16le",
	"u32le",
	"u64le",
	"u128le",
	"i16be",
	"i32be",
	"i64be",
	"i128be",
	"u16be",
	"u32be",
	"u64be",
	"u128be",
}

// core:c's float and integer type names.
@(private, rodata)
c_float_types := [?]string{"float", "double"}
@(private, rodata)
c_int_types := [?]string {
	"char",
	"schar",
	"uchar",
	"short",
	"ushort",
	"int",
	"uint",
	"long",
	"ulong",
	"longlong",
	"ulonglong",
	"size_t",
	"ssize_t",
	"int8_t",
	"int16_t",
	"int32_t",
	"int64_t",
	"uint8_t",
	"uint16_t",
	"uint32_t",
	"uint64_t",
}

// core:math procs (and their `_f16`/`_f32`/`_f64` forms) that return a float.
@(private, rodata)
math_float_procs := [?]string {
	"floor",
	"ceil",
	"round",
	"trunc",
	"sqrt",
	"sin",
	"cos",
	"tan",
	"asin",
	"acos",
	"atan",
	"atan2",
	"sinh",
	"cosh",
	"tanh",
	"pow",
	"exp",
	"exp2",
	"ln",
	"log",
	"log2",
	"log10",
	"log1p",
	"mod",
	"remainder",
	"fma",
	"lerp",
	"unlerp",
	"remap",
	"wrap",
	"to_radians",
	"to_degrees",
	"hypot",
	"cbrt",
	"copy_sign",
	"inf_f16",
	"inf_f32",
	"inf_f64",
	"nan_f16",
	"nan_f32",
	"nan_f64",
}

@(private, rodata)
math_float_consts := [?]string {
	"PI",
	"TAU",
	"E",
	"SQRT_TWO",
	"SQRT_THREE",
	"SQRT_FIVE",
	"LN2",
	"LN10",
	"F32_EPSILON",
	"F64_EPSILON",
	"F32_MAX",
	"F64_MAX",
	"F32_MIN",
	"F64_MIN",
}

// support's procs that round a float to an integer, which core:math has too.
@(private, rodata)
support_rounding := [?]string{"floor", "ceil", "trunc", "round"}

// core:c/libc procs that return a float (each also with its `f` form).
@(private, rodata)
libc_float_procs := [?]string {
	"floor",
	"ceil",
	"round",
	"trunc",
	"fmod",
	"sqrt",
	"pow",
	"exp",
	"exp2",
	"expm1",
	"log",
	"log2",
	"log10",
	"log1p",
	"sin",
	"cos",
	"tan",
	"asin",
	"acos",
	"atan",
	"atan2",
	"sinh",
	"cosh",
	"tanh",
	"hypot",
	"cbrt",
	"fabs",
	"fma",
	"nearbyint",
	"rint",
	"copysign",
	"fmin",
	"fmax",
}

@(private, rodata)
swizzle_fields := [?]string{"x", "y", "z", "w", "r", "g", "b", "a"}

@(private, rodata)
float_suffixes := [?]string{"_f16", "_f32", "_f64", "_f16le", "_f32le", "_f64le", "_f16be", "_f32be", "_f64be"}

// `name` without a trailing `_f32`-style suffix.
strip_float_suffix :: proc(name: string) -> string {
	for s in float_suffixes {
		if strings.has_suffix(name, s) {
			return name[:len(name) - len(s)]
		}
	}
	return name
}

// What the lint knows of a declared name: its kind, and its type when the
// declaration shows it.
Var :: struct {
	kind: Kind,
	type: ^ast.Expr, // nil when unknown
}

// The package's declarations the kind heuristics read.
Package_Types :: struct {
	types:   map[string]Kind, // type name → the kind of its values
	decls:   map[string]^ast.Expr, // type name → the type it declares
	values:  map[string]Var, // package-level constant or variable
	results: map[string]Var, // proc with one result → that result
}

kind_read :: proc(m: map[string]Kind, name: string) -> (k: Kind, ok: bool) {
	k, ok = m[name]
	if k == .Mixed {
		k = .Unknown
	}
	return
}

// Records `name`; a name declared twice (in two scopes or `when` arms) keeps
// only what both declarations agree on.
var_add :: proc(m: ^map[string]Var, name: string, v: Var) {
	if old, ok := m[name]; ok {
		m[name] = {
			kind = old.kind if old.kind == v.kind else .Mixed,
			type = old.type if old.type == v.type else nil,
		}
		return
	}
	m[name] = v
}

// Is `e` a type expression that declares or names a type (as opposed to a
// constant's value)?
is_type_expr :: proc(e: ^ast.Expr) -> bool {
	#partial switch n in e.derived_expr {
	case ^ast.Struct_Type,
	     ^ast.Union_Type,
	     ^ast.Enum_Type,
	     ^ast.Bit_Set_Type,
	     ^ast.Bit_Field_Type,
	     ^ast.Distinct_Type,
	     ^ast.Array_Type,
	     ^ast.Dynamic_Array_Type,
	     ^ast.Fixed_Capacity_Dynamic_Array_Type,
	     ^ast.Map_Type,
	     ^ast.Pointer_Type,
	     ^ast.Multi_Pointer_Type,
	     ^ast.Matrix_Type,
	     ^ast.Proc_Type,
	     ^ast.Helper_Type,
	     ^ast.Typeid_Type:
		return true
	case ^ast.Ident:
		return slice.contains(float_types[:], n.name) || slice.contains(int_types[:], n.name)
	}
	return false
}

// The kind of the values of type `t`.
type_kind :: proc(f: ^File, t: ^ast.Expr) -> Kind {
	if t == nil {
		return .Unknown
	}
	#partial switch n in t.derived_expr {
	case ^ast.Ident:
		if slice.contains(float_types[:], n.name) {
			return .Float
		}
		if slice.contains(int_types[:], n.name) {
			return .Int
		}
		k, _ := kind_read(f.pkg.types.types, n.name)
		return k
	case ^ast.Selector_Expr:
		if import_path(f, n.expr) == "core:c" {
			if slice.contains(c_float_types[:], n.field.name) {
				return .Float
			}
			if slice.contains(c_int_types[:], n.field.name) {
				return .Int
			}
		}
	case ^ast.Distinct_Type:
		return type_kind(f, n.type)
	case ^ast.Helper_Type:
		return type_kind(f, n.type)
	case ^ast.Paren_Expr:
		return type_kind(f, n.expr)
	case ^ast.Enum_Type:
		return .Enum
	case ^ast.Array_Type:
		if type_kind(f, n.elem) == .Float {
			return .Float_Elems
		}
	case ^ast.Dynamic_Array_Type:
		if type_kind(f, n.elem) == .Float {
			return .Float_Elems
		}
	case ^ast.Matrix_Type:
		if type_kind(f, n.elem) == .Float {
			return .Float_Elems
		}
	}
	return .Unknown
}

// Is `e` a type that converts to an integer: `int(x)`, `u8(x)`, a package's
// `distinct u32`?
is_int_type :: proc(f: ^File, e: ^ast.Expr) -> bool {
	#partial switch n in e.derived_expr {
	case ^ast.Ident:
		if slice.contains(int_types[:], n.name) {
			return true
		}
		k, ok := kind_read(f.pkg.types.types, n.name)
		return ok && k == .Int
	case ^ast.Selector_Expr:
		return import_path(f, n.expr) == "core:c" && slice.contains(c_int_types[:], n.field.name)
	}
	return false
}

// `t` with the package's type names, pointers, `distinct` and parentheses
// looked through; nil when it is unknown.
resolve_type :: proc(f: ^File, t: ^ast.Expr) -> ^ast.Expr {
	t := t
	for _ in 0 ..< 16 {
		if t == nil {
			return nil
		}
		#partial switch n in t.derived_expr {
		case ^ast.Ident:
			t = f.pkg.types.decls[n.name]
		case ^ast.Pointer_Type:
			t = n.elem
		case ^ast.Distinct_Type:
			t = n.type
		case ^ast.Paren_Expr:
			t = n.expr
		case ^ast.Helper_Type:
			t = n.type
		case:
			return t
		}
	}
	return nil
}

// The type of the elements of the array, slice, `[dynamic]` or map type `t`.
elem_type :: proc(f: ^File, t: ^ast.Expr) -> ^ast.Expr {
	r := resolve_type(f, t)
	if r == nil {
		return nil
	}
	#partial switch n in r.derived_expr {
	case ^ast.Array_Type:
		return n.elem
	case ^ast.Dynamic_Array_Type:
		return n.elem
	case ^ast.Fixed_Capacity_Dynamic_Array_Type:
		return n.elem
	case ^ast.Multi_Pointer_Type:
		return n.elem
	case ^ast.Map_Type:
		return n.value
	}
	return nil
}

// The type of field `name` of the struct type `t` (through `using` fields).
field_type :: proc(f: ^File, t: ^ast.Expr, name: string, depth := 0) -> ^ast.Expr {
	r := resolve_type(f, t)
	if r == nil || depth > 4 {
		return nil
	}
	st, ok := r.derived_expr.(^ast.Struct_Type)
	if !ok || st.fields == nil {
		return nil
	}
	for field in st.fields.list {
		for n in field.names {
			if ident_name(n) == name {
				return field.type
			}
		}
	}
	for field in st.fields.list {
		if .Using not_in field.flags {
			continue
		}
		if ft := field_type(f, field.type, name, depth + 1); ft != nil {
			return ft
		}
	}
	return nil
}

// Fills `pkg.types` from every file's declarations.
collect_package_types :: proc(pkg: ^Package) {
	pkg.types.types = make(map[string]Kind)
	pkg.types.decls = make(map[string]^ast.Expr)
	pkg.types.values = make(map[string]Var)
	pkg.types.results = make(map[string]Var)
	// Types first, twice so an alias of a later declaration resolves.
	for _ in 0 ..< 2 {
		for f in pkg.files {
			if f.node == nil {
				continue
			}
			each_package_decl(f, proc(f: ^File, decl: ^ast.Value_Decl) {
				if decl.is_mutable {
					return
				}
				for name, i in decl.names {
					if i < len(decl.values) && is_type_expr(decl.values[i]) {
						f.pkg.types.types[ident_name(name)] = type_kind(f, decl.values[i])
						f.pkg.types.decls[ident_name(name)] = decl.values[i]
					}
				}
			})
		}
	}
	for f in pkg.files {
		if f.node == nil {
			continue
		}
		each_package_decl(
			f,
			proc(f: ^File, decl: ^ast.Value_Decl) {
				w := Walker {
					file = f,
				}
				for name_expr, i in decl.names {
					name := ident_name(name_expr)
					value: ^ast.Expr = decl.values[i] if i < len(decl.values) else nil
					switch {
					case value != nil && is_type_expr(value) && !decl.is_mutable:
					// a type: done above
					case value != nil && is_proc_lit(value):
						lit := value.derived_expr.(^ast.Proc_Lit) or_break
						if lit.type != nil &&
						   lit.type.results != nil &&
						   len(lit.type.results.list) == 1 &&
						   len(lit.type.results.list[0].names) <= 1 {
							result := lit.type.results.list[0].type
							var_add(&f.pkg.types.results, name, {type_kind(f, result), result})
						}
					case decl.type != nil:
						var_add(&f.pkg.types.values, name, {type_kind(f, decl.type), decl.type})
					case value != nil:
						var_add(&f.pkg.types.values, name, {expr_kind(&w, value), expr_type(&w, value)})
					}
				}
			},
		)
	}
}

is_proc_lit :: proc(e: ^ast.Expr) -> bool {
	_, ok := e.derived_expr.(^ast.Proc_Lit)
	return ok
}

// Calls `fn` for every node under `root`, with `data`.
each_node :: proc(root: ^ast.Node, fn: proc(node: ^ast.Node, data: ^$D), data: ^D) {
	Each :: struct {
		fn:   proc(node: ^ast.Node, data: ^D),
		data: ^D,
	}
	each := Each{fn, data}
	v := ast.Visitor {
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			if node == nil {
				return nil
			}
			each := (^Each)(v.data)
			each.fn(node, each.data)
			return v
		},
		data = &each,
	}
	ast.walk(&v, root)
}

// A name as the innermost scope that declares it, else the package, knows it.
lookup_var :: proc(w: ^Walker, name: string) -> (v: Var, ok: bool) {
	#reverse for s in w.scopes {
		if v, ok = s.vars[name]; ok {
			break
		}
	}
	if !ok {
		v, ok = w.file.pkg.types.values[name]
	}
	if v.kind == .Mixed {
		v.kind = .Unknown
	}
	return
}

// The type of `e` where its declarations show it; nil when unknown.
expr_type :: proc(w: ^Walker, e: ^ast.Expr) -> ^ast.Expr {
	if e == nil {
		return nil
	}
	f := w.file
	#partial switch n in e.derived_expr {
	case ^ast.Ident:
		v, _ := lookup_var(w, n.name)
		return v.type
	case ^ast.Paren_Expr:
		return expr_type(w, n.expr)
	case ^ast.Deref_Expr:
		return expr_type(w, n.expr)
	case ^ast.Unary_Expr:
		if n.op.kind == .And {
			return expr_type(w, n.expr)
		}
	case ^ast.Comp_Lit:
		return n.type
	case ^ast.Type_Cast:
		return n.type
	case ^ast.Selector_Expr:
		if import_path(f, n.expr) != "" {
			return nil
		}
		return field_type(f, expr_type(w, n.expr), n.field.name)
	case ^ast.Index_Expr:
		return elem_type(f, expr_type(w, n.expr))
	case ^ast.Call_Expr:
		callee := ast.unparen_expr(n.expr)
		if id, ok := callee.derived_expr.(^ast.Ident); ok {
			if id.name == "new" && len(n.args) == 1 {
				return n.args[0]
			}
			if is_type_name(f, id.name) {
				return callee
			}
			v, _ := f.pkg.types.results[id.name]
			return v.type
		}
	}
	return nil
}

is_type_name :: proc(f: ^File, name: string) -> bool {
	return slice.contains(float_types[:], name) || slice.contains(int_types[:], name) || name in f.pkg.types.types
}

// The kind of the value of `e`, from what the walker knows.
expr_kind :: proc(w: ^Walker, e: ^ast.Expr) -> Kind {
	if e == nil {
		return .Unknown
	}
	f := w.file
	#partial switch n in e.derived_expr {
	case ^ast.Basic_Lit:
		#partial switch n.tok.kind {
		case .Float:
			return .Float
		case .Integer:
			return .Int
		}
	case ^ast.Ident:
		v, _ := lookup_var(w, n.name)
		return v.kind
	case ^ast.Paren_Expr:
		return expr_kind(w, n.expr)
	case ^ast.Unary_Expr:
		#partial switch n.op.kind {
		case .Add, .Sub:
			return expr_kind(w, n.expr)
		}
	case ^ast.Binary_Expr:
		#partial switch n.op.kind {
		case .Add, .Sub, .Mul, .Quo, .Mod, .Mod_Mod:
			return kind_join(expr_kind(w, n.left), expr_kind(w, n.right))
		}
	case ^ast.Ternary_If_Expr:
		return kind_join(expr_kind(w, n.x), expr_kind(w, n.y))
	case ^ast.Ternary_When_Expr:
		return kind_join(expr_kind(w, n.x), expr_kind(w, n.y))
	case ^ast.Type_Cast:
		if n.tok.kind == .Cast {
			return type_kind(f, n.type)
		}
	case ^ast.Index_Expr:
		if t := expr_type(w, e); t != nil {
			return type_kind(f, t)
		}
		if expr_kind(w, n.expr) == .Float_Elems {
			return .Float
		}
	case ^ast.Selector_Expr:
		return selector_kind(w, n)
	case ^ast.Call_Expr:
		return call_kind(w, n)
	}
	return .Unknown
}

// Float wins: an arithmetic expression with a float operand is a float.
kind_join :: proc(a, b: Kind) -> Kind {
	if a == .Float_Elems || b == .Float_Elems {
		return .Float_Elems
	}
	if a == .Float || b == .Float {
		return .Float
	}
	if a == .Int && b == .Int {
		return .Int
	}
	return .Unknown
}

// A field's kind comes from the declared type of what it is read from; a
// field of a value whose type the lint can't see is Unknown.
selector_kind :: proc(w: ^Walker, n: ^ast.Selector_Expr) -> Kind {
	f := w.file
	field := n.field.name
	if path := import_path(f, n.expr); path != "" {
		if path == "core:math" && slice.contains(math_float_consts[:], field) {
			return .Float
		}
		return .Unknown
	}
	if id, ok := n.expr.derived_expr.(^ast.Ident); ok {
		if k, is_type := kind_read(f.pkg.types.types, id.name); is_type && k == .Enum {
			return .Enum
		}
	}
	if t := field_type(f, expr_type(w, n.expr), field); t != nil {
		return type_kind(f, t)
	}
	if expr_kind(w, n.expr) == .Float_Elems && slice.contains(swizzle_fields[:], field) {
		return .Float
	}
	return .Unknown
}

call_kind :: proc(w: ^Walker, n: ^ast.Call_Expr) -> Kind {
	f := w.file
	callee := ast.unparen_expr(n.expr)
	#partial switch c in callee.derived_expr {
	case ^ast.Ident:
		if slice.contains(float_types[:], c.name) {
			return .Float
		}
		if slice.contains(int_types[:], c.name) {
			return .Int
		}
		if k, ok := kind_read(f.pkg.types.types, c.name); ok {
			return k
		}
		if v, ok := f.pkg.types.results[c.name]; ok {
			return .Unknown if v.kind == .Mixed else v.kind
		}
		switch c.name {
		case "min", "max", "abs", "clamp":
			k := Kind.Unknown
			for arg in n.args {
				ak := expr_kind(w, arg)
				if ak == .Float {
					return .Float
				}
				if ak == .Int {
					k = .Int
				}
			}
			return k
		}
	case ^ast.Selector_Expr:
		switch import_path(f, c.expr) {
		case "core:math":
			if slice.contains(math_float_procs[:], strip_float_suffix(c.field.name)) {
				return .Float
			}
		case "mln:support":
			if slice.contains(support_rounding[:], c.field.name) {
				return .Float
			}
		case "core:c/libc":
			name := c.field.name
			if slice.contains(libc_float_procs[:], name) ||
			   strings.has_suffix(name, "f") && slice.contains(libc_float_procs[:], name[:len(name) - 1]) {
				return .Float
			}
		case "core:c":
			if slice.contains(c_float_types[:], c.field.name) {
				return .Float
			}
			if slice.contains(c_int_types[:], c.field.name) {
				return .Int
			}
		}
	}
	return .Unknown
}
