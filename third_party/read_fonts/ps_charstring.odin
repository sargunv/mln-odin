package mln_third_party_read_fonts

// Parsing and evaluation of charstrings.
//
// `Charstring_Context` and `Command_Sink` are interfaces: an implementation
// embeds one and finds itself from it with `container_of`, and callers borrow
// the pointer. A sink adapter (`Charstring_Transform_Sink`, `Nop_Filter_Sink`,
// `Path_Command_Sink`) borrows the sink that it forwards to.

import font_types "mln:third_party/font_types"

// Maximum nesting depth for subroutine calls.
//
// See "Appendix B Type 2 Charstring Implementation Limits" at
// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=33>
NESTING_DEPTH_LIMIT :: u32(10)

// Maximum number of operations that can be processed during charstring
// evaluation.
//
// HarfBuzz limits this to 200,000
// (<https://github.com/harfbuzz/harfbuzz/blob/a6357ca3f7e73165ba8b201b65f1130059e34255/src/hb-limits.hh#L108>)
// and threat analysis suggested 2,000,000 so a value of 1,000,000
// was chosen to match our instruction limit for the TrueType interpreter.
//
// FreeType only limits depth, not number of operations.
@(private)
MAX_OPERATIONS :: u32(1_000_000)

// Size of the transient array that `put` and `get` address.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psfont.h#L59>
@(private = "file")
STORAGE_SIZE :: 32

// The number of elements that the `BuildCharArray` of a multiple master font
// reserves on first use.
@(private = "file")
INLINE_BUILD_CHAR_LEN :: 32

// The type of a PostScript charstring.
Charstring_Kind :: enum u8 {
	// Type1 charstring.
	//
	// See reference at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf>.
	Type1,
	// Type2 charstring.
	//
	// See reference at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf>.
	Type2,
}

// What a charstring needs to be evaluated: its kind, the subroutines and the
// accented characters' parts.
Charstring_Context :: struct {
	vtable: ^Charstring_Context_VTable,
}

Charstring_Context_VTable :: struct {
	// Returns the type of the charstring.
	kind:            proc(ctx: ^Charstring_Context) -> Charstring_Kind,
	// Returns the base and accent charstrings for the `seac` (standard
	// encoded accented character) operator.
	seac_components: proc(
		ctx: ^Charstring_Context,
		base_code: i32,
		accent_code: i32,
	) -> (
		components: [2][]u8,
		err: Error,
	),
	// Returns the charstring for the global subroutine at the given index as
	// encoded in the calling charstring.
	global_subr:     proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error),
	// Returns the charstring for the local subroutine at the given index as
	// encoded in the calling charstring.
	subr:            proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error),
	// Returns the current active weight vector for a multiple master font. nil:
	// an empty vector.
	weight_vector:   proc(ctx: ^Charstring_Context) -> []font_types.Fixed,
	// Returns the number of elements in the `BuildCharArray` of a multiple
	// master font, which othersubrs read and write. nil: 0.
	build_char_len:  proc(ctx: ^Charstring_Context) -> int,
}

// Returns the type of the charstring.
charstring_context_kind :: proc(ctx: ^Charstring_Context) -> Charstring_Kind {
	return ctx.vtable.kind(ctx)
}

// Returns the base and accent charstrings for the `seac` (standard
// encoded accented character) operator. The charstrings borrow the
// context's data.
charstring_context_seac_components :: proc(
	ctx: ^Charstring_Context,
	base_code: i32,
	accent_code: i32,
) -> (
	components: [2][]u8,
	err: Error,
) {
	return ctx.vtable.seac_components(ctx, base_code, accent_code)
}

// Returns the charstring for the global subroutine at the given index as
// encoded in the calling charstring.
charstring_context_global_subr :: proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error) {
	return ctx.vtable.global_subr(ctx, index)
}

// Returns the charstring for the local subroutine at the given index as
// encoded in the calling charstring.
charstring_context_subr :: proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error) {
	return ctx.vtable.subr(ctx, index)
}

// Returns the current active weight vector for a multiple master font.
charstring_context_weight_vector :: proc(ctx: ^Charstring_Context) -> []font_types.Fixed {
	if ctx.vtable.weight_vector == nil {
		return {}
	}
	return ctx.vtable.weight_vector(ctx)
}

// Returns the number of elements in the `BuildCharArray` of a multiple
// master font, which othersubrs read and write.
charstring_context_build_char_len :: proc(ctx: ^Charstring_Context) -> int {
	if ctx.vtable.build_char_len == nil {
		return 0
	}
	return ctx.vtable.build_char_len(ctx)
}

// The context of a CFF or CFF2 font's charstrings.
Cff_Charstring_Context :: struct {
	charstring_context: Charstring_Context,
	cff_data:           []u8, // Borrowed: valid until the font data is freed.
	charstrings:        ^Cff_Index, // Borrowed: valid while this context is used.
	global_subrs:       ^Cff_Index, // Borrowed: valid while this context is used.
	subrs:              ^Cff_Index, // Borrowed: valid while this context is used.
}

// The context over `cff_blob` and its charstrings, global subroutines and local
// subroutines. The context borrows all four.
cff_charstring_context_make :: proc(
	cff_blob: []u8,
	charstrings: ^Cff_Index,
	global_subrs: ^Cff_Index,
	subrs: ^Cff_Index,
) -> Cff_Charstring_Context {
	return {
		charstring_context = {vtable = &cff_charstring_context_vtable},
		cff_data = cff_blob,
		charstrings = charstrings,
		global_subrs = global_subrs,
		subrs = subrs,
	}
}

@(private = "file", rodata)
cff_charstring_context_vtable := Charstring_Context_VTable {
	kind            = cff_charstring_context_kind,
	seac_components = cff_charstring_context_seac_components,
	global_subr     = cff_charstring_context_global_subr,
	subr            = cff_charstring_context_subr,
}

@(private = "file")
cff_charstring_context_kind :: proc(ctx: ^Charstring_Context) -> Charstring_Kind {
	return .Type2
}

@(private = "file")
cff_charstring_context_seac_components :: proc(
	ctx: ^Charstring_Context,
	base_code: i32,
	accent_code: i32,
) -> (
	components: [2][]u8,
	err: Error,
) {
	self := container_of(ctx, Cff_Charstring_Context, "charstring_context")
	cff, read_err := font_read_read(Cff, Font_Data{self.cff_data})
	error_from_read_error(read_err) or_return
	charset, has_charset := cff_charset(&cff, 0)
	if !has_charset {
		charset, has_charset = charset_make(Font_Data{}, 0, cff_index_count(self.charstrings))
	}
	if !has_charset {
		return {}, .Missing_Resource
	}
	seac_to_gid :: proc(charset: ^Charset, code: i32) -> (gid: font_types.Glyph_Id, ok: bool) {
		if code < 0 || code > 255 {
			return
		}
		return charset_glyph_id(charset, Sid(standard_encoding[code]))
	}
	accent_gid, accent_ok := seac_to_gid(&charset, accent_code)
	if !accent_ok {
		return {}, .Invalid_Operation
	}
	base_gid, base_ok := seac_to_gid(&charset, base_code)
	if !base_ok {
		return {}, .Invalid_Operation
	}
	accent_charstring, accent_cs_ok := cff_index_get(self.charstrings, int(accent_gid))
	if !accent_cs_ok {
		return {}, .Malformed
	}
	base_charstring, base_cs_ok := cff_index_get(self.charstrings, int(base_gid))
	if !base_cs_ok {
		return {}, .Malformed
	}
	return {base_charstring, accent_charstring}, .None
}

@(private = "file")
cff_charstring_context_global_subr :: proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error) {
	self := container_of(ctx, Cff_Charstring_Context, "charstring_context")
	// A negative sum is an index no INDEX has.
	ix := index + cff_index_subr_bias(self.global_subrs)
	if ix < 0 {
		return nil, .Malformed
	}
	subr, ok := cff_index_get(self.global_subrs, int(ix))
	if !ok {
		return nil, .Malformed
	}
	return subr, .None
}

@(private = "file")
cff_charstring_context_subr :: proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error) {
	self := container_of(ctx, Cff_Charstring_Context, "charstring_context")
	ix := index + cff_index_subr_bias(self.subrs)
	if ix < 0 {
		return nil, .Malformed
	}
	subr, ok := cff_index_get(self.subrs, int(ix))
	if !ok {
		return nil, .Malformed
	}
	return subr, .None
}

// Processes the commands resulting from charstring evaluation.
//
// During processing, the path construction operators (see "4.1 Path
// Construction Operators" at
// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=15>)
// are simplified into the basic move, line, curve and close commands.
//
// This also has optional callbacks for processing hint operators. See "4.3 Hint
// Operators" at
// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=21>
// for more detail.
Command_Sink :: struct {
	vtable: ^Command_Sink_VTable,
}

Command_Sink_VTable :: struct {
	// Path construction operators.
	move_to:      proc(sink: ^Command_Sink, x, y: font_types.Fixed),
	line_to:      proc(sink: ^Command_Sink, x, y: font_types.Fixed),
	curve_to:     proc(sink: ^Command_Sink, cx0, cy0, cx1, cy1, x, y: font_types.Fixed),
	close:        proc(sink: ^Command_Sink),
	// Hint operators.
	// Horizontal stem hint at `y` with height `dy`. nil: does nothing.
	hstem:        proc(sink: ^Command_Sink, y, dy: font_types.Fixed),
	// Vertical stem hint at `x` with width `dx`. nil: does nothing.
	vstem:        proc(sink: ^Command_Sink, x, dx: font_types.Fixed),
	// Bitmask defining the hints that should be made active for the
	// commands that follow. nil: does nothing.
	hint_mask:    proc(sink: ^Command_Sink, mask: []u8),
	// Bitmask defining the counter hints that should be made active for the
	// commands that follow. nil: does nothing.
	counter_mask: proc(sink: ^Command_Sink, mask: []u8),
	// Clear accumulated stem hints and all data derived from them. nil: does
	// nothing.
	clear_hints:  proc(sink: ^Command_Sink),
	// Called when charstring evaluation is complete. nil: does nothing.
	finish:       proc(sink: ^Command_Sink),
}

