package mln_third_party_read_fonts

// OpenType Layout common table formats
//
// The tables themselves are in generated_layout.odin.

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// The subtable at `offset`, read as a `T`.
layout_lookup_get_subtable :: proc(
	self: ^Layout_Lookup,
	$T: typeid,
	offset: font_types.Offset16,
) -> (
	value: T,
	err: Read_Error,
) {
	return layout_lookup_resolve_offset(self, T, offset)
}

// The proc group `extension_lookup_extension(self: ^Ext) -> (value: T, err:
// Read_Error)` gives the subtable behind an extension subtable. GPOS and GSUB
// have different concrete types for their extension lookups, and each has a
// member in the group, marked `impl(ExtensionLookup)`.

// An array of subtables, maybe behind extension lookups
//
// This is used to implement more ergonomic access to lookup subtables for GPOS
// & GSUB lookup tables.
//
// The group `extension_lookup_extension` has a member for `Ext`, which gives a
// `T`.
Subtables :: union($T: typeid, $Ext: typeid) #no_nil {
	Array_Of_Offsets(T, font_types.Offset16, struct {}),
	Array_Of_Offsets(Ext, font_types.Offset16, struct {}),
}

// create a new subtables array given offsets to non-extension subtables
@(private)
subtables_make :: proc(
	$T: typeid,
	$Ext: typeid,
	offsets: []font_types.Big_Endian(font_types.Offset16),
	data: Font_Data,
) -> Subtables(T, Ext) {
	return array_of_offsets_make(T, offsets, data)
}

// create a new subtables array given offsets to extension subtables
@(private)
subtables_make_extension :: proc(
	$T: typeid,
	$Ext: typeid,
	offsets: []font_types.Big_Endian(font_types.Offset16),
	data: Font_Data,
) -> Subtables(T, Ext) {
	return array_of_offsets_make(Ext, offsets, data)
}

// The number of subtables in this collection
subtables_len :: proc(self: ^Subtables($T, $Ext)) -> int {
	switch &inner in self {
	case Array_Of_Offsets(T, font_types.Offset16, struct {}):
		return array_of_offsets_len(&inner)
	case Array_Of_Offsets(Ext, font_types.Offset16, struct {}):
		return array_of_offsets_len(&inner)
	}
	return 0
}

subtables_is_empty :: proc(self: ^Subtables($T, $Ext)) -> bool {
	return subtables_len(self) == 0
}

// Return the subtable at the given index
subtables_get :: proc(self: ^Subtables($T, $Ext), idx: int) -> (value: T, err: Read_Error) {
	switch &inner in self {
	case Array_Of_Offsets(T, font_types.Offset16, struct {}):
		return array_of_offsets_get(&inner, idx)
	case Array_Of_Offsets(Ext, font_types.Offset16, struct {}):
		ext := array_of_offsets_get(&inner, idx) or_return
		return extension_lookup_extension(&ext)
	}
	return
}

// Each subtable, resolved (and its extension followed) as it is encountered.
// Exactly one of the two iterators is set.
Subtables_Iter :: struct($T: typeid, $Ext: typeid) {
	left:  Maybe(Array_Of_Offsets_Iter(T, font_types.Offset16, struct {})),
	right: Maybe(Array_Of_Offsets_Iter(Ext, font_types.Offset16, struct {})),
}

// Return an iterator over all the subtables in the collection
subtables_iter :: proc(self: ^Subtables($T, $Ext)) -> Subtables_Iter(T, Ext) {
	it: Subtables_Iter(T, Ext)
	switch &inner in self {
	case Array_Of_Offsets(T, font_types.Offset16, struct {}):
		it.left = array_of_offsets_iter(&inner)
	case Array_Of_Offsets(Ext, font_types.Offset16, struct {}):
		it.right = array_of_offsets_iter(&inner)
	}
	return it
}

