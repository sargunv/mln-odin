package mln_third_party_harfrust

// The shaping pipeline; `shape` and the `Ot_Shape_Context` type are in
// shape.odin. An `ok` that is false means that an index fell outside the
// buffer.

import "base:intrinsics"

// Runs a compiled plan using prepared layout data and effective font queries.
//
// An error leaves the buffer as it was.
@(private)
shape_with_font :: proc(
	plan: ^Shape_Plan,
	font: ^Shaper_Font,
	buffer: ^Buffer,
	features: []Feature,
	point_size: Maybe(f32),
) -> Shape_Error {
	if buffer.content_type == .Glyphs {
		return Shape_Error_Already_Shaped{}
	}
	if buffer.direction != plan.direction {
		return Shape_Error_Direction_Mismatch{plan = plan.direction, buffer = buffer.direction}
	}
	plan_script := plan.script.? or_else SCRIPT_UNKNOWN
	buffer_script := buffer.script.? or_else SCRIPT_UNKNOWN
	if buffer_script != plan_script {
		return Shape_Error_Script_Mismatch{plan = plan_script, buffer = buffer_script}
	}

	buffer_enter(buffer)
	if buffer.len > 0 {
		ctx := Ot_Shape_Context {
			plan             = plan,
			font             = font,
			buffer           = buffer,
			features         = features,
			target_direction = buffer.direction,
			point_size       = point_size,
		}
		ot_shape_context_shape_internal(&ctx)
	}
	buffer_leave(buffer)
	buffer.content_type = .Glyphs
	return nil
}

@(private = "file")
ot_shape_context_glyph_h_advances :: proc(self: ^Ot_Shape_Context) {
	if self.buffer.len == 0 {
		return
	}
	shaper_font_glyph_h_advances(self.font, advances_make(self.buffer))
}

// hb_ot_shape_internal: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L1171>
@(private = "file")
ot_shape_context_shape_internal :: proc(self: ^Ot_Shape_Context) {
	buffer_allocate_unicode_vars(self.buffer)

	if !ot_shape_context_set_unicode_props(self, self.plan.ot_map.global_mask) {
		buffer_index_failed(self.buffer)
	}
	if !ot_shape_context_insert_dotted_circle(self) {
		buffer_index_failed(self.buffer)
	}

	form_clusters(self.buffer)

	ensure_native_direction(self.buffer)

	if func := self.plan.shaper.preprocess_text; func != nil && !func(self.plan, self.font, self.buffer) {
		buffer_index_failed(self.buffer)
	}

	ot_shape_context_substitute_pre(self)
	ot_shape_context_position(self)
	ot_shape_context_substitute_post(self)

	propagate_flags(self.buffer)

	buffer_deallocate_unicode_vars(self.buffer)

	self.buffer.direction = self.target_direction
}

// hb_ot_substitute_pre: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L936>
@(private = "file")
ot_shape_context_substitute_pre :: proc(self: ^Ot_Shape_Context) {
	ot_shape_context_substitute_default(self)

	buffer_allocate_gsubgpos_vars(self.buffer)

	ot_shape_context_substitute_plan(self)

	if self.plan.apply_morx && self.plan.apply_gpos {
		remove_deleted_glyphs(self.buffer)
	}
}

// hb_ot_substitute_post: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L951>
@(private = "file")
ot_shape_context_substitute_post :: proc(self: ^Ot_Shape_Context) {
	if self.plan.apply_morx && !self.plan.apply_gpos {
		remove_deleted_glyphs(self.buffer)
	}

	deal_with_variation_selectors(self.buffer)
	hide_default_ignorables(self.buffer, self.font)

	if func := self.plan.shaper.postprocess_glyphs; func != nil {
		func(self.plan, self.font, self.buffer)
	}
}

