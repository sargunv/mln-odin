package mln_third_party_read_fonts

import "core:strings"
import font_types "mln:third_party/font_types"

// OS/2 [selection flags](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#fsselection)
Selection_Flags :: bit_set[Selection_Flag;u16]
#assert(size_of(Selection_Flags) == size_of(u16))

// The flags of `Selection_Flags`, at their bit positions.
Selection_Flag :: enum u16 {
	// Bit 0: Font contains italic or oblique glyphs, otherwise they are
	// upright.
	Italic           = 0,
	// Bit 1: Glyphs are underscored.
	Underscore       = 1,
	// Bit 2: Glyphs have their foreground and background reversed.
	Negative         = 2,
	// Bit 3: Outline (hollow) glyphs, otherwise they are solid.
	Outlined         = 3,
	// Bit 4: Glyphs are overstruck.
	Strikeout        = 4,
	// Bit 5: Glyphs are emboldened.
	Bold             = 5,
	// Bit 6: Glyphs are in the standard weight/style for the font.
	Regular          = 6,
	// Bit 7: If set, it is strongly recommended that applications use
	// OS/2.sTypoAscender - OS/2.sTypoDescender + OS/2.sTypoLineGap as
	// the default line spacing for this font.
	Use_Typo_Metrics = 7,
	// Bit 8: The font has 'name' table strings consistent with a
	// weight/width/slope family without requiring use of name IDs 21 and 22.
	Wws              = 8,
	// Bit 9: Font contains oblique glyphs.
	Oblique          = 9,
}

// All flags.
SELECTION_FLAGS_ALL :: Selection_Flags {
	.Italic,
	.Underscore,
	.Negative,
	.Outlined,
	.Strikeout,
	.Bold,
	.Regular,
	.Use_Typo_Metrics,
	.Wws,
	.Oblique,
}

// Drops the bits that aren't flags.
selection_flags_from_bits_truncate :: proc "contextless" (bits_: u16) -> Selection_Flags {
	return transmute(Selection_Flags)(bits_ & transmute(u16)SELECTION_FLAGS_ALL)
}

// The names of the flags present, joined by ` | `, or `(empty)`.
selection_flags_debug_format :: proc(b: ^strings.Builder, self: Selection_Flags) {
	@(static, rodata)
	members := [?]Selection_Flags_Member {
		{"ITALIC", Selection_Flags{.Italic}},
		{"UNDERSCORE", Selection_Flags{.Underscore}},
		{"NEGATIVE", Selection_Flags{.Negative}},
		{"OUTLINED", Selection_Flags{.Outlined}},
		{"STRIKEOUT", Selection_Flags{.Strikeout}},
		{"BOLD", Selection_Flags{.Bold}},
		{"REGULAR", Selection_Flags{.Regular}},
		{"USE_TYPO_METRICS", Selection_Flags{.Use_Typo_Metrics}},
		{"WWS", Selection_Flags{.Wws}},
		{"OBLIQUE", Selection_Flags{.Oblique}},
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
Selection_Flags_Member :: struct {
	name:  string,
	value: Selection_Flags,
}

os2_min_byte_range :: proc(self: ^Os2) -> Range(int) {
	return {0, os2_us_win_descent_byte_range(self).end}
}

os2_min_table_bytes :: proc(self: ^Os2) -> []u8 {
	data, _ := font_data_slice(os2_offset_data(self), os2_min_byte_range(self))
	return data.bytes
}

// `OS/2`
OS2_TAG :: font_types.Tag{'O', 'S', '/', '2'}

// impl(TopLevelTable)
os2_tag :: proc($T: typeid) -> font_types.Tag where T == Os2 {
	return OS2_TAG
}

// impl(FontRead)
os2_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Os2 {
	table_data := table_data_read(Os2_Fixed_Header, data, OS2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Os2_Fixed_Header :: struct {
	version:                font_types.Big_Endian(u16),
	x_avg_char_width:       font_types.Big_Endian(i16),
	us_weight_class:        font_types.Big_Endian(u16),
	us_width_class:         font_types.Big_Endian(u16),
	fs_type:                font_types.Big_Endian(u16),
	y_subscript_x_size:     font_types.Big_Endian(i16),
	y_subscript_y_size:     font_types.Big_Endian(i16),
	y_subscript_x_offset:   font_types.Big_Endian(i16),
	y_subscript_y_offset:   font_types.Big_Endian(i16),
	y_superscript_x_size:   font_types.Big_Endian(i16),
	y_superscript_y_size:   font_types.Big_Endian(i16),
	y_superscript_x_offset: font_types.Big_Endian(i16),
	y_superscript_y_offset: font_types.Big_Endian(i16),
	y_strikeout_size:       font_types.Big_Endian(i16),
	y_strikeout_position:   font_types.Big_Endian(i16),
	s_family_class:         font_types.Big_Endian(i16),
}

#assert(size_of(Os2_Fixed_Header) <= OS2_MIN_SIZE)
#assert(align_of(Os2_Fixed_Header) == 1)

// [`OS/2`](https://docs.microsoft.com/en-us/typography/opentype/spec/os2)
Os2 :: struct {
	data: font_types.Table_Data(Os2_Fixed_Header),
}

OS2_MIN_SIZE ::
	size_of(u16) +
	size_of(i16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(u8) * 10 +
	size_of(u32) +
	size_of(u32) +
	size_of(u32) +
	size_of(u32) +
	size_of(font_types.Tag) +
	size_of(Selection_Flags) +
	size_of(u16) +
	size_of(u16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(u16) +
	size_of(u16)

// The table's data, from whose start its offsets count.
os2_offset_data :: #force_inline proc(self: ^Os2) -> Font_Data {
	return {self.data.data}
}

os2_version :: proc(self: ^Os2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// [Average weighted escapement](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#xavgcharwidth).
//
// The Average Character Width parameter specifies the arithmetic average
// of the escapement (width) of all non-zero width glyphs in the font.
os2_x_avg_char_width :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_avg_char_width)
}

// [Weight class](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#usweightclass).
//
// Indicates the visual weight (degree of blackness or thickness of
// strokes) of the characters in the font. Values from 1 to 1000 are valid.
os2_us_weight_class :: proc(self: ^Os2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).us_weight_class)
}

// [Width class](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#uswidthclass).
//
// Indicates a relative change from the normal aspect ratio (width to height
// ratio) as specified by a font designer for the glyphs in a font.
os2_us_width_class :: proc(self: ^Os2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).us_width_class)
}

