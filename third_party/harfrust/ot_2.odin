package mln_third_party_harfrust

// Builds the OpenType layout data of a font and reads its GDEF, GSUB and
// GPOS tables. The types and statics are in ot.odin.

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// What the budget is charged for a `Mark_Set`: the size that the budget's limit
// was set with, not that of this type.
@(private = "file")
MARK_SET_COST :: 96

// The glyphs of `coverage` as a page of bits from `min_gid`; `ok` is false
// if one lies outside the page.
@(private = "file")
mark_glyph_set_bitmap_page_from_coverage :: proc(
	coverage: ^read_fonts.Coverage_Table,
	min_gid: u32,
	budget: ^Budget,
) -> (
	page: [8]u64,
	ok: bool,
	err: Exhausted,
) {
	add_glyph :: proc "contextless" (page: ^[8]u64, min_gid: u32, glyph: u32) -> bool {
		biased := glyph - min_gid // Wraps past the page for a glyph before it.
		if biased / 64 >= len(page) {
			return false
		}
		page[biased / 64] |= 1 << (biased & 63)
		return true
	}

	switch &table in coverage {
	case read_fonts.Coverage_Format1:
		glyphs := read_fonts.coverage_format1_glyph_array(&table)
		budget_work(budget, len(glyphs)) or_return
		for glyph in glyphs {
			if !add_glyph(&page, min_gid, u32(font_types.big_endian_get(glyph))) {
				return {}, false, .None
			}
		}
	case read_fonts.Coverage_Format2:
		ranges := read_fonts.coverage_format2_range_records(&table)
		budget_work(budget, len(ranges)) or_return
		for range in ranges {
			start := u32(read_fonts.range_record_start_glyph_id(range))
			end := u32(read_fonts.range_record_end_glyph_id(range))
			budget_work(budget, int(intrinsics.saturating_sub(end, start)) + 1) or_return
			for glyph in start ..= end {
				if !add_glyph(&page, min_gid, glyph) {
					return {}, false, .None
				}
			}
		}
	case read_fonts.Coverage_Format3:
		glyphs := read_fonts.coverage_format3_glyph_array(&table)
		budget_work(budget, len(glyphs)) or_return
		for glyph in glyphs {
			if !add_glyph(&page, min_gid, font_types.glyph_id24_to_u32(font_types.big_endian_get(glyph))) {
				return {}, false, .None
			}
		}
	case read_fonts.Coverage_Format4:
		ranges := read_fonts.coverage_format4_range_records(&table)
		budget_work(budget, len(ranges)) or_return
		for range in ranges {
			start := font_types.glyph_id24_to_u32(read_fonts.range_record2_start_glyph_id(range))
			end := font_types.glyph_id24_to_u32(read_fonts.range_record2_end_glyph_id(range))
			budget_work(budget, int(intrinsics.saturating_sub(end, start)) + 1) or_return
			for glyph in start ..= end {
				if !add_glyph(&page, min_gid, glyph) {
					return {}, false, .None
				}
			}
		}
	}
	return page, true, .None
}

@(private = "file")
mark_glyph_set_bitmap_from_coverage :: proc(
	coverage: ^read_fonts.Coverage_Table,
	budget: ^Budget,
) -> (
	bitmap: Mark_Glyph_Set_Bitmap,
	err: Exhausted,
) {
	min_gid, max_gid: u32
	count: int
	switch &table in coverage {
	case read_fonts.Coverage_Format1:
		glyphs := read_fonts.coverage_format1_glyph_array(&table)
		count = len(glyphs)
		if count > 0 {
			min_gid = u32(font_types.big_endian_get(glyphs[0]))
			max_gid = u32(font_types.big_endian_get(glyphs[count - 1]))
		}
	case read_fonts.Coverage_Format2:
		ranges := read_fonts.coverage_format2_range_records(&table)
		count = len(ranges)
		if count > 0 {
			min_gid = u32(read_fonts.range_record_start_glyph_id(ranges[0]))
			max_gid = u32(read_fonts.range_record_end_glyph_id(ranges[count - 1]))
		}
	case read_fonts.Coverage_Format3:
		glyphs := read_fonts.coverage_format3_glyph_array(&table)
		count = len(glyphs)
		if count > 0 {
			min_gid = font_types.glyph_id24_to_u32(font_types.big_endian_get(glyphs[0]))
			max_gid = font_types.glyph_id24_to_u32(font_types.big_endian_get(glyphs[count - 1]))
		}
	case read_fonts.Coverage_Format4:
		ranges := read_fonts.coverage_format4_range_records(&table)
		count = len(ranges)
		if count > 0 {
			min_gid = font_types.glyph_id24_to_u32(read_fonts.range_record2_start_glyph_id(ranges[0]))
			max_gid = font_types.glyph_id24_to_u32(read_fonts.range_record2_end_glyph_id(ranges[count - 1]))
		}
	}

	// Coverages of a broken font may not be sorted: the difference then wraps
	// to a large number.
	if count > 0 && max_gid - min_gid < MARK_GLYPH_SET_PAGE_BITS {
		words, ok := mark_glyph_set_bitmap_page_from_coverage(coverage, min_gid, budget) or_return
		if ok {
			return Mark_Glyph_Set_Bitmap_Page{bias = min_gid, bits = words}, .None
		}
	}

	budget_work(budget, count) or_return
	return set_digest_from_coverage(coverage), .None
}