// hb_ot_substitute_default: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L889>
@(private = "file")
ot_shape_context_substitute_default :: proc(self: ^Ot_Shape_Context) {
	ot_shape_context_rotate_chars(self)

	buffer_allocate_var(self.buffer, GLYPH_INFO_NORMALIZER_GLYPH_INDEX_VAR)

	if !normalize(self.plan, self.buffer, self.font) {
		buffer_index_failed(self.buffer)
	}

	ot_shape_context_setup_masks(self)

	// This is unfortunate to go here, but necessary...
	if self.plan.fallback_mark_positioning {
		recategorize_marks(self.buffer)
	}

	map_glyphs_fast(self.buffer)
	self.buffer.content_type = .Glyphs

	buffer_deallocate_var(self.buffer, GLYPH_INFO_NORMALIZER_GLYPH_INDEX_VAR)
}

// hb_ot_substitute_plan: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L911>
@(private = "file")
ot_shape_context_substitute_plan :: proc(self: ^Ot_Shape_Context) {
	if self.plan.apply_morx {
		substitute_start(shaper_font_layout(self.font).ot, self.buffer)

		if self.plan.fallback_glyph_classes {
			synthesize_glyph_classes(self.buffer)
		}

		layout_substitute(self.plan, shaper_font_layout(self.font), self.buffer, self.features)
		// The digest is only read by the OT lookup-apply loop; without
		// GPOS ahead, nothing consumes it.
		if self.plan.apply_gpos {
			buffer_update_digest(self.buffer)
		}
	} else {
		substitute_start_with_digest(shaper_font_layout(self.font).ot, self.buffer)

		if self.plan.fallback_glyph_classes {
			synthesize_glyph_classes(self.buffer)
		}

		gsub_substitute(self.plan, self.font, self.buffer)
	}
}

// hb_ot_position: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L1094>
@(private = "file")
ot_shape_context_position :: proc(self: ^Ot_Shape_Context) {
	buffer_clear_positions(self.buffer)

	ot_shape_context_position_default(self)
	ot_shape_context_position_plan(self)

	if direction_is_backward(self.buffer.direction) {
		buffer_reverse(self.buffer)
	}

	buffer_deallocate_gsubgpos_vars(self.buffer)
}

// hb_ot_position_default: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L1002>
@(private = "file")
ot_shape_context_position_default :: proc(self: ^Ot_Shape_Context) {
	if direction_is_horizontal(self.buffer.direction) {
		ot_shape_context_glyph_h_advances(self)
	} else {
		infos, positions := buffer_infos_and_positions(self.buffer)
		for &info, i in infos[:min(len(infos), len(positions))] {
			pos := &positions[i]
			glyph := glyph_info_as_glyph(&info)
			pos.y_advance = shaper_font_glyph_v_advance(self.font, glyph)
			x, y := shaper_font_glyph_v_origin(self.font, glyph)
			pos.x_offset = intrinsics.saturating_sub(pos.x_offset, x)
			pos.y_offset = intrinsics.saturating_sub(pos.y_offset, y)
		}
	}

	if .Has_Space_Fallback in self.buffer.scratch_flags {
		fallback_spaces(self.font, self.buffer)
	}
}

// hb_ot_position_plan: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L1029>
@(private = "file")
ot_shape_context_position_plan :: proc(self: ^Ot_Shape_Context) {
	// If the font has no GPOS and direction is forward, then when
	// zeroing mark widths, we shift the mark with it, such that the
	// mark is positioned hanging over the previous glyph.  When
	// direction is backward we don't shift and it will end up
	// hanging over the next glyph after the final reordering.
	//
	// Note: If fallback positioning happens, we don't care about
	// this as it will be overridden.
	adjust_offsets_when_zeroing :=
		self.plan.adjust_mark_positioning_when_zeroing && direction_is_forward(self.buffer.direction)

	// We change glyph origin to what GPOS expects (horizontal), apply GPOS, change it back.

	position_start(self.buffer)

	if self.plan.zero_marks && self.plan.shaper.zero_width_marks == .By_Gdef_Early {
		zero_mark_widths_by_gdef(self.buffer, adjust_offsets_when_zeroing)
	}

	ot_shape_context_position_by_plan(self)

	if self.plan.zero_marks && self.plan.shaper.zero_width_marks == .By_Gdef_Late {
		zero_mark_widths_by_gdef(self.buffer, adjust_offsets_when_zeroing)
	}

	// Finish off.  Has to follow a certain order.
	position_finish_advances(self.buffer)
	zero_width_default_ignorables(self.buffer)
	position_finish_offsets(self.buffer)

	if self.plan.fallback_mark_positioning {
		// Marks that it can't reach keep their place.
		position_marks(self.plan, self.font, self.buffer, adjust_offsets_when_zeroing)
	}
}

