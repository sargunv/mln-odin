package mln_third_party_read_fonts

// Common bitmap (EBLC/EBDT/CBLC/CBDT) types.

import "mln:support"
import font_types "mln:third_party/font_types"

// Returns the bitmap location information for the given glyph.
//
// `offset_data` is the `offset_data` of the parent `Eblc` or `Cblc` table.
//
// `ebdt_data` and `cbdt_data` extract the bitmap at the resulting location.
bitmap_size_location :: proc(
	self: ^Bitmap_Size,
	offset_data: Font_Data,
	glyph_id: font_types.Glyph_Id,
) -> (
	location: Bitmap_Location,
	err: Read_Error,
) {
	gid := u32(glyph_id)
	if !(u32(bitmap_size_start_glyph_index(self)) <= gid && gid <= u32(bitmap_size_end_glyph_index(self))) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	subtable_list := bitmap_size_index_subtable_list(self, offset_data) or_return
	location.bit_depth = self.bit_depth
	for record in index_subtable_list_index_subtable_records(&subtable_list) {
		subtable := index_subtable_record_index_subtable(
			record,
			index_subtable_list_offset_data(&subtable_list),
		) or_return
		first := u32(index_subtable_record_first_glyph_index(record))
		last := u32(index_subtable_record_last_glyph_index(record))
		if !(first <= gid && gid <= last) {
			continue
		}
		// glyph index relative to the first glyph in the subtable
		glyph_ix := int(gid) - int(first)
		switch &st in subtable {
		case Index_Subtable1:
			location.format = index_subtable1_image_format(&st)
			pair := get_pair(index_subtable1_sbit_offsets(&st), glyph_ix) or_return
			location.data_offset, location.data_size = bitmap_data_between(
				index_subtable1_image_data_offset(&st),
				int(font_types.big_endian_get(pair[0])),
				int(font_types.big_endian_get(pair[1])),
			) or_return
		case Index_Subtable2:
			location.format = index_subtable2_image_format(&st)
			location.data_size = int(index_subtable2_image_size(&st))
			location.data_offset = checked_offset_ok_or_oob(
				checked_offset_add(
					checked_offset_mul(glyph_ix, location.data_size),
					int(index_subtable2_image_data_offset(&st)),
				),
			) or_return
			location.metrics = index_subtable2_big_metrics(&st)^
		case Index_Subtable3:
			location.format = index_subtable3_image_format(&st)
			pair := get_pair(index_subtable3_sbit_offsets(&st), glyph_ix) or_return
			location.data_offset, location.data_size = bitmap_data_between(
				index_subtable3_image_data_offset(&st),
				int(font_types.big_endian_get(pair[0])),
				int(font_types.big_endian_get(pair[1])),
			) or_return
		case Index_Subtable4:
			location.format = index_subtable4_image_format(&st)
			array := index_subtable4_glyph_array(&st)
			array_ix, found := support.binary_search_by_key(array, gid, glyph_id_offset_pair_key)
			if !found {
				return {}, Read_Error_Invalid_Collection_Index(gid)
			}
			pair := get_pair(array, array_ix) or_return
			location.data_offset, location.data_size = bitmap_data_between(
				index_subtable4_image_data_offset(&st),
				int(glyph_id_offset_pair_sbit_offset(pair[0])),
				int(glyph_id_offset_pair_sbit_offset(pair[1])),
			) or_return
		case Index_Subtable5:
			location.format = index_subtable5_image_format(&st)
			array := index_subtable5_glyph_array(&st)
			array_ix, found := support.binary_search_by_key(array, gid, big_endian_glyph_id16_key)
			if !found {
				return {}, Read_Error_Invalid_Collection_Index(gid)
			}
			location.data_size = int(index_subtable5_image_size(&st))
			location.data_offset = checked_offset_ok_or_oob(
				checked_offset_add(
					checked_offset_mul(array_ix, location.data_size),
					int(index_subtable5_image_data_offset(&st)),
				),
			) or_return
			location.metrics = index_subtable5_big_metrics(&st)^
		}
		return location, nil
	}
	return {}, Read_Error_Out_Of_Bounds{}
}

// The image data between two offsets from `base`: where it starts and its size.
@(private = "file")
bitmap_data_between :: proc(base: u32, first, second: int) -> (offset, size: int, err: Read_Error) {
	base := Maybe(int)(int(base))
	start := checked_offset_ok_or_oob(checked_offset_add(base, first)) or_return
	end := checked_offset_ok_or_oob(checked_offset_add(base, second)) or_return
	if end < start {
		return 0, 0, Read_Error_Out_Of_Bounds{}
	}
	return start, end - start, nil
}

