package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// `format-section-override`: a property's value that a section of a
// `formatted` value can override. The style installs it on the foreground and
// palette colors of a symbol layer; it has no style JSON of its own.

// The value a property takes where no section overrides it.
//
// `override_default_write` and `override_default_read` are written by hand, as
// derive_gen writes no pointer field.
Override_Default :: union #no_nil {
	Override_Default_Undefined,
	Color,
	Override_Default_Expression,
}

// Only sections supply this entry. There is no layer value to interpolate.
Override_Default_Undefined :: struct {}

// The property's expression, and the global state captured for it,
// which stands in when an evaluation carries none.
Override_Default_Expression :: struct {
	expression:            ^Shared_Expr, // Strong.
	captured_global_state: ^Shared_Global_State_Map, // Strong. nil: none.
}

// A global state shared by reference count, such as the one that a `Style` and
// its `Property_Evaluation_Parameters` share.
Shared_Global_State_Map :: struct {
	using arc:        support.Arc,
	global_state_map: Global_State_Map,
}

// For `support.arc_create`.
shared_global_state_map_destroy :: proc(self: ^Shared_Global_State_Map) {
	sorted_map_destroy(&self.global_state_map)
}

// Compares the expressions and captured states by value, not by reference.
@(require_results)
override_default_equal :: proc(a, b: ^Override_Default) -> bool {
	switch x in a {
	case Override_Default_Undefined:
		_, undefined := b.(Override_Default_Undefined)
		return undefined
	case Color:
		y := b.(Color) or_return
		return x == y
	case Override_Default_Expression:
		y := b.(Override_Default_Expression) or_return
		expr_equal(&x.expression.expr, &y.expression.expr) or_return
		if x.captured_global_state == nil || y.captured_global_state == nil {
			return x.captured_global_state == y.captured_global_state
		}
		return sorted_map_equal(
			&x.captured_global_state.global_state_map,
			&y.captured_global_state.global_state_map,
			feature_value_equal,
		)
	}
	return false
}

// Writes a tag (0: undefined, 1: a color, 2: an expression), then the color, or
// the expression and the captured state, if there is one.
// impl(Wire)
@(private)
override_default_write :: proc(self: ^Override_Default, w: ^mln_wire.Writer) {
	switch &value in self {
	case Override_Default_Undefined:
		mln_wire.write_tag(w, 0)
	case Color:
		mln_wire.write_tag(w, 1)
		color_write(&value, w)
	case Override_Default_Expression:
		mln_wire.write_tag(w, 2)
		bound_expr_write(&value.expression, w)
		if value.captured_global_state != nil {
			mln_wire.writer_push(w, 1)
			sorted_map_write(&value.captured_global_state.global_state_map, w)
		} else {
			mln_wire.writer_push(w, 0)
		}
	}
}

// Reads a state, or nil when there is none, as a part of the tree being read: a
// `Shared_Global_State_Map` from `context.allocator` that
// `captured_global_state_share` replaces.
@(private = "file")
captured_global_state_read :: proc(r: ^mln_wire.Reader) -> (value: ^Shared_Global_State_Map, ok: bool) {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		global_state_map := sorted_map_read(Global_State_Map, r) or_return
		return new_clone(Shared_Global_State_Map{global_state_map = global_state_map}), true
	case:
		mln_wire.reader_fail(r, "invalid option")
	}
	return
}

// A strong reference to `state`, or a kept copy, from `allocator`, of one in temp
// memory. nil: none.
@(private, require_results)
captured_global_state_share :: proc(
	state: ^Shared_Global_State_Map,
	allocator: runtime.Allocator,
) -> ^Shared_Global_State_Map {
	if state == nil || !in_temp_memory(state) {
		return support.arc_clone(state)
	}
	shared := Shared_Global_State_Map {
		global_state_map = value_object_clone(&state.global_state_map, allocator),
	}
	// A map from the wire has no destroy procs, unlike `value_object_make`'s.
	shared.global_state_map.destroy_k = value_object_destroy_key
	shared.global_state_map.destroy_v = value_object_destroy_value
	return support.arc_create(shared, shared_global_state_map_destroy, allocator)
}

// Reads what `override_default_write` wrote, as a part of the tree being read,
// from `context.allocator`.
// impl(Wire)
@(private)
override_default_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Override_Default {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return Override_Default_Undefined{}, true
	case 1:
		return color_read(Color, r) or_return, true
	case 2:
		expression := bound_expr_read(^Shared_Expr, r) or_return
		captured_global_state := captured_global_state_read(r) or_return
		return Override_Default_Expression{expression = expression, captured_global_state = captured_global_state},
			true
	case:
		mln_wire.reader_fail_tag(r)
	}
	return
}

// A color property's value where no section of the evaluated text overrides it.
// derive(Wire)
Format_Section_Override :: struct {
	default_value: Override_Default,
	property_name: string,
}

// The copy borrows the default value's expression and state.
@(require_results)
format_section_override_clone :: proc(
	s: ^Format_Section_Override,
	allocator := context.allocator,
) -> Format_Section_Override {
	return Format_Section_Override {
		default_value = s.default_value,
		property_name = strings.clone(s.property_name, allocator),
	}
}

@(require_results)
format_section_override_equal :: proc(a, b: ^Format_Section_Override) -> bool {
	return override_default_equal(&a.default_value, &b.default_value) && a.property_name == b.property_name
}

// An override of the color property `property_name`.
//
// The tree, in temp memory, borrows both.
@(require_results)
format_section_override_expr_make :: proc(default_value: Override_Default, property_name: string) -> Expr {
	return expr_make(new_clone(Format_Section_Override{default_value, property_name}, context.temp_allocator))
}

// The operand at `i`: the default value's expression, if it has one.
@(private, require_results)
format_section_override_operand :: proc(self: ^Format_Section_Override, i: int) -> (operand: ^Expr, ok: bool) {
	if i != 0 {
		return nil, false
	}
	value := self.default_value.(Override_Default_Expression) or_return
	return &value.expression.expr, true
}

// The section's color where the evaluated section overrides the property,
// else the default value's. The error lives in temp memory.
@(private)
format_section_override_eval_color :: proc(
	self: ^Format_Section_Override,
	context_: ^Evaluation_Context,
) -> (
	value: Color,
	err: Evaluation_Error,
) {
	if context_.formatted_section != nil {
		if section, ok := context_.formatted_section.(^Object_Type); ok {
			if hit, found := sorted_map_get(section, self.property_name); found {
				return output_from_value(
					Color,
					expression_value_clone(hit, context.temp_allocator),
					context.temp_allocator,
				)
			}
		}
	}
	switch default in self.default_value {
	case Override_Default_Expression:
		// Binder contexts do not carry global state, so the captured
		// state is used as a fallback. If the caller explicitly
		// provides context state, it takes precedence.
		if context_.global_state != nil || default.captured_global_state == nil {
			return expr_eval_color(&default.expression.expr, context_)
		}
		context_with_state := context_^
		context_with_state.global_state = &default.captured_global_state.global_state_map
		return expr_eval_color(&default.expression.expr, &context_with_state)
	case Color:
		return default, nil
	case Override_Default_Undefined:
		return COLOR_BLACK, nil
	}
	return {}, nil
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
format_section_override_serialize :: proc(
	self: ^Format_Section_Override,
	allocator := context.allocator,
) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, feature_value_from_string("format-section-override", allocator))
	if default, ok := format_section_override_operand(self, 0); ok {
		append(&serialized, expr_serialize(default, allocator))
	}
	return serialized
}
