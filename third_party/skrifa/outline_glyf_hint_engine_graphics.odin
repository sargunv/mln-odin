package mln_third_party_skrifa

// Managing the graphics state.
//
// Implements 45 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#managing-the-graphics-state>

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Set vectors to coordinate axis.
//
// SVTCA[a] (0x00 - 0x01)
//
// Sets both the projection_vector and freedom_vector to the same one of
// the coordinate axes.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-freedom-and-projection-vectors-to-coordinate-axis>
//
// SPVTCA[a] (0x02 - 0x03)
//
// Sets the projection_vector to one of the coordinate axes depending on
// the value of the flag a.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-projection_vector-to-coordinate-axis>
//
// SFVTCA[a] (0x04 - 0x05)
//
// Sets the freedom_vector to one of the coordinate axes depending on
// the value of the flag a.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-freedom_vector-to-coordinate-axis>
//
// FreeType combines these into a single function using some bit magic on
// the opcode to determine which axes and vectors to set.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4051>
@(private)
engine_op_svtca :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	op := i32(opcode)
	// The low bit of the opcode determines the axis to set (1 = x, 0 = y).
	x := (op & 1) << 14
	y := x ~ 0x4000
	// Opcodes 0..4 set the projection vector.
	if op < 4 {
		self.graphics.proj_vector.x = x
		self.graphics.proj_vector.y = y
		self.graphics.dual_proj_vector.x = x
		self.graphics.dual_proj_vector.y = y
	}
	// Opcodes with bit 2 unset modify the freedom vector.
	if op & 2 == 0 {
		self.graphics.freedom_vector.x = x
		self.graphics.freedom_vector.y = y
	}
	graphics_state_update_projection_state(&self.graphics)
	return nil
}

// Set vectors to line.
//
// SPVTL[a] (0x06 - 0x07)
//
// Sets the projection_vector to a unit vector parallel or perpendicular
// to the line segment from point p1 to point p2.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-projection_vector-to-line>
//
// SFVTL[a] (0x08 - 0x09)
//
// Sets the freedom_vector to a unit vector parallel or perpendicular
// to the line segment from point p1 to point p2.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-freedom_vector-to-line>
//
// Pops: p1, p2 (point number)
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3986>
@(private)
engine_op_svtl :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	index1 := value_stack_pop_usize(&self.value_stack) or_return
	index2 := value_stack_pop_usize(&self.value_stack) or_return
	is_parallel := opcode & 1 == 0
	p1 := (zone_point(graphics_state_zp1(&self.graphics), index2) or_return)^
	p2 := (zone_point(graphics_state_zp2(&self.graphics), index1) or_return)^
	vector := line_vector(p1, p2, is_parallel)
	if opcode < 8 {
		self.graphics.proj_vector = vector
		self.graphics.dual_proj_vector = vector
	} else {
		self.graphics.freedom_vector = vector
	}
	graphics_state_update_projection_state(&self.graphics)
	return nil
}

// Set freedom vector to projection vector.
//
// SFVTPV[] (0x0E)
//
// Sets the freedom_vector to be the same as the projection_vector.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-freedom_vector-to-projection-vector>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4128>
@(private)
engine_op_sfvtpv :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.freedom_vector = self.graphics.proj_vector
	graphics_state_update_projection_state(&self.graphics)
	return nil
}

// Set dual projection vector to line.
//
// SDPVTL[a] (0x86 - 0x87)
//
// Pops: p1, p2 (point number)
//
// Pops two point numbers from the stack and uses them to specify a line
// that defines a second, dual_projection_vector.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-dual-projection_vector-to-line>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4663>
@(private)
engine_op_sdpvtl :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	index1 := value_stack_pop_usize(&self.value_stack) or_return
	index2 := value_stack_pop_usize(&self.value_stack) or_return
	is_parallel := opcode & 1 == 0
	// First set the dual projection vector from *original* points.
	p1 := (zone_original(graphics_state_zp1(&self.graphics), index2) or_return)^
	p2 := (zone_original(graphics_state_zp2(&self.graphics), index1) or_return)^
	self.graphics.dual_proj_vector = line_vector(p1, p2, is_parallel)
	// Now set the projection vector from the *current* points.
	p1 = (zone_point(graphics_state_zp1(&self.graphics), index2) or_return)^
	p2 = (zone_point(graphics_state_zp2(&self.graphics), index1) or_return)^
	self.graphics.proj_vector = line_vector(p1, p2, is_parallel)
	graphics_state_update_projection_state(&self.graphics)
	return nil
}

