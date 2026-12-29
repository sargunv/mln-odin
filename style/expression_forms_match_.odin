package mln_style

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "mln:support"

// What the match label types, `i64` and `string`, have in common, each as a
// generated proc group, `match_label_<name>`:
// - `wrap` (hidden): wraps a label map of this type.
// - `to_feature_value`: the label as a feature value.

// Hidden: wraps a label map of strings. Takes ownership of `labels`.
// impl(MatchLabel, wrap)
@(require_results)
string_wrap :: proc(labels: Sorted_Map(string, int)) -> Labels {
	return labels
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
// impl(MatchLabel)
@(require_results)
string_to_feature_value :: proc(self: string, allocator := context.allocator) -> Feature_Value {
	return strings.clone(self, allocator)
}

// Hidden: wraps a label map of integers. Takes ownership of `labels`.
// impl(MatchLabel, wrap)
@(require_results)
i64_wrap :: proc(labels: Sorted_Map(i64, int)) -> Labels {
	return labels
}

// The integer label a number input selects: only an integer in `i64`'s range
// can equal a label.
@(require_results)
i64_from_input :: proc($T: typeid, input: ^Expression_Value) -> (label: T, ok: bool) where T == i64 {
	numeric := input.(f64) or_return
	in_range := numeric >= -9_223_372_036_854_775_808.0 && numeric < 9_223_372_036_854_775_808.0
	if !in_range || numeric != math.trunc(numeric) {
		return 0, false
	}
	return support.saturating_cast(i64, numeric), true
}

// impl(MatchLabel)
@(require_results)
i64_to_feature_value :: proc(self: i64) -> Feature_Value {
	return self
}

// Hidden: the index of each label's output, by label.
// derive(Wire)
Labels :: union #no_nil {
	Sorted_Map(i64, int),
	Sorted_Map(string, int),
}

@(require_results)
labels_clone :: proc(self: ^Labels, allocator := context.allocator) -> Labels {
	switch &labels in self {
	case Sorted_Map(i64, int):
		return sorted_map_clone(&labels, allocator = allocator)
	case Sorted_Map(string, int):
		return sorted_map_clone(&labels, proc(label: ^string, allocator: runtime.Allocator) -> string {
				return strings.clone(label^, allocator)
			}, allocator = allocator)
	}
	return {}
}

@(require_results)
labels_equal :: proc(a, b: ^Labels) -> bool {
	switch &a_labels in a {
	case Sorted_Map(i64, int):
		b_labels, same := &b.(Sorted_Map(i64, int))
		return same && sorted_map_equal(&a_labels, b_labels)
	case Sorted_Map(string, int):
		b_labels, same := &b.(Sorted_Map(string, int))
		return same && sorted_map_equal(&a_labels, b_labels)
	}
	return false
}

// `["match", input, label, output, ..., otherwise]`.
// derive(Wire)
Match :: struct {
	ty:        Type,
	input:     Expr,
	labels:    Labels,
	outputs:   []Expr,
	otherwise: Expr,
}

@(require_results)
match_clone :: proc(self: ^Match, allocator := context.allocator) -> Match {
	return Match {
		ty = type_clone(&self.ty, allocator),
		input = expr_clone(&self.input, allocator),
		labels = labels_clone(&self.labels, allocator),
		outputs = exprs_clone(self.outputs, allocator),
		otherwise = expr_clone(&self.otherwise, allocator),
	}
}

@(require_results)
match_equal :: proc(a, b: ^Match) -> bool {
	type_equal(&a.ty, &b.ty) or_return
	expr_equal(&a.input, &b.input) or_return
	labels_equal(&a.labels, &b.labels) or_return
	exprs_equal(a.outputs, b.outputs) or_return
	return expr_equal(&a.otherwise, &b.otherwise)
}

// A match of `input` with one output per label. The tree, in temp memory,
// borrows its arguments.
@(require_results)
match_expr_make :: proc(
	ty: Type,
	input: Expr,
	branches: Sorted_Map($T, Expr),
	otherwise: Expr,
) -> Expr where T == i64 ||
	T == string {
	branches := branches
	labels := sorted_map_make(T, int, nil, nil, allocator = context.temp_allocator)
	it := sorted_map_iter(&branches)
	for label in sorted_map_iter_next(&it) {
		sorted_map_insert(&labels, label, len(labels.keys))
	}
	match_ := Match {
		ty        = ty,
		input     = input,
		labels    = match_label_wrap(labels),
		outputs   = sorted_map_values(&branches),
		otherwise = otherwise,
	}
	return expr_make(new_clone(match_, context.temp_allocator))
}

