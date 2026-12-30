package mln_third_party_harfrust

// The shaper of the main Indic scripts. A trailing `ok` result is false when an
// index fell outside the buffer.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

@(private, rodata)
indic_shaper := Ot_Shaper {
	collect_features         = collect_features,
	override_features        = override_features,
	create_data              = create_data,
	preprocess_text          = preprocess_text,
	normalization_preference = .Composed_Diacritics_No_Short_Circuit,
	decompose                = indic_decompose,
	compose                  = indic_compose,
	setup_masks              = setup_masks,
	zero_width_marks         = .None,
}

@(private = "file")
create_data :: proc(plan: ^Shape_Plan) -> support.Erased {
	return support.erased_make(indic_shape_plan_make(plan), nil, plan.allocator)
}

@(private)
GLYPH_INFO_INDIC_CATEGORY_VAR :: GLYPH_INFO_OT_SHAPER_VAR_U8_CATEGORY_VAR

@(private)
glyph_info_indic_category :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return glyph_info_ot_shaper_var_u8_category(self)
}

@(private)
glyph_info_set_indic_category :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	glyph_info_set_ot_shaper_var_u8_category(self, value)
}

@(private)
GLYPH_INFO_INDIC_POSITION_VAR :: GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR

@(private)
glyph_info_indic_position :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return glyph_info_ot_shaper_var_u8_auxiliary(self)
}

@(private)
glyph_info_set_indic_position :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	glyph_info_set_ot_shaper_var_u8_auxiliary(self, value)
}

@(private = "file")
glyph_info_is_one_of :: proc(self: ^Glyph_Info, flags: u32) -> bool {
	// If it ligated, all bets are off.
	if glyph_info_ligated(self) {
		return false
	}

	return rb_flag_unsafe(u32(glyph_info_indic_category(self))) & flags != 0
}

@(private = "file")
glyph_info_is_joiner :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_is_one_of(self, JOINER_FLAGS)
}

@(private)
glyph_info_is_consonant :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_is_one_of(self, CONSONANT_FLAGS_INDIC)
}

@(private = "file")
glyph_info_is_halant :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_is_one_of(self, rb_flag(u32(INDIC_CATEGORY_OT_H)))
}

@(private = "file")
glyph_info_set_indic_properties :: proc(self: ^Glyph_Info) {
	category, position := get_categories(self.glyph_id)

	glyph_info_set_indic_category(self, category)
	glyph_info_set_indic_position(self, position)
}

@(private = "file")
glyph_info_is_matra :: proc(self: ^Glyph_Info) -> bool {
	category := glyph_info_indic_category(self)
	return category == INDIC_CATEGORY_OT_M || category == INDIC_CATEGORY_OT_M_PST
}

@(private)
Indic_Category :: u8

// The categories of the Indic, Khmer and Myanmar shapers. The three syllable
// machines are generated from the same values: update them together.
@(private)
INDIC_CATEGORY_OT_X :: u8(0)
@(private)
INDIC_CATEGORY_OT_C :: u8(1)
@(private)
INDIC_CATEGORY_OT_V :: u8(2)
@(private)
INDIC_CATEGORY_OT_N :: u8(3)
@(private)
INDIC_CATEGORY_OT_H :: u8(4)
@(private)
INDIC_CATEGORY_OT_ZWNJ :: u8(5)
@(private)
INDIC_CATEGORY_OT_ZWJ :: u8(6)
@(private)
INDIC_CATEGORY_OT_M :: u8(7)
@(private)
INDIC_CATEGORY_OT_SM :: u8(8)
@(private)
INDIC_CATEGORY_OT_A :: u8(9)
@(private)
INDIC_CATEGORY_OT_VD :: INDIC_CATEGORY_OT_A
@(private)
INDIC_CATEGORY_OT_PLACEHOLDER :: u8(10)
@(private)
INDIC_CATEGORY_OT_GB :: INDIC_CATEGORY_OT_PLACEHOLDER
@(private)
INDIC_CATEGORY_OT_DOTTEDCIRCLE :: u8(11)
@(private)
INDIC_CATEGORY_OT_RS :: u8(12) // Register Shifter, used in Khmer OT spec.
@(private)
INDIC_CATEGORY_OT_M_PST :: u8(13)
@(private)
INDIC_CATEGORY_OT_REPHA :: u8(14) // Atomically-encoded logical or visual repha.
@(private)
INDIC_CATEGORY_OT_RA :: u8(15)
@(private)
INDIC_CATEGORY_OT_CM :: u8(16) // Consonant-Medial.
@(private)
INDIC_CATEGORY_OT_SYMBOL :: u8(17) // Avagraha, etc that take marks (SM,A,VD).
@(private)
INDIC_CATEGORY_OT_CS :: u8(18)

// Khmer & Myanmar shapers.
@(private)
INDIC_CATEGORY_OT_V_ABV :: u8(20)
@(private)
INDIC_CATEGORY_OT_V_BLW :: u8(21)
@(private)
INDIC_CATEGORY_OT_V_PRE :: u8(22)
@(private)
INDIC_CATEGORY_OT_V_PST :: u8(23)

// Khmer.
@(private)
INDIC_CATEGORY_OT_ROBATIC :: u8(25)
@(private)
INDIC_CATEGORY_OT_XGROUP :: u8(26)
@(private)
INDIC_CATEGORY_OT_YGROUP :: u8(27)

// Myanmar
@(private)
INDIC_CATEGORY_OT_AS :: u8(32) // Asat
@(private)
INDIC_CATEGORY_OT_MH :: u8(35) // Medial
@(private)
INDIC_CATEGORY_OT_MR :: u8(36) // Medial
@(private)
INDIC_CATEGORY_OT_MW :: u8(37) // Medial
@(private)
INDIC_CATEGORY_OT_MY :: u8(38) // Medial
@(private)
INDIC_CATEGORY_OT_PT :: u8(39) // Pwo and other tones
@(private)
INDIC_CATEGORY_OT_VS :: u8(40) // Variation selectors
@(private)
INDIC_CATEGORY_OT_ML :: u8(41) // Consonant medials

@(private)
INDIC_CATEGORY_OT_SM_PST :: u8(57) // Syllable Medial Post-base

// The Myanmar machine's category of independent vowels. Keep it in sync with
// the value in the machine.
@(private)
INDIC_CATEGORY_IV :: u8(2)

// Where a glyph goes in its syllable, in the order of the reordered syllable.
@(private)
INDIC_POSITION_POS_START :: u8(0)

@(private)
INDIC_POSITION_POS_RA_TO_BECOME_REPH :: u8(1)
@(private)
INDIC_POSITION_POS_PRE_M :: u8(2)
@(private)
INDIC_POSITION_POS_PRE_C :: u8(3)

@(private)
INDIC_POSITION_POS_BASE_C :: u8(4)
@(private)
INDIC_POSITION_POS_AFTER_MAIN :: u8(5)

@(private)
INDIC_POSITION_POS_ABOVE_C :: u8(6)

@(private)
INDIC_POSITION_POS_BEFORE_SUB :: u8(7)
@(private)
INDIC_POSITION_POS_BELOW_C :: u8(8)
@(private)
INDIC_POSITION_POS_AFTER_SUB :: u8(9)

@(private)
INDIC_POSITION_POS_BEFORE_POST :: u8(10)
@(private)
INDIC_POSITION_POS_POST_C :: u8(11)
@(private)
INDIC_POSITION_POS_AFTER_POST :: u8(12)

@(private)
INDIC_POSITION_POS_SMVD :: u8(13)

@(private)
INDIC_POSITION_POS_END :: u8(14)

@(private = "file")
Indic_Features_Entry :: struct {
	tag:   font_types.Tag,
	flags: Map_Feature_Flags,
}

