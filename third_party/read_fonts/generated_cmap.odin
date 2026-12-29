package mln_third_party_read_fonts

// The `platform_id` of an `Encoding_Record` is held as its `u16`: font_types'
// `scalar_from_raw` group cannot reach this package's types, so the accessor
// converts with `platform_id_from_raw`.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

cmap_min_byte_range :: proc(self: ^Cmap) -> Range(int) {
	return {0, cmap_encoding_records_byte_range(self).end}
}

CMAP_TAG :: font_types.Tag{'c', 'm', 'a', 'p'}

// impl(TopLevelTable)
cmap_tag :: proc($T: typeid) -> font_types.Tag where T == Cmap {
	return CMAP_TAG
}

// impl(FontRead)
cmap_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Cmap {
	table_data := table_data_read(Cmap_Fixed_Header, data, CMAP_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap_Fixed_Header :: struct {
	version:    font_types.Big_Endian(u16),
	num_tables: font_types.Big_Endian(u16),
}

#assert(size_of(Cmap_Fixed_Header) <= CMAP_MIN_SIZE)
#assert(align_of(Cmap_Fixed_Header) == 1)

// [cmap](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#overview)
Cmap :: struct {
	data: font_types.Table_Data(Cmap_Fixed_Header),
}

CMAP_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
cmap_offset_data :: #force_inline proc(self: ^Cmap) -> Font_Data {
	return {self.data.data}
}

// Table version number (0).
cmap_version :: proc(self: ^Cmap) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of encoding tables that follow.
cmap_num_tables :: proc(self: ^Cmap) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_tables)
}

cmap_encoding_records :: proc(self: ^Cmap) -> []Encoding_Record {
	range := cmap_encoding_records_byte_range(self)
	return font_data_read_array(cmap_offset_data(self), Encoding_Record, range) or_else nil
}

cmap_version_byte_range :: proc(self: ^Cmap) -> Range(int) {
	return {0, size_of(u16)}
}

cmap_num_tables_byte_range :: proc(self: ^Cmap) -> Range(int) {
	start := cmap_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap_encoding_records_byte_range :: proc(self: ^Cmap) -> Range(int) {
	num_tables := cmap_num_tables(self)
	start := cmap_num_tables_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_tables), size_of(Encoding_Record)))
	return {start, end}
}

#assert(CMAP_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
cmap_default :: proc() -> Cmap {
	table_data, _ := font_types.table_data_make(Cmap_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

DMAP_TAG :: font_types.Tag{'D', 'M', 'A', 'P'}

// impl(TopLevelTable)
dmap_tag :: proc($T: typeid) -> font_types.Tag where T == Dmap {
	return DMAP_TAG
}

// impl(FontRead)
dmap_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Dmap {
	table_data := table_data_read(Dmap_Fixed_Header, data, DMAP_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Dmap_Fixed_Header :: struct {
	version:    font_types.Big_Endian(u16),
	num_tables: font_types.Big_Endian(u16),
}

#assert(size_of(Dmap_Fixed_Header) <= DMAP_MIN_SIZE)
#assert(align_of(Dmap_Fixed_Header) == 1)

// Delta map table (ISO/IEC 14496-22:2026, 5.6.15).
Dmap :: struct {
	data: font_types.Table_Data(Dmap_Fixed_Header),
}

DMAP_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
dmap_offset_data :: #force_inline proc(self: ^Dmap) -> Font_Data {
	return {self.data.data}
}

// Table version number (0).
dmap_version :: proc(self: ^Dmap) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of encoding tables that follow.
dmap_num_tables :: proc(self: ^Dmap) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_tables)
}

#assert(DMAP_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// [Encoding Record](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#encoding-records-and-encodings)
//
// `platform_id` is a `Platform_Id`, held as its `u16`.
Encoding_Record :: struct {
	// Platform ID.
	platform_id:     font_types.Big_Endian(u16),
	// Platform-specific encoding ID.
	encoding_id:     font_types.Big_Endian(u16),
	// Byte offset from beginning of the `Cmap` or `Dmap` table to the
	// subtable for this encoding.
	subtable_offset: font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Encoding_Record) == size_of(u16) + size_of(u16) + size_of(font_types.Offset32))
#assert(align_of(Encoding_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Encoding_Record))

// Platform ID.
encoding_record_platform_id :: proc(self: Encoding_Record) -> Platform_Id {
	return platform_id_from_raw(self.platform_id.raw)
}

// Platform-specific encoding ID.
encoding_record_encoding_id :: proc(self: Encoding_Record) -> u16 {
	return font_types.big_endian_get(self.encoding_id)
}

// Byte offset from beginning of the `Cmap` or `Dmap` table to the
// subtable for this encoding.
encoding_record_subtable_offset :: proc(self: Encoding_Record) -> font_types.Offset32 {
	return font_types.big_endian_get(self.subtable_offset)
}

// Byte offset from beginning of the `Cmap` or `Dmap` table to the
// subtable for this encoding.
//
// `data` is the parent table's `offset_data`.
encoding_record_subtable :: proc(self: Encoding_Record, data: Font_Data) -> (value: Cmap_Subtable, err: Read_Error) {
	return offset_resolve(encoding_record_subtable_offset(self), Cmap_Subtable, data)
}

// <https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#platform-ids>
Platform_Id :: enum u16 {
	Unicode = 0,
	Macintosh = 1,
	ISO = 2,
	Windows = 3,
	Custom = 4,
	// A value that the format doesn't define.
	Unknown,
}

// `.Unknown` for a value that the format doesn't define.
platform_id_make :: proc(raw: u16) -> Platform_Id {
	switch raw {
	case 0:
		return .Unicode
	case 1:
		return .Macintosh
	case 2:
		return .ISO
	case 3:
		return .Windows
	case 4:
		return .Custom
	case:
		return .Unknown
	}
}

platform_id_from_raw :: proc(raw: [2]u8) -> Platform_Id {
	t := font_types.u16_from_raw(u16, raw)
	return platform_id_make(t)
}

// The different cmap subtable formats.
Cmap_Subtable :: union #no_nil {
	Cmap0,
	Cmap2,
	Cmap4,
	Cmap6,
	Cmap8,
	Cmap10,
	Cmap12,
	Cmap13,
	Cmap14,
	Cmap15,
}