subtables_iter_next :: proc(it: ^Subtables_Iter($T, $Ext)) -> (value: T, err: Read_Error, ok: bool) {
	if left, has_left := &it.left.?; has_left {
		return array_of_offsets_iter_next(left)
	}
	right := (&it.right.?) or_return
	ext, ext_err := array_of_offsets_iter_next(right) or_return
	if ext_err != nil {
		return {}, ext_err, true
	}
	value, err = extension_lookup_extension(&ext)
	return value, err, true
}

// Which features variation indices were selected for a given location.
//
// This selects feature variation records only. Lookup variations are applied
// per feature with `feature_variations_lookup_variations`.
Selected_Feature_Variations :: struct {
	// Feature variation index for the GSUB table.
	gsub:                  Maybe(u32),
	// Feature variation index for the GPOS table.
	gpos:                  Maybe(u32),
	// True if either table has lookup variations, which then have to be
	// resolved per feature.
	has_lookup_variations: bool,
}

// Selects the feature variation indices for the given font and coordinates.
//
// `tables` is any table provider.
selected_feature_variations_make :: proc(
	tables: ^$P,
	coords: []font_types.F2_Dot14,
) -> (
	selected: Selected_Feature_Variations,
) {
	// GSUB's, then GPOS's.
	feature_var_tables: [2]Feature_Variations
	readable: [2]bool
	if gsub, gsub_err := table_provider_gsub(tables); gsub_err == nil {
		table, err, ok := gsub_feature_variations(&gsub)
		feature_var_tables[0], readable[0] = table, ok && err == nil
	}
	if gpos, gpos_err := table_provider_gpos(tables); gpos_err == nil {
		table, err, ok := gpos_feature_variations(&gpos)
		feature_var_tables[1], readable[1] = table, ok && err == nil
	}
	store: Item_Variation_Store
	has_store := false
	if readable[0] || readable[1] {
		if gdef, gdef_err := table_provider_gdef(tables); gdef_err == nil {
			table, err, ok := gdef_item_var_store(&gdef)
			store, has_store = table, ok && err == nil
		}
	}
	for &table, i in feature_var_tables {
		if !readable[i] {
			continue
		}
		if _, ok := feature_variations_lookup_variations(&table); ok {
			selected.has_lookup_variations = true
			break
		}
	}
	indices: [2]Maybe(u32)
	for &table, i in feature_var_tables {
		if !readable[i] {
			continue
		}
		deltas := store_deltas(&store if has_store else nil, coords)
		indices[i] = feature_variations_index_for_coords_with_delta(&table, coords, store_deltas_call, &deltas)
	}
	selected.gsub, selected.gpos = indices[0], indices[1]
	return selected
}

@(private)
bit_storage :: proc "contextless" (v: u32) -> u32 {
	return 32 - u32(intrinsics.count_leading_zeros(v))
}

// The covered glyphs, in coverage order.
Coverage_Table_Iter :: struct {
	// Exactly one of the four holds the table's data, by format.
	format1:  []font_types.Big_Endian(font_types.Glyph_Id16), // Borrowed: valid until the font data is freed.
	format2:  []Range_Record, // Borrowed: valid until the font data is freed.
	format3:  []font_types.Big_Endian(font_types.Glyph_Id24), // Borrowed: valid until the font data is freed.
	format4:  []Range_Record2, // Borrowed: valid until the font data is freed.
	// The next item of the array, or range record, to visit.
	index:    int,
	// The glyphs of the range record being visited.
	range:    Range_Record2_Iter,
	in_range: bool,
}

// Iterates over the covered glyphs, in coverage order.
coverage_table_iter :: proc(self: ^Coverage_Table) -> Coverage_Table_Iter {
	it: Coverage_Table_Iter
	switch &t in self {
	case Coverage_Format1:
		it.format1 = coverage_format1_glyph_array(&t)
	case Coverage_Format2:
		it.format2 = coverage_format2_range_records(&t)
	case Coverage_Format3:
		it.format3 = coverage_format3_glyph_array(&t)
	case Coverage_Format4:
		it.format4 = coverage_format4_range_records(&t)
	}
	return it
}