command_sink_move_to :: #force_inline proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	sink.vtable.move_to(sink, x, y)
}

command_sink_line_to :: #force_inline proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	sink.vtable.line_to(sink, x, y)
}

command_sink_curve_to :: #force_inline proc(sink: ^Command_Sink, cx0, cy0, cx1, cy1, x, y: font_types.Fixed) {
	sink.vtable.curve_to(sink, cx0, cy0, cx1, cy1, x, y)
}

command_sink_close :: #force_inline proc(sink: ^Command_Sink) {
	sink.vtable.close(sink)
}

// Horizontal stem hint at `y` with height `dy`.
command_sink_hstem :: #force_inline proc(sink: ^Command_Sink, y, dy: font_types.Fixed) {
	if sink.vtable.hstem != nil {
		sink.vtable.hstem(sink, y, dy)
	}
}

// Vertical stem hint at `x` with width `dx`.
command_sink_vstem :: #force_inline proc(sink: ^Command_Sink, x, dx: font_types.Fixed) {
	if sink.vtable.vstem != nil {
		sink.vtable.vstem(sink, x, dx)
	}
}

// Bitmask defining the hints that should be made active for the
// commands that follow.
command_sink_hint_mask :: #force_inline proc(sink: ^Command_Sink, mask: []u8) {
	if sink.vtable.hint_mask != nil {
		sink.vtable.hint_mask(sink, mask)
	}
}

// Bitmask defining the counter hints that should be made active for the
// commands that follow.
command_sink_counter_mask :: #force_inline proc(sink: ^Command_Sink, mask: []u8) {
	if sink.vtable.counter_mask != nil {
		sink.vtable.counter_mask(sink, mask)
	}
}

// Clear accumulated stem hints and all data derived from them.
command_sink_clear_hints :: #force_inline proc(sink: ^Command_Sink) {
	if sink.vtable.clear_hints != nil {
		sink.vtable.clear_hints(sink)
	}
}

// Called when charstring evaluation is complete.
command_sink_finish :: #force_inline proc(sink: ^Command_Sink) {
	if sink.vtable.finish != nil {
		sink.vtable.finish(sink)
	}
}

// Sink that drops all drawing output into the ether.
Charstring_Null_Sink :: struct {
	command_sink: Command_Sink,
}

charstring_null_sink_make :: proc() -> Charstring_Null_Sink {
	return {command_sink = {vtable = &charstring_null_sink_vtable}}
}

@(private = "file", rodata)
charstring_null_sink_vtable := Command_Sink_VTable {
	move_to = proc(sink: ^Command_Sink, _x, _y: font_types.Fixed) {},
	line_to = proc(sink: ^Command_Sink, _x, _y: font_types.Fixed) {},
	curve_to = proc(sink: ^Command_Sink, _cx0, _cy0, _cx1, _cy1, _x, _y: font_types.Fixed) {},
	close = proc(sink: ^Command_Sink) {},
}

// Sink that measures the box a drawing stays within.
//
// A curve counts through its control points rather than the path they describe,
// so one bulging inside its hull measures larger than it draws. That is a
// control box, which is what HarfBuzz reports for a charstring and what costs
// no arithmetic to find. Solving each curve would tighten the box and is not
// worth what it costs to a caller asking where a glyph roughly sits.
//
// Nothing drawn leaves `bounds` nil, which is the answer for a glyph with no
// ink rather than a box of no size at the origin. The pen that measures a drawn
// outline the same way is `Path_Control_Bounds_Sink`.
//
// Make one with `charstring_control_bounds_sink_make`.
Charstring_Control_Bounds_Sink :: struct {
	command_sink: Command_Sink,
	bounds:       Maybe(font_types.Bounding_Box(font_types.Fixed)),
}

// Creates a sink that has measured nothing.
charstring_control_bounds_sink_make :: proc() -> Charstring_Control_Bounds_Sink {
	return {command_sink = {vtable = &charstring_control_bounds_sink_vtable}}
}

@(private = "file")
charstring_control_bounds_sink_update_bounds :: proc(self: ^Charstring_Control_Bounds_Sink, x, y: font_types.Fixed) {
	if b, ok := self.bounds.?; ok {
		self.bounds = font_types.Bounding_Box(font_types.Fixed) {
			x_min = min(b.x_min, x),
			y_min = min(b.y_min, y),
			x_max = max(b.x_max, x),
			y_max = max(b.y_max, y),
		}
	} else {
		self.bounds = font_types.Bounding_Box(font_types.Fixed) {
			x_min = x,
			y_min = y,
			x_max = x,
			y_max = y,
		}
	}
}

@(private = "file", rodata)
charstring_control_bounds_sink_vtable := Command_Sink_VTable {
	move_to  = charstring_control_bounds_sink_move_to,
	line_to  = charstring_control_bounds_sink_line_to,
	curve_to = charstring_control_bounds_sink_curve_to,
	close    = charstring_control_bounds_sink_close,
}

@(private = "file")
charstring_control_bounds_sink_move_to :: proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Charstring_Control_Bounds_Sink, "command_sink")
	charstring_control_bounds_sink_update_bounds(self, x, y)
}

@(private = "file")
charstring_control_bounds_sink_line_to :: proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Charstring_Control_Bounds_Sink, "command_sink")
	charstring_control_bounds_sink_update_bounds(self, x, y)
}

@(private = "file")
charstring_control_bounds_sink_curve_to :: proc(sink: ^Command_Sink, cx0, cy0, cx1, cy1, x, y: font_types.Fixed) {
	self := container_of(sink, Charstring_Control_Bounds_Sink, "command_sink")
	charstring_control_bounds_sink_update_bounds(self, cx0, cy0)
	charstring_control_bounds_sink_update_bounds(self, cx1, cy1)
	charstring_control_bounds_sink_update_bounds(self, x, y)
}

@(private = "file")
charstring_control_bounds_sink_close :: proc(sink: ^Command_Sink) {}

// Evaluates the given charstring and emits the resulting commands to the
// specified sink.
//
// If the Private DICT associated with this charstring contains local
// subroutines, then the `subrs` index must be provided, otherwise
// `.Missing_Resource` will be returned if a callsubr operator
// is present.
//
// If evaluating a CFF2 charstring and the top-level table contains an
// item variation store, then `blend_state` must be provided, otherwise
// `.Missing_Resource` will be returned if a blend operator is
// present.
//
// `width` is nil where the charstring states no width.
evaluate :: proc(
	context_: ^Charstring_Context,
	blend_state: Maybe(Blend_State),
	charstring_data: []u8,
	sink: ^Command_Sink,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	evaluator := charstring_evaluator_make(context_, blend_state, sink)
	charstring_evaluator_evaluate(&evaluator, charstring_data) or_return
	if evaluator.have_read_width {
		width = evaluator.wx
	}
	command_sink_finish(sink)
	return width, .None
}

// Returns the advance width the charstring states, without drawing it.
//
// A charstring states its width before it draws anything: Type 1 in the
// `hsbw` or `sbw` that must open it, Type 2 as an optional extra argument
// on the first operator that clears the stack. Evaluation therefore stops
// as soon as that operator has been seen, which for most glyphs is a
// handful of bytes out of hundreds.
//
// nil where the charstring states no width of its own. For Type 2 that
// is the common case and means the font's default width applies; the
// caller supplies it, since the charstring does not know it.
evaluate_width :: proc(
	context_: ^Charstring_Context,
	blend_state: Maybe(Blend_State),
	charstring_data: []u8,
) -> (
	width: Maybe(font_types.Fixed),
	err: Error,
) {
	sink := charstring_null_sink_make()
	evaluator := charstring_evaluator_make(context_, blend_state, &sink.command_sink)
	evaluator.width_only = true
	// A charstring that ends before saying anything is not an error; it
	// simply states no width.
	charstring_evaluator_evaluate(&evaluator, charstring_data) or_return
	if evaluator.have_read_width {
		width = evaluator.wx
	}
	return width, .None
}

// The square root of `value`, by the method FreeType uses.
//
// Zero for anything that is not positive, so a caller never sees an
// imaginary answer.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1420>
@(private = "file")
fixed_sqrt :: proc(value: font_types.Fixed) -> font_types.Fixed {
	if i32(value) <= 0 {
		return font_types.FIXED_ZERO
	}
	// A start value small enough that the addition below cannot overflow.
	root := value if i32(value) < 10 else font_types.Fixed(i32(value) >> 1)
	// Babylonian method.
	for {
		next := font_types.Fixed((i32(root) + i32(font_types.fixed_div(value, root)) + 1) >> 1)
		if next == root {
			return next
		}
		root = next
	}
}

// Specifies how the seac operation was invoked.
@(private = "file")
Seac_Mode :: enum u8 {
	// Through the `seac` operator.
	Explicit,
	// Implicitly with extra arguments on the stack through the
	// `endchar` operator.
	Implicit,
}

