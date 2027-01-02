package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:reflect"
import "core:slice"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// A parsed, type-checked expression (`Expr`) and its evaluation.
//
// An `Expr` is a closed tree with a fixed set of node kinds. The parser
// fixes every node's type, so evaluation is typed: a number-typed node
// evaluates to an `f64` with `expr_eval_num`, a filter to a `bool` with
// `expr_eval_bool`, and so on, without building an `Expression_Value` per
// node or checking again what the parser proved. `expr_evaluate` gives any
// node's result as a value, for callers whose type is only known at run time.
//
// A tree is built in temp memory: by the parser, by the `_expr_make` procs and
// by a read from the wire. It borrows what it names, the functions and what the
// caller gave it, and nothing in it is freed on its own. `shared_expr_create`
// keeps one: it copies the tree into a single block, which holds references of
// its own to what the nodes share, and frees the block whole.

// The kinds of expression node. The tree owns a node, its operands and the
// strings and lists it holds: they are in the tree's memory.
//
// On the wire a pointer variant is the form that it points at. Odin has no way to
// leave a variant out of a union by a feature, so the forms of a feature that is off
// stay: nothing parses or reads one, and what calls their procs is under `when`.
// derive(Wire(arena))
@(private)
Node :: union #no_nil {
	^Literal, // Owned.
	^Compound_Expression, // Owned.
	^Assertion, // Owned.
	^Coercion, // Owned.
	^Comparison, // Owned.
	Node_All,
	Node_Any,
	^At, // Owned.
	^In, // Owned.
	^Index_Of, // Owned.
	^Slice, // Owned.
	^Expr, // Owned. The input of `length`.
	^Case, // Owned.
	^Coalesce, // Owned.
	^Match, // Owned.
	^Step, // Owned.
	^Interpolate, // Owned.
	^Let, // Owned.
	^Var, // Owned.
	^Collator_Expression, // Owned. wire:"when=FEATURE_LOCALE"
	^Format_Expression, // Owned.
	^Image_Expression, // Owned.
	^Number_Format, // Owned. wire:"when=FEATURE_LOCALE"
	^Within, // Owned. wire:"when=FEATURE_SPATIAL_EXPRESSIONS"
	^Distance, // Owned. wire:"when=FEATURE_SPATIAL_EXPRESSIONS"
	^Semiliteral, // Owned.
	^Format_Section_Override, // Owned.
}

// The operands of `["all", ...]`.
@(private)
Node_All :: distinct []Expr

// The operands of `["any", ...]`.
@(private)
Node_Any :: distinct []Expr

// A copy of the node and its operands, as `expr_clone` makes it.
@(private)
@(require_results)
node_clone :: proc(n: ^Node, allocator := context.allocator) -> Node {
	switch v in n {
	case ^Literal:
		return new_clone(literal_clone(v, allocator), allocator)
	case ^Compound_Expression:
		return new_clone(compound_expression_clone(v, allocator), allocator)
	case ^Assertion:
		return new_clone(assertion_clone(v, allocator), allocator)
	case ^Coercion:
		return new_clone(coercion_clone(v, allocator), allocator)
	case ^Comparison:
		return new_clone(comparison_clone(v, allocator), allocator)
	case Node_All:
		return Node_All(exprs_clone(([]Expr)(v), allocator))
	case Node_Any:
		return Node_Any(exprs_clone(([]Expr)(v), allocator))
	case ^At:
		return new_clone(at_clone(v, allocator), allocator)
	case ^In:
		return new_clone(in_clone(v, allocator), allocator)
	case ^Index_Of:
		return new_clone(index_of_clone(v, allocator), allocator)
	case ^Slice:
		return new_clone(slice_clone(v, allocator), allocator)
	case ^Expr:
		return new_clone(expr_clone(v, allocator), allocator)
	case ^Case:
		return new_clone(case_clone(v, allocator), allocator)
	case ^Coalesce:
		return new_clone(coalesce_clone(v, allocator), allocator)
	case ^Match:
		return new_clone(match_clone(v, allocator), allocator)
	case ^Step:
		return new_clone(step_clone(v, allocator), allocator)
	case ^Interpolate:
		return new_clone(interpolate_clone(v, allocator), allocator)
	case ^Let:
		return new_clone(let_clone(v, allocator), allocator)
	case ^Var:
		return new_clone(var_clone(v, allocator), allocator)
	case ^Collator_Expression:
		when FEATURE_LOCALE {
			return new_clone(collator_expression_clone(v, allocator), allocator)
		}
	case ^Format_Expression:
		return new_clone(format_expression_clone(v, allocator), allocator)
	case ^Image_Expression:
		return new_clone(image_expression_clone(v, allocator), allocator)
	case ^Number_Format:
		when FEATURE_LOCALE {
			return new_clone(number_format_clone(v, allocator), allocator)
		}
	case ^Within:
		when FEATURE_SPATIAL_EXPRESSIONS {
			return new_clone(within_clone(v, allocator), allocator)
		}
	case ^Distance:
		when FEATURE_SPATIAL_EXPRESSIONS {
			return new_clone(distance_clone(v, allocator), allocator)
		}
	case ^Semiliteral:
		return new_clone(semiliteral_clone(v, allocator), allocator)
	case ^Format_Section_Override:
		return new_clone(format_section_override_clone(v, allocator), allocator)
	}
	return {}
}

