package mln_third_party_read_fonts

import "core:strings"
import font_types "mln:third_party/font_types"

// Sbix header flags.
Header_Flags :: bit_set[Header_Flags_Flag;u16]

// The flags of `Header_Flags`, at their bit positions.
Header_Flags_Flag :: enum u16 {
	// Bit 0: Set to 1.
	Always_Set    = 0,
	// Bit 1: Draw outlines.
	Draw_Outlines = 1,
}

// All flags.
HEADER_FLAGS_ALL :: Header_Flags{.Always_Set, .Draw_Outlines}

// Drops the bits that aren't flags.
header_flags_from_bits_truncate :: proc "contextless" (bits_: u16) -> Header_Flags {
	return transmute(Header_Flags)(bits_ & transmute(u16)HEADER_FLAGS_ALL)
}

// The names of the flags present, joined by ` | `, or `(empty)`.
header_flags_debug_format :: proc(b: ^strings.Builder, self: Header_Flags) {
	@(static, rodata)
	members := [?]Header_Flags_Member {
		{"ALWAYS_SET", Header_Flags{.Always_Set}},
		{"DRAW_OUTLINES", Header_Flags{.Draw_Outlines}},
	}
	first := true
	for member in members {
		if member.value <= self {
			if !first {
				strings.write_string(b, " | ")
			}
			first = false
			strings.write_string(b, member.name)
		}
	}
	if first {
		strings.write_string(b, "(empty)")
	}
}

@(private = "file")
Header_Flags_Member :: struct {
	name:  string,
	value: Header_Flags,
}

header_flags_from_raw :: proc($T: typeid, raw: [2]u8) -> T where T == Header_Flags {
	t := font_types.u16_from_raw(u16, raw)
	return header_flags_from_bits_truncate(t)
}

sbix_min_byte_range :: proc(self: ^Sbix) -> Range(int) {
	return {0, sbix_strike_offsets_byte_range(self).end}
}

sbix_min_table_bytes :: proc(self: ^Sbix) -> []u8 {
	data, _ := font_data_slice(sbix_offset_data(self), sbix_min_byte_range(self))
	return data.bytes
}

// `sbix`
SBIX_TAG :: font_types.Tag{'s', 'b', 'i', 'x'}

// impl(TopLevelTable)
sbix_tag :: proc($T: typeid) -> font_types.Tag where T == Sbix {
	return SBIX_TAG
}

// impl(FontRead)
sbix_read_with_args :: proc($T: typeid, data: Font_Data, args: u32) -> (value: T, err: Read_Error) where T == Sbix {
	table_data := table_data_read(Sbix_Fixed_Header, data, SBIX_MIN_SIZE) or_return
	return {data = table_data, num_glyphs = args}, nil
}

sbix_read :: proc(data: Font_Data, num_glyphs: u32) -> (value: Sbix, err: Read_Error) {
	return sbix_read_with_args(Sbix, data, num_glyphs)
}

// The fields at the start of the table, which are read directly.
Sbix_Fixed_Header :: struct {
	version:     font_types.Big_Endian(u16),
	// `Big_Endian`'s procs cannot read this type (see
	// `header_flags_from_raw`): use `sbix_flags`.
	flags:       font_types.Big_Endian(Header_Flags),
	num_strikes: font_types.Big_Endian(u32),
}

#assert(size_of(Sbix_Fixed_Header) <= SBIX_MIN_SIZE)
#assert(align_of(Sbix_Fixed_Header) == 1)

// The [sbix (Standard Bitmap Graphics)](https://docs.microsoft.com/en-us/typography/opentype/spec/sbix) table
Sbix :: struct {
	data:       font_types.Table_Data(Sbix_Fixed_Header),
	num_glyphs: u32,
}

SBIX_MIN_SIZE :: size_of(u16) + size_of(Header_Flags) + size_of(u32)

// The table's data, from whose start its offsets count.
sbix_offset_data :: #force_inline proc(self: ^Sbix) -> Font_Data {
	return {self.data.data}
}

