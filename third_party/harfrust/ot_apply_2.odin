package mln_third_party_harfrust

// The matchers, the skipping iterator and the apply context's procs. The
// module's types are ot_apply.odin's.

import "base:intrinsics"
import "core:slice"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Value represents glyph id.
@(private)
match_glyph :: proc(env: rawptr, info: ^Glyph_Info, value: u32) -> bool {
	return info.glyph_id == value
}

@(private)
match_always :: proc(env: rawptr, info: ^Glyph_Info, value: u32) -> bool {
	return true
}

@(private)
match_values_get :: #force_inline proc(self: ^Match_Values, index: int) -> u32 {
	if self.width == 0 {
		return u32(index)
	}
	return read_uint(self.bytes, index * self.width, self.width)
}

// Matches the glyphs after the current one with the values of `input`. `ok` is
// false if an index fell outside the buffer; `p_total_component_count` may be
// nil.
@(private)
match_input :: proc(
	ctx: ^Apply_Context,
	input: Match_Values,
	match_func: Match_Func,
	end_position: ^int,
	p_total_component_count: ^u8,
) -> (
	matched: bool,
	ok: bool,
) {
	// This is perhaps the trickiest part of OpenType...  Remarks:
	//
	// - If all components of the ligature were marks, we call this a mark ligature.
	//
	// - If there is no GDEF, and the ligature is NOT a mark ligature, we categorize
	//   it as a ligature glyph.
	//
	// - Ligatures cannot be formed across glyphs attached to different components
	//   of previous ligatures.  Eg. the sequence is LAM,SHADDA,LAM,FATHA,HEH, and
	//   LAM,LAM,HEH form a ligature, leaving SHADDA,FATHA next to eachother.
	//   However, it would be wrong to ligate that SHADDA,FATHA sequence.
	//   There are a couple of exceptions to this:
	//
	//   o If a ligature tries ligating with marks that belong to it itself, go ahead,
	//     assuming that the font designer knows what they are doing (otherwise it can
	//     break Indic stuff when a matra wants to ligate with a conjunct,
	//
	//   o If two marks want to ligate and they belong to different components of the
	//     same ligature glyph, and said ligature glyph is to be ignored according to
	//     mark-filtering rules, then allow.
	//     https://github.com/harfbuzz/harfbuzz/issues/545

	Ligbase :: enum u8 {
		Not_Checked,
		May_Not_Skip,
		May_Skip,
	}

	input := input
	count := input.count + 1

	if count == 1 {
		end_position^ = ctx.buffer.idx + 1
		ctx.match_positions_len = 1
		ctx.match_positions[0] = u32(ctx.buffer.idx)
		if p_total_component_count != nil {
			cur := buffer_cur(ctx.buffer, 0)
			if cur == nil {
				return false, false
			}
			p_total_component_count^ = glyph_info_lig_num_comps(cur)
		}
		return true, true
	}

	if count > MAX_CONTEXT_LENGTH {
		return false, true
	}
	ctx.match_positions_len = count

	iter := skipping_iterator_with_match_fn(ctx, false, match_func)
	if !skipping_iterator_reset(&iter, iter.buffer.idx) {
		buffer_index_failed(iter.buffer)
	}

	cur := buffer_cur(iter.buffer, 0)
	if cur == nil {
		return false, false
	}
	first := cur^
	first_lig_id := glyph_info_lig_id(&first)
	first_lig_comp := glyph_info_lig_comp(&first)
	total_component_count := u8(0)
	ligbase := Ligbase.Not_Checked

	for i in 1 ..< count {
		unsafe_to := 0
		if !skipping_iterator_next(&iter, &unsafe_to, match_values_get(&input, i - 1)) {
			end_position^ = unsafe_to
			return false, true
		}

		skipping_iterator_set_match_position(&iter, i, iter.buf_idx)

		if iter.buf_idx >= len(iter.buffer.info) {
			return false, true
		}
		this := iter.buffer.info[iter.buf_idx]
		this_lig_id := glyph_info_lig_id(&this)
		this_lig_comp := glyph_info_lig_comp(&this)

		if first_lig_id != 0 && first_lig_comp != 0 {
			// If first component was attached to a previous ligature component,
			// all subsequent components should be attached to the same ligature
			// component, otherwise we shouldn't ligate them...
			if first_lig_id != this_lig_id || first_lig_comp != this_lig_comp {
				// ...unless, we are attached to a base ligature and that base
				// ligature is ignorable.
				if ligbase == .Not_Checked {
					out := buffer_out_info(iter.buffer)
					j := iter.buffer.out_len
					found := false
					for j >= 1 && j - 1 < len(out) {
						info := &out[j - 1]
						if glyph_info_lig_id(info) != first_lig_id {
							break
						}
						j -= 1
						if glyph_info_lig_comp(info) == 0 {
							found = true
							break
						}
					}

					// Charge the walk; it repeats for every match attempt.
					buffer_spend_ops(iter.buffer, iter.buffer.out_len - j)

					if found && j < len(out) && skipping_iterator_may_skip(&iter, &out[j]) == .Yes {
						ligbase = .May_Skip
					} else {
						ligbase = .May_Not_Skip
					}
				}

				if ligbase == .May_Not_Skip {
					return false, true
				}
			}
		} else {
			// If first component was NOT attached to a previous ligature component,
			// all subsequent components should also NOT be attached to any ligature
			// component, unless they are attached to the first component itself!
			if this_lig_id != 0 && this_lig_comp != 0 && this_lig_id != first_lig_id {
				return false, true
			}
		}

		total_component_count += glyph_info_lig_num_comps_in_ligation(&this)
	}

	end_position^ = iter.buf_idx + 1

	if p_total_component_count != nil {
		total_component_count += glyph_info_lig_num_comps(&first)
		p_total_component_count^ = total_component_count
	}

	ctx.match_positions[0] = u32(iter.buffer.idx)

	return true, true
}

