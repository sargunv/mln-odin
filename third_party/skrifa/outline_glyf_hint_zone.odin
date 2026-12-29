package mln_third_party_skrifa

// Glyph zones.
//
// An index can be negative, as `value_stack_pop_usize` pops it, and is then out
// of bounds.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Reference to either the twilight or glyph zone.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructing_glyphs#zones>
//
// Programs start with `.Glyph`, which is not the zero value.
@(private)
Zone_Pointer :: enum u8 {
	Twilight = 0,
	Glyph    = 1,
}

@(private)
zone_pointer_is_twilight :: proc(self: Zone_Pointer) -> bool {
	return self == .Twilight
}

// The zone that a program calls `value`: 0 is the twilight zone and 1 the glyph
// zone.
@(private)
zone_pointer_try_from_i32 :: proc(value: i32) -> (pointer: Zone_Pointer, err: read_fonts.Hint_Error_Kind) {
	switch value {
	case 0:
		return .Twilight, nil
	case 1:
		return .Glyph, nil
	}
	return .Glyph, read_fonts.Hint_Error_Kind_Invalid_Zone_Index(value)
}

// Glyph zone for TrueType hinting.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructing_glyphs#zones>
@(private)
Zone :: struct {
	// Outline points prior to applying scale.
	unscaled: []font_types.Point(i32), // Borrowed: valid until the program ends.
	// Copy of the outline points after applying scale.
	original: []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the program ends.
	// Scaled outline points.
	points:   []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the program ends.
	flags:    []read_fonts.Point_Flags, // Borrowed: valid until the program ends.
	contours: []u16, // Borrowed: valid until the program ends.
}

// Borrowed: valid until the program ends.
@(private)
zone_point :: proc(
	self: ^Zone,
	index: int,
) -> (
	point: ^font_types.Point(font_types.F26_Dot6),
	err: read_fonts.Hint_Error_Kind,
) {
	if index < 0 || index >= len(self.points) {
		return nil, read_fonts.Hint_Error_Kind_Invalid_Point_Index(index)
	}
	return &self.points[index], nil
}

// Borrowed: valid until the program ends.
@(private)
zone_original :: proc(
	self: ^Zone,
	index: int,
) -> (
	point: ^font_types.Point(font_types.F26_Dot6),
	err: read_fonts.Hint_Error_Kind,
) {
	if index < 0 || index >= len(self.original) {
		return nil, read_fonts.Hint_Error_Kind_Invalid_Point_Index(index)
	}
	return &self.original[index], nil
}

@(private)
zone_unscaled :: proc(self: ^Zone, index: int) -> font_types.Point(i32) {
	// Unscaled points in the twilight zone are always (0, 0). This allows
	// us to avoid the allocation for that zone and back it with an empty
	// slice.
	if index < 0 || index >= len(self.unscaled) {
		return {}
	}
	return self.unscaled[index]
}

@(private)
zone_contour :: proc(self: ^Zone, index: int) -> (end_point: u16, err: read_fonts.Hint_Error_Kind) {
	if index < 0 || index >= len(self.contours) {
		return 0, read_fonts.Hint_Error_Kind_Invalid_Contour_Index(index)
	}
	return self.contours[index], nil
}

@(private)
zone_touch :: proc(self: ^Zone, index: int, axis: Coord_Axis) -> read_fonts.Hint_Error_Kind {
	if index < 0 || index >= len(self.flags) {
		return read_fonts.Hint_Error_Kind_Invalid_Point_Index(index)
	}
	self.flags[index] |= coord_axis_touched_marker(axis)
	return nil
}

@(private)
zone_untouch :: proc(self: ^Zone, index: int, axis: Coord_Axis) -> read_fonts.Hint_Error_Kind {
	if index < 0 || index >= len(self.flags) {
		return read_fonts.Hint_Error_Kind_Invalid_Point_Index(index)
	}
	self.flags[index] -= coord_axis_touched_marker(axis)
	return nil
}

@(private)
zone_is_touched :: proc(
	self: ^Zone,
	index: int,
	axis: Coord_Axis,
) -> (
	touched: bool,
	err: read_fonts.Hint_Error_Kind,
) {
	if index < 0 || index >= len(self.flags) {
		return false, read_fonts.Hint_Error_Kind_Invalid_Point_Index(index)
	}
	return self.flags[index] & coord_axis_touched_marker(axis) != {}, nil
}

