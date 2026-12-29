package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

post_min_byte_range :: proc(self: ^Post) -> Range(int) {
	return {0, post_max_mem_type1_byte_range(self).end}
}

post_min_table_bytes :: proc(self: ^Post) -> []u8 {
	data, _ := font_data_slice(post_offset_data(self), post_min_byte_range(self))
	return data.bytes
}

// `post`
POST_TAG :: font_types.Tag{'p', 'o', 's', 't'}

// impl(TopLevelTable)
post_tag :: proc($T: typeid) -> font_types.Tag where T == Post {
	return POST_TAG
}

// impl(FontRead)
post_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Post {
	table_data := table_data_read(Post_Fixed_Header, data, POST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Post_Fixed_Header :: struct {
	version:             font_types.Big_Endian(font_types.Version16_Dot16),
	italic_angle:        font_types.Big_Endian(font_types.Fixed),
	underline_position:  font_types.Big_Endian(font_types.F_Word),
	underline_thickness: font_types.Big_Endian(font_types.F_Word),
	is_fixed_pitch:      font_types.Big_Endian(u32),
	min_mem_type42:      font_types.Big_Endian(u32),
	max_mem_type42:      font_types.Big_Endian(u32),
	min_mem_type1:       font_types.Big_Endian(u32),
	max_mem_type1:       font_types.Big_Endian(u32),
}

#assert(size_of(Post_Fixed_Header) <= POST_MIN_SIZE)
#assert(align_of(Post_Fixed_Header) == 1)

// [post (PostScript)](https://docs.microsoft.com/en-us/typography/opentype/spec/post#header) table
Post :: struct {
	data: font_types.Table_Data(Post_Fixed_Header),
}

POST_MIN_SIZE ::
	size_of(font_types.Version16_Dot16) +
	size_of(font_types.Fixed) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(u32) +
	size_of(u32) +
	size_of(u32) +
	size_of(u32) +
	size_of(u32)

// The table's data, from whose start its offsets count.
post_offset_data :: #force_inline proc(self: ^Post) -> Font_Data {
	return {self.data.data}
}

// 0x00010000 for version 1.0 0x00020000 for version 2.0
// 0x00025000 for version 2.5 (deprecated) 0x00030000 for version
// 3.0
post_version :: proc(self: ^Post) -> font_types.Version16_Dot16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Italic angle in counter-clockwise degrees from the vertical.
// Zero for upright text, negative for text that leans to the
// right (forward).
post_italic_angle :: proc(self: ^Post) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).italic_angle)
}

// This is the suggested distance of the top of the underline from
// the baseline (negative values indicate below baseline). The
// PostScript definition of this FontInfo dictionary key (the y
// coordinate of the center of the stroke) is not used for
// historical reasons. The value of the PostScript key may be
// calculated by subtracting half the underlineThickness from the
// value of this field.
post_underline_position :: proc(self: ^Post) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).underline_position)
}

// Suggested values for the underline thickness. In general, the
// underline thickness should match the thickness of the
// underscore character (U+005F LOW LINE), and should also match
// the strikeout thickness, which is specified in the OS/2 table.
post_underline_thickness :: proc(self: ^Post) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).underline_thickness)
}

// Set to 0 if the font is proportionally spaced, non-zero if the
// font is not proportionally spaced (i.e. monospaced).
post_is_fixed_pitch :: proc(self: ^Post) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).is_fixed_pitch)
}

// Minimum memory usage when an OpenType font is downloaded.
post_min_mem_type42 :: proc(self: ^Post) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_mem_type42)
}

// Maximum memory usage when an OpenType font is downloaded.
post_max_mem_type42 :: proc(self: ^Post) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).max_mem_type42)
}

// Minimum memory usage when an OpenType font is downloaded as a
// Type 1 font.
post_min_mem_type1 :: proc(self: ^Post) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_mem_type1)
}

// Maximum memory usage when an OpenType font is downloaded as a
// Type 1 font.
post_max_mem_type1 :: proc(self: ^Post) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).max_mem_type1)
}

// Number of glyphs (this should be the same as numGlyphs in
// 'maxp' table).
post_num_glyphs :: proc(self: ^Post) -> (count: u16, ok: bool) {
	return font_data_read_optional(post_offset_data(self), u16, post_num_glyphs_byte_range(self))
}

// Array of indices into the string data. See below for details.
//
// nil when the table has none, or an empty one.
post_glyph_name_index :: proc(self: ^Post) -> []font_types.Big_Endian(u16) {
	range := post_glyph_name_index_byte_range(self)
	if range_is_empty(range) {
		return nil
	}
	return font_data_read_array(post_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

// The strings themselves have no reader, only their byte range.

post_version_byte_range :: proc(self: ^Post) -> Range(int) {
	return {0, size_of(font_types.Version16_Dot16)}
}

post_italic_angle_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

post_underline_position_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_italic_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

post_underline_thickness_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_underline_position_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

post_is_fixed_pitch_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_underline_thickness_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

post_min_mem_type42_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_is_fixed_pitch_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

post_max_mem_type42_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_min_mem_type42_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

post_min_mem_type1_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_max_mem_type42_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

post_max_mem_type1_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_min_mem_type1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

post_num_glyphs_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_max_mem_type1_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(post_version(self), 2, 0) else start
	return {start, end}
}

post_glyph_name_index_byte_range :: proc(self: ^Post) -> Range(int) {
	num_glyphs := post_num_glyphs(self) or_else 0
	start := post_num_glyphs_byte_range(self).end
	end :=
		usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_glyphs), size_of(u16))) if font_types.version16_dot16_compatible_tuple2(post_version(self), 2, 0) else start
	return {start, end}
}

post_string_data_byte_range :: proc(self: ^Post) -> Range(int) {
	start := post_glyph_name_index_byte_range(self).end
	end :=
		usize_saturating_add(start, usize_saturating_sub(len(post_offset_data(self).bytes), start)) if font_types.version16_dot16_compatible_tuple2(post_version(self), 2, 0) else start
	return {start, end}
}

#assert(POST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