// Transient state for evaluating a charstring and handling recursive subroutine
// calls.
@(private)
Charstring_Evaluator :: struct {
	context_:           ^Charstring_Context `debug:"context"`, // Borrowed: valid while the evaluator is used.
	is_type1:           bool,
	blend_state:        Maybe(Blend_State),
	sink:               ^Command_Sink, // Borrowed: valid while the evaluator is used.
	is_open:            bool,
	// When the flex state is active, moveto commands simply
	// accumulate vectors on the stack which will be used
	// to emit curves when the flex is finalized
	is_flexing:         bool,
	// True if we've seen a command that might read width
	seen_width_command: bool,
	// Stop as soon as the width is settled, rather than drawing the glyph.
	width_only:         bool,
	// True if we've actually read a width
	have_read_width:    bool,
	stem_count:         int,
	x:                  font_types.Fixed,
	y:                  font_types.Fixed,
	// X side-bearing
	sbx:                font_types.Fixed,
	// X width
	wx:                 font_types.Fixed,
	stack:              Stack,
	stack_ix:           int,
	in_seac:            bool,
	// Number of operators or numbers processed so far
	ops_done:           u32,
	// The transient array that `put` and `get` address.
	storage:            [STORAGE_SIZE]font_types.Fixed,
	// The `BuildCharArray` of a multiple master font, sized on first use. In
	// the temp allocator's memory.
	build_char:         [dynamic]font_types.Fixed,
}

// An evaluator borrowing `context_` and `sink`.
@(private)
charstring_evaluator_make :: proc(
	context_: ^Charstring_Context,
	blend_state: Maybe(Blend_State),
	sink: ^Command_Sink,
) -> Charstring_Evaluator {
	return {
		context_ = context_,
		is_type1 = charstring_context_kind(context_) == .Type1,
		blend_state = blend_state,
		sink = sink,
		build_char = make([dynamic]font_types.Fixed, context.temp_allocator),
	}
}

@(private)
charstring_evaluator_evaluate :: proc(self: ^Charstring_Evaluator, charstring_data: []u8) -> Error {
	seen_endchar := charstring_evaluator_evaluate_impl(self, charstring_data, 0) or_return
	if !self.is_type1 && !seen_endchar {
		// FreeType simulates an endchar operator for CFF and CFF2
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L632>
		cursor := font_data_cursor(Font_Data{})
		charstring_evaluator_evaluate_operator(self, .End_Char, &cursor, 0) or_return
	}
	if self.is_open {
		command_sink_close(self.sink)
	}
	return .None
}

@(private)
charstring_evaluator_evaluate_impl :: proc(
	self: ^Charstring_Evaluator,
	charstring_data: []u8,
	nesting_depth: u32,
) -> (
	seen_endchar: bool,
	err: Error,
) {
	if nesting_depth > NESTING_DEPTH_LIMIT {
		return false, .Limit_Exceeded
	}
	cursor := font_data_cursor(Font_Data{charstring_data})
	loop: for cursor_remaining_bytes(&cursor) != 0 {
		self.ops_done += 1
		if self.ops_done > MAX_OPERATIONS {
			return false, .Limit_Exceeded
		}
		b0, b0_err := cursor_read(&cursor, u8)
		error_from_read_error(b0_err) or_return
		switch b0 {
		// See "3.2 Charstring Number Encoding" <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=12>
		//
		// Push an integer to the stack
		case 28, 32 ..= 254:
			value := parse_int(&cursor, b0) or_return
			stack_push(&self.stack, value) or_return
		// Push a fixed point value to the stack
		case 255:
			val, val_err := cursor_read(&cursor, i32)
			error_from_read_error(val_err) or_return
			if self.is_type1 {
				// Type1 interprets this as an integer
				stack_push(&self.stack, val) or_return
			} else {
				// Type2 interprets this as a raw 16.16 fixed point
				// value
				stack_push(&self.stack, font_types.Fixed(val)) or_return
			}
		case:
			// FreeType ignores reserved (unknown) operators.
			// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L703>
			// and fontations issue <https://github.com/googlefonts/fontations/issues/1680>
			if operator, ok := charstring_operator_read(&cursor, b0); ok {
				seen_endchar = seen_endchar || operator == .End_Char
				if !(charstring_evaluator_evaluate_operator(self, operator, &cursor, nesting_depth) or_return) {
					break loop
				}
				// The first stack-clearing operator settles the
				// width, whether or not it carried one, so there is
				// nothing further to learn from the rest.
				if self.width_only && self.seen_width_command {
					break loop
				}
			} else {
				// Clear the stack for unknown operators
				charstring_evaluator_reset_stack(self)
			}
		}
	}
	return seen_endchar, .None
}

