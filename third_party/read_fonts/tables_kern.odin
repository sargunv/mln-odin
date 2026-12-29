package mln_third_party_read_fonts

// The kerning table.
//
// `Subtable0_Pair`, which both this table and `kerx` use, is in
// generated_kerx.odin.

import font_types "mln:third_party/font_types"

// The kerning table.
Kern :: union #no_nil {
	Ot_Kern,
	Aat_Kern,
}

// `kern`
KERN_TAG :: font_types.Tag{'k', 'e', 'r', 'n'}

// impl(TopLevelTable)
kern_tag :: proc($T: typeid) -> font_types.Tag where T == Kern {
	return KERN_TAG
}

// impl(FontRead)
kern_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Kern {
	// The Apple kern table has a 32-bit fixed version field set to
	// 1.0 while the OpenType kern table has a 16-bit version field
	// set to 0. Check the first 16-bit word to determine which
	// version of the table we should parse.
	if (font_data_read_at(data, u16, 0) or_return) == 0 {
		return font_read_read(Ot_Kern, data) or_return, nil
	}
	return font_read_read(Aat_Kern, data) or_return, nil
}

// Returns an iterator over all of the subtables in this `kern` table.
kern_subtables :: proc(self: ^Kern) -> Kern_Subtables_Iter {
	switch &table in self {
	case Ot_Kern:
		return {data = Font_Data{ot_kern_subtable_data(&table)}, n_tables = u32(ot_kern_n_tables(&table))}
	case Aat_Kern:
		return {data = Font_Data{aat_kern_subtable_data(&table)}, is_aat = true, n_tables = aat_kern_n_tables(&table)}
	}
	return {}
}

// Iterator over the subtables of a `kern` table. A copy goes on by itself.
Kern_Subtables_Iter :: struct {
	data:     Font_Data,
	is_aat:   bool,
	n_tables: u32,
}

// The next subtable, or `ok = false` at the end. A subtable that fails to
// read is yielded with its error.
kern_subtables_next :: proc(self: ^Kern_Subtables_Iter) -> (subtable: Kern_Subtable, err: Read_Error, ok: bool) {
	if self.n_tables == 0 || font_data_is_empty(self.data) {
		return
	}
	self.n_tables -= 1
	length: int
	if self.is_aat {
		length = int(font_data_read_at(self.data, u32, 0) or_else 0)
	} else if self.n_tables == 0 {
		// For OT kern tables ignore the length of the last subtable
		// and allow the subtable to extend to the end of the full
		// table. Some fonts abuse this to bypass the 16-bit limit
		// of the length field.
		//
		// This is why we don't use Var_Len_Array for this type.
		length = len(self.data.bytes)
	} else {
		length = int(font_data_read_at(self.data, u16, 2) or_else 0)
	}
	// Zero also stands for a length that can't be read.
	if length == 0 {
		return
	}
	data := font_data_take_up_to(&self.data, length) or_return
	subtable, err = font_read_read_with_args(Kern_Subtable, data, self.is_aat)
	return subtable, err, true
}

// version, length and coverage: all u16
@(private = "file")
OT_SUBTABLE_HEADER_LEN :: size_of(u16) * 3

// length: u32, coverage and tuple_index: u16
@(private = "file")
AAT_SUBTABLE_HEADER_LEN :: size_of(u32) + size_of(u16) * 2

// A subtable in the `kern` table.
Kern_Subtable :: union #no_nil {
	Ot_Subtable,
	Aat_Subtable,
}

// impl(FontRead)
kern_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	is_aat: bool,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Kern_Subtable {
	if is_aat {
		return font_read_read(Aat_Subtable, data) or_return, nil
	}
	return font_read_read(Ot_Subtable, data) or_return, nil
}

// True if the table has vertical kerning values.
kern_subtable_is_vertical :: #force_inline proc(self: ^Kern_Subtable) -> bool {
	switch &subtable in self {
	case Ot_Subtable:
		return ot_subtable_coverage(&subtable) & (1 << 0) == 0
	case Aat_Subtable:
		return aat_subtable_coverage(&subtable) & 0x8000 != 0
	}
	return false
}

