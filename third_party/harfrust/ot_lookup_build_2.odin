package mln_third_party_harfrust

// Reading a lookup and deriving the data its subtables apply with, into the
// types of ot_lookup.odin and ot_lookup_build.odin.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

@(private)
build_error_from_read_error :: proc "contextless" (err: read_fonts.Read_Error) -> Build_Error {
	return .None if err == nil else .Invalid
}

@(private)
build_error_from_exhausted :: proc "contextless" (err: Exhausted) -> Build_Error {
	return .None if err == .None else .Exhausted
}

// The number of lookups in GSUB, or GPOS if `is_subst` is false.
@(private)
lookup_count :: proc(tables: ^read_fonts.Tables, is_subst: bool) -> u16 {
	list: read_fonts.Selected_Lookup_List
	err: read_fonts.Read_Error
	if is_subst {
		gsub, gsub_err := read_fonts.tables_gsub(tables)
		if gsub_err != nil {
			return 0
		}
		list, err = read_fonts.gsub_lookup_list(&gsub)
	} else {
		gpos, gpos_err := read_fonts.tables_gpos(tables)
		if gpos_err != nil {
			return 0
		}
		list, err = read_fonts.gpos_lookup_list(&gpos)
	}
	return 0 if err != nil else read_fonts.selected_lookup_list_lookup_count(&list)
}

// Reads lookup `index` of GSUB, or GPOS if `is_subst` is false. The result
// borrows from `tables` and takes memory from `allocator`; free it with
// `cached_lookup_destroy`.
@(private)
build_lookup :: proc(
	tables: ^read_fonts.Tables,
	is_subst: bool,
	index: u16,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	lookup: Cached_Lookup,
	err: Build_Error,
) {
	list: read_fonts.Selected_Lookup_List
	read_err: read_fonts.Read_Error
	if is_subst {
		gsub, gsub_err := read_fonts.tables_gsub(tables)
		build_error_from_read_error(gsub_err) or_return
		list, read_err = read_fonts.gsub_lookup_list(&gsub)
	} else {
		gpos, gpos_err := read_fonts.tables_gpos(tables)
		build_error_from_read_error(gpos_err) or_return
		list, read_err = read_fonts.gpos_lookup_list(&gpos)
	}
	build_error_from_read_error(read_err) or_return
	list_data, offset, ok := lookup_location(&list, index)
	if !ok {
		return {}, .Invalid
	}
	return build_lookup_at(list_data, offset, is_subst, budget, allocator)
}

// The data of a lookup list and the offset of lookup `index` in it.
@(private = "file")
lookup_location :: proc(
	list: ^read_fonts.Selected_Lookup_List,
	index: u16,
) -> (
	data: read_fonts.Font_Data,
	offset: int,
	ok: bool,
) {
	index := int(index)
	switch &list in list {
	case read_fonts.Lookup_List:
		offsets := read_fonts.lookup_list_lookup_offsets(&list)
		if index >= len(offsets) {
			return {}, 0, false
		}
		offset = int(u32(font_types.big_endian_get(offsets[index])))
	case read_fonts.Lookup_List2:
		offsets := read_fonts.lookup_list2_lookup_offsets(&list)
		if index >= len(offsets) {
			return {}, 0, false
		}
		offset = int(u32(font_types.big_endian_get(offsets[index])))
	}
	return read_fonts.selected_lookup_list_offset_data(list), offset, true
}