// ShapePlan::position <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L271>
@(private = "file")
ot_shape_context_position_by_plan :: proc(self: ^Ot_Shape_Context) {
	plan := self.plan
	layout := shaper_font_layout(self.font)
	buffer := self.buffer
	if plan.apply_gpos {
		gpos_position(plan, self.font, buffer)
	}
	if plan.apply_kerx {
		layout_position(plan, layout, self.font.scale, buffer)
	}
	if plan.apply_kern {
		kern_apply(plan, layout, self.font.scale, buffer)
	} else if plan.apply_fallback_kern {
		fallback_kern(plan, buffer)
	}

	if plan.apply_trak {
		trak_apply(plan, layout, self.font.scale, self.point_size, buffer)
	}
}

// hb_ot_shape_setup_masks: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L757>
@(private = "file")
ot_shape_context_setup_masks :: proc(self: ^Ot_Shape_Context) {
	if !ot_shape_context_setup_masks_fraction(self) {
		buffer_index_failed(self.buffer)
	}

	if func := self.plan.shaper.setup_masks; func != nil {
		func(self.plan, self.font, self.buffer)
	}

	// For large inputs, detect cluster order on the first applicable range.
	cluster_order: Maybe(Cluster_Order) = .Unsorted
	if len(self.features) >= 4 && self.buffer.len >= 64 {
		cluster_order = nil
	}
	for &feature in self.features {
		if feature_is_global(&feature) || ot_map_is_global(&self.plan.ot_map, feature.tag) {
			continue
		}
		mask, shift := ot_map_get_mask(&self.plan.ot_map, feature.tag)
		buffer_set_masks(self.buffer, feature.value << shift, mask, feature.start, feature.end, &cluster_order)
	}
}

// hb_ot_shape_setup_masks_fraction: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L685>
@(private = "file")
ot_shape_context_setup_masks_fraction :: proc(self: ^Ot_Shape_Context) -> (ok: bool) {
	buffer := self.buffer
	if .Has_Fraction_Slash not_in buffer.scratch_flags || !self.plan.has_frac {
		return true
	}

	pre_mask, post_mask: Mask
	if direction_is_forward(buffer.direction) {
		pre_mask = self.plan.numr_mask | self.plan.frac_mask
		post_mask = self.plan.frac_mask | self.plan.dnom_mask
	} else {
		pre_mask = self.plan.frac_mask | self.plan.dnom_mask
		post_mask = self.plan.numr_mask | self.plan.frac_mask
	}

	count := buffer.len
	i := 0
	for i < count {
		if i >= len(buffer.info) {
			return false
		}
		// FRACTION SLASH
		if buffer.info[i].glyph_id != 0x2044 {
			i += 1
			continue
		}

		start := i
		for start > 0 && glyph_info_general_category(&buffer.info[start - 1]) == GENERAL_CATEGORY_DECIMAL_NUMBER {
			start -= 1
		}

		end := i + 1
		for end < count {
			if end >= len(buffer.info) {
				return false
			}
			if glyph_info_general_category(&buffer.info[end]) != GENERAL_CATEGORY_DECIMAL_NUMBER {
				break
			}
			end += 1
		}

		if start == i || end == i + 1 {
			if start == i {
				buffer_unsafe_to_concat(buffer, start, start + 1)
			}

			if end == i + 1 {
				buffer_unsafe_to_concat(buffer, end - 1, end)
			}

			i += 1
			continue
		}

		buffer_unsafe_to_break(buffer, start, end)

		pre := info_range(buffer, start, i) or_return
		for &info in pre {
			info.mask |= pre_mask
		}

		buffer.info[i].mask |= self.plan.frac_mask

		post := info_range(buffer, i + 1, end) or_return
		for &info in post {
			info.mask |= post_mask
		}

		i = end
	}
	return true
}