// The data of the table that `self` holds, from whose start its offsets count.
cmap_subtable_offset_data :: proc(self: ^Cmap_Subtable) -> Font_Data {
	switch &item in self {
	case Cmap0:
		return cmap0_offset_data(&item)
	case Cmap2:
		return cmap2_offset_data(&item)
	case Cmap4:
		return cmap4_offset_data(&item)
	case Cmap6:
		return cmap6_offset_data(&item)
	case Cmap8:
		return cmap8_offset_data(&item)
	case Cmap10:
		return cmap10_offset_data(&item)
	case Cmap12:
		return cmap12_offset_data(&item)
	case Cmap13:
		return cmap13_offset_data(&item)
	case Cmap14:
		return cmap14_offset_data(&item)
	case Cmap15:
		return cmap15_offset_data(&item)
	}
	return {}
}

// Format number is set to 0.
cmap_subtable_format :: proc(self: ^Cmap_Subtable) -> u16 {
	switch &item in self {
	case Cmap0:
		return cmap0_format(&item)
	case Cmap2:
		return cmap2_format(&item)
	case Cmap4:
		return cmap4_format(&item)
	case Cmap6:
		return cmap6_format(&item)
	case Cmap8:
		return cmap8_format(&item)
	case Cmap10:
		return cmap10_format(&item)
	case Cmap12:
		return cmap12_format(&item)
	case Cmap13:
		return cmap13_format(&item)
	case Cmap14:
		return cmap14_format(&item)
	case Cmap15:
		return cmap15_format(&item)
	}
	return 0
}

// impl(FontRead)
cmap_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap_Subtable {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case CMAP0_FORMAT:
		subtable := font_read_read(Cmap0, data) or_return
		return subtable, nil
	case CMAP2_FORMAT:
		subtable := font_read_read(Cmap2, data) or_return
		return subtable, nil
	case CMAP4_FORMAT:
		subtable := font_read_read(Cmap4, data) or_return
		return subtable, nil
	case CMAP6_FORMAT:
		subtable := font_read_read(Cmap6, data) or_return
		return subtable, nil
	case CMAP8_FORMAT:
		subtable := font_read_read(Cmap8, data) or_return
		return subtable, nil
	case CMAP10_FORMAT:
		subtable := font_read_read(Cmap10, data) or_return
		return subtable, nil
	case CMAP12_FORMAT:
		subtable := font_read_read(Cmap12, data) or_return
		return subtable, nil
	case CMAP13_FORMAT:
		subtable := font_read_read(Cmap13, data) or_return
		return subtable, nil
	case CMAP14_FORMAT:
		subtable := font_read_read(Cmap14, data) or_return
		return subtable, nil
	case CMAP15_FORMAT:
		subtable := font_read_read(Cmap15, data) or_return
		return subtable, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

cmap_subtable_min_byte_range :: proc(self: ^Cmap_Subtable) -> Range(int) {
	switch &item in self {
	case Cmap0:
		return cmap0_min_byte_range(&item)
	case Cmap2:
		return cmap2_min_byte_range(&item)
	case Cmap4:
		return cmap4_min_byte_range(&item)
	case Cmap6:
		return cmap6_min_byte_range(&item)
	case Cmap8:
		return cmap8_min_byte_range(&item)
	case Cmap10:
		return cmap10_min_byte_range(&item)
	case Cmap12:
		return cmap12_min_byte_range(&item)
	case Cmap13:
		return cmap13_min_byte_range(&item)
	case Cmap14:
		return cmap14_min_byte_range(&item)
	case Cmap15:
		return cmap15_min_byte_range(&item)
	}
	return {}
}

cmap_subtable_min_table_bytes :: proc(self: ^Cmap_Subtable) -> []u8 {
	switch &item in self {
	case Cmap0:
		return cmap0_min_table_bytes(&item)
	case Cmap2:
		return cmap2_min_table_bytes(&item)
	case Cmap4:
		return cmap4_min_table_bytes(&item)
	case Cmap6:
		return cmap6_min_table_bytes(&item)
	case Cmap8:
		return cmap8_min_table_bytes(&item)
	case Cmap10:
		return cmap10_min_table_bytes(&item)
	case Cmap12:
		return cmap12_min_table_bytes(&item)
	case Cmap13:
		return cmap13_min_table_bytes(&item)
	case Cmap14:
		return cmap14_min_table_bytes(&item)
	case Cmap15:
		return cmap15_min_table_bytes(&item)
	}
	return nil
}

cmap0_min_byte_range :: proc(self: ^Cmap0) -> Range(int) {
	return {0, cmap0_glyph_id_array_byte_range(self).end}
}

cmap0_min_table_bytes :: proc(self: ^Cmap0) -> []u8 {
	data, _ := font_data_slice(cmap0_offset_data(self), cmap0_min_byte_range(self))
	return data.bytes
}

CMAP0_FORMAT :: u16(0)

// impl(FontRead)
cmap0_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap0 {
	table_data := table_data_read(Cmap0_Fixed_Header, data, CMAP0_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap0_Fixed_Header :: struct {
	format:   font_types.Big_Endian(u16),
	length:   font_types.Big_Endian(u16),
	language: font_types.Big_Endian(u16),
}

#assert(size_of(Cmap0_Fixed_Header) <= CMAP0_MIN_SIZE)
#assert(align_of(Cmap0_Fixed_Header) == 1)

// [cmap Format 0](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-0-byte-encoding-table): Byte encoding table
Cmap0 :: struct {
	data: font_types.Table_Data(Cmap0_Fixed_Header),
}

CMAP0_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u8) * 256

// The table's data, from whose start its offsets count.
cmap0_offset_data :: #force_inline proc(self: ^Cmap0) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 0.
cmap0_format :: proc(self: ^Cmap0) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// For requirements on use of the language field, see “Use of
// the language field in 'cmap' subtables” in this document.
cmap0_language :: proc(self: ^Cmap0) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).language)
}

// An array that maps character codes to glyph index values.
cmap0_glyph_id_array :: proc(self: ^Cmap0) -> []u8 {
	range := cmap0_glyph_id_array_byte_range(self)
	return font_data_read_array(cmap0_offset_data(self), u8, range) or_else nil
}

