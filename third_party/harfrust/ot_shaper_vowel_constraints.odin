package mln_third_party_harfrust

// Dotted circles for vowel sequences that look like another vowel. The
// sequences are those of HarfBuzz's `gen-vowel-constraints.py`.

// Looks `i` glyphs ahead across default ignorables; 0 matches nothing at end
// of input.
@(private = "file")
cur_glyph :: proc(buffer: ^Buffer, i: int) -> u32 {
	infos := buffer_glyph_infos(buffer)
	pos := buffer.idx
	for _ in 0 ..< i {
		if pos >= len(infos) {
			return 0
		}
		pos += 1
		for pos < len(infos) && glyph_info_is_default_ignorable(&infos[pos]) {
			pos += 1
		}
	}
	return infos[pos].glyph_id if pos < len(infos) else 0
}

// Moves to the next glyph that is no default ignorable.
@(private = "file")
next_vowel_constraint_glyph :: proc(buffer: ^Buffer) {
	if !buffer.successful {
		return
	}
	buffer_next_glyph(buffer)
	for buffer.successful && buffer.idx < buffer.len {
		info := buffer_cur(buffer, 0)
		if info == nil || !glyph_info_is_default_ignorable(info) {
			break
		}
		buffer_next_glyph(buffer)
	}
}

@(private = "file")
output_dotted_circle :: proc(buffer: ^Buffer) {
	buffer_output_glyph(buffer, 0x25CC)
	if !buffer.successful {
		return
	}
	out_idx := buffer.out_len - 1
	out_info := buffer_out_info(buffer)
	if out_idx >= 0 && out_idx < len(out_info) {
		glyph_info_init_unicode_props(&out_info[out_idx], &buffer.scratch_flags)
		glyph_info_clear_continuation(&out_info[out_idx])
	}
}

// Ends a matched sequence whose output begins at `start`.
@(private = "file")
output_with_dotted_circle :: proc(buffer: ^Buffer, start: int) {
	output_dotted_circle(buffer)
	next_vowel_constraint_glyph(buffer)
	// The dotted circle depends on the surrounding context, so the
	// matched run (possibly split across clusters by a transparent
	// default ignorable) must not be broken or concatenated.
	buffer_unsafe_to_break_in_outbuffer(buffer, start, buffer.out_len)
}