@(private = "file")
glyph_id_offset_pair_key :: proc(item: Glyph_Id_Offset_Pair) -> u32 {
	return u32(glyph_id_offset_pair_glyph_id(item))
}

@(private = "file")
big_endian_glyph_id16_key :: proc(item: font_types.Big_Endian(font_types.Glyph_Id16)) -> u32 {
	return u32(font_types.big_endian_get(item))
}

// Returns the `Index_Subtable_List` associated with this size.
//
// `offset_data` is the `offset_data` of the parent `Eblc` or `Cblc` table.
bitmap_size_index_subtable_list :: proc(
	self: ^Bitmap_Size,
	offset_data: Font_Data,
) -> (
	list: Index_Subtable_List,
	err: Read_Error,
) {
	start := int(bitmap_size_index_subtable_list_offset(self))
	// FreeType ignores the declared size and bounds reads by the end of the
	// parent table. Some fonts, such as ProggyClean, rely on this behavior
	// because they set indexTablesSize to the size of the index subtable
	// record array alone, excluding the referenced subtables.
	//
	// See `tt_sbit_decoder_init` and `tt_sbit_decoder_load_image` in FreeType.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/VER-2-13-3/src/sfnt/ttsbit.c#L1241>
	data := require_in_bounds(font_data_split_off(offset_data, start)) or_return
	return index_subtable_list_read(data, bitmap_size_number_of_index_subtables(self))
}

// Where a glyph's bitmap lies in its EBDT/CBDT table.
Bitmap_Location :: struct {
	// Format of EBDT/CBDT image data.
	format:      u16,
	// Offset in bytes from the start of the EBDT/CBDT table.
	data_offset: int,
	// Size of the image data in bytes.
	data_size:   int,
	// Bit depth from the associated size. Required for computing image data
	// size when unspecified.
	bit_depth:   u8,
	// Full metrics, if present in the EBLC/CBLC table.
	metrics:     Maybe(Big_Glyph_Metrics),
}

// Returns true if the location references an empty bitmap glyph such as
// a space.
bitmap_location_is_empty :: proc(self: ^Bitmap_Location) -> bool {
	return self.data_size == 0
}

// derive(Debug)
Bitmap_Data_Format :: enum u8 {
	// The full bitmap is tightly packed according to the bit depth.
	Bit_Aligned,
	// Each row of the data is aligned to a byte boundary.
	Byte_Aligned,
	Png,
}

Bitmap_Metrics :: union #no_nil {
	Small_Glyph_Metrics,
	Big_Glyph_Metrics,
}

Bitmap_Data :: struct {
	metrics: Bitmap_Metrics,
	content: Bitmap_Content,
}

// A bitmap's image data, or the components that make it up, which borrow the
// font data.
Bitmap_Content :: union #no_nil {
	Bitmap_Content_Data,
	[]Bdt_Component,
}

Bitmap_Content_Data :: struct {
	format: Bitmap_Data_Format,
	bytes:  []u8, // Borrowed: valid until the font data is freed.
}