// Set projection vector from stack.
//
// SPVFS[] (0x0A)
//
// Pops: y, x (2.14 fixed point numbers padded with zeroes)
//
// Sets the direction of the projection_vector, using values x and y taken
// from the stack, so that its projections onto the x and y-axes are x and
// y, which are specified as signed (two’s complement) fixed-point (2.14)
// numbers. The square root of (x2 + y2) must be equal to 0x4000 (hex)
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-projection_vector-from-stack>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4142>
@(private)
engine_op_spvfs :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	y_bits := value_stack_pop(&self.value_stack) or_return
	x_bits := value_stack_pop(&self.value_stack) or_return
	x, y := i32(i16(x_bits)), i32(i16(y_bits)) // The low 16 bits of each.
	vector := self.graphics.proj_vector if x == 0 && y == 0 else normalize14(x, y)
	self.graphics.proj_vector = vector
	self.graphics.dual_proj_vector = vector
	graphics_state_update_projection_state(&self.graphics)
	return nil
}

// Set freedom vector from stack.
//
// SFVFS[] (0x0B)
//
// Pops: y, x (2.14 fixed point numbers padded with zeroes)
//
// Sets the direction of the freedom_vector, using values x and y taken
// from the stack, so that its projections onto the x and y-axes are x and
// y, which are specified as signed (two’s complement) fixed-point (2.14)
// numbers. The square root of (x2 + y2) must be equal to 0x4000 (hex)
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-freedom_vector-from-stack>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4169>
@(private)
engine_op_sfvfs :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	y_bits := value_stack_pop(&self.value_stack) or_return
	x_bits := value_stack_pop(&self.value_stack) or_return
	x, y := i32(i16(x_bits)), i32(i16(y_bits)) // The low 16 bits of each.
	vector := self.graphics.freedom_vector if x == 0 && y == 0 else normalize14(x, y)
	self.graphics.freedom_vector = vector
	graphics_state_update_projection_state(&self.graphics)
	return nil
}

// Get projection vector.
//
// GPV[] (0x0C)
//
// Pushes: x, y (2.14 fixed point numbers padded with zeroes)
//
// Pushes the x and y components of the projection_vector onto the stack
// as two 2.14 numbers.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#get-projection_vector>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4194>
@(private)
engine_op_gpv :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	vector := self.graphics.proj_vector
	value_stack_push(&self.value_stack, vector.x) or_return
	return value_stack_push(&self.value_stack, vector.y)
}

// Get freedom vector.
//
// GFV[] (0x0D)
//
// Pushes: x, y (2.14 fixed point numbers padded with zeroes)
//
// Pushes the x and y components of the freedom_vector onto the stack as
// two 2.14 numbers.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#get-freedom_vector>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4209>
@(private)
engine_op_gfv :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	vector := self.graphics.freedom_vector
	value_stack_push(&self.value_stack, vector.x) or_return
	return value_stack_push(&self.value_stack, vector.y)
}

// Set reference point 0.
//
// SRP0[] (0x10)
//
// Pops: p (point number)
//
// Pops a point number from the stack and sets rp0 to that point number.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-reference-point-0>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4224>
@(private)
engine_op_srp0 :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.rp0 = value_stack_pop_usize(&self.value_stack) or_return
	return nil
}

// Set reference point 1.
//
// SRP1[] (0x11)
//
// Pops: p (point number)
//
// Pops a point number from the stack and sets rp1 to that point number.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-reference-point-1>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4238>
@(private)
engine_op_srp1 :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.rp1 = value_stack_pop_usize(&self.value_stack) or_return
	return nil
}

