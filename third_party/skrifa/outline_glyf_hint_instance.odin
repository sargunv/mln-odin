package mln_third_party_skrifa

// Instance state for TrueType hinting.
//
// The procs that run the programs are in `outline_glyf_hint_instance_2.odin`.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The interpreter's state for one font at one size and location: the
// definitions and storage the font and control value programs leave.
//
// Make one with `hint_instance_default`; destroy it with
// `hint_instance_destroy`.
Hint_Instance :: struct {
	functions:                [dynamic]Definition, // Owned.
	instructions:             [dynamic]Definition, // Owned.
	cvt:                      [dynamic]i32, // Owned.
	storage:                  [dynamic]i32, // Owned.
	graphics:                 Retained_Graphics_State,
	twilight_scaled:          [dynamic]font_types.Point(font_types.F26_Dot6), // Owned.
	twilight_original_scaled: [dynamic]font_types.Point(font_types.F26_Dot6), // Owned.
	twilight_flags:           [dynamic]read_fonts.Point_Flags, // Owned.
	axis_count:               u16,
	max_stack:                int,
	cleartype:                Clear_Type_State,
}

// Returns an instance that is not configured: empty arrays and the default
// graphics and ClearType state. The arrays allocate from `allocator`; free them
// with `hint_instance_destroy`.
hint_instance_default :: proc(allocator := context.allocator) -> Hint_Instance {
	return {
		functions = make([dynamic]Definition, allocator),
		instructions = make([dynamic]Definition, allocator),
		cvt = make([dynamic]i32, allocator),
		storage = make([dynamic]i32, allocator),
		graphics = retained_graphics_state_default(),
		twilight_scaled = make([dynamic]font_types.Point(font_types.F26_Dot6), allocator),
		twilight_original_scaled = make([dynamic]font_types.Point(font_types.F26_Dot6), allocator),
		twilight_flags = make([dynamic]read_fonts.Point_Flags, allocator),
		cleartype = CLEAR_TYPE_STATE_DEFAULT,
	}
}

// Frees the arrays.
hint_instance_destroy :: proc(self: ^Hint_Instance) {
	delete(self.functions)
	delete(self.instructions)
	delete(self.cvt)
	delete(self.storage)
	delete(self.twilight_scaled)
	delete(self.twilight_original_scaled)
	delete(self.twilight_flags)
	self^ = {}
}
