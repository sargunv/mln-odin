package mln_third_party_harfrust

// Applying the layout tables, and the shaping properties of a glyph. The types,
// constants and buffer variables are in ot_layout.odin.

import read_fonts "mln:third_party/read_fonts"

@(private)
buffer_allocate_unicode_vars :: proc(self: ^Buffer) {
	buffer_allocate_var(self, GLYPH_INFO_UNICODE_PROPS_VAR)
}

@(private)
buffer_deallocate_unicode_vars :: proc(self: ^Buffer) {
	buffer_deallocate_var(self, GLYPH_INFO_UNICODE_PROPS_VAR)
}

@(private)
buffer_assert_unicode_vars :: proc(self: ^Buffer) {
	buffer_assert_var(self, GLYPH_INFO_UNICODE_PROPS_VAR)
}

@(private)
buffer_allocate_gsubgpos_vars :: proc(self: ^Buffer) {
	buffer_allocate_var(self, GLYPH_INFO_LIG_PROPS_VAR)
	buffer_allocate_var(self, GLYPH_INFO_GLYPH_PROPS_VAR)
}

@(private)
buffer_deallocate_gsubgpos_vars :: proc(self: ^Buffer) {
	buffer_deallocate_var(self, GLYPH_INFO_LIG_PROPS_VAR)
	buffer_deallocate_var(self, GLYPH_INFO_GLYPH_PROPS_VAR)
}

@(private)
buffer_assert_gsubgpos_vars :: proc(self: ^Buffer) {
	buffer_assert_var(self, GLYPH_INFO_LIG_PROPS_VAR)
	buffer_assert_var(self, GLYPH_INFO_GLYPH_PROPS_VAR)
}

// Whether an earlier token (one with a smaller start `ts`) already visited
// the machine state `cs` at `p`, so that this one can be cut short.
// Otherwise records the visit. Called only once the look-ahead has passed
// `MAX_SYLLABLE_LOOKAHEAD`; `len_` is the length of the buffer.
@(private)
syllable_lookahead_memo_is_doomed_revisit :: proc(
	self: ^Syllable_Lookahead_Memo,
	p: int,
	ts: int,
	cs: int,
	len_: int,
) -> bool {
	if self.seen == nil {
		self.seen = make([]Syllable_Visit, len_, context.temp_allocator)
		for &entry in self.seen {
			entry.state = max(u32)
		}
	}
	if p < 0 || p >= len(self.seen) {
		return false
	}
	entry := &self.seen[p]
	if entry.state == u32(cs) && entry.token_start < u32(ts) {
		return true
	}
	entry^ = {
		state       = u32(cs),
		token_start = u32(ts),
	}
	return false
}

// Whether a syllable machine at `p` in the state `cs` can stop looking ahead,
// `te` being the end of the last match of the token that starts at `ts`. It
// then takes a category no rule continues with, which makes it fall back to
// `te` exactly as an unbounded scan eventually would. This keeps the scan
// linear on a joiner run while leaving the output of every real syllable
// unchanged; see `Syllable_Lookahead_Memo`.
@(private)
syllable_lookahead_is_doomed :: #force_inline proc(
	memo: ^Syllable_Lookahead_Memo,
	p: int,
	ts: int,
	te: int,
	cs: int,
	len_: int,
) -> bool {
	return(
		p - max(ts, te) >= MAX_SYLLABLE_LOOKAHEAD &&
		syllable_lookahead_memo_is_doomed_revisit(memo, p, ts, cs, len_) \
	)
}

@(private)
has_kerning :: proc(aat: ^Aat_Data) -> bool {
	return aat.tables.kern != nil
}

@(private)
has_machine_kerning :: proc(aat: ^Aat_Data) -> bool {
	kern, ok := &aat.tables.kern.?
	if !ok {
		return false
	}
	subtables := read_fonts.kern_subtables(kern)
	for subtable, err in read_fonts.kern_subtables_next(&subtables) {
		subtable := subtable
		if err == nil && read_fonts.kern_subtable_is_state_machine(&subtable) {
			return true
		}
	}
	return false
}