@(private)
zone_flip_on_curve :: proc(self: ^Zone, index: int) -> read_fonts.Hint_Error_Kind {
	if index < 0 || index >= len(self.flags) {
		return read_fonts.Hint_Error_Kind_Invalid_Point_Index(index)
	}
	self.flags[index] ~= {.On_Curve}
	return nil
}

@(private)
zone_set_on_curve :: proc(self: ^Zone, start: int, end: int, on: bool) -> read_fonts.Hint_Error_Kind {
	if start < 0 || end < start || end > len(self.flags) {
		return read_fonts.Hint_Error_Kind_Invalid_Point_Range{start, end}
	}
	flags := self.flags[start:end]
	if on {
		for &flag in flags {
			flag |= {.On_Curve}
		}
	} else {
		for &flag in flags {
			flag -= {.On_Curve}
		}
	}
	return nil
}

// Interpolate untouched points.
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6391>
@(private)
zone_iup :: proc(self: ^Zone, axis: Coord_Axis) -> read_fonts.Hint_Error_Kind {
	point := 0
	for contour_end in self.contours {
		end_point := min(int(contour_end), max(len(self.points) - 1, 0))
		first_point := point
		for ; point <= end_point; point += 1 {
			if zone_is_touched(self, point, axis) or_return {
				break
			}
		}
		if point > end_point {
			continue
		}
		first_touched := point
		cur_touched := point
		for point += 1; point <= end_point; point += 1 {
			if zone_is_touched(self, point, axis) or_return {
				zone_iup_interpolate(self, axis, cur_touched + 1, point - 1, cur_touched, point) or_return
				cur_touched = point
			}
		}
		if cur_touched == first_touched {
			zone_iup_shift(self, axis, first_point, end_point, cur_touched) or_return
			continue
		}
		zone_iup_interpolate(self, axis, cur_touched + 1, end_point, cur_touched, first_touched) or_return
		if first_touched > 0 {
			zone_iup_interpolate(self, axis, first_point, first_touched - 1, cur_touched, first_touched) or_return
		}
	}
	return nil
}

// Shift the range of points p1..=p2 based on the delta given by the
// reference point p.
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6262>
@(private = "file")
zone_iup_shift :: proc(self: ^Zone, axis: Coord_Axis, p1: int, p2: int, p: int) -> read_fonts.Hint_Error_Kind {
	// The coordinate of `point` on `axis`, which is `.X` or `.Y`.
	coord :: #force_inline proc(point: ^font_types.Point($T), axis: Coord_Axis) -> ^T {
		return &point.x if axis == .X else &point.y
	}
	if p1 > p2 || p1 > p || p > p2 {
		return nil
	}
	point := (zone_point(self, p) or_return)^
	original := (zone_original(self, p) or_return)^
	delta := coord(&point, axis)^ - coord(&original, axis)^
	if delta == font_types.F26_DOT6_ZERO {
		return nil
	}
	if p2 >= len(self.points) {
		return read_fonts.Hint_Error_Kind_Invalid_Point_Range{p1, p2 + 1}
	}
	for &shifted, i in self.points[p1:p2 + 1] {
		if p1 + i != p {
			coord(&shifted, axis)^ += delta
		}
	}
	return nil
}

