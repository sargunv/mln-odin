package mln_third_party_read_fonts

// `V2_Index` is the INDEX of a 'CFF2' table; that of 'CFF ' is `V1_Index`.

import font_types "mln:third_party/font_types"

cff2_header_min_byte_range :: proc(self: ^Cff2_Header) -> Range(int) {
	return {0, cff2_header_trailing_data_byte_range(self).end}
}

// impl(FontRead)
cff2_header_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cff2_Header {
	table_data := table_data_read(Cff2_Header_Fixed_Header, data, CFF2_HEADER_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cff2_Header_Fixed_Header :: struct {
	major_version:   u8,
	minor_version:   u8,
	header_size:     u8,
	top_dict_length: font_types.Big_Endian(u16),
}

#assert(size_of(Cff2_Header_Fixed_Header) <= CFF2_HEADER_MIN_SIZE)
#assert(align_of(Cff2_Header_Fixed_Header) == 1)

// [Compact Font Format (CFF) version 2](https://learn.microsoft.com/en-us/typography/opentype/spec/cff2) table header
Cff2_Header :: struct {
	data: font_types.Table_Data(Cff2_Header_Fixed_Header),
}

CFF2_HEADER_MIN_SIZE :: size_of(u8) + size_of(u8) + size_of(u8) + size_of(u16)

// The table's data, from whose start its offsets count.
cff2_header_offset_data :: #force_inline proc(self: ^Cff2_Header) -> Font_Data {
	return {self.data.data}
}

// Format major version (set to 2).
cff2_header_major_version :: proc(self: ^Cff2_Header) -> u8 {
	return font_types.table_data_header(self.data).major_version
}

// Format minor version (set to 0).
cff2_header_minor_version :: proc(self: ^Cff2_Header) -> u8 {
	return font_types.table_data_header(self.data).minor_version
}

// Header size (bytes).
cff2_header_header_size :: proc(self: ^Cff2_Header) -> u8 {
	return font_types.table_data_header(self.data).header_size
}

// Length of Top DICT structure in bytes.
cff2_header_top_dict_length :: proc(self: ^Cff2_Header) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).top_dict_length)
}

// Padding bytes before the start of the Top DICT.
cff2_header__padding :: proc(self: ^Cff2_Header) -> []u8 {
	range := cff2_header__padding_byte_range(self)
	return font_data_read_array(cff2_header_offset_data(self), u8, range) or_else nil
}

// Data containing the Top DICT.
cff2_header_top_dict_data :: proc(self: ^Cff2_Header) -> []u8 {
	range := cff2_header_top_dict_data_byte_range(self)
	return font_data_read_array(cff2_header_offset_data(self), u8, range) or_else nil
}

// Remaining table data.
cff2_header_trailing_data :: proc(self: ^Cff2_Header) -> []u8 {
	range := cff2_header_trailing_data_byte_range(self)
	return font_data_read_array(cff2_header_offset_data(self), u8, range) or_else nil
}

cff2_header_major_version_byte_range :: proc(self: ^Cff2_Header) -> Range(int) {
	return {0, size_of(u8)}
}

cff2_header_minor_version_byte_range :: proc(self: ^Cff2_Header) -> Range(int) {
	start := cff2_header_major_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

cff2_header_header_size_byte_range :: proc(self: ^Cff2_Header) -> Range(int) {
	start := cff2_header_minor_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

cff2_header_top_dict_length_byte_range :: proc(self: ^Cff2_Header) -> Range(int) {
	start := cff2_header_header_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cff2_header__padding_byte_range :: proc(self: ^Cff2_Header) -> Range(int) {
	header_size := cff2_header_header_size(self)
	start := cff2_header_top_dict_length_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_subtract(header_size, 5), size_of(u8)))
	return {start, end}
}

cff2_header_top_dict_data_byte_range :: proc(self: ^Cff2_Header) -> Range(int) {
	top_dict_length := cff2_header_top_dict_length(self)
	start := cff2_header__padding_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(top_dict_length), size_of(u8)))
	return {start, end}
}

cff2_header_trailing_data_byte_range :: proc(self: ^Cff2_Header) -> Range(int) {
	start := cff2_header_top_dict_data_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(cff2_header_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(CFF2_HEADER_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

v2_index_min_byte_range :: proc(self: ^V2_Index) -> Range(int) {
	return {0, v2_index_data_byte_range(self).end}
}

// impl(FontRead)
v2_index_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	V2_Index {
	table_data := table_data_read(V2_Index_Fixed_Header, data, V2_INDEX_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
V2_Index_Fixed_Header :: struct {
	count:    font_types.Big_Endian(u32),
	off_size: u8,
}

#assert(size_of(V2_Index_Fixed_Header) <= V2_INDEX_MIN_SIZE)
#assert(align_of(V2_Index_Fixed_Header) == 1)

// An array of variable-sized objects in a `CFF2` table.
V2_Index :: struct {
	data: font_types.Table_Data(V2_Index_Fixed_Header),
}

V2_INDEX_MIN_SIZE :: size_of(u32) + size_of(u8)

// The table's data, from whose start its offsets count.
v2_index_offset_data :: #force_inline proc(self: ^V2_Index) -> Font_Data {
	return {self.data.data}
}

// Number of objects stored in INDEX.
v2_index_count :: proc(self: ^V2_Index) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).count)
}

// Object array element size.
v2_index_off_size :: proc(self: ^V2_Index) -> u8 {
	return font_types.table_data_header(self.data).off_size
}

// Bytes containing `count + 1` offsets each of `off_size`.
v2_index_offsets :: proc(self: ^V2_Index) -> []u8 {
	range := v2_index_offsets_byte_range(self)
	return font_data_read_array(v2_index_offset_data(self), u8, range) or_else nil
}

// Array containing the object data.
v2_index_data :: proc(self: ^V2_Index) -> []u8 {
	range := v2_index_data_byte_range(self)
	return font_data_read_array(v2_index_offset_data(self), u8, range) or_else nil
}

v2_index_count_byte_range :: proc(self: ^V2_Index) -> Range(int) {
	return {0, size_of(u32)}
}

v2_index_off_size_byte_range :: proc(self: ^V2_Index) -> Range(int) {
	start := v2_index_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

v2_index_offsets_byte_range :: proc(self: ^V2_Index) -> Range(int) {
	count := v2_index_count(self)
	off_size := v2_index_off_size(self)
	start := v2_index_off_size_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_add_multiply(count, 1, off_size), size_of(u8)))
	return {start, end}
}

v2_index_data_byte_range :: proc(self: ^V2_Index) -> Range(int) {
	start := v2_index_offsets_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(v2_index_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(V2_INDEX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