cmap0_format_byte_range :: proc(self: ^Cmap0) -> Range(int) {
	return {0, size_of(u16)}
}

cmap0_length_byte_range :: proc(self: ^Cmap0) -> Range(int) {
	start := cmap0_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap0_language_byte_range :: proc(self: ^Cmap0) -> Range(int) {
	start := cmap0_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap0_glyph_id_array_byte_range :: proc(self: ^Cmap0) -> Range(int) {
	start := cmap0_language_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(256, size_of(u8)))
	return {start, end}
}

#assert(CMAP0_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

cmap2_min_byte_range :: proc(self: ^Cmap2) -> Range(int) {
	return {0, cmap2_sub_header_keys_byte_range(self).end}
}

cmap2_min_table_bytes :: proc(self: ^Cmap2) -> []u8 {
	data, _ := font_data_slice(cmap2_offset_data(self), cmap2_min_byte_range(self))
	return data.bytes
}

CMAP2_FORMAT :: u16(2)

// impl(FontRead)
cmap2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap2 {
	table_data := table_data_read(Cmap2_Fixed_Header, data, CMAP2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap2_Fixed_Header :: struct {
	format:   font_types.Big_Endian(u16),
	length:   font_types.Big_Endian(u16),
	language: font_types.Big_Endian(u16),
}

#assert(size_of(Cmap2_Fixed_Header) <= CMAP2_MIN_SIZE)
#assert(align_of(Cmap2_Fixed_Header) == 1)

// [cmap Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-2-high-byte-mapping-through-table): High-byte mapping through table
Cmap2 :: struct {
	data: font_types.Table_Data(Cmap2_Fixed_Header),
}

CMAP2_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) * 256

// The table's data, from whose start its offsets count.
cmap2_offset_data :: #force_inline proc(self: ^Cmap2) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 2.
cmap2_format :: proc(self: ^Cmap2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// For requirements on use of the language field, see “Use of
// the language field in 'cmap' subtables” in this document.
cmap2_language :: proc(self: ^Cmap2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).language)
}

cmap2_format_byte_range :: proc(self: ^Cmap2) -> Range(int) {
	return {0, size_of(u16)}
}

cmap2_length_byte_range :: proc(self: ^Cmap2) -> Range(int) {
	start := cmap2_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap2_language_byte_range :: proc(self: ^Cmap2) -> Range(int) {
	start := cmap2_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap2_sub_header_keys_byte_range :: proc(self: ^Cmap2) -> Range(int) {
	start := cmap2_language_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(256, size_of(u16)))
	return {start, end}
}

cmap4_min_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	return {0, cmap4_glyph_id_array_byte_range(self).end}
}

cmap4_min_table_bytes :: proc(self: ^Cmap4) -> []u8 {
	data, _ := font_data_slice(cmap4_offset_data(self), cmap4_min_byte_range(self))
	return data.bytes
}

CMAP4_FORMAT :: u16(4)

// impl(FontRead)
cmap4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap4 {
	table_data := table_data_read(Cmap4_Fixed_Header, data, CMAP4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap4_Fixed_Header :: struct {
	format:         font_types.Big_Endian(u16),
	length:         font_types.Big_Endian(u16),
	language:       font_types.Big_Endian(u16),
	seg_count_x2:   font_types.Big_Endian(u16),
	search_range:   font_types.Big_Endian(u16),
	entry_selector: font_types.Big_Endian(u16),
	range_shift:    font_types.Big_Endian(u16),
}

#assert(size_of(Cmap4_Fixed_Header) <= CMAP4_MIN_SIZE)
#assert(align_of(Cmap4_Fixed_Header) == 1)

// [cmap Format 4](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-4-segment-mapping-to-delta-values): Segment mapping to delta values
Cmap4 :: struct {
	data: font_types.Table_Data(Cmap4_Fixed_Header),
}

CMAP4_MIN_SIZE ::
	size_of(u16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16)

// The table's data, from whose start its offsets count.
cmap4_offset_data :: #force_inline proc(self: ^Cmap4) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 4.
cmap4_format :: proc(self: ^Cmap4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// For requirements on use of the language field, see “Use of
// the language field in 'cmap' subtables” in this document.
cmap4_language :: proc(self: ^Cmap4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).language)
}

// 2 × segCount.
cmap4_seg_count_x2 :: proc(self: ^Cmap4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seg_count_x2)
}

// End characterCode for each segment, last=0xFFFF.
cmap4_end_code :: proc(self: ^Cmap4) -> []font_types.Big_Endian(u16) {
	range := cmap4_end_code_byte_range(self)
	return font_data_read_array(cmap4_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

// Start character code for each segment.
cmap4_start_code :: proc(self: ^Cmap4) -> []font_types.Big_Endian(u16) {
	range := cmap4_start_code_byte_range(self)
	return font_data_read_array(cmap4_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

// Delta for all character codes in segment.
cmap4_id_delta :: proc(self: ^Cmap4) -> []font_types.Big_Endian(i16) {
	range := cmap4_id_delta_byte_range(self)
	return font_data_read_array(cmap4_offset_data(self), font_types.Big_Endian(i16), range) or_else nil
}

// Offsets into glyphIdArray or 0
cmap4_id_range_offsets :: proc(self: ^Cmap4) -> []font_types.Big_Endian(u16) {
	range := cmap4_id_range_offsets_byte_range(self)
	return font_data_read_array(cmap4_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

// Glyph index array (arbitrary length)
cmap4_glyph_id_array :: proc(self: ^Cmap4) -> []font_types.Big_Endian(u16) {
	range := cmap4_glyph_id_array_byte_range(self)
	return font_data_read_array(cmap4_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

cmap4_format_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	return {0, size_of(u16)}
}

cmap4_length_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	start := cmap4_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap4_language_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	start := cmap4_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap4_seg_count_x2_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	start := cmap4_language_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap4_search_range_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	start := cmap4_seg_count_x2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap4_entry_selector_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	start := cmap4_search_range_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap4_range_shift_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	start := cmap4_entry_selector_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap4_end_code_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	seg_count_x2 := cmap4_seg_count_x2(self)
	start := cmap4_range_shift_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_half(seg_count_x2), size_of(u16)))
	return {start, end}
}

cmap4_reserved_pad_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	start := cmap4_end_code_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap4_start_code_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	seg_count_x2 := cmap4_seg_count_x2(self)
	start := cmap4_reserved_pad_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_half(seg_count_x2), size_of(u16)))
	return {start, end}
}

cmap4_id_delta_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	seg_count_x2 := cmap4_seg_count_x2(self)
	start := cmap4_start_code_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_half(seg_count_x2), size_of(i16)))
	return {start, end}
}

