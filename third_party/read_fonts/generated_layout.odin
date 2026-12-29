package mln_third_party_read_fonts

// `Layout_Feature` and `Layout_Lookup` are named apart from the `Feature` and
// `Lookup` of the AAT tables. A lookup list and a lookup don't know the type of
// their subtables: the procs that resolve them take it as `$T`. A `Lookup_Flag`
// is held as its `u16` in the fixed header.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

script_list_min_byte_range :: proc(self: ^Script_List) -> Range(int) {
	return {0, script_list_script_records_byte_range(self).end}
}

// impl(FontRead)
script_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Script_List {
	table_data := table_data_read(Script_List_Fixed_Header, data, SCRIPT_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Script_List_Fixed_Header :: struct {
	script_count: font_types.Big_Endian(u16),
}

#assert(size_of(Script_List_Fixed_Header) <= SCRIPT_LIST_MIN_SIZE)
#assert(align_of(Script_List_Fixed_Header) == 1)

// [Script List Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#script-list-table-and-script-record)
Script_List :: struct {
	data: font_types.Table_Data(Script_List_Fixed_Header),
}

SCRIPT_LIST_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
script_list_offset_data :: #force_inline proc(self: ^Script_List) -> Font_Data {
	return {self.data.data}
}

// Number of ScriptRecords
script_list_script_count :: proc(self: ^Script_List) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).script_count)
}

// Array of ScriptRecords, listed alphabetically by script tag
script_list_script_records :: proc(self: ^Script_List) -> []Script_Record {
	range := script_list_script_records_byte_range(self)
	return font_data_read_array(script_list_offset_data(self), Script_Record, range) or_else nil
}

script_list_script_count_byte_range :: proc(self: ^Script_List) -> Range(int) {
	return {0, size_of(u16)}
}

script_list_script_records_byte_range :: proc(self: ^Script_List) -> Range(int) {
	script_count := script_list_script_count(self)
	start := script_list_script_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(script_count), size_of(Script_Record)))
	return {start, end}
}

#assert(SCRIPT_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// [Script Record](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#script-list-table-and-script-record)
Script_Record :: struct {
	// 4-byte script tag identifier
	script_tag:    font_types.Big_Endian(font_types.Tag),
	// Offset to Script table, from beginning of ScriptList
	script_offset: font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Script_Record) == size_of(font_types.Tag) + size_of(font_types.Offset16))
#assert(align_of(Script_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Script_Record))

// 4-byte script tag identifier
script_record_script_tag :: proc(self: Script_Record) -> font_types.Tag {
	return font_types.big_endian_get(self.script_tag)
}

// Offset to Script table, from beginning of ScriptList
script_record_script_offset :: proc(self: Script_Record) -> font_types.Offset16 {
	return font_types.big_endian_get(self.script_offset)
}

// Offset to Script table, from beginning of ScriptList
//
// `data` is the parent table's `offset_data`.
script_record_script :: proc(self: Script_Record, data: Font_Data) -> (value: Script, err: Read_Error) {
	return offset_resolve(script_record_script_offset(self), Script, data)
}

// impl(FontRead)
script_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Script {
	table_data := table_data_read(Script_Fixed_Header, data, SCRIPT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Script_Fixed_Header :: struct {
	default_lang_sys_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	lang_sys_count:          font_types.Big_Endian(u16),
}

#assert(size_of(Script_Fixed_Header) <= SCRIPT_MIN_SIZE)
#assert(align_of(Script_Fixed_Header) == 1)

// [Script Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#script-table-and-language-system-record)
Script :: struct {
	data: font_types.Table_Data(Script_Fixed_Header),
}

SCRIPT_MIN_SIZE :: size_of(font_types.Nullable(font_types.Offset16)) + size_of(u16)

// The table's data, from whose start its offsets count.
script_offset_data :: #force_inline proc(self: ^Script) -> Font_Data {
	return {self.data.data}
}

// Offset to default LangSys table, from beginning of Script table
// — may be NULL
script_default_lang_sys_offset :: proc(self: ^Script) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).default_lang_sys_offset)
}

// Number of LangSysRecords for this script — excluding the
// default LangSys
script_lang_sys_count :: proc(self: ^Script) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lang_sys_count)
}

// Array of LangSysRecords, listed alphabetically by LangSys tag
script_lang_sys_records :: proc(self: ^Script) -> []Lang_Sys_Record {
	range := script_lang_sys_records_byte_range(self)
	return font_data_read_array(script_offset_data(self), Lang_Sys_Record, range) or_else nil
}

script_default_lang_sys_offset_byte_range :: proc(self: ^Script) -> Range(int) {
	return {0, size_of(font_types.Nullable(font_types.Offset16))}
}

script_lang_sys_count_byte_range :: proc(self: ^Script) -> Range(int) {
	start := script_default_lang_sys_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

script_lang_sys_records_byte_range :: proc(self: ^Script) -> Range(int) {
	lang_sys_count := script_lang_sys_count(self)
	start := script_lang_sys_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(lang_sys_count), size_of(Lang_Sys_Record)))
	return {start, end}
}

#assert(SCRIPT_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Attempt to resolve `script_default_lang_sys_offset`.
//
// `ok` is false for a null offset.
script_default_lang_sys :: proc(self: ^Script) -> (value: Lang_Sys, err: Read_Error, ok: bool) {
	data := script_offset_data(self)
	return nullable_resolve(script_default_lang_sys_offset(self), Lang_Sys, data)
}

Lang_Sys_Record :: struct {
	// 4-byte LangSysTag identifier
	lang_sys_tag:    font_types.Big_Endian(font_types.Tag),
	// Offset to LangSys table, from beginning of Script table
	lang_sys_offset: font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Lang_Sys_Record) == size_of(font_types.Tag) + size_of(font_types.Offset16))
#assert(align_of(Lang_Sys_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Lang_Sys_Record))

// 4-byte LangSysTag identifier
lang_sys_record_lang_sys_tag :: proc(self: Lang_Sys_Record) -> font_types.Tag {
	return font_types.big_endian_get(self.lang_sys_tag)
}

// Offset to LangSys table, from beginning of Script table
lang_sys_record_lang_sys_offset :: proc(self: Lang_Sys_Record) -> font_types.Offset16 {
	return font_types.big_endian_get(self.lang_sys_offset)
}

// Offset to LangSys table, from beginning of Script table
//
// `data` is the parent table's `offset_data`.
lang_sys_record_lang_sys :: proc(self: Lang_Sys_Record, data: Font_Data) -> (value: Lang_Sys, err: Read_Error) {
	return offset_resolve(lang_sys_record_lang_sys_offset(self), Lang_Sys, data)
}

