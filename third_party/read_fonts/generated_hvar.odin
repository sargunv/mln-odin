package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"
hvar_min_byte_range :: proc(self: ^Hvar) -> Range(int) {
	return {0, hvar_rsb_mapping_offset_byte_range(self).end}
}

HVAR_TAG :: font_types.Tag{'H', 'V', 'A', 'R'}

// impl(TopLevelTable)
hvar_tag :: proc($T: typeid) -> font_types.Tag where T == Hvar {
	return HVAR_TAG
}

// impl(FontRead)
hvar_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Hvar {
	table_data := table_data_read(Hvar_Fixed_Header, data, HVAR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Hvar_Fixed_Header :: struct {
	version:                      font_types.Big_Endian(font_types.Major_Minor),
	item_variation_store_offset:  font_types.Big_Endian(font_types.Offset32),
	advance_width_mapping_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	lsb_mapping_offset:           font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	rsb_mapping_offset:           font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
}

#assert(size_of(Hvar_Fixed_Header) <= HVAR_MIN_SIZE)
#assert(align_of(Hvar_Fixed_Header) == 1)

// The [HVAR (Horizontal Metrics Variations)](https://docs.microsoft.com/en-us/typography/opentype/spec/hvar) table
Hvar :: struct {
	data: font_types.Table_Data(Hvar_Fixed_Header),
}

HVAR_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
hvar_offset_data :: #force_inline proc(self: ^Hvar) -> Font_Data {
	return {self.data.data}
}

// Major version number of the horizontal metrics variations table — set to 1.
// Minor version number of the horizontal metrics variations table — set to 0.
hvar_version :: proc(self: ^Hvar) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Offset in bytes from the start of this table to the item variation store table.
hvar_item_variation_store_offset :: proc(self: ^Hvar) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).item_variation_store_offset)
}

// Attempt to resolve `item_variation_store_offset`.
hvar_item_variation_store :: proc(self: ^Hvar) -> (value: Item_Variation_Store, err: Read_Error) {
	data := hvar_offset_data(self)
	return offset_resolve(hvar_item_variation_store_offset(self), Item_Variation_Store, data)
}

// Offset in bytes from the start of this table to the delta-set index mapping for advance widths (may be NULL).
hvar_advance_width_mapping_offset :: proc(self: ^Hvar) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).advance_width_mapping_offset)
}

// Attempt to resolve `advance_width_mapping_offset`.
//
// `ok` is false for a null offset.
hvar_advance_width_mapping :: proc(self: ^Hvar) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := hvar_offset_data(self)
	return nullable_resolve(hvar_advance_width_mapping_offset(self), Delta_Set_Index_Map, data)
}

// Offset in bytes from the start of this table to the delta-set index mapping for left side bearings (may be NULL).
hvar_lsb_mapping_offset :: proc(self: ^Hvar) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lsb_mapping_offset)
}

// Attempt to resolve `lsb_mapping_offset`.
//
// `ok` is false for a null offset.
hvar_lsb_mapping :: proc(self: ^Hvar) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := hvar_offset_data(self)
	return nullable_resolve(hvar_lsb_mapping_offset(self), Delta_Set_Index_Map, data)
}

// Offset in bytes from the start of this table to the delta-set index mapping for right side bearings (may be NULL).
hvar_rsb_mapping_offset :: proc(self: ^Hvar) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).rsb_mapping_offset)
}

// Attempt to resolve `rsb_mapping_offset`.
//
// `ok` is false for a null offset.
hvar_rsb_mapping :: proc(self: ^Hvar) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := hvar_offset_data(self)
	return nullable_resolve(hvar_rsb_mapping_offset(self), Delta_Set_Index_Map, data)
}

hvar_version_byte_range :: proc(self: ^Hvar) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

hvar_item_variation_store_offset_byte_range :: proc(self: ^Hvar) -> Range(int) {
	start := hvar_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

hvar_advance_width_mapping_offset_byte_range :: proc(self: ^Hvar) -> Range(int) {
	start := hvar_item_variation_store_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

hvar_lsb_mapping_offset_byte_range :: proc(self: ^Hvar) -> Range(int) {
	start := hvar_advance_width_mapping_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

hvar_rsb_mapping_offset_byte_range :: proc(self: ^Hvar) -> Range(int) {
	start := hvar_lsb_mapping_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

#assert(HVAR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