// The output that the input selects. Borrows `self`; an error lives in temp
// memory.
@(private = "file")
match_select :: proc(self: ^Match, params: ^Evaluation_Context) -> (output: ^Expr, err: Evaluation_Error) {
	index: ^int // nil: no label matches.
	switch &labels in self.labels {
	case Sorted_Map(i64, int):
		read_label :: proc(value: Maybe(Value_Ref)) -> (label: i64, ok: bool) {
			#partial switch n in value.? or_return {
			case i64:
				return n, true
			case u64:
				return support.try_int_cast(i64, n)
			case f64:
				return int_label(n)
			}
			return 0, false
		}
		key: i64
		has_key: bool
		number := Type(Type_Number{})
		if expr_has_type(&self.input, &number) {
			key, has_key = int_label(expr_eval_num(&self.input, params) or_return)
		} else if value, read_err, ok := read_feature(&self.input, params); ok {
			if read_err != nil {
				return nil, read_err
			}
			key, has_key = read_label(value)
		} else {
			evaluated := expr_evaluate_ref(&self.input, params) or_return
			defer expr_evaluate_ref_destroy(&self.input, &evaluated)
			if n, is_number := evaluated.(f64); is_number {
				key, has_key = int_label(n)
			}
		}
		if has_key {
			index, _ = sorted_map_get(&labels, key)
		}
	case Sorted_Map(string, int):
		string_type := Type(Type_String{})
		if expr_has_type(&self.input, &string_type) {
			key := expr_eval_str(&self.input, params) or_return
			index, _ = sorted_map_get(&labels, key)
		} else if value, read_err, ok := read_feature(&self.input, params); ok {
			if read_err != nil {
				return nil, read_err
			}
			// A feature's string, read without copying it.
			v, _ := value.?
			if key, is_string := v.(string); is_string {
				index, _ = sorted_map_get(&labels, key)
			}
		} else {
			evaluated := expr_evaluate_ref(&self.input, params) or_return
			defer expr_evaluate_ref_destroy(&self.input, &evaluated)
			if key, is_string := evaluated.(string); is_string {
				index, _ = sorted_map_get(&labels, key)
			}
		}
	}
	return &self.outputs[index^] if index != nil else &self.otherwise, nil
}

// The selected output's result. A result that owns memory is from
// `allocator` (an `Expression_Value`: free it with
// `expression_value_destroy`); an error lives in temp memory.
@(private)
match_eval :: proc(
	$T: typeid,
	self: ^Match,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	err: Evaluation_Error,
) {
	output := match_select(self, params) or_return
	when T == Expression_Value {
		return output_eval(T, output, params, allocator)
	} else {
		return output_eval(T, output, params)
	}
}

// The operand at `i`: the input, then each output, the fallback last.
@(private, require_results)
match_operand :: proc(self: ^Match, i: int) -> (operand: ^Expr, ok: bool) {
	if i == 0 {
		return &self.input, true
	}
	if output, found := slice.get_ptr(self.outputs, i - 1); found {
		return output, true
	}
	return &self.otherwise, i == 1 + len(self.outputs)
}