// True if the table has horizontal kerning values.
kern_subtable_is_horizontal :: #force_inline proc(self: ^Kern_Subtable) -> bool {
	return !kern_subtable_is_vertical(self)
}

// True if the table has cross-stream kerning values.
//
// If text is normally written horizontally, adjustments will be
// vertical. If adjustment values are positive, the text will be
// moved up. If they are negative, the text will be moved down.
// If text is normally written vertically, adjustments will be
// horizontal. If adjustment values are positive, the text will be
// moved to the right. If they are negative, the text will be moved
// to the left.
kern_subtable_is_cross_stream :: #force_inline proc(self: ^Kern_Subtable) -> bool {
	switch &subtable in self {
	case Ot_Subtable:
		return ot_subtable_coverage(&subtable) & (1 << 2) != 0
	case Aat_Subtable:
		return aat_subtable_coverage(&subtable) & 0x4000 != 0
	}
	return false
}

// True if the table has variation kerning values.
kern_subtable_is_variable :: #force_inline proc(self: ^Kern_Subtable) -> bool {
	switch &subtable in self {
	case Ot_Subtable:
		return false
	case Aat_Subtable:
		return aat_subtable_coverage(&subtable) & 0x2000 != 0
	}
	return false
}

// True if the table is represented by a state machine.
kern_subtable_is_state_machine :: #force_inline proc(self: ^Kern_Subtable) -> bool {
	// Only format 1 is a state machine
	_, format := kern_subtable_data_and_format(self)
	return format == 1
}

// Returns an enum representing the actual subtable data.
kern_subtable_kind :: proc(self: ^Kern_Subtable) -> (kind: Kern_Subtable_Kind, err: Read_Error) {
	data, format := kern_subtable_data_and_format(self)
	_, is_aat := self^.(Aat_Subtable)
	return font_read_read_with_args(Kern_Subtable_Kind, Font_Data{data}, Kern_Subtable_Kind_Args{format, is_aat})
}

@(private = "file")
kern_subtable_data_and_format :: proc(self: ^Kern_Subtable) -> (data: []u8, format: u8) {
	switch &subtable in self {
	case Ot_Subtable:
		return ot_subtable_data(&subtable), u8((ot_subtable_coverage(&subtable) & 0xFF00) >> 8)
	case Aat_Subtable:
		return aat_subtable_data(&subtable), u8(aat_subtable_coverage(&subtable))
	}
	return nil, 0
}

// The various `kern` subtable formats.
//
// `State_Table(No_Payload)` is format 1.
Kern_Subtable_Kind :: union #no_nil {
	Kern_Subtable0,
	State_Table(No_Payload),
	Kern_Subtable2,
	Subtable3,
}

// What reading a `Kern_Subtable_Kind` takes: the subtable's format, and whether
// its header is that of an AAT table.
Kern_Subtable_Kind_Args :: struct {
	format: u8,
	is_aat: bool,
}

// impl(FontRead)
kern_subtable_kind_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Kern_Subtable_Kind_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Kern_Subtable_Kind {
	switch args.format {
	case 0:
		return font_read_read(Kern_Subtable0, data) or_return, nil
	case 1:
		return state_table_read(data) or_return, nil
	case 2:
		header_len := AAT_SUBTABLE_HEADER_LEN if args.is_aat else OT_SUBTABLE_HEADER_LEN
		return font_read_read_with_args(Kern_Subtable2, data, header_len) or_return, nil
	case 3:
		return font_read_read(Subtable3, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(args.format))
	}
}

// Returns the kerning adjustment for the given pair, or `ok = false` when
// the subtable has none.
kern_subtable0_kerning :: proc(self: ^Kern_Subtable0, left, right: font_types.Glyph_Id) -> (value: i32, ok: bool) {
	return pair_kerning(kern_subtable0_pairs(self), left, right)
}

// The type 2 `kern` subtable.
//
// Reading it takes the size of the containing subtable's header.
Kern_Subtable2 :: struct {
	data:               Font_Data,
	// Size of the header of the containing subtable.
	header_len:         int,
	// Left-hand offset table.
	left_offset_table:  Subtable2_Class_Table,
	// Right-hand offset table.
	right_offset_table: Subtable2_Class_Table,
	// Offset to kerning value array.
	array_offset:       int,
}

