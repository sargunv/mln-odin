package mln_third_party_read_fonts

// The [morx (Extended Glyph Metamorphosis)](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6morx.html) table.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// impl(VarSize)
morx_chain_read_len_at :: proc($T: typeid, data: Font_Data, pos: int) -> (len_: int, ok: bool) where T == Morx_Chain {
	// Size in a chain is second field beyond 4 byte `defaultFlags`
	at, overflow := intrinsics.overflow_add(pos, size_of(u32))
	if overflow {
		return
	}
	size, err := font_data_read_at(data, u32, at)
	return int(size), err == nil
}

// impl(VarSize)
morx_subtable_read_len_at :: proc(
	$T: typeid,
	data: Font_Data,
	pos: int,
) -> (
	len_: int,
	ok: bool,
) where T ==
	Morx_Subtable {
	// The default implementation assumes that the length field itself
	// is not included in the total size which is not true of this
	// table.
	size, err := font_data_read_at(data, u32, pos)
	return int(size), err == nil
}

// If true, this subtable will process glyphs in logical order (or reverse
// logical order, depending on the value of bit 0x80000000).
morx_subtable_is_logical :: #force_inline proc(self: ^Morx_Subtable) -> bool {
	return morx_subtable_coverage(self) & 0x10000000 != 0
}

// If true, this subtable will be applied to both horizontal and vertical
// text (i.e. the state of bit 0x80000000 is ignored).
morx_subtable_is_all_directions :: #force_inline proc(self: ^Morx_Subtable) -> bool {
	return morx_subtable_coverage(self) & 0x20000000 != 0
}

// If true, this subtable will process glyphs in descending order.
// Otherwise, it will process the glyphs in ascending order.
morx_subtable_is_backwards :: #force_inline proc(self: ^Morx_Subtable) -> bool {
	return morx_subtable_coverage(self) & 0x40000000 != 0
}

// If true, this subtable will only be applied to vertical text.
// Otherwise, this subtable will only be applied to horizontal
// text.
morx_subtable_is_vertical :: #force_inline proc(self: ^Morx_Subtable) -> bool {
	return morx_subtable_coverage(self) & 0x80000000 != 0
}

// Returns an enum representing the actual subtable data.
morx_subtable_kind :: proc(self: ^Morx_Subtable) -> (kind: Morx_Subtable_Kind, err: Read_Error) {
	return font_read_read_with_args(
		Morx_Subtable_Kind,
		Font_Data{morx_subtable_data(self)},
		morx_subtable_coverage(self),
	)
}

// The various `morx` subtable formats.
//
// Rearrangement is an `Extended_State_Table(No_Payload)` and
// NonContextual a `Lookup_U16`.
Morx_Subtable_Kind :: union #no_nil {
	Extended_State_Table(No_Payload),
	Morx_Contextual_Subtable,
	Morx_Ligature_Subtable,
	Lookup_U16,
	Morx_Insertion_Subtable,
}

