package mln_third_party_read_fonts

import "base:intrinsics"
import "core:strings"
import font_types "mln:third_party/font_types"

// [BitmapSize](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#bitmapsize-record) record.
Bitmap_Size :: struct {
	// Offset to IndexSubtableList, from beginning of EBLC/CBLC.
	index_subtable_list_offset: font_types.Big_Endian(u32),
	// Total size in bytes of the IndexSubtableList including its array of IndexSubtables.
	index_subtable_list_size:   font_types.Big_Endian(u32),
	// Number of IndexSubtables in the IndexSubtableList.
	number_of_index_subtables:  font_types.Big_Endian(u32),
	// Not used; set to 0.
	color_ref:                  font_types.Big_Endian(u32),
	// Line metrics for text rendered horizontally.
	hori:                       Sbit_Line_Metrics,
	// Line metrics for text rendered vertically.
	vert:                       Sbit_Line_Metrics,
	// Lowest glyph index for this size.
	start_glyph_index:          font_types.Big_Endian(font_types.Glyph_Id16),
	// Highest glyph index for this size.
	end_glyph_index:            font_types.Big_Endian(font_types.Glyph_Id16),
	// Horizontal pixels per em.
	ppem_x:                     u8,
	// Vertical pixels per em.
	ppem_y:                     u8,
	// The Microsoft rasterizer v.1.7 or greater supports the following
	// bitDepth values, as described below: 1, 2, 4, and 8 (and 32 for CBLC).
	bit_depth:                  u8,
	// Vertical or horizontal. `Big_Endian`'s procs cannot read this type
	// (see `bitmap_flags_from_raw`): use `bitmap_size_flags`.
	flags:                      font_types.Big_Endian(Bitmap_Flags),
}

#assert(
	size_of(Bitmap_Size) ==
	size_of(u32) +
		size_of(u32) +
		size_of(u32) +
		size_of(u32) +
		size_of(Sbit_Line_Metrics) +
		size_of(Sbit_Line_Metrics) +
		size_of(font_types.Glyph_Id16) +
		size_of(font_types.Glyph_Id16) +
		size_of(u8) +
		size_of(u8) +
		size_of(u8) +
		size_of(Bitmap_Flags),
)
#assert(align_of(Bitmap_Size) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Bitmap_Size))

// Offset to IndexSubtableList, from beginning of EBLC/CBLC.
bitmap_size_index_subtable_list_offset :: proc(self: ^Bitmap_Size) -> u32 {
	return font_types.big_endian_get(self.index_subtable_list_offset)
}

// Total size in bytes of the IndexSubtableList including its array of IndexSubtables.
bitmap_size_index_subtable_list_size :: proc(self: ^Bitmap_Size) -> u32 {
	return font_types.big_endian_get(self.index_subtable_list_size)
}

// Number of IndexSubtables in the IndexSubtableList.
bitmap_size_number_of_index_subtables :: proc(self: ^Bitmap_Size) -> u32 {
	return font_types.big_endian_get(self.number_of_index_subtables)
}

// Not used; set to 0.
bitmap_size_color_ref :: proc(self: ^Bitmap_Size) -> u32 {
	return font_types.big_endian_get(self.color_ref)
}

// Lowest glyph index for this size.
bitmap_size_start_glyph_index :: proc(self: ^Bitmap_Size) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.start_glyph_index)
}

// Highest glyph index for this size.
bitmap_size_end_glyph_index :: proc(self: ^Bitmap_Size) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.end_glyph_index)
}

// Vertical or horizontal.
bitmap_size_flags :: proc(self: ^Bitmap_Size) -> Bitmap_Flags {
	return bitmap_flags_from_raw(Bitmap_Flags, self.flags.raw)
}

// [SbitLineMetrics](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#sbitlinemetrics-record) record.
Sbit_Line_Metrics :: struct {
	ascender:                font_types.Big_Endian(i8),
	descender:               font_types.Big_Endian(i8),
	width_max:               u8,
	caret_slope_numerator:   font_types.Big_Endian(i8),
	caret_slope_denominator: u8,
	caret_offset:            font_types.Big_Endian(i8),
	min_origin_sb:           font_types.Big_Endian(i8),
	min_advance_sb:          font_types.Big_Endian(i8),
	max_before_bl:           font_types.Big_Endian(i8),
	min_after_bl:            font_types.Big_Endian(i8),
	pad1:                    font_types.Big_Endian(i8),
	pad2:                    font_types.Big_Endian(i8),
}

