package mln_third_party_harfrust

// The types and constants of applying `morx` and `mort` tables, glyph
// metamorphosis. Their procs are in aat_morx_2.odin.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

@(private)
Rearrangement_Ctx :: struct {
	start: int,
	end:   int,
}

@(private)
REARRANGEMENT_CTX_MARK_FIRST :: u16(0x8000)
@(private)
REARRANGEMENT_CTX_DONT_ADVANCE :: u16(0x4000)
@(private)
REARRANGEMENT_CTX_MARK_LAST :: u16(0x2000)
@(private)
REARRANGEMENT_CTX_VERB :: u16(0x000F)

@(private)
Contextual_Ctx :: struct($T: typeid) {
	mark_set: bool,
	mark:     int,
	table:    T,
}

@(private)
CONTEXTUAL_CTX_SET_MARK :: u16(0x8000)
@(private)
CONTEXTUAL_CTX_DONT_ADVANCE :: u16(0x4000)

@(private)
Insertion_Ctx :: struct {
	mark:   u32,
	glyphs: []font_types.Big_Endian(font_types.Glyph_Id16), // Borrowed from the font.
}

@(private)
INSERTION_CTX_SET_MARK :: u16(0x8000)
@(private)
INSERTION_CTX_DONT_ADVANCE :: u16(0x4000)
@(private)
INSERTION_CTX_CURRENT_INSERT_BEFORE :: u16(0x0800)
@(private)
INSERTION_CTX_MARKED_INSERT_BEFORE :: u16(0x0400)
@(private)
INSERTION_CTX_CURRENT_INSERT_COUNT :: u16(0x03E0)
@(private)
INSERTION_CTX_MARKED_INSERT_COUNT :: u16(0x001F)

@(private)
LIGATURE_MAX_MATCHES :: 64

@(private)
Ligature_Ctx :: struct($T: typeid) {
	table:           T,
	match_length:    int,
	match_positions: [LIGATURE_MAX_MATCHES]int,
}

@(private)
LIGATURE_CTX_SET_COMPONENT :: u16(0x8000)
@(private)
LIGATURE_CTX_DONT_ADVANCE :: u16(0x4000)
@(private)
LIGATURE_CTX_LIG_ACTION_LAST :: u32(0x8000_0000)
@(private)
LIGATURE_CTX_LIG_ACTION_STORE :: u32(0x4000_0000)
@(private)
LIGATURE_CTX_LIG_ACTION_OFFSET :: u32(0x3FFF_FFFF)

// Flat, packed per-subtable filter state: everything the per-buffer walk
// needs to decide whether a subtable applies, in one small contiguous
// array that stays cache-resident. The heavy state (glyph set, class
// cache, parts) lives in `Morph_Subtable_Cache` and is only touched once a
// subtable passes these filters.
@(private)
Morph_Subtable_Descriptor :: struct {
	chain_index:       u32,
	coverage:          u32,
	sub_feature_flags: u32,
}

@(private)
Morph_Subtable_Kind :: union #no_nil {
	read_fonts.Morx_Subtable_Kind,
	read_fonts.Mort_Subtable_Kind,
}

@(private)
Morph_Subtable_Cache :: struct {
	start_end_safe_to_break: u64,
	safe_to_break:           Safe_To_Break_Subtable,
	glyph_set:               read_fonts.U32_Set, // Owned.
	glyph_digest:            Set_Digest,
	// A buffer without a glyph of this set can skip the subtable. Owned.
	second_set:              Maybe(read_fonts.U32_Set),
	class_cache:             Class_Cache,
	// The parsed subtable, or `nil` if it is unreadable.
	kind:                    Maybe(Morph_Subtable_Kind),
}

@(private)
morph_subtable_cache_destroy :: proc(self: ^Morph_Subtable_Cache) {
	read_fonts.u32_set_destroy(&self.glyph_set)
	if second_set, ok := &self.second_set.?; ok {
		read_fonts.u32_set_destroy(second_set)
	}
	self^ = {}
}
