package mln_third_party_skrifa

// Managing outlines.
//
// Implements 87 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#managing-outlines>

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Scales the control value cut-in for the horizontal axis of native
// ClearType.
//
// A ClearType pixel holds sixteen positions rather than one.
@(private = "file")
native_cleartype_cutin :: proc(cutin: font_types.F26_Dot6) -> font_types.F26_Dot6 {
	return font_types.F26_Dot6(i32(cutin) >> 4)
}

// Scales the minimum distance for the horizontal axis of native ClearType.
//
// The smallest stem ClearType draws is half a pixel.
@(private = "file")
native_cleartype_min_distance :: proc(min_distance: font_types.F26_Dot6) -> font_types.F26_Dot6 {
	return font_types.F26_Dot6(i32(min_distance) >> 1)
}

// Flip point.
//
// FLIPPT[] (0x80)
//
// Pops: p: point number (uint32)
//
// Uses the loop counter.
//
// Flips points that are off the curve so that they are on the curve and
// points that are on the curve so that they are off the curve. The point
// is not marked as touched. The result of a FLIPPT instruction is that
// the contour describing part of a glyph outline is redefined.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#flip-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5002>
@(private)
engine_op_flippt :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	count := int(self.graphics.loop_counter)
	self.graphics.loop_counter = 1
	// In backward compatibility mode, don't flip points after IUP has
	// been done.
	if self.graphics.backward_compatibility && self.graphics.did_iup_x && self.graphics.did_iup_y {
		for _ in 0 ..< count {
			_ = value_stack_pop(&self.value_stack) or_return
		}
		return nil
	}
	zone := graphics_state_zone(&self.graphics, .Glyph)
	for _ in 0 ..< count {
		p := value_stack_pop_usize(&self.value_stack) or_return
		zone_flip_on_curve(zone, p) or_return
	}
	return nil
}

// Flip range on.
//
// FLIPRGON[] (0x81)
//
// Pops: highpoint: highest point number in range of points to be flipped (uint32)
//       lowpoint: lowest point number in range of points to be flipped (uint32)
//
// Flips a range of points beginning with lowpoint and ending with highpoint so that
// any off the curve points become on the curve points. The points are not marked as
// touched.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#flip-range-on>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5056>
@(private)
engine_op_fliprgon :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return engine_set_on_curve_for_range(self, true)
}

// Flip range off.
//
// FLIPRGOFF[] (0x82)
//
// Pops: highpoint: highest point number in range of points to be flipped (uint32)
//       lowpoint: lowest point number in range of points to be flipped (uint32)
//
// Flips a range of points beginning with lowpoint and ending with
// highpoint so that any on the curve points become off the curve points.
// The points are not marked as touched.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#flip-range-off>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5094>
@(private)
engine_op_fliprgoff :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return engine_set_on_curve_for_range(self, false)
}

// Shift point by the last point.
//
// SHP[a] (0x32 - 0x33)
//
// a: 0: uses rp2 in the zone pointed to by zp1
//    1: uses rp1 in the zone pointed to by zp0
//
// Pops: p: point to be shifted
//
// Uses the loop counter.
//
// Shift point p by the same amount that the reference point has been
// shifted. Point p is shifted along the freedom_vector so that the
// distance between the new position of point p and the current position
// of point p is the same as the distance between the current position
// of the reference point and the original position of the reference point.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#shift-point-by-the-last-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5211>
@(private)
engine_op_shp :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	displacement := graphics_state_point_displacement(gs, opcode) or_return
	count := gs.loop_counter
	gs.loop_counter = 1
	for _ in 0 ..< count {
		p := value_stack_pop_usize(&self.value_stack) or_return
		graphics_state_move_zp2_point(gs, p, displacement.dx, displacement.dy, true) or_return
	}
	return nil
}

