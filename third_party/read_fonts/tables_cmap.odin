package mln_third_party_read_fonts

// The [cmap](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap) table

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// See <https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#windows-platform-platform-id--3>
@(private)
WINDOWS_SYMBOL_ENCODING :: u16(0)
@(private)
WINDOWS_UNICODE_BMP_ENCODING :: u16(1)
@(private)
WINDOWS_UNICODE_FULL_ENCODING :: u16(10)

// See <https://docs.microsoft.com/en-us/typography/opentype/spec/name#platform-specific-encoding-and-language-ids-unicode-platform-platform-id--0>
@(private)
UNICODE_1_0_ENCODING :: u16(0)
@(private)
UNICODE_1_1_ENCODING :: u16(1)
@(private)
UNICODE_ISO_ENCODING :: u16(2)
@(private)
UNICODE_2_0_BMP_ENCODING :: u16(3)
@(private)
UNICODE_2_0_FULL_ENCODING :: u16(4)
@(private)
UNICODE_VARIATION_SEQUENCES_ENCODING :: u16(5)
@(private)
UNICODE_FULL_ENCODING :: u16(6)

// Result of mapping a codepoint with a variation selector.
Map_Variant :: union #no_nil {
	// The variation selector should be ignored and the default mapping
	// of the character should be used.
	Map_Variant_Use_Default,
	// The variant glyph mapped by a codepoint and associated variation
	// selector.
	font_types.Glyph_Id,
}
Map_Variant_Use_Default :: struct {}

// Returns a cmap view of this table, whose structure and subtables are identical.
dmap_as_cmap :: proc(self: ^Dmap) -> Cmap {
	// The two tables share a layout, so data that parsed as one parses
	// as the other.
	cmap, err := font_read_read(Cmap, dmap_offset_data(self))
	if err != nil {
		return cmap_default()
	}
	return cmap
}

// Map a codepoint to a nominal glyph identifier
//
// This uses the first available subtable that provides a valid mapping.
//
// # Note:
//
// Mapping logic is currently only implemented for the most common subtable
// formats.
cmap_map_codepoint :: proc(self: ^Cmap, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	for record in cmap_encoding_records(self) {
		if subtable, err := encoding_record_subtable(record, cmap_offset_data(self)); err == nil {
			if gid, found := cmap_subtable_map_codepoint(&subtable, codepoint); found {
				return gid, true
			}
		}
	}
	return
}

// The (platform, encoding) pairs `cmap_best_subtable` tries, in order.
@(private = "file")
Best_Subtable_Choice :: struct {
	platform_id: Platform_Id,
	encoding_id: u16,
}

@(private = "file", rodata)
best_subtable_choices := [?]Best_Subtable_Choice {
	// Symbol subtable.
	// Prefer symbol if available.
	// https://github.com/harfbuzz/harfbuzz/issues/1918
	{.Windows, WINDOWS_SYMBOL_ENCODING},
	// 32-bit subtables:
	{.Windows, WINDOWS_UNICODE_FULL_ENCODING},
	{.Unicode, UNICODE_FULL_ENCODING},
	{.Unicode, UNICODE_2_0_FULL_ENCODING},
	// 16-bit subtables:
	{.Windows, WINDOWS_UNICODE_BMP_ENCODING},
	{.Unicode, UNICODE_2_0_BMP_ENCODING},
	{.Unicode, UNICODE_ISO_ENCODING},
	{.Unicode, UNICODE_1_1_ENCODING},
	{.Unicode, UNICODE_1_0_ENCODING},
	// MacRoman subtable:
	{.Macintosh, 0},
}

// The first record of the platform and encoding whose subtable maps codepoints
// to glyphs.
@(private = "file")
cmap_best_subtable_find :: proc(
	records: []Encoding_Record,
	offset_data: Font_Data,
	platform_id: Platform_Id,
	encoding_id: u16,
) -> (
	index: u16,
	record: Encoding_Record,
	subtable: Cmap_Subtable,
	ok: bool,
) {
	for rec, i in records {
		if encoding_record_platform_id(rec) != platform_id || encoding_record_encoding_id(rec) != encoding_id {
			continue
		}
		if sub, err := encoding_record_subtable(rec, offset_data); err == nil {
			switch _ in sub {
			case Cmap0, Cmap4, Cmap6, Cmap10, Cmap12, Cmap13:
				return u16(i), rec, sub, true
			case Cmap2, Cmap8, Cmap14, Cmap15:
			}
		}
	}
	return
}

// Returns the index, encoding record and subtable for the most
// comprehensive mapping available.
//
// Comprehensive means that tables capable of mapping the Unicode full
// repertoire are chosen over those that only support the basic
// multilingual plane. The exception is that symbol mappings are
// preferred above all others
// (see <https://github.com/harfbuzz/harfbuzz/issues/1918>).
cmap_best_subtable :: proc(self: ^Cmap) -> (index: u16, record: Encoding_Record, subtable: Cmap_Subtable, ok: bool) {
	// Follows the HarfBuzz approach
	// See <https://github.com/harfbuzz/harfbuzz/blob/a9a78e1bff9d4a62429d22277fea4e0e76e9ac7e/src/hb-ot-cmap-table.hh#L1962>
	offset_data := cmap_offset_data(self)
	records := cmap_encoding_records(self)
	for choice in best_subtable_choices {
		index, record, subtable, ok = cmap_best_subtable_find(
			records,
			offset_data,
			choice.platform_id,
			choice.encoding_id,
		)
		if ok {
			return
		}
	}
	return
}

