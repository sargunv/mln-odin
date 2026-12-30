package mln_third_party_harfrust

// The Myanmar shaper. A trailing `ok` result is false when an index fell
// outside the buffer.

import font_types "mln:third_party/font_types"

@(private, rodata)
myanmar_shaper := Ot_Shaper {
	collect_features         = collect_features,
	normalization_preference = .Composed_Diacritics_No_Short_Circuit,
	setup_masks              = setup_masks,
	zero_width_marks         = .By_Gdef_Early,
}

@(private)
GLYPH_INFO_MYANMAR_CATEGORY_VAR :: GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR

@(private)
glyph_info_myanmar_category :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return glyph_info_ot_shaper_var_u8_category(self)
}

@(private)
glyph_info_set_myanmar_category :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	glyph_info_set_ot_shaper_var_u8_category(self, value)
}

@(private)
GLYPH_INFO_MYANMAR_POSITION_VAR :: GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR

@(private)
glyph_info_myanmar_position :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return glyph_info_ot_shaper_var_u8_auxiliary(self)
}

@(private)
glyph_info_set_myanmar_position :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	glyph_info_set_ot_shaper_var_u8_auxiliary(self, value)
}

// Ugly Zawgyi encoding.
// Disable all auto processing.
// https://github.com/harfbuzz/harfbuzz/issues/1162
@(private, rodata)
myanmar_zawgyi_shaper := Ot_Shaper {
	normalization_preference = .None,
	zero_width_marks         = .None,
}

@(private = "file", rodata)
myanmar_features := [8]font_types.Tag {
	// Basic features.
	// These features are applied in order, one at a time, after reordering,
	// constrained to the syllable.
	{'r', 'p', 'h', 'f'},
	{'p', 'r', 'e', 'f'},
	{'b', 'l', 'w', 'f'},
	{'p', 's', 't', 'f'},
	// Other features.
	// These features are applied all at once after clearing syllables.
	{'p', 'r', 'e', 's'},
	{'a', 'b', 'v', 's'},
	{'b', 'l', 'w', 's'},
	{'p', 's', 't', 's'},
}

@(private = "file")
glyph_info_set_myanmar_properties :: proc(self: ^Glyph_Info) {
	category, _ := get_categories(self.glyph_id)

	glyph_info_set_myanmar_category(self, category)
}

@(private = "file")
collect_features :: proc(planner: ^Shape_Planner) {
	// Do this before any lookups have been applied.
	ot_map_builder_add_gsub_pause(&planner.ot_map, myanmar_setup_syllables)

	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'l', 'o', 'c', 'l'}, {.Per_Syllable}, 1)
	// The Indic specs do not require ccmp, but we apply it here since if
	// there is a use of it, it's typically at the beginning.
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'c', 'c', 'm', 'p'}, {.Per_Syllable}, 1)

	ot_map_builder_add_gsub_pause(&planner.ot_map, reorder_myanmar)

	for feature in myanmar_features[:4] {
		ot_map_builder_enable_feature(&planner.ot_map, feature, {.Manual_ZWJ, .Per_Syllable}, 1)
		ot_map_builder_add_gsub_pause(&planner.ot_map, nil)
	}

	ot_map_builder_add_gsub_pause(&planner.ot_map, syllabic_clear_var) // Don't need syllables anymore.

	for feature in myanmar_features[4:] {
		ot_map_builder_enable_feature(&planner.ot_map, feature, {.Manual_ZWJ}, 1)
	}
}

@(private)
myanmar_setup_syllables :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	buffer_allocate_var(buffer, GLYPH_INFO_SYLLABLE_VAR)

	find_syllables_myanmar(buffer)

	syllables_unsafe_to_break(buffer)

	return false, true
}

@(private)
reorder_myanmar :: proc(_: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	inserted := insert_dotted_circles(
		font,
		buffer,
		u8(Myanmar_Machine_Syllable_Type.Broken_Cluster),
		INDIC_CATEGORY_OT_DOTTEDCIRCLE,
		nil,
		nil,
		nil,
	) or_return

	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		if !reorder_syllable_myanmar(start, end, buffer) {
			buffer_index_failed(buffer)
		}
	}

	buffer_deallocate_var(buffer, GLYPH_INFO_MYANMAR_CATEGORY_VAR)
	buffer_deallocate_var(buffer, GLYPH_INFO_MYANMAR_POSITION_VAR)

	return inserted, true
}

@(private = "file")
reorder_syllable_myanmar :: proc(start: int, end: int, buffer: ^Buffer) -> (ok: bool) {
	if start >= len(buffer.info) {
		return false
	}
	switch Myanmar_Machine_Syllable_Type(glyph_info_syllable(&buffer.info[start]) & 0x0F) {
	// We already inserted dotted-circles, so just call the consonant_syllable.
	case .Consonant_Syllable, .Broken_Cluster:
		return initial_reordering_consonant_syllable(start, end, buffer)
	case .Punctuation_Cluster, .Non_Myanmar_Cluster:
		return true
	}
	return false // the machine writes no other
}

