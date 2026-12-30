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
// How far a syllable machine may read past its last match before it starts
// remembering the (position, state) pairs it visits, so it can cut short a
// re-scan it has already performed; keeps the scanners linear on unbounded
// joiner/SB runs without changing their output.
@(private)
MAX_SYLLABLE_LOOKAHEAD :: 64

// Remembers the (position, machine state) pairs a longest-match syllable
// scanner has already visited past `MAX_SYLLABLE_LOOKAHEAD` of look-ahead.
// The zero value has seen none; its memory is temporary.
//
// The Indic, Khmer and USE scanners are Ragel longest-match machines: after
// every token they rewind to the last match (`te`) and re-read everything
// after it. Each grammar has a rule with an unbounded prefix that is not a
// match on its own (`z*` before a matra, `joiner*` before an Xgroup, `SB*`
// before a hieroglyph), which keeps the machine alive across a whole run
// without ever matching, so each of the O(n) tokens re-scans the O(n) tail:
// O(n^2) overall.
//
// The machines are deterministic, so the forward trajectory from a
// (position, state) pair is fixed. If an earlier token already reached the
// same pair, it ran on from there without reaching a final state (otherwise it
// would have emitted a longer token ending past this position, and no later
// token could start here), so a later token that reaches the same pair is
// equally doomed and will fall back to the same `te`. Forcing the machine to
// take its default transition there emits the identical token and rewinds,
// which bounds the look-ahead per token to a constant and keeps the output
// identical to an unbounded scan. Ordinary text never reads more than a few
// characters past a match, so the memo is never even allocated.
@(private)
Syllable_Lookahead_Memo :: struct {
	// One entry per buffer position, allocated on the first look-ahead past
	// the threshold.
	seen: []Syllable_Visit,
}

@(private)
Syllable_Visit :: struct {
	state:       u32, // `max(u32)` while unseen
	token_start: u32,
}

// Which layout table.
@(private)
Layout_Table_Kind :: enum u8 {
	Gsub = 0,
	Gpos = 1,
}
