package mln_third_party_read_fonts

// A `Tuple_Index` and an `Entry_Format` are held as big-endian integers in the
// fixed headers; their accessors convert them with the type's
// `<type>_from_raw`.

import "base:intrinsics"
import "core:strings"
import font_types "mln:third_party/font_types"

// `args` is the axis count.
// impl(FontRead)
tuple_variation_header_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Tuple_Variation_Header {
	table_data := table_data_read(Tuple_Variation_Header_Fixed_Header, data, TUPLE_VARIATION_HEADER_MIN_SIZE) or_return
	return {data = table_data, axis_count = args}, nil
}

tuple_variation_header_read :: proc(
	data: Font_Data,
	axis_count: u16,
) -> (
	value: Tuple_Variation_Header,
	err: Read_Error,
) {
	return tuple_variation_header_read_with_args(Tuple_Variation_Header, data, axis_count)
}

// The fields at the start of the table, which are read directly.
//
// `tuple_index` holds a `Tuple_Index`.
Tuple_Variation_Header_Fixed_Header :: struct {
	variation_data_size: font_types.Big_Endian(u16),
	tuple_index:         font_types.Big_Endian(u16),
}

#assert(size_of(Tuple_Variation_Header_Fixed_Header) <= TUPLE_VARIATION_HEADER_MIN_SIZE)
#assert(align_of(Tuple_Variation_Header_Fixed_Header) == 1)

// [TupleVariationHeader](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#tuplevariationheader)
Tuple_Variation_Header :: struct {
	data:       font_types.Table_Data(Tuple_Variation_Header_Fixed_Header),
	axis_count: u16,
}

TUPLE_VARIATION_HEADER_MIN_SIZE :: size_of(u16) + size_of(Tuple_Index)

// The table's data, from whose start its offsets count.
tuple_variation_header_offset_data :: #force_inline proc(self: ^Tuple_Variation_Header) -> Font_Data {
	return {self.data.data}
}

// The size in bytes of the serialized data for this tuple
// variation table.
tuple_variation_header_variation_data_size :: proc(self: ^Tuple_Variation_Header) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).variation_data_size)
}

// A packed field. The high 4 bits are flags (see below). The low
// 12 bits are an index into a shared tuple records array.
tuple_variation_header_tuple_index :: proc(self: ^Tuple_Variation_Header) -> Tuple_Index {
	return tuple_index_from_raw(font_types.table_data_header(self.data).tuple_index.raw)
}

tuple_variation_header_variation_data_size_byte_range :: proc(self: ^Tuple_Variation_Header) -> Range(int) {
	return {0, size_of(u16)}
}

tuple_variation_header_tuple_index_byte_range :: proc(self: ^Tuple_Variation_Header) -> Range(int) {
	start := tuple_variation_header_variation_data_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Tuple_Index))}
}

tuple_variation_header_peak_tuple_byte_range :: proc(self: ^Tuple_Variation_Header) -> Range(int) {
	tuple_index := tuple_variation_header_tuple_index(self)
	start := tuple_variation_header_tuple_index_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(tuple_index_tuple_len(tuple_index, self.axis_count, 0), size_of(font_types.F2_Dot14)),
	)
	return {start, end}
}

tuple_variation_header_intermediate_start_tuple_byte_range :: proc(self: ^Tuple_Variation_Header) -> Range(int) {
	tuple_index := tuple_variation_header_tuple_index(self)
	start := tuple_variation_header_peak_tuple_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(tuple_index_tuple_len(tuple_index, self.axis_count, 1), size_of(font_types.F2_Dot14)),
	)
	return {start, end}
}

tuple_variation_header_intermediate_end_tuple_byte_range :: proc(self: ^Tuple_Variation_Header) -> Range(int) {
	tuple_index := tuple_variation_header_tuple_index(self)
	start := tuple_variation_header_intermediate_start_tuple_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(tuple_index_tuple_len(tuple_index, self.axis_count, 1), size_of(font_types.F2_Dot14)),
	)
	return {start, end}
}

