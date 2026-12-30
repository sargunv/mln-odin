package mln_third_party_harfrust

// Building a shaping plan. The planner's type is planner.odin's.

import "core:slice"
import font_types "mln:third_party/font_types"

// Chooses the shaper and prepares the feature maps. `language` is borrowed for
// the call; nil for none. Returns memory from `allocator`; free it with
// `shape_planner_destroy`.
@(private)
shape_planner_make :: proc(
	layout: Layout_Data,
	direction: Direction,
	script: Maybe(Script),
	language: ^Language,
	allocator := context.allocator,
) -> Shape_Planner {
	ot_map := ot_map_builder_make(layout, script, language, allocator)
	aat_map := aat_map_builder_make(language, allocator)

	shaper := &default_shaper
	if script, ok := script.?; ok {
		shaper = categorize(script, direction, ot_map.chosen_script[.Gsub])
	}

	script_zero_marks := shaper.zero_width_marks != .None
	script_fallback_position := shaper.fallback_position

	// https://github.com/harfbuzz/harfbuzz/issues/2124
	_, has_gsub := ot_data_gsub(layout.ot)
	apply_morx :=
		(layout.aat.tables.morx != nil || layout.aat.tables.mort != nil) &&
		(direction_is_horizontal(direction) || !has_gsub)

	// https://github.com/harfbuzz/harfbuzz/issues/1528
	if apply_morx && shaper != &default_shaper {
		shaper = &dumber_shaper
	}

	planner_language: Maybe(Language)
	if language != nil {
		planner_language = language_clone(language^, allocator)
	}

	return {
		allocator = allocator,
		layout = layout,
		direction = direction,
		script = script,
		language = planner_language,
		ot_map = ot_map,
		aat_map = aat_map,
		apply_morx = apply_morx,
		script_zero_marks = script_zero_marks,
		script_fallback_position = script_fallback_position,
		shaper = shaper,
	}
}

// An element of the feature tables.
@(private = "file")
Common_Features_Entry :: struct {
	tag:   font_types.Tag,
	flags: Map_Feature_Flags,
}

@(private = "file", rodata)
common_features := [?]Common_Features_Entry {
	{{'a', 'b', 'v', 'm'}, {.Global}},
	{{'b', 'l', 'w', 'm'}, {.Global}},
	{{'c', 'c', 'm', 'p'}, {.Global}},
	{{'l', 'o', 'c', 'l'}, {.Global}},
	{{'m', 'a', 'r', 'k'}, F_GLOBAL_MANUAL_JOINERS},
	{{'m', 'k', 'm', 'k'}, F_GLOBAL_MANUAL_JOINERS},
	{{'r', 'l', 'i', 'g'}, {.Global}},
}

@(private = "file", rodata)
horizontal_features := [?]Common_Features_Entry {
	{{'c', 'a', 'l', 't'}, {.Global}},
	{{'c', 'l', 'i', 'g'}, {.Global}},
	{{'c', 'u', 'r', 's'}, {.Global}},
	{{'d', 'i', 's', 't'}, {.Global}},
	{{'k', 'e', 'r', 'n'}, {.Global, .Has_Fallback}},
	{{'l', 'i', 'g', 'a'}, {.Global}},
	{{'r', 'c', 'l', 't'}, {.Global}},
}

