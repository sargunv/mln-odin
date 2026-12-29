package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

ankr_min_byte_range :: proc(self: ^Ankr) -> Range(int) {
	return {0, ankr_glyph_data_table_offset_byte_range(self).end}
}

ANKR_TAG :: font_types.Tag{'a', 'n', 'k', 'r'}

// impl(TopLevelTable)
ankr_tag :: proc($T: typeid) -> font_types.Tag where T == Ankr {
	return ANKR_TAG
}

// impl(FontRead)
ankr_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Ankr {
	table_data := table_data_read(Ankr_Fixed_Header, data, ANKR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ankr_Fixed_Header :: struct {
	version:                 font_types.Big_Endian(u16),
	flags:                   font_types.Big_Endian(u16),
	lookup_table_offset:     font_types.Big_Endian(font_types.Offset32),
	glyph_data_table_offset: font_types.Big_Endian(u32),
}

#assert(size_of(Ankr_Fixed_Header) <= ANKR_MIN_SIZE)
#assert(align_of(Ankr_Fixed_Header) == 1)

// The [anchor point](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6ankr.html) table.
Ankr :: struct {
	data: font_types.Table_Data(Ankr_Fixed_Header),
}

ANKR_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(font_types.Offset32) + size_of(u32)

// The table's data, from whose start its offsets count.
ankr_offset_data :: #force_inline proc(self: ^Ankr) -> Font_Data {
	return {self.data.data}
}

// Version number (set to zero).
ankr_version :: proc(self: ^Ankr) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Flags (currently unused; set to zero).
ankr_flags :: proc(self: ^Ankr) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).flags)
}

// Offset to the table's lookup table; currently this is always `0x0000000C`.
//
// Lookup values are two byte offsets into the glyph data table.
ankr_lookup_table_offset :: proc(self: ^Ankr) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_table_offset)
}

// Attempt to resolve `lookup_table_offset`.
ankr_lookup_table :: proc(self: ^Ankr) -> (value: Lookup_U16, err: Read_Error) {
	data := ankr_offset_data(self)
	return offset_resolve(ankr_lookup_table_offset(self), Lookup_U16, data)
}

// Offset to the glyph data table.
ankr_glyph_data_table_offset :: proc(self: ^Ankr) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_data_table_offset)
}

ankr_version_byte_range :: proc(self: ^Ankr) -> Range(int) {
	return {0, size_of(u16)}
}

ankr_flags_byte_range :: proc(self: ^Ankr) -> Range(int) {
	start := ankr_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

ankr_lookup_table_offset_byte_range :: proc(self: ^Ankr) -> Range(int) {
	start := ankr_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

ankr_glyph_data_table_offset_byte_range :: proc(self: ^Ankr) -> Range(int) {
	start := ankr_lookup_table_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

#assert(ANKR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
glyph_data_entry_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Glyph_Data_Entry {
	table_data := table_data_read(Glyph_Data_Entry_Fixed_Header, data, GLYPH_DATA_ENTRY_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Glyph_Data_Entry_Fixed_Header :: struct {
	num_points: font_types.Big_Endian(u32),
}

#assert(size_of(Glyph_Data_Entry_Fixed_Header) <= GLYPH_DATA_ENTRY_MIN_SIZE)
#assert(align_of(Glyph_Data_Entry_Fixed_Header) == 1)

Glyph_Data_Entry :: struct {
	data: font_types.Table_Data(Glyph_Data_Entry_Fixed_Header),
}

GLYPH_DATA_ENTRY_MIN_SIZE :: size_of(u32)

// The table's data, from whose start its offsets count.
glyph_data_entry_offset_data :: #force_inline proc(self: ^Glyph_Data_Entry) -> Font_Data {
	return {self.data.data}
}

// Number of anchor points for this glyph.
glyph_data_entry_num_points :: proc(self: ^Glyph_Data_Entry) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_points)
}

// Individual anchor points.
glyph_data_entry_anchor_points :: proc(self: ^Glyph_Data_Entry) -> []Ankr_Anchor_Point {
	range := glyph_data_entry_anchor_points_byte_range(self)
	return font_data_read_array(glyph_data_entry_offset_data(self), Ankr_Anchor_Point, range) or_else nil
}

glyph_data_entry_num_points_byte_range :: proc(self: ^Glyph_Data_Entry) -> Range(int) {
	return {0, size_of(u32)}
}

glyph_data_entry_anchor_points_byte_range :: proc(self: ^Glyph_Data_Entry) -> Range(int) {
	num_points := glyph_data_entry_num_points(self)
	start := glyph_data_entry_num_points_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_points), size_of(Ankr_Anchor_Point)))
	return {start, end}
}

#assert(GLYPH_DATA_ENTRY_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Individual anchor point.
Ankr_Anchor_Point :: struct {
	x: font_types.Big_Endian(i16),
	y: font_types.Big_Endian(i16),
}

#assert(size_of(Ankr_Anchor_Point) == size_of(i16) + size_of(i16))
#assert(align_of(Ankr_Anchor_Point) == 1)

ankr_anchor_point_x :: proc(self: Ankr_Anchor_Point) -> i16 {
	return font_types.big_endian_get(self.x)
}

ankr_anchor_point_y :: proc(self: Ankr_Anchor_Point) -> i16 {
	return font_types.big_endian_get(self.y)
}