coverage_table_iter_next :: proc(it: ^Coverage_Table_Iter) -> (glyph: font_types.Glyph_Id, ok: bool) {
	if it.format1 != nil {
		if it.index < len(it.format1) {
			g := it.format1[it.index]
			it.index += 1
			return font_types.Glyph_Id(font_types.big_endian_get(g)), true
		}
		return
	}
	if it.format2 != nil || it.format4 != nil {
		for {
			if it.in_range {
				if g, g_ok := range_record2_iter_next(&it.range); g_ok {
					return g, true
				}
				it.in_range = false
			}
			if it.format2 != nil {
				if it.index >= len(it.format2) {
					return
				}
				r := it.format2[it.index]
				it.index += 1
				it.range = {
					next = u32(range_record_start_glyph_id(r)),
					end  = u32(range_record_end_glyph_id(r)),
				}
			} else {
				if it.index >= len(it.format4) {
					return
				}
				r := it.format4[it.index]
				it.index += 1
				it.range = range_record2_iter(r)
			}
			it.in_range = true
		}
	}
	if it.index < len(it.format3) {
		g := it.format3[it.index]
		it.index += 1
		return font_types.glyph_id_from_glyph_id24(font_types.big_endian_get(g)), true
	}
	return
}

// If this glyph is covered, returns its index without narrowing it.
coverage_table_get :: #force_inline proc(self: ^Coverage_Table, gid: font_types.Glyph_Id) -> (index: u32, ok: bool) {
	#partial switch &t in self {
	case Coverage_Format1:
		return u32(coverage_format1_get(&t, gid) or_return), true
	case Coverage_Format2:
		return u32(coverage_format2_get(&t, gid) or_return), true
	}
	return coverage_table_get_wide(self, gid)
}

// Out of line so that the common formats stay small enough to inline.
@(private = "file")
coverage_table_get_wide :: #force_no_inline proc(
	self: ^Coverage_Table,
	gid: font_types.Glyph_Id,
) -> (
	index: u32,
	ok: bool,
) {
	#partial switch &t in self {
	case Coverage_Format3:
		return coverage_format3_get(&t, gid)
	case Coverage_Format4:
		return coverage_format4_get(&t, gid)
	}
	return 0, false
}

// Return the number of glyphs in this table
coverage_table_population :: proc(self: ^Coverage_Table) -> int {
	switch &t in self {
	case Coverage_Format1:
		return coverage_format1_population(&t)
	case Coverage_Format2:
		return coverage_format2_population(&t)
	case Coverage_Format3:
		return int(font_types.uint24_to_u32(coverage_format3_glyph_count(&t)))
	case Coverage_Format4:
		acc := 0
		for record in coverage_format4_range_records(&t) {
			acc = intrinsics.saturating_add(acc, range_record2_population(record))
		}
		return acc
	}
	return 0
}

// Return the cost of looking up a glyph in this table
coverage_table_cost :: proc(self: ^Coverage_Table) -> u32 {
	switch &t in self {
	case Coverage_Format1:
		return coverage_format1_cost(&t)
	case Coverage_Format2:
		return coverage_format2_cost(&t)
	case Coverage_Format3:
		return bit_storage(font_types.uint24_to_u32(coverage_format3_glyph_count(&t)))
	case Coverage_Format4:
		return bit_storage(font_types.uint24_to_u32(coverage_format4_range_count(&t)))
	}
	return 0
}