// Whether the set covers the glyph; `ok` is false if only the set's coverage
// table can tell.
@(private)
mark_glyph_set_bitmap_covers :: #force_inline proc(
	self: ^Mark_Glyph_Set_Bitmap,
	glyph_id: u32,
) -> (
	covers: bool,
	ok: bool,
) {
	switch &bitmap in self {
	case Mark_Glyph_Set_Bitmap_Page:
		biased := glyph_id - bitmap.bias // Wraps past the page for a glyph before it.
		return biased < MARK_GLYPH_SET_PAGE_BITS && bitmap.bits[biased / 64] & (1 << (biased & 63)) != 0, true
	case Set_Digest:
		return false, !set_digest_may_have(&bitmap, glyph_id)
	}
	return false, false
}

// Builds a font's OpenType caches. Takes ownership of `tables`, a strong
// reference (nil for none). Free them with `ot_cache_destroy`.
@(private)
ot_cache_make :: proc(tables: ^read_fonts.Tables, allocator := context.allocator) -> Ot_Cache {
	bytes_ := 0
	if tables != nil {
		gsub, _ := read_fonts.tables_gsub_data(tables)
		gpos, _ := read_fonts.tables_gpos_data(tables)
		gdef, _ := read_fonts.tables_gdef_data(tables)
		for data in ([3][]u8{gsub, gpos, gdef}) {
			bytes_ = intrinsics.saturating_add(bytes_, len(data))
		}
	}
	budget := support.arc_create(Shared_Budget{budget = budget_for_table_bytes(bytes_)}, allocator)
	cached: ^Cached_Tables_Yoke
	if tables != nil {
		cached = new(Cached_Tables_Yoke, allocator)
		cached.cart = support.arc_clone(tables)
		cached.yoke = cached_tables_make(cached.cart, &budget.budget, allocator)
	}
	return Ot_Cache {
		allocator              = allocator,
		// A missing table has no lookups.
		gsub                   = lookup_cache_make(
			support.arc_clone(tables),
			true,
			support.arc_clone(budget),
			allocator,
		),
		gpos                   = lookup_cache_make(tables, false, budget, allocator),
		gdef_glyph_props_cache = cache_make(16, 8, 256, u16),
		has_gdef               = cached != nil && cached.yoke.has_gdef,
		gsub_len               = cached.yoke.gsub_len if cached != nil else 0,
		gdef_len               = cached.yoke.gdef_len if cached != nil else 0,
		tables                 = cached,
	}
}

// The result borrows from `tables`. Free it with `cached_tables_destroy`.
@(private = "file")
cached_tables_make :: proc(
	tables: ^read_fonts.Tables,
	budget: ^Budget,
	allocator := context.allocator,
) -> Cached_Tables {
	gsub, gsub_err := read_fonts.tables_gsub(tables)
	gpos, gpos_err := read_fonts.tables_gpos(tables)
	gdef, gdef_err := read_fonts.tables_gdef(tables)
	gsub_len := u32(len(read_fonts.gsub_offset_data(&gsub).bytes)) if gsub_err == nil else 0
	gpos_len := u32(len(read_fonts.gpos_offset_data(&gpos).bytes)) if gpos_err == nil else 0
	gdef_len := u32(len(read_fonts.gdef_offset_data(&gdef).bytes)) if gdef_err == nil else 0
	has_gdef := gdef_err == nil && !is_gdef_blocklisted(gdef_len, gsub_len, gpos_len)
	return Cached_Tables {
		gsub = gsub if gsub_err == nil else nil,
		gpos = gpos if gpos_err == nil else nil,
		has_gdef = has_gdef,
		gdef = cached_gdef_make(&gdef, budget, allocator) if has_gdef else CACHED_GDEF_EMPTY,
		gsub_len = gsub_len,
		gdef_len = gdef_len,
	}
}

