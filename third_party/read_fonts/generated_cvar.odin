package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

cvar_min_byte_range :: proc(self: ^Cvar) -> Range(int) {
	return {0, cvar_tuple_variation_headers_byte_range(self).end}
}

CVAR_TAG :: font_types.Tag{'c', 'v', 'a', 'r'}

// impl(TopLevelTable)
cvar_tag :: proc($T: typeid) -> font_types.Tag where T == Cvar {
	return CVAR_TAG
}

// impl(FontRead)
cvar_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Cvar {
	table_data := table_data_read(Cvar_Fixed_Header, data, CVAR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cvar_Fixed_Header :: struct {
	version:               font_types.Big_Endian(font_types.Major_Minor),
	tuple_variation_count: font_types.Big_Endian(Tuple_Variation_Count),
	data_offset:           font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Cvar_Fixed_Header) <= CVAR_MIN_SIZE)
#assert(align_of(Cvar_Fixed_Header) == 1)

// The [cvar](https://learn.microsoft.com/en-us/typography/opentype/spec/cvar) table.
Cvar :: struct {
	data: font_types.Table_Data(Cvar_Fixed_Header),
}

CVAR_MIN_SIZE :: size_of(font_types.Major_Minor) + size_of(Tuple_Variation_Count) + size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
cvar_offset_data :: #force_inline proc(self: ^Cvar) -> Font_Data {
	return {self.data.data}
}

// Major/minor version number of the CVT variations table — set to (1,0).
cvar_version :: proc(self: ^Cvar) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// A packed field. The high 4 bits are flags, and the low 12 bits
// are the number of tuple variation tables for this glyph. The
// number of tuple variation tables can be any number between 1
// and 4095.
cvar_tuple_variation_count :: proc(self: ^Cvar) -> Tuple_Variation_Count {
	return tuple_variation_count_from_raw(font_types.table_data_header(self.data).tuple_variation_count.raw)
}

// Offset from the start of the 'cvar' table to the serialized data.
cvar_data_offset :: proc(self: ^Cvar) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).data_offset)
}

// Attempt to resolve `data_offset`.
cvar_data :: proc(self: ^Cvar) -> (value: Font_Data, err: Read_Error) {
	data := cvar_offset_data(self)
	return offset_resolve(cvar_data_offset(self), Font_Data, data)
}

cvar_version_byte_range :: proc(self: ^Cvar) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

cvar_tuple_variation_count_byte_range :: proc(self: ^Cvar) -> Range(int) {
	start := cvar_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Tuple_Variation_Count))}
}

cvar_data_offset_byte_range :: proc(self: ^Cvar) -> Range(int) {
	start := cvar_tuple_variation_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

cvar_tuple_variation_headers_byte_range :: proc(self: ^Cvar) -> Range(int) {
	start := cvar_data_offset_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_sub(len(cvar_offset_data(self).bytes), start))
	return {start, end}
}

#assert(CVAR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
