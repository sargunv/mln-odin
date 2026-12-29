// Package i_float has the numbers under polygon algorithms on an integer grid:
// points, vectors and rectangles of `i32` coordinates, whose products are exact
// in `i64`, and `Float_Point_Adapter`, which maps `f64` coordinates onto the
// grid and back.
//
// It follows the i_float crate 5.0.0 (MIT). The `exp2`, `log2` and `scalbn` it
// makes scales with are those of the libm crate 0.2.16 (MIT), so a scale has the
// same bits on every platform.
package mln_third_party_i_float

import "core:fmt"
import "core:math"
import "core:strings"

import "mln:support"

// Maps a bounded floating-point coordinate space onto an integer grid.
//
// Input coordinates and rectangle bounds must be finite, with absolute values
// at most `2^500` (`F64_MAX_COORDINATE`). Bounds must satisfy `min <= max` on
// each axis. For anything else the constructors return the zero adapter, which
// maps every point to the origin, so an overlay built on it has no area and an
// empty result. Coordinates are never clamped. The coordinate limits do not
// apply to the stored scales.
//
// The adapter controls converted coordinate magnitude, but it cannot prove
// that every expression in a downstream integer algorithm is safe. For a
// conservative general-purpose budget covering point differences, dot and
// cross products, and squared lengths, use the conservative constructors
// such as `float_point_adapter_with_iter_conservative`. They use
// `FLOAT_POINT_ADAPTER_CONSERVATIVE_COORDINATE_BITS`, reserving an extra bit
// for coordinate rounding. Larger explicit budgets require a stronger
// downstream range analysis.
//
// A point's `[0]` is x, `[1]` is y.
Float_Point_Adapter :: struct {
	dir_scale: f64,
	inv_scale: f64,
	offset:    [2]f64,
	rect:      Float_Rect,
	int_rect:  Int_Rect,
}

@(private = "file")
FLOAT_POINT_ADAPTER_SCALE_SAFETY_BITS :: i32(3)

// Conservative coordinate-bit budget for point differences and their
// products.
//
// Converted coordinates have magnitude at most `2^(32 - 3)`, including both
// endpoints. This reserves one extra bit for rounding inside the strict
// arithmetic range `(-2^(32 - 2), 2^(32 - 2))` of `Int_Point`. This does not
// guarantee that arbitrary downstream arithmetic fits.
FLOAT_POINT_ADAPTER_CONSERVATIVE_COORDINATE_BITS :: I32_BITS - 3

// Creates an automatically scaled adapter with the conservative coordinate
// budget. See `FLOAT_POINT_ADAPTER_CONSERVATIVE_COORDINATE_BITS` for the range
// and rounding margin.
//
// Invalid bounds give the zero adapter.
float_point_adapter_make_conservative :: proc(rect: Float_Rect) -> Float_Point_Adapter {
	return float_point_adapter_with_coordinate_bits(rect, FLOAT_POINT_ADAPTER_CONSERVATIVE_COORDINATE_BITS)
}

// Creates an automatically scaled adapter from points with the conservative
// budget. Empty input uses a zero rectangle and scale one.
//
// Invalid coordinates give the zero adapter.
float_point_adapter_with_iter_conservative :: proc(iter: [][2]f64) -> Float_Point_Adapter {
	return float_point_adapter_with_iter_and_coordinate_bits(iter, FLOAT_POINT_ADAPTER_CONSERVATIVE_COORDINATE_BITS)
}

// Creates an adapter whose converted coordinates have magnitude at most
// `2^coordinate_bits` for every point inside `rect`.
//
// The selected scale is a power of two. `coordinate_bits` may not exceed
// the highest non-sign bit index in `i32`. This bounds converted coordinate
// magnitude but does not independently guarantee that every downstream
// product fits. `32 - 3` is a conservative budget for the general point and
// vector operations provided by this package. The scale is capped at the
// largest finite power of two in `f64`.
//
// Invalid rectangle bounds or `coordinate_bits > 32 - 2` give the zero adapter.
float_point_adapter_with_coordinate_bits :: proc(rect: Float_Rect, coordinate_bits: u32) -> Float_Point_Adapter {
	rect := rect
	if float_rect_validate(&rect) != .None {
		return {}
	}
	if coordinate_bits > I32_BITS - 2 {
		return {}
	}

	offset, radius := float_point_adapter_center_and_radius(&rect)
	dir_scale, inv_scale := float_point_adapter_automatic_scales(radius, coordinate_bits)
	return float_point_adapter_from_transform(rect, offset, dir_scale, inv_scale)
}

// Creates an adapter from input points with an explicit coordinate-bit
// budget. See `float_point_adapter_with_coordinate_bits` for the scale and
// range guarantees. An empty slice uses a zero rectangle and scale one.
//
// A coordinate past the limits, or `coordinate_bits > 32 - 2`, gives the zero
// adapter.
float_point_adapter_with_iter_and_coordinate_bits :: proc(
	iter: [][2]f64,
	coordinate_bits: u32,
) -> Float_Point_Adapter {
	maybe_rect, err := float_rect_with_iter(iter)
	if err != .None {
		return {}
	}
	return float_point_adapter_with_coordinate_bits(maybe_rect.? or_else {}, coordinate_bits)
}