// Shift contour by the last point.
//
// SHC[a] (0x34 - 0x35)
//
// a: 0: uses rp2 in the zone pointed to by zp1
//    1: uses rp1 in the zone pointed to by zp0
//
// Pops: c: contour to be shifted
//
// Shifts every point on contour c by the same amount that the reference
// point has been shifted. Each point is shifted along the freedom_vector
// so that the distance between the new position of the point and the old
// position of that point is the same as the distance between the current
// position of the reference point and the original position of the
// reference point. The distance is measured along the projection_vector.
// If the reference point is one of the points defining the contour, the
// reference point is not moved by this instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#shift-contour-by-the-last-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5266>
@(private)
engine_op_shc :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	contour_ix := value_stack_pop_usize(&self.value_stack) or_return
	// Compared unsigned: a negative index is past the end.
	if !gs.is_pedantic && uint(contour_ix) >= uint(len(graphics_state_zp2(gs).contours)) {
		return nil
	}
	point_disp := graphics_state_point_displacement(gs, opcode) or_return
	start := 0
	if contour_ix != 0 {
		previous_end := zone_contour(graphics_state_zp2(gs), contour_ix - 1) or_return
		start = int(previous_end) + 1
	}
	end: int
	if zone_pointer_is_twilight(gs.zp2) {
		end = len(graphics_state_zp2(gs).points)
	} else {
		last := zone_contour(graphics_state_zp2(gs), contour_ix) or_return
		end = int(last) + 1
	}
	for i in start ..< end {
		if point_disp.zone != gs.zp2 || point_disp.point_ix != i {
			graphics_state_move_zp2_point(gs, i, point_disp.dx, point_disp.dy, true) or_return
		}
	}
	return nil
}

// Shift zone by the last point.
//
// SHZ[a] (0x36 - 0x37)
//
// a: 0: uses rp2 in the zone pointed to by zp1
//    1: uses rp1 in the zone pointed to by zp0
//
// Pops: e: zone to be shifted
//
// Shift the points in the specified zone (Z1 or Z0) by the same amount
// that the reference point has been shifted. The points in the zone are
// shifted along the freedom_vector so that the distance between the new
// position of the shifted points and their old position is the same as
// the distance between the current position of the reference point and
// the original position of the reference point.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#shift-zone-by-the-last-pt>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5318>
@(private)
engine_op_shz :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	e := value_stack_pop(&self.value_stack) or_return
	_ = zone_pointer_try_from_i32(e) or_return
	gs := &self.graphics
	point_disp := graphics_state_point_displacement(gs, opcode) or_return
	end := 0
	if zone_pointer_is_twilight(gs.zp2) {
		end = len(graphics_state_zp2(gs).points)
	} else if contours := graphics_state_zp2(gs).contours; len(contours) != 0 {
		end = int(contours[len(contours) - 1]) + 1
	}
	for i in 0 ..< end {
		if point_disp.zone != gs.zp2 || i != point_disp.point_ix {
			graphics_state_move_zp2_point(gs, i, point_disp.dx, point_disp.dy, false) or_return
		}
	}
	return nil
}

// Shift point by a pixel amount.
//
// SHPIX (0x38)
//
// Pops: amount: magnitude of the shift (F26Dot6)
//       p1, p2,.. pn: points to be shifted
//
// Uses the loop counter.
//
// Shifts the points specified by the amount stated. When the loop
// variable is used, the amount to be shifted is put onto the stack
// only once. That is, if loop = 3, then the contents of the top of
// the stack should be point p1, point p2, point p3, amount. The value
// amount is expressed in sixty-fourths of a pixel.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#shift-point-by-a-pixel-amount>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5366>
@(private)
engine_op_shpix :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	in_twilight :=
		zone_pointer_is_twilight(gs.zp0) || zone_pointer_is_twilight(gs.zp1) || zone_pointer_is_twilight(gs.zp2)
	amount := value_stack_pop(&self.value_stack) or_return
	dx := font_types.F26_Dot6(mul14(amount, gs.freedom_vector.x))
	dy := font_types.F26_Dot6(mul14(amount, gs.freedom_vector.y))
	count := gs.loop_counter
	gs.loop_counter = 1
	did_iup := gs.did_iup_x && gs.did_iup_y
	for _ in 0 ..< count {
		p := value_stack_pop_usize(&self.value_stack) or_return
		if gs.backward_compatibility {
			moves := in_twilight
			if !moves && !did_iup {
				moves = gs.is_composite && gs.freedom_vector.y != 0
				if !moves {
					moves = zone_is_touched(graphics_state_zp2(gs), p, .Y) or_return
				}
			}
			if moves {
				graphics_state_move_zp2_point(gs, p, dx, dy, true) or_return
			}
		} else {
			graphics_state_move_zp2_point(gs, p, dx, dy, true) or_return
		}
	}
	return nil
}

