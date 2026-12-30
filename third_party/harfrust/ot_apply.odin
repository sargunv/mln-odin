package mln_third_party_harfrust

// Matching of glyph patterns. This file holds the module's types; the
// matchers and the apply context's procs are ot_apply_2.odin.

import "mln:support"
import font_types "mln:third_party/font_types"

// The buffer index of each glyph of a match.
@(private)
Match_Positions :: [dynamic]u32

@(private)
Match_Result :: enum u8 {
	Match,
	Not_Match,
	Skip,
}

@(private)
May_Match :: enum u8 {
	No,
	Yes,
	Maybe,
}

@(private)
May_Skip :: enum u8 {
	No,
	Yes,
	Maybe,
}

@(private)
Matcher :: struct {
	lookup_props:  u32,
	mask:          Mask,
	ignore_zwnj:   bool,
	ignore_zwj:    bool,
	ignore_hidden: bool,
	per_syllable:  bool,
}

// A skipping iterator's match function: a plain proc is a literal with a nil `env`; another one is a literal over the
// caller's stack. Never destroyed.
@(private)
Match_Func :: support.Closure(proc(env: rawptr, info: ^Glyph_Info, value: u32) -> bool)

// The values that the glyphs of a sequence are matched with, in order: the
// big-endian numbers of `width` bytes in `bytes`, or without a `width` the
// index of each glyph in the sequence.
@(private)
Match_Values :: struct {
	bytes: []u8, // Borrowed from the font.
	count: int,
	width: int,
}

// Walks a buffer, skipping glyphs a lookup ignores. Every pointer borrows
// from the `Apply_Context` it was made from, for the iterator's life.
@(private)
Skipping_Iterator :: struct {
	buffer:          ^Buffer, // Borrowed.
	ot:              ^Ot_Data, // Borrowed.
	matcher:         ^Matcher, // Borrowed.
	match_positions: ^Match_Positions, // Borrowed.
	buf_len:         int,
	buf_idx:         int,
	match_func:      Match_Func, // Without `call`, there is none.
	lookup_props:    u32,
	syllable:        u8,
}

// HB uses a cache size of 128 here; we double it to reduce collisions
// since our lookup is slower.
@(private)
Mapping_Cache :: Cache(
	16, // KEY_BITS
	8, // VALUE_BITS
	256, // CACHE_SIZE
	u16, // STORAGE_BITS: 16
)

// One word per rule set; collisions only admit extra work.
@(private)
Rule_Set_Digest :: distinct u64

@(private)
Would_Apply_Context :: struct {
	glyphs:       []font_types.Glyph_Id, // Borrowed.
	zero_context: bool,
	// The buffer's remaining operations, which the walks draw on.
	max_ops:      ^i32, // Borrowed.
}

// The state of applying one layout table's lookups to a buffer. A stack
// value for one table application; `buffer` and `layout` borrow from the
// shaping call.
@(private)
Apply_Context :: struct {
	table_index:         Layout_Table_Kind,
	layout:              Layout_Data,
	scale:               Scale,
	buffer:              ^Buffer, // Borrowed.
	lookup_mask:         Mask,
	per_syllable:        bool,
	lookup_index:        u16,
	lookup_props:        u32,
	nesting_level_left:  int,
	auto_zwnj:           bool,
	auto_zwj:            bool,
	random:              bool,
	random_state:        u32,
	new_syllables:       Maybe(u8),
	last_base:           i32,
	last_base_until:     u32,
	matcher:             Matcher,
	context_matcher:     Matcher,
	match_positions_len: int,
	match_positions:     Match_Positions, // On the temp allocator.
}
