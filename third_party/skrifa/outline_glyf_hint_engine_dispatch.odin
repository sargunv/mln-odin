package mln_third_party_skrifa

// Instruction decoding and dispatch.

import read_fonts "mln:third_party/read_fonts"

// Resets state for the specified program and executes all instructions.
@(private)
engine_run_program :: proc(
	self: ^Engine,
	program: read_fonts.Program,
	is_pedantic: bool,
) -> (
	err: Maybe(read_fonts.Hint_Error),
) {
	engine_reset(self, program, is_pedantic)
	return engine_run(self)
}

// Set internal state for running the specified program.
@(private)
engine_reset :: proc(self: ^Engine, program: read_fonts.Program, is_pedantic: bool) {
	program_state_reset(&self.program, program)
	// Reset overall graphics state, keeping the retained bits.
	graphics_state_reset(&self.graphics)
	self.graphics.is_pedantic = is_pedantic
	work_budget_reset(&self.work_budget)
	// Program specific setup.
	switch program {
	case .Font:
		definition_map_reset(&self.definitions.functions)
		definition_map_reset(&self.definitions.instructions)
	case .Control_Value:
		self.graphics.backward_compatibility = false
	case .Glyph:
		// Instruct control bit 1 says we reset retained graphics state
		// to default values.
		if self.graphics.instruct_control & 2 != 0 {
			graphics_state_reset_retained(&self.graphics)
		}
		// Set backward compatibility mode. A font that needs its
		// instructions for correct contours runs without it, as
		// FreeType runs one.
		if self.cleartype.is_hint_reliant {
			self.graphics.backward_compatibility = false
		} else if target_preserve_linear_metrics(self.graphics.target) {
			self.graphics.backward_compatibility = true
		} else if target_is_smooth(self.graphics.target) {
			self.graphics.backward_compatibility = (self.graphics.instruct_control & 0x4) == 0
		} else {
			self.graphics.backward_compatibility = false
		}
	}
}

// Decodes and dispatches all instructions until completion or error.
@(private)
engine_run :: proc(self: ^Engine) -> (err: Maybe(read_fonts.Hint_Error)) {
	count := 0
	for {
		ins, decode_err := engine_decode(self) or_break
		if decode_err != nil {
			return decode_err
		}
		engine_dispatch(self, &ins) or_return
		count += 1
		if count > MAX_RUN_INSTRUCTIONS {
			return read_fonts.Hint_Error {
				program = self.program.current,
				pc = ins.pc,
				opcode = ins.opcode,
				kind = read_fonts.Hint_Error_Kind_Exceeded_Execution_Budget{},
			}
		}
	}
	return nil
}

// Decodes the next instruction from the current program.
//
// `ok` is false at the end of the program.
@(private)
engine_decode :: proc(
	self: ^Engine,
) -> (
	instruction: read_fonts.Instruction,
	err: Maybe(read_fonts.Hint_Error),
	ok: bool,
) {
	ins, decode_err := read_fonts.decoder_decode(&self.program.decoder) or_return
	if decode_err != .None {
		return {},
			read_fonts.Hint_Error {
				program = self.program.current,
				pc = self.program.decoder.pc,
				kind = read_fonts.Hint_Error_Kind_Unexpected_End_Of_Bytecode{},
			},
			true
	}
	return ins, nil, true
}

// Executes the appropriate code for the given instruction.
@(private)
engine_dispatch :: proc(self: ^Engine, ins: ^read_fonts.Instruction) -> (err: Maybe(read_fonts.Hint_Error)) {
	current_program := self.program.current
	kind := engine_dispatch_inner(self, ins)
	if kind == nil {
		return nil
	}
	return read_fonts.Hint_Error{program = current_program, pc = ins.pc, opcode = ins.opcode, kind = kind}
}

