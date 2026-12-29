package mln_third_party_read_fonts

// the [GPOS] table
//
// [GPOS]: https://docs.microsoft.com/en-us/typography/opentype/spec/gpos
//
// The tables themselves are in generated_gpos.odin and generated_gpos_2.odin,
// and value records in tables_value_record.odin.

import font_types "mln:third_party/font_types"

// The offset to the script list, original or extended.
@(private)
gpos_selected_script_list_offset :: proc(self: ^Gpos) -> (value: Header_Offset, err: Read_Error) {
	return gpos_select_offset(self, gpos_script_list_offset(self), gpos_script_list2_offset(self))
}

// The offset to the feature list, original or extended.
@(private)
gpos_selected_feature_list_offset :: proc(self: ^Gpos) -> (value: Header_Offset, err: Read_Error) {
	return gpos_select_offset(self, gpos_feature_list_offset(self), gpos_feature_list2_offset(self))
}

// The offset to the lookup list, original or extended.
@(private)
gpos_selected_lookup_list_offset :: proc(self: ^Gpos) -> (value: Header_Offset, err: Read_Error) {
	return gpos_select_offset(self, gpos_lookup_list_offset(self), gpos_lookup_list2_offset(self))
}

@(private = "file")
gpos_select_offset :: proc(
	self: ^Gpos,
	original: font_types.Nullable(font_types.Offset16),
	extended: font_types.Nullable(font_types.Offset32),
	extended_ok: bool,
) -> (
	value: Header_Offset,
	err: Read_Error,
) {
	return header_offset_select(
		original,
		extended if extended_ok else nil,
		font_types.major_minor_compatible_tuple2(gpos_version(self), 1, 2),
	)
}

// Resolves the table, preferring the 32-bit offset when it is nonzero.
gpos_script_list :: proc(self: ^Gpos) -> (value: Script_List, err: Read_Error) {
	offset := gpos_selected_script_list_offset(self) or_return
	return offset_resolve(header_offset_offset(offset), Script_List, gpos_offset_data(self))
}

// Resolves the original 16-bit offset without applying precedence.
//
// `ok` is false for a null offset.
gpos_original_script_list :: proc(self: ^Gpos) -> (value: Script_List, err: Read_Error, ok: bool) {
	return nullable_resolve(gpos_script_list_offset(self), Script_List, gpos_offset_data(self))
}

// Resolves the table, preferring the 32-bit offset when it is nonzero.
gpos_feature_list :: proc(self: ^Gpos) -> (value: Feature_List, err: Read_Error) {
	offset := gpos_selected_feature_list_offset(self) or_return
	return offset_resolve(header_offset_offset(offset), Feature_List, gpos_offset_data(self))
}

// Resolves the original 16-bit offset without applying precedence.
//
// `ok` is false for a null offset.
gpos_original_feature_list :: proc(self: ^Gpos) -> (value: Feature_List, err: Read_Error, ok: bool) {
	return nullable_resolve(gpos_feature_list_offset(self), Feature_List, gpos_offset_data(self))
}

// Resolves the lookup list, preferring LookupList2 when its offset is nonzero.
gpos_lookup_list :: proc(self: ^Gpos) -> (value: Position_Lookup_List, err: Read_Error) {
	data := gpos_offset_data(self)
	switch offset in gpos_selected_lookup_list_offset(self) or_return {
	case Header_Offset_Original:
		return offset_resolve(font_types.Offset32(offset), Lookup_List, data)
	case Header_Offset_Extended:
		return offset_resolve(font_types.Offset32(offset), Lookup_List2, data)
	}
	return
}

// Resolves the original 16-bit lookup-list offset.
//
// `ok` is false for a null offset.
gpos_original_lookup_list :: proc(self: ^Gpos) -> (value: Original_Position_Lookup_List, err: Read_Error, ok: bool) {
	return nullable_resolve(gpos_lookup_list_offset(self), Original_Position_Lookup_List, gpos_offset_data(self))
}

// The GPOS lookup list selected by the header.
//
// Its lookups are `Position_Lookup`s: `selected_lookup_list_lookups(&list,
// Position_Lookup)`.
Position_Lookup_List :: Selected_Lookup_List

// A lookup list with the original 16-bit offsets.
Original_Position_Lookup_List :: Lookup_List

// A lookup list with 32-bit offsets.
Position_Lookup_List2 :: Lookup_List2

// A GPOS sequence context.
Position_Sequence_Context :: Sequence_Context

// A GPOS chained sequence context.
Position_Chain_Context :: Chained_Sequence_Context

// Attempt to resolve the `Device` or `VariationIndex` table for the
// x_coordinate, if present
//
// `ok` is false unless the anchor is a format 3 anchor with a non-null offset.
anchor_table_x_device :: proc(self: ^Anchor_Table) -> (value: Device_Or_Variation_Index, err: Read_Error, ok: bool) {
	#partial switch &inner in self {
	case Anchor_Format3:
		return anchor_format3_x_device(&inner)
	}
	return {}, nil, false
}

// Attempt to resolve the `Device` or `VariationIndex` table for the
// y_coordinate, if present
//
// `ok` is false unless the anchor is a format 3 anchor with a non-null offset.
anchor_table_y_device :: proc(self: ^Anchor_Table) -> (value: Device_Or_Variation_Index, err: Read_Error, ok: bool) {
	#partial switch &inner in self {
	case Anchor_Format3:
		return anchor_format3_y_device(&inner)
	}
	return {}, nil, false
}

position_lookup_lookup_flag :: proc(self: ^Position_Lookup) -> Lookup_Flag {
	inner := position_lookup_of_unit_type(self)
	return layout_lookup_lookup_flag(&inner)
}

