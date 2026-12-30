package mln_third_party_harfrust

// The normalizer. Its types and buffer variable are in normalize.odin.

import font_types "mln:third_party/font_types"

@(private = "file")
normalize_context_nominal_glyph :: proc(
	self: ^Normalize_Context,
	codepoint: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	return shaper_font_nominal_glyph(self.font, codepoint)
}

@(private = "file")
normalize_context_variation_glyph :: proc(
	self: ^Normalize_Context,
	codepoint: u32,
	selector: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	return shaper_font_variation_glyph(self.font, codepoint, selector)
}

@(private = "file")
normalize_context_set_current_glyph :: proc(self: ^Normalize_Context) -> (ok: bool) {
	info := buffer_cur(self.buffer, 0)
	if info == nil {
		return false
	}
	glyph_id, mapped := shaper_font_nominal_glyph(self.font, info.glyph_id)
	glyph_info_set_normalizer_glyph_index(info, u32(glyph_id) if mapped else (self.buffer.not_found.? or_else 0))
	return true
}

// HIGHLEVEL DESIGN:
//
// This file exports one main function: normalize().
//
// This function closely reflects the Unicode Normalization Algorithm,
// yet it's different.
//
// Each shaper specifies whether it prefers decomposed (NFD) or composed (NFC).
// The logic however tries to use whatever the font can support.
//
// In general what happens is that: each grapheme is decomposed in a chain
// of 1:2 decompositions, marks reordered, and then recomposed if desired,
// so far it's like Unicode Normalization.  However, the decomposition and
// recomposition only happens if the font supports the resulting characters.
//
// The goals are:
//
//   - Try to render all canonically equivalent strings similarly.  To really
//     achieve this we have to always do the full decomposition and then
//     selectively recompose from there.  It's kinda too expensive though, so
//     we skip some cases.  For example, if composed is desired, we simply
//     don't touch 1-character clusters that are supported by the font, even
//     though their NFC may be different.
//
//   - When a font has a precomposed character for a sequence but the 'ccmp'
//     feature in the font is not adequate, use the precomposed character
//     which typically has better mark positioning.
//
//   - When a font does not support a combining mark, but supports it precomposed
//     with previous base, use that.  This needs the itemizer to have this
//     knowledge too.  We need to provide assistance to the itemizer.
//
//   - When a font does not support a character but supports its canonical
//     decomposition, well, use the decomposition.
//
//   - The shapers can customize the compose and decompose functions to
//     offload some of their requirements to the normalizer.  For example, the
//     Indic shaper may want to disallow recomposing of two matras.

@(private = "file")
decompose_unicode :: proc(_: ^Normalize_Context, ab: Codepoint) -> (a: Codepoint, b: Codepoint, ok: bool) {
	return decompose_impl(ab)
}

@(private = "file")
compose_unicode :: proc(_: ^Normalize_Context, a: Codepoint, b: Codepoint) -> (ab: Codepoint, ok: bool) {
	return compose_impl(a, b)
}

@(private = "file")
output_char :: proc(buffer: ^Buffer, unichar: u32, glyph: u32) -> (ok: bool) {
	// This is very confusing indeed.
	cur := buffer_cur(buffer, 0)
	if cur == nil {
		return false
	}
	glyph_info_set_normalizer_glyph_index(cur, glyph)
	buffer_output_glyph(buffer, unichar)
	// TODO: should be _hb_glyph_info_set_unicode_props (&buffer->prev(), buffer);
	flags := buffer.scratch_flags
	prev := buffer_prev(buffer)
	if prev == nil {
		return false
	}
	glyph_info_init_unicode_props(prev, &flags)
	buffer.scratch_flags = flags
	return true
}

@(private = "file")
next_char :: proc(buffer: ^Buffer, glyph: u32) -> (ok: bool) {
	cur := buffer_cur(buffer, 0)
	if cur == nil {
		return false
	}
	glyph_info_set_normalizer_glyph_index(cur, glyph)
	buffer_next_glyph(buffer)
	return true
}

