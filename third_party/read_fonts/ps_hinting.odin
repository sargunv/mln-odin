package mln_third_party_read_fonts

// Hinting parameters.

import font_types "mln:third_party/font_types"

// Maximum number of values in a set of blue alignment zones.
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psblues.h#L141>
MAX_BLUE_VALUES :: 7

// Operand for the `BlueValues`, `OtherBlues`, `FamilyBlues` and
// `FamilyOtherBlues` operators.
//
// These are used to generate zones when applying hints.
Blues :: struct {
	values: [MAX_BLUE_VALUES]Blues_Value,
	len:    u32,
}

// The bottom and the top of a blue zone.
Blues_Value :: struct {
	bottom: font_types.Fixed,
	top:    font_types.Fixed,
}

// Creates a new set of blues from the given values, of which it takes the first
// `MAX_BLUE_VALUES * 2`: the bottom and the top of each zone.
blues_make :: proc(values: []font_types.Fixed) -> Blues {
	blues: Blues
	stash := font_types.FIXED_ZERO
	for value, i in values[:min(len(values), MAX_BLUE_VALUES * 2)] {
		if (i & 1) == 0 {
			stash = value
		} else {
			blues.values[i / 2] = {stash, value}
			blues.len += 1
		}
	}
	return blues
}

// Returns the blue value regions.
//
// The slice borrows `self`: valid until `self` moves or changes.
blues_values :: proc(self: ^Blues) -> []Blues_Value {
	return self.values[:self.len]
}

// Maximum number of stem snap parameters.
// Summary: older PostScript interpreters accept two values, but newer ones
// accept 12. We'll assume that as maximum.
// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5049.StemSnap.pdf>
MAX_STEM_SNAPS :: 12

// Operand for the `StemSnapH` and `StemSnapV` operators.
//
// These are used for stem darkening when applying hints.
Stem_Snaps :: struct {
	values: [MAX_STEM_SNAPS]font_types.Fixed,
	len:    u32,
}

// Creates a new set of stem snaps from the first `MAX_STEM_SNAPS` of the given
// values.
stem_snaps_make :: proc(values: []font_types.Fixed) -> Stem_Snaps {
	snaps: Stem_Snaps
	snaps.len = u32(copy(snaps.values[:], values))
	return snaps
}

// Returns the stem snap values.
//
// The slice borrows `self`: valid until `self` moves or changes.
stem_snaps_values :: proc(self: ^Stem_Snaps) -> []font_types.Fixed {
	return self.values[:self.len]
}

// Parameters used to generate the stem and counter zones for the hinting
// algorithm.
//
// `HINTING_PARAMS_DEFAULT` has the values that a font which states none takes.
Hinting_Params :: struct {
	blues:              Blues,
	family_blues:       Blues,
	other_blues:        Blues,
	family_other_blues: Blues,
	blue_scale:         font_types.Fixed,
	blue_shift:         font_types.Fixed,
	blue_fuzz:          font_types.Fixed,
	language_group:     i32,
}

HINTING_PARAMS_DEFAULT :: Hinting_Params {
	// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-16-private-dict-operators>
	blue_scale = font_types.Fixed(2597), // 0.039625
	blue_shift = font_types.Fixed(7 << 16),
	blue_fuzz  = font_types.FIXED_ONE,
}
