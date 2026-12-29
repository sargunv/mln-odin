package mln_style

import "base:runtime"
import "core:fmt"
import "core:strings"
import "mln:support"

// A constant value, typed as the value is, or as the array type it was
// parsed as.
// derive(Wire)
@(private)
Literal :: struct {
	ty:    Type,
	value: Expression_Value,
}

// The copy borrows the collators and projection names in the value.
@(private)
@(require_results)
literal_clone :: proc(self: ^Literal, allocator := context.allocator) -> Literal {
	clone := Literal {
		ty    = type_clone(&self.ty, allocator),
		value = expression_value_clone(&self.value, allocator),
	}
	literal_release(&clone)
	return clone
}

// Gives a copy its own references to the collators in the value, and its own
// projection names, from `allocator`.
@(private)
literal_retain :: proc(self: ^Literal, allocator: runtime.Allocator) {
	each_shared(&self.value, allocator, proc(value: ^Expression_Value, allocator: runtime.Allocator) {
		#partial switch &x in value {
		case Locale_Collator:
			support.arc_retain(x.collator)
		case Projection_Definition:
			x.from = projection_name_from_string(projection_name_as_str(&x.from), allocator)
			x.to = projection_name_from_string(projection_name_as_str(&x.to), allocator)
		}
	})
}

// Drops the references that `literal_retain` took.
@(private)
literal_release :: proc(self: ^Literal) {
	each_shared(&self.value, {}, proc(value: ^Expression_Value, _: runtime.Allocator) {
		shared := value^
		expression_value_destroy(&shared)
	})
}

// Calls `visit` for each value in `value` that holds references.
@(private = "file")
each_shared :: proc(
	value: ^Expression_Value,
	allocator: runtime.Allocator,
	visit: proc(value: ^Expression_Value, allocator: runtime.Allocator),
) {
	#partial switch &x in value {
	case Locale_Collator, Projection_Definition:
		visit(value, allocator)
	case [dynamic]Expression_Value:
		for &item in x {
			each_shared(&item, allocator, visit)
		}
	case ^Object_Type:
		for &member in sorted_map_values(x) {
			each_shared(&member, allocator, visit)
		}
	}
}

@(private)
@(require_results)
literal_equal :: proc(a, b: ^Literal) -> bool {
	return type_equal(&a.ty, &b.ty) && expression_value_equal(&a.value, &b.value)
}

// The value of a literal's JSON: null for undefined, an object or array of
// the members' values (a key given twice keeps its first value), else the
// scalar. `ok` is false when a member has no value. `ctx` is only passed on
// to the recursive calls, as the parsers of other expressions take it.
// Returns memory from `allocator`; free it with `expression_value_destroy`.
@(private)
parse_value :: proc(
	value: ^Convertible,
	ctx: ^Parsing_Context,
	allocator := context.allocator,
) -> (
	result: Expression_Value,
	ok: bool,
) {
	if convertible_is_undefined(value) {
		return Expression_Value_Null{}, true
	}
	if convertible_is_object(value) {
		object := object_type_make(allocator)
		defer if !ok {
			sorted_map_destroy(&object)
		}
		members := convertible_members(value)
		for k, v in convertible_members_next(&members) {
			member_value := parse_value(v, ctx, allocator) or_return
			// A key given twice keeps its first value.
			entry_or_insert(sorted_map_entry(&object, strings.clone(k, allocator)), member_value)
		}
		return expression_value_from_object(object, allocator), true
	}

	if convertible_is_array(value) {
		items := make([dynamic]Expression_Value, allocator)
		defer if !ok {
			support.destroy_list(&items, expression_value_destroy, allocator)
		}
		length := convertible_array_length(value)
		for i in 0 ..< length {
			member := convertible_array_member(value, i)
			append(&items, parse_value(&member, ctx, allocator) or_return)
		}
		return items, true
	}

	scalar := convertible_to_value(value, context.temp_allocator) or_return
	return from_feature_value(&scalar, allocator), true
}

// A literal of `value`, typed as the value is. Borrows `value`; the type is in
// temp memory.
@(private)
@(require_results)
literal_make :: proc(value: Expression_Value) -> Literal {
	value := value
	return Literal{ty = type_of_(&value, context.temp_allocator), value = value}
}

// An array literal typed as `ty`. The tree, in temp memory, borrows both.
@(private)
@(require_results)
literal_array :: proc(ty: Array, items: [dynamic]Expression_Value) -> Expr {
	literal := Literal {
		ty    = type_from_array(ty, context.temp_allocator),
		value = items,
	}
	return expr_make(new_clone(literal, context.temp_allocator))
}

// `["literal", value]`, or a bare value. Errors go into `ctx`.
@(private)
literal_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	if convertible_is_object(value) {
		parsing_context_error(ctx, `Bare objects invalid. Use ["literal", {...}] instead.`)
		return {}, false
	} else if convertible_is_array(value) {
		if convertible_array_length(value) != 2 {
			parsing_context_error(
				ctx,
				fmt.tprintf(
					"'literal' expression requires exactly one argument, but found %d instead.",
					convertible_array_length(value) - 1,
				),
			)
			return {}, false
		}
		argument := convertible_array_member(value, 1)
		parsed_value := parse_value(&argument, ctx, context.temp_allocator) or_return

		expected_type, expects := parsing_context_expected(ctx)
		if items, is_items := parsed_value.([dynamic]Expression_Value); is_items && expects {
			parsed_type := type_of_(&parsed_value, context.temp_allocator)
			expected := type_as_array(&expected_type)
			t := type_as_array(&parsed_type)
			if expected != nil && t != nil && t.n == 0 && (expected.n == nil || expected.n == 0) {
				return literal_array(expected^, items), true
			}
		}

		return expr_literal(parsed_value), true
	}
	parsed_value := parse_value(value, ctx, context.temp_allocator) or_return
	return expr_literal(parsed_value), true
}

// The literal as the style specification's JSON: an image as its id, a
// padding as `["to-padding", ["literal", ..]]`, an array, object, anchor
// offset collection, number or color array (and a projection definition
// that serializes as an array) as `["literal", ..]`, anything else bare.
// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
@(require_results)
literal_serialize :: proc(self: ^Literal, allocator := context.allocator) -> Feature_Value {
	if image, ok := &self.value.(Expression_Image); ok {
		return strings.clone(image.image_id, allocator)
	}
	value := to_feature_value(&self.value, allocator)
	call :: proc(name: string, argument: Feature_Value, allocator: runtime.Allocator) -> Feature_Value {
		array := make([dynamic]Feature_Value, 0, 2, allocator)
		append(&array, strings.clone(name, allocator))
		append(&array, argument)
		return array
	}
	// An expression takes a bare array for a call, so `literal` holds a
	// value that serializes as one. A projection definition does only as
	// a transition between two projections.
	#partial switch _ in self.ty {
	case Type_Padding:
		// An array of numbers is a padding only where one is expected,
		// so `to-padding` makes it one anywhere.
		return call("to-padding", call("literal", value, allocator), allocator)
	case ^Array, Type_Object, Type_Variable_Anchor_Offset_Collection, Type_Number_Array, Type_Color_Array:
		return call("literal", value, allocator)
	case Type_Projection_Definition:
		if _, ok := value.([dynamic]Feature_Value); ok {
			return call("literal", value, allocator)
		}
	}
	return value
}
