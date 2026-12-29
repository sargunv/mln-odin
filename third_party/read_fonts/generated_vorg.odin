package mln_third_party_read_fonts

import "base:intrinsics"
import "core:slice"
import font_types "mln:third_party/font_types"

vorg_min_byte_range :: proc(self: ^Vorg) -> Range(int) {
	return {0, vorg_vert_origin_y_metrics_byte_range(self).end}
}

vorg_min_table_bytes :: proc(self: ^Vorg) -> []u8 {
	data, _ := font_data_slice(vorg_offset_data(self), vorg_min_byte_range(self))
	return data.bytes
}

// `VORG`
VORG_TAG :: font_types.Tag{'V', 'O', 'R', 'G'}

// impl(TopLevelTable)
vorg_tag :: proc($T: typeid) -> font_types.Tag where T == Vorg {
	return VORG_TAG
}

// impl(FontRead)
vorg_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Vorg {
	table_data := table_data_read(Vorg_Fixed_Header, data, VORG_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Vorg_Fixed_Header :: struct {
	version:                   font_types.Big_Endian(font_types.Major_Minor),
	default_vert_origin_y:     font_types.Big_Endian(i16),
	num_vert_origin_y_metrics: font_types.Big_Endian(u16),
}

#assert(size_of(Vorg_Fixed_Header) <= VORG_MIN_SIZE)
#assert(align_of(Vorg_Fixed_Header) == 1)

// The [VORG (Vertical Origin)](https://docs.microsoft.com/en-us/typography/opentype/spec/vorg) table.
Vorg :: struct {
	data: font_types.Table_Data(Vorg_Fixed_Header),
}

VORG_MIN_SIZE :: size_of(font_types.Major_Minor) + size_of(i16) + size_of(u16)

// The table's data, from whose start its offsets count.
vorg_offset_data :: #force_inline proc(self: ^Vorg) -> Font_Data {
	return {self.data.data}
}

// Major/minor version number. Set to 1.0.
vorg_version :: proc(self: ^Vorg) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The y coordinate of a glyph’s vertical origin, in the font’s design
// coordinate system, to be used if no entry is present for the glyph
// in the vertOriginYMetrics array.
vorg_default_vert_origin_y :: proc(self: ^Vorg) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).default_vert_origin_y)
}

// Number of elements in the vertOriginYMetrics array.
vorg_num_vert_origin_y_metrics :: proc(self: ^Vorg) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_vert_origin_y_metrics)
}

// Array of VertOriginYMetrics records, sorted by glyph ID.
vorg_vert_origin_y_metrics :: proc(self: ^Vorg) -> []Vert_Origin_Y_Metrics {
	range := vorg_vert_origin_y_metrics_byte_range(self)
	return font_data_read_array(vorg_offset_data(self), Vert_Origin_Y_Metrics, range) or_else nil
}

vorg_version_byte_range :: proc(self: ^Vorg) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

vorg_default_vert_origin_y_byte_range :: proc(self: ^Vorg) -> Range(int) {
	start := vorg_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

vorg_num_vert_origin_y_metrics_byte_range :: proc(self: ^Vorg) -> Range(int) {
	start := vorg_default_vert_origin_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

vorg_vert_origin_y_metrics_byte_range :: proc(self: ^Vorg) -> Range(int) {
	num_vert_origin_y_metrics := vorg_num_vert_origin_y_metrics(self)
	start := vorg_num_vert_origin_y_metrics_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(num_vert_origin_y_metrics), size_of(Vert_Origin_Y_Metrics)),
	)
	return {start, end}
}

#assert(VORG_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Vertical origin Y metrics record.
//
// Order with `vert_origin_y_metrics_cmp`.
Vert_Origin_Y_Metrics :: struct {
	// Glyph index.
	glyph_index:   font_types.Big_Endian(font_types.Glyph_Id16),
	// Y coordinate, in the font’s design coordinate system, of the glyph’s vertical origin.
	vert_origin_y: font_types.Big_Endian(i16),
}

#assert(size_of(Vert_Origin_Y_Metrics) == size_of(font_types.Glyph_Id16) + size_of(i16))
#assert(align_of(Vert_Origin_Y_Metrics) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Vert_Origin_Y_Metrics))

// Glyph index.
vert_origin_y_metrics_glyph_index :: proc(self: Vert_Origin_Y_Metrics) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.glyph_index)
}

// Y coordinate, in the font’s design coordinate system, of the glyph’s vertical origin.
vert_origin_y_metrics_vert_origin_y :: proc(self: Vert_Origin_Y_Metrics) -> i16 {
	return font_types.big_endian_get(self.vert_origin_y)
}

// Compares the fields in declaration order.
vert_origin_y_metrics_cmp :: proc(a, b: Vert_Origin_Y_Metrics) -> slice.Ordering {
	if o := font_types.big_endian_cmp(a.glyph_index, b.glyph_index); o != .Equal {
		return o
	}
	return font_types.big_endian_cmp(a.vert_origin_y, b.vert_origin_y)
}