@(private)
has_cross_kerning :: proc(aat: ^Aat_Data) -> bool {
	kern, ok := &aat.tables.kern.?
	if !ok {
		return false
	}
	subtables := read_fonts.kern_subtables(kern)
	for subtable, err in read_fonts.kern_subtables_next(&subtables) {
		subtable := subtable
		if err == nil && read_fonts.kern_subtable_is_cross_stream(&subtable) {
			return true
		}
	}
	return false
}

// Sets every glyph's properties from GDEF and clears its ligature
// properties; `SET_DIGEST` also adds the glyphs to the buffer's digest.
@(private)
set_glyph_props :: proc($SET_DIGEST: bool, ot: ^Ot_Data, buffer: ^Buffer) {
	buffer_assert_gsubgpos_vars(buffer)

	len_ := buffer.len
	if len_ > len(buffer.info) {
		return
	}
	for &info in buffer.info[:len_] {
		when SET_DIGEST {
			set_digest_add(&buffer.digest, info.glyph_id)
		}
		glyph_info_set_glyph_props(&info, ot_data_glyph_props(ot, glyph_info_as_glyph(&info)))
		glyph_info_set_lig_props(&info, 0)
	}
}

// Called before substitution lookups are performed, to ensure that glyph
// class and other properties are set on the glyphs in the buffer.
@(private)
substitute_start :: proc(ot: ^Ot_Data, buffer: ^Buffer) {
	set_glyph_props(false, ot, buffer)
}

@(private)
substitute_start_with_digest :: proc(ot: ^Ot_Data, buffer: ^Buffer) {
	buffer.digest = {}
	set_glyph_props(true, ot, buffer)
}

// Applies the lookups in the given GSUB or GPOS table: `T` is `Gsub_Table` or
// `Gpos_Table`. A nil `table` applies none, and still runs the pauses.
@(private)
apply_layout_table :: proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer, table: ^$T) {
	ctx := apply_context_make(layout_table_kind(T), shaper_font_layout(font), font.scale, buffer)

	for stage, stage_index in ot_map_stages(&plan.ot_map, layout_table_kind(T)) {
		if table != nil {
			for lookup_map in ot_map_stage_lookups(&plan.ot_map, layout_table_kind(T), stage_index) {
				lookup := layout_table_get_lookup(table, lookup_map.index)
				if lookup == nil {
					continue
				}

				if set_digest_may_intersect(&lookup.digest, &ctx.buffer.digest) &&
				   (.Produce_Unsafe_To_Concat in ctx.buffer.flags ||
						   set_digest_may_intersect(&lookup.digest_second, &ctx.buffer.digest)) {
					ctx.lookup_index = lookup_map.index
					apply_context_set_lookup_mask(&ctx, lookup_map.mask)
					ctx.auto_zwj = lookup_map.auto_zwj
					ctx.auto_zwnj = lookup_map.auto_zwnj

					ctx.random = lookup_map.random
					ctx.per_syllable = lookup_map.per_syllable

					apply_string(T, &ctx, lookup)
				}
			}
		}

		if stage.pause_func != nil {
			changed, ok := stage.pause_func(plan, font, ctx.buffer)
			if !ok {
				buffer_index_failed(ctx.buffer)
			}
			// A pause that stopped early may still have changed the buffer.
			if changed || !ok {
				buffer_update_digest(ctx.buffer)
			}
		}
	}
}

