package mln_third_party_read_fonts

import "core:strings"
import font_types "mln:third_party/font_types"

varc_min_byte_range :: proc(self: ^Varc) -> Range(int) {
	return {0, varc_var_composite_glyphs_offset_byte_range(self).end}
}

// `VARC`
VARC_TAG :: font_types.Tag{'V', 'A', 'R', 'C'}

// impl(TopLevelTable)
varc_tag :: proc($T: typeid) -> font_types.Tag where T == Varc {
	return VARC_TAG
}

// impl(FontRead)
varc_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Varc {
	table_data := table_data_read(Varc_Fixed_Header, data, VARC_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Varc_Fixed_Header :: struct {
	version:                     font_types.Big_Endian(font_types.Major_Minor),
	coverage_offset:             font_types.Big_Endian(font_types.Offset32),
	multi_var_store_offset:      font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	condition_list_offset:       font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	axis_indices_list_offset:    font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	var_composite_glyphs_offset: font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Varc_Fixed_Header) <= VARC_MIN_SIZE)
#assert(align_of(Varc_Fixed_Header) == 1)

// [VARC](https://github.com/harfbuzz/boring-expansion-spec/blob/main/VARC.md) (Variable Composites / Components Table)
//
// [FontTools VARC](https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/ttLib/tables/otData.py#L3459-L3476)
Varc :: struct {
	data: font_types.Table_Data(Varc_Fixed_Header),
}

VARC_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
varc_offset_data :: #force_inline proc(self: ^Varc) -> Font_Data {
	return {self.data.data}
}

// Major/minor version number. Set to 1.0.
varc_version :: proc(self: ^Varc) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

varc_coverage_offset :: proc(self: ^Varc) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `coverage_offset`.
varc_coverage :: proc(self: ^Varc) -> (value: Coverage_Table, err: Read_Error) {
	data := varc_offset_data(self)
	return offset_resolve(varc_coverage_offset(self), Coverage_Table, data)
}

varc_multi_var_store_offset :: proc(self: ^Varc) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).multi_var_store_offset)
}

// Attempt to resolve `multi_var_store_offset`.
//
// `ok` is false for a null offset.
varc_multi_var_store :: proc(self: ^Varc) -> (value: Multi_Item_Variation_Store, err: Read_Error, ok: bool) {
	data := varc_offset_data(self)
	return nullable_resolve(varc_multi_var_store_offset(self), Multi_Item_Variation_Store, data)
}

varc_condition_list_offset :: proc(self: ^Varc) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).condition_list_offset)
}

// Attempt to resolve `condition_list_offset`.
//
// `ok` is false for a null offset.
varc_condition_list :: proc(self: ^Varc) -> (value: Condition_List, err: Read_Error, ok: bool) {
	data := varc_offset_data(self)
	return nullable_resolve(varc_condition_list_offset(self), Condition_List, data)
}

varc_axis_indices_list_offset :: proc(self: ^Varc) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_indices_list_offset)
}

// Attempt to resolve `axis_indices_list_offset`.
//
// `ok` is false for a null offset.
varc_axis_indices_list :: proc(self: ^Varc) -> (value: V2_Index, err: Read_Error, ok: bool) {
	data := varc_offset_data(self)
	return nullable_resolve(varc_axis_indices_list_offset(self), V2_Index, data)
}

varc_var_composite_glyphs_offset :: proc(self: ^Varc) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_composite_glyphs_offset)
}

// Attempt to resolve `var_composite_glyphs_offset`.
varc_var_composite_glyphs :: proc(self: ^Varc) -> (value: V2_Index, err: Read_Error) {
	data := varc_offset_data(self)
	return offset_resolve(varc_var_composite_glyphs_offset(self), V2_Index, data)
}

varc_version_byte_range :: proc(self: ^Varc) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

