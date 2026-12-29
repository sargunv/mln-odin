package mln_third_party_skrifa

// CFF hinting: its constants, parameters and state. The hinter's procs and
// sinks are in `outline_cff_hint_2.odin`.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// "Default values for OS/2 typoAscender/Descender.."
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.h#L98>
@(private)
ICF_TOP :: font_types.Fixed(880 << 16)
@(private)
ICF_BOTTOM :: font_types.Fixed(-120 << 16)

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.h#L141>
@(private)
HINT_MAX_BLUES :: 7
@(private)
MAX_OTHER_BLUES :: 5
@(private)
MAX_BLUE_ZONES :: HINT_MAX_BLUES + MAX_OTHER_BLUES

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.h#L47>
@(private)
MAX_HINTS :: 96

// One bit per stem hint
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.h#L80>
@(private)
HINT_MASK_SIZE :: (MAX_HINTS + 7) / 8

// Constant for hint adjustment and em box hint placement.
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.h#L114>
@(private)
MIN_COUNTER :: font_types.Fixed(0x8000)

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psfixed.h#L55>
@(private)
EPSILON :: font_types.Fixed(1)

// Parameters used to generate the stem and counter zones for the hinting
// algorithm.
//
// The default is `hint_params_default()`, not the zero value.
@(private)
Hint_Params :: struct {
	blues:              read_fonts.Blues,
	family_blues:       read_fonts.Blues,
	other_blues:        read_fonts.Blues,
	family_other_blues: read_fonts.Blues,
	blue_scale:         font_types.Fixed,
	blue_shift:         font_types.Fixed,
	blue_fuzz:          font_types.Fixed,
	language_group:     i32,
}

// The parameters of a private DICT that sets none of them.
@(private)
hint_params_default :: proc() -> Hint_Params {
	return {
		// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-16-private-dict-operators>
		blue_scale = font_types.fixed_from_f64(0.039625),
		blue_shift = font_types.fixed_from_i32(7),
		blue_fuzz  = font_types.FIXED_ONE,
	}
}

// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.h#L129>
@(private)
Blue_Zone :: struct {
	is_bottom:      bool,
	cs_bottom_edge: font_types.Fixed,
	cs_top_edge:    font_types.Fixed,
	cs_flat_edge:   font_types.Fixed,
	ds_flat_edge:   font_types.Fixed,
}

// Hinting state for a PostScript subfont.
//
// Note that hinter states depend on the scale, subfont index and
// variation coordinates of a glyph. They can be retained and reused
// if those values remain the same.
@(private)
Hint_State :: struct {
	scale:              font_types.Fixed,
	blue_scale:         font_types.Fixed,
	blue_shift:         font_types.Fixed,
	blue_fuzz:          font_types.Fixed,
	language_group:     i32,
	suppress_overshoot: bool,
	do_em_box_hints:    bool,
	boost:              font_types.Fixed,
	darken_y:           font_types.Fixed,
	zones:              [MAX_BLUE_ZONES]Blue_Zone,
	zone_count:         int,
}
