package mln_third_party_read_fonts

// `V1_Index` is the INDEX of a 'CFF ' table; that of 'CFF2' is `V2_Index`.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

cff_header_min_byte_range :: proc(self: ^Cff_Header) -> Range(int) {
	return {0, cff_header_trailing_data_byte_range(self).end}
}

// impl(FontRead)
cff_header_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cff_Header {
	table_data := table_data_read(Cff_Header_Fixed_Header, data, CFF_HEADER_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cff_Header_Fixed_Header :: struct {
	major:    u8,
	minor:    u8,
	hdr_size: u8,
	off_size: u8,
}

#assert(size_of(Cff_Header_Fixed_Header) <= CFF_HEADER_MIN_SIZE)
#assert(align_of(Cff_Header_Fixed_Header) == 1)

// [Compact Font Format](https://learn.microsoft.com/en-us/typography/opentype/spec/cff) table header
Cff_Header :: struct {
	data: font_types.Table_Data(Cff_Header_Fixed_Header),
}

CFF_HEADER_MIN_SIZE :: size_of(u8) + size_of(u8) + size_of(u8) + size_of(u8)

// The table's data, from whose start its offsets count.
cff_header_offset_data :: #force_inline proc(self: ^Cff_Header) -> Font_Data {
	return {self.data.data}
}

// Format major version (starting at 1).
cff_header_major :: proc(self: ^Cff_Header) -> u8 {
	return font_types.table_data_header(self.data).major
}

// Format minor version (starting at 0).
cff_header_minor :: proc(self: ^Cff_Header) -> u8 {
	return font_types.table_data_header(self.data).minor
}

// Header size (bytes).
cff_header_hdr_size :: proc(self: ^Cff_Header) -> u8 {
	return font_types.table_data_header(self.data).hdr_size
}

// Absolute offset size.
cff_header_off_size :: proc(self: ^Cff_Header) -> u8 {
	return font_types.table_data_header(self.data).off_size
}

// Padding bytes before the start of the Name INDEX.
cff_header__padding :: proc(self: ^Cff_Header) -> []u8 {
	range := cff_header__padding_byte_range(self)
	return font_data_read_array(cff_header_offset_data(self), u8, range) or_else nil
}

// Remaining table data.
cff_header_trailing_data :: proc(self: ^Cff_Header) -> []u8 {
	range := cff_header_trailing_data_byte_range(self)
	return font_data_read_array(cff_header_offset_data(self), u8, range) or_else nil
}

cff_header_major_byte_range :: proc(self: ^Cff_Header) -> Range(int) {
	return {0, size_of(u8)}
}

cff_header_minor_byte_range :: proc(self: ^Cff_Header) -> Range(int) {
	start := cff_header_major_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

cff_header_hdr_size_byte_range :: proc(self: ^Cff_Header) -> Range(int) {
	start := cff_header_minor_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

cff_header_off_size_byte_range :: proc(self: ^Cff_Header) -> Range(int) {
	start := cff_header_hdr_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

cff_header__padding_byte_range :: proc(self: ^Cff_Header) -> Range(int) {
	hdr_size := cff_header_hdr_size(self)
	start := cff_header_off_size_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_subtract(hdr_size, 4), size_of(u8)))
	return {start, end}
}

cff_header_trailing_data_byte_range :: proc(self: ^Cff_Header) -> Range(int) {
	start := cff_header__padding_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(cff_header_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(CFF_HEADER_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

v1_index_min_byte_range :: proc(self: ^V1_Index) -> Range(int) {
	return {0, v1_index_data_byte_range(self).end}
}

// impl(FontRead)
v1_index_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	V1_Index {
	table_data := table_data_read(V1_Index_Fixed_Header, data, V1_INDEX_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
V1_Index_Fixed_Header :: struct {
	count:    font_types.Big_Endian(u16),
	off_size: u8,
}

#assert(size_of(V1_Index_Fixed_Header) <= V1_INDEX_MIN_SIZE)
#assert(align_of(V1_Index_Fixed_Header) == 1)

// An array of variable-sized objects in a `CFF` table.
V1_Index :: struct {
	data: font_types.Table_Data(V1_Index_Fixed_Header),
}

V1_INDEX_MIN_SIZE :: size_of(u16) + size_of(u8)

// The table's data, from whose start its offsets count.
v1_index_offset_data :: #force_inline proc(self: ^V1_Index) -> Font_Data {
	return {self.data.data}
}

// Number of objects stored in INDEX.
v1_index_count :: proc(self: ^V1_Index) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).count)
}

// Object array element size.
v1_index_off_size :: proc(self: ^V1_Index) -> u8 {
	return font_types.table_data_header(self.data).off_size
}

// Bytes containing `count + 1` offsets each of `off_size`.
v1_index_offsets :: proc(self: ^V1_Index) -> []u8 {
	range := v1_index_offsets_byte_range(self)
	return font_data_read_array(v1_index_offset_data(self), u8, range) or_else nil
}

// Array containing the object data.
v1_index_data :: proc(self: ^V1_Index) -> []u8 {
	range := v1_index_data_byte_range(self)
	return font_data_read_array(v1_index_offset_data(self), u8, range) or_else nil
}

v1_index_count_byte_range :: proc(self: ^V1_Index) -> Range(int) {
	return {0, size_of(u16)}
}

v1_index_off_size_byte_range :: proc(self: ^V1_Index) -> Range(int) {
	start := v1_index_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

v1_index_offsets_byte_range :: proc(self: ^V1_Index) -> Range(int) {
	count := v1_index_count(self)
	off_size := v1_index_off_size(self)
	start := v1_index_off_size_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_add_multiply(count, 1, off_size), size_of(u8)))
	return {start, end}
}

v1_index_data_byte_range :: proc(self: ^V1_Index) -> Range(int) {
	start := v1_index_offsets_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(v1_index_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(V1_INDEX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Associates a glyph identifier with a Font DICT.
Fd_Select :: union #no_nil {
	Fd_Select_Format0,
	Fd_Select_Format3,
	Fd_Select_Format4,
}

// impl(FontRead)
fd_select_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Fd_Select {
	format := font_data_read_at(data, u8, 0) or_return
	switch format {
	case FD_SELECT_FORMAT0_FORMAT:
		subtable := font_read_read(Fd_Select_Format0, data) or_return
		return subtable, nil
	case FD_SELECT_FORMAT3_FORMAT:
		subtable := font_read_read(Fd_Select_Format3, data) or_return
		return subtable, nil
	case FD_SELECT_FORMAT4_FORMAT:
		subtable := font_read_read(Fd_Select_Format4, data) or_return
		return subtable, nil
	case:
		return value, Read_Error_Invalid_Format(i64(format))
	}
}

fd_select_min_byte_range :: proc(self: ^Fd_Select) -> Range(int) {
	switch &item in self {
	case Fd_Select_Format0:
		return fd_select_format0_min_byte_range(&item)
	case Fd_Select_Format3:
		return fd_select_format3_min_byte_range(&item)
	case Fd_Select_Format4:
		return fd_select_format4_min_byte_range(&item)
	}
	return {}
}

FD_SELECT_FORMAT0_FORMAT :: u8(0)

fd_select_format0_min_byte_range :: proc(self: ^Fd_Select_Format0) -> Range(int) {
	return {0, fd_select_format0_fds_byte_range(self).end}
}

// impl(FontRead)
fd_select_format0_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Fd_Select_Format0 {
	table_data := table_data_read(Fd_Select_Format0_Fixed_Header, data, FD_SELECT_FORMAT0_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Fd_Select_Format0_Fixed_Header :: struct {
	format: u8,
}

#assert(size_of(Fd_Select_Format0_Fixed_Header) <= FD_SELECT_FORMAT0_MIN_SIZE)
#assert(align_of(Fd_Select_Format0_Fixed_Header) == 1)

// FdSelect format 0.
Fd_Select_Format0 :: struct {
	data: font_types.Table_Data(Fd_Select_Format0_Fixed_Header),
}

FD_SELECT_FORMAT0_MIN_SIZE :: size_of(u8)

// The table's data, from whose start its offsets count.
fd_select_format0_offset_data :: #force_inline proc(self: ^Fd_Select_Format0) -> Font_Data {
	return {self.data.data}
}

// Format = 0.
fd_select_format0_format :: proc(self: ^Fd_Select_Format0) -> u8 {
	return font_types.table_data_header(self.data).format
}

// FD selector array (one entry for each glyph).
fd_select_format0_fds :: proc(self: ^Fd_Select_Format0) -> []u8 {
	range := fd_select_format0_fds_byte_range(self)
	return font_data_read_array(fd_select_format0_offset_data(self), u8, range) or_else nil
}

fd_select_format0_format_byte_range :: proc(self: ^Fd_Select_Format0) -> Range(int) {
	return {0, size_of(u8)}
}

fd_select_format0_fds_byte_range :: proc(self: ^Fd_Select_Format0) -> Range(int) {
	start := fd_select_format0_format_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(fd_select_format0_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(FD_SELECT_FORMAT0_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

FD_SELECT_FORMAT3_FORMAT :: u8(3)

fd_select_format3_min_byte_range :: proc(self: ^Fd_Select_Format3) -> Range(int) {
	return {0, fd_select_format3_sentinel_byte_range(self).end}
}

// impl(FontRead)
fd_select_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Fd_Select_Format3 {
	table_data := table_data_read(Fd_Select_Format3_Fixed_Header, data, FD_SELECT_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Fd_Select_Format3_Fixed_Header :: struct {
	format:   u8,
	n_ranges: font_types.Big_Endian(u16),
}

#assert(size_of(Fd_Select_Format3_Fixed_Header) <= FD_SELECT_FORMAT3_MIN_SIZE)
#assert(align_of(Fd_Select_Format3_Fixed_Header) == 1)

// FdSelect format 3.
Fd_Select_Format3 :: struct {
	data: font_types.Table_Data(Fd_Select_Format3_Fixed_Header),
}

FD_SELECT_FORMAT3_MIN_SIZE :: size_of(u8) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
fd_select_format3_offset_data :: #force_inline proc(self: ^Fd_Select_Format3) -> Font_Data {
	return {self.data.data}
}

// Format = 3.
fd_select_format3_format :: proc(self: ^Fd_Select_Format3) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Number of ranges.
fd_select_format3_n_ranges :: proc(self: ^Fd_Select_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_ranges)
}

// Range3 array.
fd_select_format3_ranges :: proc(self: ^Fd_Select_Format3) -> []Fd_Select_Range3 {
	range := fd_select_format3_ranges_byte_range(self)
	return font_data_read_array(fd_select_format3_offset_data(self), Fd_Select_Range3, range) or_else nil
}

// Sentinel GID. Set equal to the number of glyphs in the font.
fd_select_format3_sentinel :: proc(self: ^Fd_Select_Format3) -> u16 {
	range := fd_select_format3_sentinel_byte_range(self)
	return font_data_read_at(fd_select_format3_offset_data(self), u16, range.start) or_else 0
}

fd_select_format3_format_byte_range :: proc(self: ^Fd_Select_Format3) -> Range(int) {
	return {0, size_of(u8)}
}

fd_select_format3_n_ranges_byte_range :: proc(self: ^Fd_Select_Format3) -> Range(int) {
	start := fd_select_format3_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

fd_select_format3_ranges_byte_range :: proc(self: ^Fd_Select_Format3) -> Range(int) {
	n_ranges := fd_select_format3_n_ranges(self)
	start := fd_select_format3_n_ranges_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_ranges), size_of(Fd_Select_Range3)))
	return {start, end}
}

fd_select_format3_sentinel_byte_range :: proc(self: ^Fd_Select_Format3) -> Range(int) {
	start := fd_select_format3_ranges_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

// Range struct for FdSelect format 3.
Fd_Select_Range3 :: struct {
	// First glyph index in range.
	first: font_types.Big_Endian(u16),
	// FD index for all glyphs in range.
	fd:    u8,
}

#assert(size_of(Fd_Select_Range3) == size_of(u16) + size_of(u8))
#assert(align_of(Fd_Select_Range3) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Fd_Select_Range3))

// First glyph index in range.
fd_select_range3_first :: proc(self: Fd_Select_Range3) -> u16 {
	return font_types.big_endian_get(self.first)
}

FD_SELECT_FORMAT4_FORMAT :: u8(4)

fd_select_format4_min_byte_range :: proc(self: ^Fd_Select_Format4) -> Range(int) {
	return {0, fd_select_format4_sentinel_byte_range(self).end}
}

// impl(FontRead)
fd_select_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Fd_Select_Format4 {
	table_data := table_data_read(Fd_Select_Format4_Fixed_Header, data, FD_SELECT_FORMAT4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Fd_Select_Format4_Fixed_Header :: struct {
	format:   u8,
	n_ranges: font_types.Big_Endian(u32),
}

#assert(size_of(Fd_Select_Format4_Fixed_Header) <= FD_SELECT_FORMAT4_MIN_SIZE)
#assert(align_of(Fd_Select_Format4_Fixed_Header) == 1)

// FdSelect format 4.
Fd_Select_Format4 :: struct {
	data: font_types.Table_Data(Fd_Select_Format4_Fixed_Header),
}

FD_SELECT_FORMAT4_MIN_SIZE :: size_of(u8) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
fd_select_format4_offset_data :: #force_inline proc(self: ^Fd_Select_Format4) -> Font_Data {
	return {self.data.data}
}

// Format = 4.
fd_select_format4_format :: proc(self: ^Fd_Select_Format4) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Number of ranges.
fd_select_format4_n_ranges :: proc(self: ^Fd_Select_Format4) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_ranges)
}

// Range4 array.
fd_select_format4_ranges :: proc(self: ^Fd_Select_Format4) -> []Fd_Select_Range4 {
	range := fd_select_format4_ranges_byte_range(self)
	return font_data_read_array(fd_select_format4_offset_data(self), Fd_Select_Range4, range) or_else nil
}

// Sentinel GID. Set equal to the number of glyphs in the font.
fd_select_format4_sentinel :: proc(self: ^Fd_Select_Format4) -> u32 {
	range := fd_select_format4_sentinel_byte_range(self)
	return font_data_read_at(fd_select_format4_offset_data(self), u32, range.start) or_else 0
}

fd_select_format4_format_byte_range :: proc(self: ^Fd_Select_Format4) -> Range(int) {
	return {0, size_of(u8)}
}

fd_select_format4_n_ranges_byte_range :: proc(self: ^Fd_Select_Format4) -> Range(int) {
	start := fd_select_format4_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

fd_select_format4_ranges_byte_range :: proc(self: ^Fd_Select_Format4) -> Range(int) {
	n_ranges := fd_select_format4_n_ranges(self)
	start := fd_select_format4_n_ranges_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_ranges), size_of(Fd_Select_Range4)))
	return {start, end}
}

fd_select_format4_sentinel_byte_range :: proc(self: ^Fd_Select_Format4) -> Range(int) {
	start := fd_select_format4_ranges_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

// Range struct for FdSelect format 4.
Fd_Select_Range4 :: struct {
	// First glyph index in range.
	first: font_types.Big_Endian(u32),
	// FD index for all glyphs in range.
	fd:    font_types.Big_Endian(u16),
}

#assert(size_of(Fd_Select_Range4) == size_of(u32) + size_of(u16))
#assert(align_of(Fd_Select_Range4) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Fd_Select_Range4))

// First glyph index in range.
fd_select_range4_first :: proc(self: Fd_Select_Range4) -> u32 {
	return font_types.big_endian_get(self.first)
}

// FD index for all glyphs in range.
fd_select_range4_fd :: proc(self: Fd_Select_Range4) -> u16 {
	return font_types.big_endian_get(self.fd)
}

// Charset with custom glyph id to string id mappings.
Custom_Charset :: union #no_nil {
	Charset_Format0,
	Charset_Format1,
	Charset_Format2,
}

// impl(FontRead)
custom_charset_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Custom_Charset {
	format := font_data_read_at(data, u8, 0) or_return
	switch format {
	case CHARSET_FORMAT0_FORMAT:
		subtable := font_read_read(Charset_Format0, data) or_return
		return subtable, nil
	case CHARSET_FORMAT1_FORMAT:
		subtable := font_read_read(Charset_Format1, data) or_return
		return subtable, nil
	case CHARSET_FORMAT2_FORMAT:
		subtable := font_read_read(Charset_Format2, data) or_return
		return subtable, nil
	case:
		return value, Read_Error_Invalid_Format(i64(format))
	}
}

CHARSET_FORMAT0_FORMAT :: u8(0)

// impl(FontRead)
charset_format0_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Charset_Format0 {
	table_data := table_data_read(Charset_Format0_Fixed_Header, data, CHARSET_FORMAT0_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Charset_Format0_Fixed_Header :: struct {
	format: u8,
}

#assert(size_of(Charset_Format0_Fixed_Header) <= CHARSET_FORMAT0_MIN_SIZE)
#assert(align_of(Charset_Format0_Fixed_Header) == 1)

// Charset format 0.
Charset_Format0 :: struct {
	data: font_types.Table_Data(Charset_Format0_Fixed_Header),
}

CHARSET_FORMAT0_MIN_SIZE :: size_of(u8)

// The table's data, from whose start its offsets count.
charset_format0_offset_data :: #force_inline proc(self: ^Charset_Format0) -> Font_Data {
	return {self.data.data}
}

// Glyph name array.
charset_format0_glyph :: proc(self: ^Charset_Format0) -> []font_types.Big_Endian(u16) {
	range := charset_format0_glyph_byte_range(self)
	return font_data_read_array(charset_format0_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

charset_format0_format_byte_range :: proc(self: ^Charset_Format0) -> Range(int) {
	return {0, size_of(u8)}
}

charset_format0_glyph_byte_range :: proc(self: ^Charset_Format0) -> Range(int) {
	start := charset_format0_format_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(charset_format0_offset_data(self).bytes), start) / size_of(u16) * size_of(u16),
	)
	return {start, end}
}

#assert(CHARSET_FORMAT0_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

CHARSET_FORMAT1_FORMAT :: u8(1)

// impl(FontRead)
charset_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Charset_Format1 {
	table_data := table_data_read(Charset_Format1_Fixed_Header, data, CHARSET_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Charset_Format1_Fixed_Header :: struct {
	format: u8,
}

#assert(size_of(Charset_Format1_Fixed_Header) <= CHARSET_FORMAT1_MIN_SIZE)
#assert(align_of(Charset_Format1_Fixed_Header) == 1)

// Charset format 1.
Charset_Format1 :: struct {
	data: font_types.Table_Data(Charset_Format1_Fixed_Header),
}

CHARSET_FORMAT1_MIN_SIZE :: size_of(u8)

// The table's data, from whose start its offsets count.
charset_format1_offset_data :: #force_inline proc(self: ^Charset_Format1) -> Font_Data {
	return {self.data.data}
}

// Range1 array.
charset_format1_ranges :: proc(self: ^Charset_Format1) -> []Charset_Range1 {
	range := charset_format1_ranges_byte_range(self)
	return font_data_read_array(charset_format1_offset_data(self), Charset_Range1, range) or_else nil
}

charset_format1_format_byte_range :: proc(self: ^Charset_Format1) -> Range(int) {
	return {0, size_of(u8)}
}

charset_format1_ranges_byte_range :: proc(self: ^Charset_Format1) -> Range(int) {
	start := charset_format1_format_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(charset_format1_offset_data(self).bytes), start) /
		size_of(Charset_Range1) *
		size_of(Charset_Range1),
	)
	return {start, end}
}

#assert(CHARSET_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Range struct for Charset format 1.
Charset_Range1 :: struct {
	// First glyph in range.
	first:  font_types.Big_Endian(u16),
	// Glyphs left in range (excluding first).
	n_left: u8,
}

#assert(size_of(Charset_Range1) == size_of(u16) + size_of(u8))
#assert(align_of(Charset_Range1) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Charset_Range1))

CHARSET_FORMAT2_FORMAT :: u8(2)

// impl(FontRead)
charset_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Charset_Format2 {
	table_data := table_data_read(Charset_Format2_Fixed_Header, data, CHARSET_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Charset_Format2_Fixed_Header :: struct {
	format: u8,
}

#assert(size_of(Charset_Format2_Fixed_Header) <= CHARSET_FORMAT2_MIN_SIZE)
#assert(align_of(Charset_Format2_Fixed_Header) == 1)

// Charset format 2.
Charset_Format2 :: struct {
	data: font_types.Table_Data(Charset_Format2_Fixed_Header),
}

CHARSET_FORMAT2_MIN_SIZE :: size_of(u8)

// The table's data, from whose start its offsets count.
charset_format2_offset_data :: #force_inline proc(self: ^Charset_Format2) -> Font_Data {
	return {self.data.data}
}

// Range2 array.
charset_format2_ranges :: proc(self: ^Charset_Format2) -> []Charset_Range2 {
	range := charset_format2_ranges_byte_range(self)
	return font_data_read_array(charset_format2_offset_data(self), Charset_Range2, range) or_else nil
}

charset_format2_format_byte_range :: proc(self: ^Charset_Format2) -> Range(int) {
	return {0, size_of(u8)}
}

charset_format2_ranges_byte_range :: proc(self: ^Charset_Format2) -> Range(int) {
	start := charset_format2_format_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(charset_format2_offset_data(self).bytes), start) /
		size_of(Charset_Range2) *
		size_of(Charset_Range2),
	)
	return {start, end}
}

// Range struct for Charset format 2.
Charset_Range2 :: struct {
	// First glyph in range.
	first:  font_types.Big_Endian(u16),
	// Glyphs left in range (excluding first).
	n_left: font_types.Big_Endian(u16),
}

#assert(size_of(Charset_Range2) == size_of(u16) + size_of(u16))
#assert(align_of(Charset_Range2) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Charset_Range2))