#assert(
	size_of(Sbit_Line_Metrics) ==
	size_of(i8) +
		size_of(i8) +
		size_of(u8) +
		size_of(i8) +
		size_of(u8) +
		size_of(i8) +
		size_of(i8) +
		size_of(i8) +
		size_of(i8) +
		size_of(i8) +
		size_of(i8) +
		size_of(i8),
)
#assert(align_of(Sbit_Line_Metrics) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Sbit_Line_Metrics))

sbit_line_metrics_ascender :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.ascender)
}

sbit_line_metrics_descender :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.descender)
}

sbit_line_metrics_caret_slope_numerator :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.caret_slope_numerator)
}

sbit_line_metrics_caret_offset :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.caret_offset)
}

sbit_line_metrics_min_origin_sb :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.min_origin_sb)
}

sbit_line_metrics_min_advance_sb :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.min_advance_sb)
}

sbit_line_metrics_max_before_bl :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.max_before_bl)
}

sbit_line_metrics_min_after_bl :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.min_after_bl)
}

sbit_line_metrics_pad1 :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.pad1)
}

sbit_line_metrics_pad2 :: proc(self: Sbit_Line_Metrics) -> i8 {
	return font_types.big_endian_get(self.pad2)
}

// [Bitmap flags](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#bitmap-flags).
//
// A value read from a font holds only the defined bits (`bitmap_flags_from_bits_truncate`).
Bitmap_Flags :: bit_set[Bitmap_Flags_Flag;u8]

// The flags of `Bitmap_Flags`, at their bit positions.
Bitmap_Flags_Flag :: enum u8 {
	// Horizontal
	Horizontal_Metrics = 0,
	// Vertical
	Vertical_Metrics   = 1,
}

BITMAP_FLAGS_ALL :: Bitmap_Flags{.Horizontal_Metrics, .Vertical_Metrics}

// The defined flags of `bits_`; its other bits are dropped.
bitmap_flags_from_bits_truncate :: proc "contextless" (bits_: u8) -> Bitmap_Flags {
	return transmute(Bitmap_Flags)(bits_ & transmute(u8)BITMAP_FLAGS_ALL)
}

