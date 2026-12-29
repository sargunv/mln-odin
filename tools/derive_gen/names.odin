package mln_tools_derive_gen

// The names of generated declarations.

import "core:odin/ast"
import "core:slice"
import "core:strings"

// `CamelCase` → `snake_case`, keeping acronym runs together: `ValueConverter` →
// `value_converter`, `HTTPSource` → `http_source`, `UniformBlock` → `uniform_block`.
snake_case :: proc(name: string) -> string {
	b := strings.builder_make()
	for i := 0; i < len(name); i += 1 {
		c := name[i]
		is_upper := c >= 'A' && c <= 'Z'
		if is_upper && i > 0 {
			prev := name[i - 1]
			prev_lower := (prev >= 'a' && prev <= 'z') || (prev >= '0' && prev <= '9')
			next_lower := i + 1 < len(name) && name[i + 1] >= 'a' && name[i + 1] <= 'z'
			prev_upper := prev >= 'A' && prev <= 'Z'
			if prev_lower || (prev_upper && next_lower) {
				strings.write_byte(&b, '_')
			}
		}
		strings.write_byte(&b, is_upper ? c + ('a' - 'A') : c)
	}
	return strings.to_string(b)
}

// An Ada_Case Odin type name's snake form: `Circle_Paint_Properties` → `circle_paint_properties`.
odin_snake :: strings.to_lower

// An Ada_Case Odin type name's constant form: `Test_UBO` → `TEST_UBO`.
screaming :: strings.to_upper

// The name an Ada_Case name prints as: `Text_Fit` → `TextFit`.
debug_name :: proc(name: string) -> string {
	s, _ := strings.remove_all(name, "_")
	return s
}

// Odin's primitive types, which name their impls by themselves (`f64_eval`).
PRIMITIVES :: []string {
	"bool",
	"b8",
	"b16",
	"b32",
	"b64",
	"i8",
	"i16",
	"i32",
	"i64",
	"i128",
	"int",
	"u8",
	"u16",
	"u32",
	"u64",
	"u128",
	"uint",
	"uintptr",
	"f16",
	"f32",
	"f64",
	"rune",
	"string",
	"cstring",
	"rawptr",
	"typeid",
	"any",
}

// The primitives that `mln_wire` has procs for.
WIRE_PRIMITIVES :: []string {
	"bool",
	"u8",
	"i8",
	"u16",
	"u32",
	"u64",
	"int",
	"i16",
	"i32",
	"i64",
	"f32",
	"f64",
	"rune",
	"string",
}

// The `<type_snake>` of a type expression: impl procs are
// `<type_snake>_<method>`.
type_snake :: proc(expr: ^ast.Expr) -> (snake: string, ok: bool) {
	#partial switch e in expr.derived_expr {
	case ^ast.Ident:
		if slice.contains(PRIMITIVES, e.name) {
			return e.name, true
		}
		return odin_snake(e.name), true
	case ^ast.Selector_Expr:
		return odin_snake(e.field.name), true
	case ^ast.Call_Expr:
		if callee, is_ident := e.expr.derived_expr.(^ast.Ident); is_ident && callee.name == "Maybe" {
			return "maybe", true
		}
		return type_snake(e.expr)
	case ^ast.Dynamic_Array_Type:
		return "dynamic", true
	case ^ast.Array_Type:
		return e.len == nil ? "slice" : "array", true
	case ^ast.Map_Type:
		return "map", true
	case ^ast.Matrix_Type:
		return "matrix", true
	case ^ast.Struct_Type:
		if len(e.fields.list) == 0 {
			return "empty", true
		}
	case ^ast.Paren_Expr:
		return type_snake(e.expr)
	}
	return
}
