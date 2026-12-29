package mln_third_party_skrifa

// Managing delta exceptions.
//
// Implements 6 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#managing-exceptions>

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Delta exception P1, P2 and P3.
//
// DELTAP1[] (0x5D)
// DELTAP2[] (0x71)
// DELTAP3[] (0x72)
//
// Pops: n: number of pairs of exception specifications and points (uint32)
//       p1, arg1, p2, arg2, ..., pnn argn: n pairs of exception specifications
//             and points (pairs of uint32s)
//
// DELTAP moves the specified points at the size and by the
// amount specified in the paired argument. An arbitrary number of points
// and arguments can be specified.
//
// The only difference between the instructions is the bias added to the
// point adjustment.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#delta-exception-p1>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6509>
@(private)
engine_op_deltap :: proc(self: ^Engine, opcode: read_fonts.Opcode) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	ppem := u32(gs.ppem)
	point_count := len(graphics_state_zp0(gs).points)
	n := value_stack_pop_count_checked(&self.value_stack) or_return
	// Each exception requires two values on the stack so limit our
	// count to prevent looping in non-pedantic mode (where the stack ops
	// will produce 0 instead of an underflow error)
	n = min(n, self.value_stack.len / 2)
	bias: u32
	#partial switch opcode {
	case .DELTAP2:
		bias = 16
	case .DELTAP3:
		bias = 32
	}
	bias += u32(gs.delta_base)
	back_compat := gs.backward_compatibility
	did_iup := gs.did_iup_x && gs.did_iup_y
	for _ in 0 ..< n {
		point_ix := value_stack_pop_usize(&self.value_stack) or_return
		b := value_stack_pop(&self.value_stack) or_return
		// FreeType notes that some popular fonts contain invalid DELTAP
		// instructions so out of bounds points are ignored.
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6537>
		if uint(point_ix) >= uint(point_count) {
			continue
		}
		if ppem != ((u32(b) & 0xF0) >> 4) + bias {
			continue
		}
		// Blindly copying FreeType here
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6565>
		b = (b & 0xF) - 8
		if b >= 0 {
			b += 1
		}
		// SDS keeps `delta_shift` within 0..=6.
		b *= 1 << (6 - gs.delta_shift)
		distance := font_types.F26_Dot6(b)
		if back_compat {
			if !did_iup &&
			   ((gs.is_composite && gs.freedom_vector.y != 0) ||
					   (zone_is_touched(graphics_state_zp0(gs), point_ix, .Y) or_return)) {
				graphics_state_move_point(gs, gs.zp0, point_ix, distance) or_return
			}
		} else {
			graphics_state_move_point(gs, gs.zp0, point_ix, distance) or_return
		}
	}
	return nil
}

// Delta exception C1, C2 and C3.
//
// DELTAC1[] (0x73)
// DELTAC2[] (0x74)
// DELTAC3[] (0x75)
//
// Pops: n: number of pairs of exception specifications and CVT entry numbers (uint32)
//       c1, arg1, c2, arg2,..., cn, argn: (pairs of uint32s)
//
// DELTAC changes the value in each CVT entry specified at the size and
// by the amount specified in its paired argument.
//
// The only difference between the instructions is the bias added to the
// adjustment.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#delta-exception-c1>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6604>
@(private)
engine_op_deltac :: proc(self: ^Engine, opcode: read_fonts.Opcode) -> read_fonts.Hint_Error_Kind {
	gs := &self.graphics
	ppem := u32(gs.ppem)
	n := value_stack_pop_count_checked(&self.value_stack) or_return
	// Each exception requires two values on the stack so limit our
	// count to prevent looping in non-pedantic mode (where the stack ops
	// will produce 0 instead of an underflow error)
	n = min(n, self.value_stack.len / 2)
	bias: u32
	#partial switch opcode {
	case .DELTAC2:
		bias = 16
	case .DELTAC3:
		bias = 32
	}
	bias += u32(gs.delta_base)
	for _ in 0 ..< n {
		cvt_ix := value_stack_pop_usize(&self.value_stack) or_return
		b := value_stack_pop(&self.value_stack) or_return
		if ppem != ((u32(b) & 0xF0) >> 4) + bias {
			continue
		}
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6660>
		b = (b & 0xF) - 8
		if b >= 0 {
			b += 1
		}
		// SDS keeps `delta_shift` within 0..=6.
		b *= 1 << (6 - gs.delta_shift)
		cvt_val := cvt_get(&self.cvt, cvt_ix) or_return
		cvt_set(&self.cvt, cvt_ix, cvt_val + font_types.F26_Dot6(b)) or_return
	}
	return nil
}
