package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

hdmx_min_byte_range :: proc(self: ^Hdmx) -> Range(int) {
	return {0, hdmx_records_byte_range(self).end}
}

hdmx_min_table_bytes :: proc(self: ^Hdmx) -> []u8 {
	data, _ := font_data_slice(hdmx_offset_data(self), hdmx_min_byte_range(self))
	return data.bytes
}

HDMX_TAG :: font_types.Tag{'h', 'd', 'm', 'x'}

// impl(TopLevelTable)
hdmx_tag :: proc($T: typeid) -> font_types.Tag where T == Hdmx {
	return HDMX_TAG
}

// impl(FontRead)
hdmx_read_with_args :: proc($T: typeid, data: Font_Data, args: u32) -> (value: T, err: Read_Error) where T == Hdmx {
	table_data := table_data_read(Hdmx_Fixed_Header, data, HDMX_MIN_SIZE) or_return
	return {data = table_data, num_glyphs = args}, nil
}

hdmx_read :: proc(data: Font_Data, num_glyphs: u32) -> (value: Hdmx, err: Read_Error) {
	return hdmx_read_with_args(Hdmx, data, num_glyphs)
}

// The fields at the start of the table, which are read directly.
Hdmx_Fixed_Header :: struct {
	version:            font_types.Big_Endian(u16),
	num_records:        font_types.Big_Endian(u16),
	size_device_record: font_types.Big_Endian(u32),
}

#assert(size_of(Hdmx_Fixed_Header) <= HDMX_MIN_SIZE)
#assert(align_of(Hdmx_Fixed_Header) == 1)

// The [Horizontal Device Metrics](https://learn.microsoft.com/en-us/typography/opentype/spec/hdmx) table.
Hdmx :: struct {
	data:       font_types.Table_Data(Hdmx_Fixed_Header),
	num_glyphs: u32,
}

HDMX_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
hdmx_offset_data :: #force_inline proc(self: ^Hdmx) -> Font_Data {
	return {self.data.data}
}

// Table version number (set to 0).
hdmx_version :: proc(self: ^Hdmx) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of device records.
hdmx_num_records :: proc(self: ^Hdmx) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_records)
}

// Size of device record, 32-bit aligned.
hdmx_size_device_record :: proc(self: ^Hdmx) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).size_device_record)
}

// Array of device records.
hdmx_records :: proc(self: ^Hdmx) -> Computed_Array(Device_Record, Device_Record_Args) {
	range := hdmx_records_byte_range(self)
	data := hdmx_offset_data(self)
	args := Device_Record_Args{self.num_glyphs, hdmx_size_device_record(self)}
	return computed_array_make(Device_Record, data, range, args) or_else {}
}

hdmx_version_byte_range :: proc(self: ^Hdmx) -> Range(int) {
	return {0, size_of(u16)}
}

hdmx_num_records_byte_range :: proc(self: ^Hdmx) -> Range(int) {
	start := hdmx_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

hdmx_size_device_record_byte_range :: proc(self: ^Hdmx) -> Range(int) {
	start := hdmx_num_records_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

hdmx_records_byte_range :: proc(self: ^Hdmx) -> Range(int) {
	num_records := hdmx_num_records(self)
	start := hdmx_size_device_record_byte_range(self).end
	item_size :=
		compute_size(Device_Record, Device_Record_Args{self.num_glyphs, hdmx_size_device_record(self)}) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_records), item_size))
	return {start, end}
}

#assert(HDMX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
