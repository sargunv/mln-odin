package mln_third_party_read_fonts

// The fixed headers hold a `Gvar_Flags` and a `Tuple_Variation_Count` as their
// big-endian `u16`: font_types' `scalar_from_raw` group cannot reach this
// package's types, so each accessor converts with the type's `<type>_from_raw`.

import font_types "mln:third_party/font_types"

GVAR_TAG :: font_types.Tag{'g', 'v', 'a', 'r'}

// impl(TopLevelTable)
gvar_tag :: proc($T: typeid) -> font_types.Tag where T == Gvar {
	return GVAR_TAG
}

// impl(FontRead)
gvar_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Gvar {
	table_data := table_data_read(Gvar_Fixed_Header, data, GVAR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `flags` is a `Gvar_Flags`, held as its `u16`.
Gvar_Fixed_Header :: struct {
	version:                           font_types.Big_Endian(font_types.Major_Minor),
	axis_count:                        font_types.Big_Endian(u16),
	shared_tuple_count:                font_types.Big_Endian(u16),
	shared_tuples_offset:              font_types.Big_Endian(font_types.Offset32),
	glyph_count:                       font_types.Big_Endian(u16),
	flags:                             font_types.Big_Endian(u16),
	glyph_variation_data_array_offset: font_types.Big_Endian(u32),
}

#assert(size_of(Gvar_Fixed_Header) <= GVAR_MIN_SIZE)
#assert(align_of(Gvar_Fixed_Header) == 1)

// The ['gvar' header](https://learn.microsoft.com/en-us/typography/opentype/spec/gvar#gvar-header)
Gvar :: struct {
	data: font_types.Table_Data(Gvar_Fixed_Header),
}

GVAR_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(u16) +
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(u16) +
	size_of(Gvar_Flags) +
	size_of(u32)

// The table's data, from whose start its offsets count.
gvar_offset_data :: #force_inline proc(self: ^Gvar) -> Font_Data {
	return {self.data.data}
}

// The number of variation axes for this font. This must be the
// same number as axisCount in the 'fvar' table.
gvar_axis_count :: proc(self: ^Gvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_count)
}

// The number of shared tuple records. Shared tuple records can be
// referenced within glyph variation data tables for multiple
// glyphs, as opposed to other tuple records stored directly
// within a glyph variation data table.
gvar_shared_tuple_count :: proc(self: ^Gvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).shared_tuple_count)
}

// The number of glyphs in this font. This must match the number
// of glyphs stored elsewhere in the font.
gvar_glyph_count :: proc(self: ^Gvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Bit-field that gives the format of the offset array that
// follows. If bit 0 is clear, the offsets are uint16; if bit 0 is
// set, the offsets are uint32.
gvar_flags :: proc(self: ^Gvar) -> Gvar_Flags {
	return gvar_flags_from_raw(font_types.table_data_header(self.data).flags.raw)
}

// Offset from the start of this table to the array of
// GlyphVariationData tables.
gvar_glyph_variation_data_array_offset :: proc(self: ^Gvar) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_variation_data_array_offset)
}

// Offsets from the start of the GlyphVariationData array to each
// GlyphVariationData table.
gvar_glyph_variation_data_offsets :: proc(self: ^Gvar) -> Computed_Array(U16_Or32, Gvar_Flags) {
	range := gvar_glyph_variation_data_offsets_byte_range(self)
	return computed_array_make(U16_Or32, gvar_offset_data(self), range, gvar_flags(self)) or_else {}
}

gvar_version_byte_range :: proc(self: ^Gvar) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

gvar_axis_count_byte_range :: proc(self: ^Gvar) -> Range(int) {
	start := gvar_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

gvar_shared_tuple_count_byte_range :: proc(self: ^Gvar) -> Range(int) {
	start := gvar_axis_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

gvar_shared_tuples_offset_byte_range :: proc(self: ^Gvar) -> Range(int) {
	start := gvar_shared_tuple_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

gvar_glyph_count_byte_range :: proc(self: ^Gvar) -> Range(int) {
	start := gvar_shared_tuples_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

gvar_flags_byte_range :: proc(self: ^Gvar) -> Range(int) {
	start := gvar_glyph_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Gvar_Flags))}
}

gvar_glyph_variation_data_array_offset_byte_range :: proc(self: ^Gvar) -> Range(int) {
	start := gvar_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

gvar_glyph_variation_data_offsets_byte_range :: proc(self: ^Gvar) -> Range(int) {
	glyph_count := gvar_glyph_count(self)
	start := gvar_glyph_variation_data_array_offset_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			transforms_add(glyph_count, 1),
			u16_or32_compute_size(U16_Or32, gvar_flags(self)) or_else 0,
		),
	)
	return {start, end}
}

