package mln_tools_derive_gen

// What `derive(Debug)` writes: the names of an enum's members, as logs and
// errors print them.

import "core:odin/ast"
import "core:strings"

// The text of a `// debug:"Name"` line comment on `line`, if there is one.
debug_comment_on :: proc(src: ^Source, line: int) -> (name: string, found: bool) {
	for group in src.file.comments {
		for tok in group.list {
			if tok.pos.line != line || !strings.has_prefix(tok.text, "//") {
				continue
			}
			text := strings.trim_space(tok.text[2:])
			if !strings.has_prefix(text, "debug:\"") ||
			   !strings.has_suffix(text, "\"") ||
			   len(text) < len("debug:\"\"") {
				continue
			}
			return text[len("debug:\""):len(text) - 1], true
		}
	}
	return
}

// The most entries a `#sparse` names table of a flag enum spans: one whose bits reach further
// (`1 << 17`) gets a proc instead.
SPARSE_SPAN_LIMIT :: 256

// The value of a constant integer expression of an enum member: literals, parentheses, unary
// `-` and `~`, and `<<`, `>>`, `|`, `&`, `+`, `-`, `*`. ok = false for anything else.
enum_value :: proc(expr: ^ast.Expr) -> (value: i64, ok: bool) {
	#partial switch e in expr.derived_expr {
	case ^ast.Basic_Lit:
		return parse_integer_literal(e.tok.text)
	case ^ast.Paren_Expr:
		return enum_value(e.expr)
	case ^ast.Unary_Expr:
		v := enum_value(e.expr) or_return
		switch e.op.text {
		case "-":
			return -v, true
		case "+":
			return v, true
		case "~":
			return ~v, true
		}
	case ^ast.Binary_Expr:
		a := enum_value(e.left) or_return
		b := enum_value(e.right) or_return
		switch e.op.text {
		case "<<":
			return a << u64(b), b >= 0 && b < 64
		case ">>":
			return a >> u64(b), b >= 0 && b < 64
		case "|":
			return a | b, true
		case "&":
			return a & b, true
		case "+":
			return a + b, true
		case "-":
			return a - b, true
		case "*":
			return a * b, true
		}
	}
	return
}

parse_integer_literal :: proc(text: string) -> (value: i64, ok: bool) {
	digits, _ := strings.remove_all(text, "_", context.temp_allocator)
	base: i64 = 10
	switch {
	case strings.has_prefix(digits, "0x"):
		base, digits = 16, digits[2:]
	case strings.has_prefix(digits, "0b"):
		base, digits = 2, digits[2:]
	case strings.has_prefix(digits, "0o"):
		base, digits = 8, digits[2:]
	}
	if digits == "" {
		return
	}
	for c in digits {
		d: i64
		switch c {
		case '0' ..= '9':
			d = i64(c - '0')
		case 'a' ..= 'f':
			d = i64(c - 'a' + 10)
		case 'A' ..= 'F':
			d = i64(c - 'A' + 10)
		case:
			return
		}
		if d >= base {
			return
		}
		value = value * base + d
	}
	return value, true
}

// The span of an enum's values, max - min + 1, and whether each value is a single bit or zero
// (a flag enum); ok = false when a value isn't a constant this tool evaluates.
enum_span :: proc(t: ^ast.Enum_Type) -> (span: i64, flags: bool, ok: bool) {
	next: i64 = 0
	lo, hi: i64
	first := true
	flags = true
	for field in t.fields {
		v := next
		#partial switch f in field.derived_expr {
		case ^ast.Field_Value:
			v = enum_value(f.value) or_return
		case ^ast.Ident:
		case:
			return
		}
		if first || v < lo {
			lo = v
		}
		if first || v > hi {
			hi = v
		}
		first = false
		flags &&= v >= 0 && v & (v - 1) == 0
		next = v + 1
	}
	return hi - lo + 1, flags, true
}

// Whether `derive(Debug)` of `decl` writes the proc `<enum>_debug_name` rather than a table: a flag
// enum whose bits span more than a table should. Other enums get a table, `#sparse` when their values
// are explicit.
debug_is_proc :: proc(decl: ^Type_Decl) -> bool {
	t := decl.value.derived_expr.(^ast.Enum_Type) or_return
	_, explicit := enum_members(t)
	span, flags, known := enum_span(t)
	return explicit && known && flags && span > SPARSE_SPAN_LIMIT
}

emit_debug :: proc(o: ^Out, decl: ^Type_Decl) {
	src := decl.source
	t, ok := decl.value.derived_expr.(^ast.Enum_Type)
	if !ok {
		error_at(
			o.pkg,
			src.path,
			decl.marker_pos,
			"`derive(Debug)` is for an enum: a struct or union prints with `fmt`",
		)
		return
	}
	members, explicit := enum_members(t)
	if len(members) == 0 {
		error_at(o.pkg, src.path, decl.pos, "`derive(Debug)` of an enum without members")
		return
	}
	width := 0
	for m in members {
		width = max(width, len(m.name))
	}
	names: [dynamic]string
	for m in members {
		name, overridden := debug_comment_on(src, m.pos.line)
		if !overridden {
			name = debug_name(m.name)
		}
		append(&names, name)
	}
	private := private_attribute(decl.visibility, src.is_test) != ""
	if debug_is_proc(decl) {
		// Flag values or a wide code space: a table indexed by value would span them all.
		start_decl(o, strings.concatenate({odin_snake(decl.name), "_debug_name"}))
		ln(o, 0, "// The name logs and errors print for `e`: \"\" for a value no member has.")
		if private {
			ln(o, 0, "@(private)")
		}
		ln(o, 0, odin_snake(decl.name), "_debug_name :: proc \"contextless\" (e: ", decl.name, ") -> string {")
		ln(o, 1, "switch e {")
		for m, i in members {
			ln(o, 1, "case .", m.name, ":")
			ln(o, 2, "return \"", names[i], "\"")
		}
		ln(o, 1, "}")
		ln(o, 1, "return \"\"")
		ln(o, 0, "}")
		return
	}
	start_decl(o, strings.concatenate({odin_snake(decl.name), "_debug_names"}))
	ln(o, 0, "// The name logs and errors print for each member.")
	ln(o, 0, private ? "@(rodata, private)" : "@(rodata)")
	ln(o, 0, odin_snake(decl.name), "_debug_names := ", explicit ? "#sparse" : "", "[", decl.name, "]string {")
	for m, i in members {
		ln(o, 1, ".", m.name, strings.repeat(" ", width - len(m.name)), " = \"", names[i], "\",")
	}
	ln(o, 0, "}")
}