#assert(TUPLE_VARIATION_HEADER_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A [Tuple Record](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#tuple-records)
//
// The tuple variation store formats reference regions within the font’s
// variation space using tuple records. A tuple record identifies a position
// in terms of normalized coordinates, which use F2DOT14 values.
Tuple :: struct {
	// Coordinate array specifying a position within the font’s variation space.
	//
	// The number of elements must match the axisCount specified in the
	// 'fvar' table.
	values: []font_types.Big_Endian(font_types.F2_Dot14), // Borrowed: valid until the font data is freed.
}

// `args` is the axis count.
// impl(ComputeSize)
tuple_compute_size :: proc($T: typeid, args: u16) -> (size: int, err: Read_Error) where T == Tuple {
	axis_count := args
	return usize_saturating_mul(try_into_usize(axis_count), size_of(font_types.F2_Dot14)), nil
}

// impl(FontRead)
tuple_read_with_args :: proc($T: typeid, data: Font_Data, args: u16) -> (value: T, err: Read_Error) where T == Tuple {
	cursor := font_data_cursor(data)
	axis_count := args
	values := cursor_read_array(
		&cursor,
		font_types.Big_Endian(font_types.F2_Dot14),
		try_into_usize(axis_count),
	) or_return
	return {values = values}, nil
}

// impl(FontReadAt)
tuple_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Tuple {
	return impl_font_read_at(T, data, offset, args)
}

DELTA_SET_INDEX_MAP_FORMAT0_FORMAT :: u8(0)

delta_set_index_map_format0_min_byte_range :: proc(self: ^Delta_Set_Index_Map_Format0) -> Range(int) {
	return {0, delta_set_index_map_format0_map_data_byte_range(self).end}
}

// impl(FontRead)
delta_set_index_map_format0_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Delta_Set_Index_Map_Format0 {
	table_data := table_data_read(
		Delta_Set_Index_Map_Format0_Fixed_Header,
		data,
		DELTA_SET_INDEX_MAP_FORMAT0_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `entry_format` holds an `Entry_Format`.
Delta_Set_Index_Map_Format0_Fixed_Header :: struct {
	format:       u8,
	entry_format: font_types.Big_Endian(u8),
	map_count:    font_types.Big_Endian(u16),
}

#assert(size_of(Delta_Set_Index_Map_Format0_Fixed_Header) <= DELTA_SET_INDEX_MAP_FORMAT0_MIN_SIZE)
#assert(align_of(Delta_Set_Index_Map_Format0_Fixed_Header) == 1)

// The [DeltaSetIndexMap](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#associating-target-items-to-variation-data) table format 0
Delta_Set_Index_Map_Format0 :: struct {
	data: font_types.Table_Data(Delta_Set_Index_Map_Format0_Fixed_Header),
}

DELTA_SET_INDEX_MAP_FORMAT0_MIN_SIZE :: size_of(u8) + size_of(Entry_Format) + size_of(u16)

// The table's data, from whose start its offsets count.
delta_set_index_map_format0_offset_data :: #force_inline proc(self: ^Delta_Set_Index_Map_Format0) -> Font_Data {
	return {self.data.data}
}

// DeltaSetIndexMap format: set to 0.
delta_set_index_map_format0_format :: proc(self: ^Delta_Set_Index_Map_Format0) -> u8 {
	return font_types.table_data_header(self.data).format
}

// A packed field that describes the compressed representation of
// delta-set indices. See details below.
delta_set_index_map_format0_entry_format :: proc(self: ^Delta_Set_Index_Map_Format0) -> Entry_Format {
	return entry_format_from_raw(font_types.table_data_header(self.data).entry_format.raw)
}

// The number of mapping entries.
delta_set_index_map_format0_map_count :: proc(self: ^Delta_Set_Index_Map_Format0) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).map_count)
}

// The delta-set index mapping data. See details below.
delta_set_index_map_format0_map_data :: proc(self: ^Delta_Set_Index_Map_Format0) -> []u8 {
	range := delta_set_index_map_format0_map_data_byte_range(self)
	return font_data_read_array(delta_set_index_map_format0_offset_data(self), u8, range) or_else nil
}

delta_set_index_map_format0_format_byte_range :: proc(self: ^Delta_Set_Index_Map_Format0) -> Range(int) {
	return {0, size_of(u8)}
}