@(private)
match_backtrack :: proc(
	ctx: ^Apply_Context,
	backtrack: Match_Values,
	match_func: Match_Func,
	match_start: ^int,
) -> bool {
	backtrack := backtrack
	if backtrack.count == 0 {
		match_start^ = buffer_backtrack_len(ctx.buffer)
		return true
	}

	iter := skipping_iterator_with_match_fn(ctx, true, match_func)
	if !skipping_iterator_reset_back(&iter, buffer_backtrack_len(iter.buffer)) {
		buffer_index_failed(iter.buffer)
	}

	for i in 0 ..< backtrack.count {
		unsafe_from := 0
		if !skipping_iterator_prev(&iter, &unsafe_from, match_values_get(&backtrack, i)) {
			match_start^ = unsafe_from
			return false
		}
	}

	match_start^ = iter.buf_idx
	return true
}

@(private)
match_lookahead :: proc(
	ctx: ^Apply_Context,
	lookahead: Match_Values,
	match_func: Match_Func,
	start_index: int,
	end_index: ^int,
) -> bool {
	lookahead := lookahead
	if lookahead.count == 0 {
		end_index^ = start_index
		return true
	}

	// Function should always be called with a non-zero starting index
	// c.f. https://github.com/harfbuzz/rustybuzz/issues/142
	assert(start_index >= 1)
	iter := skipping_iterator_with_match_fn(ctx, true, match_func)
	if !skipping_iterator_reset(&iter, start_index - 1) {
		buffer_index_failed(iter.buffer)
	}

	for i in 0 ..< lookahead.count {
		unsafe_to := 0
		if !skipping_iterator_next(&iter, &unsafe_to, match_values_get(&lookahead, i)) {
			end_index^ = unsafe_to
			return false
		}
	}

	end_index^ = iter.buf_idx + 1
	return true
}

@(private = "file")
matcher_make :: proc(ctx: ^Apply_Context, context_match: bool) -> Matcher {
	return Matcher {
		lookup_props  = ctx.lookup_props,
		// Ignore ZWNJ if we are matching GPOS, or matching GSUB context and asked to.
		ignore_zwnj   = ctx.table_index == .Gpos || (context_match && ctx.auto_zwnj),
		// Ignore ZWJ if we are matching context, or asked to.
		ignore_zwj    = context_match || ctx.auto_zwj,
		// Ignore hidden glyphs (like CGJ) during GPOS.
		ignore_hidden = ctx.table_index == .Gpos,
		mask          = max(u32) if context_match else ctx.lookup_mask,
		// Per syllable matching is only for GSUB.
		per_syllable  = ctx.table_index == .Gsub && ctx.per_syllable,
	}
}

@(private = "file")
matcher_may_match :: proc(self: ^Matcher, info: ^Glyph_Info, glyph_data: u32, match_func: Match_Func) -> May_Match {
	if info.mask & self.mask == 0 {
		return .No
	}

	if match_func.call != nil {
		return .Yes if match_func.call(match_func.env, info, glyph_data) else .No
	}

	return .Maybe
}

@(private = "file")
matcher_may_skip :: #force_inline proc(
	self: ^Matcher,
	info: ^Glyph_Info,
	ot: ^Ot_Data,
	lookup_props: u32,
) -> May_Skip {
	if !check_glyph_property(ot, info, lookup_props) {
		return .Yes
	}

	if glyph_info_is_default_ignorable(info) &&
	   (self.ignore_zwnj || !glyph_info_is_zwnj(info)) &&
	   (self.ignore_zwj || !glyph_info_is_zwj(info)) &&
	   (self.ignore_hidden || !glyph_info_is_hidden(info)) {
		return .Maybe
	}

	return .No
}