// Writes the names of the flags in `self`, joined by ` | `, or `(empty)`.
bitmap_flags_debug_format :: proc(b: ^strings.Builder, self: Bitmap_Flags) {
	@(static, rodata)
	members := [?]Bitmap_Flags_Member {
		{"HORIZONTAL_METRICS", Bitmap_Flags{.Horizontal_Metrics}},
		{"VERTICAL_METRICS", Bitmap_Flags{.Vertical_Metrics}},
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
Bitmap_Flags_Member :: struct {
	name:  string,
	value: Bitmap_Flags,
}

bitmap_flags_from_raw :: proc($T: typeid, raw: [1]u8) -> T where T == Bitmap_Flags {
	t := font_types.u8_from_raw(u8, raw)
	return bitmap_flags_from_bits_truncate(t)
}

// [BigGlyphMetrics](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#bigglyphmetrics) record.
Big_Glyph_Metrics :: struct {
	// Number of rows of data.
	height:         u8,
	// Number of columns of data.
	width:          u8,
	// Distance in pixels from the horizontal origin to the left edge of the bitmap.
	hori_bearing_x: font_types.Big_Endian(i8),
	// Distance in pixels from the horizontal origin to the top edge of the bitmap.
	hori_bearing_y: font_types.Big_Endian(i8),
	// Horizontal advance width in pixels.
	hori_advance:   u8,
	// Distance in pixels from the vertical origin to the left edge of the bitmap.
	vert_bearing_x: font_types.Big_Endian(i8),
	// Distance in pixels from the vertical origin to the top edge of the bitmap.
	vert_bearing_y: font_types.Big_Endian(i8),
	// Vertical advance width in pixels.
	vert_advance:   u8,
}

#assert(
	size_of(Big_Glyph_Metrics) ==
	size_of(u8) + size_of(u8) + size_of(i8) + size_of(i8) + size_of(u8) + size_of(i8) + size_of(i8) + size_of(u8),
)
#assert(align_of(Big_Glyph_Metrics) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Big_Glyph_Metrics))

// Distance in pixels from the horizontal origin to the left edge of the bitmap.
big_glyph_metrics_hori_bearing_x :: proc(self: Big_Glyph_Metrics) -> i8 {
	return font_types.big_endian_get(self.hori_bearing_x)
}

// Distance in pixels from the horizontal origin to the top edge of the bitmap.
big_glyph_metrics_hori_bearing_y :: proc(self: Big_Glyph_Metrics) -> i8 {
	return font_types.big_endian_get(self.hori_bearing_y)
}

// Distance in pixels from the vertical origin to the left edge of the bitmap.
big_glyph_metrics_vert_bearing_x :: proc(self: Big_Glyph_Metrics) -> i8 {
	return font_types.big_endian_get(self.vert_bearing_x)
}

// Distance in pixels from the vertical origin to the top edge of the bitmap.
big_glyph_metrics_vert_bearing_y :: proc(self: Big_Glyph_Metrics) -> i8 {
	return font_types.big_endian_get(self.vert_bearing_y)
}

// [SmallGlyphMetrics](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#smallglyphmetrics) record.
Small_Glyph_Metrics :: struct {
	// Number of rows of data.
	height:    u8,
	// Number of columns of data.
	width:     u8,
	// Distance in pixels from the horizontal origin to the left edge of the bitmap (for horizontal text); or distance in pixels from the vertical origin to the top edge of the bitmap (for vertical text).
	bearing_x: font_types.Big_Endian(i8),
	// Distance in pixels from the horizontal origin to the top edge of the bitmap (for horizontal text); or distance in pixels from the vertical origin to the left edge of the bitmap (for vertical text).
	bearing_y: font_types.Big_Endian(i8),
	// Horizontal or vertical advance width in pixels.
	advance:   u8,
}

#assert(size_of(Small_Glyph_Metrics) == size_of(u8) + size_of(u8) + size_of(i8) + size_of(i8) + size_of(u8))
#assert(align_of(Small_Glyph_Metrics) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Small_Glyph_Metrics))

// Distance in pixels from the horizontal origin to the left edge of the bitmap (for horizontal text); or distance in pixels from the vertical origin to the top edge of the bitmap (for vertical text).
small_glyph_metrics_bearing_x :: proc(self: Small_Glyph_Metrics) -> i8 {
	return font_types.big_endian_get(self.bearing_x)
}

// Distance in pixels from the horizontal origin to the top edge of the bitmap (for horizontal text); or distance in pixels from the vertical origin to the left edge of the bitmap (for vertical text).
small_glyph_metrics_bearing_y :: proc(self: Small_Glyph_Metrics) -> i8 {
	return font_types.big_endian_get(self.bearing_y)
}

index_subtable_list_min_byte_range :: proc(self: ^Index_Subtable_List) -> Range(int) {
	return {0, index_subtable_list_index_subtable_records_byte_range(self).end}
}

index_subtable_list_min_table_bytes :: proc(self: ^Index_Subtable_List) -> []u8 {
	data, _ := font_data_slice(index_subtable_list_offset_data(self), index_subtable_list_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
index_subtable_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u32,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Index_Subtable_List {
	table_data := table_data_read(Index_Subtable_List_Fixed_Header, data, INDEX_SUBTABLE_LIST_MIN_SIZE) or_return
	return {data = table_data, number_of_index_subtables = args}, nil
}

index_subtable_list_read :: proc(
	data: Font_Data,
	number_of_index_subtables: u32,
) -> (
	value: Index_Subtable_List,
	err: Read_Error,
) {
	return index_subtable_list_read_with_args(Index_Subtable_List, data, number_of_index_subtables)
}

// The fields at the start of the table, which are read directly.
Index_Subtable_List_Fixed_Header :: struct {}

#assert(size_of(Index_Subtable_List_Fixed_Header) <= INDEX_SUBTABLE_LIST_MIN_SIZE)
#assert(align_of(Index_Subtable_List_Fixed_Header) == 1)

// [IndexSubtableList](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#indexsubtablelist) table.
Index_Subtable_List :: struct {
	data:                      font_types.Table_Data(Index_Subtable_List_Fixed_Header),
	number_of_index_subtables: u32,
}

INDEX_SUBTABLE_LIST_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
index_subtable_list_offset_data :: #force_inline proc(self: ^Index_Subtable_List) -> Font_Data {
	return {self.data.data}
}

// Array of IndexSubtableRecords.
index_subtable_list_index_subtable_records :: proc(self: ^Index_Subtable_List) -> []Index_Subtable_Record {
	range := index_subtable_list_index_subtable_records_byte_range(self)
	return font_data_read_array(index_subtable_list_offset_data(self), Index_Subtable_Record, range) or_else nil
}

index_subtable_list_index_subtable_records_byte_range :: proc(self: ^Index_Subtable_List) -> Range(int) {
	number_of_index_subtables := self.number_of_index_subtables
	start := 0
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(number_of_index_subtables), size_of(Index_Subtable_Record)),
	)
	return {start, end}
}