// If this glyph is in the coverage table, returns its index
coverage_format1_get :: proc(self: ^Coverage_Format1, gid: font_types.Glyph_Id) -> (index: u16, ok: bool) {
	// `gid.try_into().ok()?`, without building the error
	if u32(gid) > u32(max(u16)) {
		return
	}
	gid16 := font_types.Glyph_Id16(u16(gid))
	be_glyph := font_types.big_endian_from(gid16)
	idx := support.binary_search_by(
		coverage_format1_glyph_array(self),
		be_glyph,
		proc(
			item: font_types.Big_Endian(font_types.Glyph_Id16),
			key: font_types.Big_Endian(font_types.Glyph_Id16),
		) -> slice.Ordering {
			return font_types.big_endian_cmp(item, key)
		},
	) or_return
	return u16(idx), true
}

// Return the number of glyphs in this table
coverage_format1_population :: proc(self: ^Coverage_Format1) -> int {
	return int(coverage_format1_glyph_count(self))
}

// Return the cost of looking up a glyph in this table
coverage_format1_cost :: proc(self: ^Coverage_Format1) -> u32 {
	return bit_storage(u32(coverage_format1_glyph_count(self)))
}

// If this glyph is in the coverage table, returns its index
coverage_format2_get :: proc(self: ^Coverage_Format2, gid: font_types.Glyph_Id) -> (index: u16, ok: bool) {
	// `gid.try_into().ok()?`, without building the error
	if u32(gid) > u32(max(u16)) {
		return
	}
	gid := font_types.Glyph_Id16(u16(gid))
	records := coverage_format2_range_records(self)
	idx := support.binary_search_by(
		records,
		gid,
		proc(rec: Range_Record, gid: font_types.Glyph_Id16) -> slice.Ordering {
			if range_record_end_glyph_id(rec) < gid {
				return .Less
			}
			if range_record_start_glyph_id(rec) > gid {
				return .Greater
			}
			return .Equal
		},
	) or_return
	rec := &records[idx]
	// subtract first to avoid u16 overflow (https://github.com/googlefonts/fontations/issues/1887)
	sum, overflow := intrinsics.overflow_add(
		range_record_start_coverage_index(rec^),
		u16(gid) - u16(range_record_start_glyph_id(rec^)),
	)
	if overflow {
		return
	}
	return sum, true
}

// Return the number of glyphs in this table
coverage_format2_population :: proc(self: ^Coverage_Format2) -> int {
	acc := 0
	for record in coverage_format2_range_records(self) {
		acc = intrinsics.saturating_add(acc, range_record_population(record))
	}
	return acc
}

// Return the cost of looking up a glyph in this table
coverage_format2_cost :: proc(self: ^Coverage_Format2) -> u32 {
	return bit_storage(u32(coverage_format2_range_count(self)))
}

// The glyphs `start..=end`.
Range_Record_Iter :: struct {
	next:      u16,
	end:       u16,
	exhausted: bool,
}

range_record_iter_next :: proc(it: ^Range_Record_Iter) -> (glyph: font_types.Glyph_Id16, ok: bool) {
	if it.exhausted || it.next > it.end {
		return
	}
	g := it.next
	if it.next < it.end {
		it.next += 1
	} else {
		it.exhausted = true
	}
	return font_types.Glyph_Id16(g), true
}

// Return the number of glyphs in this record
range_record_population :: proc(self: Range_Record) -> int {
	start := int(u32(range_record_start_glyph_id(self)))
	end := int(u32(range_record_end_glyph_id(self)))
	if start > end {
		return 0
	}
	return end - start + 1
}

// If this glyph is in the coverage table, returns its index
coverage_format3_get :: proc(self: ^Coverage_Format3, gid: font_types.Glyph_Id) -> (index: u32, ok: bool) {
	gid := font_types.glyph_id24_make_checked(u32(gid)) or_return
	idx := support.binary_search_by(
		coverage_format3_glyph_array(self),
		font_types.big_endian_from(gid),
		proc(
			item: font_types.Big_Endian(font_types.Glyph_Id24),
			key: font_types.Big_Endian(font_types.Glyph_Id24),
		) -> slice.Ordering {
			return font_types.big_endian_cmp(item, key)
		},
	) or_return
	return u32(idx), true
}