@(private = "file")
match_info :: #force_inline proc(
	matcher: ^Matcher,
	info: ^Glyph_Info,
	ot: ^Ot_Data,
	lookup_props: u32,
	glyph_data: u32,
	match_func: Match_Func,
	syllable: u8,
) -> Match_Result {
	// Do not skip glyphs from another syllable.
	if matcher.per_syllable && syllable != 0 && syllable != glyph_info_syllable(info) {
		return .Not_Match
	}

	skip := matcher_may_skip(matcher, info, ot, lookup_props)

	if skip == .Yes {
		return .Skip
	}

	match := matcher_may_match(matcher, info, glyph_data, match_func)

	if match == .Yes || (match == .Maybe && skip == .No) {
		return .Match
	}

	if skip == .No {
		return .Not_Match
	}

	return .Skip
}

// Charges a nonempty run of skipped glyphs.
//
// A work-budget unit stands for roughly a hundred nanoseconds of shaping;
// skipping a glyph costs a few. Charge the run accordingly; short runs are free.
@(private)
spend_skip_ops :: #force_inline proc(buffer: ^Buffer, count: int) {
	assert(count > 0)
	// `buffer_spend_ops` clamps the count to an i32. A run can be longer after
	// GSUB expansion, so subtract in a wider type.
	remaining := intrinsics.saturating_sub(i64(buffer.max_ops), i64(count / 32))
	buffer.max_ops = i32(max(remaining, i64(min(i32))))
	buffer.successful &= buffer.max_ops >= 0
}

// In harfbuzz, skipping iterator works quite differently than it works here. In harfbuzz,
// hb_ot_apply_context contains a skipping iterator that itself contains references to font
// and buffer. Here a new skipping iterator, holding pointers into the apply context, is
// made when needed, and there is no `init` method as there is in harfbuzz.

// An iterator without a match function: a glyph that is not skipped matches
// unless its mask or syllable rules it out.
@(private)
skipping_iterator_make :: proc(ctx: ^Apply_Context, context_match: bool) -> Skipping_Iterator {
	return skipping_iterator_with_match_fn(ctx, context_match, {})
}

// A `match_fn` without `call` is none. The iterator borrows `ctx`, which must
// not move while it lives.
@(private)
skipping_iterator_with_match_fn :: proc(
	ctx: ^Apply_Context,
	context_match: bool,
	match_fn: Match_Func,
) -> Skipping_Iterator {
	matcher := &ctx.context_matcher if context_match else &ctx.matcher
	return Skipping_Iterator {
		buffer = ctx.buffer,
		ot = ctx.layout.ot,
		buf_len = ctx.buffer.len,
		matcher = matcher,
		match_func = match_fn,
		match_positions = &ctx.match_positions,
		lookup_props = matcher.lookup_props,
	}
}

@(private)
skipping_iterator_set_match_position :: proc(self: ^Skipping_Iterator, idx: int, position: int) {
	count := idx + 1
	if count > len(self.match_positions) {
		resize(self.match_positions, count) // within its capacity, `MAX_CONTEXT_LENGTH`
	}

	self.match_positions[idx] = u32(position)
}

// Moves to the next glyph that matches `glyph_data`. When none does, returns
// false and writes the end of the range the failure depended on to `unsafe_to`,
// if it is not nil.
@(private)
skipping_iterator_next :: #force_inline proc(self: ^Skipping_Iterator, unsafe_to: ^int, glyph_data: u32 = 0) -> bool {
	if self.buf_idx < max(self.buf_len - 1, 0) {
		start := self.buf_idx
		self.buf_idx += 1
		switch skipping_iterator_match_at(self, self.buf_idx, glyph_data) {
		case .Match:
			return true
		case .Not_Match:
		case .Skip:
			return skipping_iterator_next_slow(self, start, unsafe_to, glyph_data)
		}
	}
	if unsafe_to != nil {
		unsafe_to^ = self.buf_idx + 1
	}
	return false
}

// Entered after the first skip. Finishes the walk before charging it, as the
// callers stop repeated walks once `successful` clears. Kept out of line, so
// that budget writes stay out of the common first-candidate path.
@(private = "file")
skipping_iterator_next_slow :: #force_no_inline proc(
	self: ^Skipping_Iterator,
	start: int,
	unsafe_to: ^int,
	glyph_data: u32,
) -> bool {
	stop := max(self.buf_len - 1, 0)
	walk: for self.buf_idx < stop {
		self.buf_idx += 1
		switch skipping_iterator_match_at(self, self.buf_idx, glyph_data) {
		case .Match:
			spend_skip_ops(self.buffer, self.buf_idx - start - 1)
			return true
		case .Not_Match:
			spend_skip_ops(self.buffer, self.buf_idx - start - 1)
			if unsafe_to != nil {
				unsafe_to^ = self.buf_idx + 1
			}
			return false
		case .Skip:
			continue walk
		}
	}
	spend_skip_ops(self.buffer, self.buf_idx - start)
	if unsafe_to != nil {
		unsafe_to^ = self.buf_idx + 1
	}
	return false
}