#assert(INDEX_SUBTABLE_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

Index_Subtable_Record :: struct {
	// First glyph ID of this range.
	first_glyph_index:     font_types.Big_Endian(font_types.Glyph_Id16),
	// Last glyph ID of this range (inclusive).
	last_glyph_index:      font_types.Big_Endian(font_types.Glyph_Id16),
	// Offset to an IndexSubtable from the start of the IndexSubtableList.
	index_subtable_offset: font_types.Big_Endian(font_types.Offset32),
}

#assert(
	size_of(Index_Subtable_Record) ==
	size_of(font_types.Glyph_Id16) + size_of(font_types.Glyph_Id16) + size_of(font_types.Offset32),
)
#assert(align_of(Index_Subtable_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Index_Subtable_Record))

// First glyph ID of this range.
index_subtable_record_first_glyph_index :: proc(self: Index_Subtable_Record) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.first_glyph_index)
}

// Last glyph ID of this range (inclusive).
index_subtable_record_last_glyph_index :: proc(self: Index_Subtable_Record) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.last_glyph_index)
}

// Offset to an IndexSubtable from the start of the IndexSubtableList.
index_subtable_record_index_subtable_offset :: proc(self: Index_Subtable_Record) -> font_types.Offset32 {
	return font_types.big_endian_get(self.index_subtable_offset)
}

// Offset to an IndexSubtable from the start of the IndexSubtableList.
//
// `data` is the parent table's `offset_data`.
index_subtable_record_index_subtable :: proc(
	self: Index_Subtable_Record,
	data: Font_Data,
) -> (
	value: Index_Subtable,
	err: Read_Error,
) {
	return offset_resolve_with_args(
		index_subtable_record_index_subtable_offset(self),
		Index_Subtable,
		data,
		Index_Subtable_Args {
			index_subtable_record_last_glyph_index(self),
			index_subtable_record_first_glyph_index(self),
		},
	)
}

// What reading an `Index_Subtable`, `Index_Subtable1` or `Index_Subtable3` needs
// from the record that points at it.
Index_Subtable_Args :: struct {
	last_glyph_index:  font_types.Glyph_Id16,
	first_glyph_index: font_types.Glyph_Id16,
}

INDEX_SUBTABLE1_FORMAT :: u16(1)

index_subtable1_min_byte_range :: proc(self: ^Index_Subtable1) -> Range(int) {
	return {0, index_subtable1_sbit_offsets_byte_range(self).end}
}

index_subtable1_min_table_bytes :: proc(self: ^Index_Subtable1) -> []u8 {
	data, _ := font_data_slice(index_subtable1_offset_data(self), index_subtable1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
index_subtable1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Index_Subtable_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Index_Subtable1 {
	table_data := table_data_read(Index_Subtable1_Fixed_Header, data, INDEX_SUBTABLE1_MIN_SIZE) or_return
	return {data = table_data, last_glyph_index = args.last_glyph_index, first_glyph_index = args.first_glyph_index},
		nil
}

// The fields at the start of the table, which are read directly.
Index_Subtable1_Fixed_Header :: struct {
	index_format:      font_types.Big_Endian(u16),
	image_format:      font_types.Big_Endian(u16),
	image_data_offset: font_types.Big_Endian(u32),
}

#assert(size_of(Index_Subtable1_Fixed_Header) <= INDEX_SUBTABLE1_MIN_SIZE)
#assert(align_of(Index_Subtable1_Fixed_Header) == 1)

// [IndexSubTable1](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#indexsubtable1-variable-metrics-glyphs-with-4-byte-offsets): variable-metrics glyphs with 4-byte offsets.
Index_Subtable1 :: struct {
	data:              font_types.Table_Data(Index_Subtable1_Fixed_Header),
	last_glyph_index:  font_types.Glyph_Id16,
	first_glyph_index: font_types.Glyph_Id16,
}

INDEX_SUBTABLE1_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
index_subtable1_offset_data :: #force_inline proc(self: ^Index_Subtable1) -> Font_Data {
	return {self.data.data}
}

// Format of this IndexSubTable.
index_subtable1_index_format :: proc(self: ^Index_Subtable1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).index_format)
}

