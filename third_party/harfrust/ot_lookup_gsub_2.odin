package mln_third_party_harfrust

// Building and applying the substitution subtables of ot_lookup_gsub.odin.
//
// Each kind serves the original format and its extended counterpart, which
// differ only in the widths of glyph IDs and offsets. A subtable borrows from
// the font its table was read from. `ok` of an `_apply` is false if the
// subtable did not apply.

import "base:intrinsics"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The count of 16 bits at `offset` of `data`; `ok` is false if it is out of
// bounds.
@(private)
read_count :: #force_inline proc(data: read_fonts.Font_Data, offset: int) -> (count: int, ok: bool) {
	value, err := read_fonts.font_data_read_at(data, u16, offset)
	return int(value), err == nil
}

// A count of 16 bits followed by that many glyph IDs of `width` bytes, as
// in a sequence or alternate set.
@(private = "file")
counted_glyphs :: proc(data: read_fonts.Font_Data, width: int) -> (glyphs: Uints, ok: bool) {
	count := read_count(data, 0) or_return
	return uints_at(data, 2, count, width)
}

@(private)
single_subst1_make :: proc(table: ^read_fonts.Single_Subst_Format1) -> (value: Single_Subst1, ok: bool) {
	return Single_Subst1{delta = i32(read_fonts.single_subst_format1_delta_glyph_id(table)), mask = 0xffff}, true
}

@(private)
single_subst1_make_wide :: proc(table: ^read_fonts.Single_Subst_Format3) -> (value: Single_Subst1, ok: bool) {
	return Single_Subst1 {
			delta = font_types.int24_to_i32(read_fonts.single_subst_format3_delta_glyph_id(table)),
			mask = 0xff_ffff,
		},
		true
}

@(private)
single_subst1_apply :: proc(self: ^Single_Subst1, ctx: ^Apply_Context, _index: u32) -> (ok: bool) {
	cur := buffer_cur(ctx.buffer, 0)
	if cur == nil {
		return false
	}
	glyph := cur.glyph_id
	substitute := (glyph + u32(self.delta)) & self.mask
	apply_context_replace_glyph(ctx, font_types.Glyph_Id(substitute))
	return true
}

// impl(SubtableDigests)
@(private)
single_subst1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Single_Subst1 {
	return false
}

