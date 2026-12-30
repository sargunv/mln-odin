package mln_third_party_harfrust

// The Universal Shaping Engine: the shaper of the scripts with no shaper of
// their own whose syllables need reordering, and of those that join as Arabic
// does. A trailing `ok` result is false when an index fell outside the buffer.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

@(private, rodata)
universal_shaper := Ot_Shaper {
	collect_features         = collect_features,
	create_data              = create_data,
	preprocess_text          = preprocess_text,
	normalization_preference = .Composed_Diacritics_No_Short_Circuit,
	compose                  = compose,
	setup_masks              = setup_masks,
	zero_width_marks         = .By_Gdef_Early,
}

@(private = "file")
create_data :: proc(plan: ^Shape_Plan) -> support.Erased {
	return support.erased_make(universal_shape_plan_make(plan), universal_shape_plan_destroy, plan.allocator)
}

@(private)
GLYPH_INFO_USE_CATEGORY_VAR :: GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR

@(private)
glyph_info_use_category :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return glyph_info_ot_shaper_var_u8_category(self)
}

@(private)
glyph_info_set_use_category :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	glyph_info_set_ot_shaper_var_u8_category(self, value)
}

@(private = "file")
glyph_info_is_halant_use :: proc(self: ^Glyph_Info) -> bool {
	switch glyph_info_use_category(self) {
	case USE_CATEGORY_H, USE_CATEGORY_HVM, USE_CATEGORY_IS:
		return !glyph_info_ligated(self)
	}
	return false
}

@(private)
Use_Category :: u8

// The categories by which the USE syllable machine reads a syllable. The numbers
// that are left out belong to categories of the specification that the shaper
// has no use for, as it tells their glyphs apart by position.
@(private)
USE_CATEGORY_O :: u8(0) // OTHER

@(private)
USE_CATEGORY_B :: u8(1) // BASE

@(private)
USE_CATEGORY_N :: u8(4) // BASE_NUM
@(private)
USE_CATEGORY_GB :: u8(5) // BASE_OTHER
@(private)
USE_CATEGORY_CGJ :: u8(6)

@(private)
USE_CATEGORY_SUB :: u8(11) // CONS_SUB
@(private)
USE_CATEGORY_H :: u8(12) // HALANT

@(private)
USE_CATEGORY_HN :: u8(13) // HALANT_NUM
@(private)
USE_CATEGORY_ZWNJ :: u8(14) // Zero width non-joiner

@(private)
USE_CATEGORY_WJ :: u8(16) // Word joiner

@(private)
USE_CATEGORY_RSV :: u8(17) // Reserved characters
@(private)
USE_CATEGORY_R :: u8(18) // REPHA
@(private)
USE_CATEGORY_S :: u8(19) // SYM

@(private)
USE_CATEGORY_CS :: u8(43) // CONS_WITH_STACKER

// https://github.com/harfbuzz/harfbuzz/issues/1102
@(private)
USE_CATEGORY_IS :: u8(44) // HALANT_OR_VOWEL_MODIFIER

@(private)
USE_CATEGORY_SK :: u8(48) // SAKOT

