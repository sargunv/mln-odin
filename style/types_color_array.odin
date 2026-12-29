package mln_style

import "core:fmt"
import "core:slice"

// A `colorArray` property value: one or more colors that interpolate
// element by element.
//
// Owns its array; free it with `color_array_destroy`.
// derive(Wire)
Color_Array :: distinct [dynamic]Color

// Takes ownership of `values`.
@(require_results)
color_array_make :: proc(values: [dynamic]Color) -> Color_Array {
	return Color_Array(values)
}

// The colors as an array of their CSS strings. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(require_results)
color_array_serialize :: proc(self: ^Color_Array, allocator := context.allocator) -> Feature_Value {
	values := make([dynamic]Feature_Value, 0, len(self), allocator)
	for c in self {
		append(&values, color_serialize_string(c, allocator))
	}
	return values
}

// Interpolates element by element in `color_space`. Fails when the
// lengths differ. Returns memory from `allocator`; free it with
// `color_array_destroy`. The error's text lives in temp memory.
color_array_interpolate_in_space :: proc(
	a, b: ^Color_Array,
	t: f64,
	color_space: Color_Space,
	allocator := context.allocator,
) -> (
	result: Color_Array,
	err: Maybe(string),
) {
	if len(a) != len(b) {
		return {}, fmt.tprintf("Cannot interpolate values of different length. from: %d, to: %d", len(a), len(b))
	}
	values := make([dynamic]Color, 0, len(a), allocator)
	for x, i in a {
		append(&values, color_interpolate(x, b[i], t, color_space))
	}
	return Color_Array(values), nil
}

// Interpolates element by element in RGB when the lengths match; otherwise
// keeps `self`. Returns memory from `allocator`; free it with
// `color_array_destroy`.
// impl(Interpolate)
@(require_results)
color_array_interpolate :: proc(self, to: Color_Array, t: f64, allocator := context.allocator) -> Color_Array {
	self, to := self, to
	result, err := color_array_interpolate_in_space(&self, &to, t, .Rgb, allocator)
	if err != nil {
		return color_array_clone(&self, allocator)
	}
	return result
}

// Returns memory from `allocator`; free it with `color_array_destroy`.
@(require_results)
color_array_clone :: proc(self: ^Color_Array, allocator := context.allocator) -> Color_Array {
	return Color_Array(slice.clone_to_dynamic(self[:], allocator))
}

color_array_destroy :: proc(self: ^Color_Array) {
	delete(self^)
	self^ = {}
}

@(require_results)
color_array_equal :: proc(a, b: ^Color_Array) -> bool {
	return slice.equal(a[:], b[:])
}