// impl(SubtableDigests)
@(private)
single_subst1_digest_second :: proc(self: ^Single_Subst1, _budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
single_subst1_cache_cost :: proc(self: ^Single_Subst1) -> u32 {
	return 0
}

@(private)
single_subst2_make :: proc(table: ^read_fonts.Single_Subst_Format2) -> (value: Single_Subst2, ok: bool) {
	range := read_fonts.single_subst_format2_substitute_glyph_ids_byte_range(table)
	value.substitutes = uints_make(read_fonts.single_subst_format2_offset_data(table), range, GSUB_NARROW) or_return
	return value, true
}

@(private)
single_subst2_make_wide :: proc(table: ^read_fonts.Single_Subst_Format4) -> (value: Single_Subst2, ok: bool) {
	range := read_fonts.single_subst_format4_substitute_glyph_ids_byte_range(table)
	value.substitutes = uints_make(read_fonts.single_subst_format4_offset_data(table), range, GSUB_WIDE) or_return
	return value, true
}

@(private)
single_subst2_apply :: proc(self: ^Single_Subst2, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	substitute := uints_get(&self.substitutes, int(index)) or_return
	apply_context_replace_glyph(ctx, font_types.Glyph_Id(substitute))
	return true
}

// impl(SubtableDigests)
@(private)
single_subst2_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Single_Subst2 {
	return false
}

// impl(SubtableDigests)
@(private)
single_subst2_digest_second :: proc(self: ^Single_Subst2, _budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
single_subst2_cache_cost :: proc(self: ^Single_Subst2) -> u32 {
	return 0
}

@(private)
multiple_subst1_make :: proc(table: ^read_fonts.Multiple_Subst_Format1) -> (value: Multiple_Subst1, ok: bool) {
	range := read_fonts.multiple_subst_format1_sequence_offsets_byte_range(table)
	return Multiple_Subst1 {
			sequences = offsets_make(read_fonts.multiple_subst_format1_offset_data(table), range, GSUB_NARROW),
			glyph_width = GSUB_NARROW,
		},
		true
}

@(private)
multiple_subst1_make_wide :: proc(table: ^read_fonts.Multiple_Subst_Format2) -> (value: Multiple_Subst1, ok: bool) {
	range := read_fonts.multiple_subst_format2_sequence_offsets_byte_range(table)
	return Multiple_Subst1 {
			sequences = offsets_make(read_fonts.multiple_subst_format2_offset_data(table), range, GSUB_WIDE),
			glyph_width = GSUB_WIDE,
		},
		true
}

@(private)
multiple_subst1_apply :: proc(self: ^Multiple_Subst1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	data := offsets_data(&self.sequences, int(index)) or_return
	substitutes := counted_glyphs(data, int(self.glyph_width)) or_return
	switch uints_len(&substitutes) {
	// The spec disallows empty sequences, but Uniscribe deletes the glyph.
	// https://github.com/harfbuzz/harfbuzz/issues/253
	case 0:
		buffer_delete_glyph(ctx.buffer)
	// A single substitute is an in-place replacement, not a multiplication.
	case 1:
		substitute := uints_first(&substitutes) or_return
		apply_context_replace_glyph(ctx, font_types.Glyph_Id(substitute))
	case:
		cur := buffer_cur(ctx.buffer, 0)
		if cur == nil {
			return false
		}
		class := Glyph_Props_Flags{.Base_Glyph} if glyph_info_is_ligature(cur) else {}
		lig_id := glyph_info_lig_id(cur)
		it := uints_iter(&substitutes)
		component := 0
		for substitute in uints_iter_next(&it) {
			// Leave a glyph attached to a ligature as it is.
			// https://github.com/harfbuzz/harfbuzz/issues/3069
			if lig_id == 0 {
				info := buffer_cur(ctx.buffer, 0)
				if info == nil {
					return false
				}
				// The component is stored in four bits.
				glyph_info_set_lig_props_for_component(info, u8(component & 0xff))
			}
			apply_context_output_glyph_for_component(ctx, font_types.Glyph_Id(substitute), class)
			component += 1
		}
		buffer_skip_glyph(ctx.buffer)
	}
	return true
}

// impl(SubtableDigests)
@(private)
multiple_subst1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Multiple_Subst1 {
	return false
}

// impl(SubtableDigests)
@(private)
multiple_subst1_digest_second :: proc(
	self: ^Multiple_Subst1,
	_budget: ^Budget,
) -> (
	digest: Set_Digest,
	err: Exhausted,
) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
multiple_subst1_cache_cost :: proc(self: ^Multiple_Subst1) -> u32 {
	return 0
}

@(private)
alternate_subst1_make :: proc(table: ^read_fonts.Alternate_Subst_Format1) -> (value: Alternate_Subst1, ok: bool) {
	range := read_fonts.alternate_subst_format1_alternate_set_offsets_byte_range(table)
	return Alternate_Subst1 {
			alternate_sets = offsets_make(read_fonts.alternate_subst_format1_offset_data(table), range, GSUB_NARROW),
			glyph_width = GSUB_NARROW,
		},
		true
}

@(private)
alternate_subst1_make_wide :: proc(table: ^read_fonts.Alternate_Subst_Format2) -> (value: Alternate_Subst1, ok: bool) {
	range := read_fonts.alternate_subst_format2_alternate_set_offsets_byte_range(table)
	return Alternate_Subst1 {
			alternate_sets = offsets_make(read_fonts.alternate_subst_format2_offset_data(table), range, GSUB_WIDE),
			glyph_width = GSUB_WIDE,
		},
		true
}

@(private)
alternate_subst1_apply :: proc(self: ^Alternate_Subst1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	data := offsets_data(&self.alternate_sets, int(index)) or_return
	alternates := counted_glyphs(data, int(self.glyph_width)) or_return
	return apply_alternate_set(ctx, &alternates)
}

// impl(SubtableDigests)
@(private)
alternate_subst1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Alternate_Subst1 {
	return false
}

// impl(SubtableDigests)
@(private)
alternate_subst1_digest_second :: proc(
	self: ^Alternate_Subst1,
	_budget: ^Budget,
) -> (
	digest: Set_Digest,
	err: Exhausted,
) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
alternate_subst1_cache_cost :: proc(self: ^Alternate_Subst1) -> u32 {
	return 0
}

@(private = "file")
apply_alternate_set :: proc(ctx: ^Apply_Context, alternates: ^Uints) -> (ok: bool) {
	if uints_is_empty(alternates) {
		return false
	}
	cur := buffer_cur(ctx.buffer, 0)
	if cur == nil {
		return false
	}
	glyph_mask := cur.mask
	lookup_mask := ctx.lookup_mask
	// This breaks if two features enable the lookup together.
	alt_index := (lookup_mask & glyph_mask) >> intrinsics.count_trailing_zeros(lookup_mask)
	// The maximum value picks a random alternate under the `rand` feature.
	if alt_index == OT_MAP_MAX_VALUE && ctx.random {
		// Changing the random state makes every position unsafe to break.
		buffer_unsafe_to_break(ctx.buffer, 0, ctx.buffer.len)
		alt_index = apply_context_random_number(ctx) % u32(uints_len(alternates)) + 1
	}
	if alt_index == 0 || alt_index > u32(max(u16)) {
		return false
	}
	substitute := uints_get(alternates, int(alt_index - 1)) or_return
	apply_context_replace_glyph(ctx, font_types.Glyph_Id(substitute))
	return true
}

// Reads a ligature; `ok` is false if it is truncated.
@(private = "file")
ligature_read :: #force_inline proc($W: int, data: read_fonts.Font_Data) -> (ligature: Ligature(W), ok: bool) {
	glyph := read_be(W, data.bytes, 0) or_return
	count := read_count(data, W) or_return
	components := values_at(W, data, W + 2, max(count - 1, 0)) or_return
	return Ligature(W){glyph = glyph, components = components}, true
}

@(private = "file")
ligature_set_read :: #force_inline proc($W: int, data: read_fonts.Font_Data) -> (set: Ligature_Set(W), ok: bool) {
	count := read_count(data, 0) or_return
	offsets := values_at(W, data, 2, count) or_return
	return Ligature_Set(W){data = data, offsets = offsets}, true
}

