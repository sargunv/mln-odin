package mln_style

// `["all", ...]` and `["any", ...]`, which `expr_eval_bool` evaluates with
// short-circuiting.

// The boolean operands of `["all", ...]` or `["any", ...]`. Errors go into
// `ctx`.
@(private = "file")
parse_inputs :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (inputs: []Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.
	length := convertible_array_length(value)
	parsed := make([dynamic]Expr, 0, length - 1, context.temp_allocator)
	for i in 1 ..< length {
		member := convertible_array_member(value, i)
		append(&parsed, parsing_context_parse(ctx, &member, i, Type(Type_Boolean{}), nil) or_return)
	}
	return parsed[:], true
}

// `["all", ...]`. Errors go into `ctx`.
@(private)
parse_all :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	return expr_all(parse_inputs(value, ctx) or_return), true
}

// `["any", ...]`. Errors go into `ctx`.
@(private)
parse_any :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	return expr_any(parse_inputs(value, ctx) or_return), true
}