// Whether both are the same kind of node with equal forms, compared by value.
@(private)
@(require_results)
node_equal :: proc(a, b: ^Node) -> bool {
	switch v in a {
	case ^Literal:
		w := b.(^Literal) or_return
		return literal_equal(v, w)
	case ^Compound_Expression:
		w := b.(^Compound_Expression) or_return
		return compound_expression_equal(v, w)
	case ^Assertion:
		w := b.(^Assertion) or_return
		return assertion_equal(v, w)
	case ^Coercion:
		w := b.(^Coercion) or_return
		return coercion_equal(v, w)
	case ^Comparison:
		w := b.(^Comparison) or_return
		return comparison_equal(v, w)
	case Node_All:
		w := b.(Node_All) or_return
		return exprs_equal(([]Expr)(v), ([]Expr)(w))
	case Node_Any:
		w := b.(Node_Any) or_return
		return exprs_equal(([]Expr)(v), ([]Expr)(w))
	case ^At:
		w := b.(^At) or_return
		return at_equal(v, w)
	case ^In:
		w := b.(^In) or_return
		return in_equal(v, w)
	case ^Index_Of:
		w := b.(^Index_Of) or_return
		return index_of_equal(v, w)
	case ^Slice:
		w := b.(^Slice) or_return
		return slice_equal(v, w)
	case ^Expr:
		w := b.(^Expr) or_return
		return expr_equal(v, w)
	case ^Case:
		w := b.(^Case) or_return
		return case_equal(v, w)
	case ^Coalesce:
		w := b.(^Coalesce) or_return
		return coalesce_equal(v, w)
	case ^Match:
		w := b.(^Match) or_return
		return match_equal(v, w)
	case ^Step:
		w := b.(^Step) or_return
		return step_equal(v, w)
	case ^Interpolate:
		w := b.(^Interpolate) or_return
		return interpolate_equal(v, w)
	case ^Let:
		w := b.(^Let) or_return
		return let_equal(v, w)
	case ^Var:
		w := b.(^Var) or_return
		return var_equal(v, w)
	case ^Collator_Expression:
		when FEATURE_LOCALE {
			w := b.(^Collator_Expression) or_return
			return collator_expression_equal(v, w)
		}
	case ^Format_Expression:
		w := b.(^Format_Expression) or_return
		return format_expression_equal(v, w)
	case ^Image_Expression:
		w := b.(^Image_Expression) or_return
		return image_expression_equal(v, w)
	case ^Number_Format:
		when FEATURE_LOCALE {
			w := b.(^Number_Format) or_return
			return number_format_equal(v, w)
		}
	case ^Within:
		when FEATURE_SPATIAL_EXPRESSIONS {
			w := b.(^Within) or_return
			return within_equal(v, w)
		}
	case ^Distance:
		when FEATURE_SPATIAL_EXPRESSIONS {
			w := b.(^Distance) or_return
			return distance_equal(v, w)
		}
	case ^Semiliteral:
		w := b.(^Semiliteral) or_return
		return exprs_equal(v.elements, w.elements)
	case ^Format_Section_Override:
		w := b.(^Format_Section_Override) or_return
		return format_section_override_equal(v, w)
	}
	return false
}

// The kind's index in `Node`, which `expr_hash_structure` hashes.
@(private = "file")
@(require_results)
node_discriminant :: proc(n: ^Node) -> u64 {
	return u64(reflect.get_union_variant_raw_tag(n^))
}

// A copy of each expression, as `expr_clone` makes it.
@(private)
@(require_results)
exprs_clone :: proc(exprs: []Expr, allocator := context.allocator) -> []Expr {
	copy_ := make([]Expr, len(exprs), allocator)
	for &e, i in exprs {
		copy_[i] = expr_clone(&e, allocator)
	}
	return copy_
}

// Whether `a` and `b` are as many expressions, pairwise equal.
@(private)
@(require_results)
exprs_equal :: proc(a, b: []Expr) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &e, i in a {
		expr_equal(&e, &b[i]) or_return
	}
	return true
}

// A parsed, type-checked expression: the root of a tree or of a part of one. A
// copy of the struct is the same tree.
Expr :: struct {
	node: Node,
	// The inputs of the node and its operands.
	deps: Dependencies,
}

// A copy of the tree in memory from `allocator`. What the nodes share, such as
// functions, it borrows as `e` does: `expr_retain` gives it references.
@(private)
@(require_results)
expr_clone :: proc(e: ^Expr, allocator := context.allocator) -> Expr {
	return Expr{node = node_clone(&e.node, allocator), deps = e.deps}
}

// An expression crosses as its node tree; its dependencies follow from it.
// impl(Wire)
expr_write :: proc(self: ^Expr, w: ^mln_wire.Writer) {
	node_write(&self.node, w)
}

// Reads what `expr_write` wrote: a tree from `context.allocator`, which borrows
// the functions in the reader's context. `shared_expr_read` keeps one.
// impl(Wire)
expr_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Expr {
	node := node_read(Node, r) or_return
	return expr_make(node), true
}

// Whether the nodes are equal: the dependencies follow from them.
@(require_results)
expr_equal :: proc(a, b: ^Expr) -> bool {
	return node_equal(&a.node, &b.node)
}

// Writes `Expression(..)` around the serialized expression, as
// `feature_value_debug_format` writes it.
expr_debug_format :: proc(b: ^strings.Builder, e: ^Expr) {
	serialized := expr_serialize(e, context.temp_allocator)
	strings.write_string(b, "Expression(")
	feature_value_debug_format(b, &serialized)
	strings.write_byte(b, ')')
}

// Writes the variant's name around its payload, such as `String("a")`; an
// object's members come in key order.
feature_value_debug_format :: proc(b: ^strings.Builder, value: ^Feature_Value) {
	switch &v in value {
	case Feature_Value_Null:
		strings.write_string(b, "Null")
	case bool:
		strings.write_string(b, "Bool(true)" if v else "Bool(false)")
	case u64:
		fmt.sbprintf(b, "Uint(%d)", v)
	case i64:
		fmt.sbprintf(b, "Int(%d)", v)
	case f64:
		strings.write_string(b, "Double(")
		support.write_rust_debug_f64(b, v)
		strings.write_byte(b, ')')
	case string:
		strings.write_string(b, "String(")
		support.write_rust_debug_str(b, v)
		strings.write_byte(b, ')')
	case [dynamic]Feature_Value:
		strings.write_string(b, "Array([")
		for &item, i in v {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			feature_value_debug_format(b, &item)
		}
		strings.write_string(b, "])")
	case ^Value_Object:
		strings.write_string(b, "Object({")
		it := sorted_map_iter(v)
		for key, member in sorted_map_iter_next(&it) {
			if it.index > 1 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_str(b, key)
			strings.write_string(b, ": ")
			feature_value_debug_format(b, member)
		}
		strings.write_string(b, "})")
	}
}

// The result types that typed evaluation produces, so that the nodes that
// pass on an operand's result (`case`, `match`, `step`, `let`, ...) are
// written once. Each type has a proc in these groups, which take it first:
//
// - `output_eval`: evaluates `e`, whose type is this output's.
// - `output_from_value`: converts a value read at run time, from an array or
//   a feature, say.
// - `output_from_feature`: converts a borrowed feature value without
//   allocating an `Expression_Value`, or returns `ok = false` on type
//   mismatch.

// impl(Output)
@(private)
f64_eval :: proc($T: typeid, e: ^Expr, cx: ^Evaluation_Context) -> (value: T, err: Evaluation_Error) where T == f64 {
	return expr_eval_num(e, cx)
}

