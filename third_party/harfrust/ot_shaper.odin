package mln_third_party_harfrust

// The script shapers' shared types and the default shaper tables; the
// per-script shapers are ot_shaper_<script>.odin and `categorize` is
// ot_shaper_2.odin.

import "mln:support"
import font_types "mln:third_party/font_types"

@(private)
GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR :: Buffer_Var_Shape {
	width     = size_of(u8),
	var_index = 2,
	index     = 2,
}

@(private)
glyph_info_ot_shaper_var_u8_category :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	bytes := (^[4]u8)(&self.vars[GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR.var_index - 1])
	return bytes[GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR.index]
}

@(private)
glyph_info_set_ot_shaper_var_u8_category :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	bytes := (^[4]u8)(&self.vars[GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR.var_index - 1])
	bytes[GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR.index] = value
}

@(private)
GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR :: Buffer_Var_Shape {
	width     = size_of(u8),
	var_index = 2,
	index     = 3,
}

@(private)
glyph_info_ot_shaper_var_u8_auxiliary :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	bytes := (^[4]u8)(&self.vars[GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR.var_index - 1])
	return bytes[GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR.index]
}

@(private)
glyph_info_set_ot_shaper_var_u8_auxiliary :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	bytes := (^[4]u8)(&self.vars[GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR.var_index - 1])
	bytes[GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR.index] = value
}

@(private)
MAX_COMBINING_MARKS :: 32

@(private)
Zero_Width_Marks :: enum u8 {
	None,
	By_Gdef_Early,
	By_Gdef_Late,
}

// `ok` is false when `ab` has no decomposition.
@(private)
Decompose_Fn :: #type proc(ctx: ^Normalize_Context, ab: Codepoint) -> (a: Codepoint, b: Codepoint, ok: bool)
// `ok` is false when the two do not compose.
@(private)
Compose_Fn :: #type proc(ctx: ^Normalize_Context, a: Codepoint, b: Codepoint) -> (ab: Codepoint, ok: bool)

// A script shaper's hooks. Every proc field is optional: nil for a step the
// script does not have. The tables are static and shapers are borrowed from
// them.
@(private)
Ot_Shaper :: struct {
	// Called during `shape_plan()`.
	// Shapers should use plan.map to add their features and callbacks.
	collect_features:         proc(planner: ^Shape_Planner),
	// Called during `shape_plan()`.
	// Shapers should use plan.map to override features and add callbacks after
	// common features are added.
	override_features:        proc(planner: ^Shape_Planner),
	// Called at the end of `shape_plan()`.
	// Whatever shapers return will be accessible through `plan.data()` later.
	create_data:              proc(plan: ^Shape_Plan) -> support.Erased,
	// Called during `shape()`.
	// Shapers can use to modify text before shaping starts. `ok` is false when
	// an index fell outside the buffer.
	preprocess_text:          proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (ok: bool),
	// Called during `shape()`.
	// Shapers can use to modify text before shaping starts.
	postprocess_glyphs:       proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer),
	// How to normalize.
	normalization_preference: Normalization_Mode,
	// Called during `shape()`'s normalization.
	decompose:                Decompose_Fn,
	// Called during `shape()`'s normalization.
	compose:                  Compose_Fn,
	// Called during `shape()`.
	// Shapers should use map to get feature masks and set on buffer.
	// Shapers may NOT modify characters.
	setup_masks:              proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer),
	// If not `nil`, then must match found GPOS script tag for
	// GPOS to be applied.  Otherwise, fallback positioning will be used.
	gpos_tag:                 Maybe(font_types.Tag),
	// Called during `shape()`.
	// Shapers can use to modify ordering of combining marks.
	reorder_marks:            proc(plan: ^Shape_Plan, buffer: ^Buffer, start: int, end: int),
	// If and when to zero-width marks.
	zero_width_marks:         Zero_Width_Marks,
	// Whether to use fallback mark positioning.
	fallback_position:        bool,
}

@(private, rodata)
default_shaper := Ot_Shaper {
	normalization_preference = .Auto,
	zero_width_marks         = .By_Gdef_Late,
	fallback_position        = true,
}

// Same as default but no mark advance zeroing / fallback positioning.
// Dumbest shaper ever, basically.
@(private, rodata)
dumber_shaper := Ot_Shaper {
	normalization_preference = .Auto,
	zero_width_marks         = .None,
}
