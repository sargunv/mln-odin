package mln_style

import "core:fmt"
import "core:slice"

// A `numberArray` property value: one or more numbers that interpolate
// element by element.
//
// Owns its array; free it with `number_array_destroy`.
// derive(Wire)
Number_Array :: distinct [dynamic]f32

// Takes ownership of `values`.
@(require_results)
number_array_make :: proc(values: [dynamic]f32) -> Number_Array {
	return Number_Array(values)
}

// The numbers as an array of doubles. Returns memory from `allocator`; free
// it with `feature_value_destroy`.
@(require_results)
number_array_serialize :: proc(self: ^Number_Array, allocator := context.allocator) -> Feature_Value {
	values := make([dynamic]Feature_Value, 0, len(self), allocator)
	for v in self {
		append(&values, f64(v))
	}
	return values
}

// Interpolates element by element. Fails when the lengths differ. Returns
// memory from `allocator`; free it with `number_array_destroy`. The error's
// text lives in temp memory.
number_array_interpolate_checked :: proc(
	a, b: ^Number_Array,
	t: f64,
	allocator := context.allocator,
) -> (
	result: Number_Array,
	err: Maybe(string),
) {
	if len(a) != len(b) {
		return {}, fmt.tprintf("Cannot interpolate values of different length. from: %d, to: %d", len(a), len(b))
	}
	values := make([dynamic]f32, 0, len(a), allocator)
	for x, i in a {
		append(&values, f32_interpolate(x, b[i], t))
	}
	return Number_Array(values), nil
}

// Interpolates element by element when the lengths match; otherwise keeps
// `self`. Returns memory from `allocator`; free it with
// `number_array_destroy`.
// impl(Interpolate)
@(require_results)
number_array_interpolate :: proc(self, to: Number_Array, t: f64, allocator := context.allocator) -> Number_Array {
	self, to := self, to
	result, err := number_array_interpolate_checked(&self, &to, t, allocator)
	if err != nil {
		return number_array_clone(&self, allocator)
	}
	return result
}

// Returns memory from `allocator`; free it with `number_array_destroy`.
@(require_results)
number_array_clone :: proc(self: ^Number_Array, allocator := context.allocator) -> Number_Array {
	return Number_Array(slice.clone_to_dynamic(self[:], allocator))
}

number_array_destroy :: proc(self: ^Number_Array) {
	delete(self^)
	self^ = {}
}

// NaN equals nothing.
@(require_results)
number_array_equal :: proc(a, b: ^Number_Array) -> bool {
	return slice.equal(a[:], b[:])
}
