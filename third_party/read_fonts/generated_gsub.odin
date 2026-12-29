package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

gsub_min_byte_range :: proc(self: ^Gsub) -> Range(int) {
	return {0, gsub_lookup_list_offset_byte_range(self).end}
}

gsub_min_table_bytes :: proc(self: ^Gsub) -> []u8 {
	data, _ := font_data_slice(gsub_offset_data(self), gsub_min_byte_range(self))
	return data.bytes
}

GSUB_TAG :: font_types.Tag{'G', 'S', 'U', 'B'}

// impl(TopLevelTable)
gsub_tag :: proc($T: typeid) -> font_types.Tag where T == Gsub {
	return GSUB_TAG
}

// impl(FontRead)
gsub_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Gsub {
	table_data := table_data_read(Gsub_Fixed_Header, data, GSUB_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Gsub_Fixed_Header :: struct {
	version:             font_types.Big_Endian(font_types.Major_Minor),
	script_list_offset:  font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	feature_list_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	lookup_list_offset:  font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
}

#assert(size_of(Gsub_Fixed_Header) <= GSUB_MIN_SIZE)
#assert(align_of(Gsub_Fixed_Header) == 1)

// [GSUB](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#gsub-header)
Gsub :: struct {
	data: font_types.Table_Data(Gsub_Fixed_Header),
}

GSUB_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
gsub_offset_data :: #force_inline proc(self: ^Gsub) -> Font_Data {
	return {self.data.data}
}

// The major and minor version of the GSUB table, as a tuple (u16, u16)
gsub_version :: proc(self: ^Gsub) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Offset to ScriptList table, from beginning of GSUB table
gsub_script_list_offset :: proc(self: ^Gsub) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).script_list_offset)
}

// Offset to FeatureList table, from beginning of GSUB table
gsub_feature_list_offset :: proc(self: ^Gsub) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).feature_list_offset)
}

// Offset to LookupList table, from beginning of GSUB table
gsub_lookup_list_offset :: proc(self: ^Gsub) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_list_offset)
}

// Offset to FeatureVariations table, from beginning of the GSUB
// table (may be NULL)
gsub_feature_variations_offset :: proc(self: ^Gsub) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gsub_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gsub_feature_variations_offset_byte_range(self),
	)
}

// Attempt to resolve `gsub_feature_variations_offset`.
//
// `ok` is false when the field is absent or the offset is null.
gsub_feature_variations :: proc(self: ^Gsub) -> (value: Feature_Variations, err: Read_Error, ok: bool) {
	data := gsub_offset_data(self)
	offset := gsub_feature_variations_offset(self) or_return
	return nullable_resolve(offset, Feature_Variations, data)
}

// 32-bit offset to ScriptList, taking precedence when nonzero.
gsub_script_list2_offset :: proc(self: ^Gsub) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gsub_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gsub_script_list2_offset_byte_range(self),
	)
}

// Attempt to resolve `gsub_script_list2_offset`.
//
// `ok` is false when the field is absent or the offset is null.
gsub_script_list2 :: proc(self: ^Gsub) -> (value: Script_List, err: Read_Error, ok: bool) {
	data := gsub_offset_data(self)
	offset := gsub_script_list2_offset(self) or_return
	return nullable_resolve(offset, Script_List, data)
}

// 32-bit offset to FeatureList, taking precedence when nonzero.
gsub_feature_list2_offset :: proc(self: ^Gsub) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gsub_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gsub_feature_list2_offset_byte_range(self),
	)
}

// Attempt to resolve `gsub_feature_list2_offset`.
//
// `ok` is false when the field is absent or the offset is null.
gsub_feature_list2 :: proc(self: ^Gsub) -> (value: Feature_List, err: Read_Error, ok: bool) {
	data := gsub_offset_data(self)
	offset := gsub_feature_list2_offset(self) or_return
	return nullable_resolve(offset, Feature_List, data)
}

// 32-bit offset to LookupList2, taking precedence when nonzero.
gsub_lookup_list2_offset :: proc(self: ^Gsub) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gsub_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gsub_lookup_list2_offset_byte_range(self),
	)
}

// Attempt to resolve `gsub_lookup_list2_offset`.
//
// `ok` is false when the field is absent or the offset is null.
gsub_lookup_list2 :: proc(self: ^Gsub) -> (value: Substitution_Lookup_List2, err: Read_Error, ok: bool) {
	data := gsub_offset_data(self)
	offset := gsub_lookup_list2_offset(self) or_return
	return nullable_resolve(offset, Substitution_Lookup_List2, data)
}

gsub_version_byte_range :: proc(self: ^Gsub) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

gsub_script_list_offset_byte_range :: proc(self: ^Gsub) -> Range(int) {
	start := gsub_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gsub_feature_list_offset_byte_range :: proc(self: ^Gsub) -> Range(int) {
	start := gsub_script_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gsub_lookup_list_offset_byte_range :: proc(self: ^Gsub) -> Range(int) {
	start := gsub_feature_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gsub_feature_variations_offset_byte_range :: proc(self: ^Gsub) -> Range(int) {
	start := gsub_lookup_list_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gsub_version(self), 1, 1) else start
	return {start, end}
}

gsub_script_list2_offset_byte_range :: proc(self: ^Gsub) -> Range(int) {
	start := gsub_feature_variations_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gsub_version(self), 1, 2) else start
	return {start, end}
}

gsub_feature_list2_offset_byte_range :: proc(self: ^Gsub) -> Range(int) {
	start := gsub_script_list2_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gsub_version(self), 1, 2) else start
	return {start, end}
}

gsub_lookup_list2_offset_byte_range :: proc(self: ^Gsub) -> Range(int) {
	start := gsub_feature_list2_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gsub_version(self), 1, 2) else start
	return {start, end}
}