// The result borrows from the font data. Free it with
// `cached_gdef_destroy`.
@(private)
cached_gdef_make :: proc(gdef: ^read_fonts.Gdef, budget: ^Budget, allocator := context.allocator) -> Cached_Gdef {
	class_def :: proc(table: read_fonts.Class_Def, err: read_fonts.Read_Error, ok: bool) -> Class_Def {
		return class_def_make(table, err) if ok else nil
	}
	build_mark_sets :: proc(
		gdef: ^read_fonts.Gdef,
		budget: ^Budget,
		allocator: runtime.Allocator,
	) -> (
		mark_sets: [dynamic]Mark_Set,
		err: Exhausted,
	) {
		sets, sets_err, ok := read_fonts.gdef_mark_glyph_sets_def(gdef)
		if !ok || sets_err != nil {
			return make([dynamic]Mark_Set, allocator), .None
		}
		coverages := read_fonts.mark_glyph_sets_coverages(&sets)
		count := len(coverages.offsets)
		budget_work(budget, count) or_return
		budget_alloc(budget, [MARK_SET_COST]u8, count) or_return
		mark_sets = make([dynamic]Mark_Set, 0, count, allocator)
		it := read_fonts.array_of_offsets_iter(&coverages)
		for coverage, coverage_err in read_fonts.array_of_offsets_iter_next(&it) {
			set, set_err := mark_set_make(coverage, coverage_err, budget)
			if set_err != .None {
				delete(mark_sets)
				return nil, set_err
			}
			append(&mark_sets, set)
		}
		return mark_sets, .None
	}
	// An incomplete mark-set cache must not approve a filtering lookup.
	mark_sets, _ := build_mark_sets(gdef, budget, allocator)
	store, store_err, has_store := read_fonts.gdef_item_var_store(gdef)
	return Cached_Gdef {
		classes = class_def(read_fonts.gdef_glyph_class_def(gdef)),
		mark_classes = class_def(read_fonts.gdef_mark_attach_class_def(gdef)),
		mark_sets = mark_sets,
		var_store = store if has_store && store_err == nil else nil,
	}
}

// Takes the two results of reading the coverage: an unreadable one makes a set
// without glyphs.
@(private)
mark_set_make :: proc(
	coverage: read_fonts.Coverage_Table,
	coverage_err: read_fonts.Read_Error,
	budget: ^Budget,
) -> (
	set: Mark_Set,
	err: Exhausted,
) {
	coverage := coverage
	bitmap: Mark_Glyph_Set_Bitmap = Set_Digest{}
	if coverage_err == nil {
		bitmap = mark_glyph_set_bitmap_from_coverage(&coverage, budget) or_return
	}
	return Mark_Set{bitmap = bitmap, coverage = coverage_make(coverage, coverage_err)}, .None
}

@(private)
mark_set_covers :: #force_no_inline proc(self: ^Mark_Set, glyph_id: u32) -> bool {
	return coverage_covers(&self.coverage, font_types.Glyph_Id(glyph_id))
}

// Nil if there is none, or it can't be read. Borrowed: valid until the font's
// cache is freed.
// impl(LayoutTable)
@(private)
gsub_table_get_lookup :: proc(self: ^Gsub_Table, index: u16) -> ^Cached_Lookup {
	return lookup_cache_get(self.lookups, index)
}

// Nil if there is none, or it can't be read. Borrowed: valid until the font's
// cache is freed.
// impl(LayoutTable)
@(private)
gpos_table_get_lookup :: proc(self: ^Gpos_Table, index: u16) -> ^Cached_Lookup {
	return lookup_cache_get(self.lookups, index)
}

// The view of `cache` at the location `coords`. It borrows both.
@(private)
ot_data_make :: proc(
	cache: ^Ot_Cache,
	coords: []font_types.F2_Dot14,
	variations: read_fonts.Selected_Feature_Variations,
) -> Ot_Data {
	tables := &cache.tables.yoke if cache.tables != nil else &empty_tables
	var_store: ^read_fonts.Item_Variation_Store
	if store, ok := &tables.gdef.var_store.?; ok && len(coords) > 0 {
		var_store = store
	}
	return Ot_Data {
		cache = cache,
		tables = tables,
		var_store = var_store,
		coords = coords,
		feature_variations = {.Gsub = variations.gsub, .Gpos = variations.gpos},
		has_lookup_variations = variations.has_lookup_variations,
	}
}

@(private)
ot_data_gsub :: proc(self: ^Ot_Data) -> (table: Gsub_Table, ok: bool) {
	return Gsub_Table{lookups = &self.cache.gsub}, self.tables.gsub != nil
}

@(private)
ot_data_gpos :: proc(self: ^Ot_Data) -> (table: Gpos_Table, ok: bool) {
	return Gpos_Table{lookups = &self.cache.gpos}, self.tables.gpos != nil
}

@(private)
ot_data_layout_table :: proc(self: ^Ot_Data, table_index: Layout_Table_Kind) -> (table: Layout_Table, ok: bool) {
	switch table_index {
	case .Gsub:
		return self.tables.gsub.? or_return, true
	case .Gpos:
		return self.tables.gpos.? or_return, true
	}
	return {}, false
}

