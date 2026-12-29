package mln_engine

import "core:slice"
import mln_style "mln:style"
import "mln:support"

// The screen geometry of a rendered feature query.

// The screen area that a rendered feature query covers, in logical pixels
// from the top left corner.
//
// A line owns its points: free it with `rendered_query_geometry_destroy`.
Rendered_Query_Geometry :: union #no_nil {
	// A point.
	Screen_Coordinate,
	Rendered_Query_Geometry_Box,
	// A line through its points.
	[dynamic]Screen_Coordinate, // Owned.
}

// The rectangle from its `min` corner to its `max` corner.
Rendered_Query_Geometry_Box :: struct {
	min: Screen_Coordinate,
	max: Screen_Coordinate,
}

// Returns memory from `allocator`; free it with
// `rendered_query_geometry_destroy`.
@(require_results)
rendered_query_geometry_clone :: proc(
	self: ^Rendered_Query_Geometry,
	allocator := context.allocator,
) -> Rendered_Query_Geometry {
	if points, ok := self.([dynamic]Screen_Coordinate); ok {
		return slice.clone_to_dynamic(points[:], allocator)
	}
	return self^
}

rendered_query_geometry_destroy :: proc(self: ^Rendered_Query_Geometry) {
	if points, ok := self.([dynamic]Screen_Coordinate); ok {
		delete(points)
	}
	self^ = {}
}

// Whether both are the same variant with equal points, compared as floats.
@(require_results)
rendered_query_geometry_equal :: proc(a, b: ^Rendered_Query_Geometry) -> bool {
	switch x in a {
	case Screen_Coordinate:
		y, ok := b.(Screen_Coordinate)
		return ok && x == y
	case Rendered_Query_Geometry_Box:
		y, ok := b.(Rendered_Query_Geometry_Box)
		return ok && x == y
	case [dynamic]Screen_Coordinate:
		y, ok := b.([dynamic]Screen_Coordinate)
		if !ok || len(x) != len(y) {
			return false
		}
		for i in 0 ..< len(x) {
			// Copies: `==` finds a value equal to itself, a NaN in it too.
			p, q := x[i], y[i]
			if p != q {
				return false
			}
		}
		return true
	}
	return false
}

// The geometry as it covers a target of `size`: a box loses its parts
// outside, and one wholly outside covers nothing (`ok` false). The renderer's
// tile geometry saturates a few tiles past a tile's bounds, so a box that
// reached far past the target would find nothing.
//
// Takes ownership of `self`, which `geometry` takes over.
@(require_results)
rendered_query_geometry_within :: proc(
	self: Rendered_Query_Geometry,
	size: mln_style.Size,
) -> (
	geometry: Rendered_Query_Geometry,
	ok: bool,
) {
	box, is_box := self.(Rendered_Query_Geometry_Box)
	if !is_box {
		return self, true
	}
	min_, max_ := box.min, box.max
	width, height := f64(size.width), f64(size.height)
	min_x, max_x := support.min_num(min_.x, max_.x), support.max_num(min_.x, max_.x)
	min_y, max_y := support.min_num(min_.y, max_.y), support.max_num(min_.y, max_.y)
	if min_x > width || min_y > height || max_x < 0 || max_y < 0 {
		return {}, false
	}
	return Rendered_Query_Geometry_Box {
			min = {support.max_num(min_x, 0), support.max_num(min_y, 0)},
			max = {support.min_num(max_x, width), support.min_num(max_y, height)},
		},
		true
}

// The geometry's points, or why the query can't use it. Returns memory from
// `allocator`; free it with `delete`. The error lives in temp memory.
rendered_query_geometry_points :: proc(
	self: ^Rendered_Query_Geometry,
	allocator := context.allocator,
) -> (
	points: [dynamic]Screen_Coordinate,
	err: mln_style.Error,
) {
	switch geometry in self {
	case Screen_Coordinate:
		points = slice.clone_to_dynamic([]Screen_Coordinate{geometry}, allocator)
	case Rendered_Query_Geometry_Box:
		min_, max_ := geometry.min, geometry.max
		corners := [5]Screen_Coordinate{min_, {max_.x, min_.y}, max_, {min_.x, max_.y}, min_}
		points = slice.clone_to_dynamic(corners[:], allocator)
	case [dynamic]Screen_Coordinate:
		if len(geometry) == 0 {
			return nil, mln_style.error_invalid_argument("a query line string needs points")
		}
		points = slice.clone_to_dynamic(geometry[:], allocator)
	}
	for point in points {
		if !support.is_finite(point) {
			delete(points)
			return nil, mln_style.error_invalid_argument("a query point must be finite")
		}
	}
	return points, nil
}