// Takes ownership of `value`, which was built from `allocator`.
// impl(Output)
@(private)
f64_from_value :: proc(
	$T: typeid,
	value: Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	err: Evaluation_Error,
) where T ==
	f64 {
	value := value
	defer expression_value_destroy(&value, allocator)
	n, ok := value.(f64)
	if !ok {
		expected: Type = Type_Number{}
		return 0, evaluation_error_type_mismatch(&expected, &value)
	}
	return n, nil
}

// impl(Output)
@(private)
f64_from_feature :: proc($T: typeid, value: Value_Ref) -> (result: T, ok: bool) where T == f64 {
	#partial switch n in value {
	case f64:
		return n, true
	case u64:
		return f64(n), true
	case i64:
		return f64(n), true
	}
	return 0, false
}

// impl(Output)
@(private)
bool_eval :: proc($T: typeid, e: ^Expr, cx: ^Evaluation_Context) -> (value: T, err: Evaluation_Error) where T == bool {
	return expr_eval_bool(e, cx)
}

// Takes ownership of `value`, which was built from `allocator`.
// impl(Output)
@(private)
bool_from_value :: proc(
	$T: typeid,
	value: Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	err: Evaluation_Error,
) where T ==
	bool {
	value := value
	defer expression_value_destroy(&value, allocator)
	b, ok := value.(bool)
	if !ok {
		expected: Type = Type_Boolean{}
		return false, evaluation_error_type_mismatch(&expected, &value)
	}
	return b, nil
}

// impl(Output)
@(private)
bool_from_feature :: proc($T: typeid, value: Value_Ref) -> (result: T, ok: bool) where T == bool {
	return value.(bool)
}

// The string borrows `e`'s literal, or lives in temp memory.
// impl(Output)
@(private)
string_eval :: proc(
	$T: typeid,
	e: ^Expr,
	cx: ^Evaluation_Context,
) -> (
	value: T,
	err: Evaluation_Error,
) where T ==
	string {
	return expr_eval_str(e, cx)
}

// Takes ownership of `value`, which was built from `allocator`; the string
// it returns lives in temp memory.
// impl(Output)
@(private)
string_from_value :: proc(
	$T: typeid,
	value: Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	err: Evaluation_Error,
) where T ==
	string {
	value := value
	s, is_string := value.(string)
	if is_string && allocator == context.temp_allocator {
		return s, nil
	}
	defer expression_value_destroy(&value, allocator)
	if !is_string {
		expected: Type = Type_String{}
		return "", evaluation_error_type_mismatch(&expected, &value)
	}
	return strings.clone(s, context.temp_allocator), nil
}

// The string it returns lives in temp memory.
// impl(Output)
@(private)
string_from_feature :: proc($T: typeid, value: Value_Ref) -> (result: T, ok: bool) where T == string {
	s := value.(string) or_return
	return strings.clone(s, context.temp_allocator), true
}

// impl(Output)
@(private)
color_eval :: proc(
	$T: typeid,
	e: ^Expr,
	cx: ^Evaluation_Context,
) -> (
	value: T,
	err: Evaluation_Error,
) where T ==
	Color {
	return expr_eval_color(e, cx)
}

// Takes ownership of `value`, which was built from `allocator`.
// impl(Output)
@(private)
color_from_value :: proc(
	$T: typeid,
	value: Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	err: Evaluation_Error,
) where T ==
	Color {
	value := value
	defer expression_value_destroy(&value, allocator)
	c_, ok := value.(Color)
	if !ok {
		expected: Type = Type_Color{}
		return {}, evaluation_error_type_mismatch(&expected, &value)
	}
	return c_, nil
}

// impl(Output)
@(private)
color_from_feature :: proc($T: typeid, value: Value_Ref) -> (result: T, ok: bool) where T == Color {
	return {}, false
}

// Returns memory from `allocator`; free it with `expression_value_destroy`.
// impl(Output)
@(private)
expression_value_eval :: proc(
	$T: typeid,
	e: ^Expr,
	cx: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: T,
	err: Evaluation_Error,
) where T ==
	Expression_Value {
	return expr_evaluate(e, cx, allocator)
}

// Evaluates `e` for a typed caller whose node has no typed path of its own,
// through its value.
@(private = "file")
via_value :: proc($T: typeid, e: ^Expr, cx: ^Evaluation_Context) -> (value: T, err: Evaluation_Error) {
	allocator := context.allocator when T == Expression_Value else context.temp_allocator
	evaluated := expr_evaluate(e, cx, allocator) or_return
	return output_from_value(T, evaluated, allocator)
}

// Whether `t` is the type `V`, a variant that holds nothing.
@(private)
@(require_results)
type_is :: proc(t: ^Type, $V: typeid) -> bool {
	_, ok := t.(V)
	return ok
}

// A copy of a literal's value in temp memory, for an evaluation that wants
// another type to fail with.
@(private = "file")
@(require_results)
literal_copy :: proc(l: ^Literal) -> Expression_Value {
	return expression_value_clone(&l.value, context.temp_allocator)
}

// The expression of `node`, with the dependencies of the node and its operands.
@(private)
@(require_results)
expr_make :: proc(node: Node) -> Expr {
	node := node
	deps := node_own_dependencies(&node)
	children := node_children(&node)
	for child in expr_children_next(&children) {
		deps |= child.deps
	}
	return Expr{node, deps}
}

// A literal of `value`, typed as the value is. The tree, in temp memory, borrows
// `value`.
@(require_results)
expr_literal :: proc(value: Expression_Value) -> Expr {
	return expr_make(new_clone(literal_make(value), context.temp_allocator))
}

// `["all", ...]`. The tree borrows `inputs`.
@(require_results)
expr_all :: proc(inputs: []Expr) -> Expr {
	return expr_make(Node_All(inputs))
}

// `["any", ...]`. The tree borrows `inputs`.
@(require_results)
expr_any :: proc(inputs: []Expr) -> Expr {
	return expr_make(Node_Any(inputs))
}

// The operands of `["all", ...]`, if the expression is one (else nil). Borrows
// `e`.
@(require_results)
expr_as_all :: proc(e: ^Expr) -> []Expr {
	inputs, ok := e.node.(Node_All)
	if !ok {
		return nil
	}
	if raw_data(inputs) == nil {
		// An `all` without operands is one still: an empty slice that isn't
		// nil.
		return ([^]Expr)(e)[:0]
	}
	return ([]Expr)(inputs)
}

