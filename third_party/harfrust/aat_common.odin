package mln_third_party_harfrust

// The AAT state machines' shared types and constants. The helpers of the
// drivers are in aat_common_2.odin.

import read_fonts "mln:third_party/read_fonts"

@(private)
SCRATCH_FLAG_AAT_HAS_DELETED :: Scratch_Flag.Shaper0

@(private)
START_OF_TEXT :: i32(0)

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
	// Whether a machine without a glyph of `second_set` in the buffer can't act.
	second_set_gates:        bool,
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
	wouldbe:  [dynamic]i32, // Owned.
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
	// Per class: the signed new state of `entry(START_OF_TEXT, class)`
	// shifted left with the advance bit at the bottom when present and
	// non-actionable, `WOULDBE_NONE` otherwise — so condition 2c is a
	// single compare. Legacy tables can transition to negative states.
	wouldbe:   []i32, // Borrowed from the table's `Safe_To_Break_Accel`.
	// Condition-3 bits for states 64 and up; states 0 through 63 use
	// the `start_end_safe_to_break` word. Negative states are probed
	// directly. Empty for machines with at most 64 non-negative states.
	eot_tail:  []u64, // Borrowed from the table's `Safe_To_Break_Accel`.
}

@(private)
WOULDBE_NONE :: max(i32)