// impl(FontRead)
lang_sys_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lang_Sys {
	table_data := table_data_read(Lang_Sys_Fixed_Header, data, LANG_SYS_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lang_Sys_Fixed_Header :: struct {
	lookup_order_offset:    font_types.Big_Endian(u16),
	required_feature_index: font_types.Big_Endian(u16),
	feature_index_count:    font_types.Big_Endian(u16),
}

#assert(size_of(Lang_Sys_Fixed_Header) <= LANG_SYS_MIN_SIZE)
#assert(align_of(Lang_Sys_Fixed_Header) == 1)

// [Language System Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#language-system-table)
Lang_Sys :: struct {
	data: font_types.Table_Data(Lang_Sys_Fixed_Header),
}

LANG_SYS_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
lang_sys_offset_data :: #force_inline proc(self: ^Lang_Sys) -> Font_Data {
	return {self.data.data}
}

// Index of a feature required for this language system; if no
// required features = 0xFFFF
lang_sys_required_feature_index :: proc(self: ^Lang_Sys) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).required_feature_index)
}

// Number of feature index values for this language system —
// excludes the required feature
lang_sys_feature_index_count :: proc(self: ^Lang_Sys) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).feature_index_count)
}

// Array of indices into the FeatureList, in arbitrary order
lang_sys_feature_indices :: proc(self: ^Lang_Sys) -> []font_types.Big_Endian(u16) {
	range := lang_sys_feature_indices_byte_range(self)
	return font_data_read_array(lang_sys_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

lang_sys_lookup_order_offset_byte_range :: proc(self: ^Lang_Sys) -> Range(int) {
	return {0, size_of(u16)}
}

lang_sys_required_feature_index_byte_range :: proc(self: ^Lang_Sys) -> Range(int) {
	start := lang_sys_lookup_order_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lang_sys_feature_index_count_byte_range :: proc(self: ^Lang_Sys) -> Range(int) {
	start := lang_sys_required_feature_index_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lang_sys_feature_indices_byte_range :: proc(self: ^Lang_Sys) -> Range(int) {
	feature_index_count := lang_sys_feature_index_count(self)
	start := lang_sys_feature_index_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(feature_index_count), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

#assert(LANG_SYS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

feature_list_min_byte_range :: proc(self: ^Feature_List) -> Range(int) {
	return {0, feature_list_feature_records_byte_range(self).end}
}

// impl(FontRead)
feature_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Feature_List {
	table_data := table_data_read(Feature_List_Fixed_Header, data, FEATURE_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Feature_List_Fixed_Header :: struct {
	feature_count: font_types.Big_Endian(u16),
}

#assert(size_of(Feature_List_Fixed_Header) <= FEATURE_LIST_MIN_SIZE)
#assert(align_of(Feature_List_Fixed_Header) == 1)

// [Feature List Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#feature-list-table)
Feature_List :: struct {
	data: font_types.Table_Data(Feature_List_Fixed_Header),
}

FEATURE_LIST_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
feature_list_offset_data :: #force_inline proc(self: ^Feature_List) -> Font_Data {
	return {self.data.data}
}

// Number of FeatureRecords in this table
feature_list_feature_count :: proc(self: ^Feature_List) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).feature_count)
}

// Array of FeatureRecords — zero-based (first feature has
// FeatureIndex = 0), listed alphabetically by feature tag
feature_list_feature_records :: proc(self: ^Feature_List) -> []Feature_Record {
	range := feature_list_feature_records_byte_range(self)
	return font_data_read_array(feature_list_offset_data(self), Feature_Record, range) or_else nil
}

feature_list_feature_count_byte_range :: proc(self: ^Feature_List) -> Range(int) {
	return {0, size_of(u16)}
}

feature_list_feature_records_byte_range :: proc(self: ^Feature_List) -> Range(int) {
	feature_count := feature_list_feature_count(self)
	start := feature_list_feature_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(feature_count), size_of(Feature_Record)))
	return {start, end}
}

#assert(FEATURE_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Part of `Feature_List`
Feature_Record :: struct {
	// 4-byte feature identification tag
	feature_tag:    font_types.Big_Endian(font_types.Tag),
	// Offset to Feature table, from beginning of FeatureList
	feature_offset: font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Feature_Record) == size_of(font_types.Tag) + size_of(font_types.Offset16))
#assert(align_of(Feature_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Feature_Record))

// 4-byte feature identification tag
feature_record_feature_tag :: proc(self: Feature_Record) -> font_types.Tag {
	return font_types.big_endian_get(self.feature_tag)
}

// Offset to Feature table, from beginning of FeatureList
feature_record_feature_offset :: proc(self: Feature_Record) -> font_types.Offset16 {
	return font_types.big_endian_get(self.feature_offset)
}

// Offset to Feature table, from beginning of FeatureList
//
// `data` is the parent table's `offset_data`.
feature_record_feature :: proc(self: Feature_Record, data: Font_Data) -> (value: Layout_Feature, err: Read_Error) {
	return offset_resolve_with_args(
		feature_record_feature_offset(self),
		Layout_Feature,
		data,
		feature_record_feature_tag(self),
	)
}

// impl(FontRead)
//
// `args` is the feature's tag.
layout_feature_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: font_types.Tag,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Layout_Feature {
	table_data := table_data_read(Layout_Feature_Fixed_Header, data, LAYOUT_FEATURE_MIN_SIZE) or_return
	return {data = table_data, feature_tag = args}, nil
}

// The fields at the start of the table, which are read directly.
Layout_Feature_Fixed_Header :: struct {
	feature_params_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	lookup_index_count:    font_types.Big_Endian(u16),
}

#assert(size_of(Layout_Feature_Fixed_Header) <= LAYOUT_FEATURE_MIN_SIZE)
#assert(align_of(Layout_Feature_Fixed_Header) == 1)

// [Feature Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#feature-table)
//
// Its `featureParams` are not read.
Layout_Feature :: struct {
	data:        font_types.Table_Data(Layout_Feature_Fixed_Header),
	feature_tag: font_types.Tag,
}

LAYOUT_FEATURE_MIN_SIZE :: size_of(font_types.Nullable(font_types.Offset16)) + size_of(u16)

// The table's data, from whose start its offsets count.
layout_feature_offset_data :: #force_inline proc(self: ^Layout_Feature) -> Font_Data {
	return {self.data.data}
}

// Offset from start of Feature table to FeatureParams table, if defined for the feature and present, else NULL
layout_feature_feature_params_offset :: proc(self: ^Layout_Feature) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).feature_params_offset)
}