varc_coverage_offset_byte_range :: proc(self: ^Varc) -> Range(int) {
	start := varc_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

varc_multi_var_store_offset_byte_range :: proc(self: ^Varc) -> Range(int) {
	start := varc_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

varc_condition_list_offset_byte_range :: proc(self: ^Varc) -> Range(int) {
	start := varc_multi_var_store_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

varc_axis_indices_list_offset_byte_range :: proc(self: ^Varc) -> Range(int) {
	start := varc_condition_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

varc_var_composite_glyphs_offset_byte_range :: proc(self: ^Varc) -> Range(int) {
	start := varc_axis_indices_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

#assert(VARC_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

multi_item_variation_store_min_byte_range :: proc(self: ^Multi_Item_Variation_Store) -> Range(int) {
	return {0, multi_item_variation_store_variation_data_offsets_byte_range(self).end}
}

// impl(FontRead)
multi_item_variation_store_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Multi_Item_Variation_Store {
	table_data := table_data_read(
		Multi_Item_Variation_Store_Fixed_Header,
		data,
		MULTI_ITEM_VARIATION_STORE_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Multi_Item_Variation_Store_Fixed_Header :: struct {
	format:               font_types.Big_Endian(u16),
	region_list_offset:   font_types.Big_Endian(font_types.Offset32),
	variation_data_count: font_types.Big_Endian(u16),
}

#assert(size_of(Multi_Item_Variation_Store_Fixed_Header) <= MULTI_ITEM_VARIATION_STORE_MIN_SIZE)
#assert(align_of(Multi_Item_Variation_Store_Fixed_Header) == 1)

// * <https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/ttLib/tables/otData.py#L3451-L3457>
// * <https://github.com/harfbuzz/harfbuzz/blob/7be12b33e3f07067c159d8f516eb31df58c75876/src/hb-ot-layout-common.hh#L3517-L3520C3>
Multi_Item_Variation_Store :: struct {
	data: font_types.Table_Data(Multi_Item_Variation_Store_Fixed_Header),
}

MULTI_ITEM_VARIATION_STORE_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(u16)

// The table's data, from whose start its offsets count.
multi_item_variation_store_offset_data :: #force_inline proc(self: ^Multi_Item_Variation_Store) -> Font_Data {
	return {self.data.data}
}

multi_item_variation_store_format :: proc(self: ^Multi_Item_Variation_Store) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

multi_item_variation_store_region_list_offset :: proc(self: ^Multi_Item_Variation_Store) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).region_list_offset)
}

// Attempt to resolve `region_list_offset`.
multi_item_variation_store_region_list :: proc(
	self: ^Multi_Item_Variation_Store,
) -> (
	value: Sparse_Variation_Region_List,
	err: Read_Error,
) {
	data := multi_item_variation_store_offset_data(self)
	return offset_resolve(multi_item_variation_store_region_list_offset(self), Sparse_Variation_Region_List, data)
}

multi_item_variation_store_variation_data_count :: proc(self: ^Multi_Item_Variation_Store) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).variation_data_count)
}

multi_item_variation_store_variation_data_offsets :: proc(
	self: ^Multi_Item_Variation_Store,
) -> []font_types.Big_Endian(font_types.Offset32) {
	range := multi_item_variation_store_variation_data_offsets_byte_range(self)
	data := multi_item_variation_store_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `multi_item_variation_store_variation_data_offsets`.
multi_item_variation_store_variation_data :: proc(
	self: ^Multi_Item_Variation_Store,
) -> Array_Of_Offsets(Multi_Item_Variation_Data, font_types.Offset32, struct {}) {
	data := multi_item_variation_store_offset_data(self)
	offsets := multi_item_variation_store_variation_data_offsets(self)
	return array_of_offsets_make(Multi_Item_Variation_Data, offsets, data)
}

multi_item_variation_store_format_byte_range :: proc(self: ^Multi_Item_Variation_Store) -> Range(int) {
	return {0, size_of(u16)}
}

multi_item_variation_store_region_list_offset_byte_range :: proc(self: ^Multi_Item_Variation_Store) -> Range(int) {
	start := multi_item_variation_store_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

multi_item_variation_store_variation_data_count_byte_range :: proc(self: ^Multi_Item_Variation_Store) -> Range(int) {
	start := multi_item_variation_store_region_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

multi_item_variation_store_variation_data_offsets_byte_range :: proc(self: ^Multi_Item_Variation_Store) -> Range(int) {
	variation_data_count := multi_item_variation_store_variation_data_count(self)
	start := multi_item_variation_store_variation_data_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(variation_data_count), size_of(font_types.Offset32)),
	)
	return {start, end}
}

#assert(MULTI_ITEM_VARIATION_STORE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

sparse_variation_region_list_min_byte_range :: proc(self: ^Sparse_Variation_Region_List) -> Range(int) {
	return {0, sparse_variation_region_list_region_offsets_byte_range(self).end}
}

// impl(FontRead)
sparse_variation_region_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sparse_Variation_Region_List {
	table_data := table_data_read(
		Sparse_Variation_Region_List_Fixed_Header,
		data,
		SPARSE_VARIATION_REGION_LIST_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sparse_Variation_Region_List_Fixed_Header :: struct {
	region_count: font_types.Big_Endian(u32),
}

#assert(size_of(Sparse_Variation_Region_List_Fixed_Header) <= SPARSE_VARIATION_REGION_LIST_MIN_SIZE)
#assert(align_of(Sparse_Variation_Region_List_Fixed_Header) == 1)

Sparse_Variation_Region_List :: struct {
	data: font_types.Table_Data(Sparse_Variation_Region_List_Fixed_Header),
}

SPARSE_VARIATION_REGION_LIST_MIN_SIZE :: size_of(u32)

// The table's data, from whose start its offsets count.
sparse_variation_region_list_offset_data :: #force_inline proc(self: ^Sparse_Variation_Region_List) -> Font_Data {
	return {self.data.data}
}

sparse_variation_region_list_region_count :: proc(self: ^Sparse_Variation_Region_List) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).region_count)
}

