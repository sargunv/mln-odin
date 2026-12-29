package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

vhea_min_byte_range :: proc(self: ^Vhea) -> Range(int) {
	return {0, vhea_number_of_long_ver_metrics_byte_range(self).end}
}

// `vhea`
VHEA_TAG :: font_types.Tag{'v', 'h', 'e', 'a'}

// impl(TopLevelTable)
vhea_tag :: proc($T: typeid) -> font_types.Tag where T == Vhea {
	return VHEA_TAG
}

// impl(FontRead)
vhea_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Vhea {
	table_data := table_data_read(Vhea_Fixed_Header, data, VHEA_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Vhea_Fixed_Header :: struct {
	version:                    font_types.Big_Endian(font_types.Version16_Dot16),
	ascender:                   font_types.Big_Endian(font_types.F_Word),
	descender:                  font_types.Big_Endian(font_types.F_Word),
	line_gap:                   font_types.Big_Endian(font_types.F_Word),
	advance_height_max:         font_types.Big_Endian(font_types.Uf_Word),
	min_top_side_bearing:       font_types.Big_Endian(font_types.F_Word),
	min_bottom_side_bearing:    font_types.Big_Endian(font_types.F_Word),
	y_max_extent:               font_types.Big_Endian(font_types.F_Word),
	caret_slope_rise:           font_types.Big_Endian(i16),
	caret_slope_run:            font_types.Big_Endian(i16),
	caret_offset:               font_types.Big_Endian(i16),
	reserved1:                  font_types.Big_Endian(i16),
	reserved2:                  font_types.Big_Endian(i16),
	reserved3:                  font_types.Big_Endian(i16),
	reserved4:                  font_types.Big_Endian(i16),
	metric_data_format:         font_types.Big_Endian(i16),
	number_of_long_ver_metrics: font_types.Big_Endian(u16),
}

#assert(size_of(Vhea_Fixed_Header) <= VHEA_MIN_SIZE)
#assert(align_of(Vhea_Fixed_Header) == 1)

// The [vhea](https://docs.microsoft.com/en-us/typography/opentype/spec/vhea) Vertical Header Table
Vhea :: struct {
	data: font_types.Table_Data(Vhea_Fixed_Header),
}

VHEA_MIN_SIZE ::
	size_of(font_types.Version16_Dot16) +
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

// The major/minor version (1, 0 or 1, 1)
vhea_version :: proc(self: ^Vhea) -> font_types.Version16_Dot16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Typographic ascent.
vhea_ascender :: proc(self: ^Vhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ascender)
}

// Typographic descent.
vhea_descender :: proc(self: ^Vhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).descender)
}

// Typographic line gap. Negative LineGap values are treated as
// zero in some legacy platform implementations.
vhea_line_gap :: proc(self: ^Vhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).line_gap)
}

// Maximum advance height value in 'vmtx' table.
vhea_advance_height_max :: proc(self: ^Vhea) -> font_types.Uf_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).advance_height_max)
}

// Minimum top sidebearing value in 'vmtx' table for glyphs with
// contours (empty glyphs should be ignored).
vhea_min_top_side_bearing :: proc(self: ^Vhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_top_side_bearing)
}

// Minimum bottom sidebearing value
vhea_min_bottom_side_bearing :: proc(self: ^Vhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_bottom_side_bearing)
}

// Defined as max( tsb + (yMax-yMin)).
vhea_y_max_extent :: proc(self: ^Vhea) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_max_extent)
}

// Used to calculate the slope of the cursor (rise/run); 1 for
// vertical caret, 0 for horizontal.
vhea_caret_slope_rise :: proc(self: ^Vhea) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_slope_rise)
}

// 0 for vertical caret, 1 for horizontal.
vhea_caret_slope_run :: proc(self: ^Vhea) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_slope_run)
}

// The amount by which a slanted highlight on a glyph needs to be
// shifted to produce the best appearance. Set to 0 for
// non-slanted fonts
vhea_caret_offset :: proc(self: ^Vhea) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_offset)
}

// 0 for current format.
vhea_metric_data_format :: proc(self: ^Vhea) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).metric_data_format)
}

// Number of advance heights in the vertical metrics (`vmtx`) table.
vhea_number_of_long_ver_metrics :: proc(self: ^Vhea) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).number_of_long_ver_metrics)
}

vhea_version_byte_range :: proc(self: ^Vhea) -> Range(int) {
	return {0, size_of(font_types.Version16_Dot16)}
}

vhea_ascender_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_descender_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_ascender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_line_gap_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_descender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_advance_height_max_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_line_gap_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uf_Word))}
}

vhea_min_top_side_bearing_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_advance_height_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_min_bottom_side_bearing_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_min_top_side_bearing_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_y_max_extent_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_min_bottom_side_bearing_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_caret_slope_rise_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_y_max_extent_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_caret_slope_run_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_caret_slope_rise_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_caret_offset_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_caret_slope_run_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_reserved1_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_caret_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_reserved2_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_reserved1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_reserved3_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_reserved2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_reserved4_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_reserved3_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_metric_data_format_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_reserved4_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_number_of_long_ver_metrics_byte_range :: proc(self: ^Vhea) -> Range(int) {
	start := vhea_metric_data_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

#assert(VHEA_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

vhea_extended_min_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	return {0, vhea_extended_number_of_long_ver_metrics_byte_range(self).end}
}