// Returns the index and subtable for Unicode variation sequences.
//
// Only Unicode records with encoding 5 hold them. A format 15 subtable
// is preferred over format 14, and among records of the same format the
// last one wins, following FreeType's reverse search of the records.
cmap_uvs_subtable :: proc(self: ^Cmap) -> (index: u16, subtable: Uvs_Subtable, ok: bool) {
	records := cmap_encoding_records(self)
	#reverse for record, i in records {
		if encoding_record_platform_id(record) != .Unicode ||
		   encoding_record_encoding_id(record) != UNICODE_VARIATION_SEQUENCES_ENCODING {
			continue
		}
		sub, err := encoding_record_subtable(record, cmap_offset_data(self))
		if err != nil {
			continue
		}
		switch table in sub {
		case Cmap15:
			return u16(i), uvs_subtable_from_cmap15(table), true
		case Cmap14:
			if !ok {
				index, subtable, ok = u16(i), uvs_subtable_from_cmap14(table), true
			}
		case Cmap0, Cmap2, Cmap4, Cmap6, Cmap8, Cmap10, Cmap12, Cmap13:
		}
	}
	return
}

// Returns the subtable at the given index.
cmap_subtable :: proc(self: ^Cmap, index: u16) -> (subtable: Cmap_Subtable, err: Read_Error) {
	records := cmap_encoding_records(self)
	if int(index) >= len(records) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return encoding_record_subtable(records[index], cmap_offset_data(self))
}

encoding_record_is_symbol :: proc(self: Encoding_Record) -> bool {
	return(
		encoding_record_platform_id(self) == .Windows &&
		encoding_record_encoding_id(self) == WINDOWS_SYMBOL_ENCODING \
	)
}

encoding_record_is_mac_roman :: proc(self: Encoding_Record) -> bool {
	return encoding_record_platform_id(self) == .Macintosh && encoding_record_encoding_id(self) == 0
}

cmap_subtable_language :: proc(self: ^Cmap_Subtable) -> u32 {
	switch &item in self {
	case Cmap0:
		return u32(cmap0_language(&item))
	case Cmap2:
		return u32(cmap2_language(&item))
	case Cmap4:
		return u32(cmap4_language(&item))
	case Cmap6:
		return u32(cmap6_language(&item))
	case Cmap10:
		return cmap10_language(&item)
	case Cmap12:
		return cmap12_language(&item)
	case Cmap13:
		return cmap13_language(&item)
	case Cmap8, Cmap14, Cmap15:
		return 0
	}
	return 0
}

// Attempts to map the given codepoint to a nominal glyph identifier using
// the underlying subtable.
cmap_subtable_map_codepoint :: #force_inline proc(
	self: ^Cmap_Subtable,
	codepoint: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	switch &item in self {
	case Cmap0:
		return cmap0_map_codepoint(&item, codepoint)
	case Cmap4:
		return cmap4_map_codepoint(&item, codepoint)
	case Cmap6:
		return cmap6_map_codepoint(&item, codepoint)
	case Cmap10:
		return cmap10_map_codepoint(&item, codepoint)
	case Cmap12:
		return cmap12_map_codepoint(&item, codepoint)
	case Cmap13:
		return cmap13_map_codepoint(&item, codepoint)
	case Cmap2, Cmap8, Cmap14, Cmap15:
		return
	}
	return
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable.
//
// Malicious and malformed fonts can produce a large number of invalid
// pairs. Use `cmap_subtable_iter_with_limits` to generate a pruned sequence
// that is limited to reasonable values.
cmap_subtable_iter :: proc(self: ^Cmap_Subtable) -> Cmap_Subtable_Iter {
	return cmap_subtable_iter_with_limits(self, {max_char = max(u32), glyph_count = max(u32)})
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable within the given limits.
cmap_subtable_iter_with_limits :: proc(self: ^Cmap_Subtable, limits: Cmap_Iter_Limits) -> Cmap_Subtable_Iter {
	switch &item in self {
	case Cmap0:
		return cmap0_iter(&item)
	case Cmap4:
		return cmap4_iter(&item)
	case Cmap6:
		return cmap6_iter(&item)
	case Cmap10:
		return cmap10_iter(&item)
	case Cmap12:
		return cmap12_iter_with_limits(&item, limits)
	case Cmap13:
		return cmap13_iter_with_limits(&item, limits)
	case Cmap2, Cmap8, Cmap14, Cmap15:
		return Cmap_Subtable_Iter_None{}
	}
	return Cmap_Subtable_Iter_None{}
}

// Iterator over all (codepoint, glyph identifier) pairs in the subtable.
Cmap_Subtable_Iter :: union #no_nil {
	Cmap_Subtable_Iter_None,
	Cmap0_Iter,
	Cmap4_Iter,
	Cmap6_Iter,
	Cmap10_Iter,
	Cmap12_Iter,
	Cmap13_Iter,
}
Cmap_Subtable_Iter_None :: struct {}

cmap_subtable_iter_next :: #force_inline proc(
	self: ^Cmap_Subtable_Iter,
) -> (
	codepoint: u32,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	switch &iter in self {
	case Cmap_Subtable_Iter_None:
		return
	case Cmap0_Iter:
		return cmap0_iter_next(&iter)
	case Cmap4_Iter:
		return cmap4_iter_next(&iter)
	case Cmap6_Iter:
		return cmap6_iter_next(&iter)
	case Cmap10_Iter:
		return cmap10_iter_next(&iter)
	case Cmap12_Iter:
		return cmap12_iter_next(&iter)
	case Cmap13_Iter:
		return cmap13_iter_next(&iter)
	}
	return
}