cmap4_id_range_offsets_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	seg_count_x2 := cmap4_seg_count_x2(self)
	start := cmap4_id_delta_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_half(seg_count_x2), size_of(u16)))
	return {start, end}
}

cmap4_glyph_id_array_byte_range :: proc(self: ^Cmap4) -> Range(int) {
	start := cmap4_id_range_offsets_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(cmap4_offset_data(self).bytes), start) / size_of(u16) * size_of(u16),
	)
	return {start, end}
}

cmap6_min_byte_range :: proc(self: ^Cmap6) -> Range(int) {
	return {0, cmap6_glyph_id_array_byte_range(self).end}
}

cmap6_min_table_bytes :: proc(self: ^Cmap6) -> []u8 {
	data, _ := font_data_slice(cmap6_offset_data(self), cmap6_min_byte_range(self))
	return data.bytes
}

CMAP6_FORMAT :: u16(6)

// impl(FontRead)
cmap6_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap6 {
	table_data := table_data_read(Cmap6_Fixed_Header, data, CMAP6_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap6_Fixed_Header :: struct {
	format:      font_types.Big_Endian(u16),
	length:      font_types.Big_Endian(u16),
	language:    font_types.Big_Endian(u16),
	first_code:  font_types.Big_Endian(u16),
	entry_count: font_types.Big_Endian(u16),
}

#assert(size_of(Cmap6_Fixed_Header) <= CMAP6_MIN_SIZE)
#assert(align_of(Cmap6_Fixed_Header) == 1)

// [cmap Format 6](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-6-trimmed-table-mapping): Trimmed table mapping
Cmap6 :: struct {
	data: font_types.Table_Data(Cmap6_Fixed_Header),
}

CMAP6_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
cmap6_offset_data :: #force_inline proc(self: ^Cmap6) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 6.
cmap6_format :: proc(self: ^Cmap6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// For requirements on use of the language field, see “Use of
// the language field in 'cmap' subtables” in this document.
cmap6_language :: proc(self: ^Cmap6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).language)
}

// First character code of subrange.
cmap6_first_code :: proc(self: ^Cmap6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).first_code)
}

// Number of character codes in subrange.
cmap6_entry_count :: proc(self: ^Cmap6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_count)
}