// Adds the features every plan has, the shaper's and the user's, in the order
// that decides their stages.
@(private)
shape_planner_collect_features :: proc(self: ^Shape_Planner, user_features: []Feature) {
	self.ot_map.is_simple = true

	ot_map_builder_enable_feature(&self.ot_map, {'r', 'v', 'r', 'n'}, {}, 1)
	ot_map_builder_add_gsub_pause(&self.ot_map, nil)

	#partial switch self.direction {
	case .Left_To_Right:
		ot_map_builder_enable_feature(&self.ot_map, {'l', 't', 'r', 'a'}, {}, 1)
		ot_map_builder_enable_feature(&self.ot_map, {'l', 't', 'r', 'm'}, {}, 1)
	case .Right_To_Left:
		ot_map_builder_enable_feature(&self.ot_map, {'r', 't', 'l', 'a'}, {}, 1)
		ot_map_builder_add_feature(&self.ot_map, {'r', 't', 'l', 'm'}, {}, 1)
	}

	// Automatic fractions.
	ot_map_builder_add_feature(&self.ot_map, {'f', 'r', 'a', 'c'}, {}, 1)
	ot_map_builder_add_feature(&self.ot_map, {'n', 'u', 'm', 'r'}, {}, 1)
	ot_map_builder_add_feature(&self.ot_map, {'d', 'n', 'o', 'm'}, {}, 1)

	// Random!
	ot_map_builder_enable_feature(&self.ot_map, {'r', 'a', 'n', 'd'}, {.Random}, OT_MAP_MAX_VALUE)

	// Tracking.  We enable dummy feature here just to allow disabling
	// AAT 'trak' table using features.
	// https://github.com/harfbuzz/harfbuzz/issues/1303
	ot_map_builder_enable_feature(&self.ot_map, {'t', 'r', 'a', 'k'}, {.Has_Fallback}, 1)

	ot_map_builder_enable_feature(&self.ot_map, {'H', 'a', 'r', 'f'}, {}, 1) // Considered required.
	ot_map_builder_enable_feature(&self.ot_map, {'H', 'A', 'R', 'F'}, {}, 1) // Considered discretionary.

	if func := self.shaper.collect_features; func != nil {
		self.ot_map.is_simple = false
		func(self)
	}

	ot_map_builder_enable_feature(&self.ot_map, {'B', 'u', 'z', 'z'}, {}, 1) // Considered required.
	ot_map_builder_enable_feature(&self.ot_map, {'B', 'U', 'Z', 'Z'}, {}, 1) // Considered discretionary.

	for entry in common_features {
		ot_map_builder_add_feature(&self.ot_map, entry.tag, entry.flags, 1)
	}

	if direction_is_horizontal(self.direction) {
		for entry in horizontal_features {
			ot_map_builder_add_feature(&self.ot_map, entry.tag, entry.flags, 1)
		}
	} else {
		// Keep a fallback mask when vertical kerning is requested.
		ot_map_builder_add_feature(&self.ot_map, {'v', 'k', 'r', 'n'}, {.Global, .Has_Fallback}, 0)

		// We only apply `vert` feature. See:
		// https://github.com/harfbuzz/harfbuzz/commit/d71c0df2d17f4590d5611239577a6cb532c26528
		// https://lists.freedesktop.org/archives/harfbuzz/2013-August/003490.html

		// We really want to find a 'vert' feature if there's any in the font, no
		// matter which script/langsys it is listed (or not) under.
		// See various bugs referenced from:
		// https://github.com/harfbuzz/harfbuzz/issues/63
		ot_map_builder_enable_feature(&self.ot_map, {'v', 'e', 'r', 't'}, {.Global_Search}, 1)
	}

	if len(user_features) > 0 {
		self.ot_map.is_simple = false
	}

	for &feature in user_features {
		flags: Map_Feature_Flags = {.Global} if feature_is_global(&feature) else {}
		ot_map_builder_add_feature(&self.ot_map, feature.tag, flags, feature.value)
	}

	if func := self.shaper.override_features; func != nil {
		func(self)
	}
}