// The rectangle's centre and the largest distance from it to a bound.
@(private = "file")
float_point_adapter_center_and_radius :: proc(rect: ^Float_Rect) -> (center: [2]f64, radius: f64) {
	x := (rect.min_x + rect.max_x) * 0.5
	y := (rect.min_y + rect.max_y) * 0.5
	// The rounded center can lie on a bound for adjacent floats. Measure
	// from it rather than halving the span, which can underestimate radius
	// or underflow to zero for a one-subnormal span.
	radius = support.max_num(
		support.max_num(support.max_num(x - rect.min_x, rect.max_x - x), y - rect.min_y),
		rect.max_y - y,
	)
	return {x, y}, radius
}

@(private = "file")
float_point_adapter_scale_exponent :: proc(radius: f64, coordinate_bits: Maybe(u32)) -> i32 {
	log2 := f64_to_i32(log2(radius))
	if bits, ok := coordinate_bits.?; ok {
		power := exp2(f64(log2))
		ceil_log2 := log2 + 1 if power < radius else log2
		return i32(bits) - ceil_log2
	}
	return i32(I32_BITS) - FLOAT_POINT_ADAPTER_SCALE_SAFETY_BITS - log2
}

// The power-of-two scale for `radius` and its reciprocal.
@(private = "file")
float_point_adapter_automatic_scales :: proc(
	radius: f64,
	coordinate_bits: Maybe(u32),
) -> (
	dir_scale: f64,
	inv_scale: f64,
) {
	if radius == 0 {
		return 1, 1
	}

	// Validated coordinate bounds keep the reciprocal finite, even with
	// a zero-bit budget. Only tiny bounds need the upper scale cap.
	max_exponent := F64_MAX_EXP - 1
	exponent := min(float_point_adapter_scale_exponent(radius, coordinate_bits), max_exponent)
	scale := exp2(f64(exponent))
	return scale, 1 / scale
}

@(private = "file")
float_point_adapter_from_transform :: proc(
	rect: Float_Rect,
	offset: [2]f64,
	dir_scale, inv_scale: f64,
) -> Float_Point_Adapter {
	rect := rect
	return {
		dir_scale = dir_scale,
		inv_scale = inv_scale,
		offset = offset,
		rect = rect,
		int_rect = float_point_adapter_grid_rect(&rect, offset, dir_scale),
	}
}

// The integer grid's bounds that enclose `rect` with this scale and origin.
@(private = "file")
float_point_adapter_grid_rect :: proc(rect: ^Float_Rect, offset: [2]f64, scale: f64) -> Int_Rect {
	// Enclose the source bounds in the existing grid without changing its
	// scale or origin. Use the same scalar arithmetic as float_to_int.
	min_x := (rect.min_x - offset[0]) * scale
	max_x := (rect.max_x - offset[0]) * scale
	min_y := (rect.min_y - offset[1]) * scale
	max_y := (rect.max_y - offset[1]) * scale
	return {
		min_x = f64_to_i32(math.floor(min_x)),
		max_x = f64_to_i32(math.ceil(max_x)),
		min_y = f64_to_i32(math.floor(min_y)),
		max_y = f64_to_i32(math.ceil(max_y)),
	}
}

// Converts a point from the enclosing integer grid back to floating point.
// Builds with assertions assert that the point is inside that grid's bounds.
float_point_adapter_int_to_float :: proc(self: ^Float_Point_Adapter, point: Int_Point) -> [2]f64 {
	fmt.assertf(
		int_rect_contains(self.int_rect, point),
		"Integer point [%d, %d] is outside the adapter grid",
		point.x,
		point.y,
	)
	return {f64(point.x) * self.inv_scale + self.offset[0], f64(point.y) * self.inv_scale + self.offset[1]}
}

// Converts a point inside the adapter's rectangle to the integer grid,
// rounding half away from zero. Builds with assertions assert that the point
// lies within the rectangle grown by 1% of its larger side.
float_point_adapter_float_to_int :: proc(self: ^Float_Point_Adapter, point: [2]f64) -> Int_Point {
	when !ODIN_DISABLE_ASSERT {
		radius := support.max_num(float_rect_height(&self.rect), float_rect_width(&self.rect)) * 0.01
		if !float_rect_contains_with_radius(&self.rect, point, radius) {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "You are trying to convert a point[")
			support.write_rust_display_f64(&b, point[0])
			strings.write_string(&b, ", ")
			support.write_rust_display_f64(&b, point[1])
			strings.write_string(&b, "] which is out of rect: ")
			float_rect_format(&b, &self.rect)
			assert(false, strings.to_string(b))
		}
	}

	sx := (point[0] - self.offset[0]) * self.dir_scale
	sy := (point[1] - self.offset[1]) * self.dir_scale

	return {f64_to_round_i32(sx), f64_to_round_i32(sy)}
}

// Converts a squared length (an area) to the grid's units, rounding the
// final value rather than a length that is then squared.
float_point_adapter_round_sqr_len_to_int :: proc(self: ^Float_Point_Adapter, value: f64) -> i64 {
	scale := self.dir_scale
	// Multiply the area first: scale * scale can overflow even when
	// the scaled area fits.
	return f64_to_round_i64((value * scale) * scale)
}