@(private = "file")
ligature_set_len :: proc(self: ^Ligature_Set($W)) -> int {
	return values_len(&self.offsets)
}

// The readable ligatures of a set, in order; a null offset is skipped.
@(private = "file")
Ligature_Set_Iter :: struct($W: int) {
	set:   ^Ligature_Set(W), // Borrowed: valid for the loop.
	index: int,
}

@(private = "file")
ligature_set_iter :: #force_inline proc(self: ^Ligature_Set($W)) -> Ligature_Set_Iter(W) {
	return {set = self}
}

@(private = "file")
ligature_set_iter_next :: #force_inline proc(it: ^Ligature_Set_Iter($W)) -> (ligature: Ligature(W), ok: bool) {
	for it.index < ligature_set_len(it.set) {
		offset, _ := values_get(&it.set.offsets, it.index)
		it.index += 1
		if offset == 0 {
			continue
		}
		data := read_fonts.font_data_split_off(it.set.data, int(offset)) or_continue
		ligature = ligature_read(W, data) or_continue
		return ligature, true
	}
	return {}, false
}

@(private)
ligature_subst1_make :: proc(
	table: ^read_fonts.Ligature_Subst_Format1,
	budget: ^Budget,
) -> (
	value: Ligature_Subst1,
	err: Exhausted,
) {
	range := read_fonts.ligature_subst_format1_ligature_set_offsets_byte_range(table)
	return ligature_subst1_from_sets(
		offsets_make(read_fonts.ligature_subst_format1_offset_data(table), range, GSUB_NARROW),
		GSUB_NARROW,
		budget,
	)
}

@(private)
ligature_subst1_make_wide :: proc(
	table: ^read_fonts.Ligature_Subst_Format2,
	budget: ^Budget,
) -> (
	value: Ligature_Subst1,
	err: Exhausted,
) {
	range := read_fonts.ligature_subst_format2_ligature_set_offsets_byte_range(table)
	return ligature_subst1_from_sets(
		offsets_make(read_fonts.ligature_subst_format2_offset_data(table), range, GSUB_WIDE),
		GSUB_WIDE,
		budget,
	)
}