// Number of LookupList indices for this feature
layout_feature_lookup_index_count :: proc(self: ^Layout_Feature) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_index_count)
}

// Array of indices into the LookupList — zero-based (first
// lookup is LookupListIndex = 0)
layout_feature_lookup_list_indices :: proc(self: ^Layout_Feature) -> []font_types.Big_Endian(u16) {
	range := layout_feature_lookup_list_indices_byte_range(self)
	return font_data_read_array(layout_feature_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

layout_feature_feature_params_offset_byte_range :: proc(self: ^Layout_Feature) -> Range(int) {
	return {0, size_of(font_types.Nullable(font_types.Offset16))}
}

layout_feature_lookup_index_count_byte_range :: proc(self: ^Layout_Feature) -> Range(int) {
	start := layout_feature_feature_params_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

layout_feature_lookup_list_indices_byte_range :: proc(self: ^Layout_Feature) -> Range(int) {
	lookup_index_count := layout_feature_lookup_index_count(self)
	start := layout_feature_lookup_index_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(lookup_index_count), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

#assert(LAYOUT_FEATURE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

lookup_list_min_byte_range :: proc(self: ^Lookup_List) -> Range(int) {
	return {0, lookup_list_lookup_offsets_byte_range(self).end}
}

lookup_list_min_table_bytes :: proc(self: ^Lookup_List) -> []u8 {
	data, _ := font_data_slice(lookup_list_offset_data(self), lookup_list_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
lookup_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup_List {
	table_data := table_data_read(Lookup_List_Fixed_Header, data, LOOKUP_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup_List_Fixed_Header :: struct {
	lookup_count: font_types.Big_Endian(u16),
}

#assert(size_of(Lookup_List_Fixed_Header) <= LOOKUP_LIST_MIN_SIZE)
#assert(align_of(Lookup_List_Fixed_Header) == 1)

// [Lookup List Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#lookup-list-table)
Lookup_List :: struct {
	data: font_types.Table_Data(Lookup_List_Fixed_Header),
}

LOOKUP_LIST_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
lookup_list_offset_data :: #force_inline proc(self: ^Lookup_List) -> Font_Data {
	return {self.data.data}
}

// Number of lookups in this table
lookup_list_lookup_count :: proc(self: ^Lookup_List) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_count)
}

// Array of offsets to Lookup tables, from beginning of LookupList
// — zero based (first lookup is Lookup index = 0)
lookup_list_lookup_offsets :: proc(self: ^Lookup_List) -> []font_types.Big_Endian(font_types.Offset16) {
	range := lookup_list_lookup_offsets_byte_range(self)
	data := lookup_list_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `lookup_list_lookup_offsets`, whose
// targets are `T` (a `Layout_Lookup` reads every lookup's header).
lookup_list_lookups :: proc(self: ^Lookup_List, $T: typeid) -> Array_Of_Offsets(T, font_types.Offset16, struct {}) {
	data := lookup_list_offset_data(self)
	offsets := lookup_list_lookup_offsets(self)
	return array_of_offsets_make(T, offsets, data)
}

lookup_list_lookup_count_byte_range :: proc(self: ^Lookup_List) -> Range(int) {
	return {0, size_of(u16)}
}

lookup_list_lookup_offsets_byte_range :: proc(self: ^Lookup_List) -> Range(int) {
	lookup_count := lookup_list_lookup_count(self)
	start := lookup_list_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(lookup_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(LOOKUP_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

layout_lookup_min_byte_range :: proc(self: ^Layout_Lookup) -> Range(int) {
	return {0, layout_lookup_subtable_offsets_byte_range(self).end}
}

// The lookup type, the table's first field.
layout_lookup_read_discriminant :: proc(data: Font_Data) -> (value: u16, err: Read_Error) {
	return font_data_read_at(data, u16, 0)
}

// impl(FontRead)
layout_lookup_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Layout_Lookup {
	table_data := table_data_read(Layout_Lookup_Fixed_Header, data, LAYOUT_LOOKUP_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Layout_Lookup_Fixed_Header :: struct {
	lookup_type:     font_types.Big_Endian(u16),
	lookup_flag:     font_types.Big_Endian(u16),
	sub_table_count: font_types.Big_Endian(u16),
}

#assert(size_of(Layout_Lookup_Fixed_Header) <= LAYOUT_LOOKUP_MIN_SIZE)
#assert(align_of(Layout_Lookup_Fixed_Header) == 1)

// [Lookup Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#lookup-table)
Layout_Lookup :: struct {
	data: font_types.Table_Data(Layout_Lookup_Fixed_Header),
}

LAYOUT_LOOKUP_MIN_SIZE :: size_of(u16) + size_of(Lookup_Flag) + size_of(u16)

// Resolve the provided offset from the start of this table.
layout_lookup_resolve_offset :: proc(self: ^Layout_Lookup, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, layout_lookup_offset_data(self))
}

// The table's data, from whose start its offsets count.
layout_lookup_offset_data :: #force_inline proc(self: ^Layout_Lookup) -> Font_Data {
	return {self.data.data}
}

// Different enumerations for GSUB and GPOS
layout_lookup_lookup_type :: proc(self: ^Layout_Lookup) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_type)
}

// Lookup qualifiers
layout_lookup_lookup_flag :: proc(self: ^Layout_Lookup) -> Lookup_Flag {
	return lookup_flag_from_raw(font_types.table_data_header(self.data).lookup_flag.raw)
}

// Number of subtables for this lookup
layout_lookup_sub_table_count :: proc(self: ^Layout_Lookup) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).sub_table_count)
}

// Array of offsets to lookup subtables, from beginning of Lookup
// table
layout_lookup_subtable_offsets :: proc(self: ^Layout_Lookup) -> []font_types.Big_Endian(font_types.Offset16) {
	range := layout_lookup_subtable_offsets_byte_range(self)
	data := layout_lookup_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `layout_lookup_subtable_offsets`, whose
// targets are `T`.
layout_lookup_subtables :: proc(
	self: ^Layout_Lookup,
	$T: typeid,
) -> Array_Of_Offsets(T, font_types.Offset16, struct {}) {
	data := layout_lookup_offset_data(self)
	offsets := layout_lookup_subtable_offsets(self)
	return array_of_offsets_make(T, offsets, data)
}

// Index (base 0) into GDEF mark glyph sets structure. This field
// is only present if the USE_MARK_FILTERING_SET lookup flag is
// set.
layout_lookup_mark_filtering_set :: proc(self: ^Layout_Lookup) -> (set: u16, ok: bool) {
	return font_data_read_optional(
		layout_lookup_offset_data(self),
		u16,
		layout_lookup_mark_filtering_set_byte_range(self),
	)
}

layout_lookup_lookup_type_byte_range :: proc(self: ^Layout_Lookup) -> Range(int) {
	return {0, size_of(u16)}
}

layout_lookup_lookup_flag_byte_range :: proc(self: ^Layout_Lookup) -> Range(int) {
	start := layout_lookup_lookup_type_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Lookup_Flag))}
}

layout_lookup_sub_table_count_byte_range :: proc(self: ^Layout_Lookup) -> Range(int) {
	start := layout_lookup_lookup_flag_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

layout_lookup_subtable_offsets_byte_range :: proc(self: ^Layout_Lookup) -> Range(int) {
	sub_table_count := layout_lookup_sub_table_count(self)
	start := layout_lookup_sub_table_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(sub_table_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

layout_lookup_mark_filtering_set_byte_range :: proc(self: ^Layout_Lookup) -> Range(int) {
	start := layout_lookup_subtable_offsets_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if lookup_flag_contains(layout_lookup_lookup_flag(self), LOOKUP_FLAG_USE_MARK_FILTERING_SET) else start
	return {start, end}
}

#assert(LAYOUT_LOOKUP_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
layout_lookup_default :: proc() -> Layout_Lookup {
	table_data, _ := font_types.table_data_make(Layout_Lookup_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

coverage_format1_min_byte_range :: proc(self: ^Coverage_Format1) -> Range(int) {
	return {0, coverage_format1_glyph_array_byte_range(self).end}
}

coverage_format1_min_table_bytes :: proc(self: ^Coverage_Format1) -> []u8 {
	data, _ := font_data_slice(coverage_format1_offset_data(self), coverage_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
coverage_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Coverage_Format1 {
	table_data := table_data_read(Coverage_Format1_Fixed_Header, data, COVERAGE_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Coverage_Format1_Fixed_Header :: struct {
	coverage_format: font_types.Big_Endian(u16),
	glyph_count:     font_types.Big_Endian(u16),
}

#assert(size_of(Coverage_Format1_Fixed_Header) <= COVERAGE_FORMAT1_MIN_SIZE)
#assert(align_of(Coverage_Format1_Fixed_Header) == 1)

// [Coverage Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#coverage-format-1)
Coverage_Format1 :: struct {
	data: font_types.Table_Data(Coverage_Format1_Fixed_Header),
}

COVERAGE_FORMAT1_FORMAT :: u16(1)

COVERAGE_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
coverage_format1_offset_data :: #force_inline proc(self: ^Coverage_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier — format = 1
coverage_format1_coverage_format :: proc(self: ^Coverage_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_format)
}

// Number of glyphs in the glyph array
coverage_format1_glyph_count :: proc(self: ^Coverage_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of glyph IDs — in numerical order
coverage_format1_glyph_array :: proc(self: ^Coverage_Format1) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := coverage_format1_glyph_array_byte_range(self)
	data := coverage_format1_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

coverage_format1_coverage_format_byte_range :: proc(self: ^Coverage_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

coverage_format1_glyph_count_byte_range :: proc(self: ^Coverage_Format1) -> Range(int) {
	start := coverage_format1_coverage_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

coverage_format1_glyph_array_byte_range :: proc(self: ^Coverage_Format1) -> Range(int) {
	glyph_count := coverage_format1_glyph_count(self)
	start := coverage_format1_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Glyph_Id16))),
	)
	return {start, end}
}

#assert(COVERAGE_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
coverage_format1_default :: proc() -> Coverage_Format1 {
	table_data, _ := font_types.table_data_make(
		Coverage_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

coverage_format2_min_byte_range :: proc(self: ^Coverage_Format2) -> Range(int) {
	return {0, coverage_format2_range_records_byte_range(self).end}
}

coverage_format2_min_table_bytes :: proc(self: ^Coverage_Format2) -> []u8 {
	data, _ := font_data_slice(coverage_format2_offset_data(self), coverage_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
coverage_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Coverage_Format2 {
	table_data := table_data_read(Coverage_Format2_Fixed_Header, data, COVERAGE_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Coverage_Format2_Fixed_Header :: struct {
	coverage_format: font_types.Big_Endian(u16),
	range_count:     font_types.Big_Endian(u16),
}

#assert(size_of(Coverage_Format2_Fixed_Header) <= COVERAGE_FORMAT2_MIN_SIZE)
#assert(align_of(Coverage_Format2_Fixed_Header) == 1)

// [Coverage Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#coverage-format-2)
Coverage_Format2 :: struct {
	data: font_types.Table_Data(Coverage_Format2_Fixed_Header),
}

COVERAGE_FORMAT2_FORMAT :: u16(2)

COVERAGE_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
coverage_format2_offset_data :: #force_inline proc(self: ^Coverage_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier — format = 2
coverage_format2_coverage_format :: proc(self: ^Coverage_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_format)
}

// Number of RangeRecords
coverage_format2_range_count :: proc(self: ^Coverage_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).range_count)
}

// Array of glyph ranges — ordered by startGlyphID.
coverage_format2_range_records :: proc(self: ^Coverage_Format2) -> []Range_Record {
	range := coverage_format2_range_records_byte_range(self)
	return font_data_read_array(coverage_format2_offset_data(self), Range_Record, range) or_else nil
}

coverage_format2_coverage_format_byte_range :: proc(self: ^Coverage_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

coverage_format2_range_count_byte_range :: proc(self: ^Coverage_Format2) -> Range(int) {
	start := coverage_format2_coverage_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

coverage_format2_range_records_byte_range :: proc(self: ^Coverage_Format2) -> Range(int) {
	range_count := coverage_format2_range_count(self)
	start := coverage_format2_range_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(range_count), size_of(Range_Record)))
	return {start, end}
}

// Used in [CoverageFormat2]
Range_Record :: struct {
	// First glyph ID in the range
	start_glyph_id:       font_types.Big_Endian(font_types.Glyph_Id16),
	// Last glyph ID in the range
	end_glyph_id:         font_types.Big_Endian(font_types.Glyph_Id16),
	// Coverage Index of first glyph ID in range
	start_coverage_index: font_types.Big_Endian(u16),
}

#assert(size_of(Range_Record) == size_of(font_types.Glyph_Id16) + size_of(font_types.Glyph_Id16) + size_of(u16))
#assert(align_of(Range_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Range_Record))

// First glyph ID in the range
range_record_start_glyph_id :: proc(self: Range_Record) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.start_glyph_id)
}

// Last glyph ID in the range
range_record_end_glyph_id :: proc(self: Range_Record) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.end_glyph_id)
}

// Coverage Index of first glyph ID in range
range_record_start_coverage_index :: proc(self: Range_Record) -> u16 {
	return font_types.big_endian_get(self.start_coverage_index)
}

// [Coverage Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#coverage-table)
//
// Its default is `coverage_table_default`, a format 1 table, not the zero
// value.
Coverage_Table :: union #no_nil {
	Coverage_Format1,
	Coverage_Format2,
	Coverage_Format3,
	Coverage_Format4,
}

coverage_table_default :: proc() -> Coverage_Table {
	return coverage_format1_default()
}

// Format identifier — format = 1
coverage_table_coverage_format :: proc(self: ^Coverage_Table) -> u16 {
	switch &item in self {
	case Coverage_Format1:
		return coverage_format1_coverage_format(&item)
	case Coverage_Format2:
		return coverage_format2_coverage_format(&item)
	case Coverage_Format3:
		return coverage_format3_coverage_format(&item)
	case Coverage_Format4:
		return coverage_format4_coverage_format(&item)
	}
	return 0
}

// impl(FontRead)
coverage_table_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Coverage_Table {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case COVERAGE_FORMAT1_FORMAT:
		return font_read_read(Coverage_Format1, data) or_return, nil
	case COVERAGE_FORMAT2_FORMAT:
		return font_read_read(Coverage_Format2, data) or_return, nil
	case COVERAGE_FORMAT3_FORMAT:
		return font_read_read(Coverage_Format3, data) or_return, nil
	case COVERAGE_FORMAT4_FORMAT:
		return font_read_read(Coverage_Format4, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

coverage_table_min_byte_range :: proc(self: ^Coverage_Table) -> Range(int) {
	switch &item in self {
	case Coverage_Format1:
		return coverage_format1_min_byte_range(&item)
	case Coverage_Format2:
		return coverage_format2_min_byte_range(&item)
	case Coverage_Format3:
		return coverage_format3_min_byte_range(&item)
	case Coverage_Format4:
		return coverage_format4_min_byte_range(&item)
	}
	return {}
}

coverage_table_min_table_bytes :: proc(self: ^Coverage_Table) -> []u8 {
	switch &item in self {
	case Coverage_Format1:
		return coverage_format1_min_table_bytes(&item)
	case Coverage_Format2:
		return coverage_format2_min_table_bytes(&item)
	case Coverage_Format3:
		return coverage_format3_min_table_bytes(&item)
	case Coverage_Format4:
		return coverage_format4_min_table_bytes(&item)
	}
	return nil
}

class_def_format1_min_byte_range :: proc(self: ^Class_Def_Format1) -> Range(int) {
	return {0, class_def_format1_class_value_array_byte_range(self).end}
}

class_def_format1_min_table_bytes :: proc(self: ^Class_Def_Format1) -> []u8 {
	data, _ := font_data_slice(class_def_format1_offset_data(self), class_def_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
class_def_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Def_Format1 {
	table_data := table_data_read(Class_Def_Format1_Fixed_Header, data, CLASS_DEF_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Class_Def_Format1_Fixed_Header :: struct {
	class_format:   font_types.Big_Endian(u16),
	start_glyph_id: font_types.Big_Endian(font_types.Glyph_Id16),
	glyph_count:    font_types.Big_Endian(u16),
}

#assert(size_of(Class_Def_Format1_Fixed_Header) <= CLASS_DEF_FORMAT1_MIN_SIZE)
#assert(align_of(Class_Def_Format1_Fixed_Header) == 1)

// [Class Definition Table Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#class-definition-table-format-1)
Class_Def_Format1 :: struct {
	data: font_types.Table_Data(Class_Def_Format1_Fixed_Header),
}

CLASS_DEF_FORMAT1_FORMAT :: u16(1)

CLASS_DEF_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Glyph_Id16) + size_of(u16)

// The table's data, from whose start its offsets count.
class_def_format1_offset_data :: #force_inline proc(self: ^Class_Def_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier — format = 1
class_def_format1_class_format :: proc(self: ^Class_Def_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_format)
}

// First glyph ID of the classValueArray
class_def_format1_start_glyph_id :: proc(self: ^Class_Def_Format1) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).start_glyph_id)
}

// Size of the classValueArray
class_def_format1_glyph_count :: proc(self: ^Class_Def_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of Class Values — one per glyph ID
class_def_format1_class_value_array :: proc(self: ^Class_Def_Format1) -> []font_types.Big_Endian(u16) {
	range := class_def_format1_class_value_array_byte_range(self)
	return font_data_read_array(class_def_format1_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

class_def_format1_class_format_byte_range :: proc(self: ^Class_Def_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

class_def_format1_start_glyph_id_byte_range :: proc(self: ^Class_Def_Format1) -> Range(int) {
	start := class_def_format1_class_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Glyph_Id16))}
}

class_def_format1_glyph_count_byte_range :: proc(self: ^Class_Def_Format1) -> Range(int) {
	start := class_def_format1_start_glyph_id_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

class_def_format1_class_value_array_byte_range :: proc(self: ^Class_Def_Format1) -> Range(int) {
	glyph_count := class_def_format1_glyph_count(self)
	start := class_def_format1_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

#assert(CLASS_DEF_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
class_def_format1_default :: proc() -> Class_Def_Format1 {
	table_data, _ := font_types.table_data_make(
		Class_Def_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

class_def_format2_min_byte_range :: proc(self: ^Class_Def_Format2) -> Range(int) {
	return {0, class_def_format2_class_range_records_byte_range(self).end}
}

class_def_format2_min_table_bytes :: proc(self: ^Class_Def_Format2) -> []u8 {
	data, _ := font_data_slice(class_def_format2_offset_data(self), class_def_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
class_def_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Def_Format2 {
	table_data := table_data_read(Class_Def_Format2_Fixed_Header, data, CLASS_DEF_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Class_Def_Format2_Fixed_Header :: struct {
	class_format:      font_types.Big_Endian(u16),
	class_range_count: font_types.Big_Endian(u16),
}

#assert(size_of(Class_Def_Format2_Fixed_Header) <= CLASS_DEF_FORMAT2_MIN_SIZE)
#assert(align_of(Class_Def_Format2_Fixed_Header) == 1)

// [Class Definition Table Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#class-definition-table-format-2)
Class_Def_Format2 :: struct {
	data: font_types.Table_Data(Class_Def_Format2_Fixed_Header),
}

CLASS_DEF_FORMAT2_FORMAT :: u16(2)

CLASS_DEF_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
class_def_format2_offset_data :: #force_inline proc(self: ^Class_Def_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier — format = 2
class_def_format2_class_format :: proc(self: ^Class_Def_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_format)
}

// Number of ClassRangeRecords
class_def_format2_class_range_count :: proc(self: ^Class_Def_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_range_count)
}

// Array of ClassRangeRecords — ordered by startGlyphID
class_def_format2_class_range_records :: proc(self: ^Class_Def_Format2) -> []Class_Range_Record {
	range := class_def_format2_class_range_records_byte_range(self)
	return font_data_read_array(class_def_format2_offset_data(self), Class_Range_Record, range) or_else nil
}

class_def_format2_class_format_byte_range :: proc(self: ^Class_Def_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

class_def_format2_class_range_count_byte_range :: proc(self: ^Class_Def_Format2) -> Range(int) {
	start := class_def_format2_class_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

class_def_format2_class_range_records_byte_range :: proc(self: ^Class_Def_Format2) -> Range(int) {
	class_range_count := class_def_format2_class_range_count(self)
	start := class_def_format2_class_range_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(class_range_count), size_of(Class_Range_Record)),
	)
	return {start, end}
}

// Used in [ClassDefFormat2]
Class_Range_Record :: struct {
	// First glyph ID in the range
	start_glyph_id: font_types.Big_Endian(font_types.Glyph_Id16),
	// Last glyph ID in the range
	end_glyph_id:   font_types.Big_Endian(font_types.Glyph_Id16),
	// Applied to all glyphs in the range
	class:          font_types.Big_Endian(u16),
}

#assert(size_of(Class_Range_Record) == size_of(font_types.Glyph_Id16) + size_of(font_types.Glyph_Id16) + size_of(u16))
#assert(align_of(Class_Range_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Class_Range_Record))

// First glyph ID in the range
class_range_record_start_glyph_id :: proc(self: Class_Range_Record) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.start_glyph_id)
}

// Last glyph ID in the range
class_range_record_end_glyph_id :: proc(self: Class_Range_Record) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.end_glyph_id)
}

// Applied to all glyphs in the range
class_range_record_class :: proc(self: Class_Range_Record) -> u16 {
	return font_types.big_endian_get(self.class)
}

// A [Class Definition Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#class-definition-table)
//
// Its default is `class_def_default`, a format 1 table, not the zero value.
Class_Def :: union #no_nil {
	Class_Def_Format1,
	Class_Def_Format2,
	Class_Def_Format3,
	Class_Def_Format4,
}

class_def_default :: proc() -> Class_Def {
	return class_def_format1_default()
}

// Format identifier — format = 1
class_def_class_format :: proc(self: ^Class_Def) -> u16 {
	switch &item in self {
	case Class_Def_Format1:
		return class_def_format1_class_format(&item)
	case Class_Def_Format2:
		return class_def_format2_class_format(&item)
	case Class_Def_Format3:
		return class_def_format3_class_format(&item)
	case Class_Def_Format4:
		return class_def_format4_class_format(&item)
	}
	return 0
}

// impl(FontRead)
class_def_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Def {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case CLASS_DEF_FORMAT1_FORMAT:
		return font_read_read(Class_Def_Format1, data) or_return, nil
	case CLASS_DEF_FORMAT2_FORMAT:
		return font_read_read(Class_Def_Format2, data) or_return, nil
	case CLASS_DEF_FORMAT3_FORMAT:
		return font_read_read(Class_Def_Format3, data) or_return, nil
	case CLASS_DEF_FORMAT4_FORMAT:
		return font_read_read(Class_Def_Format4, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

class_def_min_byte_range :: proc(self: ^Class_Def) -> Range(int) {
	switch &item in self {
	case Class_Def_Format1:
		return class_def_format1_min_byte_range(&item)
	case Class_Def_Format2:
		return class_def_format2_min_byte_range(&item)
	case Class_Def_Format3:
		return class_def_format3_min_byte_range(&item)
	case Class_Def_Format4:
		return class_def_format4_min_byte_range(&item)
	}
	return {}
}

class_def_min_table_bytes :: proc(self: ^Class_Def) -> []u8 {
	switch &item in self {
	case Class_Def_Format1:
		return class_def_format1_min_table_bytes(&item)
	case Class_Def_Format2:
		return class_def_format2_min_table_bytes(&item)
	case Class_Def_Format3:
		return class_def_format3_min_table_bytes(&item)
	case Class_Def_Format4:
		return class_def_format4_min_table_bytes(&item)
	}
	return nil
}

// The formats with 24-bit glyph ids.

coverage_format3_min_byte_range :: proc(self: ^Coverage_Format3) -> Range(int) {
	return {0, coverage_format3_glyph_array_byte_range(self).end}
}

coverage_format3_min_table_bytes :: proc(self: ^Coverage_Format3) -> []u8 {
	data, _ := font_data_slice(coverage_format3_offset_data(self), coverage_format3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
coverage_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Coverage_Format3 {
	table_data := table_data_read(Coverage_Format3_Fixed_Header, data, COVERAGE_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Coverage_Format3_Fixed_Header :: struct {
	coverage_format: font_types.Big_Endian(u16),
	glyph_count:     font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Coverage_Format3_Fixed_Header) <= COVERAGE_FORMAT3_MIN_SIZE)
#assert(align_of(Coverage_Format3_Fixed_Header) == 1)

// CoverageFormat3 (ISO/IEC 14496-22:2026).
Coverage_Format3 :: struct {
	data: font_types.Table_Data(Coverage_Format3_Fixed_Header),
}

COVERAGE_FORMAT3_FORMAT :: u16(3)

COVERAGE_FORMAT3_MIN_SIZE :: size_of(u16) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
coverage_format3_offset_data :: #force_inline proc(self: ^Coverage_Format3) -> Font_Data {
	return {self.data.data}
}

// Format identifier — format = 3
coverage_format3_coverage_format :: proc(self: ^Coverage_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_format)
}

// Number of glyphs in the glyph array
coverage_format3_glyph_count :: proc(self: ^Coverage_Format3) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of glyph IDs — in numerical order
coverage_format3_glyph_array :: proc(self: ^Coverage_Format3) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := coverage_format3_glyph_array_byte_range(self)
	data := coverage_format3_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

coverage_format3_coverage_format_byte_range :: proc(self: ^Coverage_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

coverage_format3_glyph_count_byte_range :: proc(self: ^Coverage_Format3) -> Range(int) {
	start := coverage_format3_coverage_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

coverage_format3_glyph_array_byte_range :: proc(self: ^Coverage_Format3) -> Range(int) {
	glyph_count := coverage_format3_glyph_count(self)
	start := coverage_format3_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(glyph_count)),
			size_of(font_types.Big_Endian(font_types.Glyph_Id24)),
		),
	)
	return {start, end}
}

coverage_format4_min_byte_range :: proc(self: ^Coverage_Format4) -> Range(int) {
	return {0, coverage_format4_range_records_byte_range(self).end}
}

coverage_format4_min_table_bytes :: proc(self: ^Coverage_Format4) -> []u8 {
	data, _ := font_data_slice(coverage_format4_offset_data(self), coverage_format4_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
coverage_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Coverage_Format4 {
	table_data := table_data_read(Coverage_Format4_Fixed_Header, data, COVERAGE_FORMAT4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Coverage_Format4_Fixed_Header :: struct {
	coverage_format: font_types.Big_Endian(u16),
	range_count:     font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Coverage_Format4_Fixed_Header) <= COVERAGE_FORMAT4_MIN_SIZE)
#assert(align_of(Coverage_Format4_Fixed_Header) == 1)

// CoverageFormat4 (ISO/IEC 14496-22:2026).
Coverage_Format4 :: struct {
	data: font_types.Table_Data(Coverage_Format4_Fixed_Header),
}

COVERAGE_FORMAT4_FORMAT :: u16(4)

COVERAGE_FORMAT4_MIN_SIZE :: size_of(u16) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
coverage_format4_offset_data :: #force_inline proc(self: ^Coverage_Format4) -> Font_Data {
	return {self.data.data}
}

// Format identifier — format = 4
coverage_format4_coverage_format :: proc(self: ^Coverage_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_format)
}

// Number of RangeRecords
coverage_format4_range_count :: proc(self: ^Coverage_Format4) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).range_count)
}

// Array of glyph ranges — ordered by startGlyphID.
coverage_format4_range_records :: proc(self: ^Coverage_Format4) -> []Range_Record2 {
	range := coverage_format4_range_records_byte_range(self)
	return font_data_read_array(coverage_format4_offset_data(self), Range_Record2, range) or_else nil
}

coverage_format4_coverage_format_byte_range :: proc(self: ^Coverage_Format4) -> Range(int) {
	return {0, size_of(u16)}
}

coverage_format4_range_count_byte_range :: proc(self: ^Coverage_Format4) -> Range(int) {
	start := coverage_format4_coverage_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

coverage_format4_range_records_byte_range :: proc(self: ^Coverage_Format4) -> Range(int) {
	range_count := coverage_format4_range_count(self)
	start := coverage_format4_range_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(font_types.uint24_to_u32(range_count)), size_of(Range_Record2)),
	)
	return {start, end}
}

// RangeRecord2 (ISO/IEC 14496-22:2026).
Range_Record2 :: struct {
	// First glyph ID in the range
	start_glyph_id:       font_types.Big_Endian(font_types.Glyph_Id24),
	// Last glyph ID in the range
	end_glyph_id:         font_types.Big_Endian(font_types.Glyph_Id24),
	// Coverage Index of first glyph ID in range
	start_coverage_index: font_types.Big_Endian(font_types.Uint24),
}

#assert(
	size_of(Range_Record2) ==
	size_of(font_types.Glyph_Id24) + size_of(font_types.Glyph_Id24) + size_of(font_types.Uint24),
)
#assert(align_of(Range_Record2) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Range_Record2))

// First glyph ID in the range
range_record2_start_glyph_id :: proc(self: Range_Record2) -> font_types.Glyph_Id24 {
	return font_types.big_endian_get(self.start_glyph_id)
}

// Last glyph ID in the range
range_record2_end_glyph_id :: proc(self: Range_Record2) -> font_types.Glyph_Id24 {
	return font_types.big_endian_get(self.end_glyph_id)
}

// Coverage Index of first glyph ID in range
range_record2_start_coverage_index :: proc(self: Range_Record2) -> font_types.Uint24 {
	return font_types.big_endian_get(self.start_coverage_index)
}

class_def_format3_min_byte_range :: proc(self: ^Class_Def_Format3) -> Range(int) {
	return {0, class_def_format3_class_value_array_byte_range(self).end}
}

class_def_format3_min_table_bytes :: proc(self: ^Class_Def_Format3) -> []u8 {
	data, _ := font_data_slice(class_def_format3_offset_data(self), class_def_format3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
class_def_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Def_Format3 {
	table_data := table_data_read(Class_Def_Format3_Fixed_Header, data, CLASS_DEF_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Class_Def_Format3_Fixed_Header :: struct {
	class_format:   font_types.Big_Endian(u16),
	start_glyph_id: font_types.Big_Endian(font_types.Glyph_Id24),
	glyph_count:    font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Class_Def_Format3_Fixed_Header) <= CLASS_DEF_FORMAT3_MIN_SIZE)
#assert(align_of(Class_Def_Format3_Fixed_Header) == 1)

// ClassDefFormat3 (ISO/IEC 14496-22:2026).
Class_Def_Format3 :: struct {
	data: font_types.Table_Data(Class_Def_Format3_Fixed_Header),
}

CLASS_DEF_FORMAT3_FORMAT :: u16(3)

CLASS_DEF_FORMAT3_MIN_SIZE :: size_of(u16) + size_of(font_types.Glyph_Id24) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
class_def_format3_offset_data :: #force_inline proc(self: ^Class_Def_Format3) -> Font_Data {
	return {self.data.data}
}

// Format identifier — format = 3
class_def_format3_class_format :: proc(self: ^Class_Def_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_format)
}

// First glyph ID of the classValueArray
class_def_format3_start_glyph_id :: proc(self: ^Class_Def_Format3) -> font_types.Glyph_Id24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).start_glyph_id)
}

// Size of the classValueArray
class_def_format3_glyph_count :: proc(self: ^Class_Def_Format3) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of Class Values — one per glyph ID
class_def_format3_class_value_array :: proc(self: ^Class_Def_Format3) -> []font_types.Big_Endian(font_types.Uint24) {
	range := class_def_format3_class_value_array_byte_range(self)
	data := class_def_format3_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Uint24), range) or_else nil
}

class_def_format3_class_format_byte_range :: proc(self: ^Class_Def_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

class_def_format3_start_glyph_id_byte_range :: proc(self: ^Class_Def_Format3) -> Range(int) {
	start := class_def_format3_class_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Glyph_Id24))}
}

class_def_format3_glyph_count_byte_range :: proc(self: ^Class_Def_Format3) -> Range(int) {
	start := class_def_format3_start_glyph_id_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

class_def_format3_class_value_array_byte_range :: proc(self: ^Class_Def_Format3) -> Range(int) {
	glyph_count := class_def_format3_glyph_count(self)
	start := class_def_format3_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(glyph_count)),
			size_of(font_types.Big_Endian(font_types.Uint24)),
		),
	)
	return {start, end}
}

