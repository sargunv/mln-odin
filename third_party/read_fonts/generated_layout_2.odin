package mln_third_party_read_fonts

import "base:intrinsics"
import "core:slice"
import font_types "mln:third_party/font_types"

// [Sequence Lookup Record](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#sequence-lookup-record)
//
// Order with `sequence_lookup_record_cmp`.
Sequence_Lookup_Record :: struct {
	// Index (zero-based) into the input glyph sequence
	sequence_index:    font_types.Big_Endian(u16),
	// Index (zero-based) into the LookupList
	lookup_list_index: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Lookup_Record) == size_of(u16) + size_of(u16))
#assert(align_of(Sequence_Lookup_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Sequence_Lookup_Record))

// Index (zero-based) into the input glyph sequence
sequence_lookup_record_sequence_index :: proc(self: Sequence_Lookup_Record) -> u16 {
	return font_types.big_endian_get(self.sequence_index)
}

// Index (zero-based) into the LookupList
sequence_lookup_record_lookup_list_index :: proc(self: Sequence_Lookup_Record) -> u16 {
	return font_types.big_endian_get(self.lookup_list_index)
}

// Compares the fields in declaration order.
sequence_lookup_record_cmp :: proc(a, b: Sequence_Lookup_Record) -> slice.Ordering {
	if o := font_types.big_endian_cmp(a.sequence_index, b.sequence_index); o != .Equal {
		return o
	}
	return font_types.big_endian_cmp(a.lookup_list_index, b.lookup_list_index)
}

sequence_context_format1_min_byte_range :: proc(self: ^Sequence_Context_Format1) -> Range(int) {
	return {0, sequence_context_format1_seq_rule_set_offsets_byte_range(self).end}
}

sequence_context_format1_min_table_bytes :: proc(self: ^Sequence_Context_Format1) -> []u8 {
	data, _ := font_data_slice(
		sequence_context_format1_offset_data(self),
		sequence_context_format1_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
sequence_context_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Context_Format1 {
	table_data := table_data_read(
		Sequence_Context_Format1_Fixed_Header,
		data,
		SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Context_Format1_Fixed_Header :: struct {
	format:             font_types.Big_Endian(u16),
	coverage_offset:    font_types.Big_Endian(font_types.Offset16),
	seq_rule_set_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Context_Format1_Fixed_Header) <= SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE)
#assert(align_of(Sequence_Context_Format1_Fixed_Header) == 1)

// [Sequence Context Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#sequence-context-format-1-simple-glyph-contexts)
Sequence_Context_Format1 :: struct {
	data: font_types.Table_Data(Sequence_Context_Format1_Fixed_Header),
}

SEQUENCE_CONTEXT_FORMAT1_FORMAT :: u16(1)

SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
sequence_context_format1_offset_data :: #force_inline proc(self: ^Sequence_Context_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
sequence_context_format1_format :: proc(self: ^Sequence_Context_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset to Coverage table, from beginning of
// SequenceContextFormat1 table
sequence_context_format1_coverage_offset :: proc(self: ^Sequence_Context_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `sequence_context_format1_coverage_offset`.
sequence_context_format1_coverage :: proc(
	self: ^Sequence_Context_Format1,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := sequence_context_format1_offset_data(self)
	return offset_resolve(sequence_context_format1_coverage_offset(self), Coverage_Table, data)
}

// Number of SequenceRuleSet tables
sequence_context_format1_seq_rule_set_count :: proc(self: ^Sequence_Context_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_rule_set_count)
}

// Array of offsets to SequenceRuleSet tables, from beginning of
// SequenceContextFormat1 table (offsets may be NULL)
sequence_context_format1_seq_rule_set_offsets :: proc(
	self: ^Sequence_Context_Format1,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)) {
	range := sequence_context_format1_seq_rule_set_offsets_byte_range(self)
	data := sequence_context_format1_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset16)), range)
	return offsets
}

// A dynamically resolving wrapper for `sequence_context_format1_seq_rule_set_offsets`.
sequence_context_format1_seq_rule_sets :: proc(
	self: ^Sequence_Context_Format1,
) -> Array_Of_Nullable_Offsets(Sequence_Rule_Set, font_types.Offset16, struct {}) {
	data := sequence_context_format1_offset_data(self)
	offsets := sequence_context_format1_seq_rule_set_offsets(self)
	return array_of_nullable_offsets_make(Sequence_Rule_Set, offsets, data)
}

