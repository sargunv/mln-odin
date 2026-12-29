package mln_third_party_skrifa

// TrueType hinting for a `Scaler_Font`: running the interpreter for a size and
// for a glyph.
//
// `True_Type_Hinter` and `Scratch_Lengths` are declared in
// `scaler_truetype.odin`.

import "base:intrinsics"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Returns the bytes a block needs for `scratch_lengths_carve` to succeed
// with an outline of `points` points.
@(private = "file")
scratch_lengths_packed_len :: proc(self: ^Scratch_Lengths, points: int) -> int {
	point := size_of(font_types.Point(font_types.F26_Dot6))
	return points * point +
		(self.stack + self.cvt + self.storage) * size_of(i32) +
		self.twilight * (2 * point + size_of(read_fonts.Point_Flags)) +
		// Seven slices are carved out, and each may need aligning.
		7 * align_of(font_types.Point(font_types.F26_Dot6))
}

// Splits `buf` into the slices a glyph program uses.
//
// `ok` is false if `buf` is shorter than `scratch_lengths_packed_len`.
@(private = "file")
scratch_lengths_carve :: proc(self: ^Scratch_Lengths, buf: []u8, points: int) -> (scratch: Hint_Scratch, ok: bool) {
	Point :: font_types.Point(font_types.F26_Dot6)
	rest := buf
	scratch.original_scaled, rest = read_fonts.take_slice(Point, rest, points) or_return
	scratch.twilight_scaled, rest = read_fonts.take_slice(Point, rest, self.twilight) or_return
	scratch.twilight_original_scaled, rest = read_fonts.take_slice(Point, rest, self.twilight) or_return
	scratch.stack, rest = read_fonts.take_slice(i32, rest, self.stack) or_return
	scratch.cvt, rest = read_fonts.take_slice(i32, rest, self.cvt) or_return
	scratch.storage, rest = read_fonts.take_slice(i32, rest, self.storage) or_return
	scratch.twilight_flags, _ = read_fonts.take_slice(read_fonts.Point_Flags, rest, self.twilight) or_return
	return scratch, true
}

// The working memory for a glyph program, carved from the caller's block.
//
// Everything a glyph program may write lives here rather than in the
// hinter, so drawing leaves the hinter unchanged.
@(private = "file")
Hint_Scratch :: struct {
	// The scaled points before hinting moved them.
	original_scaled:          []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the draw returns.
	stack:                    []i32, // Borrowed: valid until the draw returns.
	cvt:                      []i32, // Borrowed: valid until the draw returns.
	storage:                  []i32, // Borrowed: valid until the draw returns.
	twilight_scaled:          []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the draw returns.
	twilight_original_scaled: []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the draw returns.
	twilight_flags:           []read_fonts.Point_Flags, // Borrowed: valid until the draw returns.
}

