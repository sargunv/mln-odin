package mln_third_party_harfrust

// The shaper of Arabic, Syriac and the other scripts that join as they do: it
// gives each letter the feature of its joined form, reorders modifier
// combining marks, stretches the tiles of `stch`, and applies the made up
// lookups of ot_shaper_arabic_fallback.odin. A trailing `ok` result is false
// when an index fell outside the buffer.

import "base:intrinsics"
import "core:slice"
import "core:sync"
import "mln:support"
import font_types "mln:third_party/font_types"

@(private = "file")
SCRATCH_FLAG_ARABIC_HAS_STCH :: Scratch_Flag.Shaper0

// See:
// https://github.com/harfbuzz/harfbuzz/commit/6e6f82b6f3dde0fc6c3c7d991d9ec6cfff57823d#commitcomment-14248516
@(private = "file")
is_word_category :: proc(gc: General_Category) -> bool {
	switch gc {
	case GENERAL_CATEGORY_UNASSIGNED,
	     GENERAL_CATEGORY_PRIVATE_USE,
	     GENERAL_CATEGORY_MODIFIER_LETTER,
	     GENERAL_CATEGORY_OTHER_LETTER,
	     GENERAL_CATEGORY_SPACING_MARK,
	     GENERAL_CATEGORY_ENCLOSING_MARK,
	     GENERAL_CATEGORY_NON_SPACING_MARK,
	     GENERAL_CATEGORY_DECIMAL_NUMBER,
	     GENERAL_CATEGORY_LETTER_NUMBER,
	     GENERAL_CATEGORY_OTHER_NUMBER,
	     GENERAL_CATEGORY_CURRENCY_SYMBOL,
	     GENERAL_CATEGORY_MODIFIER_SYMBOL,
	     GENERAL_CATEGORY_MATH_SYMBOL,
	     GENERAL_CATEGORY_OTHER_SYMBOL:
		return true
	}
	return false
}

@(private)
Arabic_Joining_Type :: enum u8 {
	U,
	L,
	R,
	D,
	// Unicode's join-causing type C has no value: it joins as `D` does.
	Group_Alaph,
	Group_Dalath_Rish,
	T,
	X, // means: use general-category to choose between U or T.
}

@(private)
get_joining_type :: proc(u: Codepoint, gc: General_Category) -> Arabic_Joining_Type {
	if type := joining_type(u); type != .X {
		return type
	}

	switch gc {
	case GENERAL_CATEGORY_NON_SPACING_MARK, GENERAL_CATEGORY_ENCLOSING_MARK, GENERAL_CATEGORY_FORMAT:
		return .T
	}
	return .U
}

@(private = "file")
feature_is_syriac :: proc(tag: font_types.Tag) -> bool {
	return tag[3] == '2' || tag[3] == '3'
}

@(private = "file", rodata)
arabic_features := [7]font_types.Tag {
	{'i', 's', 'o', 'l'},
	{'f', 'i', 'n', 'a'},
	{'f', 'i', 'n', '2'},
	{'f', 'i', 'n', '3'},
	{'m', 'e', 'd', 'i'},
	{'m', 'e', 'd', '2'},
	{'i', 'n', 'i', 't'},
}

// The shaping actions, in the order of `arabic_features`.
@(private = "file")
ARABIC_ACTION_ISOL :: u8(0)
@(private = "file")
ARABIC_ACTION_FINA :: u8(1)
@(private = "file")
ARABIC_ACTION_FIN2 :: u8(2)
@(private = "file")
ARABIC_ACTION_FIN3 :: u8(3)
@(private = "file")
ARABIC_ACTION_MEDI :: u8(4)
@(private = "file")
ARABIC_ACTION_MED2 :: u8(5)
@(private = "file")
ARABIC_ACTION_INIT :: u8(6)
@(private = "file")
ARABIC_ACTION_NONE :: u8(7)

// We abuse the same byte for other things...
@(private = "file")
ARABIC_ACTION_STRETCHING_FIXED :: u8(8)
@(private = "file")
ARABIC_ACTION_STRETCHING_REPEATING :: u8(9)