// [Type flags](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#fstype).
//
// Indicates font embedding licensing rights for the font.
os2_fs_type :: proc(self: ^Os2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).fs_type)
}

// The recommended horizontal size in font design units for subscripts for
// this font.
os2_y_subscript_x_size :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_subscript_x_size)
}

// The recommended vertical size in font design units for subscripts for
// this font.
os2_y_subscript_y_size :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_subscript_y_size)
}

// The recommended horizontal offset in font design units for subscripts
// for this font.
os2_y_subscript_x_offset :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_subscript_x_offset)
}

// The recommended vertical offset in font design units for subscripts
// for this font.
os2_y_subscript_y_offset :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_subscript_y_offset)
}

// The recommended horizontal size in font design units for superscripts
// for this font.
os2_y_superscript_x_size :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_superscript_x_size)
}

// The recommended vertical size in font design units for superscripts
// for this font.
os2_y_superscript_y_size :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_superscript_y_size)
}

// The recommended horizontal offset in font design units for superscripts
// for this font.
os2_y_superscript_x_offset :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_superscript_x_offset)
}

// The recommended vertical offset in font design units for superscripts
// for this font.
os2_y_superscript_y_offset :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_superscript_y_offset)
}

// Thickness of the strikeout stroke in font design units.
os2_y_strikeout_size :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_strikeout_size)
}

// The position of the top of the strikeout stroke relative to the
// baseline in font design units.
os2_y_strikeout_position :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_strikeout_position)
}

// [Font-family class and subclass](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#sfamilyclass).
// This parameter is a classification of font-family design.
os2_s_family_class :: proc(self: ^Os2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).s_family_class)
}

// [PANOSE classification number](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#panose).
//
// Additional specifications are required for PANOSE to classify non-Latin
// character sets.
os2_panose_10 :: proc(self: ^Os2) -> []u8 {
	range := os2_panose_10_byte_range(self)
	return font_data_read_array(os2_offset_data(self), u8, range) or_else nil
}

// [Unicode Character Range](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#ulunicoderange1-bits-031ulunicoderange2-bits-3263ulunicoderange3-bits-6495ulunicoderange4-bits-96127).
//
// Unicode Character Range (bits 0-31).
os2_ul_unicode_range_1 :: proc(self: ^Os2) -> u32 {
	range := os2_ul_unicode_range_1_byte_range(self)
	return font_data_read_at(os2_offset_data(self), u32, range.start) or_else 0
}

// Unicode Character Range (bits 32-63).
os2_ul_unicode_range_2 :: proc(self: ^Os2) -> u32 {
	range := os2_ul_unicode_range_2_byte_range(self)
	return font_data_read_at(os2_offset_data(self), u32, range.start) or_else 0
}

