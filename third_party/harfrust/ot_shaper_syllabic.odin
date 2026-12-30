package mln_third_party_harfrust

// What the syllable-based shapers (Indic, Khmer, Myanmar, USE) share.

// The categories of the two glyphs of a reph written as Ra + Halant.
@(private)
Ra_Halant_Categories :: struct {
	ra:     u8,
	halant: u8,
}

// Inserts a dotted circle into every syllable of `broken_syllable_type`, after
// its repha when `repha_category` or `ra_halant_categories` is given.
// `inserted` is whether the pass ran; `ok` is false when an index fell outside
// the buffer.
@(private)
insert_dotted_circles :: proc(
	font: ^Shaper_Font,
	buffer: ^Buffer,
	broken_syllable_type: u8,
	dottedcircle_category: u8,
	repha_category: Maybe(u8),
	dottedcircle_position: Maybe(u8),
	ra_halant_categories: Maybe(Ra_Halant_Categories),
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
			// Likewise after a reph written as Ra + Halant. A broken
			// syllable has no base, so a Ra at its start can only be that.
			if categories, has_categories := ra_halant_categories.?;
			   has_categories && buffer.idx + 1 < buffer.len && buffer.successful {
				ra, halant := buffer_cur(buffer, 0), buffer_cur(buffer, 1)
				if ra == nil || halant == nil {
					return false, false
				}
				if glyph_info_ot_shaper_var_u8_category(ra) == categories.ra &&
				   last_syllable == glyph_info_syllable(halant) &&
				   glyph_info_ot_shaper_var_u8_category(halant) == categories.halant {
					buffer_next_glyph(buffer)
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

// Marks every syllable of the buffer as unsafe to break, and records where a
// syllable past the limit is cut.
@(private)
syllables_unsafe_to_break :: proc(buffer: ^Buffer) {
	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		record_syllable_cut(buffer, start, end)
		buffer_unsafe_to_break(buffer, start, end)
	}
}

// Call for each piece `start..end` that `buffer_next_syllable` ends. Only
// pieces that reach the limit can need their cut recorded for later passes.
@(private)
record_syllable_cut :: #force_inline proc(buffer: ^Buffer, start: int, end: int) {
	if end - start >= MAX_SYLLABLE_LENGTH && !record_syllable_cut_slow(buffer, start, end) {
		buffer_index_failed(buffer)
	}
}

// Record cuts in the glyphs' syllables, which substituted glyphs inherit, so
// walks before and after substitutions see the same pieces. Give every piece
// but the last a serial different from its neighbours, leaving other syllables
// untouched. The pieces are not syllables on their own and text must not be
// broken between them, so keep the whole syllable in one cluster.
@(private = "file")
record_syllable_cut_slow :: #force_no_inline proc(buffer: ^Buffer, start: int, end: int) -> (ok: bool) {
	infos := buffer_info_range(buffer, 0, buffer.len) or_return
	if start >= len(infos) || end > len(infos) {
		return false
	}
	syllable := glyph_info_syllable(&infos[start])
	if end == len(infos) || glyph_info_syllable(&infos[end]) != syllable {
		return true // Not cut.
	}

	syllable_end := end
	for syllable_end < len(infos) && glyph_info_syllable(&infos[syllable_end]) == syllable {
		syllable_end += 1
	}
	prev_serial := glyph_info_syllable(&infos[start - 1]) >> 4 if start != 0 else 0
	last_serial := syllable >> 4

	buffer_merge_clusters(buffer, start, syllable_end)

	// Alternate two serials different from both the previous syllable and
	// the serial kept by the last piece.
	serials: [2]u8
	serial := u8(1)
	for &value in serials {
		for serial == prev_serial || serial == last_serial {
			serial += 1
		}
		value = serial
		serial += 1
	}

	j := 0
	for piece := start; syllable_end - piece > MAX_SYLLABLE_LENGTH; piece += MAX_SYLLABLE_LENGTH {
		value := (serials[j] << 4) | (syllable & 0x0F)
		for &info in buffer_info_range(buffer, piece, piece + MAX_SYLLABLE_LENGTH) or_return {
			glyph_info_set_syllable(&info, value)
		}
		j ~= 1
	}

	return true
}

@(private)
syllabic_clear_var :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	for &info in buffer_info_slice(buffer) {
		glyph_info_set_syllable(&info, 0)
	}
	buffer_deallocate_var(buffer, GLYPH_INFO_SYLLABLE_VAR)

	return false, true
}