// Set reference point 2.
//
// SRP2[] (0x12)
//
// Pops: p (point number)
//
// Pops a point number from the stack and sets rp2 to that point number.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-reference-point-2>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4252>
@(private)
engine_op_srp2 :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.rp2 = value_stack_pop_usize(&self.value_stack) or_return
	return nil
}

// Set zone pointer 0.
//
// SZP0[] (0x13)
//
// Pops: n (zone number)
//
// Pops a zone number, n, from the stack and sets zp0 to the zone with
// that number. If n is 0, zp0 points to zone 0. If n is 1, zp0 points
// to zone 1. Any other value for n is an error.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-zone-pointer-0>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4746>
@(private)
engine_op_szp0 :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	self.graphics.zp0 = zone_pointer_try_from_i32(n) or_return
	return nil
}

// Set zone pointer 1.
//
// SZP1[] (0x14)
//
// Pops: n (zone number)
//
// Pops a zone number, n, from the stack and sets zp0 to the zone with
// that number. If n is 0, zp1 points to zone 0. If n is 1, zp0 points
// to zone 1. Any other value for n is an error.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-zone-pointer-1>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4776>
@(private)
engine_op_szp1 :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	self.graphics.zp1 = zone_pointer_try_from_i32(n) or_return
	return nil
}

// Set zone pointer 2.
//
// SZP2[] (0x15)
//
// Pops: n (zone number)
//
// Pops a zone number, n, from the stack and sets zp0 to the zone with
// that number. If n is 0, zp2 points to zone 0. If n is 1, zp0 points
// to zone 1. Any other value for n is an error.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-zone-pointer-2>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4806>
@(private)
engine_op_szp2 :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	self.graphics.zp2 = zone_pointer_try_from_i32(n) or_return
	return nil
}

// Set zone pointers.
//
// SZPS[] (0x16)
//
// Pops: n (zone number)
//
// Pops a zone number from the stack and sets all of the zone pointers to
// point to the zone with that number. If n is 0, all three zone pointers
// will point to zone 0. If n is 1, all three zone pointers will point to
// zone 1. Any other value for n is an error.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-zone-pointers>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4836>
@(private)
engine_op_szps :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	zp := zone_pointer_try_from_i32(n) or_return
	self.graphics.zp0 = zp
	self.graphics.zp1 = zp
	self.graphics.zp2 = zp
	return nil
}

// Round to half grid.
//
// RTHG[] (0x19)
//
// Sets the round_state variable to state 0 (hg). In this state, the
// coordinates of a point are rounded to the nearest half grid line.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#round-to-half-grid>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4393>
@(private)
engine_op_rthg :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.round_state.mode = .Half_Grid
	return nil
}

// Round to grid.
//
// RTG[] (0x18)
//
// Sets the round_state variable to state 1 (g). In this state, distances
// are rounded to the closest grid line.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#round-to-grid>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4407>
@(private)
engine_op_rtg :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.round_state.mode = .Grid
	return nil
}

// Round to double grid.
//
// RTDG[] (0x3D)
//
// Sets the round_state variable to state 2 (dg). In this state, distances
// are rounded to the closest half or integer pixel.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#round-to-double-grid>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4420>
@(private)
engine_op_rtdg :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.round_state.mode = .Double_Grid
	return nil
}

// Round down to grid.
//
// RDTG[] (0x7D)
//
// Sets the round_state variable to state 3 (dtg). In this state, distances
// are rounded down to the closest integer grid line.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#round-down-to-grid>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4447>
@(private)
engine_op_rdtg :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.round_state.mode = .Down_To_Grid
	return nil
}

// Round up to grid.
//
// RUTG[] (0x7C)
//
// Sets the round_state variable to state 4 (utg). In this state distances
// are rounded up to the closest integer pixel boundary.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#round-up-to-grid>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4433>
@(private)
engine_op_rutg :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.round_state.mode = .Up_To_Grid
	return nil
}

// Round off.
//
// ROFF[] (0x7A)
//
// Sets the round_state variable to state 5 (off). In this state rounding
// is turned off.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#round-off>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4461>
@(private)
engine_op_roff :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.round_state.mode = .Off
	return nil
}

