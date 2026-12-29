package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

hhea_min_byte_range :: proc(self: ^Hhea) -> Range(int) {
	return {0, hhea_number_of_h_metrics_byte_range(self).end}
}

HHEA_TAG :: font_types.Tag{'h', 'h', 'e', 'a'}

// impl(TopLevelTable)
hhea_tag :: proc($T: typeid) -> font_types.Tag where T == Hhea {
	return HHEA_TAG
}

// impl(FontRead)
hhea_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Hhea {
	table_data := table_data_read(Hhea_Fixed_Header, data, HHEA_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Hhea_Fixed_Header :: struct {
	version:                font_types.Big_Endian(font_types.Major_Minor),
	ascender:               font_types.Big_Endian(font_types.F_Word),
	descender:              font_types.Big_Endian(font_types.F_Word),
	line_gap:               font_types.Big_Endian(font_types.F_Word),
	advance_width_max:      font_types.Big_Endian(font_types.Uf_Word),
	min_left_side_bearing:  font_types.Big_Endian(font_types.F_Word),
	min_right_side_bearing: font_types.Big_Endian(font_types.F_Word),
	x_max_extent:           font_types.Big_Endian(font_types.F_Word),
	caret_slope_rise:       font_types.Big_Endian(i16),
	caret_slope_run:        font_types.Big_Endian(i16),
	caret_offset:           font_types.Big_Endian(i16),
	reserved1:              font_types.Big_Endian(i16),
	reserved2:              font_types.Big_Endian(i16),
	reserved3:              font_types.Big_Endian(i16),
	reserved4:              font_types.Big_Endian(i16),
	metric_data_format:     font_types.Big_Endian(i16),
	number_of_h_metrics:    font_types.Big_Endian(u16),
}

#assert(size_of(Hhea_Fixed_Header) <= HHEA_MIN_SIZE)
#assert(align_of(Hhea_Fixed_Header) == 1)

// [hhea](https://docs.microsoft.com/en-us/typography/opentype/spec/hhea) Horizontal Header Table
Hhea :: struct {
	data: font_types.Table_Data(Hhea_Fixed_Header),
}

HHEA_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.Uf_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(u16)

// The major/minor version (1, 0)
hhea_version :: proc(self: ^Hhea) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Typographic ascent.
hhea_ascender :: proc(self: ^Hhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ascender)
}

// Typographic descent.
hhea_descender :: proc(self: ^Hhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).descender)
}

// Typographic line gap. Negative LineGap values are treated as
// zero in some legacy platform implementations.
hhea_line_gap :: proc(self: ^Hhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).line_gap)
}

// Maximum advance width value in 'hmtx' table.
hhea_advance_width_max :: proc(self: ^Hhea) -> font_types.Uf_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).advance_width_max)
}

// Minimum left sidebearing value in 'hmtx' table for glyphs with
// contours (empty glyphs should be ignored).
hhea_min_left_side_bearing :: proc(self: ^Hhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_left_side_bearing)
}

// Minimum right sidebearing value; calculated as min(aw - (lsb +
// xMax - xMin)) for glyphs with contours (empty glyphs should be ignored).
hhea_min_right_side_bearing :: proc(self: ^Hhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_right_side_bearing)
}

// Max(lsb + (xMax-xMin))
hhea_x_max_extent :: proc(self: ^Hhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_max_extent)
}

// Used to calculate the slope of the cursor (rise/run); 1 for
// vertical caret, 0 for horizontal.
hhea_caret_slope_rise :: proc(self: ^Hhea) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_slope_rise)
}

// 0 for vertical caret, 1 for horizontal.
hhea_caret_slope_run :: proc(self: ^Hhea) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_slope_run)
}

// The amount by which a slanted highlight on a glyph needs to be
// shifted to produce the best appearance. Set to 0 for
// non-slanted fonts
hhea_caret_offset :: proc(self: ^Hhea) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_offset)
}

// 0 for current format.
hhea_metric_data_format :: proc(self: ^Hhea) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).metric_data_format)
}

// Number of hMetric entries in 'hmtx' table
hhea_number_of_h_metrics :: proc(self: ^Hhea) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).number_of_h_metrics)
}

hhea_version_byte_range :: proc(self: ^Hhea) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

hhea_ascender_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_descender_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_ascender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_line_gap_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_descender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_advance_width_max_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_line_gap_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uf_Word))}
}

hhea_min_left_side_bearing_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_advance_width_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_min_right_side_bearing_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_min_left_side_bearing_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_x_max_extent_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_min_right_side_bearing_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_caret_slope_rise_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_x_max_extent_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_caret_slope_run_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_caret_slope_rise_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_caret_offset_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_caret_slope_run_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_reserved1_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_caret_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_reserved2_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_reserved1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_reserved3_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_reserved2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_reserved4_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_reserved3_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_metric_data_format_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_reserved4_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_number_of_h_metrics_byte_range :: proc(self: ^Hhea) -> Range(int) {
	start := hhea_metric_data_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

#assert(HHEA_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

hhea_extended_min_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	return {0, hhea_extended_number_of_h_metrics_byte_range(self).end}
}