// Interpolate the range of points p1..=p2 based on the deltas
// given by the two reference points.
//
// Based on <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6284>
@(private = "file")
zone_iup_interpolate :: proc(
	self: ^Zone,
	axis: Coord_Axis,
	p1: int,
	p2: int,
	ref1: int,
	ref2: int,
) -> read_fonts.Hint_Error_Kind {
	// The coordinate of `point` on `axis`, which is `.X` or `.Y`.
	coord :: #force_inline proc(point: font_types.Point($T), axis: Coord_Axis) -> T {
		return point.x if axis == .X else point.y
	}
	ref1, ref2 := ref1, ref2
	if p1 > p2 {
		return nil
	}
	max_points := len(self.points)
	if ref1 >= max_points || ref2 >= max_points {
		return nil
	}
	orus1 := coord(zone_unscaled(self, ref1), axis)
	orus2 := coord(zone_unscaled(self, ref2), axis)
	if orus1 > orus2 {
		orus1, orus2 = orus2, orus1
		ref1, ref2 = ref2, ref1
	}
	org1 := coord((zone_original(self, ref1) or_return)^, axis)
	org2 := coord((zone_original(self, ref2) or_return)^, axis)
	cur1 := coord((zone_point(self, ref1) or_return)^, axis)
	cur2 := coord((zone_point(self, ref2) or_return)^, axis)
	delta1 := cur1 - org1
	delta2 := cur2 - org2
	if p2 >= len(self.original) || p2 >= len(self.unscaled) || p2 >= len(self.points) {
		return read_fonts.Hint_Error_Kind_Invalid_Point_Range{p1, p2 + 1}
	}
	uniform := cur1 == cur2 || orus1 == orus2
	scale := div(i32(cur2 - cur1), orus2 - orus1) if !uniform else 0
	for i in p1 ..= p2 {
		a := coord(self.original[i], axis)
		value: font_types.F26_Dot6
		if a <= org1 {
			value = a + delta1
		} else if a >= org2 {
			value = a + delta2
		} else if uniform {
			value = cur1
		} else {
			value = cur1 + font_types.F26_Dot6(mul(coord(self.unscaled[i], axis) - orus1, scale))
		}
		if axis == .X {
			self.points[i].x = value
		} else {
			self.points[i].y = value
		}
	}
	return nil
}

// A (zone pointer, point index) pair of `graphics_state_in_bounds`.
@(private)
Graphics_State_In_Bounds_Pair :: struct {
	zone:  Zone_Pointer,
	index: int,
}

// Takes an array of (zone pointer, point index) pairs and returns true if
// all accesses would be valid.
@(private)
graphics_state_in_bounds :: proc(self: ^Graphics_State, pairs: []Graphics_State_In_Bounds_Pair) -> bool {
	for pair in pairs {
		if pair.index < 0 || pair.index >= len(graphics_state_zone(self, pair.zone).points) {
			return false
		}
	}
	return true
}

// Borrowed: valid while `self` is.
@(private)
graphics_state_zone :: #force_inline proc(self: ^Graphics_State, pointer: Zone_Pointer) -> ^Zone {
	return &self.zones[pointer]
}

// Borrowed: valid while `self` is.
@(private)
graphics_state_zp0 :: #force_inline proc(self: ^Graphics_State) -> ^Zone {
	return graphics_state_zone(self, self.zp0)
}

// Borrowed: valid while `self` is.
@(private)
graphics_state_zp1 :: #force_inline proc(self: ^Graphics_State) -> ^Zone {
	return graphics_state_zone(self, self.zp1)
}

// Borrowed: valid while `self` is.
@(private)
graphics_state_zp2 :: #force_inline proc(self: ^Graphics_State) -> ^Zone {
	return graphics_state_zone(self, self.zp2)
}

// Moves the requested original point by the given distance.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L1743>
@(private)
graphics_state_move_original :: proc(
	self: ^Graphics_State,
	zone: Zone_Pointer,
	point_ix: int,
	distance: font_types.F26_Dot6,
) -> read_fonts.Hint_Error_Kind {
	point := zone_original(graphics_state_zone(self, zone), point_ix) or_return
	switch self.freedom_axis {
	case .X:
		point.x += distance
	case .Y:
		point.y += distance
	case .Both:
		fv := self.freedom_vector
		if fv.x != 0 {
			point.x += font_types.F26_Dot6(mul_div(i32(distance), fv.x, self.fdotp))
		}
		if fv.y != 0 {
			point.y += font_types.F26_Dot6(mul_div(i32(distance), fv.y, self.fdotp))
		}
	}
	return nil
}