@(private)
preprocess_text_vowel_constraints :: proc(buffer: ^Buffer) {
	if .Do_Not_Insert_Dotted_Circle in buffer.flags {
		return
	}

	// UGLY UGLY UGLY business of adding dotted-circle in the middle of
	// vowel-sequences that look like another vowel.  Data for each script
	// collected from the USE script development spec.
	// Default ignorables are transparent between listed code points.
	//
	// https://github.com/harfbuzz/harfbuzz/issues/1019
	buffer_clear_output(buffer)
	script, _ := buffer.script.? // a zero script is none of these
	switch script {
	case SCRIPT_DEVANAGARI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0905:
				switch cur_glyph(buffer, 1) {
				case 0x093A, 0x093B, 0x093E, 0x0945, 0x0946, 0x0949, 0x094A, 0x094B, 0x094C, 0x094F, 0x0956, 0x0957:
					matched = true
				}
			case 0x0906:
				switch cur_glyph(buffer, 1) {
				case 0x093A, 0x0945, 0x0946, 0x0947, 0x0948:
					matched = true
				}
			case 0x0909:
				matched = 0x0941 == cur_glyph(buffer, 1)
			case 0x090F:
				switch cur_glyph(buffer, 1) {
				case 0x0945, 0x0946, 0x0947:
					matched = true
				}
			case 0x0930:
				if 0x094D == cur_glyph(buffer, 1) && buffer.idx + 2 < buffer.len && 0x0907 == cur_glyph(buffer, 2) {
					next_vowel_constraint_glyph(buffer)
					next_vowel_constraint_glyph(buffer)
					output_dotted_circle(buffer)
				}
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_BENGALI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0985:
				matched = 0x09BE == cur_glyph(buffer, 1)
			case 0x098B:
				matched = 0x09C3 == cur_glyph(buffer, 1)
			case 0x098C:
				matched = 0x09E2 == cur_glyph(buffer, 1)
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_GURMUKHI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0A05:
				switch cur_glyph(buffer, 1) {
				case 0x0A3E, 0x0A48, 0x0A4C:
					matched = true
				}
			case 0x0A72:
				switch cur_glyph(buffer, 1) {
				case 0x0A3F, 0x0A40, 0x0A47:
					matched = true
				}
			case 0x0A73:
				switch cur_glyph(buffer, 1) {
				case 0x0A41, 0x0A42, 0x0A4B:
					matched = true
				}
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_GUJARATI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0A85:
				switch cur_glyph(buffer, 1) {
				case 0x0ABE, 0x0AC5, 0x0AC7, 0x0AC8, 0x0AC9, 0x0ACB, 0x0ACC:
					matched = true
				}
			case 0x0AC5:
				matched = 0x0ABE == cur_glyph(buffer, 1)
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_ORIYA:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0B05:
				matched = 0x0B3E == cur_glyph(buffer, 1)
			case 0x0B0F, 0x0B13:
				matched = 0x0B57 == cur_glyph(buffer, 1)
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_TAMIL:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			if 0x0B85 == cur_glyph(buffer, 0) && 0x0BC2 == cur_glyph(buffer, 1) {
				next_vowel_constraint_glyph(buffer)
				output_dotted_circle(buffer)
			}
			next_vowel_constraint_glyph(buffer)
		}
	case SCRIPT_TELUGU:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0C12:
				switch cur_glyph(buffer, 1) {
				case 0x0C4C, 0x0C55:
					matched = true
				}
			case 0x0C3F, 0x0C46, 0x0C4A:
				matched = 0x0C55 == cur_glyph(buffer, 1)
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_KANNADA:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0C89, 0x0C8B:
				matched = 0x0CBE == cur_glyph(buffer, 1)
			case 0x0C92:
				matched = 0x0CCC == cur_glyph(buffer, 1)
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_MALAYALAM:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0D07, 0x0D09:
				matched = 0x0D57 == cur_glyph(buffer, 1)
			case 0x0D0E:
				matched = 0x0D46 == cur_glyph(buffer, 1)
			case 0x0D12:
				switch cur_glyph(buffer, 1) {
				case 0x0D3E, 0x0D57:
					matched = true
				}
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_SINHALA:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x0D85:
				switch cur_glyph(buffer, 1) {
				case 0x0DCF, 0x0DD0, 0x0DD1:
					matched = true
				}
			case 0x0D8B, 0x0D8F, 0x0D94:
				matched = 0x0DDF == cur_glyph(buffer, 1)
			case 0x0D8D:
				matched = 0x0DD8 == cur_glyph(buffer, 1)
			case 0x0D91:
				switch cur_glyph(buffer, 1) {
				case 0x0DCA, 0x0DD9, 0x0DDA, 0x0DDC, 0x0DDD, 0x0DDE:
					matched = true
				}
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_BRAHMI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x11005:
				matched = 0x11038 == cur_glyph(buffer, 1)
			case 0x1100B:
				matched = 0x1103E == cur_glyph(buffer, 1)
			case 0x1100F:
				matched = 0x11042 == cur_glyph(buffer, 1)
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_KHOJKI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x11200:
				switch cur_glyph(buffer, 1) {
				case 0x1122C, 0x11231, 0x11233:
					matched = true
				}
			case 0x11206:
				matched = 0x1122C == cur_glyph(buffer, 1)
			case 0x1122C:
				switch cur_glyph(buffer, 1) {
				case 0x11230, 0x11231:
					matched = true
				}
			case 0x11240:
				matched = 0x1122E == cur_glyph(buffer, 1)
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_KHUDAWADI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x112B0:
				switch cur_glyph(buffer, 1) {
				case 0x112E0, 0x112E5, 0x112E6, 0x112E7, 0x112E8:
					matched = true
				}
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_TIRHUTA:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x11481:
				matched = 0x114B0 == cur_glyph(buffer, 1)
			case 0x1148B, 0x1148D:
				matched = 0x114BA == cur_glyph(buffer, 1)
			case 0x114AA:
				switch cur_glyph(buffer, 1) {
				case 0x114B5, 0x114B6:
					matched = true
				}
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_MODI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x11600, 0x11601:
				switch cur_glyph(buffer, 1) {
				case 0x11639, 0x1163A:
					matched = true
				}
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	case SCRIPT_TAKRI:
		buffer.idx = 0
		for buffer.idx + 1 < buffer.len {
			start := buffer.out_len
			matched := false
			switch cur_glyph(buffer, 0) {
			case 0x11680:
				switch cur_glyph(buffer, 1) {
				case 0x116AD, 0x116B4, 0x116B5:
					matched = true
				}
			case 0x11686:
				matched = 0x116B2 == cur_glyph(buffer, 1)
			}
			next_vowel_constraint_glyph(buffer)
			if matched {
				output_with_dotted_circle(buffer, start)
			}
		}
	}
	buffer_sync(buffer)
}