// Reads the lookup at `offset` in a GSUB (`is_subst`) or GPOS table. The
// result borrows from `table_data` and takes memory from `allocator`; free it
// with `cached_lookup_destroy`.
@(private)
build_lookup_at :: proc(
	table_data: read_fonts.Font_Data,
	offset: int,
	is_subst: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	lookup: Cached_Lookup,
	err: Build_Error,
) {
	build_error_from_exhausted(budget_work(budget, 1)) or_return
	data, in_bounds := read_fonts.font_data_split_off(table_data, offset)
	if !in_bounds {
		return {}, .Invalid
	}
	table, read_err := read_fonts.font_read_read(read_fonts.Layout_Lookup, data)
	build_error_from_read_error(read_err) or_return
	count := int(read_fonts.layout_lookup_sub_table_count(&table))
	build_error_from_exhausted(budget_work(budget, count)) or_return
	build_error_from_exhausted(budget_alloc(budget, [CACHED_SUBTABLE_COST]u8, count)) or_return
	lookup_type := read_fonts.layout_lookup_lookup_type(&table)
	flag := u16(read_fonts.layout_lookup_lookup_flag(&table))
	props := u32(flag)
	if flag & u16(read_fonts.LOOKUP_FLAG_USE_MARK_FILTERING_SET) != 0 {
		props |= u32(read_fonts.layout_lookup_mark_filtering_set(&table) or_else 0) << 16
	}
	cached := Cached_Lookup {
		props       = props,
		is_subst    = is_subst,
		is_reversed = is_subst && is_reversed(table_data, &table, offset),
		subtables   = make([dynamic]Cached_Subtable, 0, count, allocator),
	}
	hot_cost: u32
	all_share_second_glyph := true
	for subtable_offset, index in read_fonts.layout_lookup_subtable_offsets(&table) {
		source := Source {
			table_data  = table_data,
			offset      = offset + int(u32(font_types.big_endian_get(subtable_offset))),
			is_subst    = is_subst,
			is_reversed = cached.is_reversed,
			with_caches = index < MAX_CACHED_SUBTABLES,
			budget      = budget,
		}
		built, build_err := source_build(source, lookup_type, allocator)
		switch build_err {
		case .None:
		case .Invalid:
			continue
		case .Exhausted:
			cached_lookup_destroy(&cached, allocator)
			return {}, .Exhausted
		}
		all_share_second_glyph &= built.shares_second_glyph
		set_digest_union(&cached.digest, &built.subtable.digest)
		set_digest_union(&cached.digest_second, &built.digest_second)
		if built.cache_cost > hot_cost {
			hot_cost = built.cache_cost
			cached.hot_subtable = len(cached.subtables)
		}
		append(&cached.subtables, built.subtable)
	}
	// Only the class-based contexts report a cost, and they cache classes.
	cached.uses_class_cache = cached.hot_subtable != nil
	switch {
	case len(cached.subtables) == 1:
		cached.walk = walk_single
	case all_share_second_glyph:
		cached.walk = walk_sharing_second_glyph
	case:
		cached.walk = walk_each
	}
	return cached, .None
}

@(private = "file")
is_extension :: proc "contextless" (is_subst: bool, lookup_type: u16) -> bool {
	return lookup_type == (7 if is_subst else 9)
}

// Whether a GSUB lookup is a reverse chain, looking through an extension: false
// if the extension can't be read or holds another.
@(private = "file")
is_reversed :: proc(table_data: read_fonts.Font_Data, lookup: ^read_fonts.Layout_Lookup, lookup_offset: int) -> bool {
	switch read_fonts.layout_lookup_lookup_type(lookup) {
	case 8:
		return true
	case 7:
		offsets := read_fonts.layout_lookup_subtable_offsets(lookup)
		if len(offsets) == 0 {
			return false
		}
		offset := lookup_offset + int(u32(font_types.big_endian_get(offsets[0])))
		data := read_fonts.font_data_split_off(table_data, offset) or_return
		ext, err := read_fonts.font_read_read(read_fonts.Extension_Subst_Format1(struct {}), data)
		return err == nil && read_fonts.extension_subst_format1_extension_lookup_type(&ext) == 8
	}
	return false
}

