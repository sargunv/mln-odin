package mln_third_party_read_fonts

import "base:intrinsics"
import "core:strings"
import font_types "mln:third_party/font_types"

// delta formats
// derive(Debug)
Delta_Format :: enum u16 {
	// Signed 2-bit value, 8 values per uint16
	Local2_Bit_Deltas = 0x0001,
	// Signed 4-bit value, 4 values per uint16
	Local4_Bit_Deltas = 0x0002,
	// Signed 8-bit value, 2 values per uint16
	Local8_Bit_Deltas = 0x0003,
	// VariationIndex table, contains a delta-set index pair.
	Variation_Index = 0x8000,
	// A value that the format doesn't define.
	Unknown,
}

// `.Unknown` for a value that the format doesn't define.
delta_format_make :: proc "contextless" (raw: u16) -> Delta_Format {
	switch raw {
	case 0x0001:
		return .Local2_Bit_Deltas
	case 0x0002:
		return .Local4_Bit_Deltas
	case 0x0003:
		return .Local8_Bit_Deltas
	case 0x8000:
		return .Variation_Index
	case:
		return .Unknown
	}
}

delta_format_from_raw :: proc(raw: [2]u8) -> Delta_Format {
	t := font_types.u16_from_raw(u16, raw)
	return delta_format_make(t)
}

device_min_byte_range :: proc(self: ^Device) -> Range(int) {
	return {0, device_delta_value_byte_range(self).end}
}

device_min_table_bytes :: proc(self: ^Device) -> []u8 {
	data, _ := font_data_slice(device_offset_data(self), device_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
device_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Device {
	table_data := table_data_read(Device_Fixed_Header, data, DEVICE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Device_Fixed_Header :: struct {
	start_size:   font_types.Big_Endian(u16),
	end_size:     font_types.Big_Endian(u16),
	// `Big_Endian`'s procs cannot read this type: use `device_delta_format`.
	delta_format: font_types.Big_Endian(Delta_Format),
}

#assert(size_of(Device_Fixed_Header) <= DEVICE_MIN_SIZE)
#assert(align_of(Device_Fixed_Header) == 1)

// [Device Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#device-and-variationindex-tables)
Device :: struct {
	data: font_types.Table_Data(Device_Fixed_Header),
}

DEVICE_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(Delta_Format)

// The table's data, from whose start its offsets count.
device_offset_data :: #force_inline proc(self: ^Device) -> Font_Data {
	return {self.data.data}
}

// Smallest size to correct, in ppem
device_start_size :: proc(self: ^Device) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).start_size)
}

// Largest size to correct, in ppem
device_end_size :: proc(self: ^Device) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).end_size)
}

// Format of deltaValue array data: 0x0001, 0x0002, or 0x0003
device_delta_format :: proc(self: ^Device) -> Delta_Format {
	return delta_format_from_raw(font_types.table_data_header(self.data).delta_format.raw)
}

// Array of compressed data
device_delta_value :: proc(self: ^Device) -> []font_types.Big_Endian(u16) {
	range := device_delta_value_byte_range(self)
	return font_data_read_array(device_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

device_start_size_byte_range :: proc(self: ^Device) -> Range(int) {
	return {0, size_of(u16)}
}

device_end_size_byte_range :: proc(self: ^Device) -> Range(int) {
	start := device_start_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

device_delta_format_byte_range :: proc(self: ^Device) -> Range(int) {
	start := device_end_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Delta_Format))}
}

device_delta_value_byte_range :: proc(self: ^Device) -> Range(int) {
	delta_format := device_delta_format(self)
	start_size := device_start_size(self)
	end_size := device_end_size(self)
	start := device_delta_format_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(delta_format_value_count(delta_format, start_size, end_size), size_of(u16)),
	)
	return {start, end}
}

#assert(DEVICE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
device_default :: proc() -> Device {
	table_data, _ := font_types.table_data_make(Device_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

variation_index_min_byte_range :: proc(self: ^Variation_Index) -> Range(int) {
	return {0, variation_index_delta_format_byte_range(self).end}
}

// impl(FontRead)
variation_index_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Variation_Index {
	table_data := table_data_read(Variation_Index_Fixed_Header, data, VARIATION_INDEX_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Variation_Index_Fixed_Header :: struct {
	delta_set_outer_index: font_types.Big_Endian(u16),
	delta_set_inner_index: font_types.Big_Endian(u16),
	// `Big_Endian`'s procs cannot read this type: use
	// `variation_index_delta_format`.
	delta_format:          font_types.Big_Endian(Delta_Format),
}

#assert(size_of(Variation_Index_Fixed_Header) <= VARIATION_INDEX_MIN_SIZE)
#assert(align_of(Variation_Index_Fixed_Header) == 1)

// Variation index table
Variation_Index :: struct {
	data: font_types.Table_Data(Variation_Index_Fixed_Header),
}

VARIATION_INDEX_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(Delta_Format)

// A delta-set outer index — used to select an item variation
// data subtable within the item variation store.
variation_index_delta_set_outer_index :: proc(self: ^Variation_Index) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).delta_set_outer_index)
}

// A delta-set inner index — used to select a delta-set row
// within an item variation data subtable.
variation_index_delta_set_inner_index :: proc(self: ^Variation_Index) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).delta_set_inner_index)
}

// Format, = 0x8000
variation_index_delta_format :: proc(self: ^Variation_Index) -> Delta_Format {
	return delta_format_from_raw(font_types.table_data_header(self.data).delta_format.raw)
}

variation_index_delta_set_outer_index_byte_range :: proc(self: ^Variation_Index) -> Range(int) {
	return {0, size_of(u16)}
}

variation_index_delta_set_inner_index_byte_range :: proc(self: ^Variation_Index) -> Range(int) {
	start := variation_index_delta_set_outer_index_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

variation_index_delta_format_byte_range :: proc(self: ^Variation_Index) -> Range(int) {
	start := variation_index_delta_set_inner_index_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Delta_Format))}
}