// Whether the node's static type equals `ty`, without cloning `Type`.
@(private)
@(require_results)
expr_has_type :: proc(e: ^Expr, ty: ^Type) -> bool {
	switch n in e.node {
	case ^Literal:
		return type_equal(&n.ty, ty)
	case ^Compound_Expression:
		return type_equal(&n.overload.result, ty)
	case ^Assertion:
		return type_equal(&n.ty, ty)
	case ^Coercion:
		return type_equal(&n.ty, ty)
	case ^Comparison, Node_All, Node_Any, ^In, ^Within:
		return type_is(ty, Type_Boolean)
	case ^At:
		own := at_ty(n, context.temp_allocator)
		return type_equal(&own, ty)
	case ^Index_Of, ^Expr, ^Distance:
		return type_is(ty, Type_Number)
	case ^Slice:
		own := expr_ty(&n.input, context.temp_allocator)
		return type_equal(&own, ty)
	case ^Case:
		return type_equal(&n.ty, ty)
	case ^Coalesce:
		return type_equal(&n.ty, ty)
	case ^Match:
		return type_equal(&n.ty, ty)
	case ^Step:
		return type_equal(&n.ty, ty)
	case ^Interpolate:
		return type_equal(&n.ty, ty)
	case ^Let:
		return expr_has_type(&n.result, ty)
	case ^Var:
		return expr_has_type(&n.value.expr, ty)
	case ^Collator_Expression:
		return type_is(ty, Type_Collator)
	case ^Format_Expression:
		return type_is(ty, Type_Formatted)
	case ^Image_Expression:
		return type_is(ty, Type_Image)
	case ^Number_Format:
		return type_is(ty, Type_String)
	case ^Semiliteral:
		own := semiliteral_ty(n, context.temp_allocator)
		return type_equal(&own, ty)
	case ^Format_Section_Override:
		return type_is(ty, Type_Color)
	}
	return false
}

// The node's static type. Returns memory from `allocator`; free it with
// `type_destroy`.
@(require_results)
expr_ty :: proc(e: ^Expr, allocator := context.allocator) -> Type {
	switch n in e.node {
	case ^Literal:
		return type_clone(&n.ty, allocator)
	case ^Compound_Expression:
		return type_clone(&n.overload.result, allocator)
	case ^Assertion:
		return type_clone(&n.ty, allocator)
	case ^Coercion:
		return type_clone(&n.ty, allocator)
	case ^Comparison, Node_All, Node_Any, ^In, ^Within:
		return Type_Boolean{}
	case ^At:
		return at_ty(n, allocator)
	case ^Index_Of, ^Expr, ^Distance:
		return Type_Number{}
	case ^Slice:
		return expr_ty(&n.input, allocator)
	case ^Case:
		return type_clone(&n.ty, allocator)
	case ^Coalesce:
		return type_clone(&n.ty, allocator)
	case ^Match:
		return type_clone(&n.ty, allocator)
	case ^Step:
		return type_clone(&n.ty, allocator)
	case ^Interpolate:
		return type_clone(&n.ty, allocator)
	case ^Let:
		return expr_ty(&n.result, allocator)
	case ^Var:
		return expr_ty(&n.value.expr, allocator)
	case ^Collator_Expression:
		return Type_Collator{}
	case ^Format_Expression:
		return Type_Formatted{}
	case ^Image_Expression:
		return Type_Image{}
	case ^Number_Format:
		return Type_String{}
	case ^Semiliteral:
		return semiliteral_ty(n, allocator)
	case ^Format_Section_Override:
		return Type_Color{}
	}
	return {}
}

// Whether the expression depends on the input.
@(require_results)
expr_has :: proc(e: ^Expr, dependency: Dependency) -> bool {
	return dependency in e.deps
}

// The operands of an expression: iterate with `expr_children_next`.
// Borrows the expression: valid until the iteration ends.
Expr_Children :: struct {
	list:  []Expr, // The operands of a node that has only a list of them.
	node:  ^Node, // Any other node, whose operands `node_operand` finds; else nil.
	index: int,
}

// The operands, in the order the style specification writes them. Borrows `e`.
@(require_results)
expr_children :: proc(e: ^Expr) -> Expr_Children {
	return node_children(&e.node)
}

// The next operand (borrowed), or `ok = false` after the last.
expr_children_next :: proc(it: ^Expr_Children) -> (child: ^Expr, ok: bool) {
	if it.node == nil {
		child, ok = slice.get_ptr(it.list, it.index)
		it.index += 1
		return child, ok
	}
	for child == nil {
		child = node_operand(it.node, it.index) or_return
		it.index += 1
	}
	return child, true
}

// The value of a literal, which callers can borrow; nil for any other node.
@(require_results)
expr_literal_value :: proc(e: ^Expr) -> ^Expression_Value {
	l, ok := e.node.(^Literal)
	if !ok {
		return nil
	}
	return &l.value
}

// The expression's name in the style specification. Borrows `e` (or is a
// constant).
@(require_results)
expr_operator :: proc(e: ^Expr) -> string {
	switch n in e.node {
	case ^Literal:
		return "literal"
	case ^Compound_Expression:
		return overload_name(n.overload)
	case ^Assertion:
		return assertion_operator(n)
	case ^Coercion:
		return coercion_operator(n)
	case ^Comparison:
		return cmp_op_as_str(n.op)
	case Node_All:
		return "all"
	case Node_Any:
		return "any"
	case ^At:
		return "at"
	case ^In:
		return "in"
	case ^Index_Of:
		return "index-of"
	case ^Slice:
		return "slice"
	case ^Expr:
		return "length"
	case ^Case:
		return "case"
	case ^Coalesce:
		return "coalesce"
	case ^Match:
		return "match"
	case ^Step:
		return "step"
	case ^Interpolate:
		return interpolate_operator(n)
	case ^Let:
		return "let"
	case ^Var:
		return "var"
	case ^Collator_Expression:
		return "collator"
	case ^Format_Expression:
		return "format"
	case ^Image_Expression:
		return "image"
	case ^Number_Format:
		return "number-format"
	case ^Within:
		return "within"
	case ^Distance:
		return "distance"
	case ^Semiliteral:
		return "semiliteral"
	case ^Format_Section_Override:
		return "format-section-override"
	}
	return ""
}