class_def_format4_min_byte_range :: proc(self: ^Class_Def_Format4) -> Range(int) {
	return {0, class_def_format4_class_range_records_byte_range(self).end}
}

class_def_format4_min_table_bytes :: proc(self: ^Class_Def_Format4) -> []u8 {
	data, _ := font_data_slice(class_def_format4_offset_data(self), class_def_format4_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
class_def_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Def_Format4 {
	table_data := table_data_read(Class_Def_Format4_Fixed_Header, data, CLASS_DEF_FORMAT4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Class_Def_Format4_Fixed_Header :: struct {
	class_format:      font_types.Big_Endian(u16),
	class_range_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Class_Def_Format4_Fixed_Header) <= CLASS_DEF_FORMAT4_MIN_SIZE)
#assert(align_of(Class_Def_Format4_Fixed_Header) == 1)

// ClassDefFormat4 (ISO/IEC 14496-22:2026).
Class_Def_Format4 :: struct {
	data: font_types.Table_Data(Class_Def_Format4_Fixed_Header),
}

CLASS_DEF_FORMAT4_FORMAT :: u16(4)

CLASS_DEF_FORMAT4_MIN_SIZE :: size_of(u16) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
class_def_format4_offset_data :: #force_inline proc(self: ^Class_Def_Format4) -> Font_Data {
	return {self.data.data}
}

// Format identifier — format = 4
class_def_format4_class_format :: proc(self: ^Class_Def_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_format)
}

// Number of ClassRangeRecords
class_def_format4_class_range_count :: proc(self: ^Class_Def_Format4) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_range_count)
}

