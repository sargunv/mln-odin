package mln_third_party_harfrust

// Context and chained context subtables. This file holds the module's types
// and constants; building and applying them is ot_lookup_context_2.odin.
// Every slice and `read_fonts.Font_Data` borrows from the font.

import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// Offsets to rule sets, which are null for glyphs or classes without rules.
@(private)
Rule_Sets :: Offsets

// The width of glyph IDs, classes and offsets in the original formats.
@(private)
CONTEXT_NARROW :: u8(2)
// The width of glyph IDs and offsets in the extended formats.
@(private)
CONTEXT_WIDE :: u8(3)

// The width of the class values of a rule, and of the glyph IDs of the
// original formats.
@(private)
CLASS :: 2
// The width of the glyph IDs of the extended formats.
@(private)
GLYPH24 :: 3

// How the rules of a subtable are laid out.
@(private)
Rule_Layout :: struct {
	// Whether the rules are chained rules rather than sequence rules.
	chained:      bool,
	// The width of the offsets from a rule set to its rules.
	offset_width: u8,
}

// Chained context by glyph sequences, or context by glyph sequences.
@(private)
Chain_Context1 :: struct {
	rule_sets:   Rule_Sets,
	layout:      Rule_Layout,
	// Whether rule glyph IDs are 24 bits rather than 16.
	wide_glyphs: bool,
}

// Chained context by glyph class sequences, or context by glyph class
// sequences.
@(private)
Chain_Context2 :: struct {
	backtrack:        Class_Def,
	input:            Class_Def,
	lookahead:        Class_Def,
	class_caches:     ^Chain_Class_Caches, // Owned; nil for none.
	rule_sets:        Rule_Sets,
	layout:           Rule_Layout,
	// The first input class of each rule set's rules.
	rule_set_digests: []Rule_Set_Digest, // Owned.
}

@(private)
chain_context2_destroy :: proc(self: ^Chain_Context2, allocator := context.allocator) {
	free(self.class_caches, allocator)
	delete(self.rule_set_digests, allocator)
	self^ = {}
}

// Caches of the input and lookahead classes of a glyph.
@(private)
Chain_Class_Caches :: struct {
	input:     Mapping_Cache,
	lookahead: Mapping_Cache,
}

// Chained context by a coverage per glyph, or context by a coverage per
// glyph.
@(private)
Chain_Context3 :: struct {
	// The coverages of the input glyphs after the first.
	inputs:    Coverage_Array, // Owned.
	backtrack: Coverage_Array, // Owned.
	lookahead: Coverage_Array, // Owned.
	records:   []read_fonts.Sequence_Lookup_Record,
	chained:   bool,
}

@(private)
chain_context3_destroy :: proc(self: ^Chain_Context3, allocator := context.allocator) {
	coverage_array_destroy(&self.inputs, allocator)
	coverage_array_destroy(&self.backtrack, allocator)
	coverage_array_destroy(&self.lookahead, allocator)
	self^ = {}
}

// Where a glyph's class is remembered in its syllable byte while a rule set
// applies: in the bits of `unknown` shifted left by `shift`, where the
// value `unknown` means the class isn't known yet.
@(private)
Syllable_Slot :: struct {
	shift:   u8,
	unknown: u8,
}

// The input class of a chained context.
@(private)
SYLLABLE_SLOT_HIGH :: Syllable_Slot {
	shift   = 4,
	unknown = 15,
}
// The lookahead class of a chained context.
@(private)
SYLLABLE_SLOT_LOW :: Syllable_Slot {
	shift   = 0,
	unknown = 15,
}
// The input class of a context, which has no lookahead.
@(private)
SYLLABLE_SLOT_FULL :: Syllable_Slot {
	shift   = 0,
	unknown = 255,
}

// The rules of a rule set, read on demand from their offsets.
@(private)
Rules :: struct {
	data:    read_fonts.Font_Data,
	offsets: Uints,
	layout:  Rule_Layout,
}

// A rule's fields, parsed in one pass. Glyph IDs and classes are both
// read as plain values of `W` bytes; a sequence rule has no backtrack or
// lookahead.
@(private)
Parsed_Rule :: struct($W: int) {
	backtrack: Values(W),
	input:     Values(W),
	lookahead: Values(W),
	records:   []read_fonts.Sequence_Lookup_Record,
	chained:   bool,
}

// How a chain rule matches each of its three sequences: the glyph IDs or classes of a rule's values against the glyphs.
@(private)
Chain_Matchers :: struct {
	backtrack:   Match_Func,
	input:       Match_Func,
	lookahead:   Match_Func,
	// The value of a glyph that `input` compares; only read for rule sets with a digest.
	input_value: support.Closure(proc(env: rawptr, info: ^Glyph_Info) -> u32),
}

// Reads the values of a rule that the pre-match needs, without parsing
// the rule.
@(private)
Rule_Probe :: struct($W: int) {
	data:        read_fonts.Font_Data,
	input_start: int,
	input_end:   int,
	input_count: u16,
	chained:     bool,
}

// The glyphs after the current one that rules are pre-matched against.
@(private)
Lookahead :: struct {
	// The glyph after the current one, and the end of the range a failed
	// match on it makes unsafe to concatenate.
	first:      int,
	unsafe_to1: int,
	// The glyph after that, if there is one.
	second:     Maybe(int),
	unsafe_to2: int,
}

// What the pre-match found after the current glyph.
@(private)
Prematch :: union #no_nil {
	// The rules are matched against these glyphs.
	Lookahead,
	// A skippable glyph follows, so every rule must be tried in full.
	Prematch_Try_All,
	// Nothing follows; `unsafe_to` ends the range a match would depend on.
	Prematch_End,
	// The rule set digest rules out every rule.
	Prematch_Rejected,
}

@(private)
Prematch_Try_All :: struct {}

@(private)
Prematch_End :: struct {
	unsafe_to: int,
}

@(private)
Prematch_Rejected :: struct {}