@(private)
apply_string :: proc($T: typeid, ctx: ^Apply_Context, lookup: ^Cached_Lookup) {
	if buffer_is_empty(ctx.buffer) || ctx.lookup_mask == 0 {
		return
	}

	// Lookups can share subtables, features can share lookups, and each
	// stage applies its lookups anew, so the number of passes over the
	// buffer is not bounded by the font size. Charge each pass for walking
	// the buffer, even if it ends up applying at no glyph. Skipping a glyph
	// is cheap, hence the division. Same as HarfBuzz's apply_string().
	if !buffer_charge_ops(ctx.buffer, ctx.buffer.len / 16) {
		return
	}

	ctx.lookup_props = lookup.props
	apply_context_update_matchers(ctx)

	if !lookup.is_reversed {
		// in/out forward substitution/positioning
		if !layout_table_in_place(T) {
			buffer_clear_output(ctx.buffer)
		}
		ctx.buffer.idx = 0
		apply_forward(ctx, lookup)

		if !layout_table_in_place(T) {
			buffer_sync(ctx.buffer)
		}
	} else {
		// in-place backward substitution/positioning
		assert(!ctx.buffer.have_output)

		ctx.buffer.idx = ctx.buffer.len - 1
		apply_backward(ctx, lookup)
	}
}

@(private = "file")
apply_forward :: proc(ctx: ^Apply_Context, lookup: ^Cached_Lookup) {
	use_hot_subtable_cache := cached_lookup_cache_enter(lookup, ctx)

	// Loop-invariant: nested lookups save and restore lookup_props and the
	// lookup mask (see apply_context_recurse), so these can be hoisted out
	// of the candidate scan below.
	ot := ctx.layout.ot
	lookup_mask := ctx.lookup_mask
	lookup_props := ctx.lookup_props

	for ctx.buffer.successful {
		idx := ctx.buffer.idx
		infos := buffer_glyph_infos(ctx.buffer)
		j := idx
		for j < len(infos) {
			info := &infos[j]
			if set_digest_may_have(&lookup.digest, info.glyph_id) &&
			   info.mask & lookup_mask != 0 &&
			   check_glyph_property(ot, info, lookup_props) {
				break
			}
			j += 1
		}

		if j > idx {
			buffer_next_glyphs(ctx.buffer, j - idx)
		}
		if ctx.buffer.idx >= ctx.buffer.len {
			break
		}

		if !lookup.walk(lookup, ctx, use_hot_subtable_cache) {
			buffer_next_glyph(ctx.buffer)
		}
	}

	if use_hot_subtable_cache {
		cached_lookup_cache_leave(lookup, ctx)
	}
}

@(private)
apply_synthesized_subst_lookup :: proc(ctx: ^Apply_Context, lookup: ^Cached_Lookup) {
	if buffer_is_empty(ctx.buffer) || ctx.lookup_mask == 0 {
		return
	}

	assert(lookup.is_subst)
	assert(!lookup.is_reversed)
	// Charged as in `apply_string`, which HarfBuzz uses for these too.
	if !buffer_charge_ops(ctx.buffer, ctx.buffer.len / 16) {
		return
	}
	ctx.lookup_props = lookup.props
	apply_context_update_matchers(ctx)
	buffer_clear_output(ctx.buffer)
	ctx.buffer.idx = 0
	apply_forward(ctx, lookup)
	buffer_sync(ctx.buffer)
}

@(private = "file")
apply_backward :: proc(ctx: ^Apply_Context, lookup: ^Cached_Lookup) {
	// Loop-invariant hoisting as in apply_forward; reverse lookups don't
	// recurse, and in-place application cannot change the buffer length.
	ot := ctx.layout.ot
	lookup_mask := ctx.lookup_mask
	lookup_props := ctx.lookup_props

	for {
		// The last candidate at or before the current glyph, -1 for none.
		idx := -1
		if ctx.buffer.idx < len(ctx.buffer.info) {
			#reverse for &info, i in ctx.buffer.info[:ctx.buffer.idx + 1] {
				if set_digest_may_have(&lookup.digest, info.glyph_id) &&
				   info.mask & lookup_mask != 0 &&
				   check_glyph_property(ot, &info, lookup_props) {
					idx = i
					break
				}
			}
		}

		if idx < 0 {
			ctx.buffer.idx = 0
			break
		}

		ctx.buffer.idx = idx
		lookup.walk(lookup, ctx, false)

		if !ctx.buffer.successful {
			break
		}

		if idx == 0 {
			break
		}
		ctx.buffer.idx = idx - 1
	}
}