// Takes memory from `allocator`.
@(private = "file")
source_build :: proc(
	self: Source,
	lookup_type: u16,
	allocator := context.allocator,
) -> (
	built: Built_Subtable,
	err: Build_Error,
) {
	data, in_bounds := read_fonts.font_data_split_off(self.table_data, self.offset)
	if !in_bounds {
		return {}, .Invalid
	}
	build_error_from_exhausted(budget_work(self.budget, 1)) or_return
	budget := self.budget
	caches := self.with_caches
	switch {
	case self.is_subst && lookup_type == 1:
		table, read_err := read_fonts.font_read_read(read_fonts.Single_Subst, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Single_Subst_Format1:
			return source_finish(self, read_fonts.single_subst_format1_coverage(&t), single_subst1_make(&t), allocator)
		case read_fonts.Single_Subst_Format2:
			return source_finish(self, read_fonts.single_subst_format2_coverage(&t), single_subst2_make(&t), allocator)
		case read_fonts.Single_Subst_Format3:
			return source_finish(
				self,
				read_fonts.single_subst_format3_coverage(&t),
				single_subst1_make_wide(&t),
				allocator,
			)
		case read_fonts.Single_Subst_Format4:
			return source_finish(
				self,
				read_fonts.single_subst_format4_coverage(&t),
				single_subst2_make_wide(&t),
				allocator,
			)
		}
	case self.is_subst && lookup_type == 2:
		table, read_err := read_fonts.font_read_read(read_fonts.Multiple_Subst, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Multiple_Subst_Format1:
			return source_finish(
				self,
				read_fonts.multiple_subst_format1_coverage(&t),
				multiple_subst1_make(&t),
				allocator,
			)
		case read_fonts.Multiple_Subst_Format2:
			return source_finish(
				self,
				read_fonts.multiple_subst_format2_coverage(&t),
				multiple_subst1_make_wide(&t),
				allocator,
			)
		}
	case self.is_subst && lookup_type == 3:
		table, read_err := read_fonts.font_read_read(read_fonts.Alternate_Subst, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Alternate_Subst_Format1:
			return source_finish(
				self,
				read_fonts.alternate_subst_format1_coverage(&t),
				alternate_subst1_make(&t),
				allocator,
			)
		case read_fonts.Alternate_Subst_Format2:
			return source_finish(
				self,
				read_fonts.alternate_subst_format2_coverage(&t),
				alternate_subst1_make_wide(&t),
				allocator,
			)
		}
	case self.is_subst && lookup_type == 4:
		table, read_err := read_fonts.font_read_read(read_fonts.Ligature_Subst, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Ligature_Subst_Format1:
			data, exhausted := ligature_subst1_make(&t, budget)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.ligature_subst_format1_coverage(&t), data, true, allocator)
		case read_fonts.Ligature_Subst_Format2:
			data, exhausted := ligature_subst1_make_wide(&t, budget)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.ligature_subst_format2_coverage(&t), data, true, allocator)
		}
	case self.is_subst && lookup_type == 8:
		table, read_err := read_fonts.font_read_read(read_fonts.Reverse_Chain_Single_Subst, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Reverse_Chain_Single_Subst_Format1:
			data, ok, exhausted := reverse_chain_subst1_make(&t, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.reverse_chain_single_subst_format1_coverage(&t), data, ok, allocator)
		case read_fonts.Reverse_Chain_Single_Subst_Format2:
			data, ok, exhausted := reverse_chain_subst1_make_wide(&t, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.reverse_chain_single_subst_format2_coverage(&t), data, ok, allocator)
		}
	case !self.is_subst && lookup_type == 1:
		table, read_err := read_fonts.font_read_read(read_fonts.Single_Pos, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Single_Pos_Format1:
			return source_finish(self, read_fonts.single_pos_format1_coverage(&t), single_pos1_make(&t), allocator)
		case read_fonts.Single_Pos_Format2:
			return source_finish(self, read_fonts.single_pos_format2_coverage(&t), single_pos2_make(&t), allocator)
		case read_fonts.Single_Pos_Format3:
			return source_finish(
				self,
				read_fonts.single_pos_format3_coverage(&t),
				single_pos1_make_wide(&t),
				allocator,
			)
		case read_fonts.Single_Pos_Format4:
			return source_finish(
				self,
				read_fonts.single_pos_format4_coverage(&t),
				single_pos2_make_wide(&t),
				allocator,
			)
		}
	case !self.is_subst && lookup_type == 2:
		table, read_err := read_fonts.font_read_read(read_fonts.Pair_Pos, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Pair_Pos_Format1:
			kern, ok, kern_exhausted := pair_kern1_make(&t, budget, allocator)
			build_error_from_exhausted(kern_exhausted) or_return
			if ok {
				return source_finish(self, read_fonts.pair_pos_format1_coverage(&t), kern, true, allocator)
			}
			data, exhausted := pair_pos1_make(&t, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.pair_pos_format1_coverage(&t), data, true, allocator)
		case read_fonts.Pair_Pos_Format2:
			pairs := class_pairs_make(&t)
			return source_class_pairs(self, read_fonts.pair_pos_format2_coverage(&t), &pairs, allocator)
		case read_fonts.Pair_Pos_Format3:
			data, exhausted := pair_pos1_make_wide(&t, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.pair_pos_format3_coverage(&t), data, true, allocator)
		case read_fonts.Pair_Pos_Format4:
			pairs := class_pairs_make_wide(&t)
			return source_class_pairs(self, read_fonts.pair_pos_format4_coverage(&t), &pairs, allocator)
		}
	case !self.is_subst && lookup_type == 3:
		table, read_err := read_fonts.font_read_read(read_fonts.Cursive_Pos, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Cursive_Pos_Format1:
			return source_finish(self, read_fonts.cursive_pos_format1_coverage(&t), cursive_pos1_make(&t), allocator)
		case read_fonts.Cursive_Pos_Format2:
			return source_finish(
				self,
				read_fonts.cursive_pos_format2_coverage(&t),
				cursive_pos1_make_wide(&t),
				allocator,
			)
		}
	case !self.is_subst && lookup_type == 4:
		table, read_err := read_fonts.font_read_read(read_fonts.Mark_Base_Pos, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Mark_Base_Pos_Format1:
			return source_finish(
				self,
				read_fonts.mark_base_pos_format1_mark_coverage(&t),
				mark_base_pos1_make(&t),
				allocator,
			)
		case read_fonts.Mark_Base_Pos_Format2:
			return source_finish(
				self,
				read_fonts.mark_base_pos_format2_mark_coverage(&t),
				mark_base_pos1_make_wide(&t),
				allocator,
			)
		}
	case !self.is_subst && lookup_type == 5:
		table, read_err := read_fonts.font_read_read(read_fonts.Mark_Lig_Pos, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Mark_Lig_Pos_Format1:
			return source_finish(
				self,
				read_fonts.mark_lig_pos_format1_mark_coverage(&t),
				mark_lig_pos1_make(&t),
				allocator,
			)
		case read_fonts.Mark_Lig_Pos_Format2:
			return source_finish(
				self,
				read_fonts.mark_lig_pos_format2_mark_coverage(&t),
				mark_lig_pos1_make_wide(&t),
				allocator,
			)
		}
	case !self.is_subst && lookup_type == 6:
		table, read_err := read_fonts.font_read_read(read_fonts.Mark_Mark_Pos, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Mark_Mark_Pos_Format1:
			return source_finish(
				self,
				read_fonts.mark_mark_pos_format1_mark1_coverage(&t),
				mark_mark_pos1_make(&t),
				allocator,
			)
		case read_fonts.Mark_Mark_Pos_Format2:
			return source_finish(
				self,
				read_fonts.mark_mark_pos_format2_mark1_coverage(&t),
				mark_mark_pos1_make_wide(&t),
				allocator,
			)
		}
	case lookup_type == (5 if self.is_subst else 7):
		table, read_err := read_fonts.font_read_read(read_fonts.Sequence_Context, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Sequence_Context_Format1:
			return source_finish(
				self,
				read_fonts.sequence_context_format1_coverage(&t),
				chain_context1_from_plain(&t),
				allocator,
			)
		case read_fonts.Sequence_Context_Format2:
			data, exhausted := chain_context2_from_plain(&t, caches, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.sequence_context_format2_coverage(&t), data, true, allocator)
		case read_fonts.Sequence_Context_Format3:
			coverages := read_fonts.sequence_context_format3_coverages(&t)
			data, exhausted := chain_context3_from_plain(&t, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.array_of_offsets_get(&coverages, 0), data, true, allocator)
		case read_fonts.Sequence_Context_Format4:
			return source_finish(
				self,
				read_fonts.sequence_context_format4_coverage(&t),
				chain_context1_from_plain_wide(&t),
				allocator,
			)
		case read_fonts.Sequence_Context_Format5:
			data, exhausted := chain_context2_from_plain_wide(&t, caches, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.sequence_context_format5_coverage(&t), data, true, allocator)
		case read_fonts.Sequence_Context_Format6:
			coverages := read_fonts.sequence_context_format6_coverages(&t)
			data, exhausted := chain_context3_from_plain_wide(&t, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.array_of_offsets_get(&coverages, 0), data, true, allocator)
		}
	case lookup_type == (6 if self.is_subst else 8):
		table, read_err := read_fonts.font_read_read(read_fonts.Chained_Sequence_Context, data)
		build_error_from_read_error(read_err) or_return
		switch &t in table {
		case read_fonts.Chained_Sequence_Context_Format1:
			return source_finish(
				self,
				read_fonts.chained_sequence_context_format1_coverage(&t),
				chain_context1_make(&t),
				allocator,
			)
		case read_fonts.Chained_Sequence_Context_Format2:
			data, exhausted := chain_context2_make(&t, caches, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.chained_sequence_context_format2_coverage(&t), data, true, allocator)
		case read_fonts.Chained_Sequence_Context_Format3:
			coverages := read_fonts.chained_sequence_context_format3_input_coverages(&t)
			data, exhausted := chain_context3_make(&t, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.array_of_offsets_get(&coverages, 0), data, true, allocator)
		case read_fonts.Chained_Sequence_Context_Format4:
			return source_finish(
				self,
				read_fonts.chained_sequence_context_format4_coverage(&t),
				chain_context1_make_wide(&t),
				allocator,
			)
		case read_fonts.Chained_Sequence_Context_Format5:
			data, exhausted := chain_context2_make_wide(&t, caches, budget, allocator)
			build_error_from_exhausted(exhausted) or_return
			return source_finish(self, read_fonts.chained_sequence_context_format5_coverage(&t), data, true, allocator)
		}
	case is_extension(self.is_subst, lookup_type):
		ext, read_err := read_fonts.font_read_read(read_fonts.Extension_Subst_Format1(struct {}), data)
		build_error_from_read_error(read_err) or_return
		ext_type := read_fonts.extension_subst_format1_extension_lookup_type(&ext)
		if is_extension(self.is_subst, ext_type) {
			return {}, .Invalid
		}
		// The direction is fixed by the first subtable: a reverse chain walked
		// forward never advances past a glyph it keeps matching, and the other
		// kinds need the output buffer that a backward walk does not have.
		if self.is_subst && (ext_type == 8) != self.is_reversed {
			return {}, .Invalid
		}
		// Two 32-bit offsets and a 16-bit one: the sum can't overflow.
		source := self
		source.offset += int(u32(read_fonts.extension_subst_format1_extension_offset(&ext)))
		return source_build(source, ext_type, allocator)
	}
	return {}, .Invalid
}