// Array of glyph index values for character codes in the range.
cmap6_glyph_id_array :: proc(self: ^Cmap6) -> []font_types.Big_Endian(u16) {
	range := cmap6_glyph_id_array_byte_range(self)
	return font_data_read_array(cmap6_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

cmap6_format_byte_range :: proc(self: ^Cmap6) -> Range(int) {
	return {0, size_of(u16)}
}

cmap6_length_byte_range :: proc(self: ^Cmap6) -> Range(int) {
	start := cmap6_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap6_language_byte_range :: proc(self: ^Cmap6) -> Range(int) {
	start := cmap6_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap6_first_code_byte_range :: proc(self: ^Cmap6) -> Range(int) {
	start := cmap6_language_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap6_entry_count_byte_range :: proc(self: ^Cmap6) -> Range(int) {
	start := cmap6_first_code_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap6_glyph_id_array_byte_range :: proc(self: ^Cmap6) -> Range(int) {
	entry_count := cmap6_entry_count(self)
	start := cmap6_entry_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(entry_count), size_of(u16)))
	return {start, end}
}

cmap8_min_byte_range :: proc(self: ^Cmap8) -> Range(int) {
	return {0, cmap8_groups_byte_range(self).end}
}

cmap8_min_table_bytes :: proc(self: ^Cmap8) -> []u8 {
	data, _ := font_data_slice(cmap8_offset_data(self), cmap8_min_byte_range(self))
	return data.bytes
}

CMAP8_FORMAT :: u16(8)

// impl(FontRead)
cmap8_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap8 {
	table_data := table_data_read(Cmap8_Fixed_Header, data, CMAP8_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap8_Fixed_Header :: struct {
	format:   font_types.Big_Endian(u16),
	reserved: font_types.Big_Endian(u16),
	length:   font_types.Big_Endian(u32),
	language: font_types.Big_Endian(u32),
}

#assert(size_of(Cmap8_Fixed_Header) <= CMAP8_MIN_SIZE)
#assert(align_of(Cmap8_Fixed_Header) == 1)

// [cmap Format 8](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-8-mixed-16-bit-and-32-bit-coverage): mixed 16-bit and 32-bit coverage
Cmap8 :: struct {
	data: font_types.Table_Data(Cmap8_Fixed_Header),
}

CMAP8_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32) + size_of(u8) * 8192 + size_of(u32)

// The table's data, from whose start its offsets count.
cmap8_offset_data :: #force_inline proc(self: ^Cmap8) -> Font_Data {
	return {self.data.data}
}

// Subtable format; set to 8.
cmap8_format :: proc(self: ^Cmap8) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Number of groupings which follow
cmap8_num_groups :: proc(self: ^Cmap8) -> u32 {
	range := cmap8_num_groups_byte_range(self)
	return font_data_read_at(cmap8_offset_data(self), u32, range.start) or_else 0
}

cmap8_format_byte_range :: proc(self: ^Cmap8) -> Range(int) {
	return {0, size_of(u16)}
}

cmap8_reserved_byte_range :: proc(self: ^Cmap8) -> Range(int) {
	start := cmap8_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap8_length_byte_range :: proc(self: ^Cmap8) -> Range(int) {
	start := cmap8_reserved_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap8_language_byte_range :: proc(self: ^Cmap8) -> Range(int) {
	start := cmap8_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap8_is32_byte_range :: proc(self: ^Cmap8) -> Range(int) {
	start := cmap8_language_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(8192, size_of(u8)))
	return {start, end}
}

cmap8_num_groups_byte_range :: proc(self: ^Cmap8) -> Range(int) {
	start := cmap8_is32_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap8_groups_byte_range :: proc(self: ^Cmap8) -> Range(int) {
	num_groups := cmap8_num_groups(self)
	start := cmap8_num_groups_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_groups), size_of(Sequential_Map_Group)))
	return {start, end}
}

// Used in `Cmap8` and `Cmap12`
Sequential_Map_Group :: struct {
	// First character code in this group; note that if this group is
	// for one or more 16-bit character codes (which is determined
	// from the is32 array), this 32-bit value will have the high
	// 16-bits set to zero
	start_char_code: font_types.Big_Endian(u32),
	// Last character code in this group; same condition as listed
	// above for the startCharCode
	end_char_code:   font_types.Big_Endian(u32),
	// Glyph index corresponding to the starting character code
	start_glyph_id:  font_types.Big_Endian(u32),
}

#assert(size_of(Sequential_Map_Group) == size_of(u32) + size_of(u32) + size_of(u32))
#assert(align_of(Sequential_Map_Group) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Sequential_Map_Group))

// First character code in this group; note that if this group is
// for one or more 16-bit character codes (which is determined
// from the is32 array), this 32-bit value will have the high
// 16-bits set to zero
sequential_map_group_start_char_code :: proc(self: Sequential_Map_Group) -> u32 {
	return font_types.big_endian_get(self.start_char_code)
}

// Last character code in this group; same condition as listed
// above for the startCharCode
sequential_map_group_end_char_code :: proc(self: Sequential_Map_Group) -> u32 {
	return font_types.big_endian_get(self.end_char_code)
}

// Glyph index corresponding to the starting character code
sequential_map_group_start_glyph_id :: proc(self: Sequential_Map_Group) -> u32 {
	return font_types.big_endian_get(self.start_glyph_id)
}

cmap10_min_byte_range :: proc(self: ^Cmap10) -> Range(int) {
	return {0, cmap10_glyph_id_array_byte_range(self).end}
}

cmap10_min_table_bytes :: proc(self: ^Cmap10) -> []u8 {
	data, _ := font_data_slice(cmap10_offset_data(self), cmap10_min_byte_range(self))
	return data.bytes
}

CMAP10_FORMAT :: u16(10)

// impl(FontRead)
cmap10_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap10 {
	table_data := table_data_read(Cmap10_Fixed_Header, data, CMAP10_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap10_Fixed_Header :: struct {
	format:          font_types.Big_Endian(u16),
	reserved:        font_types.Big_Endian(u16),
	length:          font_types.Big_Endian(u32),
	language:        font_types.Big_Endian(u32),
	start_char_code: font_types.Big_Endian(u32),
	num_chars:       font_types.Big_Endian(u32),
}

#assert(size_of(Cmap10_Fixed_Header) <= CMAP10_MIN_SIZE)
#assert(align_of(Cmap10_Fixed_Header) == 1)

// [cmap Format 10](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-10-trimmed-array): Tr
Cmap10 :: struct {
	data: font_types.Table_Data(Cmap10_Fixed_Header),
}

CMAP10_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
cmap10_offset_data :: #force_inline proc(self: ^Cmap10) -> Font_Data {
	return {self.data.data}
}

// Subtable format; set to 10.
cmap10_format :: proc(self: ^Cmap10) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// For requirements on use of the language field, see “Use of
// the language field in 'cmap' subtables” in this document.
cmap10_language :: proc(self: ^Cmap10) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).language)
}

// First character code covered
cmap10_start_char_code :: proc(self: ^Cmap10) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).start_char_code)
}

// Number of character codes covered
cmap10_num_chars :: proc(self: ^Cmap10) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_chars)
}

// Array of glyph indices for the character codes covered
cmap10_glyph_id_array :: proc(self: ^Cmap10) -> []font_types.Big_Endian(u16) {
	range := cmap10_glyph_id_array_byte_range(self)
	return font_data_read_array(cmap10_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

cmap10_format_byte_range :: proc(self: ^Cmap10) -> Range(int) {
	return {0, size_of(u16)}
}

cmap10_reserved_byte_range :: proc(self: ^Cmap10) -> Range(int) {
	start := cmap10_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap10_length_byte_range :: proc(self: ^Cmap10) -> Range(int) {
	start := cmap10_reserved_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap10_language_byte_range :: proc(self: ^Cmap10) -> Range(int) {
	start := cmap10_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap10_start_char_code_byte_range :: proc(self: ^Cmap10) -> Range(int) {
	start := cmap10_language_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap10_num_chars_byte_range :: proc(self: ^Cmap10) -> Range(int) {
	start := cmap10_start_char_code_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap10_glyph_id_array_byte_range :: proc(self: ^Cmap10) -> Range(int) {
	num_chars := cmap10_num_chars(self)
	start := cmap10_num_chars_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_chars), size_of(u16)))
	return {start, end}
}

cmap12_min_byte_range :: proc(self: ^Cmap12) -> Range(int) {
	return {0, cmap12_groups_byte_range(self).end}
}

cmap12_min_table_bytes :: proc(self: ^Cmap12) -> []u8 {
	data, _ := font_data_slice(cmap12_offset_data(self), cmap12_min_byte_range(self))
	return data.bytes
}

CMAP12_FORMAT :: u16(12)

// impl(FontRead)
cmap12_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap12 {
	table_data := table_data_read(Cmap12_Fixed_Header, data, CMAP12_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap12_Fixed_Header :: struct {
	format:     font_types.Big_Endian(u16),
	reserved:   font_types.Big_Endian(u16),
	length:     font_types.Big_Endian(u32),
	language:   font_types.Big_Endian(u32),
	num_groups: font_types.Big_Endian(u32),
}

#assert(size_of(Cmap12_Fixed_Header) <= CMAP12_MIN_SIZE)
#assert(align_of(Cmap12_Fixed_Header) == 1)

// [cmap Format 12](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-12-segmented-coverage): Segmented coverage
Cmap12 :: struct {
	data: font_types.Table_Data(Cmap12_Fixed_Header),
}

CMAP12_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
cmap12_offset_data :: #force_inline proc(self: ^Cmap12) -> Font_Data {
	return {self.data.data}
}

// Subtable format; set to 12.
cmap12_format :: proc(self: ^Cmap12) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// For requirements on use of the language field, see “Use of
// the language field in 'cmap' subtables” in this document.
cmap12_language :: proc(self: ^Cmap12) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).language)
}

// Number of groupings which follow
cmap12_num_groups :: proc(self: ^Cmap12) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_groups)
}

