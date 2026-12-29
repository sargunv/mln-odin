package mln_third_party_skrifa

// Point projection.

import font_types "mln:third_party/font_types"

// Updates cached state that is derived from projection vectors.
@(private)
graphics_state_update_projection_state :: proc(self: ^Graphics_State) {
	// 1.0 in 2.14 fixed point.
	ONE :: i32(0x4000)
	// Based on Compute_Funcs() at
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2482>.
	// FreeType uses function pointers to select between various "modes"
	// but we use the Coord_Axis type instead.
	if self.freedom_vector.x == ONE {
		self.fdotp = self.proj_vector.x
	} else if self.freedom_vector.y == ONE {
		self.fdotp = self.proj_vector.y
	} else {
		px := self.proj_vector.x
		py := self.proj_vector.y
		fx := self.freedom_vector.x
		fy := self.freedom_vector.y
		self.fdotp = (px * fx + py * fy) >> 14
	}
	self.proj_axis = .Both
	if self.proj_vector.x == ONE {
		self.proj_axis = .X
	} else if self.proj_vector.y == ONE {
		self.proj_axis = .Y
	}
	self.dual_proj_axis = .Both
	if self.dual_proj_vector.x == ONE {
		self.dual_proj_axis = .X
	} else if self.dual_proj_vector.y == ONE {
		self.dual_proj_axis = .Y
	}
	self.freedom_axis = .Both
	if self.fdotp == ONE {
		if self.freedom_vector.x == ONE {
			self.freedom_axis = .X
		} else if self.freedom_vector.y == ONE {
			self.freedom_axis = .Y
		}
	}
	// At small sizes, fdotp can become too small resulting in overflows
	// and spikes.
	if abs(self.fdotp) < 0x400 {
		self.fdotp = ONE
	}
}

// Computes the projection of vector given by (v1 - v2) along the
// current projection vector.
@(private)
graphics_state_project :: #force_inline proc(
	self: ^Graphics_State,
	v1: font_types.Point(font_types.F26_Dot6),
	v2: font_types.Point(font_types.F26_Dot6),
) -> font_types.F26_Dot6 {
	switch self.proj_axis {
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2431>
	case .X:
		return v1.x - v2.x
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2461>
	case .Y:
		return v1.y - v2.y
	case .Both:
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2373>
		dx := v1.x - v2.x
		dy := v1.y - v2.y
		return font_types.F26_Dot6(dot14(i32(dx), i32(dy), self.proj_vector.x, self.proj_vector.y))
	}
	return 0
}

// Computes the projection of vector given by (v1 - v2) along the
// current dual projection vector.
@(private)
graphics_state_dual_project :: #force_inline proc(
	self: ^Graphics_State,
	v1: font_types.Point(font_types.F26_Dot6),
	v2: font_types.Point(font_types.F26_Dot6),
) -> font_types.F26_Dot6 {
	switch self.dual_proj_axis {
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2431>
	case .X:
		return v1.x - v2.x
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2461>
	case .Y:
		return v1.y - v2.y
	case .Both:
		// https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2402
		dx := v1.x - v2.x
		dy := v1.y - v2.y
		return font_types.F26_Dot6(dot14(i32(dx), i32(dy), self.dual_proj_vector.x, self.dual_proj_vector.y))
	}
	return 0
}

// Computes the projection of vector given by (v1 - v2) along the
// current dual projection vector for unscaled points.
@(private)
graphics_state_dual_project_unscaled :: #force_inline proc(
	self: ^Graphics_State,
	v1: font_types.Point(i32),
	v2: font_types.Point(i32),
) -> i32 {
	switch self.dual_proj_axis {
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2431>
	case .X:
		return v1.x - v2.x
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2461>
	case .Y:
		return v1.y - v2.y
	case .Both:
		// https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2402
		dx := v1.x - v2.x
		dy := v1.y - v2.y
		return dot14(dx, dy, self.dual_proj_vector.x, self.dual_proj_vector.y)
	}
	return 0
}

// Dot product for vectors in 2.14 fixed point.
@(private = "file")
dot14 :: proc(ax: i32, ay: i32, bx: i32, by: i32) -> i32 {
	v := i64(ax) * i64(bx) + i64(ay) * i64(by)
	v += 0x2000 + (v >> 63)
	return i32(v >> 14)
}
