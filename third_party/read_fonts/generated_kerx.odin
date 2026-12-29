package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

KERX_TAG :: font_types.Tag{'k', 'e', 'r', 'x'}

// impl(TopLevelTable)
kerx_tag :: proc($T: typeid) -> font_types.Tag where T == Kerx {
	return KERX_TAG
}

// impl(FontRead)
kerx_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Kerx {
	table_data := table_data_read(Kerx_Fixed_Header, data, KERX_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Kerx_Fixed_Header :: struct {
	version:  font_types.Big_Endian(u16),
	padding:  font_types.Big_Endian(u16),
	n_tables: font_types.Big_Endian(u32),
}

#assert(size_of(Kerx_Fixed_Header) <= KERX_MIN_SIZE)
#assert(align_of(Kerx_Fixed_Header) == 1)

// The [kerx (Extended Kerning)](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6morx.html) table.
Kerx :: struct {
	data: font_types.Table_Data(Kerx_Fixed_Header),
}

KERX_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
kerx_offset_data :: #force_inline proc(self: ^Kerx) -> Font_Data {
	return {self.data.data}
}

// The version number of the extended kerning table (currently 2, 3, or 4)
kerx_version :: proc(self: ^Kerx) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The number of subtables included in the extended kerning table.
kerx_n_tables :: proc(self: ^Kerx) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_tables)
}

kerx_subtables :: proc(self: ^Kerx) -> Var_Len_Array(Kerx_Subtable) {
	range := kerx_subtables_byte_range(self)
	data, ok := font_data_split_off(kerx_offset_data(self), range.start)
	if !ok {
		return {}
	}
	return font_read_read(Var_Len_Array(Kerx_Subtable), data) or_else {}
}

kerx_version_byte_range :: proc(self: ^Kerx) -> Range(int) {
	return {0, size_of(u16)}
}

kerx_padding_byte_range :: proc(self: ^Kerx) -> Range(int) {
	start := kerx_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

kerx_n_tables_byte_range :: proc(self: ^Kerx) -> Range(int) {
	start := kerx_padding_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

kerx_subtables_byte_range :: proc(self: ^Kerx) -> Range(int) {
	n_tables := kerx_n_tables(self)
	start := kerx_n_tables_byte_range(self).end
	data := font_data_split_off(kerx_offset_data(self), start) or_else {}
	total := var_size_total_len_for_count(Kerx_Subtable, data, try_into_usize(n_tables)) or_else 0
	end := usize_saturating_add(start, total)
	return {start, end}
}

#assert(KERX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
kerx_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Kerx_Subtable {
	table_data := table_data_read(Kerx_Subtable_Fixed_Header, data, KERX_SUBTABLE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Kerx_Subtable_Fixed_Header :: struct {
	length:      font_types.Big_Endian(u32),
	coverage:    font_types.Big_Endian(u32),
	tuple_count: font_types.Big_Endian(u32),
}

#assert(size_of(Kerx_Subtable_Fixed_Header) <= KERX_SUBTABLE_MIN_SIZE)
#assert(align_of(Kerx_Subtable_Fixed_Header) == 1)

// A subtable in a `kerx` table.
Kerx_Subtable :: struct {
	data: font_types.Table_Data(Kerx_Subtable_Fixed_Header),
}

KERX_SUBTABLE_MIN_SIZE :: size_of(u32) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
kerx_subtable_offset_data :: #force_inline proc(self: ^Kerx_Subtable) -> Font_Data {
	return {self.data.data}
}

// The length of this subtable in bytes, including this header.
kerx_subtable_length :: proc(self: ^Kerx_Subtable) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).length)
}

// Circumstances under which this table is used.
kerx_subtable_coverage :: proc(self: ^Kerx_Subtable) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage)
}

// The tuple count. This value is only used with variation fonts and should be 0 for all other fonts. The subtable's tupleCount will be ignored if the 'kerx' table version is less than 4.
kerx_subtable_tuple_count :: proc(self: ^Kerx_Subtable) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).tuple_count)
}

// Subtable specific data.
kerx_subtable_data :: proc(self: ^Kerx_Subtable) -> []u8 {
	range := kerx_subtable_data_byte_range(self)
	return font_data_read_array(kerx_subtable_offset_data(self), u8, range) or_else nil
}

kerx_subtable_length_byte_range :: proc(self: ^Kerx_Subtable) -> Range(int) {
	return {0, size_of(u32)}
}