#assert(VARIATION_INDEX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
variation_index_default :: proc() -> Variation_Index {
	table_data, _ := font_types.table_data_make(Variation_Index_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Either a `Device` table (in a non-variable font) or a `Variation_Index` table
// (in a variable font)
Device_Or_Variation_Index :: union #no_nil {
	Device,
	Variation_Index,
}

// impl(FontRead)
device_or_variation_index_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Device_Or_Variation_Index {
	raw := font_data_read_at(data, u16, 4) or_return
	format := delta_format_make(raw)

	if format == .Variation_Index {
		return font_read_read(Variation_Index, data) or_return, nil
	}
	return font_read_read(Device, data) or_return, nil
}

feature_variations_min_byte_range :: proc(self: ^Feature_Variations) -> Range(int) {
	return {0, feature_variations_feature_variation_records_byte_range(self).end}
}

feature_variations_min_table_bytes :: proc(self: ^Feature_Variations) -> []u8 {
	data, _ := font_data_slice(feature_variations_offset_data(self), feature_variations_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
feature_variations_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Feature_Variations {
	table_data := table_data_read(Feature_Variations_Fixed_Header, data, FEATURE_VARIATIONS_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Feature_Variations_Fixed_Header :: struct {
	version:                        font_types.Big_Endian(font_types.Major_Minor),
	feature_variation_record_count: font_types.Big_Endian(u32),
}

#assert(size_of(Feature_Variations_Fixed_Header) <= FEATURE_VARIATIONS_MIN_SIZE)
#assert(align_of(Feature_Variations_Fixed_Header) == 1)

// [FeatureVariations Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#featurevariations-table)
// Version 1.1 is defined in ISO/IEC 14496-22:2026, 6.2.11.
Feature_Variations :: struct {
	data: font_types.Table_Data(Feature_Variations_Fixed_Header),
}

FEATURE_VARIATIONS_MIN_SIZE :: size_of(font_types.Major_Minor) + size_of(u32)

// The table's data, from whose start its offsets count.
feature_variations_offset_data :: #force_inline proc(self: ^Feature_Variations) -> Font_Data {
	return {self.data.data}
}

feature_variations_version :: proc(self: ^Feature_Variations) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of feature variation records.
feature_variations_feature_variation_record_count :: proc(self: ^Feature_Variations) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).feature_variation_record_count)
}

// Array of feature variation records.
feature_variations_feature_variation_records :: proc(self: ^Feature_Variations) -> []Feature_Variation_Record {
	range := feature_variations_feature_variation_records_byte_range(self)
	return font_data_read_array(feature_variations_offset_data(self), Feature_Variation_Record, range) or_else nil
}

// Number of lookup variation records.
feature_variations_lookup_variation_record_count :: proc(self: ^Feature_Variations) -> (count: u32, ok: bool) {
	return font_data_read_optional(
		feature_variations_offset_data(self),
		u32,
		feature_variations_lookup_variation_record_count_byte_range(self),
	)
}

feature_variations_version_byte_range :: proc(self: ^Feature_Variations) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

feature_variations_feature_variation_record_count_byte_range :: proc(self: ^Feature_Variations) -> Range(int) {
	start := feature_variations_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

feature_variations_feature_variation_records_byte_range :: proc(self: ^Feature_Variations) -> Range(int) {
	feature_variation_record_count := feature_variations_feature_variation_record_count(self)
	start := feature_variations_feature_variation_record_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(feature_variation_record_count), size_of(Feature_Variation_Record)),
	)
	return {start, end}
}

feature_variations_lookup_variation_record_count_byte_range :: proc(self: ^Feature_Variations) -> Range(int) {
	start := feature_variations_feature_variation_records_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u32)) if font_types.major_minor_compatible_tuple2(feature_variations_version(self), 1, 1) else start
	return {start, end}
}

#assert(FEATURE_VARIATIONS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
feature_variations_default :: proc() -> Feature_Variations {
	table_data, _ := font_types.table_data_make(Feature_Variations_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Part of `Feature_Variations`
Feature_Variation_Record :: struct {
	// Offset to a condition set table, from beginning of
	// FeatureVariations table.
	condition_set_offset:              font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	// Offset to a feature table substitution table, from beginning of
	// the FeatureVariations table.
	feature_table_substitution_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
}

#assert(size_of(Feature_Variation_Record) == size_of(font_types.Offset32) + size_of(font_types.Offset32))
#assert(align_of(Feature_Variation_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Feature_Variation_Record))

// Offset to a condition set table, from beginning of
// FeatureVariations table.
feature_variation_record_condition_set_offset :: proc(
	self: Feature_Variation_Record,
) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(self.condition_set_offset)
}

// Offset to a condition set table, from beginning of
// FeatureVariations table.
//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
feature_variation_record_condition_set :: proc(
	self: Feature_Variation_Record,
	data: Font_Data,
) -> (
	value: Condition_Set,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(feature_variation_record_condition_set_offset(self), Condition_Set, data)
}

// Offset to a feature table substitution table, from beginning of
// the FeatureVariations table.
feature_variation_record_feature_table_substitution_offset :: proc(
	self: Feature_Variation_Record,
) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(self.feature_table_substitution_offset)
}

// Offset to a feature table substitution table, from beginning of
// the FeatureVariations table.
//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
feature_variation_record_feature_table_substitution :: proc(
	self: Feature_Variation_Record,
	data: Font_Data,
) -> (
	value: Feature_Table_Substitution,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(
		feature_variation_record_feature_table_substitution_offset(self),
		Feature_Table_Substitution,
		data,
	)
}

// Lookup variations for one feature (ISO/IEC 14496-22:2026, 6.2.11).
Lookup_Variation_Record :: struct {
	feature_index:          font_types.Big_Endian(u16),
	// Offset from the beginning of FeatureVariations.
	feature_lookups_offset: font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Lookup_Variation_Record) == size_of(u16) + size_of(font_types.Offset32))
#assert(align_of(Lookup_Variation_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Lookup_Variation_Record))

lookup_variation_record_feature_index :: proc(self: Lookup_Variation_Record) -> u16 {
	return font_types.big_endian_get(self.feature_index)
}

// Offset from the beginning of FeatureVariations.
lookup_variation_record_feature_lookups_offset :: proc(self: Lookup_Variation_Record) -> font_types.Offset32 {
	return font_types.big_endian_get(self.feature_lookups_offset)
}