// Super round.
//
// SROUND[] (0x76)
//
// Pops: n (number decomposed to obtain period, phase threshold)
//
// SROUND allows you fine control over the effects of the round_state
// variable by allowing you to set the values of three components of
// the round_state: period, phase, and threshold.
//
// More formally, SROUND maps the domain of 26.6 fixed point numbers into
// a set of discrete values that are separated by equal distances.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#super-round>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4475>
@(private)
engine_op_sround :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	engine_super_round(self, 0x4000, n)
	self.graphics.round_state.mode = .Super
	return nil
}

// Super round 45 degrees.
//
// S45ROUND[] (0x77)
//
// Pops: n (number decomposed to obtain period, phase threshold)
//
// S45ROUND is analogous to SROUND. The gridPeriod is SQRT(2)/2 pixels
// rather than 1 pixel. It is useful for measuring at a 45 degree angle
// with the coordinate axes.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#super-round-45-degrees>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4492>
@(private)
engine_op_s45round :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	engine_super_round(self, 0x2D41, n)
	self.graphics.round_state.mode = .Super45
	return nil
}

// Helper function for decomposing period, phase and threshold for
// the SROUND[] and SROUND45[] instructions.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2299>
@(private = "file")
engine_super_round :: proc(self: ^Engine, grid_period: i32, selector: i32) {
	round_state := &self.graphics.round_state
	period: i32
	switch selector & 0xC0 {
	case 0:
		period = grid_period / 2
	case 0x40:
		period = grid_period
	case 0x80:
		period = grid_period * 2
	case 0xC0:
		period = grid_period
	case:
		period = round_state.period
	}
	phase: i32
	switch selector & 0x30 {
	case 0:
		phase = 0
	case 0x10:
		phase = period / 4
	case 0x20:
		phase = period / 2
	case 0x30:
		phase = period * 3 / 4
	case:
		phase = round_state.phase
	}
	threshold := period - 1 if (selector & 0x0F) == 0 else ((selector & 0x0F) - 4) * period / 8
	round_state.period = period >> 8
	round_state.phase = phase >> 8
	round_state.threshold = threshold >> 8
}

// Set loop variable.
//
// SLOOP[] (0x17)
//
// Pops: n (value for loop Graphics State variable (integer))
//
// Pops a value, n, from the stack and sets the loop variable count to
// that value. The loop variable works with the SHP[a], SHPIX[], IP[],
// FLIPPT[], and ALIGNRP[]. The value n indicates the number of times
// the instruction is to be repeated. After the instruction executes,
// the loop variable is reset to 1.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-loop-variable>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3287>
@(private)
engine_op_sloop :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	if n < 0 {
		return read_fonts.Hint_Error_Kind_Negative_Loop_Counter{}
	}
	// As in FreeType, heuristically limit the number of loops to 16 bits.
	self.graphics.loop_counter = min(u32(n), 0xFFFF)
	return nil
}

// Set minimum distance.
//
// SMD[] (0x1A)
//
// Pops: distance: value for minimum_distance (F26Dot6)
//
// Pops a value from the stack and sets the minimum_distance variable
// to that value. The distance is assumed to be expressed in sixty-fourths
// of a pixel.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-minimum_distance>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4266>
@(private)
engine_op_smd :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.min_distance = value_stack_pop_f26dot6(&self.value_stack) or_return
	return nil
}

