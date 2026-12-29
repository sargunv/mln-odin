package mln_third_party_read_fonts

import "core:strings"
import font_types "mln:third_party/font_types"

// One flag of `Mac_Style`, at its bit position.
Mac_Style_Flag :: enum u16 {
	// Bit 0: Bold (if set to 1)
	Bold      = 0,
	// Bit 1: Italic (if set to 1)
	Italic    = 1,
	// Bit 2: Underline (if set to 1)
	Underline = 2,
	// Bit 3: Outline (if set to 1)
	Outline   = 3,
	// Bit 4: Shadow (if set to 1)
	Shadow    = 4,
	// Bit 5: Condensed (if set to 1)
	Condensed = 5,
	// Bit 6: Extended (if set to 1)
	Extended  = 6,
}

// The `macStyle` field for the head table.
Mac_Style :: bit_set[Mac_Style_Flag;u16]

#assert(size_of(Mac_Style) == size_of(u16))

// Returns the set containing all flags.
MAC_STYLE_ALL :: Mac_Style{.Bold, .Italic, .Underline, .Outline, .Shadow, .Condensed, .Extended}

// The defined flags of `bits_`; its other bits are dropped.
mac_style_from_bits_truncate :: #force_inline proc "contextless" (bits_: u16) -> Mac_Style {
	return transmute(Mac_Style)(bits_ & transmute(u16)MAC_STYLE_ALL)
}