// unicode_props
//
// Design:
// unicode_props is a two-byte number.  The low byte includes:
// - Modified General_Category: 5 bits.
// - A bit each for:
//   * Is it Default_Ignorable(); we have a modified Default_Ignorable().
//   * Whether it's one of the four Mongolian Free Variation Selectors,
//     CGJ, or other characters that are hidden but should not be ignored
//     like most other Default_Ignorable()s do during GSUB matching.
//   * Whether it's a grapheme continuation.
//
// The high-byte has different meanings, switched by the Gen-Cat:
// - For Mn,Mc,Me: the modified Combining_Class.
// - For Cf: whether it's ZWJ, ZWNJ, or something else.
// - For Ws: index of which space character this is, if space fallback
//   is needed, ie. we don't set this by default, only if asked to.
//
// Above I said "modified" General_Category. This is because we need to
// remember Variation Selectors, and we don't have bits left. So we
// change their Gen_Cat from Mn to Cf, and use a bit of the high byte to
// remember them.

// HB: _hb_glyph_info_set_general_category
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L260
@(private)
glyph_info_set_general_category :: proc(self: ^Glyph_Info, gen_cat: General_Category) {
	// Clears top-byte.
	n := u16(gen_cat) | (glyph_info_unicode_props(self) & (0xFF &~ transmute(u16)UNICODE_PROPS_GENERAL_CATEGORY))
	glyph_info_set_unicode_props(self, n)
}

// HB: _hb_glyph_info_get_general_category
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L268
@(private)
glyph_info_general_category :: proc(self: ^Glyph_Info) -> General_Category {
	return General_Category(glyph_info_unicode_props(self) & transmute(u16)UNICODE_PROPS_GENERAL_CATEGORY)
}

// HB: _hb_glyph_info_is_unicode_mark
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L274
@(private)
glyph_info_is_unicode_mark :: proc(self: ^Glyph_Info) -> bool {
	return general_category_is_mark(glyph_info_general_category(self))
}

// HB: _hb_glyph_info_set_modified_combining_class
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L279
@(private)
glyph_info_set_modified_combining_class :: proc(self: ^Glyph_Info, modified_class: u8) {
	if !glyph_info_is_unicode_mark(self) {
		return
	}
	n := (u16(modified_class) << 8) | (glyph_info_unicode_props(self) & 0xFF)
	glyph_info_set_unicode_props(self, n)
}

// HB: _hb_glyph_info_get_modified_combining_class
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L287
@(private)
glyph_info_modified_combining_class :: proc(self: ^Glyph_Info) -> u8 {
	return u8(glyph_info_unicode_props(self) >> 8) if glyph_info_is_unicode_mark(self) else 0
}

// HB: _hb_glyph_info_is_unicode_space
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L294
@(private)
glyph_info_is_unicode_space :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_general_category(self) == GENERAL_CATEGORY_SPACE_SEPARATOR
}

// HB: _hb_glyph_info_set_unicode_space_fallback_type
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L300
@(private)
glyph_info_set_unicode_space_fallback_type :: proc(self: ^Glyph_Info, s: Space_Fallback_Space_Code) {
	if !glyph_info_is_unicode_space(self) {
		return
	}
	n := (u16(s) << 8) | (glyph_info_unicode_props(self) & 0xFF)
	glyph_info_set_unicode_props(self, n)
}

// HB: _hb_glyph_info_get_unicode_space_fallback_type
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L307
@(private)
glyph_info_unicode_space_fallback_type :: proc(self: ^Glyph_Info) -> Space_Fallback_Space_Code {
	return u8(glyph_info_unicode_props(self) >> 8) if glyph_info_is_unicode_space(self) else SPACE_FALLBACK_NOT_SPACE
}