// Array of ClassRangeRecords — ordered by startGlyphID
class_def_format4_class_range_records :: proc(self: ^Class_Def_Format4) -> []Class_Range_Record2 {
	range := class_def_format4_class_range_records_byte_range(self)
	return font_data_read_array(class_def_format4_offset_data(self), Class_Range_Record2, range) or_else nil
}

class_def_format4_class_format_byte_range :: proc(self: ^Class_Def_Format4) -> Range(int) {
	return {0, size_of(u16)}
}

class_def_format4_class_range_count_byte_range :: proc(self: ^Class_Def_Format4) -> Range(int) {
	start := class_def_format4_class_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

class_def_format4_class_range_records_byte_range :: proc(self: ^Class_Def_Format4) -> Range(int) {
	class_range_count := class_def_format4_class_range_count(self)
	start := class_def_format4_class_range_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(class_range_count)),
			size_of(Class_Range_Record2),
		),
	)
	return {start, end}
}

// ClassRangeRecord2 (ISO/IEC 14496-22:2026).
Class_Range_Record2 :: struct {
	// First glyph ID in the range
	start_glyph_id: font_types.Big_Endian(font_types.Glyph_Id24),
	// Last glyph ID in the range
	end_glyph_id:   font_types.Big_Endian(font_types.Glyph_Id24),
	// Applied to all glyphs in the range
	class:          font_types.Big_Endian(u16),
}