// Writes the names of the flags in `self`, joined by ` | `, or `(empty)`.
mac_style_debug_format :: proc(b: ^strings.Builder, self: Mac_Style) {
	Member :: struct {
		name:  string,
		value: Mac_Style,
	}
	members := [?]Member {
		{"BOLD", {.Bold}},
		{"ITALIC", {.Italic}},
		{"UNDERLINE", {.Underline}},
		{"OUTLINE", {.Outline}},
		{"SHADOW", {.Shadow}},
		{"CONDENSED", {.Condensed}},
		{"EXTENDED", {.Extended}},
	}
	first := true
	for member in members {
		if self >= member.value {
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

mac_style_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == Mac_Style {
	return mac_style_from_bits_truncate(font_types.u16_from_raw(u16, raw))
}

// One flag of `Flags`, at its bit position.
Flag :: enum u16 {
	// Bit 0: Baseline for font at y=0.
	Baseline_At_Y_0                       = 0,
	// Bit 1: Left sidebearing point at x=0 (relevant only for TrueType rasterizers).
	Lsb_At_X_0                            = 1,
	// Bit 2: Instructions may depend on point size.
	Instructions_May_Depend_On_Point_Size = 2,
	// Bit 3: Force ppem to integer values for all internal scaler math; may use fractional ppem sizes if this bit is clear. It is strongly recommended that this be set in hinted fonts.
	Force_Integer_Ppem                    = 3,
	// Bit 4: Instructions may alter advance width (the advance widths might not scale linearly).
	Instructions_May_Alter_Advance_Width  = 4,
	// Bit 11: Font data is “lossless” as a result of having been subjected to optimizing transformation and/or compression (such as compression mechanisms defined by ISO/IEC 14496-18, MicroType® Express, WOFF 2.0, or similar) where the original font functionality and features are retained but the binary compatibility between input and output font files is not guaranteed. As a result of the applied transform, the DSIG table may also be invalidated.
	Lossless_Transformed_Font_Data        = 11,
	// Bit 12: Font converted (produce compatible metrics).
	Converted_Font                        = 12,
	// Bit 13: Font optimized for ClearType. Note, fonts that rely on embedded bitmaps (EBDT) for rendering should not be considered optimized for ClearType, and therefore should keep this bit cleared.
	Optimized_For_Cleartype               = 13,
	// Bit 14: Last Resort font. If set, indicates that the glyphs encoded in the 'cmap' subtables are simply generic symbolic representations of code point ranges and do not truly represent support for those code points. If unset, indicates that the glyphs encoded in the 'cmap' subtables represent proper support for those code points.
	Last_Resort_Font                      = 14,
}

// The `flags` field for the head table.
Flags :: bit_set[Flag;u16]

#assert(size_of(Flags) == size_of(u16))

// Returns the set containing all flags.
FLAGS_ALL :: Flags {
	.Baseline_At_Y_0,
	.Lsb_At_X_0,
	.Instructions_May_Depend_On_Point_Size,
	.Force_Integer_Ppem,
	.Instructions_May_Alter_Advance_Width,
	.Lossless_Transformed_Font_Data,
	.Converted_Font,
	.Optimized_For_Cleartype,
	.Last_Resort_Font,
}

// The defined flags of `bits_`; its other bits are dropped.
flags_from_bits_truncate :: #force_inline proc "contextless" (bits_: u16) -> Flags {
	return transmute(Flags)(bits_ & transmute(u16)FLAGS_ALL)
}

// Writes the names of the flags in `self`, joined by ` | `, or `(empty)`.
flags_debug_format :: proc(b: ^strings.Builder, self: Flags) {
	Member :: struct {
		name:  string,
		value: Flags,
	}
	members := [?]Member {
		{"BASELINE_AT_Y_0", {.Baseline_At_Y_0}},
		{"LSB_AT_X_0", {.Lsb_At_X_0}},
		{"INSTRUCTIONS_MAY_DEPEND_ON_POINT_SIZE", {.Instructions_May_Depend_On_Point_Size}},
		{"FORCE_INTEGER_PPEM", {.Force_Integer_Ppem}},
		{"INSTRUCTIONS_MAY_ALTER_ADVANCE_WIDTH", {.Instructions_May_Alter_Advance_Width}},
		{"LOSSLESS_TRANSFORMED_FONT_DATA", {.Lossless_Transformed_Font_Data}},
		{"CONVERTED_FONT", {.Converted_Font}},
		{"OPTIMIZED_FOR_CLEARTYPE", {.Optimized_For_Cleartype}},
		{"LAST_RESORT_FONT", {.Last_Resort_Font}},
	}
	first := true
	for member in members {
		if self >= member.value {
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

flags_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == Flags {
	return flags_from_bits_truncate(font_types.u16_from_raw(u16, raw))
}

head_min_byte_range :: proc(self: ^Head) -> Range(int) {
	return {0, head_glyph_data_format_byte_range(self).end}
}

head_min_table_bytes :: proc(self: ^Head) -> []u8 {
	data, _ := font_data_slice(head_offset_data(self), head_min_byte_range(self))
	return data.bytes
}

HEAD_TAG :: font_types.Tag{'h', 'e', 'a', 'd'}

// impl(TopLevelTable)
head_tag :: proc($T: typeid) -> font_types.Tag where T == Head {
	return HEAD_TAG
}

// impl(FontRead)
head_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Head {
	table_data := table_data_read(Head_Fixed_Header, data, HEAD_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Head_Fixed_Header :: struct {
	version:             font_types.Big_Endian(font_types.Major_Minor),
	font_revision:       font_types.Big_Endian(font_types.Fixed),
	checksum_adjustment: font_types.Big_Endian(u32),
	magic_number:        font_types.Big_Endian(u32),
	flags:               font_types.Big_Endian(Flags),
	units_per_em:        font_types.Big_Endian(u16),
	created:             font_types.Big_Endian(font_types.Long_Date_Time),
	modified:            font_types.Big_Endian(font_types.Long_Date_Time),
	x_min:               font_types.Big_Endian(i16),
	y_min:               font_types.Big_Endian(i16),
	x_max:               font_types.Big_Endian(i16),
	y_max:               font_types.Big_Endian(i16),
	mac_style:           font_types.Big_Endian(Mac_Style),
	lowest_rec_ppem:     font_types.Big_Endian(u16),
	font_direction_hint: font_types.Big_Endian(i16),
	index_to_loc_format: font_types.Big_Endian(i16),
	glyph_data_format:   font_types.Big_Endian(i16),
}

#assert(size_of(Head_Fixed_Header) <= HEAD_MIN_SIZE)
#assert(align_of(Head_Fixed_Header) == 1)

// The [head](https://docs.microsoft.com/en-us/typography/opentype/spec/head)
// (font header) table.
Head :: struct {
	data: font_types.Table_Data(Head_Fixed_Header),
}

HEAD_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.Fixed) +
	size_of(u32) +
	size_of(u32) +
	size_of(Flags) +
	size_of(u16) +
	size_of(font_types.Long_Date_Time) +
	size_of(font_types.Long_Date_Time) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(Mac_Style) +
	size_of(u16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16)

// The table's data, from whose start its offsets count.
head_offset_data :: #force_inline proc(self: ^Head) -> Font_Data {
	return {self.data.data}
}

// Version number of the font header table, set to (1, 0)
head_version :: proc(self: ^Head) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Set by font manufacturer.
head_font_revision :: proc(self: ^Head) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).font_revision)
}

// To compute: set it to 0, sum the entire font as uint32, then
// store 0xB1B0AFBA - sum. If the font is used as a component in a
// font collection file, the value of this field will be
// invalidated by changes to the file structure and font table
// directory, and must be ignored.
head_checksum_adjustment :: proc(self: ^Head) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).checksum_adjustment)
}