// Format of EBDT image data.
index_subtable1_image_format :: proc(self: ^Index_Subtable1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_format)
}

// Offset to image data in EBDT table.
index_subtable1_image_data_offset :: proc(self: ^Index_Subtable1) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_data_offset)
}

index_subtable1_sbit_offsets :: proc(self: ^Index_Subtable1) -> []font_types.Big_Endian(u32) {
	range := index_subtable1_sbit_offsets_byte_range(self)
	return font_data_read_array(index_subtable1_offset_data(self), font_types.Big_Endian(u32), range) or_else nil
}

index_subtable1_index_format_byte_range :: proc(self: ^Index_Subtable1) -> Range(int) {
	return {0, size_of(u16)}
}

index_subtable1_image_format_byte_range :: proc(self: ^Index_Subtable1) -> Range(int) {
	start := index_subtable1_index_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

index_subtable1_image_data_offset_byte_range :: proc(self: ^Index_Subtable1) -> Range(int) {
	start := index_subtable1_image_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable1_sbit_offsets_byte_range :: proc(self: ^Index_Subtable1) -> Range(int) {
	last_glyph_index := self.last_glyph_index
	first_glyph_index := self.first_glyph_index
	start := index_subtable1_image_data_offset_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_subtract_add_two(last_glyph_index, first_glyph_index), size_of(u32)),
	)
	return {start, end}
}

#assert(INDEX_SUBTABLE1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

INDEX_SUBTABLE2_FORMAT :: u16(2)

index_subtable2_min_byte_range :: proc(self: ^Index_Subtable2) -> Range(int) {
	return {0, index_subtable2_big_metrics_byte_range(self).end}
}

index_subtable2_min_table_bytes :: proc(self: ^Index_Subtable2) -> []u8 {
	data, _ := font_data_slice(index_subtable2_offset_data(self), index_subtable2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
index_subtable2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Index_Subtable2 {
	table_data := table_data_read(Index_Subtable2_Fixed_Header, data, INDEX_SUBTABLE2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Index_Subtable2_Fixed_Header :: struct {
	index_format:      font_types.Big_Endian(u16),
	image_format:      font_types.Big_Endian(u16),
	image_data_offset: font_types.Big_Endian(u32),
	image_size:        font_types.Big_Endian(u32),
	big_metrics:       Big_Glyph_Metrics,
}

#assert(size_of(Index_Subtable2_Fixed_Header) <= INDEX_SUBTABLE2_MIN_SIZE)
#assert(align_of(Index_Subtable2_Fixed_Header) == 1)

// [IndexSubTable2](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#indexsubtable2-all-glyphs-have-identical-metrics): all glyphs have identical metrics.
Index_Subtable2 :: struct {
	data: font_types.Table_Data(Index_Subtable2_Fixed_Header),
}

INDEX_SUBTABLE2_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32) + size_of(Big_Glyph_Metrics)

// The table's data, from whose start its offsets count.
index_subtable2_offset_data :: #force_inline proc(self: ^Index_Subtable2) -> Font_Data {
	return {self.data.data}
}

// Format of this IndexSubTable.
index_subtable2_index_format :: proc(self: ^Index_Subtable2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).index_format)
}

// Format of EBDT image data.
index_subtable2_image_format :: proc(self: ^Index_Subtable2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_format)
}

// Offset to image data in EBDT table.
index_subtable2_image_data_offset :: proc(self: ^Index_Subtable2) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_data_offset)
}

// All the glyphs are of the same size.
index_subtable2_image_size :: proc(self: ^Index_Subtable2) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_size)
}

// All glyphs have the same metrics; glyph data may be compressed, byte-aligned, or bit-aligned.
index_subtable2_big_metrics :: proc(self: ^Index_Subtable2) -> ^Big_Glyph_Metrics {
	return &font_types.table_data_header(self.data).big_metrics
}

index_subtable2_index_format_byte_range :: proc(self: ^Index_Subtable2) -> Range(int) {
	return {0, size_of(u16)}
}