sparse_variation_region_list_region_offsets :: proc(
	self: ^Sparse_Variation_Region_List,
) -> []font_types.Big_Endian(font_types.Offset32) {
	range := sparse_variation_region_list_region_offsets_byte_range(self)
	data := sparse_variation_region_list_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `sparse_variation_region_list_region_offsets`.
sparse_variation_region_list_regions :: proc(
	self: ^Sparse_Variation_Region_List,
) -> Array_Of_Offsets(Sparse_Variation_Region, font_types.Offset32, struct {}) {
	data := sparse_variation_region_list_offset_data(self)
	offsets := sparse_variation_region_list_region_offsets(self)
	return array_of_offsets_make(Sparse_Variation_Region, offsets, data)
}

sparse_variation_region_list_region_count_byte_range :: proc(self: ^Sparse_Variation_Region_List) -> Range(int) {
	return {0, size_of(u32)}
}

sparse_variation_region_list_region_offsets_byte_range :: proc(self: ^Sparse_Variation_Region_List) -> Range(int) {
	region_count := sparse_variation_region_list_region_count(self)
	start := sparse_variation_region_list_region_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(region_count), size_of(font_types.Offset32)),
	)
	return {start, end}
}

#assert(SPARSE_VARIATION_REGION_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
sparse_variation_region_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sparse_Variation_Region {
	table_data := table_data_read(
		Sparse_Variation_Region_Fixed_Header,
		data,
		SPARSE_VARIATION_REGION_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sparse_Variation_Region_Fixed_Header :: struct {
	region_axis_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sparse_Variation_Region_Fixed_Header) <= SPARSE_VARIATION_REGION_MIN_SIZE)
#assert(align_of(Sparse_Variation_Region_Fixed_Header) == 1)

Sparse_Variation_Region :: struct {
	data: font_types.Table_Data(Sparse_Variation_Region_Fixed_Header),
}

SPARSE_VARIATION_REGION_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
sparse_variation_region_offset_data :: #force_inline proc(self: ^Sparse_Variation_Region) -> Font_Data {
	return {self.data.data}
}

sparse_variation_region_region_axis_count :: proc(self: ^Sparse_Variation_Region) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).region_axis_count)
}

