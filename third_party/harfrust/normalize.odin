package mln_third_party_harfrust

// The normalizer's types and buffer variable. The normalizer is in
// normalize_2.odin.

@(private)
GLYPH_INFO_NORMALIZER_GLYPH_INDEX_VAR :: Buffer_Var_Shape {
	width     = size_of(u32),
	var_index = 1,
	index     = 0,
}

@(private)
glyph_info_normalizer_glyph_index :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u32 {
	return self.vars[GLYPH_INFO_NORMALIZER_GLYPH_INDEX_VAR.var_index - 1]
}

@(private)
glyph_info_set_normalizer_glyph_index :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u32) {
	self.vars[GLYPH_INFO_NORMALIZER_GLYPH_INDEX_VAR.var_index - 1] = value
}

// The state the shaper's decompose and compose hooks see. A stack value for
// one normalization.
@(private)
Normalize_Context :: struct {
	plan:      ^Shape_Plan, // Borrowed: valid until normalization ends.
	buffer:    ^Buffer, // Borrowed: valid until normalization ends.
	font:      ^Shaper_Font, // Borrowed: valid until normalization ends.
	decompose: Decompose_Fn,
	compose:   Compose_Fn,
}

@(private)
Normalization_Mode :: enum u8 {
	None,
	Decomposed,
	// Never composes base to base.
	Composed_Diacritics,
	// Fully decomposes and recomposes.
	Composed_Diacritics_No_Short_Circuit,
	Auto,
}