// The expression as the style specification's JSON, which parses back
// to an expression that evaluates alike. Returns memory from `allocator`;
// free it with `feature_value_destroy`.
@(require_results)
expr_serialize :: proc(e: ^Expr, allocator := context.allocator) -> Feature_Value {
	switch n in e.node {
	case ^Literal:
		return literal_serialize(n, allocator)
	case ^Compound_Expression:
		return compound_expression_serialize(n, allocator)
	case ^Assertion:
		return assertion_serialize(n, allocator)
	case ^Coercion:
		return coercion_serialize(n, allocator)
	case ^Comparison:
		return comparison_serialize(n, allocator)
	case ^Interpolate:
		return interpolate_serialize(n, allocator)
	case ^Step:
		return step_serialize(n, allocator)
	case ^Match:
		return match_serialize(n, allocator)
	case ^Let:
		return let_serialize(n, allocator)
	case ^Var:
		return var_serialize(n, allocator)
	case ^Collator_Expression:
		when FEATURE_LOCALE {
			return collator_expression_serialize(n, allocator)
		}
	case ^Format_Expression:
		return format_expression_serialize(n, allocator)
	case ^Image_Expression:
		return image_expression_serialize(n, allocator)
	case ^Number_Format:
		when FEATURE_LOCALE {
			return number_format_serialize(n, allocator)
		}
	case ^Within:
		when FEATURE_SPATIAL_EXPRESSIONS {
			return within_serialize(n, allocator)
		}
	case ^Distance:
		when FEATURE_SPATIAL_EXPRESSIONS {
			return distance_serialize(n, allocator)
		}
	case ^Semiliteral:
		return semiliteral_serialize(n, allocator)
	case ^Format_Section_Override:
		return format_section_override_serialize(n, allocator)
	case Node_All, Node_Any, ^At, ^In, ^Expr, ^Case, ^Coalesce, ^Index_Of, ^Slice:
		return expr_default_serialize(e, allocator)
	}
	return {}
}

// The operator followed by each operand, serialized. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(private)
@(require_results)
expr_default_serialize :: proc(e: ^Expr, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, Feature_Value(strings.clone(expr_operator(e), allocator)))
	children := expr_children(e)
	for child in expr_children_next(&children) {
		append(&serialized, expr_serialize(child, allocator))
	}
	return serialized
}

// Statically analyzes the expression, enumerating its possible outputs.
// A `nil` entry means the complete set is statically undecidable. Returns
// memory from `allocator`: free each value with `expression_value_destroy`,
// then the array.
@(require_results)
expr_possible_outputs :: proc(e: ^Expr, allocator := context.allocator) -> []Maybe(Expression_Value) {
	result := make([dynamic]Maybe(Expression_Value), allocator)
	append_possible_outputs(e, &result)
	return result[:]
}

// Appends the possible outputs of `e` to `outputs`, from its allocator.
@(private = "file")
append_possible_outputs :: proc(e: ^Expr, outputs: ^[dynamic]Maybe(Expression_Value)) {
	#partial switch n in e.node {
	case ^Literal:
		append(outputs, expression_value_clone(&n.value, outputs.allocator))
	case ^Compound_Expression:
		if !type_is(&n.overload.result, Type_Error) {
			append(outputs, nil)
		}
	case Node_All, Node_Any, ^In, ^Comparison, ^Within:
		append(outputs, Expression_Value(true), Expression_Value(false))
	case ^Case:
		for &branch in n.branches {
			append_possible_outputs(&branch.output, outputs)
		}
		append_possible_outputs(&n.otherwise, outputs)
	case ^Match:
		for &output in n.outputs {
			append_possible_outputs(&output, outputs)
		}
		append_possible_outputs(&n.otherwise, outputs)
	case ^Step:
		for &output in n.stops.outputs[:] {
			append_possible_outputs(&output, outputs)
		}
	case ^Assertion, ^Coercion, ^Coalesce:
		children := expr_children(e)
		for child in expr_children_next(&children) {
			append_possible_outputs(child, outputs)
		}
	case ^Let:
		append_possible_outputs(&n.result, outputs)
	case:
		append(outputs, nil)
	}
}

// Feeds `state` the expression's structure, so that equal expressions
// hash alike.
expr_hash_structure :: proc(e: ^Expr, state: ^support.Hasher) {
	support.hasher_write_u64(state, node_discriminant(&e.node))
	#partial switch n in e.node {
	case ^Literal:
		hash_value(&n.value, state)
	case ^Compound_Expression:
		support.hasher_write_string(state, overload_name(n.overload))
	case ^Comparison:
		support.hasher_write_string(state, cmp_op_as_str(n.op))
	case ^Assertion, ^Coercion:
		ty := expr_ty(e, context.temp_allocator)
		type_hash(&ty, state)
	case ^Var:
		support.hasher_write_string(state, n.name)
	}
	children := expr_children(e)
	for child in expr_children_next(&children) {
		expr_hash_structure(child, state)
	}
}

// The node as a compound expression, if it is one (else nil).
@(private)
@(require_results)
expr_as_compound :: proc(e: ^Expr) -> ^Compound_Expression {
	return e.node.(^Compound_Expression) or_else nil
}

// The operand and the literal of `["==", operand, literal]` (or with
// the literal first), when the expression is such an equality: it holds
// for a feature exactly when the operand evaluates to a value equal to
// the literal. Both borrow `e`.
@(require_results)
expr_as_equality :: proc(e: ^Expr) -> (operand: ^Expr, literal: ^Expression_Value, ok: bool) {
	comparison := e.node.(^Comparison) or_return
	return comparison_as_equality(comparison)
}

// The property key if this expression is `["get", key]` with a literal
// string key. Borrows `e`.
@(require_results)
expr_as_property_get :: proc(e: ^Expr) -> (key: string, ok: bool) {
	compound := expr_as_compound(e)
	if compound == nil ||
	   compound.overload.role != .Feature_Property ||
	   !type_is(&compound.overload.result, Type_Value) {
		return "", false
	}
	literal := expr_literal_value(&compound.args[0])
	if literal == nil {
		return "", false
	}
	return expression_value_as_str(literal)
}

// The node as an `interpolate` expression, if it is one (else nil).
@(require_results)
expr_as_interpolate :: proc(e: ^Expr) -> ^Interpolate {
	return e.node.(^Interpolate) or_else nil
}

// The node as a `format` expression, if it is one (else nil).
@(require_results)
expr_as_format :: proc(e: ^Expr) -> ^Format_Expression {
	return e.node.(^Format_Expression) or_else nil
}

