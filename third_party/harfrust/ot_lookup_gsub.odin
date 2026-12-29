package mln_third_party_harfrust

// Substitution subtables. This file holds the module's types and constants;
// building and applying them is ot_lookup_gsub_2.odin. Every slice and
// `read_fonts.Font_Data` borrows from the font.

// Used only in parametric types, which a check does not instantiate.
@(require) import read_fonts "mln:third_party/read_fonts"

// The width of a glyph ID in the original formats.
@(private)
GSUB_NARROW :: 2
// The width of a glyph ID, and of a child offset, in the extended formats.
@(private)
GSUB_WIDE :: 3

// Single substitution by a fixed delta, wrapping within the glyph ID width.
@(private)
Single_Subst1 :: struct {
	delta: i32,
	mask:  u32,
}

// Single substitution from an array of substitutes.
@(private)
Single_Subst2 :: struct {
	substitutes: Uints,
}

// Multiple substitution: one glyph into a sequence.
@(private)
Multiple_Subst1 :: struct {
	sequences:   Offsets,
	glyph_width: u8,
}

// Alternate substitution, chosen by the feature value.
@(private)
Alternate_Subst1 :: struct {
	alternate_sets: Offsets,
	glyph_width:    u8,
}

// A ligature: its glyph and its components after the first, whose glyph
// IDs are `W` bytes.
@(private)
Ligature :: struct($W: int) {
	glyph:      u32,
	components: Values(W),
}

// The ligatures of a ligature set, read on demand. Its offsets and glyph
// IDs are `W` bytes.
@(private)
Ligature_Set :: struct($W: int) {
	data:    read_fonts.Font_Data,
	offsets: Values(W),
}

// Ligature substitution.
@(private)
Ligature_Subst1 :: struct {
	// The second components of all ligatures.
	seconds:       Set_Digest,
	ligature_sets: Offsets,
	width:         u8,
}

// Reverse chaining single substitution.
@(private)
Reverse_Chain_Subst1 :: struct {
	substitutes: Uints,
	// The backtrack coverages, `nil` where one can't be read.
	backtrack:   Coverage_Array, // Owned.
	lookahead:   Coverage_Array, // Owned.
}

@(private)
reverse_chain_subst1_destroy :: proc(self: ^Reverse_Chain_Subst1, allocator := context.allocator) {
	coverage_array_destroy(&self.backtrack, allocator)
	coverage_array_destroy(&self.lookahead, allocator)
	self^ = {}
}