// impl(FontRead)
kern_subtable2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	header_len: int,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Kern_Subtable2 {
	cursor := font_data_cursor(data)
	// Skip rowWidth field
	cursor_advance_by(&cursor, size_of(u16))
	// The offsets here are from the beginning of the subtable and not
	// from the "data" section, so we need to hand parse and subtract
	// the header size.
	left_offset := cursor_read_subtable_offset(&cursor, u16, header_len) or_return
	right_offset := cursor_read_subtable_offset(&cursor, u16, header_len) or_return
	array_offset := cursor_read_subtable_offset(&cursor, u16, header_len) or_return
	left_data := require_in_bounds(font_data_split_off(data, left_offset)) or_return
	left_offset_table := font_read_read(Subtable2_Class_Table, left_data) or_return
	right_data := require_in_bounds(font_data_split_off(data, right_offset)) or_return
	right_offset_table := font_read_read(Subtable2_Class_Table, right_data) or_return
	return {
			data = data,
			header_len = header_len,
			left_offset_table = left_offset_table,
			right_offset_table = right_offset_table,
			array_offset = array_offset,
		},
		nil
}

// Returns the kerning adjustment for the given pair, or `ok = false` when
// the subtable has none.
kern_subtable2_kerning :: proc(self: ^Kern_Subtable2, left, right: font_types.Glyph_Id) -> (value: i32, ok: bool) {
	// "The left-hand class values are stored pre-multiplied by the number
	// of bytes in one row and offset by the offset of the array from the
	// start of the subtable."
	left_offset := int(subtable2_class_table_value(&self.left_offset_table, left) or_else 0) - self.header_len
	// Make sure that the left offset is greater than the array base
	// See <https://github.com/harfbuzz/harfbuzz/blob/6fb10ded54e4640f75f829acb754b05da5c26362/src/hb-aat-layout-common.hh#L1121>
	if left_offset < 0 || left_offset < self.array_offset {
		return
	}
	// "The right-hand class values are stored pre-multiplied by the number
	// of bytes in a single kerning value (i.e., two)"
	right_offset := int(subtable2_class_table_value(&self.right_offset_table, right) or_else 0)
	// Both offsets come from u16 values, so the sum cannot overflow.
	kerning, err := font_data_read_at(self.data, i16, left_offset + right_offset)
	return i32(kerning), err == nil
}

// The offset of `glyph_id`'s class, or `ok = false` when the table does
// not cover it.
@(private = "file")
subtable2_class_table_value :: proc(
	self: ^Subtable2_Class_Table,
	glyph_id: font_types.Glyph_Id,
) -> (
	value: u16,
	ok: bool,
) {
	raw := u32(glyph_id)
	if raw > u32(max(u16)) {
		return 0, false
	}
	glyph_id := u16(raw)
	first_glyph := u16(subtable2_class_table_first_glyph(self))
	if glyph_id < first_glyph {
		return 0, false
	}
	index := glyph_id - first_glyph
	offsets := subtable2_class_table_offsets(self)
	if int(index) >= len(offsets) {
		return 0, false
	}
	return font_types.big_endian_get(offsets[index]), true
}

// Returns the kerning adjustment for the given pair, or `ok = false` when
// the subtable has none.
subtable3_kerning :: proc(self: ^Subtable3, left, right: font_types.Glyph_Id) -> (value: i32, ok: bool) {
	left_classes := subtable3_left_class(self)
	left_ix := int(left)
	if left_ix >= len(left_classes) {
		return 0, false
	}
	left_class := int(left_classes[left_ix])
	right_classes := subtable3_right_class(self)
	right_ix := int(right)
	if right_ix >= len(right_classes) {
		return 0, false
	}
	right_class := int(right_classes[right_ix])
	kern_index := subtable3_kern_index(self)
	kern_ix := left_class * int(subtable3_right_class_count(self)) + right_class
	if kern_ix >= len(kern_index) {
		return 0, false
	}
	index := int(kern_index[kern_ix])
	kern_value := subtable3_kern_value(self)
	if index >= len(kern_value) {
		return 0, false
	}
	return i32(font_types.big_endian_get(kern_value[index])), true
}