// The node as a `format-section-override`, if it is one (else nil).
@(require_results)
expr_as_format_section_override :: proc(e: ^Expr) -> ^Format_Section_Override {
	return e.node.(^Format_Section_Override) or_else nil
}

// Evaluates the expression to a value of its type. The value is from
// `allocator` (free it with `expression_value_destroy`); an error lives in
// temp memory.
expr_evaluate :: proc(
	e: ^Expr,
	cx: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	switch n in e.node {
	case ^Literal:
		return expression_value_clone(&n.value, allocator), nil
	case ^Compound_Expression:
		return compound_expression_evaluate(n, cx, allocator)
	case ^Assertion:
		return assertion_evaluate(n, cx, allocator)
	case ^Coercion:
		return coercion_evaluate(n, cx, allocator)
	case ^Comparison:
		return comparison_eval_bool(n, cx) or_return, nil
	case Node_All, Node_Any, ^In, ^Within:
		return expr_eval_bool(e, cx) or_return, nil
	case ^Index_Of, ^Expr, ^Distance:
		return expr_eval_num(e, cx) or_return, nil
	case ^Number_Format:
		s := expr_eval_str(e, cx) or_return
		return strings.clone(s, allocator), nil
	case ^Format_Section_Override:
		return expr_eval_color(e, cx) or_return, nil
	case ^At:
		return at_evaluate(n, cx, allocator)
	case ^Slice:
		return slice_evaluate(n, cx, allocator)
	case ^Case:
		return case_eval(Expression_Value, n, cx, allocator)
	case ^Coalesce:
		return coalesce_evaluate(n, cx, allocator)
	case ^Match:
		return match_eval(Expression_Value, n, cx, allocator)
	case ^Step:
		return step_eval(n, Expression_Value, cx, allocator)
	case ^Interpolate:
		return interpolate_evaluate(n, cx, allocator)
	case ^Let:
		return expr_evaluate(&n.result, cx, allocator)
	case ^Var:
		return expr_evaluate(&n.value.expr, cx, allocator)
	case ^Collator_Expression:
		when FEATURE_LOCALE {
			return collator_expression_evaluate(n, cx, allocator)
		}
	case ^Format_Expression:
		return format_expression_evaluate(n, cx, allocator)
	case ^Image_Expression:
		return image_expression_evaluate(n, cx, allocator)
	case ^Semiliteral:
		return semiliteral_evaluate(n, cx, allocator)
	}
	return {}, nil
}

// Evaluates through the typed evaluation of the expression's type
// (`expr_eval_num`, `expr_eval_bool`, ...), giving its result as a value, or
// through `expr_evaluate` for the other types. Wherever `expr_evaluate`
// gives a value of the type, this gives the same value. The value is from
// `allocator` (free it with `expression_value_destroy`).
expr_evaluate_typed :: proc(
	e: ^Expr,
	cx: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	number: Type = Type_Number{}
	boolean_: Type = Type_Boolean{}
	string_type: Type = Type_String{}
	color: Type = Type_Color{}
	if expr_has_type(e, &number) {
		return expr_eval_num(e, cx) or_return, nil
	}
	if expr_has_type(e, &boolean_) {
		return expr_eval_bool(e, cx) or_return, nil
	}
	if expr_has_type(e, &string_type) {
		s := expr_eval_str(e, cx) or_return
		return strings.clone(s, allocator), nil
	}
	if expr_has_type(e, &color) {
		return expr_eval_color(e, cx) or_return, nil
	}
	return expr_evaluate(e, cx, allocator)
}

// `expr_evaluate`, borrowing a literal's value instead of cloning it: the value
// aliases `e`'s literal or lives in temp memory. Destroy it with
// `expr_evaluate_ref_destroy(e, &value)`, which leaves a literal's alone, where
// it can hold a reference that must be released.
@(private)
expr_evaluate_ref :: proc(e: ^Expr, cx: ^Evaluation_Context) -> (value: Expression_Value, err: Evaluation_Error) {
	if l, ok := e.node.(^Literal); ok {
		return l.value, nil
	}
	return expr_evaluate(e, cx, context.temp_allocator)
}

// Evaluates a number-typed expression.
expr_eval_num :: proc(e: ^Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	#partial switch n in e.node {
	case ^Literal:
		if number, ok := n.value.(f64); ok {
			return number, nil
		}
		return f64_from_value(f64, literal_copy(n), context.temp_allocator)
	case ^Compound_Expression:
		return compound_expression_eval_num(n, cx)
	case ^Assertion:
		return assertion_eval_typed(n, f64, cx)
	case ^Coercion:
		return coercion_eval_num(n, cx)
	case ^Case:
		return case_eval(f64, n, cx)
	case ^Match:
		return match_eval(f64, n, cx)
	case ^Step:
		return step_eval(n, f64, cx)
	case ^Coalesce:
		number: Type = Type_Number{}
		return coalesce_eval_typed(f64, n, cx, &number)
	case ^Interpolate:
		return interpolate_eval_num(n, cx)
	case ^Let:
		return expr_eval_num(&n.result, cx)
	case ^Var:
		return expr_eval_num(&n.value.expr, cx)
	case ^Expr:
		return evaluate(n, cx) // `["length", input]`
	case ^Index_Of:
		return index_of_eval_num(n, cx)
	case ^Distance:
		when FEATURE_SPATIAL_EXPRESSIONS {
			return distance_eval_num(n, cx)
		}
	}
	return via_value(f64, e, cx)
}

// Evaluates a boolean-typed expression, such as a filter.
expr_eval_bool :: proc(e: ^Expr, cx: ^Evaluation_Context) -> (value: bool, err: Evaluation_Error) {
	#partial switch n in e.node {
	case ^Literal:
		if b, ok := n.value.(bool); ok {
			return b, nil
		}
		return bool_from_value(bool, literal_copy(n), context.temp_allocator)
	case ^Compound_Expression:
		return compound_expression_eval_bool(n, cx)
	case ^Comparison:
		return comparison_eval_bool(n, cx)
	case Node_All:
		for &input in n {
			if !(expr_eval_bool(&input, cx) or_return) {
				return false, nil
			}
		}
		return true, nil
	case Node_Any:
		for &input in n {
			if expr_eval_bool(&input, cx) or_return {
				return true, nil
			}
		}
		return false, nil
	case ^Assertion:
		return assertion_eval_typed(n, bool, cx)
	case ^Coercion:
		return coercion_eval_bool(n, cx)
	case ^Case:
		return case_eval(bool, n, cx)
	case ^Match:
		return match_eval(bool, n, cx)
	case ^Step:
		return step_eval(n, bool, cx)
	case ^Coalesce:
		boolean_: Type = Type_Boolean{}
		return coalesce_eval_typed(bool, n, cx, &boolean_)
	case ^Let:
		return expr_eval_bool(&n.result, cx)
	case ^Var:
		return expr_eval_bool(&n.value.expr, cx)
	case ^In:
		return in_eval_bool(n, cx)
	case ^Within:
		when FEATURE_SPATIAL_EXPRESSIONS {
			return within_eval_bool(n, cx), nil
		}
	}
	return via_value(bool, e, cx)
}

