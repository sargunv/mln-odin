package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

cblc_min_byte_range :: proc(self: ^Cblc) -> Range(int) {
	return {0, cblc_bitmap_sizes_byte_range(self).end}
}

cblc_min_table_bytes :: proc(self: ^Cblc) -> []u8 {
	data, _ := font_data_slice(cblc_offset_data(self), cblc_min_byte_range(self))
	return data.bytes
}

CBLC_TAG :: font_types.Tag{'C', 'B', 'L', 'C'}

// impl(TopLevelTable)
cblc_tag :: proc($T: typeid) -> font_types.Tag where T == Cblc {
	return CBLC_TAG
}

// impl(FontRead)
cblc_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Cblc {
	table_data := table_data_read(Cblc_Fixed_Header, data, CBLC_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cblc_Fixed_Header :: struct {
	major_version: font_types.Big_Endian(u16),
	minor_version: font_types.Big_Endian(u16),
	num_sizes:     font_types.Big_Endian(u32),
}

#assert(size_of(Cblc_Fixed_Header) <= CBLC_MIN_SIZE)
#assert(align_of(Cblc_Fixed_Header) == 1)

// The [Color Bitmap Location](https://learn.microsoft.com/en-us/typography/opentype/spec/cblc) table
Cblc :: struct {
	data: font_types.Table_Data(Cblc_Fixed_Header),
}

CBLC_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
cblc_offset_data :: #force_inline proc(self: ^Cblc) -> Font_Data {
	return {self.data.data}
}

// Major version of the CBLC table, = 3.
cblc_major_version :: proc(self: ^Cblc) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).major_version)
}

// Minor version of CBLC table, = 0.
cblc_minor_version :: proc(self: ^Cblc) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).minor_version)
}

// Number of BitmapSize records.
cblc_num_sizes :: proc(self: ^Cblc) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_sizes)
}

// BitmapSize records array.
cblc_bitmap_sizes :: proc(self: ^Cblc) -> []Bitmap_Size {
	range := cblc_bitmap_sizes_byte_range(self)
	return font_data_read_array(cblc_offset_data(self), Bitmap_Size, range) or_else nil
}

cblc_major_version_byte_range :: proc(self: ^Cblc) -> Range(int) {
	return {0, size_of(u16)}
}

cblc_minor_version_byte_range :: proc(self: ^Cblc) -> Range(int) {
	start := cblc_major_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cblc_num_sizes_byte_range :: proc(self: ^Cblc) -> Range(int) {
	start := cblc_minor_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cblc_bitmap_sizes_byte_range :: proc(self: ^Cblc) -> Range(int) {
	num_sizes := cblc_num_sizes(self)
	start := cblc_num_sizes_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_sizes), size_of(Bitmap_Size)))
	return {start, end}
}

#assert(CBLC_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