// Move stack indirect relative point.
//
// MSIRP[a] (0x3A - 0x3B)
//
// a: 0: do not set rp0 to p
//    1: set rp0 to p
//
// Pops: d: distance (F26Dot6)
//       p: point number
//
// Makes the distance between a point p and rp0 equal to the value
// specified on the stack. The distance on the stack is in fractional
// pixels (F26Dot6). An MSIRP has the same effect as a MIRP instruction
// except that it takes its value from the stack rather than the Control
// Value Table. As a result, the cut_in does not affect the results of a
// MSIRP. Additionally, MSIRP is unaffected by the round_state.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#move-stack-indirect-relative-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5439>
@(private)
engine_op_msirp :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	distance := value_stack_pop_f26dot6(&self.value_stack) or_return
	point_ix := value_stack_pop_usize(&self.value_stack) or_return
	if !gs.is_pedantic && !graphics_state_in_bounds(gs, {{gs.zp1, point_ix}, {gs.zp0, gs.rp0}}) {
		return nil
	}
	if zone_pointer_is_twilight(gs.zp1) {
		// The original is read first, so that its error is the one reported
		// when neither point exists.
		original := (zone_original(graphics_state_zp0(gs), gs.rp0) or_return)^
		point := zone_point(graphics_state_zp1(gs), point_ix) or_return
		point^ = original
		graphics_state_move_original(gs, gs.zp1, point_ix, distance) or_return
		original = (zone_original(graphics_state_zp1(gs), point_ix) or_return)^
		point = zone_point(graphics_state_zp1(gs), point_ix) or_return
		point^ = original
	}
	p1 := (zone_point(graphics_state_zp1(gs), point_ix) or_return)^
	p2 := (zone_point(graphics_state_zp0(gs), gs.rp0) or_return)^
	d := graphics_state_project(gs, p1, p2)
	graphics_state_move_point(gs, gs.zp1, point_ix, distance - d) or_return
	gs.rp1 = gs.rp0
	gs.rp2 = point_ix
	if (opcode & 1) != 0 {
		gs.rp0 = point_ix
	}
	return nil
}

// Move direct absolute point.
//
// MDAP[a] (0x2E - 0x2F)
//
// a: 0: do not round the value
//    1: round the value
//
// Pops: p: point number
//
// Sets the reference points rp0 and rp1 equal to point p. If a=1, this
// instruction rounds point p to the grid point specified by the state
// variable round_state. If a=0, it simply marks the point as touched in
// the direction(s) specified by the current freedom_vector. This command
// is often used to set points in the twilight zone.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#move-direct-absolute-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5487>
@(private)
engine_op_mdap :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	native_cleartype_x := engine_native_cleartype_x(self)
	gs := &self.graphics
	p := value_stack_pop_usize(&self.value_stack) or_return
	if !gs.is_pedantic && !graphics_state_in_bounds(gs, {{gs.zp0, p}}) {
		gs.rp0 = p
		gs.rp1 = p
		return nil
	}
	distance := font_types.F26_DOT6_ZERO
	if (opcode & 1) != 0 && !native_cleartype_x {
		point := (zone_point(graphics_state_zp0(gs), p) or_return)^
		cur_dist := graphics_state_project(gs, point, {})
		distance = graphics_state_round(gs, cur_dist) - cur_dist
	}
	graphics_state_move_point(gs, gs.zp0, p, distance) or_return
	gs.rp0 = p
	gs.rp1 = p
	return nil
}