// Unicode Character Range (bits 64-95).
os2_ul_unicode_range_3 :: proc(self: ^Os2) -> u32 {
	range := os2_ul_unicode_range_3_byte_range(self)
	return font_data_read_at(os2_offset_data(self), u32, range.start) or_else 0
}

// Unicode Character Range (bits 96-127).
os2_ul_unicode_range_4 :: proc(self: ^Os2) -> u32 {
	range := os2_ul_unicode_range_4_byte_range(self)
	return font_data_read_at(os2_offset_data(self), u32, range.start) or_else 0
}

// [Font Vendor Identification](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#achvendid).
//
// The four-character identifier for the vendor of the given type face.
os2_ach_vend_id :: proc(self: ^Os2) -> font_types.Tag {
	range := os2_ach_vend_id_byte_range(self)
	return font_data_read_at(os2_offset_data(self), font_types.Tag, range.start) or_else font_types.TAG_DEFAULT
}

// [Font selection flags](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#fsselection).
//
// Contains information concerning the nature of the font patterns.
os2_fs_selection :: proc(self: ^Os2) -> Selection_Flags {
	range := os2_fs_selection_byte_range(self)
	bits := font_data_read_at(os2_offset_data(self), u16, range.start) or_else 0
	return selection_flags_from_bits_truncate(bits)
}

// The minimum Unicode index (character code) in this font.
os2_us_first_char_index :: proc(self: ^Os2) -> u16 {
	range := os2_us_first_char_index_byte_range(self)
	return font_data_read_at(os2_offset_data(self), u16, range.start) or_else 0
}

// The maximum Unicode index (character code) in this font.
os2_us_last_char_index :: proc(self: ^Os2) -> u16 {
	range := os2_us_last_char_index_byte_range(self)
	return font_data_read_at(os2_offset_data(self), u16, range.start) or_else 0
}

// The typographic ascender for this font.
os2_s_typo_ascender :: proc(self: ^Os2) -> i16 {
	range := os2_s_typo_ascender_byte_range(self)
	return font_data_read_at(os2_offset_data(self), i16, range.start) or_else 0
}

// The typographic descender for this font.
os2_s_typo_descender :: proc(self: ^Os2) -> i16 {
	range := os2_s_typo_descender_byte_range(self)
	return font_data_read_at(os2_offset_data(self), i16, range.start) or_else 0
}

// The typographic line gap for this font.
os2_s_typo_line_gap :: proc(self: ^Os2) -> i16 {
	range := os2_s_typo_line_gap_byte_range(self)
	return font_data_read_at(os2_offset_data(self), i16, range.start) or_else 0
}

// The “Windows ascender” metric.
//
// This should be used to specify the height above the baseline for a
// clipping region.
os2_us_win_ascent :: proc(self: ^Os2) -> u16 {
	range := os2_us_win_ascent_byte_range(self)
	return font_data_read_at(os2_offset_data(self), u16, range.start) or_else 0
}

// The “Windows descender” metric.
//
// This should be used to specify the vertical extent below the baseline
// for a clipping region.
os2_us_win_descent :: proc(self: ^Os2) -> u16 {
	range := os2_us_win_descent_byte_range(self)
	return font_data_read_at(os2_offset_data(self), u16, range.start) or_else 0
}

// Code page character range bits 0-31.
os2_ul_code_page_range_1 :: proc(self: ^Os2) -> (value: u32, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), u32, os2_ul_code_page_range_1_byte_range(self))
}

// Code page character range bits 32-63.
os2_ul_code_page_range_2 :: proc(self: ^Os2) -> (value: u32, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), u32, os2_ul_code_page_range_2_byte_range(self))
}

// This metric specifies the distance between the baseline and the
// approximate height of non-ascending lowercase letters measured in
// FUnits.
os2_sx_height :: proc(self: ^Os2) -> (height: i16, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), i16, os2_sx_height_byte_range(self))
}

// This metric specifies the distance between the baseline and the
// approximate height of uppercase letters measured in FUnits.
os2_s_cap_height :: proc(self: ^Os2) -> (height: i16, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), i16, os2_s_cap_height_byte_range(self))
}

// This is the Unicode codepoint, in UTF-16 encoding, of a character that
// can be used for a default glyph.
os2_us_default_char :: proc(self: ^Os2) -> (value: u16, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), u16, os2_us_default_char_byte_range(self))
}