// Moves the requested scaled point by the given distance.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L1771>
@(private)
graphics_state_move_point :: proc(
	self: ^Graphics_State,
	zone: Zone_Pointer,
	point_ix: int,
	distance: font_types.F26_Dot6,
) -> read_fonts.Hint_Error_Kind {
	// Note: we never adjust x in backward compatibility mode and we never
	// adjust y in backward compatibility mode after IUP has been done in
	// both directions.
	//
	// The primary motivation is to avoid horizontal adjustments in cases
	// where subpixel rendering provides better fidelity.
	//
	// For more detail, see <https://learn.microsoft.com/en-us/typography/cleartype/truetypecleartype>
	back_compat := self.backward_compatibility
	back_compat_and_did_iup := back_compat && self.did_iup_x && self.did_iup_y
	zone_data := graphics_state_zone(self, zone)
	point := zone_point(zone_data, point_ix) or_return
	switch self.freedom_axis {
	case .X:
		if !back_compat {
			point.x += distance
		}
		zone_touch(zone_data, point_ix, .X) or_return
	case .Y:
		if !back_compat_and_did_iup {
			point.y += distance
		}
		zone_touch(zone_data, point_ix, .Y) or_return
	case .Both:
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L1669>
		fv := self.freedom_vector
		// A move measured along a horizontal projection vector is
		// made even in backward compatibility mode. Comic Sans MS
		// depends on it.
		horizontal := self.proj_vector.y == 0
		if fv.x != 0 {
			if !back_compat || horizontal {
				point.x += font_types.F26_Dot6(mul_div(i32(distance), fv.x, self.fdotp))
			}
			zone_touch(zone_data, point_ix, .X) or_return
		}
		if fv.y != 0 {
			if !back_compat_and_did_iup || horizontal {
				point.y += font_types.F26_Dot6(mul_div(i32(distance), fv.y, self.fdotp))
			}
			zone_touch(zone_data, point_ix, .Y) or_return
		}
	}
	return nil
}

// Moves the requested scaled point in the zone referenced by zp2 by the
// given delta.
//
// This is a helper function for SHP, SHC, SHZ, and SHPIX instructions.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5170>
@(private)
graphics_state_move_zp2_point :: proc(
	self: ^Graphics_State,
	point_ix: int,
	dx: font_types.F26_Dot6,
	dy: font_types.F26_Dot6,
	do_touch: bool,
) -> read_fonts.Hint_Error_Kind {
	// See notes above in graphics_state_move_point about how this is used.
	back_compat := self.backward_compatibility
	back_compat_and_did_iup := back_compat && self.did_iup_x && self.did_iup_y
	fv := self.freedom_vector
	zone := graphics_state_zp2(self)
	if fv.x != 0 {
		if !back_compat {
			point := zone_point(zone, point_ix) or_return
			point.x += dx
		}
		if do_touch {
			zone_touch(zone, point_ix, .X) or_return
		}
	}
	if fv.y != 0 {
		if !back_compat_and_did_iup {
			point := zone_point(zone, point_ix) or_return
			point.y += dy
		}
		if do_touch {
			zone_touch(zone, point_ix, .Y) or_return
		}
	}
	return nil
}

// Computes the adjustment made to a point along the current freedom vector.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5126>
@(private)
graphics_state_point_displacement :: proc(
	self: ^Graphics_State,
	opcode: u8,
) -> (
	displacement: Point_Displacement,
	err: read_fonts.Hint_Error_Kind,
) {
	zone, point_ix := self.zp1, self.rp2
	if (opcode & 1) != 0 {
		zone, point_ix = self.zp0, self.rp1
	}
	zone_data := graphics_state_zone(self, zone)
	point := (zone_point(zone_data, point_ix) or_return)^
	original_point := (zone_original(zone_data, point_ix) or_return)^
	distance := graphics_state_project(self, point, original_point)
	fv := self.freedom_vector
	dx := font_types.F26_Dot6(mul_div(i32(distance), fv.x, self.fdotp))
	dy := font_types.F26_Dot6(mul_div(i32(distance), fv.y, self.fdotp))
	return {zone = zone, point_ix = point_ix, dx = dx, dy = dy}, nil
}

// How far, and in which zone, a reference point was moved.
@(private)
Point_Displacement :: struct {
	zone:     Zone_Pointer,
	point_ix: int,
	dx:       font_types.F26_Dot6,
	dy:       font_types.F26_Dot6,
}

@(private = "file")
coord_axis_touched_marker :: proc(self: Coord_Axis) -> read_fonts.Point_Flags {
	@(static, rodata)
	markers := [Coord_Axis]read_fonts.Point_Flags {
		.Both = read_fonts.POINT_FLAGS_TOUCHED,
		.X    = {.Touched_X},
		.Y    = {.Touched_Y},
	}
	return markers[self]
}