// If this glyph is in the coverage table, returns its index
coverage_format4_get :: proc(self: ^Coverage_Format4, gid: font_types.Glyph_Id) -> (index: u32, ok: bool) {
	gid := u32(gid)
	records := coverage_format4_range_records(self)
	idx := support.binary_search_by(records, gid, proc(r: Range_Record2, gid: u32) -> slice.Ordering {
		if font_types.glyph_id24_to_u32(range_record2_end_glyph_id(r)) < gid {
			return .Less
		}
		if font_types.glyph_id24_to_u32(range_record2_start_glyph_id(r)) > gid {
			return .Greater
		}
		return .Equal
	}) or_return
	record := &records[idx]
	diff, underflow := intrinsics.overflow_sub(
		gid,
		font_types.glyph_id24_to_u32(range_record2_start_glyph_id(record^)),
	)
	if underflow {
		return
	}
	sum, overflow := intrinsics.overflow_add(
		font_types.uint24_to_u32(range_record2_start_coverage_index(record^)),
		diff,
	)
	if overflow || sum > font_types.uint24_to_u32(font_types.UINT24_MAX) {
		return
	}
	return sum, true
}

// The glyphs `start..=end`.
Range_Record2_Iter :: struct {
	next:      u32,
	end:       u32,
	exhausted: bool,
}

// Iterates over the glyphs in this range.
range_record2_iter :: proc(self: Range_Record2) -> Range_Record2_Iter {
	return {
		next = font_types.glyph_id24_to_u32(range_record2_start_glyph_id(self)),
		end = font_types.glyph_id24_to_u32(range_record2_end_glyph_id(self)),
	}
}

range_record2_iter_next :: proc(it: ^Range_Record2_Iter) -> (glyph: font_types.Glyph_Id, ok: bool) {
	if it.exhausted || it.next > it.end {
		return
	}
	g := it.next
	if it.next < it.end {
		it.next += 1
	} else {
		it.exhausted = true
	}
	return font_types.Glyph_Id(g), true
}

// Return the number of glyphs in this record
range_record2_population :: proc(self: Range_Record2) -> int {
	n, underflow := intrinsics.overflow_sub(
		font_types.glyph_id24_to_u32(range_record2_end_glyph_id(self)),
		font_types.glyph_id24_to_u32(range_record2_start_glyph_id(self)),
	)
	if underflow {
		return 0
	}
	return int(n) + 1
}

// Get the class for this glyph id
class_def_format1_get :: proc(self: ^Class_Def_Format1, gid: font_types.Glyph_Id) -> u16 {
	idx, underflow := intrinsics.overflow_sub(u32(gid), u32(class_def_format1_start_glyph_id(self)))
	if underflow {
		return 0
	}
	values := class_def_format1_class_value_array(self)
	if u64(idx) >= u64(len(values)) {
		return 0
	}
	return font_types.big_endian_get(values[idx])
}

// Each glyph and its class.
Class_Def_Format1_Iter :: struct {
	start:  u16,
	values: []font_types.Big_Endian(u16), // Borrowed: valid until the font data is freed.
	index:  int,
}

// Iterate over each glyph and its class.
class_def_format1_iter :: proc(self: ^Class_Def_Format1) -> Class_Def_Format1_Iter {
	start := class_def_format1_start_glyph_id(self)
	return {start = u16(start), values = class_def_format1_class_value_array(self)}
}

class_def_format1_iter_next :: proc(
	it: ^Class_Def_Format1_Iter,
) -> (
	glyph: font_types.Glyph_Id16,
	class: u16,
	ok: bool,
) {
	if it.index >= len(it.values) {
		return
	}
	i := it.index
	val := it.values[i]
	it.index += 1
	gid := intrinsics.saturating_add(it.start, u16(i)) // `i as u16` truncates
	return font_types.Glyph_Id16(gid), font_types.big_endian_get(val), true
}

