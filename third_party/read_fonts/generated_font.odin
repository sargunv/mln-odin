package mln_third_party_read_fonts

// Every table of the `generated_*.odin` files has this shape. The table struct
// points into the font's data: its `<Table>_Fixed_Header`, big-endian fields at
// constant offsets, is read in place, and the fields after it are found by their
// `<table>_<field>_byte_range` procs, each of which starts where the field before
// it ends. `<table>_read_with_args` checks only that `<TABLE>_MIN_SIZE` bytes are
// there, so an accessor of a later field that the data is too short for returns
// an empty value. `<table>_min_byte_range` is the range of the fields that every
// version of the table has.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// impl(FontRead)
table_directory_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Table_Directory {
	table_data := table_data_read(Table_Directory_Fixed_Header, data, TABLE_DIRECTORY_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Table_Directory_Fixed_Header :: struct {
	sfnt_version:   font_types.Big_Endian(u32),
	num_tables:     font_types.Big_Endian(u16),
	search_range:   font_types.Big_Endian(u16),
	entry_selector: font_types.Big_Endian(u16),
	range_shift:    font_types.Big_Endian(u16),
}

#assert(size_of(Table_Directory_Fixed_Header) <= TABLE_DIRECTORY_MIN_SIZE)
#assert(align_of(Table_Directory_Fixed_Header) == 1)

// The OpenType [Table Directory](https://docs.microsoft.com/en-us/typography/opentype/spec/otff#table-directory)
Table_Directory :: struct {
	data: font_types.Table_Data(Table_Directory_Fixed_Header),
}

TABLE_DIRECTORY_MIN_SIZE :: size_of(u32) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
table_directory_offset_data :: #force_inline proc(self: ^Table_Directory) -> Font_Data {
	return {self.data.data}
}

// 0x00010000 or 0x4F54544F
table_directory_sfnt_version :: proc(self: ^Table_Directory) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).sfnt_version)
}

// Number of tables.
table_directory_num_tables :: proc(self: ^Table_Directory) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_tables)
}

table_directory_search_range :: proc(self: ^Table_Directory) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).search_range)
}

table_directory_entry_selector :: proc(self: ^Table_Directory) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_selector)
}

table_directory_range_shift :: proc(self: ^Table_Directory) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).range_shift)
}

// Table records array—one for each top-level table in the font
table_directory_table_records :: proc(self: ^Table_Directory) -> []Table_Record {
	range := table_directory_table_records_byte_range(self)
	return font_data_read_array(table_directory_offset_data(self), Table_Record, range) or_else nil
}

table_directory_sfnt_version_byte_range :: proc(self: ^Table_Directory) -> Range(int) {
	return {0, size_of(u32)}
}

table_directory_num_tables_byte_range :: proc(self: ^Table_Directory) -> Range(int) {
	start := table_directory_sfnt_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

table_directory_search_range_byte_range :: proc(self: ^Table_Directory) -> Range(int) {
	start := table_directory_num_tables_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

table_directory_entry_selector_byte_range :: proc(self: ^Table_Directory) -> Range(int) {
	start := table_directory_search_range_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

table_directory_range_shift_byte_range :: proc(self: ^Table_Directory) -> Range(int) {
	start := table_directory_entry_selector_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

table_directory_table_records_byte_range :: proc(self: ^Table_Directory) -> Range(int) {
	num_tables := table_directory_num_tables(self)
	start := table_directory_range_shift_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_tables), size_of(Table_Record)))
	return {start, end}
}

#assert(TABLE_DIRECTORY_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Record for a table in a font.
Table_Record :: struct {
	// Table identifier.
	tag:      font_types.Big_Endian(font_types.Tag),
	// Checksum for the table.
	checksum: font_types.Big_Endian(u32),
	// Offset from the beginning of the font data.
	offset:   font_types.Big_Endian(u32),
	// Length of the table.
	length:   font_types.Big_Endian(u32),
}

#assert(size_of(Table_Record) == size_of(font_types.Tag) + size_of(u32) + size_of(u32) + size_of(u32))
#assert(align_of(Table_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Table_Record))

// Table identifier.
table_record_tag :: proc(self: Table_Record) -> font_types.Tag {
	return font_types.big_endian_get(self.tag)
}

// Checksum for the table.
table_record_checksum :: proc(self: Table_Record) -> u32 {
	return font_types.big_endian_get(self.checksum)
}

// Offset from the beginning of the font data.
table_record_offset :: proc(self: Table_Record) -> u32 {
	return font_types.big_endian_get(self.offset)
}

// Length of the table.
table_record_length :: proc(self: Table_Record) -> u32 {
	return font_types.big_endian_get(self.length)
}

// impl(FontRead)
ttc_header_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	TTC_Header {
	table_data := table_data_read(TTC_Header_Fixed_Header, data, TTC_HEADER_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
TTC_Header_Fixed_Header :: struct {
	ttc_tag:   font_types.Big_Endian(font_types.Tag),
	version:   font_types.Big_Endian(font_types.Major_Minor),
	num_fonts: font_types.Big_Endian(u32),
}

#assert(size_of(TTC_Header_Fixed_Header) <= TTC_HEADER_MIN_SIZE)
#assert(align_of(TTC_Header_Fixed_Header) == 1)

// [TTC Header](https://learn.microsoft.com/en-us/typography/opentype/spec/otff#ttc-header)
TTC_Header :: struct {
	data: font_types.Table_Data(TTC_Header_Fixed_Header),
}

TTC_HEADER_MIN_SIZE :: size_of(font_types.Tag) + size_of(font_types.Major_Minor) + size_of(u32)

// The table's data, from whose start its offsets count.
ttc_header_offset_data :: #force_inline proc(self: ^TTC_Header) -> Font_Data {
	return {self.data.data}
}

// Font Collection ID string: \"ttcf\"
ttc_header_ttc_tag :: proc(self: ^TTC_Header) -> font_types.Tag {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ttc_tag)
}

// Major/minor version of the TTC Header
ttc_header_version :: proc(self: ^TTC_Header) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of fonts in TTC
ttc_header_num_fonts :: proc(self: ^TTC_Header) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_fonts)
}

