package mln_third_party_skrifa

// Reading and writing data.
//
// Implements 7 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#reading-and-writing-data>

import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Get coordinate project in to the projection vector.
//
// GC[a] (0x46 - 0x47)
//
// a: 0: use current position of point p
//    1: use the position of point p in the original outline
//
// Pops: p: point number
// Pushes: value: coordinate location (F26Dot6)
//
// Measures the coordinate value of point p on the current
// projection_vector and pushes the value onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#get-coordinate-projected-onto-the-projection_vector>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4512>
@(private)
engine_op_gc :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	p := value_stack_pop_usize(&self.value_stack) or_return
	gs := &self.graphics
	if !gs.is_pedantic && !graphics_state_in_bounds(gs, {{gs.zp2, p}}) {
		return value_stack_push(&self.value_stack, 0)
	}
	value: font_types.F26_Dot6
	if (opcode & 1) != 0 {
		value = graphics_state_dual_project(gs, (zone_original(graphics_state_zp2(gs), p) or_return)^, {})
	} else {
		value = graphics_state_project(gs, (zone_point(graphics_state_zp2(gs), p) or_return)^, {})
	}
	return value_stack_push(&self.value_stack, i32(value))
}

// Set coordinate from the stack using projection vector and freedom
// vector.
//
// SCFS[] (0x48)
//
// Pops: value: distance from origin to move point (F26Dot6)
//       p: point number
//
// Moves point p from its current position along the freedom_vector so
// that its component along the projection_vector becomes the value popped
// off the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#sets-coordinate-from-the-stack-using-projection_vector-and-freedom_vector>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4550>
@(private)
engine_op_scfs :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	value := value_stack_pop_f26dot6(&self.value_stack) or_return
	p := value_stack_pop_usize(&self.value_stack) or_return
	gs := &self.graphics
	projection := graphics_state_project(gs, (zone_point(graphics_state_zp2(gs), p) or_return)^, {})
	graphics_state_move_point(gs, gs.zp2, p, value - projection) or_return
	if zone_pointer_is_twilight(gs.zp2) {
		twilight := graphics_state_zone(gs, .Twilight)
		point := (zone_point(twilight, p) or_return)^
		original := zone_original(twilight, p) or_return
		original^ = point
	}
	return nil
}

// Measure distance.
//
// MD[a] (0x46 - 0x47)
//
// a: 0: measure distance in grid-fitted outline
//    1: measure distance in original outline
//
// Pops: p1: point number
//       p2: point number
// Pushes: distance (F26Dot6)
//
// Measures the distance between outline point p1 and outline point p2.
// The value returned is in pixels (F26Dot6) If distance is negative, it
// was measured against the projection vector. Reversing the order in
// which the points are listed will change the sign of the result.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#measure-distance>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4593>
@(private)
engine_op_md :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	p1 := value_stack_pop_usize(&self.value_stack) or_return
	p2 := value_stack_pop_usize(&self.value_stack) or_return
	gs := &self.graphics
	if !gs.is_pedantic && !graphics_state_in_bounds(gs, {{gs.zp0, p2}, {gs.zp1, p1}}) {
		return value_stack_push(&self.value_stack, 0)
	}
	distance: i32
	if (opcode & 1) != 0 {
		// measure in grid fitted outline
		v1 := (zone_point(graphics_state_zp0(gs), p2) or_return)^
		v2 := (zone_point(graphics_state_zp1(gs), p1) or_return)^
		distance = i32(graphics_state_project(gs, v1, v2))
	} else if zone_pointer_is_twilight(gs.zp0) || zone_pointer_is_twilight(gs.zp1) {
		// special case for twilight zone
		v1 := (zone_original(graphics_state_zp0(gs), p2) or_return)^
		v2 := (zone_original(graphics_state_zp1(gs), p1) or_return)^
		distance = i32(graphics_state_dual_project(gs, v1, v2))
	} else {
		// measure in original unscaled outline
		v1 := zone_unscaled(graphics_state_zp0(gs), p2)
		v2 := zone_unscaled(graphics_state_zp1(gs), p1)
		distance = mul(graphics_state_dual_project_unscaled(gs, v1, v2), graphics_state_unscaled_to_pixels(gs))
	}
	return value_stack_push(&self.value_stack, distance)
}

// Measure pixels per em.
//
// MPPEM[] (0x4B)
//
// Pushes: ppem: pixels per em (uint32)
//
// This instruction pushes the number of pixels per em onto the stack.
// Pixels per em is a function of the resolution of the rendering device
// and the current point size and the current transformation matrix.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#measure-pixels-per-em>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2609>
@(private)
engine_op_mppem :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_push(&self.value_stack, self.graphics.ppem)
}

// Measure point size.
//
// MPS[] (0x4C)
//
// Pushes: pointSize: the size in points of the current glyph (F26Dot6)
//
// Measure point size can be used to obtain a value which serves as the
// basis for choosing whether to branch to an alternative path through the
// instruction stream. It makes it possible to treat point sizes below or
// above a certain threshold differently.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#measure-point-size>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2623>
@(private)
engine_op_mps :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	// Note: FreeType computes this at
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttdriver.c#L392>
	// which is mul_div(ppem, 64 * 72, resolution) where resolution
	// is always 72 for our purposes (Skia), resulting in ppem * 64.
	return value_stack_push(&self.value_stack, support.saturating_mul(self.graphics.ppem, 64))
}
