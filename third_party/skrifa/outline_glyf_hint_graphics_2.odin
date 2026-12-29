package mln_third_party_skrifa

// Graphics state for the TrueType interpreter.
//
// The part that persists between programs, `Retained_Graphics_State`, is in
// `outline_glyf_hint_graphics.odin`.

import font_types "mln:third_party/font_types"

// Describes the axis to which a measurement or point movement operation
// applies.
@(private)
Coord_Axis :: enum u8 {
	Both,
	X,
	Y,
}

// Context in which instructions are executed.
//
// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html>
//
// Its initial value is `graphics_state_default()`.
@(private)
Graphics_State :: struct {
	// Fields of the graphics state that persist between calls to the interpreter.
	using retained:         Retained_Graphics_State,
	// A unit vector whose direction establishes an axis along which
	// distances are measured.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#projection%20vector>
	proj_vector:            font_types.Point(i32),
	// Current axis for the projection vector.
	proj_axis:              Coord_Axis,
	// A second projection vector set to a line defined by the original
	// outline location of two points. The dual projection vector is used
	// when it is necessary to measure distances from the scaled outline
	// before any instructions were executed.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#dual%20projection%20vector>
	dual_proj_vector:       font_types.Point(i32),
	// Current axis for the dual projection vector.
	dual_proj_axis:         Coord_Axis,
	// A unit vector that establishes an axis along which points can move.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#freedom%20vector>
	freedom_vector:         font_types.Point(i32),
	// Current axis for point movement.
	freedom_axis:           Coord_Axis,
	// Dot product of freedom and projection vectors.
	fdotp:                  i32,
	// Determines the manner in which values are rounded.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#round%20state>
	round_state:            Round_State,
	// First reference point.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#rp0>
	rp0:                    int,
	// Second reference point.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#rp1>
	rp1:                    int,
	// Third reference point.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#rp1>
	rp2:                    int,
	// Makes it possible to repeat certain instructions a designated number of
	// times. The default value of one assures that unless the value of loop
	// is altered, these instructions will execute one time.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#loop>
	loop_counter:           u32,
	// First zone pointer.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#zp0>
	zp0:                    Zone_Pointer,
	// Second zone pointer.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#zp1>
	zp1:                    Zone_Pointer,
	// Third zone pointer.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#zp2>
	zp2:                    Zone_Pointer,
	// Outline data for each zone.
	//
	// This array contains the twilight and glyph zones, in that order.
	zones:                  [Zone_Pointer]Zone,
	// True if the current glyph is a composite.
	is_composite:           bool,
	// If true, enables a set of backward compatibility heuristics that
	// prevent certain modifications to the outline. The purpose is to
	// support "modern" vertical only hinting that attempts to preserve
	// outline shape and metrics in the horizontal direction. This is
	// enabled by default, but fonts (and specific glyphs) can opt out
	// of this behavior using the INSTCTRL instruction. In practice,
	// opting out is usually only done by "ClearType native" fonts.
	//
	// See <https://learn.microsoft.com/en-us/typography/cleartype/truetypecleartype>
	// for more background and some gory details.
	//
	// Defaults to true.
	//
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.h#L344>
	backward_compatibility: bool,
	// If true, enables more strict error checking.
	//
	// Defaults to false.
	//
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.h#L195>
	is_pedantic:            bool,
	// Set to true when IUP has been executed in the horizontal direction.
	did_iup_x:              bool,
	// Set to true when IUP has been executed in the vertical direction.
	did_iup_y:              bool,
}

// Returns the factor for scaling unscaled points to pixels.
//
// For composite glyphs, "unscaled" points are already scaled so we
// return the identity.
@(private)
graphics_state_unscaled_to_pixels :: proc(self: ^Graphics_State) -> i32 {
	return 1 << 16 if self.is_composite else self.scale
}

// Resets the non-retained portions of the graphics state.
@(private)
graphics_state_reset :: proc(self: ^Graphics_State) {
	old := self^
	self^ = graphics_state_default()
	self.retained = old.retained
	self.zones = old.zones
	self.is_composite = old.is_composite
	graphics_state_update_projection_state(self)
}

// Resets the retained portion of the graphics state to default
// values while saving the user instance settings.
@(private)
graphics_state_reset_retained :: proc(self: ^Graphics_State) {
	self.retained = retained_graphics_state_make(self.scale, self.ppem, self.target)
}

// The state in which a program starts, without zones.
@(private)
graphics_state_default :: proc() -> Graphics_State {
	// For table of default values, see <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_graphics_state>
	// All vectors are set to the x-axis (normalized in 2.14)
	vector := font_types.Point(i32){0x4000, 0}
	return {
		retained = retained_graphics_state_default(),
		proj_vector = vector,
		dual_proj_vector = vector,
		freedom_vector = vector,
		fdotp = 0x4000,
		round_state = ROUND_STATE_DEFAULT,
		loop_counter = 1,
		zp0 = .Glyph,
		zp1 = .Glyph,
		zp2 = .Glyph,
		backward_compatibility = true,
	}
}
