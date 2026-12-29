package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

feat_min_byte_range :: proc(self: ^Feat) -> Range(int) {
	return {0, feat_names_byte_range(self).end}
}

FEAT_TAG :: font_types.Tag{'f', 'e', 'a', 't'}

// impl(TopLevelTable)
feat_tag :: proc($T: typeid) -> font_types.Tag where T == Feat {
	return FEAT_TAG
}

// impl(FontRead)
feat_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Feat {
	table_data := table_data_read(Feat_Fixed_Header, data, FEAT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Feat_Fixed_Header :: struct {
	version:            font_types.Big_Endian(font_types.Major_Minor),
	feature_name_count: font_types.Big_Endian(u16),
	_reserved1:         font_types.Big_Endian(u16),
	_reserved2:         font_types.Big_Endian(u32),
}

#assert(size_of(Feat_Fixed_Header) <= FEAT_MIN_SIZE)
#assert(align_of(Feat_Fixed_Header) == 1)

// The [feature name](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6feat.html) table.
Feat :: struct {
	data: font_types.Table_Data(Feat_Fixed_Header),
}

FEAT_MIN_SIZE :: size_of(font_types.Major_Minor) + size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
feat_offset_data :: #force_inline proc(self: ^Feat) -> Font_Data {
	return {self.data.data}
}

// Version number of the feature name table (0x00010000 for the current
// version).
feat_version :: proc(self: ^Feat) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The number of entries in the feature name array.
feat_feature_name_count :: proc(self: ^Feat) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).feature_name_count)
}

// The feature name array, sorted by feature type.
feat_names :: proc(self: ^Feat) -> []Feature_Name {
	range := feat_names_byte_range(self)
	return font_data_read_array(feat_offset_data(self), Feature_Name, range) or_else nil
}

feat_version_byte_range :: proc(self: ^Feat) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

feat_feature_name_count_byte_range :: proc(self: ^Feat) -> Range(int) {
	start := feat_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

feat__reserved1_byte_range :: proc(self: ^Feat) -> Range(int) {
	start := feat_feature_name_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

feat__reserved2_byte_range :: proc(self: ^Feat) -> Range(int) {
	start := feat__reserved1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

feat_names_byte_range :: proc(self: ^Feat) -> Range(int) {
	feature_name_count := feat_feature_name_count(self)
	start := feat__reserved2_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(feature_name_count), size_of(Feature_Name)))
	return {start, end}
}

#assert(FEAT_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Type, flags and names for a feature.
Feature_Name :: struct {
	// Feature type.
	feature:              font_types.Big_Endian(u16),
	// The number of records in the setting name array.
	n_settings:           font_types.Big_Endian(u16),
	// Offset in bytes from the beginning of this table to this feature's
	// setting name array. The actual type of record this offset refers
	// to will depend on the exclusivity value, as described below.
	setting_table_offset: font_types.Big_Endian(font_types.Offset32),
	// Flags associated with the feature type.
	feature_flags:        font_types.Big_Endian(u16),
	// The name table index for the feature's name.
	name_index:           font_types.Big_Endian(font_types.Name_Id),
}

#assert(
	size_of(Feature_Name) ==
	size_of(u16) + size_of(u16) + size_of(font_types.Offset32) + size_of(u16) + size_of(font_types.Name_Id),
)
#assert(align_of(Feature_Name) == 1)

// Feature type.
feature_name_feature :: proc(self: Feature_Name) -> u16 {
	return font_types.big_endian_get(self.feature)
}

// The number of records in the setting name array.
feature_name_n_settings :: proc(self: Feature_Name) -> u16 {
	return font_types.big_endian_get(self.n_settings)
}

// Offset in bytes from the beginning of this table to this feature's
// setting name array. The actual type of record this offset refers
// to will depend on the exclusivity value, as described below.
feature_name_setting_table_offset :: proc(self: Feature_Name) -> font_types.Offset32 {
	return font_types.big_endian_get(self.setting_table_offset)
}

// Offset in bytes from the beginning of this table to this feature's
// setting name array. The actual type of record this offset refers
// to will depend on the exclusivity value, as described below.
//
// `data` is the parent table's `offset_data`.
feature_name_setting_table :: proc(
	self: Feature_Name,
	data: Font_Data,
) -> (
	value: Setting_Name_Array,
	err: Read_Error,
) {
	args := feature_name_n_settings(self)
	return offset_resolve_with_args(feature_name_setting_table_offset(self), Setting_Name_Array, data, args)
}

// Flags associated with the feature type.
feature_name_feature_flags :: proc(self: Feature_Name) -> u16 {
	return font_types.big_endian_get(self.feature_flags)
}

// The name table index for the feature's name.
feature_name_name_index :: proc(self: Feature_Name) -> font_types.Name_Id {
	return font_types.big_endian_get(self.name_index)
}

setting_name_array_min_byte_range :: proc(self: ^Setting_Name_Array) -> Range(int) {
	return {0, setting_name_array_settings_byte_range(self).end}
}

// impl(FontRead)
setting_name_array_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Setting_Name_Array {
	table_data := table_data_read(Setting_Name_Array_Fixed_Header, data, SETTING_NAME_ARRAY_MIN_SIZE) or_return
	return {data = table_data, n_settings = args}, nil
}

// The fields at the start of the table, which are read directly.
Setting_Name_Array_Fixed_Header :: struct {}

#assert(size_of(Setting_Name_Array_Fixed_Header) <= SETTING_NAME_ARRAY_MIN_SIZE)
#assert(align_of(Setting_Name_Array_Fixed_Header) == 1)

Setting_Name_Array :: struct {
	data:       font_types.Table_Data(Setting_Name_Array_Fixed_Header),
	n_settings: u16,
}

SETTING_NAME_ARRAY_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
setting_name_array_offset_data :: #force_inline proc(self: ^Setting_Name_Array) -> Font_Data {
	return {self.data.data}
}

// List of setting names for a feature.
setting_name_array_settings :: proc(self: ^Setting_Name_Array) -> []Setting_Name {
	range := setting_name_array_settings_byte_range(self)
	return font_data_read_array(setting_name_array_offset_data(self), Setting_Name, range) or_else nil
}

setting_name_array_settings_byte_range :: proc(self: ^Setting_Name_Array) -> Range(int) {
	n_settings := self.n_settings
	start := 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_settings), size_of(Setting_Name)))
	return {start, end}
}

#assert(SETTING_NAME_ARRAY_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Associates a setting with a name identifier.
Setting_Name :: struct {
	// The setting.
	setting:    font_types.Big_Endian(u16),
	// The name table index for the setting's name.
	name_index: font_types.Big_Endian(font_types.Name_Id),
}

#assert(size_of(Setting_Name) == size_of(u16) + size_of(font_types.Name_Id))
#assert(align_of(Setting_Name) == 1)

// The setting.
setting_name_setting :: proc(self: Setting_Name) -> u16 {
	return font_types.big_endian_get(self.setting)
}

// The name table index for the setting's name.
setting_name_name_index :: proc(self: Setting_Name) -> font_types.Name_Id {
	return font_types.big_endian_get(self.name_index)
}