@(private)
bitmap_data :: proc(
	offset_data: Font_Data,
	location: ^Bitmap_Location,
	is_color: bool,
) -> (
	data: Bitmap_Data,
	err: Read_Error,
) {
	start := location.data_offset
	end := checked_offset_ok_or_oob(checked_offset_add(start, location.data_size)) or_return
	sliced := require_in_bounds(font_data_slice(offset_data, Range(int){start, end})) or_return
	image_data := font_data_cursor(sliced)
	switch {
	// Small metrics, byte-aligned data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format-1-small-metrics-byte-aligned-data>
	case location.format == 1:
		metrics := read_small_metrics(&image_data) or_return
		// The data for each row is padded to a byte boundary
		pitch := support.div_ceil(int(metrics.width) * int(location.bit_depth), 8)
		height := int(metrics.height)
		bytes := cursor_read_array(&image_data, u8, pitch * height) or_return
		return {metrics = metrics, content = Bitmap_Content_Data{.Byte_Aligned, bytes}}, nil
	// Small metrics, bit-aligned data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format-2-small-metrics-bit-aligned-data>
	case location.format == 2:
		metrics := read_small_metrics(&image_data) or_return
		width := int(metrics.width) * int(location.bit_depth)
		height := int(metrics.height)
		// The data is tightly packed
		bytes := cursor_read_array(&image_data, u8, support.div_ceil(width * height, 8)) or_return
		return {metrics = metrics, content = Bitmap_Content_Data{.Bit_Aligned, bytes}}, nil
	// Format 3 is obsolete
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format-3-obsolete>
	// Format 4 is not supported
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format-4-not-supported-metrics-in-eblc-compressed-data>
	// ---
	// Metrics in EBLC/CBLC, bit-aligned image data only
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format-5-metrics-in-eblc-bit-aligned-image-data-only>
	case location.format == 5:
		metrics, ok := location.metrics.?
		if !ok {
			return {}, Read_Error_Malformed_Data("expected metrics from location table")
		}
		width := int(metrics.width) * int(location.bit_depth)
		height := int(metrics.height)
		// The data is tightly packed
		bytes := cursor_read_array(&image_data, u8, support.div_ceil(width * height, 8)) or_return
		return {metrics = metrics, content = Bitmap_Content_Data{.Bit_Aligned, bytes}}, nil
	// Big metrics, byte-aligned data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format-6-big-metrics-byte-aligned-data>
	case location.format == 6:
		metrics := read_big_metrics(&image_data) or_return
		// The data for each row is padded to a byte boundary
		pitch := support.div_ceil(int(metrics.width) * int(location.bit_depth), 8)
		height := int(metrics.height)
		bytes := cursor_read_array(&image_data, u8, pitch * height) or_return
		return {metrics = metrics, content = Bitmap_Content_Data{.Byte_Aligned, bytes}}, nil
	// Big metrics, bit-aligned data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format7-big-metrics-bit-aligned-data>
	case location.format == 7:
		metrics := read_big_metrics(&image_data) or_return
		width := int(metrics.width) * int(location.bit_depth)
		height := int(metrics.height)
		// The data is tightly packed
		bytes := cursor_read_array(&image_data, u8, support.div_ceil(width * height, 8)) or_return
		return {metrics = metrics, content = Bitmap_Content_Data{.Bit_Aligned, bytes}}, nil
	// Small metrics, component data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format-8-small-metrics-component-data>
	case location.format == 8:
		metrics := read_small_metrics(&image_data) or_return
		_ = cursor_read(&image_data, u8) or_return
		count := int(cursor_read(&image_data, u16) or_return)
		components := cursor_read_array(&image_data, Bdt_Component, count) or_return
		return {metrics = metrics, content = components}, nil
	// Big metrics, component data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt#format-9-big-metrics-component-data>
	case location.format == 9:
		metrics := read_big_metrics(&image_data) or_return
		count := int(cursor_read(&image_data, u16) or_return)
		components := cursor_read_array(&image_data, Bdt_Component, count) or_return
		return {metrics = metrics, content = components}, nil
	// Small metrics, PNG image data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/cbdt#format-17-small-metrics-png-image-data>
	case location.format == 17 && is_color:
		metrics := read_small_metrics(&image_data) or_return
		data_len := int(cursor_read(&image_data, u32) or_return)
		bytes := cursor_read_array(&image_data, u8, data_len) or_return
		return {metrics = metrics, content = Bitmap_Content_Data{.Png, bytes}}, nil
	// Big metrics, PNG image data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/cbdt#format-18-big-metrics-png-image-data>
	case location.format == 18 && is_color:
		metrics := read_big_metrics(&image_data) or_return
		data_len := int(cursor_read(&image_data, u32) or_return)
		bytes := cursor_read_array(&image_data, u8, data_len) or_return
		return {metrics = metrics, content = Bitmap_Content_Data{.Png, bytes}}, nil
	// Metrics in CBLC table, PNG image data
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/cbdt#format-19-metrics-in-cblc-table-png-image-data>
	case location.format == 19 && is_color:
		metrics, ok := location.metrics.?
		if !ok {
			return {}, Read_Error_Malformed_Data("expected metrics from location table")
		}
		data_len := int(cursor_read(&image_data, u32) or_return)
		bytes := cursor_read_array(&image_data, u8, data_len) or_return
		return {metrics = metrics, content = Bitmap_Content_Data{.Png, bytes}}, nil
	case:
		return {}, Read_Error_Malformed_Data("unexpected bitmap data format")
	}
}

@(private = "file")
read_small_metrics :: proc(cursor: ^Cursor) -> (metrics: Small_Glyph_Metrics, err: Read_Error) {
	array := cursor_read_array(cursor, Small_Glyph_Metrics, 1) or_return
	return array[0], nil
}

