package mln_third_party_skrifa

// Maximum number of blue values of a style along one axis.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afblue.h#L328>
@(private)
BLUES_MAX_BLUES :: 8

// Defines the zone(s) that are associated with a blue value.
//
// These properties ostensibly come from
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afblue.h#L317>
// but are modified to match those at
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.h#L68>
// so that when don't need to keep two sets and adjust during blue
// computation.
Blue_Zones :: distinct bit_set[Blue_Zone_Flag;u16]

Blue_Zone_Flag :: enum u16 {
	Top        = 1,
	Sub_Top    = 2,
	Neutral    = 3,
	Adjustment = 4,
	X_Height   = 5,
	Long       = 6,
	// The names of two flags in the blues of a CJK style.
	Horizontal = Sub_Top,
	Right      = Top,
}

// FreeType keeps a single array of blue values per metrics set
// and mutates when the scale factor changes. We'll separate them so
// that we can reuse unscaled metrics as immutable state without
// recomputing them (which is the expensive part).
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.h#L77>
Unscaled_Blue :: struct {
	// Position of the blue.
	position:  i32,
	// Overshoot value of the blue.
	overshoot: i32,
	// Maximum extent of outlines used to compute this blue.
	ascender:  i32,
	// Minimum extent of outlines used to compute this blue.
	descender: i32,
	// Active zones for this blue.
	zones:     Blue_Zones,
}

// At most `BLUES_MAX_BLUES` blues.
@(private)
Unscaled_Blues :: [dynamic]Unscaled_Blue
