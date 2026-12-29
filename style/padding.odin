package mln_style

import "core:slice"

// A set of four numbers representing padding around a box.
// derive(Wire)
Padding :: struct {
	top:    f32,
	right:  f32,
	bottom: f32,
	left:   f32,
}

// Same padding on all sides.
@(require_results)
padding_uniform :: proc(value: f32) -> Padding {
	return {top = value, right = value, bottom = value, left = value}
}

// Padding values are in CSS order: top, right, bottom, left; 1 to 4 of
// them, as in CSS. `nil` for any other count.
@(require_results)
padding_from_values :: proc(values: []f32) -> Maybe(Padding) {
	switch len(values) {
	case 1:
		return padding_uniform(values[0])
	case 2:
		vertical, horizontal := values[0], values[1]
		return Padding{top = vertical, right = horizontal, bottom = vertical, left = horizontal}
	case 3:
		top, horizontal, bottom := values[0], values[1], values[2]
		return Padding{top = top, right = horizontal, bottom = bottom, left = horizontal}
	case 4:
		return Padding{top = values[0], right = values[1], bottom = values[2], left = values[3]}
	}
	return nil
}

// Whether any side is nonzero.
@(require_results)
padding_is_nonzero :: proc(self: Padding) -> bool {
	return self.top != 0.0 || self.right != 0.0 || self.bottom != 0.0 || self.left != 0.0
}

// The edges as `[top, right, bottom, left]`, promoted to `f64`.
@(private, require_results)
padding_to_array :: proc(self: Padding) -> [4]f64 {
	return {f64(self.top), f64(self.right), f64(self.bottom), f64(self.left)}
}

// The sides in CSS order, as doubles. Returns memory from `allocator`; free it
// with `feature_value_destroy`.
@(require_results)
padding_serialize :: proc(self: Padding, allocator := context.allocator) -> Feature_Value {
	sides := padding_to_array(self)
	return slice.clone_to_dynamic([]Feature_Value{sides[0], sides[1], sides[2], sides[3]}, allocator)
}

// Scales each side.
padding_mul :: proc(self: Padding, scale: f32) -> Padding {
	return {top = self.top * scale, right = self.right * scale, bottom = self.bottom * scale, left = self.left * scale}
}