@(private = "file")
ligature_subst1_from_sets :: proc(
	ligature_sets: Offsets,
	width: int,
	budget: ^Budget,
) -> (
	value: Ligature_Subst1,
	err: Exhausted,
) {
	ligature_sets := ligature_sets
	seconds: Set_Digest
	if width == GSUB_WIDE {
		seconds = collect_seconds(GSUB_WIDE, &ligature_sets, budget) or_return
	} else {
		seconds = collect_seconds(GSUB_NARROW, &ligature_sets, budget) or_return
	}
	return Ligature_Subst1{seconds = seconds, ligature_sets = ligature_sets, width = u8(width)}, .None
}

// Each width gets its own copy of the ligature walk, which reads many
// glyph IDs per application.
@(private)
ligature_subst1_apply :: proc(self: ^Ligature_Subst1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	data := offsets_data(&self.ligature_sets, int(index)) or_return
	if self.width == GSUB_WIDE {
		set := ligature_set_read(GSUB_WIDE, data) or_return
		return apply_ligature_set(ctx, &set, &self.seconds)
	}
	set := ligature_set_read(GSUB_NARROW, data) or_return
	return apply_ligature_set(ctx, &set, &self.seconds)
}

@(private)
ligature_subst1_would_apply :: proc(self: ^Ligature_Subst1, ctx: ^Would_Apply_Context, coverage: ^Coverage) -> bool {
	index := coverage_get(coverage, ctx.glyphs[0]) or_return
	data := offsets_data(&self.ligature_sets, int(index)) or_return
	if self.width == GSUB_WIDE {
		set := ligature_set_read(GSUB_WIDE, data) or_return
		return set_would_apply(&set, ctx)
	}
	set := ligature_set_read(GSUB_NARROW, data) or_return
	return set_would_apply(&set, ctx)
}

@(private = "file")
set_would_apply :: proc(set: ^Ligature_Set($W), ctx: ^Would_Apply_Context) -> bool {
	if !would_apply_context_charge(ctx, ligature_set_len(set)) {
		return false
	}
	it := ligature_set_iter(set)
	for ligature in ligature_set_iter_next(&it) {
		ligature := ligature
		if ligature_would_apply(&ligature, ctx) {
			return true
		}
	}
	return false
}

// impl(SubtableDigests)
@(private)
ligature_subst1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Ligature_Subst1 {
	return true
}

// impl(SubtableDigests)
@(private)
ligature_subst1_digest_second :: proc(
	self: ^Ligature_Subst1,
	_budget: ^Budget,
) -> (
	digest: Set_Digest,
	err: Exhausted,
) {
	return self.seconds, .None
}

// impl(SubtableDigests)
@(private)
ligature_subst1_cache_cost :: proc(self: ^Ligature_Subst1) -> u32 {
	return 0
}

// The bytes of a ligature: its glyph, its component count, and the stored
// components after the first.
@(private = "file")
ligature_byte_len :: proc(self: ^Ligature($W)) -> int {
	return W + 2 + values_len(&self.components) * W
}

// Charges every ligature set, its offsets, and the bytes of each ligature
// before the digest is made. A singleton ligature can make the digest full, but
// later sets remain reachable during shaping and must still pay for their
// entries. The offset counts bound the walk, so a set whose offsets all alias
// one long ligature is discarded here rather than matched at every covered
// glyph.
@(private = "file")
charge_ligature_sets :: proc($W: int, sets: ^Offsets, budget: ^Budget) -> (err: Exhausted) {
	budget_work(budget, offsets_len(sets)) or_return
	for index in 0 ..< offsets_len(sets) {
		data := offsets_data(sets, index) or_continue
		set := ligature_set_read(W, data) or_continue
		budget_work(budget, ligature_set_len(&set)) or_return
		it := ligature_set_iter(&set)
		for ligature in ligature_set_iter_next(&it) {
			ligature := ligature
			budget_work(budget, ligature_byte_len(&ligature)) or_return
		}
	}
	return .None
}

// The digest of every ligature's second glyph, or a full digest if a
// ligature has none. The sets are charged before any early exit.
@(private = "file")
collect_seconds :: proc($W: int, sets: ^Offsets, budget: ^Budget) -> (seconds: Set_Digest, err: Exhausted) {
	charge_ligature_sets(W, sets, budget) or_return
	for index in 0 ..< offsets_len(sets) {
		data := offsets_data(sets, index) or_continue
		set := ligature_set_read(W, data) or_continue
		it := ligature_set_iter(&set)
		for ligature in ligature_set_iter_next(&it) {
			ligature := ligature
			second, ok := values_first(&ligature.components)
			if !ok {
				return SET_DIGEST_FULL, .None
			}
			set_digest_add(&seconds, second)
		}
	}
	return seconds, .None
}

