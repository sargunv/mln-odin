package mln_third_party_read_fonts

// Apple Advanced Typography common tables.
//
// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6Tables.html>
//
// A lookup table's values are u16, u32 or `Glyph_Id16`, the types of the groups
// `lookup_value_from_u16` and `lookup_value_from_u32`. The payload of a state
// table's entries is a struct of `Big_Endian` fields, so that it has no
// padding, or `No_Payload`.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// Predefined classes.
//
// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6Tables.html>
CLASS_END_OF_TEXT :: u8(0)
CLASS_OUT_OF_BOUNDS :: u8(1)
CLASS_DELETED_GLYPH :: u8(2)

// The values, indexed by glyph index. Trailing bytes that don't make up a whole
// value are left out.
lookup0_values :: proc(self: ^Lookup0, $T: typeid) -> (values: []font_types.Big_Endian(T), err: Read_Error) {
	data := lookup0_values_data(self)
	n_elems := len(data) / size_of(T)
	cursor := font_data_cursor(Font_Data{data[:n_elems * size_of(T)]})
	return cursor_read_array(&cursor, font_types.Big_Endian(T), n_elems)
}

lookup0_value :: #force_inline proc(self: ^Lookup0, $T: typeid, index: u16) -> (value: T, err: Read_Error) {
	values := lookup0_values(self, T) or_return
	if int(index) >= len(values) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return font_types.big_endian_get(values[index]), nil
}

// Lookup segment for format 2.
Lookup_Segment2 :: struct($T: typeid) {
	// Last glyph index in this segment.
	last_glyph:  font_types.Big_Endian(u16),
	// First glyph index in this segment.
	first_glyph: font_types.Big_Endian(u16),
	// The lookup value.
	value:       font_types.Big_Endian(T),
}

// The struct is laid out as in the font: every field has an alignment of one.
#assert(align_of(Lookup_Segment2(u32)) == 1)

lookup2_value :: #force_inline proc(self: ^Lookup2, $T: typeid, index: u16) -> (value: T, err: Read_Error) {
	segments := lookup2_segments(self, T) or_return
	ix, found := support.binary_search_by(
		segments,
		index,
		proc(segment: Lookup_Segment2(T), index: u16) -> slice.Ordering {
			return cmp_u16(font_types.big_endian_get(segment.first_glyph), index)
		},
	)
	if !found {
		ix = max(ix - 1, 0)
	}
	if ix >= len(segments) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	segment := segments[ix]
	if font_types.big_endian_get(segment.first_glyph) <= index &&
	   index <= font_types.big_endian_get(segment.last_glyph) {
		return font_types.big_endian_get(segment.value), nil
	}
	return {}, Read_Error_Out_Of_Bounds{}
}

lookup2_segments :: proc(self: ^Lookup2, $T: typeid) -> (segments: []Lookup_Segment2(T), err: Read_Error) {
	cursor := font_data_cursor(Font_Data{lookup2_segments_data(self)})
	return cursor_read_array(&cursor, Lookup_Segment2(T), int(lookup2_n_units(self)))
}

lookup4_value :: #force_inline proc(self: ^Lookup4, $T: typeid, index: u16) -> (value: T, err: Read_Error) {
	segments := lookup4_segments(self)
	ix, found := support.binary_search_by(
		segments,
		index,
		proc(segment: Lookup_Segment4, index: u16) -> slice.Ordering {
			return cmp_u16(font_types.big_endian_get(segment.first_glyph), index)
		},
	)
	if !found {
		ix = max(ix - 1, 0)
	}
	if ix >= len(segments) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	segment := segments[ix]
	if font_types.big_endian_get(segment.first_glyph) <= index &&
	   index <= font_types.big_endian_get(segment.last_glyph) {
		base_offset := int(lookup_segment4_value_offset(segment))
		first_glyph := lookup_segment4_first_glyph(segment)
		offset := base_offset + int(index - first_glyph) * size_of(T)
		return font_data_read_at(lookup4_offset_data(self), T, offset)
	}
	return {}, Read_Error_Out_Of_Bounds{}
}