@(private = "file")
arabic_action_is_stch :: #force_inline proc(n: u8) -> bool {
	return n == ARABIC_ACTION_STRETCHING_FIXED || n == ARABIC_ACTION_STRETCHING_REPEATING
}

// The action of the letter before, the action of this letter, and the next
// state.
@(private = "file")
State_Table_Entry :: struct {
	previous_action: u8,
	action:          u8,
	next_state:      u16,
}

// Indexed by state, then by joining type.
@(private = "file", rodata)
state_table := [7][6]State_Table_Entry {
	// jt_U,          jt_L,          jt_R,
	// jt_D,          jg_ALAPH,      jg_DALATH_RISH

	// State 0: prev was U, not willing to join.
	{
		{ARABIC_ACTION_NONE, ARABIC_ACTION_NONE, 0},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 1},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 1},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 6},
	},
	// State 1: prev was R or action::ISOL/ALAPH, not willing to join.
	{
		{ARABIC_ACTION_NONE, ARABIC_ACTION_NONE, 0},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 1},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_FIN2, 5},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 6},
	},
	// State 2: prev was D/L in action::ISOL form, willing to join.
	{
		{ARABIC_ACTION_NONE, ARABIC_ACTION_NONE, 0},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_INIT, ARABIC_ACTION_FINA, 1},
		{ARABIC_ACTION_INIT, ARABIC_ACTION_FINA, 3},
		{ARABIC_ACTION_INIT, ARABIC_ACTION_FINA, 4},
		{ARABIC_ACTION_INIT, ARABIC_ACTION_FINA, 6},
	},
	// State 3: prev was D in action::FINA form, willing to join.
	{
		{ARABIC_ACTION_NONE, ARABIC_ACTION_NONE, 0},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_MEDI, ARABIC_ACTION_FINA, 1},
		{ARABIC_ACTION_MEDI, ARABIC_ACTION_FINA, 3},
		{ARABIC_ACTION_MEDI, ARABIC_ACTION_FINA, 4},
		{ARABIC_ACTION_MEDI, ARABIC_ACTION_FINA, 6},
	},
	// State 4: prev was action::FINA ALAPH, not willing to join.
	{
		{ARABIC_ACTION_NONE, ARABIC_ACTION_NONE, 0},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_MED2, ARABIC_ACTION_ISOL, 1},
		{ARABIC_ACTION_MED2, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_MED2, ARABIC_ACTION_FIN2, 5},
		{ARABIC_ACTION_MED2, ARABIC_ACTION_ISOL, 6},
	},
	// State 5: prev was FIN2/FIN3 ALAPH, not willing to join.
	{
		{ARABIC_ACTION_NONE, ARABIC_ACTION_NONE, 0},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_ISOL, ARABIC_ACTION_ISOL, 1},
		{ARABIC_ACTION_ISOL, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_ISOL, ARABIC_ACTION_FIN2, 5},
		{ARABIC_ACTION_ISOL, ARABIC_ACTION_ISOL, 6},
	},
	// State 6: prev was DALATH/RISH, not willing to join.
	{
		{ARABIC_ACTION_NONE, ARABIC_ACTION_NONE, 0},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 1},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 2},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_FIN3, 5},
		{ARABIC_ACTION_NONE, ARABIC_ACTION_ISOL, 6},
	},
}

@(private)
GLYPH_INFO_ARABIC_SHAPING_ACTION_VAR :: GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR

@(private)
glyph_info_arabic_shaping_action :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return glyph_info_ot_shaper_var_u8_auxiliary(self)
}

@(private)
glyph_info_set_arabic_shaping_action :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	glyph_info_set_ot_shaper_var_u8_auxiliary(self, value)
}

@(private = "file")
deallocate_buffer_var :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	buffer_deallocate_var(buffer, GLYPH_INFO_ARABIC_SHAPING_ACTION_VAR)

	return false, true
}