// Evaluates a single charstring operator.
//
// Returns `true` if evaluation should continue.
@(private)
charstring_evaluator_evaluate_operator :: proc(
	self: ^Charstring_Evaluator,
	operator: Charstring_Operator,
	cursor: ^Cursor,
	nesting_depth: u32,
) -> (
	should_continue: bool,
	err: Error,
) {
	DX_DY :: Point_Mode_Dx_Dy{}
	X_DY :: Point_Mode_X_Dy{}
	DX_Y :: Point_Mode_Dx_Y{}
	DX_INITIAL_Y :: Point_Mode_Dx_Initial_Y{}
	D_LARGER_COORD_DIST :: Point_Mode_D_Larger_Coord_Dist{}
	switch operator {
	// The following "flex" operators are intended to emit
	// either two curves or a straight line depending on
	// a "flex depth" parameter and the distance from the
	// joining point to the chord connecting the two
	// end points. In practice, we just emit the two curves,
	// following FreeType:
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L335>
	//
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=18>
	case .Flex:
		charstring_evaluator_emit_curves(self, [6]Point_Mode{DX_DY, DX_DY, DX_DY, DX_DY, DX_DY, DX_DY}) or_return
		charstring_evaluator_reset_stack(self)
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=19>
	case .H_Flex:
		charstring_evaluator_emit_curves(self, [6]Point_Mode{DX_Y, DX_DY, DX_Y, DX_Y, DX_INITIAL_Y, DX_Y}) or_return
		charstring_evaluator_reset_stack(self)
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=19>
	case .H_Flex1:
		charstring_evaluator_emit_curves(self, [6]Point_Mode{DX_DY, DX_DY, DX_Y, DX_Y, DX_DY, DX_INITIAL_Y}) or_return
		charstring_evaluator_reset_stack(self)
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=20>
	case .Flex1:
		charstring_evaluator_emit_curves(
			self,
			[6]Point_Mode{DX_DY, DX_DY, DX_DY, DX_DY, DX_DY, D_LARGER_COORD_DIST},
		) or_return
		charstring_evaluator_reset_stack(self)
	// Set the variation store index
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2charstr#syntax-for-font-variations-support-operators>
	case .Variation_Store_Index:
		if !self.is_type1 {
			blend_state, ok := &self.blend_state.?
			if !ok {
				return false, .Missing_Resource
			}
			store_index := u16(stack_pop_i32(&self.stack) or_return) // the low 16 bits
			blend_state_set_store_index(blend_state, store_index) or_return
		}
	// Apply blending to the current operand stack
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2charstr#syntax-for-font-variations-support-operators>
	case .Blend:
		if !self.is_type1 {
			blend_state, ok := &self.blend_state.?
			if !ok {
				return false, .Missing_Resource
			}
			stack_apply_blend(&self.stack, blend_state) or_return
		}
	// Return from the current subroutine
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=29>
	case .Return:
		return false, .None
	// End the current charstring
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=21>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2463>
	case .End_Char:
		stack_len_ := self.stack.top
		if (stack_len_ == 1 || stack_len_ == 5) && !self.seen_width_command {
			charstring_evaluator_read_width(self) or_return
		}
		self.seen_width_command = true
		if stack_len_ > 1 && !self.width_only {
			charstring_evaluator_handle_seac(self, .Implicit, nesting_depth) or_return
		}
		return false, .None
	// Emits a sequence of stem hints
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=21>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L777>
	case .H_Stem, .V_Stem, .H_Stem_Hm, .V_Stem_Hm:
		first := 0
		if stack_len_is_odd(&self.stack) && !self.seen_width_command {
			charstring_evaluator_read_width(self) or_return
			first = 1
		}
		self.seen_width_command = true
		is_horizontal := operator == .H_Stem || operator == .H_Stem_Hm
		u := font_types.FIXED_ZERO
		for i := first; i < self.stack.top; i += 2 {
			args := stack_fixed_array(&self.stack, 2, i) or_return
			u += args[0]
			v := u + args[1]
			if is_horizontal {
				command_sink_hstem(self.sink, u, v)
			} else {
				command_sink_vstem(self.sink, u, v)
			}
			u = v
		}
		self.stem_count += (self.stack.top - first) / 2
		charstring_evaluator_reset_stack(self)
	// Applies a hint or counter mask.
	// If there are arguments on the stack, this is also an
	// implied series of VSTEMHM operators.
	// Hint and counter masks are bitstrings that determine
	// the currently active set of hints.
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=24>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2580>
	case .Hint_Mask, .Cntr_Mask:
		first := 0
		if stack_len_is_odd(&self.stack) && !self.seen_width_command {
			charstring_evaluator_read_width(self) or_return
			first = 1
		}
		self.seen_width_command = true
		u := font_types.FIXED_ZERO
		for i := first; i < self.stack.top; i += 2 {
			args := stack_fixed_array(&self.stack, 2, i) or_return
			u += args[0]
			v := u + args[1]
			command_sink_vstem(self.sink, u, v)
			u = v
		}
		self.stem_count += (self.stack.top - first) / 2
		count := (self.stem_count + 7) / 8
		mask, mask_err := cursor_read_array(cursor, u8, count)
		error_from_read_error(mask_err) or_return
		if operator == .Hint_Mask {
			command_sink_hint_mask(self.sink, mask)
		} else {
			command_sink_counter_mask(self.sink, mask)
		}
		charstring_evaluator_reset_stack(self)
	// Starts a new subpath
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=16>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2653>
	case .R_Move_To:
		if self.stack.top > 2 && !self.seen_width_command {
			charstring_evaluator_read_width(self) or_return
		}
		self.seen_width_command = true
		if !self.is_flexing {
			dy := stack_pop_fixed(&self.stack) or_return
			dx := stack_pop_fixed(&self.stack) or_return
			self.x += dx
			self.y += dy
			if self.is_open {
				command_sink_close(self.sink)
			}
			self.is_open = true
			command_sink_move_to(self.sink, self.x, self.y)
			charstring_evaluator_reset_stack(self)
		}
	// Starts a new subpath by moving the current point in the
	// horizontal or vertical direction
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=16>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L839>
	case .H_Move_To, .V_Move_To:
		if self.stack.top > 1 && !self.seen_width_command {
			charstring_evaluator_read_width(self) or_return
		}
		self.seen_width_command = true
		if self.is_flexing {
			// We need to add the other coordinate to the stack so we
			// have a full flex vector
			stack_push(&self.stack, i32(0)) or_return
			if operator == .V_Move_To {
				// For vertical move, the coordinates are in the wrong
				// order so swap them
				stack_exch(&self.stack) or_return
			}
		} else {
			delta := stack_pop_fixed(&self.stack) or_return
			if operator == .H_Move_To {
				self.x += delta
			} else {
				self.y += delta
			}
			if self.is_open {
				command_sink_close(self.sink)
			}
			self.is_open = true
			command_sink_move_to(self.sink, self.x, self.y)
			charstring_evaluator_reset_stack(self)
		}
	// Emits a sequence of lines
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=16>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L863>
	case .R_Line_To:
		for i := 0; i < self.stack.top; i += 2 {
			d := stack_fixed_array(&self.stack, 2, i) or_return
			self.x += d[0]
			self.y += d[1]
			charstring_evaluator_emit_line(self, self.x, self.y)
		}
		charstring_evaluator_reset_stack(self)
	// Emits a sequence of alternating horizontal and vertical
	// lines
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=16>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L885>
	case .H_Line_To, .V_Line_To:
		is_x := operator == .H_Line_To
		for i in 0 ..< self.stack.top {
			delta := stack_get_fixed(&self.stack, i) or_return
			if is_x {
				self.x += delta
			} else {
				self.y += delta
			}
			is_x = !is_x
			charstring_evaluator_emit_line(self, self.x, self.y)
		}
		charstring_evaluator_reset_stack(self)
	// Emits curves that start and end horizontal, unless
	// the stack count is odd, in which case the first
	// curve may start with a vertical tangent
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=17>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2789>
	case .Hh_Curve_To:
		count1 := self.stack.top
		count := count1 & ~int(2)
		self.stack_ix = count1 - count
		for self.stack_ix < count {
			if (count - self.stack_ix) & 1 != 0 {
				self.y += stack_get_fixed(&self.stack, self.stack_ix) or_return
				self.stack_ix += 1
			}
			charstring_evaluator_emit_curves(self, [3]Point_Mode{DX_Y, DX_DY, DX_Y}) or_return
		}
		charstring_evaluator_reset_stack(self)
	// Alternates between curves with horizontal and vertical
	// tangents
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=17>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2834>
	case .Hv_Curve_To, .Vh_Curve_To:
		count1 := self.stack.top
		count := count1 & ~int(2)
		is_horizontal := operator == .Hv_Curve_To
		self.stack_ix = count1 - count
		for self.stack_ix < count {
			do_last_delta := count - self.stack_ix == 5
			if is_horizontal {
				charstring_evaluator_emit_curves(
					self,
					[3]Point_Mode{DX_Y, DX_DY, Point_Mode_Maybe_Dx_Dy(do_last_delta)},
				) or_return
			} else {
				charstring_evaluator_emit_curves(
					self,
					[3]Point_Mode{X_DY, DX_DY, Point_Mode_Dx_Maybe_Dy(do_last_delta)},
				) or_return
			}
			is_horizontal = !is_horizontal
		}
		charstring_evaluator_reset_stack(self)
	// Emits a sequence of curves possibly followed by a line
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=17>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L915>
	case .Rr_Curve_To, .R_Curve_Line:
		for charstring_evaluator_coords_remaining(self) >= 6 {
			charstring_evaluator_emit_curves(self, [3]Point_Mode{DX_DY, DX_DY, DX_DY}) or_return
		}
		if operator == .R_Curve_Line {
			d := stack_fixed_array(&self.stack, 2, self.stack_ix) or_return
			self.x += d[0]
			self.y += d[1]
			charstring_evaluator_emit_line(self, self.x, self.y)
		}
		charstring_evaluator_reset_stack(self)
	// Emits a sequence of lines followed by a curve
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=18>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2702>
	case .R_Line_Curve:
		for charstring_evaluator_coords_remaining(self) > 6 {
			d := stack_fixed_array(&self.stack, 2, self.stack_ix) or_return
			self.x += d[0]
			self.y += d[1]
			charstring_evaluator_emit_line(self, self.x, self.y)
			self.stack_ix += 2
		}
		for charstring_evaluator_coords_remaining(self) >= 6 {
			charstring_evaluator_emit_curves(self, [3]Point_Mode{DX_DY, DX_DY, DX_DY}) or_return
		}
		charstring_evaluator_reset_stack(self)
	// Emits curves that start and end vertical, unless
	// the stack count is odd, in which case the first
	// curve may start with a horizontal tangent
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=18>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2744>
	case .Vv_Curve_To:
		count1 := self.stack.top
		count := count1 & ~int(2)
		self.stack_ix = count1 - count
		for self.stack_ix < count {
			if (count - self.stack_ix) & 1 != 0 {
				self.x += stack_get_fixed(&self.stack, self.stack_ix) or_return
				self.stack_ix += 1
			}
			charstring_evaluator_emit_curves(self, [3]Point_Mode{X_DY, DX_DY, X_DY}) or_return
		}
		charstring_evaluator_reset_stack(self)
	// Call local or global subroutine
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=29>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L972>
	case .Call_Subr, .Call_Gsubr:
		index := stack_pop_i32(&self.stack) or_return
		subr_charstring: []u8
		if operator == .Call_Subr {
			subr_charstring = charstring_context_subr(self.context_, index) or_return
		} else {
			subr_charstring = charstring_context_global_subr(self.context_, index) or_return
		}
		charstring_evaluator_evaluate_impl(self, subr_charstring, nesting_depth + 1) or_return
	// Sets the left sidebearing point to (sbx, 0) and the character
	// width vector to (wx, 0) in character space. Also sets current
	// point to (sbx, 0).
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=56>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2429>
	case .Hsbw:
		if self.is_type1 {
			args := stack_fixed_array(&self.stack, 2, 0) or_return
			self.sbx += args[0]
			self.x += args[0]
			self.wx = args[1]
			self.seen_width_command = true
			self.have_read_width = true
			charstring_evaluator_reset_stack(self)
		}
	// Standard Encoding Accented Character.
	// Makes an accented character from two other characters in the
	// font program.
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=56>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1294>
	case .Seac:
		if !self.width_only {
			charstring_evaluator_handle_seac(self, .Explicit, nesting_depth) or_return
		}
	// Sets the left sidebearing point to (sbx, sby) and the character
	// width vector to (wx, wy) in character space. Also sets current
	// point to (sbx, sby).
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=57>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1496>
	case .Sbw:
		if self.is_type1 {
			args := stack_fixed_array(&self.stack, 4, 0) or_return
			self.x += args[0]
			self.y += args[1]
			self.sbx += args[0]
			self.wx = args[2]
			self.seen_width_command = true
			self.have_read_width = true
			charstring_evaluator_reset_stack(self)
		}
	// Brackets an outline section for dots in letters such as 'i',
	// 'j' and '!'. Purely metadata that a hinter can use.
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=58>
	case .Dot_Section:
	// Nothing to do.
	// Declares ranges for three horizontal or vertical stem zones.
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=59>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1199>
	case .H_Stem3, .V_Stem3:
		// Currently unimplemented.
		charstring_evaluator_reset_stack(self)
	// Division operator.
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=60>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1586>
	case .Div:
		stack_div(&self.stack, self.is_type1) or_return
	// Arithmetic, logic, storage and stack operators. Deprecated in
	// Type 2 and forbidden in CFF2, but a font may still state them,
	// and FreeType evaluates them all.
	//
	// None of these clear the stack: they compute a value for the
	// operator that follows.
	//
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=27>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1252>
	case .And, .Or, .Eq:
		b := stack_pop_fixed(&self.stack) or_return
		a := stack_pop_fixed(&self.stack) or_return
		// These answer with an integer, not a fixed point value.
		answer: bool
		#partial switch operator {
		case .And:
			answer = a != font_types.FIXED_ZERO && b != font_types.FIXED_ZERO
		case .Or:
			answer = a != font_types.FIXED_ZERO || b != font_types.FIXED_ZERO
		case:
			answer = a == b
		}
		stack_push(&self.stack, i32(answer)) or_return
	case .Not:
		a := stack_pop_fixed(&self.stack) or_return
		stack_push(&self.stack, i32(a == font_types.FIXED_ZERO)) or_return
	case .Abs, .Neg:
		a := stack_pop_fixed(&self.stack) or_return
		// The most negative value has no positive counterpart, so it saturates
		// rather than wrapping back to itself.
		answer := abs(a) if operator == .Abs else -a
		if a < -font_types.FIXED_MAX {
			answer = font_types.FIXED_MAX
		}
		stack_push(&self.stack, answer) or_return
	case .Add, .Sub:
		b := stack_pop_fixed(&self.stack) or_return
		a := stack_pop_fixed(&self.stack) or_return
		// These wrap, as FreeType's ADD_INT32 and SUB_INT32 do.
		stack_push(&self.stack, a + b if operator == .Add else a - b) or_return
	case .Mul:
		b := stack_pop_fixed(&self.stack) or_return
		a := stack_pop_fixed(&self.stack) or_return
		stack_push(&self.stack, font_types.fixed_mul(a, b)) or_return
	case .Sqrt:
		a := stack_pop_fixed(&self.stack) or_return
		stack_push(&self.stack, fixed_sqrt(a)) or_return
	case .Drop:
		stack_pop_fixed(&self.stack) or_return
	case .Dup:
		a := stack_pop_fixed(&self.stack) or_return
		stack_push(&self.stack, a) or_return
		stack_push(&self.stack, a) or_return
	case .Exch:
		stack_exch(&self.stack) or_return
	case .Index:
		index := stack_pop_i32(&self.stack) or_return
		len_ := self.stack.top
		if len_ > 0 {
			// A negative index names the top, and one past the end
			// names the bottom, rather than either being an error.
			from_top := clamp(int(index), 0, len_ - 1)
			value := stack_get_fixed(&self.stack, len_ - 1 - from_top) or_return
			stack_push(&self.stack, value) or_return
		}
	case .Roll:
		shift := stack_pop_i32(&self.stack) or_return
		count := stack_pop_i32(&self.stack) or_return
		stack_roll(&self.stack, count, shift) or_return
	case .Put:
		index := stack_pop_i32(&self.stack) or_return
		value := stack_pop_fixed(&self.stack) or_return
		// An index the array cannot hold is dropped, not an error.
		if index >= 0 && int(index) < len(self.storage) {
			self.storage[index] = value
		}
	case .Get:
		index := stack_pop_i32(&self.stack) or_return
		// An index the array cannot hold pushes nothing, leaving the
		// stack one shorter than the charstring expects.
		if index >= 0 && int(index) < len(self.storage) {
			stack_push(&self.stack, self.storage[index]) or_return
		}
	case .If_Else:
		cond2 := stack_pop_fixed(&self.stack) or_return
		cond1 := stack_pop_fixed(&self.stack) or_return
		arg2 := stack_pop_fixed(&self.stack) or_return
		arg1 := stack_pop_fixed(&self.stack) or_return
		stack_push(&self.stack, arg1 if cond1 <= cond2 else arg2) or_return
	// Mechanism for making calls into the PostScript interpreter.
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=61>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1644>
	case .Call_Other_Subr:
		subr_idx := stack_pop_i32(&self.stack) or_return
		// A negative count stands for one larger than any stack: `num_args`
		// keeps the sign and each use below reads it so.
		num_args := int(stack_pop_i32(&self.stack) or_return)
		weight_vector := charstring_context_weight_vector(self.context_)
		switch {
		// End flex. Emit curves from accumulated vectors on the
		// stack.
		case subr_idx == 0 && num_args == 3:
			self.is_flexing = false
			charstring_evaluator_ensure_open(self)
			charstring_evaluator_handle_flex(self) or_return
		// Begin flex. Accumulate vectors from moveto operators.
		case subr_idx == 1 && num_args == 0:
			self.is_flexing = true
		// Counter control hints.
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1817>
		case subr_idx == 12 || subr_idx == 13:
			charstring_evaluator_reset_stack(self)
		// Handle blends for multiple masters.
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1823>
		case 14 <= subr_idx && subr_idx <= 18:
			// A font with no masters has nothing to blend, and
			// FreeType fails the glyph.
			if len(weight_vector) == 0 {
				return false, .Invalid_Operation
			}
			charstring_evaluator_handle_mm_blend(self, subr_idx, num_args) or_return
		case (19 <= subr_idx && subr_idx <= 25) || subr_idx == 27:
			charstring_evaluator_handle_build_char(self, subr_idx, num_args) or_return
		case:
			// Unknown othersubr, so simply drop the arguments
			// from the stack and hopefully we can keep going
			if num_args < 0 {
				stack_clear(&self.stack)
			} else {
				stack_drop(&self.stack, num_args)
			}
		}
	// Removes a number from the PostScript interpreter stack and
	// pushes that number to the BuildChar stack. Only used to
	// retrieve results from OtherSubrs procedures and those are
	// handled explicitly so this is a nop.
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=61>
	case .Pop:
	// Nothing to do.
	// Sets the current point without performing a move command.
	// Spec: <https://adobe-type-tools.github.io/font-tech-notes/pdfs/T1_SPEC.pdf#page=62>
	// FT: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L2379>
	case .Set_Current_Point:
		if self.is_type1 {
			args := stack_fixed_array(&self.stack, 2, 0) or_return
			self.x = args[0]
			self.y = args[1]
			charstring_evaluator_reset_stack(self)
		}
	}
	return true, .None
}

