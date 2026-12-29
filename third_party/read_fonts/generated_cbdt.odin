package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

cbdt_min_byte_range :: proc(self: ^Cbdt) -> Range(int) {
	return {0, cbdt_minor_version_byte_range(self).end}
}

cbdt_min_table_bytes :: proc(self: ^Cbdt) -> []u8 {
	data, _ := font_data_slice(cbdt_offset_data(self), cbdt_min_byte_range(self))
	return data.bytes
}

CBDT_TAG :: font_types.Tag{'C', 'B', 'D', 'T'}

// impl(TopLevelTable)
cbdt_tag :: proc($T: typeid) -> font_types.Tag where T == Cbdt {
	return CBDT_TAG
}

// impl(FontRead)
cbdt_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Cbdt {
	table_data := table_data_read(Cbdt_Fixed_Header, data, CBDT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cbdt_Fixed_Header :: struct {
	major_version: font_types.Big_Endian(u16),
	minor_version: font_types.Big_Endian(u16),
}

#assert(size_of(Cbdt_Fixed_Header) <= CBDT_MIN_SIZE)
#assert(align_of(Cbdt_Fixed_Header) == 1)

// The [Color Bitmap Data](https://learn.microsoft.com/en-us/typography/opentype/spec/cbdt) table
Cbdt :: struct {
	data: font_types.Table_Data(Cbdt_Fixed_Header),
}

CBDT_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
cbdt_offset_data :: #force_inline proc(self: ^Cbdt) -> Font_Data {
	return {self.data.data}
}

// Major version of the CBDT table, = 3.
cbdt_major_version :: proc(self: ^Cbdt) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).major_version)
}

// Minor version of CBDT table, = 0.
cbdt_minor_version :: proc(self: ^Cbdt) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).minor_version)
}

cbdt_major_version_byte_range :: proc(self: ^Cbdt) -> Range(int) {
	return {0, size_of(u16)}
}

cbdt_minor_version_byte_range :: proc(self: ^Cbdt) -> Range(int) {
	start := cbdt_major_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

#assert(CBDT_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