// Array of SequentialMapGroup records.
cmap12_groups :: proc(self: ^Cmap12) -> []Sequential_Map_Group {
	range := cmap12_groups_byte_range(self)
	return font_data_read_array(cmap12_offset_data(self), Sequential_Map_Group, range) or_else nil
}

cmap12_format_byte_range :: proc(self: ^Cmap12) -> Range(int) {
	return {0, size_of(u16)}
}

cmap12_reserved_byte_range :: proc(self: ^Cmap12) -> Range(int) {
	start := cmap12_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap12_length_byte_range :: proc(self: ^Cmap12) -> Range(int) {
	start := cmap12_reserved_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap12_language_byte_range :: proc(self: ^Cmap12) -> Range(int) {
	start := cmap12_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap12_num_groups_byte_range :: proc(self: ^Cmap12) -> Range(int) {
	start := cmap12_language_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap12_groups_byte_range :: proc(self: ^Cmap12) -> Range(int) {
	num_groups := cmap12_num_groups(self)
	start := cmap12_num_groups_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_groups), size_of(Sequential_Map_Group)))
	return {start, end}
}

cmap13_min_byte_range :: proc(self: ^Cmap13) -> Range(int) {
	return {0, cmap13_groups_byte_range(self).end}
}

cmap13_min_table_bytes :: proc(self: ^Cmap13) -> []u8 {
	data, _ := font_data_slice(cmap13_offset_data(self), cmap13_min_byte_range(self))
	return data.bytes
}

CMAP13_FORMAT :: u16(13)

// impl(FontRead)
cmap13_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap13 {
	table_data := table_data_read(Cmap13_Fixed_Header, data, CMAP13_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap13_Fixed_Header :: struct {
	format:     font_types.Big_Endian(u16),
	reserved:   font_types.Big_Endian(u16),
	length:     font_types.Big_Endian(u32),
	language:   font_types.Big_Endian(u32),
	num_groups: font_types.Big_Endian(u32),
}

#assert(size_of(Cmap13_Fixed_Header) <= CMAP13_MIN_SIZE)
#assert(align_of(Cmap13_Fixed_Header) == 1)

// [cmap Format 13](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-13-many-to-one-range-mappings): Many-to-one range mappings
Cmap13 :: struct {
	data: font_types.Table_Data(Cmap13_Fixed_Header),
}

CMAP13_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
cmap13_offset_data :: #force_inline proc(self: ^Cmap13) -> Font_Data {
	return {self.data.data}
}

// Subtable format; set to 13.
cmap13_format :: proc(self: ^Cmap13) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// For requirements on use of the language field, see “Use of
// the language field in 'cmap' subtables” in this document.
cmap13_language :: proc(self: ^Cmap13) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).language)
}

// Number of groupings which follow
cmap13_num_groups :: proc(self: ^Cmap13) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_groups)
}

// Array of ConstantMapGroup records.
cmap13_groups :: proc(self: ^Cmap13) -> []Constant_Map_Group {
	range := cmap13_groups_byte_range(self)
	return font_data_read_array(cmap13_offset_data(self), Constant_Map_Group, range) or_else nil
}

cmap13_format_byte_range :: proc(self: ^Cmap13) -> Range(int) {
	return {0, size_of(u16)}
}

cmap13_reserved_byte_range :: proc(self: ^Cmap13) -> Range(int) {
	start := cmap13_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cmap13_length_byte_range :: proc(self: ^Cmap13) -> Range(int) {
	start := cmap13_reserved_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap13_language_byte_range :: proc(self: ^Cmap13) -> Range(int) {
	start := cmap13_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap13_num_groups_byte_range :: proc(self: ^Cmap13) -> Range(int) {
	start := cmap13_language_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap13_groups_byte_range :: proc(self: ^Cmap13) -> Range(int) {
	num_groups := cmap13_num_groups(self)
	start := cmap13_num_groups_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_groups), size_of(Constant_Map_Group)))
	return {start, end}
}

// Part of `Cmap13`
Constant_Map_Group :: struct {
	// First character code in this group
	start_char_code: font_types.Big_Endian(u32),
	// Last character code in this group
	end_char_code:   font_types.Big_Endian(u32),
	// Glyph index to be used for all the characters in the group’s
	// range.
	glyph_id:        font_types.Big_Endian(u32),
}

#assert(size_of(Constant_Map_Group) == size_of(u32) + size_of(u32) + size_of(u32))
#assert(align_of(Constant_Map_Group) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Constant_Map_Group))

// First character code in this group
constant_map_group_start_char_code :: proc(self: Constant_Map_Group) -> u32 {
	return font_types.big_endian_get(self.start_char_code)
}

// Last character code in this group
constant_map_group_end_char_code :: proc(self: Constant_Map_Group) -> u32 {
	return font_types.big_endian_get(self.end_char_code)
}

// Glyph index to be used for all the characters in the group’s
// range.
constant_map_group_glyph_id :: proc(self: Constant_Map_Group) -> u32 {
	return font_types.big_endian_get(self.glyph_id)
}

cmap14_min_byte_range :: proc(self: ^Cmap14) -> Range(int) {
	return {0, cmap14_var_selector_byte_range(self).end}
}

cmap14_min_table_bytes :: proc(self: ^Cmap14) -> []u8 {
	data, _ := font_data_slice(cmap14_offset_data(self), cmap14_min_byte_range(self))
	return data.bytes
}

CMAP14_FORMAT :: u16(14)

// impl(FontRead)
cmap14_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap14 {
	table_data := table_data_read(Cmap14_Fixed_Header, data, CMAP14_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap14_Fixed_Header :: struct {
	format:                   font_types.Big_Endian(u16),
	length:                   font_types.Big_Endian(u32),
	num_var_selector_records: font_types.Big_Endian(u32),
}

#assert(size_of(Cmap14_Fixed_Header) <= CMAP14_MIN_SIZE)
#assert(align_of(Cmap14_Fixed_Header) == 1)

// [cmap Format 14](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#format-14-unicode-variation-sequences): Unicode Variation Sequences
Cmap14 :: struct {
	data: font_types.Table_Data(Cmap14_Fixed_Header),
}

CMAP14_MIN_SIZE :: size_of(u16) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
cmap14_offset_data :: #force_inline proc(self: ^Cmap14) -> Font_Data {
	return {self.data.data}
}

// Subtable format. Set to 14.
cmap14_format :: proc(self: ^Cmap14) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Number of variation Selector Records
cmap14_num_var_selector_records :: proc(self: ^Cmap14) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_var_selector_records)
}