@(private)
charstring_evaluator_read_width :: proc(self: ^Charstring_Evaluator) -> Error {
	self.wx = stack_get_fixed(&self.stack, 0) or_return
	self.seen_width_command = true
	self.have_read_width = true
	return .None
}

// See `endchar` in Appendix C at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5177.Type2.pdf#page=35>
@(private)
charstring_evaluator_handle_seac :: proc(self: ^Charstring_Evaluator, mode: Seac_Mode, nesting_depth: u32) -> Error {
	// handle seac operator
	if self.in_seac {
		return .Limit_Exceeded
	}
	self.in_seac = true
	accent_code := stack_pop_i32(&self.stack) or_return
	base_code := stack_pop_i32(&self.stack) or_return
	seac := charstring_context_seac_components(self.context_, base_code, accent_code) or_return
	base_charstring, accent_charstring := seac[0], seac[1]
	dy := stack_pop_fixed(&self.stack) or_return
	dx := stack_pop_fixed(&self.stack) or_return
	sb: font_types.Fixed
	if self.is_type1 {
		// Type1 has an additional side bearing argument
		sb = stack_pop_fixed(&self.stack) or_return
	} else if !stack_is_empty(&self.stack) && !self.seen_width_command {
		self.wx = stack_pop_fixed(&self.stack) or_return
		self.seen_width_command = true
	}
	// Save metrics to potentially restore later.
	sbx := self.sbx
	wx := self.wx
	seen_width := self.seen_width_command
	read_width := self.have_read_width
	Component :: struct {
		charstring:        []u8,
		x:                 font_types.Fixed,
		y:                 font_types.Fixed,
		// True if we want to use metrics from this component
		// if the original charstring does not provide any
		maybe_use_metrics: bool,
	}
	// Base components for explicit seac are always 0 in FreeType
	bx, by: font_types.Fixed
	if mode == .Implicit {
		bx, by = self.x, self.y
	}
	components := [2]Component {
		{
			charstring        = base_charstring,
			x                 = bx,
			y                 = by,
			// In explicit seac mode, use the metrics of the base component
			// if the original charstring didn't provide any
			maybe_use_metrics = mode == .Explicit,
		},
		{
			charstring        = accent_charstring,
			// Adjustments only for type1 but these will be 0 for type2
			// anyway
			x                 = dx + self.sbx - sb,
			y                 = dy,
			maybe_use_metrics = false,
		},
	}
	// FreeType evaluates accent first for implicit seac but base first
	// for explicit so swap if necessary.
	if mode == .Implicit {
		components[0], components[1] = components[1], components[0]
	}
	// FreeType calls cf2_interpT2CharString for each component
	// which uses a fresh set of stem hints. Since our hinter is in
	// a separate package, we signal this through the sink. Also
	// reset our own stem count so we read the correct number of
	// bytes for each hint mask instruction.
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1443>
	// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L540>
	for component in components {
		charstring_evaluator_reset_stack(self)
		self.seen_width_command = false
		command_sink_clear_hints(self.sink)
		self.stem_count = 0
		self.x = component.x
		self.y = component.y
		charstring_evaluator_evaluate_impl(self, component.charstring, nesting_depth + 1) or_return
		if component.maybe_use_metrics && !seen_width {
			sbx = self.sbx
			wx = self.wx
		}
	}
	self.seen_width_command = seen_width
	self.have_read_width = read_width
	self.sbx = sbx
	self.wx = wx
	self.in_seac = false
	return .None
}

// Emit two curves for the accumulated flex vectors.
@(private)
charstring_evaluator_handle_flex :: proc(self: ^Charstring_Evaluator) -> Error {
	// FreeType does weird accounting for flex vectors
	// that we don't wish to copy so do the equivalent
	// thing from fonttools instead:
	// <https://github.com/fonttools/fonttools/blob/9cec77d49bdb1a1ca346ac5fefdc5e7c30929026/Lib/fontTools/misc/psCharStrings.py#L1066>
	final_y := stack_pop_fixed(&self.stack) or_return
	final_x := stack_pop_fixed(&self.stack) or_return
	// Flex height is unused
	_ = stack_pop_fixed(&self.stack) or_return
	p3y := stack_pop_fixed(&self.stack) or_return
	p3x := stack_pop_fixed(&self.stack) or_return
	bcp4y := stack_pop_fixed(&self.stack) or_return
	bcp4x := stack_pop_fixed(&self.stack) or_return
	bcp3y := stack_pop_fixed(&self.stack) or_return
	bcp3x := stack_pop_fixed(&self.stack) or_return
	p2y := stack_pop_fixed(&self.stack) or_return
	p2x := stack_pop_fixed(&self.stack) or_return
	bcp2y := stack_pop_fixed(&self.stack) or_return
	bcp2x := stack_pop_fixed(&self.stack) or_return
	bcp1y := stack_pop_fixed(&self.stack) or_return
	bcp1x := stack_pop_fixed(&self.stack) or_return
	rpy := stack_pop_fixed(&self.stack) or_return
	rpx := stack_pop_fixed(&self.stack) or_return
	DX_DY :: Point_Mode_Dx_Dy{}
	charstring_evaluator_reset_stack(self)
	stack_push(&self.stack, bcp1x + rpx) or_return
	stack_push(&self.stack, bcp1y + rpy) or_return
	stack_push(&self.stack, bcp2x) or_return
	stack_push(&self.stack, bcp2y) or_return
	stack_push(&self.stack, p2x) or_return
	stack_push(&self.stack, p2y) or_return
	charstring_evaluator_emit_curves(self, [3]Point_Mode{DX_DY, DX_DY, DX_DY}) or_return
	charstring_evaluator_reset_stack(self)
	stack_push(&self.stack, bcp3x) or_return
	stack_push(&self.stack, bcp3y) or_return
	stack_push(&self.stack, bcp4x) or_return
	stack_push(&self.stack, bcp4y) or_return
	stack_push(&self.stack, p3x) or_return
	stack_push(&self.stack, p3y) or_return
	charstring_evaluator_emit_curves(self, [3]Point_Mode{DX_DY, DX_DY, DX_DY}) or_return
	charstring_evaluator_reset_stack(self)
	// Push final position back on the stack
	stack_push(&self.stack, final_x) or_return
	stack_push(&self.stack, final_y) or_return
	return .None
}