@(private)
USE_CATEGORY_F_ABV :: u8(24) // CONS_FINAL_ABOVE
@(private)
USE_CATEGORY_F_BLW :: u8(25) // CONS_FINAL_BELOW
@(private)
USE_CATEGORY_F_PST :: u8(26) // CONS_FINAL_POST
@(private)
USE_CATEGORY_M_ABV :: u8(27) // CONS_MED_ABOVE
@(private)
USE_CATEGORY_M_BLW :: u8(28) // CONS_MED_BELOW
@(private)
USE_CATEGORY_M_PST :: u8(29) // CONS_MED_POST
@(private)
USE_CATEGORY_M_PRE :: u8(30) // CONS_MED_PRE
@(private)
USE_CATEGORY_CM_ABV :: u8(31) // CONS_MOD_ABOVE
@(private)
USE_CATEGORY_CM_BLW :: u8(32) // CONS_MOD_BELOW
@(private)
USE_CATEGORY_V_ABV :: u8(33) // VOWEL_ABOVE / VOWEL_ABOVE_BELOW / VOWEL_ABOVE_BELOW_POST / VOWEL_ABOVE_POST
@(private)
USE_CATEGORY_V_BLW :: u8(34) // VOWEL_BELOW / VOWEL_BELOW_POST
@(private)
USE_CATEGORY_V_PST :: u8(35) // VOWEL_POST UIPC = Right
@(private)
USE_CATEGORY_V_PRE :: u8(22) // VOWEL_PRE / VOWEL_PRE_ABOVE / VOWEL_PRE_ABOVE_POST / VOWEL_PRE_POST
@(private)
USE_CATEGORY_VM_ABV :: u8(37) // VOWEL_MOD_ABOVE
@(private)
USE_CATEGORY_VM_BLW :: u8(38) // VOWEL_MOD_BELOW
@(private)
USE_CATEGORY_VM_PST :: u8(39) // VOWEL_MOD_POST
@(private)
USE_CATEGORY_VM_PRE :: u8(23) // VOWEL_MOD_PRE
@(private)
USE_CATEGORY_SM_ABV :: u8(41) // SYM_MOD_ABOVE
@(private)
USE_CATEGORY_SM_BLW :: u8(42) // SYM_MOD_BELOW
@(private)
USE_CATEGORY_FM_ABV :: u8(45) // CONS_FINAL_MOD UIPC = Top
@(private)
USE_CATEGORY_FM_BLW :: u8(46) // CONS_FINAL_MOD UIPC = Bottom
@(private)
USE_CATEGORY_FM_PST :: u8(47) // CONS_FINAL_MOD UIPC = Not_Applicable
@(private)
USE_CATEGORY_G :: u8(49) // HIEROGLYPH
@(private)
USE_CATEGORY_J :: u8(50) // HIEROGLYPH_JOINER
@(private)
USE_CATEGORY_SB :: u8(51) // HIEROGLYPH_SEGMENT_BEGIN
@(private)
USE_CATEGORY_SE :: u8(52) // HIEROGLYPH_SEGMENT_END
@(private)
USE_CATEGORY_HVM :: u8(53) // HIEROGLYPH_SEGMENT_END
@(private)
USE_CATEGORY_HM :: u8(54) // HIEROGLYPH_MOD
@(private)
USE_CATEGORY_HR :: u8(55) // HIEROGLYPH_MIRROR
@(private)
USE_CATEGORY_RK :: u8(56) // REORDERING_KILLER
@(private)
USE_CATEGORY_SP :: u8(57) // SPACE (independent cluster)

// These features are applied all at once, before reordering,
// constrained to the syllable.
@(private = "file", rodata)
basic_features := [7]font_types.Tag {
	{'r', 'k', 'r', 'f'},
	{'a', 'b', 'v', 'f'},
	{'b', 'l', 'w', 'f'},
	{'h', 'a', 'l', 'f'},
	{'p', 's', 't', 'f'},
	{'v', 'a', 't', 'u'},
	{'c', 'j', 'c', 't'},
}

@(private = "file", rodata)
topographical_features := [Joining_Form]font_types.Tag {
	.Isolated = {'i', 's', 'o', 'l'},
	.Initial  = {'i', 'n', 'i', 't'},
	.Medial   = {'m', 'e', 'd', 'i'},
	.Terminal = {'f', 'i', 'n', 'a'},
}

@(private = "file")
Joining_Form :: enum u8 {
	Isolated,
	Initial,
	Medial,
	Terminal,
}

// These features are applied all at once, after reordering and clearing syllables.
@(private = "file", rodata)
other_features := [5]font_types.Tag {
	{'a', 'b', 'v', 's'},
	{'b', 'l', 'w', 's'},
	{'h', 'a', 'l', 'n'},
	{'p', 'r', 'e', 's'},
	{'p', 's', 't', 's'},
}

// The shaper's plan data. Free it with `universal_shape_plan_destroy`. Crosses
// threads: shaping only reads it.
@(private)
Universal_Shape_Plan :: struct {
	rphf_mask:   Mask,
	arabic_plan: Maybe(Arabic_Shape_Plan), // Owned.
}

@(private)
universal_shape_plan_make :: proc(plan: ^Shape_Plan) -> Universal_Shape_Plan {
	universal_plan := Universal_Shape_Plan {
		rphf_mask = ot_map_get_1_mask(&plan.ot_map, {'r', 'p', 'h', 'f'}),
	}
	if script, ok := plan.script.?; ok && has_arabic_joining(script) {
		universal_plan.arabic_plan = data_create_arabic(plan)
	}
	return universal_plan
}