// hb_set_unicode_props: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L471>
@(private = "file")
ot_shape_context_set_unicode_props :: proc(self: ^Ot_Shape_Context, global_mask: Mask) -> (ok: bool) {
	buffer := self.buffer
	// Implement enough of Unicode Graphemes here that shaping
	// in reverse-direction wouldn't break graphemes.  Namely,
	// we mark all marks and ZWJ and ZWJ,Extended_Pictographic
	// sequences as continuations.  The foreach_grapheme()
	// macro uses this bit.
	//
	// https://www.unicode.org/reports/tr29/#Regex_Definitions

	count := buffer.len
	i := 0
	for i < count {
		if i >= len(buffer.info) {
			return false
		}
		info := &buffer.info[i]
		info.mask = global_mask
		glyph_info_init_unicode_props(info, &buffer.scratch_flags)

		if info.glyph_id < 0x80 {
			i += 1
			continue
		}

		gen_cat := glyph_info_general_category(info)

		if general_category_flag_unsafe(gen_cat) &
			   (general_category_flag(GENERAL_CATEGORY_LOWERCASE_LETTER) |
					   general_category_flag(GENERAL_CATEGORY_UPPERCASE_LETTER) |
					   general_category_flag(GENERAL_CATEGORY_TITLECASE_LETTER) |
					   general_category_flag(GENERAL_CATEGORY_OTHER_LETTER) |
					   general_category_flag(GENERAL_CATEGORY_SPACE_SEPARATOR)) !=
		   0 {
			i += 1
			continue
		}

		// Marks are already set as continuation by the above line.
		// Handle Emoji_Modifier and ZWJ-continuation.
		if gen_cat == GENERAL_CATEGORY_MODIFIER_SYMBOL && info.glyph_id >= 0x1F3FB && info.glyph_id <= 0x1F3FF {
			glyph_info_set_continuation(info, &buffer.scratch_flags)
		} else if i != 0 && info.glyph_id >= 0x1F1E6 && info.glyph_id <= 0x1F1FF {
			prev := &buffer.info[i - 1]
			if prev.glyph_id >= 0x1F1E6 && prev.glyph_id <= 0x1F1FF && !glyph_info_is_continuation(prev) {
				glyph_info_set_continuation(info, &buffer.scratch_flags)
			}
		} else if glyph_info_is_zwj(info) {
			glyph_info_set_continuation(info, &buffer.scratch_flags)
			infos := info_range(buffer, 0, count) or_return
			if i + 1 < len(infos) {
				next := &infos[i + 1]
				if is_Extended_Pictographic(next.glyph_id) {
					next.mask = global_mask
					glyph_info_init_unicode_props(next, &buffer.scratch_flags)
					glyph_info_set_continuation(next, &buffer.scratch_flags)
					i += 1
				}
			}
		} else if (info.glyph_id >= 0xFF9E && info.glyph_id <= 0xFF9F) ||
		   (info.glyph_id >= 0xE0020 && info.glyph_id <= 0xE007F) {
			// Or part of the Other_Grapheme_Extend that is not marks.
			// As of Unicode 15 that is just:
			//
			// 200C          ; Other_Grapheme_Extend # Cf       ZERO WIDTH NON-JOINER
			// FF9E..FF9F    ; Other_Grapheme_Extend # Lm   [2] HALFWIDTH KATAKANA VOICED SOUND MARK..HALFWIDTH KATAKANA SEMI-VOICED SOUND MARK
			// E0020..E007F  ; Other_Grapheme_Extend # Cf  [96] TAG SPACE..CANCEL TAG
			//
			// ZWNJ is special, we don't want to merge it as there's no need, and keeping
			// it separate results in more granular clusters.
			// Tags are used for Emoji sub-region flag sequences:
			// https://github.com/harfbuzz/harfbuzz/issues/1556
			// Katakana ones were requested:
			// https://github.com/harfbuzz/harfbuzz/issues/3844
			glyph_info_set_continuation(info, &buffer.scratch_flags)
		} else if info.glyph_id == 0x2044 {
			// FRACTION SLASH
			buffer.scratch_flags |= {.Has_Fraction_Slash}
		}

		i += 1
	}
	return true
}

