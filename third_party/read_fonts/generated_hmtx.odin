package mln_third_party_read_fonts

import "base:intrinsics"
import font_types "mln:third_party/font_types"

hmtx_min_byte_range :: proc(self: ^Hmtx) -> Range(int) {
	return {0, hmtx_left_side_bearings_byte_range(self).end}
}

hmtx_min_table_bytes :: proc(self: ^Hmtx) -> []u8 {
	data, _ := font_data_slice(hmtx_offset_data(self), hmtx_min_byte_range(self))
	return data.bytes
}

HMTX_TAG :: font_types.Tag{'h', 'm', 't', 'x'}

// impl(TopLevelTable)
hmtx_tag :: proc($T: typeid) -> font_types.Tag where T == Hmtx {
	return HMTX_TAG
}

// impl(FontRead)
hmtx_read_with_args :: proc($T: typeid, data: Font_Data, args: u16) -> (value: T, err: Read_Error) where T == Hmtx {
	table_data := table_data_read(Hmtx_Fixed_Header, data, HMTX_MIN_SIZE) or_return
	return {data = table_data, number_of_h_metrics = args}, nil
}

hmtx_read :: proc(data: Font_Data, number_of_h_metrics: u16) -> (value: Hmtx, err: Read_Error) {
	return hmtx_read_with_args(Hmtx, data, number_of_h_metrics)
}

// The fields at the start of the table, which are read directly.
Hmtx_Fixed_Header :: struct {}

#assert(size_of(Hmtx_Fixed_Header) <= HMTX_MIN_SIZE)
#assert(align_of(Hmtx_Fixed_Header) == 1)

// The [hmtx (Horizontal Metrics)](https://docs.microsoft.com/en-us/typography/opentype/spec/hmtx) table
Hmtx :: struct {
	data:                font_types.Table_Data(Hmtx_Fixed_Header),
	number_of_h_metrics: u16,
}

HMTX_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
hmtx_offset_data :: #force_inline proc(self: ^Hmtx) -> Font_Data {
	return {self.data.data}
}

// Paired advance width/height and left/top side bearing values for each
// glyph. Records are indexed by glyph ID.
hmtx_h_metrics :: proc(self: ^Hmtx) -> []Long_Metric {
	range := hmtx_h_metrics_byte_range(self)
	return font_data_read_array(hmtx_offset_data(self), Long_Metric, range) or_else nil
}

// Leading (left/top) side bearings for glyph IDs greater than or equal to
// numberOfLongMetrics.
hmtx_left_side_bearings :: proc(self: ^Hmtx) -> []font_types.Big_Endian(i16) {
	range := hmtx_left_side_bearings_byte_range(self)
	return font_data_read_array(hmtx_offset_data(self), font_types.Big_Endian(i16), range) or_else nil
}

hmtx_h_metrics_byte_range :: proc(self: ^Hmtx) -> Range(int) {
	return {0, usize_saturating_mul(try_into_usize(self.number_of_h_metrics), size_of(Long_Metric))}
}

hmtx_left_side_bearings_byte_range :: proc(self: ^Hmtx) -> Range(int) {
	start := hmtx_h_metrics_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(hmtx_offset_data(self).bytes), start) / size_of(i16) * size_of(i16),
	)
	return {start, end}
}

#assert(HMTX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

hmtx_extended_min_byte_range :: proc(self: ^Hmtx_Extended) -> Range(int) {
	return {0, hmtx_extended_left_side_bearings_byte_range(self).end}
}

hmtx_extended_min_table_bytes :: proc(self: ^Hmtx_Extended) -> []u8 {
	data, _ := font_data_slice(hmtx_extended_offset_data(self), hmtx_extended_min_byte_range(self))
	return data.bytes
}

HMTX_EXTENDED_TAG :: font_types.Tag{'H', 'M', 'T', 'X'}

// impl(TopLevelTable)
hmtx_extended_tag :: proc($T: typeid) -> font_types.Tag where T == Hmtx_Extended {
	return HMTX_EXTENDED_TAG
}

// impl(FontRead)
hmtx_extended_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u32,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Hmtx_Extended {
	table_data := table_data_read(Hmtx_Extended_Fixed_Header, data, HMTX_EXTENDED_MIN_SIZE) or_return
	return {data = table_data, number_of_h_metrics = args}, nil
}

hmtx_extended_read :: proc(data: Font_Data, number_of_h_metrics: u32) -> (value: Hmtx_Extended, err: Read_Error) {
	return hmtx_extended_read_with_args(Hmtx_Extended, data, number_of_h_metrics)
}

// The fields at the start of the table, which are read directly.
Hmtx_Extended_Fixed_Header :: struct {}

#assert(size_of(Hmtx_Extended_Fixed_Header) <= HMTX_EXTENDED_MIN_SIZE)
#assert(align_of(Hmtx_Extended_Fixed_Header) == 1)

// HMTX horizontal metrics (ISO/IEC 14496-22:2026, 5.1.11).
Hmtx_Extended :: struct {
	data:                font_types.Table_Data(Hmtx_Extended_Fixed_Header),
	number_of_h_metrics: u32,
}

HMTX_EXTENDED_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
hmtx_extended_offset_data :: #force_inline proc(self: ^Hmtx_Extended) -> Font_Data {
	return {self.data.data}
}

hmtx_extended_h_metrics :: proc(self: ^Hmtx_Extended) -> []Long_Metric {
	range := hmtx_extended_h_metrics_byte_range(self)
	return font_data_read_array(hmtx_extended_offset_data(self), Long_Metric, range) or_else nil
}

hmtx_extended_left_side_bearings :: proc(self: ^Hmtx_Extended) -> []font_types.Big_Endian(i16) {
	range := hmtx_extended_left_side_bearings_byte_range(self)
	return font_data_read_array(hmtx_extended_offset_data(self), font_types.Big_Endian(i16), range) or_else nil
}

hmtx_extended_h_metrics_byte_range :: proc(self: ^Hmtx_Extended) -> Range(int) {
	return {0, usize_saturating_mul(try_into_usize(self.number_of_h_metrics), size_of(Long_Metric))}
}

hmtx_extended_left_side_bearings_byte_range :: proc(self: ^Hmtx_Extended) -> Range(int) {
	start := hmtx_extended_h_metrics_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(hmtx_extended_offset_data(self).bytes), start) / size_of(i16) * size_of(i16),
	)
	return {start, end}
}

#assert(HMTX_EXTENDED_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

Long_Metric :: struct {
	// Advance width/height, in font design units.
	advance:      font_types.Big_Endian(u16),
	// Glyph leading (left/top) side bearing, in font design units.
	side_bearing: font_types.Big_Endian(i16),
}

#assert(size_of(Long_Metric) == size_of(u16) + size_of(i16))
#assert(align_of(Long_Metric) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Long_Metric))

// Advance width/height, in font design units.
long_metric_advance :: proc(self: Long_Metric) -> u16 {
	return font_types.big_endian_get(self.advance)
}

// Glyph leading (left/top) side bearing, in font design units.
long_metric_side_bearing :: proc(self: Long_Metric) -> i16 {
	return font_types.big_endian_get(self.side_bearing)
}
