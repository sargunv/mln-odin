package mln_third_party_harfrust

// OpenType layout: the module's types, constants and buffer variables.
// ot_layout_2.odin applies the layout tables.

@(private)
GLYPH_INFO_GLYPH_PROPS_VAR :: Buffer_Var_Shape {
	width     = size_of(u16),
	var_index = 1,
	index     = 0,
}

@(private)
glyph_info_glyph_props :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u16 {
	return (^[2]u16)(&self.vars[GLYPH_INFO_GLYPH_PROPS_VAR.var_index - 1])[GLYPH_INFO_GLYPH_PROPS_VAR.index]
}

@(private)
glyph_info_set_glyph_props :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u16) {
	(^[2]u16)(&self.vars[GLYPH_INFO_GLYPH_PROPS_VAR.var_index - 1])[GLYPH_INFO_GLYPH_PROPS_VAR.index] = value
}

@(private)
GLYPH_INFO_LIG_PROPS_VAR :: Buffer_Var_Shape {
	width     = size_of(u8),
	var_index = 1,
	index     = 2,
}

@(private)
glyph_info_lig_props :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return (^[4]u8)(&self.vars[GLYPH_INFO_LIG_PROPS_VAR.var_index - 1])[GLYPH_INFO_LIG_PROPS_VAR.index]
}

@(private)
glyph_info_set_lig_props :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	(^[4]u8)(&self.vars[GLYPH_INFO_LIG_PROPS_VAR.var_index - 1])[GLYPH_INFO_LIG_PROPS_VAR.index] = value
}

@(private)
GLYPH_INFO_SYLLABLE_VAR :: Buffer_Var_Shape {
	width     = size_of(u8),
	var_index = 1,
	index     = 3,
}

@(private)
glyph_info_syllable :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return (^[4]u8)(&self.vars[GLYPH_INFO_SYLLABLE_VAR.var_index - 1])[GLYPH_INFO_SYLLABLE_VAR.index]
}

@(private)
glyph_info_set_syllable :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	(^[4]u8)(&self.vars[GLYPH_INFO_SYLLABLE_VAR.var_index - 1])[GLYPH_INFO_SYLLABLE_VAR.index] = value
}

@(private)
GLYPH_INFO_UNICODE_PROPS_VAR :: Buffer_Var_Shape {
	width     = size_of(u16),
	var_index = 2,
	index     = 0,
}

@(private)
glyph_info_unicode_props :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u16 {
	return (^[2]u16)(&self.vars[GLYPH_INFO_UNICODE_PROPS_VAR.var_index - 1])[GLYPH_INFO_UNICODE_PROPS_VAR.index]
}

@(private)
glyph_info_set_unicode_props :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u16) {
	(^[2]u16)(&self.vars[GLYPH_INFO_UNICODE_PROPS_VAR.var_index - 1])[GLYPH_INFO_UNICODE_PROPS_VAR.index] = value
}

// The bit of `lig_props` that marks a ligature's own glyph.
@(private)
GLYPH_INFO_IS_LIG_BASE :: u8(0x10)

@(private)
MAX_NESTING_LEVEL :: 64
@(private)
MAX_CONTEXT_LENGTH :: 64
@(private)
MAX_SYLLABLE_LENGTH :: 64

// Which layout table.
@(private)
Layout_Table_Kind :: enum u8 {
	Gsub = 0,
	Gpos = 1,
}