// Instruction execution control.
//
// INSTCTRL[] (0x8E)
//
// Pops: s: selector flag (int32)
//       value: used to set value of instruction_control (uint16 padded)
//
// Sets the instruction control state variable making it possible to turn
// on or off the execution of instructions and to regulate use of
// parameters set in the CVT program. INSTCTRL[ ] can only be executed in
// the CVT program.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#instruction-execution-control>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4871>
@(private)
engine_op_instctrl :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	selector_bits := value_stack_pop(&self.value_stack) or_return
	value_bits := value_stack_pop(&self.value_stack) or_return
	selector, value := u32(selector_bits), u32(value_bits)
	// Selectors are indices starting with 1; not flags.
	// Avoid potential subtract with overflow below.
	// See <https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=70426>
	// and <https://oss-fuzz.com/testcase?key=6243979511791616>
	if !(1 <= selector && selector <= 3) {
		return nil
	}
	// Convert index to flag.
	selector_flag := u32(1) << (selector - 1)
	if value != 0 && value != selector_flag {
		return nil
	}
	// If preserving linear metrics, prevent modification of the backward
	// compatibility flag.
	if selector == 3 && target_preserve_linear_metrics(self.graphics.target) {
		return nil
	}
	#partial switch self.program.initial {
	// Typically, this instruction can only be executed in the prep table.
	case .Control_Value:
		self.graphics.instruct_control &= ~u8(selector_flag)
		self.graphics.instruct_control |= u8(value)
	// Allow an exception in the glyph program for selector 3 which can
	// temporarily disable backward compatibility mode.
	case .Glyph:
		if selector == 3 {
			self.graphics.backward_compatibility = value != 4
		}
	}
	return nil
}

// Scan conversion control.
//
// SCANCTRL[] (0x85)
//
// Pops: n: flags indicating when to turn on dropout control mode
//
// SCANCTRL is used to set the value of the Graphics State variable
// scan_control which in turn determines whether the scan converter
// will activate dropout control for this glyph.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#scan-conversion-control>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4933>
@(private)
engine_op_scanctrl :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	// Bits 0-7 represent the threshold value for ppem.
	threshold := n & 0xFF
	switch threshold {
	// A value of FF in bits 0-7 means invoke scan_control for all
	// sizes.
	case 0xFF:
		self.graphics.scan_control = true
	// A value of 0 in bits 0-7 means never invoke scan_control.
	case 0:
		self.graphics.scan_control = false
	case:
		ppem := self.graphics.ppem
		is_rotated := self.graphics.is_rotated
		is_stretched := self.graphics.is_stretched
		scan_control := &self.graphics.scan_control
		// Bits 8-13 are used to turn on scan_control in cases where
		// the specified conditions are met. Bits 8, 9 and 10 are used
		// to turn on the scan_control mode (assuming other
		// conditions do not block it). Bits 11, 12, and 13 are used to
		// turn off the dropout mode unless other conditions force it
		if (n & 0x100) != 0 && ppem <= threshold {
			// Bit 8: Set scan_control to TRUE if other conditions
			// do not block and ppem is less than or equal to the
			// threshold value.
			scan_control^ = true
		}
		if (n & 0x200) != 0 && is_rotated {
			// Bit 9: Set scan_control to TRUE if other conditions
			// do not block and the glyph is rotated
			scan_control^ = true
		}
		if (n & 0x400) != 0 && is_stretched {
			// Bit 10: Set scan_control to TRUE if other conditions
			// do not block and the glyph is stretched.
			scan_control^ = true
		}
		if (n & 0x800) != 0 && ppem > threshold {
			// Bit 11: Set scan_control to FALSE unless ppem is less
			// than or equal to the threshold value.
			scan_control^ = false
		}
		if (n & 0x1000) != 0 && is_rotated {
			// Bit 12: Set scan_control to FALSE based on rotation
			// state.
			scan_control^ = false
		}
		if (n & 0x2000) != 0 && is_stretched {
			// Bit 13: Set scan_control to FALSE based on stretched
			// state.
			scan_control^ = false
		}
	}
	return nil
}

// Scan type.
//
// SCANTYPE[] (0x8D)
//
// Pops: n: 16 bit integer
//
// Pops a 16-bit integer whose value is used to determine which rules the
// scan converter will use.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#scantype>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4980>
@(private)
engine_op_scantype :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	self.graphics.scan_type = n & 0xFFFF
	return nil
}