// Return the number of glyphs explicitly assigned to a class in this table
class_def_format1_population :: proc(self: ^Class_Def_Format1) -> int {
	return int(class_def_format1_glyph_count(self))
}

// Return the cost of looking up a glyph in this table
class_def_format1_cost :: proc(self: ^Class_Def_Format1) -> u32 {
	return 1
}

// Get the class for this glyph id
class_def_format2_get :: proc(self: ^Class_Def_Format2, gid: font_types.Glyph_Id) -> u16 {
	gid := u32(gid)
	records := class_def_format2_class_range_records(self)
	ix, found := support.binary_search_by(records, gid, proc(rec: Class_Range_Record, gid: u32) -> slice.Ordering {
		return slice.cmp(u32(class_range_record_start_glyph_id(rec)), gid)
	})
	if !found {
		ix = usize_saturating_sub(ix, 1)
	}
	if ix < len(records) {
		record := records[ix]
		start := u32(class_range_record_start_glyph_id(record))
		end := u32(class_range_record_end_glyph_id(record))
		if start <= gid && gid <= end {
			return class_range_record_class(record)
		}
	}
	return 0
}

// Each glyph and its class.
Class_Def_Format2_Iter :: struct {
	records:  []Class_Range_Record, // Borrowed: valid until the font data is freed.
	index:    int,
	range:    Range_Record_Iter,
	class:    u16,
	in_range: bool,
}

// Iterate over each glyph and its class.
class_def_format2_iter :: proc(self: ^Class_Def_Format2) -> Class_Def_Format2_Iter {
	return {records = class_def_format2_class_range_records(self)}
}

class_def_format2_iter_next :: proc(
	it: ^Class_Def_Format2_Iter,
) -> (
	glyph: font_types.Glyph_Id16,
	class: u16,
	ok: bool,
) {
	for {
		if it.in_range {
			if g, g_ok := range_record_iter_next(&it.range); g_ok {
				return g, it.class, true
			}
			it.in_range = false
		}
		if it.index >= len(it.records) {
			return
		}
		range := it.records[it.index]
		it.index += 1
		start := u16(class_range_record_start_glyph_id(range))
		end := u16(class_range_record_end_glyph_id(range))
		it.range = {
			next = start,
			end  = end,
		}
		it.class = class_range_record_class(range)
		it.in_range = true
	}
}

// Return the number of glyphs explicitly assigned to a class in this table
class_def_format2_population :: proc(self: ^Class_Def_Format2) -> int {
	acc := 0
	for record in class_def_format2_class_range_records(self) {
		acc = intrinsics.saturating_add(acc, class_range_record_population(record))
	}
	return acc
}

// Return the cost of looking up a glyph in this table
class_def_format2_cost :: proc(self: ^Class_Def_Format2) -> u32 {
	return bit_storage(u32(class_def_format2_class_range_count(self)))
}

// Return the number of glyphs explicitly assigned to a class in this table
class_range_record_population :: proc(self: Class_Range_Record) -> int {
	start := int(u32(class_range_record_start_glyph_id(self)))
	end := int(u32(class_range_record_end_glyph_id(self)))
	if start > end {
		return 0
	}
	return end - start + 1
}

// Get the class for this glyph id
class_def_format3_get :: proc(self: ^Class_Def_Format3, gid: font_types.Glyph_Id) -> u32 {
	gid := u32(gid)
	if gid > font_types.uint24_to_u32(font_types.UINT24_MAX) {
		return 0
	}
	index, underflow := intrinsics.overflow_sub(
		gid,
		font_types.glyph_id24_to_u32(class_def_format3_start_glyph_id(self)),
	)
	if underflow {
		return 0
	}
	values := class_def_format3_class_value_array(self)
	if u64(index) >= u64(len(values)) {
		return 0
	}
	return font_types.uint24_to_u32(font_types.big_endian_get(values[index]))
}