// The layout tables the font has, GSUB first.
@(private)
Ot_Data_Layout_Tables_Iter :: struct {
	data: ^Ot_Data, // Borrowed: valid while the cursor is used.
	// The number of the next kind to try.
	next: int,
}

@(private)
ot_data_layout_tables :: proc(self: ^Ot_Data) -> Ot_Data_Layout_Tables_Iter {
	return Ot_Data_Layout_Tables_Iter{data = self}
}

@(private)
ot_data_layout_tables_next :: proc(
	it: ^Ot_Data_Layout_Tables_Iter,
) -> (
	kind: Layout_Table_Kind,
	table: Layout_Table,
	ok: bool,
) {
	for it.next < len(Layout_Table_Kind) {
		kind = Layout_Table_Kind(it.next)
		it.next += 1
		if table, ok = ot_data_layout_table(it.data, kind); ok {
			return kind, table, true
		}
	}
	return {}, {}, false
}

@(private)
ot_data_has_glyph_classes :: proc(self: ^Ot_Data) -> bool {
	return self.tables.gdef.classes != nil
}

@(private)
ot_data_glyph_class :: proc(self: ^Ot_Data, glyph_id: u32) -> u16 {
	return u16(class_def_get(&self.tables.gdef.classes, font_types.Glyph_Id(glyph_id)))
}

@(private)
ot_data_glyph_mark_attachment_class :: proc(self: ^Ot_Data, glyph_id: u32) -> u16 {
	// Glyph props keep only the low bits, as in HarfBuzz.
	return u16(class_def_get(&self.tables.gdef.mark_classes, font_types.Glyph_Id(glyph_id)))
}

// The glyph's `Glyph_Props_Flags`, with a mark's attachment class in the
// high byte.
@(private)
ot_data_glyph_props :: proc(self: ^Ot_Data, glyph: font_types.Glyph_Id) -> u16 {
	glyph := u32(glyph)

	if props, cached := cache_get(&self.cache.gdef_glyph_props_cache, glyph); cached {
		return u16(props)
	}

	props: u16
	switch ot_data_glyph_class(self, glyph) {
	case 1:
		props = transmute(u16)Glyph_Props_Flags{.Base_Glyph}
	case 2:
		props = transmute(u16)Glyph_Props_Flags{.Ligature}
	case 3:
		class := ot_data_glyph_mark_attachment_class(self, glyph)
		props = (class << 8) | transmute(u16)Glyph_Props_Flags{.Mark}
	}

	cache_set(&self.cache.gdef_glyph_props_cache, glyph, u32(props))

	return props
}

@(private)
ot_data_is_mark_glyph :: #force_inline proc(self: ^Ot_Data, glyph_id: u32, set_index: u16) -> bool {
	if int(set_index) >= len(self.tables.gdef.mark_sets) {
		return false
	}
	set := &self.tables.gdef.mark_sets[set_index]
	if covers, settled := mark_glyph_set_bitmap_covers(&set.bitmap, glyph_id); settled {
		return covers
	}
	return mark_set_covers(set, glyph_id)
}

// Nil if there is none, or it can't be read. Borrowed: valid until the font's
// cache is freed.
@(private)
ot_data_lookup :: proc(self: ^Ot_Data, table_index: Layout_Table_Kind, lookup_index: u16) -> ^Cached_Lookup {
	// A missing table has no lookups.
	if table_index == .Gsub {
		return lookup_cache_get(&self.cache.gsub, lookup_index)
	}
	return lookup_cache_get(&self.cache.gpos, lookup_index)
}

// The delta of a variation index at the font's location, 0 if it has none.
// Charges the work to `max_ops`; `ok` is false once that budget is spent.
//
// A delta walks every region index of its delta set, evaluating the
// named region over every axis, and a set may list 65535 indices that
// all name the same region. Left uncharged, a lookup application that
// costs one operation could do that walk four times over.
@(private)
ot_data_compute_delta :: proc(
	self: ^Ot_Data,
	index: read_fonts.Delta_Set_Index,
	max_ops: ^i32,
) -> (
	delta: f32,
	ok: bool,
) {
	AXIS_STEPS_PER_OP :: 64
	store := self.var_store
	if store == nil {
		return 0, true
	}
	regions, axes: int
	sets := read_fonts.item_variation_store_item_variation_data(store)
	if data, err, present := read_fonts.array_of_nullable_offsets_get(&sets, int(index.outer)); present && err == nil {
		regions = len(read_fonts.item_variation_data_region_indexes(&data))
	}
	if list, err := read_fonts.item_variation_store_variation_region_list(store); err == nil {
		axes = int(read_fonts.variation_region_list_axis_count(&list))
	}
	// Both counts are 16-bit, so the quotient fits an i32.
	max_ops^ = intrinsics.saturating_sub(max_ops^, i32(regions * max(axes, 1) / AXIS_STEPS_PER_OP))
	if max_ops^ < 0 {
		return 0, false
	}
	// Keep the delta fractional; the caller rounds once when scaling.
	value := read_fonts.item_variation_store_compute_delta(store, index, self.coords) or_else font_types.F48_DOT16_ZERO
	return f32(font_types.f48_dot16_to_f64(value)), true
}