lookup4_segment_values :: proc(
	self: ^Lookup4,
	$T: typeid,
	segment: int,
) -> (
	values: []font_types.Big_Endian(T),
	err: Read_Error,
) {
	segments := lookup4_segments(self)
	if segment < 0 || segment >= len(segments) {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	segment := segments[segment]
	base_offset := int(lookup_segment4_value_offset(segment))
	last_glyph := font_types.big_endian_get(segment.last_glyph)
	first_glyph := font_types.big_endian_get(segment.first_glyph)
	if last_glyph < first_glyph {
		return nil, Read_Error_Malformed_Data("invalid segment in format 4 AAT lookup table")
	}
	n_elems := int(last_glyph - first_glyph) + 1
	return font_data_read_array(
		lookup4_offset_data(self),
		font_types.Big_Endian(T),
		Range(int){base_offset, base_offset + n_elems * size_of(T)},
	)
}

// Lookup single record for format 6.
Lookup_Single :: struct($T: typeid) {
	// The glyph index.
	glyph: font_types.Big_Endian(u16),
	// The lookup value.
	value: font_types.Big_Endian(T),
}

// The struct is laid out as in the font: every field has an alignment of one.
#assert(align_of(Lookup_Single(u32)) == 1)

lookup6_value :: #force_inline proc(self: ^Lookup6, $T: typeid, index: u16) -> (value: T, err: Read_Error) {
	entries := lookup6_entries(self, T) or_return
	ix := require_in_bounds(
		support.binary_search_by(entries, index, proc(entry: Lookup_Single(T), index: u16) -> slice.Ordering {
				return cmp_u16(font_types.big_endian_get(entry.glyph), index)
			}),
	) or_return
	return font_types.big_endian_get(entries[ix].value), nil
}

lookup6_entries :: proc(self: ^Lookup6, $T: typeid) -> (entries: []Lookup_Single(T), err: Read_Error) {
	cursor := font_data_cursor(Font_Data{lookup6_entries_data(self)})
	return cursor_read_array(&cursor, Lookup_Single(T), int(lookup6_n_units(self)))
}

lookup8_value :: #force_inline proc(self: ^Lookup8, $T: typeid, index: u16) -> (value: T, err: Read_Error) {
	first_glyph := lookup8_first_glyph(self)
	if index >= first_glyph {
		ix := index - first_glyph
		value_array := lookup8_value_array(self)
		if int(ix) < len(value_array) {
			return lookup_value_from_u16(T, font_types.big_endian_get(value_array[ix])), nil
		}
	}
	return {}, Read_Error_Out_Of_Bounds{}
}

lookup10_value :: #force_inline proc(self: ^Lookup10, $T: typeid, index: u16) -> (value: T, err: Read_Error) {
	first_glyph := lookup10_first_glyph(self)
	if index < first_glyph {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	ix := int(index - first_glyph)
	unit_size := int(lookup10_unit_size(self))
	offset := ix * unit_size
	cursor := font_data_cursor(Font_Data{lookup10_values_data(self)})
	cursor_advance_by(&cursor, offset)
	switch unit_size {
	case 1:
		return lookup_value_from_u32(T, u32(cursor_read(&cursor, u8) or_return)), nil
	case 2:
		return lookup_value_from_u32(T, u32(cursor_read(&cursor, u16) or_return)), nil
	case 4:
		return lookup_value_from_u32(T, cursor_read(&cursor, u32) or_return), nil
	}
	return {}, Read_Error_Malformed_Data("invalid unit_size in format 10 AAT lookup table")
}

aat_lookup_value :: #force_inline proc(self: ^Aat_Lookup, $T: typeid, index: u16) -> (value: T, err: Read_Error) {
	switch &lookup in self^ {
	case Lookup0:
		return lookup0_value(&lookup, T, index)
	case Lookup2:
		return lookup2_value(&lookup, T, index)
	case Lookup4:
		return lookup4_value(&lookup, T, index)
	case Lookup6:
		return lookup6_value(&lookup, T, index)
	case Lookup8:
		return lookup8_value(&lookup, T, index)
	case Lookup10:
		return lookup10_value(&lookup, T, index)
	}
	return {}, nil
}