// Runs the font and control value programs for `font` at `ppem`.
@(private)
true_type_hinter_reconfigure :: proc(
	self: ^True_Type_Hinter,
	font: ^read_fonts.Font,
	ppem: f32,
	hinting: Hint_Options,
) -> Scale_Error {
	// The font may be another one than last time. Finding its programs
	// only borrows slices of tables the font already holds.
	host := read_fonts._table_cache_host(font)
	if host == nil {
		return scale_error_from_error(.Missing_Resource)
	}
	previous := self.tables_cart
	self.tables = hint_tables(host)
	self.tables_cart = host
	support.arc_release(previous)
	tables := read_fonts.font_tables(font)
	units_per_em := read_fonts.font_units_per_em(font)
	// Bit 3 of head.flags asks for whole pixel sizes, in which case the
	// size is rounded before hinting, as FreeType does.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttobjs.c#L1424>
	fractional_sizes := true
	if head, err := read_fonts.table_provider_head(tables); err == nil {
		fractional_sizes = .Force_Integer_Ppem not_in read_fonts.head_flags(&head)
	}
	requested_ppem := ppem
	ppem := ppem
	if !fractional_sizes {
		ppem = font_types.f26_dot6_to_f32(font_types.f26_dot6_round(font_types.f26_dot6_from_f64(f64(ppem))))
	}
	scale := read_fonts.outline_scale26_dot6_make(ppem, units_per_em)
	scale_bits := i32(scale.scale)
	// The size the MPPEM instruction reports is rounded in fixed point,
	// as FreeType rounds it.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/base/ftobjs.c#L3349>
	scaled_em := font_types.fixed_mul(font_types.Fixed(scale_bits), font_types.Fixed(i32(units_per_em)))
	rounded_ppem := (i32(scaled_em) + 32) >> 6
	policy := raster_policy_resolve(tables, u16(clamp(rounded_ppem, 0, i32(max(u16)))))
	mode := Clear_Type.Classic if hinting.classic_cleartype else Clear_Type.Enhanced
	cleartype := clear_type_state_make(mode, read_fonts.font_is_hint_reliant(font), policy)
	hint_error := hint_instance_reconfigure(
		&self.instance,
		&self.tables,
		scale_bits,
		rounded_ppem,
		hint_options_outline_target(hinting),
		read_fonts.font_normalized_coords(font),
		cleartype,
	)
	if error, ok := hint_error.?; ok {
		return Scale_Error_Hinting(error)
	}
	self.scale = scale
	self.ppem = ppem
	self.pedantic = hinting.pedantic
	self.hdmx_widths = nil
	reads_hdmx := true
	hdmx_ppem := rounded_ppem
	if hinting.classic_cleartype {
		// The classic behavior takes advances from `hdmx` only at a
		// requested size that is a whole number of pixels, for a fixed
		// pitch font too.
		size := support.saturating_cast(u8, requested_ppem)
		reads_hdmx = f32(size) == requested_ppem
		hdmx_ppem = i32(size)
	} else {
		// FreeType never takes advances from `hdmx` for a fixed pitch
		// font.
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/a5877f48fff8dd6cf8d53c505ce055499376aee2/src/truetype/ttgload.c#L2324>
		if post, err := read_fonts.table_provider_post(tables); err == nil {
			reads_hdmx = read_fonts.post_is_fixed_pitch(&post) == 0
		}
	}
	if reads_hdmx {
		if widths, ok := hdmx_widths(tables, hdmx_ppem); ok {
			self.hdmx_widths = widths
		}
	}
	self.scratch_lengths = Scratch_Lengths {
		stack    = int(self.tables.max_stack_elements),
		cvt      = len(self.tables.cvt),
		storage  = int(self.tables.max_storage),
		twilight = int(self.tables.max_twilight_points),
	}
	return nil
}

// Returns true if glyphs are hinted at this size.
//
// The control value program or the `gasp` table can disable hinting
// for a size.
@(private)
true_type_hinter_is_enabled :: proc(self: ^True_Type_Hinter) -> bool {
	return self.scale != nil && hint_instance_is_enabled(&self.instance)
}

// Returns the size for an unhinted draw when the control value program
// disabled hinting.
//
// This is the interpreter's size, because FreeType chooses its scale
// before it reads the program's flag. Returns nil when hinting is on
// or when the `gasp` table disabled it. FreeType checks `gasp` before
// choosing a scale, so it draws at the requested size.
@(private)
true_type_hinter_program_unhinted_ppem :: proc(self: ^True_Type_Hinter) -> Maybe(f32) {
	if self.scale != nil && hint_instance_is_disabled_by_program(&self.instance) {
		return self.ppem
	}
	return nil
}

// Returns the bytes of working memory needed to draw `outline`.
//
// This covers the loader's buffers and the interpreter's.
@(private)
true_type_hinter_required_memory_size :: proc(self: ^True_Type_Hinter, outline: ^read_fonts.Glyf_Glyph) -> int {
	lengths := read_fonts.outline_plan_buffer_lengths(&outline.plan, read_fonts.Outline_Scale26_Dot6)
	return(
		read_fonts.buffer_lengths_packed_len(&lengths, read_fonts.Outline_Scale26_Dot6) +
		scratch_lengths_packed_len(&self.scratch_lengths, int(lengths.points)) \
	)
}

// What `true_type_hinter_draw` draws in scratch memory.
@(private = "file")
True_Type_Hinter_Draw_Env :: struct {
	self:    ^True_Type_Hinter,
	outline: ^read_fonts.Glyf_Glyph,
	sink:    ^read_fonts.Path_Sink,
}