// Handle point blending for multiple master fonts.
//
// See
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1823>
//
// A negative `num_args` stands for a count larger than any stack.
@(private)
charstring_evaluator_handle_mm_blend :: proc(self: ^Charstring_Evaluator, subr_idx: i32, num_args: int) -> Error {
	weight_vector := charstring_context_weight_vector(self.context_)
	num_points := int(subr_idx - 13) + int(subr_idx == 18)
	if num_args < 0 || num_args != num_points * len(weight_vector) {
		return .Malformed
	}
	// The stack is setup to contain `num_points` values followed
	// by `num_points * (num_weights - 1)` deltas for each point.
	//
	// The blend algorithm is p[0] + d[0]*w[1] + d[1]*w[2]...
	// where p = points, d = deltas and w = weights
	//
	// The first weight is always ignored per FT:
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1880>
	if self.stack.top < num_args {
		return .Invalid_Operation
	}
	stack_base := self.stack.top - num_args
	delta_idx := stack_base + num_points
	for i in 0 ..< num_points {
		val := stack_get_fixed(&self.stack, stack_base + i) or_return
		for weight in weight_vector[1:] {
			val += font_types.fixed_mul(stack_get_fixed(&self.stack, delta_idx) or_return, weight)
			delta_idx += 1
		}
		stack_set(&self.stack, stack_base + i, val) or_return
	}
	stack_drop(&self.stack, usize_saturating_sub(num_args, num_points))
	return .None
}

// Handles the othersubrs that compute with the `BuildCharArray` and the blend,
// 19 to 25 and 27.
//
// Each takes its arguments from the stack and leaves its result there, for the
// `pop` that follows. A wrong number of arguments, an index the array cannot
// hold or a division by zero fails the glyph, as in FreeType.
//
// The array starts out zeroed for each glyph. FreeType keeps one array for the
// whole font, so a font that reads an element no earlier othersubr in the glyph
// wrote can differ.
//
// See
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1911>
@(private)
charstring_evaluator_handle_build_char :: proc(self: ^Charstring_Evaluator, subr_idx: i32, num_args: int) -> Error {
	weights := charstring_context_weight_vector(self.context_)
	has_blend := len(weights) != 0
	len_ := charstring_context_build_char_len(self.context_)
	switch {
	// `<idx> 1 19 callothersubr` copies the weights into the array,
	// starting at `idx`.
	case subr_idx == 19 && num_args == 1 && has_blend:
		idx := int(u32(stack_pop_i32(&self.stack) or_return))
		if len_ < len(weights) || len_ - len(weights) < idx {
			return .Invalid_Operation
		}
		copy(charstring_evaluator_build_char(self, len_)[idx:idx + len(weights)], weights)
	// Arithmetic: `<a> <b> 2 n callothersubr pop` pushes the result.
	case 20 <= subr_idx && subr_idx <= 23 && num_args == 2:
		b := stack_pop_fixed(&self.stack) or_return
		a := stack_pop_fixed(&self.stack) or_return
		result: font_types.Fixed
		switch {
		case subr_idx == 20:
			result = a + b
		case subr_idx == 21:
			result = a - b
		case subr_idx == 22:
			result = font_types.fixed_mul(a, b)
		case b == font_types.FIXED_ZERO:
			return .Invalid_Operation
		case:
			result = font_types.fixed_div(a, b)
		}
		stack_push(&self.stack, result) or_return
	// `<val> <idx> 2 24 callothersubr` stores `val` at `idx`.
	case subr_idx == 24 && num_args == 2 && has_blend:
		idx := int(u32(stack_pop_i32(&self.stack) or_return))
		if idx >= len_ {
			return .Invalid_Operation
		}
		value := stack_pop_fixed(&self.stack) or_return
		charstring_evaluator_build_char(self, len_)[idx] = value
	// `<idx> 1 25 callothersubr pop` pushes the value at `idx`.
	case subr_idx == 25 && num_args == 1 && has_blend:
		idx := int(u32(stack_pop_i32(&self.stack) or_return))
		if idx >= len_ {
			return .Invalid_Operation
		}
		value := charstring_evaluator_build_char(self, len_)[idx]
		stack_push(&self.stack, value) or_return
	// `<a> <b> <c> <d> 4 27 callothersubr pop` pushes `a` if `c <=
	// d`, and `b` otherwise.
	case subr_idx == 27 && num_args == 4:
		d := stack_pop_fixed(&self.stack) or_return
		c := stack_pop_fixed(&self.stack) or_return
		b := stack_pop_fixed(&self.stack) or_return
		a := stack_pop_fixed(&self.stack) or_return
		stack_push(&self.stack, a if c <= d else b) or_return
	case:
		return .Invalid_Operation
	}
	return .None
}

// Returns the `BuildCharArray`, sized to `len_` zeroed elements on first
// use.
@(private)
charstring_evaluator_build_char :: proc(self: ^Charstring_Evaluator, len_: int) -> []font_types.Fixed {
	if len(self.build_char) != len_ {
		if cap(self.build_char) == 0 {
			reserve(&self.build_char, max(len_, INLINE_BUILD_CHAR_LEN))
		}
		resize(&self.build_char, len_)
	}
	return self.build_char[:]
}

@(private)
charstring_evaluator_coords_remaining :: proc(self: ^Charstring_Evaluator) -> int {
	// This is overly defensive to avoid overflow but in the case of
	// broken fonts, just return 0 when stack_ix > stack_len to prevent
	// potential runaway while loops in the evaluator if this wraps
	return usize_saturating_sub(self.stack.top, self.stack_ix)
}

@(private)
charstring_evaluator_ensure_open :: proc(self: ^Charstring_Evaluator) {
	if !self.is_open {
		command_sink_move_to(self.sink, font_types.FIXED_ZERO, font_types.FIXED_ZERO)
		self.is_open = true
	}
}

@(private)
charstring_evaluator_emit_line :: proc(self: ^Charstring_Evaluator, x, y: font_types.Fixed) {
	charstring_evaluator_ensure_open(self)
	command_sink_line_to(self.sink, x, y)
}

@(private)
charstring_evaluator_emit_curves :: proc(self: ^Charstring_Evaluator, modes: [$N]Point_Mode) -> Error {
	initial_x, initial_y := self.x, self.y
	count := 0
	points: [2]font_types.Point(font_types.Fixed)
	charstring_evaluator_ensure_open(self)
	for mode in modes {
		stack_used: int
		switch m in mode {
		case Point_Mode_Dx_Dy:
			self.x += stack_get_fixed(&self.stack, self.stack_ix) or_return
			self.y += stack_get_fixed(&self.stack, self.stack_ix + 1) or_return
			stack_used = 2
		case Point_Mode_X_Dy:
			self.y += stack_get_fixed(&self.stack, self.stack_ix) or_return
			stack_used = 1
		case Point_Mode_Dx_Y:
			self.x += stack_get_fixed(&self.stack, self.stack_ix) or_return
			stack_used = 1
		case Point_Mode_Dx_Initial_Y:
			self.x += stack_get_fixed(&self.stack, self.stack_ix) or_return
			self.y = initial_y
			stack_used = 1
		// Emits a delta for the coordinate with the larger distance
		// from the original value. Sets the other coordinate to the
		// original value.
		case Point_Mode_D_Larger_Coord_Dist:
			delta := stack_get_fixed(&self.stack, self.stack_ix) or_return
			if font_types.fixed_abs(self.x - initial_x) > font_types.fixed_abs(self.y - initial_y) {
				self.x += delta
				self.y = initial_y
			} else {
				self.y += delta
				self.x = initial_x
			}
			stack_used = 1
		// Apply delta to y if `do_dy` is true.
		case Point_Mode_Dx_Maybe_Dy:
			self.x += stack_get_fixed(&self.stack, self.stack_ix) or_return
			if bool(m) {
				self.y += stack_get_fixed(&self.stack, self.stack_ix + 1) or_return
				stack_used = 2
			} else {
				stack_used = 1
			}
		// Apply delta to x if `do_dx` is true.
		case Point_Mode_Maybe_Dx_Dy:
			self.y += stack_get_fixed(&self.stack, self.stack_ix) or_return
			if bool(m) {
				self.x += stack_get_fixed(&self.stack, self.stack_ix + 1) or_return
				stack_used = 2
			} else {
				stack_used = 1
			}
		}
		self.stack_ix += stack_used
		if count == 2 {
			command_sink_curve_to(self.sink, points[0].x, points[0].y, points[1].x, points[1].y, self.x, self.y)
			count = 0
		} else {
			points[count] = {self.x, self.y}
			count += 1
		}
	}
	return .None
}