cmap0_map_codepoint :: proc(self: ^Cmap0, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	glyph_ids := cmap0_glyph_id_array(self)
	if u64(codepoint) >= u64(len(glyph_ids)) {
		return
	}
	return font_types.Glyph_Id(u32(glyph_ids[codepoint])), true
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable, including mappings to glyph zero.
cmap0_iter :: proc(self: ^Cmap0) -> Cmap0_Iter {
	return {glyph_ids = cmap0_glyph_id_array(self)}
}

// Iterator over all (codepoint, glyph identifier) pairs in
// a format 0 subtable.
Cmap0_Iter :: struct {
	glyph_ids: []u8, // Borrowed: valid until the font data is freed.
	pos:       u32,
}

cmap0_iter_next :: proc(self: ^Cmap0_Iter) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	if u64(self.pos) >= u64(len(self.glyph_ids)) {
		return
	}
	glyph_id := font_types.Glyph_Id(u32(self.glyph_ids[self.pos]))
	cp := self.pos
	self.pos += 1
	return cp, glyph_id, true
}

// A format 4 segment a search found, for a batch to reuse.
@(private)
Cmap4_Segment :: struct {
	index:      int,
	start_code: u16,
	// The codepoints of the segment the search reaches it for. Only these
	// may reuse it, so that a batch maps each codepoint as one lookup does.
	reached:    support.Range_Inclusive(u16),
}

// Maps a codepoint to a nominal glyph identifier.
cmap4_map_codepoint :: proc(self: ^Cmap4, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	if codepoint > 0xFFFF {
		return
	}
	codepoint := u16(codepoint)
	segment := cmap4_find_segment(self, codepoint) or_return
	return cmap4_lookup_glyph_id(self, codepoint, segment.index, segment.start_code)
}

// Reuses the segment of the preceding lookup when the search would
// find it for `codepoint` too.
@(private)
cmap4_map_codepoint_cached :: proc(
	self: ^Cmap4,
	codepoint: u32,
	cached: ^Maybe(Cmap4_Segment),
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	if codepoint > u32(max(u16)) {
		return
	}
	codepoint := u16(codepoint)
	segment, has_segment := cached.?
	if !has_segment || !support.range_inclusive_contains(segment.reached, codepoint) {
		segment = cmap4_find_segment(self, codepoint) or_return
		cached^ = segment
	}
	return cmap4_lookup_glyph_id(self, codepoint, segment.index, segment.start_code)
}

// Finds the segment that maps `codepoint`, by binary search.
@(private = "file")
cmap4_find_segment :: proc(self: ^Cmap4, codepoint: u16) -> (segment: Cmap4_Segment, ok: bool) {
	lo := 0
	hi := int(cmap4_seg_count_x2(self)) / 2
	start_codes := cmap4_start_code(self)
	end_codes := cmap4_end_code(self)
	// The codepoints that take the same path down as `codepoint`. A
	// valid table never narrows this inside the segment found; one with
	// overlapping segments can.
	first, last := u16(0), max(u16)
	for lo < hi {
		i := (lo + hi) / 2
		if i >= len(start_codes) || i >= len(end_codes) {
			return
		}
		start_code := font_types.big_endian_get(start_codes[i])
		end_code := font_types.big_endian_get(end_codes[i])
		if codepoint < start_code {
			hi = i
			last = min(last, intrinsics.saturating_sub(start_code, 1))
		} else if codepoint > end_code {
			lo = i + 1
			first = max(first, intrinsics.saturating_add(end_code, 1))
		} else {
			return {index = i, start_code = start_code, reached = {max(start_code, first), min(end_code, last)}}, true
		}
	}
	return
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable.
cmap4_iter :: proc(self: ^Cmap4) -> Cmap4_Iter {
	cur_range, _ := cmap4_code_range(self, 0)
	return {subtable = self^, cur_range = cur_range, cur_start_code = u16(cur_range.start)}
}

// Does the final phase of glyph id lookup.
//
// Shared between Self::map and Cmap4Iter.
@(private = "file")
cmap4_lookup_glyph_id :: proc(
	self: ^Cmap4,
	codepoint: u16,
	index: int,
	start_code: u16,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	deltas := cmap4_id_delta(self)
	range_offsets := cmap4_id_range_offsets(self)
	if index >= len(deltas) || index >= len(range_offsets) {
		return
	}
	delta := i32(font_types.big_endian_get(deltas[index]))
	range_offset := int(font_types.big_endian_get(range_offsets[index]))
	if range_offset == 0 {
		return font_types.Glyph_Id(u16(i32(codepoint) + delta)), true
	}
	// An offset that lands before the glyph id array maps nothing
	position := range_offset / 2 + int(codepoint - start_code)
	before := len(range_offsets) - index
	if position < before {
		return
	}
	offset := position - before
	glyph_ids := cmap4_glyph_id_array(self)
	if offset >= len(glyph_ids) {
		return
	}
	gid := font_types.big_endian_get(glyph_ids[offset])
	if gid == 0 {
		return
	}
	return font_types.Glyph_Id(u16(i32(gid) + delta)), true
}

// Returns the [start_code, end_code] range at the given index.
@(private = "file")
cmap4_code_range :: proc(self: ^Cmap4, index: int) -> (range: Range(u32), ok: bool) {
	start_codes := cmap4_start_code(self)
	end_codes := cmap4_end_code(self)
	if index < 0 || index >= len(start_codes) || index >= len(end_codes) {
		return
	}
	// Extend to u32 to ensure we don't overflow on the end + 1 bound
	// below.
	start := u32(font_types.big_endian_get(start_codes[index]))
	end := u32(font_types.big_endian_get(end_codes[index]))
	// Use end + 1 here because the range in the table is inclusive
	return {start, end + 1}, true
}

// Iterator over all (codepoint, glyph identifier) pairs in
// the subtable.
Cmap4_Iter :: struct {
	subtable:       Cmap4,
	cur_range:      Range(u32),
	cur_start_code: u16,
	cur_range_ix:   int,
}

cmap4_iter_next :: proc(self: ^Cmap4_Iter) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	for {
		if self.cur_range.start < self.cur_range.end {
			cp := self.cur_range.start
			self.cur_range.start += 1
			glyph = cmap4_lookup_glyph_id(&self.subtable, u16(cp), self.cur_range_ix, self.cur_start_code) or_continue
			return cp, glyph, true
		}
		self.cur_range_ix += 1
		next_range := cmap4_code_range(&self.subtable, self.cur_range_ix) or_return
		// Groups should be in order and non-overlapping so make sure
		// that the start code of next group is at least current_end + 1.
		// Also avoid start sliding backwards if we see data where end < start by taking the max
		// of next.end and curr.end as the new end.
		// This prevents timeout and bizarre results in the face of numerous overlapping ranges
		// https://github.com/googlefonts/fontations/issues/1100
		// cmap4 ranges are u16 so no need to stress about values past char::MAX
		// Clamp only the iteration range; the segment's real start code
		// is still needed by lookup_glyph_id to index the glyph id array.
		self.cur_range = {max(next_range.start, self.cur_range.end), max(next_range.end, self.cur_range.end)}
		self.cur_start_code = u16(next_range.start)
	}
}