// Get the class for this glyph id
class_def_format4_get :: proc(self: ^Class_Def_Format4, gid: font_types.Glyph_Id) -> u32 {
	gid := u32(gid)
	records := class_def_format4_class_range_records(self)
	index, found := support.binary_search_by(records, gid, proc(r: Class_Range_Record2, gid: u32) -> slice.Ordering {
		return slice.cmp(font_types.glyph_id24_to_u32(class_range_record2_start_glyph_id(r)), gid)
	})
	if !found {
		index = usize_saturating_sub(index, 1)
	}
	if index < len(records) {
		r := records[index]
		start := font_types.glyph_id24_to_u32(class_range_record2_start_glyph_id(r))
		end := font_types.glyph_id24_to_u32(class_range_record2_end_glyph_id(r))
		if start <= gid && gid <= end {
			return u32(class_range_record2_class(r))
		}
	}
	return 0
}

// Return the number of glyphs explicitly assigned to a class in this record
class_range_record2_population :: proc(self: Class_Range_Record2) -> int {
	n, underflow := intrinsics.overflow_sub(
		font_types.glyph_id24_to_u32(class_range_record2_end_glyph_id(self)),
		font_types.glyph_id24_to_u32(class_range_record2_start_glyph_id(self)),
	)
	if underflow {
		return 0
	}
	return int(n) + 1
}

// Gets the class without narrowing 24-bit class values.
class_def_get :: #force_inline proc(self: ^Class_Def, gid: font_types.Glyph_Id) -> u32 {
	#partial switch &t in self {
	case Class_Def_Format1:
		return u32(class_def_format1_get(&t, gid))
	case Class_Def_Format2:
		return u32(class_def_format2_get(&t, gid))
	}
	return class_def_get_wide(self, gid)
}

// Out of line so that the common formats stay small enough to inline.
@(private = "file")
class_def_get_wide :: #force_no_inline proc(self: ^Class_Def, gid: font_types.Glyph_Id) -> u32 {
	#partial switch &t in self {
	case Class_Def_Format3:
		return class_def_format3_get(&t, gid)
	case Class_Def_Format4:
		return class_def_format4_get(&t, gid)
	}
	return 0
}

// The explicitly assigned glyphs and their classes.
Class_Def_Iter :: struct {
	one:      Maybe(Class_Def_Format1_Iter),
	two:      Maybe(Class_Def_Format2_Iter),
	wide:     Class_Def_Wide_Class_Ranges_Iter,
	// The glyphs of the wide range being visited, and their class.
	range:    Range_Record2_Iter,
	class:    u32,
	in_range: bool,
}

// Iterates over explicitly assigned glyphs and classes.
class_def_iter :: proc(self: ^Class_Def) -> Class_Def_Iter {
	it: Class_Def_Iter
	#partial switch &t in self {
	case Class_Def_Format1:
		it.one = class_def_format1_iter(&t)
	case Class_Def_Format2:
		it.two = class_def_format2_iter(&t)
	}
	it.wide = class_def_wide_class_ranges(self)
	return it
}

class_def_iter_next :: proc(it: ^Class_Def_Iter) -> (glyph: font_types.Glyph_Id, class: u32, ok: bool) {
	if one, has_one := &it.one.?; has_one {
		g, c := class_def_format1_iter_next(one) or_return
		return font_types.Glyph_Id(g), u32(c), true
	}
	if two, has_two := &it.two.?; has_two {
		g, c := class_def_format2_iter_next(two) or_return
		return font_types.Glyph_Id(g), u32(c), true
	}
	for {
		if it.in_range {
			if g, g_ok := range_record2_iter_next(&it.range); g_ok {
				return g, it.class, true
			}
			it.in_range = false
		}
		start, end, c := class_def_wide_class_ranges_next(&it.wide) or_return
		it.range = {
			next = u32(start),
			end  = u32(end),
		}
		it.class = c
		it.in_range = true
	}
}