// HB: _hb_glyph_info_is_variation_selector
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L314
@(private)
glyph_info_is_variation_selector :: proc(self: ^Glyph_Info) -> bool {
	a := glyph_info_general_category(self) == GENERAL_CATEGORY_FORMAT
	b := glyph_info_unicode_props(self) & transmute(u16)Unicode_Props{.Cf_Vs} != 0
	return a && b
}

// HB: _hb_glyph_info_set_variation_selector
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L321
@(private)
glyph_info_set_variation_selector :: proc(self: ^Glyph_Info, customize: bool) {
	if customize {
		glyph_info_set_general_category(self, GENERAL_CATEGORY_FORMAT)
		glyph_info_set_unicode_props(self, glyph_info_unicode_props(self) | transmute(u16)Unicode_Props{.Cf_Vs})
	} else {
		// Reset to their original condition
		glyph_info_set_general_category(self, GENERAL_CATEGORY_NON_SPACING_MARK)
	}
}

// HB: _hb_glyph_info_is_default_ignorable
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L338
@(private)
glyph_info_is_default_ignorable :: proc(self: ^Glyph_Info) -> bool {
	n := glyph_info_unicode_props(self) & transmute(u16)Unicode_Props{.Ignorable}
	return n != 0 && !glyph_info_substituted(self)
}

// HB: _hb_glyph_info_set_default_ignorable
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L344
@(private)
glyph_info_set_default_ignorable :: proc(self: ^Glyph_Info) {
	glyph_info_set_unicode_props(self, glyph_info_unicode_props(self) | transmute(u16)Unicode_Props{.Ignorable})
}

// HB: _hb_glyph_info_clear_default_ignorable
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L349
@(private)
glyph_info_clear_default_ignorable :: proc(self: ^Glyph_Info) {
	n := glyph_info_unicode_props(self)
	n &~= transmute(u16)Unicode_Props{.Ignorable}
	glyph_info_set_unicode_props(self, n)
}

// HB: _hb_glyph_info_is_hidden
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L354
@(private)
glyph_info_is_hidden :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_unicode_props(self) & transmute(u16)Unicode_Props{.Hidden} != 0
}

// HB: _hb_glyph_info_set_continuation
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L365
@(private)
glyph_info_set_continuation :: proc(self: ^Glyph_Info, scratch_flags: ^Scratch_Flags) {
	scratch_flags^ |= {.Has_Continuations}
	n := glyph_info_unicode_props(self)
	n |= transmute(u16)Unicode_Props{.Continuation}
	glyph_info_set_unicode_props(self, n)
}

// HB: _hb_glyph_info_clear_continuation
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L370
@(private)
glyph_info_clear_continuation :: proc(self: ^Glyph_Info) {
	n := glyph_info_unicode_props(self)
	n &~= transmute(u16)Unicode_Props{.Continuation}
	glyph_info_set_unicode_props(self, n)
}

// HB: _hb_glyph_info_is_continuation
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L375
@(private)
glyph_info_is_continuation :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_unicode_props(self) & transmute(u16)Unicode_Props{.Continuation} != 0
}

@(private)
grapheme_group :: proc(_, b: ^Glyph_Info) -> bool {
	return glyph_info_is_continuation(b)
}

@(private)
reverse_graphemes :: proc(buffer: ^Buffer) {
	// MONOTONE_GRAPHEMES was already applied and is taken care of by grapheme_group.
	// So we just check for MONOTONE_CHARACTERS here.
	buffer_reverse_groups(buffer, grapheme_group, buffer.cluster_level == HB_BUFFER_CLUSTER_LEVEL_MONOTONE_CHARACTERS)
}

// HB: _hb_glyph_info_is_unicode_format
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L398
@(private)
glyph_info_is_unicode_format :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_general_category(self) == GENERAL_CATEGORY_FORMAT
}