// Offset from the beginning of FeatureVariations.
//
// `data` is the parent table's `offset_data`.
lookup_variation_record_feature_lookups :: proc(
	self: Lookup_Variation_Record,
	data: Font_Data,
) -> (
	value: Feature_Lookups,
	err: Read_Error,
) {
	return offset_resolve(lookup_variation_record_feature_lookups_offset(self), Feature_Lookups, data)
}

feature_lookups_min_byte_range :: proc(self: ^Feature_Lookups) -> Range(int) {
	return {0, feature_lookups_lookup_condition_records_byte_range(self).end}
}

feature_lookups_min_table_bytes :: proc(self: ^Feature_Lookups) -> []u8 {
	data, _ := font_data_slice(feature_lookups_offset_data(self), feature_lookups_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
feature_lookups_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Feature_Lookups {
	table_data := table_data_read(Feature_Lookups_Fixed_Header, data, FEATURE_LOOKUPS_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Feature_Lookups_Fixed_Header :: struct {
	version:                font_types.Big_Endian(font_types.Major_Minor),
	// `Big_Endian`'s procs cannot read this type: use `feature_lookups_flags`.
	flags:                  font_types.Big_Endian(Feature_Lookups_Flags),
	lookup_condition_count: font_types.Big_Endian(u32),
}

#assert(size_of(Feature_Lookups_Fixed_Header) <= FEATURE_LOOKUPS_MIN_SIZE)
#assert(align_of(Feature_Lookups_Fixed_Header) == 1)

// Conditional lookup sets for one feature (ISO/IEC 14496-22:2026, 6.2.11).
Feature_Lookups :: struct {
	data: font_types.Table_Data(Feature_Lookups_Fixed_Header),
}

FEATURE_LOOKUPS_MIN_SIZE :: size_of(font_types.Major_Minor) + size_of(Feature_Lookups_Flags) + size_of(u32)

// The table's data, from whose start its offsets count.
feature_lookups_offset_data :: #force_inline proc(self: ^Feature_Lookups) -> Font_Data {
	return {self.data.data}
}

feature_lookups_version :: proc(self: ^Feature_Lookups) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

feature_lookups_flags :: proc(self: ^Feature_Lookups) -> Feature_Lookups_Flags {
	return feature_lookups_flags_from_raw(Feature_Lookups_Flags, font_types.table_data_header(self.data).flags.raw)
}

feature_lookups_lookup_condition_count :: proc(self: ^Feature_Lookups) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_condition_count)
}

feature_lookups_lookup_condition_records :: proc(self: ^Feature_Lookups) -> []Lookup_Condition_Record {
	range := feature_lookups_lookup_condition_records_byte_range(self)
	return font_data_read_array(feature_lookups_offset_data(self), Lookup_Condition_Record, range) or_else nil
}

feature_lookups_version_byte_range :: proc(self: ^Feature_Lookups) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

feature_lookups_flags_byte_range :: proc(self: ^Feature_Lookups) -> Range(int) {
	start := feature_lookups_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Feature_Lookups_Flags))}
}

feature_lookups_lookup_condition_count_byte_range :: proc(self: ^Feature_Lookups) -> Range(int) {
	start := feature_lookups_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

feature_lookups_lookup_condition_records_byte_range :: proc(self: ^Feature_Lookups) -> Range(int) {
	lookup_condition_count := feature_lookups_lookup_condition_count(self)
	start := feature_lookups_lookup_condition_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(lookup_condition_count), size_of(Lookup_Condition_Record)),
	)
	return {start, end}
}

#assert(FEATURE_LOOKUPS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Qualifiers for `Feature_Lookups`.
Feature_Lookups_Flags :: bit_set[Feature_Lookups_Flag;u16]
#assert(size_of(Feature_Lookups_Flags) == size_of(u16))

// The flags of `Feature_Lookups_Flags`, at their bit positions.
Feature_Lookups_Flag :: enum u16 {
	// Include the current feature's lookups as well as conditional lookups.
	Add_Default_Lookups = 0,
}

// All flags.
FEATURE_LOOKUPS_FLAGS_ALL :: Feature_Lookups_Flags{.Add_Default_Lookups}

// Drops the bits that aren't flags.
feature_lookups_flags_from_bits_truncate :: proc "contextless" (bits_: u16) -> Feature_Lookups_Flags {
	return transmute(Feature_Lookups_Flags)(bits_ & transmute(u16)FEATURE_LOOKUPS_FLAGS_ALL)
}

// The names of the flags present, joined by ` | `, or `(empty)`.
feature_lookups_flags_debug_format :: proc(b: ^strings.Builder, self: Feature_Lookups_Flags) {
	@(static, rodata)
	members := [?]Feature_Lookups_Flags_Member{{"ADD_DEFAULT_LOOKUPS", Feature_Lookups_Flags{.Add_Default_Lookups}}}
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
Feature_Lookups_Flags_Member :: struct {
	name:  string,
	value: Feature_Lookups_Flags,
}

feature_lookups_flags_from_raw :: proc($T: typeid, raw: [2]u8) -> T where T == Feature_Lookups_Flags {
	t := font_types.u16_from_raw(u16, raw)
	return feature_lookups_flags_from_bits_truncate(t)
}

// Lookups to include when a condition is true.
Lookup_Condition_Record :: struct {
	// Offset from the beginning of FeatureLookups; null means true.
	condition_offset:         font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	// Offset from the beginning of FeatureLookups.
	lookup_index_list_offset: font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Lookup_Condition_Record) == size_of(font_types.Offset32) + size_of(font_types.Offset32))
#assert(align_of(Lookup_Condition_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Lookup_Condition_Record))

// Offset from the beginning of FeatureLookups; null means true.
lookup_condition_record_condition_offset :: proc(
	self: Lookup_Condition_Record,
) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(self.condition_offset)
}

// Offset from the beginning of FeatureLookups; null means true.
//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
lookup_condition_record_condition :: proc(
	self: Lookup_Condition_Record,
	data: Font_Data,
) -> (
	value: Condition,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(lookup_condition_record_condition_offset(self), Condition, data)
}