// Table version number — set to 1.
sbix_version :: proc(self: ^Sbix) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Bit 0: Set to 1.
// Bit 1: Draw outlines.
// Bits 2 to 15: reserved (set to 0).
sbix_flags :: proc(self: ^Sbix) -> Header_Flags {
	return header_flags_from_raw(Header_Flags, font_types.table_data_header(self.data).flags.raw)
}

// Number of bitmap strikes.
sbix_num_strikes :: proc(self: ^Sbix) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_strikes)
}

// Offsets from the beginning of the 'sbix' table to data for each individual bitmap strike.
sbix_strike_offsets :: proc(self: ^Sbix) -> []font_types.Big_Endian(font_types.Offset32) {
	range := sbix_strike_offsets_byte_range(self)
	return font_data_read_array(sbix_offset_data(self), font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `sbix_strike_offsets`.
sbix_strikes :: proc(self: ^Sbix) -> Array_Of_Offsets(Sbix_Strike, font_types.Offset32, u32) {
	data := sbix_offset_data(self)
	offsets := sbix_strike_offsets(self)
	return array_of_offsets_make_with_args(Sbix_Strike, offsets, data, self.num_glyphs)
}

sbix_version_byte_range :: proc(self: ^Sbix) -> Range(int) {
	return {0, size_of(u16)}
}

sbix_flags_byte_range :: proc(self: ^Sbix) -> Range(int) {
	start := sbix_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Header_Flags))}
}

sbix_num_strikes_byte_range :: proc(self: ^Sbix) -> Range(int) {
	start := sbix_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

sbix_strike_offsets_byte_range :: proc(self: ^Sbix) -> Range(int) {
	num_strikes := sbix_num_strikes(self)
	start := sbix_num_strikes_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_strikes), size_of(font_types.Offset32)))
	return {start, end}
}

#assert(SBIX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

sbix_strike_min_byte_range :: proc(self: ^Sbix_Strike) -> Range(int) {
	return {0, sbix_strike_glyph_data_offsets_byte_range(self).end}
}

sbix_strike_min_table_bytes :: proc(self: ^Sbix_Strike) -> []u8 {
	data, _ := font_data_slice(sbix_strike_offset_data(self), sbix_strike_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
sbix_strike_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u32,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sbix_Strike {
	table_data := table_data_read(Strike_Fixed_Header, data, SBIX_STRIKE_MIN_SIZE) or_return
	return {data = table_data, num_glyphs = args}, nil
}

// The fields at the start of the table, which are read directly.
Strike_Fixed_Header :: struct {
	ppem: font_types.Big_Endian(u16),
	ppi:  font_types.Big_Endian(u16),
}

#assert(size_of(Strike_Fixed_Header) <= SBIX_STRIKE_MIN_SIZE)
#assert(align_of(Strike_Fixed_Header) == 1)

// [Strike](https://learn.microsoft.com/en-us/typography/opentype/spec/sbix#strikes) header table
Sbix_Strike :: struct {
	data:       font_types.Table_Data(Strike_Fixed_Header),
	num_glyphs: u32,
}

SBIX_STRIKE_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
sbix_strike_offset_data :: #force_inline proc(self: ^Sbix_Strike) -> Font_Data {
	return {self.data.data}
}

// The PPEM size for which this strike was designed.
sbix_strike_ppem :: proc(self: ^Sbix_Strike) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ppem)
}

// The device pixel density (in PPI) for which this strike was designed. (E.g., 96 PPI, 192 PPI.)
sbix_strike_ppi :: proc(self: ^Sbix_Strike) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ppi)
}

// Offset from the beginning of the strike data header to bitmap data for an individual glyph ID.
sbix_strike_glyph_data_offsets :: proc(self: ^Sbix_Strike) -> []font_types.Big_Endian(u32) {
	range := sbix_strike_glyph_data_offsets_byte_range(self)
	return font_data_read_array(sbix_strike_offset_data(self), font_types.Big_Endian(u32), range) or_else nil
}