cmap6_map_codepoint :: proc(self: ^Cmap6, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	first := u32(cmap6_first_code(self))
	if codepoint < first {
		return
	}
	idx := codepoint - first
	glyph_ids := cmap6_glyph_id_array(self)
	if u64(idx) >= u64(len(glyph_ids)) {
		return
	}
	return font_types.Glyph_Id(u32(font_types.big_endian_get(glyph_ids[idx]))), true
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable.
cmap6_iter :: proc(self: ^Cmap6) -> Cmap6_Iter {
	return {first = u32(cmap6_first_code(self)), glyph_ids = cmap6_glyph_id_array(self)}
}

// Iterator over all (codepoint, glyph identifier) pairs in
// the subtable.
Cmap6_Iter :: struct {
	first:     u32,
	glyph_ids: []font_types.Big_Endian(u16), // Borrowed: valid until the font data is freed.
	pos:       u32,
}

cmap6_iter_next :: proc(self: ^Cmap6_Iter) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	if u64(self.pos) >= u64(len(self.glyph_ids)) {
		return
	}
	gid := font_types.Glyph_Id(font_types.big_endian_get(self.glyph_ids[self.pos]))
	cp := self.first + self.pos
	self.pos += 1
	return cp, gid, true
}

cmap10_map_codepoint :: proc(self: ^Cmap10, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	start := cmap10_start_char_code(self)
	if codepoint < start {
		return
	}
	idx := codepoint - start
	glyph_ids := cmap10_glyph_id_array(self)
	if u64(idx) >= u64(len(glyph_ids)) {
		return
	}
	return font_types.Glyph_Id(u32(font_types.big_endian_get(glyph_ids[idx]))), true
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable.
cmap10_iter :: proc(self: ^Cmap10) -> Cmap10_Iter {
	return {first = cmap10_start_char_code(self), glyph_ids = cmap10_glyph_id_array(self)}
}

// Iterator over all (codepoint, glyph identifier) pairs in
// the subtable.
Cmap10_Iter :: struct {
	first:     u32,
	glyph_ids: []font_types.Big_Endian(u16), // Borrowed: valid until the font data is freed.
	pos:       u32,
}

cmap10_iter_next :: proc(self: ^Cmap10_Iter) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	if u64(self.pos) >= u64(len(self.glyph_ids)) {
		return
	}
	gid := font_types.Glyph_Id(font_types.big_endian_get(self.glyph_ids[self.pos]))
	cp := self.first + self.pos
	self.pos += 1
	return cp, gid, true
}

// What cmap formats 12 and 13 share: `T` is `Constant_Map_Group` or
// `Sequential_Map_Group`.
@(private = "file")
any_map_group_start_char_code :: proc {
	constant_map_group_start_char_code,
	sequential_map_group_start_char_code,
}

@(private = "file")
any_map_group_end_char_code :: proc {
	constant_map_group_end_char_code,
	sequential_map_group_end_char_code,
}

// The start glyph id of a sequential group, the glyph id of a constant one.
@(private = "file")
any_map_group_glyph_id :: proc {
	constant_map_group_glyph_id,
	sequential_map_group_start_glyph_id,
}

@(private = "file")
any_map_group_compute_glyph_id :: proc(
	$T: typeid,
	codepoint: u32,
	start_char_code: u32,
	ref_glyph_id: u32,
) -> font_types.Glyph_Id {
	if any_map_group_is_constant(T) {
		return font_types.Glyph_Id(ref_glyph_id)
	}
	return font_types.Glyph_Id(ref_glyph_id + (codepoint - start_char_code))
}

// impl(AnyMapGroup)
@(private)
constant_map_group_is_constant :: proc($T: typeid) -> bool where T == Constant_Map_Group {
	return true
}

