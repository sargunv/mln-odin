package mln_third_party_read_fonts

// Metrics for a font and its glyphs.

import font_types "mln:third_party/font_types"

// Returns a design-unit metric with its location's delta applied.
//
// `deltas` is nil at the default location.
@(private)
metric :: proc(value: i32, deltas: ^Mvar_Instance, tag: font_types.Tag) -> font_types.F48_Dot16 {
	delta: font_types.F48_Dot16
	if deltas != nil {
		delta, _ = mvar_instance_get(deltas, tag)
	}
	return font_types.f48_dot16_from_i32(value) + delta
}
