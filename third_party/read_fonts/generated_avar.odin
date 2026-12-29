package mln_third_party_read_fonts

import "base:intrinsics"
import font_types "mln:third_party/font_types"

avar_min_byte_range :: proc(self: ^Avar) -> Range(int) {
	return {0, avar_axis_segment_maps_byte_range(self).end}
}

avar_min_table_bytes :: proc(self: ^Avar) -> []u8 {
	data, _ := font_data_slice(avar_offset_data(self), avar_min_byte_range(self))
	return data.bytes
}

AVAR_TAG :: font_types.Tag{'a', 'v', 'a', 'r'}

// impl(TopLevelTable)
avar_tag :: proc($T: typeid) -> font_types.Tag where T == Avar {
	return AVAR_TAG
}

// impl(FontRead)
avar_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Avar {
	table_data := table_data_read(Avar_Fixed_Header, data, AVAR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Avar_Fixed_Header :: struct {
	version:    font_types.Big_Endian(font_types.Major_Minor),
	_reserved:  font_types.Big_Endian(u16),
	axis_count: font_types.Big_Endian(u16),
}

#assert(size_of(Avar_Fixed_Header) <= AVAR_MIN_SIZE)
#assert(align_of(Avar_Fixed_Header) == 1)

// The [avar (Axis Variations)](https://docs.microsoft.com/en-us/typography/opentype/spec/avar) table
Avar :: struct {
	data: font_types.Table_Data(Avar_Fixed_Header),
}

AVAR_MIN_SIZE :: size_of(font_types.Major_Minor) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
avar_offset_data :: #force_inline proc(self: ^Avar) -> Font_Data {
	return {self.data.data}
}

// Major version number of the axis variations table — set to 1 or 2.
// Minor version number of the axis variations table — set to 0.
avar_version :: proc(self: ^Avar) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The number of variation axes for this font. This must be the same number as axisCount in the 'fvar' table.
avar_axis_count :: proc(self: ^Avar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_count)
}

// The segment maps array — one segment map for each axis, in the order of axes specified in the 'fvar' table.
avar_axis_segment_maps :: proc(self: ^Avar) -> Var_Len_Array(Segment_Maps) {
	range := avar_axis_segment_maps_byte_range(self)
	d, ok := font_data_split_off(avar_offset_data(self), range.start)
	if !ok {
		return {}
	}
	return font_read_read(Var_Len_Array(Segment_Maps), d) or_else {}
}

// Offset to DeltaSetIndexMap table (may be NULL).
avar_axis_index_map_offset :: proc(self: ^Avar) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		avar_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		avar_axis_index_map_offset_byte_range(self),
	)
}

// Attempt to resolve `axis_index_map_offset`.
//
// `ok` is false when the field is absent or the offset is null.
avar_axis_index_map :: proc(self: ^Avar) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := avar_offset_data(self)
	offset := avar_axis_index_map_offset(self) or_return
	return nullable_resolve(offset, Delta_Set_Index_Map, data)
}

// Offset to ItemVariationStore (may be NULL).
avar_var_store_offset :: proc(self: ^Avar) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		avar_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		avar_var_store_offset_byte_range(self),
	)
}

// Attempt to resolve `var_store_offset`.
//
// `ok` is false when the field is absent or the offset is null.
avar_var_store :: proc(self: ^Avar) -> (value: Item_Variation_Store, err: Read_Error, ok: bool) {
	data := avar_offset_data(self)
	offset := avar_var_store_offset(self) or_return
	return nullable_resolve(offset, Item_Variation_Store, data)
}

avar_version_byte_range :: proc(self: ^Avar) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

avar__reserved_byte_range :: proc(self: ^Avar) -> Range(int) {
	start := avar_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

avar_axis_count_byte_range :: proc(self: ^Avar) -> Range(int) {
	start := avar__reserved_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

avar_axis_segment_maps_byte_range :: proc(self: ^Avar) -> Range(int) {
	axis_count := avar_axis_count(self)
	start := avar_axis_count_byte_range(self).end
	data := font_data_split_off(avar_offset_data(self), start) or_else {}
	total := var_size_total_len_for_count(Segment_Maps, data, try_into_usize(axis_count)) or_else 0
	end := usize_saturating_add(start, total)
	return {start, end}
}

avar_axis_index_map_offset_byte_range :: proc(self: ^Avar) -> Range(int) {
	start := avar_axis_segment_maps_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(avar_version(self), 2, 0) else start
	return {start, end}
}

avar_var_store_offset_byte_range :: proc(self: ^Avar) -> Range(int) {
	start := avar_axis_index_map_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(avar_version(self), 2, 0) else start
	return {start, end}
}

#assert(AVAR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// [SegmentMaps](https://learn.microsoft.com/en-us/typography/opentype/spec/avar#table-formats) record
Segment_Maps :: struct {
	// The number of correspondence pairs for this axis.
	position_map_count: font_types.Big_Endian(u16),
	// The array of axis value map records for this axis.
	axis_value_maps:    []Axis_Value_Map, // Borrowed: valid until the font data is freed.
}

// The number of correspondence pairs for this axis.
segment_maps_position_map_count :: proc(self: ^Segment_Maps) -> u16 {
	return font_types.big_endian_get(self.position_map_count)
}

// [AxisValueMap](https://learn.microsoft.com/en-us/typography/opentype/spec/avar#table-formats) record
Axis_Value_Map :: struct {
	// A normalized coordinate value obtained using default normalization.
	from_coordinate: font_types.Big_Endian(font_types.F2_Dot14),
	// The modified, normalized coordinate value.
	to_coordinate:   font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Axis_Value_Map) == size_of(font_types.F2_Dot14) + size_of(font_types.F2_Dot14))
#assert(align_of(Axis_Value_Map) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Axis_Value_Map))

// A normalized coordinate value obtained using default normalization.
axis_value_map_from_coordinate :: proc(self: Axis_Value_Map) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.from_coordinate)
}

// The modified, normalized coordinate value.
axis_value_map_to_coordinate :: proc(self: Axis_Value_Map) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.to_coordinate)
}