@(private = "file")
collect_features :: proc(planner: ^Shape_Planner) {
	// We apply features according to the Arabic spec, with pauses
	// in between most.
	//
	// The pause between init/medi/... and rlig is required.  See eg:
	// https://bugzilla.mozilla.org/show_bug.cgi?id=644184
	//
	// The pauses between init/medi/... themselves are not necessarily
	// needed as only one of those features is applied to any character.
	// The only difference it makes is when fonts have contextual
	// substitutions.  We now follow the order of the spec, which makes
	// for better experience if that's what Uniscribe is doing.
	//
	// At least for Arabic, looks like Uniscribe has a pause between
	// rlig and calt.  Otherwise the IranNastaliq's ALLAH ligature won't
	// work.  However, testing shows that rlig and calt are applied
	// together for Mongolian in Uniscribe.  As such, we only add a
	// pause for Arabic, not other scripts.
	//
	// A pause after calt is required to make KFGQPC Uthmanic Script HAFS
	// work correctly.  See https://github.com/harfbuzz/harfbuzz/issues/505

	is_arabic := planner.script == SCRIPT_ARABIC

	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'s', 't', 'c', 'h'}, {}, 1)
	ot_map_builder_add_gsub_pause(&planner.ot_map, record_stch)

	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'c', 'c', 'm', 'p'}, {.Manual_ZWJ}, 1)
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'l', 'o', 'c', 'l'}, {.Manual_ZWJ}, 1)

	ot_map_builder_add_gsub_pause(&planner.ot_map, nil)

	for feature in arabic_features {
		has_fallback := is_arabic && !feature_is_syriac(feature)
		flags := Map_Feature_Flags{.Has_Fallback} if has_fallback else {}
		ot_map_builder_add_feature(&planner.ot_map, feature, {.Manual_ZWJ} | flags, 1)
		ot_map_builder_add_gsub_pause(&planner.ot_map, nil)
	}
	ot_map_builder_add_gsub_pause(&planner.ot_map, deallocate_buffer_var)

	// Normally, Unicode says a ZWNJ means "don't ligate".  In Arabic script
	// however, it says a ZWJ should also mean "don't ligate".  So we run
	// the main ligating features as MANUAL_ZWJ.

	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'r', 'l', 'i', 'g'}, {.Manual_ZWJ, .Has_Fallback}, 1)

	if is_arabic {
		ot_map_builder_add_gsub_pause(&planner.ot_map, arabic_fallback_shape)
	}

	// No pause after rclt.
	// https://github.com/harfbuzz/harfbuzz/commit/98460779bae19e4d64d29461ff154b3527bf8420
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'c', 'a', 'l', 't'}, {.Manual_ZWJ}, 1)
	/* https://github.com/harfbuzz/harfbuzz/issues/1573 */
	if !ot_map_builder_has_feature(&planner.ot_map, font_types.Tag{'r', 'c', 'l', 't'}) {
		ot_map_builder_add_gsub_pause(&planner.ot_map, nil)
	}

	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'l', 'i', 'g', 'a'}, {.Manual_ZWJ}, 1)
	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'c', 'l', 'i', 'g'}, {.Manual_ZWJ}, 1)

	// The spec includes 'cswh'.  Earlier versions of Windows
	// used to enable this by default, but testing suggests
	// that Windows 8 and later do not enable it by default,
	// and spec now says 'Off by default'.
	// Note that IranNastaliq uses this feature extensively
	// to fixup broken glyph sequences.  Oh well...
	// Test case: U+0643,U+0640,U+0631.

	ot_map_builder_enable_feature(&planner.ot_map, font_types.Tag{'m', 's', 'e', 't'}, {.Manual_ZWJ}, 1)
}