// Offset from the beginning of FeatureLookups.
lookup_condition_record_lookup_index_list_offset :: proc(self: Lookup_Condition_Record) -> font_types.Offset32 {
	return font_types.big_endian_get(self.lookup_index_list_offset)
}

// Offset from the beginning of FeatureLookups.
//
// `data` is the parent table's `offset_data`.
lookup_condition_record_lookup_index_list :: proc(
	self: Lookup_Condition_Record,
	data: Font_Data,
) -> (
	value: Lookup_Index_List,
	err: Read_Error,
) {
	return offset_resolve(lookup_condition_record_lookup_index_list_offset(self), Lookup_Index_List, data)
}

lookup_index_list_min_byte_range :: proc(self: ^Lookup_Index_List) -> Range(int) {
	return {0, lookup_index_list_lookup_indices_byte_range(self).end}
}

// impl(FontRead)
lookup_index_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup_Index_List {
	table_data := table_data_read(Lookup_Index_List_Fixed_Header, data, LOOKUP_INDEX_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup_Index_List_Fixed_Header :: struct {
	lookup_index_count: font_types.Big_Endian(u16),
}

#assert(size_of(Lookup_Index_List_Fixed_Header) <= LOOKUP_INDEX_LIST_MIN_SIZE)
#assert(align_of(Lookup_Index_List_Fixed_Header) == 1)

// Indices into the GSUB or GPOS LookupList.
Lookup_Index_List :: struct {
	data: font_types.Table_Data(Lookup_Index_List_Fixed_Header),
}

LOOKUP_INDEX_LIST_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
lookup_index_list_offset_data :: #force_inline proc(self: ^Lookup_Index_List) -> Font_Data {
	return {self.data.data}
}

lookup_index_list_lookup_index_count :: proc(self: ^Lookup_Index_List) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_index_count)
}

lookup_index_list_lookup_indices :: proc(self: ^Lookup_Index_List) -> []font_types.Big_Endian(u16) {
	range := lookup_index_list_lookup_indices_byte_range(self)
	return font_data_read_array(lookup_index_list_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

lookup_index_list_lookup_index_count_byte_range :: proc(self: ^Lookup_Index_List) -> Range(int) {
	return {0, size_of(u16)}
}

lookup_index_list_lookup_indices_byte_range :: proc(self: ^Lookup_Index_List) -> Range(int) {
	lookup_index_count := lookup_index_list_lookup_index_count(self)
	start := lookup_index_list_lookup_index_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(lookup_index_count), size_of(u16)))
	return {start, end}
}

#assert(LOOKUP_INDEX_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

condition_set_min_byte_range :: proc(self: ^Condition_Set) -> Range(int) {
	return {0, condition_set_condition_offsets_byte_range(self).end}
}

condition_set_min_table_bytes :: proc(self: ^Condition_Set) -> []u8 {
	data, _ := font_data_slice(condition_set_offset_data(self), condition_set_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
condition_set_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Condition_Set {
	table_data := table_data_read(Condition_Set_Fixed_Header, data, CONDITION_SET_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Condition_Set_Fixed_Header :: struct {
	condition_count: font_types.Big_Endian(u16),
}

#assert(size_of(Condition_Set_Fixed_Header) <= CONDITION_SET_MIN_SIZE)
#assert(align_of(Condition_Set_Fixed_Header) == 1)

// [ConditionSet Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#conditionset-table)
Condition_Set :: struct {
	data: font_types.Table_Data(Condition_Set_Fixed_Header),
}

CONDITION_SET_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
condition_set_offset_data :: #force_inline proc(self: ^Condition_Set) -> Font_Data {
	return {self.data.data}
}

// Number of conditions for this condition set.
condition_set_condition_count :: proc(self: ^Condition_Set) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).condition_count)
}

// Array of offsets to condition tables, from beginning of the
// ConditionSet table.
condition_set_condition_offsets :: proc(self: ^Condition_Set) -> []font_types.Big_Endian(font_types.Offset32) {
	range := condition_set_condition_offsets_byte_range(self)
	data := condition_set_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `condition_set_condition_offsets`.
condition_set_conditions :: proc(self: ^Condition_Set) -> Array_Of_Offsets(Condition, font_types.Offset32, struct {}) {
	data := condition_set_offset_data(self)
	offsets := condition_set_condition_offsets(self)
	return array_of_offsets_make(Condition, offsets, data)
}

condition_set_condition_count_byte_range :: proc(self: ^Condition_Set) -> Range(int) {
	return {0, size_of(u16)}
}

condition_set_condition_offsets_byte_range :: proc(self: ^Condition_Set) -> Range(int) {
	condition_count := condition_set_condition_count(self)
	start := condition_set_condition_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(condition_count), size_of(font_types.Offset32)),
	)
	return {start, end}
}

#assert(CONDITION_SET_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// [Condition Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#condition-table)
//
// Formats 2..5 are defined in ISO/IEC 14496-22:2026, 6.2.10.
//
// Its default is `condition_default()`, a format 1 table, not the zero value.
Condition :: union #no_nil {
	Condition_Format1,
	Condition_Format2,
	Condition_Format3,
	Condition_Format4,
	Condition_Format5,
}

condition_default :: proc() -> Condition {
	return condition_format1_default()
}

// Format, = 1
condition_format :: proc(self: ^Condition) -> u16 {
	switch &item in self {
	case Condition_Format1:
		return condition_format1_format(&item)
	case Condition_Format2:
		return condition_format2_format(&item)
	case Condition_Format3:
		return condition_format3_format(&item)
	case Condition_Format4:
		return condition_format4_format(&item)
	case Condition_Format5:
		return condition_format5_format(&item)
	}
	return 0
}