// impl(AnyMapGroup)
@(private)
sequential_map_group_is_constant :: proc($T: typeid) -> bool where T == Sequential_Map_Group {
	return false
}

// Shared codepoint mapping code for cmap 12/13.
@(private = "file")
cmap1213_map_codepoint :: proc(groups: []$T, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	group, _ := cmap1213_find_group(groups, codepoint) or_return
	return any_map_group_compute_glyph_id(
			T,
			codepoint,
			any_map_group_start_char_code(group^),
			any_map_group_glyph_id(group^),
		),
		true
}

// Finds the group that maps `codepoint`, by binary search, with the
// codepoints of that group the search reaches it for.
@(private = "file")
cmap1213_find_group :: proc(
	groups: []$T,
	codepoint: u32,
) -> (
	group: ^T,
	reached: support.Range_Inclusive(u32),
	ok: bool,
) {
	lo := 0
	hi := len(groups)
	// The codepoints that take the same path down as `codepoint`. Valid
	// groups never narrow this inside the group found; overlapping ones can.
	first, last := u32(0), max(u32)
	for lo < hi {
		i := (lo + hi) / 2
		g := &groups[i]
		start, end := any_map_group_start_char_code(g^), any_map_group_end_char_code(g^)
		if codepoint < start {
			hi = i
			last = min(last, intrinsics.saturating_sub(start, 1))
		} else if codepoint > end {
			lo = i + 1
			first = max(first, intrinsics.saturating_add(end, 1))
		} else {
			return g, {max(start, first), min(end, last)}, true
		}
	}
	return
}

// Character and glyph limits for iterating format 12 and 13 subtables.
//
// Its default is `CMAP_ITER_LIMITS_DEFAULT`, not the zero value.
Cmap_Iter_Limits :: struct {
	// The maximum valid character.
	max_char:    u32,
	// The number of glyphs in the font.
	glyph_count: u32,
}

// Returns the default limits for the given font.
//
// This limits pairs to the valid range of Unicode characters and the number of
// glyphs in the font. If the font is missing a `maxp` table, the number of
// glyphs is limited to `max(u16)`.
cmap_iter_limits_default_for_font :: proc(font: ^Font_Ref) -> Cmap_Iter_Limits {
	glyph_count := u32(max(u16))
	if maxp, err := table_provider_selected_maxp(font); err == nil {
		glyph_count = selected_maxp_num_glyphs(&maxp)
	}
	return {
		// Limit to the valid range of Unicode characters
		// per https://github.com/googlefonts/fontations/issues/952#issuecomment-2161510184
		max_char    = 0x10FFFF, // char::MAX
		glyph_count = glyph_count,
	}
}

CMAP_ITER_LIMITS_DEFAULT :: Cmap_Iter_Limits {
	max_char    = 0x10FFFF, // the last code point
	// Revisit this when we actually support big glyph ids
	glyph_count = u32(max(u16)),
}

// Remapped groups for iterating cmap12/13.
@(private)
Cmap1213_Iter_Group :: struct {
	range:        Range(u64),
	start_code:   u32,
	ref_glyph_id: u32,
}

// Shared group resolution code for cmap 12/13.
@(private = "file")
cmap1213_iter_group :: proc(
	groups: []$T,
	index: int,
	limits: Maybe(Cmap_Iter_Limits),
) -> (
	group: Cmap1213_Iter_Group,
	ok: bool,
) {
	if index < 0 || index >= len(groups) {
		return
	}
	g := groups[index]
	start_code := any_map_group_start_char_code(g)
	// Change to exclusive range. This can never overflow since the source
	// is a 32-bit value
	end_code := u64(any_map_group_end_char_code(g)) + 1
	start_glyph_id := any_map_group_glyph_id(g)
	if l, has_limits := limits.?; has_limits {
		// Set our end code to the minimum of our character and glyph
		// count limit
		char_limit := u64(l.max_char) + 1
		if any_map_group_is_constant(T) {
			end_code = min(end_code, char_limit)
		} else {
			end_code = min(
				intrinsics.saturating_add(
					intrinsics.saturating_sub(u64(l.glyph_count), u64(start_glyph_id)),
					u64(start_code),
				),
				min(end_code, char_limit),
			)
		}
	}
	return {range = {u64(start_code), end_code}, start_code = start_code, ref_glyph_id = start_glyph_id}, true
}

// Shared iterator for cmap 12/13.
@(private)
Cmap1213_Iter :: struct($T: typeid) {
	groups:       []T, // Borrowed: valid until the font data is freed.
	cur_group:    Maybe(Cmap1213_Iter_Group),
	cur_group_ix: int,
	limits:       Maybe(Cmap_Iter_Limits),
}

@(private = "file")
cmap1213_iter_make :: proc(groups: []$T, limits: Maybe(Cmap_Iter_Limits)) -> Cmap1213_Iter(T) {
	iter := Cmap1213_Iter(T) {
		groups = groups,
		limits = limits,
	}
	if group, ok := cmap1213_iter_group(groups, 0, limits); ok {
		iter.cur_group = group
	}
	return iter
}