// The shaper's plan data. Free it with `arabic_shape_plan_destroy`. Crosses
// threads: shaping only reads it but for the fallback plan, which the first
// one to need it builds.
@(private)
Arabic_Shape_Plan :: struct {
	// The "+ 1" in the next array is to accommodate for the "NONE" command,
	// which is not an OpenType feature, but this simplifies the code by not
	// having to do a "if (... < NONE) ..." and just rely on the fact that
	// mask_array[NONE] == 0.
	mask_array:         [len(arabic_features) + 1]Mask,
	do_fallback:        bool,
	has_stch:           bool,
	fallback_plan_once: sync.Once,
	fallback_plan:      Maybe(Fallback_Plan), // Owned. Read only once `fallback_plan_once` is done.
}

@(private)
arabic_shape_plan_destroy :: proc(self: ^Arabic_Shape_Plan) {
	if fallback_plan, ok := &self.fallback_plan.?; ok {
		fallback_plan_destroy(fallback_plan)
	}
	self^ = {}
}

// Allocates nothing; the fallback plan built later comes from the plan's
// allocator. Free it with `arabic_shape_plan_destroy`.
@(private)
data_create_arabic :: proc(plan: ^Shape_Plan) -> Arabic_Shape_Plan {
	arabic_plan := Arabic_Shape_Plan {
		do_fallback = plan.script == SCRIPT_ARABIC,
		has_stch    = ot_map_get_1_mask(&plan.ot_map, {'s', 't', 'c', 'h'}) != 0,
	}
	for feature, i in arabic_features {
		arabic_plan.mask_array[i] = ot_map_get_1_mask(&plan.ot_map, feature)
		arabic_plan.do_fallback &= feature_is_syriac(feature) || ot_map_needs_fallback(&plan.ot_map, feature)
	}
	return arabic_plan
}

@(private = "file")
create_data :: proc(plan: ^Shape_Plan) -> support.Erased {
	return support.erased_make(data_create_arabic(plan), arabic_shape_plan_destroy, plan.allocator)
}

// The item at `i`, or nil when `i` is outside `items`. Borrowed: valid as long
// as `items`.
@(private = "file")
item_at :: #force_inline proc "contextless" (items: []$T, i: int) -> ^T {
	if i < 0 || i >= len(items) {
		return nil
	}
	return &items[i]
}

@(private = "file")
arabic_joining :: proc(buffer: ^Buffer) -> (ok: bool) {
	prev: Maybe(int)
	state := 0

	// Check pre-context.
	pre_context: []Codepoint
	if buffer.context_len[0] <= len(buffer.context_[0]) {
		pre_context = buffer.context_[0][:buffer.context_len[0]]
	}
	for c in pre_context {
		this_type := get_joining_type(c, general_category_for(c))
		if this_type == .T {
			continue
		}

		state = int(state_table[state][this_type].next_state)
		break
	}

	for i in 0 ..< buffer.len {
		info := item_at(buffer.info[:], i)
		if info == nil {
			return false
		}
		this_type := get_joining_type(info.glyph_id, glyph_info_general_category(info))
		if this_type == .T {
			glyph_info_set_arabic_shaping_action(info, ARABIC_ACTION_NONE)
			continue
		}

		entry := &state_table[state][this_type]
		prev_index, has_prev := prev.?
		if entry.previous_action != ARABIC_ACTION_NONE && has_prev {
			prev_info := item_at(buffer.info[:], prev_index)
			if prev_info == nil {
				return false
			}
			glyph_info_set_arabic_shaping_action(prev_info, entry.previous_action)
			buffer_safe_to_insert_tatweel(buffer, prev_index, i + 1)
		} else if has_prev {
			// States that have a possible prev_action.
			if this_type >= .R || (2 <= state && state <= 5) {
				buffer_unsafe_to_concat(buffer, prev_index, i + 1)
			}
		} else if this_type >= .R {
			buffer_unsafe_to_concat_from_outbuffer(buffer, 0, i + 1)
		}

		glyph_info_set_arabic_shaping_action(info, entry.action)

		prev = i
		state = int(entry.next_state)
	}

	// Copied so the buffer can be updated while walking it.
	post_context := buffer.context_[1]
	post_context_len := buffer.context_len[1]
	if post_context_len > len(post_context) {
		post_context_len = 0
	}
	for c in post_context[:post_context_len] {
		this_type := get_joining_type(c, general_category_for(c))
		if this_type == .T {
			continue
		}

		entry := &state_table[state][this_type]
		prev_index, has_prev := prev.?
		if entry.previous_action != ARABIC_ACTION_NONE && has_prev {
			prev_info := item_at(buffer.info[:], prev_index)
			if prev_info == nil {
				return false
			}
			glyph_info_set_arabic_shaping_action(prev_info, entry.previous_action)
			buffer_safe_to_insert_tatweel(buffer, prev_index, buffer.len)
		} else if has_prev && 2 <= state && state <= 5 {
			// States that have a possible prev_action.
			buffer_unsafe_to_concat(buffer, prev_index, buffer.len)
		}

		break
	}
	return true
}