// Moves to the previous glyph of the output that matches `glyph_data`. When
// none does, returns false and writes the start of the range the failure
// depended on to `unsafe_from`, if it is not nil.
@(private)
skipping_iterator_prev :: #force_inline proc(
	self: ^Skipping_Iterator,
	unsafe_from: ^int,
	glyph_data: u32 = 0,
) -> bool {
	if self.buf_idx > 0 {
		start := self.buf_idx
		self.buf_idx -= 1
		switch skipping_iterator_match_back_at(self, self.buf_idx, glyph_data) {
		case .Match:
			return true
		case .Not_Match:
			if unsafe_from != nil {
				unsafe_from^ = max(self.buf_idx, 1) - 1
			}
			return false
		case .Skip:
			return skipping_iterator_prev_slow(self, start, unsafe_from, glyph_data)
		}
	}
	if unsafe_from != nil {
		unsafe_from^ = 0
	}
	return false
}

// As `skipping_iterator_next_slow`.
@(private = "file")
skipping_iterator_prev_slow :: #force_no_inline proc(
	self: ^Skipping_Iterator,
	start: int,
	unsafe_from: ^int,
	glyph_data: u32,
) -> bool {
	walk: for self.buf_idx > 0 {
		self.buf_idx -= 1
		switch skipping_iterator_match_back_at(self, self.buf_idx, glyph_data) {
		case .Match:
			spend_skip_ops(self.buffer, start - self.buf_idx - 1)
			return true
		case .Not_Match:
			spend_skip_ops(self.buffer, start - self.buf_idx - 1)
			if unsafe_from != nil {
				unsafe_from^ = max(self.buf_idx, 1) - 1
			}
			return false
		case .Skip:
			continue walk
		}
	}
	spend_skip_ops(self.buffer, start - self.buf_idx)
	if unsafe_from != nil {
		unsafe_from^ = 0
	}
	return false
}

@(private = "file")
skipping_iterator_match_back_at :: #force_inline proc(
	self: ^Skipping_Iterator,
	idx: int,
	glyph_data: u32,
) -> Match_Result {
	// A position outside the output ends the search without charging it.
	out_info := buffer_out_info(self.buffer)
	if idx >= len(out_info) {
		return .Not_Match
	}
	return match_info(
		self.matcher,
		&out_info[idx],
		self.ot,
		self.lookup_props,
		glyph_data,
		self.match_func,
		self.syllable,
	)
}

@(private)
skipping_iterator_reset :: proc(self: ^Skipping_Iterator, start_index: int) -> (ok: bool) {
	// For GSUB forward iterator
	self.buf_idx = start_index
	self.buf_len = self.buffer.len
	cur := buffer_cur(self.buffer, 0)
	if cur == nil {
		return false
	}
	self.syllable = glyph_info_syllable(cur)
	return true
}

@(private)
skipping_iterator_reset_back :: proc(self: ^Skipping_Iterator, start_index: int) -> (ok: bool) {
	// For GSUB backward iterator
	self.buf_idx = start_index
	cur := buffer_cur(self.buffer, 0)
	if cur == nil {
		return false
	}
	self.syllable = glyph_info_syllable(cur)
	return true
}

@(private)
skipping_iterator_reset_fast :: proc(self: ^Skipping_Iterator, start_index: int) {
	// Doesn't set end or syllable. Used by GPOS which doesn't care / change.
	self.buf_idx = start_index
}

@(private)
skipping_iterator_may_skip :: proc(self: ^Skipping_Iterator, info: ^Glyph_Info) -> May_Skip {
	return matcher_may_skip(self.matcher, info, self.ot, self.lookup_props)
}

@(private)
skipping_iterator_match_at :: #force_inline proc(self: ^Skipping_Iterator, idx: int, glyph_data: u32) -> Match_Result {
	// A position outside the buffer never matches.
	if idx < 0 || idx >= len(self.buffer.info) {
		return .Not_Match
	}
	return match_info(
		self.matcher,
		&self.buffer.info[idx],
		self.ot,
		self.lookup_props,
		glyph_data,
		self.match_func,
		self.syllable,
	)
}