// Evaluates a string-typed expression, borrowing a literal's string: the string
// aliases `e`'s literal or lives in temp memory.
expr_eval_str :: proc(e: ^Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	#partial switch n in e.node {
	case ^Literal:
		if s, ok := n.value.(string); ok {
			return s, nil
		}
		return string_from_value(string, literal_copy(n), context.temp_allocator)
	case ^Compound_Expression:
		return compound_expression_eval_str(n, cx)
	case ^Assertion:
		return assertion_eval_typed(n, string, cx)
	case ^Coercion:
		return coercion_eval_str(n, cx)
	case ^Case:
		return case_eval(string, n, cx, context.temp_allocator)
	case ^Match:
		return match_eval(string, n, cx, context.temp_allocator)
	case ^Step:
		return step_eval(n, string, cx)
	case ^Coalesce:
		string_type: Type = Type_String{}
		return coalesce_eval_typed(string, n, cx, &string_type, context.temp_allocator)
	case ^Let:
		return expr_eval_str(&n.result, cx)
	case ^Var:
		return expr_eval_str(&n.value.expr, cx)
	case ^Number_Format:
		when FEATURE_LOCALE {
			return number_format_eval_str(n, cx, context.temp_allocator)
		}
	}
	return via_value(string, e, cx)
}

// Evaluates a color-typed expression.
expr_eval_color :: proc(e: ^Expr, cx: ^Evaluation_Context) -> (value: Color, err: Evaluation_Error) {
	#partial switch n in e.node {
	case ^Literal:
		if color, ok := n.value.(Color); ok {
			return color, nil
		}
		return color_from_value(Color, literal_copy(n), context.temp_allocator)
	case ^Compound_Expression:
		return compound_expression_eval_color(n, cx)
	case ^Coercion:
		return coercion_eval_color(n, cx)
	case ^Case:
		return case_eval(Color, n, cx)
	case ^Match:
		return match_eval(Color, n, cx)
	case ^Step:
		return step_eval(n, Color, cx)
	case ^Coalesce:
		color: Type = Type_Color{}
		return coalesce_eval_typed(Color, n, cx, &color)
	case ^Interpolate:
		return interpolate_eval_color(n, cx)
	case ^Let:
		return expr_eval_color(&n.result, cx)
	case ^Var:
		return expr_eval_color(&n.value.expr, cx)
	case ^Format_Section_Override:
		return format_section_override_eval_color(n, cx)
	case:
		return via_value(Color, e, cx)
	}
}

// The inputs the node itself reads, apart from its operands'.
@(private = "file")
@(require_results)
node_own_dependencies :: proc(n: ^Node) -> Dependencies {
	#partial switch v in n {
	case ^Compound_Expression:
		return v.overload.dependencies
	case ^Let:
		return {.Bind}
	case ^Var:
		return {.Var} | v.value.expr.deps
	case ^Collator_Expression, ^Within, ^Distance:
		return {.Feature}
	case ^Image_Expression:
		return {.Image}
	case ^Format_Section_Override:
		return {.Override, .Feature}
	}
	return {}
}

// The operands of `n`. A list of them is found once here, and not again for each
// operand. Borrows `n`.
@(private = "file", require_results)
node_children :: proc(n: ^Node) -> Expr_Children {
	#partial switch v in n {
	case ^Literal, ^Var, ^Within, ^Distance:
		return {}
	case ^Compound_Expression:
		return {list = v.args}
	case ^Assertion:
		return {list = v.inputs}
	case ^Coercion:
		return {list = v.inputs}
	case Node_All:
		return {list = ([]Expr)(v)}
	case Node_Any:
		return {list = ([]Expr)(v)}
	case ^Coalesce:
		return {list = v.args}
	case ^Semiliteral:
		return {list = v.elements}
	}
	return {node = n}
}

// The operand at `i` of a node whose operands `node_children` doesn't give as a
// list, or nil where an operand that is optional isn't given; `ok` false past
// the last. Borrows `n`.
@(private = "file", require_results)
node_operand :: proc(n: ^Node, i: int) -> (operand: ^Expr, ok: bool) {
	switch v in n {
	case ^Literal, ^Var, ^Within, ^Distance:
	case ^Compound_Expression, ^Assertion, ^Coercion, Node_All, Node_Any, ^Coalesce, ^Semiliteral:
	case ^Format_Section_Override:
		return format_section_override_operand(v, i)
	case ^Comparison:
		return comparison_operand(v, i)
	case ^At:
		return at_operand(v, i)
	case ^In:
		return in_operand(v, i)
	case ^Index_Of:
		return index_of_operand(v, i)
	case ^Slice:
		return slice_operand(v, i)
	case ^Expr:
		return v, i == 0
	case ^Case:
		return case_operand(v, i)
	case ^Match:
		return match_operand(v, i)
	case ^Step:
		return step_operand(v, i)
	case ^Interpolate:
		return interpolate_operand(v, i)
	case ^Let:
		return let_operand(v, i)
	case ^Collator_Expression:
		when FEATURE_LOCALE {
			return collator_expression_operand(v, i)
		}
	case ^Format_Expression:
		return format_expression_operand(v, i)
	case ^Image_Expression:
		return &v.image_id, i == 0
	case ^Number_Format:
		when FEATURE_LOCALE {
			return number_format_operand(v, i)
		}
	}
	return nil, false
}

// An expression that is kept: its tree lies in one block, so it can't change.
// The last `support.arc_release` lets go of what the nodes share and frees the
// block.
//
// One without an `arc.destroy` is a part of a tree that is being read from the
// wire (`bound_expr_read`): nothing counts its references.
Shared_Expr :: struct {
	using arc: support.Arc,
	expr:      Expr, // Its tree is in `tree`.
	tree:      []byte, // Owned: exactly as large as the tree.
}