// Compiles the plan, whose memory comes from the planner's allocator; free it
// with `shape_plan_destroy`. The planner is spent: destroy it afterwards.
@(private)
shape_planner_compile :: proc(self: ^Shape_Planner, features: []Feature) -> Shape_Plan {
	ot_map := ot_map_builder_compile(&self.ot_map, self.allocator)
	aat_map := aat_map_default(self.allocator)
	if self.apply_morx {
		aat_map_builder_compile(&self.aat_map, self.layout.aat, &aat_map)
	}

	frac_mask := ot_map_get_1_mask(&ot_map, {'f', 'r', 'a', 'c'})
	numr_mask := ot_map_get_1_mask(&ot_map, {'n', 'u', 'm', 'r'})
	dnom_mask := ot_map_get_1_mask(&ot_map, {'d', 'n', 'o', 'm'})
	has_frac := frac_mask != 0 || (numr_mask != 0 && dnom_mask != 0)

	rtlm_mask := ot_map_get_1_mask(&ot_map, {'r', 't', 'l', 'm'})
	has_vert := ot_map_get_1_mask(&ot_map, {'v', 'e', 'r', 't'}) != 0

	horizontal := direction_is_horizontal(self.direction)
	kern_tag := font_types.Tag{'k', 'e', 'r', 'n'} if horizontal else font_types.Tag{'v', 'k', 'r', 'n'}
	kern_mask, _ := ot_map_get_mask(&ot_map, kern_tag)
	requested_kerning := kern_mask != 0

	_, has_gpos_kern := ot_map_get_feature_index(&ot_map, .Gpos, kern_tag)
	disable_gpos := self.shaper.gpos_tag != nil && self.shaper.gpos_tag != ot_map.chosen_script[.Gpos]

	// Decide who provides glyph classes. GDEF or Unicode.
	fallback_glyph_classes := !ot_data_has_glyph_classes(self.layout.ot)

	// Decide who does substitutions. GSUB, morx, or fallback.
	apply_morx := self.apply_morx

	apply_kerx := false
	apply_kern := false

	// Decide who does positioning. GPOS, kerx, kern, or fallback.
	has_kerx := self.layout.aat.tables.kerx != nil
	_, has_gsub := ot_data_gsub(self.layout.ot)
	has_gsub &&= !apply_morx
	_, has_gpos := ot_data_gpos(self.layout.ot)
	has_gpos &&= !disable_gpos
	apply_gpos := has_gpos

	// Prefer GPOS over kerx if GSUB is present;
	// https://github.com/harfbuzz/harfbuzz/issues/3008
	if has_kerx && !(has_gsub && has_gpos) {
		apply_kerx = true
		apply_gpos = false
	}

	needs_kerning := !has_gpos_kern || !apply_gpos
	if needs_kerning && has_kerx {
		apply_kerx = true
	}
	if needs_kerning && !apply_kerx && has_kerning(self.layout.aat) {
		apply_kern = self.script_fallback_position
	}

	apply_fallback_kern := !(apply_gpos || apply_kerx || apply_kern)
	zero_marks :=
		self.script_zero_marks && (!apply_kerx || apply_gpos) && (!apply_kern || !has_machine_kerning(self.layout.aat))

	has_gpos_mark := apply_gpos && ot_map_get_1_mask(&ot_map, {'m', 'a', 'r', 'k'}) != 0

	adjust_mark_positioning_when_zeroing :=
		!apply_gpos && !apply_kerx && (!apply_kern || !has_cross_kerning(self.layout.aat))

	fallback_mark_positioning := adjust_mark_positioning_when_zeroing && self.script_fallback_position

	// If we're using morx shaping, we cancel mark position adjustment because
	// Apple Color Emoji assumes this will NOT be done when forming emoji sequences;
	// https://github.com/harfbuzz/harfbuzz/issues/2967.
	if apply_morx {
		adjust_mark_positioning_when_zeroing = false
	}

	// According to Ned, trak is applied by default for "modern fonts", as detected by presence of STAT table.
	// https://github.com/googlefonts/fontations/issues/1492
	apply_trak := self.layout.apply_trak

	plan := Shape_Plan {
		allocator                            = self.allocator,
		direction                            = self.direction,
		script                               = self.script,
		language                             = self.language,
		shaper                               = self.shaper,
		ot_map                               = ot_map,
		aat_map                              = aat_map,
		frac_mask                            = frac_mask,
		numr_mask                            = numr_mask,
		dnom_mask                            = dnom_mask,
		rtlm_mask                            = rtlm_mask,
		kern_mask                            = kern_mask,
		requested_kerning                    = requested_kerning,
		has_frac                             = has_frac,
		has_vert                             = has_vert,
		has_gpos_mark                        = has_gpos_mark,
		zero_marks                           = zero_marks,
		fallback_glyph_classes               = fallback_glyph_classes,
		fallback_mark_positioning            = fallback_mark_positioning,
		adjust_mark_positioning_when_zeroing = adjust_mark_positioning_when_zeroing,
		apply_gpos                           = apply_gpos,
		apply_kern                           = apply_kern,
		apply_fallback_kern                  = apply_fallback_kern,
		apply_kerx                           = apply_kerx,
		apply_morx                           = apply_morx,
		apply_trak                           = apply_trak,
		user_features                        = slice.clone_to_dynamic(features, self.allocator),
	}
	self.language = nil // moved into the plan

	if func := self.shaper.create_data; func != nil {
		plan.data = func(&plan)
	}

	return plan
}