@(private)
universal_shape_plan_destroy :: proc(self: ^Universal_Shape_Plan) {
	if arabic_plan, ok := &self.arabic_plan.?; ok {
		arabic_shape_plan_destroy(arabic_plan)
	}
	self^ = {}
}

@(private = "file")
collect_features :: proc(planner: ^Shape_Planner) {
	// Do this before any lookups have been applied.
	ot_map_builder_add_gsub_pause(&planner.ot_map, use_setup_syllables)

	// Default glyph pre-processing group
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'l', 'o', 'c', 'l'}, {.Per_Syllable}, 1)
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'c', 'c', 'm', 'p'}, {.Per_Syllable}, 1)
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'n', 'u', 'k', 't'}, {.Per_Syllable}, 1)
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'a', 'k', 'h', 'n'}, {.Manual_ZWJ, .Per_Syllable}, 1)

	// Reordering group
	ot_map_builder_add_gsub_pause(&planner.ot_map, clear_substitution_flags)
	ot_map_builder_add_feature(&planner.ot_map, font_types.Tag{'r', 'p', 'h', 'f'}, {.Manual_ZWJ, .Per_Syllable}, 1)
	ot_map_builder_add_gsub_pause(&planner.ot_map, record_rphf)
	ot_map_builder_add_gsub_pause(&planner.ot_map, clear_substitution_flags)
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'p', 'r', 'e', 'f'}, {.Manual_ZWJ, .Per_Syllable}, 1)
	ot_map_builder_add_gsub_pause(&planner.ot_map, record_pref)

	// Orthographic unit shaping group
	for feature in basic_features {
		ot_map_builder_enable_feature(&planner.ot_map, feature, {.Manual_ZWJ, .Per_Syllable}, 1)
	}

	ot_map_builder_add_gsub_pause(&planner.ot_map, reorder_use)
	ot_map_builder_add_gsub_pause(&planner.ot_map, syllabic_clear_var) // Don't need syllables anymore.

	// Topographical features
	for feature in topographical_features {
		ot_map_builder_add_feature(&planner.ot_map, feature, {}, 1)
	}
	ot_map_builder_add_gsub_pause(&planner.ot_map, nil)

	// Standard typographic presentation
	for feature in other_features {
		ot_map_builder_enable_feature(&planner.ot_map, feature, {.Manual_ZWJ}, 1)
	}
}

@(private)
use_setup_syllables :: proc(plan: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	buffer_allocate_var(buffer, GLYPH_INFO_SYLLABLE_VAR)

	find_syllables(buffer)

	syllables_unsafe_to_break(buffer)

	if !setup_rphf_mask(plan, buffer) {
		buffer_index_failed(buffer)
	}
	if !setup_topographical_masks(plan, buffer) {
		buffer_index_failed(buffer)
	}

	return false, true
}

@(private = "file")
setup_rphf_mask :: proc(plan: ^Shape_Plan, buffer: ^Buffer) -> (ok: bool) {
	universal_plan := shape_plan_data(plan, Universal_Shape_Plan) or_return // the shaper made the data

	mask := universal_plan.rphf_mask
	if mask == 0 {
		return true
	}

	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		if start >= len(buffer.info) {
			return false
		}
		limit := 1 if glyph_info_use_category(&buffer.info[start]) == USE_CATEGORY_R else min(3, end - start)

		for &info in buffer_info_range(buffer, start, start + limit) or_return {
			info.mask |= mask
		}
	}

	return true
}