#assert(GSUB_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
gsub_default :: proc() -> Gsub {
	table_data, _ := font_types.table_data_make(Gsub_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// A [GSUB Lookup](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#gsubLookupTypeEnum) subtable.
//
// Each variant is a `Layout_Lookup` whose subtables are of the variant's type,
// which `layout_lookup_subtables(lookup, T)` reads.
Substitution_Lookup :: union #no_nil {
	Substitution_Lookup_Single,
	Substitution_Lookup_Multiple,
	Substitution_Lookup_Alternate,
	Substitution_Lookup_Ligature,
	Substitution_Lookup_Contextual,
	Substitution_Lookup_Chain_Contextual,
	Substitution_Lookup_Extension,
	Substitution_Lookup_Reverse,
}

// A lookup of `Single_Subst` subtables.
Substitution_Lookup_Single :: distinct Layout_Lookup
// A lookup of `Multiple_Subst` subtables.
Substitution_Lookup_Multiple :: distinct Layout_Lookup
// A lookup of `Alternate_Subst` subtables.
Substitution_Lookup_Alternate :: distinct Layout_Lookup
// A lookup of `Ligature_Subst` subtables.
Substitution_Lookup_Ligature :: distinct Layout_Lookup
// A lookup of `Substitution_Sequence_Context` subtables.
Substitution_Lookup_Contextual :: distinct Layout_Lookup
// A lookup of `Substitution_Chain_Context` subtables.
Substitution_Lookup_Chain_Contextual :: distinct Layout_Lookup
// A lookup of `Extension_Subtable` subtables.
Substitution_Lookup_Extension :: distinct Layout_Lookup
// A lookup of `Reverse_Chain_Single_Subst` subtables.
Substitution_Lookup_Reverse :: distinct Layout_Lookup

substitution_lookup_default :: proc() -> Substitution_Lookup {
	return Substitution_Lookup_Single(layout_lookup_default())
}

// impl(FontRead)
substitution_lookup_read_with_args :: proc(
	$T: typeid,
	bytes_: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Substitution_Lookup {
	discriminant := layout_lookup_read_discriminant(bytes_) or_return
	switch discriminant {
	case 1:
		lookup := font_read_read(Layout_Lookup, bytes_) or_return
		return Substitution_Lookup_Single(lookup), nil
	case 2:
		lookup := font_read_read(Layout_Lookup, bytes_) or_return
		return Substitution_Lookup_Multiple(lookup), nil
	case 3:
		lookup := font_read_read(Layout_Lookup, bytes_) or_return
		return Substitution_Lookup_Alternate(lookup), nil
	case 4:
		lookup := font_read_read(Layout_Lookup, bytes_) or_return
		return Substitution_Lookup_Ligature(lookup), nil
	case 5:
		lookup := font_read_read(Layout_Lookup, bytes_) or_return
		return Substitution_Lookup_Contextual(lookup), nil
	case 6:
		lookup := font_read_read(Layout_Lookup, bytes_) or_return
		return Substitution_Lookup_Chain_Contextual(lookup), nil
	case 7:
		lookup := font_read_read(Layout_Lookup, bytes_) or_return
		return Substitution_Lookup_Extension(lookup), nil
	case 8:
		lookup := font_read_read(Layout_Lookup, bytes_) or_return
		return Substitution_Lookup_Reverse(lookup), nil
	case:
		return {}, Read_Error_Invalid_Format(i64(discriminant))
	}
}

// Return the inner table, removing the specific generics.
//
// This lets us return a single concrete type we can call methods on.
@(private)
substitution_lookup_of_unit_type :: proc(self: ^Substitution_Lookup) -> Layout_Lookup {
	switch inner in self {
	case Substitution_Lookup_Single:
		return Layout_Lookup(inner)
	case Substitution_Lookup_Multiple:
		return Layout_Lookup(inner)
	case Substitution_Lookup_Alternate:
		return Layout_Lookup(inner)
	case Substitution_Lookup_Ligature:
		return Layout_Lookup(inner)
	case Substitution_Lookup_Contextual:
		return Layout_Lookup(inner)
	case Substitution_Lookup_Chain_Contextual:
		return Layout_Lookup(inner)
	case Substitution_Lookup_Extension:
		return Layout_Lookup(inner)
	case Substitution_Lookup_Reverse:
		return Layout_Lookup(inner)
	}
	return {}
}

// LookupType 1: [Single Substitution](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#lookuptype-1-single-substitution-subtable) Subtable
Single_Subst :: union #no_nil {
	Single_Subst_Format1,
	Single_Subst_Format2,
	Single_Subst_Format3,
	Single_Subst_Format4,
}

single_subst_default :: proc() -> Single_Subst {
	return single_subst_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
single_subst_offset_data :: proc(self: ^Single_Subst) -> Font_Data {
	switch &item in self {
	case Single_Subst_Format1:
		return single_subst_format1_offset_data(&item)
	case Single_Subst_Format2:
		return single_subst_format2_offset_data(&item)
	case Single_Subst_Format3:
		return single_subst_format3_offset_data(&item)
	case Single_Subst_Format4:
		return single_subst_format4_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
single_subst_subst_format :: proc(self: ^Single_Subst) -> u16 {
	switch &item in self {
	case Single_Subst_Format1:
		return single_subst_format1_subst_format(&item)
	case Single_Subst_Format2:
		return single_subst_format2_subst_format(&item)
	case Single_Subst_Format3:
		return single_subst_format3_subst_format(&item)
	case Single_Subst_Format4:
		return single_subst_format4_subst_format(&item)
	}
	return 0
}

// impl(FontRead)
single_subst_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Subst {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case SINGLE_SUBST_FORMAT1_FORMAT:
		return font_read_read(Single_Subst_Format1, data) or_return, nil
	case SINGLE_SUBST_FORMAT2_FORMAT:
		return font_read_read(Single_Subst_Format2, data) or_return, nil
	case SINGLE_SUBST_FORMAT3_FORMAT:
		return font_read_read(Single_Subst_Format3, data) or_return, nil
	case SINGLE_SUBST_FORMAT4_FORMAT:
		return font_read_read(Single_Subst_Format4, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

single_subst_min_byte_range :: proc(self: ^Single_Subst) -> Range(int) {
	switch &item in self {
	case Single_Subst_Format1:
		return single_subst_format1_min_byte_range(&item)
	case Single_Subst_Format2:
		return single_subst_format2_min_byte_range(&item)
	case Single_Subst_Format3:
		return single_subst_format3_min_byte_range(&item)
	case Single_Subst_Format4:
		return single_subst_format4_min_byte_range(&item)
	}
	return {}
}

single_subst_min_table_bytes :: proc(self: ^Single_Subst) -> []u8 {
	switch &item in self {
	case Single_Subst_Format1:
		return single_subst_format1_min_table_bytes(&item)
	case Single_Subst_Format2:
		return single_subst_format2_min_table_bytes(&item)
	case Single_Subst_Format3:
		return single_subst_format3_min_table_bytes(&item)
	case Single_Subst_Format4:
		return single_subst_format4_min_table_bytes(&item)
	}
	return nil
}

SINGLE_SUBST_FORMAT1_FORMAT :: u16(1)

single_subst_format1_min_byte_range :: proc(self: ^Single_Subst_Format1) -> Range(int) {
	return {0, single_subst_format1_delta_glyph_id_byte_range(self).end}
}

single_subst_format1_min_table_bytes :: proc(self: ^Single_Subst_Format1) -> []u8 {
	data, _ := font_data_slice(single_subst_format1_offset_data(self), single_subst_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
single_subst_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Subst_Format1 {
	table_data := table_data_read(Single_Subst_Format1_Fixed_Header, data, SINGLE_SUBST_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Single_Subst_Format1_Fixed_Header :: struct {
	subst_format:    font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset16),
	delta_glyph_id:  font_types.Big_Endian(i16),
}

#assert(size_of(Single_Subst_Format1_Fixed_Header) <= SINGLE_SUBST_FORMAT1_MIN_SIZE)
#assert(align_of(Single_Subst_Format1_Fixed_Header) == 1)

// [Single Substitution Format 1](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#11-single-substitution-format-1)
Single_Subst_Format1 :: struct {
	data: font_types.Table_Data(Single_Subst_Format1_Fixed_Header),
}

SINGLE_SUBST_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(i16)

// The table's data, from whose start its offsets count.
single_subst_format1_offset_data :: #force_inline proc(self: ^Single_Subst_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
single_subst_format1_subst_format :: proc(self: ^Single_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
single_subst_format1_coverage_offset :: proc(self: ^Single_Subst_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `single_subst_format1_coverage_offset`.
single_subst_format1_coverage :: proc(self: ^Single_Subst_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := single_subst_format1_offset_data(self)
	return offset_resolve(single_subst_format1_coverage_offset(self), Coverage_Table, data)
}

// Add to original glyph ID to get substitute glyph ID
single_subst_format1_delta_glyph_id :: proc(self: ^Single_Subst_Format1) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).delta_glyph_id)
}

single_subst_format1_subst_format_byte_range :: proc(self: ^Single_Subst_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

single_subst_format1_coverage_offset_byte_range :: proc(self: ^Single_Subst_Format1) -> Range(int) {
	start := single_subst_format1_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

single_subst_format1_delta_glyph_id_byte_range :: proc(self: ^Single_Subst_Format1) -> Range(int) {
	start := single_subst_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

#assert(SINGLE_SUBST_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
single_subst_format1_default :: proc() -> Single_Subst_Format1 {
	table_data, _ := font_types.table_data_make(
		Single_Subst_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

SINGLE_SUBST_FORMAT2_FORMAT :: u16(2)

single_subst_format2_min_byte_range :: proc(self: ^Single_Subst_Format2) -> Range(int) {
	return {0, single_subst_format2_substitute_glyph_ids_byte_range(self).end}
}

single_subst_format2_min_table_bytes :: proc(self: ^Single_Subst_Format2) -> []u8 {
	data, _ := font_data_slice(single_subst_format2_offset_data(self), single_subst_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
single_subst_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Subst_Format2 {
	table_data := table_data_read(Single_Subst_Format2_Fixed_Header, data, SINGLE_SUBST_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Single_Subst_Format2_Fixed_Header :: struct {
	subst_format:    font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset16),
	glyph_count:     font_types.Big_Endian(u16),
}

#assert(size_of(Single_Subst_Format2_Fixed_Header) <= SINGLE_SUBST_FORMAT2_MIN_SIZE)
#assert(align_of(Single_Subst_Format2_Fixed_Header) == 1)

// [Single Substitution Format 2](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#12-single-substitution-format-2)
Single_Subst_Format2 :: struct {
	data: font_types.Table_Data(Single_Subst_Format2_Fixed_Header),
}

SINGLE_SUBST_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
single_subst_format2_offset_data :: #force_inline proc(self: ^Single_Subst_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
single_subst_format2_subst_format :: proc(self: ^Single_Subst_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
single_subst_format2_coverage_offset :: proc(self: ^Single_Subst_Format2) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `single_subst_format2_coverage_offset`.
single_subst_format2_coverage :: proc(self: ^Single_Subst_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := single_subst_format2_offset_data(self)
	return offset_resolve(single_subst_format2_coverage_offset(self), Coverage_Table, data)
}

// Number of glyph IDs in the substituteGlyphIDs array
single_subst_format2_glyph_count :: proc(self: ^Single_Subst_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of substitute glyph IDs — ordered by Coverage index
single_subst_format2_substitute_glyph_ids :: proc(
	self: ^Single_Subst_Format2,
) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := single_subst_format2_substitute_glyph_ids_byte_range(self)
	data := single_subst_format2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

single_subst_format2_subst_format_byte_range :: proc(self: ^Single_Subst_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

single_subst_format2_coverage_offset_byte_range :: proc(self: ^Single_Subst_Format2) -> Range(int) {
	start := single_subst_format2_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

single_subst_format2_glyph_count_byte_range :: proc(self: ^Single_Subst_Format2) -> Range(int) {
	start := single_subst_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

single_subst_format2_substitute_glyph_ids_byte_range :: proc(self: ^Single_Subst_Format2) -> Range(int) {
	glyph_count := single_subst_format2_glyph_count(self)
	start := single_subst_format2_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Glyph_Id16))),
	)
	return {start, end}
}

MULTIPLE_SUBST_FORMAT1_FORMAT :: u16(1)

multiple_subst_format1_min_byte_range :: proc(self: ^Multiple_Subst_Format1) -> Range(int) {
	return {0, multiple_subst_format1_sequence_offsets_byte_range(self).end}
}

multiple_subst_format1_min_table_bytes :: proc(self: ^Multiple_Subst_Format1) -> []u8 {
	data, _ := font_data_slice(multiple_subst_format1_offset_data(self), multiple_subst_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
multiple_subst_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Multiple_Subst_Format1 {
	table_data := table_data_read(Multiple_Subst_Format1_Fixed_Header, data, MULTIPLE_SUBST_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Multiple_Subst_Format1_Fixed_Header :: struct {
	subst_format:    font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset16),
	sequence_count:  font_types.Big_Endian(u16),
}

#assert(size_of(Multiple_Subst_Format1_Fixed_Header) <= MULTIPLE_SUBST_FORMAT1_MIN_SIZE)
#assert(align_of(Multiple_Subst_Format1_Fixed_Header) == 1)

// [Multiple Substitution Format 1](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#21-multiple-substitution-format-1)
Multiple_Subst_Format1 :: struct {
	data: font_types.Table_Data(Multiple_Subst_Format1_Fixed_Header),
}

MULTIPLE_SUBST_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
multiple_subst_format1_offset_data :: #force_inline proc(self: ^Multiple_Subst_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
multiple_subst_format1_subst_format :: proc(self: ^Multiple_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
multiple_subst_format1_coverage_offset :: proc(self: ^Multiple_Subst_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `multiple_subst_format1_coverage_offset`.
multiple_subst_format1_coverage :: proc(self: ^Multiple_Subst_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := multiple_subst_format1_offset_data(self)
	return offset_resolve(multiple_subst_format1_coverage_offset(self), Coverage_Table, data)
}

// Number of Sequence table offsets in the sequenceOffsets array
multiple_subst_format1_sequence_count :: proc(self: ^Multiple_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).sequence_count)
}

// Array of offsets to Sequence tables. Offsets are from beginning
// of substitution subtable, ordered by Coverage index
multiple_subst_format1_sequence_offsets :: proc(
	self: ^Multiple_Subst_Format1,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := multiple_subst_format1_sequence_offsets_byte_range(self)
	data := multiple_subst_format1_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `multiple_subst_format1_sequence_offsets`.
multiple_subst_format1_sequences :: proc(
	self: ^Multiple_Subst_Format1,
) -> Array_Of_Offsets(Sequence, font_types.Offset16, struct {}) {
	data := multiple_subst_format1_offset_data(self)
	offsets := multiple_subst_format1_sequence_offsets(self)
	return array_of_offsets_make(Sequence, offsets, data)
}

multiple_subst_format1_subst_format_byte_range :: proc(self: ^Multiple_Subst_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

multiple_subst_format1_coverage_offset_byte_range :: proc(self: ^Multiple_Subst_Format1) -> Range(int) {
	start := multiple_subst_format1_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

multiple_subst_format1_sequence_count_byte_range :: proc(self: ^Multiple_Subst_Format1) -> Range(int) {
	start := multiple_subst_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

multiple_subst_format1_sequence_offsets_byte_range :: proc(self: ^Multiple_Subst_Format1) -> Range(int) {
	sequence_count := multiple_subst_format1_sequence_count(self)
	start := multiple_subst_format1_sequence_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(sequence_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(MULTIPLE_SUBST_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
multiple_subst_format1_default :: proc() -> Multiple_Subst_Format1 {
	table_data, _ := font_types.table_data_make(
		Multiple_Subst_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

sequence_min_byte_range :: proc(self: ^Sequence) -> Range(int) {
	return {0, sequence_substitute_glyph_ids_byte_range(self).end}
}

sequence_min_table_bytes :: proc(self: ^Sequence) -> []u8 {
	data, _ := font_data_slice(sequence_offset_data(self), sequence_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
sequence_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence {
	table_data := table_data_read(Sequence_Fixed_Header, data, SEQUENCE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Fixed_Header :: struct {
	glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Fixed_Header) <= SEQUENCE_MIN_SIZE)
#assert(align_of(Sequence_Fixed_Header) == 1)

// Part of `Multiple_Subst_Format1`.
Sequence :: struct {
	data: font_types.Table_Data(Sequence_Fixed_Header),
}

SEQUENCE_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
sequence_offset_data :: #force_inline proc(self: ^Sequence) -> Font_Data {
	return {self.data.data}
}

// Number of glyph IDs in the substituteGlyphIDs array. This must
// always be greater than 0.
sequence_glyph_count :: proc(self: ^Sequence) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// String of glyph IDs to substitute
sequence_substitute_glyph_ids :: proc(self: ^Sequence) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := sequence_substitute_glyph_ids_byte_range(self)
	data := sequence_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

sequence_glyph_count_byte_range :: proc(self: ^Sequence) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_substitute_glyph_ids_byte_range :: proc(self: ^Sequence) -> Range(int) {
	glyph_count := sequence_glyph_count(self)
	start := sequence_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Glyph_Id16))),
	)
	return {start, end}
}

#assert(SEQUENCE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
sequence_default :: proc() -> Sequence {
	table_data, _ := font_types.table_data_make(Sequence_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

ALTERNATE_SUBST_FORMAT1_FORMAT :: u16(1)

alternate_subst_format1_min_byte_range :: proc(self: ^Alternate_Subst_Format1) -> Range(int) {
	return {0, alternate_subst_format1_alternate_set_offsets_byte_range(self).end}
}

alternate_subst_format1_min_table_bytes :: proc(self: ^Alternate_Subst_Format1) -> []u8 {
	data, _ := font_data_slice(alternate_subst_format1_offset_data(self), alternate_subst_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
alternate_subst_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Alternate_Subst_Format1 {
	table_data := table_data_read(
		Alternate_Subst_Format1_Fixed_Header,
		data,
		ALTERNATE_SUBST_FORMAT1_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Alternate_Subst_Format1_Fixed_Header :: struct {
	subst_format:        font_types.Big_Endian(u16),
	coverage_offset:     font_types.Big_Endian(font_types.Offset16),
	alternate_set_count: font_types.Big_Endian(u16),
}

#assert(size_of(Alternate_Subst_Format1_Fixed_Header) <= ALTERNATE_SUBST_FORMAT1_MIN_SIZE)
#assert(align_of(Alternate_Subst_Format1_Fixed_Header) == 1)

// [Alternate Substitution Format 1](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#31-alternate-substitution-format-1)
Alternate_Subst_Format1 :: struct {
	data: font_types.Table_Data(Alternate_Subst_Format1_Fixed_Header),
}

ALTERNATE_SUBST_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
alternate_subst_format1_offset_data :: #force_inline proc(self: ^Alternate_Subst_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
alternate_subst_format1_subst_format :: proc(self: ^Alternate_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
alternate_subst_format1_coverage_offset :: proc(self: ^Alternate_Subst_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `alternate_subst_format1_coverage_offset`.
alternate_subst_format1_coverage :: proc(self: ^Alternate_Subst_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := alternate_subst_format1_offset_data(self)
	return offset_resolve(alternate_subst_format1_coverage_offset(self), Coverage_Table, data)
}

// Number of AlternateSet tables
alternate_subst_format1_alternate_set_count :: proc(self: ^Alternate_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).alternate_set_count)
}

// Array of offsets to AlternateSet tables. Offsets are from
// beginning of substitution subtable, ordered by Coverage index
alternate_subst_format1_alternate_set_offsets :: proc(
	self: ^Alternate_Subst_Format1,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := alternate_subst_format1_alternate_set_offsets_byte_range(self)
	data := alternate_subst_format1_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `alternate_subst_format1_alternate_set_offsets`.
alternate_subst_format1_alternate_sets :: proc(
	self: ^Alternate_Subst_Format1,
) -> Array_Of_Offsets(Alternate_Set, font_types.Offset16, struct {}) {
	data := alternate_subst_format1_offset_data(self)
	offsets := alternate_subst_format1_alternate_set_offsets(self)
	return array_of_offsets_make(Alternate_Set, offsets, data)
}

alternate_subst_format1_subst_format_byte_range :: proc(self: ^Alternate_Subst_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

alternate_subst_format1_coverage_offset_byte_range :: proc(self: ^Alternate_Subst_Format1) -> Range(int) {
	start := alternate_subst_format1_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

alternate_subst_format1_alternate_set_count_byte_range :: proc(self: ^Alternate_Subst_Format1) -> Range(int) {
	start := alternate_subst_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

alternate_subst_format1_alternate_set_offsets_byte_range :: proc(self: ^Alternate_Subst_Format1) -> Range(int) {
	alternate_set_count := alternate_subst_format1_alternate_set_count(self)
	start := alternate_subst_format1_alternate_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(alternate_set_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(ALTERNATE_SUBST_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
alternate_subst_format1_default :: proc() -> Alternate_Subst_Format1 {
	table_data, _ := font_types.table_data_make(
		Alternate_Subst_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

alternate_set_min_byte_range :: proc(self: ^Alternate_Set) -> Range(int) {
	return {0, alternate_set_alternate_glyph_ids_byte_range(self).end}
}

alternate_set_min_table_bytes :: proc(self: ^Alternate_Set) -> []u8 {
	data, _ := font_data_slice(alternate_set_offset_data(self), alternate_set_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
alternate_set_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Alternate_Set {
	table_data := table_data_read(Alternate_Set_Fixed_Header, data, ALTERNATE_SET_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Alternate_Set_Fixed_Header :: struct {
	glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Alternate_Set_Fixed_Header) <= ALTERNATE_SET_MIN_SIZE)
#assert(align_of(Alternate_Set_Fixed_Header) == 1)

// Part of `Alternate_Subst_Format1`.
Alternate_Set :: struct {
	data: font_types.Table_Data(Alternate_Set_Fixed_Header),
}

ALTERNATE_SET_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
alternate_set_offset_data :: #force_inline proc(self: ^Alternate_Set) -> Font_Data {
	return {self.data.data}
}

// Number of glyph IDs in the alternateGlyphIDs array
alternate_set_glyph_count :: proc(self: ^Alternate_Set) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of alternate glyph IDs, in arbitrary order
alternate_set_alternate_glyph_ids :: proc(self: ^Alternate_Set) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := alternate_set_alternate_glyph_ids_byte_range(self)
	data := alternate_set_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

alternate_set_glyph_count_byte_range :: proc(self: ^Alternate_Set) -> Range(int) {
	return {0, size_of(u16)}
}

alternate_set_alternate_glyph_ids_byte_range :: proc(self: ^Alternate_Set) -> Range(int) {
	glyph_count := alternate_set_glyph_count(self)
	start := alternate_set_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Glyph_Id16))),
	)
	return {start, end}
}

#assert(ALTERNATE_SET_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
alternate_set_default :: proc() -> Alternate_Set {
	table_data, _ := font_types.table_data_make(Alternate_Set_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

LIGATURE_SUBST_FORMAT1_FORMAT :: u16(1)

ligature_subst_format1_min_byte_range :: proc(self: ^Ligature_Subst_Format1) -> Range(int) {
	return {0, ligature_subst_format1_ligature_set_offsets_byte_range(self).end}
}

ligature_subst_format1_min_table_bytes :: proc(self: ^Ligature_Subst_Format1) -> []u8 {
	data, _ := font_data_slice(ligature_subst_format1_offset_data(self), ligature_subst_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_subst_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Subst_Format1 {
	table_data := table_data_read(Ligature_Subst_Format1_Fixed_Header, data, LIGATURE_SUBST_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Subst_Format1_Fixed_Header :: struct {
	subst_format:       font_types.Big_Endian(u16),
	coverage_offset:    font_types.Big_Endian(font_types.Offset16),
	ligature_set_count: font_types.Big_Endian(u16),
}

#assert(size_of(Ligature_Subst_Format1_Fixed_Header) <= LIGATURE_SUBST_FORMAT1_MIN_SIZE)
#assert(align_of(Ligature_Subst_Format1_Fixed_Header) == 1)

// [Ligature Substitution Format 1](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#41-ligature-substitution-format-1)
Ligature_Subst_Format1 :: struct {
	data: font_types.Table_Data(Ligature_Subst_Format1_Fixed_Header),
}

LIGATURE_SUBST_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
ligature_subst_format1_offset_data :: #force_inline proc(self: ^Ligature_Subst_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
ligature_subst_format1_subst_format :: proc(self: ^Ligature_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
ligature_subst_format1_coverage_offset :: proc(self: ^Ligature_Subst_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `ligature_subst_format1_coverage_offset`.
ligature_subst_format1_coverage :: proc(self: ^Ligature_Subst_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := ligature_subst_format1_offset_data(self)
	return offset_resolve(ligature_subst_format1_coverage_offset(self), Coverage_Table, data)
}

// Number of LigatureSet tables
ligature_subst_format1_ligature_set_count :: proc(self: ^Ligature_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_set_count)
}

// Array of offsets to LigatureSet tables. Offsets are from
// beginning of substitution subtable, ordered by Coverage index
ligature_subst_format1_ligature_set_offsets :: proc(
	self: ^Ligature_Subst_Format1,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := ligature_subst_format1_ligature_set_offsets_byte_range(self)
	data := ligature_subst_format1_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `ligature_subst_format1_ligature_set_offsets`.
ligature_subst_format1_ligature_sets :: proc(
	self: ^Ligature_Subst_Format1,
) -> Array_Of_Offsets(Ligature_Set, font_types.Offset16, struct {}) {
	data := ligature_subst_format1_offset_data(self)
	offsets := ligature_subst_format1_ligature_set_offsets(self)
	return array_of_offsets_make(Ligature_Set, offsets, data)
}

ligature_subst_format1_subst_format_byte_range :: proc(self: ^Ligature_Subst_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

ligature_subst_format1_coverage_offset_byte_range :: proc(self: ^Ligature_Subst_Format1) -> Range(int) {
	start := ligature_subst_format1_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

ligature_subst_format1_ligature_set_count_byte_range :: proc(self: ^Ligature_Subst_Format1) -> Range(int) {
	start := ligature_subst_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

ligature_subst_format1_ligature_set_offsets_byte_range :: proc(self: ^Ligature_Subst_Format1) -> Range(int) {
	ligature_set_count := ligature_subst_format1_ligature_set_count(self)
	start := ligature_subst_format1_ligature_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(ligature_set_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(LIGATURE_SUBST_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
ligature_subst_format1_default :: proc() -> Ligature_Subst_Format1 {
	table_data, _ := font_types.table_data_make(
		Ligature_Subst_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

ligature_set_min_byte_range :: proc(self: ^Ligature_Set) -> Range(int) {
	return {0, ligature_set_ligature_offsets_byte_range(self).end}
}

ligature_set_min_table_bytes :: proc(self: ^Ligature_Set) -> []u8 {
	data, _ := font_data_slice(ligature_set_offset_data(self), ligature_set_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_set_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Set {
	table_data := table_data_read(Ligature_Set_Fixed_Header, data, LIGATURE_SET_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Set_Fixed_Header :: struct {
	ligature_count: font_types.Big_Endian(u16),
}

#assert(size_of(Ligature_Set_Fixed_Header) <= LIGATURE_SET_MIN_SIZE)
#assert(align_of(Ligature_Set_Fixed_Header) == 1)

// Part of `Ligature_Subst_Format1`.
Ligature_Set :: struct {
	data: font_types.Table_Data(Ligature_Set_Fixed_Header),
}

LIGATURE_SET_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
ligature_set_offset_data :: #force_inline proc(self: ^Ligature_Set) -> Font_Data {
	return {self.data.data}
}

// Number of Ligature tables
ligature_set_ligature_count :: proc(self: ^Ligature_Set) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_count)
}

// Array of offsets to Ligature tables. Offsets are from beginning
// of LigatureSet table, ordered by preference.
ligature_set_ligature_offsets :: proc(self: ^Ligature_Set) -> []font_types.Big_Endian(font_types.Offset16) {
	range := ligature_set_ligature_offsets_byte_range(self)
	data := ligature_set_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `ligature_set_ligature_offsets`.
ligature_set_ligatures :: proc(self: ^Ligature_Set) -> Array_Of_Offsets(Ligature, font_types.Offset16, struct {}) {
	data := ligature_set_offset_data(self)
	offsets := ligature_set_ligature_offsets(self)
	return array_of_offsets_make(Ligature, offsets, data)
}

ligature_set_ligature_count_byte_range :: proc(self: ^Ligature_Set) -> Range(int) {
	return {0, size_of(u16)}
}

ligature_set_ligature_offsets_byte_range :: proc(self: ^Ligature_Set) -> Range(int) {
	ligature_count := ligature_set_ligature_count(self)
	start := ligature_set_ligature_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(ligature_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(LIGATURE_SET_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
ligature_set_default :: proc() -> Ligature_Set {
	table_data, _ := font_types.table_data_make(Ligature_Set_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

ligature_min_byte_range :: proc(self: ^Ligature) -> Range(int) {
	return {0, ligature_component_glyph_ids_byte_range(self).end}
}

ligature_min_table_bytes :: proc(self: ^Ligature) -> []u8 {
	data, _ := font_data_slice(ligature_offset_data(self), ligature_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature {
	table_data := table_data_read(Ligature_Fixed_Header, data, LIGATURE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Fixed_Header :: struct {
	ligature_glyph:  font_types.Big_Endian(font_types.Glyph_Id16),
	component_count: font_types.Big_Endian(u16),
}

#assert(size_of(Ligature_Fixed_Header) <= LIGATURE_MIN_SIZE)
#assert(align_of(Ligature_Fixed_Header) == 1)

// Part of `Ligature_Subst_Format1`.
Ligature :: struct {
	data: font_types.Table_Data(Ligature_Fixed_Header),
}

LIGATURE_MIN_SIZE :: size_of(font_types.Glyph_Id16) + size_of(u16)

// The table's data, from whose start its offsets count.
ligature_offset_data :: #force_inline proc(self: ^Ligature) -> Font_Data {
	return {self.data.data}
}

// glyph ID of ligature to substitute
ligature_ligature_glyph :: proc(self: ^Ligature) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_glyph)
}

// Number of components in the ligature
ligature_component_count :: proc(self: ^Ligature) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).component_count)
}

// Array of component glyph IDs — start with the second
// component, ordered in writing direction
ligature_component_glyph_ids :: proc(self: ^Ligature) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := ligature_component_glyph_ids_byte_range(self)
	data := ligature_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

ligature_ligature_glyph_byte_range :: proc(self: ^Ligature) -> Range(int) {
	return {0, size_of(font_types.Glyph_Id16)}
}

ligature_component_count_byte_range :: proc(self: ^Ligature) -> Range(int) {
	start := ligature_ligature_glyph_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

ligature_component_glyph_ids_byte_range :: proc(self: ^Ligature) -> Range(int) {
	component_count := ligature_component_count(self)
	start := ligature_component_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			transforms_subtract(component_count, 1),
			size_of(font_types.Big_Endian(font_types.Glyph_Id16)),
		),
	)
	return {start, end}
}

#assert(LIGATURE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
ligature_default :: proc() -> Ligature {
	table_data, _ := font_types.table_data_make(Ligature_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// The extension lookup type, the table's second field.
extension_subst_format1_read_discriminant :: proc(data: Font_Data) -> (value: u16, err: Read_Error) {
	return font_data_read_at(data, u16, size_of(u16))
}

extension_subst_format1_min_byte_range :: proc(self: ^Extension_Subst_Format1($T)) -> Range(int) {
	return {0, extension_subst_format1_extension_offset_byte_range(self).end}
}

extension_subst_format1_min_table_bytes :: proc(self: ^Extension_Subst_Format1($T)) -> []u8 {
	data, _ := font_data_slice(extension_subst_format1_offset_data(self), extension_subst_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
extension_subst_format1_read_with_args :: proc(
	$T: typeid/Extension_Subst_Format1($U),
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) {
	table_data := table_data_read(
		Extension_Subst_Format1_Fixed_Header,
		data,
		EXTENSION_SUBST_FORMAT1_MIN_SIZE,
	) or_return
	return T{data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Extension_Subst_Format1_Fixed_Header :: struct {
	subst_format:          font_types.Big_Endian(u16),
	extension_lookup_type: font_types.Big_Endian(u16),
	extension_offset:      font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Extension_Subst_Format1_Fixed_Header) <= EXTENSION_SUBST_FORMAT1_MIN_SIZE)
#assert(align_of(Extension_Subst_Format1_Fixed_Header) == 1)

// [Extension Substitution Subtable Format 1](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#71-extension-substitution-subtable-format-1)
//
// `T` is the type of the extension subtable (`struct {}` where it isn't known
// yet). No field has it: the `extension_lookup_extension` group and
// `Subtables(T, Ext)` find the subtable's type by it.
Extension_Subst_Format1 :: struct($T: typeid) {
	data: font_types.Table_Data(Extension_Subst_Format1_Fixed_Header),
}

EXTENSION_SUBST_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
extension_subst_format1_offset_data :: #force_inline proc(self: ^Extension_Subst_Format1($T)) -> Font_Data {
	return {self.data.data}
}

// Format identifier. Set to 1.
extension_subst_format1_subst_format :: proc(self: ^Extension_Subst_Format1($T)) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Lookup type of subtable referenced by extensionOffset (that is,
// the extension subtable).
extension_subst_format1_extension_lookup_type :: proc(self: ^Extension_Subst_Format1($T)) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).extension_lookup_type)
}

// Offset to the extension subtable, of lookup type
// extensionLookupType, relative to the start of the
// ExtensionSubstFormat1 subtable.
extension_subst_format1_extension_offset :: proc(self: ^Extension_Subst_Format1($T)) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).extension_offset)
}

// Attempt to resolve `extension_subst_format1_extension_offset`.
// impl(ExtensionLookup)
extension_subst_format1_extension :: proc(self: ^Extension_Subst_Format1($T)) -> (value: T, err: Read_Error) {
	data := extension_subst_format1_offset_data(self)
	return offset_resolve(extension_subst_format1_extension_offset(self), T, data)
}

extension_subst_format1_subst_format_byte_range :: proc(self: ^Extension_Subst_Format1($T)) -> Range(int) {
	return {0, size_of(u16)}
}

extension_subst_format1_extension_lookup_type_byte_range :: proc(self: ^Extension_Subst_Format1($T)) -> Range(int) {
	start := extension_subst_format1_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

extension_subst_format1_extension_offset_byte_range :: proc(self: ^Extension_Subst_Format1($T)) -> Range(int) {
	start := extension_subst_format1_extension_lookup_type_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

#assert(EXTENSION_SUBST_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data whose extension subtable is a
// `T`.
extension_subst_format1_default :: proc($T: typeid) -> Extension_Subst_Format1(T) {
	table_data, _ := font_types.table_data_make(
		Extension_Subst_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

// A [GSUB Extension Substitution](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#ES) subtable
Extension_Subtable :: union #no_nil {
	Extension_Subst_Format1(Single_Subst),
	Extension_Subst_Format1(Multiple_Subst),
	Extension_Subst_Format1(Alternate_Subst),
	Extension_Subst_Format1(Ligature_Subst),
	Extension_Subst_Format1(Substitution_Sequence_Context),
	Extension_Subst_Format1(Substitution_Chain_Context),
	Extension_Subst_Format1(Reverse_Chain_Single_Subst),
}

extension_subtable_default :: proc() -> Extension_Subtable {
	return extension_subst_format1_default(Single_Subst)
}

// impl(FontRead)
extension_subtable_read_with_args :: proc(
	$T: typeid,
	bytes_: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Extension_Subtable {
	discriminant := extension_subst_format1_read_discriminant(bytes_) or_return
	switch discriminant {
	case 1:
		return font_read_read(Extension_Subst_Format1(Single_Subst), bytes_) or_return, nil
	case 2:
		return font_read_read(Extension_Subst_Format1(Multiple_Subst), bytes_) or_return, nil
	case 3:
		return font_read_read(Extension_Subst_Format1(Alternate_Subst), bytes_) or_return, nil
	case 4:
		return font_read_read(Extension_Subst_Format1(Ligature_Subst), bytes_) or_return, nil
	case 5:
		return font_read_read(Extension_Subst_Format1(Substitution_Sequence_Context), bytes_) or_return, nil
	case 6:
		return font_read_read(Extension_Subst_Format1(Substitution_Chain_Context), bytes_) or_return, nil
	case 8:
		return font_read_read(Extension_Subst_Format1(Reverse_Chain_Single_Subst), bytes_) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(discriminant))
	}
}

REVERSE_CHAIN_SINGLE_SUBST_FORMAT1_FORMAT :: u16(1)

reverse_chain_single_subst_format1_min_byte_range :: proc(self: ^Reverse_Chain_Single_Subst_Format1) -> Range(int) {
	return {0, reverse_chain_single_subst_format1_substitute_glyph_ids_byte_range(self).end}
}

reverse_chain_single_subst_format1_min_table_bytes :: proc(self: ^Reverse_Chain_Single_Subst_Format1) -> []u8 {
	data, _ := font_data_slice(
		reverse_chain_single_subst_format1_offset_data(self),
		reverse_chain_single_subst_format1_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
reverse_chain_single_subst_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Reverse_Chain_Single_Subst_Format1 {
	table_data := table_data_read(
		Reverse_Chain_Single_Subst_Format1_Fixed_Header,
		data,
		REVERSE_CHAIN_SINGLE_SUBST_FORMAT1_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Reverse_Chain_Single_Subst_Format1_Fixed_Header :: struct {
	subst_format:          font_types.Big_Endian(u16),
	coverage_offset:       font_types.Big_Endian(font_types.Offset16),
	backtrack_glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Reverse_Chain_Single_Subst_Format1_Fixed_Header) <= REVERSE_CHAIN_SINGLE_SUBST_FORMAT1_MIN_SIZE)
#assert(align_of(Reverse_Chain_Single_Subst_Format1_Fixed_Header) == 1)

// [Reverse Chaining Contextual Single Substitution Format 1](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#81-reverse-chaining-contextual-single-substitution-format-1-coverage-based-glyph-contexts)
Reverse_Chain_Single_Subst_Format1 :: struct {
	data: font_types.Table_Data(Reverse_Chain_Single_Subst_Format1_Fixed_Header),
}

REVERSE_CHAIN_SINGLE_SUBST_FORMAT1_MIN_SIZE ::
	size_of(u16) + size_of(font_types.Offset16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
reverse_chain_single_subst_format1_offset_data :: #force_inline proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
reverse_chain_single_subst_format1_subst_format :: proc(self: ^Reverse_Chain_Single_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable.
reverse_chain_single_subst_format1_coverage_offset :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `reverse_chain_single_subst_format1_coverage_offset`.
reverse_chain_single_subst_format1_coverage :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := reverse_chain_single_subst_format1_offset_data(self)
	return offset_resolve(reverse_chain_single_subst_format1_coverage_offset(self), Coverage_Table, data)
}

// Number of glyphs in the backtrack sequence.
reverse_chain_single_subst_format1_backtrack_glyph_count :: proc(self: ^Reverse_Chain_Single_Subst_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backtrack_glyph_count)
}

// Array of offsets to coverage tables in backtrack sequence, in
// glyph sequence order.
reverse_chain_single_subst_format1_backtrack_coverage_offsets :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := reverse_chain_single_subst_format1_backtrack_coverage_offsets_byte_range(self)
	data := reverse_chain_single_subst_format1_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `reverse_chain_single_subst_format1_backtrack_coverage_offsets`.
reverse_chain_single_subst_format1_backtrack_coverages :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset16, struct {}) {
	data := reverse_chain_single_subst_format1_offset_data(self)
	offsets := reverse_chain_single_subst_format1_backtrack_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Number of glyphs in lookahead sequence.
reverse_chain_single_subst_format1_lookahead_glyph_count :: proc(self: ^Reverse_Chain_Single_Subst_Format1) -> u16 {
	range := reverse_chain_single_subst_format1_lookahead_glyph_count_byte_range(self)
	return font_data_read_at(reverse_chain_single_subst_format1_offset_data(self), u16, range.start) or_else {}
}

// Array of offsets to coverage tables in lookahead sequence, in
// glyph sequence order.
reverse_chain_single_subst_format1_lookahead_coverage_offsets :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := reverse_chain_single_subst_format1_lookahead_coverage_offsets_byte_range(self)
	data := reverse_chain_single_subst_format1_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `reverse_chain_single_subst_format1_lookahead_coverage_offsets`.
reverse_chain_single_subst_format1_lookahead_coverages :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset16, struct {}) {
	data := reverse_chain_single_subst_format1_offset_data(self)
	offsets := reverse_chain_single_subst_format1_lookahead_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Number of glyph IDs in the substituteGlyphIDs array.
reverse_chain_single_subst_format1_glyph_count :: proc(self: ^Reverse_Chain_Single_Subst_Format1) -> u16 {
	range := reverse_chain_single_subst_format1_glyph_count_byte_range(self)
	return font_data_read_at(reverse_chain_single_subst_format1_offset_data(self), u16, range.start) or_else {}
}

// Array of substitute glyph IDs — ordered by Coverage index.
reverse_chain_single_subst_format1_substitute_glyph_ids :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := reverse_chain_single_subst_format1_substitute_glyph_ids_byte_range(self)
	data := reverse_chain_single_subst_format1_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

reverse_chain_single_subst_format1_subst_format_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Range(int) {
	return {0, size_of(u16)}
}

reverse_chain_single_subst_format1_coverage_offset_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Range(int) {
	start := reverse_chain_single_subst_format1_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

reverse_chain_single_subst_format1_backtrack_glyph_count_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Range(int) {
	start := reverse_chain_single_subst_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

reverse_chain_single_subst_format1_backtrack_coverage_offsets_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Range(int) {
	backtrack_glyph_count := reverse_chain_single_subst_format1_backtrack_glyph_count(self)
	start := reverse_chain_single_subst_format1_backtrack_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(backtrack_glyph_count),
			size_of(font_types.Big_Endian(font_types.Offset16)),
		),
	)
	return {start, end}
}

reverse_chain_single_subst_format1_lookahead_glyph_count_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Range(int) {
	start := reverse_chain_single_subst_format1_backtrack_coverage_offsets_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

reverse_chain_single_subst_format1_lookahead_coverage_offsets_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Range(int) {
	lookahead_glyph_count := reverse_chain_single_subst_format1_lookahead_glyph_count(self)
	start := reverse_chain_single_subst_format1_lookahead_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(lookahead_glyph_count),
			size_of(font_types.Big_Endian(font_types.Offset16)),
		),
	)
	return {start, end}
}

reverse_chain_single_subst_format1_glyph_count_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Range(int) {
	start := reverse_chain_single_subst_format1_lookahead_coverage_offsets_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

reverse_chain_single_subst_format1_substitute_glyph_ids_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format1,
) -> Range(int) {
	glyph_count := reverse_chain_single_subst_format1_glyph_count(self)
	start := reverse_chain_single_subst_format1_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Glyph_Id16))),
	)
	return {start, end}
}

#assert(REVERSE_CHAIN_SINGLE_SUBST_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
reverse_chain_single_subst_format1_default :: proc() -> Reverse_Chain_Single_Subst_Format1 {
	table_data, _ := font_types.table_data_make(
		Reverse_Chain_Single_Subst_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

SINGLE_SUBST_FORMAT3_FORMAT :: u16(3)

single_subst_format3_min_byte_range :: proc(self: ^Single_Subst_Format3) -> Range(int) {
	return {0, single_subst_format3_delta_glyph_id_byte_range(self).end}
}

single_subst_format3_min_table_bytes :: proc(self: ^Single_Subst_Format3) -> []u8 {
	data, _ := font_data_slice(single_subst_format3_offset_data(self), single_subst_format3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
single_subst_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Subst_Format3 {
	table_data := table_data_read(Single_Subst_Format3_Fixed_Header, data, SINGLE_SUBST_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Single_Subst_Format3_Fixed_Header :: struct {
	subst_format:    font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset32),
	delta_glyph_id:  font_types.Big_Endian(font_types.Int24),
}

#assert(size_of(Single_Subst_Format3_Fixed_Header) <= SINGLE_SUBST_FORMAT3_MIN_SIZE)
#assert(align_of(Single_Subst_Format3_Fixed_Header) == 1)

// SingleSubstFormat3 (ISO/IEC 14496-22:2026).
Single_Subst_Format3 :: struct {
	data: font_types.Table_Data(Single_Subst_Format3_Fixed_Header),
}

SINGLE_SUBST_FORMAT3_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Int24)

// The table's data, from whose start its offsets count.
single_subst_format3_offset_data :: #force_inline proc(self: ^Single_Subst_Format3) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 3
single_subst_format3_subst_format :: proc(self: ^Single_Subst_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
single_subst_format3_coverage_offset :: proc(self: ^Single_Subst_Format3) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `single_subst_format3_coverage_offset`.
single_subst_format3_coverage :: proc(self: ^Single_Subst_Format3) -> (value: Coverage_Table, err: Read_Error) {
	data := single_subst_format3_offset_data(self)
	return offset_resolve(single_subst_format3_coverage_offset(self), Coverage_Table, data)
}

// Add to original glyph ID to get substitute glyph ID
single_subst_format3_delta_glyph_id :: proc(self: ^Single_Subst_Format3) -> font_types.Int24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).delta_glyph_id)
}

single_subst_format3_subst_format_byte_range :: proc(self: ^Single_Subst_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

single_subst_format3_coverage_offset_byte_range :: proc(self: ^Single_Subst_Format3) -> Range(int) {
	start := single_subst_format3_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

single_subst_format3_delta_glyph_id_byte_range :: proc(self: ^Single_Subst_Format3) -> Range(int) {
	start := single_subst_format3_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Int24))}
}

SINGLE_SUBST_FORMAT4_FORMAT :: u16(4)

single_subst_format4_min_byte_range :: proc(self: ^Single_Subst_Format4) -> Range(int) {
	return {0, single_subst_format4_substitute_glyph_ids_byte_range(self).end}
}

single_subst_format4_min_table_bytes :: proc(self: ^Single_Subst_Format4) -> []u8 {
	data, _ := font_data_slice(single_subst_format4_offset_data(self), single_subst_format4_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
single_subst_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Subst_Format4 {
	table_data := table_data_read(Single_Subst_Format4_Fixed_Header, data, SINGLE_SUBST_FORMAT4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Single_Subst_Format4_Fixed_Header :: struct {
	subst_format:    font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset32),
	glyph_count:     font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Single_Subst_Format4_Fixed_Header) <= SINGLE_SUBST_FORMAT4_MIN_SIZE)
#assert(align_of(Single_Subst_Format4_Fixed_Header) == 1)

// SingleSubstFormat4 (ISO/IEC 14496-22:2026).
Single_Subst_Format4 :: struct {
	data: font_types.Table_Data(Single_Subst_Format4_Fixed_Header),
}

SINGLE_SUBST_FORMAT4_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
single_subst_format4_offset_data :: #force_inline proc(self: ^Single_Subst_Format4) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 4
single_subst_format4_subst_format :: proc(self: ^Single_Subst_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
single_subst_format4_coverage_offset :: proc(self: ^Single_Subst_Format4) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `single_subst_format4_coverage_offset`.
single_subst_format4_coverage :: proc(self: ^Single_Subst_Format4) -> (value: Coverage_Table, err: Read_Error) {
	data := single_subst_format4_offset_data(self)
	return offset_resolve(single_subst_format4_coverage_offset(self), Coverage_Table, data)
}

// Number of glyph IDs in the substituteGlyphIDs array
single_subst_format4_glyph_count :: proc(self: ^Single_Subst_Format4) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of substitute glyph IDs — ordered by Coverage index
single_subst_format4_substitute_glyph_ids :: proc(
	self: ^Single_Subst_Format4,
) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := single_subst_format4_substitute_glyph_ids_byte_range(self)
	data := single_subst_format4_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

single_subst_format4_subst_format_byte_range :: proc(self: ^Single_Subst_Format4) -> Range(int) {
	return {0, size_of(u16)}
}

single_subst_format4_coverage_offset_byte_range :: proc(self: ^Single_Subst_Format4) -> Range(int) {
	start := single_subst_format4_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

single_subst_format4_glyph_count_byte_range :: proc(self: ^Single_Subst_Format4) -> Range(int) {
	start := single_subst_format4_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

single_subst_format4_substitute_glyph_ids_byte_range :: proc(self: ^Single_Subst_Format4) -> Range(int) {
	glyph_count := single_subst_format4_glyph_count(self)
	start := single_subst_format4_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(glyph_count)),
			size_of(font_types.Big_Endian(font_types.Glyph_Id24)),
		),
	)
	return {start, end}
}

MULTIPLE_SUBST_FORMAT2_FORMAT :: u16(2)

multiple_subst_format2_min_byte_range :: proc(self: ^Multiple_Subst_Format2) -> Range(int) {
	return {0, multiple_subst_format2_sequence_offsets_byte_range(self).end}
}

multiple_subst_format2_min_table_bytes :: proc(self: ^Multiple_Subst_Format2) -> []u8 {
	data, _ := font_data_slice(multiple_subst_format2_offset_data(self), multiple_subst_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
multiple_subst_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Multiple_Subst_Format2 {
	table_data := table_data_read(Multiple_Subst_Format2_Fixed_Header, data, MULTIPLE_SUBST_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Multiple_Subst_Format2_Fixed_Header :: struct {
	subst_format:    font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset32),
	sequence_count:  font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Multiple_Subst_Format2_Fixed_Header) <= MULTIPLE_SUBST_FORMAT2_MIN_SIZE)
#assert(align_of(Multiple_Subst_Format2_Fixed_Header) == 1)

// MultipleSubstFormat2 (ISO/IEC 14496-22:2026).
Multiple_Subst_Format2 :: struct {
	data: font_types.Table_Data(Multiple_Subst_Format2_Fixed_Header),
}

MULTIPLE_SUBST_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
multiple_subst_format2_offset_data :: #force_inline proc(self: ^Multiple_Subst_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
multiple_subst_format2_subst_format :: proc(self: ^Multiple_Subst_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
multiple_subst_format2_coverage_offset :: proc(self: ^Multiple_Subst_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `multiple_subst_format2_coverage_offset`.
multiple_subst_format2_coverage :: proc(self: ^Multiple_Subst_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := multiple_subst_format2_offset_data(self)
	return offset_resolve(multiple_subst_format2_coverage_offset(self), Coverage_Table, data)
}

// Number of Sequence table offsets in the sequenceOffsets array
multiple_subst_format2_sequence_count :: proc(self: ^Multiple_Subst_Format2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).sequence_count)
}

// Array of offsets to Sequence tables. Offsets are from beginning
// of substitution subtable, ordered by Coverage index
multiple_subst_format2_sequence_offsets :: proc(
	self: ^Multiple_Subst_Format2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := multiple_subst_format2_sequence_offsets_byte_range(self)
	data := multiple_subst_format2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `multiple_subst_format2_sequence_offsets`.
multiple_subst_format2_sequences :: proc(
	self: ^Multiple_Subst_Format2,
) -> Array_Of_Offsets(Sequence2, font_types.Offset24, struct {}) {
	data := multiple_subst_format2_offset_data(self)
	offsets := multiple_subst_format2_sequence_offsets(self)
	return array_of_offsets_make(Sequence2, offsets, data)
}

multiple_subst_format2_subst_format_byte_range :: proc(self: ^Multiple_Subst_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

multiple_subst_format2_coverage_offset_byte_range :: proc(self: ^Multiple_Subst_Format2) -> Range(int) {
	start := multiple_subst_format2_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

multiple_subst_format2_sequence_count_byte_range :: proc(self: ^Multiple_Subst_Format2) -> Range(int) {
	start := multiple_subst_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

multiple_subst_format2_sequence_offsets_byte_range :: proc(self: ^Multiple_Subst_Format2) -> Range(int) {
	sequence_count := multiple_subst_format2_sequence_count(self)
	start := multiple_subst_format2_sequence_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(sequence_count)),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

ALTERNATE_SUBST_FORMAT2_FORMAT :: u16(2)

alternate_subst_format2_min_byte_range :: proc(self: ^Alternate_Subst_Format2) -> Range(int) {
	return {0, alternate_subst_format2_alternate_set_offsets_byte_range(self).end}
}

alternate_subst_format2_min_table_bytes :: proc(self: ^Alternate_Subst_Format2) -> []u8 {
	data, _ := font_data_slice(alternate_subst_format2_offset_data(self), alternate_subst_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
alternate_subst_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Alternate_Subst_Format2 {
	table_data := table_data_read(
		Alternate_Subst_Format2_Fixed_Header,
		data,
		ALTERNATE_SUBST_FORMAT2_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Alternate_Subst_Format2_Fixed_Header :: struct {
	subst_format:        font_types.Big_Endian(u16),
	coverage_offset:     font_types.Big_Endian(font_types.Offset32),
	alternate_set_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Alternate_Subst_Format2_Fixed_Header) <= ALTERNATE_SUBST_FORMAT2_MIN_SIZE)
#assert(align_of(Alternate_Subst_Format2_Fixed_Header) == 1)

// AlternateSubstFormat2 (ISO/IEC 14496-22:2026).
Alternate_Subst_Format2 :: struct {
	data: font_types.Table_Data(Alternate_Subst_Format2_Fixed_Header),
}

ALTERNATE_SUBST_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
alternate_subst_format2_offset_data :: #force_inline proc(self: ^Alternate_Subst_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
alternate_subst_format2_subst_format :: proc(self: ^Alternate_Subst_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
alternate_subst_format2_coverage_offset :: proc(self: ^Alternate_Subst_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `alternate_subst_format2_coverage_offset`.
alternate_subst_format2_coverage :: proc(self: ^Alternate_Subst_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := alternate_subst_format2_offset_data(self)
	return offset_resolve(alternate_subst_format2_coverage_offset(self), Coverage_Table, data)
}

// Number of AlternateSet tables
alternate_subst_format2_alternate_set_count :: proc(self: ^Alternate_Subst_Format2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).alternate_set_count)
}

// Array of offsets to AlternateSet tables. Offsets are from
// beginning of substitution subtable, ordered by Coverage index
alternate_subst_format2_alternate_set_offsets :: proc(
	self: ^Alternate_Subst_Format2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := alternate_subst_format2_alternate_set_offsets_byte_range(self)
	data := alternate_subst_format2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `alternate_subst_format2_alternate_set_offsets`.
alternate_subst_format2_alternate_sets :: proc(
	self: ^Alternate_Subst_Format2,
) -> Array_Of_Offsets(Alternate_Set2, font_types.Offset24, struct {}) {
	data := alternate_subst_format2_offset_data(self)
	offsets := alternate_subst_format2_alternate_set_offsets(self)
	return array_of_offsets_make(Alternate_Set2, offsets, data)
}

alternate_subst_format2_subst_format_byte_range :: proc(self: ^Alternate_Subst_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

alternate_subst_format2_coverage_offset_byte_range :: proc(self: ^Alternate_Subst_Format2) -> Range(int) {
	start := alternate_subst_format2_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

alternate_subst_format2_alternate_set_count_byte_range :: proc(self: ^Alternate_Subst_Format2) -> Range(int) {
	start := alternate_subst_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

alternate_subst_format2_alternate_set_offsets_byte_range :: proc(self: ^Alternate_Subst_Format2) -> Range(int) {
	alternate_set_count := alternate_subst_format2_alternate_set_count(self)
	start := alternate_subst_format2_alternate_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(alternate_set_count)),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

LIGATURE_SUBST_FORMAT2_FORMAT :: u16(2)

ligature_subst_format2_min_byte_range :: proc(self: ^Ligature_Subst_Format2) -> Range(int) {
	return {0, ligature_subst_format2_ligature_set_offsets_byte_range(self).end}
}

ligature_subst_format2_min_table_bytes :: proc(self: ^Ligature_Subst_Format2) -> []u8 {
	data, _ := font_data_slice(ligature_subst_format2_offset_data(self), ligature_subst_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_subst_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Subst_Format2 {
	table_data := table_data_read(Ligature_Subst_Format2_Fixed_Header, data, LIGATURE_SUBST_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Subst_Format2_Fixed_Header :: struct {
	subst_format:       font_types.Big_Endian(u16),
	coverage_offset:    font_types.Big_Endian(font_types.Offset32),
	ligature_set_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Ligature_Subst_Format2_Fixed_Header) <= LIGATURE_SUBST_FORMAT2_MIN_SIZE)
#assert(align_of(Ligature_Subst_Format2_Fixed_Header) == 1)

// LigatureSubstFormat2 (ISO/IEC 14496-22:2026).
Ligature_Subst_Format2 :: struct {
	data: font_types.Table_Data(Ligature_Subst_Format2_Fixed_Header),
}

LIGATURE_SUBST_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
ligature_subst_format2_offset_data :: #force_inline proc(self: ^Ligature_Subst_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
ligature_subst_format2_subst_format :: proc(self: ^Ligature_Subst_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable
ligature_subst_format2_coverage_offset :: proc(self: ^Ligature_Subst_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `ligature_subst_format2_coverage_offset`.
ligature_subst_format2_coverage :: proc(self: ^Ligature_Subst_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := ligature_subst_format2_offset_data(self)
	return offset_resolve(ligature_subst_format2_coverage_offset(self), Coverage_Table, data)
}

// Number of LigatureSet tables
ligature_subst_format2_ligature_set_count :: proc(self: ^Ligature_Subst_Format2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_set_count)
}

// Array of offsets to LigatureSet tables. Offsets are from
// beginning of substitution subtable, ordered by Coverage index
ligature_subst_format2_ligature_set_offsets :: proc(
	self: ^Ligature_Subst_Format2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := ligature_subst_format2_ligature_set_offsets_byte_range(self)
	data := ligature_subst_format2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `ligature_subst_format2_ligature_set_offsets`.
ligature_subst_format2_ligature_sets :: proc(
	self: ^Ligature_Subst_Format2,
) -> Array_Of_Offsets(Ligature_Set2, font_types.Offset24, struct {}) {
	data := ligature_subst_format2_offset_data(self)
	offsets := ligature_subst_format2_ligature_set_offsets(self)
	return array_of_offsets_make(Ligature_Set2, offsets, data)
}

ligature_subst_format2_subst_format_byte_range :: proc(self: ^Ligature_Subst_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

ligature_subst_format2_coverage_offset_byte_range :: proc(self: ^Ligature_Subst_Format2) -> Range(int) {
	start := ligature_subst_format2_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

ligature_subst_format2_ligature_set_count_byte_range :: proc(self: ^Ligature_Subst_Format2) -> Range(int) {
	start := ligature_subst_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

ligature_subst_format2_ligature_set_offsets_byte_range :: proc(self: ^Ligature_Subst_Format2) -> Range(int) {
	ligature_set_count := ligature_subst_format2_ligature_set_count(self)
	start := ligature_subst_format2_ligature_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(ligature_set_count)),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

REVERSE_CHAIN_SINGLE_SUBST_FORMAT2_FORMAT :: u16(2)

reverse_chain_single_subst_format2_min_byte_range :: proc(self: ^Reverse_Chain_Single_Subst_Format2) -> Range(int) {
	return {0, reverse_chain_single_subst_format2_substitute_glyph_ids_byte_range(self).end}
}

reverse_chain_single_subst_format2_min_table_bytes :: proc(self: ^Reverse_Chain_Single_Subst_Format2) -> []u8 {
	data, _ := font_data_slice(
		reverse_chain_single_subst_format2_offset_data(self),
		reverse_chain_single_subst_format2_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
reverse_chain_single_subst_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Reverse_Chain_Single_Subst_Format2 {
	table_data := table_data_read(
		Reverse_Chain_Single_Subst_Format2_Fixed_Header,
		data,
		REVERSE_CHAIN_SINGLE_SUBST_FORMAT2_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Reverse_Chain_Single_Subst_Format2_Fixed_Header :: struct {
	subst_format:          font_types.Big_Endian(u16),
	coverage_offset:       font_types.Big_Endian(font_types.Offset32),
	backtrack_glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Reverse_Chain_Single_Subst_Format2_Fixed_Header) <= REVERSE_CHAIN_SINGLE_SUBST_FORMAT2_MIN_SIZE)
#assert(align_of(Reverse_Chain_Single_Subst_Format2_Fixed_Header) == 1)

// ReverseChainSingleSubstFormat2 (ISO/IEC 14496-22:2026).
Reverse_Chain_Single_Subst_Format2 :: struct {
	data: font_types.Table_Data(Reverse_Chain_Single_Subst_Format2_Fixed_Header),
}

REVERSE_CHAIN_SINGLE_SUBST_FORMAT2_MIN_SIZE ::
	size_of(u16) + size_of(font_types.Offset32) + size_of(u16) + size_of(u16) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
reverse_chain_single_subst_format2_offset_data :: #force_inline proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
reverse_chain_single_subst_format2_subst_format :: proc(self: ^Reverse_Chain_Single_Subst_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).subst_format)
}

// Offset to Coverage table, from beginning of substitution
// subtable.
reverse_chain_single_subst_format2_coverage_offset :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `reverse_chain_single_subst_format2_coverage_offset`.
reverse_chain_single_subst_format2_coverage :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := reverse_chain_single_subst_format2_offset_data(self)
	return offset_resolve(reverse_chain_single_subst_format2_coverage_offset(self), Coverage_Table, data)
}

// Number of glyphs in the backtrack sequence.
reverse_chain_single_subst_format2_backtrack_glyph_count :: proc(self: ^Reverse_Chain_Single_Subst_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backtrack_glyph_count)
}

// Array of offsets to coverage tables in backtrack sequence, in
// glyph sequence order.
reverse_chain_single_subst_format2_backtrack_coverage_offsets :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := reverse_chain_single_subst_format2_backtrack_coverage_offsets_byte_range(self)
	data := reverse_chain_single_subst_format2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `reverse_chain_single_subst_format2_backtrack_coverage_offsets`.
reverse_chain_single_subst_format2_backtrack_coverages :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset24, struct {}) {
	data := reverse_chain_single_subst_format2_offset_data(self)
	offsets := reverse_chain_single_subst_format2_backtrack_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Number of glyphs in lookahead sequence.
reverse_chain_single_subst_format2_lookahead_glyph_count :: proc(self: ^Reverse_Chain_Single_Subst_Format2) -> u16 {
	range := reverse_chain_single_subst_format2_lookahead_glyph_count_byte_range(self)
	return font_data_read_at(reverse_chain_single_subst_format2_offset_data(self), u16, range.start) or_else {}
}

// Array of offsets to coverage tables in lookahead sequence, in
// glyph sequence order.
reverse_chain_single_subst_format2_lookahead_coverage_offsets :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := reverse_chain_single_subst_format2_lookahead_coverage_offsets_byte_range(self)
	data := reverse_chain_single_subst_format2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `reverse_chain_single_subst_format2_lookahead_coverage_offsets`.
reverse_chain_single_subst_format2_lookahead_coverages :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset24, struct {}) {
	data := reverse_chain_single_subst_format2_offset_data(self)
	offsets := reverse_chain_single_subst_format2_lookahead_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Number of glyph IDs in the substituteGlyphIDs array.
reverse_chain_single_subst_format2_glyph_count :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> font_types.Uint24 {
	range := reverse_chain_single_subst_format2_glyph_count_byte_range(self)
	data := reverse_chain_single_subst_format2_offset_data(self)
	return font_data_read_at(data, font_types.Uint24, range.start) or_else {}
}

// Array of substitute glyph IDs — ordered by Coverage index.
reverse_chain_single_subst_format2_substitute_glyph_ids :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := reverse_chain_single_subst_format2_substitute_glyph_ids_byte_range(self)
	data := reverse_chain_single_subst_format2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

reverse_chain_single_subst_format2_subst_format_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Range(int) {
	return {0, size_of(u16)}
}

reverse_chain_single_subst_format2_coverage_offset_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Range(int) {
	start := reverse_chain_single_subst_format2_subst_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

reverse_chain_single_subst_format2_backtrack_glyph_count_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Range(int) {
	start := reverse_chain_single_subst_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

reverse_chain_single_subst_format2_backtrack_coverage_offsets_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Range(int) {
	backtrack_glyph_count := reverse_chain_single_subst_format2_backtrack_glyph_count(self)
	start := reverse_chain_single_subst_format2_backtrack_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(backtrack_glyph_count),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

reverse_chain_single_subst_format2_lookahead_glyph_count_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Range(int) {
	start := reverse_chain_single_subst_format2_backtrack_coverage_offsets_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

reverse_chain_single_subst_format2_lookahead_coverage_offsets_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Range(int) {
	lookahead_glyph_count := reverse_chain_single_subst_format2_lookahead_glyph_count(self)
	start := reverse_chain_single_subst_format2_lookahead_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(lookahead_glyph_count),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

reverse_chain_single_subst_format2_glyph_count_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Range(int) {
	start := reverse_chain_single_subst_format2_lookahead_coverage_offsets_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

reverse_chain_single_subst_format2_substitute_glyph_ids_byte_range :: proc(
	self: ^Reverse_Chain_Single_Subst_Format2,
) -> Range(int) {
	glyph_count := reverse_chain_single_subst_format2_glyph_count(self)
	start := reverse_chain_single_subst_format2_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(glyph_count)),
			size_of(font_types.Big_Endian(font_types.Glyph_Id24)),
		),
	)
	return {start, end}
}

sequence2_min_byte_range :: proc(self: ^Sequence2) -> Range(int) {
	return {0, sequence2_substitute_glyph_ids_byte_range(self).end}
}

sequence2_min_table_bytes :: proc(self: ^Sequence2) -> []u8 {
	data, _ := font_data_slice(sequence2_offset_data(self), sequence2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
sequence2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence2 {
	table_data := table_data_read(Sequence2_Fixed_Header, data, SEQUENCE2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence2_Fixed_Header :: struct {
	glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence2_Fixed_Header) <= SEQUENCE2_MIN_SIZE)
#assert(align_of(Sequence2_Fixed_Header) == 1)

// Sequence2 (ISO/IEC 14496-22:2026).
Sequence2 :: struct {
	data: font_types.Table_Data(Sequence2_Fixed_Header),
}

SEQUENCE2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
sequence2_offset_data :: #force_inline proc(self: ^Sequence2) -> Font_Data {
	return {self.data.data}
}

// Number of glyph IDs in the substituteGlyphIDs array. This must
// always be greater than 0.
sequence2_glyph_count :: proc(self: ^Sequence2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// String of glyph IDs to substitute
sequence2_substitute_glyph_ids :: proc(self: ^Sequence2) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := sequence2_substitute_glyph_ids_byte_range(self)
	data := sequence2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

sequence2_glyph_count_byte_range :: proc(self: ^Sequence2) -> Range(int) {
	return {0, size_of(u16)}
}

sequence2_substitute_glyph_ids_byte_range :: proc(self: ^Sequence2) -> Range(int) {
	glyph_count := sequence2_glyph_count(self)
	start := sequence2_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Glyph_Id24))),
	)
	return {start, end}
}

#assert(SEQUENCE2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
sequence2_default :: proc() -> Sequence2 {
	table_data, _ := font_types.table_data_make(Sequence2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

alternate_set2_min_byte_range :: proc(self: ^Alternate_Set2) -> Range(int) {
	return {0, alternate_set2_alternate_glyph_ids_byte_range(self).end}
}

alternate_set2_min_table_bytes :: proc(self: ^Alternate_Set2) -> []u8 {
	data, _ := font_data_slice(alternate_set2_offset_data(self), alternate_set2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
alternate_set2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Alternate_Set2 {
	table_data := table_data_read(Alternate_Set2_Fixed_Header, data, ALTERNATE_SET2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Alternate_Set2_Fixed_Header :: struct {
	glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Alternate_Set2_Fixed_Header) <= ALTERNATE_SET2_MIN_SIZE)
#assert(align_of(Alternate_Set2_Fixed_Header) == 1)

// AlternateSet2 (ISO/IEC 14496-22:2026).
Alternate_Set2 :: struct {
	data: font_types.Table_Data(Alternate_Set2_Fixed_Header),
}

ALTERNATE_SET2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
alternate_set2_offset_data :: #force_inline proc(self: ^Alternate_Set2) -> Font_Data {
	return {self.data.data}
}

// Number of glyph IDs in the alternateGlyphIDs array
alternate_set2_glyph_count :: proc(self: ^Alternate_Set2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of alternate glyph IDs, in arbitrary order
alternate_set2_alternate_glyph_ids :: proc(self: ^Alternate_Set2) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := alternate_set2_alternate_glyph_ids_byte_range(self)
	data := alternate_set2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

alternate_set2_glyph_count_byte_range :: proc(self: ^Alternate_Set2) -> Range(int) {
	return {0, size_of(u16)}
}

alternate_set2_alternate_glyph_ids_byte_range :: proc(self: ^Alternate_Set2) -> Range(int) {
	glyph_count := alternate_set2_glyph_count(self)
	start := alternate_set2_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Glyph_Id24))),
	)
	return {start, end}
}

#assert(ALTERNATE_SET2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
alternate_set2_default :: proc() -> Alternate_Set2 {
	table_data, _ := font_types.table_data_make(Alternate_Set2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

ligature_set2_min_byte_range :: proc(self: ^Ligature_Set2) -> Range(int) {
	return {0, ligature_set2_ligature_offsets_byte_range(self).end}
}

ligature_set2_min_table_bytes :: proc(self: ^Ligature_Set2) -> []u8 {
	data, _ := font_data_slice(ligature_set2_offset_data(self), ligature_set2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_set2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Set2 {
	table_data := table_data_read(Ligature_Set2_Fixed_Header, data, LIGATURE_SET2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Set2_Fixed_Header :: struct {
	ligature_count: font_types.Big_Endian(u16),
}

#assert(size_of(Ligature_Set2_Fixed_Header) <= LIGATURE_SET2_MIN_SIZE)
#assert(align_of(Ligature_Set2_Fixed_Header) == 1)

// LigatureSet2 (ISO/IEC 14496-22:2026).
Ligature_Set2 :: struct {
	data: font_types.Table_Data(Ligature_Set2_Fixed_Header),
}

LIGATURE_SET2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
ligature_set2_offset_data :: #force_inline proc(self: ^Ligature_Set2) -> Font_Data {
	return {self.data.data}
}

// Number of Ligature tables
ligature_set2_ligature_count :: proc(self: ^Ligature_Set2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_count)
}

// Array of offsets to Ligature tables. Offsets are from beginning
// of LigatureSet2 table, ordered by preference.
ligature_set2_ligature_offsets :: proc(self: ^Ligature_Set2) -> []font_types.Big_Endian(font_types.Offset24) {
	range := ligature_set2_ligature_offsets_byte_range(self)
	data := ligature_set2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `ligature_set2_ligature_offsets`.
ligature_set2_ligatures :: proc(self: ^Ligature_Set2) -> Array_Of_Offsets(Ligature2, font_types.Offset24, struct {}) {
	data := ligature_set2_offset_data(self)
	offsets := ligature_set2_ligature_offsets(self)
	return array_of_offsets_make(Ligature2, offsets, data)
}

ligature_set2_ligature_count_byte_range :: proc(self: ^Ligature_Set2) -> Range(int) {
	return {0, size_of(u16)}
}

ligature_set2_ligature_offsets_byte_range :: proc(self: ^Ligature_Set2) -> Range(int) {
	ligature_count := ligature_set2_ligature_count(self)
	start := ligature_set2_ligature_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(ligature_count), size_of(font_types.Big_Endian(font_types.Offset24))),
	)
	return {start, end}
}

#assert(LIGATURE_SET2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
ligature_set2_default :: proc() -> Ligature_Set2 {
	table_data, _ := font_types.table_data_make(Ligature_Set2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

ligature2_min_byte_range :: proc(self: ^Ligature2) -> Range(int) {
	return {0, ligature2_component_glyph_ids_byte_range(self).end}
}

ligature2_min_table_bytes :: proc(self: ^Ligature2) -> []u8 {
	data, _ := font_data_slice(ligature2_offset_data(self), ligature2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature2 {
	table_data := table_data_read(Ligature2_Fixed_Header, data, LIGATURE2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ligature2_Fixed_Header :: struct {
	ligature_glyph:  font_types.Big_Endian(font_types.Glyph_Id24),
	component_count: font_types.Big_Endian(u16),
}

#assert(size_of(Ligature2_Fixed_Header) <= LIGATURE2_MIN_SIZE)
#assert(align_of(Ligature2_Fixed_Header) == 1)

// Ligature2 (ISO/IEC 14496-22:2026).
Ligature2 :: struct {
	data: font_types.Table_Data(Ligature2_Fixed_Header),
}

LIGATURE2_MIN_SIZE :: size_of(font_types.Glyph_Id24) + size_of(u16)

// The table's data, from whose start its offsets count.
ligature2_offset_data :: #force_inline proc(self: ^Ligature2) -> Font_Data {
	return {self.data.data}
}

// glyph ID of ligature to substitute
ligature2_ligature_glyph :: proc(self: ^Ligature2) -> font_types.Glyph_Id24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_glyph)
}

// Number of components in the ligature
ligature2_component_count :: proc(self: ^Ligature2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).component_count)
}

// Array of component glyph IDs — start with the second
// component, ordered in writing direction
ligature2_component_glyph_ids :: proc(self: ^Ligature2) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := ligature2_component_glyph_ids_byte_range(self)
	data := ligature2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

ligature2_ligature_glyph_byte_range :: proc(self: ^Ligature2) -> Range(int) {
	return {0, size_of(font_types.Glyph_Id24)}
}

ligature2_component_count_byte_range :: proc(self: ^Ligature2) -> Range(int) {
	start := ligature2_ligature_glyph_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

ligature2_component_glyph_ids_byte_range :: proc(self: ^Ligature2) -> Range(int) {
	component_count := ligature2_component_count(self)
	start := ligature2_component_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			transforms_subtract(component_count, 1),
			size_of(font_types.Big_Endian(font_types.Glyph_Id24)),
		),
	)
	return {start, end}
}

#assert(LIGATURE2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
ligature2_default :: proc() -> Ligature2 {
	table_data, _ := font_types.table_data_make(Ligature2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// MultipleSubst (ISO/IEC 14496-22:2026).
Multiple_Subst :: union #no_nil {
	Multiple_Subst_Format1,
	Multiple_Subst_Format2,
}

multiple_subst_default :: proc() -> Multiple_Subst {
	return multiple_subst_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
multiple_subst_offset_data :: proc(self: ^Multiple_Subst) -> Font_Data {
	switch &item in self {
	case Multiple_Subst_Format1:
		return multiple_subst_format1_offset_data(&item)
	case Multiple_Subst_Format2:
		return multiple_subst_format2_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
multiple_subst_subst_format :: proc(self: ^Multiple_Subst) -> u16 {
	switch &item in self {
	case Multiple_Subst_Format1:
		return multiple_subst_format1_subst_format(&item)
	case Multiple_Subst_Format2:
		return multiple_subst_format2_subst_format(&item)
	}
	return 0
}

// impl(FontRead)
multiple_subst_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Multiple_Subst {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case MULTIPLE_SUBST_FORMAT1_FORMAT:
		return font_read_read(Multiple_Subst_Format1, data) or_return, nil
	case MULTIPLE_SUBST_FORMAT2_FORMAT:
		return font_read_read(Multiple_Subst_Format2, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

multiple_subst_min_byte_range :: proc(self: ^Multiple_Subst) -> Range(int) {
	switch &item in self {
	case Multiple_Subst_Format1:
		return multiple_subst_format1_min_byte_range(&item)
	case Multiple_Subst_Format2:
		return multiple_subst_format2_min_byte_range(&item)
	}
	return {}
}

multiple_subst_min_table_bytes :: proc(self: ^Multiple_Subst) -> []u8 {
	switch &item in self {
	case Multiple_Subst_Format1:
		return multiple_subst_format1_min_table_bytes(&item)
	case Multiple_Subst_Format2:
		return multiple_subst_format2_min_table_bytes(&item)
	}
	return nil
}

// AlternateSubst (ISO/IEC 14496-22:2026).
Alternate_Subst :: union #no_nil {
	Alternate_Subst_Format1,
	Alternate_Subst_Format2,
}

alternate_subst_default :: proc() -> Alternate_Subst {
	return alternate_subst_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
alternate_subst_offset_data :: proc(self: ^Alternate_Subst) -> Font_Data {
	switch &item in self {
	case Alternate_Subst_Format1:
		return alternate_subst_format1_offset_data(&item)
	case Alternate_Subst_Format2:
		return alternate_subst_format2_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
alternate_subst_subst_format :: proc(self: ^Alternate_Subst) -> u16 {
	switch &item in self {
	case Alternate_Subst_Format1:
		return alternate_subst_format1_subst_format(&item)
	case Alternate_Subst_Format2:
		return alternate_subst_format2_subst_format(&item)
	}
	return 0
}

// impl(FontRead)
alternate_subst_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Alternate_Subst {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case ALTERNATE_SUBST_FORMAT1_FORMAT:
		return font_read_read(Alternate_Subst_Format1, data) or_return, nil
	case ALTERNATE_SUBST_FORMAT2_FORMAT:
		return font_read_read(Alternate_Subst_Format2, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

alternate_subst_min_byte_range :: proc(self: ^Alternate_Subst) -> Range(int) {
	switch &item in self {
	case Alternate_Subst_Format1:
		return alternate_subst_format1_min_byte_range(&item)
	case Alternate_Subst_Format2:
		return alternate_subst_format2_min_byte_range(&item)
	}
	return {}
}

alternate_subst_min_table_bytes :: proc(self: ^Alternate_Subst) -> []u8 {
	switch &item in self {
	case Alternate_Subst_Format1:
		return alternate_subst_format1_min_table_bytes(&item)
	case Alternate_Subst_Format2:
		return alternate_subst_format2_min_table_bytes(&item)
	}
	return nil
}

// LigatureSubst (ISO/IEC 14496-22:2026).
Ligature_Subst :: union #no_nil {
	Ligature_Subst_Format1,
	Ligature_Subst_Format2,
}

ligature_subst_default :: proc() -> Ligature_Subst {
	return ligature_subst_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
ligature_subst_offset_data :: proc(self: ^Ligature_Subst) -> Font_Data {
	switch &item in self {
	case Ligature_Subst_Format1:
		return ligature_subst_format1_offset_data(&item)
	case Ligature_Subst_Format2:
		return ligature_subst_format2_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
ligature_subst_subst_format :: proc(self: ^Ligature_Subst) -> u16 {
	switch &item in self {
	case Ligature_Subst_Format1:
		return ligature_subst_format1_subst_format(&item)
	case Ligature_Subst_Format2:
		return ligature_subst_format2_subst_format(&item)
	}
	return 0
}

// impl(FontRead)
ligature_subst_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Subst {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case LIGATURE_SUBST_FORMAT1_FORMAT:
		return font_read_read(Ligature_Subst_Format1, data) or_return, nil
	case LIGATURE_SUBST_FORMAT2_FORMAT:
		return font_read_read(Ligature_Subst_Format2, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

ligature_subst_min_byte_range :: proc(self: ^Ligature_Subst) -> Range(int) {
	switch &item in self {
	case Ligature_Subst_Format1:
		return ligature_subst_format1_min_byte_range(&item)
	case Ligature_Subst_Format2:
		return ligature_subst_format2_min_byte_range(&item)
	}
	return {}
}

ligature_subst_min_table_bytes :: proc(self: ^Ligature_Subst) -> []u8 {
	switch &item in self {
	case Ligature_Subst_Format1:
		return ligature_subst_format1_min_table_bytes(&item)
	case Ligature_Subst_Format2:
		return ligature_subst_format2_min_table_bytes(&item)
	}
	return nil
}

// ReverseChainSingleSubst (ISO/IEC 14496-22:2026).
Reverse_Chain_Single_Subst :: union #no_nil {
	Reverse_Chain_Single_Subst_Format1,
	Reverse_Chain_Single_Subst_Format2,
}

reverse_chain_single_subst_default :: proc() -> Reverse_Chain_Single_Subst {
	return reverse_chain_single_subst_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
reverse_chain_single_subst_offset_data :: proc(self: ^Reverse_Chain_Single_Subst) -> Font_Data {
	switch &item in self {
	case Reverse_Chain_Single_Subst_Format1:
		return reverse_chain_single_subst_format1_offset_data(&item)
	case Reverse_Chain_Single_Subst_Format2:
		return reverse_chain_single_subst_format2_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
reverse_chain_single_subst_subst_format :: proc(self: ^Reverse_Chain_Single_Subst) -> u16 {
	switch &item in self {
	case Reverse_Chain_Single_Subst_Format1:
		return reverse_chain_single_subst_format1_subst_format(&item)
	case Reverse_Chain_Single_Subst_Format2:
		return reverse_chain_single_subst_format2_subst_format(&item)
	}
	return 0
}

// Number of glyphs in the backtrack sequence.
reverse_chain_single_subst_backtrack_glyph_count :: proc(self: ^Reverse_Chain_Single_Subst) -> u16 {
	switch &item in self {
	case Reverse_Chain_Single_Subst_Format1:
		return reverse_chain_single_subst_format1_backtrack_glyph_count(&item)
	case Reverse_Chain_Single_Subst_Format2:
		return reverse_chain_single_subst_format2_backtrack_glyph_count(&item)
	}
	return 0
}

// Number of glyphs in lookahead sequence.
reverse_chain_single_subst_lookahead_glyph_count :: proc(self: ^Reverse_Chain_Single_Subst) -> u16 {
	switch &item in self {
	case Reverse_Chain_Single_Subst_Format1:
		return reverse_chain_single_subst_format1_lookahead_glyph_count(&item)
	case Reverse_Chain_Single_Subst_Format2:
		return reverse_chain_single_subst_format2_lookahead_glyph_count(&item)
	}
	return 0
}

// impl(FontRead)
reverse_chain_single_subst_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Reverse_Chain_Single_Subst {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case REVERSE_CHAIN_SINGLE_SUBST_FORMAT1_FORMAT:
		return font_read_read(Reverse_Chain_Single_Subst_Format1, data) or_return, nil
	case REVERSE_CHAIN_SINGLE_SUBST_FORMAT2_FORMAT:
		return font_read_read(Reverse_Chain_Single_Subst_Format2, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

reverse_chain_single_subst_min_byte_range :: proc(self: ^Reverse_Chain_Single_Subst) -> Range(int) {
	switch &item in self {
	case Reverse_Chain_Single_Subst_Format1:
		return reverse_chain_single_subst_format1_min_byte_range(&item)
	case Reverse_Chain_Single_Subst_Format2:
		return reverse_chain_single_subst_format2_min_byte_range(&item)
	}
	return {}
}

reverse_chain_single_subst_min_table_bytes :: proc(self: ^Reverse_Chain_Single_Subst) -> []u8 {
	switch &item in self {
	case Reverse_Chain_Single_Subst_Format1:
		return reverse_chain_single_subst_format1_min_table_bytes(&item)
	case Reverse_Chain_Single_Subst_Format2:
		return reverse_chain_single_subst_format2_min_table_bytes(&item)
	}
	return nil
}