// Move indirect absolute point.
//
// MIAP[a] (0x3E - 0x3F)
//
// a: 0: do not round the distance and don't use control value cutin
//    1: round the distance and use control value cutin
//
// Pops: n: CVT entry number
//       p: point number
//
// Moves point p to the absolute coordinate position specified by the nth
// Control Value Table entry. The coordinate is measured along the current
// projection_vector. If a=1, the position will be rounded as specified by
// round_state. If a=1, and if the device space difference between the CVT
// value and the original position is greater than the
// control_value_cut_in, then the original position will be rounded
// (instead of the CVT value.)
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#move-indirect-absolute-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5526>
@(private)
engine_op_miap :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	native_cleartype_x := engine_native_cleartype_x(self)
	gs := &self.graphics
	cvt_entry := value_stack_pop_usize(&self.value_stack) or_return
	point_ix := value_stack_pop_usize(&self.value_stack) or_return
	distance := cvt_get(&self.cvt, cvt_entry) or_return
	if zone_pointer_is_twilight(gs.zp0) {
		// Special behavior for twilight zone.
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5548>
		fv := gs.freedom_vector
		z := graphics_state_zp0(gs)
		original_point := zone_original(z, point_ix) or_return
		original_point.x = font_types.F26_Dot6(mul14(i32(distance), fv.x))
		original_point.y = font_types.F26_Dot6(mul14(i32(distance), fv.y))
		point := zone_point(z, point_ix) or_return
		point^ = original_point^
	}
	current := (zone_point(graphics_state_zp0(gs), point_ix) or_return)^
	original_distance := graphics_state_project(gs, current, {})
	if (opcode & 1) != 0 {
		cutin := gs.control_value_cutin
		if native_cleartype_x {
			cutin = native_cleartype_cutin(cutin)
		}
		delta := font_types.f26_dot6_abs(distance - original_distance)
		if delta > cutin {
			distance = original_distance
		}
		if !native_cleartype_x {
			distance = graphics_state_round(gs, distance)
		}
	}
	graphics_state_move_point(gs, gs.zp0, point_ix, distance - original_distance) or_return
	gs.rp0 = point_ix
	gs.rp1 = point_ix
	return nil
}

// Move direct relative point.
//
// MDRP[abcde] (0xC0 - 0xDF)
//
// a: 0: do not set rp0 to point p after move
//    1: do set rp0 to point p after move
// b: 0: do not keep distance greater than or equal to minimum_distance
//    1: keep distance greater than or equal to minimum_distance
// c: 0: do not round distance
//    1: round the distance
// de: distance type for engine characteristic compensation
//
// Pops: p: point number
//
// MDRP moves point p along the freedom_vector so that the distance from
// its new position to the current position of rp0 is the same as the
// distance between the two points in the original uninstructed outline,
// and then adjusts it to be consistent with the Boolean settings. Note
// that it is only the original positions of rp0 and point p and the
// current position of rp0 that determine the new position of point p
// along the freedom_vector.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#move-direct-relative-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5610>
@(private)
engine_op_mdrp :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	native_cleartype_x := engine_native_cleartype_x(self)
	gs := &self.graphics
	p := value_stack_pop_usize(&self.value_stack) or_return
	if !gs.is_pedantic && !graphics_state_in_bounds(gs, {{gs.zp1, p}, {gs.zp0, gs.rp0}}) {
		gs.rp1 = gs.rp0
		gs.rp2 = p
		if (opcode & 16) != 0 {
			gs.rp0 = p
		}
		return nil
	}
	original_distance: font_types.F26_Dot6
	if zone_pointer_is_twilight(gs.zp0) || zone_pointer_is_twilight(gs.zp1) {
		v1 := (zone_original(graphics_state_zp1(gs), p) or_return)^
		v2 := (zone_original(graphics_state_zp0(gs), gs.rp0) or_return)^
		original_distance = graphics_state_dual_project(gs, v1, v2)
	} else {
		v1 := zone_unscaled(graphics_state_zp1(gs), p)
		v2 := zone_unscaled(graphics_state_zp0(gs), gs.rp0)
		dist := graphics_state_dual_project_unscaled(gs, v1, v2)
		original_distance = font_types.F26_Dot6(mul(dist, graphics_state_unscaled_to_pixels(gs)))
	}
	cutin := gs.single_width_cutin
	value := gs.single_width
	if cutin > font_types.F26_DOT6_ZERO && original_distance < value + cutin && original_distance > value - cutin {
		original_distance = value if original_distance >= font_types.F26_DOT6_ZERO else -value
	}
	// round flag
	distance := original_distance
	if (opcode & 4) != 0 && !native_cleartype_x {
		distance = graphics_state_round(gs, original_distance)
	}
	// minimum distance flag
	if (opcode & 8) != 0 {
		min_distance := gs.min_distance
		if native_cleartype_x {
			min_distance = native_cleartype_min_distance(min_distance)
		}
		if original_distance >= font_types.F26_DOT6_ZERO {
			distance = max(distance, min_distance)
		} else {
			distance = min(distance, -min_distance)
		}
	}
	p1 := (zone_point(graphics_state_zp1(gs), p) or_return)^
	p2 := (zone_point(graphics_state_zp0(gs), gs.rp0) or_return)^
	original_distance = graphics_state_project(gs, p1, p2)
	graphics_state_move_point(gs, gs.zp1, p, distance - original_distance) or_return
	gs.rp1 = gs.rp0
	gs.rp2 = p
	if (opcode & 16) != 0 {
		gs.rp0 = p
	}
	return nil
}