@(private = "file", rodata)
indic_features := [17]Indic_Features_Entry {
	// Basic features.
	// These features are applied in order, one at a time, after initial_reordering,
	// constrained to the syllable.
	{{'n', 'u', 'k', 't'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	{{'a', 'k', 'h', 'n'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	{{'r', 'p', 'h', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'r', 'k', 'r', 'f'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	{{'p', 'r', 'e', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'b', 'l', 'w', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'a', 'b', 'v', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'h', 'a', 'l', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'p', 's', 't', 'f'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'v', 'a', 't', 'u'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	{{'c', 'j', 'c', 't'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	// Other features.
	// These features are applied all at once, after final_reordering, constrained
	// to the syllable.
	// Default Bengali font in Windows for example has intermixed
	// lookups for init,pres,abvs,blws features.
	{{'i', 'n', 'i', 't'}, F_MANUAL_JOINERS | {.Per_Syllable}},
	{{'p', 'r', 'e', 's'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	{{'a', 'b', 'v', 's'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	{{'b', 'l', 'w', 's'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	{{'p', 's', 't', 's'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
	{{'h', 'a', 'l', 'n'}, F_GLOBAL_MANUAL_JOINERS | {.Per_Syllable}},
}

// Must be in the same order as the indic_features array.
@(private = "file")
INDIC_FEATURE_NUKT :: 0
@(private = "file")
INDIC_FEATURE_AKHN :: 1
@(private = "file")
INDIC_FEATURE_RPHF :: 2
@(private = "file")
INDIC_FEATURE_RKRF :: 3
@(private = "file")
INDIC_FEATURE_PREF :: 4
@(private = "file")
INDIC_FEATURE_BLWF :: 5
@(private = "file")
INDIC_FEATURE_ABVF :: 6
@(private = "file")
INDIC_FEATURE_HALF :: 7
@(private = "file")
INDIC_FEATURE_PSTF :: 8
@(private = "file")
INDIC_FEATURE_VATU :: 9
@(private = "file")
INDIC_FEATURE_CJCT :: 10
@(private = "file")
INDIC_FEATURE_INIT :: 11
@(private = "file")
INDIC_FEATURE_PRES :: 12
@(private = "file")
INDIC_FEATURE_ABVS :: 13
@(private = "file")
INDIC_FEATURE_BLWS :: 14
@(private = "file")
INDIC_FEATURE_PSTS :: 15
@(private = "file")
INDIC_FEATURE_HALN :: 16

@(private)
indic_category_flag :: proc "contextless" (c_: Indic_Category) -> u32 {
	return rb_flag(u32(c_))
}

// Note:
//
// We treat Vowels and placeholders as if they were consonants.  This is safe because Vowels
// cannot happen in a consonant syllable.  The plus side however is, we can call the
// consonant syllable logic from the vowel syllable function and get it all right!
@(private = "file")
CONSONANT_FLAGS_INDIC ::
	u32(1) << INDIC_CATEGORY_OT_C |
	u32(1) << INDIC_CATEGORY_OT_CS |
	u32(1) << INDIC_CATEGORY_OT_RA |
	u32(1) << INDIC_CATEGORY_OT_CM |
	u32(1) << INDIC_CATEGORY_OT_V |
	u32(1) << INDIC_CATEGORY_OT_PLACEHOLDER |
	u32(1) << INDIC_CATEGORY_OT_DOTTEDCIRCLE

@(private = "file")
JOINER_FLAGS :: u32(1) << INDIC_CATEGORY_OT_ZWJ | u32(1) << INDIC_CATEGORY_OT_ZWNJ

@(private)
Reph_Position :: enum u8 {
	After_Main  = INDIC_POSITION_POS_AFTER_MAIN,
	Before_Sub  = INDIC_POSITION_POS_BEFORE_SUB,
	After_Sub   = INDIC_POSITION_POS_AFTER_SUB,
	Before_Post = INDIC_POSITION_POS_BEFORE_POST,
	After_Post  = INDIC_POSITION_POS_AFTER_POST,
}

@(private)
Reph_Mode :: enum u8 {
	// Reph formed out of initial Ra,H sequence.
	Implicit,
	// Reph formed out of initial Ra,H,ZWJ sequence.
	Explicit,
	// Encoded Repha character, needs reordering.
	Log_Repha,
}

@(private)
Blwf_Mode :: enum u8 {
	// Below-forms feature applied to pre-base and post-base.
	Pre_And_Post,
	// Below-forms feature applied to post-base only.
	Post_Only,
}

// How the shaper treats a script.
@(private)
Indic_Config :: struct {
	script:       Maybe(Script),
	has_old_spec: bool,
	virama:       u32,
	reph_pos:     Reph_Position,
	reph_mode:    Reph_Mode,
	blwf_mode:    Blwf_Mode,
}

@(private, rodata)
indic_configs := [11]Indic_Config {
	{nil, false, 0, .Before_Post, .Implicit, .Pre_And_Post},
	{SCRIPT_DEVANAGARI, true, 0x094D, .Before_Post, .Implicit, .Pre_And_Post},
	{SCRIPT_BENGALI, true, 0x09CD, .After_Sub, .Implicit, .Pre_And_Post},
	{SCRIPT_GURMUKHI, true, 0x0A4D, .Before_Sub, .Implicit, .Pre_And_Post},
	{SCRIPT_GUJARATI, true, 0x0ACD, .Before_Post, .Implicit, .Pre_And_Post},
	{SCRIPT_ORIYA, true, 0x0B4D, .After_Main, .Implicit, .Pre_And_Post},
	{SCRIPT_TAMIL, true, 0x0BCD, .After_Post, .Implicit, .Pre_And_Post},
	{SCRIPT_TELUGU, true, 0x0C4D, .After_Post, .Explicit, .Post_Only},
	{SCRIPT_KANNADA, true, 0x0CCD, .After_Post, .Implicit, .Post_Only},
	{SCRIPT_MALAYALAM, true, 0x0D4D, .After_Main, .Log_Repha, .Pre_And_Post},
	{SCRIPT_SINHALA, false, 0x0DCA, .After_Post, .Explicit, .Pre_And_Post},
}

@(private)
Indic_Would_Substitute_Feature :: struct {
	lookups:      support.Range(int),
	zero_context: bool,
}

@(private = "file")
indic_would_substitute_feature_make :: proc(
	map_: ^Ot_Map,
	feature_tag: font_types.Tag,
	zero_context: bool,
) -> Indic_Would_Substitute_Feature {
	feature := Indic_Would_Substitute_Feature {
		zero_context = zero_context,
	}
	if stage, ok := ot_map_get_feature_stage(map_, .Gsub, feature_tag); ok {
		feature.lookups = ot_map_stage_lookup_range(map_, .Gsub, stage)
	}
	return feature
}

// Draws on `max_ops`, the buffer's remaining operations. Nothing would
// substitute once they are spent.
@(private = "file")
indic_would_substitute_feature_would_substitute :: proc(
	self: ^Indic_Would_Substitute_Feature,
	map_: ^Ot_Map,
	ot: ^Ot_Data,
	glyphs: []font_types.Glyph_Id,
	max_ops: ^i32,
) -> bool {
	for index in self.lookups.start ..< self.lookups.end {
		lookup_map := ot_map_lookup(map_, .Gsub, index)
		ctx := Would_Apply_Context {
			glyphs       = glyphs,
			zero_context = self.zero_context,
			max_ops      = max_ops,
		}
		lookup := ot_data_lookup(ot, .Gsub, lookup_map.index)
		if lookup == nil {
			continue
		}
		if applies, _ := cached_lookup_would_apply(lookup, &ctx); applies {
			return true
		}
	}

	return false
}

// The shaper's plan data.
@(private)
Indic_Shape_Plan :: struct {
	config:      Indic_Config,
	is_old_spec: bool,
	rphf:        Indic_Would_Substitute_Feature,
	pref:        Indic_Would_Substitute_Feature,
	blwf:        Indic_Would_Substitute_Feature,
	pstf:        Indic_Would_Substitute_Feature,
	vatu:        Indic_Would_Substitute_Feature,
	mask_array:  [len(indic_features)]Mask,
}

@(private)
indic_shape_plan_make :: proc(plan: ^Shape_Plan) -> Indic_Shape_Plan {
	script := plan.script
	config := indic_configs[0]
	for script_config in indic_configs[1:] {
		if script_config.script == script {
			config = script_config
			break
		}
	}

	chosen_script, ok := plan.ot_map.chosen_script[.Gsub].?
	is_old_spec := config.has_old_spec && (!ok || chosen_script[3] != '2')

	// Use zero-context would_substitute() matching for new-spec of the main
	// Indic scripts, and scripts with one spec only, but not for old-specs.
	// The new-spec for all dual-spec scripts says zero-context matching happens.
	//
	// However, testing with Malayalam shows that old and new spec both allow
	// context.  Testing with Bengali new-spec however shows that it doesn't.
	// So, the heuristic here is the way it is.  It should *only* be changed,
	// as we discover more cases of what Windows does.  DON'T TOUCH OTHERWISE.
	zero_context := !is_old_spec && script != SCRIPT_MALAYALAM

	mask_array: [len(indic_features)]Mask
	for feature, i in indic_features {
		mask_array[i] = 0 if .Global in feature.flags else ot_map_get_1_mask(&plan.ot_map, feature.tag)
	}

	return Indic_Shape_Plan {
		config = config,
		is_old_spec = is_old_spec,
		rphf = indic_would_substitute_feature_make(&plan.ot_map, {'r', 'p', 'h', 'f'}, zero_context),
		pref = indic_would_substitute_feature_make(&plan.ot_map, {'p', 'r', 'e', 'f'}, zero_context),
		blwf = indic_would_substitute_feature_make(&plan.ot_map, {'b', 'l', 'w', 'f'}, zero_context),
		pstf = indic_would_substitute_feature_make(&plan.ot_map, {'p', 's', 't', 'f'}, zero_context),
		vatu = indic_would_substitute_feature_make(&plan.ot_map, {'v', 'a', 't', 'u'}, zero_context),
		mask_array = mask_array,
	}
}

@(private = "file")
collect_features :: proc(planner: ^Shape_Planner) {
	// Do this before any lookups have been applied.
	ot_map_builder_add_gsub_pause(&planner.ot_map, setup_syllables)

	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'l', 'o', 'c', 'l'}, {.Per_Syllable}, 1)
	// The Indic specs do not require ccmp, but we apply it here since if
	// there is a use of it, it's typically at the beginning.
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'c', 'c', 'm', 'p'}, {.Per_Syllable}, 1)

	ot_map_builder_add_gsub_pause(&planner.ot_map, initial_reordering)

	for feature in indic_features[:11] {
		ot_map_builder_add_feature(&planner.ot_map, feature.tag, feature.flags, 1)
		ot_map_builder_add_gsub_pause(&planner.ot_map, nil)
	}

	ot_map_builder_add_gsub_pause(&planner.ot_map, final_reordering)

	for feature in indic_features[11:] {
		ot_map_builder_add_feature(&planner.ot_map, feature.tag, feature.flags, 1)
	}
}

@(private = "file")
override_features :: proc(planner: ^Shape_Planner) {
	ot_map_builder_disable_feature(&planner.ot_map, font_types.Tag{'l', 'i', 'g', 'a'})
	ot_map_builder_add_gsub_pause(&planner.ot_map, syllabic_clear_var) // Don't need syllables anymore.
}

@(private = "file")
preprocess_text :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (ok: bool) {
	preprocess_text_vowel_constraints(buffer)
	return true
}

@(private)
indic_decompose :: proc(_: ^Normalize_Context, ab: Codepoint) -> (a: Codepoint, b: Codepoint, ok: bool) {
	// Don't decompose these.
	switch ab {
	case 0x0931, // DEVANAGARI LETTER RRA
	     // https://github.com/harfbuzz/harfbuzz/issues/779
	     0x09DC, // BENGALI LETTER RRA
	     0x09DD, // BENGALI LETTER RHA
	     0x0B94:
		// TAMIL LETTER AU
		return 0, 0, false
	}

	return decompose_impl(ab)
}

@(private)
indic_compose :: proc(_: ^Normalize_Context, a: Codepoint, b: Codepoint) -> (ab: Codepoint, ok: bool) {
	// Avoid recomposing split matras.
	if general_category_is_mark(general_category_for(a)) {
		return 0, false
	}

	// Composition-exclusion exceptions that we want to recompose.
	if a == 0x09AF && b == 0x09BC {
		return 0x09DF, true
	}

	return compose_impl(a, b)
}

@(private = "file")
setup_masks :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) {
	buffer_allocate_var(buffer, GLYPH_INFO_INDIC_CATEGORY_VAR)
	buffer_allocate_var(buffer, GLYPH_INFO_INDIC_POSITION_VAR)

	// We cannot setup masks here.  We save information about characters
	// and setup masks later on in a pause-callback.
	for &info in buffer_info_slice(buffer) {
		glyph_info_set_indic_properties(&info)
	}
}

@(private = "file")
setup_syllables :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	buffer_allocate_var(buffer, GLYPH_INFO_SYLLABLE_VAR)

	find_syllables_indic(buffer)

	syllables_unsafe_to_break(buffer)

	return false, true
}

@(private)
initial_reordering :: proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	indic_plan := shape_plan_data(plan, Indic_Shape_Plan) or_return // the shaper made the data

	update_consonant_positions(plan, indic_plan, font, buffer)
	inserted := insert_dotted_circles(
		font,
		buffer,
		u8(Indic_Machine_Syllable_Type.Broken_Cluster),
		INDIC_CATEGORY_OT_DOTTEDCIRCLE,
		INDIC_CATEGORY_OT_REPHA,
		INDIC_POSITION_POS_END,
		Ra_Halant_Categories{INDIC_CATEGORY_OT_RA, INDIC_CATEGORY_OT_H},
	) or_return

	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		// locl, ccmp, or inserted dotted-circles may have pushed a piece over
		// the limit again; final reordering needs to see the same pieces.
		record_syllable_cut(buffer, start, end)
		if !initial_reordering_syllable(plan, indic_plan, font, start, end, buffer) {
			buffer_index_failed(buffer)
		}
	}

	return inserted, true
}

@(private = "file")
update_consonant_positions :: proc(
	plan: ^Shape_Plan,
	indic_plan: ^Indic_Shape_Plan,
	font: ^Shaper_Font,
	buffer: ^Buffer,
) {
	if indic_plan.config.virama == 0 {
		return
	}
	virama, ok := shaper_font_nominal_glyph(font, indic_plan.config.virama)
	if !ok {
		return
	}

	ot := shaper_font_layout(font).ot
	for &info in buffer_info_slice(buffer) {
		if glyph_info_indic_position(&info) == INDIC_POSITION_POS_BASE_C {
			consonant := glyph_info_as_glyph(&info)
			glyph_info_set_indic_position(
				&info,
				consonant_position_from_ot(plan, indic_plan, ot, consonant, virama, &buffer.max_ops),
			)
		}
	}
	check_max_ops(buffer)
}

// Fails the buffer once `would_substitute` calls have spent its operations.
@(private = "file")
check_max_ops :: proc(buffer: ^Buffer) {
	if buffer.max_ops < 0 {
		buffer.successful = false
	}
}

@(private)
consonant_position_from_ot :: proc(
	plan: ^Shape_Plan,
	indic_plan: ^Indic_Shape_Plan,
	ot: ^Ot_Data,
	consonant: font_types.Glyph_Id,
	virama: font_types.Glyph_Id,
	max_ops: ^i32,
) -> u8 {
	// For old-spec, the order of glyphs is Consonant,Virama,
	// whereas for new-spec, it's Virama,Consonant.  However,
	// some broken fonts (like Free Sans) simply copied lookups
	// from old-spec to new-spec without modification.
	// And oddly enough, Uniscribe seems to respect those lookups.
	// Eg. in the sequence U+0924,U+094D,U+0930, Uniscribe finds
	// base at 0.  The font however, only has lookups matching
	// 930,94D in 'blwf', not the expected 94D,930 (with new-spec
	// table).  As such, we simply match both sequences.  Seems
	// to work.
	//
	// Vatu is done as well, for:
	// https://github.com/harfbuzz/harfbuzz/issues/1587

	substitutes :: proc(
		feature: ^Indic_Would_Substitute_Feature,
		map_: ^Ot_Map,
		ot: ^Ot_Data,
		consonant: font_types.Glyph_Id,
		virama: font_types.Glyph_Id,
		max_ops: ^i32,
	) -> bool {
		return(
			indic_would_substitute_feature_would_substitute(feature, map_, ot, {virama, consonant}, max_ops) ||
			indic_would_substitute_feature_would_substitute(feature, map_, ot, {consonant, virama}, max_ops) \
		)
	}

	if substitutes(&indic_plan.blwf, &plan.ot_map, ot, consonant, virama, max_ops) ||
	   substitutes(&indic_plan.vatu, &plan.ot_map, ot, consonant, virama, max_ops) {
		return INDIC_POSITION_POS_BELOW_C
	}

	if substitutes(&indic_plan.pstf, &plan.ot_map, ot, consonant, virama, max_ops) ||
	   substitutes(&indic_plan.pref, &plan.ot_map, ot, consonant, virama, max_ops) {
		return INDIC_POSITION_POS_POST_C
	}

	return INDIC_POSITION_POS_BASE_C
}

@(private = "file")
initial_reordering_syllable :: proc(
	plan: ^Shape_Plan,
	indic_plan: ^Indic_Shape_Plan,
	font: ^Shaper_Font,
	start: int,
	end: int,
	buffer: ^Buffer,
) -> (
	ok: bool,
) {
	if start >= len(buffer.info) {
		return false
	}
	switch Indic_Machine_Syllable_Type(glyph_info_syllable(&buffer.info[start]) & 0x0F) {
	// We made the vowels look like consonants.  So let's call the consonant logic!
	// And we already inserted dotted-circles into the broken clusters.
	case .Vowel_Syllable, .Consonant_Syllable, .Broken_Cluster, .Standalone_Cluster:
		return initial_reordering_consonant_syllable(plan, indic_plan, font, start, end, buffer)
	case .Symbol_Cluster, .Non_Indic_Cluster:
		return true
	}
	return false // the machine writes no other
}

// Rules from:
// https://docs.microsoft.com/en-us/typography/script-development/devanagari
@(private = "file")
initial_reordering_consonant_syllable :: proc(
	plan: ^Shape_Plan,
	indic_plan: ^Indic_Shape_Plan,
	font: ^Shaper_Font,
	start: int,
	end: int,
	buffer: ^Buffer,
) -> (
	ok: bool,
) {
	if end > len(buffer.info) {
		return false // the scans below read every glyph up to `end`
	}

	ot := shaper_font_layout(font).ot
	// https://github.com/harfbuzz/harfbuzz/issues/435#issuecomment-335560167
	// For compatibility with legacy usage in Kannada,
	// Ra+h+ZWJ must behave like Ra+ZWJ+h...
	if buffer.script == SCRIPT_KANNADA &&
	   start + 3 <= end &&
	   glyph_info_is_one_of(&buffer.info[start], indic_category_flag(INDIC_CATEGORY_OT_RA)) &&
	   glyph_info_is_one_of(&buffer.info[start + 1], indic_category_flag(INDIC_CATEGORY_OT_H)) &&
	   glyph_info_is_one_of(&buffer.info[start + 2], indic_category_flag(INDIC_CATEGORY_OT_ZWJ)) {
		buffer_merge_clusters(buffer, start + 1, start + 3)
		slice.swap(buffer.info[start + 1:start + 3], 0, 1)
	}

	// 1. Find base consonant:
	//
	// The shaping engine finds the base consonant of the syllable, using the
	// following algorithm: starting from the end of the syllable, move backwards
	// until a consonant is found that does not have a below-base or post-base
	// form (post-base forms have to follow below-base forms), or that is not a
	// pre-base-reordering Ra, or arrive at the first consonant. The consonant
	// stopped at will be the base.
	//
	//   - If the syllable starts with Ra + Halant (in a script that has Reph)
	//     and has more than one consonant, Ra is excluded from candidates for
	//     base consonants.

	base := end
	has_reph := false

	{
		// -> If the syllable starts with Ra + Halant (in a script that has Reph)
		//    and has more than one consonant, Ra is excluded from candidates for
		//    base consonants.
		limit := start
		if indic_plan.mask_array[INDIC_FEATURE_RPHF] != 0 &&
		   start + 3 <= end &&
		   ((indic_plan.config.reph_mode == .Implicit && !glyph_info_is_joiner(&buffer.info[start + 2])) ||
				   (indic_plan.config.reph_mode == .Explicit &&
						   glyph_info_indic_category(&buffer.info[start + 2]) == INDIC_CATEGORY_OT_ZWJ)) {
			// See if it matches the 'rphf' feature.
			glyphs := [3]font_types.Glyph_Id {
				glyph_info_as_glyph(&buffer.info[start]),
				glyph_info_as_glyph(&buffer.info[start + 1]),
				glyph_info_as_glyph(&buffer.info[start + 2]) if indic_plan.config.reph_mode == .Explicit else font_types.GLYPH_ID_NOTDEF,
			}
			forms_reph :=
				indic_would_substitute_feature_would_substitute(
					&indic_plan.rphf,
					&plan.ot_map,
					ot,
					glyphs[:2],
					&buffer.max_ops,
				) ||
				(indic_plan.config.reph_mode == .Explicit &&
						indic_would_substitute_feature_would_substitute(
							&indic_plan.rphf,
							&plan.ot_map,
							ot,
							glyphs[:],
							&buffer.max_ops,
						))
			check_max_ops(buffer)
			if forms_reph {
				limit += 2
				for limit < end && glyph_info_is_joiner(&buffer.info[limit]) {
					limit += 1
				}
				base = start
				has_reph = true
			}
		} else if indic_plan.config.reph_mode == .Log_Repha &&
		   glyph_info_indic_category(&buffer.info[start]) == INDIC_CATEGORY_OT_REPHA {
			limit += 1
			for limit < end && glyph_info_is_joiner(&buffer.info[limit]) {
				limit += 1
			}
			base = start
			has_reph = true
		}

		{
			// -> starting from the end of the syllable, move backwards
			i := end
			seen_below := false
			for {
				i -= 1
				info := &buffer.info[i]
				// -> until a consonant is found
				if glyph_info_is_consonant(info) {
					// -> that does not have a below-base or post-base form
					// (post-base forms have to follow below-base forms),
					if glyph_info_indic_position(info) != INDIC_POSITION_POS_BELOW_C &&
					   (glyph_info_indic_position(info) != INDIC_POSITION_POS_POST_C || seen_below) {
						base = i
						break
					}
					if glyph_info_indic_position(info) == INDIC_POSITION_POS_BELOW_C {
						seen_below = true
					}

					// -> or that is not a pre-base-reordering Ra,
					//
					// IMPLEMENTATION NOTES:
					//
					// Our pre-base-reordering Ra's are marked `POS_POST_C`, so will be skipped
					// by the logic above already.

					// -> or arrive at the first consonant. The consonant stopped at will
					// be the base.
					base = i
				} else {
					// A ZWJ after a Halant stops the base search, and requests an explicit
					// half form.
					// A ZWJ before a Halant, requests a subjoined form instead, and hence
					// search continues.  This is particularly important for Bengali
					// sequence Ra,H,Ya that should form Ya-Phalaa by subjoining Ya.
					if start < i &&
					   glyph_info_indic_category(info) == INDIC_CATEGORY_OT_ZWJ &&
					   glyph_info_indic_category(&buffer.info[i - 1]) == INDIC_CATEGORY_OT_H {
						break
					}
				}

				if i <= limit {
					break
				}
			}
		}

		// -> If the syllable starts with Ra + Halant (in a script that has Reph)
		//    and has more than one consonant, Ra is excluded from candidates for
		//    base consonants.
		//
		//  Only do this for unforced Reph. (ie. not for Ra,H,ZWJ.
		if has_reph && base == start && limit - base <= 2 {
			// Have no other consonant, so Reph is not formed and Ra becomes base.
			has_reph = false
		}
	}

	// 2. Decompose and reorder Matras:
	//
	// Each matra and any syllable modifier sign in the syllable are moved to the
	// appropriate position relative to the consonant(s) in the syllable. The
	// shaping engine decomposes two- or three-part matras into their constituent
	// parts before any repositioning. Matra characters are classified by which
	// consonant in a conjunct they have affinity for and are reordered to the
	// following positions:
	//
	//   - Before first half form in the syllable
	//   - After subjoined consonants
	//   - After post-form consonant
	//   - After main consonant (for above marks)
	//
	// IMPLEMENTATION NOTES:
	//
	// The normalize() routine has already decomposed matras for us, so we don't
	// need to worry about that.

	// 3.  Reorder marks to canonical order:
	//
	// Adjacent nukta and halant or nukta and vedic sign are always repositioned
	// if necessary, so that the nukta is first.
	//
	// IMPLEMENTATION NOTES:
	//
	// We don't need to do this: the normalize() routine already did this for us.

	// Reorder characters

	for &info in buffer.info[start:base] {
		glyph_info_set_indic_position(&info, min(INDIC_POSITION_POS_PRE_C, glyph_info_indic_position(&info)))
	}

	if base < end {
		glyph_info_set_indic_position(&buffer.info[base], INDIC_POSITION_POS_BASE_C)
	}

	// Handle beginning Ra
	if has_reph {
		glyph_info_set_indic_position(&buffer.info[start], INDIC_POSITION_POS_RA_TO_BECOME_REPH)
	}

	// For old-style Indic script tags, move the first post-base Halant after
	// last consonant.
	//
	// Reports suggest that in some scripts Uniscribe does this only if there
	// is *not* a Halant after last consonant already.  We know that is the
	// case for Kannada, while it reorders unconditionally in other scripts,
	// eg. Malayalam, Bengali, and Devanagari.  We don't currently know about
	// other scripts, so we block Kannada.
	//
	// Kannada test case:
	// U+0C9A,U+0CCD,U+0C9A,U+0CCD
	// With some versions of Lohit Kannada.
	// https://bugs.freedesktop.org/show_bug.cgi?id=59118
	//
	// Malayalam test case:
	// U+0D38,U+0D4D,U+0D31,U+0D4D,U+0D31,U+0D4D
	// With lohit-ttf-20121122/Lohit-Malayalam.ttf
	//
	// Bengali test case:
	// U+0998,U+09CD,U+09AF,U+09CD
	// With Windows XP vrinda.ttf
	// https://github.com/harfbuzz/harfbuzz/issues/1073
	//
	// Devanagari test case:
	// U+091F,U+094D,U+0930,U+094D
	// With chandas.ttf
	// https://github.com/harfbuzz/harfbuzz/issues/1071
	if indic_plan.is_old_spec {
		disallow_double_halants := buffer.script == SCRIPT_KANNADA
		for i in base + 1 ..< end {
			if glyph_info_indic_category(&buffer.info[i]) == INDIC_CATEGORY_OT_H {
				j := end - 1
				for ; j > i; j -= 1 {
					info := &buffer.info[j]
					if glyph_info_is_consonant(info) ||
					   (disallow_double_halants && glyph_info_indic_category(info) == INDIC_CATEGORY_OT_H) {
						break
					}
				}

				if glyph_info_indic_category(&buffer.info[j]) != INDIC_CATEGORY_OT_H && j > i {
					// Move Halant to after last consonant.
					slice.rotate_left(buffer.info[i:j + 1], 1)
				}

				break
			}
		}
	}

	// Attach misc marks to previous char to move with them.
	{
		last_pos := INDIC_POSITION_POS_START
		for i in start ..< end {
			info := &buffer.info[i]
			switch glyph_info_indic_category(info) {
			case INDIC_CATEGORY_OT_ZWJ,
			     INDIC_CATEGORY_OT_ZWNJ,
			     INDIC_CATEGORY_OT_N,
			     INDIC_CATEGORY_OT_RS,
			     INDIC_CATEGORY_OT_CM,
			     INDIC_CATEGORY_OT_H:
				pos := last_pos
				if glyph_info_indic_category(info) == INDIC_CATEGORY_OT_H && pos == INDIC_POSITION_POS_PRE_M {
					// Uniscribe doesn't move the Halant with Left Matra.
					// TEST: U+092B,U+093F,U+094DE
					// We follow.
					for j := i; j > start; j -= 1 {
						prev_pos := glyph_info_indic_position(&buffer.info[j - 1])
						if prev_pos != INDIC_POSITION_POS_PRE_M {
							pos = prev_pos
							break
						}
					}
				}

				glyph_info_set_indic_position(info, pos)
			case:
				if glyph_info_indic_position(info) == INDIC_POSITION_POS_SMVD {
					continue
				}
				if glyph_info_indic_category(info) == INDIC_CATEGORY_OT_M_PST &&
				   i > start &&
				   glyph_info_indic_category(&buffer.info[i - 1]) == INDIC_CATEGORY_OT_SM {
					glyph_info_set_indic_position(&buffer.info[i - 1], glyph_info_indic_position(info))
				}

				last_pos = glyph_info_indic_position(info)
			}
		}
	}
	// For post-base consonants let them own anything before them
	// since the last consonant or matra.
	{
		last := base
		for i in base + 1 ..< end {
			info := &buffer.info[i]
			if glyph_info_is_consonant(info) {
				for &other in buffer.info[last + 1:i] {
					if glyph_info_indic_position(&other) < INDIC_POSITION_POS_SMVD {
						glyph_info_set_indic_position(&other, glyph_info_indic_position(info))
					}
				}

				last = i
			} else if glyph_info_is_matra(info) {
				last = i
			}
		}
	}

	{
		// Use syllable() for sort accounting temporarily.
		syllable := glyph_info_syllable(&buffer.info[start])
		infos := buffer.info[start:end]
		for &info, i in infos {
			// We don't care about overflow here as we won't actually use these
			// values if `end - start > 127`.
			glyph_info_set_syllable(&info, u8(i))
		}

		stable_sort_by(infos, proc(a, b: Glyph_Info) -> slice.Ordering {
			a, b := a, b
			return slice.cmp(glyph_info_indic_position(&a), glyph_info_indic_position(&b))
		})

		// Find base again; also flip left-matra sequence.
		first_left_mantra := end
		last_left_mantra := end
		base = end

		for &info, offset in infos {
			i := start + offset
			if glyph_info_indic_position(&info) == INDIC_POSITION_POS_BASE_C {
				base = i
				break
			}
			if glyph_info_indic_position(&info) == INDIC_POSITION_POS_PRE_M {
				if first_left_mantra == end {
					first_left_mantra = i
				}

				last_left_mantra = i
			}
		}

		// The syllable range is known to be in bounds from here on, so no
		// lookup below can return early and leave the syllables unrestored.

		// https://github.com/harfbuzz/harfbuzz/issues/3863
		if first_left_mantra < last_left_mantra {
			// No need to merge clusters, handled later.
			buffer_reverse_range(buffer, first_left_mantra, last_left_mantra + 1)
			// Reverse back nuktas, etc.
			i := first_left_mantra

			for j in first_left_mantra ..= last_left_mantra {
				if glyph_info_is_matra(&buffer.info[j]) {
					buffer_reverse_range(buffer, i, j + 1)
					i = j + 1
				}
			}
		}

		// Things are out-of-control for post base positions, they may shuffle
		// around like crazy.  In old-spec mode, we move halants around, so in
		// that case merge all clusters after base.  Otherwise, check the sort
		// order and merge as needed.
		// For pre-base stuff, we handle cluster issues in final reordering.
		//
		// We could use buffer->sort() for this, if there was no special
		// reordering of pre-base stuff happening later...
		// We don't want to merge_clusters all of that, which buffer->sort()
		// would.  Here's a concrete example:
		//
		// Assume there's a pre-base consonant and explicit Halant before base,
		// followed by a prebase-reordering (left) Matra:
		//
		//   C,H,ZWNJ,B,M
		//
		// At this point in reordering we would have:
		//
		//   M,C,H,ZWNJ,B
		//
		// whereas in final reordering we will bring the Matra closer to Base:
		//
		//   C,H,ZWNJ,M,B
		//
		// That's why we don't want to merge-clusters anything before the Base
		// at this point.  But if something moved from after Base to before it,
		// we should merge clusters from base to them.  In final-reordering, we
		// only move things around before base, and merge-clusters up to base.
		// These two merge-clusters from the two sides of base will interlock
		// to merge things correctly.  See:
		// https://github.com/harfbuzz/harfbuzz/issues/2272
		if indic_plan.is_old_spec || end - start > 127 {
			buffer_merge_clusters(buffer, base, end)
		} else {
			// Note! syllable() is a one-byte field.
			for i in base ..< end {
				order := glyph_info_syllable(&buffer.info[i])
				if order == 255 {
					continue
				}
				first, last := i, i
				j := start + int(order)
				for j != i {
					first = min(first, j)
					last = max(last, j)
					info := &buffer.info[j]
					next := start + int(glyph_info_syllable(info))
					glyph_info_set_syllable(info, 255) // So we don't process j later again.
					j = next
				}

				buffer_merge_clusters(buffer, max(base, first), last + 1)
			}
		}

		// Put syllable back in.
		for &info in buffer.info[start:end] {
			glyph_info_set_syllable(&info, syllable)
		}
	}

	// Setup masks now

	{
		// Reph
		for &info in buffer.info[start:end] {
			if glyph_info_indic_position(&info) != INDIC_POSITION_POS_RA_TO_BECOME_REPH {
				break
			}

			info.mask |= indic_plan.mask_array[INDIC_FEATURE_RPHF]
		}

		// Pre-base
		mask := indic_plan.mask_array[INDIC_FEATURE_HALF]
		if !indic_plan.is_old_spec && indic_plan.config.blwf_mode == .Pre_And_Post {
			mask |= indic_plan.mask_array[INDIC_FEATURE_BLWF]
		}

		for &info in buffer.info[start:base] {
			info.mask |= mask
		}

		// The base has no feature of its own.

		// Post-base
		mask =
			indic_plan.mask_array[INDIC_FEATURE_BLWF] |
			indic_plan.mask_array[INDIC_FEATURE_ABVF] |
			indic_plan.mask_array[INDIC_FEATURE_PSTF]
		for i in base + 1 ..< end {
			buffer.info[i].mask |= mask
		}
	}

	if indic_plan.is_old_spec && buffer.script == SCRIPT_DEVANAGARI {
		// Old-spec eye-lash Ra needs special handling.  From the
		// spec:
		//
		// "The feature 'below-base form' is applied to consonants
		// having below-base forms and following the base consonant.
		// The exception is vattu, which may appear below half forms
		// as well as below the base glyph. The feature 'below-base
		// form' will be applied to all such occurrences of Ra as well."
		//
		// Test case: U+0924,U+094D,U+0930,U+094d,U+0915
		// with Sanskrit 2003 font.
		//
		// However, note that Ra,Halant,ZWJ is the correct way to
		// request eyelash form of Ra, so we wouldbn't inhibit it
		// in that sequence.
		//
		// Test case: U+0924,U+094D,U+0930,U+094d,U+200D,U+0915
		for i in start ..< max(base - 1, 0) {
			if glyph_info_indic_category(&buffer.info[i]) == INDIC_CATEGORY_OT_RA &&
			   glyph_info_indic_category(&buffer.info[i + 1]) == INDIC_CATEGORY_OT_H &&
			   (i + 2 == base || glyph_info_indic_category(&buffer.info[i + 2]) != INDIC_CATEGORY_OT_ZWJ) {
				for &info in buffer.info[i:i + 2] {
					info.mask |= indic_plan.mask_array[INDIC_FEATURE_BLWF]
				}
			}
		}
	}

	PREF_LEN :: 2
	if indic_plan.mask_array[INDIC_FEATURE_PREF] != 0 && base + PREF_LEN < end {
		// Find a Halant,Ra sequence and mark it for pre-base-reordering processing.
		for i in base + 1 ..< end - PREF_LEN + 1 {
			glyphs := [2]font_types.Glyph_Id {
				glyph_info_as_glyph(&buffer.info[i]),
				glyph_info_as_glyph(&buffer.info[i + 1]),
			}
			if indic_would_substitute_feature_would_substitute(
				&indic_plan.pref,
				&plan.ot_map,
				ot,
				glyphs[:],
				&buffer.max_ops,
			) {
				for &info in buffer.info[i:i + PREF_LEN] {
					info.mask |= indic_plan.mask_array[INDIC_FEATURE_PREF]
				}
				break
			}
		}
		check_max_ops(buffer)
	}

	// Apply ZWJ/ZWNJ effects
	for i in start + 1 ..< end {
		joiner := &buffer.info[i]
		if glyph_info_is_joiner(joiner) {
			non_joiner := glyph_info_indic_category(joiner) == INDIC_CATEGORY_OT_ZWNJ
			j := i

			for {
				j -= 1

				// ZWJ/ZWNJ should disable CJCT.  They do that by simply
				// being there, since we don't skip them for the CJCT
				// feature (ie. Map_Feature_Flag.Manual_ZWJ)

				info := &buffer.info[j]

				// A ZWNJ disables HALF.
				if non_joiner {
					info.mask &= ~indic_plan.mask_array[INDIC_FEATURE_HALF]
				}

				if j <= start || glyph_info_is_consonant(info) {
					break
				}
			}
		}
	}

	return true
}

@(private)
final_reordering :: proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	if buffer_is_empty(buffer) {
		return false, true
	}

	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		if !final_reordering_impl(plan, font, start, end, buffer) {
			buffer_index_failed(buffer)
		}
	}

	buffer_deallocate_var(buffer, GLYPH_INFO_INDIC_CATEGORY_VAR)
	buffer_deallocate_var(buffer, GLYPH_INFO_INDIC_POSITION_VAR)

	return false, true
}

@(private = "file")
final_reordering_impl :: proc(
	plan: ^Shape_Plan,
	font: ^Shaper_Font,
	start: int,
	end: int,
	buffer: ^Buffer,
) -> (
	ok: bool,
) {
	if end > len(buffer.info) {
		return false // the scans below read every glyph up to `end`
	}

	indic_plan := shape_plan_data(plan, Indic_Shape_Plan) or_return // the shaper made the data

	// This function relies heavily on halant glyphs.  Lots of ligation
	// and possibly multiple substitutions happened prior to this
	// phase, and that might have messed up our properties.  Recover
	// from a particular case of that where we're fairly sure that a
	// class of OT_H is desired but has been lost.
	if indic_plan.config.virama != 0 {
		if virama, found := shaper_font_nominal_glyph(font, indic_plan.config.virama); found {
			for &info in buffer.info[start:end] {
				if info.glyph_id == u32(virama) && glyph_info_ligated(&info) && glyph_info_multiplied(&info) {
					// This will make sure that this glyph passes is_halant() test.
					glyph_info_set_indic_category(&info, INDIC_CATEGORY_OT_H)
					glyph_info_clear_ligated_and_multiplied(&info)
				}
			}
		}
	}

	// 4. Final reordering:
	//
	// After the localized forms and basic shaping forms GSUB features have been
	// applied (see below), the shaping engine performs some final glyph
	// reordering before applying all the remaining font features to the entire
	// syllable.

	try_pref := indic_plan.mask_array[INDIC_FEATURE_PREF] != 0

	base := start
	for base < end && glyph_info_indic_position(&buffer.info[base]) < INDIC_POSITION_POS_BASE_C {
		base += 1
	}
	if base < end {
		if try_pref {
			for i in base + 1 ..< end {
				info := &buffer.info[i]
				if (info.mask & indic_plan.mask_array[INDIC_FEATURE_PREF]) != 0 {
					if !(glyph_info_substituted(info) && glyph_info_ligated_and_didnt_multiply(info)) {
						// Ok, this was a 'pref' candidate but didn't form any.
						// Base is around here...
						base = i
						for base < end && glyph_info_is_halant(&buffer.info[base]) {
							base += 1
						}

						if base < end {
							glyph_info_set_indic_position(&buffer.info[base], INDIC_POSITION_POS_BASE_C)
						}

						try_pref = false
					}

					break
				}
			}
		}
	}
	// The base may be lost to trailing halants; there is nothing
	// after it to look at then.
	if base < end {
		// For Malayalam, skip over unformed below- (but NOT post-) forms.
		if buffer.script == SCRIPT_MALAYALAM {
			i := base + 1
			for i < end {
				for i < end && glyph_info_is_joiner(&buffer.info[i]) {
					i += 1
				}

				if i == end || !glyph_info_is_halant(&buffer.info[i]) {
					break
				}

				i += 1 // Skip halant.

				for i < end && glyph_info_is_joiner(&buffer.info[i]) {
					i += 1
				}

				if i < end {
					info := &buffer.info[i]
					if glyph_info_is_consonant(info) && glyph_info_indic_position(info) == INDIC_POSITION_POS_BELOW_C {
						base = i
						glyph_info_set_indic_position(info, INDIC_POSITION_POS_BASE_C)
					}
				}

				i += 1
			}
		}

		if start < base && glyph_info_indic_position(&buffer.info[base]) > INDIC_POSITION_POS_BASE_C {
			base -= 1
		}
	}

	if base == end &&
	   start < base &&
	   glyph_info_is_one_of(&buffer.info[base - 1], rb_flag(u32(INDIC_CATEGORY_OT_ZWJ))) {
		base -= 1
	}

	if base < end {
		for start < base &&
		    glyph_info_is_one_of(
			    &buffer.info[base],
			    rb_flag(u32(INDIC_CATEGORY_OT_N)) | rb_flag(u32(INDIC_CATEGORY_OT_H)),
		    ) {
			base -= 1
		}
	}

	// - Reorder matras:
	//
	//   If a pre-base matra character had been reordered before applying basic
	//   features, the glyph can be moved closer to the main consonant based on
	//   whether half-forms had been formed. Actual position for the matra is
	//   defined as “after last standalone halant glyph, after initial matra
	//   position and before the main consonant”. If ZWJ or ZWNJ follow this
	//   halant, position is moved after it.
	//
	// IMPLEMENTATION NOTES:
	//
	// It looks like the last sentence is wrong.  Testing, with Windows 7 Uniscribe
	// and Devanagari shows that the behavior is best described as:
	//
	// "If ZWJ follows this halant, matra is NOT repositioned after this halant.
	//  If ZWNJ follows this halant, position is moved after it."
	//
	// Test case, with Adobe Devanagari or Nirmala UI:
	//
	//   U+091F,U+094D,U+200C,U+092F,U+093F
	//   (Matra moves to the middle, after ZWNJ.)
	//
	//   U+091F,U+094D,U+200D,U+092F,U+093F
	//   (Matra does NOT move, stays to the left.)
	//
	// https://github.com/harfbuzz/harfbuzz/issues/1070

	// Otherwise there can't be any pre-base matra characters.
	if start + 1 < end && start < base {
		// If we lost track of base, alas, position before last thingy.
		new_pos := base - 2 if base == end else base - 1

		// Malayalam / Tamil do not have "half" forms or explicit virama forms.
		// The glyphs formed by 'half' are Chillus or ligated explicit viramas.
		// We want to position matra after them.
		if buffer.script != SCRIPT_MALAYALAM && buffer.script != SCRIPT_TAMIL {
			for {
				for new_pos > start &&
				    !glyph_info_is_one_of(
						    &buffer.info[new_pos],
						    rb_flag(u32(INDIC_CATEGORY_OT_M)) |
						    rb_flag(u32(INDIC_CATEGORY_OT_M_PST)) |
						    rb_flag(u32(INDIC_CATEGORY_OT_H)),
					    ) {
					new_pos -= 1
				}

				// If we found no Halant we are done.
				// Otherwise only proceed if the Halant does
				// not belong to the Matra itself!
				info := &buffer.info[new_pos]
				if glyph_info_is_halant(info) && glyph_info_indic_position(info) != INDIC_POSITION_POS_PRE_M {
					if new_pos + 1 < end {
						// -> If ZWJ follows this halant, matra is NOT repositioned after this halant.
						if glyph_info_indic_category(&buffer.info[new_pos + 1]) == INDIC_CATEGORY_OT_ZWJ {
							// Keep searching.
							if new_pos > start {
								new_pos -= 1
								continue
							}
						}

						// -> If ZWNJ follows this halant, position is moved after it.
						//
						// IMPLEMENTATION NOTES:
						//
						// This is taken care of by the state-machine. A Halant,ZWNJ is a terminating
						// sequence for a consonant syllable; any pre-base matras occurring after it
						// will belong to the subsequent syllable.
					}
				} else {
					new_pos = start // No move.
				}

				break
			}
		}

		if start < new_pos && glyph_info_indic_position(&buffer.info[new_pos]) != INDIC_POSITION_POS_PRE_M {
			// Now go see if there's actually any matras...
			for i := new_pos; i > start; i -= 1 {
				if glyph_info_indic_position(&buffer.info[i - 1]) == INDIC_POSITION_POS_PRE_M {
					old_pos := i - 1
					// Shouldn't actually happen.
					if old_pos < base && base <= new_pos {
						base -= 1
					}

					slice.rotate_left(buffer.info[old_pos:new_pos + 1], 1)

					// Note: this merge_clusters() is intentionally *after* the reordering.
					// Indic matra reordering is special and tricky...
					buffer_merge_clusters(buffer, new_pos, min(end, base + 1))

					new_pos -= 1
				}
			}
		} else {
			for i in start ..< base {
				if glyph_info_indic_position(&buffer.info[i]) == INDIC_POSITION_POS_PRE_M {
					buffer_merge_clusters(buffer, i, min(end, base + 1))
					break
				}
			}
		}
	}

	// - Reorder reph:
	//
	//   Reph’s original position is always at the beginning of the syllable,
	//   (i.e. it is not reordered at the character reordering stage). However,
	//   it will be reordered according to the basic-forms shaping results.
	//   Possible positions for reph, depending on the script, are; after main,
	//   before post-base consonant forms, and after post-base consonant forms.

	// Two cases:
	//
	// - If repha is encoded as a sequence of characters (Ra,H or Ra,H,ZWJ), then
	//   we should only move it if the sequence ligated to the repha form.
	//
	// - If repha is encoded separately and in the logical position, we should only
	//   move it if it did NOT ligate.  If it ligated, it's probably the font trying
	//   to make it work without the reordering.

	if start + 1 < end &&
	   glyph_info_indic_position(&buffer.info[start]) == INDIC_POSITION_POS_RA_TO_BECOME_REPH &&
	   (glyph_info_indic_category(&buffer.info[start]) == INDIC_CATEGORY_OT_REPHA) !=
		   glyph_info_ligated_and_didnt_multiply(&buffer.info[start]) {
		new_reph_pos: int
		reph: {
			reph_pos := indic_plan.config.reph_pos

			// 1. If reph should be positioned after post-base consonant forms,
			//    proceed to step 5.
			if reph_pos != .After_Post {
				// 2. If the reph repositioning class is not after post-base: target
				//    position is after the first explicit halant glyph between the
				//    first post-reph consonant and last main consonant. If ZWJ or ZWNJ
				//    are following this halant, position is moved after it. If such
				//    position is found, this is the target position. Otherwise,
				//    proceed to the next step.
				//
				//    Note: in old-implementation fonts, where classifications were
				//    fixed in shaping engine, there was no case where reph position
				//    will be found on this step.
				new_reph_pos = start + 1
				for new_reph_pos < base && !glyph_info_is_halant(&buffer.info[new_reph_pos]) {
					new_reph_pos += 1
				}

				if new_reph_pos < base && glyph_info_is_halant(&buffer.info[new_reph_pos]) {
					// ->If ZWJ or ZWNJ are following this halant, position is moved after it.
					if new_reph_pos + 1 < base && glyph_info_is_joiner(&buffer.info[new_reph_pos + 1]) {
						new_reph_pos += 1
					}

					break reph
				}

				// 3. If reph should be repositioned after the main consonant: find the
				//    first consonant not ligated with main, or find the first
				//    consonant that is not a potential pre-base-reordering Ra.
				if reph_pos == .After_Main {
					new_reph_pos = base
					for new_reph_pos + 1 < end &&
					    glyph_info_indic_position(&buffer.info[new_reph_pos + 1]) <= INDIC_POSITION_POS_AFTER_MAIN {
						new_reph_pos += 1
					}

					if new_reph_pos < end {
						break reph
					}
				}

				// 4. If reph should be positioned before post-base consonant, find
				//    first post-base classified consonant not ligated with main. If no
				//    consonant is found, the target position should be before the
				//    first matra, syllable modifier sign or vedic sign.
				//
				// This is our take on what step 4 is trying to say (and failing, BADLY).
				if reph_pos == .After_Sub {
					new_reph_pos = base
					for new_reph_pos + 1 < end &&
					    (rb_flag_unsafe(u32(glyph_info_indic_position(&buffer.info[new_reph_pos + 1]))) &
							    (rb_flag(u32(INDIC_POSITION_POS_POST_C)) |
									    rb_flag(u32(INDIC_POSITION_POS_AFTER_POST)) |
									    rb_flag(u32(INDIC_POSITION_POS_SMVD)))) ==
						    0 {
						new_reph_pos += 1
					}

					if new_reph_pos < end {
						break reph
					}
				}
			}

			// 5. If no consonant is found in steps 3 or 4, move reph to a position
			//    immediately before the first post-base matra, syllable modifier
			//    sign or vedic sign that has a reordering class after the intended
			//    reph position. For example, if the reordering position for reph
			//    is post-main, it will skip above-base matras that also have a
			//    post-main position.
			//
			// Copied from step 2.
			new_reph_pos = start + 1
			for new_reph_pos < base && !glyph_info_is_halant(&buffer.info[new_reph_pos]) {
				new_reph_pos += 1
			}

			if new_reph_pos < base && glyph_info_is_halant(&buffer.info[new_reph_pos]) {
				/* ->If ZWJ or ZWNJ are following this halant, position is moved after it. */
				if new_reph_pos + 1 < base && glyph_info_is_joiner(&buffer.info[new_reph_pos + 1]) {
					new_reph_pos += 1
				}

				break reph
			}
			// See https://github.com/harfbuzz/harfbuzz/issues/2298#issuecomment-615318654

			// 6. Otherwise, reorder reph to the end of the syllable.
			new_reph_pos = end - 1
			for new_reph_pos > start &&
			    glyph_info_indic_position(&buffer.info[new_reph_pos]) == INDIC_POSITION_POS_SMVD {
				new_reph_pos -= 1
			}

			// If the Reph is to be ending up after a Matra,Halant sequence,
			// position it before that Halant so it can interact with the Matra.
			// However, if it's a plain Consonant,Halant we shouldn't do that.
			// Uniscribe doesn't do this.
			// TEST: U+0930,U+094D,U+0915,U+094B,U+094D
			if glyph_info_is_halant(&buffer.info[new_reph_pos]) && base + 1 < new_reph_pos {
				// An empty or inverted range means there are no matras to skip.
				for &info in buffer.info[base + 1:new_reph_pos] {
					if glyph_info_is_matra(&info) {
						// Ok, got it.
						new_reph_pos -= 1
					}
				}
			}
		}

		// Move
		buffer_merge_clusters(buffer, start, new_reph_pos + 1)

		slice.rotate_left(buffer.info[start:new_reph_pos + 1], 1)

		if start < base && base <= new_reph_pos {
			base -= 1
		}
	}

	// - Reorder pre-base-reordering consonants:
	//
	//   If a pre-base-reordering consonant is found, reorder it according to
	//   the following rules:

	// Otherwise there can't be any pre-base-reordering Ra.
	if try_pref {
		for i in base + 1 ..< end {
			info := &buffer.info[i]
			if (info.mask & indic_plan.mask_array[INDIC_FEATURE_PREF]) != 0 {
				// 1. Only reorder a glyph produced by substitution during application
				//    of the <pref> feature. (Note that a font may shape a Ra consonant with
				//    the feature generally but block it in certain contexts.)
				//
				// Note: We just check that something got substituted.  We don't check that
				// the <pref> feature actually did it...
				//
				// Reorder pref only if it ligated.
				if glyph_info_ligated_and_didnt_multiply(info) {
					// 2. Try to find a target position the same way as for pre-base matra.
					//    If it is found, reorder pre-base consonant glyph.
					//
					// 3. If position is not found, reorder immediately before main consonant.

					new_pos := base
					// Malayalam / Tamil do not have "half" forms or explicit virama forms.
					// The glyphs formed by 'half' are Chillus or ligated explicit viramas.
					// We want to position matra after them.
					if buffer.script != SCRIPT_MALAYALAM && buffer.script != SCRIPT_TAMIL {
						for new_pos > start &&
						    !glyph_info_is_one_of(
								    &buffer.info[new_pos - 1],
								    rb_flag(u32(INDIC_CATEGORY_OT_M)) |
								    rb_flag(u32(INDIC_CATEGORY_OT_M_PST)) |
								    rb_flag(u32(INDIC_CATEGORY_OT_H)),
							    ) {
							new_pos -= 1
						}
					}

					if new_pos > start && glyph_info_is_halant(&buffer.info[new_pos - 1]) {
						// -> If ZWJ or ZWNJ follow this halant, position is moved after it.
						if new_pos < end && glyph_info_is_joiner(&buffer.info[new_pos]) {
							new_pos += 1
						}
					}

					buffer_merge_clusters(buffer, new_pos, i + 1)
					slice.rotate_right(buffer.info[new_pos:i + 1], 1)
				}

				break
			}
		}
	}

	// Apply 'init' to the Left Matra if it's a word start.
	if glyph_info_indic_position(&buffer.info[start]) == INDIC_POSITION_POS_PRE_M {
		previous_category := GENERAL_CATEGORY_SPACE_SEPARATOR
		if start != 0 {
			previous_category = glyph_info_general_category(&buffer.info[start - 1])
		} else if buffer.context_len[0] != 0 {
			previous_category = general_category_for(u32(buffer.context_[0][0]))
		}
		if !general_category_in_range_inclusive(
			previous_category,
			GENERAL_CATEGORY_FORMAT,
			GENERAL_CATEGORY_NON_SPACING_MARK,
		) {
			buffer.info[start].mask |= indic_plan.mask_array[INDIC_FEATURE_INIT]
		} else if start != 0 {
			buffer_unsafe_to_break(buffer, start - 1, start + 1)
		}
	}

	return true
}