@(private)
charstring_evaluator_reset_stack :: proc(self: ^Charstring_Evaluator) {
	stack_clear(&self.stack)
	self.stack_ix = 0
}

// Specifies how point coordinates for a curve are computed.
@(private = "file")
Point_Mode :: union #no_nil {
	Point_Mode_Dx_Dy,
	Point_Mode_X_Dy,
	Point_Mode_Dx_Y,
	Point_Mode_Dx_Initial_Y,
	Point_Mode_D_Larger_Coord_Dist,
	Point_Mode_Dx_Maybe_Dy,
	Point_Mode_Maybe_Dx_Dy,
}
@(private = "file")
Point_Mode_Dx_Dy :: struct {}
@(private = "file")
Point_Mode_X_Dy :: struct {}
@(private = "file")
Point_Mode_Dx_Y :: struct {}
@(private = "file")
Point_Mode_Dx_Initial_Y :: struct {}
@(private = "file")
Point_Mode_D_Larger_Coord_Dist :: struct {}
@(private = "file")
Point_Mode_Dx_Maybe_Dy :: distinct bool
@(private = "file")
Point_Mode_Maybe_Dx_Dy :: distinct bool

// PostScript charstring operator.
//
// See
// <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2charstr#appendix-a-cff2-charstring-command-codes>
@(private)
Charstring_Operator :: enum u8 {
	H_Stem,
	V_Stem,
	V_Move_To,
	R_Line_To,
	H_Line_To,
	V_Line_To,
	Rr_Curve_To,
	Call_Subr,
	Return,
	Hsbw,
	End_Char,
	Variation_Store_Index,
	Blend,
	H_Stem_Hm,
	Hint_Mask,
	Cntr_Mask,
	R_Move_To,
	H_Move_To,
	V_Stem_Hm,
	R_Curve_Line,
	R_Line_Curve,
	Vv_Curve_To,
	Hh_Curve_To,
	Call_Gsubr,
	Vh_Curve_To,
	Hv_Curve_To,
	Dot_Section,
	V_Stem3,
	H_Stem3,
	Seac,
	Sbw,
	Div,
	Call_Other_Subr,
	Pop,
	Set_Current_Point,
	H_Flex,
	Flex,
	H_Flex1,
	Flex1,
	And,
	Or,
	Not,
	Abs,
	Add,
	Sub,
	Neg,
	Eq,
	Drop,
	Put,
	Get,
	If_Else,
	Mul,
	Sqrt,
	Dup,
	Exch,
	Index,
	Roll,
}

@(private = "file")
charstring_operator_read :: #force_inline proc(cursor: ^Cursor, b0: u8) -> (op: Charstring_Operator, ok: bool) {
	// Escape opcode for accessing two byte operators
	ESCAPE :: u8(12)
	if b0 == ESCAPE {
		b1, err := cursor_read(cursor, u8)
		if err != nil {
			return
		}
		return charstring_operator_from_two_byte_opcode(b1)
	}
	return charstring_operator_from_opcode(b0)
}

// Creates an operator from the given opcode.
@(private = "file")
charstring_operator_from_opcode :: proc(opcode: u8) -> (op: Charstring_Operator, ok: bool) {
	switch opcode {
	case 1:
		return .H_Stem, true
	case 3:
		return .V_Stem, true
	case 4:
		return .V_Move_To, true
	case 5:
		return .R_Line_To, true
	case 6:
		return .H_Line_To, true
	case 7:
		return .V_Line_To, true
	case 8:
		return .Rr_Curve_To, true
	case 10:
		return .Call_Subr, true
	case 11:
		return .Return, true
	case 13:
		return .Hsbw, true
	case 14:
		return .End_Char, true
	case 15:
		return .Variation_Store_Index, true
	case 16:
		return .Blend, true
	case 18:
		return .H_Stem_Hm, true
	case 19:
		return .Hint_Mask, true
	case 20:
		return .Cntr_Mask, true
	case 21:
		return .R_Move_To, true
	case 22:
		return .H_Move_To, true
	case 23:
		return .V_Stem_Hm, true
	case 24:
		return .R_Curve_Line, true
	case 25:
		return .R_Line_Curve, true
	case 26:
		return .Vv_Curve_To, true
	case 27:
		return .Hh_Curve_To, true
	case 29:
		return .Call_Gsubr, true
	case 30:
		return .Vh_Curve_To, true
	case 31:
		return .Hv_Curve_To, true
	}
	return
}

// Creates an operator from the given extended opcode.
//
// These are preceded by a byte containing the escape value of 12.
@(private = "file")
charstring_operator_from_two_byte_opcode :: proc(opcode: u8) -> (op: Charstring_Operator, ok: bool) {
	switch opcode {
	// `random` (12 23) is deliberately absent. It answers from a
	// generator whose state belongs to the subfont and persists
	// across glyphs, and its answers are meant to differ from run to
	// run, so a charstring cannot depend on any particular one.
	case 0:
		return .Dot_Section, true
	case 1:
		return .V_Stem3, true
	case 2:
		return .H_Stem3, true
	case 3:
		return .And, true
	case 4:
		return .Or, true
	case 5:
		return .Not, true
	case 6:
		return .Seac, true
	case 7:
		return .Sbw, true
	case 9:
		return .Abs, true
	case 10:
		return .Add, true
	case 11:
		return .Sub, true
	case 12:
		return .Div, true
	case 14:
		return .Neg, true
	case 15:
		return .Eq, true
	case 18:
		return .Drop, true
	case 20:
		return .Put, true
	case 21:
		return .Get, true
	case 22:
		return .If_Else, true
	case 24:
		return .Mul, true
	case 26:
		return .Sqrt, true
	case 27:
		return .Dup, true
	case 28:
		return .Exch, true
	case 29:
		return .Index, true
	case 30:
		return .Roll, true
	case 16:
		return .Call_Other_Subr, true
	case 17:
		return .Pop, true
	case 33:
		return .Set_Current_Point, true
	case 34:
		return .H_Flex, true
	case 35:
		return .Flex, true
	case 36:
		return .H_Flex1, true
	case 37:
		return .Flex1, true
	}
	return
}

// Used for scaling sink below
@(private = "file")
ONE_OVER_64 :: font_types.Fixed(0x400)

// Command sink adapter that applies a matrix and optional scale.
Charstring_Transform_Sink :: struct {
	command_sink: Command_Sink,
	inner:        ^Command_Sink, // Borrowed: valid while this sink is used.
	matrix_:      Maybe(Font_Matrix) `debug:"matrix"`,
	scale:        Maybe(font_types.Fixed),
}

// Creates a new sink for the given transform.
charstring_transform_sink_make :: proc(sink: ^Command_Sink, transform: Ps_Transform) -> Charstring_Transform_Sink {
	return charstring_transform_sink_from_matrix_scale(sink, transform.matrix_, transform.scale)
}

// Creates a new sink for the given matrix and optional scale.
charstring_transform_sink_from_matrix_scale :: proc(
	sink: ^Command_Sink,
	matrix_: Font_Matrix,
	scale: Maybe(font_types.Fixed),
) -> Charstring_Transform_Sink {
	m: Maybe(Font_Matrix)
	if matrix_ != font_types.matrix_identity(font_types.Fixed) {
		m = matrix_
	}
	return {command_sink = {vtable = &charstring_transform_sink_vtable}, inner = sink, matrix_ = m, scale = scale}
}

@(private)
charstring_transform_sink_transform :: proc(
	self: ^Charstring_Transform_Sink,
	x, y: font_types.Fixed,
) -> (
	font_types.Fixed,
	font_types.Fixed,
) {
	// The following dance is necessary to exactly match FreeType's
	// application of scaling factors. This seems to be the result
	// of merging the contributed Adobe code while not breaking the
	// FreeType public API.
	//
	// The first two steps apply to both scaled and unscaled outlines:
	//
	// 1. Multiply by 1/64
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psft.c#L284>
	ax := font_types.fixed_mul(x, ONE_OVER_64)
	ay := font_types.fixed_mul(y, ONE_OVER_64)
	// 2. Truncate the bottom 10 bits. Combined with the division by 64,
	// converts to font units.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psobjs.c#L2219>
	bx := font_types.Fixed(i32(ax) >> 10)
	by := font_types.Fixed(i32(ay) >> 10)
	// 3. Apply the transform. It must be done here to match FreeType.
	cx, cy := bx, by
	if mat, ok := &self.matrix_.?; ok {
		cx, cy = font_types.matrix_transform(mat, bx, by)
	}
	if scale, ok := self.scale.?; ok {
		// Scaled case:
		// 4. Multiply by the original scale factor (to 26.6)
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/cff/cffgload.c#L721>
		dx := font_types.fixed_mul(cx, scale)
		dy := font_types.fixed_mul(cy, scale)
		// 5. Convert from 26.6 to 16.16
		return font_types.Fixed(i32(dx) << 10), font_types.Fixed(i32(dy) << 10)
	}
	// Unscaled case:
	// 4. Convert from integer to 16.16
	return font_types.Fixed(i32(cx) << 16), font_types.Fixed(i32(cy) << 16)
}

@(private = "file", rodata)
charstring_transform_sink_vtable := Command_Sink_VTable {
	move_to      = charstring_transform_sink_move_to,
	line_to      = charstring_transform_sink_line_to,
	curve_to     = charstring_transform_sink_curve_to,
	close        = charstring_transform_sink_close,
	hstem        = charstring_transform_sink_hstem,
	vstem        = charstring_transform_sink_vstem,
	hint_mask    = charstring_transform_sink_hint_mask,
	counter_mask = charstring_transform_sink_counter_mask,
	clear_hints  = charstring_transform_sink_clear_hints,
	finish       = charstring_transform_sink_finish,
}