// hb_insert_dotted_circle: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L549>
@(private = "file")
ot_shape_context_insert_dotted_circle :: proc(self: ^Ot_Shape_Context) -> (ok: bool) {
	buffer := self.buffer
	should_insert :=
		.Do_Not_Insert_Dotted_Circle not_in buffer.flags &&
		.Beginning_Of_Text in buffer.flags &&
		buffer.context_len[0] == 0 &&
		len(buffer.info) > 0 &&
		glyph_info_is_unicode_mark(&buffer.info[0])

	if should_insert && shaper_font_has_glyph(self.font, 0x25CC) {
		// Rewind the cursor before reading through it: the previous
		// shaping of this buffer may have left it anywhere, and emptying
		// the buffer does not move it.
		buffer_clear_output(buffer)
		cur := buffer_cur(buffer, 0)
		if cur == nil {
			return false
		}
		info := Glyph_Info {
			glyph_id = 0x25CC,
			mask     = cur.mask,
			cluster  = cur.cluster,
		}

		glyph_info_init_unicode_props(&info, &buffer.scratch_flags)
		buffer_output_info(buffer, info)
		buffer_sync(buffer)
	}
	return true
}

// hb_ot_rotate_chars: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L652>
@(private = "file")
ot_shape_context_rotate_chars :: proc(self: ^Ot_Shape_Context) {
	if direction_is_backward(self.target_direction) {
		rtlm_mask := self.plan.rtlm_mask

		for &info in buffer_info_slice(self.buffer) {
			if mirrored, ok := mirroring_for(info.glyph_id); ok && shaper_font_has_glyph(self.font, mirrored) {
				info.glyph_id = mirrored
			} else {
				info.mask |= rtlm_mask
			}
		}
	}

	if direction_is_vertical(self.target_direction) && !self.plan.has_vert {
		for &info in buffer_info_slice(self.buffer) {
			if vertical, ok := u32_vertical(info.glyph_id); ok && shaper_font_has_glyph(self.font, vertical) {
				info.glyph_id = vertical
			}
		}
	}
}

@(private = "file")
form_clusters :: proc(buffer: ^Buffer) {
	if .Has_Continuations not_in buffer.scratch_flags {
		return
	}
	count := buffer.len
	for start, end := 0, 0; start < count; start = end {
		end = buffer_next_grapheme(buffer, start)
		buffer_merge_grapheme_clusters(buffer, start, end)
	}
}

@(private)
ensure_native_direction :: proc(buffer: ^Buffer) {
	dir := buffer.direction
	// Like HarfBuzz, use LTR when no script was detected; only explicitly
	// directionless scripts should suppress native-direction conversion.
	hor := Direction.Left_To_Right
	if script, ok := buffer.script.?; ok {
		hor = direction_from_script(script) or_else .Invalid
	}

	// Numeric runs in natively-RTL scripts are actually native-LTR, so we reset
	// the horiz_dir if the run contains at least one decimal-number char, and no
	// letter chars (ideally we should be checking for chars with strong
	// directionality but hb-unicode currently lacks bidi categories).
	//
	// This allows digit sequences in Arabic etc to be shaped in "native"
	// direction, so that features like ligatures will work as intended.
	//
	// https://github.com/harfbuzz/harfbuzz/issues/501
	//
	// Similar thing about Regional_Indicators; They are bidi=L, but Script=Common.
	// If they are present in a run of natively-RTL text, they get assigned a script
	// with natively RTL direction, which would result in wrong shaping if we
	// assign such native RTL direction to them then. Detect that as well.
	//
	// https://github.com/harfbuzz/harfbuzz/issues/3314

	if hor == .Right_To_Left && dir == .Left_To_Right {
		found_number := false
		found_letter := false
		found_ri := false
		for &info in buffer_glyph_infos(buffer) {
			gc := glyph_info_general_category(&info)
			if gc == GENERAL_CATEGORY_DECIMAL_NUMBER {
				found_number = true
			} else if general_category_is_letter(gc) {
				found_letter = true
				break
			} else if info.glyph_id >= 0x1F1E6 && info.glyph_id <= 0x1F1FF {
				found_ri = true
			}
		}
		if (found_number || found_ri) && !found_letter {
			hor = .Left_To_Right
		}
	}

	// TODO vertical:
	// The only BTT vertical script is Ogham, but it's not clear to me whether OpenType
	// Ogham fonts are supposed to be implemented BTT or not.  Need to research that
	// first.
	if (direction_is_horizontal(dir) && dir != hor && hor != .Invalid) ||
	   (direction_is_vertical(dir) && dir != .Top_To_Bottom) {
		reverse_graphemes(buffer)
		buffer.direction = direction_reverse(buffer.direction)
	}
}