delta_set_index_map_format0_entry_format_byte_range :: proc(self: ^Delta_Set_Index_Map_Format0) -> Range(int) {
	start := delta_set_index_map_format0_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Entry_Format))}
}

delta_set_index_map_format0_map_count_byte_range :: proc(self: ^Delta_Set_Index_Map_Format0) -> Range(int) {
	start := delta_set_index_map_format0_entry_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

delta_set_index_map_format0_map_data_byte_range :: proc(self: ^Delta_Set_Index_Map_Format0) -> Range(int) {
	entry_format := delta_set_index_map_format0_entry_format(self)
	map_count := delta_set_index_map_format0_map_count(self)
	start := delta_set_index_map_format0_map_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(entry_format_map_size(entry_format, map_count), size_of(u8)),
	)
	return {start, end}
}

#assert(DELTA_SET_INDEX_MAP_FORMAT0_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

DELTA_SET_INDEX_MAP_FORMAT1_FORMAT :: u8(1)

delta_set_index_map_format1_min_byte_range :: proc(self: ^Delta_Set_Index_Map_Format1) -> Range(int) {
	return {0, delta_set_index_map_format1_map_data_byte_range(self).end}
}

// impl(FontRead)
delta_set_index_map_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Delta_Set_Index_Map_Format1 {
	table_data := table_data_read(
		Delta_Set_Index_Map_Format1_Fixed_Header,
		data,
		DELTA_SET_INDEX_MAP_FORMAT1_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `entry_format` holds an `Entry_Format`.
Delta_Set_Index_Map_Format1_Fixed_Header :: struct {
	format:       u8,
	entry_format: font_types.Big_Endian(u8),
	map_count:    font_types.Big_Endian(u32),
}

#assert(size_of(Delta_Set_Index_Map_Format1_Fixed_Header) <= DELTA_SET_INDEX_MAP_FORMAT1_MIN_SIZE)
#assert(align_of(Delta_Set_Index_Map_Format1_Fixed_Header) == 1)

// The [DeltaSetIndexMap](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#associating-target-items-to-variation-data) table format 1
Delta_Set_Index_Map_Format1 :: struct {
	data: font_types.Table_Data(Delta_Set_Index_Map_Format1_Fixed_Header),
}

DELTA_SET_INDEX_MAP_FORMAT1_MIN_SIZE :: size_of(u8) + size_of(Entry_Format) + size_of(u32)

// The table's data, from whose start its offsets count.
delta_set_index_map_format1_offset_data :: #force_inline proc(self: ^Delta_Set_Index_Map_Format1) -> Font_Data {
	return {self.data.data}
}

// DeltaSetIndexMap format: set to 1.
delta_set_index_map_format1_format :: proc(self: ^Delta_Set_Index_Map_Format1) -> u8 {
	return font_types.table_data_header(self.data).format
}

// A packed field that describes the compressed representation of
// delta-set indices. See details below.
delta_set_index_map_format1_entry_format :: proc(self: ^Delta_Set_Index_Map_Format1) -> Entry_Format {
	return entry_format_from_raw(font_types.table_data_header(self.data).entry_format.raw)
}

// The number of mapping entries.
delta_set_index_map_format1_map_count :: proc(self: ^Delta_Set_Index_Map_Format1) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).map_count)
}

// The delta-set index mapping data. See details below.
delta_set_index_map_format1_map_data :: proc(self: ^Delta_Set_Index_Map_Format1) -> []u8 {
	range := delta_set_index_map_format1_map_data_byte_range(self)
	return font_data_read_array(delta_set_index_map_format1_offset_data(self), u8, range) or_else nil
}

delta_set_index_map_format1_format_byte_range :: proc(self: ^Delta_Set_Index_Map_Format1) -> Range(int) {
	return {0, size_of(u8)}
}

delta_set_index_map_format1_entry_format_byte_range :: proc(self: ^Delta_Set_Index_Map_Format1) -> Range(int) {
	start := delta_set_index_map_format1_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Entry_Format))}
}