@(private = "file")
cmap1213_iter_next :: proc(self: ^Cmap1213_Iter($T)) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	for {
		group := (&self.cur_group.?) or_return
		if group.range.start < group.range.end {
			cp := u32(group.range.start)
			group.range.start += 1
			glyph_id := any_map_group_compute_glyph_id(T, cp, group.start_code, group.ref_glyph_id)
			return cp, glyph_id, true
		}
		self.cur_group_ix += 1
		next_group := cmap1213_iter_group(self.groups, self.cur_group_ix, self.limits) or_return
		// Groups should be in order and non-overlapping so make sure
		// that the start code of next group is at least
		// current_end.
		next_group.range.start = max(next_group.range.start, group.range.end)
		next_group.range.end = max(next_group.range.end, group.range.end)
		self.cur_group = next_group
	}
}

// A format 12 group a search found, for a batch to reuse.
@(private)
Cmap12_Group :: struct {
	start_code:  u32,
	start_glyph: u32,
	// The codepoints of the group the search reaches it for. Only these
	// may reuse it, so that a batch maps each codepoint as one lookup does.
	reached:     support.Range_Inclusive(u32),
}

// Maps a codepoint to a nominal glyph identifier.
cmap12_map_codepoint :: proc(self: ^Cmap12, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	return cmap1213_map_codepoint(cmap12_groups(self), codepoint)
}