@(private = "file")
map_glyphs_fast :: proc(buffer: ^Buffer) {
	// Normalization process sets up normalizer_glyph_index(), we just copy it.
	for &info in buffer_info_slice(buffer) {
		info.glyph_id = glyph_info_normalizer_glyph_index(&info)
	}

	out_infos := buffer_out_info(buffer)
	if buffer.len > len(out_infos) {
		return
	}
	for &info in out_infos[:buffer.len] {
		info.glyph_id = glyph_info_normalizer_glyph_index(&info)
	}
}

@(private = "file")
synthesize_glyph_classes :: proc(buffer: ^Buffer) {
	for &info in buffer_info_slice(buffer) {
		// Never mark default-ignorables as marks.
		// They won't get in the way of lookups anyway,
		// but having them as mark will cause them to be skipped
		// over if the lookup-flag says so, but at least for the
		// Mongolian variation selectors, looks like Uniscribe
		// marks them as non-mark.  Some Mongolian fonts without
		// GDEF rely on this.  Another notable character that
		// this applies to is COMBINING GRAPHEME JOINER.
		is_mark :=
			glyph_info_general_category(&info) == GENERAL_CATEGORY_NON_SPACING_MARK &&
			!glyph_info_is_default_ignorable(&info)
		class: Glyph_Props_Flags = {.Mark} if is_mark else {.Base_Glyph}
		glyph_info_set_glyph_props(&info, transmute(u16)class)
	}
}

@(private = "file")
zero_width_default_ignorables :: proc(buffer: ^Buffer) {
	if .Has_Default_Ignorables not_in buffer.scratch_flags ||
	   .Preserve_Default_Ignorables in buffer.flags ||
	   .Remove_Default_Ignorables in buffer.flags {
		return
	}
	horizontal := direction_is_horizontal(buffer.direction)
	infos, positions := buffer_infos_and_positions(buffer)
	for &info, i in infos[:min(len(infos), len(positions))] {
		if !glyph_info_is_default_ignorable(&info) {
			continue
		}
		pos := &positions[i]
		pos.x_advance = 0
		pos.y_advance = 0
		if horizontal {
			pos.x_offset = 0
		} else {
			pos.y_offset = 0
		}
	}
}

// hb_ot_deal_with_variation_selectors: <https://github.com/harfbuzz/harfbuzz/blob/14.5.1/src/hb-ot-shape.cc#L795>
@(private)
deal_with_variation_selectors :: proc(buffer: ^Buffer) {
	if .Has_Variation_Selector_Fallback not_in buffer.scratch_flags {
		return
	}

	// Note: In harfbuzz, this is part of the condition above (with OR), so it needs to stay
	// in sync.
	not_found, ok := buffer.not_found_variation_selector.?
	if !ok {
		return
	}

	infos, positions := buffer_infos_and_positions(buffer)
	for &info, i in infos[:min(len(infos), len(positions))] {
		if !glyph_info_is_variation_selector(&info) {
			continue
		}
		info.glyph_id = not_found
		pos := &positions[i]
		pos.x_advance = 0
		pos.y_advance = 0
		pos.x_offset = 0
		pos.y_offset = 0
		glyph_info_set_variation_selector(&info, false)
	}
}

