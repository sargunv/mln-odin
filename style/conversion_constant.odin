package mln_style

import "core:fmt"
import "core:slice"

// The converters of constants and value types: each reads `value` into its
// type, or returns `ok = false` and says why in `error`.

// impl(Converter)
bool_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	bool {
	result, ok = convertible_to_bool(value)
	if !ok {
		convertible_error_set(error, "value must be a boolean")
	}
	return
}

// impl(Converter)
f32_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	f32 {
	result, ok = convertible_to_number(value)
	if !ok {
		convertible_error_set(error, "value must be a number")
	}
	return
}

// impl(Converter)
f64_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	f64 {
	result, ok = convertible_to_double(value)
	if !ok {
		convertible_error_set(error, "value must be a number")
	}
	return
}

// Returns memory from `allocator`; free it with `delete`.
// impl(Converter)
string_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	string {
	result, ok = convertible_to_string(value, allocator)
	if !ok {
		convertible_error_set(error, "value must be a string")
	}
	return
}

// Each member of the array `value` converted with `T`'s converter; stops at the
// first that fails. Returns memory from `allocator`; free it with `delete`.
@(private = "file")
convert_enum_vector :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: [dynamic]T,
	ok: bool,
) {
	if !convertible_is_array(value) {
		convertible_error_set(error, "value must be an array")
		return {}, false
	}

	converted := make([dynamic]T, 0, convertible_array_length(value), allocator)
	defer if !ok {
		delete(converted)
	}

	for i in 0 ..< convertible_array_length(value) {
		member := convertible_array_member(value, i)
		append(&converted, converter_convert(T, &member, error) or_return)
	}

	return converted, true
}

// An array of enum members, numbers or strings. Returns memory from
// `allocator`; free it with `delete` (and each string with it). The first
// `where` clause keeps `Number_Array`, a `distinct [dynamic]f32`, to its own
// converter: a proc group prefers a type specialized as `[dynamic]$E`, which
// matches it too.
// impl(Converter)
dynamic_convert :: proc(
	$D: typeid/[dynamic]$E,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: D,
	ok: bool,
) where D ==
	[dynamic]E,
	E == Symbol_Anchor_Type ||
	E == Text_Writing_Mode_Type ||
	E == f32 ||
	E == string {
	when E == Symbol_Anchor_Type || E == Text_Writing_Mode_Type {
		return convert_enum_vector(E, value, error, allocator)
	} else {
		if !convertible_is_array(value) {
			convertible_error_set(error, "value must be an array")
			return {}, false
		}

		converted := make(D, 0, convertible_array_length(value), allocator)
		defer if !ok {
			converted_value_destroy(&converted, allocator)
		}

		for i in 0 ..< convertible_array_length(value) {
			member := convertible_array_member(value, i)
			when E == f32 {
				number, is_number := convertible_to_number(&member)
				if !is_number {
					convertible_error_set(error, "value must be an array of numbers")
					return {}, false
				}
				append(&converted, number)
			} else {
				string_, is_string := convertible_to_string(&member, allocator)
				if !is_string {
					convertible_error_set(error, "value must be an array of strings")
					return {}, false
				}
				append(&converted, string_)
			}
		}

		return converted, true
	}
}

// impl(Converter)
color_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	Color {
	string_, is_string := convertible_to_string(value, context.temp_allocator)
	if !is_string {
		convertible_error_set(error, "value must be a string")
		return {}, false
	}

	color, is_color := color_parse(string_)
	if !is_color {
		convertible_error_set(error, "value must be a valid color")
		return {}, false
	}

	return color, true
}

// Returns memory from `allocator`; free it with `color_array_destroy`.
// impl(Converter)
color_array_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Color_Array {
	if !convertible_is_array(value) {
		color := conversion_convert(Color, value, error) or_return
		return color_array_make(slice.clone_to_dynamic([]Color{color}, allocator)), true
	}

	length := convertible_array_length(value)
	converted := make([dynamic]Color, 0, length, allocator)
	defer if !ok {
		delete(converted)
	}
	for i in 0 ..< length {
		member := convertible_array_member(value, i)
		append(&converted, conversion_convert(Color, &member, error) or_return)
	}
	return color_array_make(converted), true
}

// Returns memory from `allocator`; free it with `number_array_destroy`.
// impl(Converter)
number_array_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Number_Array {
	if number, is_number := convertible_to_number(value); is_number {
		return number_array_make(slice.clone_to_dynamic([]f32{number}, allocator)), true
	}

	if !convertible_is_array(value) {
		convertible_error_set(error, "value must be a number or an array of numbers")
		return {}, false
	}

	converted := make([dynamic]f32, 0, convertible_array_length(value), allocator)
	defer if !ok {
		delete(converted)
	}
	for i in 0 ..< convertible_array_length(value) {
		member := convertible_array_member(value, i)
		number, is_number := convertible_to_number(&member)
		if !is_number {
			convertible_error_set(error, "value must be an array of numbers")
			return {}, false
		}
		append(&converted, number)
	}
	return number_array_make(converted), true
}

