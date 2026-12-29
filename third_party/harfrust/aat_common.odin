package mln_third_party_harfrust

// The AAT state machines' shared types and constants. The helpers of the
// drivers are in aat_common_2.odin.

import read_fonts "mln:third_party/read_fonts"

@(private)
SCRATCH_FLAG_AAT_HAS_DELETED :: Scratch_Flag.Shaper0

@(private)
START_OF_TEXT :: u16(0)

@(private)
Class_Cache :: Mapping_Cache

// The state of applying one AAT table to a buffer. A stack value for one
// table application; its pointers borrow from the shaping call.
// HB: hb_aat_apply_context_t
@(private)
Aat_Apply_Context :: struct {
	plan:                    ^Shape_Plan, // Borrowed.
	layout:                  Layout_Data,
	scale:                   Scale,
	buffer:                  ^Buffer, // Borrowed.
	has_glyph_classes:       bool,
	range_flags:             Maybe([]Range_Flags), // Borrowed.
	subtable_flags:          Mask,
	buffer_is_reversed:      bool,
	// Caches
	using_buffer_glyph_set:  bool,
	// Whether the buffer's digest is current, to rule out subtables cheaply.
	using_buffer_digest:     bool,
	first_set:               ^read_fonts.U32_Set, // Borrowed; nil for none.
	// A digest of `first_set`.
	first_digest:            Set_Digest,
	second_set:              ^read_fonts.U32_Set, // Borrowed; nil for none.
	machine_class_cache:     ^Class_Cache, // Borrowed; nil for none.
	start_end_safe_to_break: u64,
	safe_to_break:           Safe_To_Break,
}

// Tables with fewer subtables than this skip the buffer digest.
@(private)
MIN_DIGESTED_SUBTABLES :: 4

// Per-table acceleration for the drive loops' safe-to-break computation.
//
// The data for every state-machine subtable in one AAT table is stored in
// two packed vectors. Each top-level subtable cache carries a compact
// descriptor for its ranges. This avoids two allocations in every subtable
// cache while retaining O(classes) + O(states) storage.
@(private)
Safe_To_Break_Accel :: struct {
	wouldbe:  [dynamic]u16, // Owned.
	eot_tail: [dynamic]u64, // Owned.
}

@(private)
safe_to_break_accel_destroy :: proc(self: ^Safe_To_Break_Accel) {
	delete(self.wouldbe)
	delete(self.eot_tail)
	self^ = {}
}

@(private)
Safe_To_Break_Subtable :: struct {
	wouldbe_start:  u32,
	wouldbe_end:    u32,
	eot_tail_start: u32,
	eot_tail_end:   u32,
}

// The slice of `Safe_To_Break_Accel` belonging to the active subtable.
@(private)
Safe_To_Break :: struct {
	n_classes: u32,
	// Per class: `entry(START_OF_TEXT, class)` packed as 15 bits of
	// new state with the advance bit on top when present and
	// non-actionable, `~0` otherwise — so condition 2c is a single
	// compare. Real machines' state counts fit 15 bits.
	wouldbe:   []u16, // Borrowed from the table's `Safe_To_Break_Accel`.
	// Condition-3 bits for states 64 and up; states below 64 keep
	// using the `start_end_safe_to_break` word. Empty for machines
	// with at most 64 states.
	eot_tail:  []u64, // Borrowed from the table's `Safe_To_Break_Accel`.
}

@(private)
WOULDBE_NONE :: ~u16(0)