// Move indirect relative point.
//
// MIRP[abcde] (0xE0 - 0xFF)
//
// a: 0: do not set rp0 to point p after move
//    1: do set rp0 to point p after move
// b: 0: do not keep distance greater than or equal to minimum_distance
//    1: keep distance greater than or equal to minimum_distance
// c: 0: do not round distance and do not look at control_value_cutin
//    1: round the distance and look at control_value_cutin
// de: distance type for engine characteristic compensation
//
// Pops: n: CVT entry number
//       p: point number
//
// A MIRP instruction makes it possible to preserve the distance between
// two points subject to a number of qualifications. Depending upon the
// setting of Boolean flag b, the distance can be kept greater than or
// equal to the value established by the minimum_distance state variable.
// Similarly, the instruction can be set to round the distance according
// to the round_state graphics state variable. The value of the minimum
// distance variable is the smallest possible value the distance between
// two points can be rounded to. Additionally, if the c Boolean is set,
// the MIRP instruction acts subject to the control_value_cut_in. If the
// difference between the actual measurement and the value in the CVT is
// sufficiently small (less than the cut_in_value), the CVT value will be
// used and not the actual value. If the device space difference between
// this distance from the CVT and the single_width_value is smaller than
// the single_width_cut_in, then use the single_width_value rather than
// the outline or Control Value Table distance.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#move-indirect-relative-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5731>
@(private)
engine_op_mirp :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	native_cleartype_x := engine_native_cleartype_x(self)
	gs := &self.graphics
	entry := value_stack_pop(&self.value_stack) or_return
	n := int(entry + 1)
	p := value_stack_pop_usize(&self.value_stack) or_return
	// `n` is compared unsigned: a negative one is past the end.
	if !gs.is_pedantic &&
	   (!graphics_state_in_bounds(gs, {{gs.zp1, p}, {gs.zp0, gs.rp0}}) || uint(n) > uint(cvt_len(&self.cvt))) {
		gs.rp1 = gs.rp0
		if (opcode & 16) != 0 {
			gs.rp0 = p
		}
		gs.rp2 = p
		return nil
	}
	cvt_distance := font_types.F26_DOT6_ZERO
	if n != 0 {
		cvt_distance = cvt_get(&self.cvt, n - 1) or_return
	}
	// single width test
	cutin := gs.single_width_cutin
	value := gs.single_width
	delta := font_types.f26_dot6_abs(cvt_distance - value)
	if delta < cutin {
		cvt_distance = value if cvt_distance >= font_types.F26_DOT6_ZERO else -value
	}
	if zone_pointer_is_twilight(gs.zp1) {
		fv := gs.freedom_vector
		d := i32(cvt_distance)
		p2 := (zone_original(graphics_state_zp0(gs), gs.rp0) or_return)^
		p1 := zone_original(graphics_state_zp1(gs), p) or_return
		p1.x = p2.x + font_types.F26_Dot6(mul14(d, fv.x))
		p1.y = p2.y + font_types.F26_Dot6(mul14(d, fv.y))
		point := zone_point(graphics_state_zp1(gs), p) or_return
		point^ = p1^
	}
	original1 := (zone_original(graphics_state_zp1(gs), p) or_return)^
	original2 := (zone_original(graphics_state_zp0(gs), gs.rp0) or_return)^
	original_distance := graphics_state_dual_project(gs, original1, original2)
	current1 := (zone_point(graphics_state_zp1(gs), p) or_return)^
	current2 := (zone_point(graphics_state_zp0(gs), gs.rp0) or_return)^
	current_distance := graphics_state_project(gs, current1, current2)
	// auto flip test
	if gs.auto_flip && (i32(original_distance) ~ i32(cvt_distance)) < 0 {
		cvt_distance = -cvt_distance
	}
	// control value cutin and round
	distance := cvt_distance
	if (opcode & 4) != 0 {
		if gs.zp0 == gs.zp1 {
			control_value_cutin := gs.control_value_cutin
			if native_cleartype_x {
				control_value_cutin = native_cleartype_cutin(control_value_cutin)
			}
			delta = font_types.f26_dot6_abs(cvt_distance - original_distance)
			if delta > control_value_cutin {
				distance = original_distance
			}
		}
		if !native_cleartype_x {
			distance = graphics_state_round(gs, distance)
		}
	}
	// minimum distance test
	if (opcode & 8) != 0 {
		min_distance := gs.min_distance
		if native_cleartype_x {
			min_distance = native_cleartype_min_distance(min_distance)
		}
		if original_distance >= font_types.F26_DOT6_ZERO {
			distance = max(distance, min_distance)
		} else {
			distance = min(distance, -min_distance)
		}
	}
	graphics_state_move_point(gs, gs.zp1, p, distance - current_distance) or_return
	gs.rp1 = gs.rp0
	if (opcode & 16) != 0 {
		gs.rp0 = p
	}
	gs.rp2 = p
	return nil
}

