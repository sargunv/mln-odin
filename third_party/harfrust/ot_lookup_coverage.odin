package mln_third_party_harfrust

// Coverage and class definition tables, reduced to the arrays they search.
// This file holds the types; ot_lookup_coverage_2.odin reads them.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// A coverage per context glyph, parsed eagerly only for short contexts.
//
// Arrays longer than `MAX_CONTEXT_LENGTH` are read on demand. Overlapping
// subtables can otherwise multiply a small font into large allocations and
// parsing work. The zero value is an empty `Coverage_Array_Cached`.
@(private)
Coverage_Array :: union #no_nil {
	Coverage_Array_Cached,
	Coverage_Array_Uncached,
}

@(private)
Coverage_Array_Cached :: distinct []Coverage // Owned.

@(private)
Coverage_Array_Uncached :: distinct Offsets

@(private)
coverage_array_destroy :: proc(self: ^Coverage_Array, allocator := context.allocator) {
	switch coverages in self {
	case Coverage_Array_Cached:
		delete(([]Coverage)(coverages), allocator)
	case Coverage_Array_Uncached:
	}
	self^ = {}
}

// A coverage table: the glyphs it covers, each with a coverage index. nil is
// a null or unreadable table, which covers nothing. Every slice borrows from
// the font.
@(private)
Coverage :: union {
	// Sorted glyphs, each covered at its position.
	[]font_types.Big_Endian(font_types.Glyph_Id16),
	// Sorted glyph ranges, each with the index of its first glyph.
	[]read_fonts.Range_Record,
	// Sorted 24-bit glyphs.
	[]font_types.Big_Endian(font_types.Glyph_Id24),
	// Sorted 24-bit glyph ranges.
	[]read_fonts.Range_Record2,
}

// A class definition table: the class of each glyph, 0 if unlisted. nil is
// a null or unreadable table, which puts every glyph in class 0. Every slice
// borrows from the font.
@(private)
Class_Def :: union {
	Class_Def_Array,
	// Sorted glyph ranges, each with a class.
	[]read_fonts.Class_Range_Record,
	Class_Def_Array24,
	// Sorted 24-bit glyph ranges.
	[]read_fonts.Class_Range_Record2,
}

// The classes of consecutive glyphs from `start`.
@(private)
Class_Def_Array :: struct {
	start:   u16,
	classes: []font_types.Big_Endian(u16),
}

// The 24-bit classes of consecutive glyphs from a 24-bit `start`.
@(private)
Class_Def_Array24 :: struct {
	start:   u32,
	classes: []font_types.Big_Endian(font_types.Uint24),
}