// Return the number of glyphs explicitly assigned to a class in this table
class_def_population :: proc(self: ^Class_Def) -> int {
	switch &t in self {
	case Class_Def_Format1:
		return class_def_format1_population(&t)
	case Class_Def_Format2:
		return class_def_format2_population(&t)
	case Class_Def_Format3:
		return int(font_types.uint24_to_u32(class_def_format3_glyph_count(&t)))
	case Class_Def_Format4:
		acc := 0
		for record in class_def_format4_class_range_records(&t) {
			acc = intrinsics.saturating_add(acc, class_range_record2_population(record))
		}
		return acc
	}
	return 0
}

// Return the cost of looking up a glyph in this table
class_def_cost :: proc(self: ^Class_Def) -> u32 {
	switch &t in self {
	case Class_Def_Format1:
		return class_def_format1_cost(&t)
	case Class_Def_Format2:
		return class_def_format2_cost(&t)
	case Class_Def_Format3:
		return 1
	case Class_Def_Format4:
		return bit_storage(font_types.uint24_to_u32(class_def_format4_class_range_count(&t)))
	}
	return 0
}

// The glyph ranges of a format 3 or 4 table (`start..=end`, never empty) and
// their classes; nothing for the other formats.
@(private = "file")
Class_Def_Wide_Class_Ranges_Iter :: struct {
	format3_start: u32,
	format3:       []font_types.Big_Endian(font_types.Uint24), // Borrowed: valid until the font data is freed.
	format4:       []Class_Range_Record2, // Borrowed: valid until the font data is freed.
	index:         int,
}

@(private = "file")
class_def_wide_class_ranges :: proc(self: ^Class_Def) -> Class_Def_Wide_Class_Ranges_Iter {
	it: Class_Def_Wide_Class_Ranges_Iter
	#partial switch &t in self {
	case Class_Def_Format3:
		it.format3_start = font_types.glyph_id24_to_u32(class_def_format3_start_glyph_id(&t))
		it.format3 = class_def_format3_class_value_array(&t)
	case Class_Def_Format4:
		it.format4 = class_def_format4_class_range_records(&t)
	}
	return it
}

@(private = "file")
class_def_wide_class_ranges_next :: proc(
	it: ^Class_Def_Wide_Class_Ranges_Iter,
) -> (
	start: font_types.Glyph_Id,
	end: font_types.Glyph_Id,
	class: u32,
	ok: bool,
) {
	for it.index < len(it.format3) {
		i := it.index
		c := it.format3[i]
		it.index += 1
		g, overflow := intrinsics.overflow_add(it.format3_start, u32(i))
		if !overflow && g <= font_types.uint24_to_u32(font_types.UINT24_MAX) {
			return font_types.Glyph_Id(g),
				font_types.Glyph_Id(g),
				font_types.uint24_to_u32(font_types.big_endian_get(c)),
				true
		}
	}
	for it.index < len(it.format4) {
		r := it.format4[it.index]
		it.index += 1
		r_start := class_range_record2_start_glyph_id(r)
		r_end := class_range_record2_end_glyph_id(r)
		if font_types.glyph_id24_cmp(r_start, r_end) != .Greater {
			return font_types.glyph_id_from_glyph_id24(r_start),
				font_types.glyph_id_from_glyph_id24(r_end),
				u32(class_range_record2_class(r)),
				true
		}
	}
	return
}

// Combination of a tag and a child table.
//
// Used in script and feature lists where a data structure has an array of
// records with each containing a tag and an offset to a table. This allows us
// to provide convenience procs that return both values.
Tagged_Element :: struct($T: typeid) {
	tag:           font_types.Tag,
	using element: T,
}