// Returns 0 if didn't decompose, number of resulting characters otherwise.
@(private = "file")
normalize_decompose :: proc(ctx: ^Normalize_Context, shortest: bool, ab: Codepoint) -> u32 {
	a, b, decomposed := ctx.decompose(ctx, ab)
	if !decomposed {
		return 0
	}

	a_glyph, has_a := normalize_context_nominal_glyph(ctx, a)
	b_glyph: font_types.Glyph_Id
	has_b := false
	if b != 0 {
		b_glyph, has_b = normalize_context_nominal_glyph(ctx, b)
		if !has_b {
			return 0
		}
	}

	if has_a && shortest {
		// Output a and b
		if !output_char(ctx.buffer, a, u32(a_glyph)) {
			buffer_index_failed(ctx.buffer)
		}
		if has_b {
			if !output_char(ctx.buffer, b, u32(b_glyph)) {
				buffer_index_failed(ctx.buffer)
			}
			return 2
		}
		return 1
	}

	ret := normalize_decompose(ctx, shortest, a)
	if ret != 0 {
		if has_b {
			if !output_char(ctx.buffer, b, u32(b_glyph)) {
				buffer_index_failed(ctx.buffer)
			}
			return ret + 1
		}
		return ret
	}

	if has_a {
		if !output_char(ctx.buffer, a, u32(a_glyph)) {
			buffer_index_failed(ctx.buffer)
		}
		if has_b {
			if !output_char(ctx.buffer, b, u32(b_glyph)) {
				buffer_index_failed(ctx.buffer)
			}
			return 2
		}
		return 1
	}

	return 0
}

@(private = "file")
decompose_current_character :: proc(ctx: ^Normalize_Context, shortest: bool) -> (ok: bool) {
	cur := buffer_cur(ctx.buffer, 0)
	if cur == nil {
		return false
	}
	u := cur.glyph_id
	glyph, mapped := normalize_context_nominal_glyph(ctx, u)

	if mapped && shortest {
		if !next_char(ctx.buffer, u32(glyph)) {
			buffer_index_failed(ctx.buffer)
		}
		return true
	}

	if normalize_decompose(ctx, shortest, u) > 0 {
		buffer_skip_glyph(ctx.buffer)
		return true
	}

	if mapped {
		if !next_char(ctx.buffer, u32(glyph)) {
			buffer_index_failed(ctx.buffer)
		}
		return true
	}

	cur = buffer_cur(ctx.buffer, 0)
	if cur == nil {
		return false
	}
	if glyph_info_is_unicode_space(cur) {
		space_type := u32_space_fallback(u)
		if space_type != SPACE_FALLBACK_NOT_SPACE {
			space_glyph, has_space := normalize_context_nominal_glyph(ctx, 0x0020)
			if !has_space {
				space_glyph, has_space = ctx.buffer.invisible.?
			}

			if has_space {
				info := buffer_cur(ctx.buffer, 0)
				if info == nil {
					return false
				}
				glyph_info_set_unicode_space_fallback_type(info, space_type)
				if !next_char(ctx.buffer, u32(space_glyph)) {
					buffer_index_failed(ctx.buffer)
				}
				ctx.buffer.scratch_flags |= {.Has_Space_Fallback}
				return true
			}
		}
	}

	// U+2011 is the only sensible character that is a no-break version of another character
	// and not a space.  The space ones are handled already.  Handle this lone one.
	if u == 0x2011 {
		if other_glyph, has_other := normalize_context_nominal_glyph(ctx, 0x2010); has_other {
			if !next_char(ctx.buffer, u32(other_glyph)) {
				buffer_index_failed(ctx.buffer)
			}
			return true
		}
	}

	// Use the not-found glyph if decomposition and character fallbacks failed.
	if !next_char(ctx.buffer, ctx.buffer.not_found.? or_else 0) {
		buffer_index_failed(ctx.buffer)
	}
	return true
}

@(private = "file")
handle_variation_selector_cluster :: proc(ctx: ^Normalize_Context, end: int, _: bool) -> (ok: bool) {
	// Currently if there's a variation-selector we give-up on normalization, it's just too hard.
	for ctx.buffer.idx < end - 1 && ctx.buffer.successful {
		next := buffer_cur(ctx.buffer, 1)
		if next == nil {
			return false
		}
		if u32_is_variation_selector(next.glyph_id) {
			cur := buffer_cur(ctx.buffer, 0)
			if cur == nil {
				return false
			}
			base := cur.glyph_id
			selector := next.glyph_id
			if glyph_id, mapped := normalize_context_variation_glyph(ctx, base, selector); mapped {
				glyph_info_set_normalizer_glyph_index(cur, u32(glyph_id))
				unicode := cur.glyph_id
				buffer_replace_glyphs(ctx.buffer, 2, 1, {unicode})
			} else {
				// Just pass on the two characters separately, let GSUB do its magic.
				if !normalize_context_set_current_glyph(ctx) {
					buffer_index_failed(ctx.buffer)
				}
				buffer_next_glyph(ctx.buffer)

				ctx.buffer.scratch_flags |= {.Has_Variation_Selector_Fallback}

				vs := buffer_cur(ctx.buffer, 0)
				if vs == nil {
					return false
				}
				glyph_info_set_variation_selector(vs, true)

				if ctx.buffer.not_found_variation_selector != nil {
					glyph_info_clear_default_ignorable(vs)
				}

				if !normalize_context_set_current_glyph(ctx) {
					buffer_index_failed(ctx.buffer)
				}
				buffer_next_glyph(ctx.buffer)
			}

			// Skip any further variation selectors.
			for ctx.buffer.idx < end {
				further := buffer_cur(ctx.buffer, 0)
				if further == nil {
					return false
				}
				if !u32_is_variation_selector(further.glyph_id) {
					break
				}
				if !normalize_context_set_current_glyph(ctx) {
					buffer_index_failed(ctx.buffer)
				}
				buffer_next_glyph(ctx.buffer)
			}
		} else {
			if !normalize_context_set_current_glyph(ctx) {
				buffer_index_failed(ctx.buffer)
			}
			buffer_next_glyph(ctx.buffer)
		}
	}

	if ctx.buffer.idx < end {
		if !normalize_context_set_current_glyph(ctx) {
			buffer_index_failed(ctx.buffer)
		}
		buffer_next_glyph(ctx.buffer)
	}
	return true
}