delta_set_index_map_format1_map_count_byte_range :: proc(self: ^Delta_Set_Index_Map_Format1) -> Range(int) {
	start := delta_set_index_map_format1_entry_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

delta_set_index_map_format1_map_data_byte_range :: proc(self: ^Delta_Set_Index_Map_Format1) -> Range(int) {
	entry_format := delta_set_index_map_format1_entry_format(self)
	map_count := delta_set_index_map_format1_map_count(self)
	start := delta_set_index_map_format1_map_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(entry_format_map_size(entry_format, map_count), size_of(u8)),
	)
	return {start, end}
}

#assert(DELTA_SET_INDEX_MAP_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// The [DeltaSetIndexMap](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#associating-target-items-to-variation-data) table
Delta_Set_Index_Map :: union #no_nil {
	Delta_Set_Index_Map_Format0,
	Delta_Set_Index_Map_Format1,
}

// DeltaSetIndexMap format: set to 0.
delta_set_index_map_format :: proc(self: ^Delta_Set_Index_Map) -> u8 {
	switch &item in self {
	case Delta_Set_Index_Map_Format0:
		return delta_set_index_map_format0_format(&item)
	case Delta_Set_Index_Map_Format1:
		return delta_set_index_map_format1_format(&item)
	}
	return 0
}

// A packed field that describes the compressed representation of
// delta-set indices. See details below.
delta_set_index_map_entry_format :: proc(self: ^Delta_Set_Index_Map) -> Entry_Format {
	switch &item in self {
	case Delta_Set_Index_Map_Format0:
		return delta_set_index_map_format0_entry_format(&item)
	case Delta_Set_Index_Map_Format1:
		return delta_set_index_map_format1_entry_format(&item)
	}
	return {}
}

// The delta-set index mapping data. See details below.
delta_set_index_map_map_data :: proc(self: ^Delta_Set_Index_Map) -> []u8 {
	switch &item in self {
	case Delta_Set_Index_Map_Format0:
		return delta_set_index_map_format0_map_data(&item)
	case Delta_Set_Index_Map_Format1:
		return delta_set_index_map_format1_map_data(&item)
	}
	return nil
}

