package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

ltag_min_byte_range :: proc(self: ^Ltag) -> Range(int) {
	return {0, ltag_tag_ranges_byte_range(self).end}
}

// `ltag`
LTAG_TAG :: font_types.Tag{'l', 't', 'a', 'g'}

// impl(TopLevelTable)
ltag_tag :: proc($T: typeid) -> font_types.Tag where T == Ltag {
	return LTAG_TAG
}

// impl(FontRead)
ltag_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Ltag {
	table_data := table_data_read(Ltag_Fixed_Header, data, LTAG_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ltag_Fixed_Header :: struct {
	version:  font_types.Big_Endian(u32),
	flags:    font_types.Big_Endian(u32),
	num_tags: font_types.Big_Endian(u32),
}

#assert(size_of(Ltag_Fixed_Header) <= LTAG_MIN_SIZE)
#assert(align_of(Ltag_Fixed_Header) == 1)

// The [language tag](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6ltag.html) table.
Ltag :: struct {
	data: font_types.Table_Data(Ltag_Fixed_Header),
}

LTAG_MIN_SIZE :: size_of(u32) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
ltag_offset_data :: #force_inline proc(self: ^Ltag) -> Font_Data {
	return {self.data.data}
}

// Table version; currently 1.
ltag_version :: proc(self: ^Ltag) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Table flags; currently none defined.
ltag_flags :: proc(self: ^Ltag) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).flags)
}

// Number of language tags which follow.
ltag_num_tags :: proc(self: ^Ltag) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_tags)
}

// Range of each tag's string.
ltag_tag_ranges :: proc(self: ^Ltag) -> []FT_String_Range {
	range := ltag_tag_ranges_byte_range(self)
	return font_data_read_array(ltag_offset_data(self), FT_String_Range, range) or_else nil
}

ltag_version_byte_range :: proc(self: ^Ltag) -> Range(int) {
	return {0, size_of(u32)}
}

ltag_flags_byte_range :: proc(self: ^Ltag) -> Range(int) {
	start := ltag_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

ltag_num_tags_byte_range :: proc(self: ^Ltag) -> Range(int) {
	start := ltag_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

ltag_tag_ranges_byte_range :: proc(self: ^Ltag) -> Range(int) {
	num_tags := ltag_num_tags(self)
	start := ltag_num_tags_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_tags), size_of(FT_String_Range)))
	return {start, end}
}

#assert(LTAG_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Offset and length of string in `ltag` table.
FT_String_Range :: struct {
	// Offset from the start of the table to the beginning of the string.
	offset: font_types.Big_Endian(u16),
	// String length (in bytes).
	length: font_types.Big_Endian(u16),
}

#assert(size_of(FT_String_Range) == size_of(u16) + size_of(u16))
#assert(align_of(FT_String_Range) == 1)

// Offset from the start of the table to the beginning of the string.
ft_string_range_offset :: proc(self: FT_String_Range) -> u16 {
	return font_types.big_endian_get(self.offset)
}

// String length (in bytes).
ft_string_range_length :: proc(self: FT_String_Range) -> u16 {
	return font_types.big_endian_get(self.length)
}