@(private = "file")
engine_dispatch_inner :: proc(self: ^Engine, ins: ^read_fonts.Instruction) -> read_fonts.Hint_Error_Kind {
	opcode := ins.opcode
	raw_opcode := u8(opcode)
	#partial switch ins.opcode {
	case .SVTCA0, .SVTCA1, .SPVTCA0, .SPVTCA1, .SFVTCA0, .SFVTCA1:
		return engine_op_svtca(self, raw_opcode)
	case .SPVTL0, .SPVTL1, .SFVTL0, .SFVTL1:
		return engine_op_svtl(self, raw_opcode)
	case .SPVFS:
		return engine_op_spvfs(self)
	case .SFVFS:
		return engine_op_sfvfs(self)
	case .GPV:
		return engine_op_gpv(self)
	case .GFV:
		return engine_op_gfv(self)
	case .SFVTPV:
		return engine_op_sfvtpv(self)
	case .ISECT:
		return engine_op_isect(self)
	case .SRP0:
		return engine_op_srp0(self)
	case .SRP1:
		return engine_op_srp1(self)
	case .SRP2:
		return engine_op_srp2(self)
	case .SZP0:
		return engine_op_szp0(self)
	case .SZP1:
		return engine_op_szp1(self)
	case .SZP2:
		return engine_op_szp2(self)
	case .SZPS:
		return engine_op_szps(self)
	case .SLOOP:
		return engine_op_sloop(self)
	case .RTG:
		return engine_op_rtg(self)
	case .RTHG:
		return engine_op_rthg(self)
	case .SMD:
		return engine_op_smd(self)
	case .ELSE:
		return engine_op_else(self)
	case .JMPR:
		return engine_op_jmpr(self)
	case .SCVTCI:
		return engine_op_scvtci(self)
	case .SSWCI:
		return engine_op_sswci(self)
	case .SSW:
		return engine_op_ssw(self)
	case .DUP:
		return engine_op_dup(self)
	case .POP:
		return engine_op_pop(self)
	case .CLEAR:
		return engine_op_clear(self)
	case .SWAP:
		return engine_op_swap(self)
	case .DEPTH:
		return engine_op_depth(self)
	case .CINDEX:
		return engine_op_cindex(self)
	case .MINDEX:
		return engine_op_mindex(self)
	case .ALIGNPTS:
		return engine_op_alignpts(self)
	// UNUSED: 0x28
	case .UTP:
		return engine_op_utp(self)
	case .LOOPCALL:
		return engine_op_loopcall(self)
	case .CALL:
		return engine_op_call(self)
	case .FDEF:
		return engine_op_fdef(self)
	case .ENDF:
		return engine_op_endf(self)
	case .MDAP0, .MDAP1:
		return engine_op_mdap(self, raw_opcode)
	case .IUP0, .IUP1:
		return engine_op_iup(self, raw_opcode)
	case .SHP0, .SHP1:
		return engine_op_shp(self, raw_opcode)
	case .SHC0, .SHC1:
		return engine_op_shc(self, raw_opcode)
	case .SHZ0, .SHZ1:
		return engine_op_shz(self, raw_opcode)
	case .SHPIX:
		return engine_op_shpix(self)
	case .IP:
		return engine_op_ip(self)
	case .MSIRP0, .MSIRP1:
		return engine_op_msirp(self, raw_opcode)
	case .ALIGNRP:
		return engine_op_alignrp(self)
	case .RTDG:
		return engine_op_rtdg(self)
	case .MIAP0, .MIAP1:
		return engine_op_miap(self, raw_opcode)
	case .NPUSHB, .NPUSHW:
		return engine_op_push(self, ins.inline_operands)
	case .WS:
		return engine_op_ws(self)
	case .RS:
		return engine_op_rs(self)
	case .WCVTP:
		return engine_op_wcvtp(self)
	case .RCVT:
		return engine_op_rcvt(self)
	case .GC0, .GC1:
		return engine_op_gc(self, raw_opcode)
	case .SCFS:
		return engine_op_scfs(self)
	case .MD0, .MD1:
		return engine_op_md(self, raw_opcode)
	case .MPPEM:
		return engine_op_mppem(self)
	case .MPS:
		return engine_op_mps(self)
	case .FLIPON:
		return engine_op_flipon(self)
	case .FLIPOFF:
		return engine_op_flipoff(self)
	// Should be unused in production fonts, but we may want to
	// support debugging at some point. Just pops a value from
	// the stack.
	case .DEBUG:
		_ = value_stack_pop(&self.value_stack) or_return
	case .LT:
		return engine_op_lt(self)
	case .LTEQ:
		return engine_op_lteq(self)
	case .GT:
		return engine_op_gt(self)
	case .GTEQ:
		return engine_op_gteq(self)
	case .EQ:
		return engine_op_eq(self)
	case .NEQ:
		return engine_op_neq(self)
	case .ODD:
		return engine_op_odd(self)
	case .EVEN:
		return engine_op_even(self)
	case .IF:
		return engine_op_if(self)
	case .EIF:
		return engine_op_eif(self)
	case .AND:
		return engine_op_and(self)
	case .OR:
		return engine_op_or(self)
	case .NOT:
		return engine_op_not(self)
	case .DELTAP1:
		return engine_op_deltap(self, opcode)
	case .SDB:
		return engine_op_sdb(self)
	case .SDS:
		return engine_op_sds(self)
	case .ADD:
		return engine_op_add(self)
	case .SUB:
		return engine_op_sub(self)
	case .DIV:
		return engine_op_div(self)
	case .MUL:
		return engine_op_mul(self)
	case .ABS:
		return engine_op_abs(self)
	case .NEG:
		return engine_op_neg(self)
	case .FLOOR:
		return engine_op_floor(self)
	case .CEILING:
		return engine_op_ceiling(self)
	case .ROUND00, .ROUND01, .ROUND10, .ROUND11:
		return engine_op_round(self)
	// "No round" means do nothing :)
	case .NROUND00, .NROUND01, .NROUND10, .NROUND11:
	case .WCVTF:
		return engine_op_wcvtf(self)
	case .DELTAP2, .DELTAP3:
		return engine_op_deltap(self, opcode)
	case .DELTAC1, .DELTAC2, .DELTAC3:
		return engine_op_deltac(self, opcode)
	case .SROUND:
		return engine_op_sround(self)
	case .S45ROUND:
		return engine_op_s45round(self)
	case .JROT:
		return engine_op_jrot(self)
	case .JROF:
		return engine_op_jrof(self)
	case .ROFF:
		return engine_op_roff(self)
	// UNUSED: 0x7B
	case .RUTG:
		return engine_op_rutg(self)
	case .RDTG:
		return engine_op_rdtg(self)
	case .SANGW:
		return engine_op_sangw(self)
	// Unsupported instruction, do nothing
	case .AA:
	case .FLIPPT:
		return engine_op_flippt(self)
	case .FLIPRGON:
		return engine_op_fliprgon(self)
	case .FLIPRGOFF:
		return engine_op_fliprgoff(self)
	// UNUSED: 0x83 | 0x84
	case .SCANCTRL:
		return engine_op_scanctrl(self)
	case .SDPVTL0, .SDPVTL1:
		return engine_op_sdpvtl(self, raw_opcode)
	case .GETINFO:
		return engine_op_getinfo(self)
	case .IDEF:
		return engine_op_idef(self)
	case .ROLL:
		return engine_op_roll(self)
	case .MAX:
		return engine_op_max(self)
	case .MIN:
		return engine_op_min(self)
	case .SCANTYPE:
		return engine_op_scantype(self)
	case .INSTCTRL:
		return engine_op_instctrl(self)
	// UNUSED: 0x8F | 0x90 (ADJUST?)
	case .GETVARIATION:
		return engine_op_getvariation(self)
	case .GETDATA:
		return engine_op_getdata(self)
	case:
		// FreeType handles MIRP, MDRP and pushes here.
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L7629>
		if opcode >= .MIRP00000 {
			return engine_op_mirp(self, raw_opcode)
		} else if opcode >= .MDRP00000 {
			return engine_op_mdrp(self, raw_opcode)
		} else if opcode >= .PUSHB000 {
			return engine_op_push(self, ins.inline_operands)
		}
		return engine_op_unknown(self, raw_opcode)
	}
	return nil
}