// The anchor's position in font units, moved by the font's variations. Charges
// its deltas to `max_ops`; `ok` is false once that budget is spent.
@(private)
ot_data_resolve_anchor :: proc(
	self: ^Ot_Data,
	anchor: ^read_fonts.Anchor_Table,
	max_ops: ^i32,
) -> (
	position: [2]f32,
	ok: bool,
) {
	position = {f32(read_fonts.anchor_table_x_coordinate(anchor)), f32(read_fonts.anchor_table_y_coordinate(anchor))}
	if self.var_store == nil {
		return position, true
	}
	// Keep the delta fractional; the caller rounds once when scaling,
	// matching HarfBuzz's Anchor::get_anchor.
	anchor_delta :: proc(
		self: ^Ot_Data,
		max_ops: ^i32,
		val: read_fonts.Device_Or_Variation_Index,
		err: read_fonts.Read_Error,
		present: bool,
	) -> (
		delta: f32,
		ok: bool,
	) {
		varix, is_index := val.(read_fonts.Variation_Index)
		if !present || err != nil || !is_index {
			return 0, true
		}
		return ot_data_compute_delta(
			self,
			read_fonts.Delta_Set_Index {
				outer = read_fonts.variation_index_delta_set_outer_index(&varix),
				inner = read_fonts.variation_index_delta_set_inner_index(&varix),
			},
			max_ops,
		)
	}
	position.x += anchor_delta(self, max_ops, read_fonts.anchor_table_x_device(anchor)) or_return
	position.y += anchor_delta(self, max_ops, read_fonts.anchor_table_y_device(anchor)) or_return
	return position, true
}

@(private = "file")
layout_table_script_list :: proc(self: ^Layout_Table) -> (list: read_fonts.Script_List, ok: bool) {
	switch &t in self {
	case read_fonts.Gsub:
		value, err := read_fonts.gsub_script_list(&t)
		return value, err == nil
	case read_fonts.Gpos:
		value, err := read_fonts.gpos_script_list(&t)
		return value, err == nil
	}
	return {}, false
}

@(private = "file")
layout_table_feature_list :: proc(self: ^Layout_Table) -> (list: read_fonts.Feature_List, ok: bool) {
	switch &t in self {
	case read_fonts.Gsub:
		value, err := read_fonts.gsub_feature_list(&t)
		return value, err == nil
	case read_fonts.Gpos:
		value, err := read_fonts.gpos_feature_list(&t)
		return value, err == nil
	}
	return {}, false
}

// The table's lookup variations, if it has any.
@(private)
layout_table_lookup_variations :: proc(self: ^Layout_Table) -> (variations: read_fonts.Lookup_Variations, ok: bool) {
	feature_variations := layout_table_feature_variations(self) or_return
	return read_fonts.feature_variations_lookup_variations(&feature_variations)
}

// The most lookup indices the lookup variations of a feature can add:
// the total length of its distinct lookup index lists.
//
// Each list is counted once, as when the variations are applied, but
// lists at different offsets may overlap, so the total is not bounded
// by the size of the table.
@(private)
lookup_variations_len :: proc(self: ^read_fonts.Lookup_Variations, feature_index: u16) -> (total: int) {
	table, ok := read_fonts.lookup_variations_feature_lookups(self, feature_index)
	if !ok {
		return 0
	}
	data := read_fonts.feature_lookups_offset_data(&table)
	offsets := make(map[u32]struct{}, context.temp_allocator)
	for record in read_fonts.feature_lookups_lookup_condition_records(&table) {
		offset := u32(read_fonts.lookup_condition_record_lookup_index_list_offset(record))
		if offset in offsets {
			continue
		}
		offsets[offset] = {}
		if list, err := read_fonts.lookup_condition_record_lookup_index_list(record, data); err == nil {
			total += int(read_fonts.lookup_index_list_lookup_index_count(&list))
		}
	}
	return total
}

@(private = "file")
layout_table_feature_variations :: proc(self: ^Layout_Table) -> (variations: read_fonts.Feature_Variations, ok: bool) {
	switch &t in self {
	case read_fonts.Gsub:
		value, err, present := read_fonts.gsub_feature_variations(&t)
		return value, present && err == nil
	case read_fonts.Gpos:
		value, err, present := read_fonts.gpos_feature_variations(&t)
		return value, present && err == nil
	}
	return {}, false
}