// `VHEA`
VHEA_EXTENDED_TAG :: font_types.Tag{'V', 'H', 'E', 'A'}

// impl(TopLevelTable)
vhea_extended_tag :: proc($T: typeid) -> font_types.Tag where T == Vhea_Extended {
	return VHEA_EXTENDED_TAG
}

// impl(FontRead)
vhea_extended_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Vhea_Extended {
	table_data := table_data_read(Vhea_Extended_Fixed_Header, data, VHEA_EXTENDED_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Vhea_Extended_Fixed_Header :: struct {
	version:                    font_types.Big_Endian(font_types.Version16_Dot16),
	ascender:                   font_types.Big_Endian(font_types.F_Word),
	descender:                  font_types.Big_Endian(font_types.F_Word),
	line_gap:                   font_types.Big_Endian(font_types.F_Word),
	advance_height_max:         font_types.Big_Endian(font_types.F_Word),
	min_top_side_bearing:       font_types.Big_Endian(font_types.F_Word),
	min_bottom_side_bearing:    font_types.Big_Endian(font_types.F_Word),
	y_max_extent:               font_types.Big_Endian(font_types.F_Word),
	caret_slope_rise:           font_types.Big_Endian(i16),
	caret_slope_run:            font_types.Big_Endian(i16),
	caret_offset:               font_types.Big_Endian(i16),
	reserved1:                  font_types.Big_Endian(i16),
	reserved2:                  font_types.Big_Endian(i16),
	reserved3:                  font_types.Big_Endian(i16),
	reserved4:                  font_types.Big_Endian(i16),
	metric_data_format:         font_types.Big_Endian(i16),
	number_of_long_ver_metrics: font_types.Big_Endian(u32),
}

#assert(size_of(Vhea_Extended_Fixed_Header) <= VHEA_EXTENDED_MIN_SIZE)
#assert(align_of(Vhea_Extended_Fixed_Header) == 1)

// VHEA header table (ISO/IEC 14496-22:2026, 5.6.13).
Vhea_Extended :: struct {
	data: font_types.Table_Data(Vhea_Extended_Fixed_Header),
}

VHEA_EXTENDED_MIN_SIZE ::
	size_of(font_types.Version16_Dot16) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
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

vhea_extended_version :: proc(self: ^Vhea_Extended) -> font_types.Version16_Dot16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

vhea_extended_ascender :: proc(self: ^Vhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ascender)
}

vhea_extended_descender :: proc(self: ^Vhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).descender)
}

vhea_extended_line_gap :: proc(self: ^Vhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).line_gap)
}

vhea_extended_advance_height_max :: proc(self: ^Vhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).advance_height_max)
}

vhea_extended_min_top_side_bearing :: proc(self: ^Vhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_top_side_bearing)
}

vhea_extended_min_bottom_side_bearing :: proc(self: ^Vhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).min_bottom_side_bearing)
}

vhea_extended_y_max_extent :: proc(self: ^Vhea_Extended) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_max_extent)
}

vhea_extended_caret_slope_rise :: proc(self: ^Vhea_Extended) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_slope_rise)
}

vhea_extended_caret_slope_run :: proc(self: ^Vhea_Extended) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_slope_run)
}

vhea_extended_caret_offset :: proc(self: ^Vhea_Extended) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_offset)
}

vhea_extended_metric_data_format :: proc(self: ^Vhea_Extended) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).metric_data_format)
}

// Number of long metric records in VMTX.
vhea_extended_number_of_long_ver_metrics :: proc(self: ^Vhea_Extended) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).number_of_long_ver_metrics)
}

vhea_extended_version_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	return {0, size_of(font_types.Version16_Dot16)}
}

vhea_extended_ascender_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_extended_descender_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_ascender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_extended_line_gap_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_descender_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_extended_advance_height_max_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_line_gap_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_extended_min_top_side_bearing_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_advance_height_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_extended_min_bottom_side_bearing_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_min_top_side_bearing_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_extended_y_max_extent_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_min_bottom_side_bearing_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

vhea_extended_caret_slope_rise_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_y_max_extent_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_extended_caret_slope_run_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_caret_slope_rise_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_extended_caret_offset_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_caret_slope_run_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_extended_reserved1_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_caret_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_extended_reserved2_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_reserved1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_extended_reserved3_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_reserved2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_extended_reserved4_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_reserved3_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_extended_metric_data_format_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_reserved4_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vhea_extended_number_of_long_ver_metrics_byte_range :: proc(self: ^Vhea_Extended) -> Range(int) {
	start := vhea_extended_metric_data_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

#assert(VHEA_EXTENDED_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