// Applies the nested lookups of a matched (chain) context at the positions
// in `ctx.match_positions`.
@(private)
apply_lookup :: proc(
	ctx: ^Apply_Context,
	input_len: int,
	match_end: int,
	lookups: []read_fonts.Sequence_Lookup_Record,
) {
	count := input_len + 1

	assert(count <= len(ctx.match_positions))

	// All positions are distance from beginning of *output* buffer.
	// Adjust.
	end: int
	{
		backtrack_len := buffer_backtrack_len(ctx.buffer)
		delta := backtrack_len - ctx.buffer.idx

		// Convert positions to new indexing.
		for j in 0 ..< count {
			ctx.match_positions[j] = u32(int(ctx.match_positions[j]) + delta)
		}

		end = backtrack_len + match_end - ctx.buffer.idx
	}

	for record in lookups {
		if !ctx.buffer.successful {
			break
		}

		// A record that recurses is charged by `apply_context_recurse`; the ones
		// skipped below are charged here, as a rule can carry up to 65535 of them.
		idx := int(read_fonts.sequence_lookup_record_sequence_index(record))
		if idx >= count {
			buffer_charge_ops(ctx.buffer, 1)
			continue
		}

		orig_len := buffer_backtrack_len(ctx.buffer) + buffer_lookahead_len(ctx.buffer)

		// This can happen if earlier recursed lookups deleted many entries.
		if int(ctx.match_positions[idx]) >= orig_len {
			buffer_charge_ops(ctx.buffer, 1)
			continue
		}

		if !buffer_move_to(ctx.buffer, int(ctx.match_positions[idx])) {
			break
		}

		if ctx.buffer.max_ops <= 0 {
			break
		}

		if !apply_context_recurse(ctx, read_fonts.sequence_lookup_record_lookup_list_index(record)) {
			continue
		}

		new_len := buffer_backtrack_len(ctx.buffer) + buffer_lookahead_len(ctx.buffer)
		delta := new_len - orig_len
		if delta == 0 {
			continue
		}

		// Recursed lookup changed buffer len.  Adjust.
		//
		// TODO:
		//
		// Right now, if buffer length increased by n, we assume n new glyphs
		// were added right after the current position, and if buffer length
		// was decreased by n, we assume n match positions after the current
		// one where removed.  The former (buffer length increased) case is
		// fine, but the decrease case can be improved in at least two ways,
		// both of which are significant:
		//
		//   - If recursed-to lookup is MultipleSubst and buffer length
		//     decreased, then it's current match position that was deleted,
		//     NOT the one after it.
		//
		//   - If buffer length was decreased by n, it does not necessarily
		//     mean that n match positions where removed, as there recursed-to
		//     lookup might had a different LookupFlag.  Here's a constructed
		//     case of that:
		//     https://github.com/harfbuzz/harfbuzz/discussions/3538
		//
		// It should be possible to construct tests for both of these cases.

		end += delta
		if end < int(ctx.match_positions[idx]) {
			// End might end up being smaller than match_positions[idx] if the recursed
			// lookup ended up removing many items.
			// Just never rewind end beyond start of current position, since that is
			// not possible in the recursed lookup.  Also adjust delta as such.
			//
			// https://bugs.chromium.org/p/chromium/issues/detail?id=659496
			// https://github.com/harfbuzz/harfbuzz/issues/1611
			//
			delta += int(ctx.match_positions[idx]) - end
			end = int(ctx.match_positions[idx])
		}

		// next now is the position after the recursed lookup.
		next := idx + 1

		if delta > 0 {
			if delta + count > MAX_CONTEXT_LENGTH {
				break
			}

			if delta + count > len(ctx.match_positions) {
				resize(&ctx.match_positions, delta + count) // within its capacity, `MAX_CONTEXT_LENGTH`
			}
		} else {
			// NOTE: delta is non-positive.
			delta = max(delta, next - count)
			next -= delta
		}

		// Shift!
		copy(ctx.match_positions[next + delta:], ctx.match_positions[next:count])
		next += delta
		count += delta
		ctx.match_positions_len = count

		// Fill in new entries.
		for j in idx + 1 ..< next {
			ctx.match_positions[j] = ctx.match_positions[j - 1] + 1
		}

		// And fixup the rest.
		for next < count {
			ctx.match_positions[next] = u32(int(ctx.match_positions[next]) + delta)
			next += 1
		}
	}

	assert(end >= 0) // `match_end` lies past the current glyph, so the clamp above keeps `end` in the buffer.
	buffer_move_to(ctx.buffer, end)
}

@(private)
rule_set_digest_full :: proc() -> Rule_Set_Digest {
	return max(Rule_Set_Digest)
}

@(private)
rule_set_digest_add :: proc(self: ^Rule_Set_Digest, value: u32) {
	self^ |= 1 << (value & 63)
}

@(private)
rule_set_digest_is_full :: proc(self: Rule_Set_Digest) -> bool {
	return self == max(Rule_Set_Digest)
}

@(private)
rule_set_digest_may_have :: proc(self: Rule_Set_Digest, value: u32) -> bool {
	return self & (1 << (value & 63)) != 0
}

// Charges `count` lookups, subtables, rules or ligatures about to be examined.
// Returns false once the operations are spent.
@(private)
would_apply_context_charge :: proc(self: ^Would_Apply_Context, count: int) -> bool {
	self.max_ops^ = intrinsics.saturating_sub(self.max_ops^, i32(min(count, int(max(i32)))))
	return self.max_ops^ >= 0
}