// impl(FontRead)
condition_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Condition {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case CONDITION_FORMAT1_FORMAT:
		return font_read_read(Condition_Format1, data) or_return, nil
	case CONDITION_FORMAT2_FORMAT:
		return font_read_read(Condition_Format2, data) or_return, nil
	case CONDITION_FORMAT3_FORMAT:
		return font_read_read(Condition_Format3, data) or_return, nil
	case CONDITION_FORMAT4_FORMAT:
		return font_read_read(Condition_Format4, data) or_return, nil
	case CONDITION_FORMAT5_FORMAT:
		return font_read_read(Condition_Format5, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

condition_min_byte_range :: proc(self: ^Condition) -> Range(int) {
	switch &item in self {
	case Condition_Format1:
		return condition_format1_min_byte_range(&item)
	case Condition_Format2:
		return condition_format2_min_byte_range(&item)
	case Condition_Format3:
		return condition_format3_min_byte_range(&item)
	case Condition_Format4:
		return condition_format4_min_byte_range(&item)
	case Condition_Format5:
		return condition_format5_min_byte_range(&item)
	}
	return {}
}

condition_min_table_bytes :: proc(self: ^Condition) -> []u8 {
	switch &item in self {
	case Condition_Format1:
		return condition_format1_min_table_bytes(&item)
	case Condition_Format2:
		return condition_format2_min_table_bytes(&item)
	case Condition_Format3:
		return condition_format3_min_table_bytes(&item)
	case Condition_Format4:
		return condition_format4_min_table_bytes(&item)
	case Condition_Format5:
		return condition_format5_min_table_bytes(&item)
	}
	return nil
}

CONDITION_FORMAT1_FORMAT :: u16(1)

condition_format1_min_byte_range :: proc(self: ^Condition_Format1) -> Range(int) {
	return {0, condition_format1_filter_range_max_value_byte_range(self).end}
}

condition_format1_min_table_bytes :: proc(self: ^Condition_Format1) -> []u8 {
	data, _ := font_data_slice(condition_format1_offset_data(self), condition_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
condition_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Condition_Format1 {
	table_data := table_data_read(Condition_Format1_Fixed_Header, data, CONDITION_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Condition_Format1_Fixed_Header :: struct {
	format:                 font_types.Big_Endian(u16),
	axis_index:             font_types.Big_Endian(u16),
	filter_range_min_value: font_types.Big_Endian(font_types.F2_Dot14),
	filter_range_max_value: font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Condition_Format1_Fixed_Header) <= CONDITION_FORMAT1_MIN_SIZE)
#assert(align_of(Condition_Format1_Fixed_Header) == 1)

// [Condition Table Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#condition-table-format-1-font-variation-axis-range): Font Variation Axis Range
Condition_Format1 :: struct {
	data: font_types.Table_Data(Condition_Format1_Fixed_Header),
}

CONDITION_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(font_types.F2_Dot14) + size_of(font_types.F2_Dot14)

// The table's data, from whose start its offsets count.
condition_format1_offset_data :: #force_inline proc(self: ^Condition_Format1) -> Font_Data {
	return {self.data.data}
}

// Format, = 1
condition_format1_format :: proc(self: ^Condition_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Index (zero-based) for the variation axis within the 'fvar'
// table.
condition_format1_axis_index :: proc(self: ^Condition_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_index)
}

// Minimum value of the font variation instances that satisfy this
// condition.
condition_format1_filter_range_min_value :: proc(self: ^Condition_Format1) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).filter_range_min_value)
}

// Maximum value of the font variation instances that satisfy this
// condition.
condition_format1_filter_range_max_value :: proc(self: ^Condition_Format1) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).filter_range_max_value)
}