#assert(size_of(Class_Range_Record2) == size_of(font_types.Glyph_Id24) + size_of(font_types.Glyph_Id24) + size_of(u16))
#assert(align_of(Class_Range_Record2) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Class_Range_Record2))

// First glyph ID in the range
class_range_record2_start_glyph_id :: proc(self: Class_Range_Record2) -> font_types.Glyph_Id24 {
	return font_types.big_endian_get(self.start_glyph_id)
}

// Last glyph ID in the range
class_range_record2_end_glyph_id :: proc(self: Class_Range_Record2) -> font_types.Glyph_Id24 {
	return font_types.big_endian_get(self.end_glyph_id)
}

// Applied to all glyphs in the range
class_range_record2_class :: proc(self: Class_Range_Record2) -> u16 {
	return font_types.big_endian_get(self.class)
}

lookup_list2_min_byte_range :: proc(self: ^Lookup_List2) -> Range(int) {
	return {0, lookup_list2_lookup_offsets_byte_range(self).end}
}

lookup_list2_min_table_bytes :: proc(self: ^Lookup_List2) -> []u8 {
	data, _ := font_data_slice(lookup_list2_offset_data(self), lookup_list2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
lookup_list2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup_List2 {
	table_data := table_data_read(Lookup_List2_Fixed_Header, data, LOOKUP_LIST2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup_List2_Fixed_Header :: struct {
	lookup_count: font_types.Big_Endian(u16),
}

#assert(size_of(Lookup_List2_Fixed_Header) <= LOOKUP_LIST2_MIN_SIZE)
#assert(align_of(Lookup_List2_Fixed_Header) == 1)

// LookupList2 (ISO/IEC 14496-22:2026).
Lookup_List2 :: struct {
	data: font_types.Table_Data(Lookup_List2_Fixed_Header),
}

LOOKUP_LIST2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
lookup_list2_offset_data :: #force_inline proc(self: ^Lookup_List2) -> Font_Data {
	return {self.data.data}
}

// Number of lookups in this table
lookup_list2_lookup_count :: proc(self: ^Lookup_List2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_count)
}

// Array of offsets to Lookup tables, from beginning of LookupList2
// — zero based (first lookup is Lookup index = 0)
lookup_list2_lookup_offsets :: proc(self: ^Lookup_List2) -> []font_types.Big_Endian(font_types.Offset32) {
	range := lookup_list2_lookup_offsets_byte_range(self)
	data := lookup_list2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `lookup_list2_lookup_offsets`, whose
// targets are `T`.
lookup_list2_lookups :: proc(self: ^Lookup_List2, $T: typeid) -> Array_Of_Offsets(T, font_types.Offset32, struct {}) {
	data := lookup_list2_offset_data(self)
	offsets := lookup_list2_lookup_offsets(self)
	return array_of_offsets_make(T, offsets, data)
}

lookup_list2_lookup_count_byte_range :: proc(self: ^Lookup_List2) -> Range(int) {
	return {0, size_of(u16)}
}

lookup_list2_lookup_offsets_byte_range :: proc(self: ^Lookup_List2) -> Range(int) {
	lookup_count := lookup_list2_lookup_count(self)
	start := lookup_list2_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(lookup_count), size_of(font_types.Big_Endian(font_types.Offset32))),
	)
	return {start, end}
}

#assert(LOOKUP_LIST2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