// impl(FontRead)
delta_set_index_map_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Delta_Set_Index_Map {
	format := font_data_read_at(data, u8, 0) or_return
	switch format {
	case DELTA_SET_INDEX_MAP_FORMAT0_FORMAT:
		return font_read_read(Delta_Set_Index_Map_Format0, data) or_return, nil
	case DELTA_SET_INDEX_MAP_FORMAT1_FORMAT:
		return font_read_read(Delta_Set_Index_Map_Format1, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

delta_set_index_map_min_byte_range :: proc(self: ^Delta_Set_Index_Map) -> Range(int) {
	switch &item in self {
	case Delta_Set_Index_Map_Format0:
		return delta_set_index_map_format0_min_byte_range(&item)
	case Delta_Set_Index_Map_Format1:
		return delta_set_index_map_format1_min_byte_range(&item)
	}
	return {}
}

// Entry format for a `Delta_Set_Index_Map`.
Entry_Format :: distinct u8

// Mask for the low 4 bits, which give the count of bits minus one that are used in each entry for the inner-level index.
ENTRY_FORMAT_INNER_INDEX_BIT_COUNT_MASK :: Entry_Format(0x0F)

// Mask for bits that indicate the size in bytes minus one of each entry.
ENTRY_FORMAT_MAP_ENTRY_SIZE_MASK :: Entry_Format(0x30)

// All flags.
ENTRY_FORMAT_ALL :: ENTRY_FORMAT_INNER_INDEX_BIT_COUNT_MASK | ENTRY_FORMAT_MAP_ENTRY_SIZE_MASK

// Drops the bits that aren't flags.
entry_format_from_bits_truncate :: #force_inline proc "contextless" (bits_: u8) -> Entry_Format {
	return Entry_Format(bits_ & u8(ENTRY_FORMAT_ALL))
}

// Returns `true` if all of the flags in `other` are contained within `self`.
entry_format_contains :: #force_inline proc "contextless" (self: Entry_Format, other: Entry_Format) -> bool {
	return (self & other) == other
}

// The names of the masks it contains, joined by ` | `, or `(empty)`.
entry_format_debug_format :: proc(b: ^strings.Builder, self: Entry_Format) {
	Member :: struct {
		name:  string,
		value: Entry_Format,
	}
	members := [?]Member {
		{"INNER_INDEX_BIT_COUNT_MASK", ENTRY_FORMAT_INNER_INDEX_BIT_COUNT_MASK},
		{"MAP_ENTRY_SIZE_MASK", ENTRY_FORMAT_MAP_ENTRY_SIZE_MASK},
	}
	first := true
	for member in members {
		if entry_format_contains(self, member.value) {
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

entry_format_from_raw :: #force_inline proc "contextless" (raw: [1]u8) -> Entry_Format {
	t := raw[0]
	return entry_format_from_bits_truncate(t)
}

// impl(FontRead)
variation_region_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Variation_Region_List {
	table_data := table_data_read(Variation_Region_List_Fixed_Header, data, VARIATION_REGION_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Variation_Region_List_Fixed_Header :: struct {
	axis_count:   font_types.Big_Endian(u16),
	region_count: font_types.Big_Endian(u16),
}

#assert(size_of(Variation_Region_List_Fixed_Header) <= VARIATION_REGION_LIST_MIN_SIZE)
#assert(align_of(Variation_Region_List_Fixed_Header) == 1)

// The [VariationRegionList](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#variation-regions) table
Variation_Region_List :: struct {
	data: font_types.Table_Data(Variation_Region_List_Fixed_Header),
}

VARIATION_REGION_LIST_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
variation_region_list_offset_data :: #force_inline proc(self: ^Variation_Region_List) -> Font_Data {
	return {self.data.data}
}

// The number of variation axes for this font. This must be the
// same number as axisCount in the 'fvar' table.
variation_region_list_axis_count :: proc(self: ^Variation_Region_List) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_count)
}

// The number of variation region tables in the variation region
// list. Must be less than 32,768.
variation_region_list_region_count :: proc(self: ^Variation_Region_List) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).region_count)
}

// Array of variation regions.
variation_region_list_variation_regions :: proc(
	self: ^Variation_Region_List,
) -> Computed_Array(Variation_Region, u16) {
	range := variation_region_list_variation_regions_byte_range(self)
	data := variation_region_list_offset_data(self)
	return computed_array_make(Variation_Region, data, range, variation_region_list_axis_count(self)) or_else {}
}

variation_region_list_axis_count_byte_range :: proc(self: ^Variation_Region_List) -> Range(int) {
	return {0, size_of(u16)}
}

variation_region_list_region_count_byte_range :: proc(self: ^Variation_Region_List) -> Range(int) {
	start := variation_region_list_axis_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

variation_region_list_variation_regions_byte_range :: proc(self: ^Variation_Region_List) -> Range(int) {
	region_count := variation_region_list_region_count(self)
	start := variation_region_list_region_count_byte_range(self).end
	region_size := variation_region_compute_size(Variation_Region, variation_region_list_axis_count(self)) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(region_count), region_size))
	return {start, end}
}

#assert(VARIATION_REGION_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// The [VariationRegion](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#variation-regions) record
//
// Its default is the zero value.
Variation_Region :: struct {
	// Array of region axis coordinates records, in the order of axes
	// given in the 'fvar' table.
	region_axes: []Region_Axis_Coordinates, // Borrowed: valid until the font data is freed.
}

