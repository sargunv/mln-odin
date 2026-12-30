package mln_third_party_harfrust

// The types of applying `kerx` tables, extended kerning. Their procs are in
// aat_kerx_2.odin.

import read_fonts "mln:third_party/read_fonts"

@(private)
Driver1 :: struct {
	stack:     [8]int, // A ring of the last pushed glyphs' indices.
	depth:     int,
	stack_pos: int, // Where the next push goes.
}

@(private)
Driver4 :: struct {
	mark_set:   bool,
	mark:       int,
	ankr_table: Maybe(read_fonts.Ankr),
}

@(private)
Kerx_Subtable_Cache :: struct {
	start_end_safe_to_break: u64,
	safe_to_break:           Safe_To_Break_Subtable,
	first_set:               read_fonts.U32_Set, // Owned.
	first_digest:            Set_Digest,
	second_set:              read_fonts.U32_Set, // Owned.
	// Whether a buffer without a glyph of `second_set` can skip the subtable.
	second_set_gates:        bool,
	class_cache:             ^Class_Cache, // Owned.
	subtable:                read_fonts.Kerx_Subtable,
	// The parsed subtable, or `nil` if it is unreadable.
	kind:                    Maybe(read_fonts.Kerx_Subtable_Kind),
}

// `allocator` is the one `class_cache` came from.
@(private)
kerx_subtable_cache_destroy :: proc(self: ^Kerx_Subtable_Cache, allocator := context.allocator) {
	read_fonts.u32_set_destroy(&self.first_set)
	read_fonts.u32_set_destroy(&self.second_set)
	free(self.class_cache, allocator)
	self^ = {}
}