// Array of VariationSelector records.
cmap14_var_selector :: proc(self: ^Cmap14) -> []Variation_Selector {
	range := cmap14_var_selector_byte_range(self)
	return font_data_read_array(cmap14_offset_data(self), Variation_Selector, range) or_else nil
}

cmap14_format_byte_range :: proc(self: ^Cmap14) -> Range(int) {
	return {0, size_of(u16)}
}

cmap14_length_byte_range :: proc(self: ^Cmap14) -> Range(int) {
	start := cmap14_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap14_num_var_selector_records_byte_range :: proc(self: ^Cmap14) -> Range(int) {
	start := cmap14_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap14_var_selector_byte_range :: proc(self: ^Cmap14) -> Range(int) {
	num_var_selector_records := cmap14_num_var_selector_records(self)
	start := cmap14_num_var_selector_records_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(num_var_selector_records), size_of(Variation_Selector)),
	)
	return {start, end}
}

cmap15_min_byte_range :: proc(self: ^Cmap15) -> Range(int) {
	return {0, cmap15_var_selector_byte_range(self).end}
}

cmap15_min_table_bytes :: proc(self: ^Cmap15) -> []u8 {
	data, _ := font_data_slice(cmap15_offset_data(self), cmap15_min_byte_range(self))
	return data.bytes
}

CMAP15_FORMAT :: u16(15)

// impl(FontRead)
cmap15_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cmap15 {
	table_data := table_data_read(Cmap15_Fixed_Header, data, CMAP15_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cmap15_Fixed_Header :: struct {
	format:                   font_types.Big_Endian(u16),
	length:                   font_types.Big_Endian(u32),
	num_var_selector_records: font_types.Big_Endian(u32),
}

#assert(size_of(Cmap15_Fixed_Header) <= CMAP15_MIN_SIZE)
#assert(align_of(Cmap15_Fixed_Header) == 1)

// Extended glyph repertoire UVS mapping (ISO/IEC 14496-22:2026, 5.1.2.5.11).
Cmap15 :: struct {
	data: font_types.Table_Data(Cmap15_Fixed_Header),
}

CMAP15_MIN_SIZE :: size_of(u16) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
cmap15_offset_data :: #force_inline proc(self: ^Cmap15) -> Font_Data {
	return {self.data.data}
}

// Subtable format. Set to 15.
cmap15_format :: proc(self: ^Cmap15) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Byte length of this subtable (including this header).
cmap15_length :: proc(self: ^Cmap15) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).length)
}

// Number of variation selector records.
cmap15_num_var_selector_records :: proc(self: ^Cmap15) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_var_selector_records)
}

cmap15_var_selector :: proc(self: ^Cmap15) -> []Variation_Selector15 {
	range := cmap15_var_selector_byte_range(self)
	return font_data_read_array(cmap15_offset_data(self), Variation_Selector15, range) or_else nil
}

cmap15_format_byte_range :: proc(self: ^Cmap15) -> Range(int) {
	return {0, size_of(u16)}
}

cmap15_length_byte_range :: proc(self: ^Cmap15) -> Range(int) {
	start := cmap15_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap15_num_var_selector_records_byte_range :: proc(self: ^Cmap15) -> Range(int) {
	start := cmap15_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

cmap15_var_selector_byte_range :: proc(self: ^Cmap15) -> Range(int) {
	num_var_selector_records := cmap15_num_var_selector_records(self)
	start := cmap15_num_var_selector_records_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(num_var_selector_records), size_of(Variation_Selector15)),
	)
	return {start, end}
}

// Part of `Cmap15`.
Variation_Selector15 :: struct {
	var_selector:           font_types.Big_Endian(font_types.Uint24),
	default_uvs_offset:     font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	non_default_uvs_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
}

#assert(
	size_of(Variation_Selector15) ==
	size_of(font_types.Uint24) + size_of(font_types.Offset32) + size_of(font_types.Offset32),
)
#assert(align_of(Variation_Selector15) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Variation_Selector15))

variation_selector15_non_default_uvs_offset :: proc(
	self: Variation_Selector15,
) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(self.non_default_uvs_offset)
}

//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
variation_selector15_non_default_uvs :: proc(
	self: Variation_Selector15,
	data: Font_Data,
) -> (
	value: Non_Default_Uvs24,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(variation_selector15_non_default_uvs_offset(self), Non_Default_Uvs24, data)
}

// Part of `Cmap14`
Variation_Selector :: struct {
	// Variation selector
	var_selector:           font_types.Big_Endian(font_types.Uint24),
	// Offset from the start of the `Cmap14` subtable to Default UVS
	// Table. May be NULL.
	default_uvs_offset:     font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	// Offset from the start of the `Cmap14` subtable to Non-Default
	// UVS Table. May be NULL.
	non_default_uvs_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
}

#assert(
	size_of(Variation_Selector) ==
	size_of(font_types.Uint24) + size_of(font_types.Offset32) + size_of(font_types.Offset32),
)
#assert(align_of(Variation_Selector) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Variation_Selector))

// Variation selector
variation_selector_var_selector :: proc(self: Variation_Selector) -> font_types.Uint24 {
	return font_types.big_endian_get(self.var_selector)
}

