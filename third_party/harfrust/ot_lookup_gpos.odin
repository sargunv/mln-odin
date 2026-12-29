package mln_third_party_harfrust

// Positioning subtables.
//
// Each kind serves the original format and its extended counterpart, which
// differ only in the widths of glyph IDs, counts and offsets. This file
// holds the module's types and constants; building and applying them is
// ot_lookup_gpos_2.odin. Every slice, record and `read_fonts.Font_Data`
// borrows from the font.

import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

@(private)
GPOS_NARROW :: 2
@(private)
GPOS_WIDE :: 3

@(private)
Single_Pos1 :: struct {
	value: read_fonts.Value_Record,
}

@(private)
Single_Pos2 :: struct {
	values: read_fonts.Value_Record,
	count:  u32,
}

// The search for a pair's second glyph, shared by a lookup's subtables. Nil
// until the first subtable searches.
@(private)
Second_Glyph :: union {
	Second_Glyph_Missing,
	Second_Glyph_Found,
	Second_Glyph_Failed,
}

// No glyph follows; a match would depend on the glyphs up to `unsafe_to`.
@(private)
Second_Glyph_Missing :: struct {
	unsafe_to: int,
}

@(private)
Second_Glyph_Found :: struct {
	index:   int,
	buf_idx: int,
	glyph:   font_types.Glyph_Id,
}

@(private)
Second_Glyph_Failed :: struct {}

@(private)
Pair_Pos1 :: struct {
	pair_sets:        Offsets,
	pair_set_digests: []Set_Digest, // Owned.
	format1:          read_fonts.Value_Format,
	format2:          read_fonts.Value_Format,
	width:            u8,
}

@(private)
pair_pos1_destroy :: proc(self: ^Pair_Pos1, allocator := context.allocator) {
	delete(self.pair_set_digests, allocator)
	self^ = {}
}

@(private)
Class_Pairs :: struct {
	class_def1:   Class_Def,
	class_def2:   Class_Def,
	records:      read_fonts.Class_Value_Records,
	matrix_:      Maybe(support.Range(int)) `debug:"matrix"`,
	data:         read_fonts.Font_Data,
	format1:      read_fonts.Value_Format,
	format2:      read_fonts.Value_Format,
	class1_count: u16,
	class2_count: u16,
}

@(private)
Pair_Pos2_Caches :: struct {
	class1: Mapping_Cache,
	class2: Mapping_Cache,
}

@(private)
Pair_Pos2 :: struct {
	class_def1: Class_Def,
	class_def2: Class_Def,
	caches:     ^Pair_Pos2_Caches, // Owned; nil for none.
	records:    read_fonts.Class_Value_Records,
}

@(private)
pair_pos2_destroy :: proc(self: ^Pair_Pos2, allocator := context.allocator) {
	free(self.caches, allocator)
	self^ = {}
}

@(private)
Pair_Kern1 :: struct {
	pair_sets:        Offsets,
	pair_set_digests: []Set_Digest, // Owned.
}

@(private)
pair_kern1_destroy :: proc(self: ^Pair_Kern1, allocator := context.allocator) {
	delete(self.pair_set_digests, allocator)
	self^ = {}
}

@(private)
Pair_Kern2 :: struct {
	class_def1:   Class_Def,
	class_def2:   Class_Def,
	caches:       ^Pair_Pos2_Caches, // Owned; nil for none.
	// The kern of each first class and second class.
	matrix_:      []font_types.Big_Endian(i16) `debug:"matrix"`,
	class1_count: u16,
	class2_count: u16,
}

@(private)
pair_kern2_destroy :: proc(self: ^Pair_Kern2, allocator := context.allocator) {
	free(self.caches, allocator)
	self^ = {}
}

@(private)
Cursive_Pos1 :: struct {
	coverage: Coverage,
	anchors:  Offsets,
}

@(private)
Marks :: struct {
	data:  read_fonts.Font_Data,
	count: u32,
	width: u8,
}

@(private)
Anchor_Rows :: struct {
	offsets: Offsets,
	rows:    u32,
	columns: u16,
}

@(private)
Mark_Base_Pos1 :: struct {
	base_coverage: Coverage,
	marks:         Maybe(Marks),
	bases:         Maybe(Anchor_Rows),
}

@(private)
Mark_Lig_Pos1 :: struct {
	ligature_coverage: Coverage,
	marks:             Maybe(Marks),
	ligatures:         Maybe(Offsets),
	mark_class_count:  u16,
	width:             u8,
}

@(private)
Mark_Mark_Pos1 :: struct {
	mark2_coverage: Coverage,
	marks1:         Maybe(Marks),
	marks2:         Maybe(Anchor_Rows),
}
