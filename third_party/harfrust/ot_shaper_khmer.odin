package mln_third_party_harfrust

// The Khmer shaper. A trailing `ok` result is false when an index fell outside
// the buffer.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

@(private, rodata)
khmer_shaper := Ot_Shaper {
	collect_features         = collect_features,
	override_features        = override_features,
	create_data              = create_data,
	normalization_preference = .Composed_Diacritics_No_Short_Circuit,
	decompose                = decompose,
	compose                  = compose,
	setup_masks              = setup_masks,
	zero_width_marks         = .None,
}

@(private = "file")
create_data :: proc(plan: ^Shape_Plan) -> support.Erased {
	return support.erased_make(khmer_shape_plan_make(plan), nil, plan.allocator)
}

@(private)
GLYPH_INFO_KHMER_CATEGORY_VAR :: GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR

@(private)
glyph_info_khmer_category :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return glyph_info_ot_shaper_var_u8_category(self)
}

@(private)
glyph_info_set_khmer_category :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	glyph_info_set_ot_shaper_var_u8_category(self, value)
}

@(private = "file")
Khmer_Features_Entry :: struct {
	tag:   font_types.Tag,
	flags: Map_Feature_Flags,
}

@(private = "file", rodata)
khmer_features := [9]Khmer_Features_Entry {
	// Basic features.
	// These features are applied all at once, before reordering, constrained
	// to the syllable.
	{{'p', 'r', 'e', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'b', 'l', 'w', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'a', 'b', 'v', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'p', 's', 't', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'c', 'f', 'a', 'r'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	// Other features.
	// These features are applied all at once after clearing syllables.
	{{'p', 'r', 'e', 's'}, F_GLOBAL_MANUAL_JOINERS},
	{{'a', 'b', 'v', 's'}, F_GLOBAL_MANUAL_JOINERS},
	{{'b', 'l', 'w', 's'}, F_GLOBAL_MANUAL_JOINERS},
	{{'p', 's', 't', 's'}, F_GLOBAL_MANUAL_JOINERS},
}

// Must be in the same order as the khmer_features array.
@(private = "file")
KHMER_FEATURE_PREF :: 0
@(private = "file")
KHMER_FEATURE_BLWF :: 1
@(private = "file")
KHMER_FEATURE_ABVF :: 2
@(private = "file")
KHMER_FEATURE_PSTF :: 3
@(private = "file")
KHMER_FEATURE_CFAR :: 4

@(private = "file")
glyph_info_set_khmer_properties :: proc(self: ^Glyph_Info) {
	category, _ := get_categories(self.glyph_id)

	glyph_info_set_khmer_category(self, category)
}

// The shaper's plan data.
@(private)
Khmer_Shape_Plan :: struct {
	mask_array: [len(khmer_features)]Mask,
}

@(private = "file")
khmer_shape_plan_make :: proc(plan: ^Shape_Plan) -> Khmer_Shape_Plan {
	khmer_plan: Khmer_Shape_Plan
	for feature, i in khmer_features {
		khmer_plan.mask_array[i] = 0 if .Global in feature.flags else ot_map_get_1_mask(&plan.ot_map, feature.tag)
	}

	return khmer_plan
}

@(private = "file")
collect_features :: proc(planner: ^Shape_Planner) {
	// Do this before any lookups have been applied.
	ot_map_builder_add_gsub_pause(&planner.ot_map, khmer_setup_syllables)
	ot_map_builder_add_gsub_pause(&planner.ot_map, reorder_khmer)

	// Testing suggests that Uniscribe does NOT pause between basic
	// features.  Test with KhmerUI.ttf and the following three
	// sequences:
	//
	//   U+1789,U+17BC
	//   U+1789,U+17D2,U+1789
	//   U+1789,U+17D2,U+1789,U+17BC
	//
	// https://github.com/harfbuzz/harfbuzz/issues/974
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'l', 'o', 'c', 'l'}, {.Per_Syllable}, 1)
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'c', 'c', 'm', 'p'}, {.Per_Syllable}, 1)

	for feature in khmer_features[:5] {
		ot_map_builder_add_feature(&planner.ot_map, feature.tag, feature.flags, 1)
	}

	/* https://github.com/harfbuzz/harfbuzz/issues/3531 */
	ot_map_builder_add_gsub_pause(&planner.ot_map, syllabic_clear_var) // Don't need syllables anymore.

	for feature in khmer_features[5:] {
		ot_map_builder_add_feature(&planner.ot_map, feature.tag, feature.flags, 1)
	}
}

@(private)
khmer_setup_syllables :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	buffer_allocate_var(buffer, GLYPH_INFO_SYLLABLE_VAR)

	find_syllables_khmer(buffer)

	syllables_unsafe_to_break(buffer)

	return false, true
}