// Returns memory from `allocator`; free it with
// `projection_definition_destroy`.
// impl(Converter)
projection_definition_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Projection_Definition {
	if name, is_string := convertible_to_string(value, context.temp_allocator); is_string {
		if is_interpolable_projection_name(name) {
			return projection_definition_make(name, allocator), true
		}
		convertible_error_set(
			error,
			"projection type must be mercator, vertical-perspective, globe, identity or a registered " +
			"name with a colon or dot",
		)
		return {}, false
	}
	if convertible_is_array(value) && convertible_array_length(value) == 3 {
		members := [3]Convertible {
			convertible_array_member(value, 0),
			convertible_array_member(value, 1),
			convertible_array_member(value, 2),
		}
		from_name, has_from := convertible_to_string(&members[0], context.temp_allocator)
		to_name, has_to := convertible_to_string(&members[1], context.temp_allocator)
		transition, has_transition := convertible_to_double(&members[2])
		if has_from && has_to && has_transition {
			if is_interpolable_projection_name(from_name) && is_interpolable_projection_name(to_name) {
				return projection_definition_between(from_name, to_name, transition, allocator), true
			}
			message := "projection type must be mercator, vertical-perspective or globe"
			for name in ([]string{from_name, to_name}) {
				if is_plain_only_projection_name(name) {
					message = fmt.tprintf(
						"the registered projection \"%s\" works only as a plain name, not in a transition",
						name,
					)
					break
				}
			}
			convertible_error_set(error, message)
			return {}, false
		}
	}
	convertible_error_set(error, "value must be a string or an array of [from, to, transition]")
	return {}, false
}

// impl(Converter)
padding_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	Padding {
	if convertible_is_array(value) {
		if length := convertible_array_length(value); length >= 1 && length <= 4 {
			if values, are_numbers := dynamic_convert([dynamic]f32, value, error, context.temp_allocator);
			   are_numbers {
				return padding_from_values(values[:]).?
			}
		}
	} else if number, is_number := convertible_to_number(value); is_number {
		return padding_uniform(number), true
	}
	convertible_error_set(error, "value must be a number or an array of numbers (between 1 and 4 elements)")
	return {}, false
}

// Returns memory from `allocator`; free it with
// `variable_anchor_offset_collection_destroy`.
// impl(Converter)
variable_anchor_offset_collection_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Variable_Anchor_Offset_Collection {
	if !convertible_is_array(value) {
		convertible_error_set(error, "value must be an array")
		return {}, false
	}

	array_size := convertible_array_length(value)
	if array_size < 1 || array_size % 2 != 0 {
		convertible_error_set(error, "array must contain an even number of elements")
		return {}, false
	}

	collection := make([dynamic]Anchor_Offset_Pair, 0, array_size / 2, allocator)
	defer if !ok {
		delete(collection)
	}
	for index := 0; index < array_size; index += 2 {
		offset_value := convertible_array_member(value, index + 1)
		anchor_value := convertible_array_member(value, index)
		anchor, is_anchor := style_enum_convert(Symbol_Anchor_Type, &anchor_value, error)

		if !is_anchor {
			convertible_error_set(error, "anchor must be a valid anchor value")
			return {}, false
		}

		if !convertible_is_array(&offset_value) {
			convertible_error_set(error, "anchor offset must be an array")
			return {}, false
		}

		if convertible_array_length(&offset_value) != 2 {
			convertible_error_set(error, "anchor offset must have two elements")
			return {}, false
		}

		x_value := convertible_array_member(&offset_value, 0)
		y_value := convertible_array_member(&offset_value, 1)
		x_offset, has_x := convertible_to_number(&x_value)
		y_offset, has_y := convertible_to_number(&y_value)
		if !has_x || !has_y {
			convertible_error_set(error, "anchor offset must have two numbers")
			return {}, false
		}

		append(&collection, Anchor_Offset_Pair{anchor_type = anchor, offset = {x_offset, y_offset}})
	}

	return {anchor_offsets = collection}, true
}

// `value must be an array of <n> numbers`, in temp memory.
@(private = "file")
array_message :: proc(n: int) -> string {
	return fmt.tprintf("value must be an array of %d numbers", n)
}

// impl(Converter, convert)
array_f32_convert :: proc(
	$A: typeid/[$N]f32,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: A,
	ok: bool,
) {
	if !convertible_is_array(value) || convertible_array_length(value) != N {
		convertible_error_set(error, array_message(N))
		return {}, false
	}

	converted: A
	for &slot, i in converted {
		member := convertible_array_member(value, i)
		is_number: bool
		slot, is_number = convertible_to_number(&member)
		if !is_number {
			convertible_error_set(error, array_message(N))
			return {}, false
		}
	}
	return converted, true
}

// impl(Converter, convert)
array_f64_convert :: proc(
	$A: typeid/[$N]f64,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: A,
	ok: bool,
) {
	if !convertible_is_array(value) || convertible_array_length(value) != N {
		convertible_error_set(error, array_message(N))
		return {}, false
	}

	converted: A
	for &slot, i in converted {
		member := convertible_array_member(value, i)
		is_number: bool
		slot, is_number = convertible_to_double(&member)
		if !is_number {
			convertible_error_set(error, array_message(N))
			return {}, false
		}
	}
	return converted, true
}

// Converts with `convert_formatted`. Returns memory from `allocator`; free
// it with `formatted_destroy`.
// impl(Converter)
formatted_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Formatted {
	return convert_formatted(value, error, allocator)
}