// Align relative point.
//
// ALIGNRP[] (0x3C)
//
// Pops: p: point number (uint32)
//
// Uses the loop counter.
//
// Reduces the distance between rp0 and point p to zero. Since distance
// is measured along the projection_vector and movement is along the
// freedom_vector, the effect of the instruction is to align points.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#align-relative-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5882>
@(private)
engine_op_alignrp :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	count := gs.loop_counter
	gs.loop_counter = 1
	for _ in 0 ..< count {
		p := value_stack_pop_usize(&self.value_stack) or_return
		p1 := (zone_point(graphics_state_zp1(gs), p) or_return)^
		p2 := (zone_point(graphics_state_zp0(gs), gs.rp0) or_return)^
		distance := graphics_state_project(gs, p1, p2)
		graphics_state_move_point(gs, gs.zp1, p, -distance) or_return
	}
	return nil
}

// Move point to intersection of two lines.
//
// ISECT[] (0x0F)
//
// Pops: b1: end point of line 2
//       b0: start point of line 2
//       a1: end point of line 1
//       a0: start point of line 1
//       p: point to move.
//
// Puts point p at the intersection of the lines A and B. The points a0
// and a1 define line A. Similarly, b0 and b1 define line B. ISECT
// ignores the freedom_vector in moving point p.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#moves-point-p-to-the-intersection-of-two-lines>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5934>
@(private)
engine_op_isect :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	b1 := value_stack_pop_usize(&self.value_stack) or_return
	b0 := value_stack_pop_usize(&self.value_stack) or_return
	a1 := value_stack_pop_usize(&self.value_stack) or_return
	a0 := value_stack_pop_usize(&self.value_stack) or_return
	point_ix := value_stack_pop_usize(&self.value_stack) or_return
	// Lots of funky fixed point math so just map these to i32.
	// To shreds you say!
	z := graphics_state_zp1(gs)
	line_a0 := (zone_point(z, a0) or_return)^
	line_a1 := (zone_point(z, a1) or_return)^
	pa0 := font_types.point_map(line_a0, font_types.f26_dot6_to_bits)
	pa1 := font_types.point_map(line_a1, font_types.f26_dot6_to_bits)
	z = graphics_state_zp0(gs)
	line_b0 := (zone_point(z, b0) or_return)^
	line_b1 := (zone_point(z, b1) or_return)^
	pb0 := font_types.point_map(line_b0, font_types.f26_dot6_to_bits)
	pb1 := font_types.point_map(line_b1, font_types.f26_dot6_to_bits)
	dbx := pb1.x - pb0.x
	dby := pb1.y - pb0.y
	dax := pa1.x - pa0.x
	day := pa1.y - pa0.y
	dx := pb0.x - pa0.x
	dy := pb0.y - pa0.y
	discriminant := mul_div(dax, -dby, 0x40) + mul_div(day, dbx, 0x40)
	dotproduct := mul_div(dax, dbx, 0x40) + mul_div(day, dby, 0x40)
	// Useful context from FreeType:
	//
	// "The discriminant above is actually a cross product of vectors
	// da and db. Together with the dot product, they can be used as
	// surrogates for sine and cosine of the angle between the vectors.
	// Indeed,
	//       dotproduct   = |da||db|cos(angle)
	//       discriminant = |da||db|sin(angle)
	// We use these equations to reject grazing intersections by
	// thresholding abs(tan(angle)) at 1/19, corresponding to 3 degrees."
	//
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L5986>
	if abs(discriminant) * 19 > abs(dotproduct) {
		v := mul_div(dx, -dby, 0x40) + mul_div(dy, dbx, 0x40)
		x := mul_div(v, dax, discriminant)
		y := mul_div(v, day, discriminant)
		point := zone_point(graphics_state_zp2(gs), point_ix) or_return
		point.x = font_types.F26_Dot6(pa0.x + x)
		point.y = font_types.F26_Dot6(pa0.y + y)
	} else {
		point := zone_point(graphics_state_zp2(gs), point_ix) or_return
		point.x = font_types.F26_Dot6((pa0.x + pa1.x + pb0.x + pb1.x) / 4)
		point.y = font_types.F26_Dot6((pa0.y + pa1.y + pb0.y + pb1.y) / 4)
	}
	return zone_touch(graphics_state_zp2(gs), point_ix, .Both)
}

