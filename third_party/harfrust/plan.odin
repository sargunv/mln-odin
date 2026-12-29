package mln_third_party_harfrust

import "base:runtime"
import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// A reusable plan for shaping with one set of segment properties.
//
// A plan records the selected shaping features and lookups. Reuse it with a
// compatible font, direction, script, language, and feature set. Make it
// with `shape_plan_make`; free it with `shape_plan_destroy`. Crosses
// threads: shaping only reads it.
Shape_Plan :: struct {
	allocator:                            runtime.Allocator,
	direction:                            Direction,
	script:                               Maybe(Script),
	language:                             Maybe(Language), // Owned.
	shaper:                               ^Ot_Shaper, // Borrowed: a static shaper table.
	ot_map:                               Ot_Map,
	aat_map:                              Aat_Map,
	// The shaper's plan data; zero when it has none.
	data:                                 support.Erased, // Owned.
	frac_mask:                            Mask,
	numr_mask:                            Mask,
	dnom_mask:                            Mask,
	rtlm_mask:                            Mask,
	kern_mask:                            Mask,
	requested_kerning:                    bool,
	has_frac:                             bool,
	has_vert:                             bool,
	has_gpos_mark:                        bool,
	zero_marks:                           bool,
	fallback_glyph_classes:               bool,
	fallback_mark_positioning:            bool,
	adjust_mark_positioning_when_zeroing: bool,
	apply_gpos:                           bool,
	apply_fallback_kern:                  bool,
	apply_kern:                           bool,
	apply_kerx:                           bool,
	apply_morx:                           bool,
	apply_trak:                           bool,
	user_features:                        [dynamic]Feature, // Owned.
}

// Builds a plan for a font and segment properties. `language` is borrowed
// (nil for none); the plan keeps its own copy.
//
// `direction` must not be `.Invalid`: that is an assertion failure. Returns
// memory from `allocator`; free it with `shape_plan_destroy`.
shape_plan_make :: proc(
	font: ^read_fonts.Font,
	direction: Direction,
	script: Maybe(Script),
	language: ^Language,
	user_features: []Feature,
	allocator := context.allocator,
) -> Shape_Plan {
	shaping_font := shaper_font_make(font)
	return shape_plan_from_layout(
		shaper_font_layout(&shaping_font),
		direction,
		script,
		language,
		user_features,
		allocator,
	)
}

// Frees the plan's memory.
shape_plan_destroy :: proc(self: ^Shape_Plan) {
	if language, ok := self.language.?; ok {
		language_destroy(&language, self.allocator)
	}
	ot_map_destroy(&self.ot_map)
	aat_map_destroy(&self.aat_map)
	support.erased_destroy(&self.data)
	delete(self.user_features)
	self^ = {}
}

// `direction` must not be `.Invalid` (see `shape_plan_make`).
@(private)
shape_plan_from_layout :: proc(
	layout: Layout_Data,
	direction: Direction,
	script: Maybe(Script),
	language: ^Language,
	user_features: []Feature,
	allocator := context.allocator,
) -> Shape_Plan {
	assert(direction != .Invalid, "Direction must not be Invalid")
	planner := shape_planner_make(layout, direction, script, language, allocator)
	defer shape_planner_destroy(&planner)
	shape_planner_collect_features(&planner, user_features)
	return shape_planner_compile(&planner, user_features)
}

// The shaper's plan data as a `T`; `ok` is false if it has none, or one of
// another type.
@(private)
shape_plan_data :: proc "contextless" (self: ^Shape_Plan, $T: typeid) -> (data: ^T, ok: bool) {
	return support.erased_get(self.data, T)
}
