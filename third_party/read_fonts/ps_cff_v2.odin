package mln_third_party_read_fonts

// CFF version 2.
//
// The raw tables are in generated_cff2.odin.

import font_types "mln:third_party/font_types"

// The [Compact Font Format (CFF) version 2](https://learn.microsoft.com/en-us/typography/opentype/spec/cff2) table
//
// It borrows the font data.
Cff2 :: struct {
	header:       Cff2_Header,
	global_subrs: V2_Index,
}

cff2_offset_data :: proc(self: ^Cff2) -> Font_Data {
	return cff2_header_offset_data(&self.header)
}

// Returns the raw data containing the top dict. It borrows the font data.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#7-top-dict-data>
cff2_top_dict_data :: proc(self: ^Cff2) -> []u8 {
	return cff2_header_top_dict_data(&self.header)
}

// The `CFF2` table's tag.
CFF2_TAG :: font_types.Tag{'C', 'F', 'F', '2'}

// impl(TopLevelTable)
cff2_tag :: proc($T: typeid) -> font_types.Tag where T == Cff2 {
	return CFF2_TAG
}

// impl(FontRead)
cff2_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Cff2 {
	header := font_read_read(Cff2_Header, data) or_return
	global_subrs := font_read_read(V2_Index, Font_Data{cff2_header_trailing_data(&header)}) or_return
	return Cff2{header = header, global_subrs = global_subrs}, nil
}