@(private = "file")
ligature_would_apply :: proc(ligature: ^Ligature($W), ctx: ^Would_Apply_Context) -> bool {
	components := &ligature.components
	if len(ctx.glyphs) != values_len(components) + 1 {
		return false
	}
	for glyph, index in ctx.glyphs[1:] {
		component, _ := values_get(components, index)
		if font_types.Glyph_Id(component) != glyph {
			return false
		}
	}
	return true
}

// Applies the first ligature of `set` that matches.
@(private = "file")
apply_ligature_set :: proc(ctx: ^Apply_Context, set: ^Ligature_Set($W), seconds: ^Set_Digest) -> (ok: bool) {
	// Find the glyph after the current one, to reject ligatures by their
	// first component without matching them.
	second: Maybe(u32)
	unsafe_to := 0
	if ligature_set_len(set) > 1 {
		iter := skipping_iterator_with_match_fn(ctx, true, {call = match_always})
		if !skipping_iterator_reset(&iter, iter.buffer.idx) {
			buffer_index_failed(iter.buffer)
		}
		if skipping_iterator_next(&iter, &unsafe_to) {
			index := iter.buf_idx
			if index >= len(iter.buffer.info) {
				return false
			}
			info := &iter.buffer.info[index]
			unsafe_to = index + 1
			// A skippable next glyph, such as a default ignorable, may not
			// be the second component.
			if skipping_iterator_may_skip(&iter, info) == .No {
				second = info.glyph_id
			}
		}
	}

	second_glyph, has_second := second.?
	it := ligature_set_iter(set)
	if !has_second {
		for ligature in ligature_set_iter_next(&it) {
			ligature := ligature
			if apply_ligature(ctx, &ligature) {
				return true
			}
		}
		return false
	}
	if !set_digest_may_have(seconds, second_glyph) {
		// Every ligature here has a second component and none of them is
		// this glyph; `collect_seconds` gives up on any ligature without
		// one.
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, unsafe_to)
		return false
	}
	unsafe_to_concat := false
	for ligature in ligature_set_iter_next(&it) {
		ligature := ligature
		if first, has_first := values_first(&ligature.components); has_first && first != second_glyph {
			unsafe_to_concat = true
		} else if apply_ligature(ctx, &ligature) {
			if unsafe_to_concat {
				buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, unsafe_to)
			}
			return true
		}
	}
	if unsafe_to_concat {
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, unsafe_to)
	}
	return false
}

@(private = "file")
apply_ligature :: proc(ctx: ^Apply_Context, ligature: ^Ligature($W)) -> (ok: bool) {
	if !ctx.buffer.successful {
		return false
	}
	components := &ligature.components
	ligature_glyph := font_types.Glyph_Id(ligature.glyph)
	// A ligature of one glyph is an in-place replacement, not a ligation.
	if values_is_empty(components) {
		apply_context_replace_glyph(ctx, ligature_glyph)
		return true
	}
	match_end := 0
	total_component_count := u8(0)
	matched := match_input(
		ctx,
		values_match_values(components),
		{call = match_glyph},
		&match_end,
		&total_component_count,
	) or_return
	if !matched {
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, match_end)
		return false
	}
	return ligate_input(ctx, values_len(components) + 1, match_end, total_component_count, ligature_glyph)
}