// Completes a class pair subtable, as kerning if it holds only that.
@(private = "file")
source_class_pairs :: proc(
	self: Source,
	coverage: read_fonts.Coverage_Table,
	coverage_err: read_fonts.Read_Error,
	pairs: ^Class_Pairs,
	allocator := context.allocator,
) -> (
	built: Built_Subtable,
	err: Build_Error,
) {
	caches, budget := self.with_caches, self.budget
	kern, is_kern, kern_exhausted := pair_kern2_make(pairs, caches, budget, allocator)
	build_error_from_exhausted(kern_exhausted) or_return
	if is_kern {
		return source_finish(self, coverage, coverage_err, kern, true, allocator)
	}
	data, ok, exhausted := pair_pos2_make(pairs, caches, budget, allocator)
	build_error_from_exhausted(exhausted) or_return
	return source_finish(self, coverage, coverage_err, data, ok, allocator)
}

// A glyph lookup cache for `coverage`, if the kind uses one and the coverage is
// worth caching. Returns memory from `allocator`; free it with
// `coverage_cache_destroy`.
@(private = "file")
source_coverage_cache :: proc(
	self: Source,
	coverage: ^Coverage,
	caches_coverage: bool,
	membership: bool,
	allocator := context.allocator,
) -> (
	cache: Coverage_Cache,
	err: Exhausted,
) {
	if !self.with_caches {
		return nil, .None
	}
	cost := coverage_cost(coverage)
	if membership && cost >= MIN_CACHED_MEMBERSHIP_COST {
		budget_alloc(self.budget, Binary_Cache, 1) or_return
		return new_clone(cache_make(14, 1, 256, u8), allocator), .None
	}
	if !caches_coverage || cost < MIN_CACHED_COVERAGE_COST {
		return nil, .None
	}
	budget_alloc(self.budget, Mapping_Cache, 1) or_return
	return new_clone(cache_make(16, 8, 256, u16), allocator), .None
}