// Different enumerations for GSUB and GPOS
position_lookup_lookup_type :: proc(self: ^Position_Lookup) -> u16 {
	inner := position_lookup_of_unit_type(self)
	return layout_lookup_lookup_type(&inner)
}

position_lookup_mark_filtering_set :: proc(self: ^Position_Lookup) -> (set: u16, ok: bool) {
	inner := position_lookup_of_unit_type(self)
	return layout_lookup_mark_filtering_set(&inner)
}

// Returns the pair value record for `second_glyph`, using a binary search.
//
// Pair value records are ordered by second glyph, and are located rather
// than read, so this reads only the glyph id of each probed record.
//
// Extends the generated pair value records with a binary search.
pair_set_find_pair_value_record :: proc(
	self: ^Pair_Set,
	second_glyph: font_types.Glyph_Id16,
) -> (
	record: Pair_Value_Record,
	ok: bool,
) {
	records := pair_set_pair_value_records(self)
	lo, hi := 0, records.len
	for lo < hi {
		// deliberately not a widening midpoint; these values are bounded by
		// a u16 count
		mid := (lo + hi) / 2
		found, err := computed_array_get(&records, mid)
		if err != nil {
			return {}, false
		}
		probe := pair_value_record_second_glyph(found)
		switch {
		case probe < second_glyph:
			lo = mid + 1
		case probe > second_glyph:
			hi = mid
		case:
			return found, true
		}
	}
	return {}, false
}

// The two-dimensional array of value records in a `Pair_Pos_Format2`, located
// but not read.
//
// The class counts, value formats and record stride are read once when this is
// built, so addressing a record afterwards is pure arithmetic. Callers walking
// many class pairs should build this once and reuse it rather than going
// through `pair_pos_format2_value_record_refs`, which rebuilds it every call.
Class_Value_Records :: struct {
	data:         Font_Data,
	start:        u32,
	record_size:  u32,
	format1_len:  u32,
	class1_count: u16,
	class2_count: u16,
	format1:      Value_Format,
	format2:      Value_Format,
}

// Returns the pair of value records for the given classes.
//
// Returns `ok = false` if either class is out of range.
class_value_records_get :: #force_inline proc(
	self: Class_Value_Records,
	class1: u16,
	class2: u16,
) -> (
	records: [2]Value_Record,
	ok: bool,
) {
	if class1 >= self.class1_count || class2 >= self.class2_count {
		return {}, false
	}
	// Compute an offset into the 2D array of positioning records. Every
	// term is bounded by a u16 count times a u16-derived stride, so this
	// cannot overflow int on any supported target.
	record_offset :=
		int(self.start) +
		int(class1) * int(self.record_size) * int(self.class2_count) +
		int(class2) * int(self.record_size)
	return [2]Value_Record {
			value_record_make(self.data, record_offset, self.format1),
			value_record_make(self.data, record_offset + int(self.format1_len), self.format2),
		},
		true
}

// Returns the two-dimensional array of class value records, located but
// not read.
pair_pos_format2_class_value_records :: proc(self: ^Pair_Pos_Format2) -> Class_Value_Records {
	format1 := pair_pos_format2_value_format1(self)
	format2 := pair_pos_format2_value_format2(self)
	format1_len := value_format_record_byte_len(format1)
	return {
		data = pair_pos_format2_offset_data(self),
		start = u32(pair_pos_format2_class1_records_byte_range(self).start),
		record_size = u32(format1_len + value_format_record_byte_len(format2)),
		format1_len = u32(format1_len),
		class1_count = pair_pos_format2_class1_count(self),
		class2_count = pair_pos_format2_class2_count(self),
		format1 = format1,
		format2 = format2,
	}
}

// Returns the pair of value records for the given classes, located but
// not read.
//
// Returns `ok = false` if either class is out of range. When reading more
// than one class pair, prefer `pair_pos_format2_class_value_records`,
// which reads the table's counts and formats only once.
pair_pos_format2_value_record_refs :: #force_inline proc(
	self: ^Pair_Pos_Format2,
	class1: u16,
	class2: u16,
) -> (
	records: [2]Value_Record,
	ok: bool,
) {
	return class_value_records_get(pair_pos_format2_class_value_records(self), class1, class2)
}

// Returns the two-dimensional array of class value records, located but
// not read.
pair_pos_format4_class_value_records :: proc(self: ^Pair_Pos_Format4) -> Class_Value_Records {
	format1 := pair_pos_format4_value_format1(self)
	format2 := pair_pos_format4_value_format2(self)
	format1_len := value_format_record_byte_len(format1)
	return {
		data = pair_pos_format4_offset_data(self),
		start = u32(pair_pos_format4_class1_records_byte_range(self).start),
		record_size = u32(format1_len + value_format_record_byte_len(format2)),
		format1_len = u32(format1_len),
		class1_count = pair_pos_format4_class1_count(self),
		class2_count = pair_pos_format4_class2_count(self),
		format1 = format1,
		format2 = format2,
	}
}

// Returns the pair of value records for the given classes, located but
// not read.
//
// Returns `ok = false` if either class is out of range. When reading more
// than one class pair, prefer `pair_pos_format4_class_value_records`,
// which reads the table's counts and formats only once.
pair_pos_format4_value_record_refs :: #force_inline proc(
	self: ^Pair_Pos_Format4,
	class1: u16,
	class2: u16,
) -> (
	records: [2]Value_Record,
	ok: bool,
) {
	return class_value_records_get(pair_pos_format4_class_value_records(self), class1, class2)
}