// HB: _hb_glyph_info_is_zwnj
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L404
@(private)
glyph_info_is_zwnj :: proc(self: ^Glyph_Info) -> bool {
	return(
		glyph_info_is_unicode_format(self) &&
		glyph_info_unicode_props(self) & transmute(u16)Unicode_Props{.Cf_Zwnj} != 0 \
	)
}

// HB: _hb_glyph_info_is_zwj
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L409
@(private)
glyph_info_is_zwj :: proc(self: ^Glyph_Info) -> bool {
	return(
		glyph_info_is_unicode_format(self) &&
		glyph_info_unicode_props(self) & transmute(u16)Unicode_Props{.Cf_Zwj} != 0 \
	)
}

// HB: _hb_glyph_info_is_aat_deleted
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L426
@(private)
glyph_info_is_aat_deleted :: proc(self: ^Glyph_Info) -> bool {
	return(
		glyph_info_is_unicode_format(self) &&
		glyph_info_unicode_props(self) & transmute(u16)Unicode_Props{.Cf_Aat_Deleted} != 0 \
	)
}

// HB: _hb_glyph_info_set_aat_deleted
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L431
@(private)
glyph_info_set_aat_deleted :: proc(self: ^Glyph_Info) {
	glyph_info_set_general_category(self, GENERAL_CATEGORY_FORMAT)
	glyph_info_set_unicode_props(
		self,
		glyph_info_unicode_props(self) | transmute(u16)Unicode_Props{.Cf_Aat_Deleted, .Hidden},
	)
}

// lig_props: aka lig_id / lig_comp
//
// When a ligature is formed:
//
//   - The ligature glyph and any marks in between all the same newly allocated
//     lig_id,
//   - The ligature glyph will get lig_num_comps set to the number of components
//   - The marks get lig_comp > 0, reflecting which component of the ligature
//     they were applied to.
//   - This is used in GPOS to attach marks to the right component of a ligature
//     in MarkLigPos,
//   - Note that when marks are ligated together, much of the above is skipped
//     and the current lig_id reused.
//
// When a multiple-substitution is done:
//
//   - All resulting glyphs will have lig_id = 0,
//   - The resulting glyphs will have lig_comp = 0, 1, 2, ... respectively.
//   - This is used in GPOS to attach marks to the first component of a
//     multiple substitution in MarkBasePos.
//
// The numbers are also used in GPOS to do mark-to-mark positioning only
// to marks that belong to the same component of the same ligature.

// HB: _hb_glyph_info_set_lig_props_for_ligature
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L472
@(private)
glyph_info_set_lig_props_for_ligature :: proc(self: ^Glyph_Info, lig_id: u8, lig_num_comps: u8) {
	glyph_info_set_lig_props(self, (lig_id << 5) | GLYPH_INFO_IS_LIG_BASE | (lig_num_comps & 0x0F))
}

// HB: _hb_glyph_info_set_lig_props_for_mark
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L480
@(private)
glyph_info_set_lig_props_for_mark :: proc(self: ^Glyph_Info, lig_id: u8, lig_comp: u8) {
	glyph_info_set_lig_props(self, (lig_id << 5) | (lig_comp & 0x0F))
}

// HB: _hb_glyph_info_set_lig_props_for_component
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L488
@(private)
glyph_info_set_lig_props_for_component :: proc(self: ^Glyph_Info, comp: u8) {
	glyph_info_set_lig_props_for_mark(self, 0, comp)
}

// HB: _hb_glyph_info_get_lig_id
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L494
@(private)
glyph_info_lig_id :: proc(self: ^Glyph_Info) -> u8 {
	return glyph_info_lig_props(self) >> 5
}

// HB: _hb_glyph_info_ligated_internal
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L500
@(private)
glyph_info_ligated_internal :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_lig_props(self) & GLYPH_INFO_IS_LIG_BASE != 0
}