HHEA_EXTENDED_TAG :: font_types.Tag{'H', 'H', 'E', 'A'}

// impl(TopLevelTable)
hhea_extended_tag :: proc($T: typeid) -> font_types.Tag where T == Hhea_Extended {
	return HHEA_EXTENDED_TAG
}

// impl(FontRead)
hhea_extended_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Hhea_Extended {
	table_data := table_data_read(Hhea_Extended_Fixed_Header, data, HHEA_EXTENDED_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Hhea_Extended_Fixed_Header :: struct {
	version:                font_types.Big_Endian(font_types.Major_Minor),
	ascender:               font_types.Big_Endian(font_types.F_Word),
	descender:              font_types.Big_Endian(font_types.F_Word),
	line_gap:               font_types.Big_Endian(font_types.F_Word),
	advance_width_max:      font_types.Big_Endian(font_types.Uf_Word),
	min_left_side_bearing:  font_types.Big_Endian(font_types.F_Word),
	min_right_side_bearing: font_types.Big_Endian(font_types.F_Word),
	x_max_extent:           font_types.Big_Endian(font_types.F_Word),
	caret_slope_rise:       font_types.Big_Endian(i16),
	caret_slope_run:        font_types.Big_Endian(i16),
	caret_offset:           font_types.Big_Endian(i16),
	reserved1:              font_types.Big_Endian(i16),
	reserved2:              font_types.Big_Endian(i16),
	reserved3:              font_types.Big_Endian(i16),
	reserved4:              font_types.Big_Endian(i16),
	metric_data_format:     font_types.Big_Endian(i16),
	number_of_h_metrics:    font_types.Big_Endian(u32),
}

#assert(size_of(Hhea_Extended_Fixed_Header) <= HHEA_EXTENDED_MIN_SIZE)
#assert(align_of(Hhea_Extended_Fixed_Header) == 1)

// HHEA header table (ISO/IEC 14496-22:2026, 5.1.10).
Hhea_Extended :: struct {
	data: font_types.Table_Data(Hhea_Extended_Fixed_Header),
}

HHEA_EXTENDED_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.Uf_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(i16) +
	size_of(u32)

hhea_extended_version :: proc(self: ^Hhea_Extended) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

hhea_extended_ascender :: proc(self: ^Hhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ascender)
}

hhea_extended_descender :: proc(self: ^Hhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).descender)
}

hhea_extended_line_gap :: proc(self: ^Hhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).line_gap)
}

hhea_extended_advance_width_max :: proc(self: ^Hhea_Extended) -> font_types.Uf_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).advance_width_max)
}

hhea_extended_min_left_side_bearing :: proc(self: ^Hhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_left_side_bearing)
}

hhea_extended_min_right_side_bearing :: proc(self: ^Hhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_right_side_bearing)
}

hhea_extended_x_max_extent :: proc(self: ^Hhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_max_extent)
}

hhea_extended_caret_slope_rise :: proc(self: ^Hhea_Extended) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_slope_rise)
}

hhea_extended_caret_slope_run :: proc(self: ^Hhea_Extended) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_slope_run)
}

hhea_extended_caret_offset :: proc(self: ^Hhea_Extended) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_offset)
}

hhea_extended_metric_data_format :: proc(self: ^Hhea_Extended) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).metric_data_format)
}

// Number of long metric records in HMTX.
hhea_extended_number_of_h_metrics :: proc(self: ^Hhea_Extended) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).number_of_h_metrics)
}

hhea_extended_version_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

hhea_extended_ascender_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_extended_descender_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_ascender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_extended_line_gap_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_descender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_extended_advance_width_max_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_line_gap_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uf_Word))}
}

hhea_extended_min_left_side_bearing_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_advance_width_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_extended_min_right_side_bearing_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_min_left_side_bearing_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_extended_x_max_extent_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_min_right_side_bearing_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

hhea_extended_caret_slope_rise_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_x_max_extent_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_extended_caret_slope_run_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_caret_slope_rise_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_extended_caret_offset_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_caret_slope_run_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_extended_reserved1_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_caret_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_extended_reserved2_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_reserved1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_extended_reserved3_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_reserved2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_extended_reserved4_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_reserved3_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_extended_metric_data_format_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_reserved4_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

hhea_extended_number_of_h_metrics_byte_range :: proc(self: ^Hhea_Extended) -> Range(int) {
	start := hhea_extended_metric_data_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

#assert(HHEA_EXTENDED_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