@(private = "file")
layout_table_script :: proc(self: ^Layout_Table, index: u16) -> (script: read_fonts.Script, ok: bool) {
	list := layout_table_script_list(self) or_return
	tagged, err := read_fonts.script_list_get(&list, index)
	return tagged.element, err == nil
}

@(private = "file")
layout_table_langsys_index :: proc(
	self: ^Layout_Table,
	script_index: u16,
	tag: font_types.Tag,
) -> (
	index: u16,
	ok: bool,
) {
	script := layout_table_script(self, script_index) or_return
	return read_fonts.script_lang_sys_index_for_tag(&script, tag)
}

@(private = "file")
layout_table_langsys :: proc(
	self: ^Layout_Table,
	script_index: u16,
	langsys_index: Maybe(u16),
) -> (
	langsys: read_fonts.Lang_Sys,
	ok: bool,
) {
	script := layout_table_script(self, script_index) or_return
	index, has_index := langsys_index.?
	if !has_index {
		value, err, present := read_fonts.script_default_lang_sys(&script)
		return value, present && err == nil
	}
	records := read_fonts.script_lang_sys_records(&script)
	if int(index) >= len(records) {
		return {}, false
	}
	value, err := read_fonts.lang_sys_record_lang_sys(records[index], read_fonts.script_offset_data(&script))
	return value, err == nil
}

@(private)
layout_table_feature :: proc(self: ^Layout_Table, index: u16) -> (feature: read_fonts.Layout_Feature, ok: bool) {
	list := layout_table_feature_list(self) or_return
	tagged, err := read_fonts.feature_list_get(&list, index)
	return tagged.element, err == nil
}

@(private)
layout_table_feature_tag :: proc(self: ^Layout_Table, index: u16) -> (tag: font_types.Tag, ok: bool) {
	list := layout_table_feature_list(self) or_return
	tagged, err := read_fonts.feature_list_get(&list, index)
	return tagged.tag, err == nil
}

// The feature that replaces the feature at `feature_index` under the
// feature variation record at `variation_index`.
@(private)
layout_table_feature_substitution :: proc(
	self: ^Layout_Table,
	variation_index: u32,
	feature_index: u16,
) -> (
	feature: read_fonts.Layout_Feature,
	ok: bool,
) {
	feature_variations := layout_table_feature_variations(self) or_return
	records := read_fonts.feature_variations_feature_variation_records(&feature_variations)
	if int(variation_index) >= len(records) {
		return {}, false
	}
	subst_table, subst_err, present := read_fonts.feature_variation_record_feature_table_substitution(
		records[variation_index],
		read_fonts.feature_variations_offset_data(&feature_variations),
	)
	if !present || subst_err != nil {
		return {}, false
	}
	subst_records := read_fonts.feature_table_substitution_substitutions(&subst_table)
	ix := support.binary_search_by(
		subst_records,
		feature_index,
		proc(subst: read_fonts.Feature_Table_Substitution_Record, feature_index: u16) -> slice.Ordering {
			return slice.cmp(read_fonts.feature_table_substitution_record_feature_index(subst), feature_index)
		},
	) or_return
	value, err := read_fonts.feature_table_substitution_record_alternate_feature(
		subst_records[ix],
		read_fonts.feature_table_substitution_offset_data(&subst_table),
	)
	return value, err == nil
}

@(private)
layout_table_feature_index :: proc(self: ^Layout_Table, tag: font_types.Tag) -> (index: u16, ok: bool) {
	list := layout_table_feature_list(self) or_return
	for feature, i in read_fonts.feature_list_feature_records(&list) {
		if read_fonts.feature_record_feature_tag(feature) == tag {
			return u16(i), true
		}
	}
	return 0, false
}

@(private)
layout_table_lookup_count :: proc(self: ^Layout_Table) -> u16 {
	switch &t in self {
	case read_fonts.Gsub:
		list, err := read_fonts.gsub_lookup_list(&t)
		return read_fonts.selected_lookup_list_lookup_count(&list) if err == nil else 0
	case read_fonts.Gpos:
		list, err := read_fonts.gpos_lookup_list(&t)
		return read_fonts.selected_lookup_list_lookup_count(&list) if err == nil else 0
	}
	return 0
}

// hb_ot_layout_table_select_script
// Returns true + index and tag of the first found script tag in the given GSUB or GPOS table
// or false + index and tag if falling back to a default script.
@(private)
layout_table_select_script :: proc(
	self: ^Layout_Table,
	script_tags: []font_types.Tag,
) -> (
	found: bool,
	index: u16,
	tag: font_types.Tag,
	ok: bool,
) {
	list := layout_table_script_list(self) or_return
	selected := read_fonts.script_list_select(&list, script_tags) or_return
	return !selected.is_fallback, selected.index, selected.tag, true
}