// Array of offsets to the TableDirectory for each font from the beginning of the file
ttc_header_table_directory_offsets :: proc(self: ^TTC_Header) -> []font_types.Big_Endian(u32) {
	range := ttc_header_table_directory_offsets_byte_range(self)
	return font_data_read_array(ttc_header_offset_data(self), font_types.Big_Endian(u32), range) or_else nil
}

// Tag indicating that a DSIG table exists, 0x44534947 ('DSIG') (null if no signature)
ttc_header_dsig_tag :: proc(self: ^TTC_Header) -> (value: u32, ok: bool) {
	return font_data_read_optional(ttc_header_offset_data(self), u32, ttc_header_dsig_tag_byte_range(self))
}

// The length (in bytes) of the DSIG table (null if no signature)
ttc_header_dsig_length :: proc(self: ^TTC_Header) -> (value: u32, ok: bool) {
	return font_data_read_optional(ttc_header_offset_data(self), u32, ttc_header_dsig_length_byte_range(self))
}

// The offset (in bytes) of the DSIG table from the beginning of the TTC file (null if no signature)
ttc_header_dsig_offset :: proc(self: ^TTC_Header) -> (offset: u32, ok: bool) {
	return font_data_read_optional(ttc_header_offset_data(self), u32, ttc_header_dsig_offset_byte_range(self))
}

ttc_header_ttc_tag_byte_range :: proc(self: ^TTC_Header) -> Range(int) {
	return {0, size_of(font_types.Tag)}
}

ttc_header_version_byte_range :: proc(self: ^TTC_Header) -> Range(int) {
	start := ttc_header_ttc_tag_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Major_Minor))}
}

ttc_header_num_fonts_byte_range :: proc(self: ^TTC_Header) -> Range(int) {
	start := ttc_header_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

ttc_header_table_directory_offsets_byte_range :: proc(self: ^TTC_Header) -> Range(int) {
	num_fonts := ttc_header_num_fonts(self)
	start := ttc_header_num_fonts_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_fonts), size_of(u32)))
	return {start, end}
}

ttc_header_dsig_tag_byte_range :: proc(self: ^TTC_Header) -> Range(int) {
	start := ttc_header_table_directory_offsets_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u32)) if font_types.major_minor_compatible_tuple2(ttc_header_version(self), 2, 0) else start
	return {start, end}
}

ttc_header_dsig_length_byte_range :: proc(self: ^TTC_Header) -> Range(int) {
	start := ttc_header_dsig_tag_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u32)) if font_types.major_minor_compatible_tuple2(ttc_header_version(self), 2, 0) else start
	return {start, end}
}

ttc_header_dsig_offset_byte_range :: proc(self: ^TTC_Header) -> Range(int) {
	start := ttc_header_dsig_length_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u32)) if font_types.major_minor_compatible_tuple2(ttc_header_version(self), 2, 0) else start
	return {start, end}
}

#assert(TTC_HEADER_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