@(private = "file")
mongolian_variation_selectors :: proc(buffer: ^Buffer) {
	// Copy arabic_shaping_action() from base to Mongolian variation selectors.
	infos := buffer_info_slice(buffer)
	if len(infos) == 0 {
		return
	}
	action := glyph_info_arabic_shaping_action(&infos[0])
	for &info in infos[1:] {
		switch info.glyph_id {
		case 0x180B ..= 0x180D, 0x180F:
			glyph_info_set_arabic_shaping_action(&info, action)
		}
		action = glyph_info_arabic_shaping_action(&info)
	}
}

@(private = "file")
setup_masks_arabic_plan :: proc(plan: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) {
	buffer_allocate_var(buffer, GLYPH_INFO_ARABIC_SHAPING_ACTION_VAR)

	arabic_plan, ok := shape_plan_data(plan, Arabic_Shape_Plan)
	assert(ok) // the shaper made the data
	setup_masks_inner(arabic_plan, plan.script, buffer)
}

@(private)
setup_masks_inner :: proc(arabic_plan: ^Arabic_Shape_Plan, script: Maybe(Script), buffer: ^Buffer) {
	if !arabic_joining(buffer) {
		buffer_index_failed(buffer)
	}
	if script == SCRIPT_MONGOLIAN {
		mongolian_variation_selectors(buffer)
	}

	for &info in buffer_info_slice(buffer) {
		info.mask |= arabic_plan.mask_array[glyph_info_arabic_shaping_action(&info)] // arabic_joining set it
	}
}

@(private)
arabic_fallback_shape :: proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	arabic_plan := shape_plan_data(plan, Arabic_Shape_Plan) or_return // the shaper made the data
	if !arabic_plan.do_fallback {
		return false, true
	}

	Env :: struct {
		arabic_plan: ^Arabic_Shape_Plan,
		plan:        ^Shape_Plan,
		font:        ^Shaper_Font,
	}
	env := Env{arabic_plan, plan, font}
	sync.once_do(&arabic_plan.fallback_plan_once, proc(data: rawptr) {
			env := (^Env)(data)
			if fallback_plan, made := fallback_plan_make(env.plan, env.font, env.plan.allocator); made {
				env.arabic_plan.fallback_plan = fallback_plan
			}
		}, &env)
	if fallback_plan, has_fallback := &arabic_plan.fallback_plan.?; has_fallback {
		fallback_plan_apply(fallback_plan, font, buffer)
	}
	return true, true
}

// Stretch feature: "stch".
// See example here:
// https://docs.microsoft.com/en-us/typography/script-development/syriac
// We implement this in a generic way, such that the Arabic subtending
// marks can use it as well.
@(private)
record_stch :: proc(plan: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	arabic_plan := shape_plan_data(plan, Arabic_Shape_Plan) or_return // the shaper made the data
	if !arabic_plan.has_stch {
		return false, true
	}

	// 'stch' feature was just applied.  Look for anything that multiplied,
	// and record it for stch treatment later.  Note that rtlm, frac, etc
	// are applied before stch, but we assume that they didn't result in
	// anything multiplying into 5 pieces, so it's safe-ish...

	has_stch := false
	for &glyph_info in buffer_info_slice(buffer) {
		if glyph_info_multiplied(&glyph_info) {
			comp :=
				ARABIC_ACTION_STRETCHING_REPEATING if glyph_info_lig_comp(&glyph_info) % 2 != 0 else ARABIC_ACTION_STRETCHING_FIXED

			glyph_info_set_arabic_shaping_action(&glyph_info, comp)
			has_stch = true
		}
	}

	if has_stch {
		buffer.scratch_flags |= {SCRATCH_FLAG_ARABIC_HAS_STCH}
	}

	return false, true
}

