package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

ebdt_min_byte_range :: proc(self: ^Ebdt) -> Range(int) {
	return {0, ebdt_minor_version_byte_range(self).end}
}

ebdt_min_table_bytes :: proc(self: ^Ebdt) -> []u8 {
	data, _ := font_data_slice(ebdt_offset_data(self), ebdt_min_byte_range(self))
	return data.bytes
}

EBDT_TAG :: font_types.Tag{'E', 'B', 'D', 'T'}

// impl(TopLevelTable)
ebdt_tag :: proc($T: typeid) -> font_types.Tag where T == Ebdt {
	return EBDT_TAG
}

// impl(FontRead)
ebdt_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Ebdt {
	table_data := table_data_read(Ebdt_Fixed_Header, data, EBDT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ebdt_Fixed_Header :: struct {
	major_version: font_types.Big_Endian(u16),
	minor_version: font_types.Big_Endian(u16),
}

#assert(size_of(Ebdt_Fixed_Header) <= EBDT_MIN_SIZE)
#assert(align_of(Ebdt_Fixed_Header) == 1)

// The [Embedded Bitmap Data](https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt) table
Ebdt :: struct {
	data: font_types.Table_Data(Ebdt_Fixed_Header),
}

EBDT_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
ebdt_offset_data :: #force_inline proc(self: ^Ebdt) -> Font_Data {
	return {self.data.data}
}

// Major version of the EBDT table, = 2.
ebdt_major_version :: proc(self: ^Ebdt) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).major_version)
}

// Minor version of EBDT table, = 0.
ebdt_minor_version :: proc(self: ^Ebdt) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).minor_version)
}

ebdt_major_version_byte_range :: proc(self: ^Ebdt) -> Range(int) {
	return {0, size_of(u16)}
}

ebdt_minor_version_byte_range :: proc(self: ^Ebdt) -> Range(int) {
	start := ebdt_major_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

#assert(EBDT_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