@(private = "file")
decompose_multi_char_cluster :: proc(ctx: ^Normalize_Context, end: int, short_circuit: bool) {
	i := ctx.buffer.idx
	for i < end && ctx.buffer.successful {
		if i < len(ctx.buffer.info) && u32_is_variation_selector(ctx.buffer.info[i].glyph_id) {
			if !handle_variation_selector_cluster(ctx, end, short_circuit) {
				buffer_index_failed(ctx.buffer)
			}
			return
		}
		i += 1
	}

	for ctx.buffer.idx < end && ctx.buffer.successful {
		if !decompose_current_character(ctx, short_circuit) {
			buffer_index_failed(ctx.buffer)
		}
	}
}

@(private = "file")
compare_combining_class :: proc(pa: ^Glyph_Info, pb: ^Glyph_Info) -> bool {
	a := glyph_info_modified_combining_class(pa)
	b := glyph_info_modified_combining_class(pb)
	return a > b
}

// Decomposes, reorders and recomposes the characters in `buffer` as far as
// `font` has the glyphs, and sets each character's normalizer glyph index. `ok`
// is false if an index fell outside the buffer.
@(private)
normalize :: proc(plan: ^Shape_Plan, buffer: ^Buffer, font: ^Shaper_Font) -> (ok: bool) {
	if buffer_is_empty(buffer) {
		return true
	}

	buffer_assert_unicode_vars(buffer)

	mode := plan.shaper.normalization_preference
	if mode == .Auto {
		if plan.has_gpos_mark {
			// https://github.com/harfbuzz/harfbuzz/issues/653#issuecomment-423905920
			// mode = .Decomposed
			mode = .Composed_Diacritics
		} else {
			mode = .Composed_Diacritics
		}
	}

	ctx := Normalize_Context {
		plan      = plan,
		buffer    = buffer,
		font      = font,
		decompose = plan.shaper.decompose if plan.shaper.decompose != nil else decompose_unicode,
		compose   = plan.shaper.compose if plan.shaper.compose != nil else compose_unicode,
	}

	always_short_circuit := mode == .None
	might_short_circuit :=
		always_short_circuit || (mode != .Decomposed && mode != .Composed_Diacritics_No_Short_Circuit)

	// We do a fairly straightforward yet custom normalization process in three
	// separate rounds: decompose, reorder, recompose (if desired).  Currently
	// this makes two buffer swaps.  We can make it faster by moving the last
	// two rounds into the inner loop for the first round, but it's more readable
	// this way.

	// First round, decompose
	all_simple := true
	{
		buffer_clear_output(buffer)
		count := buffer.len
		buffer.idx = 0
		for {
			end := buffer.idx + 1
			for end < count && end < len(buffer.info) && !glyph_info_is_unicode_mark(&buffer.info[end]) {
				end += 1
			}

			if end < count {
				// Leave one base for the marks to cluster with.
				end -= 1
			}

			// From idx to end are simple clusters.
			if might_short_circuit {
				idx := buffer.idx
				// Any glyphs not mapped here are handled one at a time below.
				done := 0
				if idx <= end && end <= len(buffer.info) {
					done = shaper_font_nominal_glyphs(font, {infos = buffer.info[idx:end]})
				}
				buffer_next_glyphs(buffer, done)
			}

			for buffer.idx < end && buffer.successful {
				if !decompose_current_character(&ctx, might_short_circuit) {
					buffer_index_failed(buffer)
				}
			}

			if buffer.idx == count || !buffer.successful {
				break
			}

			all_simple = false

			// Find all the marks now.
			end = buffer.idx + 1
			for end < count && end < len(buffer.info) && glyph_info_is_unicode_mark(&buffer.info[end]) {
				end += 1
			}

			// idx to end is one non-simple cluster.
			decompose_multi_char_cluster(&ctx, end, always_short_circuit)

			if buffer.idx >= count || !buffer.successful {
				break
			}
		}

		// Decomposition can introduce marks into otherwise simple input.
		if buffer.successful && buffer.out_len != count {
			all_simple = false
		}
		buffer_sync(buffer)
	}

	// Second round, reorder (inplace)
	if !all_simple {
		count := buffer.len
		i := 0
		for i < count {
			if i >= len(buffer.info) || glyph_info_modified_combining_class(&buffer.info[i]) == 0 {
				i += 1
				continue
			}

			end := i + 1
			for end < count && end < len(buffer.info) && glyph_info_modified_combining_class(&buffer.info[end]) != 0 {
				end += 1
			}

			// We are going to do a O(n^2).  Only do this if the sequence is short.
			if end - i <= MAX_COMBINING_MARKS {
				buffer_sort(buffer, i, end, compare_combining_class)

				if reorder_marks := plan.shaper.reorder_marks; reorder_marks != nil {
					reorder_marks(plan, buffer, i, end)
				}
			}

			i = end + 1
		}
	}
	if .Has_CGJ in buffer.scratch_flags {
		// For all CGJ, check if it prevented any reordering at all.
		// If it did NOT, then make it skippable.
		// https://github.com/harfbuzz/harfbuzz/issues/554
		infos := buffer_info_slice(buffer)
		for i in 1 ..< len(infos) - 1 {
			info := &infos[i]
			if info.glyph_id == 0x034F { 	// CGJ
				last := glyph_info_modified_combining_class(&infos[i - 1])
				next := glyph_info_modified_combining_class(&infos[i + 1])
				if next == 0 || last <= next {
					glyph_info_unhide(info)
				}
			}
		}
	}

	// Third round, recompose
	if !all_simple &&
	   buffer.successful &&
	   (mode == .Composed_Diacritics || mode == .Composed_Diacritics_No_Short_Circuit) {
		// As noted in the comment earlier, we don't try to combine
		// ccc=0 chars with their previous Starter.

		count := buffer.len
		starter := 0
		buffer_clear_output(buffer)
		buffer_next_glyph(buffer)
		for buffer.idx < count && buffer.successful {
			// We don't try to compose a non-mark character with it's preceding starter.
			// This is both an optimization to avoid trying to compose every two neighboring
			// glyphs in most scripts AND a desired feature for Hangul.  Apparently Hangul
			// fonts are not designed to mix-and-match pre-composed syllables and Jamo.
			cur := buffer_cur(buffer, 0)
			if cur == nil {
				return false
			}
			composable := glyph_info_is_unicode_mark(cur)
			// If there's anything between the starter and this char, they should have CCC
			// smaller than this character's.
			if composable && starter != buffer.out_len - 1 {
				prev := buffer_prev(buffer)
				if prev == nil {
					return false
				}
				composable = glyph_info_modified_combining_class(prev) < glyph_info_modified_combining_class(cur)
			}
			if composable {
				composed: Codepoint
				has_composed := false
				if out_info := buffer_out_info(buffer); starter < len(out_info) {
					composed, has_composed = ctx.compose(&ctx, out_info[starter].glyph_id, cur.glyph_id)
				}
				if has_composed {
					if glyph_id, mapped := normalize_context_nominal_glyph(&ctx, composed); mapped {
						// Copy to out-ctx.buffer.
						buffer_next_glyph(buffer)
						if !buffer.successful {
							return true
						}

						// Merge and remove the second composable.
						buffer_merge_out_clusters(buffer, starter, buffer.out_len)
						buffer.out_len -= 1

						// Modify starter and carry on.
						flags := buffer.scratch_flags
						if out_info := buffer_out_info(buffer); starter < len(out_info) {
							info := &out_info[starter]
							info.glyph_id = composed
							glyph_info_set_normalizer_glyph_index(info, u32(glyph_id))
							glyph_info_init_unicode_props(info, &flags)
						}
						buffer.scratch_flags = flags

						continue
					}
				}
			}

			// Blocked, or doesn't compose.
			buffer_next_glyph(buffer)

			prev := buffer_prev(buffer)
			if prev == nil {
				return false
			}
			if glyph_info_modified_combining_class(prev) == 0 {
				starter = buffer.out_len - 1
			}
		}

		buffer_sync(buffer)
	}
	return true
}