@(private)
reorder_khmer :: proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	inserted := insert_dotted_circles(
		font,
		buffer,
		u8(Khmer_Machine_Syllable_Type.Broken_Cluster),
		INDIC_CATEGORY_OT_DOTTEDCIRCLE,
		INDIC_CATEGORY_OT_REPHA,
		nil,
		nil,
	) or_return

	khmer_plan := shape_plan_data(plan, Khmer_Shape_Plan) or_return // the shaper made the data

	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		if !reorder_syllable_khmer(khmer_plan, start, end, buffer) {
			buffer_index_failed(buffer)
		}
	}

	buffer_deallocate_var(buffer, GLYPH_INFO_KHMER_CATEGORY_VAR)

	return inserted, true
}

@(private = "file")
reorder_syllable_khmer :: proc(khmer_plan: ^Khmer_Shape_Plan, start: int, end: int, buffer: ^Buffer) -> (ok: bool) {
	if start >= len(buffer.info) {
		return false
	}
	switch Khmer_Machine_Syllable_Type(glyph_info_syllable(&buffer.info[start]) & 0x0F) {
	case .Consonant_Syllable, .Broken_Cluster:
		return reorder_consonant_syllable(khmer_plan, start, end, buffer)
	case .Non_Khmer_Cluster:
		return true
	}
	return false // the machine writes no other
}

// Rules from:
// https://docs.microsoft.com/en-us/typography/script-development/devanagari
@(private = "file")
reorder_consonant_syllable :: proc(plan: ^Khmer_Shape_Plan, start: int, end: int, buffer: ^Buffer) -> (ok: bool) {
	// Setup masks.
	{
		// Post-base
		mask :=
			plan.mask_array[KHMER_FEATURE_BLWF] |
			plan.mask_array[KHMER_FEATURE_ABVF] |
			plan.mask_array[KHMER_FEATURE_PSTF]
		for &info in buffer_info_range(buffer, start + 1, end) or_return {
			info.mask |= mask
		}
	}

	num_coengs := 0
	for i in start + 1 ..< end {
		// When a COENG + (Cons | IndV) combination are found (and subscript count
		// is less than two) the character combination is handled according to the
		// subscript type of the character following the COENG.
		//
		// ...
		//
		// Subscript Type 2 - The COENG + RO characters are reordered to immediately
		// before the base glyph. Then the COENG + RO characters are assigned to have
		// the 'pref' OpenType feature applied to them.
		if i >= len(buffer.info) {
			return false
		}
		cat := glyph_info_indic_category(&buffer.info[i])
		if cat == INDIC_CATEGORY_OT_H && num_coengs < 2 && i + 1 < end {
			num_coengs += 1

			if i + 1 >= len(buffer.info) {
				return false
			}
			if glyph_info_indic_category(&buffer.info[i + 1]) == INDIC_CATEGORY_OT_RA {
				for &info in buffer_info_range(buffer, i, i + 2) or_return {
					info.mask |= plan.mask_array[KHMER_FEATURE_PREF]
				}

				// Move the Coeng,Ro sequence to the start.
				buffer_merge_clusters(buffer, start, i + 2)
				slice.rotate_right(buffer_info_range(buffer, start, i + 2) or_return, 2)

				// Mark the subsequent stuff with 'cfar'.  Used in Khmer.
				// Read the feature spec.
				// This allows distinguishing the following cases with MS Khmer fonts:
				// U+1784,U+17D2,U+179A,U+17D2,U+1782
				// U+1784,U+17D2,U+1782,U+17D2,U+179A
				if plan.mask_array[KHMER_FEATURE_CFAR] != 0 {
					for &info in buffer_info_range(buffer, i + 2, end) or_return {
						info.mask |= plan.mask_array[KHMER_FEATURE_CFAR]
					}
				}

				num_coengs = 2 // Done.
			}
		} else if cat == INDIC_CATEGORY_OT_V_PRE {
			// Reorder left matra piece.

			// Move to the start.
			buffer_merge_clusters(buffer, start, i + 1)
			slice.rotate_right(buffer_info_range(buffer, start, i + 1) or_return, 1)
		}
	}
	return true
}

@(private = "file")
override_features :: proc(planner: ^Shape_Planner) {
	// Khmer spec has 'clig' as part of required shaping features:
	// "Apply feature 'clig' to form ligatures that are desired for
	// typographical correctness.", hence in overrides...
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'c', 'l', 'i', 'g'}, {}, 1)

	ot_map_builder_disable_feature(&planner.ot_map, font_types.Tag{'l', 'i', 'g', 'a'})
}

@(private = "file")
decompose :: proc(_: ^Normalize_Context, ab: Codepoint) -> (a: Codepoint, b: Codepoint, ok: bool) {
	// Decompose split matras that don't have Unicode decompositions.
	switch ab {
	case 0x17BE, 0x17BF, 0x17C0, 0x17C4, 0x17C5:
		return 0x17C1, ab, true
	}
	return decompose_impl(ab)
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
setup_masks :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) {
	buffer_allocate_var(buffer, GLYPH_INFO_KHMER_CATEGORY_VAR)

	// We cannot setup masks here.  We save information about characters
	// and setup masks later on in a pause-callback.
	for &info in buffer_info_slice(buffer) {
		glyph_info_set_khmer_properties(&info)
	}
}