@(private = "file")
zero_mark_widths_by_gdef :: proc(buffer: ^Buffer, adjust_offsets: bool) {
	infos, positions := buffer_infos_and_positions(buffer)
	for &info, i in infos[:min(len(infos), len(positions))] {
		if !glyph_info_is_mark(&info) {
			continue
		}
		pos := &positions[i]
		if adjust_offsets {
			pos.x_offset = intrinsics.saturating_sub(pos.x_offset, pos.x_advance)
			pos.y_offset = intrinsics.saturating_sub(pos.y_offset, pos.y_advance)
		}

		pos.x_advance = 0
		pos.y_advance = 0
	}
}

@(private = "file")
hide_default_ignorables :: proc(buffer: ^Buffer, font: ^Shaper_Font) {
	if .Has_Default_Ignorables not_in buffer.scratch_flags || .Preserve_Default_Ignorables in buffer.flags {
		return
	}
	if .Remove_Default_Ignorables not_in buffer.flags {
		invisible, ok := buffer.invisible.?
		if !ok {
			invisible, ok = shaper_font_nominal_glyph(font, u32(' '))
		}
		if ok {
			for &info in buffer_info_slice(buffer) {
				if glyph_info_is_default_ignorable(&info) {
					info.glyph_id = u32(invisible)
				}
			}
			return
		}
	}

	buffer_delete_glyphs_inplace(buffer, glyph_info_is_default_ignorable)
}

@(private = "file")
propagate_flags :: proc(buffer: ^Buffer) {
	// Propagate cluster-level glyph flags to be the same on all cluster glyphs.
	// Simplifies using them.

	produced := GLYPH_FLAGS_ALL
	if .Produce_Unsafe_To_Concat not_in buffer.flags {
		produced -= {.Unsafe_To_Concat}
	}
	and_mask := transmute(Mask)produced

	if .Produce_Safe_To_Insert_Tatweel not_in buffer.flags {
		count := buffer.len
		for start, end := 0, 0; start < count; start = end {
			end = buffer_next_cluster(buffer, start)
			if end - start == 1 {
				if start < len(buffer.info) {
					buffer.info[start].mask &= and_mask
				}
			} else if infos, ok := info_range(buffer, start, end); ok {
				mask: Mask
				for info in infos {
					mask |= info.mask
				}
				mask &= and_mask
				for &info in infos {
					info.mask = mask
				}
			}
		}
		return
	}

	/* If we are producing SAFE_TO_INSERT_TATWEEL, then do two things:
	 *
	 * - If the places that the Arabic shaper marked as SAFE_TO_INSERT_TATWEEL,
	 *   are UNSAFE_TO_BREAK, then clear the SAFE_TO_INSERT_TATWEEL,
	 * - Any place that is SAFE_TO_INSERT_TATWEEL, is also now UNSAFE_TO_BREAK.
	 *
	 * We couldn't make this interaction earlier. It has to be done here.
	 */
	count := buffer.len
	for start, end := 0, 0; start < count; start = end {
		end = buffer_next_cluster(buffer, start)
		if infos, ok := info_range(buffer, start, end); ok {
			mask: Mask
			for info in infos {
				mask |= info.mask
			}

			flags := transmute(Glyph_Flags)mask & GLYPH_FLAGS_ALL

			if .Unsafe_To_Break in flags {
				flags -= {.Safe_To_Insert_Tatweel}
			}

			if .Safe_To_Insert_Tatweel in flags {
				flags |= {.Unsafe_To_Break, .Unsafe_To_Concat}
			}

			mask = transmute(Mask)flags & and_mask

			for &info in infos {
				info.mask = mask
			}
		}
	}
}

// The buffer's glyphs from `start` to `end`. Borrowed: valid until the buffer
// next changes.
@(private = "file")
info_range :: proc(buffer: ^Buffer, start: int, end: int) -> (infos: []Glyph_Info, ok: bool) {
	if start > end || end > len(buffer.info) {
		return nil, false
	}
	return buffer.info[start:end], true
}
