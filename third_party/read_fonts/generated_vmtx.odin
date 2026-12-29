package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

vmtx_min_byte_range :: proc(self: ^Vmtx) -> Range(int) {
	return {0, vmtx_top_side_bearings_byte_range(self).end}
}

vmtx_min_table_bytes :: proc(self: ^Vmtx) -> []u8 {
	data, _ := font_data_slice(vmtx_offset_data(self), vmtx_min_byte_range(self))
	return data.bytes
}

// `vmtx`
VMTX_TAG :: font_types.Tag{'v', 'm', 't', 'x'}

// impl(TopLevelTable)
vmtx_tag :: proc($T: typeid) -> font_types.Tag where T == Vmtx {
	return VMTX_TAG
}

// impl(FontRead)
vmtx_read_with_args :: proc($T: typeid, data: Font_Data, args: u16) -> (value: T, err: Read_Error) where T == Vmtx {
	table_data := table_data_read(Vmtx_Fixed_Header, data, VMTX_MIN_SIZE) or_return
	return {data = table_data, number_of_long_ver_metrics = args}, nil
}

vmtx_read :: proc(data: Font_Data, number_of_long_ver_metrics: u16) -> (value: Vmtx, err: Read_Error) {
	return vmtx_read_with_args(Vmtx, data, number_of_long_ver_metrics)
}

// The fields at the start of the table, which are read directly.
Vmtx_Fixed_Header :: struct {}

#assert(size_of(Vmtx_Fixed_Header) <= VMTX_MIN_SIZE)
#assert(align_of(Vmtx_Fixed_Header) == 1)

// The [vmtx (Vertical Metrics)](https://docs.microsoft.com/en-us/typography/opentype/spec/vmtx) table
Vmtx :: struct {
	data:                       font_types.Table_Data(Vmtx_Fixed_Header),
	number_of_long_ver_metrics: u16,
}

VMTX_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
vmtx_offset_data :: #force_inline proc(self: ^Vmtx) -> Font_Data {
	return {self.data.data}
}

// Paired advance height and top side bearing values for each
// glyph. Records are indexed by glyph ID.
vmtx_v_metrics :: proc(self: ^Vmtx) -> []Long_Metric {
	range := vmtx_v_metrics_byte_range(self)
	return font_data_read_array(vmtx_offset_data(self), Long_Metric, range) or_else nil
}

// Top side bearings for glyph IDs greater than or equal to numberOfLongMetrics.
vmtx_top_side_bearings :: proc(self: ^Vmtx) -> []font_types.Big_Endian(i16) {
	range := vmtx_top_side_bearings_byte_range(self)
	return font_data_read_array(vmtx_offset_data(self), font_types.Big_Endian(i16), range) or_else nil
}

vmtx_v_metrics_byte_range :: proc(self: ^Vmtx) -> Range(int) {
	return {0, usize_saturating_mul(try_into_usize(self.number_of_long_ver_metrics), size_of(Long_Metric))}
}

vmtx_top_side_bearings_byte_range :: proc(self: ^Vmtx) -> Range(int) {
	start := vmtx_v_metrics_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(vmtx_offset_data(self).bytes), start) / size_of(i16) * size_of(i16),
	)
	return {start, end}
}

#assert(VMTX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

vmtx_extended_min_byte_range :: proc(self: ^Vmtx_Extended) -> Range(int) {
	return {0, vmtx_extended_top_side_bearings_byte_range(self).end}
}

vmtx_extended_min_table_bytes :: proc(self: ^Vmtx_Extended) -> []u8 {
	data, _ := font_data_slice(vmtx_extended_offset_data(self), vmtx_extended_min_byte_range(self))
	return data.bytes
}

// `VMTX`
VMTX_EXTENDED_TAG :: font_types.Tag{'V', 'M', 'T', 'X'}

// impl(TopLevelTable)
vmtx_extended_tag :: proc($T: typeid) -> font_types.Tag where T == Vmtx_Extended {
	return VMTX_EXTENDED_TAG
}

// impl(FontRead)
vmtx_extended_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u32,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Vmtx_Extended {
	table_data := table_data_read(Vmtx_Extended_Fixed_Header, data, VMTX_EXTENDED_MIN_SIZE) or_return
	return {data = table_data, number_of_long_ver_metrics = args}, nil
}

vmtx_extended_read :: proc(
	data: Font_Data,
	number_of_long_ver_metrics: u32,
) -> (
	value: Vmtx_Extended,
	err: Read_Error,
) {
	return vmtx_extended_read_with_args(Vmtx_Extended, data, number_of_long_ver_metrics)
}

// The fields at the start of the table, which are read directly.
Vmtx_Extended_Fixed_Header :: struct {}

#assert(size_of(Vmtx_Extended_Fixed_Header) <= VMTX_EXTENDED_MIN_SIZE)
#assert(align_of(Vmtx_Extended_Fixed_Header) == 1)

// VMTX vertical metrics (ISO/IEC 14496-22:2026, 5.6.14).
Vmtx_Extended :: struct {
	data:                       font_types.Table_Data(Vmtx_Extended_Fixed_Header),
	number_of_long_ver_metrics: u32,
}

VMTX_EXTENDED_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
vmtx_extended_offset_data :: #force_inline proc(self: ^Vmtx_Extended) -> Font_Data {
	return {self.data.data}
}

vmtx_extended_v_metrics :: proc(self: ^Vmtx_Extended) -> []Long_Metric {
	range := vmtx_extended_v_metrics_byte_range(self)
	return font_data_read_array(vmtx_extended_offset_data(self), Long_Metric, range) or_else nil
}

vmtx_extended_top_side_bearings :: proc(self: ^Vmtx_Extended) -> []font_types.Big_Endian(i16) {
	range := vmtx_extended_top_side_bearings_byte_range(self)
	return font_data_read_array(vmtx_extended_offset_data(self), font_types.Big_Endian(i16), range) or_else nil
}

vmtx_extended_v_metrics_byte_range :: proc(self: ^Vmtx_Extended) -> Range(int) {
	return {0, usize_saturating_mul(try_into_usize(self.number_of_long_ver_metrics), size_of(Long_Metric))}
}

vmtx_extended_top_side_bearings_byte_range :: proc(self: ^Vmtx_Extended) -> Range(int) {
	start := vmtx_extended_v_metrics_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(vmtx_extended_offset_data(self).bytes), start) / size_of(i16) * size_of(i16),
	)
	return {start, end}
}

#assert(VMTX_EXTENDED_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