index_subtable2_image_format_byte_range :: proc(self: ^Index_Subtable2) -> Range(int) {
	start := index_subtable2_index_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

index_subtable2_image_data_offset_byte_range :: proc(self: ^Index_Subtable2) -> Range(int) {
	start := index_subtable2_image_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable2_image_size_byte_range :: proc(self: ^Index_Subtable2) -> Range(int) {
	start := index_subtable2_image_data_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable2_big_metrics_byte_range :: proc(self: ^Index_Subtable2) -> Range(int) {
	start := index_subtable2_image_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Big_Glyph_Metrics))}
}

INDEX_SUBTABLE3_FORMAT :: u16(3)

index_subtable3_min_byte_range :: proc(self: ^Index_Subtable3) -> Range(int) {
	return {0, index_subtable3_sbit_offsets_byte_range(self).end}
}

index_subtable3_min_table_bytes :: proc(self: ^Index_Subtable3) -> []u8 {
	data, _ := font_data_slice(index_subtable3_offset_data(self), index_subtable3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
index_subtable3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Index_Subtable_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Index_Subtable3 {
	table_data := table_data_read(Index_Subtable3_Fixed_Header, data, INDEX_SUBTABLE3_MIN_SIZE) or_return
	return {data = table_data, last_glyph_index = args.last_glyph_index, first_glyph_index = args.first_glyph_index},
		nil
}

// The fields at the start of the table, which are read directly.
Index_Subtable3_Fixed_Header :: struct {
	index_format:      font_types.Big_Endian(u16),
	image_format:      font_types.Big_Endian(u16),
	image_data_offset: font_types.Big_Endian(u32),
}

#assert(size_of(Index_Subtable3_Fixed_Header) <= INDEX_SUBTABLE3_MIN_SIZE)
#assert(align_of(Index_Subtable3_Fixed_Header) == 1)

// [IndexSubTable3](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#indexsubtable3-variable-metrics-glyphs-with-2-byte-offsets): variable-metrics glyphs with 2-byte offsets.
Index_Subtable3 :: struct {
	data:              font_types.Table_Data(Index_Subtable3_Fixed_Header),
	last_glyph_index:  font_types.Glyph_Id16,
	first_glyph_index: font_types.Glyph_Id16,
}

INDEX_SUBTABLE3_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
index_subtable3_offset_data :: #force_inline proc(self: ^Index_Subtable3) -> Font_Data {
	return {self.data.data}
}

// Format of this IndexSubTable.
index_subtable3_index_format :: proc(self: ^Index_Subtable3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).index_format)
}

// Format of EBDT image data.
index_subtable3_image_format :: proc(self: ^Index_Subtable3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_format)
}

// Offset to image data in EBDT table.
index_subtable3_image_data_offset :: proc(self: ^Index_Subtable3) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_data_offset)
}

index_subtable3_sbit_offsets :: proc(self: ^Index_Subtable3) -> []font_types.Big_Endian(u16) {
	range := index_subtable3_sbit_offsets_byte_range(self)
	return font_data_read_array(index_subtable3_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

index_subtable3_index_format_byte_range :: proc(self: ^Index_Subtable3) -> Range(int) {
	return {0, size_of(u16)}
}

index_subtable3_image_format_byte_range :: proc(self: ^Index_Subtable3) -> Range(int) {
	start := index_subtable3_index_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

index_subtable3_image_data_offset_byte_range :: proc(self: ^Index_Subtable3) -> Range(int) {
	start := index_subtable3_image_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable3_sbit_offsets_byte_range :: proc(self: ^Index_Subtable3) -> Range(int) {
	last_glyph_index := self.last_glyph_index
	first_glyph_index := self.first_glyph_index
	start := index_subtable3_image_data_offset_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_subtract_add_two(last_glyph_index, first_glyph_index), size_of(u16)),
	)
	return {start, end}
}

INDEX_SUBTABLE4_FORMAT :: u16(4)

index_subtable4_min_byte_range :: proc(self: ^Index_Subtable4) -> Range(int) {
	return {0, index_subtable4_glyph_array_byte_range(self).end}
}

index_subtable4_min_table_bytes :: proc(self: ^Index_Subtable4) -> []u8 {
	data, _ := font_data_slice(index_subtable4_offset_data(self), index_subtable4_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
index_subtable4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Index_Subtable4 {
	table_data := table_data_read(Index_Subtable4_Fixed_Header, data, INDEX_SUBTABLE4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Index_Subtable4_Fixed_Header :: struct {
	index_format:      font_types.Big_Endian(u16),
	image_format:      font_types.Big_Endian(u16),
	image_data_offset: font_types.Big_Endian(u32),
	num_glyphs:        font_types.Big_Endian(u32),
}

#assert(size_of(Index_Subtable4_Fixed_Header) <= INDEX_SUBTABLE4_MIN_SIZE)
#assert(align_of(Index_Subtable4_Fixed_Header) == 1)

// [IndexSubTable4](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#indexsubtable3-variable-metrics-glyphs-with-2-byte-offsets): variable-metrics glyphs with sparse glyph codes.
Index_Subtable4 :: struct {
	data: font_types.Table_Data(Index_Subtable4_Fixed_Header),
}

INDEX_SUBTABLE4_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
index_subtable4_offset_data :: #force_inline proc(self: ^Index_Subtable4) -> Font_Data {
	return {self.data.data}
}

// Format of this IndexSubTable.
index_subtable4_index_format :: proc(self: ^Index_Subtable4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).index_format)
}

// Format of EBDT image data.
index_subtable4_image_format :: proc(self: ^Index_Subtable4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_format)
}

// Offset to image data in EBDT table.
index_subtable4_image_data_offset :: proc(self: ^Index_Subtable4) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_data_offset)
}