// impl(FontRead)
morx_subtable_kind_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	coverage: u32,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Morx_Subtable_Kind {
	// Format is low byte of coverage
	switch format := coverage & 0xFF; format {
	case 0:
		return font_read_read(Extended_State_Table(No_Payload), data) or_return, nil
	case 1:
		return font_read_read(Morx_Contextual_Subtable, data) or_return, nil
	case 2:
		return font_read_read(Morx_Ligature_Subtable, data) or_return, nil
	// 3 is reserved
	case 4:
		return font_read_read(Lookup_U16, data) or_return, nil
	case 5:
		return font_read_read(Morx_Insertion_Subtable, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

// Pre-resolved description of a `morx` subtable's layout, which borrows
// nothing: captured once with `morx_subtable_kind_parts` and replayed cheaply
// with `morx_subtable_kind_from_parts` to avoid re-reading headers on every
// application.
Morx_Subtable_Parts :: struct {
	// Low byte of coverage: the subtable format (0/1/2/4/5).
	format: u8,
	state:  State_Table_Parts,
	// Format-dependent extra offsets read after the state table header:
	// contextual: [lookups_offset, 0, 0]; ligature: [lig_action, component,
	// ligature]; insertion: [glyphs_offset, 0, 0]; others unused.
	extra:  [3]u32,
}

// Captures the offsets needed to rebuild this subtable kind from the
// same data with `morx_subtable_kind_from_parts`.
morx_subtable_kind_parts :: proc(data: Font_Data, coverage: u32) -> (parts: Morx_Subtable_Parts, err: Read_Error) {
	parts.format = u8(coverage & 0xFF)
	if parts.format == 4 {
		// Non-contextual: a bare lookup table, no state header.
		return parts, nil
	}
	parts.state = state_table_parts_read(data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, EXTENDED_STATE_TABLE_HEADER_LEN)
	switch parts.format {
	case 1, 5:
		parts.extra[0] = cursor_read(&cursor, u32) or_return
	case 2:
		parts.extra[0] = cursor_read(&cursor, u32) or_return
		parts.extra[1] = cursor_read(&cursor, u32) or_return
		parts.extra[2] = cursor_read(&cursor, u32) or_return
	}
	return parts, nil
}

// Rebuilds the subtable kind from `data` and offsets previously
// captured with `morx_subtable_kind_parts` on the same data.
morx_subtable_kind_from_parts :: #force_inline proc(
	data: Font_Data,
	parts: ^Morx_Subtable_Parts,
) -> (
	kind: Morx_Subtable_Kind,
	err: Read_Error,
) {
	switch parts.format {
	case 0:
		return extended_state_table_from_parts(No_Payload, data, &parts.state) or_return, nil
	case 1:
		state_table := extended_state_table_from_parts(Morx_Contextual_Entry_Data, data, &parts.state) or_return
		range := Range(int){int(parts.extra[0]), len(data.bytes)}
		offsets_data := Font_Data{font_data_read_array(data, u8, range) or_return}
		raw_offsets := safe_read_array_to_end(offsets_data, font_types.Big_Endian(font_types.Offset32), 0) or_return
		return Morx_Contextual_Subtable {
				state_table = state_table,
				lookup_offsets = raw_offsets,
				lookup_data = offsets_data,
			},
			nil
	case 2:
		state_table := extended_state_table_from_parts(font_types.Big_Endian(u16), data, &parts.state) or_return
		ligature_actions := safe_read_array_to_end(data, font_types.Big_Endian(u32), int(parts.extra[0])) or_return
		components := safe_read_array_to_end(data, font_types.Big_Endian(u16), int(parts.extra[1])) or_return
		ligatures := safe_read_array_to_end(
			data,
			font_types.Big_Endian(font_types.Glyph_Id16),
			int(parts.extra[2]),
		) or_return
		return Morx_Ligature_Subtable {
				state_table = state_table,
				ligature_actions = ligature_actions,
				components = components,
				ligatures = ligatures,
			},
			nil
	case 4:
		return font_read_read(Lookup_U16, data) or_return, nil
	case 5:
		state_table := extended_state_table_from_parts(Morx_Insertion_Entry_Data, data, &parts.state) or_return
		glyphs := safe_read_array_to_end(
			data,
			font_types.Big_Endian(font_types.Glyph_Id16),
			int(parts.extra[0]),
		) or_return
		return Morx_Insertion_Subtable{state_table = state_table, glyphs = glyphs}, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(parts.format))
	}
}

// Contextual glyph substitution subtable.
Morx_Contextual_Subtable :: struct {
	state_table:    Extended_State_Table(Morx_Contextual_Entry_Data),
	// The lookups' offsets from the start of `lookup_data`.
	lookup_offsets: []font_types.Big_Endian(font_types.Offset32), // Borrowed: valid until the font data is freed.
	lookup_data:    Font_Data,
}

// Returns the substitution lookup at `index`, as selected by an action
// in the state table, or `ok = false` if it can't be read.
morx_contextual_subtable_lookup :: proc(
	self: ^Morx_Contextual_Subtable,
	index: int,
) -> (
	lookup: Lookup_U16,
	ok: bool,
) {
	if index < 0 || index >= len(self.lookup_offsets) {
		return
	}
	offset := font_types.big_endian_get(self.lookup_offsets[index])
	value, err := offset_resolve(offset, Lookup_U16, self.lookup_data)
	if err != nil {
		return
	}
	return value, true
}

// impl(FontRead)
morx_contextual_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Morx_Contextual_Subtable {
	state_table := font_read_read(Extended_State_Table(Morx_Contextual_Entry_Data), data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, EXTENDED_STATE_TABLE_HEADER_LEN)
	range := Range(int){int(cursor_read(&cursor, u32) or_return), len(data.bytes)}
	offsets_data := Font_Data{font_data_read_array(data, u8, range) or_return}
	raw_offsets := safe_read_array_to_end(offsets_data, font_types.Big_Endian(font_types.Offset32), 0) or_return
	return {state_table = state_table, lookup_offsets = raw_offsets, lookup_data = offsets_data}, nil
}

// Ligature glyph substitution subtable.
Morx_Ligature_Subtable :: struct {
	state_table:      Extended_State_Table(font_types.Big_Endian(u16)),
	// Contains the set of ligature stack actions, one for each state.
	ligature_actions: []font_types.Big_Endian(u32), // Borrowed: valid until the font data is freed.
	// Array of component indices which are summed to determine the index
	// of the final ligature glyph.
	components:       []font_types.Big_Endian(u16), // Borrowed: valid until the font data is freed.
	// Output ligature glyphs.
	ligatures:        []font_types.Big_Endian(font_types.Glyph_Id16), // Borrowed: valid until the font data is freed.
}

// impl(FontRead)
morx_ligature_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Morx_Ligature_Subtable {
	state_table := font_read_read(Extended_State_Table(font_types.Big_Endian(u16)), data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, EXTENDED_STATE_TABLE_HEADER_LEN)
	// None of these arrays have associated sizes, so we just read until
	// the end of the data.
	lig_action_offset := int(cursor_read(&cursor, u32) or_return)
	component_offset := int(cursor_read(&cursor, u32) or_return)
	ligature_offset := int(cursor_read(&cursor, u32) or_return)
	ligature_actions := safe_read_array_to_end(data, font_types.Big_Endian(u32), lig_action_offset) or_return
	components := safe_read_array_to_end(data, font_types.Big_Endian(u16), component_offset) or_return
	ligatures := safe_read_array_to_end(data, font_types.Big_Endian(font_types.Glyph_Id16), ligature_offset) or_return
	return {
			state_table = state_table,
			ligature_actions = ligature_actions,
			components = components,
			ligatures = ligatures,
		},
		nil
}

// Insertion glyph substitution subtable.
Morx_Insertion_Subtable :: struct {
	state_table: Extended_State_Table(Morx_Insertion_Entry_Data),
	// Insertion glyph table. The index and count of glyphs to insert is
	// determined by the state machine.
	glyphs:      []font_types.Big_Endian(font_types.Glyph_Id16), // Borrowed: valid until the font data is freed.
}

// impl(FontRead)
morx_insertion_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Morx_Insertion_Subtable {
	state_table := font_read_read(Extended_State_Table(Morx_Insertion_Entry_Data), data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, EXTENDED_STATE_TABLE_HEADER_LEN)
	glyphs_offset := int(cursor_read(&cursor, u32) or_return)
	glyphs := safe_read_array_to_end(data, font_types.Big_Endian(font_types.Glyph_Id16), glyphs_offset) or_return
	return {state_table = state_table, glyphs = glyphs}, nil
}