sparse_variation_region_axis_coordinate_offsets :: proc(
	self: ^Sparse_Variation_Region,
) -> []font_types.Big_Endian(font_types.Offset32) {
	range := sparse_variation_region_axis_coordinate_offsets_byte_range(self)
	data := sparse_variation_region_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `sparse_variation_region_axis_coordinate_offsets`.
sparse_variation_region_axis_coordinates :: proc(
	self: ^Sparse_Variation_Region,
) -> Array_Of_Offsets(Sparse_Region_Axis_Coordinates, font_types.Offset32, struct {}) {
	data := sparse_variation_region_offset_data(self)
	offsets := sparse_variation_region_axis_coordinate_offsets(self)
	return array_of_offsets_make(Sparse_Region_Axis_Coordinates, offsets, data)
}

sparse_variation_region_region_axis_count_byte_range :: proc(self: ^Sparse_Variation_Region) -> Range(int) {
	return {0, size_of(u16)}
}

sparse_variation_region_axis_coordinate_offsets_byte_range :: proc(self: ^Sparse_Variation_Region) -> Range(int) {
	region_axis_count := sparse_variation_region_region_axis_count(self)
	start := sparse_variation_region_region_axis_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(region_axis_count), size_of(font_types.Offset32)),
	)
	return {start, end}
}

#assert(SPARSE_VARIATION_REGION_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
sparse_region_axis_coordinates_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sparse_Region_Axis_Coordinates {
	table_data := table_data_read(
		Sparse_Region_Axis_Coordinates_Fixed_Header,
		data,
		SPARSE_REGION_AXIS_COORDINATES_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sparse_Region_Axis_Coordinates_Fixed_Header :: struct {
	axis_index: font_types.Big_Endian(u16),
	start:      font_types.Big_Endian(font_types.F2_Dot14),
	peak:       font_types.Big_Endian(font_types.F2_Dot14),
	end:        font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Sparse_Region_Axis_Coordinates_Fixed_Header) <= SPARSE_REGION_AXIS_COORDINATES_MIN_SIZE)
#assert(align_of(Sparse_Region_Axis_Coordinates_Fixed_Header) == 1)

Sparse_Region_Axis_Coordinates :: struct {
	data: font_types.Table_Data(Sparse_Region_Axis_Coordinates_Fixed_Header),
}

SPARSE_REGION_AXIS_COORDINATES_MIN_SIZE ::
	size_of(u16) + size_of(font_types.F2_Dot14) + size_of(font_types.F2_Dot14) + size_of(font_types.F2_Dot14)

sparse_region_axis_coordinates_axis_index :: proc(self: ^Sparse_Region_Axis_Coordinates) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_index)
}

sparse_region_axis_coordinates_start :: proc(self: ^Sparse_Region_Axis_Coordinates) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).start)
}

sparse_region_axis_coordinates_peak :: proc(self: ^Sparse_Region_Axis_Coordinates) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).peak)
}

sparse_region_axis_coordinates_end :: proc(self: ^Sparse_Region_Axis_Coordinates) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).end)
}

#assert(SPARSE_REGION_AXIS_COORDINATES_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

multi_item_variation_data_min_byte_range :: proc(self: ^Multi_Item_Variation_Data) -> Range(int) {
	return {0, multi_item_variation_data_delta_sets_offset_byte_range(self).end}
}

// impl(FontRead)
multi_item_variation_data_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Multi_Item_Variation_Data {
	table_data := table_data_read(
		Multi_Item_Variation_Data_Fixed_Header,
		data,
		MULTI_ITEM_VARIATION_DATA_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Multi_Item_Variation_Data_Fixed_Header :: struct {
	format:             u8,
	region_index_count: font_types.Big_Endian(u16),
}

#assert(size_of(Multi_Item_Variation_Data_Fixed_Header) <= MULTI_ITEM_VARIATION_DATA_MIN_SIZE)
#assert(align_of(Multi_Item_Variation_Data_Fixed_Header) == 1)

Multi_Item_Variation_Data :: struct {
	data: font_types.Table_Data(Multi_Item_Variation_Data_Fixed_Header),
}

MULTI_ITEM_VARIATION_DATA_MIN_SIZE :: size_of(u8) + size_of(u16) + size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
multi_item_variation_data_offset_data :: #force_inline proc(self: ^Multi_Item_Variation_Data) -> Font_Data {
	return {self.data.data}
}

multi_item_variation_data_format :: proc(self: ^Multi_Item_Variation_Data) -> u8 {
	return font_types.table_data_header(self.data).format
}

multi_item_variation_data_region_index_count :: proc(self: ^Multi_Item_Variation_Data) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).region_index_count)
}