#assert(GVAR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

GVAR_EXTENDED_TAG :: font_types.Tag{'G', 'V', 'A', 'R'}

// impl(TopLevelTable)
gvar_extended_tag :: proc($T: typeid) -> font_types.Tag where T == Gvar_Extended {
	return GVAR_EXTENDED_TAG
}

// impl(FontRead)
gvar_extended_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Gvar_Extended {
	table_data := table_data_read(Gvar_Extended_Fixed_Header, data, GVAR_EXTENDED_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `flags` is a `Gvar_Flags`, held as its `u16`.
Gvar_Extended_Fixed_Header :: struct {
	version:                           font_types.Big_Endian(font_types.Major_Minor),
	axis_count:                        font_types.Big_Endian(u16),
	shared_tuple_count:                font_types.Big_Endian(u16),
	shared_tuples_offset:              font_types.Big_Endian(font_types.Offset32),
	glyph_count:                       font_types.Big_Endian(font_types.Uint24),
	flags:                             font_types.Big_Endian(u16),
	glyph_variation_data_array_offset: font_types.Big_Endian(u32),
}

#assert(size_of(Gvar_Extended_Fixed_Header) <= GVAR_EXTENDED_MIN_SIZE)
#assert(align_of(Gvar_Extended_Fixed_Header) == 1)

// GVAR glyph variations table (ISO/IEC 14496-22:2026, 7.3.9).
Gvar_Extended :: struct {
	data: font_types.Table_Data(Gvar_Extended_Fixed_Header),
}

GVAR_EXTENDED_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(u16) +
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(font_types.Uint24) +
	size_of(Gvar_Flags) +
	size_of(u32)

// The table's data, from whose start its offsets count.
gvar_extended_offset_data :: #force_inline proc(self: ^Gvar_Extended) -> Font_Data {
	return {self.data.data}
}

gvar_extended_axis_count :: proc(self: ^Gvar_Extended) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_count)
}

gvar_extended_shared_tuple_count :: proc(self: ^Gvar_Extended) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).shared_tuple_count)
}

// Number of glyphs, equal to numGlyphs in MAXP.
gvar_extended_glyph_count :: proc(self: ^Gvar_Extended) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

gvar_extended_flags :: proc(self: ^Gvar_Extended) -> Gvar_Flags {
	return gvar_flags_from_raw(font_types.table_data_header(self.data).flags.raw)
}

gvar_extended_glyph_variation_data_array_offset :: proc(self: ^Gvar_Extended) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_variation_data_array_offset)
}

gvar_extended_glyph_variation_data_offsets :: proc(self: ^Gvar_Extended) -> Computed_Array(U16_Or32, Gvar_Flags) {
	range := gvar_extended_glyph_variation_data_offsets_byte_range(self)
	return computed_array_make(U16_Or32, gvar_extended_offset_data(self), range, gvar_extended_flags(self)) or_else {}
}

gvar_extended_version_byte_range :: proc(self: ^Gvar_Extended) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

gvar_extended_axis_count_byte_range :: proc(self: ^Gvar_Extended) -> Range(int) {
	start := gvar_extended_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

gvar_extended_shared_tuple_count_byte_range :: proc(self: ^Gvar_Extended) -> Range(int) {
	start := gvar_extended_axis_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

gvar_extended_shared_tuples_offset_byte_range :: proc(self: ^Gvar_Extended) -> Range(int) {
	start := gvar_extended_shared_tuple_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

gvar_extended_glyph_count_byte_range :: proc(self: ^Gvar_Extended) -> Range(int) {
	start := gvar_extended_shared_tuples_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

gvar_extended_flags_byte_range :: proc(self: ^Gvar_Extended) -> Range(int) {
	start := gvar_extended_glyph_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Gvar_Flags))}
}

gvar_extended_glyph_variation_data_array_offset_byte_range :: proc(self: ^Gvar_Extended) -> Range(int) {
	start := gvar_extended_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

gvar_extended_glyph_variation_data_offsets_byte_range :: proc(self: ^Gvar_Extended) -> Range(int) {
	glyph_count := gvar_extended_glyph_count(self)
	start := gvar_extended_glyph_variation_data_array_offset_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			transforms_add(font_types.uint24_to_u32(glyph_count), 1),
			u16_or32_compute_size(U16_Or32, gvar_extended_flags(self)) or_else 0,
		),
	)
	return {start, end}
}

#assert(GVAR_EXTENDED_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Flags of the `gvar` header: the format of its offset array.
Gvar_Flags :: distinct bit_set[Gvar_Flag;u16]

Gvar_Flag :: enum u16 {
	// If set, offsets to GlyphVariationData are 32 bits
	Long_Offsets = 0,
}