condition_format1_format_byte_range :: proc(self: ^Condition_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

condition_format1_axis_index_byte_range :: proc(self: ^Condition_Format1) -> Range(int) {
	start := condition_format1_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

condition_format1_filter_range_min_value_byte_range :: proc(self: ^Condition_Format1) -> Range(int) {
	start := condition_format1_axis_index_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

condition_format1_filter_range_max_value_byte_range :: proc(self: ^Condition_Format1) -> Range(int) {
	start := condition_format1_filter_range_min_value_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

#assert(CONDITION_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
condition_format1_default :: proc() -> Condition_Format1 {
	table_data, _ := font_types.table_data_make(
		Condition_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

CONDITION_FORMAT2_FORMAT :: u16(2)

condition_format2_min_byte_range :: proc(self: ^Condition_Format2) -> Range(int) {
	return {0, condition_format2_var_index_byte_range(self).end}
}

condition_format2_min_table_bytes :: proc(self: ^Condition_Format2) -> []u8 {
	data, _ := font_data_slice(condition_format2_offset_data(self), condition_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
condition_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Condition_Format2 {
	table_data := table_data_read(Condition_Format2_Fixed_Header, data, CONDITION_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Condition_Format2_Fixed_Header :: struct {
	format:        font_types.Big_Endian(u16),
	default_value: font_types.Big_Endian(i16),
	var_index:     font_types.Big_Endian(u32),
}

#assert(size_of(Condition_Format2_Fixed_Header) <= CONDITION_FORMAT2_MIN_SIZE)
#assert(align_of(Condition_Format2_Fixed_Header) == 1)

// [Condition Table Format 2](https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/ttLib/tables/otData.py#L3237-L3255): Variation index
Condition_Format2 :: struct {
	data: font_types.Table_Data(Condition_Format2_Fixed_Header),
}

CONDITION_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(i16) + size_of(u32)

// The table's data, from whose start its offsets count.
condition_format2_offset_data :: #force_inline proc(self: ^Condition_Format2) -> Font_Data {
	return {self.data.data}
}

// Format, = 2
condition_format2_format :: proc(self: ^Condition_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Value at default instance.
condition_format2_default_value :: proc(self: ^Condition_Format2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).default_value)
}

// Variation index to vary the value based on current designspace location.
condition_format2_var_index :: proc(self: ^Condition_Format2) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index)
}

condition_format2_format_byte_range :: proc(self: ^Condition_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

condition_format2_default_value_byte_range :: proc(self: ^Condition_Format2) -> Range(int) {
	start := condition_format2_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

condition_format2_var_index_byte_range :: proc(self: ^Condition_Format2) -> Range(int) {
	start := condition_format2_default_value_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

CONDITION_FORMAT3_FORMAT :: u16(3)

condition_format3_min_byte_range :: proc(self: ^Condition_Format3) -> Range(int) {
	return {0, condition_format3_condition_offsets_byte_range(self).end}
}

condition_format3_min_table_bytes :: proc(self: ^Condition_Format3) -> []u8 {
	data, _ := font_data_slice(condition_format3_offset_data(self), condition_format3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
condition_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Condition_Format3 {
	table_data := table_data_read(Condition_Format3_Fixed_Header, data, CONDITION_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Condition_Format3_Fixed_Header :: struct {
	format:          font_types.Big_Endian(u16),
	condition_count: u8,
}

#assert(size_of(Condition_Format3_Fixed_Header) <= CONDITION_FORMAT3_MIN_SIZE)
#assert(align_of(Condition_Format3_Fixed_Header) == 1)

// [Condition Table Format 3](https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/ttLib/tables/otData.py#L3257-L3275): AND
Condition_Format3 :: struct {
	data: font_types.Table_Data(Condition_Format3_Fixed_Header),
}

CONDITION_FORMAT3_MIN_SIZE :: size_of(u16) + size_of(u8)

// The table's data, from whose start its offsets count.
condition_format3_offset_data :: #force_inline proc(self: ^Condition_Format3) -> Font_Data {
	return {self.data.data}
}

// Format, = 3
condition_format3_format :: proc(self: ^Condition_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Number of conditions.
condition_format3_condition_count :: proc(self: ^Condition_Format3) -> u8 {
	return font_types.table_data_header(self.data).condition_count
}

// Array of condition tables for this conjunction (AND) expression.
condition_format3_condition_offsets :: proc(self: ^Condition_Format3) -> []font_types.Big_Endian(font_types.Offset24) {
	range := condition_format3_condition_offsets_byte_range(self)
	data := condition_format3_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `condition_format3_condition_offsets`.
condition_format3_conditions :: proc(
	self: ^Condition_Format3,
) -> Array_Of_Offsets(Condition, font_types.Offset24, struct {}) {
	data := condition_format3_offset_data(self)
	offsets := condition_format3_condition_offsets(self)
	return array_of_offsets_make(Condition, offsets, data)
}

condition_format3_format_byte_range :: proc(self: ^Condition_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

condition_format3_condition_count_byte_range :: proc(self: ^Condition_Format3) -> Range(int) {
	start := condition_format3_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

condition_format3_condition_offsets_byte_range :: proc(self: ^Condition_Format3) -> Range(int) {
	condition_count := condition_format3_condition_count(self)
	start := condition_format3_condition_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(condition_count), size_of(font_types.Offset24)),
	)
	return {start, end}
}

CONDITION_FORMAT4_FORMAT :: u16(4)

condition_format4_min_byte_range :: proc(self: ^Condition_Format4) -> Range(int) {
	return {0, condition_format4_condition_offsets_byte_range(self).end}
}

condition_format4_min_table_bytes :: proc(self: ^Condition_Format4) -> []u8 {
	data, _ := font_data_slice(condition_format4_offset_data(self), condition_format4_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
condition_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Condition_Format4 {
	table_data := table_data_read(Condition_Format4_Fixed_Header, data, CONDITION_FORMAT4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Condition_Format4_Fixed_Header :: struct {
	format:          font_types.Big_Endian(u16),
	condition_count: u8,
}

#assert(size_of(Condition_Format4_Fixed_Header) <= CONDITION_FORMAT4_MIN_SIZE)
#assert(align_of(Condition_Format4_Fixed_Header) == 1)

// [Condition Table Format 4](https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/ttLib/tables/otData.py#L3276-L3295): OR
Condition_Format4 :: struct {
	data: font_types.Table_Data(Condition_Format4_Fixed_Header),
}

CONDITION_FORMAT4_MIN_SIZE :: size_of(u16) + size_of(u8)

// The table's data, from whose start its offsets count.
condition_format4_offset_data :: #force_inline proc(self: ^Condition_Format4) -> Font_Data {
	return {self.data.data}
}

// Format, = 4
condition_format4_format :: proc(self: ^Condition_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Number of conditions.
condition_format4_condition_count :: proc(self: ^Condition_Format4) -> u8 {
	return font_types.table_data_header(self.data).condition_count
}

// Array of condition tables for this disjunction (OR) expression.
condition_format4_condition_offsets :: proc(self: ^Condition_Format4) -> []font_types.Big_Endian(font_types.Offset24) {
	range := condition_format4_condition_offsets_byte_range(self)
	data := condition_format4_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `condition_format4_condition_offsets`.
condition_format4_conditions :: proc(
	self: ^Condition_Format4,
) -> Array_Of_Offsets(Condition, font_types.Offset24, struct {}) {
	data := condition_format4_offset_data(self)
	offsets := condition_format4_condition_offsets(self)
	return array_of_offsets_make(Condition, offsets, data)
}

condition_format4_format_byte_range :: proc(self: ^Condition_Format4) -> Range(int) {
	return {0, size_of(u16)}
}

condition_format4_condition_count_byte_range :: proc(self: ^Condition_Format4) -> Range(int) {
	start := condition_format4_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

condition_format4_condition_offsets_byte_range :: proc(self: ^Condition_Format4) -> Range(int) {
	condition_count := condition_format4_condition_count(self)
	start := condition_format4_condition_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(condition_count), size_of(font_types.Offset24)),
	)
	return {start, end}
}

CONDITION_FORMAT5_FORMAT :: u16(5)

condition_format5_min_byte_range :: proc(self: ^Condition_Format5) -> Range(int) {
	return {0, condition_format5_condition_offset_byte_range(self).end}
}

condition_format5_min_table_bytes :: proc(self: ^Condition_Format5) -> []u8 {
	data, _ := font_data_slice(condition_format5_offset_data(self), condition_format5_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
condition_format5_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Condition_Format5 {
	table_data := table_data_read(Condition_Format5_Fixed_Header, data, CONDITION_FORMAT5_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Condition_Format5_Fixed_Header :: struct {
	format:           font_types.Big_Endian(u16),
	condition_offset: font_types.Big_Endian(font_types.Offset24),
}

#assert(size_of(Condition_Format5_Fixed_Header) <= CONDITION_FORMAT5_MIN_SIZE)
#assert(align_of(Condition_Format5_Fixed_Header) == 1)

// [Condition Table Format 5](https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/ttLib/tables/otData.py#L3296-L3308): NOT
Condition_Format5 :: struct {
	data: font_types.Table_Data(Condition_Format5_Fixed_Header),
}

CONDITION_FORMAT5_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset24)

// The table's data, from whose start its offsets count.
condition_format5_offset_data :: #force_inline proc(self: ^Condition_Format5) -> Font_Data {
	return {self.data.data}
}

// Format, = 5
condition_format5_format :: proc(self: ^Condition_Format5) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Condition to negate.
condition_format5_condition_offset :: proc(self: ^Condition_Format5) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).condition_offset)
}

// Attempt to resolve `condition_format5_condition_offset`.
condition_format5_condition :: proc(self: ^Condition_Format5) -> (value: Condition, err: Read_Error) {
	data := condition_format5_offset_data(self)
	return offset_resolve(condition_format5_condition_offset(self), Condition, data)
}

condition_format5_format_byte_range :: proc(self: ^Condition_Format5) -> Range(int) {
	return {0, size_of(u16)}
}

condition_format5_condition_offset_byte_range :: proc(self: ^Condition_Format5) -> Range(int) {
	start := condition_format5_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

feature_table_substitution_min_byte_range :: proc(self: ^Feature_Table_Substitution) -> Range(int) {
	return {0, feature_table_substitution_substitutions_byte_range(self).end}
}

feature_table_substitution_min_table_bytes :: proc(self: ^Feature_Table_Substitution) -> []u8 {
	data, _ := font_data_slice(
		feature_table_substitution_offset_data(self),
		feature_table_substitution_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
feature_table_substitution_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Feature_Table_Substitution {
	table_data := table_data_read(
		Feature_Table_Substitution_Fixed_Header,
		data,
		FEATURE_TABLE_SUBSTITUTION_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Feature_Table_Substitution_Fixed_Header :: struct {
	version:            font_types.Big_Endian(font_types.Major_Minor),
	substitution_count: font_types.Big_Endian(u16),
}

#assert(size_of(Feature_Table_Substitution_Fixed_Header) <= FEATURE_TABLE_SUBSTITUTION_MIN_SIZE)
#assert(align_of(Feature_Table_Substitution_Fixed_Header) == 1)

// [FeatureTableSubstitution Table](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#featuretablesubstitution-table)
Feature_Table_Substitution :: struct {
	data: font_types.Table_Data(Feature_Table_Substitution_Fixed_Header),
}

FEATURE_TABLE_SUBSTITUTION_MIN_SIZE :: size_of(font_types.Major_Minor) + size_of(u16)

// The table's data, from whose start its offsets count.
feature_table_substitution_offset_data :: #force_inline proc(self: ^Feature_Table_Substitution) -> Font_Data {
	return {self.data.data}
}

// Major & minor version of the table: (1, 0)
feature_table_substitution_version :: proc(self: ^Feature_Table_Substitution) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of feature table substitution records.
feature_table_substitution_substitution_count :: proc(self: ^Feature_Table_Substitution) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).substitution_count)
}

// Array of feature table substitution records.
feature_table_substitution_substitutions :: proc(
	self: ^Feature_Table_Substitution,
) -> []Feature_Table_Substitution_Record {
	range := feature_table_substitution_substitutions_byte_range(self)
	data := feature_table_substitution_offset_data(self)
	return font_data_read_array(data, Feature_Table_Substitution_Record, range) or_else nil
}

feature_table_substitution_version_byte_range :: proc(self: ^Feature_Table_Substitution) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

feature_table_substitution_substitution_count_byte_range :: proc(self: ^Feature_Table_Substitution) -> Range(int) {
	start := feature_table_substitution_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

feature_table_substitution_substitutions_byte_range :: proc(self: ^Feature_Table_Substitution) -> Range(int) {
	substitution_count := feature_table_substitution_substitution_count(self)
	start := feature_table_substitution_substitution_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(substitution_count), size_of(Feature_Table_Substitution_Record)),
	)
	return {start, end}
}

#assert(FEATURE_TABLE_SUBSTITUTION_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Used in [FeatureTableSubstitution]
Feature_Table_Substitution_Record :: struct {
	// The feature table index to match.
	feature_index:            font_types.Big_Endian(u16),
	// Offset to an alternate feature table, from start of the
	// FeatureTableSubstitution table.
	alternate_feature_offset: font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Feature_Table_Substitution_Record) == size_of(u16) + size_of(font_types.Offset32))
#assert(align_of(Feature_Table_Substitution_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Feature_Table_Substitution_Record))

// The feature table index to match.
feature_table_substitution_record_feature_index :: proc(self: Feature_Table_Substitution_Record) -> u16 {
	return font_types.big_endian_get(self.feature_index)
}

// Offset to an alternate feature table, from start of the
// FeatureTableSubstitution table.
feature_table_substitution_record_alternate_feature_offset :: proc(
	self: Feature_Table_Substitution_Record,
) -> font_types.Offset32 {
	return font_types.big_endian_get(self.alternate_feature_offset)
}

// Returns the index of the first feature variation record that matches the
// given coordinates. Format-2 conditions use their default values; use
// `feature_variations_index_for_coords_with_delta` to include variation deltas.
feature_variations_index_for_coords :: proc(self: ^Feature_Variations, coords: []font_types.F2_Dot14) -> Maybe(u32) {
	// Without a store every delta is zero.
	deltas: Store_Deltas
	return feature_variations_index_for_coords_with_delta(self, coords, store_deltas_call, &deltas)
}

// Returns the first matching record, resolving format-2 variation deltas
// with the caller's variation store. Records with invalid conditions are
// skipped. See `condition_evaluate` for evaluation behavior.
//
// Of `delta`'s error only whether there is one is used.
feature_variations_index_for_coords_with_delta :: proc(
	self: ^Feature_Variations,
	coords: []font_types.F2_Dot14,
	delta: proc(index: u32, data: ^$D) -> (delta: f64, err: Error),
	data: ^D,
) -> Maybe(u32) {
	if feature_variations_version(self).major != 1 {
		return nil
	}
	for rec, i in feature_variations_feature_variation_records(self) {
		// If the ConditionSet offset is 0, this is treated as the
		// universal condition: all contexts are matched.
		if font_types.nullable_is_null(feature_variation_record_condition_set_offset(rec)) {
			return u32(i)
		}
		condition_set, err, ok := feature_variation_record_condition_set(rec, feature_variations_offset_data(self))
		if !ok || err != nil {
			continue
		}
		holds, eval_err := condition_set_evaluate(&condition_set, coords, delta, data)
		if eval_err == .None && holds {
			return u32(i)
		}
	}
	return nil
}

// The alternate feature table.
//
// The table is read with a placeholder tag, so its feature parameters can't be
// resolved; use `feature_table_substitution_record_alternate_feature_with_tag`
// when they are needed.
feature_table_substitution_record_alternate_feature :: proc(
	self: Feature_Table_Substitution_Record,
	data: Font_Data,
) -> (
	value: Layout_Feature,
	err: Read_Error,
) {
	return offset_resolve_with_args(
		feature_table_substitution_record_alternate_feature_offset(self),
		Layout_Feature,
		data,
		font_types.Tag{'N', 'U', 'L', 'L'},
	)
}

// The alternate feature table, read with `feature_tag`: the tag of the feature
// it replaces, i.e. the feature at the record's feature index in the
// `Feature_List`.
//
// The format of a feature's parameters depends on its tag, so the tag is needed
// to resolve the alternate feature's.
feature_table_substitution_record_alternate_feature_with_tag :: proc(
	self: Feature_Table_Substitution_Record,
	data: Font_Data,
	feature_tag: font_types.Tag,
) -> (
	value: Layout_Feature,
	err: Read_Error,
) {
	return offset_resolve_with_args(
		feature_table_substitution_record_alternate_feature_offset(self),
		Layout_Feature,
		data,
		feature_tag,
	)
}

// The number of `u16` words holding the deltas of sizes
// `start_size..=end_size`.
@(private)
delta_format_value_count :: proc(self: Delta_Format, start_size: u16, end_size: u16) -> int {
	range_len := int(intrinsics.saturating_sub(intrinsics.saturating_add(end_size, 1), start_size))
	per_word := delta_format_deltas_per_word(self)
	if per_word == 0 {
		return 0
	}
	return range_len / per_word + min(range_len % per_word, 1)
}

// 0 for a format whose words hold no packed deltas.
@(private = "file")
delta_format_deltas_per_word :: proc(self: Delta_Format) -> int {
	#partial switch self {
	case .Local2_Bit_Deltas:
		return 8
	case .Local4_Bit_Deltas:
		return 4
	case .Local8_Bit_Deltas:
		return 2
	}
	return 0
}

// The adjustment this table makes at a size, in pixels.
//
// A device table gives a whole pixel correction for each size in the
// range it covers. Sizes outside that range, and a `ppem` of zero, are
// adjusted by nothing.
device_delta_for_ppem :: proc(self: ^Device, ppem: u16) -> i32 {
	start := device_start_size(self)
	if ppem == 0 || ppem < start || ppem > device_end_size(self) {
		return 0
	}
	it := device_iter(self)
	nth := int(ppem - start)
	for delta in device_iter_next(&it) {
		if nth == 0 {
			return i32(delta)
		}
		nth -= 1
	}
	return 0
}

// The decoded values of a device table, one per size from its start size.
Device_Iter :: struct {
	words:           []font_types.Big_Endian(u16), // Borrowed: valid until the font data is freed.
	word:            int,
	format:          Delta_Format,
	// The values left to decode.
	n:               int,
	deltas_per_word: int,
	// The values of the current word, `decoded[decoded_pos:decoded_len]`
	// still to yield.
	decoded:         [8]i8,
	decoded_len:     int,
	decoded_pos:     int,
}

device_iter :: proc(self: ^Device) -> Device_Iter {
	format := device_delta_format(self)
	n := 0
	if diff, overflow := intrinsics.overflow_sub(device_end_size(self), device_start_size(self)); !overflow {
		n = int(diff) + 1
	}
	return {
		words = device_delta_value(self),
		format = format,
		n = n,
		deltas_per_word = delta_format_deltas_per_word(format),
	}
}

device_iter_next :: proc(it: ^Device_Iter) -> (value: i8, ok: bool) {
	for it.decoded_pos >= it.decoded_len {
		if it.word >= len(it.words) {
			return 0, false
		}
		val := font_types.big_endian_get(it.words[it.word])
		it.word += 1
		it.decoded, it.decoded_len = iter_packed_values(val, it.format, it.n)
		it.decoded_pos = 0
		it.n = usize_saturating_sub(it.n, it.deltas_per_word)
	}
	value = it.decoded[it.decoded_pos]
	it.decoded_pos += 1
	return value, true
}

// The first `count` of `decoded` are the values of `raw`, at most `n` of them.
@(private)
iter_packed_values :: proc(raw: u16, format: Delta_Format, n: int) -> (decoded: [8]i8, count: int) {
	mask, sign_mask: u16
	bits: int
	#partial switch format {
	case .Local2_Bit_Deltas:
		mask, sign_mask, bits = 0b11, 0b10, 2
	case .Local4_Bit_Deltas:
		mask, sign_mask, bits = 0b1111, 0b1000, 4
	case .Local8_Bit_Deltas:
		mask, sign_mask, bits = 0b1111_1111, 0b1000_0000, 8
	}

	// The other formats have no words to decode.
	if bits == 0 {
		return
	}
	max_per_word := 16 / bits
	for i in 0 ..< min(n, max_per_word) {
		shift := uint((16 - bits) - i * bits)
		// pull the n-bit field down to the low bits before decoding, so the
		// sign handling below always works on a low-aligned value
		val := (raw >> shift) & mask
		if val & sign_mask != 0 {
			// sign extend the n-bit value to a full i8
			decoded[i] = i8(u8(val | ~mask))
		} else {
			decoded[i] = i8(u8(val))
		}
		count = i + 1
	}
	return
}

delta_set_index_from_variation_index :: proc(src: Variation_Index) -> Delta_Set_Index {
	src := src
	return {outer = variation_index_delta_set_outer_index(&src), inner = variation_index_delta_set_inner_index(&src)}
}
