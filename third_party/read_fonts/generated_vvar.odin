package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"
vvar_min_byte_range :: proc(self: ^Vvar) -> Range(int) {
	return {0, vvar_v_org_mapping_offset_byte_range(self).end}
}

// `VVAR`
VVAR_TAG :: font_types.Tag{'V', 'V', 'A', 'R'}

// impl(TopLevelTable)
vvar_tag :: proc($T: typeid) -> font_types.Tag where T == Vvar {
	return VVAR_TAG
}

// impl(FontRead)
vvar_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Vvar {
	table_data := table_data_read(Vvar_Fixed_Header, data, VVAR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Vvar_Fixed_Header :: struct {
	version:                       font_types.Big_Endian(font_types.Major_Minor),
	item_variation_store_offset:   font_types.Big_Endian(font_types.Offset32),
	advance_height_mapping_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	tsb_mapping_offset:            font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	bsb_mapping_offset:            font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	v_org_mapping_offset:          font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
}

#assert(size_of(Vvar_Fixed_Header) <= VVAR_MIN_SIZE)
#assert(align_of(Vvar_Fixed_Header) == 1)

// The [VVAR (Vertical Metrics Variations)](https://docs.microsoft.com/en-us/typography/opentype/spec/vvar) table
Vvar :: struct {
	data: font_types.Table_Data(Vvar_Fixed_Header),
}

VVAR_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
vvar_offset_data :: #force_inline proc(self: ^Vvar) -> Font_Data {
	return {self.data.data}
}

// Major version number of the horizontal metrics variations table — set to 1.
// Minor version number of the horizontal metrics variations table — set to 0.
vvar_version :: proc(self: ^Vvar) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Offset in bytes from the start of this table to the item variation store table.
vvar_item_variation_store_offset :: proc(self: ^Vvar) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).item_variation_store_offset)
}

// Attempt to resolve `item_variation_store_offset`.
vvar_item_variation_store :: proc(self: ^Vvar) -> (value: Item_Variation_Store, err: Read_Error) {
	data := vvar_offset_data(self)
	return offset_resolve(vvar_item_variation_store_offset(self), Item_Variation_Store, data)
}

// Offset in bytes from the start of this table to the delta-set index mapping for advance heights (may be NULL).
vvar_advance_height_mapping_offset :: proc(self: ^Vvar) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).advance_height_mapping_offset)
}

// Attempt to resolve `advance_height_mapping_offset`.
//
// `ok` is false for a null offset.
vvar_advance_height_mapping :: proc(self: ^Vvar) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := vvar_offset_data(self)
	return nullable_resolve(vvar_advance_height_mapping_offset(self), Delta_Set_Index_Map, data)
}

// Offset in bytes from the start of this table to the delta-set index mapping for top side bearings (may be NULL).
vvar_tsb_mapping_offset :: proc(self: ^Vvar) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).tsb_mapping_offset)
}

// Attempt to resolve `tsb_mapping_offset`.
//
// `ok` is false for a null offset.
vvar_tsb_mapping :: proc(self: ^Vvar) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := vvar_offset_data(self)
	return nullable_resolve(vvar_tsb_mapping_offset(self), Delta_Set_Index_Map, data)
}

// Offset in bytes from the start of this table to the delta-set index mapping for bottom side bearings (may be NULL).
vvar_bsb_mapping_offset :: proc(self: ^Vvar) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).bsb_mapping_offset)
}

// Attempt to resolve `bsb_mapping_offset`.
//
// `ok` is false for a null offset.
vvar_bsb_mapping :: proc(self: ^Vvar) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := vvar_offset_data(self)
	return nullable_resolve(vvar_bsb_mapping_offset(self), Delta_Set_Index_Map, data)
}

// Offset in bytes from the start of this table to the delta-set index mapping for Y coordinates of vertical origins (may be NULL).
vvar_v_org_mapping_offset :: proc(self: ^Vvar) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).v_org_mapping_offset)
}

// Attempt to resolve `v_org_mapping_offset`.
//
// `ok` is false for a null offset.
vvar_v_org_mapping :: proc(self: ^Vvar) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := vvar_offset_data(self)
	return nullable_resolve(vvar_v_org_mapping_offset(self), Delta_Set_Index_Map, data)
}

vvar_version_byte_range :: proc(self: ^Vvar) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

vvar_item_variation_store_offset_byte_range :: proc(self: ^Vvar) -> Range(int) {
	start := vvar_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

vvar_advance_height_mapping_offset_byte_range :: proc(self: ^Vvar) -> Range(int) {
	start := vvar_item_variation_store_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

vvar_tsb_mapping_offset_byte_range :: proc(self: ^Vvar) -> Range(int) {
	start := vvar_advance_height_mapping_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

vvar_bsb_mapping_offset_byte_range :: proc(self: ^Vvar) -> Range(int) {
	start := vvar_tsb_mapping_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

vvar_v_org_mapping_offset_byte_range :: proc(self: ^Vvar) -> Range(int) {
	start := vvar_bsb_mapping_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

#assert(VVAR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