// Reuses the group of the preceding lookup when the search would find
// it for `codepoint` too.
@(private)
cmap12_map_codepoint_cached :: proc(
	self: ^Cmap12,
	codepoint: u32,
	cached: ^Maybe(Cmap12_Group),
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	group, has_group := cached.?
	if !has_group || !support.range_inclusive_contains(group.reached, codepoint) {
		found, reached := cmap1213_find_group(cmap12_groups(self), codepoint) or_return
		group = {
			start_code  = sequential_map_group_start_char_code(found^),
			start_glyph = sequential_map_group_start_glyph_id(found^),
			reached     = reached,
		}
		cached^ = group
	}
	return font_types.Glyph_Id(group.start_glyph + (codepoint - group.start_code)), true
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable.
//
// Malicious and malformed fonts can produce a large number of invalid
// pairs. Use `cmap12_iter_with_limits` to generate a pruned sequence
// that is limited to reasonable values.
cmap12_iter :: proc(self: ^Cmap12) -> Cmap12_Iter {
	return cmap1213_iter_make(cmap12_groups(self), nil)
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable within the given limits.
cmap12_iter_with_limits :: proc(self: ^Cmap12, limits: Cmap_Iter_Limits) -> Cmap12_Iter {
	return cmap1213_iter_make(cmap12_groups(self), limits)
}

// Iterator over all (codepoint, glyph identifier) pairs in
// the subtable.
Cmap12_Iter :: Cmap1213_Iter(Sequential_Map_Group)

cmap12_iter_next :: proc(self: ^Cmap12_Iter) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	return cmap1213_iter_next(self)
}

// Maps a codepoint to a nominal glyph identifier.
cmap13_map_codepoint :: proc(self: ^Cmap13, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	return cmap1213_map_codepoint(cmap13_groups(self), codepoint)
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable.
//
// Malicious and malformed fonts can produce a large number of invalid
// pairs. Use `cmap13_iter_with_limits` to generate a pruned sequence
// that is limited to reasonable values.
cmap13_iter :: proc(self: ^Cmap13) -> Cmap13_Iter {
	return cmap1213_iter_make(cmap13_groups(self), nil)
}

// Returns an iterator over all (codepoint, glyph identifier) pairs
// in the subtable within the given limits.
//
// Malicious and malformed fonts can produce a large number of invalid
// pairs. Use `cmap13_iter_with_limits` to generate a pruned sequence
// that is limited to reasonable values.
cmap13_iter_with_limits :: proc(self: ^Cmap13, limits: Cmap_Iter_Limits) -> Cmap13_Iter {
	return cmap1213_iter_make(cmap13_groups(self), limits)
}

// Iterator over all (codepoint, glyph identifier) pairs in
// the subtable.
Cmap13_Iter :: Cmap1213_Iter(Constant_Map_Group)

cmap13_iter_next :: proc(self: ^Cmap13_Iter) -> (codepoint: u32, glyph: font_types.Glyph_Id, ok: bool) {
	return cmap1213_iter_next(self)
}

// Maps a codepoint and variation selector to a nominal glyph identifier.
cmap14_map_variant :: proc(self: ^Cmap14, codepoint: u32, selector: u32) -> (variant: Map_Variant, ok: bool) {
	subtable := uvs_subtable_from_cmap14(self^)
	return uvs_subtable_map_variant(&subtable, codepoint, selector)
}

// Returns an iterator over all (codepoint, selector, mapping variant)
// triples in the subtable.
//
// Malicious and malformed fonts can produce a large number of invalid
// triples. Use `cmap14_iter_with_limits` to generate a pruned sequence
// that is limited to reasonable values.
cmap14_iter :: proc(self: ^Cmap14) -> Cmap14_Iter {
	subtable := uvs_subtable_from_cmap14(self^)
	return uvs_subtable_iter(&subtable)
}

// Returns an iterator over all (codepoint, selector, mapping variant)
// triples in the subtable within the given limits.
cmap14_iter_with_limits :: proc(self: ^Cmap14, limits: Cmap_Iter_Limits) -> Cmap14_Iter {
	subtable := uvs_subtable_from_cmap14(self^)
	return uvs_subtable_iter_with_limits(&subtable, limits)
}

// A Unicode variation sequences subtable: format 14, or format 15, whose
// non-default mappings carry 24-bit glyph IDs.
Uvs_Subtable :: struct {
	data:      Font_Data,
	selectors: []Variation_Selector, // Borrowed: valid until the font data is freed.
	format:    u16,
}

uvs_subtable_from_cmap14 :: proc(table: Cmap14) -> Uvs_Subtable {
	table := table
	return {data = cmap14_offset_data(&table), selectors = cmap14_var_selector(&table), format = 14}
}

uvs_subtable_from_cmap15 :: proc(table: Cmap15) -> Uvs_Subtable {
	table := table
	// The selector records of both formats have the same layout; only
	// the non-default tables they point to differ.
	data := cmap15_offset_data(&table)
	selectors, _ := font_data_read_array(data, Variation_Selector, cmap15_var_selector_byte_range(&table))
	return {selectors = selectors, data = data, format = 15}
}

// Maps a codepoint and variation selector to a nominal glyph identifier.
uvs_subtable_map_variant :: proc(
	self: ^Uvs_Subtable,
	codepoint: u32,
	selector: u32,
) -> (
	variant: Map_Variant,
	ok: bool,
) {
	// Variation selector records are sorted in order of var_selector. Binary search to find
	// the appropriate record.
	idx, found := support.binary_search_by(
		self.selectors,
		selector,
		proc(rec: Variation_Selector, selector: u32) -> slice.Ordering {
			return slice.cmp(font_types.uint24_to_u32(variation_selector_var_selector(rec)), selector)
		},
	)
	if !found || idx >= len(self.selectors) {
		return
	}
	selector_record := self.selectors[idx]
	// If a default UVS table is present in this selector record, binary search on the ranges
	// (start_unicode_value, start_unicode_value + additional_count) to find the requested codepoint.
	// If found, ignore the selector and return a value indicating that the default cmap mapping
	// should be used.
	default_uvs, err, has_default_uvs := variation_selector_default_uvs(selector_record, self.data)
	if has_default_uvs && err == nil {
		_, found_default_uvs := support.binary_search_by(
			default_uvs_ranges(&default_uvs),
			codepoint,
			proc(range: Unicode_Range, codepoint: u32) -> slice.Ordering {
				start := font_types.uint24_to_u32(unicode_range_start_unicode_value(range))
				if codepoint < start {
					return .Greater
				}
				if codepoint > (start + u32(range.additional_count)) {
					return .Less
				}
				return .Equal
			},
		)
		if found_default_uvs {
			return Map_Variant_Use_Default{}, true
		}
	}
	// Binary search the non-default UVS table if present. This maps codepoint+selector to a variant glyph.
	mappings := uvs_subtable_non_default_uvs(self, selector_record) or_return
	glyph := non_default_uvs_iter_find(&mappings, codepoint) or_return
	return glyph, true
}

// Returns an iterator over all (codepoint, selector, mapping variant)
// triples in the subtable.
//
// Malicious and malformed fonts can produce a large number of invalid
// triples. Use `uvs_subtable_iter_with_limits` to generate a pruned sequence
// that is limited to reasonable values.
uvs_subtable_iter :: proc(self: ^Uvs_Subtable) -> Uvs_Subtable_Iter {
	return uvs_subtable_iter_make(self^, nil)
}

// Returns an iterator over all (codepoint, selector, mapping variant)
// triples in the subtable within the given limits.
uvs_subtable_iter_with_limits :: proc(self: ^Uvs_Subtable, limits: Cmap_Iter_Limits) -> Uvs_Subtable_Iter {
	return uvs_subtable_iter_make(self^, limits)
}

// The non-default mappings of a selector record, if present and readable.
@(private = "file")
uvs_subtable_non_default_uvs :: proc(
	self: ^Uvs_Subtable,
	record: Variation_Selector,
) -> (
	mappings: Non_Default_Uvs_Iter,
	ok: bool,
) {
	offset := int(u32(variation_selector_non_default_uvs_offset(record).offset))
	if offset == 0 {
		return
	}
	data := font_data_split_off(self.data, offset) or_return
	return non_default_uvs_iter_make(data, self.format == 15)
}

// Iterator over all (codepoint, selector, mapping variant) triples in a
// format 14 subtable.
Cmap14_Iter :: Uvs_Subtable_Iter

// Iterator over all (codepoint, selector, mapping variant) triples in a
// Unicode variation sequences subtable.
Uvs_Subtable_Iter :: struct {
	subtable:            Uvs_Subtable,
	// The records not yet visited.
	records:             []Variation_Selector, // Borrowed: valid until the font data is freed.
	cur_selector:        Maybe(u32),
	default_uvs:         Maybe(Default_Uvs_Iter),
	non_default_uvs:     Maybe(Non_Default_Uvs_Iter),
	default_uv_left:     u32,
	non_default_uv_left: u32,
}

@(private = "file")
uvs_subtable_iter_make :: proc(subtable: Uvs_Subtable, limits: Maybe(Cmap_Iter_Limits)) -> Uvs_Subtable_Iter {
	iter := Uvs_Subtable_Iter {
		records             = subtable.selectors,
		subtable            = subtable,
		default_uv_left     = max(u32),
		non_default_uv_left = max(u32),
	}
	if l, ok := limits.?; ok {
		iter.default_uv_left = intrinsics.saturating_add(l.max_char, 1)
		iter.non_default_uv_left = l.glyph_count
	}
	return iter
}

@(private = "file")
uvs_subtable_iter_advance_selector :: proc(self: ^Uvs_Subtable_Iter) -> (selector: u32, ok: bool) {
	for len(self.records) > 0 {
		record := self.records[0]
		self.records = self.records[1:]
		sel := font_types.uint24_to_u32(variation_selector_var_selector(record))
		// The spec says:
		// "The VariationSelector records are sorted in increasing order of
		// varSelector. No two records may have the same varSelector value."
		//
		// So skip any selectors that are less than or equal to the current
		// selector.
		if cur_selector, has_selector := self.cur_selector.?; has_selector && sel <= cur_selector {
			continue
		}
		self.cur_selector, self.default_uvs, self.non_default_uvs = sel, nil, nil
		default_uvs, err, has_default_uvs := variation_selector_default_uvs(record, self.subtable.data)
		if has_default_uvs && err == nil {
			self.default_uvs = Default_Uvs_Iter {
				ranges = default_uvs_ranges(&default_uvs),
			}
		}
		if non_default_uvs, found := uvs_subtable_non_default_uvs(&self.subtable, record); found {
			self.non_default_uvs = non_default_uvs
		}
		return sel, true
	}
	return
}

uvs_subtable_iter_next :: proc(
	self: ^Uvs_Subtable_Iter,
) -> (
	codepoint: u32,
	selector: u32,
	variant: Map_Variant,
	ok: bool,
) {
	for {
		sel, has_selector := self.cur_selector.?
		if !has_selector {
			sel = uvs_subtable_iter_advance_selector(self) or_return
		}
		if default_uvs, has_default := &self.default_uvs.?; has_default {
			if cp, found := default_uvs_iter_next(default_uvs); found {
				if self.default_uv_left == 0 {
					return
				}
				self.default_uv_left -= 1
				return cp, sel, Map_Variant_Use_Default{}, true
			}
		}
		if non_default_uvs, has_non_default := &self.non_default_uvs.?; has_non_default {
			if cp, glyph, found := non_default_uvs_iter_next(non_default_uvs); found {
				if self.non_default_uv_left == 0 {
					return
				}
				self.non_default_uv_left -= 1
				return cp, sel, glyph, true
			}
		}
		uvs_subtable_iter_advance_selector(self) or_return
	}
}

// The (codepoint, glyph) mappings of a non-default UVS table, whose glyph
// IDs are 16-bit in format 14 and 24-bit in format 15.
@(private)
Non_Default_Uvs_Iter :: struct {
	mappings:   Font_Data,
	record_len: int,
	wide:       bool,
	range:      Range(int),
}

@(private = "file")
non_default_uvs_iter_make :: proc(data: Font_Data, wide: bool) -> (iter: Non_Default_Uvs_Iter, ok: bool) {
	count32, err := font_data_read_at(data, u32, 0)
	if err != nil {
		return
	}
	count := int(count32)
	record_len := size_of(Uvs_Mapping24) if wide else size_of(Uvs_Mapping)
	size, mul_overflow := intrinsics.overflow_mul(count, record_len)
	end, add_overflow := intrinsics.overflow_add(size, 4)
	if mul_overflow || add_overflow {
		return
	}
	mappings := font_data_slice(data, {4, end}) or_return
	return {mappings = mappings, record_len = record_len, wide = wide, range = {0, count}}, true
}

@(private = "file")
non_default_uvs_iter_get :: proc(
	self: ^Non_Default_Uvs_Iter,
	index: int,
) -> (
	codepoint: u32,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	pos := index * self.record_len
	cp, cp_err := font_data_read_at(self.mappings, font_types.Uint24, pos)
	if cp_err != nil {
		return
	}
	g: u32
	if self.wide {
		wide_glyph, err := font_data_read_at(self.mappings, font_types.Uint24, pos + 3)
		if err != nil {
			return
		}
		g = font_types.uint24_to_u32(wide_glyph)
	} else {
		narrow_glyph, err := font_data_read_at(self.mappings, u16, pos + 3)
		if err != nil {
			return
		}
		g = u32(narrow_glyph)
	}
	return font_types.uint24_to_u32(cp), font_types.Glyph_Id(g), true
}

// Returns the glyph that `codepoint` maps to. Mappings are sorted by
// codepoint.
@(private = "file")
non_default_uvs_iter_find :: proc(
	self: ^Non_Default_Uvs_Iter,
	codepoint: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	lo, hi := self.range.start, self.range.end
	for lo < hi {
		mid := lo + (hi - lo) / 2
		mid_codepoint, mid_glyph := non_default_uvs_iter_get(self, mid) or_return
		switch slice.cmp(mid_codepoint, codepoint) {
		case .Less:
			lo = mid + 1
		case .Greater:
			hi = mid
		case .Equal:
			return mid_glyph, true
		}
	}
	return
}

@(private = "file")
non_default_uvs_iter_next :: proc(
	self: ^Non_Default_Uvs_Iter,
) -> (
	codepoint: u32,
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	if self.range.start >= self.range.end {
		return
	}
	index := self.range.start
	self.range.start += 1
	return non_default_uvs_iter_get(self, index)
}

@(private)
Default_Uvs_Iter :: struct {
	// The ranges not yet visited.
	ranges:    []Unicode_Range, // Borrowed: valid until the font data is freed.
	cur_range: Range(u32),
}

@(private = "file")
default_uvs_iter_next :: proc(self: ^Default_Uvs_Iter) -> (codepoint: u32, ok: bool) {
	for {
		if self.cur_range.start < self.cur_range.end {
			cp := self.cur_range.start
			self.cur_range.start += 1
			return cp, true
		}
		if len(self.ranges) == 0 {
			return
		}
		range := self.ranges[0]
		self.ranges = self.ranges[1:]
		start := font_types.uint24_to_u32(unicode_range_start_unicode_value(range))
		self.cur_range = {start, start + u32(range.additional_count) + 1}
	}
}