// hb_ot_layout_script_select_language
// Returns the index of the first found language tag in the given GSUB or GPOS table,
// underneath the specified script index.
@(private)
layout_table_select_script_language :: proc(
	self: ^Layout_Table,
	script_index: u16,
	lang_tags: []font_types.Tag,
) -> (
	index: u16,
	ok: bool,
) {
	for tag in lang_tags {
		if index, ok = layout_table_langsys_index(self, script_index, tag); ok {
			return index, true
		}
	}

	// try finding 'dflt'
	if index, ok = layout_table_langsys_index(self, script_index, TAG_DEFAULT_LANGUAGE); ok {
		return index, true
	}

	return 0, false
}

// hb_ot_layout_language_get_required_feature
// Returns the index and tag of a required feature in the given GSUB or GPOS table,
// underneath the specified script and language.
@(private)
layout_table_get_required_language_feature :: proc(
	self: ^Layout_Table,
	script_index: u16,
	lang_index: Maybe(u16),
) -> (
	index: u16,
	tag: font_types.Tag,
	ok: bool,
) {
	sys := layout_table_langsys(self, script_index, lang_index) or_return
	idx := read_fonts.lang_sys_required_feature_index(&sys)
	if idx == 0xFFFF {
		return 0, {}, false
	}
	tag = layout_table_feature_tag(self, idx) or_return
	return idx, tag, true
}

// The features underneath a script and language, in the order
// `layout_table_find_language_feature` searches them.
@(private)
Language_Features_Iter :: struct {
	indices: []font_types.Big_Endian(u16), // Borrowed from the font.
	records: []read_fonts.Feature_Record, // Borrowed from the font.
	// The number of the next index.
	next:    int,
}

@(private)
layout_table_language_features :: proc(
	self: ^Layout_Table,
	script_index: u16,
	lang_index: Maybe(u16),
) -> (
	it: Language_Features_Iter,
) {
	if sys, ok := layout_table_langsys(self, script_index, lang_index); ok {
		it.indices = read_fonts.lang_sys_feature_indices(&sys)
	}
	if list, ok := layout_table_feature_list(self); ok {
		it.records = read_fonts.feature_list_feature_records(&list)
	}
	return it
}

// Skips the indices beyond the feature list, as the search does.
@(private)
language_features_next :: proc(it: ^Language_Features_Iter) -> (index: u16, tag: font_types.Tag, ok: bool) {
	for it.next < len(it.indices) {
		index = font_types.big_endian_get(it.indices[it.next])
		it.next += 1
		if int(index) < len(it.records) {
			return index, read_fonts.feature_record_feature_tag(it.records[index]), true
		}
	}
	return 0, {}, false
}

// hb_ot_layout_language_find_feature
// Returns the index of a given feature tag in the given GSUB or GPOS table,
// underneath the specified script and language.
@(private)
layout_table_find_language_feature :: proc(
	self: ^Layout_Table,
	script_index: u16,
	lang_index: Maybe(u16),
	feature_tag: font_types.Tag,
) -> (
	index: u16,
	ok: bool,
) {
	sys := layout_table_langsys(self, script_index, lang_index) or_return
	list := layout_table_feature_list(self) or_return
	return read_fonts.lang_sys_feature_index_for_tag(&sys, &list, feature_tag)
}

// Blocklist specific broken GDEF tables identified by the combination of
// GDEF, GSUB, and GPOS table lengths. Nuke the GDEF tables to avoid
// unwanted width-zeroing.
//
// In certain versions of Times New Roman Italic and Bold Italic,
// ASCII double quotation mark U+0022 has wrong glyph class 3 (mark)
// in GDEF. Many versions of Tahoma have bad GDEF tables that
// incorrectly classify some spacing marks such as certain IPA
// symbols as glyph class 3. So do older versions of Microsoft
// Himalaya, and the version of Cantarell shipped by Ubuntu 16.04.
//
// See https://lists.freedesktop.org/archives/harfbuzz/2016-February/005489.html
//     https://bugzilla.mozilla.org/show_bug.cgi?id=1279925
//     https://bugzilla.mozilla.org/show_bug.cgi?id=1279693
//     https://bugzilla.mozilla.org/show_bug.cgi?id=1279875
//
// Upstream: hb-ot-layout.cc OT::GDEF::is_blocklisted
@(private)
is_gdef_blocklisted :: proc(gdef_len: u32, gsub_len: u32, gpos_len: u32) -> bool {
	key := HB_CODEPOINT_ENCODE3(gdef_len, gsub_len, gpos_len)
	return slice.contains(blocklist[:], key)
}