// Rules from:
// https://docs.microsoft.com/en-us/typography/script-development/myanmar
@(private = "file")
initial_reordering_consonant_syllable :: proc(start: int, end: int, buffer: ^Buffer) -> (ok: bool) {
	if end > len(buffer.info) {
		return false // the scans below read every glyph up to `end`
	}

	reph_end := start
	if start + 3 <= end &&
	   glyph_info_myanmar_category(&buffer.info[start]) == INDIC_CATEGORY_OT_RA &&
	   glyph_info_myanmar_category(&buffer.info[start + 1]) == INDIC_CATEGORY_OT_AS &&
	   glyph_info_myanmar_category(&buffer.info[start + 2]) == INDIC_CATEGORY_OT_H {
		reph_end += 3
	}

	base := start
	for i in reph_end ..< end {
		if glyph_info_is_consonant(&buffer.info[i]) {
			base = i
			break
		}
	}

	// Reorder!
	{
		for &info in buffer.info[start:reph_end] {
			glyph_info_set_myanmar_position(&info, INDIC_POSITION_POS_AFTER_MAIN)
		}

		i := reph_end
		for ; i < base; i += 1 {
			glyph_info_set_myanmar_position(&buffer.info[i], INDIC_POSITION_POS_PRE_C)
		}

		if i < end {
			glyph_info_set_myanmar_position(&buffer.info[i], INDIC_POSITION_POS_BASE_C)
			i += 1
		}

		pos := INDIC_POSITION_POS_AFTER_MAIN
		// The following loop may be ugly, but it implements all of
		// Myanmar reordering!
		for j in i ..< end {
			info := &buffer.info[j]
			cat := glyph_info_myanmar_category(info)

			switch {
			// Pre-base reordering
			case cat == INDIC_CATEGORY_OT_MR:
				glyph_info_set_myanmar_position(info, INDIC_POSITION_POS_PRE_C)
			// Left matra
			case cat == INDIC_CATEGORY_OT_V_PRE:
				glyph_info_set_myanmar_position(info, INDIC_POSITION_POS_PRE_M)
			case cat == INDIC_CATEGORY_OT_VS:
				if j == 0 {
					return false
				}
				glyph_info_set_myanmar_position(info, glyph_info_myanmar_position(&buffer.info[j - 1]))
			case pos == INDIC_POSITION_POS_AFTER_MAIN && cat == INDIC_CATEGORY_OT_V_BLW:
				pos = INDIC_POSITION_POS_BELOW_C
				glyph_info_set_myanmar_position(info, pos)
			case pos == INDIC_POSITION_POS_BELOW_C && cat == INDIC_CATEGORY_OT_A:
				glyph_info_set_myanmar_position(info, INDIC_POSITION_POS_BEFORE_SUB)
			case pos == INDIC_POSITION_POS_BELOW_C && cat != INDIC_CATEGORY_OT_V_BLW:
				pos = INDIC_POSITION_POS_AFTER_SUB
				glyph_info_set_myanmar_position(info, pos)
			case:
				glyph_info_set_myanmar_position(info, pos)
			}
		}
	}

	buffer_sort(buffer, start, end, proc(a, b: ^Glyph_Info) -> bool {
		return glyph_info_myanmar_position(a) > glyph_info_myanmar_position(b)
	})

	// Flip left-mantra sequence
	first_left_matra := end
	last_left_matra := end

	for i in start ..< end {
		if glyph_info_myanmar_position(&buffer.info[i]) == INDIC_POSITION_POS_PRE_M {
			if first_left_matra == end {
				first_left_matra = i
			}

			last_left_matra = i
		}
	}

	// https://github.com/harfbuzz/harfbuzz/issues/3863
	if first_left_matra < last_left_matra {
		// No need to merge clusters, done already?
		buffer_reverse_range(buffer, first_left_matra, last_left_matra + 1)
		// Reverse back VS, etc.
		i := first_left_matra

		for j in i ..= last_left_matra {
			if glyph_info_myanmar_category(&buffer.info[j]) == INDIC_CATEGORY_OT_V_PRE {
				buffer_reverse_range(buffer, i, j + 1)
				i = j + 1
			}
		}
	}
	return true
}

@(private = "file")
setup_masks :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) {
	buffer_allocate_var(buffer, GLYPH_INFO_MYANMAR_CATEGORY_VAR)
	buffer_allocate_var(buffer, GLYPH_INFO_MYANMAR_POSITION_VAR)

	// No masks, we just save information about characters.
	for &info in buffer_info_slice(buffer) {
		glyph_info_set_myanmar_properties(&info)
	}
}