// Set to 0x5F0F3CF5.
head_magic_number :: proc(self: ^Head) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).magic_number)
}

// See the flags enum.
head_flags :: proc(self: ^Head) -> Flags {
	return flags_from_raw(Flags, font_types.table_data_header(self.data).flags.raw)
}

// Set to a value from 16 to 16384. Any value in this range is
// valid. In fonts that have TrueType outlines, a power of 2 is
// recommended as this allows performance optimizations in some
// rasterizers.
head_units_per_em :: proc(self: ^Head) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).units_per_em)
}

// Number of seconds since 12:00 midnight that started January 1st
// 1904 in GMT/UTC time zone.
head_created :: proc(self: ^Head) -> font_types.Long_Date_Time {
	return font_types.big_endian_get(font_types.table_data_header(self.data).created)
}

// Number of seconds since 12:00 midnight that started January 1st
// 1904 in GMT/UTC time zone.
head_modified :: proc(self: ^Head) -> font_types.Long_Date_Time {
	return font_types.big_endian_get(font_types.table_data_header(self.data).modified)
}

// Minimum x coordinate across all glyph bounding boxes.
head_x_min :: proc(self: ^Head) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_min)
}

// Minimum y coordinate across all glyph bounding boxes.
head_y_min :: proc(self: ^Head) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_min)
}

// Maximum x coordinate across all glyph bounding boxes.
head_x_max :: proc(self: ^Head) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_max)
}

// Maximum y coordinate across all glyph bounding boxes.
head_y_max :: proc(self: ^Head) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_max)
}

// Bits identifying the font's style; see `Mac_Style`
head_mac_style :: proc(self: ^Head) -> Mac_Style {
	return mac_style_from_raw(Mac_Style, font_types.table_data_header(self.data).mac_style.raw)
}

// Smallest readable size in pixels.
head_lowest_rec_ppem :: proc(self: ^Head) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lowest_rec_ppem)
}

// Deprecated (Set to 2).
head_font_direction_hint :: proc(self: ^Head) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).font_direction_hint)
}

// 0 for short offsets (Offset16), 1 for long (Offset32).
head_index_to_loc_format :: proc(self: ^Head) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).index_to_loc_format)
}

// 0 for current format.
head_glyph_data_format :: proc(self: ^Head) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_data_format)
}

head_version_byte_range :: proc(self: ^Head) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

head_font_revision_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

head_checksum_adjustment_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_font_revision_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

head_magic_number_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_checksum_adjustment_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

head_flags_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_magic_number_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Flags))}
}

head_units_per_em_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

head_created_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_units_per_em_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Long_Date_Time))}
}

head_modified_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_created_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Long_Date_Time))}
}

head_x_min_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_modified_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

head_y_min_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_x_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

head_x_max_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_y_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

head_y_max_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_x_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

head_mac_style_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_y_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Mac_Style))}
}

head_lowest_rec_ppem_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_mac_style_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

head_font_direction_hint_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_lowest_rec_ppem_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

head_index_to_loc_format_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_font_direction_hint_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

head_glyph_data_format_byte_range :: proc(self: ^Head) -> Range(int) {
	start := head_index_to_loc_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

#assert(HEAD_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