@(private = "file")
apply_stch :: proc(font: ^Shaper_Font, buffer: ^Buffer) {
	if SCRATCH_FLAG_ARABIC_HAS_STCH not_in buffer.scratch_flags {
		return
	}

	rtl := buffer.direction == .Right_To_Left

	if !rtl {
		buffer_reverse(buffer)
	}

	// A failed lookup abandons the stretch but still restores the direction.
	if !apply_stch_passes(font, buffer, rtl) {
		buffer_index_failed(buffer)
	}

	if !rtl {
		buffer_reverse(buffer)
	}
}

// Copies the glyph at `from` to `to`, along with its position.
@(private = "file")
copy_glyph_to :: proc(buffer: ^Buffer, from: int, to: int) -> (ok: bool) {
	from_info := item_at(buffer.info[:], from)
	from_pos := item_at(buffer.pos[:], from)
	if from_info == nil || from_pos == nil {
		return false
	}
	to_info := item_at(buffer.info[:], to)
	if to_info == nil {
		return false
	}
	to_info^ = from_info^
	to_pos := item_at(buffer.pos[:], to)
	if to_pos == nil {
		return false
	}
	to_pos^ = from_pos^
	return true
}

@(private = "file")
apply_stch_passes :: proc(font: ^Shaper_Font, buffer: ^Buffer, rtl: bool) -> (ok: bool) {
	// We do a two pass implementation:
	// First pass calculates the exact number of extra glyphs we need,
	// We then enlarge buffer to have that much room,
	// Second pass applies the stretch, copying things to the end of buffer.

	Step :: enum {
		Measure,
		Cut,
	}
	extra_glyphs_needed := 0 // Set during `.Measure`, used during `.Cut`

	for step in Step {
		new_len := buffer.len + extra_glyphs_needed // write head during `.Cut`
		i := buffer.len
		j := new_len
		for i != 0 {
			last := item_at(buffer.info[:], i - 1)
			if last == nil {
				return false
			}
			if !arabic_action_is_stch(glyph_info_arabic_shaping_action(last)) {
				if step == .Cut {
					j -= 1
					copy_glyph_to(buffer, i - 1, j) or_return
				}

				i -= 1
				continue
			}

			// Yay, justification!

			w_total := i32(0) // Total to be filled
			w_fixed := i32(0) // Sum of fixed tiles
			w_repeating := i32(0) // Sum of repeating tiles
			n_fixed := i32(0)
			n_repeating := i32(0)

			end := i
			for i != 0 {
				info := item_at(buffer.info[:], i - 1)
				if info == nil {
					return false
				}
				if !arabic_action_is_stch(glyph_info_arabic_shaping_action(info)) {
					break
				}
				i -= 1
				pos := item_at(buffer.pos[:], i)
				if pos == nil {
					return false
				}
				// GPOS attachment propagation has finished, so the position's
				// `var` can cache the tile advance for the copying pass.
				if step == .Measure {
					pos.var = u32(shaper_font_glyph_h_advance(font, glyph_info_as_glyph(info)))
				}
				width := i32(pos.var)

				if glyph_info_arabic_shaping_action(info) == ARABIC_ACTION_STRETCHING_FIXED {
					w_fixed = intrinsics.saturating_add(w_fixed, width)
					n_fixed += 1
				} else {
					w_repeating = intrinsics.saturating_add(w_repeating, width)
					n_repeating += 1
				}
			}

			start := i
			context_start := i
			for context_start != 0 {
				info := item_at(buffer.info[:], context_start - 1)
				if info == nil {
					return false
				}
				if arabic_action_is_stch(glyph_info_arabic_shaping_action(info)) ||
				   !(glyph_info_is_default_ignorable(info) || is_word_category(glyph_info_general_category(info))) {
					break
				}
				context_start -= 1
				pos := item_at(buffer.pos[:], context_start)
				if pos == nil {
					return false
				}
				w_total = intrinsics.saturating_add(w_total, pos.x_advance)
			}

			i += 1 // Don't touch i again.

			// Number of additional times to repeat each repeating tile.
			n_copies := i32(0)

			w_remaining := intrinsics.saturating_sub(w_total, w_fixed)
			sign := i64(-1 if scale_x_unrounded(&font.scale, 1) < 0 else 1)
			remaining := (i64(w_total) - i64(w_fixed)) * sign
			repeating := i64(w_repeating) * sign
			if remaining > repeating && repeating > 0 {
				n_copies = clamp_i64_to_i32(remaining / repeating - 1)
			}

			// See if we can improve the fit by adding an extra repeat and squeezing them together a bit.
			extra_repeat_overlap := i32(0)
			shortfall := remaining - repeating * (i64(n_copies) + 1)
			if shortfall <= 0 {
				w_remaining = clamp_i64_to_i32(-shortfall * sign)
			}
			if shortfall > 0 && n_repeating > 0 {
				n_copies = intrinsics.saturating_add(n_copies, 1)
				excess := (i64(n_copies) + 1) * repeating - remaining
				if excess > 0 {
					extra_repeat_overlap = clamp_i64_to_i32(excess / (i64(n_copies) * i64(n_repeating)))
					w_remaining = 0
				}
			}

			// Cap the number of copies so a crafted font cannot make the buffer
			// grow without bound.
			STCH_MAX_GLYPHS :: 256
			max_copies := i32(0)
			if base_glyphs := n_fixed + n_repeating; n_repeating > 0 && base_glyphs < STCH_MAX_GLYPHS {
				max_copies = (STCH_MAX_GLYPHS - base_glyphs) / n_repeating
			}
			n_copies = min(n_copies, max_copies)

			if step == .Measure {
				extra_glyphs_needed += int(n_copies) * int(n_repeating)
			} else {
				buffer_unsafe_to_break(buffer, context_start, end)
				x_offset := w_remaining / 2
				if !rtl {
					x_offset = -x_offset
				}
				for k := end; k > start; k -= 1 {
					info_at := item_at(buffer.info[:], k - 1)
					if info_at == nil {
						return false
					}
					info := info_at^

					repeat := i32(1)
					if glyph_info_arabic_shaping_action(&info) == ARABIC_ACTION_STRETCHING_REPEATING {
						repeat += n_copies
					}

					// Each appended copy takes this position, which is stored back afterwards.
					pos_at := item_at(buffer.pos[:], k - 1)
					if pos_at == nil {
						return false
					}
					pos := pos_at^
					width := i32(pos.var)
					pos.x_advance = 0

					for n in 0 ..< repeat {
						if rtl {
							x_offset = intrinsics.saturating_sub(x_offset, width)
							if n > 0 {
								x_offset = intrinsics.saturating_add(x_offset, extra_repeat_overlap)
							}
						}

						pos.x_offset = x_offset

						// Append copy.
						j -= 1
						to_info := item_at(buffer.info[:], j)
						if to_info == nil {
							return false
						}
						to_info^ = info
						to_pos := item_at(buffer.pos[:], j)
						if to_pos == nil {
							return false
						}
						to_pos^ = pos

						if !rtl {
							x_offset = intrinsics.saturating_add(x_offset, width)

							if n > 0 {
								x_offset = intrinsics.saturating_sub(x_offset, extra_repeat_overlap)
							}
						}
					}
					pos_at^ = pos
				}
			}

			i -= 1
		}

		if step == .Measure {
			if !buffer_ensure(buffer, buffer.len + extra_glyphs_needed) {
				break
			}
		} else {
			assert(j == 0)
			buffer.len = new_len
		}
	}
	return true
}