// Set control value table cut in.
//
// SCVTCI[] (0x1D)
//
// Pops: n: value for cut_in (F26Dot6)
//
// Sets the control_value_cut_in in the Graphics State. The value n is
// expressed in sixty-fourths of a pixel.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-control-value-table-cut-in>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4280>
@(private)
engine_op_scvtci :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.control_value_cutin = value_stack_pop_f26dot6(&self.value_stack) or_return
	return nil
}

// Set single width cut in.
//
// SSWCI[] (0x1E)
//
// Pops: n: value for single_width_cut_in (F26Dot6)
//
// Sets the single_width_cut_in in the Graphics State. The value n is
// expressed in sixty-fourths of a pixel.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-single_width_cut_in>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4294>
@(private)
engine_op_sswci :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.single_width_cutin = value_stack_pop_f26dot6(&self.value_stack) or_return
	return nil
}

// Set single width.
//
// SSW[] (0x1F)
//
// Pops: n: value for single_width_value (FUnits)
//
// Sets the single_width_value in the Graphics State. The
// single_width_value is expressed in FUnits, which the
// interpreter converts to pixels (F26Dot6).
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-single-width>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4308>
@(private)
engine_op_ssw :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	self.graphics.single_width = font_types.F26_Dot6(mul(n, self.graphics.scale))
	return nil
}

// Set auto flip on.
//
// FLIPON[] (0x4D)
//
// Sets the auto_flip Boolean in the Graphics State to TRUE causing the
// MIRP instructions to ignore the sign of Control Value Table entries.
// The default auto_flip Boolean value is TRUE.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-the-auto_flip-boolean-to-on>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4323>
@(private)
engine_op_flipon :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.auto_flip = true
	return nil
}

// Set auto flip off.
//
// FLIPOFF[] (0x4E)
//
// Set the auto_flip Boolean in the Graphics State to FALSE causing the
// MIRP instructions to use the sign of Control Value Table entries.
// The default auto_flip Boolean value is TRUE.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-the-auto_flip-boolean-to-off>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4336>
@(private)
engine_op_flipoff :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	self.graphics.auto_flip = false
	return nil
}

// Set angle weight.
//
// SANGW[] (0x7E)
//
// Pops: weight: value for angle_weight
//
// SANGW is no longer needed because of dropped support to the AA
// (Adjust Angle) instruction. AA was the only instruction that used
// angle_weight in the global graphics state.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-angle_weight>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4349>
@(private)
engine_op_sangw :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	// totally unsupported but we still need to pop the stack value
	_, err := value_stack_pop(&self.value_stack)
	return err
}

// Set delta base in graphics state.
//
// SDB[] (0x5E)
//
// Pops: n: value for delta_base
//
// Pops a number, n, and sets delta_base to the value n. The default for
// delta_base is 9.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-delta_base-in-the-graphics-state>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4362>
@(private)
engine_op_sdb :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	self.graphics.delta_base = u16(n) // The low 16 bits.
	return nil
}

// Set delta shift in graphics state.
//
// SDS[] (0x5F)
//
// Pops: n: value for delta_shift
//
// Sets delta_shift to the value n. The default for delta_shift is 3.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#set-delta_shift-in-the-graphics-state>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4376>
@(private)
engine_op_sds :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	n := value_stack_pop(&self.value_stack) or_return
	if u32(n) > 6 {
		return read_fonts.Hint_Error_Kind_Invalid_Stack_Value(n)
	}
	self.graphics.delta_shift = u16(n)
	return nil
}

// Computes a parallel or perpendicular normalized vector for the line
// between the two given points.
//
// This is common code for the "set vector to line" instructions.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L4009>
@(private)
line_vector :: proc(
	p1: font_types.Point(font_types.F26_Dot6),
	p2: font_types.Point(font_types.F26_Dot6),
	is_parallel: bool,
) -> font_types.Point(i32) {
	a := i32(p1.x - p2.x)
	b := i32(p1.y - p2.y)
	if a == 0 && b == 0 {
		// If the points are equal, set to the x axis.
		a = 0x4000
	} else if !is_parallel {
		// Perform a counter-clockwise rotation by 90 degrees to form a
		// perpendicular line.
		c_ := b
		b = a
		a = -c_
	}
	return normalize14(a, b)
}