sequence_context_format1_format_byte_range :: proc(self: ^Sequence_Context_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_context_format1_coverage_offset_byte_range :: proc(self: ^Sequence_Context_Format1) -> Range(int) {
	start := sequence_context_format1_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

sequence_context_format1_seq_rule_set_count_byte_range :: proc(self: ^Sequence_Context_Format1) -> Range(int) {
	start := sequence_context_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sequence_context_format1_seq_rule_set_offsets_byte_range :: proc(self: ^Sequence_Context_Format1) -> Range(int) {
	seq_rule_set_count := sequence_context_format1_seq_rule_set_count(self)
	start := sequence_context_format1_seq_rule_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(seq_rule_set_count),
			size_of(font_types.Big_Endian(font_types.Nullable(font_types.Offset16))),
		),
	)
	return {start, end}
}

#assert(SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
sequence_context_format1_default :: proc() -> Sequence_Context_Format1 {
	table_data, _ := font_types.table_data_make(
		Sequence_Context_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

sequence_rule_set_min_byte_range :: proc(self: ^Sequence_Rule_Set) -> Range(int) {
	return {0, sequence_rule_set_seq_rule_offsets_byte_range(self).end}
}

sequence_rule_set_min_table_bytes :: proc(self: ^Sequence_Rule_Set) -> []u8 {
	data, _ := font_data_slice(sequence_rule_set_offset_data(self), sequence_rule_set_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
sequence_rule_set_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Rule_Set {
	table_data := table_data_read(Sequence_Rule_Set_Fixed_Header, data, SEQUENCE_RULE_SET_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Rule_Set_Fixed_Header :: struct {
	seq_rule_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Rule_Set_Fixed_Header) <= SEQUENCE_RULE_SET_MIN_SIZE)
#assert(align_of(Sequence_Rule_Set_Fixed_Header) == 1)

// Part of [SequenceContextFormat1]
Sequence_Rule_Set :: struct {
	data: font_types.Table_Data(Sequence_Rule_Set_Fixed_Header),
}

SEQUENCE_RULE_SET_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
sequence_rule_set_offset_data :: #force_inline proc(self: ^Sequence_Rule_Set) -> Font_Data {
	return {self.data.data}
}

// Number of SequenceRule tables
sequence_rule_set_seq_rule_count :: proc(self: ^Sequence_Rule_Set) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_rule_count)
}

// Array of offsets to SequenceRule tables, from beginning of the
// SequenceRuleSet table
sequence_rule_set_seq_rule_offsets :: proc(self: ^Sequence_Rule_Set) -> []font_types.Big_Endian(font_types.Offset16) {
	range := sequence_rule_set_seq_rule_offsets_byte_range(self)
	data := sequence_rule_set_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `sequence_rule_set_seq_rule_offsets`.
sequence_rule_set_seq_rules :: proc(
	self: ^Sequence_Rule_Set,
) -> Array_Of_Offsets(Sequence_Rule, font_types.Offset16, struct {}) {
	data := sequence_rule_set_offset_data(self)
	offsets := sequence_rule_set_seq_rule_offsets(self)
	return array_of_offsets_make(Sequence_Rule, offsets, data)
}

sequence_rule_set_seq_rule_count_byte_range :: proc(self: ^Sequence_Rule_Set) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_rule_set_seq_rule_offsets_byte_range :: proc(self: ^Sequence_Rule_Set) -> Range(int) {
	seq_rule_count := sequence_rule_set_seq_rule_count(self)
	start := sequence_rule_set_seq_rule_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_rule_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(SEQUENCE_RULE_SET_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
sequence_rule_set_default :: proc() -> Sequence_Rule_Set {
	table_data, _ := font_types.table_data_make(Sequence_Rule_Set_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

sequence_rule_min_byte_range :: proc(self: ^Sequence_Rule) -> Range(int) {
	return {0, sequence_rule_seq_lookup_records_byte_range(self).end}
}

sequence_rule_min_table_bytes :: proc(self: ^Sequence_Rule) -> []u8 {
	data, _ := font_data_slice(sequence_rule_offset_data(self), sequence_rule_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
sequence_rule_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Rule {
	table_data := table_data_read(Sequence_Rule_Fixed_Header, data, SEQUENCE_RULE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Rule_Fixed_Header :: struct {
	glyph_count:      font_types.Big_Endian(u16),
	seq_lookup_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Rule_Fixed_Header) <= SEQUENCE_RULE_MIN_SIZE)
#assert(align_of(Sequence_Rule_Fixed_Header) == 1)

// Part of [SequenceContextFormat1]
Sequence_Rule :: struct {
	data: font_types.Table_Data(Sequence_Rule_Fixed_Header),
}

SEQUENCE_RULE_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
sequence_rule_offset_data :: #force_inline proc(self: ^Sequence_Rule) -> Font_Data {
	return {self.data.data}
}

// Number of glyphs in the input glyph sequence
sequence_rule_glyph_count :: proc(self: ^Sequence_Rule) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Number of SequenceLookupRecords
sequence_rule_seq_lookup_count :: proc(self: ^Sequence_Rule) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_lookup_count)
}

// Array of input glyph IDs—starting with the second glyph
sequence_rule_input_sequence :: proc(self: ^Sequence_Rule) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := sequence_rule_input_sequence_byte_range(self)
	data := sequence_rule_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

// Array of Sequence lookup records
sequence_rule_seq_lookup_records :: proc(self: ^Sequence_Rule) -> []Sequence_Lookup_Record {
	range := sequence_rule_seq_lookup_records_byte_range(self)
	return font_data_read_array(sequence_rule_offset_data(self), Sequence_Lookup_Record, range) or_else nil
}

sequence_rule_glyph_count_byte_range :: proc(self: ^Sequence_Rule) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_rule_seq_lookup_count_byte_range :: proc(self: ^Sequence_Rule) -> Range(int) {
	start := sequence_rule_glyph_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sequence_rule_input_sequence_byte_range :: proc(self: ^Sequence_Rule) -> Range(int) {
	glyph_count := sequence_rule_glyph_count(self)
	start := sequence_rule_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			transforms_subtract(glyph_count, 1),
			size_of(font_types.Big_Endian(font_types.Glyph_Id16)),
		),
	)
	return {start, end}
}

sequence_rule_seq_lookup_records_byte_range :: proc(self: ^Sequence_Rule) -> Range(int) {
	seq_lookup_count := sequence_rule_seq_lookup_count(self)
	start := sequence_rule_input_sequence_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

#assert(SEQUENCE_RULE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
sequence_rule_default :: proc() -> Sequence_Rule {
	table_data, _ := font_types.table_data_make(Sequence_Rule_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

sequence_context_format2_min_byte_range :: proc(self: ^Sequence_Context_Format2) -> Range(int) {
	return {0, sequence_context_format2_class_seq_rule_set_offsets_byte_range(self).end}
}

sequence_context_format2_min_table_bytes :: proc(self: ^Sequence_Context_Format2) -> []u8 {
	data, _ := font_data_slice(
		sequence_context_format2_offset_data(self),
		sequence_context_format2_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
sequence_context_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Context_Format2 {
	table_data := table_data_read(
		Sequence_Context_Format2_Fixed_Header,
		data,
		SEQUENCE_CONTEXT_FORMAT2_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Context_Format2_Fixed_Header :: struct {
	format:                   font_types.Big_Endian(u16),
	coverage_offset:          font_types.Big_Endian(font_types.Offset16),
	class_def_offset:         font_types.Big_Endian(font_types.Offset16),
	class_seq_rule_set_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Context_Format2_Fixed_Header) <= SEQUENCE_CONTEXT_FORMAT2_MIN_SIZE)
#assert(align_of(Sequence_Context_Format2_Fixed_Header) == 1)

// [Sequence Context Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#sequence-context-format-2-class-based-glyph-contexts)
Sequence_Context_Format2 :: struct {
	data: font_types.Table_Data(Sequence_Context_Format2_Fixed_Header),
}

SEQUENCE_CONTEXT_FORMAT2_FORMAT :: u16(2)

SEQUENCE_CONTEXT_FORMAT2_MIN_SIZE ::
	size_of(u16) + size_of(font_types.Offset16) + size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
sequence_context_format2_offset_data :: #force_inline proc(self: ^Sequence_Context_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
sequence_context_format2_format :: proc(self: ^Sequence_Context_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset to Coverage table, from beginning of
// SequenceContextFormat2 table
sequence_context_format2_coverage_offset :: proc(self: ^Sequence_Context_Format2) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `sequence_context_format2_coverage_offset`.
sequence_context_format2_coverage :: proc(
	self: ^Sequence_Context_Format2,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := sequence_context_format2_offset_data(self)
	return offset_resolve(sequence_context_format2_coverage_offset(self), Coverage_Table, data)
}

// Offset to ClassDef table, from beginning of
// SequenceContextFormat2 table
sequence_context_format2_class_def_offset :: proc(self: ^Sequence_Context_Format2) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_def_offset)
}

// Attempt to resolve `sequence_context_format2_class_def_offset`.
sequence_context_format2_class_def :: proc(self: ^Sequence_Context_Format2) -> (value: Class_Def, err: Read_Error) {
	data := sequence_context_format2_offset_data(self)
	return offset_resolve(sequence_context_format2_class_def_offset(self), Class_Def, data)
}

// Number of ClassSequenceRuleSet tables
sequence_context_format2_class_seq_rule_set_count :: proc(self: ^Sequence_Context_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_seq_rule_set_count)
}

// Array of offsets to ClassSequenceRuleSet tables, from beginning
// of SequenceContextFormat2 table (may be NULL)
sequence_context_format2_class_seq_rule_set_offsets :: proc(
	self: ^Sequence_Context_Format2,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)) {
	range := sequence_context_format2_class_seq_rule_set_offsets_byte_range(self)
	data := sequence_context_format2_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset16)), range)
	return offsets
}

// A dynamically resolving wrapper for `sequence_context_format2_class_seq_rule_set_offsets`.
sequence_context_format2_class_seq_rule_sets :: proc(
	self: ^Sequence_Context_Format2,
) -> Array_Of_Nullable_Offsets(Class_Sequence_Rule_Set, font_types.Offset16, struct {}) {
	data := sequence_context_format2_offset_data(self)
	offsets := sequence_context_format2_class_seq_rule_set_offsets(self)
	return array_of_nullable_offsets_make(Class_Sequence_Rule_Set, offsets, data)
}

sequence_context_format2_format_byte_range :: proc(self: ^Sequence_Context_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_context_format2_coverage_offset_byte_range :: proc(self: ^Sequence_Context_Format2) -> Range(int) {
	start := sequence_context_format2_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

sequence_context_format2_class_def_offset_byte_range :: proc(self: ^Sequence_Context_Format2) -> Range(int) {
	start := sequence_context_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

sequence_context_format2_class_seq_rule_set_count_byte_range :: proc(self: ^Sequence_Context_Format2) -> Range(int) {
	start := sequence_context_format2_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sequence_context_format2_class_seq_rule_set_offsets_byte_range :: proc(self: ^Sequence_Context_Format2) -> Range(int) {
	class_seq_rule_set_count := sequence_context_format2_class_seq_rule_set_count(self)
	start := sequence_context_format2_class_seq_rule_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(class_seq_rule_set_count),
			size_of(font_types.Big_Endian(font_types.Nullable(font_types.Offset16))),
		),
	)
	return {start, end}
}

class_sequence_rule_set_min_byte_range :: proc(self: ^Class_Sequence_Rule_Set) -> Range(int) {
	return {0, class_sequence_rule_set_class_seq_rule_offsets_byte_range(self).end}
}

class_sequence_rule_set_min_table_bytes :: proc(self: ^Class_Sequence_Rule_Set) -> []u8 {
	data, _ := font_data_slice(class_sequence_rule_set_offset_data(self), class_sequence_rule_set_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
class_sequence_rule_set_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Sequence_Rule_Set {
	table_data := table_data_read(
		Class_Sequence_Rule_Set_Fixed_Header,
		data,
		CLASS_SEQUENCE_RULE_SET_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Class_Sequence_Rule_Set_Fixed_Header :: struct {
	class_seq_rule_count: font_types.Big_Endian(u16),
}

#assert(size_of(Class_Sequence_Rule_Set_Fixed_Header) <= CLASS_SEQUENCE_RULE_SET_MIN_SIZE)
#assert(align_of(Class_Sequence_Rule_Set_Fixed_Header) == 1)

// Part of [SequenceContextFormat2]
Class_Sequence_Rule_Set :: struct {
	data: font_types.Table_Data(Class_Sequence_Rule_Set_Fixed_Header),
}

CLASS_SEQUENCE_RULE_SET_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
class_sequence_rule_set_offset_data :: #force_inline proc(self: ^Class_Sequence_Rule_Set) -> Font_Data {
	return {self.data.data}
}

// Number of ClassSequenceRule tables
class_sequence_rule_set_class_seq_rule_count :: proc(self: ^Class_Sequence_Rule_Set) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_seq_rule_count)
}

// Array of offsets to ClassSequenceRule tables, from beginning of
// ClassSequenceRuleSet table
class_sequence_rule_set_class_seq_rule_offsets :: proc(
	self: ^Class_Sequence_Rule_Set,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := class_sequence_rule_set_class_seq_rule_offsets_byte_range(self)
	data := class_sequence_rule_set_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `class_sequence_rule_set_class_seq_rule_offsets`.
class_sequence_rule_set_class_seq_rules :: proc(
	self: ^Class_Sequence_Rule_Set,
) -> Array_Of_Offsets(Class_Sequence_Rule, font_types.Offset16, struct {}) {
	data := class_sequence_rule_set_offset_data(self)
	offsets := class_sequence_rule_set_class_seq_rule_offsets(self)
	return array_of_offsets_make(Class_Sequence_Rule, offsets, data)
}

class_sequence_rule_set_class_seq_rule_count_byte_range :: proc(self: ^Class_Sequence_Rule_Set) -> Range(int) {
	return {0, size_of(u16)}
}

class_sequence_rule_set_class_seq_rule_offsets_byte_range :: proc(self: ^Class_Sequence_Rule_Set) -> Range(int) {
	class_seq_rule_count := class_sequence_rule_set_class_seq_rule_count(self)
	start := class_sequence_rule_set_class_seq_rule_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(class_seq_rule_count),
			size_of(font_types.Big_Endian(font_types.Offset16)),
		),
	)
	return {start, end}
}

#assert(CLASS_SEQUENCE_RULE_SET_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
class_sequence_rule_set_default :: proc() -> Class_Sequence_Rule_Set {
	table_data, _ := font_types.table_data_make(
		Class_Sequence_Rule_Set_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

class_sequence_rule_min_byte_range :: proc(self: ^Class_Sequence_Rule) -> Range(int) {
	return {0, class_sequence_rule_seq_lookup_records_byte_range(self).end}
}

class_sequence_rule_min_table_bytes :: proc(self: ^Class_Sequence_Rule) -> []u8 {
	data, _ := font_data_slice(class_sequence_rule_offset_data(self), class_sequence_rule_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
class_sequence_rule_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Sequence_Rule {
	table_data := table_data_read(Class_Sequence_Rule_Fixed_Header, data, CLASS_SEQUENCE_RULE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Class_Sequence_Rule_Fixed_Header :: struct {
	glyph_count:      font_types.Big_Endian(u16),
	seq_lookup_count: font_types.Big_Endian(u16),
}

#assert(size_of(Class_Sequence_Rule_Fixed_Header) <= CLASS_SEQUENCE_RULE_MIN_SIZE)
#assert(align_of(Class_Sequence_Rule_Fixed_Header) == 1)

// Part of [SequenceContextFormat2]
Class_Sequence_Rule :: struct {
	data: font_types.Table_Data(Class_Sequence_Rule_Fixed_Header),
}

CLASS_SEQUENCE_RULE_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
class_sequence_rule_offset_data :: #force_inline proc(self: ^Class_Sequence_Rule) -> Font_Data {
	return {self.data.data}
}

// Number of glyphs to be matched
class_sequence_rule_glyph_count :: proc(self: ^Class_Sequence_Rule) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Number of SequenceLookupRecords
class_sequence_rule_seq_lookup_count :: proc(self: ^Class_Sequence_Rule) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_lookup_count)
}

// Sequence of classes to be matched to the input glyph sequence,
// beginning with the second glyph position
class_sequence_rule_input_sequence :: proc(self: ^Class_Sequence_Rule) -> []font_types.Big_Endian(u16) {
	range := class_sequence_rule_input_sequence_byte_range(self)
	return font_data_read_array(class_sequence_rule_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

// Array of SequenceLookupRecords
class_sequence_rule_seq_lookup_records :: proc(self: ^Class_Sequence_Rule) -> []Sequence_Lookup_Record {
	range := class_sequence_rule_seq_lookup_records_byte_range(self)
	return font_data_read_array(class_sequence_rule_offset_data(self), Sequence_Lookup_Record, range) or_else nil
}

class_sequence_rule_glyph_count_byte_range :: proc(self: ^Class_Sequence_Rule) -> Range(int) {
	return {0, size_of(u16)}
}

class_sequence_rule_seq_lookup_count_byte_range :: proc(self: ^Class_Sequence_Rule) -> Range(int) {
	start := class_sequence_rule_glyph_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

class_sequence_rule_input_sequence_byte_range :: proc(self: ^Class_Sequence_Rule) -> Range(int) {
	glyph_count := class_sequence_rule_glyph_count(self)
	start := class_sequence_rule_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_subtract(glyph_count, 1), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

class_sequence_rule_seq_lookup_records_byte_range :: proc(self: ^Class_Sequence_Rule) -> Range(int) {
	seq_lookup_count := class_sequence_rule_seq_lookup_count(self)
	start := class_sequence_rule_input_sequence_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

#assert(CLASS_SEQUENCE_RULE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
class_sequence_rule_default :: proc() -> Class_Sequence_Rule {
	table_data, _ := font_types.table_data_make(
		Class_Sequence_Rule_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

sequence_context_format3_min_byte_range :: proc(self: ^Sequence_Context_Format3) -> Range(int) {
	return {0, sequence_context_format3_seq_lookup_records_byte_range(self).end}
}

sequence_context_format3_min_table_bytes :: proc(self: ^Sequence_Context_Format3) -> []u8 {
	data, _ := font_data_slice(
		sequence_context_format3_offset_data(self),
		sequence_context_format3_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
sequence_context_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Context_Format3 {
	table_data := table_data_read(
		Sequence_Context_Format3_Fixed_Header,
		data,
		SEQUENCE_CONTEXT_FORMAT3_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Context_Format3_Fixed_Header :: struct {
	format:           font_types.Big_Endian(u16),
	glyph_count:      font_types.Big_Endian(u16),
	seq_lookup_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Context_Format3_Fixed_Header) <= SEQUENCE_CONTEXT_FORMAT3_MIN_SIZE)
#assert(align_of(Sequence_Context_Format3_Fixed_Header) == 1)

// [Sequence Context Format 3](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#sequence-context-format-3-coverage-based-glyph-contexts)
Sequence_Context_Format3 :: struct {
	data: font_types.Table_Data(Sequence_Context_Format3_Fixed_Header),
}

SEQUENCE_CONTEXT_FORMAT3_FORMAT :: u16(3)

SEQUENCE_CONTEXT_FORMAT3_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
sequence_context_format3_offset_data :: #force_inline proc(self: ^Sequence_Context_Format3) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 3
sequence_context_format3_format :: proc(self: ^Sequence_Context_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Number of glyphs in the input sequence
sequence_context_format3_glyph_count :: proc(self: ^Sequence_Context_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Number of SequenceLookupRecords
sequence_context_format3_seq_lookup_count :: proc(self: ^Sequence_Context_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_lookup_count)
}

// Array of offsets to Coverage tables, from beginning of
// SequenceContextFormat3 subtable
sequence_context_format3_coverage_offsets :: proc(
	self: ^Sequence_Context_Format3,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := sequence_context_format3_coverage_offsets_byte_range(self)
	data := sequence_context_format3_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `sequence_context_format3_coverage_offsets`.
sequence_context_format3_coverages :: proc(
	self: ^Sequence_Context_Format3,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset16, struct {}) {
	data := sequence_context_format3_offset_data(self)
	offsets := sequence_context_format3_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Array of SequenceLookupRecords
sequence_context_format3_seq_lookup_records :: proc(self: ^Sequence_Context_Format3) -> []Sequence_Lookup_Record {
	range := sequence_context_format3_seq_lookup_records_byte_range(self)
	return font_data_read_array(sequence_context_format3_offset_data(self), Sequence_Lookup_Record, range) or_else nil
}

sequence_context_format3_format_byte_range :: proc(self: ^Sequence_Context_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_context_format3_glyph_count_byte_range :: proc(self: ^Sequence_Context_Format3) -> Range(int) {
	start := sequence_context_format3_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sequence_context_format3_seq_lookup_count_byte_range :: proc(self: ^Sequence_Context_Format3) -> Range(int) {
	start := sequence_context_format3_glyph_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sequence_context_format3_coverage_offsets_byte_range :: proc(self: ^Sequence_Context_Format3) -> Range(int) {
	glyph_count := sequence_context_format3_glyph_count(self)
	start := sequence_context_format3_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

sequence_context_format3_seq_lookup_records_byte_range :: proc(self: ^Sequence_Context_Format3) -> Range(int) {
	seq_lookup_count := sequence_context_format3_seq_lookup_count(self)
	start := sequence_context_format3_coverage_offsets_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

// Its default is `sequence_context_default`, a format 1 table, not the zero
// value.
Sequence_Context :: union #no_nil {
	Sequence_Context_Format1,
	Sequence_Context_Format2,
	Sequence_Context_Format3,
	Sequence_Context_Format4,
	Sequence_Context_Format5,
	Sequence_Context_Format6,
}

sequence_context_default :: proc() -> Sequence_Context {
	return sequence_context_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
sequence_context_offset_data :: proc(self: ^Sequence_Context) -> Font_Data {
	switch &item in self {
	case Sequence_Context_Format1:
		return sequence_context_format1_offset_data(&item)
	case Sequence_Context_Format2:
		return sequence_context_format2_offset_data(&item)
	case Sequence_Context_Format3:
		return sequence_context_format3_offset_data(&item)
	case Sequence_Context_Format4:
		return sequence_context_format4_offset_data(&item)
	case Sequence_Context_Format5:
		return sequence_context_format5_offset_data(&item)
	case Sequence_Context_Format6:
		return sequence_context_format6_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
sequence_context_format :: proc(self: ^Sequence_Context) -> u16 {
	switch &item in self {
	case Sequence_Context_Format1:
		return sequence_context_format1_format(&item)
	case Sequence_Context_Format2:
		return sequence_context_format2_format(&item)
	case Sequence_Context_Format3:
		return sequence_context_format3_format(&item)
	case Sequence_Context_Format4:
		return sequence_context_format4_format(&item)
	case Sequence_Context_Format5:
		return sequence_context_format5_format(&item)
	case Sequence_Context_Format6:
		return sequence_context_format6_format(&item)
	}
	return 0
}

// impl(FontRead)
sequence_context_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Context {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case SEQUENCE_CONTEXT_FORMAT1_FORMAT:
		return font_read_read(Sequence_Context_Format1, data) or_return, nil
	case SEQUENCE_CONTEXT_FORMAT2_FORMAT:
		return font_read_read(Sequence_Context_Format2, data) or_return, nil
	case SEQUENCE_CONTEXT_FORMAT3_FORMAT:
		return font_read_read(Sequence_Context_Format3, data) or_return, nil
	case SEQUENCE_CONTEXT_FORMAT4_FORMAT:
		return font_read_read(Sequence_Context_Format4, data) or_return, nil
	case SEQUENCE_CONTEXT_FORMAT5_FORMAT:
		return font_read_read(Sequence_Context_Format5, data) or_return, nil
	case SEQUENCE_CONTEXT_FORMAT6_FORMAT:
		return font_read_read(Sequence_Context_Format6, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

sequence_context_min_byte_range :: proc(self: ^Sequence_Context) -> Range(int) {
	switch &item in self {
	case Sequence_Context_Format1:
		return sequence_context_format1_min_byte_range(&item)
	case Sequence_Context_Format2:
		return sequence_context_format2_min_byte_range(&item)
	case Sequence_Context_Format3:
		return sequence_context_format3_min_byte_range(&item)
	case Sequence_Context_Format4:
		return sequence_context_format4_min_byte_range(&item)
	case Sequence_Context_Format5:
		return sequence_context_format5_min_byte_range(&item)
	case Sequence_Context_Format6:
		return sequence_context_format6_min_byte_range(&item)
	}
	return {}
}

sequence_context_min_table_bytes :: proc(self: ^Sequence_Context) -> []u8 {
	switch &item in self {
	case Sequence_Context_Format1:
		return sequence_context_format1_min_table_bytes(&item)
	case Sequence_Context_Format2:
		return sequence_context_format2_min_table_bytes(&item)
	case Sequence_Context_Format3:
		return sequence_context_format3_min_table_bytes(&item)
	case Sequence_Context_Format4:
		return sequence_context_format4_min_table_bytes(&item)
	case Sequence_Context_Format5:
		return sequence_context_format5_min_table_bytes(&item)
	case Sequence_Context_Format6:
		return sequence_context_format6_min_table_bytes(&item)
	}
	return nil
}

chained_sequence_context_format1_min_byte_range :: proc(self: ^Chained_Sequence_Context_Format1) -> Range(int) {
	return {0, chained_sequence_context_format1_chained_seq_rule_set_offsets_byte_range(self).end}
}

chained_sequence_context_format1_min_table_bytes :: proc(self: ^Chained_Sequence_Context_Format1) -> []u8 {
	data, _ := font_data_slice(
		chained_sequence_context_format1_offset_data(self),
		chained_sequence_context_format1_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_sequence_context_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Context_Format1 {
	table_data := table_data_read(
		Chained_Sequence_Context_Format1_Fixed_Header,
		data,
		CHAINED_SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Context_Format1_Fixed_Header :: struct {
	format:                     font_types.Big_Endian(u16),
	coverage_offset:            font_types.Big_Endian(font_types.Offset16),
	chained_seq_rule_set_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Sequence_Context_Format1_Fixed_Header) <= CHAINED_SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE)
#assert(align_of(Chained_Sequence_Context_Format1_Fixed_Header) == 1)

// [Chained Sequence Context Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#chained-sequence-context-format-1-simple-glyph-contexts)
Chained_Sequence_Context_Format1 :: struct {
	data: font_types.Table_Data(Chained_Sequence_Context_Format1_Fixed_Header),
}

CHAINED_SEQUENCE_CONTEXT_FORMAT1_FORMAT :: u16(1)

CHAINED_SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
chained_sequence_context_format1_offset_data :: #force_inline proc(
	self: ^Chained_Sequence_Context_Format1,
) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
chained_sequence_context_format1_format :: proc(self: ^Chained_Sequence_Context_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset to Coverage table, from beginning of
// ChainSequenceContextFormat1 table
chained_sequence_context_format1_coverage_offset :: proc(
	self: ^Chained_Sequence_Context_Format1,
) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `chained_sequence_context_format1_coverage_offset`.
chained_sequence_context_format1_coverage :: proc(
	self: ^Chained_Sequence_Context_Format1,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := chained_sequence_context_format1_offset_data(self)
	return offset_resolve(chained_sequence_context_format1_coverage_offset(self), Coverage_Table, data)
}

// Number of ChainedSequenceRuleSet tables
chained_sequence_context_format1_chained_seq_rule_set_count :: proc(self: ^Chained_Sequence_Context_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chained_seq_rule_set_count)
}

// Array of offsets to ChainedSeqRuleSet tables, from beginning of
// ChainedSequenceContextFormat1 table (may be NULL)
chained_sequence_context_format1_chained_seq_rule_set_offsets :: proc(
	self: ^Chained_Sequence_Context_Format1,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)) {
	range := chained_sequence_context_format1_chained_seq_rule_set_offsets_byte_range(self)
	data := chained_sequence_context_format1_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset16)), range)
	return offsets
}

// A dynamically resolving wrapper for `chained_sequence_context_format1_chained_seq_rule_set_offsets`.
chained_sequence_context_format1_chained_seq_rule_sets :: proc(
	self: ^Chained_Sequence_Context_Format1,
) -> Array_Of_Nullable_Offsets(Chained_Sequence_Rule_Set, font_types.Offset16, struct {}) {
	data := chained_sequence_context_format1_offset_data(self)
	offsets := chained_sequence_context_format1_chained_seq_rule_set_offsets(self)
	return array_of_nullable_offsets_make(Chained_Sequence_Rule_Set, offsets, data)
}

chained_sequence_context_format1_format_byte_range :: proc(self: ^Chained_Sequence_Context_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_context_format1_coverage_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format1,
) -> Range(int) {
	start := chained_sequence_context_format1_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

chained_sequence_context_format1_chained_seq_rule_set_count_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format1,
) -> Range(int) {
	start := chained_sequence_context_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_context_format1_chained_seq_rule_set_offsets_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format1,
) -> Range(int) {
	chained_seq_rule_set_count := chained_sequence_context_format1_chained_seq_rule_set_count(self)
	start := chained_sequence_context_format1_chained_seq_rule_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(chained_seq_rule_set_count),
			size_of(font_types.Big_Endian(font_types.Nullable(font_types.Offset16))),
		),
	)
	return {start, end}
}

#assert(CHAINED_SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
chained_sequence_context_format1_default :: proc() -> Chained_Sequence_Context_Format1 {
	table_data, _ := font_types.table_data_make(
		Chained_Sequence_Context_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

chained_sequence_rule_set_min_byte_range :: proc(self: ^Chained_Sequence_Rule_Set) -> Range(int) {
	return {0, chained_sequence_rule_set_chained_seq_rule_offsets_byte_range(self).end}
}

chained_sequence_rule_set_min_table_bytes :: proc(self: ^Chained_Sequence_Rule_Set) -> []u8 {
	data, _ := font_data_slice(
		chained_sequence_rule_set_offset_data(self),
		chained_sequence_rule_set_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_sequence_rule_set_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Rule_Set {
	table_data := table_data_read(
		Chained_Sequence_Rule_Set_Fixed_Header,
		data,
		CHAINED_SEQUENCE_RULE_SET_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Rule_Set_Fixed_Header :: struct {
	chained_seq_rule_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Sequence_Rule_Set_Fixed_Header) <= CHAINED_SEQUENCE_RULE_SET_MIN_SIZE)
#assert(align_of(Chained_Sequence_Rule_Set_Fixed_Header) == 1)

// Part of [ChainedSequenceContextFormat1]
Chained_Sequence_Rule_Set :: struct {
	data: font_types.Table_Data(Chained_Sequence_Rule_Set_Fixed_Header),
}

CHAINED_SEQUENCE_RULE_SET_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
chained_sequence_rule_set_offset_data :: #force_inline proc(self: ^Chained_Sequence_Rule_Set) -> Font_Data {
	return {self.data.data}
}

// Number of ChainedSequenceRule tables
chained_sequence_rule_set_chained_seq_rule_count :: proc(self: ^Chained_Sequence_Rule_Set) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chained_seq_rule_count)
}

// Array of offsets to ChainedSequenceRule tables, from beginning
// of ChainedSequenceRuleSet table
chained_sequence_rule_set_chained_seq_rule_offsets :: proc(
	self: ^Chained_Sequence_Rule_Set,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := chained_sequence_rule_set_chained_seq_rule_offsets_byte_range(self)
	data := chained_sequence_rule_set_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `chained_sequence_rule_set_chained_seq_rule_offsets`.
chained_sequence_rule_set_chained_seq_rules :: proc(
	self: ^Chained_Sequence_Rule_Set,
) -> Array_Of_Offsets(Chained_Sequence_Rule, font_types.Offset16, struct {}) {
	data := chained_sequence_rule_set_offset_data(self)
	offsets := chained_sequence_rule_set_chained_seq_rule_offsets(self)
	return array_of_offsets_make(Chained_Sequence_Rule, offsets, data)
}

chained_sequence_rule_set_chained_seq_rule_count_byte_range :: proc(self: ^Chained_Sequence_Rule_Set) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_rule_set_chained_seq_rule_offsets_byte_range :: proc(self: ^Chained_Sequence_Rule_Set) -> Range(int) {
	chained_seq_rule_count := chained_sequence_rule_set_chained_seq_rule_count(self)
	start := chained_sequence_rule_set_chained_seq_rule_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(chained_seq_rule_count),
			size_of(font_types.Big_Endian(font_types.Offset16)),
		),
	)
	return {start, end}
}

#assert(CHAINED_SEQUENCE_RULE_SET_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
chained_sequence_rule_set_default :: proc() -> Chained_Sequence_Rule_Set {
	table_data, _ := font_types.table_data_make(
		Chained_Sequence_Rule_Set_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

chained_sequence_rule_min_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	return {0, chained_sequence_rule_seq_lookup_records_byte_range(self).end}
}

chained_sequence_rule_min_table_bytes :: proc(self: ^Chained_Sequence_Rule) -> []u8 {
	data, _ := font_data_slice(chained_sequence_rule_offset_data(self), chained_sequence_rule_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
chained_sequence_rule_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Rule {
	table_data := table_data_read(Chained_Sequence_Rule_Fixed_Header, data, CHAINED_SEQUENCE_RULE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Rule_Fixed_Header :: struct {
	backtrack_glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Sequence_Rule_Fixed_Header) <= CHAINED_SEQUENCE_RULE_MIN_SIZE)
#assert(align_of(Chained_Sequence_Rule_Fixed_Header) == 1)

// Part of [ChainedSequenceContextFormat1]
Chained_Sequence_Rule :: struct {
	data: font_types.Table_Data(Chained_Sequence_Rule_Fixed_Header),
}

CHAINED_SEQUENCE_RULE_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
chained_sequence_rule_offset_data :: #force_inline proc(self: ^Chained_Sequence_Rule) -> Font_Data {
	return {self.data.data}
}

// Number of glyphs in the backtrack sequence
chained_sequence_rule_backtrack_glyph_count :: proc(self: ^Chained_Sequence_Rule) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backtrack_glyph_count)
}

// Array of backtrack glyph IDs
chained_sequence_rule_backtrack_sequence :: proc(
	self: ^Chained_Sequence_Rule,
) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := chained_sequence_rule_backtrack_sequence_byte_range(self)
	data := chained_sequence_rule_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

// Number of glyphs in the input sequence
chained_sequence_rule_input_glyph_count :: proc(self: ^Chained_Sequence_Rule) -> u16 {
	range := chained_sequence_rule_input_glyph_count_byte_range(self)
	return font_data_read_at(chained_sequence_rule_offset_data(self), u16, range.start) or_else 0
}

// Array of input glyph IDs—start with second glyph
chained_sequence_rule_input_sequence :: proc(
	self: ^Chained_Sequence_Rule,
) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := chained_sequence_rule_input_sequence_byte_range(self)
	data := chained_sequence_rule_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

// Number of glyphs in the lookahead sequence
chained_sequence_rule_lookahead_glyph_count :: proc(self: ^Chained_Sequence_Rule) -> u16 {
	range := chained_sequence_rule_lookahead_glyph_count_byte_range(self)
	return font_data_read_at(chained_sequence_rule_offset_data(self), u16, range.start) or_else 0
}

// Array of lookahead glyph IDs
chained_sequence_rule_lookahead_sequence :: proc(
	self: ^Chained_Sequence_Rule,
) -> []font_types.Big_Endian(font_types.Glyph_Id16) {
	range := chained_sequence_rule_lookahead_sequence_byte_range(self)
	data := chained_sequence_rule_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id16), range) or_else nil
}

// Number of SequenceLookupRecords
chained_sequence_rule_seq_lookup_count :: proc(self: ^Chained_Sequence_Rule) -> u16 {
	range := chained_sequence_rule_seq_lookup_count_byte_range(self)
	return font_data_read_at(chained_sequence_rule_offset_data(self), u16, range.start) or_else 0
}

// Array of SequenceLookupRecords
chained_sequence_rule_seq_lookup_records :: proc(self: ^Chained_Sequence_Rule) -> []Sequence_Lookup_Record {
	range := chained_sequence_rule_seq_lookup_records_byte_range(self)
	return font_data_read_array(chained_sequence_rule_offset_data(self), Sequence_Lookup_Record, range) or_else nil
}

chained_sequence_rule_backtrack_glyph_count_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_rule_backtrack_sequence_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	backtrack_glyph_count := chained_sequence_rule_backtrack_glyph_count(self)
	start := chained_sequence_rule_backtrack_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(backtrack_glyph_count),
			size_of(font_types.Big_Endian(font_types.Glyph_Id16)),
		),
	)
	return {start, end}
}

chained_sequence_rule_input_glyph_count_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	start := chained_sequence_rule_backtrack_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_rule_input_sequence_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	input_glyph_count := chained_sequence_rule_input_glyph_count(self)
	start := chained_sequence_rule_input_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			transforms_subtract(input_glyph_count, 1),
			size_of(font_types.Big_Endian(font_types.Glyph_Id16)),
		),
	)
	return {start, end}
}

chained_sequence_rule_lookahead_glyph_count_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	start := chained_sequence_rule_input_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_rule_lookahead_sequence_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	lookahead_glyph_count := chained_sequence_rule_lookahead_glyph_count(self)
	start := chained_sequence_rule_lookahead_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(lookahead_glyph_count),
			size_of(font_types.Big_Endian(font_types.Glyph_Id16)),
		),
	)
	return {start, end}
}

chained_sequence_rule_seq_lookup_count_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	start := chained_sequence_rule_lookahead_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_rule_seq_lookup_records_byte_range :: proc(self: ^Chained_Sequence_Rule) -> Range(int) {
	seq_lookup_count := chained_sequence_rule_seq_lookup_count(self)
	start := chained_sequence_rule_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

#assert(CHAINED_SEQUENCE_RULE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
chained_sequence_rule_default :: proc() -> Chained_Sequence_Rule {
	table_data, _ := font_types.table_data_make(
		Chained_Sequence_Rule_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

chained_sequence_context_format2_min_byte_range :: proc(self: ^Chained_Sequence_Context_Format2) -> Range(int) {
	return {0, chained_sequence_context_format2_chained_class_seq_rule_set_offsets_byte_range(self).end}
}

chained_sequence_context_format2_min_table_bytes :: proc(self: ^Chained_Sequence_Context_Format2) -> []u8 {
	data, _ := font_data_slice(
		chained_sequence_context_format2_offset_data(self),
		chained_sequence_context_format2_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_sequence_context_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Context_Format2 {
	table_data := table_data_read(
		Chained_Sequence_Context_Format2_Fixed_Header,
		data,
		CHAINED_SEQUENCE_CONTEXT_FORMAT2_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Context_Format2_Fixed_Header :: struct {
	format:                           font_types.Big_Endian(u16),
	coverage_offset:                  font_types.Big_Endian(font_types.Offset16),
	backtrack_class_def_offset:       font_types.Big_Endian(font_types.Offset16),
	input_class_def_offset:           font_types.Big_Endian(font_types.Offset16),
	lookahead_class_def_offset:       font_types.Big_Endian(font_types.Offset16),
	chained_class_seq_rule_set_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Sequence_Context_Format2_Fixed_Header) <= CHAINED_SEQUENCE_CONTEXT_FORMAT2_MIN_SIZE)
#assert(align_of(Chained_Sequence_Context_Format2_Fixed_Header) == 1)

// [Chained Sequence Context Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#chained-sequence-context-format-2-class-based-glyph-contexts)
Chained_Sequence_Context_Format2 :: struct {
	data: font_types.Table_Data(Chained_Sequence_Context_Format2_Fixed_Header),
}

CHAINED_SEQUENCE_CONTEXT_FORMAT2_FORMAT :: u16(2)

CHAINED_SEQUENCE_CONTEXT_FORMAT2_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(u16)

// The table's data, from whose start its offsets count.
chained_sequence_context_format2_offset_data :: #force_inline proc(
	self: ^Chained_Sequence_Context_Format2,
) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
chained_sequence_context_format2_format :: proc(self: ^Chained_Sequence_Context_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset to Coverage table, from beginning of
// ChainedSequenceContextFormat2 table
chained_sequence_context_format2_coverage_offset :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `chained_sequence_context_format2_coverage_offset`.
chained_sequence_context_format2_coverage :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := chained_sequence_context_format2_offset_data(self)
	return offset_resolve(chained_sequence_context_format2_coverage_offset(self), Coverage_Table, data)
}

// Offset to ClassDef table containing backtrack sequence context,
// from beginning of ChainedSequenceContextFormat2 table
chained_sequence_context_format2_backtrack_class_def_offset :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backtrack_class_def_offset)
}

// Attempt to resolve `chained_sequence_context_format2_backtrack_class_def_offset`.
chained_sequence_context_format2_backtrack_class_def :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> (
	value: Class_Def,
	err: Read_Error,
) {
	data := chained_sequence_context_format2_offset_data(self)
	return offset_resolve(chained_sequence_context_format2_backtrack_class_def_offset(self), Class_Def, data)
}

// Offset to ClassDef table containing input sequence context,
// from beginning of ChainedSequenceContextFormat2 table
chained_sequence_context_format2_input_class_def_offset :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).input_class_def_offset)
}

// Attempt to resolve `chained_sequence_context_format2_input_class_def_offset`.
chained_sequence_context_format2_input_class_def :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> (
	value: Class_Def,
	err: Read_Error,
) {
	data := chained_sequence_context_format2_offset_data(self)
	return offset_resolve(chained_sequence_context_format2_input_class_def_offset(self), Class_Def, data)
}

// Offset to ClassDef table containing lookahead sequence context,
// from beginning of ChainedSequenceContextFormat2 table
chained_sequence_context_format2_lookahead_class_def_offset :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookahead_class_def_offset)
}

// Attempt to resolve `chained_sequence_context_format2_lookahead_class_def_offset`.
chained_sequence_context_format2_lookahead_class_def :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> (
	value: Class_Def,
	err: Read_Error,
) {
	data := chained_sequence_context_format2_offset_data(self)
	return offset_resolve(chained_sequence_context_format2_lookahead_class_def_offset(self), Class_Def, data)
}

// Number of ChainedClassSequenceRuleSet tables
chained_sequence_context_format2_chained_class_seq_rule_set_count :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chained_class_seq_rule_set_count)
}

// Array of offsets to ChainedClassSequenceRuleSet tables, from
// beginning of ChainedSequenceContextFormat2 table (may be NULL)
chained_sequence_context_format2_chained_class_seq_rule_set_offsets :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)) {
	range := chained_sequence_context_format2_chained_class_seq_rule_set_offsets_byte_range(self)
	data := chained_sequence_context_format2_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset16)), range)
	return offsets
}

// A dynamically resolving wrapper for `chained_sequence_context_format2_chained_class_seq_rule_set_offsets`.
chained_sequence_context_format2_chained_class_seq_rule_sets :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> Array_Of_Nullable_Offsets(Chained_Class_Sequence_Rule_Set, font_types.Offset16, struct {}) {
	data := chained_sequence_context_format2_offset_data(self)
	offsets := chained_sequence_context_format2_chained_class_seq_rule_set_offsets(self)
	return array_of_nullable_offsets_make(Chained_Class_Sequence_Rule_Set, offsets, data)
}

chained_sequence_context_format2_format_byte_range :: proc(self: ^Chained_Sequence_Context_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_context_format2_coverage_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> Range(int) {
	start := chained_sequence_context_format2_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

chained_sequence_context_format2_backtrack_class_def_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> Range(int) {
	start := chained_sequence_context_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

chained_sequence_context_format2_input_class_def_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> Range(int) {
	start := chained_sequence_context_format2_backtrack_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

chained_sequence_context_format2_lookahead_class_def_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> Range(int) {
	start := chained_sequence_context_format2_input_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

chained_sequence_context_format2_chained_class_seq_rule_set_count_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> Range(int) {
	start := chained_sequence_context_format2_lookahead_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_context_format2_chained_class_seq_rule_set_offsets_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format2,
) -> Range(int) {
	chained_class_seq_rule_set_count := chained_sequence_context_format2_chained_class_seq_rule_set_count(self)
	start := chained_sequence_context_format2_chained_class_seq_rule_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(chained_class_seq_rule_set_count),
			size_of(font_types.Big_Endian(font_types.Nullable(font_types.Offset16))),
		),
	)
	return {start, end}
}

chained_class_sequence_rule_set_min_byte_range :: proc(self: ^Chained_Class_Sequence_Rule_Set) -> Range(int) {
	return {0, chained_class_sequence_rule_set_chained_class_seq_rule_offsets_byte_range(self).end}
}

chained_class_sequence_rule_set_min_table_bytes :: proc(self: ^Chained_Class_Sequence_Rule_Set) -> []u8 {
	data, _ := font_data_slice(
		chained_class_sequence_rule_set_offset_data(self),
		chained_class_sequence_rule_set_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_class_sequence_rule_set_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Class_Sequence_Rule_Set {
	table_data := table_data_read(
		Chained_Class_Sequence_Rule_Set_Fixed_Header,
		data,
		CHAINED_CLASS_SEQUENCE_RULE_SET_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Class_Sequence_Rule_Set_Fixed_Header :: struct {
	chained_class_seq_rule_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Class_Sequence_Rule_Set_Fixed_Header) <= CHAINED_CLASS_SEQUENCE_RULE_SET_MIN_SIZE)
#assert(align_of(Chained_Class_Sequence_Rule_Set_Fixed_Header) == 1)

// Part of [ChainedSequenceContextFormat2]
Chained_Class_Sequence_Rule_Set :: struct {
	data: font_types.Table_Data(Chained_Class_Sequence_Rule_Set_Fixed_Header),
}

CHAINED_CLASS_SEQUENCE_RULE_SET_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
chained_class_sequence_rule_set_offset_data :: #force_inline proc(
	self: ^Chained_Class_Sequence_Rule_Set,
) -> Font_Data {
	return {self.data.data}
}

// Number of ChainedClassSequenceRule tables
chained_class_sequence_rule_set_chained_class_seq_rule_count :: proc(self: ^Chained_Class_Sequence_Rule_Set) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chained_class_seq_rule_count)
}

// Array of offsets to ChainedClassSequenceRule tables, from
// beginning of ChainedClassSequenceRuleSet
chained_class_sequence_rule_set_chained_class_seq_rule_offsets :: proc(
	self: ^Chained_Class_Sequence_Rule_Set,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := chained_class_sequence_rule_set_chained_class_seq_rule_offsets_byte_range(self)
	data := chained_class_sequence_rule_set_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `chained_class_sequence_rule_set_chained_class_seq_rule_offsets`.
chained_class_sequence_rule_set_chained_class_seq_rules :: proc(
	self: ^Chained_Class_Sequence_Rule_Set,
) -> Array_Of_Offsets(Chained_Class_Sequence_Rule, font_types.Offset16, struct {}) {
	data := chained_class_sequence_rule_set_offset_data(self)
	offsets := chained_class_sequence_rule_set_chained_class_seq_rule_offsets(self)
	return array_of_offsets_make(Chained_Class_Sequence_Rule, offsets, data)
}

chained_class_sequence_rule_set_chained_class_seq_rule_count_byte_range :: proc(
	self: ^Chained_Class_Sequence_Rule_Set,
) -> Range(int) {
	return {0, size_of(u16)}
}

chained_class_sequence_rule_set_chained_class_seq_rule_offsets_byte_range :: proc(
	self: ^Chained_Class_Sequence_Rule_Set,
) -> Range(int) {
	chained_class_seq_rule_count := chained_class_sequence_rule_set_chained_class_seq_rule_count(self)
	start := chained_class_sequence_rule_set_chained_class_seq_rule_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(chained_class_seq_rule_count),
			size_of(font_types.Big_Endian(font_types.Offset16)),
		),
	)
	return {start, end}
}

#assert(CHAINED_CLASS_SEQUENCE_RULE_SET_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
chained_class_sequence_rule_set_default :: proc() -> Chained_Class_Sequence_Rule_Set {
	table_data, _ := font_types.table_data_make(
		Chained_Class_Sequence_Rule_Set_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

chained_class_sequence_rule_min_byte_range :: proc(self: ^Chained_Class_Sequence_Rule) -> Range(int) {
	return {0, chained_class_sequence_rule_seq_lookup_records_byte_range(self).end}
}

chained_class_sequence_rule_min_table_bytes :: proc(self: ^Chained_Class_Sequence_Rule) -> []u8 {
	data, _ := font_data_slice(
		chained_class_sequence_rule_offset_data(self),
		chained_class_sequence_rule_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_class_sequence_rule_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Class_Sequence_Rule {
	table_data := table_data_read(
		Chained_Class_Sequence_Rule_Fixed_Header,
		data,
		CHAINED_CLASS_SEQUENCE_RULE_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Class_Sequence_Rule_Fixed_Header :: struct {
	backtrack_glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Class_Sequence_Rule_Fixed_Header) <= CHAINED_CLASS_SEQUENCE_RULE_MIN_SIZE)
#assert(align_of(Chained_Class_Sequence_Rule_Fixed_Header) == 1)

// Part of [ChainedSequenceContextFormat2]
Chained_Class_Sequence_Rule :: struct {
	data: font_types.Table_Data(Chained_Class_Sequence_Rule_Fixed_Header),
}

CHAINED_CLASS_SEQUENCE_RULE_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
chained_class_sequence_rule_offset_data :: #force_inline proc(self: ^Chained_Class_Sequence_Rule) -> Font_Data {
	return {self.data.data}
}

// Number of glyphs in the backtrack sequence
chained_class_sequence_rule_backtrack_glyph_count :: proc(self: ^Chained_Class_Sequence_Rule) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backtrack_glyph_count)
}

// Array of backtrack-sequence classes
chained_class_sequence_rule_backtrack_sequence :: proc(
	self: ^Chained_Class_Sequence_Rule,
) -> []font_types.Big_Endian(u16) {
	range := chained_class_sequence_rule_backtrack_sequence_byte_range(self)
	data := chained_class_sequence_rule_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(u16), range) or_else nil
}

// Total number of glyphs in the input sequence
chained_class_sequence_rule_input_glyph_count :: proc(self: ^Chained_Class_Sequence_Rule) -> u16 {
	range := chained_class_sequence_rule_input_glyph_count_byte_range(self)
	return font_data_read_at(chained_class_sequence_rule_offset_data(self), u16, range.start) or_else 0
}

// Array of input sequence classes, beginning with the second
// glyph position
chained_class_sequence_rule_input_sequence :: proc(
	self: ^Chained_Class_Sequence_Rule,
) -> []font_types.Big_Endian(u16) {
	range := chained_class_sequence_rule_input_sequence_byte_range(self)
	data := chained_class_sequence_rule_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(u16), range) or_else nil
}

// Number of glyphs in the lookahead sequence
chained_class_sequence_rule_lookahead_glyph_count :: proc(self: ^Chained_Class_Sequence_Rule) -> u16 {
	range := chained_class_sequence_rule_lookahead_glyph_count_byte_range(self)
	return font_data_read_at(chained_class_sequence_rule_offset_data(self), u16, range.start) or_else 0
}

// Array of lookahead-sequence classes
chained_class_sequence_rule_lookahead_sequence :: proc(
	self: ^Chained_Class_Sequence_Rule,
) -> []font_types.Big_Endian(u16) {
	range := chained_class_sequence_rule_lookahead_sequence_byte_range(self)
	data := chained_class_sequence_rule_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(u16), range) or_else nil
}

// Number of SequenceLookupRecords
chained_class_sequence_rule_seq_lookup_count :: proc(self: ^Chained_Class_Sequence_Rule) -> u16 {
	range := chained_class_sequence_rule_seq_lookup_count_byte_range(self)
	return font_data_read_at(chained_class_sequence_rule_offset_data(self), u16, range.start) or_else 0
}

// Array of SequenceLookupRecords
chained_class_sequence_rule_seq_lookup_records :: proc(
	self: ^Chained_Class_Sequence_Rule,
) -> []Sequence_Lookup_Record {
	range := chained_class_sequence_rule_seq_lookup_records_byte_range(self)
	data := chained_class_sequence_rule_offset_data(self)
	return font_data_read_array(data, Sequence_Lookup_Record, range) or_else nil
}

chained_class_sequence_rule_backtrack_glyph_count_byte_range :: proc(
	self: ^Chained_Class_Sequence_Rule,
) -> Range(int) {
	return {0, size_of(u16)}
}

chained_class_sequence_rule_backtrack_sequence_byte_range :: proc(self: ^Chained_Class_Sequence_Rule) -> Range(int) {
	backtrack_glyph_count := chained_class_sequence_rule_backtrack_glyph_count(self)
	start := chained_class_sequence_rule_backtrack_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(backtrack_glyph_count), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

chained_class_sequence_rule_input_glyph_count_byte_range :: proc(self: ^Chained_Class_Sequence_Rule) -> Range(int) {
	start := chained_class_sequence_rule_backtrack_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_class_sequence_rule_input_sequence_byte_range :: proc(self: ^Chained_Class_Sequence_Rule) -> Range(int) {
	input_glyph_count := chained_class_sequence_rule_input_glyph_count(self)
	start := chained_class_sequence_rule_input_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_subtract(input_glyph_count, 1), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

chained_class_sequence_rule_lookahead_glyph_count_byte_range :: proc(
	self: ^Chained_Class_Sequence_Rule,
) -> Range(int) {
	start := chained_class_sequence_rule_input_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_class_sequence_rule_lookahead_sequence_byte_range :: proc(self: ^Chained_Class_Sequence_Rule) -> Range(int) {
	lookahead_glyph_count := chained_class_sequence_rule_lookahead_glyph_count(self)
	start := chained_class_sequence_rule_lookahead_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(lookahead_glyph_count), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

chained_class_sequence_rule_seq_lookup_count_byte_range :: proc(self: ^Chained_Class_Sequence_Rule) -> Range(int) {
	start := chained_class_sequence_rule_lookahead_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_class_sequence_rule_seq_lookup_records_byte_range :: proc(self: ^Chained_Class_Sequence_Rule) -> Range(int) {
	seq_lookup_count := chained_class_sequence_rule_seq_lookup_count(self)
	start := chained_class_sequence_rule_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

#assert(CHAINED_CLASS_SEQUENCE_RULE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
chained_class_sequence_rule_default :: proc() -> Chained_Class_Sequence_Rule {
	table_data, _ := font_types.table_data_make(
		Chained_Class_Sequence_Rule_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

chained_sequence_context_format3_min_byte_range :: proc(self: ^Chained_Sequence_Context_Format3) -> Range(int) {
	return {0, chained_sequence_context_format3_seq_lookup_records_byte_range(self).end}
}

chained_sequence_context_format3_min_table_bytes :: proc(self: ^Chained_Sequence_Context_Format3) -> []u8 {
	data, _ := font_data_slice(
		chained_sequence_context_format3_offset_data(self),
		chained_sequence_context_format3_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_sequence_context_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Context_Format3 {
	table_data := table_data_read(
		Chained_Sequence_Context_Format3_Fixed_Header,
		data,
		CHAINED_SEQUENCE_CONTEXT_FORMAT3_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Context_Format3_Fixed_Header :: struct {
	format:                font_types.Big_Endian(u16),
	backtrack_glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Sequence_Context_Format3_Fixed_Header) <= CHAINED_SEQUENCE_CONTEXT_FORMAT3_MIN_SIZE)
#assert(align_of(Chained_Sequence_Context_Format3_Fixed_Header) == 1)

// [Chained Sequence Context Format 3](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#chained-sequence-context-format-3-coverage-based-glyph-contexts)
Chained_Sequence_Context_Format3 :: struct {
	data: font_types.Table_Data(Chained_Sequence_Context_Format3_Fixed_Header),
}

CHAINED_SEQUENCE_CONTEXT_FORMAT3_FORMAT :: u16(3)

CHAINED_SEQUENCE_CONTEXT_FORMAT3_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
chained_sequence_context_format3_offset_data :: #force_inline proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 3
chained_sequence_context_format3_format :: proc(self: ^Chained_Sequence_Context_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Number of glyphs in the backtrack sequence
chained_sequence_context_format3_backtrack_glyph_count :: proc(self: ^Chained_Sequence_Context_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backtrack_glyph_count)
}

// Array of offsets to coverage tables for the backtrack sequence
chained_sequence_context_format3_backtrack_coverage_offsets :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := chained_sequence_context_format3_backtrack_coverage_offsets_byte_range(self)
	data := chained_sequence_context_format3_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `chained_sequence_context_format3_backtrack_coverage_offsets`.
chained_sequence_context_format3_backtrack_coverages :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset16, struct {}) {
	data := chained_sequence_context_format3_offset_data(self)
	offsets := chained_sequence_context_format3_backtrack_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Number of glyphs in the input sequence
chained_sequence_context_format3_input_glyph_count :: proc(self: ^Chained_Sequence_Context_Format3) -> u16 {
	range := chained_sequence_context_format3_input_glyph_count_byte_range(self)
	return font_data_read_at(chained_sequence_context_format3_offset_data(self), u16, range.start) or_else 0
}

// Array of offsets to coverage tables for the input sequence
chained_sequence_context_format3_input_coverage_offsets :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := chained_sequence_context_format3_input_coverage_offsets_byte_range(self)
	data := chained_sequence_context_format3_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `chained_sequence_context_format3_input_coverage_offsets`.
chained_sequence_context_format3_input_coverages :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset16, struct {}) {
	data := chained_sequence_context_format3_offset_data(self)
	offsets := chained_sequence_context_format3_input_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Number of glyphs in the lookahead sequence
chained_sequence_context_format3_lookahead_glyph_count :: proc(self: ^Chained_Sequence_Context_Format3) -> u16 {
	range := chained_sequence_context_format3_lookahead_glyph_count_byte_range(self)
	return font_data_read_at(chained_sequence_context_format3_offset_data(self), u16, range.start) or_else 0
}

// Array of offsets to coverage tables for the lookahead sequence
chained_sequence_context_format3_lookahead_coverage_offsets :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := chained_sequence_context_format3_lookahead_coverage_offsets_byte_range(self)
	data := chained_sequence_context_format3_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `chained_sequence_context_format3_lookahead_coverage_offsets`.
chained_sequence_context_format3_lookahead_coverages :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset16, struct {}) {
	data := chained_sequence_context_format3_offset_data(self)
	offsets := chained_sequence_context_format3_lookahead_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Number of SequenceLookupRecords
chained_sequence_context_format3_seq_lookup_count :: proc(self: ^Chained_Sequence_Context_Format3) -> u16 {
	range := chained_sequence_context_format3_seq_lookup_count_byte_range(self)
	return font_data_read_at(chained_sequence_context_format3_offset_data(self), u16, range.start) or_else 0
}

// Array of SequenceLookupRecords
chained_sequence_context_format3_seq_lookup_records :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> []Sequence_Lookup_Record {
	range := chained_sequence_context_format3_seq_lookup_records_byte_range(self)
	data := chained_sequence_context_format3_offset_data(self)
	return font_data_read_array(data, Sequence_Lookup_Record, range) or_else nil
}

chained_sequence_context_format3_format_byte_range :: proc(self: ^Chained_Sequence_Context_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_context_format3_backtrack_glyph_count_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Range(int) {
	start := chained_sequence_context_format3_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_context_format3_backtrack_coverage_offsets_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Range(int) {
	backtrack_glyph_count := chained_sequence_context_format3_backtrack_glyph_count(self)
	start := chained_sequence_context_format3_backtrack_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(backtrack_glyph_count),
			size_of(font_types.Big_Endian(font_types.Offset16)),
		),
	)
	return {start, end}
}

chained_sequence_context_format3_input_glyph_count_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Range(int) {
	start := chained_sequence_context_format3_backtrack_coverage_offsets_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_context_format3_input_coverage_offsets_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Range(int) {
	input_glyph_count := chained_sequence_context_format3_input_glyph_count(self)
	start := chained_sequence_context_format3_input_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(input_glyph_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

chained_sequence_context_format3_lookahead_glyph_count_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Range(int) {
	start := chained_sequence_context_format3_input_coverage_offsets_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_context_format3_lookahead_coverage_offsets_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Range(int) {
	lookahead_glyph_count := chained_sequence_context_format3_lookahead_glyph_count(self)
	start := chained_sequence_context_format3_lookahead_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(lookahead_glyph_count),
			size_of(font_types.Big_Endian(font_types.Offset16)),
		),
	)
	return {start, end}
}

chained_sequence_context_format3_seq_lookup_count_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Range(int) {
	start := chained_sequence_context_format3_lookahead_coverage_offsets_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_context_format3_seq_lookup_records_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format3,
) -> Range(int) {
	seq_lookup_count := chained_sequence_context_format3_seq_lookup_count(self)
	start := chained_sequence_context_format3_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

// Its default is `chained_sequence_context_default`, a format 1 table, not the
// zero value.
Chained_Sequence_Context :: union #no_nil {
	Chained_Sequence_Context_Format1,
	Chained_Sequence_Context_Format2,
	Chained_Sequence_Context_Format3,
	Chained_Sequence_Context_Format4,
	Chained_Sequence_Context_Format5,
}

chained_sequence_context_default :: proc() -> Chained_Sequence_Context {
	return chained_sequence_context_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
chained_sequence_context_offset_data :: proc(self: ^Chained_Sequence_Context) -> Font_Data {
	switch &item in self {
	case Chained_Sequence_Context_Format1:
		return chained_sequence_context_format1_offset_data(&item)
	case Chained_Sequence_Context_Format2:
		return chained_sequence_context_format2_offset_data(&item)
	case Chained_Sequence_Context_Format3:
		return chained_sequence_context_format3_offset_data(&item)
	case Chained_Sequence_Context_Format4:
		return chained_sequence_context_format4_offset_data(&item)
	case Chained_Sequence_Context_Format5:
		return chained_sequence_context_format5_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
chained_sequence_context_format :: proc(self: ^Chained_Sequence_Context) -> u16 {
	switch &item in self {
	case Chained_Sequence_Context_Format1:
		return chained_sequence_context_format1_format(&item)
	case Chained_Sequence_Context_Format2:
		return chained_sequence_context_format2_format(&item)
	case Chained_Sequence_Context_Format3:
		return chained_sequence_context_format3_format(&item)
	case Chained_Sequence_Context_Format4:
		return chained_sequence_context_format4_format(&item)
	case Chained_Sequence_Context_Format5:
		return chained_sequence_context_format5_format(&item)
	}
	return 0
}

// impl(FontRead)
chained_sequence_context_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Context {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case CHAINED_SEQUENCE_CONTEXT_FORMAT1_FORMAT:
		return font_read_read(Chained_Sequence_Context_Format1, data) or_return, nil
	case CHAINED_SEQUENCE_CONTEXT_FORMAT2_FORMAT:
		return font_read_read(Chained_Sequence_Context_Format2, data) or_return, nil
	case CHAINED_SEQUENCE_CONTEXT_FORMAT3_FORMAT:
		return font_read_read(Chained_Sequence_Context_Format3, data) or_return, nil
	case CHAINED_SEQUENCE_CONTEXT_FORMAT4_FORMAT:
		return font_read_read(Chained_Sequence_Context_Format4, data) or_return, nil
	case CHAINED_SEQUENCE_CONTEXT_FORMAT5_FORMAT:
		return font_read_read(Chained_Sequence_Context_Format5, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

chained_sequence_context_min_byte_range :: proc(self: ^Chained_Sequence_Context) -> Range(int) {
	switch &item in self {
	case Chained_Sequence_Context_Format1:
		return chained_sequence_context_format1_min_byte_range(&item)
	case Chained_Sequence_Context_Format2:
		return chained_sequence_context_format2_min_byte_range(&item)
	case Chained_Sequence_Context_Format3:
		return chained_sequence_context_format3_min_byte_range(&item)
	case Chained_Sequence_Context_Format4:
		return chained_sequence_context_format4_min_byte_range(&item)
	case Chained_Sequence_Context_Format5:
		return chained_sequence_context_format5_min_byte_range(&item)
	}
	return {}
}

chained_sequence_context_min_table_bytes :: proc(self: ^Chained_Sequence_Context) -> []u8 {
	switch &item in self {
	case Chained_Sequence_Context_Format1:
		return chained_sequence_context_format1_min_table_bytes(&item)
	case Chained_Sequence_Context_Format2:
		return chained_sequence_context_format2_min_table_bytes(&item)
	case Chained_Sequence_Context_Format3:
		return chained_sequence_context_format3_min_table_bytes(&item)
	case Chained_Sequence_Context_Format4:
		return chained_sequence_context_format4_min_table_bytes(&item)
	case Chained_Sequence_Context_Format5:
		return chained_sequence_context_format5_min_table_bytes(&item)
	}
	return nil
}

// The formats with 24-bit glyph ids.

sequence_context_format4_min_byte_range :: proc(self: ^Sequence_Context_Format4) -> Range(int) {
	return {0, sequence_context_format4_seq_rule_set_offsets_byte_range(self).end}
}

sequence_context_format4_min_table_bytes :: proc(self: ^Sequence_Context_Format4) -> []u8 {
	data, _ := font_data_slice(
		sequence_context_format4_offset_data(self),
		sequence_context_format4_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
sequence_context_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Context_Format4 {
	table_data := table_data_read(
		Sequence_Context_Format4_Fixed_Header,
		data,
		SEQUENCE_CONTEXT_FORMAT4_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Context_Format4_Fixed_Header :: struct {
	format:             font_types.Big_Endian(u16),
	coverage_offset:    font_types.Big_Endian(font_types.Offset32),
	seq_rule_set_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Sequence_Context_Format4_Fixed_Header) <= SEQUENCE_CONTEXT_FORMAT4_MIN_SIZE)
#assert(align_of(Sequence_Context_Format4_Fixed_Header) == 1)

// SequenceContextFormat4 (ISO/IEC 14496-22:2026).
Sequence_Context_Format4 :: struct {
	data: font_types.Table_Data(Sequence_Context_Format4_Fixed_Header),
}

SEQUENCE_CONTEXT_FORMAT4_FORMAT :: u16(4)

SEQUENCE_CONTEXT_FORMAT4_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
sequence_context_format4_offset_data :: #force_inline proc(self: ^Sequence_Context_Format4) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 4
sequence_context_format4_format :: proc(self: ^Sequence_Context_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset to Coverage table, from beginning of
// SequenceContextFormat4 table
sequence_context_format4_coverage_offset :: proc(self: ^Sequence_Context_Format4) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `sequence_context_format4_coverage_offset`.
sequence_context_format4_coverage :: proc(
	self: ^Sequence_Context_Format4,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := sequence_context_format4_offset_data(self)
	return offset_resolve(sequence_context_format4_coverage_offset(self), Coverage_Table, data)
}

// Number of SequenceRuleSet tables
sequence_context_format4_seq_rule_set_count :: proc(self: ^Sequence_Context_Format4) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_rule_set_count)
}

// Array of offsets to SequenceRuleSet tables, from beginning of
// SequenceContextFormat4 table (offsets may be NULL)
sequence_context_format4_seq_rule_set_offsets :: proc(
	self: ^Sequence_Context_Format4,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)) {
	range := sequence_context_format4_seq_rule_set_offsets_byte_range(self)
	data := sequence_context_format4_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset24)), range)
	return offsets
}

// A dynamically resolving wrapper for `sequence_context_format4_seq_rule_set_offsets`.
sequence_context_format4_seq_rule_sets :: proc(
	self: ^Sequence_Context_Format4,
) -> Array_Of_Nullable_Offsets(Sequence_Rule_Set2, font_types.Offset24, struct {}) {
	data := sequence_context_format4_offset_data(self)
	offsets := sequence_context_format4_seq_rule_set_offsets(self)
	return array_of_nullable_offsets_make(Sequence_Rule_Set2, offsets, data)
}

sequence_context_format4_format_byte_range :: proc(self: ^Sequence_Context_Format4) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_context_format4_coverage_offset_byte_range :: proc(self: ^Sequence_Context_Format4) -> Range(int) {
	start := sequence_context_format4_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

sequence_context_format4_seq_rule_set_count_byte_range :: proc(self: ^Sequence_Context_Format4) -> Range(int) {
	start := sequence_context_format4_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

sequence_context_format4_seq_rule_set_offsets_byte_range :: proc(self: ^Sequence_Context_Format4) -> Range(int) {
	seq_rule_set_count := sequence_context_format4_seq_rule_set_count(self)
	start := sequence_context_format4_seq_rule_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(seq_rule_set_count)),
			size_of(font_types.Big_Endian(font_types.Nullable(font_types.Offset24))),
		),
	)
	return {start, end}
}

sequence_rule_set2_min_byte_range :: proc(self: ^Sequence_Rule_Set2) -> Range(int) {
	return {0, sequence_rule_set2_seq_rule_offsets_byte_range(self).end}
}

sequence_rule_set2_min_table_bytes :: proc(self: ^Sequence_Rule_Set2) -> []u8 {
	data, _ := font_data_slice(sequence_rule_set2_offset_data(self), sequence_rule_set2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
sequence_rule_set2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Rule_Set2 {
	table_data := table_data_read(Sequence_Rule_Set2_Fixed_Header, data, SEQUENCE_RULE_SET2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Rule_Set2_Fixed_Header :: struct {
	seq_rule_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Rule_Set2_Fixed_Header) <= SEQUENCE_RULE_SET2_MIN_SIZE)
#assert(align_of(Sequence_Rule_Set2_Fixed_Header) == 1)

// SequenceRuleSet2 (ISO/IEC 14496-22:2026).
Sequence_Rule_Set2 :: struct {
	data: font_types.Table_Data(Sequence_Rule_Set2_Fixed_Header),
}

SEQUENCE_RULE_SET2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
sequence_rule_set2_offset_data :: #force_inline proc(self: ^Sequence_Rule_Set2) -> Font_Data {
	return {self.data.data}
}

// Number of SequenceRule tables
sequence_rule_set2_seq_rule_count :: proc(self: ^Sequence_Rule_Set2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_rule_count)
}

// Array of offsets to SequenceRule tables, from beginning of the
// SequenceRuleSet2 table
sequence_rule_set2_seq_rule_offsets :: proc(
	self: ^Sequence_Rule_Set2,
) -> []font_types.Big_Endian(font_types.Offset16) {
	range := sequence_rule_set2_seq_rule_offsets_byte_range(self)
	data := sequence_rule_set2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `sequence_rule_set2_seq_rule_offsets`.
sequence_rule_set2_seq_rules :: proc(
	self: ^Sequence_Rule_Set2,
) -> Array_Of_Offsets(Sequence_Rule2, font_types.Offset16, struct {}) {
	data := sequence_rule_set2_offset_data(self)
	offsets := sequence_rule_set2_seq_rule_offsets(self)
	return array_of_offsets_make(Sequence_Rule2, offsets, data)
}

sequence_rule_set2_seq_rule_count_byte_range :: proc(self: ^Sequence_Rule_Set2) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_rule_set2_seq_rule_offsets_byte_range :: proc(self: ^Sequence_Rule_Set2) -> Range(int) {
	seq_rule_count := sequence_rule_set2_seq_rule_count(self)
	start := sequence_rule_set2_seq_rule_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_rule_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(SEQUENCE_RULE_SET2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
sequence_rule_set2_default :: proc() -> Sequence_Rule_Set2 {
	table_data, _ := font_types.table_data_make(Sequence_Rule_Set2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

sequence_rule2_min_byte_range :: proc(self: ^Sequence_Rule2) -> Range(int) {
	return {0, sequence_rule2_seq_lookup_records_byte_range(self).end}
}

sequence_rule2_min_table_bytes :: proc(self: ^Sequence_Rule2) -> []u8 {
	data, _ := font_data_slice(sequence_rule2_offset_data(self), sequence_rule2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
sequence_rule2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Rule2 {
	table_data := table_data_read(Sequence_Rule2_Fixed_Header, data, SEQUENCE_RULE2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Rule2_Fixed_Header :: struct {
	glyph_count:      font_types.Big_Endian(u16),
	seq_lookup_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Rule2_Fixed_Header) <= SEQUENCE_RULE2_MIN_SIZE)
#assert(align_of(Sequence_Rule2_Fixed_Header) == 1)

// SequenceRule2 (ISO/IEC 14496-22:2026).
Sequence_Rule2 :: struct {
	data: font_types.Table_Data(Sequence_Rule2_Fixed_Header),
}

SEQUENCE_RULE2_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
sequence_rule2_offset_data :: #force_inline proc(self: ^Sequence_Rule2) -> Font_Data {
	return {self.data.data}
}

// Number of glyphs in the input glyph sequence
sequence_rule2_glyph_count :: proc(self: ^Sequence_Rule2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Number of SequenceLookupRecords
sequence_rule2_seq_lookup_count :: proc(self: ^Sequence_Rule2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_lookup_count)
}

// Array of input glyph IDs—starting with the second glyph
sequence_rule2_input_sequence :: proc(self: ^Sequence_Rule2) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := sequence_rule2_input_sequence_byte_range(self)
	data := sequence_rule2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

// Array of Sequence lookup records
sequence_rule2_seq_lookup_records :: proc(self: ^Sequence_Rule2) -> []Sequence_Lookup_Record {
	range := sequence_rule2_seq_lookup_records_byte_range(self)
	return font_data_read_array(sequence_rule2_offset_data(self), Sequence_Lookup_Record, range) or_else nil
}

sequence_rule2_glyph_count_byte_range :: proc(self: ^Sequence_Rule2) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_rule2_seq_lookup_count_byte_range :: proc(self: ^Sequence_Rule2) -> Range(int) {
	start := sequence_rule2_glyph_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sequence_rule2_input_sequence_byte_range :: proc(self: ^Sequence_Rule2) -> Range(int) {
	glyph_count := sequence_rule2_glyph_count(self)
	start := sequence_rule2_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			transforms_subtract(glyph_count, 1),
			size_of(font_types.Big_Endian(font_types.Glyph_Id24)),
		),
	)
	return {start, end}
}

sequence_rule2_seq_lookup_records_byte_range :: proc(self: ^Sequence_Rule2) -> Range(int) {
	seq_lookup_count := sequence_rule2_seq_lookup_count(self)
	start := sequence_rule2_input_sequence_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

#assert(SEQUENCE_RULE2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
sequence_rule2_default :: proc() -> Sequence_Rule2 {
	table_data, _ := font_types.table_data_make(Sequence_Rule2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

sequence_context_format5_min_byte_range :: proc(self: ^Sequence_Context_Format5) -> Range(int) {
	return {0, sequence_context_format5_class_seq_rule_set_offsets_byte_range(self).end}
}

sequence_context_format5_min_table_bytes :: proc(self: ^Sequence_Context_Format5) -> []u8 {
	data, _ := font_data_slice(
		sequence_context_format5_offset_data(self),
		sequence_context_format5_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
sequence_context_format5_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Context_Format5 {
	table_data := table_data_read(
		Sequence_Context_Format5_Fixed_Header,
		data,
		SEQUENCE_CONTEXT_FORMAT5_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Context_Format5_Fixed_Header :: struct {
	format:                   font_types.Big_Endian(u16),
	coverage_offset:          font_types.Big_Endian(font_types.Offset32),
	class_def_offset:         font_types.Big_Endian(font_types.Offset32),
	class_seq_rule_set_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Sequence_Context_Format5_Fixed_Header) <= SEQUENCE_CONTEXT_FORMAT5_MIN_SIZE)
#assert(align_of(Sequence_Context_Format5_Fixed_Header) == 1)

// SequenceContextFormat5 (ISO/IEC 14496-22:2026).
Sequence_Context_Format5 :: struct {
	data: font_types.Table_Data(Sequence_Context_Format5_Fixed_Header),
}

SEQUENCE_CONTEXT_FORMAT5_FORMAT :: u16(5)

SEQUENCE_CONTEXT_FORMAT5_MIN_SIZE ::
	size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
sequence_context_format5_offset_data :: #force_inline proc(self: ^Sequence_Context_Format5) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 5
sequence_context_format5_format :: proc(self: ^Sequence_Context_Format5) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset to Coverage table, from beginning of
// SequenceContextFormat5 table
sequence_context_format5_coverage_offset :: proc(self: ^Sequence_Context_Format5) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `sequence_context_format5_coverage_offset`.
sequence_context_format5_coverage :: proc(
	self: ^Sequence_Context_Format5,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := sequence_context_format5_offset_data(self)
	return offset_resolve(sequence_context_format5_coverage_offset(self), Coverage_Table, data)
}

// Offset to ClassDef table, from beginning of
// SequenceContextFormat5 table
sequence_context_format5_class_def_offset :: proc(self: ^Sequence_Context_Format5) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_def_offset)
}

// Attempt to resolve `sequence_context_format5_class_def_offset`.
sequence_context_format5_class_def :: proc(self: ^Sequence_Context_Format5) -> (value: Class_Def, err: Read_Error) {
	data := sequence_context_format5_offset_data(self)
	return offset_resolve(sequence_context_format5_class_def_offset(self), Class_Def, data)
}

// Number of ClassSequenceRuleSet tables
sequence_context_format5_class_seq_rule_set_count :: proc(self: ^Sequence_Context_Format5) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_seq_rule_set_count)
}

// Array of offsets to ClassSequenceRuleSet tables, from beginning
// of SequenceContextFormat5 table (may be NULL)
sequence_context_format5_class_seq_rule_set_offsets :: proc(
	self: ^Sequence_Context_Format5,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)) {
	range := sequence_context_format5_class_seq_rule_set_offsets_byte_range(self)
	data := sequence_context_format5_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset24)), range)
	return offsets
}

// A dynamically resolving wrapper for `sequence_context_format5_class_seq_rule_set_offsets`.
sequence_context_format5_class_seq_rule_sets :: proc(
	self: ^Sequence_Context_Format5,
) -> Array_Of_Nullable_Offsets(Class_Sequence_Rule_Set2, font_types.Offset24, struct {}) {
	data := sequence_context_format5_offset_data(self)
	offsets := sequence_context_format5_class_seq_rule_set_offsets(self)
	return array_of_nullable_offsets_make(Class_Sequence_Rule_Set2, offsets, data)
}

sequence_context_format5_format_byte_range :: proc(self: ^Sequence_Context_Format5) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_context_format5_coverage_offset_byte_range :: proc(self: ^Sequence_Context_Format5) -> Range(int) {
	start := sequence_context_format5_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

sequence_context_format5_class_def_offset_byte_range :: proc(self: ^Sequence_Context_Format5) -> Range(int) {
	start := sequence_context_format5_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

sequence_context_format5_class_seq_rule_set_count_byte_range :: proc(self: ^Sequence_Context_Format5) -> Range(int) {
	start := sequence_context_format5_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

sequence_context_format5_class_seq_rule_set_offsets_byte_range :: proc(self: ^Sequence_Context_Format5) -> Range(int) {
	class_seq_rule_set_count := sequence_context_format5_class_seq_rule_set_count(self)
	start := sequence_context_format5_class_seq_rule_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(class_seq_rule_set_count)),
			size_of(font_types.Big_Endian(font_types.Nullable(font_types.Offset24))),
		),
	)
	return {start, end}
}

class_sequence_rule_set2_min_byte_range :: proc(self: ^Class_Sequence_Rule_Set2) -> Range(int) {
	return {0, class_sequence_rule_set2_class_seq_rule_offsets_byte_range(self).end}
}

class_sequence_rule_set2_min_table_bytes :: proc(self: ^Class_Sequence_Rule_Set2) -> []u8 {
	data, _ := font_data_slice(
		class_sequence_rule_set2_offset_data(self),
		class_sequence_rule_set2_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
class_sequence_rule_set2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Sequence_Rule_Set2 {
	table_data := table_data_read(
		Class_Sequence_Rule_Set2_Fixed_Header,
		data,
		CLASS_SEQUENCE_RULE_SET2_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Class_Sequence_Rule_Set2_Fixed_Header :: struct {
	class_seq_rule_count: font_types.Big_Endian(u16),
}

#assert(size_of(Class_Sequence_Rule_Set2_Fixed_Header) <= CLASS_SEQUENCE_RULE_SET2_MIN_SIZE)
#assert(align_of(Class_Sequence_Rule_Set2_Fixed_Header) == 1)

// ClassSequenceRuleSet2 (ISO/IEC 14496-22:2026).
Class_Sequence_Rule_Set2 :: struct {
	data: font_types.Table_Data(Class_Sequence_Rule_Set2_Fixed_Header),
}

CLASS_SEQUENCE_RULE_SET2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
class_sequence_rule_set2_offset_data :: #force_inline proc(self: ^Class_Sequence_Rule_Set2) -> Font_Data {
	return {self.data.data}
}

// Number of ClassSequenceRule tables
class_sequence_rule_set2_class_seq_rule_count :: proc(self: ^Class_Sequence_Rule_Set2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_seq_rule_count)
}

// Array of offsets to ClassSequenceRule tables, from beginning of
// ClassSequenceRuleSet2 table
class_sequence_rule_set2_class_seq_rule_offsets :: proc(
	self: ^Class_Sequence_Rule_Set2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := class_sequence_rule_set2_class_seq_rule_offsets_byte_range(self)
	data := class_sequence_rule_set2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `class_sequence_rule_set2_class_seq_rule_offsets`.
class_sequence_rule_set2_class_seq_rules :: proc(
	self: ^Class_Sequence_Rule_Set2,
) -> Array_Of_Offsets(Class_Sequence_Rule, font_types.Offset24, struct {}) {
	data := class_sequence_rule_set2_offset_data(self)
	offsets := class_sequence_rule_set2_class_seq_rule_offsets(self)
	return array_of_offsets_make(Class_Sequence_Rule, offsets, data)
}

class_sequence_rule_set2_class_seq_rule_count_byte_range :: proc(self: ^Class_Sequence_Rule_Set2) -> Range(int) {
	return {0, size_of(u16)}
}

class_sequence_rule_set2_class_seq_rule_offsets_byte_range :: proc(self: ^Class_Sequence_Rule_Set2) -> Range(int) {
	class_seq_rule_count := class_sequence_rule_set2_class_seq_rule_count(self)
	start := class_sequence_rule_set2_class_seq_rule_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(class_seq_rule_count),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

#assert(CLASS_SEQUENCE_RULE_SET2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
class_sequence_rule_set2_default :: proc() -> Class_Sequence_Rule_Set2 {
	table_data, _ := font_types.table_data_make(
		Class_Sequence_Rule_Set2_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

sequence_context_format6_min_byte_range :: proc(self: ^Sequence_Context_Format6) -> Range(int) {
	return {0, sequence_context_format6_seq_lookup_records_byte_range(self).end}
}

sequence_context_format6_min_table_bytes :: proc(self: ^Sequence_Context_Format6) -> []u8 {
	data, _ := font_data_slice(
		sequence_context_format6_offset_data(self),
		sequence_context_format6_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
sequence_context_format6_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Sequence_Context_Format6 {
	table_data := table_data_read(
		Sequence_Context_Format6_Fixed_Header,
		data,
		SEQUENCE_CONTEXT_FORMAT6_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Sequence_Context_Format6_Fixed_Header :: struct {
	format:           font_types.Big_Endian(u16),
	glyph_count:      font_types.Big_Endian(u16),
	seq_lookup_count: font_types.Big_Endian(u16),
}

#assert(size_of(Sequence_Context_Format6_Fixed_Header) <= SEQUENCE_CONTEXT_FORMAT6_MIN_SIZE)
#assert(align_of(Sequence_Context_Format6_Fixed_Header) == 1)

// SequenceContextFormat6 (ISO/IEC 14496-22:2026).
Sequence_Context_Format6 :: struct {
	data: font_types.Table_Data(Sequence_Context_Format6_Fixed_Header),
}

SEQUENCE_CONTEXT_FORMAT6_FORMAT :: u16(6)

SEQUENCE_CONTEXT_FORMAT6_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
sequence_context_format6_offset_data :: #force_inline proc(self: ^Sequence_Context_Format6) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 6
sequence_context_format6_format :: proc(self: ^Sequence_Context_Format6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Number of glyphs in the input sequence
sequence_context_format6_glyph_count :: proc(self: ^Sequence_Context_Format6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Number of SequenceLookupRecords
sequence_context_format6_seq_lookup_count :: proc(self: ^Sequence_Context_Format6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).seq_lookup_count)
}

// Array of offsets to Coverage tables, from beginning of
// SequenceContextFormat6 subtable
sequence_context_format6_coverage_offsets :: proc(
	self: ^Sequence_Context_Format6,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := sequence_context_format6_coverage_offsets_byte_range(self)
	data := sequence_context_format6_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `sequence_context_format6_coverage_offsets`.
sequence_context_format6_coverages :: proc(
	self: ^Sequence_Context_Format6,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset24, struct {}) {
	data := sequence_context_format6_offset_data(self)
	offsets := sequence_context_format6_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

// Array of SequenceLookupRecords
sequence_context_format6_seq_lookup_records :: proc(self: ^Sequence_Context_Format6) -> []Sequence_Lookup_Record {
	range := sequence_context_format6_seq_lookup_records_byte_range(self)
	return font_data_read_array(sequence_context_format6_offset_data(self), Sequence_Lookup_Record, range) or_else nil
}

sequence_context_format6_format_byte_range :: proc(self: ^Sequence_Context_Format6) -> Range(int) {
	return {0, size_of(u16)}
}

sequence_context_format6_glyph_count_byte_range :: proc(self: ^Sequence_Context_Format6) -> Range(int) {
	start := sequence_context_format6_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sequence_context_format6_seq_lookup_count_byte_range :: proc(self: ^Sequence_Context_Format6) -> Range(int) {
	start := sequence_context_format6_glyph_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

sequence_context_format6_coverage_offsets_byte_range :: proc(self: ^Sequence_Context_Format6) -> Range(int) {
	glyph_count := sequence_context_format6_glyph_count(self)
	start := sequence_context_format6_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Offset24))),
	)
	return {start, end}
}

sequence_context_format6_seq_lookup_records_byte_range :: proc(self: ^Sequence_Context_Format6) -> Range(int) {
	seq_lookup_count := sequence_context_format6_seq_lookup_count(self)
	start := sequence_context_format6_coverage_offsets_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

chained_sequence_context_format4_min_byte_range :: proc(self: ^Chained_Sequence_Context_Format4) -> Range(int) {
	return {0, chained_sequence_context_format4_chained_seq_rule_set_offsets_byte_range(self).end}
}

chained_sequence_context_format4_min_table_bytes :: proc(self: ^Chained_Sequence_Context_Format4) -> []u8 {
	data, _ := font_data_slice(
		chained_sequence_context_format4_offset_data(self),
		chained_sequence_context_format4_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_sequence_context_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Context_Format4 {
	table_data := table_data_read(
		Chained_Sequence_Context_Format4_Fixed_Header,
		data,
		CHAINED_SEQUENCE_CONTEXT_FORMAT4_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Context_Format4_Fixed_Header :: struct {
	format:                     font_types.Big_Endian(u16),
	coverage_offset:            font_types.Big_Endian(font_types.Offset32),
	chained_seq_rule_set_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Chained_Sequence_Context_Format4_Fixed_Header) <= CHAINED_SEQUENCE_CONTEXT_FORMAT4_MIN_SIZE)
#assert(align_of(Chained_Sequence_Context_Format4_Fixed_Header) == 1)

// ChainedSequenceContextFormat4 (ISO/IEC 14496-22:2026).
Chained_Sequence_Context_Format4 :: struct {
	data: font_types.Table_Data(Chained_Sequence_Context_Format4_Fixed_Header),
}

CHAINED_SEQUENCE_CONTEXT_FORMAT4_FORMAT :: u16(4)

CHAINED_SEQUENCE_CONTEXT_FORMAT4_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
chained_sequence_context_format4_offset_data :: #force_inline proc(
	self: ^Chained_Sequence_Context_Format4,
) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 4
chained_sequence_context_format4_format :: proc(self: ^Chained_Sequence_Context_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset to Coverage table, from beginning of
// ChainedSequenceContextFormat4 table
chained_sequence_context_format4_coverage_offset :: proc(
	self: ^Chained_Sequence_Context_Format4,
) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `chained_sequence_context_format4_coverage_offset`.
chained_sequence_context_format4_coverage :: proc(
	self: ^Chained_Sequence_Context_Format4,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := chained_sequence_context_format4_offset_data(self)
	return offset_resolve(chained_sequence_context_format4_coverage_offset(self), Coverage_Table, data)
}

// Number of ChainedSequenceRuleSet tables
chained_sequence_context_format4_chained_seq_rule_set_count :: proc(
	self: ^Chained_Sequence_Context_Format4,
) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chained_seq_rule_set_count)
}

// Array of offsets to ChainedSeqRuleSet tables, from beginning of
// ChainedSequenceContextFormat4 table (may be NULL)
chained_sequence_context_format4_chained_seq_rule_set_offsets :: proc(
	self: ^Chained_Sequence_Context_Format4,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)) {
	range := chained_sequence_context_format4_chained_seq_rule_set_offsets_byte_range(self)
	data := chained_sequence_context_format4_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset24)), range)
	return offsets
}

// A dynamically resolving wrapper for `chained_sequence_context_format4_chained_seq_rule_set_offsets`.
chained_sequence_context_format4_chained_seq_rule_sets :: proc(
	self: ^Chained_Sequence_Context_Format4,
) -> Array_Of_Nullable_Offsets(Chained_Sequence_Rule_Set2, font_types.Offset24, struct {}) {
	data := chained_sequence_context_format4_offset_data(self)
	offsets := chained_sequence_context_format4_chained_seq_rule_set_offsets(self)
	return array_of_nullable_offsets_make(Chained_Sequence_Rule_Set2, offsets, data)
}

chained_sequence_context_format4_format_byte_range :: proc(self: ^Chained_Sequence_Context_Format4) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_context_format4_coverage_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format4,
) -> Range(int) {
	start := chained_sequence_context_format4_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

chained_sequence_context_format4_chained_seq_rule_set_count_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format4,
) -> Range(int) {
	start := chained_sequence_context_format4_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

chained_sequence_context_format4_chained_seq_rule_set_offsets_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format4,
) -> Range(int) {
	chained_seq_rule_set_count := chained_sequence_context_format4_chained_seq_rule_set_count(self)
	start := chained_sequence_context_format4_chained_seq_rule_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(chained_seq_rule_set_count)),
			size_of(font_types.Big_Endian(font_types.Nullable(font_types.Offset24))),
		),
	)
	return {start, end}
}

chained_sequence_rule_set2_min_byte_range :: proc(self: ^Chained_Sequence_Rule_Set2) -> Range(int) {
	return {0, chained_sequence_rule_set2_chained_seq_rule_offsets_byte_range(self).end}
}

chained_sequence_rule_set2_min_table_bytes :: proc(self: ^Chained_Sequence_Rule_Set2) -> []u8 {
	data, _ := font_data_slice(
		chained_sequence_rule_set2_offset_data(self),
		chained_sequence_rule_set2_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_sequence_rule_set2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Rule_Set2 {
	table_data := table_data_read(
		Chained_Sequence_Rule_Set2_Fixed_Header,
		data,
		CHAINED_SEQUENCE_RULE_SET2_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Rule_Set2_Fixed_Header :: struct {
	chained_seq_rule_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Sequence_Rule_Set2_Fixed_Header) <= CHAINED_SEQUENCE_RULE_SET2_MIN_SIZE)
#assert(align_of(Chained_Sequence_Rule_Set2_Fixed_Header) == 1)

// ChainedSequenceRuleSet2 (ISO/IEC 14496-22:2026).
Chained_Sequence_Rule_Set2 :: struct {
	data: font_types.Table_Data(Chained_Sequence_Rule_Set2_Fixed_Header),
}

CHAINED_SEQUENCE_RULE_SET2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
chained_sequence_rule_set2_offset_data :: #force_inline proc(self: ^Chained_Sequence_Rule_Set2) -> Font_Data {
	return {self.data.data}
}

// Number of ChainedSequenceRule tables
chained_sequence_rule_set2_chained_seq_rule_count :: proc(self: ^Chained_Sequence_Rule_Set2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chained_seq_rule_count)
}

// Array of offsets to ChainedSequenceRule tables, from beginning
// of ChainedSequenceRuleSet2 table
chained_sequence_rule_set2_chained_seq_rule_offsets :: proc(
	self: ^Chained_Sequence_Rule_Set2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := chained_sequence_rule_set2_chained_seq_rule_offsets_byte_range(self)
	data := chained_sequence_rule_set2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `chained_sequence_rule_set2_chained_seq_rule_offsets`.
chained_sequence_rule_set2_chained_seq_rules :: proc(
	self: ^Chained_Sequence_Rule_Set2,
) -> Array_Of_Offsets(Chained_Sequence_Rule2, font_types.Offset24, struct {}) {
	data := chained_sequence_rule_set2_offset_data(self)
	offsets := chained_sequence_rule_set2_chained_seq_rule_offsets(self)
	return array_of_offsets_make(Chained_Sequence_Rule2, offsets, data)
}

chained_sequence_rule_set2_chained_seq_rule_count_byte_range :: proc(self: ^Chained_Sequence_Rule_Set2) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_rule_set2_chained_seq_rule_offsets_byte_range :: proc(
	self: ^Chained_Sequence_Rule_Set2,
) -> Range(int) {
	chained_seq_rule_count := chained_sequence_rule_set2_chained_seq_rule_count(self)
	start := chained_sequence_rule_set2_chained_seq_rule_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(chained_seq_rule_count),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

#assert(CHAINED_SEQUENCE_RULE_SET2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
chained_sequence_rule_set2_default :: proc() -> Chained_Sequence_Rule_Set2 {
	table_data, _ := font_types.table_data_make(
		Chained_Sequence_Rule_Set2_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

chained_sequence_rule2_min_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	return {0, chained_sequence_rule2_seq_lookup_records_byte_range(self).end}
}

chained_sequence_rule2_min_table_bytes :: proc(self: ^Chained_Sequence_Rule2) -> []u8 {
	data, _ := font_data_slice(chained_sequence_rule2_offset_data(self), chained_sequence_rule2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
chained_sequence_rule2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Rule2 {
	table_data := table_data_read(Chained_Sequence_Rule2_Fixed_Header, data, CHAINED_SEQUENCE_RULE2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Rule2_Fixed_Header :: struct {
	backtrack_glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Sequence_Rule2_Fixed_Header) <= CHAINED_SEQUENCE_RULE2_MIN_SIZE)
#assert(align_of(Chained_Sequence_Rule2_Fixed_Header) == 1)

// ChainedSequenceRule2 (ISO/IEC 14496-22:2026).
Chained_Sequence_Rule2 :: struct {
	data: font_types.Table_Data(Chained_Sequence_Rule2_Fixed_Header),
}

CHAINED_SEQUENCE_RULE2_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
chained_sequence_rule2_offset_data :: #force_inline proc(self: ^Chained_Sequence_Rule2) -> Font_Data {
	return {self.data.data}
}

// Number of glyphs in the backtrack sequence
chained_sequence_rule2_backtrack_glyph_count :: proc(self: ^Chained_Sequence_Rule2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backtrack_glyph_count)
}

// Array of backtrack glyph IDs
chained_sequence_rule2_backtrack_sequence :: proc(
	self: ^Chained_Sequence_Rule2,
) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := chained_sequence_rule2_backtrack_sequence_byte_range(self)
	data := chained_sequence_rule2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

// Number of glyphs in the input sequence
chained_sequence_rule2_input_glyph_count :: proc(self: ^Chained_Sequence_Rule2) -> u16 {
	range := chained_sequence_rule2_input_glyph_count_byte_range(self)
	return font_data_read_at(chained_sequence_rule2_offset_data(self), u16, range.start) or_else 0
}

// Array of input glyph IDs—start with second glyph
chained_sequence_rule2_input_sequence :: proc(
	self: ^Chained_Sequence_Rule2,
) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := chained_sequence_rule2_input_sequence_byte_range(self)
	data := chained_sequence_rule2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

// Number of glyphs in the lookahead sequence
chained_sequence_rule2_lookahead_glyph_count :: proc(self: ^Chained_Sequence_Rule2) -> u16 {
	range := chained_sequence_rule2_lookahead_glyph_count_byte_range(self)
	return font_data_read_at(chained_sequence_rule2_offset_data(self), u16, range.start) or_else 0
}

// Array of lookahead glyph IDs
chained_sequence_rule2_lookahead_sequence :: proc(
	self: ^Chained_Sequence_Rule2,
) -> []font_types.Big_Endian(font_types.Glyph_Id24) {
	range := chained_sequence_rule2_lookahead_sequence_byte_range(self)
	data := chained_sequence_rule2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Glyph_Id24), range) or_else nil
}

// Number of SequenceLookupRecords
chained_sequence_rule2_seq_lookup_count :: proc(self: ^Chained_Sequence_Rule2) -> u16 {
	range := chained_sequence_rule2_seq_lookup_count_byte_range(self)
	return font_data_read_at(chained_sequence_rule2_offset_data(self), u16, range.start) or_else 0
}

// Array of SequenceLookupRecords
chained_sequence_rule2_seq_lookup_records :: proc(self: ^Chained_Sequence_Rule2) -> []Sequence_Lookup_Record {
	range := chained_sequence_rule2_seq_lookup_records_byte_range(self)
	return font_data_read_array(chained_sequence_rule2_offset_data(self), Sequence_Lookup_Record, range) or_else nil
}

chained_sequence_rule2_backtrack_glyph_count_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_rule2_backtrack_sequence_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	backtrack_glyph_count := chained_sequence_rule2_backtrack_glyph_count(self)
	start := chained_sequence_rule2_backtrack_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(backtrack_glyph_count),
			size_of(font_types.Big_Endian(font_types.Glyph_Id24)),
		),
	)
	return {start, end}
}

chained_sequence_rule2_input_glyph_count_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	start := chained_sequence_rule2_backtrack_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_rule2_input_sequence_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	input_glyph_count := chained_sequence_rule2_input_glyph_count(self)
	start := chained_sequence_rule2_input_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			transforms_subtract(input_glyph_count, 1),
			size_of(font_types.Big_Endian(font_types.Glyph_Id24)),
		),
	)
	return {start, end}
}

chained_sequence_rule2_lookahead_glyph_count_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	start := chained_sequence_rule2_input_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_rule2_lookahead_sequence_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	lookahead_glyph_count := chained_sequence_rule2_lookahead_glyph_count(self)
	start := chained_sequence_rule2_lookahead_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(lookahead_glyph_count),
			size_of(font_types.Big_Endian(font_types.Glyph_Id24)),
		),
	)
	return {start, end}
}

chained_sequence_rule2_seq_lookup_count_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	start := chained_sequence_rule2_lookahead_sequence_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_rule2_seq_lookup_records_byte_range :: proc(self: ^Chained_Sequence_Rule2) -> Range(int) {
	seq_lookup_count := chained_sequence_rule2_seq_lookup_count(self)
	start := chained_sequence_rule2_seq_lookup_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(seq_lookup_count), size_of(Sequence_Lookup_Record)),
	)
	return {start, end}
}

#assert(CHAINED_SEQUENCE_RULE2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
chained_sequence_rule2_default :: proc() -> Chained_Sequence_Rule2 {
	table_data, _ := font_types.table_data_make(
		Chained_Sequence_Rule2_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

chained_sequence_context_format5_min_byte_range :: proc(self: ^Chained_Sequence_Context_Format5) -> Range(int) {
	return {0, chained_sequence_context_format5_chained_class_seq_rule_set_offsets_byte_range(self).end}
}

chained_sequence_context_format5_min_table_bytes :: proc(self: ^Chained_Sequence_Context_Format5) -> []u8 {
	data, _ := font_data_slice(
		chained_sequence_context_format5_offset_data(self),
		chained_sequence_context_format5_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_sequence_context_format5_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Sequence_Context_Format5 {
	table_data := table_data_read(
		Chained_Sequence_Context_Format5_Fixed_Header,
		data,
		CHAINED_SEQUENCE_CONTEXT_FORMAT5_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Sequence_Context_Format5_Fixed_Header :: struct {
	format:                           font_types.Big_Endian(u16),
	coverage_offset:                  font_types.Big_Endian(font_types.Offset32),
	backtrack_class_def_offset:       font_types.Big_Endian(font_types.Offset32),
	input_class_def_offset:           font_types.Big_Endian(font_types.Offset32),
	lookahead_class_def_offset:       font_types.Big_Endian(font_types.Offset32),
	chained_class_seq_rule_set_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Sequence_Context_Format5_Fixed_Header) <= CHAINED_SEQUENCE_CONTEXT_FORMAT5_MIN_SIZE)
#assert(align_of(Chained_Sequence_Context_Format5_Fixed_Header) == 1)

// ChainedSequenceContextFormat5 (ISO/IEC 14496-22:2026).
Chained_Sequence_Context_Format5 :: struct {
	data: font_types.Table_Data(Chained_Sequence_Context_Format5_Fixed_Header),
}

CHAINED_SEQUENCE_CONTEXT_FORMAT5_FORMAT :: u16(5)

CHAINED_SEQUENCE_CONTEXT_FORMAT5_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(u16)

// The table's data, from whose start its offsets count.
chained_sequence_context_format5_offset_data :: #force_inline proc(
	self: ^Chained_Sequence_Context_Format5,
) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 5
chained_sequence_context_format5_format :: proc(self: ^Chained_Sequence_Context_Format5) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset to Coverage table, from beginning of
// ChainedSequenceContextFormat5 table
chained_sequence_context_format5_coverage_offset :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `chained_sequence_context_format5_coverage_offset`.
chained_sequence_context_format5_coverage :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := chained_sequence_context_format5_offset_data(self)
	return offset_resolve(chained_sequence_context_format5_coverage_offset(self), Coverage_Table, data)
}

// Offset to ClassDef table containing backtrack sequence context,
// from beginning of ChainedSequenceContextFormat5 table
chained_sequence_context_format5_backtrack_class_def_offset :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backtrack_class_def_offset)
}

// Attempt to resolve `chained_sequence_context_format5_backtrack_class_def_offset`.
chained_sequence_context_format5_backtrack_class_def :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> (
	value: Class_Def,
	err: Read_Error,
) {
	data := chained_sequence_context_format5_offset_data(self)
	return offset_resolve(chained_sequence_context_format5_backtrack_class_def_offset(self), Class_Def, data)
}

// Offset to ClassDef table containing input sequence context,
// from beginning of ChainedSequenceContextFormat5 table
chained_sequence_context_format5_input_class_def_offset :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).input_class_def_offset)
}

// Attempt to resolve `chained_sequence_context_format5_input_class_def_offset`.
chained_sequence_context_format5_input_class_def :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> (
	value: Class_Def,
	err: Read_Error,
) {
	data := chained_sequence_context_format5_offset_data(self)
	return offset_resolve(chained_sequence_context_format5_input_class_def_offset(self), Class_Def, data)
}

// Offset to ClassDef table containing lookahead sequence context,
// from beginning of ChainedSequenceContextFormat5 table
chained_sequence_context_format5_lookahead_class_def_offset :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookahead_class_def_offset)
}

// Attempt to resolve `chained_sequence_context_format5_lookahead_class_def_offset`.
chained_sequence_context_format5_lookahead_class_def :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> (
	value: Class_Def,
	err: Read_Error,
) {
	data := chained_sequence_context_format5_offset_data(self)
	return offset_resolve(chained_sequence_context_format5_lookahead_class_def_offset(self), Class_Def, data)
}

// Number of ChainedClassSequenceRuleSet tables
chained_sequence_context_format5_chained_class_seq_rule_set_count :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chained_class_seq_rule_set_count)
}

// Array of offsets to ChainedClassSequenceRuleSet tables, from
// beginning of ChainedSequenceContextFormat5 table (may be NULL)
chained_sequence_context_format5_chained_class_seq_rule_set_offsets :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)) {
	range := chained_sequence_context_format5_chained_class_seq_rule_set_offsets_byte_range(self)
	data := chained_sequence_context_format5_offset_data(self)
	offsets, _ := font_data_read_array(data, font_types.Big_Endian(font_types.Nullable(font_types.Offset24)), range)
	return offsets
}

// A dynamically resolving wrapper for `chained_sequence_context_format5_chained_class_seq_rule_set_offsets`.
chained_sequence_context_format5_chained_class_seq_rule_sets :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> Array_Of_Nullable_Offsets(Chained_Class_Sequence_Rule_Set2, font_types.Offset24, struct {}) {
	data := chained_sequence_context_format5_offset_data(self)
	offsets := chained_sequence_context_format5_chained_class_seq_rule_set_offsets(self)
	return array_of_nullable_offsets_make(Chained_Class_Sequence_Rule_Set2, offsets, data)
}

chained_sequence_context_format5_format_byte_range :: proc(self: ^Chained_Sequence_Context_Format5) -> Range(int) {
	return {0, size_of(u16)}
}

chained_sequence_context_format5_coverage_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> Range(int) {
	start := chained_sequence_context_format5_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

chained_sequence_context_format5_backtrack_class_def_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> Range(int) {
	start := chained_sequence_context_format5_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

chained_sequence_context_format5_input_class_def_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> Range(int) {
	start := chained_sequence_context_format5_backtrack_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

chained_sequence_context_format5_lookahead_class_def_offset_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> Range(int) {
	start := chained_sequence_context_format5_input_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

chained_sequence_context_format5_chained_class_seq_rule_set_count_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> Range(int) {
	start := chained_sequence_context_format5_lookahead_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

chained_sequence_context_format5_chained_class_seq_rule_set_offsets_byte_range :: proc(
	self: ^Chained_Sequence_Context_Format5,
) -> Range(int) {
	chained_class_seq_rule_set_count := chained_sequence_context_format5_chained_class_seq_rule_set_count(self)
	start := chained_sequence_context_format5_chained_class_seq_rule_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(chained_class_seq_rule_set_count),
			size_of(font_types.Big_Endian(font_types.Nullable(font_types.Offset24))),
		),
	)
	return {start, end}
}

chained_class_sequence_rule_set2_min_byte_range :: proc(self: ^Chained_Class_Sequence_Rule_Set2) -> Range(int) {
	return {0, chained_class_sequence_rule_set2_chained_class_seq_rule_offsets_byte_range(self).end}
}

chained_class_sequence_rule_set2_min_table_bytes :: proc(self: ^Chained_Class_Sequence_Rule_Set2) -> []u8 {
	data, _ := font_data_slice(
		chained_class_sequence_rule_set2_offset_data(self),
		chained_class_sequence_rule_set2_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
chained_class_sequence_rule_set2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Chained_Class_Sequence_Rule_Set2 {
	table_data := table_data_read(
		Chained_Class_Sequence_Rule_Set2_Fixed_Header,
		data,
		CHAINED_CLASS_SEQUENCE_RULE_SET2_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Chained_Class_Sequence_Rule_Set2_Fixed_Header :: struct {
	chained_class_seq_rule_count: font_types.Big_Endian(u16),
}

#assert(size_of(Chained_Class_Sequence_Rule_Set2_Fixed_Header) <= CHAINED_CLASS_SEQUENCE_RULE_SET2_MIN_SIZE)
#assert(align_of(Chained_Class_Sequence_Rule_Set2_Fixed_Header) == 1)

// ChainedClassSequenceRuleSet2 (ISO/IEC 14496-22:2026).
Chained_Class_Sequence_Rule_Set2 :: struct {
	data: font_types.Table_Data(Chained_Class_Sequence_Rule_Set2_Fixed_Header),
}

CHAINED_CLASS_SEQUENCE_RULE_SET2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
chained_class_sequence_rule_set2_offset_data :: #force_inline proc(
	self: ^Chained_Class_Sequence_Rule_Set2,
) -> Font_Data {
	return {self.data.data}
}

// Number of ChainedClassSequenceRule tables
chained_class_sequence_rule_set2_chained_class_seq_rule_count :: proc(self: ^Chained_Class_Sequence_Rule_Set2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chained_class_seq_rule_count)
}

// Array of offsets to ChainedClassSequenceRule tables, from
// beginning of ChainedClassSequenceRuleSet2
chained_class_sequence_rule_set2_chained_class_seq_rule_offsets :: proc(
	self: ^Chained_Class_Sequence_Rule_Set2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := chained_class_sequence_rule_set2_chained_class_seq_rule_offsets_byte_range(self)
	data := chained_class_sequence_rule_set2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `chained_class_sequence_rule_set2_chained_class_seq_rule_offsets`.
chained_class_sequence_rule_set2_chained_class_seq_rules :: proc(
	self: ^Chained_Class_Sequence_Rule_Set2,
) -> Array_Of_Offsets(Chained_Class_Sequence_Rule, font_types.Offset24, struct {}) {
	data := chained_class_sequence_rule_set2_offset_data(self)
	offsets := chained_class_sequence_rule_set2_chained_class_seq_rule_offsets(self)
	return array_of_offsets_make(Chained_Class_Sequence_Rule, offsets, data)
}

chained_class_sequence_rule_set2_chained_class_seq_rule_count_byte_range :: proc(
	self: ^Chained_Class_Sequence_Rule_Set2,
) -> Range(int) {
	return {0, size_of(u16)}
}

chained_class_sequence_rule_set2_chained_class_seq_rule_offsets_byte_range :: proc(
	self: ^Chained_Class_Sequence_Rule_Set2,
) -> Range(int) {
	chained_class_seq_rule_count := chained_class_sequence_rule_set2_chained_class_seq_rule_count(self)
	start := chained_class_sequence_rule_set2_chained_class_seq_rule_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(chained_class_seq_rule_count),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

#assert(CHAINED_CLASS_SEQUENCE_RULE_SET2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
chained_class_sequence_rule_set2_default :: proc() -> Chained_Class_Sequence_Rule_Set2 {
	table_data, _ := font_types.table_data_make(
		Chained_Class_Sequence_Rule_Set2_Fixed_Header,
		font_data_default_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}