// The keys of `is_gdef_blocklisted`: the three lengths packed as
// `HB_CODEPOINT_ENCODE3` packs them, written out so that the table is
// constant.
@(private = "file", rodata)
blocklist := [?]u64 {
	// Windows 7? timesi.ttf
	442 << 42 | 2874 << 21 | 42038,
	// Windows 7? timesbi.ttf
	430 << 42 | 2874 << 21 | 40662,
	// Windows 7 timesi.ttf
	442 << 42 | 2874 << 21 | 39116,
	// Windows 7 timesbi.ttf
	430 << 42 | 2874 << 21 | 39374,
	// OS X 10.11.3 Times New Roman Italic.ttf
	490 << 42 | 3046 << 21 | 41638,
	// OS X 10.11.3 Times New Roman Bold Italic.ttf
	478 << 42 | 3046 << 21 | 41902,
	// tahoma.ttf from Windows 8
	898 << 42 | 12554 << 21 | 46470,
	// tahomabd.ttf from Windows 8
	910 << 42 | 12566 << 21 | 47732,
	// tahoma.ttf from Windows 8.1
	928 << 42 | 23298 << 21 | 59332,
	// tahomabd.ttf from Windows 8.1
	940 << 42 | 23310 << 21 | 60732,
	// tahoma.ttf v6.04 from Windows 8.1 x64
	964 << 42 | 23836 << 21 | 60072,
	// tahomabd.ttf v6.04 from Windows 8.1 x64
	976 << 42 | 23832 << 21 | 61456,
	// tahoma.ttf from Windows 10
	994 << 42 | 24474 << 21 | 60336,
	// tahomabd.ttf from Windows 10
	1006 << 42 | 24470 << 21 | 61740,
	// tahoma.ttf v6.91 from Windows 10 x64
	1006 << 42 | 24576 << 21 | 61346,
	// tahomabd.ttf v6.91 from Windows 10 x64
	1018 << 42 | 24572 << 21 | 62828,
	// tahoma.ttf from Windows 10 AU
	1006 << 42 | 24576 << 21 | 61352,
	// tahomabd.ttf from Windows 10 AU
	1018 << 42 | 24572 << 21 | 62834,
	// Tahoma.ttf from Mac OS X 10.9
	832 << 42 | 7324 << 21 | 47162,
	// Tahoma Bold.ttf from Mac OS X 10.9
	844 << 42 | 7302 << 21 | 45474,
	// himalaya.ttf from Windows 7
	180 << 42 | 13054 << 21 | 7254,
	// himalaya.ttf from Windows 8
	192 << 42 | 12638 << 21 | 7254,
	// himalaya.ttf from Windows 8.1
	192 << 42 | 12690 << 21 | 7254,
	// cantarell-fonts-0.0.21 Cantarell-Regular.otf / Cantarell-Oblique.otf
	188 << 42 | 248 << 21 | 3852,
	// cantarell-fonts-0.0.21 Cantarell-Bold.otf / Cantarell-Bold-Oblique.otf
	188 << 42 | 264 << 21 | 3426,
	// padauk-2.80/Padauk.ttf RHEL 7.2
	1058 << 42 | 47032 << 21 | 11818,
	// padauk-2.80/Padauk-Bold.ttf RHEL 7.2
	1046 << 42 | 47030 << 21 | 12600,
	// padauk-2.80/Padauk.ttf Ubuntu 16.04
	1058 << 42 | 71796 << 21 | 16770,
	// padauk-2.80/Padauk-Bold.ttf Ubuntu 16.04
	1046 << 42 | 71790 << 21 | 17862,
	// padauk-2.80/Padauk-book.ttf
	1046 << 42 | 71788 << 21 | 17112,
	// padauk-2.80/Padauk-bookbold.ttf
	1058 << 42 | 71794 << 21 | 17514,
	// padauk-3.0/Padauk-book.ttf
	1330 << 42 | 109904 << 21 | 57938,
	// padauk-3.0/Padauk-bookbold.ttf
	1330 << 42 | 109904 << 21 | 58972,
	// Padauk.ttf "Version 2.5", https://crbug.com/681813
	1004 << 42 | 59092 << 21 | 14836,
	// Courier New.ttf from macOS 15
	588 << 42 | 5078 << 21 | 14418,
	// Courier New Bold.ttf from macOS 15
	588 << 42 | 5078 << 21 | 14238,
	// cour.ttf from Windows 10
	894 << 42 | 17162 << 21 | 33960,
	// courbd.ttf from Windows 10
	894 << 42 | 17154 << 21 | 34472,
	// cour.ttf from Windows 8.1
	816 << 42 | 7868 << 21 | 17052,
	// courbd.ttf from Windows 8.1
	816 << 42 | 7868 << 21 | 17138,
}