// What drawing in scratch memory returns.
@(private = "file")
Drawn_Metrics_Result :: struct {
	value: read_fonts.Drawn_Metrics,
	err:   Scale_Error,
}

// Draws `outline` hinted into `sink`, with the caller's `memory` or, for
// nil, with scratch memory of the size it needs.
@(private)
true_type_hinter_draw :: proc(
	self: ^True_Type_Hinter,
	outline: ^read_fonts.Glyf_Glyph,
	memory: Maybe([]u8),
	sink: ^read_fonts.Path_Sink,
) -> (
	metrics: read_fonts.Drawn_Metrics,
	err: Scale_Error,
) {
	if buf, ok := memory.?; ok {
		return true_type_hinter_draw_in(self, outline, buf, sink)
	}
	env := True_Type_Hinter_Draw_Env{self, outline, sink}
	size := true_type_hinter_required_memory_size(self, outline)
	drawn := read_fonts.with_scratch(size, proc(buf: []u8, e: ^True_Type_Hinter_Draw_Env) -> Drawn_Metrics_Result {
			value, draw_err := true_type_hinter_draw_in(e.self, e.outline, buf, e.sink)
			return {value, draw_err}
		}, &env)
	return drawn.value, drawn.err
}

@(private = "file")
true_type_hinter_draw_in :: proc(
	self: ^True_Type_Hinter,
	outline: ^read_fonts.Glyf_Glyph,
	buf: []u8,
	sink: ^read_fonts.Path_Sink,
) -> (
	metrics: read_fonts.Drawn_Metrics,
	err: Scale_Error,
) {
	scale, configured := &self.scale.?
	if self.tables_cart == nil || !configured {
		return {}, scale_error_from_error(.Missing_Resource)
	}
	insufficient := Scale_Error_Insufficient_Memory {
		required = true_type_hinter_required_memory_size(self, outline),
		supplied = len(buf),
	}
	font := outline.context_.font
	plan := &outline.plan
	lengths := read_fonts.outline_plan_buffer_lengths(plan, read_fonts.Outline_Scale26_Dot6)
	loader_len := read_fonts.buffer_lengths_packed_len(&lengths, read_fonts.Outline_Scale26_Dot6)
	if len(buf) < loader_len {
		return {}, insufficient
	}
	loader_buf, rest := buf[:loader_len], buf[loader_len:]
	buffers, buffers_err := read_fonts.buffers_from_bytes(font_types.F26_Dot6, font_types.Fixed, loader_buf, &lengths)
	if buffers_err == .Insufficient_Memory {
		return {}, insufficient
	}
	scale_error_from_error(buffers_err) or_return
	scratch, carved := scratch_lengths_carve(&self.scratch_lengths, rest, int(lengths.points))
	if !carved {
		return {}, insufficient
	}
	hinter := Font_Hinter {
		hinter = {vtable = &font_hinter_vtable},
		instance = &self.instance,
		tables = &self.tables,
		scratch = scratch,
		pedantic = self.pedantic,
		// A glyph with no instructions of its own keeps what the control
		// value program chose.
		dropout_control = hint_instance_dropout_control(&self.instance),
	}
	ctx := read_fonts.font_outline_context(font)
	loaded, load_err := read_fonts.outline_plan_load(plan, &ctx.outline_context, scale, buffers, &hinter.hinter)
	if load_err != .None {
		if error, ok := hinter.error.?; ok {
			return {}, Scale_Error_Hinting(error)
		}
		if load_err == .Insufficient_Memory {
			return {}, insufficient
		}
		return {}, scale_error_from_error(load_err)
	}
	// FreeType takes the advance from hdmx when hinting outside backward
	// compatibility mode, as the control value program left it; a glyph
	// program that changes the mode does so after the choice is made.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/a5877f48fff8dd6cf8d53c505ce055499376aee2/src/truetype/ttgload.c#L2321>
	advance := read_fonts.outline_ref_adjusted_advance_width(&loaded)
	if !hint_instance_backward_compatibility(&self.instance) {
		if width, ok := true_type_hinter_hdmx_width(self, read_fonts.font_tables(font), outline.plan.glyph); ok {
			advance = font_types.f26_dot6_from_i32(width)
		}
	}
	if !read_fonts.outline_ref_to_path(&loaded, .Scan_Backward, sink) {
		return {}, scale_error_from_error(.Malformed)
	}
	metrics = read_fonts.DRAWN_METRICS_DEFAULT
	// A hinted advance is rounded, as FreeType rounds it.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/base/ftobjs.c#L889>
	metrics.h_advance = font_types.f26_dot6_to_f32(font_types.f26_dot6_round(advance))
	metrics.x_bearing = font_types.f26_dot6_to_f32(read_fonts.outline_ref_adjusted_lsb(&loaded))
	metrics.has_overlaps = plan.has_overlaps
	metrics.dropout_control = hinter.dropout_control
	return metrics, nil
}