// HB: _hb_glyph_info_get_lig_comp
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L506
@(private)
glyph_info_lig_comp :: proc(self: ^Glyph_Info) -> u8 {
	return 0 if glyph_info_ligated_internal(self) else glyph_info_lig_props(self) & 0x0F
}

// HB: _hb_glyph_info_get_lig_num_comps
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L515
@(private)
glyph_info_lig_num_comps :: proc(self: ^Glyph_Info) -> u8 {
	if glyph_info_glyph_props(self) & (transmute(u16)Glyph_Props_Flags{.Ligature}) != 0 &&
	   glyph_info_ligated_internal(self) {
		return glyph_info_lig_props(self) & 0x0F
	}
	return 1
}

// HB: _hb_glyph_info_is_base_glyph
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L548
@(private)
glyph_info_is_base_glyph :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_glyph_props(self) & (transmute(u16)Glyph_Props_Flags{.Base_Glyph}) != 0
}

// HB: _hb_glyph_info_is_ligature
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L554
@(private)
glyph_info_is_ligature :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_glyph_props(self) & (transmute(u16)Glyph_Props_Flags{.Ligature}) != 0
}

// HB: _hb_glyph_info_is_mark
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L560
@(private)
glyph_info_is_mark :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_glyph_props(self) & (transmute(u16)Glyph_Props_Flags{.Mark}) != 0
}

// HB: _hb_glyph_info_substituted
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L566
@(private)
glyph_info_substituted :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_glyph_props(self) & (transmute(u16)Glyph_Props_Flags{.Substituted}) != 0
}

// HB: _hb_glyph_info_ligated
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L572
@(private)
glyph_info_ligated :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_glyph_props(self) & (transmute(u16)Glyph_Props_Flags{.Ligated}) != 0
}

// HB: _hb_glyph_info_multiplied
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L578
@(private)
glyph_info_multiplied :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_glyph_props(self) & (transmute(u16)Glyph_Props_Flags{.Multiplied}) != 0
}

// Returns the number of components this glyph contributes when forming a ligature.
@(private)
glyph_info_lig_num_comps_in_ligation :: proc(self: ^Glyph_Info) -> u8 {
	// When a glyph is decomposed by a MultipleSubst and its pieces later become
	// components of a ligature, the pieces belong to the same ligature component
	// as the first piece, matching how MarkBasePos attaches marks only to the
	// first piece. So the non-first pieces contribute no extra component.
	// https://github.com/harfbuzz/harfbuzz/issues/4969
	if glyph_info_multiplied(self) && glyph_info_lig_comp(self) != 0 {
		return 0
	}
	return glyph_info_lig_num_comps(self)
}

// HB: _hb_glyph_info_ligated_and_didnt_multiply
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L584
@(private)
glyph_info_ligated_and_didnt_multiply :: proc(self: ^Glyph_Info) -> bool {
	return glyph_info_ligated(self) && !glyph_info_multiplied(self)
}

// HB: _hb_glyph_info_clear_ligated_and_multiplied
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L590
@(private)
glyph_info_clear_ligated_and_multiplied :: proc(self: ^Glyph_Info) {
	n := glyph_info_glyph_props(self)
	n &~= (transmute(u16)Glyph_Props_Flags{.Ligated, .Multiplied})
	glyph_info_set_glyph_props(self, n)
}

// HB: _hb_glyph_info_clear_substituted
//
// See https://github.com/harfbuzz/harfbuzz/blob/368598b5bd9c37a15cb0fd5438b8e617e254609b/src/hb-ot-layout.hh#L597
@(private)
glyph_info_clear_substituted :: proc(self: ^Glyph_Info) {
	n := glyph_info_glyph_props(self)
	n &~= (transmute(u16)Glyph_Props_Flags{.Substituted})
	glyph_info_set_glyph_props(self, n)
}

// A `Pause_Fn`.
@(private)
clear_substitution_flags :: proc(_: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool) {
	for &info in buffer_info_slice(buffer) {
		glyph_info_clear_substituted(&info)
	}

	return false, true
}
