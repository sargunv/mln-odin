package mln_third_party_read_fonts

import "base:intrinsics"
import font_types "mln:third_party/font_types"

mvar_min_byte_range :: proc(self: ^Mvar) -> Range(int) {
	return {0, mvar_value_records_byte_range(self).end}
}

// `MVAR`
MVAR_TAG :: font_types.Tag{'M', 'V', 'A', 'R'}

// impl(TopLevelTable)
mvar_tag :: proc($T: typeid) -> font_types.Tag where T == Mvar {
	return MVAR_TAG
}

// impl(FontRead)
mvar_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Mvar {
	table_data := table_data_read(Mvar_Fixed_Header, data, MVAR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mvar_Fixed_Header :: struct {
	version:                     font_types.Big_Endian(font_types.Major_Minor),
	_reserved:                   font_types.Big_Endian(u16),
	value_record_size:           font_types.Big_Endian(u16),
	value_record_count:          font_types.Big_Endian(u16),
	item_variation_store_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
}

#assert(size_of(Mvar_Fixed_Header) <= MVAR_MIN_SIZE)
#assert(align_of(Mvar_Fixed_Header) == 1)

// The [MVAR (Metrics Variations)](https://docs.microsoft.com/en-us/typography/opentype/spec/mvar) table
Mvar :: struct {
	data: font_types.Table_Data(Mvar_Fixed_Header),
}

MVAR_MIN_SIZE ::
	size_of(font_types.Major_Minor) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
mvar_offset_data :: #force_inline proc(self: ^Mvar) -> Font_Data {
	return {self.data.data}
}

// Major version number of the horizontal metrics variations table — set to 1.
// Minor version number of the horizontal metrics variations table — set to 0.
mvar_version :: proc(self: ^Mvar) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The size in bytes of each value record — must be greater than zero.
mvar_value_record_size :: proc(self: ^Mvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).value_record_size)
}

// The number of value records — may be zero.
mvar_value_record_count :: proc(self: ^Mvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).value_record_count)
}

// Offset in bytes from the start of this table to the item variation store table. If valueRecordCount is zero, set to zero; if valueRecordCount is greater than zero, must be greater than zero.
mvar_item_variation_store_offset :: proc(self: ^Mvar) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).item_variation_store_offset)
}

// Attempt to resolve `item_variation_store_offset`.
//
// `ok` is false for a null offset.
mvar_item_variation_store :: proc(self: ^Mvar) -> (value: Item_Variation_Store, err: Read_Error, ok: bool) {
	data := mvar_offset_data(self)
	return nullable_resolve(mvar_item_variation_store_offset(self), Item_Variation_Store, data)
}

// Array of value records that identify target items and the associated delta-set index for each. The valueTag records must be in binary order of their valueTag field.
mvar_value_records :: proc(self: ^Mvar) -> Computed_Array(Mvar_Value_Record, u16) {
	range := mvar_value_records_byte_range(self)
	return(
		computed_array_make(
			Mvar_Value_Record,
			mvar_offset_data(self),
			range,
			mvar_value_record_size(self),
		) or_else {} \
	)
}

mvar_version_byte_range :: proc(self: ^Mvar) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

mvar__reserved_byte_range :: proc(self: ^Mvar) -> Range(int) {
	start := mvar_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mvar_value_record_size_byte_range :: proc(self: ^Mvar) -> Range(int) {
	start := mvar__reserved_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mvar_value_record_count_byte_range :: proc(self: ^Mvar) -> Range(int) {
	start := mvar_value_record_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mvar_item_variation_store_offset_byte_range :: proc(self: ^Mvar) -> Range(int) {
	start := mvar_value_record_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mvar_value_records_byte_range :: proc(self: ^Mvar) -> Range(int) {
	value_record_count := mvar_value_record_count(self)
	start := mvar_item_variation_store_offset_byte_range(self).end
	item_size := compute_size(Mvar_Value_Record, mvar_value_record_size(self)) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(value_record_count), item_size))
	return {start, end}
}

#assert(MVAR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// [ValueRecord](https://learn.microsoft.com/en-us/typography/opentype/spec/mvar#table-formats) metrics variation record
Mvar_Value_Record :: struct {
	// Four-byte tag identifying a font-wide measure.
	value_tag:             font_types.Big_Endian(font_types.Tag),
	// A delta-set outer index — used to select an item variation data subtable within the item variation store.
	delta_set_outer_index: font_types.Big_Endian(u16),
	// A delta-set inner index — used to select a delta-set row within an item variation data subtable.
	delta_set_inner_index: font_types.Big_Endian(u16),
}

#assert(size_of(Mvar_Value_Record) == size_of(font_types.Tag) + size_of(u16) + size_of(u16))
#assert(align_of(Mvar_Value_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Mvar_Value_Record))

// Four-byte tag identifying a font-wide measure.
mvar_value_record_value_tag :: proc(self: Mvar_Value_Record) -> font_types.Tag {
	return font_types.big_endian_get(self.value_tag)
}

// A delta-set outer index — used to select an item variation data subtable within the item variation store.
mvar_value_record_delta_set_outer_index :: proc(self: Mvar_Value_Record) -> u16 {
	return font_types.big_endian_get(self.delta_set_outer_index)
}

// A delta-set inner index — used to select a delta-set row within an item variation data subtable.
mvar_value_record_delta_set_inner_index :: proc(self: Mvar_Value_Record) -> u16 {
	return font_types.big_endian_get(self.delta_set_inner_index)
}