// Returns the `hdmx` advance for `glyph` at the size, if any.
@(private = "file")
true_type_hinter_hdmx_width :: proc(
	self: ^True_Type_Hinter,
	tables: ^read_fonts.Tables,
	glyph: font_types.Glyph_Id,
) -> (
	width: i32,
	ok: bool,
) {
	data := read_fonts.tables_hdmx_data(tables) or_return
	range := self.hdmx_widths.? or_return
	if range.start > range.end || range.end > len(data) {
		return 0, false
	}
	widths := data[range.start:range.end]
	index := int(glyph)
	if index >= len(widths) {
		return 0, false
	}
	return i32(widths[index]), true
}

// The interpreter attached to the loader's hook for one draw.
//
// Holds the per glyph working memory that the zone does not hold.
@(private = "file")
Font_Hinter :: struct {
	hinter:          read_fonts.Hinter(font_types.F26_Dot6),
	instance:        ^Hint_Instance, // Borrowed: valid until the draw returns.
	tables:          ^Hint_Tables, // Borrowed: valid until the draw returns.
	scratch:         Hint_Scratch,
	pedantic:        bool,
	dropout_control: read_fonts.Dropout_Control,
	// The failure of a glyph program, kept because the load reports only
	// its kind.
	error:           Maybe(read_fonts.Hint_Error),
}

@(private = "file", rodata)
font_hinter_vtable := read_fonts.Hinter_VTable(font_types.F26_Dot6) {
	backward_compatibility   = font_hinter_backward_compatibility,
	round_composite_x_offset = font_hinter_round_composite_x_offset,
	hint                     = font_hinter_hint,
}

@(private = "file")
font_hinter_backward_compatibility :: proc(hinter: ^read_fonts.Hinter(font_types.F26_Dot6)) -> bool {
	self := container_of(hinter, Font_Hinter, "hinter")
	return hint_instance_backward_compatibility(self.instance)
}

@(private = "file")
font_hinter_round_composite_x_offset :: proc(hinter: ^read_fonts.Hinter(font_types.F26_Dot6)) -> bool {
	self := container_of(hinter, Font_Hinter, "hinter")
	return hint_instance_round_composite_x_offset(self.instance)
}

@(private = "file")
font_hinter_hint :: proc(
	hinter: ^read_fonts.Hinter(font_types.F26_Dot6),
	zone: ^read_fonts.Glyph_Zone(font_types.F26_Dot6),
) -> Maybe(read_fonts.Hint_Error) {
	self := container_of(hinter, Font_Hinter, "hinter")
	// The zone hands over the unhinted scaled outline, so the originals are a
	// copy taken on entry. Except for the phantom points: `points` carries them
	// rounded for the interpreter to work on, while the original outline keeps
	// them unrounded, which `phantom` still has.
	//
	// A zone never has more points than the plan counted, nor fewer than the
	// phantom ones.
	original_scaled := self.scratch.original_scaled[:len(zone.points)]
	copy(original_scaled, zone.points)
	phantom_start := len(original_scaled) - read_fonts.PHANTOM_POINT_COUNT
	copy(original_scaled[phantom_start:], zone.phantom[:])
	input := Hint_Outline {
		glyph_id                 = zone.glyph,
		unscaled                 = zone.unscaled,
		scaled                   = zone.points,
		original_scaled          = original_scaled,
		flags                    = zone.flags,
		contours                 = zone.contours,
		bytecode                 = zone.bytecode,
		phantom                  = zone.phantom[:],
		stack                    = self.scratch.stack,
		cvt                      = self.scratch.cvt,
		storage                  = self.scratch.storage,
		twilight_scaled          = self.scratch.twilight_scaled,
		twilight_original_scaled = self.scratch.twilight_original_scaled,
		twilight_flags           = self.scratch.twilight_flags,
		is_composite             = zone.is_composite,
		coords                   = zone.coords,
	}
	dropout_control, err := hint_instance_hint(self.instance, self.tables, &input, self.pedantic)
	if err != nil {
		// Only a pedantic hinter reports a failing program.
		self.error = err
		return err
	}
	self.dropout_control = dropout_control
	return nil
}