// The defined flags of `bits_`; its other bits are dropped.
gvar_flags_from_bits_truncate :: #force_inline proc "contextless" (bits_: u16) -> Gvar_Flags {
	return transmute(Gvar_Flags)bits_ & {.Long_Offsets}
}

// Not a member of font_types' `scalar_from_raw` group, which cannot reach this
// package.
gvar_flags_from_raw :: #force_inline proc "contextless" (raw: [2]u8) -> Gvar_Flags {
	return gvar_flags_from_bits_truncate(u16(raw[0]) << 8 | u16(raw[1]))
}

// What reading a `Shared_Tuples` needs from its `Gvar`.
Shared_Tuples_Args :: struct {
	shared_tuple_count: u16,
	axis_count:         u16,
}

// impl(FontRead)
shared_tuples_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Shared_Tuples_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Shared_Tuples {
	table_data := table_data_read(Shared_Tuples_Fixed_Header, data, SHARED_TUPLES_MIN_SIZE) or_return
	return {data = table_data, shared_tuple_count = args.shared_tuple_count, axis_count = args.axis_count}, nil
}

shared_tuples_read :: proc(
	data: Font_Data,
	shared_tuple_count: u16,
	axis_count: u16,
) -> (
	value: Shared_Tuples,
	err: Read_Error,
) {
	return shared_tuples_read_with_args(Shared_Tuples, data, Shared_Tuples_Args{shared_tuple_count, axis_count})
}

// The fields at the start of the table, which are read directly.
Shared_Tuples_Fixed_Header :: struct {}

#assert(size_of(Shared_Tuples_Fixed_Header) <= SHARED_TUPLES_MIN_SIZE)
#assert(align_of(Shared_Tuples_Fixed_Header) == 1)

// Array of tuple records shared across all glyph variation data tables.
Shared_Tuples :: struct {
	data:               font_types.Table_Data(Shared_Tuples_Fixed_Header),
	shared_tuple_count: u16,
	axis_count:         u16,
}

SHARED_TUPLES_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
shared_tuples_offset_data :: #force_inline proc(self: ^Shared_Tuples) -> Font_Data {
	return {self.data.data}
}

shared_tuples_tuples :: proc(self: ^Shared_Tuples) -> Computed_Array(Tuple, u16) {
	range := shared_tuples_tuples_byte_range(self)
	return computed_array_make(Tuple, shared_tuples_offset_data(self), range, self.axis_count) or_else {}
}

shared_tuples_tuples_byte_range :: proc(self: ^Shared_Tuples) -> Range(int) {
	tuple_size := tuple_compute_size(Tuple, self.axis_count) or_else 0
	return {0, usize_saturating_mul(try_into_usize(self.shared_tuple_count), tuple_size)}
}

#assert(SHARED_TUPLES_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
glyph_variation_data_header_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Glyph_Variation_Data_Header {
	table_data := table_data_read(
		Glyph_Variation_Data_Header_Fixed_Header,
		data,
		GLYPH_VARIATION_DATA_HEADER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `tuple_variation_count` is a `Tuple_Variation_Count`, held as its `u16`.
Glyph_Variation_Data_Header_Fixed_Header :: struct {
	tuple_variation_count:  font_types.Big_Endian(u16),
	serialized_data_offset: font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Glyph_Variation_Data_Header_Fixed_Header) <= GLYPH_VARIATION_DATA_HEADER_MIN_SIZE)
#assert(align_of(Glyph_Variation_Data_Header_Fixed_Header) == 1)

// The [GlyphVariationData](https://learn.microsoft.com/en-us/typography/opentype/spec/gvar#the-glyphvariationdata-table-array) table
Glyph_Variation_Data_Header :: struct {
	data: font_types.Table_Data(Glyph_Variation_Data_Header_Fixed_Header),
}

GLYPH_VARIATION_DATA_HEADER_MIN_SIZE :: size_of(Tuple_Variation_Count) + size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
glyph_variation_data_header_offset_data :: #force_inline proc(self: ^Glyph_Variation_Data_Header) -> Font_Data {
	return {self.data.data}
}

// A packed field. The high 4 bits are flags, and the low 12 bits
// are the number of tuple variation tables for this glyph. The
// number of tuple variation tables can be any number between 1
// and 4095.
glyph_variation_data_header_tuple_variation_count :: proc(
	self: ^Glyph_Variation_Data_Header,
) -> Tuple_Variation_Count {
	return tuple_variation_count_from_raw(font_types.table_data_header(self.data).tuple_variation_count.raw)
}

// Offset from the start of the GlyphVariationData table to the
// serialized data
glyph_variation_data_header_serialized_data_offset :: proc(self: ^Glyph_Variation_Data_Header) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).serialized_data_offset)
}