// Keeps a copy of `expr`'s tree: one strong reference, to release with
// `support.arc_release`. The memory is from `allocator`.
@(require_results)
shared_expr_create :: proc(expr: Expr, allocator := context.allocator) -> ^Shared_Expr {
	expr := expr
	measure: Measure
	{
		// The first copy tells how much the second one takes.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		_ = expr_clone(&expr, {measure_allocator_proc, &measure})
	}
	shared := support.arc_create(Shared_Expr{}, shared_expr_destroy, allocator)
	shared.tree = make_aligned([]byte, measure.size, mem.DEFAULT_ALIGNMENT, allocator)
	arena: mem.Arena
	mem.arena_init(&arena, shared.tree)
	shared.expr = expr_clone(&expr, mem.arena_allocator(&arena))
	expr_retain(&shared.expr, allocator)
	return shared
}

@(private = "file")
shared_expr_destroy :: proc(self: ^Shared_Expr, allocator: runtime.Allocator) {
	expr_release(&self.expr)
	delete(self.tree, allocator)
}

// The `data` of an allocator that adds up what an arena would take for what it
// gives out, which is in temp memory.
@(private = "file")
Measure :: struct {
	size:  int,
	chunk: []byte, // What is left of the latest chunk of temp memory.
}

// The size of a chunk: most trees fit into one.
@(private = "file")
MEASURE_CHUNK :: 4096

@(private = "file")
measure_allocator_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	measure := (^Measure)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		measure.size = mem.align_forward_int(measure.size, alignment) + size
		skipped :=
			mem.align_forward_int(int(uintptr(raw_data(measure.chunk))), alignment) -
			int(uintptr(raw_data(measure.chunk)))
		if len(measure.chunk) < skipped + size {
			chunk_size := max(size, MEASURE_CHUNK)
			measure.chunk = make_aligned(
				[]byte,
				chunk_size,
				max(alignment, mem.DEFAULT_ALIGNMENT),
				context.temp_allocator,
			)
			skipped = 0
		}
		start := raw_data(measure.chunk)[skipped:]
		measure.chunk = measure.chunk[skipped + size:]
		return start[:size], nil
	case .Resize, .Resize_Non_Zeroed:
		return mem.default_resize_bytes_align(
			mem.byte_slice(old_memory, old_size),
			size,
			alignment,
			{measure_allocator_proc, data},
			loc,
		)
	}
	return nil, .Mode_Not_Implemented
}

// Gives the nodes of a copy references of their own to what they share with
// the original, or copies, from `allocator`, of what a read left in temp memory.
@(private = "file")
expr_retain :: proc(e: ^Expr, allocator: runtime.Allocator) {
	#partial switch n in e.node {
	case ^Literal:
		literal_retain(n, allocator)
		return
	case ^Compound_Expression:
		support.arc_retain(n.overload)
		for &arg in n.args {
			expr_retain(&arg, allocator)
		}
		return
	case ^Collator_Expression:
		if constant, ok := &n.constant.?; ok {
			constant.allocator = allocator
		}
	case ^Let:
		for &binding in sorted_map_values(&n.bindings) {
			binding = bound_expr_share(binding, allocator)
		}
		expr_retain(&n.result, allocator)
		return
	case ^Var:
		n.value = bound_expr_share(n.value, allocator)
	case ^Format_Section_Override:
		if default, ok := &n.default_value.(Override_Default_Expression); ok {
			default.expression = bound_expr_share(default.expression, allocator)
			default.captured_global_state = captured_global_state_share(default.captured_global_state, allocator)
		}
		return
	}
	children := expr_children(e)
	for child in expr_children_next(&children) {
		expr_retain(child, allocator)
	}
}

// Releases what `expr_retain` retained, and the collators that evaluations made.
@(private = "file")
expr_release :: proc(e: ^Expr) {
	#partial switch n in e.node {
	case ^Literal:
		literal_release(n)
		return
	case ^Compound_Expression:
		support.arc_release(n.overload)
		for &arg in n.args {
			expr_release(&arg)
		}
		return
	case ^Collator_Expression:
		if constant, ok := &n.constant.?; ok {
			expression_value_destroy(&constant.result.value, constant.allocator)
			evaluation_error_destroy(&constant.result.err, constant.allocator)
		}
	case ^Let:
		for binding in sorted_map_values(&n.bindings) {
			support.arc_release(binding)
		}
		expr_release(&n.result)
		return
	case ^Var:
		support.arc_release(n.value)
	case ^Format_Section_Override:
		if default, ok := n.default_value.(Override_Default_Expression); ok {
			support.arc_release(default.expression)
			support.arc_release(default.captured_global_state)
		}
		return
	}
	children := expr_children(e)
	for child in expr_children_next(&children) {
		expr_release(child)
	}
}

// Whether `shared` ends with the temp memory that it is in: a read makes one
// that has no `destroy`, as a part of the tree that it reads.
@(private, require_results)
in_temp_memory :: proc(shared: ^$T) -> bool where intrinsics.type_is_subtype_of(T, support.Arc) {
	arc: ^support.Arc = shared
	return arc.destroy == nil || arc.allocator == context.temp_allocator
}

// A strong reference to `bound`, or a kept copy, from `allocator`, of one in
// temp memory.
@(private = "file", require_results)
bound_expr_share :: proc(bound: ^Shared_Expr, allocator: runtime.Allocator) -> ^Shared_Expr {
	if in_temp_memory(bound) {
		return shared_expr_create(bound.expr, allocator)
	}
	return support.arc_clone(bound)
}

// Reads an expression, as `expr_write` writes it, and keeps it: a new strong
// reference from `allocator`.
@(private)
shared_expr_read :: proc(r: ^mln_wire.Reader, allocator := context.allocator) -> (value: ^Shared_Expr, ok: bool) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	return shared_expr_create(expr_read(Expr, r) or_return, allocator), true
}

// Writes the expression in full, for a field tagged `wire:"with=bound_expr"`.
// Values that cross once and then by key use wire.odin's `Shared_Expression`
// kind instead.
@(private)
bound_expr_write :: proc(self: ^^Shared_Expr, w: ^mln_wire.Writer) {
	expr_write(&self^.expr, w)
}

// Reads what `bound_expr_write` wrote, as a part of the tree being read: a
// `Shared_Expr` from `context.allocator` that `shared_expr_create` replaces.
@(private)
bound_expr_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == ^Shared_Expr {
	return new_clone(Shared_Expr{expr = expr_read(Expr, r) or_return}), true
}