// Returns the tables the interpreter reads from `tables`, which the result
// borrows.
@(private)
hint_tables :: proc(tables: ^read_fonts.Tables) -> Hint_Tables {
	// A table that is missing or cannot be read counts as empty, and a field of
	// `maxp` that the font lacks as 0.
	result: Hint_Tables
	result.fpgm = read_fonts.table_provider_fpgm(tables) or_else nil
	result.prep = read_fonts.table_provider_prep(tables) or_else nil
	result.cvt = read_fonts.table_provider_cvt(tables) or_else nil
	if cvar, err := read_fonts.table_provider_cvar(tables); err == nil {
		result.cvar = cvar
	}
	if maxp, err := read_fonts.table_provider_selected_maxp(tables); err == nil {
		result.max_function_defs = read_fonts.selected_maxp_max_function_defs(&maxp) or_else 0
		result.max_instruction_defs = read_fonts.selected_maxp_max_instruction_defs(&maxp) or_else 0
		result.max_twilight_points = read_fonts.selected_maxp_max_twilight_points(&maxp) or_else 0
		result.max_stack_elements = read_fonts.selected_maxp_max_stack_elements(&maxp) or_else 0
		result.max_storage = read_fonts.selected_maxp_max_storage(&maxp) or_else 0
	}
	// Four more for the phantom points, as FreeType reserves.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttobjs.c#L1188>
	result.max_twilight_points = intrinsics.saturating_add(result.max_twilight_points, 4)
	// Thirty two more, FreeType's allowance for buggy fonts.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/truetype/ttinterp.c#L356>
	result.max_stack_elements = intrinsics.saturating_add(result.max_stack_elements, 32)
	if fvar, err := read_fonts.table_provider_fvar(tables); err == nil {
		result.axis_count = read_fonts.fvar_axis_count(&fvar)
	}
	return result
}

// Returns true if FreeType would run the interpreter for `tables` rather
// than the automatic hinter.
//
// This is the case when the font has glyph instructions, or a font or
// control value program.
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/base/ftobjs.c#L1001>
@(private)
prefer_interpreter :: proc(tables: ^read_fonts.Tables) -> bool {
	if maxp, err := read_fonts.table_provider_selected_maxp(tables); err == nil {
		if size, ok := read_fonts.selected_maxp_max_size_of_instructions(&maxp); ok && size != 0 {
			return true
		}
	}
	if fpgm := read_fonts.table_provider_fpgm(tables) or_else nil; len(fpgm) != 0 {
		return true
	}
	prep := read_fonts.table_provider_prep(tables) or_else nil
	return len(prep) != 0
}

// Returns the byte range of the widths in the `hdmx` record for `ppem`, if
// any.
//
// Only a whole size that fits in a byte has a record.
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttgload.c#L1996>
@(private = "file")
hdmx_widths :: proc(tables: ^read_fonts.Tables, ppem: i32) -> (range: support.Range(int), ok: bool) {
	// FreeType looks the record up by the size rounded to a whole pixel,
	// the one MPPEM reports, so a fractional size still finds its record.
	size := support.try_int_cast(u8, ppem) or_return
	data := read_fonts.tables_hdmx_data(tables) or_return
	hdmx, err := read_fonts.table_provider_hdmx(tables)
	if err != nil {
		return {}, false
	}
	record := read_fonts.hdmx_record_for_size(&hdmx, size) or_return
	widths := record.widths
	// The record borrows the same bytes, so its position is an offset.
	from, base := uintptr(raw_data(widths)), uintptr(raw_data(data))
	if from < base {
		return {}, false
	}
	start := int(from - base)
	end := start + len(widths)
	if end > len(data) {
		return {}, false
	}
	return {start, end}, true
}
