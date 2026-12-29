package mln_third_party_skrifa

// Instance state for TrueType hinting: running the programs.
//
// `Hint_Instance` is declared in `outline_glyf_hint_instance.odin`.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Runs the font and control value programs for a size and location.
//
// The caller resolves `cleartype` because it depends on the font's
// settings at the size.
@(private)
hint_instance_reconfigure :: proc(
	self: ^Hint_Instance,
	tables: ^Hint_Tables,
	scale: i32,
	ppem: i32,
	target: Target,
	coords: []font_types.F2_Dot14,
	cleartype: Clear_Type_State,
) -> Maybe(read_fonts.Hint_Error) {
	hint_instance_setup(self, tables, scale, coords)
	self.cleartype = cleartype
	twilight_contours := [1]u16{u16(len(self.twilight_scaled))}
	twilight := Zone {
		original = self.twilight_original_scaled[:],
		points   = self.twilight_scaled[:],
		flags    = self.twilight_flags[:],
		contours = twilight_contours[:],
	}
	stack_buf := make([]i32, self.max_stack, self.cvt.allocator)
	defer delete(stack_buf, self.cvt.allocator)
	engine := engine_make(
		len(tables.cvt),
		program_state_make(tables.fpgm, tables.prep, nil, .Font),
		retained_graphics_state_make(scale, ppem, target),
		Definition_State {
			functions = Definition_Map_Writable(self.functions[:]),
			instructions = Definition_Map_Writable(self.instructions[:]),
		},
		Cvt(overlay_slice_make_writable(self.cvt[:])),
		Storage(overlay_slice_make_writable(self.storage[:])),
		Value_Stack{values = stack_buf},
		twilight,
		{},
		self.axis_count,
		coords,
		false,
		self.cleartype,
	)
	// Run the font program (fpgm)
	engine_run_program(&engine, .Font, false) or_return
	// Run the control value program (prep)
	engine_run_program(&engine, .Control_Value, false) or_return
	// Save the retained state from the CV program
	self.graphics = engine.graphics.retained
	return nil
}

// Returns true if we should actually apply hinting.
//
// The control value program can disable hinting completely. For an
// antialiased target, the ClearType `gasp` policy can also disable it.
@(private)
hint_instance_is_enabled :: proc(self: ^Hint_Instance) -> bool {
	if hint_instance_is_disabled_by_program(self) {
		return false
	}
	// A font that clears the ClearType grid fitting flag for this size is
	// asking not to be grid fit at all, whatever the antialiasing.
	if clear_type_state_is_native_enhanced(self.cleartype) &&
	   target_is_smooth(self.graphics.target) &&
	   !self.cleartype.policy.grid_fit {
		return false
	}
	return true
}

// Returns true if the control value program disabled hinting for the
// size.
//
// The program does this through bit 0 of the instruction control flags.
@(private)
hint_instance_is_disabled_by_program :: proc(self: ^Hint_Instance) -> bool {
	return self.graphics.instruct_control & 1 != 0
}

// Returns the dropout control left by the control value program.
//
// It applies to any glyph that does not set its own.
@(private)
hint_instance_dropout_control :: proc(self: ^Hint_Instance) -> read_fonts.Dropout_Control {
	return from_scan_state(self.graphics.scan_control, self.graphics.scan_type)
}

// Returns true if the horizontal offset of a composite component with
// `ROUND_XY_TO_GRID` should be rounded to a full pixel.
@(private)
hint_instance_round_composite_x_offset :: proc(self: ^Hint_Instance) -> bool {
	// ClearType positions components on a finer horizontal grid, which
	// the interpreter approximates by not rounding at all. Monochrome
	// rendering and hint reliant fonts keep the full pixel grid.
	return(
		self.cleartype.mode == .Enhanced &&
		(!target_is_smooth(self.graphics.target) || self.cleartype.is_hint_reliant) \
	)
}

// Returns true if backward compatibility mode has been activated
// by the hinter settings or the `prep` table.
@(private)
hint_instance_backward_compatibility :: proc(self: ^Hint_Instance) -> bool {
	// As the glyph program sets it up.
	if self.cleartype.is_hint_reliant {
		return false
	}
	if target_preserve_linear_metrics(self.graphics.target) {
		return true
	}
	return target_is_smooth(self.graphics.target) && self.graphics.instruct_control & 0x4 == 0
}

