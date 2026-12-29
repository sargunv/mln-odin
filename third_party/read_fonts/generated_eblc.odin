package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

eblc_min_byte_range :: proc(self: ^Eblc) -> Range(int) {
	return {0, eblc_bitmap_sizes_byte_range(self).end}
}

eblc_min_table_bytes :: proc(self: ^Eblc) -> []u8 {
	data, _ := font_data_slice(eblc_offset_data(self), eblc_min_byte_range(self))
	return data.bytes
}

EBLC_TAG :: font_types.Tag{'E', 'B', 'L', 'C'}

// impl(TopLevelTable)
eblc_tag :: proc($T: typeid) -> font_types.Tag where T == Eblc {
	return EBLC_TAG
}

// impl(FontRead)
eblc_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Eblc {
	table_data := table_data_read(Eblc_Fixed_Header, data, EBLC_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Eblc_Fixed_Header :: struct {
	major_version: font_types.Big_Endian(u16),
	minor_version: font_types.Big_Endian(u16),
	num_sizes:     font_types.Big_Endian(u32),
}

#assert(size_of(Eblc_Fixed_Header) <= EBLC_MIN_SIZE)
#assert(align_of(Eblc_Fixed_Header) == 1)

// The [Embedded Bitmap Location](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc) table
Eblc :: struct {
	data: font_types.Table_Data(Eblc_Fixed_Header),
}

EBLC_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
eblc_offset_data :: #force_inline proc(self: ^Eblc) -> Font_Data {
	return {self.data.data}
}

// Major version of the EBLC table, = 2.
eblc_major_version :: proc(self: ^Eblc) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).major_version)
}

// Minor version of EBLC table, = 0.
eblc_minor_version :: proc(self: ^Eblc) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).minor_version)
}

// Number of BitmapSize records.
eblc_num_sizes :: proc(self: ^Eblc) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_sizes)
}

// BitmapSize records array.
eblc_bitmap_sizes :: proc(self: ^Eblc) -> []Bitmap_Size {
	range := eblc_bitmap_sizes_byte_range(self)
	return font_data_read_array(eblc_offset_data(self), Bitmap_Size, range) or_else nil
}

eblc_major_version_byte_range :: proc(self: ^Eblc) -> Range(int) {
	return {0, size_of(u16)}
}

eblc_minor_version_byte_range :: proc(self: ^Eblc) -> Range(int) {
	start := eblc_major_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

eblc_num_sizes_byte_range :: proc(self: ^Eblc) -> Range(int) {
	start := eblc_minor_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

eblc_bitmap_sizes_byte_range :: proc(self: ^Eblc) -> Range(int) {
	num_sizes := eblc_num_sizes(self)
	start := eblc_num_sizes_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_sizes), size_of(Bitmap_Size)))
	return {start, end}
}

#assert(EBLC_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