@(private = "file")
charstring_transform_sink_hstem :: proc(sink: ^Command_Sink, y, dy: font_types.Fixed) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	command_sink_hstem(self.inner, y, dy)
}

@(private = "file")
charstring_transform_sink_vstem :: proc(sink: ^Command_Sink, x, dx: font_types.Fixed) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	command_sink_vstem(self.inner, x, dx)
}

@(private = "file")
charstring_transform_sink_hint_mask :: proc(sink: ^Command_Sink, mask: []u8) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	command_sink_hint_mask(self.inner, mask)
}

@(private = "file")
charstring_transform_sink_counter_mask :: proc(sink: ^Command_Sink, mask: []u8) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	command_sink_counter_mask(self.inner, mask)
}

@(private = "file")
charstring_transform_sink_clear_hints :: proc(sink: ^Command_Sink) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	command_sink_clear_hints(self.inner)
}

@(private = "file")
charstring_transform_sink_move_to :: proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	tx, ty := charstring_transform_sink_transform(self, x, y)
	command_sink_move_to(self.inner, tx, ty)
}

@(private = "file")
charstring_transform_sink_line_to :: proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	tx, ty := charstring_transform_sink_transform(self, x, y)
	command_sink_line_to(self.inner, tx, ty)
}

@(private = "file")
charstring_transform_sink_curve_to :: proc(sink: ^Command_Sink, cx1, cy1, cx2, cy2, x, y: font_types.Fixed) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	tcx1, tcy1 := charstring_transform_sink_transform(self, cx1, cy1)
	tcx2, tcy2 := charstring_transform_sink_transform(self, cx2, cy2)
	tx, ty := charstring_transform_sink_transform(self, x, y)
	command_sink_curve_to(self.inner, tcx1, tcy1, tcx2, tcy2, tx, ty)
}

@(private = "file")
charstring_transform_sink_close :: proc(sink: ^Command_Sink) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	command_sink_close(self.inner)
}

@(private = "file")
charstring_transform_sink_finish :: proc(sink: ^Command_Sink) {
	self := container_of(sink, Charstring_Transform_Sink, "command_sink")
	command_sink_finish(self.inner)
}

// A path element a `Nop_Filter_Sink` holds back; nil is none.
@(private = "file")
Pending_Element :: union {
	Pending_Element_Move,
	Pending_Element_Line,
	[6]font_types.Fixed,
}
@(private = "file")
Pending_Element_Move :: distinct [2]font_types.Fixed
@(private = "file")
Pending_Element_Line :: distinct [2]font_types.Fixed

@(private = "file")
pending_element_target_point :: proc(self: Pending_Element) -> [2]font_types.Fixed {
	switch e in self {
	case Pending_Element_Move:
		return ([2]font_types.Fixed)(e)
	case Pending_Element_Line:
		return ([2]font_types.Fixed)(e)
	case [6]font_types.Fixed:
		return {e[4], e[5]}
	}
	return {}
}

// Command sink adapter that suppresses degenerate move and line commands.
//
// FreeType avoids emitting empty contours and zero length lines to prevent
// artifacts when stem darkening is enabled. We don't support stem darkening
// because it's not enabled by any of our clients but we remove the degenerate
// elements regardless to match the output.
//
// See
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/pshints.c#L1786>
Nop_Filter_Sink :: struct {
	command_sink:    Command_Sink,
	is_open:         bool,
	start:           Maybe(Nop_Filter_Sink_Start),
	pending_element: Pending_Element,
	inner:           ^Command_Sink, // Borrowed: valid while this sink is used.
}

// The point at which the open contour started.
@(private = "file")
Nop_Filter_Sink_Start :: struct {
	x: font_types.Fixed,
	y: font_types.Fixed,
}

// Creates a new sink that suppresses degenerate move and line commands
// before forwarding the result to the given inner sink.
nop_filter_sink_make :: proc(inner: ^Command_Sink) -> Nop_Filter_Sink {
	return {command_sink = {vtable = &nop_filter_sink_vtable}, inner = inner}
}

@(private = "file")
nop_filter_sink_flush_pending :: proc(self: ^Nop_Filter_Sink, for_close: bool) {
	pending := self.pending_element
	self.pending_element = nil
	switch p in pending {
	case Pending_Element_Move:
		if !for_close {
			self.is_open = true
			command_sink_move_to(self.inner, p[0], p[1])
			self.start = Nop_Filter_Sink_Start{p[0], p[1]}
		}
	case Pending_Element_Line:
		start, has_start := self.start.?
		if !for_close || !has_start || start != (Nop_Filter_Sink_Start{p[0], p[1]}) {
			command_sink_line_to(self.inner, p[0], p[1])
		}
	case [6]font_types.Fixed:
		command_sink_curve_to(self.inner, p[0], p[1], p[2], p[3], p[4], p[5])
	}
}

@(private = "file", rodata)
nop_filter_sink_vtable := Command_Sink_VTable {
	move_to      = nop_filter_sink_move_to,
	line_to      = nop_filter_sink_line_to,
	curve_to     = nop_filter_sink_curve_to,
	close        = nop_filter_sink_close,
	hstem        = nop_filter_sink_hstem,
	vstem        = nop_filter_sink_vstem,
	hint_mask    = nop_filter_sink_hint_mask,
	counter_mask = nop_filter_sink_counter_mask,
	clear_hints  = nop_filter_sink_clear_hints,
	finish       = nop_filter_sink_finish,
}

@(private = "file")
nop_filter_sink_hstem :: proc(sink: ^Command_Sink, y, dy: font_types.Fixed) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	command_sink_hstem(self.inner, y, dy)
}

@(private = "file")
nop_filter_sink_vstem :: proc(sink: ^Command_Sink, x, dx: font_types.Fixed) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	command_sink_vstem(self.inner, x, dx)
}

@(private = "file")
nop_filter_sink_hint_mask :: proc(sink: ^Command_Sink, mask: []u8) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	command_sink_hint_mask(self.inner, mask)
}

@(private = "file")
nop_filter_sink_counter_mask :: proc(sink: ^Command_Sink, mask: []u8) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	command_sink_counter_mask(self.inner, mask)
}

@(private = "file")
nop_filter_sink_clear_hints :: proc(sink: ^Command_Sink) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	command_sink_clear_hints(self.inner)
}

@(private = "file")
nop_filter_sink_move_to :: proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	self.pending_element = Pending_Element_Move{x, y}
}

@(private = "file")
nop_filter_sink_line_to :: proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	// Omit the line if we're already at the given position
	if self.pending_element != nil &&
	   pending_element_target_point(self.pending_element) == ([2]font_types.Fixed{x, y}) {
		return
	}
	nop_filter_sink_flush_pending(self, false)
	self.pending_element = Pending_Element_Line{x, y}
}

@(private = "file")
nop_filter_sink_curve_to :: proc(sink: ^Command_Sink, cx1, cy1, cx2, cy2, x, y: font_types.Fixed) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	nop_filter_sink_flush_pending(self, false)
	self.pending_element = [6]font_types.Fixed{cx1, cy1, cx2, cy2, x, y}
}

@(private = "file")
nop_filter_sink_close :: proc(sink: ^Command_Sink) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	nop_filter_sink_flush_pending(self, true)
	if self.is_open {
		command_sink_close(self.inner)
		self.is_open = false
	}
}

@(private = "file")
nop_filter_sink_finish :: proc(sink: ^Command_Sink) {
	self := container_of(sink, Nop_Filter_Sink, "command_sink")
	nop_filter_sink_close(sink)
	command_sink_finish(self.inner)
}

// Command sink adapter that forwards the path commands to `path`, converting
// each coordinate to `f32`, and ignores the hints.
Path_Command_Sink :: struct {
	command_sink: Command_Sink,
	path:         ^Path_Sink, // Borrowed: valid while this sink is used.
}

// A command sink drawing into `path`.
path_command_sink_make :: proc(path: ^Path_Sink) -> Path_Command_Sink {
	return {command_sink = {vtable = &path_command_sink_vtable}, path = path}
}

@(private = "file", rodata)
path_command_sink_vtable := Command_Sink_VTable {
	move_to  = path_command_sink_move_to,
	line_to  = path_command_sink_line_to,
	curve_to = path_command_sink_curve_to,
	close    = path_command_sink_close,
}

@(private = "file")
path_command_sink_move_to :: proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Path_Command_Sink, "command_sink")
	path_sink_move_to(self.path, font_types.fixed_to_f32(x), font_types.fixed_to_f32(y))
}

@(private = "file")
path_command_sink_line_to :: proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Path_Command_Sink, "command_sink")
	path_sink_line_to(self.path, font_types.fixed_to_f32(x), font_types.fixed_to_f32(y))
}

@(private = "file")
path_command_sink_curve_to :: proc(sink: ^Command_Sink, cx0, cy0, cx1, cy1, x, y: font_types.Fixed) {
	self := container_of(sink, Path_Command_Sink, "command_sink")
	path_sink_curve_to(
		self.path,
		font_types.fixed_to_f32(cx0),
		font_types.fixed_to_f32(cy0),
		font_types.fixed_to_f32(cx1),
		font_types.fixed_to_f32(cy1),
		font_types.fixed_to_f32(x),
		font_types.fixed_to_f32(y),
	)
}

@(private = "file")
path_command_sink_close :: proc(sink: ^Command_Sink) {
	self := container_of(sink, Path_Command_Sink, "command_sink")
	path_sink_close(self.path)
}
