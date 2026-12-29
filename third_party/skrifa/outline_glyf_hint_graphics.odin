package mln_third_party_skrifa

// Graphics state for the TrueType interpreter: the part that persists.
//
// The interpreter's `Graphics_State` and `Coord_Axis` are in
// `outline_glyf_hint_graphics_2.odin`.

import font_types "mln:third_party/font_types"

// The persistent graphics state.
//
// Some of the graphics state is set by the control value program and persists
// between runs of the interpreter. This struct captures that state.
//
// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html>
//
// Its initial value is `retained_graphics_state_default()`.
Retained_Graphics_State :: struct {
	// Controls whether the sign of control value table entries will be
	// changed to match the sign of the actual distance measurement with
	// which it is compared.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#auto%20flip>
	auto_flip:           bool,
	// Limits the regularizing effects of control value table entries to
	// cases where the difference between the table value and the measurement
	// taken from the original outline is sufficiently small.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#control_value_cut-in>
	control_value_cutin: font_types.F26_Dot6,
	// Establishes the base value used to calculate the range of point sizes
	// to which a given DELTAC[] or DELTAP[] instruction will apply.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#delta%20base>
	delta_base:          u16,
	// Determines the range of movement and smallest magnitude of movement
	// (the step) in a DELTAC[] or DELTAP[] instruction.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#delta%20shift>
	delta_shift:         u16,
	// Makes it possible to turn off instructions under some circumstances.
	// When set to TRUE, no instructions will be executed
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#instruct%20control>
	instruct_control:    u8,
	// Establishes the smallest possible value to which a distance will be
	// rounded.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#minimum%20distance>
	min_distance:        font_types.F26_Dot6,
	// Determines whether the interpreter will activate dropout control for
	// the current glyph.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#scan%20control>
	scan_control:        bool,
	// Type associated with `scan_control`.
	scan_type:           i32,
	// The distance difference below which the interpreter will replace a
	// CVT distance or an actual distance in favor of the single width value.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#single_width_cut_in>
	single_width_cutin:  font_types.F26_Dot6,
	// The value used in place of the control value table distance or the
	// actual distance value when the difference between that distance and
	// the single width value is less than the single width cut-in.
	//
	// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM04/Chap4.html#single_width_value>
	single_width:        font_types.F26_Dot6,
	// The user requested hinting target.
	target:              Target,
	// The scale factor for the current instance. Conversion from font units
	// to 26.6 for current ppem.
	scale:               i32,
	// The nominal pixels per em value for the current instance.
	ppem:                i32,
	// True if a rotation is being applied.
	is_rotated:          bool,
	// True if a non-uniform scale is being applied.
	is_stretched:        bool,
}

retained_graphics_state_make :: proc(scale: i32, ppem: i32, target: Target) -> Retained_Graphics_State {
	state := retained_graphics_state_default()
	state.scale = scale
	state.ppem = ppem
	state.target = target
	return state
}

// The state before a control value program runs, without a size.
retained_graphics_state_default :: proc() -> Retained_Graphics_State {
	// For table of default values, see <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_graphics_state>
	return {
		auto_flip           = true,
		// 17/16 pixels in 26.6
		// (17 * 64 / 16) = 68
		control_value_cutin = font_types.F26_Dot6(68),
		delta_base          = 9,
		delta_shift         = 3,
		// 1 pixel in 26.6
		min_distance        = font_types.F26_Dot6(64),
		target              = target_default(),
	}
}