@(private = "file")
match_properties_mark :: proc(ot: ^Ot_Data, info: ^Glyph_Info, glyph_props: u16, match_props: u32) -> bool {
	// If using mark filtering sets, the high short of
	// match_props has the set index.
	if u16(match_props) & LOOKUP_FLAGS_USE_MARK_FILTERING_SET != 0 {
		set_index := u16(match_props >> 16)
		return ot_data_is_mark_glyph(ot, u32(glyph_info_as_glyph(info)), set_index)
	}

	// The second byte of match_props has the meaning
	// "ignore marks of attachment type different than
	// the attachment type specified."
	if u16(match_props) & LOOKUP_FLAGS_MARK_ATTACHMENT_TYPE_MASK != 0 {
		return(
			u16(match_props) & LOOKUP_FLAGS_MARK_ATTACHMENT_TYPE_MASK ==
			glyph_props & LOOKUP_FLAGS_MARK_ATTACHMENT_TYPE_MASK \
		)
	}

	return true
}

@(private)
check_glyph_property :: #force_inline proc(ot: ^Ot_Data, info: ^Glyph_Info, match_props: u32) -> bool {
	glyph_props := glyph_info_glyph_props(info)

	// Not covered, if, for example, glyph class is ligature and
	// match_props has LOOKUP_FLAGS_IGNORE_LIGATURES
	if glyph_props & u16(match_props) & LOOKUP_FLAGS_IGNORE_FLAGS != 0 {
		return false
	}

	if glyph_props & (transmute(u16)Glyph_Props_Flags{.Mark}) != 0 {
		return match_properties_mark(ot, info, glyph_props, match_props)
	}

	return true
}

// Borrows `buffer` and what `layout` points at. The match positions are on
// the temp allocator, so there is nothing to destroy.
@(private)
apply_context_make :: proc(
	table_index: Layout_Table_Kind,
	layout: Layout_Data,
	scale: Scale,
	buffer: ^Buffer,
) -> Apply_Context {
	return Apply_Context {
		table_index        = table_index,
		layout             = layout,
		scale              = scale,
		buffer             = buffer,
		lookup_mask        = 1,
		lookup_index       = max(u16),
		lookup_props       = max(u32),
		nesting_level_left = MAX_NESTING_LEVEL,
		auto_zwnj          = true,
		auto_zwj           = true,
		random_state       = 1,
		last_base          = -1,
		// Room for the longest sequence `match_input` and `apply_lookup` keep.
		match_positions    = make(Match_Positions, 1, MAX_CONTEXT_LENGTH, context.temp_allocator),
	}
}

@(private)
apply_context_scale_x :: #force_inline proc(self: ^Apply_Context, value: f32) -> i32 {
	return scale_x_f(&self.scale, value)
}

@(private)
apply_context_scale_y :: #force_inline proc(self: ^Apply_Context, value: f32) -> i32 {
	return scale_y_f(&self.scale, value)
}

@(private)
apply_context_random_number :: proc(self: ^Apply_Context) -> u32 {
	// http://www.cplusplus.com/reference/random/minstd_rand/
	self.random_state = self.random_state * 48271 % u32(max(i32))
	return self.random_state
}

@(private)
apply_context_set_lookup_mask :: proc(self: ^Apply_Context, mask: Mask) {
	self.lookup_mask = mask
	self.last_base = -1
	self.last_base_until = 0
}

@(private)
apply_context_update_matchers :: proc(self: ^Apply_Context) {
	self.matcher = matcher_make(self, false)
	self.context_matcher = matcher_make(self, true)
}

// Applies another lookup of the same table at the current glyph, keeping this
// lookup's state. `ok` is false if nothing applied, or the nesting or operation
// budget ran out (which marks the buffer unsuccessful).
@(private)
apply_context_recurse :: proc(self: ^Apply_Context, sub_lookup_index: u16) -> (ok: bool) {
	if self.nesting_level_left == 0 {
		self.buffer.successful = false
		return false
	}

	self.buffer.max_ops -= 1
	if self.buffer.max_ops < 0 {
		self.buffer.successful = false
		return false
	}

	self.nesting_level_left -= 1
	saved_props := self.lookup_props
	saved_index := self.lookup_index

	// The nested lookup never reads our match positions, so save by moving them
	// out rather than cloning. The replacement must keep the len >= 1 invariant
	// (match_input's count == 1 fast path writes match_positions[0] without
	// resizing). It lives on this proc's stack: a font may recurse millions of
	// times before the temp allocator is freed.
	storage: [MAX_CONTEXT_LENGTH]u32
	saved_match_positions := self.match_positions
	self.match_positions = slice.into_dynamic(storage[:])
	resize(&self.match_positions, 1)
	saved_match_positions_len := self.match_positions_len

	self.lookup_index = sub_lookup_index
	if lookup := ot_data_lookup(self.layout.ot, self.table_index, sub_lookup_index); lookup != nil {
		self.lookup_props = lookup.props
		apply_context_update_matchers(self)
		ok = lookup.walk(lookup, self, false)
	}
	self.lookup_props = saved_props
	self.lookup_index = saved_index
	apply_context_update_matchers(self)
	self.match_positions = saved_match_positions
	self.match_positions_len = saved_match_positions_len
	self.nesting_level_left += 1
	return ok
}