// `args` is the axis count.
// impl(ComputeSize)
variation_region_compute_size :: proc(
	$T: typeid,
	args: u16,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Variation_Region {
	axis_count := args
	return usize_saturating_mul(try_into_usize(axis_count), size_of(Region_Axis_Coordinates)), nil
}

// impl(FontRead)
variation_region_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Variation_Region {
	cursor := font_data_cursor(data)
	axis_count := args
	region_axes := cursor_read_array(&cursor, Region_Axis_Coordinates, try_into_usize(axis_count)) or_return
	return {region_axes = region_axes}, nil
}

// impl(FontReadAt)
variation_region_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Variation_Region {
	return impl_font_read_at(T, data, offset, args)
}

// The [RegionAxisCoordinates](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#variation-regions) record
Region_Axis_Coordinates :: struct {
	// The region start coordinate value for the current axis.
	start_coord: font_types.Big_Endian(font_types.F2_Dot14),
	// The region peak coordinate value for the current axis.
	peak_coord:  font_types.Big_Endian(font_types.F2_Dot14),
	// The region end coordinate value for the current axis.
	end_coord:   font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(
	size_of(Region_Axis_Coordinates) ==
	size_of(font_types.F2_Dot14) + size_of(font_types.F2_Dot14) + size_of(font_types.F2_Dot14),
)
#assert(align_of(Region_Axis_Coordinates) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Region_Axis_Coordinates))

// The region start coordinate value for the current axis.
region_axis_coordinates_start_coord :: proc(self: Region_Axis_Coordinates) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.start_coord)
}

// The region peak coordinate value for the current axis.
region_axis_coordinates_peak_coord :: proc(self: Region_Axis_Coordinates) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.peak_coord)
}

// The region end coordinate value for the current axis.
region_axis_coordinates_end_coord :: proc(self: Region_Axis_Coordinates) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.end_coord)
}

item_variation_store_min_byte_range :: proc(self: ^Item_Variation_Store) -> Range(int) {
	return {0, item_variation_store_item_variation_data_offsets_byte_range(self).end}
}

// impl(FontRead)
item_variation_store_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Item_Variation_Store {
	table_data := table_data_read(Item_Variation_Store_Fixed_Header, data, ITEM_VARIATION_STORE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Item_Variation_Store_Fixed_Header :: struct {
	format:                       font_types.Big_Endian(u16),
	variation_region_list_offset: font_types.Big_Endian(font_types.Offset32),
	item_variation_data_count:    font_types.Big_Endian(u16),
}

#assert(size_of(Item_Variation_Store_Fixed_Header) <= ITEM_VARIATION_STORE_MIN_SIZE)
#assert(align_of(Item_Variation_Store_Fixed_Header) == 1)

// The [ItemVariationStore](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#item-variation-store-header-and-item-variation-data-subtables) table
Item_Variation_Store :: struct {
	data: font_types.Table_Data(Item_Variation_Store_Fixed_Header),
}

ITEM_VARIATION_STORE_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(u16)

// The table's data, from whose start its offsets count.
item_variation_store_offset_data :: #force_inline proc(self: ^Item_Variation_Store) -> Font_Data {
	return {self.data.data}
}

// Format— set to 1
item_variation_store_format :: proc(self: ^Item_Variation_Store) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset in bytes from the start of the item variation store to
// the variation region list.
item_variation_store_variation_region_list_offset :: proc(self: ^Item_Variation_Store) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).variation_region_list_offset)
}

// Attempt to resolve `item_variation_store_variation_region_list_offset`.
item_variation_store_variation_region_list :: proc(
	self: ^Item_Variation_Store,
) -> (
	value: Variation_Region_List,
	err: Read_Error,
) {
	data := item_variation_store_offset_data(self)
	return offset_resolve(item_variation_store_variation_region_list_offset(self), Variation_Region_List, data)
}

// The number of item variation data subtables.
item_variation_store_item_variation_data_count :: proc(self: ^Item_Variation_Store) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).item_variation_data_count)
}

// Offsets in bytes from the start of the item variation store to
// each item variation data subtable.
item_variation_store_item_variation_data_offsets :: proc(
	self: ^Item_Variation_Store,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset32)) {
	range := item_variation_store_item_variation_data_offsets_byte_range(self)
	data := item_variation_store_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset32)), range)
	return offsets
}

// A dynamically resolving wrapper for `item_variation_store_item_variation_data_offsets`.
item_variation_store_item_variation_data :: proc(
	self: ^Item_Variation_Store,
) -> Array_Of_Nullable_Offsets(Item_Variation_Data, font_types.Offset32, struct {}) {
	data := item_variation_store_offset_data(self)
	offsets := item_variation_store_item_variation_data_offsets(self)
	return array_of_nullable_offsets_make(Item_Variation_Data, offsets, data)
}