// Completes a subtable from the two results of reading its first glyph's
// coverage and the two of making its data. Takes ownership of `data`, from
// `allocator`, on every path.
@(private = "file")
source_finish :: proc(
	self: Source,
	coverage: read_fonts.Coverage_Table,
	coverage_err: read_fonts.Read_Error,
	data: $T,
	ok: bool,
	allocator := context.allocator,
) -> (
	built: Built_Subtable,
	err: Build_Error,
) {
	if !ok {
		return {}, .Invalid
	}
	data := data
	table, present := coverage_required(coverage, coverage_err)
	if !present {
		subtable_data_destroy(&data, allocator)
		return {}, .Invalid
	}
	digest_second, second_exhausted := subtable_digests_digest_second(&data, self.budget)
	if second_exhausted != .None {
		subtable_data_destroy(&data, allocator)
		return {}, .Exhausted
	}
	cache_cost := subtable_digests_cache_cost(&data)
	membership := false
	when T == Chain_Context3 {
		// A chained context by coverages ignores the index of its first glyph.
		membership = data.chained
	}
	coverage_cache, cache_exhausted := source_coverage_cache(
		self,
		&table,
		subtable_digests_caches_coverage(T),
		membership,
		allocator,
	)
	if cache_exhausted != .None {
		subtable_data_destroy(&data, allocator)
		return {}, .Exhausted
	}
	kind, kind_exhausted := into_kind(data, self.budget, allocator)
	if kind_exhausted != .None {
		coverage_cache_destroy(&coverage_cache, allocator)
		return {}, .Exhausted
	}
	digest, digest_exhausted := coverage_digest(&table, self.budget)
	if digest_exhausted != .None {
		cached_subtable_kind_destroy(&kind, allocator)
		coverage_cache_destroy(&coverage_cache, allocator)
		return {}, .Exhausted
	}
	fns := into_kind_fns(T)
	return Built_Subtable {
			subtable = Cached_Subtable {
				kind = kind,
				digest = digest,
				coverage = table,
				coverage_cache = coverage_cache,
				fns = fns,
				apply_sharing = fns.apply_sharing,
			},
			digest_second = digest_second,
			cache_cost = cache_cost,
			shares_second_glyph = fns.shares_second_glyph,
		},
		.None
}