@(private = "file")
postprocess_glyphs_arabic :: proc(_: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) {
	apply_stch(font, buffer)
}

// http://www.unicode.org/reports/tr53/
@(private = "file", rodata)
modifier_combining_marks := [14]u32 {
	0x0654, // ARABIC HAMZA ABOVE
	0x0655, // ARABIC HAMZA BELOW
	0x0658, // ARABIC MARK NOON GHUNNA
	0x06DC, // ARABIC SMALL HIGH SEEN
	0x06E3, // ARABIC SMALL LOW SEEN
	0x06E7, // ARABIC SMALL HIGH YEH
	0x06E8, // ARABIC SMALL HIGH NOON
	0x08CA, // ARABIC SMALL HIGH FARSI YEH
	0x08CB, // ARABIC SMALL HIGH YEH BARREE WITH TWO DOTS BELOW
	0x08CD, // ARABIC SMALL HIGH ZAH
	0x08CE, // ARABIC LARGE ROUND DOT ABOVE
	0x08CF, // ARABIC LARGE ROUND DOT BELOW
	0x08D3, // ARABIC SMALL LOW WAW
	0x08F3, // ARABIC SMALL HIGH WAW
}

@(private = "file")
reorder_marks_arabic :: proc(_: ^Shape_Plan, buffer: ^Buffer, start: int, end: int) {
	if !reorder_modifier_combining_marks(buffer, start, end) {
		buffer_index_failed(buffer)
	}
}