@(private = "file")
setup_topographical_masks :: proc(plan: ^Shape_Plan, buffer: ^Buffer) -> (ok: bool) {
	universal_plan := shape_plan_data(plan, Universal_Shape_Plan) or_return // the shaper made the data
	if universal_plan.arabic_plan != nil {
		return true
	}

	masks: [Joining_Form]Mask
	all_masks: Mask
	for feature, form in topographical_features {
		mask := ot_map_get_1_mask(&plan.ot_map, feature)
		if mask != plan.ot_map.global_mask {
			masks[form] = mask
			all_masks |= mask
		}
	}

	if all_masks == 0 {
		return true
	}

	other_masks := ~all_masks

	last_start := 0
	last_form: Maybe(Joining_Form)
	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		if start >= len(buffer.info) {
			return false
		}
		syllable := glyph_info_syllable(&buffer.info[start]) & 0x0F
		// Generic bases can take marks, but don't join neighbouring words.
		base := start
		if first := glyph_info_use_category(&buffer.info[base]); first == USE_CATEGORY_R || first == USE_CATEGORY_CS {
			base += 1
		}
		if base < end {
			if base >= len(buffer.info) {
				return false
			}
			if glyph_info_use_category(&buffer.info[base]) == USE_CATEGORY_GB {
				syllable = u8(Use_Machine_Syllable_Type.Non_Cluster)
			}
		}
		if syllable == u8(Use_Machine_Syllable_Type.Hieroglyph_Cluster) ||
		   syllable == u8(Use_Machine_Syllable_Type.Non_Cluster) ||
		   syllable == u8(Use_Machine_Syllable_Type.Symbol_Cluster) {
			if last_form != nil {
				buffer_unsafe_to_concat(buffer, last_start, end)
			}
			last_form = nil
		} else {
			join := last_form == .Terminal || last_form == .Isolated
			buffer_unsafe_to_concat(buffer, last_start, end)

			if join {
				buffer_unsafe_to_break(buffer, last_start, end)
				// Fixup previous syllable's form.
				form: Joining_Form = .Medial if last_form == .Terminal else .Initial

				for &info in buffer_info_range(buffer, last_start, start) or_return {
					info.mask = (info.mask & other_masks) | masks[form]
				}
			}

			// Form for this syllable.
			form: Joining_Form = .Terminal if join else .Isolated
			last_form = form
			for &info in buffer_info_range(buffer, start, end) or_return {
				info.mask = (info.mask & other_masks) | masks[form]
			}
		}

		// ZWNJ can be retained inside the preceding syllable.
		for &info in buffer_info_range(buffer, start, end) or_return {
			if glyph_info_use_category(&info) == USE_CATEGORY_ZWNJ {
				last_form = nil
				break
			}
		}
		last_start = start
	}
	return true
}

@(private)
record_rphf :: proc(plan: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	universal_plan := shape_plan_data(plan, Universal_Shape_Plan) or_return // the shaper made the data

	mask := universal_plan.rphf_mask
	if mask == 0 {
		return false, true
	}

	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		// Mark a substituted repha as USE_R.
		infos, _ := buffer_info_range(buffer, start, end)
		for &info in infos {
			if info.mask & mask == 0 {
				break
			}

			if glyph_info_substituted(&info) {
				glyph_info_set_use_category(&info, USE_CATEGORY_R)
				break
			}
		}
	}

	return false, true
}

@(private)
reorder_use :: proc(_: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	inserted := insert_dotted_circles(
		font,
		buffer,
		u8(Use_Machine_Syllable_Type.Broken_Cluster),
		USE_CATEGORY_B,
		USE_CATEGORY_R,
		nil,
		nil,
	) or_return

	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		if !reorder_syllable_use(start, end, buffer) {
			buffer_index_failed(buffer)
		}
	}

	buffer_deallocate_var(buffer, GLYPH_INFO_USE_CATEGORY_VAR)

	return inserted, true
}

@(private = "file")
use_category_flag :: proc "contextless" (c_: Use_Category) -> u32 {
	return rb_flag(u32(c_))
}

// The categories that follow the base, one bit each.
@(private = "file")
POST_BASE_FLAGS ::
	u64(1) << USE_CATEGORY_F_ABV |
	u64(1) << USE_CATEGORY_F_BLW |
	u64(1) << USE_CATEGORY_F_PST |
	u64(1) << USE_CATEGORY_FM_ABV |
	u64(1) << USE_CATEGORY_FM_BLW |
	u64(1) << USE_CATEGORY_FM_PST |
	u64(1) << USE_CATEGORY_M_ABV |
	u64(1) << USE_CATEGORY_M_BLW |
	u64(1) << USE_CATEGORY_M_PST |
	u64(1) << USE_CATEGORY_M_PRE |
	u64(1) << USE_CATEGORY_V_ABV |
	u64(1) << USE_CATEGORY_V_BLW |
	u64(1) << USE_CATEGORY_V_PST |
	u64(1) << USE_CATEGORY_V_PRE |
	u64(1) << USE_CATEGORY_VM_ABV |
	u64(1) << USE_CATEGORY_VM_BLW |
	u64(1) << USE_CATEGORY_VM_PST |
	u64(1) << USE_CATEGORY_VM_PRE

