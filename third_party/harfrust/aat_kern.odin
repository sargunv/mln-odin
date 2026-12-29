package mln_third_party_harfrust

// The types of applying `kern` tables. Their procs are in aat_kern_2.odin.

import read_fonts "mln:third_party/read_fonts"

@(private)
State_Machine_Driver :: struct {
	stack: [8]int,
	depth: int,
}

@(private)
Kern_Subtable_Cache :: struct {
	start_end_safe_to_break: u64,
	safe_to_break:           Safe_To_Break_Subtable,
	first_set:               read_fonts.U32_Set, // Owned.
	first_digest:            Set_Digest,
	second_set:              read_fonts.U32_Set, // Owned.
	class_cache:             ^Class_Cache, // Owned.
	subtable:                read_fonts.Kern_Subtable,
	// The parsed subtable, or `nil` if it is unreadable.
	kind:                    Maybe(read_fonts.Kern_Subtable_Kind),
}

// `allocator` is the one `class_cache` came from.
@(private)
kern_subtable_cache_destroy :: proc(self: ^Kern_Subtable_Cache, allocator := context.allocator) {
	read_fonts.u32_set_destroy(&self.first_set)
	read_fonts.u32_set_destroy(&self.second_set)
	free(self.class_cache, allocator)
	self^ = {}
}