multi_item_variation_data_region_indices :: proc(self: ^Multi_Item_Variation_Data) -> []font_types.Big_Endian(u16) {
	range := multi_item_variation_data_region_indices_byte_range(self)
	data := multi_item_variation_data_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(u16), range) or_else nil
}

multi_item_variation_data_delta_sets_offset :: proc(self: ^Multi_Item_Variation_Data) -> font_types.Offset32 {
	range := multi_item_variation_data_delta_sets_offset_byte_range(self)
	data := multi_item_variation_data_offset_data(self)
	return font_data_read_at(data, font_types.Offset32, range.start) or_else 0
}

// Attempt to resolve `delta_sets_offset`.
multi_item_variation_data_delta_sets :: proc(self: ^Multi_Item_Variation_Data) -> (value: V2_Index, err: Read_Error) {
	data := multi_item_variation_data_offset_data(self)
	return offset_resolve(multi_item_variation_data_delta_sets_offset(self), V2_Index, data)
}

multi_item_variation_data_format_byte_range :: proc(self: ^Multi_Item_Variation_Data) -> Range(int) {
	return {0, size_of(u8)}
}

multi_item_variation_data_region_index_count_byte_range :: proc(self: ^Multi_Item_Variation_Data) -> Range(int) {
	start := multi_item_variation_data_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

multi_item_variation_data_region_indices_byte_range :: proc(self: ^Multi_Item_Variation_Data) -> Range(int) {
	region_index_count := multi_item_variation_data_region_index_count(self)
	start := multi_item_variation_data_region_index_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(region_index_count), size_of(u16)))
	return {start, end}
}

multi_item_variation_data_delta_sets_offset_byte_range :: proc(self: ^Multi_Item_Variation_Data) -> Range(int) {
	start := multi_item_variation_data_region_indices_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

#assert(MULTI_ITEM_VARIATION_DATA_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

condition_list_min_byte_range :: proc(self: ^Condition_List) -> Range(int) {
	return {0, condition_list_condition_offsets_byte_range(self).end}
}

// impl(FontRead)
condition_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Condition_List {
	table_data := table_data_read(Condition_List_Fixed_Header, data, CONDITION_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Condition_List_Fixed_Header :: struct {
	condition_count: font_types.Big_Endian(u32),
}

#assert(size_of(Condition_List_Fixed_Header) <= CONDITION_LIST_MIN_SIZE)
#assert(align_of(Condition_List_Fixed_Header) == 1)

Condition_List :: struct {
	data: font_types.Table_Data(Condition_List_Fixed_Header),
}

CONDITION_LIST_MIN_SIZE :: size_of(u32)

// The table's data, from whose start its offsets count.
condition_list_offset_data :: #force_inline proc(self: ^Condition_List) -> Font_Data {
	return {self.data.data}
}

condition_list_condition_count :: proc(self: ^Condition_List) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).condition_count)
}

condition_list_condition_offsets :: proc(self: ^Condition_List) -> []font_types.Big_Endian(font_types.Offset32) {
	range := condition_list_condition_offsets_byte_range(self)
	data := condition_list_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `condition_list_condition_offsets`.
condition_list_conditions :: proc(
	self: ^Condition_List,
) -> Array_Of_Offsets(Condition, font_types.Offset32, struct {}) {
	data := condition_list_offset_data(self)
	offsets := condition_list_condition_offsets(self)
	return array_of_offsets_make(Condition, offsets, data)
}

condition_list_condition_count_byte_range :: proc(self: ^Condition_List) -> Range(int) {
	return {0, size_of(u32)}
}

condition_list_condition_offsets_byte_range :: proc(self: ^Condition_List) -> Range(int) {
	condition_count := condition_list_condition_count(self)
	start := condition_list_condition_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(condition_count), size_of(font_types.Offset32)),
	)
	return {start, end}
}

#assert(CONDITION_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Flags used in the byte stream of a `Varc_Component`.
//
// <https://github.com/harfbuzz/boring-expansion-spec/blob/main/VARC.md#variable-component-flags>
//
// Combine them with `|`, `&` and `~`. `varc_flags_not` is the complement within
// the defined flags.
Varc_Flags :: distinct u32

