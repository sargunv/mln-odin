package mln_third_party_read_fonts

// The [mort (Glyph Metamorphosis)](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6mort.html) table.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// impl(VarSize)
mort_chain_read_len_at :: proc($T: typeid, data: Font_Data, pos: int) -> (len_: int, ok: bool) where T == Mort_Chain {
	at, overflow := intrinsics.overflow_add(pos, size_of(u32))
	if overflow {
		return
	}
	size, err := font_data_read_at(data, u32, at)
	return int(size), err == nil
}

// impl(VarSize)
mort_subtable_read_len_at :: proc(
	$T: typeid,
	data: Font_Data,
	pos: int,
) -> (
	len_: int,
	ok: bool,
) where T ==
	Mort_Subtable {
	size, err := font_data_read_at(data, u16, pos)
	return int(size), err == nil
}

// If true, this subtable will process glyphs in logical order.
mort_subtable_is_logical :: #force_inline proc(self: ^Mort_Subtable) -> bool {
	return mort_subtable_coverage(self) & 0x1000 != 0
}

// If true, this subtable applies to horizontal and vertical text.
mort_subtable_is_all_directions :: #force_inline proc(self: ^Mort_Subtable) -> bool {
	return mort_subtable_coverage(self) & 0x2000 != 0
}

// If true, this subtable processes glyphs in descending order.
mort_subtable_is_backwards :: #force_inline proc(self: ^Mort_Subtable) -> bool {
	return mort_subtable_coverage(self) & 0x4000 != 0
}

// If true, this subtable applies only to vertical text.
mort_subtable_is_vertical :: #force_inline proc(self: ^Mort_Subtable) -> bool {
	return mort_subtable_coverage(self) & 0x8000 != 0
}

// Returns the format-specific subtable data.
mort_subtable_kind :: proc(self: ^Mort_Subtable) -> (kind: Mort_Subtable_Kind, err: Read_Error) {
	return font_read_read_with_args(
		Mort_Subtable_Kind,
		Font_Data{mort_subtable_data(self)},
		mort_subtable_coverage(self),
	)
}

// The various `mort` subtable formats.
//
// Rearrangement is a `State_Table(No_Payload)` and NonContextual a
// `Lookup_U16`.
Mort_Subtable_Kind :: union #no_nil {
	State_Table(No_Payload),
	Mort_Contextual_Subtable,
	Mort_Ligature_Subtable,
	Lookup_U16,
	Mort_Insertion_Subtable,
}