// This is the Unicode codepoint, in UTF-16 encoding, of a character that
// can be used as a default break character.
os2_us_break_char :: proc(self: ^Os2) -> (value: u16, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), u16, os2_us_break_char_byte_range(self))
}

// This field is used for fonts with multiple optical styles.
os2_us_max_context :: proc(self: ^Os2) -> (value: u16, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), u16, os2_us_max_context_byte_range(self))
}

// This field is used for fonts with multiple optical styles.
os2_us_lower_optical_point_size :: proc(self: ^Os2) -> (value: u16, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), u16, os2_us_lower_optical_point_size_byte_range(self))
}

// This field is used for fonts with multiple optical styles.
os2_us_upper_optical_point_size :: proc(self: ^Os2) -> (value: u16, ok: bool) {
	return font_data_read_optional(os2_offset_data(self), u16, os2_us_upper_optical_point_size_byte_range(self))
}

os2_version_byte_range :: proc(self: ^Os2) -> Range(int) {
	return {0, size_of(u16)}
}

os2_x_avg_char_width_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_us_weight_class_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_x_avg_char_width_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

os2_us_width_class_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_weight_class_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

os2_fs_type_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_width_class_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

os2_y_subscript_x_size_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_fs_type_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_subscript_y_size_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_subscript_x_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_subscript_x_offset_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_subscript_y_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_subscript_y_offset_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_subscript_x_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_superscript_x_size_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_subscript_y_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_superscript_y_size_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_superscript_x_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_superscript_x_offset_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_superscript_y_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_superscript_y_offset_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_superscript_x_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_strikeout_size_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_superscript_y_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_y_strikeout_position_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_strikeout_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_s_family_class_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_y_strikeout_position_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_panose_10_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_s_family_class_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(10, size_of(u8)))
	return {start, end}
}

os2_ul_unicode_range_1_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_panose_10_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

os2_ul_unicode_range_2_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_ul_unicode_range_1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

os2_ul_unicode_range_3_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_ul_unicode_range_2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

os2_ul_unicode_range_4_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_ul_unicode_range_3_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

os2_ach_vend_id_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_ul_unicode_range_4_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Tag))}
}

os2_fs_selection_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_ach_vend_id_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Selection_Flags))}
}

os2_us_first_char_index_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_fs_selection_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

os2_us_last_char_index_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_first_char_index_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

os2_s_typo_ascender_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_last_char_index_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_s_typo_descender_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_s_typo_ascender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_s_typo_line_gap_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_s_typo_descender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

os2_us_win_ascent_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_s_typo_line_gap_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

os2_us_win_descent_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_win_ascent_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

os2_ul_code_page_range_1_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_win_descent_byte_range(self).end
	end := usize_saturating_add(start, size_of(u32)) if font_types.u16_compatible(os2_version(self), 1) else start
	return {start, end}
}

os2_ul_code_page_range_2_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_ul_code_page_range_1_byte_range(self).end
	end := usize_saturating_add(start, size_of(u32)) if font_types.u16_compatible(os2_version(self), 1) else start
	return {start, end}
}

os2_sx_height_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_ul_code_page_range_2_byte_range(self).end
	end := usize_saturating_add(start, size_of(i16)) if font_types.u16_compatible(os2_version(self), 2) else start
	return {start, end}
}

os2_s_cap_height_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_sx_height_byte_range(self).end
	end := usize_saturating_add(start, size_of(i16)) if font_types.u16_compatible(os2_version(self), 2) else start
	return {start, end}
}

os2_us_default_char_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_s_cap_height_byte_range(self).end
	end := usize_saturating_add(start, size_of(u16)) if font_types.u16_compatible(os2_version(self), 2) else start
	return {start, end}
}

os2_us_break_char_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_default_char_byte_range(self).end
	end := usize_saturating_add(start, size_of(u16)) if font_types.u16_compatible(os2_version(self), 2) else start
	return {start, end}
}

os2_us_max_context_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_break_char_byte_range(self).end
	end := usize_saturating_add(start, size_of(u16)) if font_types.u16_compatible(os2_version(self), 2) else start
	return {start, end}
}

os2_us_lower_optical_point_size_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_max_context_byte_range(self).end
	end := usize_saturating_add(start, size_of(u16)) if font_types.u16_compatible(os2_version(self), 5) else start
	return {start, end}
}

os2_us_upper_optical_point_size_byte_range :: proc(self: ^Os2) -> Range(int) {
	start := os2_us_lower_optical_point_size_byte_range(self).end
	end := usize_saturating_add(start, size_of(u16)) if font_types.u16_compatible(os2_version(self), 5) else start
	return {start, end}
}

#assert(OS2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
