package mln_style

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

// `["let", name, value, ..., result]`.
// derive(Wire)
@(private)
Let :: struct {
	// The type is spelled out: an alias declared in another file doesn't
	// resolve inside this type cycle.
	bindings: Sorted_Map(string, ^Shared_Expr), // Each bound expression Strong.
	result:   Expr,
}

// The copy borrows the bound expressions.
@(private)
@(require_results)
let_clone :: proc(self: ^Let, allocator := context.allocator) -> Let {
	bindings := sorted_map_clone(&self.bindings, proc(name: ^string, allocator: runtime.Allocator) -> string {
			return strings.clone(name^, allocator)
		}, allocator = allocator)
	return Let{bindings = bindings, result = expr_clone(&self.result, allocator)}
}

@(private)
@(require_results)
let_equal :: proc(a, b: ^Let) -> bool {
	equal :: proc(a, b: ^^Shared_Expr) -> bool {
		return expr_equal(&a^.expr, &b^.expr)
	}
	return sorted_map_equal(&a.bindings, &b.bindings, equal) && expr_equal(&a.result, &b.result)
}

// `["let", name, value, ..., result]`: the first binding of a name wins.
// Errors go into `ctx`, which keeps the bound expressions while it lives.
@(private)
let_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.

	length := convertible_array_length(value)

	if length < 4 {
		parsing_context_error(ctx, fmt.tprintf("Expected at least 3 arguments, but found %d instead.", length - 1))
		return {}, false
	}

	bindings := sorted_map_make(string, ^Shared_Expr, nil, nil, allocator = context.temp_allocator)
	for i := 1; i < length - 1; i += 2 {
		name_member := convertible_array_member(value, i)
		name, is_string := convertible_to_string(&name_member, context.temp_allocator)
		if !is_string {
			parsing_context_error_at(
				ctx,
				fmt.tprintf("Expected string, but found %s instead.", json_type(&name_member)),
				i,
			)
			return {}, false
		}

		is_valid_name := true
		for at in 0 ..< len(name) {
			switch name[at] {
			case '0' ..= '9', 'A' ..= 'Z', 'a' ..= 'z', '_':
			case:
				is_valid_name = false
			}
		}
		if !is_valid_name {
			parsing_context_error_at(ctx, "Variable names must contain only alphanumeric characters or '_'.", 1)
			return {}, false
		}

		value_member := convertible_array_member(value, i + 1)
		binding_value := parsing_context_parse(ctx, &value_member, i + 1, nil, nil) or_return

		// The first binding of a name wins.
		switch entry in sorted_map_entry(&bindings, name) {
		case Occupied_Entry(string, ^Shared_Expr):
		case Vacant_Entry(string, ^Shared_Expr):
			vacant_entry_insert(entry, parsing_context_bind(ctx, binding_value))
		}
	}

	result_member := convertible_array_member(value, length - 1)
	expected, expects := parsing_context_expected(ctx)
	result := parsing_context_parse_with_bindings(
		ctx,
		&result_member,
		length - 1,
		expected if expects else nil,
		&bindings,
	) or_return

	return expr_make(new_clone(Let{bindings = bindings, result = result}, context.temp_allocator)), true
}

// The operand at `i`: each bound expression, in name order, then the result.
@(private, require_results)
let_operand :: proc(self: ^Let, i: int) -> (operand: ^Expr, ok: bool) {
	bindings := sorted_map_values(&self.bindings)
	if binding, found := slice.get(bindings, i); found {
		return &binding.expr, true
	}
	return &self.result, i == len(bindings)
}

// `["let", name, value, ..., result]`, the bindings in name order. Returns
// memory from `allocator`; free it with `feature_value_destroy`.
@(private)
@(require_results)
let_serialize :: proc(self: ^Let, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, strings.clone("let", allocator))
	it := sorted_map_iter(&self.bindings)
	for name, value in sorted_map_iter_next(&it) {
		append(&serialized, strings.clone(name, allocator))
		append(&serialized, expr_serialize(&value^.expr, allocator))
	}
	append(&serialized, expr_serialize(&self.result, allocator))
	return serialized
}

// `["var", name]`: the expression its enclosing `let` bound to the name,
// which it evaluates in its place.
// derive(Wire)
@(private)
Var :: struct {
	name:  string,
	// The bound expression, shared with the `let`'s bindings.
	value: ^Shared_Expr `wire:"with=bound_expr"`, // Strong.
}

// The copy borrows the bound expression.
@(private)
@(require_results)
var_clone :: proc(self: ^Var, allocator := context.allocator) -> Var {
	return Var{name = strings.clone(self.name, allocator), value = self.value}
}

@(private)
@(require_results)
var_equal :: proc(a, b: ^Var) -> bool {
	return a.name == b.name && expr_equal(&a.value.expr, &b.value.expr)
}

// `["var", name]`, which shares the expression an enclosing `let` bound to
// the name. Errors go into `ctx`.
@(private)
var_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.

	name: string
	is_name: bool
	if convertible_array_length(value) == 2 {
		member := convertible_array_member(value, 1)
		name, is_name = convertible_to_string(&member, context.temp_allocator)
	}
	if !is_name {
		parsing_context_error(ctx, "'var' expression requires exactly one string literal argument.")
		return {}, false
	}

	binding_value := parsing_context_binding(ctx, name)
	if binding_value == nil {
		parsing_context_error_at(
			ctx,
			fmt.tprintf(
				`Unknown variable "%s". Make sure "%s" has been bound in an enclosing "let" expression before using it.`,
				name,
				name,
			),
			1,
		)
		return {}, false
	}

	return expr_make(new_clone(Var{name = name, value = binding_value}, context.temp_allocator)), true
}

// `["var", name]`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private)
@(require_results)
var_serialize :: proc(self: ^Var, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, 0, 2, allocator)
	append(&serialized, strings.clone("var", allocator))
	append(&serialized, strings.clone(self.name, allocator))
	return serialized
}