// A lookup table whose values are read as `T` (`u16`, `u32` or
// `font_types.Glyph_Id16`).
Typed_Lookup :: struct($T: typeid) {
	lookup: Aat_Lookup,
}

// Returns the value associated with the given index.
typed_lookup_value :: proc(self: ^Typed_Lookup($T), index: u16) -> (value: T, err: Read_Error) {
	return aat_lookup_value(&self.lookup, T, index)
}

// impl(FontRead)
typed_lookup_read_with_args :: proc(
	$T: typeid/Typed_Lookup($V),
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) {
	lookup := font_read_read(Aat_Lookup, data) or_return
	return {lookup = lookup}, nil
}

// impl(LookupValue)
u16_from_u16 :: #force_inline proc($T: typeid, v: u16) -> T where T == u16 {
	return v
}

// impl(LookupValue)
u16_from_u32 :: #force_inline proc($T: typeid, v: u32) -> T where T == u16 {
	// intentionally truncates
	return u16(v)
}

// impl(LookupValue)
u32_from_u16 :: #force_inline proc($T: typeid, v: u16) -> T where T == u32 {
	return u32(v)
}

// impl(LookupValue)
u32_from_u32 :: #force_inline proc($T: typeid, v: u32) -> T where T == u32 {
	return v
}

// impl(LookupValue)
glyph_id16_lookup_value_from_u16 :: #force_inline proc($T: typeid, v: u16) -> T where T == font_types.Glyph_Id16 {
	return font_types.Glyph_Id16(v)
}

// impl(LookupValue)
glyph_id16_lookup_value_from_u32 :: #force_inline proc($T: typeid, v: u32) -> T where T == font_types.Glyph_Id16 {
	// intentionally truncates
	return font_types.Glyph_Id16(u16(v))
}

Lookup_U16 :: Typed_Lookup(u16)
Lookup_U32 :: Typed_Lookup(u32)

// Empty data type for a state table entry with no payload.
//
// Note: this type is only intended for use as the type parameter for
// `State_Entry`. Its size is 0.
No_Payload :: struct {}

// Entry in an (extended) state table.
State_Entry :: struct($T: typeid) {
	// Index of the next state.
	//
	// Signed because legacy ('kern'/'mort') state tables number the rows before the
	// initial state negatively (Apple's pre-initial-state layout); extended tables only
	// ever resolve to non-negative indices.
	new_state: i32,
	// Flag values are table specific.
	flags:     u16,
	// Payload is table specific.
	payload:   T,
}

// impl(FontRead)
state_entry_read_with_args :: proc(
	$T: typeid/State_Entry($P),
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) {
	cursor := font_data_cursor(data)
	// The field in the font is an unsigned 16-bit value (a byte offset for legacy
	// tables, a state index for extended ones); `state_table_entry` resolves it to the
	// signed state index that consumers read.
	new_state := i32(cursor_read(&cursor, u16) or_return)
	flags := cursor_read(&cursor, u16) or_return
	remaining := require_in_bounds(cursor_remaining(cursor)) or_return
	payload: P
	when size_of(P) == 0 {
		// `read_ref_at(0)` of a zero-sized payload reads the empty range at
		// the start of `remaining`, which is always in bounds.
		_ = remaining
	} else {
		payload = (font_data_read_ref_at(remaining, P, 0) or_return)^
	}
	return {new_state = new_state, flags = flags, payload = payload}, nil
}

// The size of an entry in the font: two u16 fields and the payload.
state_entry_raw_byte_len :: #force_inline proc($T: typeid) -> int {
	return size_of(u16) + size_of(u16) + size_of(T)
}

// Table for driving a finite state machine for layout.
//
// The input to the state machine consists of the current state
// and a glyph class. The output is an entry (`State_Entry`) containing
// the next state and a payload that is dependent on the type of
// layout action being performed.
//
// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6Tables.html#StateHeader>
// for more detail.
State_Table :: struct($T: typeid) {
	header:            State_Header,
	n_classes:         int,
	class_first_glyph: u16,
	class_array:       []u8, // Borrowed: valid until the font data is freed.
	state_array:       []u8, // Borrowed: valid until the font data is freed.
	entry_table:       []u8, // Borrowed: valid until the font data is freed.
	// floor(2^32 / n_classes) + 1: exact reciprocal for dividends < 2^16,
	// so the per-transition new-state conversion avoids a hardware divide.
	n_classes_magic:   u64,
}

