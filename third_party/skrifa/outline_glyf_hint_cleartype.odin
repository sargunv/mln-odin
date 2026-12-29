package mln_third_party_skrifa

// ClearType policy and interpreter state.

import read_fonts "mln:third_party/read_fonts"

// The smoothing and grid fitting a font requests at a given size.
//
// A rasterizer needs both properties. `symmetric_smoothing` selects
// antialiasing along both axes or only horizontally. `grid_fit` selects
// whether to hint at all. Windows reads the same two properties from the
// same source, so honoring them makes text match Windows.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/gasp>.
//
// The default is `RASTER_POLICY_DEFAULT`, not the zero value.
Raster_Policy :: struct {
	// True if the rasterizer should smooth along both axes.
	//
	// When false, the font expects antialiasing only in the horizontal
	// direction. A rasterizer that smooths in both directions produces
	// softer horizontal edges than the font expects.
	//
	// This also sets the symmetric rendering bit of the `GETINFO`
	// instruction.
	symmetric_smoothing: bool,
	// True if TrueType grid fitting should be applied.
	grid_fit:            bool,
}

// Returns the policy DirectWrite applies when no version 1 `gasp` range
// covers the size.
//
// This is asymmetric smoothing through 20 ppem for a font that has glyph
// instructions, and symmetric smoothing for everything else.
@(private)
raster_policy_fallback :: proc(has_glyph_instructions: bool, ppem: u16) -> Raster_Policy {
	return {symmetric_smoothing = !has_glyph_instructions || ppem > 20, grid_fit = has_glyph_instructions}
}

// Resolves the policy for the given font at the given nominal ppem.
//
// `font` is any read_fonts table provider (a `Font_Ref` or a model
// `Tables`).
@(private)
raster_policy_resolve :: proc(font: ^$P, ppem: u16) -> Raster_Policy {
	has_glyph_instructions := false
	if maxp, err := read_fonts.table_provider_selected_maxp(font); err == nil {
		has_glyph_instructions = (read_fonts.selected_maxp_max_size_of_instructions(&maxp) or_else 0) != 0
	}
	policy := raster_policy_fallback(has_glyph_instructions, ppem)
	if gasp, err := read_fonts.table_provider_gasp(font); err == nil && read_fonts.gasp_version(&gasp) >= 1 {
		for range in read_fonts.gasp_gasp_ranges(&gasp) {
			if ppem <= read_fonts.gasp_range_range_max_ppem(range) {
				behavior := read_fonts.gasp_range_range_gasp_behavior(range)
				policy.symmetric_smoothing = .Gasp_Symmetric_Smoothing in behavior
				policy.grid_fit = .Gasp_Symmetric_Gridfit in behavior
				break
			}
		}
	}
	return policy
}

// Smoothing along both axes, and grid fitting.
RASTER_POLICY_DEFAULT :: Raster_Policy {
	symmetric_smoothing = true,
	grid_fit            = true,
}

// The set of ClearType behaviors the TrueType interpreter applies.
Clear_Type :: enum u8 {
	// Every glyph is grid fitted, the symmetric rendering bit of `GETINFO`
	// follows the hinting options alone, and horizontal moves round to whole
	// pixels.
	Classic,
	// A version 1 `gasp` table selects symmetric smoothing and grid fitting
	// per size, and glyphs that opt out of backward compatibility keep
	// fractional horizontal positions.
	Enhanced,
}

// ClearType configuration for one hinting instance.
//
// The default is `CLEAR_TYPE_STATE_DEFAULT`, not the zero value.
Clear_Type_State :: struct {
	// The set of ClearType behaviors the interpreter applies.
	mode:            Clear_Type,
	// True if the font produces broken contours without hinting.
	//
	// Their glyph programs run without backward compatibility, and the native
	// ClearType adjustments are skipped.
	is_hint_reliant: bool,
	// The policy resolved from the `gasp` table for this instance's size.
	policy:          Raster_Policy,
}

// Creates the state for `mode`.
//
// `is_hint_reliant` and `policy` describe the font at the size.
// `.Classic` ignores the policy and applies the defaults.
clear_type_state_make :: proc(mode: Clear_Type, is_hint_reliant: bool, policy: Raster_Policy) -> Clear_Type_State {
	return {
		mode = mode,
		is_hint_reliant = is_hint_reliant,
		policy = RASTER_POLICY_DEFAULT if mode == .Classic else policy,
	}
}

// Returns true if the native ClearType adjustments to the interpreter
// are active.
clear_type_state_is_native_enhanced :: proc(self: Clear_Type_State) -> bool {
	return self.mode == .Enhanced && !self.is_hint_reliant
}

// Returns the resolved value for the symmetric rendering bit of
// `GETINFO`.
clear_type_state_symmetric_smoothing :: proc(self: Clear_Type_State) -> bool {
	return self.mode == .Classic || self.policy.symmetric_smoothing
}

// The classic behaviors, for a font that doesn't rely on its hinting.
CLEAR_TYPE_STATE_DEFAULT :: Clear_Type_State {
	mode   = .Classic,
	policy = RASTER_POLICY_DEFAULT,
}