// Array length.
index_subtable4_num_glyphs :: proc(self: ^Index_Subtable4) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_glyphs)
}

// One per glyph.
index_subtable4_glyph_array :: proc(self: ^Index_Subtable4) -> []Glyph_Id_Offset_Pair {
	range := index_subtable4_glyph_array_byte_range(self)
	return font_data_read_array(index_subtable4_offset_data(self), Glyph_Id_Offset_Pair, range) or_else nil
}

index_subtable4_index_format_byte_range :: proc(self: ^Index_Subtable4) -> Range(int) {
	return {0, size_of(u16)}
}

index_subtable4_image_format_byte_range :: proc(self: ^Index_Subtable4) -> Range(int) {
	start := index_subtable4_index_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

index_subtable4_image_data_offset_byte_range :: proc(self: ^Index_Subtable4) -> Range(int) {
	start := index_subtable4_image_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable4_num_glyphs_byte_range :: proc(self: ^Index_Subtable4) -> Range(int) {
	start := index_subtable4_image_data_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable4_glyph_array_byte_range :: proc(self: ^Index_Subtable4) -> Range(int) {
	num_glyphs := index_subtable4_num_glyphs(self)
	start := index_subtable4_num_glyphs_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_add(num_glyphs, int(1)), size_of(Glyph_Id_Offset_Pair)),
	)
	return {start, end}
}

// [GlyphIdOffsetPair](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#glyphidoffsetpair-record) record.
Glyph_Id_Offset_Pair :: struct {
	// Glyph ID of glyph present.
	glyph_id:    font_types.Big_Endian(font_types.Glyph_Id16),
	// Location in EBDT.
	sbit_offset: font_types.Big_Endian(u16),
}

#assert(size_of(Glyph_Id_Offset_Pair) == size_of(font_types.Glyph_Id16) + size_of(u16))
#assert(align_of(Glyph_Id_Offset_Pair) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Glyph_Id_Offset_Pair))

// Glyph ID of glyph present.
glyph_id_offset_pair_glyph_id :: proc(self: Glyph_Id_Offset_Pair) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.glyph_id)
}

// Location in EBDT.
glyph_id_offset_pair_sbit_offset :: proc(self: Glyph_Id_Offset_Pair) -> u16 {
	return font_types.big_endian_get(self.sbit_offset)
}

INDEX_SUBTABLE5_FORMAT :: u16(5)

index_subtable5_min_byte_range :: proc(self: ^Index_Subtable5) -> Range(int) {
	return {0, index_subtable5_glyph_array_byte_range(self).end}
}

