package mln_third_party_i_float

import "core:strings"

import "mln:support"

Float_Rect_Error :: enum u8 {
	None,
	// A coordinate is non-finite or exceeds the supported absolute limit.
	Coordinates_Out_Of_Range,
	// A minimum bound is greater than its maximum.
	Invalid_Bounds,
}

float_rect_error_format :: proc(b: ^strings.Builder, err: Float_Rect_Error) {
	switch err {
	case .None:
	case .Coordinates_Out_Of_Range:
		strings.write_string(b, "A coordinate is non-finite or exceeds the supported absolute limit")
	case .Invalid_Bounds:
		strings.write_string(b, "A minimum bound is greater than its maximum")
	}
}

// Floating-point bounds. They must be finite, ordered (`min <= max`), and have
// absolute values at most `2^500` (`F64_MAX_COORDINATE`). Constructors and
// checked mutators validate them in every build. Field writes and
// `float_rect_unsafe_add_point` remain the caller's responsibility.
//
// A point's `[0]` is x, `[1]` is y.
Float_Rect :: struct {
	min_x: f64,
	max_x: f64,
	min_y: f64,
	max_y: f64,
}

// Whether the bounds are ordered, finite, and within the inclusive
// `F64_MAX_COORDINATE` limits on both axes.
float_rect_is_in_safe_range :: proc(self: ^Float_Rect) -> bool {
	return float_rect_validate(self) == .None
}

// Validates public bounds, including rectangles assembled through fields.
float_rect_validate :: proc(self: ^Float_Rect) -> Float_Rect_Error {
	if !(f64_is_in_safe_range(self.min_x) &&
		   f64_is_in_safe_range(self.max_x) &&
		   f64_is_in_safe_range(self.min_y) &&
		   f64_is_in_safe_range(self.max_y)) {
		return .Coordinates_Out_Of_Range
	}
	if self.min_x > self.max_x || self.min_y > self.max_y {
		return .Invalid_Bounds
	}
	return .None
}

float_rect_width :: proc(self: ^Float_Rect) -> f64 {
	return self.max_x - self.min_x
}

float_rect_height :: proc(self: ^Float_Rect) -> f64 {
	return self.max_y - self.min_y
}

// Creates bounds, rejecting out-of-range coordinates and reversed axes.
float_rect_make :: proc(min_x, max_x, min_y, max_y: f64) -> (rect: Float_Rect, err: Float_Rect_Error) {
	rect = Float_Rect {
		min_x = min_x,
		max_x = max_x,
		min_y = min_y,
		max_y = max_y,
	}
	float_rect_validate(&rect) or_return
	return
}

float_rect_with_point :: proc(point: [2]f64) -> (rect: Float_Rect, err: Float_Rect_Error) {
	return float_rect_make(point[0], point[0], point[1], point[1])
}

// Returns `nil` for empty input, or an error for any invalid point.
float_rect_with_iter :: proc(iter: [][2]f64) -> (rect: Maybe(Float_Rect), err: Float_Rect_Error) {
	if len(iter) == 0 {
		return nil, .None
	}
	first := float_rect_with_point(iter[0]) or_return

	for p in iter[1:] {
		if !(f64_is_in_safe_range(p[0]) && f64_is_in_safe_range(p[1])) {
			return nil, .Coordinates_Out_Of_Range
		}
		float_rect_unsafe_add_point(&first, p)
	}

	return first, .None
}

// Expands the bounds to include a valid point. On error, leaves `self`
// unchanged.
float_rect_add_point :: proc(self: ^Float_Rect, point: [2]f64) -> Float_Rect_Error {
	float_rect_validate(self) or_return
	if !(f64_is_in_safe_range(point[0]) && f64_is_in_safe_range(point[1])) {
		return .Coordinates_Out_Of_Range
	}
	float_rect_unsafe_add_point(self, point)
	return .None
}

// Expands valid bounds with a point known to satisfy the coordinate limits.
// Only builds with assertions check these preconditions; use
// `float_rect_add_point` for validation in every build.
float_rect_unsafe_add_point :: proc(self: ^Float_Rect, point: [2]f64) {
	assert(float_rect_is_in_safe_range(self), "FloatRect bounds out of range")
	assert(f64_is_in_safe_range(point[0]) && f64_is_in_safe_range(point[1]), "FloatPoint coordinates out of range")
	if self.min_x > point[0] {
		self.min_x = point[0]
	} else if self.max_x < point[0] {
		self.max_x = point[0]
	}

	if self.min_y > point[1] {
		self.min_y = point[1]
	} else if self.max_y < point[1] {
		self.max_y = point[1]
	}
}

float_rect_contains_with_radius :: proc(self: ^Float_Rect, point: [2]f64, radius: f64) -> bool {
	min_x := self.min_x - radius
	max_x := self.max_x + radius
	min_y := self.min_y - radius
	max_y := self.max_y + radius
	return min_x <= point[0] && point[0] <= max_x && min_y <= point[1] && point[1] <= max_y
}

// Writes `(min_x, min_y)-(max_x, max_y)`.
float_rect_format :: proc(b: ^strings.Builder, self: ^Float_Rect) {
	strings.write_string(b, "(")
	support.write_rust_display_f64(b, self.min_x)
	strings.write_string(b, ", ")
	support.write_rust_display_f64(b, self.min_y)
	strings.write_string(b, ")-(")
	support.write_rust_display_f64(b, self.max_x)
	strings.write_string(b, ", ")
	support.write_rust_display_f64(b, self.max_y)
	strings.write_string(b, ")")
}