kerx_subtable_coverage_byte_range :: proc(self: ^Kerx_Subtable) -> Range(int) {
	start := kerx_subtable_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

kerx_subtable_tuple_count_byte_range :: proc(self: ^Kerx_Subtable) -> Range(int) {
	start := kerx_subtable_coverage_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

kerx_subtable_data_byte_range :: proc(self: ^Kerx_Subtable) -> Range(int) {
	start := kerx_subtable_tuple_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(kerx_subtable_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(KERX_SUBTABLE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
kerx_subtable0_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Kerx_Subtable0 {
	table_data := table_data_read(Kerx_Subtable0_Fixed_Header, data, KERX_SUBTABLE0_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Kerx_Subtable0_Fixed_Header :: struct {
	n_pairs:        font_types.Big_Endian(u32),
	search_range:   font_types.Big_Endian(u32),
	entry_selector: font_types.Big_Endian(u32),
	range_shift:    font_types.Big_Endian(u32),
}

#assert(size_of(Kerx_Subtable0_Fixed_Header) <= KERX_SUBTABLE0_MIN_SIZE)
#assert(align_of(Kerx_Subtable0_Fixed_Header) == 1)

// The type 0 `kerx` subtable.
Kerx_Subtable0 :: struct {
	data: font_types.Table_Data(Kerx_Subtable0_Fixed_Header),
}

KERX_SUBTABLE0_MIN_SIZE :: size_of(u32) + size_of(u32) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
kerx_subtable0_offset_data :: #force_inline proc(self: ^Kerx_Subtable0) -> Font_Data {
	return {self.data.data}
}

// The number of kerning pairs in this subtable.
kerx_subtable0_n_pairs :: proc(self: ^Kerx_Subtable0) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_pairs)
}

// The largest power of two less than or equal to the value of nPairs, multiplied by the size in bytes of an entry in the subtable.
kerx_subtable0_search_range :: proc(self: ^Kerx_Subtable0) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).search_range)
}

// This is calculated as log2 of the largest power of two less than or equal to the value of nPairs. This value indicates how many iterations of the search loop have to be made. For example, in a list of eight items, there would be three iterations of the loop.
kerx_subtable0_entry_selector :: proc(self: ^Kerx_Subtable0) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_selector)
}

// The value of nPairs minus the largest power of two less than or equal to nPairs. This is multiplied by the size in bytes of an entry in the table.
kerx_subtable0_range_shift :: proc(self: ^Kerx_Subtable0) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).range_shift)
}

// Kerning records.
kerx_subtable0_pairs :: proc(self: ^Kerx_Subtable0) -> []Subtable0_Pair {
	range := kerx_subtable0_pairs_byte_range(self)
	return font_data_read_array(kerx_subtable0_offset_data(self), Subtable0_Pair, range) or_else nil
}

kerx_subtable0_n_pairs_byte_range :: proc(self: ^Kerx_Subtable0) -> Range(int) {
	return {0, size_of(u32)}
}

kerx_subtable0_search_range_byte_range :: proc(self: ^Kerx_Subtable0) -> Range(int) {
	start := kerx_subtable0_n_pairs_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

kerx_subtable0_entry_selector_byte_range :: proc(self: ^Kerx_Subtable0) -> Range(int) {
	start := kerx_subtable0_search_range_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

kerx_subtable0_range_shift_byte_range :: proc(self: ^Kerx_Subtable0) -> Range(int) {
	start := kerx_subtable0_entry_selector_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

kerx_subtable0_pairs_byte_range :: proc(self: ^Kerx_Subtable0) -> Range(int) {
	n_pairs := kerx_subtable0_n_pairs(self)
	start := kerx_subtable0_range_shift_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_pairs), size_of(Subtable0_Pair)))
	return {start, end}
}

#assert(KERX_SUBTABLE0_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// The type 0 `kerx` subtable kerning record.
Subtable0_Pair :: struct {
	// The glyph index for the lefthand glyph in the kerning pair.
	left:  font_types.Big_Endian(font_types.Glyph_Id16),
	// The glyph index for the righthand glyph in the kerning pair.
	right: font_types.Big_Endian(font_types.Glyph_Id16),
	// Kerning value.
	value: font_types.Big_Endian(i16),
}

#assert(size_of(Subtable0_Pair) == size_of(font_types.Glyph_Id16) + size_of(font_types.Glyph_Id16) + size_of(i16))
#assert(align_of(Subtable0_Pair) == 1)

// The glyph index for the lefthand glyph in the kerning pair.
subtable0_pair_left :: proc(self: Subtable0_Pair) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.left)
}

// The glyph index for the righthand glyph in the kerning pair.
subtable0_pair_right :: proc(self: Subtable0_Pair) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.right)
}

// Kerning value.
subtable0_pair_value :: proc(self: Subtable0_Pair) -> i16 {
	return font_types.big_endian_get(self.value)
}