// Runs the glyph program and returns the dropout control it requests.
//
// A failing program is an error only when `is_pedantic` is set.
@(private)
hint_instance_hint :: proc(
	self: ^Hint_Instance,
	tables: ^Hint_Tables,
	outline: ^Hint_Outline,
	is_pedantic: bool,
) -> (
	dropout_control: read_fonts.Dropout_Control,
	err: Maybe(read_fonts.Hint_Error),
) {
	// Twilight zone
	twilight_count := len(outline.twilight_scaled)
	twilight_contours := [1]u16{u16(twilight_count)}
	// The caller sizes the outline's buffers for this instance.
	assert(len(outline.twilight_original_scaled) == len(self.twilight_original_scaled))
	copy(outline.twilight_original_scaled, self.twilight_original_scaled[:])
	assert(len(outline.twilight_scaled) == len(self.twilight_scaled))
	copy(outline.twilight_scaled, self.twilight_scaled[:])
	assert(len(outline.twilight_flags) == len(self.twilight_flags))
	copy(outline.twilight_flags, self.twilight_flags[:])
	twilight := Zone {
		original = outline.twilight_original_scaled,
		points   = outline.twilight_scaled,
		flags    = outline.twilight_flags,
		contours = twilight_contours[:],
	}
	// Glyph zone
	glyph := Zone {
		unscaled = outline.unscaled,
		original = outline.original_scaled,
		points   = outline.scaled,
		flags    = outline.flags,
		contours = outline.contours,
	}
	value_stack := Value_Stack {
		values      = outline.stack,
		is_pedantic = is_pedantic,
	}
	// The caller sizes the outline's buffers for this instance.
	cvt, cvt_err := overlay_slice_make(self.cvt[:], outline.cvt)
	assert(cvt_err == nil)
	storage, storage_err := overlay_slice_make(self.storage[:], outline.storage)
	assert(storage_err == nil)
	engine := engine_make(
		len(tables.cvt),
		program_state_make(tables.fpgm, tables.prep, outline.bytecode, .Glyph),
		self.graphics,
		Definition_State {
			functions = Definition_Map_Shared(self.functions[:]),
			instructions = Definition_Map_Shared(self.instructions[:]),
		},
		Cvt(cvt),
		Storage(storage),
		value_stack,
		twilight,
		glyph,
		self.axis_count,
		outline.coords,
		outline.is_composite,
		self.cleartype,
	)
	// A failure stops the outline only when hinting is pedantic.
	// Otherwise the glyph keeps whatever the program did before it
	// failed, including its dropout control and phantom points, as in
	// FreeType.
	if error, ok := engine_run_program(&engine, .Glyph, is_pedantic).?; ok && is_pedantic {
		error.glyph_id = outline.glyph_id
		return {}, error
	}
	// Scan conversion state is retained, so the glyph program may have
	// changed it from whatever the control value program left.
	retained := &engine.graphics.retained
	dropout_control = from_scan_state(retained.scan_control, retained.scan_type)
	// If we're not running in backward compatibility mode, capture
	// modified phantom points.
	if !engine.graphics.backward_compatibility {
		// A scaled outline ends with its four phantom points.
		for p, i in outline.scaled[len(outline.scaled) - 4:] {
			outline.phantom[i] = p
		}
	}
	return dropout_control, nil
}

// Captures limits, resizes buffers and scales the CVT.
@(private = "file")
hint_instance_setup :: proc(self: ^Hint_Instance, tables: ^Hint_Tables, scale: i32, coords: []font_types.F2_Dot14) {
	axis_count := tables.axis_count
	clear(&self.functions)
	resize(&self.functions, int(tables.max_function_defs))
	// Not cleared: the font program resets every definition as it starts.
	resize(&self.instructions, int(tables.max_instruction_defs))
	clear(&self.cvt)
	cvt := tables.cvt
	if cvar, ok := &tables.cvar.?; ok {
		// First accumulate all the deltas in 16.16
		resize(&self.cvt, len(cvt))
		_ = read_fonts.cvar_deltas(cvar, axis_count, coords, self.cvt[:])
		// Now add the base CVT values
		for &value, i in self.cvt {
			// Deltas are converted from 16.16 to 26.6
			// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttgxvar.c#L3822>
			delta := i32(font_types.fixed_to_f26dot6(font_types.Fixed(value)))
			base_value := i32(font_types.big_endian_get(cvt[i])) * 64
			value = base_value + delta
		}
	} else {
		// CVT values are converted to 26.6 on load
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttpload.c#L350>
		for value in cvt {
			append(&self.cvt, i32(font_types.big_endian_get(value)) * 64)
		}
	}
	// More weird scaling. This is due to the fact that CVT values are
	// already in 26.6
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttobjs.c#L996>
	cvt_scale := font_types.Fixed(scale >> 6)
	for &value in self.cvt {
		value = i32(font_types.fixed_mul(font_types.Fixed(value), cvt_scale))
	}
	clear(&self.storage)
	resize(&self.storage, int(tables.max_storage))
	max_twilight_points := int(tables.max_twilight_points)
	clear(&self.twilight_scaled)
	resize(&self.twilight_scaled, max_twilight_points)
	clear(&self.twilight_original_scaled)
	resize(&self.twilight_original_scaled, max_twilight_points)
	clear(&self.twilight_flags)
	resize(&self.twilight_flags, max_twilight_points)
	self.axis_count = axis_count
	self.max_stack = int(tables.max_stack_elements)
	self.graphics = retained_graphics_state_default()
}

when ODIN_TEST {
	// Enable instruct control bit 1 which effectively disables hinting.
	//
	// This mimics what the `prep` table might do for various configurations and
	// font sizes. Used for testing.
	@(private)
	hint_instance_simulate_prep_flag_suppress_hinting :: proc(self: ^Hint_Instance) {
		self.graphics.instruct_control |= 1
	}
}
