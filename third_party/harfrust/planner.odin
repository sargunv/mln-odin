package mln_third_party_harfrust

import "base:runtime"

// The planner's type; planner_2.odin builds plans.

// Collects a plan's features and shaper choice, then compiles them into a
// `Shape_Plan`. A stack value for one `shape_plan_make`; free what compiling
// leaves in it with `shape_planner_destroy`.
@(private)
Shape_Planner :: struct {
	allocator:                runtime.Allocator,
	layout:                   Layout_Data,
	direction:                Direction,
	script:                   Maybe(Script),
	language:                 Maybe(Language), // Owned (from `allocator`).
	ot_map:                   Ot_Map_Builder,
	aat_map:                  Aat_Map_Builder,
	apply_morx:               bool,
	script_zero_marks:        bool,
	script_fallback_position: bool,
	shaper:                   ^Ot_Shaper, // Borrowed: a static shaper table.
}

@(private)
shape_planner_destroy :: proc(self: ^Shape_Planner) {
	if language, ok := self.language.?; ok {
		language_destroy(&language, self.allocator)
	}
	ot_map_builder_destroy(&self.ot_map)
	aat_map_builder_destroy(&self.aat_map)
	self^ = {}
}