@(private = "file")
reorder_modifier_combining_marks :: proc(buffer: ^Buffer, start: int, end: int) -> (ok: bool) {
	start := start
	i := start
	classes := [?]u8{220, 230}
	for cc in classes {
		for i < end {
			info := item_at(buffer.info[:], i)
			if info == nil {
				return false
			}
			if glyph_info_modified_combining_class(info) >= cc {
				break
			}
			i += 1
		}

		if i == end {
			break
		}

		first := item_at(buffer.info[:], i)
		if first == nil {
			return false
		}
		if glyph_info_modified_combining_class(first) > cc {
			continue
		}

		j := i
		for j < end {
			info := item_at(buffer.info[:], j)
			if info == nil {
				return false
			}
			if glyph_info_modified_combining_class(info) != cc ||
			   !slice.contains(modifier_combining_marks[:], info.glyph_id) {
				break
			}
			j += 1
		}

		if i == j {
			continue
		}

		// Shift it!
		buffer_merge_clusters(buffer, start, j)
		slice.rotate_left(buffer.info[start:j], i - start) // in range: the loops above read `start..j`

		// Renumber CC such that the reordered sequence is still sorted.
		// 22 and 26 are chosen because they are smaller than all Arabic categories,
		// and are folded back to 220/230 respectively during fallback mark positioning.
		//
		// We do this because the CGJ-handling logic in the normalizer relies on
		// mark sequences having an increasing order even after this reordering.
		// https://github.com/harfbuzz/harfbuzz/issues/554
		// This, however, does break some obscure sequences, where the normalizer
		// might compose a sequence that it should not.  For example, in the seequence
		// ALEF, HAMZAH, MADDAH, we should NOT try to compose ALEF+MADDAH, but with this
		// renumbering, we will.
		new_start := start + j - i
		new_cc := MODIFIED_COMBINING_CLASS_CCC22 if cc == 220 else MODIFIED_COMBINING_CLASS_CCC26

		for &info in buffer.info[start:new_start] {
			glyph_info_set_modified_combining_class(&info, new_cc)
		}
		start = new_start

		i = j
	}
	return true
}

@(private, rodata)
arabic_shaper := Ot_Shaper {
	collect_features         = collect_features,
	create_data              = create_data,
	postprocess_glyphs       = postprocess_glyphs_arabic,
	normalization_preference = .Auto,
	setup_masks              = setup_masks_arabic_plan,
	reorder_marks            = reorder_marks_arabic,
	zero_width_marks         = .By_Gdef_Late,
	fallback_position        = true,
}