// Align points.
//
// ALIGNPTS[] (0x27)
//
// Pops: p1: point number
//       p2: point number
//
// Makes the distance between point 1 and point 2 zero by moving both
// along the freedom_vector to the average of both their projections
// along the projection_vector.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#align-points>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6030>
@(private)
engine_op_alignpts :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	p2 := value_stack_pop_usize(&self.value_stack) or_return
	p1 := value_stack_pop_usize(&self.value_stack) or_return
	gs := &self.graphics
	point2 := (zone_point(graphics_state_zp0(gs), p2) or_return)^
	point1 := (zone_point(graphics_state_zp1(gs), p1) or_return)^
	distance := font_types.F26_Dot6(i32(graphics_state_project(gs, point2, point1)) / 2)
	graphics_state_move_point(gs, gs.zp1, p1, distance) or_return
	return graphics_state_move_point(gs, gs.zp0, p2, -distance)
}

// Interpolate point by last relative stretch.
//
// IP[] (0x39)
//
// Pops: p: point number
//
// Uses the loop counter.
//
// Moves point p so that its relationship to rp1 and rp2 is the same as it
// was in the original uninstructed outline. Measurements are made along
// the projection_vector, and movement to satisfy the interpolation
// relationship is constrained to be along the freedom_vector. This
// instruction is not valid if rp1 and rp2 have the same position on the
// projection_vector.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#interpolate-point-by-the-last-relative-stretch>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6065>
@(private)
engine_op_ip :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	count := gs.loop_counter
	gs.loop_counter = 1
	if !gs.is_pedantic && !graphics_state_in_bounds(gs, {{gs.zp0, gs.rp1}, {gs.zp1, gs.rp2}}) {
		return nil
	}
	in_twilight :=
		zone_pointer_is_twilight(gs.zp0) || zone_pointer_is_twilight(gs.zp1) || zone_pointer_is_twilight(gs.zp2)
	orus_base: font_types.Point(font_types.F26_Dot6)
	if in_twilight {
		orus_base = (zone_original(graphics_state_zp0(gs), gs.rp1) or_return)^
	} else {
		orus_base = font_types.point_map(zone_unscaled(graphics_state_zp0(gs), gs.rp1), font_types.f26_dot6_from_bits)
	}
	cur_base := (zone_point(graphics_state_zp0(gs), gs.rp1) or_return)^
	orus_end: font_types.Point(font_types.F26_Dot6)
	if in_twilight {
		orus_end = (zone_original(graphics_state_zp1(gs), gs.rp2) or_return)^
	} else {
		orus_end = font_types.point_map(zone_unscaled(graphics_state_zp1(gs), gs.rp2), font_types.f26_dot6_from_bits)
	}
	old_range := graphics_state_dual_project(gs, orus_end, orus_base)
	cur_end := (zone_point(graphics_state_zp1(gs), gs.rp2) or_return)^
	cur_range := graphics_state_project(gs, cur_end, cur_base)
	for _ in 0 ..< count {
		point := value_stack_pop_usize(&self.value_stack) or_return
		if !gs.is_pedantic && !graphics_state_in_bounds(gs, {{gs.zp2, point}}) {
			continue
		}
		original: font_types.Point(font_types.F26_Dot6)
		if in_twilight {
			original = (zone_original(graphics_state_zp2(gs), point) or_return)^
		} else {
			original = font_types.point_map(
				zone_unscaled(graphics_state_zp2(gs), point),
				font_types.f26_dot6_from_bits,
			)
		}
		original_distance := graphics_state_dual_project(gs, original, orus_base)
		current := (zone_point(graphics_state_zp2(gs), point) or_return)^
		cur_distance := graphics_state_project(gs, current, cur_base)
		new_distance := font_types.F26_DOT6_ZERO
		if original_distance != font_types.F26_DOT6_ZERO {
			if old_range != font_types.F26_DOT6_ZERO {
				new_distance = font_types.F26_Dot6(mul_div(i32(original_distance), i32(cur_range), i32(old_range)))
			} else {
				new_distance = original_distance
			}
		}
		graphics_state_move_point(gs, gs.zp2, point, new_distance - cur_distance) or_return
	}
	return nil
}