index_subtable5_min_table_bytes :: proc(self: ^Index_Subtable5) -> []u8 {
	data, _ := font_data_slice(index_subtable5_offset_data(self), index_subtable5_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
index_subtable5_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Index_Subtable5 {
	table_data := table_data_read(Index_Subtable5_Fixed_Header, data, INDEX_SUBTABLE5_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Index_Subtable5_Fixed_Header :: struct {
	index_format:      font_types.Big_Endian(u16),
	image_format:      font_types.Big_Endian(u16),
	image_data_offset: font_types.Big_Endian(u32),
	image_size:        font_types.Big_Endian(u32),
	big_metrics:       Big_Glyph_Metrics,
	num_glyphs:        font_types.Big_Endian(u32),
}

#assert(size_of(Index_Subtable5_Fixed_Header) <= INDEX_SUBTABLE5_MIN_SIZE)
#assert(align_of(Index_Subtable5_Fixed_Header) == 1)

// [IndexSubTable5](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#indexsubtable5-constant-metrics-glyphs-with-sparse-glyph-codes): constant-metrics glyphs with sparse glyph codes
Index_Subtable5 :: struct {
	data: font_types.Table_Data(Index_Subtable5_Fixed_Header),
}

INDEX_SUBTABLE5_MIN_SIZE ::
	size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32) + size_of(Big_Glyph_Metrics) + size_of(u32)

// The table's data, from whose start its offsets count.
index_subtable5_offset_data :: #force_inline proc(self: ^Index_Subtable5) -> Font_Data {
	return {self.data.data}
}

// Format of this IndexSubTable.
index_subtable5_index_format :: proc(self: ^Index_Subtable5) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).index_format)
}

// Format of EBDT image data.
index_subtable5_image_format :: proc(self: ^Index_Subtable5) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_format)
}

// Offset to image data in EBDT table.
index_subtable5_image_data_offset :: proc(self: ^Index_Subtable5) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_data_offset)
}

// All glyphs have the same data size.
index_subtable5_image_size :: proc(self: ^Index_Subtable5) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).image_size)
}

// All glyphs have the same metrics.
index_subtable5_big_metrics :: proc(self: ^Index_Subtable5) -> ^Big_Glyph_Metrics {
	return &font_types.table_data_header(self.data).big_metrics
}

// Array length.
index_subtable5_num_glyphs :: proc(self: ^Index_Subtable5) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_glyphs)
}

// One per glyph, sorted by glyhph ID.
index_subtable5_glyph_array :: proc(self: ^Index_Subtable5) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := index_subtable5_glyph_array_byte_range(self)
	data := index_subtable5_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

index_subtable5_index_format_byte_range :: proc(self: ^Index_Subtable5) -> Range(int) {
	return {0, size_of(u16)}
}

index_subtable5_image_format_byte_range :: proc(self: ^Index_Subtable5) -> Range(int) {
	start := index_subtable5_index_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

index_subtable5_image_data_offset_byte_range :: proc(self: ^Index_Subtable5) -> Range(int) {
	start := index_subtable5_image_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable5_image_size_byte_range :: proc(self: ^Index_Subtable5) -> Range(int) {
	start := index_subtable5_image_data_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable5_big_metrics_byte_range :: proc(self: ^Index_Subtable5) -> Range(int) {
	start := index_subtable5_image_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Big_Glyph_Metrics))}
}

index_subtable5_num_glyphs_byte_range :: proc(self: ^Index_Subtable5) -> Range(int) {
	start := index_subtable5_big_metrics_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

index_subtable5_glyph_array_byte_range :: proc(self: ^Index_Subtable5) -> Range(int) {
	num_glyphs := index_subtable5_num_glyphs(self)
	start := index_subtable5_num_glyphs_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(num_glyphs), size_of(font_types.Glyph_Id16)),
	)
	return {start, end}
}

// [EbdtComponent](https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#ebdtcomponent-record) record.
Bdt_Component :: struct {
	// Component glyph ID.
	glyph_id: font_types.Big_Endian(font_types.Glyph_Id16),
	// Position of component left.
	x_offset: font_types.Big_Endian(i8),
	// Position of component top.
	y_offset: font_types.Big_Endian(i8),
}

#assert(size_of(Bdt_Component) == size_of(font_types.Glyph_Id16) + size_of(i8) + size_of(i8))
#assert(align_of(Bdt_Component) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Bdt_Component))

// Component glyph ID.
bdt_component_glyph_id :: proc(self: Bdt_Component) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.glyph_id)
}

// Position of component left.
bdt_component_x_offset :: proc(self: Bdt_Component) -> i8 {
	return font_types.big_endian_get(self.x_offset)
}

// Position of component top.
bdt_component_y_offset :: proc(self: Bdt_Component) -> i8 {
	return font_types.big_endian_get(self.y_offset)
}