STATE_TABLE_HEADER_LEN :: size_of(u16) * 4

// Returns the class table entry for the given glyph identifier.
state_table_class :: proc(self: ^State_Table($T), glyph_id: font_types.Glyph_Id16) -> (class: u8, err: Read_Error) {
	glyph_id := u16(glyph_id)
	if glyph_id == 0xFFFF {
		return CLASS_DELETED_GLYPH, nil
	}
	if glyph_id >= self.class_first_glyph {
		ix := int(glyph_id - self.class_first_glyph)
		if ix < len(self.class_array) {
			return self.class_array[ix], nil
		}
	}
	return 0, Read_Error_Out_Of_Bounds{}
}

// Returns the entry for the given state and class.
state_table_entry :: #force_inline proc(
	self: ^State_Table($T),
	state: i32,
	class: u8,
) -> (
	entry: State_Entry(T),
	err: Read_Error,
) {
	class := int(class)
	if class >= self.n_classes {
		class = int(CLASS_OUT_OF_BOUNDS)
	}
	// `state` may be negative: legacy state arrays number the rows before the
	// state array's offset negatively (Apple's pre-initial-state layout). The
	// non-negative rows lie in the forward `state_array` slice (the hot path);
	// negative rows are read from the table's base so the bytes before the slice are
	// reachable, still bounds-checked.
	entry_ix: int
	if state >= 0 {
		state_ix := int(state) * self.n_classes + class
		if state_ix >= len(self.state_array) {
			return {}, Read_Error_Out_Of_Bounds{}
		}
		entry_ix = int(self.state_array[state_ix])
	} else {
		cell := i64(u32(state_header_state_array_offset(&self.header))) + i64(state) * i64(self.n_classes) + i64(class)
		bytes := state_header_offset_data(&self.header).bytes
		if cell < 0 || cell >= i64(len(bytes)) {
			return {}, Read_Error_Out_Of_Bounds{}
		}
		entry_ix = int(bytes[cell])
	}
	entry_offset := entry_ix * state_entry_raw_byte_len(T)
	if entry_offset > len(self.entry_table) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	entry_data := self.entry_table[entry_offset:]
	entry = font_read_read(State_Entry(T), Font_Data{entry_data}) or_return
	// For legacy state tables, the newState is a byte offset into the
	// state array. Convert it to a (possibly negative) state index.
	offset := i32(u32(state_header_state_array_offset(&self.header)))
	diff := entry.new_state - offset
	if diff >= 0 {
		// Multiply by the precomputed reciprocal instead of dividing;
		// exact for all dividends below 2^16, and this is the per-
		// transition hot path of legacy state machines.
		entry.new_state = i32((u64(diff) * self.n_classes_magic) >> 32)
	} else {
		entry.new_state = diff / i32(self.n_classes)
	}
	return entry, nil
}

// Reads scalar values that are referenced from state table entries.
state_table_read_value :: proc(self: ^State_Table($T), $S: typeid, offset: int) -> (value: S, err: Read_Error) {
	return font_data_read_at(state_header_offset_data(&self.header), S, offset)
}

// Pre-resolved byte offsets of a legacy `State_Table`'s components, relative
// to the table start.
Legacy_State_Table_Parts :: struct {
	n_classes:          u16,
	class_table_offset: u16,
	state_array_offset: u16,
	entry_table_offset: u16,
}

// Reads the header of a legacy state table at the start of `data`.
legacy_state_table_parts_read :: proc(data: Font_Data) -> (parts: Legacy_State_Table_Parts, err: Read_Error) {
	header := font_read_read(State_Header, data) or_return
	return {
			n_classes = state_header_state_size(&header),
			class_table_offset = u16(u32(state_header_class_table_offset(&header))),
			state_array_offset = u16(u32(state_header_state_array_offset(&header))),
			entry_table_offset = u16(u32(state_header_entry_table_offset(&header))),
		},
		nil
}