// Interpolate untouched points through the outline.
//
// IUP[a] (0x30 - 0x31)
//
// a: 0: interpolate in the y-direction
//    1: interpolate in the x-direction
//
// Considers a glyph contour by contour, moving any untouched points in
// each contour that are between a pair of touched points. If the
// coordinates of an untouched point were originally between those of
// the touched pair, it is linearly interpolated between the new
// coordinates, otherwise the untouched point is shifted by the amount
// the nearest touched point is shifted.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#interpolate-untouched-points-through-the-outline>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6391>
@(private)
engine_op_iup :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	axis := Coord_Axis.X if (opcode & 1) != 0 else Coord_Axis.Y
	// In backward compatibility mode, allow IUP until it has been done on
	// both axes.
	if gs.backward_compatibility {
		if gs.did_iup_x && gs.did_iup_y {
			return nil
		}
		if axis == .X {
			gs.did_iup_x = true
		} else {
			gs.did_iup_y = true
		}
	}
	return zone_iup(graphics_state_zone(gs, .Glyph), axis)
}

// Untouch point.
//
// UTP[] (0x29)
//
// Pops: p: point number (uint32)
//
// Marks point p as untouched. A point may be touched in the x direction,
// the y direction, both, or neither. This instruction uses the current
// freedom_vector to determine whether to untouch the point in the
// x-direction, the y direction, or both. Points that are marked as
// untouched will be moved by an IUP (interpolate untouched points)
// instruction. Using UTP you can ensure that a point will be affected
// by IUP even if it was previously touched.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#untouch-point>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6222>
@(private)
engine_op_utp :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	p := value_stack_pop_usize(&self.value_stack) or_return
	zone := graphics_state_zp0(&self.graphics)
	has_x, has_y := self.graphics.freedom_vector.x != 0, self.graphics.freedom_vector.y != 0
	switch {
	case has_x && has_y:
		return zone_untouch(zone, p, .Both)
	case has_x:
		return zone_untouch(zone, p, .X)
	case has_y:
		return zone_untouch(zone, p, .Y)
	}
	return nil
}

// Helper for FLIPRGON and FLIPRGOFF.
@(private)
engine_set_on_curve_for_range :: proc(self: ^Engine, on: bool) -> read_fonts.Hint_Error_Kind {
	high_point := value_stack_pop_usize(&self.value_stack) or_return
	low_point := value_stack_pop_usize(&self.value_stack) or_return
	// high_point is inclusive but zone_set_on_curve takes an exclusive
	// range
	if high_point == -1 {
		// Past the end like every negative index, but the one after it is not.
		return read_fonts.Hint_Error_Kind_Invalid_Point_Index(high_point)
	}
	high_point += 1
	// In backward compatibility mode, don't flip points after IUP has
	// been done.
	if self.graphics.backward_compatibility && self.graphics.did_iup_x && self.graphics.did_iup_y {
		return nil
	}
	return zone_set_on_curve(graphics_state_zone(&self.graphics, .Glyph), low_point, high_point, on)
}