// `ok` is false if the substitutes can't be read. Returns memory from
// `allocator`; free it with `reverse_chain_subst1_destroy`.
@(private)
reverse_chain_subst1_make :: proc(
	table: ^read_fonts.Reverse_Chain_Single_Subst_Format1,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Reverse_Chain_Subst1,
	ok: bool,
	err: Exhausted,
) {
	data := read_fonts.reverse_chain_single_subst_format1_offset_data(table)
	substitutes, valid := uints_make(
		data,
		read_fonts.reverse_chain_single_subst_format1_substitute_glyph_ids_byte_range(table),
		GSUB_NARROW,
	)
	if !valid {
		return {}, false, .None
	}
	backtrack := coverage_array_make(
		offsets_make(
			data,
			read_fonts.reverse_chain_single_subst_format1_backtrack_coverage_offsets_byte_range(table),
			GSUB_NARROW,
		),
		budget,
		allocator,
	) or_return
	defer if err != .None {
		coverage_array_destroy(&backtrack, allocator)
	}
	lookahead := coverage_array_make(
		offsets_make(
			data,
			read_fonts.reverse_chain_single_subst_format1_lookahead_coverage_offsets_byte_range(table),
			GSUB_NARROW,
		),
		budget,
		allocator,
	) or_return
	return Reverse_Chain_Subst1{substitutes = substitutes, backtrack = backtrack, lookahead = lookahead}, true, .None
}

// As `reverse_chain_subst1_make`.
@(private)
reverse_chain_subst1_make_wide :: proc(
	table: ^read_fonts.Reverse_Chain_Single_Subst_Format2,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Reverse_Chain_Subst1,
	ok: bool,
	err: Exhausted,
) {
	data := read_fonts.reverse_chain_single_subst_format2_offset_data(table)
	substitutes, valid := uints_make(
		data,
		read_fonts.reverse_chain_single_subst_format2_substitute_glyph_ids_byte_range(table),
		GSUB_WIDE,
	)
	if !valid {
		return {}, false, .None
	}
	backtrack := coverage_array_make(
		offsets_make(
			data,
			read_fonts.reverse_chain_single_subst_format2_backtrack_coverage_offsets_byte_range(table),
			GSUB_WIDE,
		),
		budget,
		allocator,
	) or_return
	defer if err != .None {
		coverage_array_destroy(&backtrack, allocator)
	}
	lookahead := coverage_array_make(
		offsets_make(
			data,
			read_fonts.reverse_chain_single_subst_format2_lookahead_coverage_offsets_byte_range(table),
			GSUB_WIDE,
		),
		budget,
		allocator,
	) or_return
	return Reverse_Chain_Subst1{substitutes = substitutes, backtrack = backtrack, lookahead = lookahead}, true, .None
}

@(private)
reverse_chain_subst1_apply :: proc(self: ^Reverse_Chain_Subst1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	// Reverse chaining lookups can't be nested.
	if ctx.nesting_level_left != MAX_NESTING_LEVEL {
		return false
	}
	substitute := uints_get(&self.substitutes, int(index)) or_return

	start_index := 0
	end_index := 0
	if match_backtrack(
		   ctx,
		   coverage_array_match_values(&self.backtrack),
		   covered_at_func(&self.backtrack),
		   &start_index,
	   ) &&
	   match_lookahead(
		   ctx,
		   coverage_array_match_values(&self.lookahead),
		   covered_at_func(&self.lookahead),
		   ctx.buffer.idx + 1,
		   &end_index,
	   ) {
		buffer_unsafe_to_break_from_outbuffer(ctx.buffer, start_index, end_index)
		if !apply_context_replace_glyph_inplace(ctx, font_types.Glyph_Id(substitute)) {
			buffer_index_failed(ctx.buffer)
		}
		// The caller moves back to the previous glyph, which keeps a
		// call through a context lookup from skipping one.
		return true
	}
	buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, start_index, end_index)
	return false
}

// impl(SubtableDigests)
@(private)
reverse_chain_subst1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Reverse_Chain_Subst1 {
	return false
}

// impl(SubtableDigests)
@(private)
reverse_chain_subst1_digest_second :: proc(
	self: ^Reverse_Chain_Subst1,
	_budget: ^Budget,
) -> (
	digest: Set_Digest,
	err: Exhausted,
) {
	return SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
reverse_chain_subst1_cache_cost :: proc(self: ^Reverse_Chain_Subst1) -> u32 {
	return 0
}

// The match function of `coverages`, which it borrows: whether the glyph is
// covered at the index it is given.
@(private)
covered_at_func :: proc(coverages: ^Coverage_Array) -> Match_Func {
	matches :: proc(env: rawptr, info: ^Glyph_Info, index: u32) -> bool {
		coverage := coverage_array_get((^Coverage_Array)(env), int(index))
		return coverage_covers(&coverage, font_types.Glyph_Id(info.glyph_id))
	}
	return Match_Func{env = coverages, call = matches}
}