// Builds the state table from `data` and offsets previously captured
// with `legacy_state_table_parts_read` on the same data.
state_table_from_parts :: #force_inline proc(
	$T: typeid,
	data: Font_Data,
	parts: ^Legacy_State_Table_Parts,
) -> (
	table: State_Table(T),
	err: Read_Error,
) {
	n_classes := int(parts.n_classes)
	if n_classes == 0 {
		return {}, Read_Error_Malformed_Data("empty AAT state table")
	}
	class_data := require_in_bounds(font_data_split_off(data, int(parts.class_table_offset))) or_return
	class_table := font_read_read(Class_Subtable, class_data) or_return
	class_first_glyph := class_subtable_first_glyph(&class_table)
	class_array := class_subtable_class_array(&class_table)
	bytes := data.bytes
	if int(parts.state_array_offset) > len(bytes) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	state_array := bytes[parts.state_array_offset:]
	if int(parts.entry_table_offset) > len(bytes) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	entry_table := bytes[parts.entry_table_offset:]
	return {
			header = font_read_read(State_Header, data) or_return,
			n_classes = n_classes,
			class_first_glyph = class_first_glyph,
			class_array = class_array,
			state_array = state_array,
			entry_table = entry_table,
			n_classes_magic = (u64(1) << 32) / u64(n_classes) + 1,
		},
		nil
}

// Reads a state table whose entries carry no payload.
state_table_read :: proc(data: Font_Data) -> (table: State_Table(No_Payload), err: Read_Error) {
	return font_read_read(State_Table(No_Payload), data)
}

// impl(FontRead)
state_table_read_with_args :: proc(
	$T: typeid/State_Table($P),
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) {
	header := font_read_read(State_Header, data) or_return
	// Each state has a 1-byte entry per class so state_size == n_classes
	n_classes := int(state_header_state_size(&header))
	if n_classes == 0 {
		// This will result in a divide by 0 in all cases
		return {}, Read_Error_Malformed_Data("empty AAT state table")
	}
	class_table := state_header_class_table(&header) or_return
	class_first_glyph := class_subtable_first_glyph(&class_table)
	class_array := class_subtable_class_array(&class_table)
	state_array_bytes := state_header_state_array(&header) or_return
	state_array := raw_bytes_data(&state_array_bytes)
	entry_table_bytes := state_header_entry_table(&header) or_return
	entry_table := raw_bytes_data(&entry_table_bytes)
	return {
			header = header,
			n_classes = n_classes,
			class_first_glyph = class_first_glyph,
			class_array = class_array,
			state_array = state_array,
			entry_table = entry_table,
			n_classes_magic = (u64(1) << 32) / u64(n_classes) + 1,
		},
		nil
}

// Table for driving a finite state machine for layout.
//
// The input to the state machine consists of the current state
// and a glyph class. The output is an entry (`State_Entry`) containing
// the next state and a payload that is dependent on the type of
// layout action being performed.
//
// See <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6Tables.html#StateHeader>
// for more detail.
Extended_State_Table :: struct($T: typeid) {
	n_classes:   int,
	class_table: Lookup_U16,
	state_array: []font_types.Big_Endian(u16), // Borrowed: valid until the font data is freed.
	entry_table: []u8, // Borrowed: valid until the font data is freed.
}

EXTENDED_STATE_TABLE_HEADER_LEN :: size_of(u32) * 4

