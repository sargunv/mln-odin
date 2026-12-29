package mln_third_party_harfrust

// What the syllable-based shapers (Indic, Khmer, Myanmar, USE) share.

// Inserts a dotted circle into every syllable of `broken_syllable_type`, after
// its repha when `repha_category` is given. `inserted` is whether the pass
// ran; `ok` is false when an index fell outside the buffer.
@(private)
insert_dotted_circles :: proc(
	font: ^Shaper_Font,
	buffer: ^Buffer,
	broken_syllable_type: u8,
	dottedcircle_category: u8,
	repha_category: Maybe(u8),
	dottedcircle_position: Maybe(u8),
) -> (
	inserted: bool,
	ok: bool,
) {
	if .Do_Not_Insert_Dotted_Circle in buffer.flags {
		return false, true
	}

	if .Has_Broken_Syllable not_in buffer.scratch_flags {
		return false, true
	}

	dottedcircle_glyph, has_glyph := shaper_font_nominal_glyph(font, 0x25CC)
	if !has_glyph {
		return false, true
	}

	dottedcircle := Glyph_Info {
		glyph_id = 0x25CC,
	}
	glyph_info_set_ot_shaper_var_u8_category(&dottedcircle, dottedcircle_category)
	if position, has_position := dottedcircle_position.?; has_position {
		glyph_info_set_ot_shaper_var_u8_auxiliary(&dottedcircle, position)
	}
	dottedcircle.glyph_id = u32(dottedcircle_glyph)

	buffer_clear_output(buffer)

	buffer.idx = 0
	last_syllable := u8(0)
	// Testing `successful` ends the loops in a buffer that is full, which a font's
	// 'ccmp' lookups can make it: no glyph is copied then, and `idx` stands still.
	// The sync below leaves the contents of a failed buffer as they are.
	for buffer.successful && buffer.idx < buffer.len {
		cur := buffer_cur(buffer, 0)
		if cur == nil {
			return false, false
		}
		syllable := glyph_info_syllable(cur)
		if last_syllable != syllable && (syllable & 0x0F) == broken_syllable_type {
			last_syllable = syllable

			ginfo := dottedcircle
			ginfo.cluster = cur.cluster
			ginfo.mask = cur.mask
			glyph_info_set_syllable(&ginfo, syllable)

			// Insert dottedcircle after possible Repha.
			if repha, has_repha := repha_category.?; has_repha {
				for buffer.successful && buffer.idx < buffer.len {
					cur = buffer_cur(buffer, 0)
					if cur == nil {
						return false, false
					}
					if last_syllable != glyph_info_syllable(cur) ||
					   glyph_info_ot_shaper_var_u8_category(cur) != repha {
						break
					}
					buffer_next_glyph(buffer)
				}
			}

			buffer_output_info(buffer, ginfo)
		} else {
			buffer_next_glyph(buffer)
		}
	}

	buffer_sync(buffer)

	return true, true
}

// The glyphs `start..end` of the buffer; false when they reach outside it.
// Borrowed: valid until the buffer next changes.
@(private)
buffer_info_range :: proc(buffer: ^Buffer, start: int, end: int) -> (infos: []Glyph_Info, ok: bool) {
	if start > end || end > len(buffer.info) {
		return nil, false
	}
	return buffer.info[start:end], true
}

// Marks every syllable of the buffer as unsafe to break.
@(private)
syllables_unsafe_to_break :: proc(buffer: ^Buffer) {
	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		buffer_unsafe_to_break(buffer, start, end)
	}
}

@(private)
syllabic_clear_var :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	for &info in buffer.info {
		glyph_info_set_syllable(&info, 0)
	}
	buffer_deallocate_var(buffer, GLYPH_INFO_SYLLABLE_VAR)

	return false, true
}