@(private = "file")
apply_context_set_glyph_class :: proc(
	self: ^Apply_Context,
	glyph_id: font_types.Glyph_Id,
	class_guess: Glyph_Props_Flags,
	ligature: bool,
	component: bool,
) -> (
	ok: bool,
) {
	set_digest_add(&self.buffer.digest, u32(glyph_id))

	cur := buffer_cur(self.buffer, 0)
	if cur == nil {
		return false
	}
	if syllable, has_syllable := self.new_syllables.?; has_syllable {
		glyph_info_set_syllable(cur, syllable)
	}
	props := glyph_info_glyph_props(cur)

	props |= transmute(u16)Glyph_Props_Flags{.Substituted}

	if ligature {
		props |= transmute(u16)Glyph_Props_Flags{.Ligated}
		// In the only place that the MULTIPLIED bit is used, Uniscribe
		// seems to only care about the "last" transformation between
		// Ligature and Multiple substitutions.  Ie. if you ligate, expand,
		// and ligate again, it forgives the multiplication and acts as
		// if only ligation happened.  As such, clear MULTIPLIED bit.
		props &~= transmute(u16)Glyph_Props_Flags{.Multiplied}
	}

	if component {
		props |= transmute(u16)Glyph_Props_Flags{.Multiplied}
	}

	if ot_data_has_glyph_classes(self.layout.ot) {
		props &= transmute(u16)GLYPH_PROPS_FLAGS_PRESERVE
		glyph_info_set_glyph_props(cur, props | ot_data_glyph_props(self.layout.ot, glyph_id))
	} else if class_guess != {} {
		props &= transmute(u16)GLYPH_PROPS_FLAGS_PRESERVE
		glyph_info_set_glyph_props(cur, props | transmute(u16)class_guess)
	} else {
		glyph_info_set_glyph_props(cur, props)
	}
	return true
}

@(private)
apply_context_replace_glyph :: proc(self: ^Apply_Context, glyph_id: font_types.Glyph_Id) {
	if !apply_context_set_glyph_class(self, glyph_id, {}, false, false) {
		buffer_index_failed(self.buffer)
	}
	buffer_replace_glyph(self.buffer, u32(glyph_id))
}

@(private)
apply_context_replace_glyph_inplace :: proc(self: ^Apply_Context, glyph_id: font_types.Glyph_Id) -> (ok: bool) {
	if !apply_context_set_glyph_class(self, glyph_id, {}, false, false) {
		buffer_index_failed(self.buffer)
	}
	cur := buffer_cur(self.buffer, 0)
	if cur == nil {
		return false
	}
	cur.glyph_id = u32(glyph_id)
	return true
}

@(private)
apply_context_replace_glyph_with_ligature :: proc(
	self: ^Apply_Context,
	glyph_id: font_types.Glyph_Id,
	class_guess: Glyph_Props_Flags,
) {
	if !apply_context_set_glyph_class(self, glyph_id, class_guess, true, false) {
		buffer_index_failed(self.buffer)
	}
	buffer_replace_glyph(self.buffer, u32(glyph_id))
}

@(private)
apply_context_output_glyph_for_component :: proc(
	self: ^Apply_Context,
	glyph_id: font_types.Glyph_Id,
	class_guess: Glyph_Props_Flags,
) {
	if !apply_context_set_glyph_class(self, glyph_id, class_guess, false, true) {
		buffer_index_failed(self.buffer)
	}
	buffer_output_glyph(self.buffer, u32(glyph_id))
}