// `["match", input, label, output, ..., otherwise]`: each output once, after
// the labels that select it (one bare, several as an array), in the order of
// its first label. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private)
@(require_results)
match_serialize :: proc(self: ^Match, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, strings.clone("match", allocator))
	append(&serialized, expr_serialize(&self.input, allocator))

	// Each output once, after the labels that select it, in the order of
	// its first label (labels are sorted, so the order is defined).
	Group :: struct {
		output_index: int, // The output's index.
		labels:       [dynamic]Feature_Value, // Its labels.
	}
	add_to_group :: proc(grouped: ^[dynamic]Group, label: Feature_Value, output: int, allocator: runtime.Allocator) {
		for &group in grouped {
			if group.output_index == output {
				append(&group.labels, label)
				return
			}
		}
		labels := make([dynamic]Feature_Value, allocator)
		append(&labels, label)
		append(grouped, Group{output, labels})
	}
	grouped := make([dynamic]Group, context.temp_allocator)
	switch &labels in self.labels {
	case Sorted_Map(i64, int):
		it := sorted_map_iter(&labels)
		for label, output in sorted_map_iter_next(&it) {
			add_to_group(&grouped, match_label_to_feature_value(label), output^, allocator)
		}
	case Sorted_Map(string, int):
		it := sorted_map_iter(&labels)
		for label, output in sorted_map_iter_next(&it) {
			add_to_group(&grouped, match_label_to_feature_value(label, allocator), output^, allocator)
		}
	}

	for group in grouped {
		if len(group.labels) == 1 {
			append(&serialized, group.labels[0])
			delete(group.labels)
		} else {
			append(&serialized, group.labels)
		}
		append(&serialized, expr_serialize(&self.outputs[group.output_index], allocator))
	}

	append(&serialized, expr_serialize(&self.otherwise, allocator))
	return serialized
}

// The integer label a number input selects: none unless it is an integer.
@(private = "file")
@(require_results)
int_label :: proc(numeric: f64) -> (label: i64, ok: bool) {
	value := Expression_Value(numeric)
	return i64_from_input(i64, &value)
}

// A match label: an integer or a string.
Input_Type :: union #no_nil {
	i64,
	string,
}

// The message of `err`, in temp memory.
@(private = "file")
@(require_results)
mismatch_message :: proc(err: Type_Mismatch) -> string {
	b := strings.builder_make(context.temp_allocator)
	type_mismatch_format(&b, err)
	return strings.to_string(b)
}

// The label `input` is: a safe integer or a string, whose type must be a
// subtype of `input_type` (which the first label sets). Errors go into
// `parent_context` at `index`. A string is in temp memory.
@(private = "file")
parse_input_value :: proc(
	input: ^Convertible,
	parent_context: ^Parsing_Context,
	index: int,
	input_type: ^Maybe(Type),
) -> (
	label: Input_Type,
	ok: bool,
) {
	not_safe :: proc() -> string {
		return fmt.tprintf("Branch labels must be integers no larger than %d.", MAX_SAFE_INTEGER)
	}

	parsed: Input_Type
	parsed_type := Type(Type_Number{})
	value, _ := convertible_to_value(input, context.temp_allocator)
	#partial switch n in value {
	case u64:
		if !expression_value_is_safe_integer_u64(n) {
			parsing_context_error_at(parent_context, not_safe(), index)
			return {}, false
		}
		parsed = i64(n)
	case i64:
		if !expression_value_is_safe_integer_i64(n) {
			parsing_context_error_at(parent_context, not_safe(), index)
			return {}, false
		}
		parsed = n
	case f64:
		if !expression_value_is_safe_integer_f64(n) {
			parsing_context_error_at(parent_context, not_safe(), index)
			return {}, false
		}
		if n != math.floor(n) {
			parsing_context_error_at(parent_context, "Numeric branch labels must be integer values.", index)
			return {}, false
		}
		parsed = support.saturating_cast(i64, n)
	case string:
		parsed, parsed_type = n, Type_String{}
	case:
		// A value that is no label, or none (null).
		parsing_context_error_at(parent_context, "Branch labels must be numbers or strings.", index)
		return {}, false
	}

	first_type, has_first := &input_type.(Type)
	if !has_first {
		input_type^ = parsed_type
	} else if err := check_subtype(first_type, &parsed_type); err != nil {
		parsing_context_error_at(parent_context, mismatch_message(err), index)
		return {}, false
	}

	return parsed, true
}

// A branch's labels and its output.
@(private = "file")
Parsed_Branch :: struct {
	labels: [dynamic]Input_Type,
	output: Expr,
}

@(private = "file")
Parsed_Branches :: [dynamic]Parsed_Branch