VARC_FLAGS_RESET_UNSPECIFIED_AXES :: Varc_Flags(0b0000_0000_0000_0001)

VARC_FLAGS_HAVE_AXES :: Varc_Flags(0b0000_0000_0000_0010)

VARC_FLAGS_AXIS_VALUES_HAVE_VARIATION :: Varc_Flags(0b0000_0000_0000_0100)

VARC_FLAGS_TRANSFORM_HAS_VARIATION :: Varc_Flags(0b0000_0000_0000_1000)

VARC_FLAGS_HAVE_TRANSLATE_X :: Varc_Flags(0b0000_0000_0001_0000)

VARC_FLAGS_HAVE_TRANSLATE_Y :: Varc_Flags(0b0000_0000_0010_0000)

VARC_FLAGS_HAVE_ROTATION :: Varc_Flags(0b0000_0000_0100_0000)

VARC_FLAGS_HAVE_CONDITION :: Varc_Flags(0b0000_0000_1000_0000)

VARC_FLAGS_HAVE_SCALE_X :: Varc_Flags(0b0000_0001_0000_0000)

VARC_FLAGS_HAVE_SCALE_Y :: Varc_Flags(0b0000_0010_0000_0000)

VARC_FLAGS_HAVE_TCENTER_X :: Varc_Flags(0b0000_0100_0000_0000)

VARC_FLAGS_HAVE_TCENTER_Y :: Varc_Flags(0b0000_1000_0000_0000)

VARC_FLAGS_GID_IS_24BIT :: Varc_Flags(0b0001_0000_0000_0000)

VARC_FLAGS_HAVE_SKEW_X :: Varc_Flags(0b0010_0000_0000_0000)

VARC_FLAGS_HAVE_SKEW_Y :: Varc_Flags(0b0100_0000_0000_0000)

VARC_FLAGS_RESERVED_MASK :: Varc_Flags(0xFFFF8000)

// All flags.
VARC_FLAGS_ALL ::
	VARC_FLAGS_RESET_UNSPECIFIED_AXES |
	VARC_FLAGS_HAVE_AXES |
	VARC_FLAGS_AXIS_VALUES_HAVE_VARIATION |
	VARC_FLAGS_TRANSFORM_HAS_VARIATION |
	VARC_FLAGS_HAVE_TRANSLATE_X |
	VARC_FLAGS_HAVE_TRANSLATE_Y |
	VARC_FLAGS_HAVE_ROTATION |
	VARC_FLAGS_HAVE_CONDITION |
	VARC_FLAGS_HAVE_SCALE_X |
	VARC_FLAGS_HAVE_SCALE_Y |
	VARC_FLAGS_HAVE_TCENTER_X |
	VARC_FLAGS_HAVE_TCENTER_Y |
	VARC_FLAGS_GID_IS_24BIT |
	VARC_FLAGS_HAVE_SKEW_X |
	VARC_FLAGS_HAVE_SKEW_Y |
	VARC_FLAGS_RESERVED_MASK

// Convert from underlying bit representation, unless that
// representation contains bits that do not correspond to a flag.
varc_flags_from_bits :: #force_inline proc "contextless" (bits_: u32) -> (value: Varc_Flags, ok: bool) {
	if (bits_ & ~u32(VARC_FLAGS_ALL)) == 0 {
		return Varc_Flags(bits_), true
	}
	return {}, false
}

// Drops the bits that aren't flags.
varc_flags_from_bits_truncate :: #force_inline proc "contextless" (bits_: u32) -> Varc_Flags {
	return Varc_Flags(bits_ & u32(VARC_FLAGS_ALL))
}

// Returns `true` if no flags are currently stored.
varc_flags_is_empty :: #force_inline proc "contextless" (self: Varc_Flags) -> bool {
	return u32(self) == u32(Varc_Flags(0))
}

// Returns `true` if there are flags common to both `self` and `other`.
varc_flags_intersects :: #force_inline proc "contextless" (self: Varc_Flags, other: Varc_Flags) -> bool {
	return !varc_flags_is_empty(self & other)
}

// Returns `true` if all of the flags in `other` are contained within `self`.
varc_flags_contains :: #force_inline proc "contextless" (self: Varc_Flags, other: Varc_Flags) -> bool {
	return (self & other) == other
}