// impl(FontRead)
mort_subtable_kind_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	coverage: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mort_Subtable_Kind {
	switch format := coverage & 0xFF; format {
	case 0:
		return state_table_read(data) or_return, nil
	case 1:
		return font_read_read(Mort_Contextual_Subtable, data) or_return, nil
	case 2:
		return font_read_read(Mort_Ligature_Subtable, data) or_return, nil
	case 4:
		return font_read_read(Lookup_U16, data) or_return, nil
	case 5:
		return font_read_read(Mort_Insertion_Subtable, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

// Pre-resolved description of a `mort` subtable's layout, which borrows
// nothing.
Mort_Subtable_Parts :: struct {
	// Low byte of coverage: the subtable format (0/1/2/4/5).
	format: u8,
	state:  Legacy_State_Table_Parts,
	// Format-dependent offsets following the state-table header.
	extra:  [3]u16,
}

// Captures the offsets needed to rebuild this subtable kind from the same data.
mort_subtable_kind_parts :: proc(data: Font_Data, coverage: u16) -> (parts: Mort_Subtable_Parts, err: Read_Error) {
	parts.format = u8(coverage & 0xFF)
	if parts.format == 4 {
		return parts, nil
	}
	parts.state = legacy_state_table_parts_read(data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, STATE_TABLE_HEADER_LEN)
	switch parts.format {
	case 1, 5:
		parts.extra[0] = cursor_read(&cursor, u16) or_return
	case 2:
		parts.extra[0] = cursor_read(&cursor, u16) or_return
		parts.extra[1] = cursor_read(&cursor, u16) or_return
		parts.extra[2] = cursor_read(&cursor, u16) or_return
	}
	return parts, nil
}

// Rebuilds a subtable kind from data and previously captured offsets.
mort_subtable_kind_from_parts :: #force_inline proc(
	data: Font_Data,
	parts: ^Mort_Subtable_Parts,
) -> (
	kind: Mort_Subtable_Kind,
	err: Read_Error,
) {
	switch parts.format {
	case 0:
		return state_table_from_parts(No_Payload, data, &parts.state) or_return, nil
	case 1:
		state_table := state_table_from_parts(Mort_Contextual_Entry_Data, data, &parts.state) or_return
		return Mort_Contextual_Subtable{state_table = state_table, data = data}, nil
	case 2:
		state_table := state_table_from_parts(No_Payload, data, &parts.state) or_return
		return Mort_Ligature_Subtable{state_table = state_table, data = data}, nil
	case 4:
		return font_read_read(Lookup_U16, data) or_return, nil
	case 5:
		state_table := state_table_from_parts(Mort_Insertion_Entry_Data, data, &parts.state) or_return
		glyphs := safe_read_array_to_end(
			data,
			font_types.Big_Endian(font_types.Glyph_Id16),
			int(parts.extra[0]),
		) or_return
		return Mort_Insertion_Subtable{state_table = state_table, glyphs = glyphs}, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(parts.format))
	}
}

// Contextual glyph substitution subtable.
Mort_Contextual_Subtable :: struct {
	state_table: State_Table(Mort_Contextual_Entry_Data),
	data:        Font_Data,
}

// Resolves a legacy signed word offset for the specified glyph.
mort_contextual_subtable_substitution :: proc(
	self: ^Mort_Contextual_Subtable,
	offset: i16,
	glyph: font_types.Glyph_Id16,
) -> (
	substitute: font_types.Glyph_Id16,
	err: Read_Error,
) {
	word, add_overflow := intrinsics.overflow_add(i32(offset), i32(u16(glyph)))
	if add_overflow || word < 0 {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	byte, mul_overflow := intrinsics.overflow_mul(int(word), size_of(u16))
	if mul_overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return font_data_read_at(self.data, font_types.Glyph_Id16, byte)
}

// impl(FontRead)
mort_contextual_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mort_Contextual_Subtable {
	state_table := font_read_read(State_Table(Mort_Contextual_Entry_Data), data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, STATE_TABLE_HEADER_LEN)
	_ = cursor_read(&cursor, u16) or_return
	return {state_table = state_table, data = data}, nil
}

// Ligature glyph substitution subtable.
Mort_Ligature_Subtable :: struct {
	state_table: State_Table(No_Payload),
	data:        Font_Data,
}

// Reads an action at an absolute byte offset from the subtable start.
mort_ligature_subtable_ligature_action :: proc(
	self: ^Mort_Ligature_Subtable,
	offset: int,
) -> (
	action: u32,
	err: Read_Error,
) {
	return font_data_read_at(self.data, u32, offset)
}

// Reads a component at an absolute word offset from the subtable start.
mort_ligature_subtable_component :: proc(
	self: ^Mort_Ligature_Subtable,
	offset: i32,
) -> (
	component: u16,
	err: Read_Error,
) {
	if offset < 0 {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	byte, overflow := intrinsics.overflow_mul(int(offset), size_of(u16))
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	return font_data_read_at(self.data, u16, byte)
}

// Reads a ligature glyph at an absolute byte offset from the subtable start.
mort_ligature_subtable_ligature :: proc(
	self: ^Mort_Ligature_Subtable,
	offset: int,
) -> (
	ligature: font_types.Glyph_Id16,
	err: Read_Error,
) {
	return font_data_read_at(self.data, font_types.Glyph_Id16, offset)
}

// impl(FontRead)
mort_ligature_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mort_Ligature_Subtable {
	state_table := state_table_read(data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, STATE_TABLE_HEADER_LEN)
	_ = cursor_read(&cursor, u16) or_return
	_ = cursor_read(&cursor, u16) or_return
	_ = cursor_read(&cursor, u16) or_return
	return {state_table = state_table, data = data}, nil
}

// Insertion glyph substitution subtable.
Mort_Insertion_Subtable :: struct {
	state_table: State_Table(Mort_Insertion_Entry_Data),
	glyphs:      []font_types.Big_Endian(font_types.Glyph_Id16), // Borrowed: valid until the font data is freed.
}

// impl(FontRead)
mort_insertion_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mort_Insertion_Subtable {
	state_table := font_read_read(State_Table(Mort_Insertion_Entry_Data), data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, STATE_TABLE_HEADER_LEN)
	glyphs_offset := int(cursor_read(&cursor, u16) or_return)
	glyphs := safe_read_array_to_end(data, font_types.Big_Endian(font_types.Glyph_Id16), glyphs_offset) or_return
	return {state_table = state_table, glyphs = glyphs}, nil
}
