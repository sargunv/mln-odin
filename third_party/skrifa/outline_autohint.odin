package mln_third_party_skrifa

// Controls quirks for the different autohinters.
@(private)
Quirks_Mode :: enum u8 {
	// Just in time hinter; matches FreeType.
	Jit,
	// Ahead of time hinter; matches ttfautohint.
	Aot,
}

// All constants are defined based on a UPEM of 2048.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.h#L34>
@(private)
derived_constant :: proc(units_per_em: i32, value: i32) -> i32 {
	return value * units_per_em / 2048
}
