package mln_third_party_skrifa

// TrueType bytecode interpreter.
//
// An instruction returns a `read_fonts.Hint_Error_Kind`: nil is success.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Maximum number of instructions we will execute in `engine_run`. This
// is used to ensure termination of a hinting program.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/include/freetype/config/ftoption.h#L744>
@(private)
MAX_RUN_INSTRUCTIONS :: 1_000_000

// TrueType bytecode interpreter.
//
// It owns nothing: its programs, tables, zones and stack are the caller's.
@(private)
Engine :: struct {
	program:     Program_State,
	graphics:    Graphics_State,
	definitions: Definition_State,
	cvt:         Cvt,
	storage:     Storage,
	value_stack: Value_Stack,
	work_budget: Work_Budget,
	axis_count:  u16,
	coords:      []font_types.F2_Dot14, // Borrowed: valid until the program ends.
	cleartype:   Clear_Type_State,
}

@(private)
engine_make :: proc(
	cvt_len: int,
	program: Program_State,
	graphics: Retained_Graphics_State,
	definitions: Definition_State,
	cvt: Cvt,
	storage: Storage,
	value_stack: Value_Stack,
	twilight: Zone,
	glyph: Zone,
	axis_count: u16,
	coords: []font_types.F2_Dot14,
	is_composite: bool,
	cleartype: Clear_Type_State,
) -> Engine {
	point_count: Maybe(int)
	if len(glyph.points) != 0 {
		point_count = len(glyph.points)
	}
	graphics_state := graphics_state_default()
	graphics_state.retained = graphics
	graphics_state.zones = {
		.Twilight = twilight,
		.Glyph    = glyph,
	}
	graphics_state.is_composite = is_composite
	return {
		program = program,
		graphics = graphics_state,
		definitions = definitions,
		cvt = cvt,
		storage = storage,
		value_stack = value_stack,
		work_budget = work_budget_make(cvt_len, point_count),
		axis_count = axis_count,
		coords = coords,
		cleartype = cleartype,
	}
}

// Returns true while a glyph program moves points along the horizontal
// axis of native ClearType.
//
// ClearType has sixteen horizontal positions per pixel, and the
// interpreter has one. The interpreter approximates the finer grid by
// leaving the affected distances unrounded. This is computed on demand,
// so changes to the projection and freedom vectors or to `INSTCTRL`
// take effect immediately.
@(private)
engine_native_cleartype_x :: #force_inline proc(self: ^Engine) -> bool {
	return(
		clear_type_state_is_native_enhanced(self.cleartype) &&
		self.program.initial == .Glyph &&
		target_is_smooth(self.graphics.target) &&
		!self.graphics.backward_compatibility &&
		self.graphics.proj_vector.y == 0 &&
		self.graphics.freedom_vector.y == 0 \
	)
}

// Tracks budgets for control flow to limit execution time.
@(private)
Work_Budget :: struct {
	// Maximum number of times we can do backward jumps or
	// loop calls.
	loop_limit:     int,
	// Current number of backward jumps executed.
	backward_jumps: int,
	// Current number of loop call iterations executed.
	loop_calls:     int,
	// Counts number of instructions skipped when handling if/else conditions.
	skipped:        int,
}

@(private)
work_budget_make :: proc(cvt_len: int, point_count: Maybe(int)) -> Work_Budget {
	// Compute limits for loop calls and backward jumps.
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6955>
	loop_limit: int
	if count, ok := point_count.?; ok {
		loop_limit = max(count * 10, 50) + max(cvt_len / 10, 50)
	} else {
		loop_limit = 300 + 22 * cvt_len
	}
	// FreeType has two variables for neg_jump_counter_max and
	// loopcall_counter_max but sets them to the same value so
	// we'll just use a single limit.
	return {loop_limit = loop_limit}
}

@(private)
work_budget_reset :: proc(self: ^Work_Budget) {
	self.backward_jumps = 0
	self.loop_calls = 0
	self.skipped = 0
}

@(private)
work_budget_doing_backward_jump :: proc(self: ^Work_Budget) -> read_fonts.Hint_Error_Kind {
	self.backward_jumps += 1
	if self.backward_jumps > self.loop_limit {
		return read_fonts.Hint_Error_Kind_Exceeded_Execution_Budget{}
	}
	return nil
}

@(private)
work_budget_doing_loop_call :: proc(self: ^Work_Budget, count: int) -> read_fonts.Hint_Error_Kind {
	self.loop_calls += count
	if self.loop_calls > self.loop_limit {
		return read_fonts.Hint_Error_Kind_Exceeded_Execution_Budget{}
	}
	return nil
}

@(private)
work_budget_skipping_instruction :: proc(self: ^Work_Budget) -> read_fonts.Hint_Error_Kind {
	self.skipped += 1
	if self.skipped > MAX_RUN_INSTRUCTIONS {
		return read_fonts.Hint_Error_Kind_Exceeded_Execution_Budget{}
	}
	return nil
}