@(private = "file")
read_big_metrics :: proc(cursor: ^Cursor) -> (metrics: Big_Glyph_Metrics, err: Read_Error) {
	array := cursor_read_array(cursor, Big_Glyph_Metrics, 1) or_return
	return array[0], nil
}

// [IndexSubtables](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc#indexsubtables) format type.
Index_Subtable :: union #no_nil {
	Index_Subtable1,
	Index_Subtable2,
	Index_Subtable3,
	Index_Subtable4,
	Index_Subtable5,
}

// Return the `Font_Data` used to resolve offsets for this table.
index_subtable_offset_data :: proc(self: ^Index_Subtable) -> Font_Data {
	switch &item in self^ {
	case Index_Subtable1:
		return index_subtable1_offset_data(&item)
	case Index_Subtable2:
		return index_subtable2_offset_data(&item)
	case Index_Subtable3:
		return index_subtable3_offset_data(&item)
	case Index_Subtable4:
		return index_subtable4_offset_data(&item)
	case Index_Subtable5:
		return index_subtable5_offset_data(&item)
	}
	return {}
}

// Format of this IndexSubTable.
index_subtable_index_format :: proc(self: ^Index_Subtable) -> u16 {
	switch &item in self^ {
	case Index_Subtable1:
		return index_subtable1_index_format(&item)
	case Index_Subtable2:
		return index_subtable2_index_format(&item)
	case Index_Subtable3:
		return index_subtable3_index_format(&item)
	case Index_Subtable4:
		return index_subtable4_index_format(&item)
	case Index_Subtable5:
		return index_subtable5_index_format(&item)
	}
	return 0
}

// Format of EBDT image data.
index_subtable_image_format :: proc(self: ^Index_Subtable) -> u16 {
	switch &item in self^ {
	case Index_Subtable1:
		return index_subtable1_image_format(&item)
	case Index_Subtable2:
		return index_subtable2_image_format(&item)
	case Index_Subtable3:
		return index_subtable3_image_format(&item)
	case Index_Subtable4:
		return index_subtable4_image_format(&item)
	case Index_Subtable5:
		return index_subtable5_image_format(&item)
	}
	return 0
}

// Offset to image data in EBDT table.
index_subtable_image_data_offset :: proc(self: ^Index_Subtable) -> u32 {
	switch &item in self^ {
	case Index_Subtable1:
		return index_subtable1_image_data_offset(&item)
	case Index_Subtable2:
		return index_subtable2_image_data_offset(&item)
	case Index_Subtable3:
		return index_subtable3_image_data_offset(&item)
	case Index_Subtable4:
		return index_subtable4_image_data_offset(&item)
	case Index_Subtable5:
		return index_subtable5_image_data_offset(&item)
	}
	return 0
}

// impl(FontRead)
index_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Index_Subtable_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Index_Subtable {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case INDEX_SUBTABLE1_FORMAT:
		return font_read_read_with_args(Index_Subtable1, data, args) or_return, nil
	case INDEX_SUBTABLE2_FORMAT:
		return font_read_read(Index_Subtable2, data) or_return, nil
	case INDEX_SUBTABLE3_FORMAT:
		return font_read_read_with_args(Index_Subtable3, data, args) or_return, nil
	case INDEX_SUBTABLE4_FORMAT:
		return font_read_read(Index_Subtable4, data) or_return, nil
	case INDEX_SUBTABLE5_FORMAT:
		return font_read_read(Index_Subtable5, data) or_return, nil
	case:
		return value, Read_Error_Invalid_Format(i64(format))
	}
}

index_subtable_min_byte_range :: proc(self: ^Index_Subtable) -> Range(int) {
	switch &item in self^ {
	case Index_Subtable1:
		return index_subtable1_min_byte_range(&item)
	case Index_Subtable2:
		return index_subtable2_min_byte_range(&item)
	case Index_Subtable3:
		return index_subtable3_min_byte_range(&item)
	case Index_Subtable4:
		return index_subtable4_min_byte_range(&item)
	case Index_Subtable5:
		return index_subtable5_min_byte_range(&item)
	}
	return {}
}

index_subtable_min_table_bytes :: proc(self: ^Index_Subtable) -> []u8 {
	switch &item in self^ {
	case Index_Subtable1:
		return index_subtable1_min_table_bytes(&item)
	case Index_Subtable2:
		return index_subtable2_min_table_bytes(&item)
	case Index_Subtable3:
		return index_subtable3_min_table_bytes(&item)
	case Index_Subtable4:
		return index_subtable4_min_table_bytes(&item)
	case Index_Subtable5:
		return index_subtable5_min_table_bytes(&item)
	}
	return nil
}