item_variation_store_format_byte_range :: proc(self: ^Item_Variation_Store) -> Range(int) {
	return {0, size_of(u16)}
}

item_variation_store_variation_region_list_offset_byte_range :: proc(self: ^Item_Variation_Store) -> Range(int) {
	start := item_variation_store_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

item_variation_store_item_variation_data_count_byte_range :: proc(self: ^Item_Variation_Store) -> Range(int) {
	start := item_variation_store_variation_region_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

item_variation_store_item_variation_data_offsets_byte_range :: proc(self: ^Item_Variation_Store) -> Range(int) {
	item_variation_data_count := item_variation_store_item_variation_data_count(self)
	start := item_variation_store_item_variation_data_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(item_variation_data_count), size_of(font_types.Offset32)),
	)
	return {start, end}
}

#assert(ITEM_VARIATION_STORE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
item_variation_data_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Item_Variation_Data {
	table_data := table_data_read(Item_Variation_Data_Fixed_Header, data, ITEM_VARIATION_DATA_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Item_Variation_Data_Fixed_Header :: struct {
	item_count:         font_types.Big_Endian(u16),
	word_delta_count:   font_types.Big_Endian(u16),
	region_index_count: font_types.Big_Endian(u16),
}

#assert(size_of(Item_Variation_Data_Fixed_Header) <= ITEM_VARIATION_DATA_MIN_SIZE)
#assert(align_of(Item_Variation_Data_Fixed_Header) == 1)

// The [ItemVariationData](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#item-variation-store-header-and-item-variation-data-subtables) subtable
Item_Variation_Data :: struct {
	data: font_types.Table_Data(Item_Variation_Data_Fixed_Header),
}

ITEM_VARIATION_DATA_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
item_variation_data_offset_data :: #force_inline proc(self: ^Item_Variation_Data) -> Font_Data {
	return {self.data.data}
}

// The number of delta sets for distinct items.
item_variation_data_item_count :: proc(self: ^Item_Variation_Data) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).item_count)
}

// A packed field: the high bit is a flag—see details below.
item_variation_data_word_delta_count :: proc(self: ^Item_Variation_Data) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).word_delta_count)
}

// The number of variation regions referenced.
item_variation_data_region_index_count :: proc(self: ^Item_Variation_Data) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).region_index_count)
}

// Array of indices into the variation region list for the regions
// referenced by this item variation data table.
item_variation_data_region_indexes :: proc(self: ^Item_Variation_Data) -> []font_types.Big_Endian(u16) {
	range := item_variation_data_region_indexes_byte_range(self)
	return font_data_read_array(item_variation_data_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

// Delta-set rows.
item_variation_data_delta_sets :: proc(self: ^Item_Variation_Data) -> []u8 {
	range := item_variation_data_delta_sets_byte_range(self)
	return font_data_read_array(item_variation_data_offset_data(self), u8, range) or_else nil
}

item_variation_data_item_count_byte_range :: proc(self: ^Item_Variation_Data) -> Range(int) {
	return {0, size_of(u16)}
}

item_variation_data_word_delta_count_byte_range :: proc(self: ^Item_Variation_Data) -> Range(int) {
	start := item_variation_data_item_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

item_variation_data_region_index_count_byte_range :: proc(self: ^Item_Variation_Data) -> Range(int) {
	start := item_variation_data_word_delta_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

item_variation_data_region_indexes_byte_range :: proc(self: ^Item_Variation_Data) -> Range(int) {
	region_index_count := item_variation_data_region_index_count(self)
	start := item_variation_data_region_index_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(region_index_count), size_of(u16)))
	return {start, end}
}

item_variation_data_delta_sets_byte_range :: proc(self: ^Item_Variation_Data) -> Range(int) {
	item_count := item_variation_data_item_count(self)
	word_delta_count := item_variation_data_word_delta_count(self)
	region_index_count := item_variation_data_region_index_count(self)
	start := item_variation_data_region_indexes_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			item_variation_data_delta_sets_len(item_count, word_delta_count, region_index_count),
			size_of(u8),
		),
	)
	return {start, end}
}

#assert(ITEM_VARIATION_DATA_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