// Inserts the specified flags in-place.
varc_flags_insert :: #force_inline proc "contextless" (self: ^Varc_Flags, other: Varc_Flags) {
	self^ |= other
}

// Removes the specified flags in-place.
varc_flags_remove :: #force_inline proc "contextless" (self: ^Varc_Flags, other: Varc_Flags) {
	self^ &= ~other
}

// Toggles the specified flags in-place.
varc_flags_toggle :: #force_inline proc "contextless" (self: ^Varc_Flags, other: Varc_Flags) {
	self^ ~= other
}

// Returns the intersection between the flags in `self` and
// `other`.
//
// Specifically, the returned set contains only the flags which are
// present in *both* `self` *and* `other`.
//
// This is equivalent to using the `&` operator, as in `flags & other`.
@(require_results)
varc_flags_intersection :: #force_inline proc "contextless" (self: Varc_Flags, other: Varc_Flags) -> Varc_Flags {
	return self & other
}

// Returns the union of between the flags in `self` and `other`.
//
// Specifically, the returned set contains all flags which are
// present in *either* `self` *or* `other`, including any which are
// present in both.
//
// This is equivalent to using the `|` operator, as in `flags | other`.
@(require_results)
varc_flags_union :: #force_inline proc "contextless" (self: Varc_Flags, other: Varc_Flags) -> Varc_Flags {
	return self | other
}

// Returns the difference between the flags in `self` and `other`.
//
// Specifically, the returned set contains all flags present in
// `self`, except for the ones present in `other`.
@(require_results)
varc_flags_difference :: #force_inline proc "contextless" (self: Varc_Flags, other: Varc_Flags) -> Varc_Flags {
	return self & ~other
}

// The flags of `self` that aren't in `other`, as `varc_flags_difference`.
varc_flags_sub :: #force_inline proc "contextless" (self: Varc_Flags, other: Varc_Flags) -> Varc_Flags {
	return self & ~other
}

// The defined flags that aren't in `self`.
varc_flags_not :: #force_inline proc "contextless" (self: Varc_Flags) -> Varc_Flags {
	return ~self & VARC_FLAGS_ALL
}

// The names of the flags it contains, joined by ` | `, or `(empty)`.
varc_flags_debug_format :: proc(b: ^strings.Builder, self: Varc_Flags) {
	Member :: struct {
		name:  string,
		value: Varc_Flags,
	}
	members := [?]Member {
		{"RESET_UNSPECIFIED_AXES", VARC_FLAGS_RESET_UNSPECIFIED_AXES},
		{"HAVE_AXES", VARC_FLAGS_HAVE_AXES},
		{"AXIS_VALUES_HAVE_VARIATION", VARC_FLAGS_AXIS_VALUES_HAVE_VARIATION},
		{"TRANSFORM_HAS_VARIATION", VARC_FLAGS_TRANSFORM_HAS_VARIATION},
		{"HAVE_TRANSLATE_X", VARC_FLAGS_HAVE_TRANSLATE_X},
		{"HAVE_TRANSLATE_Y", VARC_FLAGS_HAVE_TRANSLATE_Y},
		{"HAVE_ROTATION", VARC_FLAGS_HAVE_ROTATION},
		{"HAVE_CONDITION", VARC_FLAGS_HAVE_CONDITION},
		{"HAVE_SCALE_X", VARC_FLAGS_HAVE_SCALE_X},
		{"HAVE_SCALE_Y", VARC_FLAGS_HAVE_SCALE_Y},
		{"HAVE_TCENTER_X", VARC_FLAGS_HAVE_TCENTER_X},
		{"HAVE_TCENTER_Y", VARC_FLAGS_HAVE_TCENTER_Y},
		{"GID_IS_24BIT", VARC_FLAGS_GID_IS_24BIT},
		{"HAVE_SKEW_X", VARC_FLAGS_HAVE_SKEW_X},
		{"HAVE_SKEW_Y", VARC_FLAGS_HAVE_SKEW_Y},
		{"RESERVED_MASK", VARC_FLAGS_RESERVED_MASK},
	}
	first := true
	for member in members {
		if varc_flags_contains(self, member.value) {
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