sbix_strike_ppem_byte_range :: proc(self: ^Sbix_Strike) -> Range(int) {
	return {0, size_of(u16)}
}

sbix_strike_ppi_byte_range :: proc(self: ^Sbix_Strike) -> Range(int) {
	start := sbix_strike_ppem_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sbix_strike_glyph_data_offsets_byte_range :: proc(self: ^Sbix_Strike) -> Range(int) {
	start := sbix_strike_ppi_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(transforms_add(self.num_glyphs, int(1)), size_of(u32)))
	return {start, end}
}

#assert(SBIX_STRIKE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

glyph_data_min_byte_range :: proc(self: ^Glyph_Data) -> Range(int) {
	return {0, glyph_data_data_byte_range(self).end}
}

glyph_data_min_table_bytes :: proc(self: ^Glyph_Data) -> []u8 {
	data, _ := font_data_slice(glyph_data_offset_data(self), glyph_data_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
glyph_data_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Glyph_Data {
	table_data := table_data_read(Glyph_Data_Fixed_Header, data, GLYPH_DATA_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Glyph_Data_Fixed_Header :: struct {
	origin_offset_x: font_types.Big_Endian(i16),
	origin_offset_y: font_types.Big_Endian(i16),
	graphic_type:    font_types.Big_Endian(font_types.Tag),
}

#assert(size_of(Glyph_Data_Fixed_Header) <= GLYPH_DATA_MIN_SIZE)
#assert(align_of(Glyph_Data_Fixed_Header) == 1)

// [Glyph data](https://learn.microsoft.com/en-us/typography/opentype/spec/sbix#glyph-data) table
Glyph_Data :: struct {
	data: font_types.Table_Data(Glyph_Data_Fixed_Header),
}

GLYPH_DATA_MIN_SIZE :: size_of(i16) + size_of(i16) + size_of(font_types.Tag)

// The table's data, from whose start its offsets count.
glyph_data_offset_data :: #force_inline proc(self: ^Glyph_Data) -> Font_Data {
	return {self.data.data}
}

// The horizontal (x-axis) position of the left edge of the bitmap graphic in relation to the glyph design space origin.
glyph_data_origin_offset_x :: proc(self: ^Glyph_Data) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).origin_offset_x)
}

// The vertical (y-axis) position of the bottom edge of the bitmap graphic in relation to the glyph design space origin.
glyph_data_origin_offset_y :: proc(self: ^Glyph_Data) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).origin_offset_y)
}

// Indicates the format of the embedded graphic data: one of 'jpg ', 'png ' or 'tiff', or the special format 'dupe'.
glyph_data_graphic_type :: proc(self: ^Glyph_Data) -> font_types.Tag {
	return font_types.big_endian_get(font_types.table_data_header(self.data).graphic_type)
}

// The actual embedded graphic data. The total length is inferred from sequential entries in the glyphDataOffsets array and the fixed size (8 bytes) of the preceding fields.
glyph_data_data :: proc(self: ^Glyph_Data) -> []u8 {
	range := glyph_data_data_byte_range(self)
	return font_data_read_array(glyph_data_offset_data(self), u8, range) or_else nil
}

glyph_data_origin_offset_x_byte_range :: proc(self: ^Glyph_Data) -> Range(int) {
	return {0, size_of(i16)}
}

glyph_data_origin_offset_y_byte_range :: proc(self: ^Glyph_Data) -> Range(int) {
	start := glyph_data_origin_offset_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

glyph_data_graphic_type_byte_range :: proc(self: ^Glyph_Data) -> Range(int) {
	start := glyph_data_origin_offset_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Tag))}
}

glyph_data_data_byte_range :: proc(self: ^Glyph_Data) -> Range(int) {
	start := glyph_data_graphic_type_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(glyph_data_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(GLYPH_DATA_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