// Replaces a matched sequence with the ligature `lig_glyph`. `count` and
// `match_end` include the first glyph.
@(private)
ligate_input :: proc(
	ctx: ^Apply_Context,
	// Including the first glyph
	count: int,
	// Including the first glyph
	match_end: int,
	total_component_count: u8,
	lig_glyph: font_types.Glyph_Id,
) -> (
	ok: bool,
) {
	// - If a base and one or more marks ligate, consider that as a base, NOT
	//   ligature, such that all following marks can still attach to it.
	//   https://github.com/harfbuzz/harfbuzz/issues/1109
	//
	// - If all components of the ligature were marks, we call this a mark ligature.
	//   If it *is* a mark ligature, we don't allocate a new ligature id, and leave
	//   the ligature to keep its old ligature id.  This will allow it to attach to
	//   a base ligature in GPOS.  Eg. if the sequence is: LAM,LAM,SHADDA,FATHA,HEH,
	//   and LAM,LAM,HEH for a ligature, they will leave SHADDA and FATHA with a
	//   ligature id and component value of 2.  Then if SHADDA,FATHA form a ligature
	//   later, we don't want them to lose their ligature id/component, otherwise
	//   GPOS will fail to correctly position the mark ligature on top of the
	//   LAM,LAM,HEH ligature.  See:
	//     https://bugzilla.gnome.org/show_bug.cgi?id=676343
	//
	// - If a ligature is formed of components that some of which are also ligatures
	//   themselves, and those ligature components had marks attached to *their*
	//   components, we have to attach the marks to the new ligature component
	//   positions!  Now *that*'s tricky!  And these marks may be following the
	//   last component of the whole sequence, so we should loop forward looking
	//   for them and update them.
	//
	//   Eg. the sequence is LAM,LAM,SHADDA,FATHA,HEH, and the font first forms a
	//   'calt' ligature of LAM,HEH, leaving the SHADDA and FATHA with a ligature
	//   id and component == 1.  Now, during 'liga', the LAM and the LAM-HEH ligature
	//   form a LAM-LAM-HEH ligature.  We need to reassign the SHADDA and FATHA to
	//   the new ligature with a component value of 2.
	//
	//   This in fact happened to a font...  See:
	//   https://bugzilla.gnome.org/show_bug.cgi?id=437633

	// Classify the matched glyphs before touching the buffer, so a bad match
	// position leaves it unchanged.
	infos := ctx.buffer.info[:]
	if int(ctx.match_positions[0]) >= len(infos) {
		return false
	}
	first_info := &infos[ctx.match_positions[0]]
	is_base_ligature := glyph_info_is_base_glyph(first_info)
	is_mark_ligature := glyph_info_is_mark(first_info)
	for i in 1 ..< count {
		if int(ctx.match_positions[i]) >= len(infos) {
			return false
		}
		if !glyph_info_is_mark(&infos[ctx.match_positions[i]]) {
			is_base_ligature = false
			is_mark_ligature = false
		}
	}

	buffer_merge_clusters(ctx.buffer, ctx.buffer.idx, match_end)

	is_ligature := !is_base_ligature && !is_mark_ligature
	class := Glyph_Props_Flags{.Ligature} if is_ligature else {}
	lig_id := buffer_allocate_lig_id(ctx.buffer) if is_ligature else 0
	first := buffer_cur(ctx.buffer, 0)
	if first == nil {
		return false
	}
	last_lig_id := glyph_info_lig_id(first)
	last_num_comps := glyph_info_lig_num_comps(first)
	comps_so_far := last_num_comps

	if is_ligature {
		glyph_info_set_lig_props_for_ligature(first, lig_id, total_component_count)
		if glyph_info_general_category(first) == GENERAL_CATEGORY_NON_SPACING_MARK {
			glyph_info_set_general_category(first, GENERAL_CATEGORY_OTHER_LETTER)
		}
	}

	apply_context_replace_glyph_with_ligature(ctx, lig_glyph, class)

	for i in 1 ..< count {
		for ctx.buffer.idx < int(ctx.match_positions[i]) && ctx.buffer.successful {
			if is_ligature {
				cur := buffer_cur(ctx.buffer, 0)
				if cur == nil {
					return false
				}
				this_comp := glyph_info_lig_comp(cur)
				if this_comp == 0 {
					this_comp = last_num_comps
				}
				// c.f. https://github.com/harfbuzz/rustybuzz/issues/142
				// `comps_so_far` may be less than `last_num_comps`: a font that
				// ligates ligatures of many components wraps the count past
				// 255, and the subtraction wraps it back.
				new_lig_comp := comps_so_far - last_num_comps + min(this_comp, last_num_comps)
				glyph_info_set_lig_props_for_mark(cur, lig_id, new_lig_comp)
			}
			buffer_next_glyph(ctx.buffer)
		}

		cur := buffer_cur(ctx.buffer, 0)
		if cur == nil {
			return false
		}
		last_lig_id = glyph_info_lig_id(cur)
		last_num_comps = glyph_info_lig_num_comps_in_ligation(cur)
		comps_so_far += last_num_comps

		// Skip the base glyph.
		ctx.buffer.idx += 1
	}

	if !is_mark_ligature && last_lig_id != 0 {
		// Re-adjust components for any marks following.
		slice_ := buffer_info_slice(ctx.buffer)
		walked := 0
		for &info in slice_[min(ctx.buffer.idx, len(slice_)):] {
			if last_lig_id != glyph_info_lig_id(&info) {
				break
			}
			walked += 1

			this_comp := glyph_info_lig_comp(&info)
			if this_comp == 0 {
				break
			}

			// Wraps as above.
			new_lig_comp := comps_so_far - last_num_comps + min(this_comp, last_num_comps)
			glyph_info_set_lig_props_for_mark(&info, lig_id, new_lig_comp)
		}
		// The marks are rewritten again by the next ligation, so a run of
		// ligatures over the same marks is quadratic; charge the walk once.
		buffer_charge_ops(ctx.buffer, walked)
	}

	return true
}