// The match of `branches`' labels, typed as `T`, each unique. Errors go into
// `ctx`. The tree, in temp memory, borrows the arguments.
@(private = "file")
create :: proc(
	$T: typeid,
	output_type: Type,
	input: Expr,
	branches: Parsed_Branches,
	otherwise: Expr,
	ctx: ^Parsing_Context,
) -> (
	expr: Expr,
	ok: bool,
) where T == i64 ||
	T == string {
	labels := sorted_map_make(T, int, nil, nil, allocator = context.temp_allocator)
	outputs := make([dynamic]Expr, 0, len(branches), context.temp_allocator)

	index := 2

	for &branch in branches {
		for &label in branch.labels {
			typed_label, typed := label.(T)
			if !typed {
				// `parse_match` picks `T` from the labels' one type.
				assert(false, "mismatched match label type")
				return {}, false
			}
			if sorted_map_contains_key(&labels, typed_label) {
				parsing_context_error_at(ctx, "Branch labels must be unique.", index)
				return {}, false
			}
			sorted_map_insert(&labels, typed_label, len(outputs))
		}
		append(&outputs, branch.output)

		index += 2
	}
	match_ := Match {
		ty        = output_type,
		input     = input,
		labels    = match_label_wrap(labels),
		outputs   = outputs[:],
		otherwise = otherwise,
	}
	return expr_make(new_clone(match_, context.temp_allocator)), true
}

// `["match", input, label, output, ..., otherwise]`, of integer or string
// labels. Errors go into `ctx`.
@(private)
parse_match :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.
	length := convertible_array_length(value)
	if length < 5 {
		parsing_context_error(ctx, fmt.tprintf("Expected at least 4 arguments, but found only %d.", length - 1))
		return {}, false
	}

	// Expect odd-length array: ["match", input, 2 * (n pairs)..., otherwise]
	if length % 2 != 1 {
		parsing_context_error(ctx, "Expected an even number of arguments.")
		return {}, false
	}

	input_type: Maybe(Type) // A number or a string, which owns nothing.
	output_type: Maybe(Type) // In temp memory.
	if expected, expects := parsing_context_expected(ctx); expects && !type_is(&expected, Type_Value) {
		output_type = expected
	}

	branches := make(Parsed_Branches, 0, (length - 3) / 2, context.temp_allocator)
	for i := 2; i + 1 < length; i += 2 {
		label := convertible_array_member(value, i)

		append(&branches, Parsed_Branch{labels = make([dynamic]Input_Type, context.temp_allocator)})
		branch := &branches[len(branches) - 1]
		labels := &branch.labels
		// Match pair inputs are provided as either a literal value or a raw
		// JSON array of string / number / boolean values.
		if convertible_is_array(&label) {
			group_length := convertible_array_length(&label)
			if group_length == 0 {
				parsing_context_error_at(ctx, "Expected at least one branch label.", i)
				return {}, false
			}

			reserve(labels, group_length)
			for j in 0 ..< group_length {
				member := convertible_array_member(&label, j)
				input_value := parse_input_value(&member, ctx, i, &input_type) or_return
				append(labels, input_value)
			}
		} else {
			input_value := parse_input_value(&label, ctx, i, &input_type) or_return
			append(labels, input_value)
		}

		output_member := convertible_array_member(value, i + 1)
		branch.output = parsing_context_parse(ctx, &output_member, i + 1, output_type, nil) or_return

		if output_type == nil {
			output_type = expr_ty(&branch.output, context.temp_allocator)
		}
	}

	input_member := convertible_array_member(value, 1)
	input := parsing_context_parse(ctx, &input_member, 1, Type(Type_Value{}), nil) or_return

	otherwise_member := convertible_array_member(value, length - 1)
	otherwise := parsing_context_parse(ctx, &otherwise_member, length - 1, output_type, nil) or_return

	label_type, has_label := &input_type.(Type)
	if !has_label {
		parsing_context_error(ctx, fmt.tprintf("Expected at least 4 arguments, but found only %d.", length - 1))
		return {}, false
	}

	actual_input_type := expr_ty(&input, context.temp_allocator)
	if !type_is(&actual_input_type, Type_Value) {
		if err := check_subtype(label_type, &actual_input_type); err != nil {
			parsing_context_error_at(ctx, mismatch_message(err), 1)
			return {}, false
		}
	}

	ty := output_type.? or_else expr_ty(&otherwise, context.temp_allocator)
	#partial switch _ in label_type {
	case Type_Number:
		return create(i64, ty, input, branches, otherwise, ctx)
	case Type_String:
		return create(string, ty, input, branches, otherwise, ctx)
	}
	// Unreachable: `parse_input_value` only gives string and integer
	// labels.
	assert(false)
	return {}, false
}