// Offset from the start of the `Cmap14` subtable to Default UVS
// Table. May be NULL.
variation_selector_default_uvs_offset :: proc(self: Variation_Selector) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(self.default_uvs_offset)
}

// Offset from the start of the `Cmap14` subtable to Default UVS
// Table. May be NULL.
//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
variation_selector_default_uvs :: proc(
	self: Variation_Selector,
	data: Font_Data,
) -> (
	value: Default_Uvs,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(variation_selector_default_uvs_offset(self), Default_Uvs, data)
}

// Offset from the start of the `Cmap14` subtable to Non-Default
// UVS Table. May be NULL.
variation_selector_non_default_uvs_offset :: proc(
	self: Variation_Selector,
) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(self.non_default_uvs_offset)
}

// impl(FontRead)
default_uvs_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Default_Uvs {
	table_data := table_data_read(Default_Uvs_Fixed_Header, data, DEFAULT_UVS_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Default_Uvs_Fixed_Header :: struct {
	num_unicode_value_ranges: font_types.Big_Endian(u32),
}

#assert(size_of(Default_Uvs_Fixed_Header) <= DEFAULT_UVS_MIN_SIZE)
#assert(align_of(Default_Uvs_Fixed_Header) == 1)

// [Default UVS table](https://docs.microsoft.com/en-us/typography/opentype/spec/cmap#default-uvs-table)
Default_Uvs :: struct {
	data: font_types.Table_Data(Default_Uvs_Fixed_Header),
}

DEFAULT_UVS_MIN_SIZE :: size_of(u32)

// The table's data, from whose start its offsets count.
default_uvs_offset_data :: #force_inline proc(self: ^Default_Uvs) -> Font_Data {
	return {self.data.data}
}

// Number of Unicode character ranges.
default_uvs_num_unicode_value_ranges :: proc(self: ^Default_Uvs) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_unicode_value_ranges)
}

// Array of UnicodeRange records.
default_uvs_ranges :: proc(self: ^Default_Uvs) -> []Unicode_Range {
	range := default_uvs_ranges_byte_range(self)
	return font_data_read_array(default_uvs_offset_data(self), Unicode_Range, range) or_else nil
}

default_uvs_num_unicode_value_ranges_byte_range :: proc(self: ^Default_Uvs) -> Range(int) {
	return {0, size_of(u32)}
}

default_uvs_ranges_byte_range :: proc(self: ^Default_Uvs) -> Range(int) {
	num_unicode_value_ranges := default_uvs_num_unicode_value_ranges(self)
	start := default_uvs_num_unicode_value_ranges_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(num_unicode_value_ranges), size_of(Unicode_Range)),
	)
	return {start, end}
}

#assert(DEFAULT_UVS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
non_default_uvs24_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Non_Default_Uvs24 {
	table_data := table_data_read(Non_Default_Uvs24_Fixed_Header, data, NON_DEFAULT_UVS24_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Non_Default_Uvs24_Fixed_Header :: struct {
	num_uvs_mappings: font_types.Big_Endian(u32),
}

#assert(size_of(Non_Default_Uvs24_Fixed_Header) <= NON_DEFAULT_UVS24_MIN_SIZE)
#assert(align_of(Non_Default_Uvs24_Fixed_Header) == 1)

// Non-default UVS mappings with 24-bit glyph IDs, used by `Cmap15`.
Non_Default_Uvs24 :: struct {
	data: font_types.Table_Data(Non_Default_Uvs24_Fixed_Header),
}

NON_DEFAULT_UVS24_MIN_SIZE :: size_of(u32)

// The table's data, from whose start its offsets count.
non_default_uvs24_offset_data :: #force_inline proc(self: ^Non_Default_Uvs24) -> Font_Data {
	return {self.data.data}
}

non_default_uvs24_num_uvs_mappings :: proc(self: ^Non_Default_Uvs24) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_uvs_mappings)
}

non_default_uvs24_uvs_mapping :: proc(self: ^Non_Default_Uvs24) -> []Uvs_Mapping24 {
	range := non_default_uvs24_uvs_mapping_byte_range(self)
	return font_data_read_array(non_default_uvs24_offset_data(self), Uvs_Mapping24, range) or_else nil
}

non_default_uvs24_num_uvs_mappings_byte_range :: proc(self: ^Non_Default_Uvs24) -> Range(int) {
	return {0, size_of(u32)}
}

non_default_uvs24_uvs_mapping_byte_range :: proc(self: ^Non_Default_Uvs24) -> Range(int) {
	num_uvs_mappings := non_default_uvs24_num_uvs_mappings(self)
	start := non_default_uvs24_num_uvs_mappings_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_uvs_mappings), size_of(Uvs_Mapping24)))
	return {start, end}
}

#assert(NON_DEFAULT_UVS24_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// UVSMapping24 record (ISO/IEC 14496-22:2026, 5.1.2.5.11).
Uvs_Mapping24 :: struct {
	unicode_value: font_types.Big_Endian(font_types.Uint24),
	glyph_id:      font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Uvs_Mapping24) == size_of(font_types.Uint24) + size_of(font_types.Uint24))
#assert(align_of(Uvs_Mapping24) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Uvs_Mapping24))

// Part of `Cmap14`
Uvs_Mapping :: struct {
	// Base Unicode value of the UVS
	unicode_value: font_types.Big_Endian(font_types.Uint24),
	// Glyph ID of the UVS
	glyph_id:      font_types.Big_Endian(u16),
}

#assert(size_of(Uvs_Mapping) == size_of(font_types.Uint24) + size_of(u16))
#assert(align_of(Uvs_Mapping) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Uvs_Mapping))

// Part of `Cmap14`
Unicode_Range :: struct {
	// First value in this range
	start_unicode_value: font_types.Big_Endian(font_types.Uint24),
	// Number of additional values in this range
	additional_count:    u8,
}

#assert(size_of(Unicode_Range) == size_of(font_types.Uint24) + size_of(u8))
#assert(align_of(Unicode_Range) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Unicode_Range))

// First value in this range
unicode_range_start_unicode_value :: proc(self: Unicode_Range) -> font_types.Uint24 {
	return font_types.big_endian_get(self.start_unicode_value)
}