// Returns the class table entry for the given glyph identifier.
extended_state_table_class :: #force_inline proc(
	self: ^Extended_State_Table($T),
	glyph_id: font_types.Glyph_Id,
) -> (
	class: u16,
	err: Read_Error,
) {
	raw := u32(glyph_id)
	if raw > u32(max(u16)) {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	glyph_id := u16(raw)
	if glyph_id == 0xFFFF {
		return u16(CLASS_DELETED_GLYPH), nil
	}
	return typed_lookup_value(&self.class_table, glyph_id)
}

// Returns the entry for the given state and class.
extended_state_table_entry :: #force_inline proc(
	self: ^Extended_State_Table($T),
	state: i32,
	class: u16,
) -> (
	entry: State_Entry(T),
	err: Read_Error,
) {
	class := int(class)
	if class >= self.n_classes {
		class = int(CLASS_OUT_OF_BOUNDS)
	}
	// Extended tables never resolve to a negative state; a negative here
	// is out of range rather than a pre-initial row.
	if state < 0 {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	state_ix := int(state) * self.n_classes + class
	if state_ix < 0 || state_ix >= len(self.state_array) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	entry_ix := int(font_types.big_endian_get(self.state_array[state_ix]))
	entry_offset := entry_ix * state_entry_raw_byte_len(T)
	if entry_offset > len(self.entry_table) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	entry_data := self.entry_table[entry_offset:]
	return font_read_read(State_Entry(T), Font_Data{entry_data})
}

// Pre-resolved byte offsets of an `Extended_State_Table`'s components,
// relative to the table start. It borrows nothing, so callers can cache it
// and rebuild the table with `extended_state_table_from_parts` without
// re-reading and re-validating the header.
State_Table_Parts :: struct {
	n_classes:          u32,
	class_table_offset: u32,
	state_array_offset: u32,
	entry_table_offset: u32,
}

// Reads the header of an extended state table at the start of `data`.
state_table_parts_read :: proc(data: Font_Data) -> (parts: State_Table_Parts, err: Read_Error) {
	header := font_read_read(Stx_Header, data) or_return
	return {
			n_classes = stx_header_n_classes(&header),
			class_table_offset = u32(stx_header_class_table_offset(&header)),
			state_array_offset = u32(stx_header_state_array_offset(&header)),
			entry_table_offset = u32(stx_header_entry_table_offset(&header)),
		},
		nil
}

// Builds the state table from `data` and offsets previously captured
// with `state_table_parts_read` on the same data.
extended_state_table_from_parts :: #force_inline proc(
	$T: typeid,
	data: Font_Data,
	parts: ^State_Table_Parts,
) -> (
	table: Extended_State_Table(T),
	err: Read_Error,
) {
	class_data := require_in_bounds(font_data_split_off(data, int(parts.class_table_offset))) or_return
	class_table := font_read_read(Lookup_U16, class_data) or_return
	state_array := safe_read_array_to_end(data, font_types.Big_Endian(u16), int(parts.state_array_offset)) or_return
	bytes := data.bytes
	if int(parts.entry_table_offset) > len(bytes) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	entry_table := bytes[parts.entry_table_offset:]
	return {
			n_classes = int(parts.n_classes),
			class_table = class_table,
			state_array = state_array,
			entry_table = entry_table,
		},
		nil
}

// impl(FontRead)
extended_state_table_read_with_args :: proc(
	$T: typeid/Extended_State_Table($P),
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) {
	header := font_read_read(Stx_Header, data) or_return
	n_classes := int(stx_header_n_classes(&header))
	class_table := stx_header_class_table(&header) or_return
	state_array_words := stx_header_state_array(&header) or_return
	state_array := raw_words_data(&state_array_words)
	entry_table_bytes := stx_header_entry_table(&header) or_return
	entry_table := raw_bytes_data(&entry_table_bytes)
	return {n_classes = n_classes, class_table = class_table, state_array = state_array, entry_table = entry_table},
		nil
}

// Reads an array of T from the given Font_Data, ensuring that the byte length
// is a multiple of the size of T.
//
// Many of the `morx` subtables have arrays without associated lengths so we
// simply read to the end of the available data. The `font_data_read_array`
// proc will fail if the byte range provided is not exact so this helper
// allows us to force the lengths to an acceptable value.
@(private)
safe_read_array_to_end :: proc(data: Font_Data, $T: typeid, offset: int) -> (value: []T, err: Read_Error) {
	if offset < 0 || offset > len(data.bytes) {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	len_ := len(data.bytes) - offset
	end := offset + len_ / size_of(T) * size_of(T)
	return font_data_read_array(data, T, Range(int){offset, end})
}

@(private)
cmp_u16 :: #force_inline proc "contextless" (a, b: u16) -> slice.Ordering {
	if a < b {
		return .Less
	}
	if a > b {
		return .Greater
	}
	return .Equal
}