@(private)
reorder_syllable_use :: proc(start: int, end: int, buffer: ^Buffer) -> (ok: bool) {
	if start >= len(buffer.info) {
		return false
	}
	// Only a few syllable types need reordering.
	#partial switch Use_Machine_Syllable_Type(glyph_info_syllable(&buffer.info[start]) & 0x0F) {
	case .Virama_Terminated_Cluster, .Sakot_Terminated_Cluster, .Standard_Cluster, .Symbol_Cluster, .Broken_Cluster:
	case:
		return true
	}

	// Move things forward.
	if glyph_info_use_category(&buffer.info[start]) == USE_CATEGORY_R && end - start > 1 {
		// Got a repha.  Reorder it towards the end, but before the first post-base glyph.
		for i in start + 1 ..< end {
			if i >= len(buffer.info) {
				return false
			}
			info := &buffer.info[i]
			is_post_base_glyph :=
				(rb_flag64_unsafe(u32(glyph_info_use_category(info))) & POST_BASE_FLAGS) != 0 ||
				glyph_info_is_halant_use(info)

			if is_post_base_glyph || i == end - 1 {
				// If we hit a post-base glyph, move before it; otherwise move to the
				// end. Shift things in between backward.

				last := i - 1 if is_post_base_glyph else i

				buffer_merge_clusters(buffer, start, last + 1)
				slice.rotate_left(buffer_info_range(buffer, start, last + 1) or_return, 1)

				break
			}
		}
	}

	// Move things back.
	j := start
	for i in start ..< end {
		if i >= len(buffer.info) {
			return false
		}
		info := &buffer.info[i]
		flag := rb_flag_unsafe(u32(glyph_info_use_category(info)))
		if glyph_info_is_halant_use(info) {
			// If we hit a halant, move after it; otherwise move to the beginning, and
			// shift things in between forward.
			j = i + 1
		} else if flag & (use_category_flag(USE_CATEGORY_V_PRE) | use_category_flag(USE_CATEGORY_VM_PRE)) != 0 &&
		   glyph_info_lig_comp(info) == 0 &&
		   j < i {
			// Only move the first component of a MultipleSubst.
			buffer_merge_clusters(buffer, j, i + 1)
			slice.rotate_right(buffer_info_range(buffer, j, i + 1) or_return, 1)
		}
	}
	return true
}

@(private)
record_pref :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		// Mark a substituted pref as VPre, as they behave the same way.
		infos, _ := buffer_info_range(buffer, start, end)
		for &info in infos {
			if glyph_info_substituted(&info) {
				glyph_info_set_use_category(&info, USE_CATEGORY_V_PRE)
				break
			}
		}
	}

	return false, true
}

@(private = "file")
has_arabic_joining :: proc(script: Script) -> bool {
	// List of scripts that have data in arabic-table.
	switch script {
	case SCRIPT_ADLAM,
	     SCRIPT_ARABIC,
	     SCRIPT_CHORASMIAN,
	     SCRIPT_HANIFI_ROHINGYA,
	     SCRIPT_MANDAIC,
	     SCRIPT_MANICHAEAN,
	     SCRIPT_MONGOLIAN,
	     SCRIPT_NKO,
	     SCRIPT_OLD_UYGHUR,
	     SCRIPT_PHAGS_PA,
	     SCRIPT_PSALTER_PAHLAVI,
	     SCRIPT_SOGDIAN,
	     SCRIPT_SYRIAC:
		return true
	}
	return false
}

@(private = "file")
preprocess_text :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (ok: bool) {
	preprocess_text_vowel_constraints(buffer)
	return true
}

@(private = "file")
compose :: proc(_: ^Normalize_Context, a: Codepoint, b: Codepoint) -> (ab: Codepoint, ok: bool) {
	// Avoid recomposing split matras.
	if general_category_is_mark(general_category_for(a)) {
		return 0, false
	}
	return compose_impl(a, b)
}

@(private = "file")
setup_masks :: proc(plan: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) {
	universal_plan, ok := shape_plan_data(plan, Universal_Shape_Plan)
	assert(ok) // the shaper made the data

	// Do this before allocating use_category().
	if arabic_plan, joins := &universal_plan.arabic_plan.?; joins {
		setup_masks_inner(arabic_plan, plan.script, buffer)
	}

	buffer_allocate_var(buffer, GLYPH_INFO_USE_CATEGORY_VAR)

	// We cannot setup masks here. We save information about characters
	// and setup masks later on in a pause-callback.
	for &info in buffer_info_slice(buffer) {
		glyph_info_set_use_category(&info, use_get_category(int(info.glyph_id)))
	}
}