// Attempt to resolve `glyph_variation_data_header_serialized_data_offset`.
glyph_variation_data_header_serialized_data :: proc(
	self: ^Glyph_Variation_Data_Header,
) -> (
	value: Font_Data,
	err: Read_Error,
) {
	data := glyph_variation_data_header_offset_data(self)
	return offset_resolve(glyph_variation_data_header_serialized_data_offset(self), Font_Data, data)
}

glyph_variation_data_header_tuple_variation_count_byte_range :: proc(
	self: ^Glyph_Variation_Data_Header,
) -> Range(int) {
	return {0, size_of(Tuple_Variation_Count)}
}

glyph_variation_data_header_serialized_data_offset_byte_range :: proc(
	self: ^Glyph_Variation_Data_Header,
) -> Range(int) {
	start := glyph_variation_data_header_tuple_variation_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

glyph_variation_data_header_tuple_variation_headers_byte_range :: proc(
	self: ^Glyph_Variation_Data_Header,
) -> Range(int) {
	start := glyph_variation_data_header_serialized_data_offset_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(glyph_variation_data_header_offset_data(self).bytes), start),
	)
	return {start, end}
}

#assert(GLYPH_VARIATION_DATA_HEADER_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
glyph_variation_data_header_extended_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Glyph_Variation_Data_Header_Extended {
	table_data := table_data_read(
		Glyph_Variation_Data_Header_Extended_Fixed_Header,
		data,
		GLYPH_VARIATION_DATA_HEADER_EXTENDED_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `tuple_variation_count` is a `Tuple_Variation_Count`, held as its `u16`.
Glyph_Variation_Data_Header_Extended_Fixed_Header :: struct {
	tuple_variation_count:  font_types.Big_Endian(u16),
	serialized_data_offset: font_types.Big_Endian(font_types.Offset24),
}

#assert(size_of(Glyph_Variation_Data_Header_Extended_Fixed_Header) <= GLYPH_VARIATION_DATA_HEADER_EXTENDED_MIN_SIZE)
#assert(align_of(Glyph_Variation_Data_Header_Extended_Fixed_Header) == 1)

// Per-glyph variation header in GVAR (ISO/IEC 14496-22:2026, 7.3.9.1.3).
Glyph_Variation_Data_Header_Extended :: struct {
	data: font_types.Table_Data(Glyph_Variation_Data_Header_Extended_Fixed_Header),
}

GLYPH_VARIATION_DATA_HEADER_EXTENDED_MIN_SIZE :: size_of(Tuple_Variation_Count) + size_of(font_types.Offset24)

// The table's data, from whose start its offsets count.
glyph_variation_data_header_extended_offset_data :: #force_inline proc(
	self: ^Glyph_Variation_Data_Header_Extended,
) -> Font_Data {
	return {self.data.data}
}

glyph_variation_data_header_extended_tuple_variation_count :: proc(
	self: ^Glyph_Variation_Data_Header_Extended,
) -> Tuple_Variation_Count {
	return tuple_variation_count_from_raw(font_types.table_data_header(self.data).tuple_variation_count.raw)
}

glyph_variation_data_header_extended_serialized_data_offset :: proc(
	self: ^Glyph_Variation_Data_Header_Extended,
) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).serialized_data_offset)
}

// Attempt to resolve `glyph_variation_data_header_extended_serialized_data_offset`.
glyph_variation_data_header_extended_serialized_data :: proc(
	self: ^Glyph_Variation_Data_Header_Extended,
) -> (
	value: Font_Data,
	err: Read_Error,
) {
	data := glyph_variation_data_header_extended_offset_data(self)
	return offset_resolve(glyph_variation_data_header_extended_serialized_data_offset(self), Font_Data, data)
}

glyph_variation_data_header_extended_tuple_variation_count_byte_range :: proc(
	self: ^Glyph_Variation_Data_Header_Extended,
) -> Range(int) {
	return {0, size_of(Tuple_Variation_Count)}
}

glyph_variation_data_header_extended_serialized_data_offset_byte_range :: proc(
	self: ^Glyph_Variation_Data_Header_Extended,
) -> Range(int) {
	start := glyph_variation_data_header_extended_tuple_variation_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

glyph_variation_data_header_extended_tuple_variation_headers_byte_range :: proc(
	self: ^Glyph_Variation_Data_Header_Extended,
) -> Range(int) {
	start := glyph_variation_data_header_extended_serialized_data_offset_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(glyph_variation_data_header_extended_offset_data(self).bytes), start),
	)
	return {start, end}
}

#assert(GLYPH_VARIATION_DATA_HEADER_EXTENDED_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
