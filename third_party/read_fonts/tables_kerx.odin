package mln_third_party_read_fonts

// The [Extended Kerning (kerx)](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6kerx.html) table.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// impl(VarSize)
kerx_subtable_read_len_at :: proc(
	$T: typeid,
	data: Font_Data,
	pos: int,
) -> (
	len_: int,
	ok: bool,
) where T ==
	Kerx_Subtable {
	// The default implementation assumes that the length field itself
	// is not included in the total size which is not true of this
	// table.
	size, err := font_data_read_at(data, u32, pos)
	return int(size), err == nil
}

// length, coverage, tuple_count: all u32
KERX_SUBTABLE_HEADER_LEN :: size_of(u32) * 3

// True if the table has vertical kerning values.
kerx_subtable_is_vertical :: #force_inline proc(self: ^Kerx_Subtable) -> bool {
	return kerx_subtable_coverage(self) & 0x80000000 != 0
}

// True if the table has horizontal kerning values.
kerx_subtable_is_horizontal :: #force_inline proc(self: ^Kerx_Subtable) -> bool {
	return !kerx_subtable_is_vertical(self)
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
kerx_subtable_is_cross_stream :: #force_inline proc(self: ^Kerx_Subtable) -> bool {
	return kerx_subtable_coverage(self) & 0x40000000 != 0
}

// True if the table has variation kerning values.
kerx_subtable_is_variable :: #force_inline proc(self: ^Kerx_Subtable) -> bool {
	return kerx_subtable_coverage(self) & 0x20000000 != 0
}

// Process direction flag. If clear, process the glyphs forwards,
// that is, from first to last in the glyph stream. If we, process
// them from last to first. This flag only applies to state-table
// based 'kerx' subtables (types 1 and 4).
kerx_subtable_process_direction :: #force_inline proc(self: ^Kerx_Subtable) -> bool {
	return kerx_subtable_coverage(self) & 0x10000000 != 0
}

// Returns an enum representing the actual subtable data.
kerx_subtable_kind :: proc(self: ^Kerx_Subtable) -> (kind: Kerx_Subtable_Kind, err: Read_Error) {
	return font_read_read_with_args(
		Kerx_Subtable_Kind,
		Font_Data{kerx_subtable_data(self)},
		Kerx_Subtable_Kind_Args{kerx_subtable_coverage(self), kerx_subtable_tuple_count(self)},
	)
}

// The various `kerx` subtable formats.
Kerx_Subtable_Kind :: union #no_nil {
	Kerx_Subtable0,
	Subtable1,
	Kerx_Subtable2,
	Subtable4,
	Subtable6,
}

// What reading a `Kerx_Subtable_Kind` takes, from the subtable's header.
Kerx_Subtable_Kind_Args :: struct {
	coverage:    u32,
	tuple_count: u32,
}

// impl(FontRead)
kerx_subtable_kind_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Kerx_Subtable_Kind_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Kerx_Subtable_Kind {
	// Format is low byte of coverage
	format := args.coverage & 0xFF
	switch format {
	case 0:
		return font_read_read(Kerx_Subtable0, data) or_return, nil
	case 1:
		return font_read_read(Subtable1, data) or_return, nil
	case 2:
		return font_read_read(Kerx_Subtable2, data) or_return, nil
	// No format 3
	case 4:
		return font_read_read(Subtable4, data) or_return, nil
	// No format 5
	case 6:
		return font_read_read_with_args(Subtable6, data, args.tuple_count) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

// Returns the kerning adjustment for the given pair, or `ok = false` when
// the subtable has none.
kerx_subtable0_kerning :: proc(self: ^Kerx_Subtable0, left, right: font_types.Glyph_Id) -> (value: i32, ok: bool) {
	return pair_kerning(kerx_subtable0_pairs(self), left, right)
}

// The value of the pair `(left, right)` in `pairs`, which are sorted by
// left and right glyph, or `ok = false` when it has none (or a glyph does
// not fit in 16 bits).
@(private)
pair_kerning :: proc(pairs: []Subtable0_Pair, left, right: font_types.Glyph_Id) -> (value: i32, ok: bool) {
	if u32(left) > u32(max(u16)) || u32(right) > u32(max(u16)) {
		return
	}
	make_key :: proc(left, right: font_types.Glyph_Id16) -> u32 {
		return (u32(left) << 16) | u32(right)
	}
	idx := support.binary_search_by(
		pairs,
		make_key(font_types.Glyph_Id16(u32(left)), font_types.Glyph_Id16(u32(right))),
		proc(pair: Subtable0_Pair, key: u32) -> slice.Ordering {
			return slice.cmp(make_key(subtable0_pair_left(pair), subtable0_pair_right(pair)), key)
		},
	) or_return
	return i32(subtable0_pair_value(pairs[idx])), true
}

// Reads an offset from the start of a `kern` or `kerx` subtable as one from
// the end of the subtable's header, where the data of its reader starts.
@(private)
cursor_read_subtable_offset :: proc(cursor: ^Cursor, $T: typeid, header_len: int) -> (offset: int, err: Read_Error) {
	offset = int(cursor_read(cursor, T) or_return) - header_len
	if offset < 0 {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	return offset, nil
}

// The type 1 `kerx` subtable.
Subtable1 :: struct {
	state_table: Extended_State_Table(font_types.Big_Endian(u16)),
	// Contains the set of kerning values, one for each state.
	values:      []font_types.Big_Endian(i16), // Borrowed: valid until the font data is freed.
}

// impl(FontRead)
subtable1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Subtable1 {
	state_table := font_read_read(Extended_State_Table(font_types.Big_Endian(u16)), data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, EXTENDED_STATE_TABLE_HEADER_LEN)
	values_offset := int(cursor_read(&cursor, u32) or_return)
	values := safe_read_array_to_end(data, font_types.Big_Endian(i16), values_offset) or_return
	return {state_table = state_table, values = values}, nil
}

// The type 2 `kerx` subtable.
Kerx_Subtable2 :: struct {
	data:               Font_Data,
	// Left-hand offset table.
	left_offset_table:  Lookup_U16,
	// Right-hand offset table.
	right_offset_table: Lookup_U16,
	// Kerning values.
	array:              []font_types.Big_Endian(i16), // Borrowed: valid until the font data is freed.
}

// impl(FontRead)
kerx_subtable2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Kerx_Subtable2 {
	cursor := font_data_cursor(data)
	// Skip rowWidth field
	cursor_advance_by(&cursor, size_of(u32))
	// The offsets here are from the beginning of the subtable and not
	// from the "data" section, so we need to hand parse and subtract
	// the header size.
	left_offset := cursor_read_subtable_offset(&cursor, u32, KERX_SUBTABLE_HEADER_LEN) or_return
	right_offset := cursor_read_subtable_offset(&cursor, u32, KERX_SUBTABLE_HEADER_LEN) or_return
	array_offset := cursor_read_subtable_offset(&cursor, u32, KERX_SUBTABLE_HEADER_LEN) or_return
	left_data := require_in_bounds(font_data_split_off(data, left_offset)) or_return
	left_offset_table := font_read_read(Lookup_U16, left_data) or_return
	right_data := require_in_bounds(font_data_split_off(data, right_offset)) or_return
	right_offset_table := font_read_read(Lookup_U16, right_data) or_return
	array := safe_read_array_to_end(data, font_types.Big_Endian(i16), array_offset) or_return
	return {
			data = data,
			left_offset_table = left_offset_table,
			right_offset_table = right_offset_table,
			array = array,
		},
		nil
}

// Returns the kerning adjustment for the given pair, or `ok = false` when
// the subtable has none.
kerx_subtable2_kerning :: proc(self: ^Kerx_Subtable2, left, right: font_types.Glyph_Id) -> (value: i32, ok: bool) {
	if u32(left) > u32(max(u16)) || u32(right) > u32(max(u16)) {
		return
	}
	// The class values are byte offsets into the kerning array: the left
	// values are pre-multiplied by the row width and the right values by
	// the size of a kerning value (two).
	left_offset := int(typed_lookup_value(&self.left_offset_table, u16(left)) or_else 0)
	right_offset := int(typed_lookup_value(&self.right_offset_table, u16(right)) or_else 0)
	idx := (left_offset + right_offset) / 2
	if idx >= len(self.array) {
		return
	}
	return i32(font_types.big_endian_get(self.array[idx])), true
}

// The type 4 `kerx` subtable.
Subtable4 :: struct {
	state_table: Extended_State_Table(font_types.Big_Endian(u16)),
	// Flags for control point positioning.
	flags:       u32,
	actions:     Subtable4_Actions,
}

// impl(FontRead)
subtable4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Subtable4 {
	state_table := font_read_read(Extended_State_Table(font_types.Big_Endian(u16)), data) or_return
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, EXTENDED_STATE_TABLE_HEADER_LEN)
	flags := cursor_read(&cursor, u32) or_return
	action_type := (flags & 0xC0000000) >> 30
	offset := int(flags & 0x00FFFFFF)
	actions: Subtable4_Actions
	switch action_type {
	case 0:
		actions = Subtable4_Actions_Control_Points(
			safe_read_array_to_end(data, font_types.Big_Endian(u16), offset) or_return,
		)
	case 1:
		actions = Subtable4_Actions_Anchor_Points(
			safe_read_array_to_end(data, font_types.Big_Endian(u16), offset) or_return,
		)
	case 2:
		actions = safe_read_array_to_end(data, font_types.Big_Endian(i16), offset) or_return
	case:
		return {}, Read_Error_Malformed_Data("invalid action type in kerx subtable 4")
	}
	return {state_table = state_table, flags = flags, actions = actions}, nil
}

// Actions for the type 4 `kerx` subtable. Each variant borrows the font data.
//
// `[]font_types.Big_Endian(i16)` is a sequence of coordinate values.
Subtable4_Actions :: union #no_nil {
	Subtable4_Actions_Control_Points,
	Subtable4_Actions_Anchor_Points,
	[]font_types.Big_Endian(i16),
}

// Sequence of glyph outline point indices.
Subtable4_Actions_Control_Points :: distinct []font_types.Big_Endian(u16)

// Sequence of indices into the `ankr` table.
Subtable4_Actions_Anchor_Points :: distinct []font_types.Big_Endian(u16)

// The type 6 `kerx` subtable.
//
// Reading it takes the subtable's tuple count.
Subtable6 :: union #no_nil {
	Subtable6_Short_Values,
	Subtable6_Long_Values,
}

// The slices borrow the font data. `kerning_vector` is nil when there is no
// kerning vector, which differs from an empty one: a pair's value is then its
// kerning, not an index into the vector.
Subtable6_Short_Values :: struct {
	rows:           Lookup_U16,
	columns:        Lookup_U16,
	kerning_array:  []font_types.Big_Endian(i16),
	kerning_vector: Maybe([]font_types.Big_Endian(i16)),
}

// `Subtable6_Short_Values` with 32-bit lookups and values.
Subtable6_Long_Values :: struct {
	rows:           Lookup_U32,
	columns:        Lookup_U32,
	kerning_array:  []font_types.Big_Endian(i32),
	kerning_vector: Maybe([]font_types.Big_Endian(i16)),
}

// impl(FontRead)
subtable6_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	tuple_count: u32,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Subtable6 {
	cursor := font_data_cursor(data)
	flags := cursor_read(&cursor, u32) or_return
	// Skip rowCount and columnCount
	cursor_advance_by(&cursor, size_of(u16) * 2)
	// All offsets are relative to the parent subtable
	row_index_table_offset := cursor_read_subtable_offset(&cursor, u32, KERX_SUBTABLE_HEADER_LEN) or_return
	column_index_table_offset := cursor_read_subtable_offset(&cursor, u32, KERX_SUBTABLE_HEADER_LEN) or_return
	kerning_array_offset := cursor_read_subtable_offset(&cursor, u32, KERX_SUBTABLE_HEADER_LEN) or_return
	kerning_vector: Maybe([]font_types.Big_Endian(i16))
	if tuple_count != 0 {
		kerning_vector_offset := cursor_read_subtable_offset(&cursor, u32, KERX_SUBTABLE_HEADER_LEN) or_return
		kerning_vector = safe_read_array_to_end(data, font_types.Big_Endian(i16), kerning_vector_offset) or_return
	}
	row_data := require_in_bounds(font_data_split_off(data, row_index_table_offset)) or_return
	column_data := require_in_bounds(font_data_split_off(data, column_index_table_offset)) or_return
	if flags & 1 == 0 {
		rows := font_read_read(Lookup_U16, row_data) or_return
		columns := font_read_read(Lookup_U16, column_data) or_return
		kerning_array := safe_read_array_to_end(data, font_types.Big_Endian(i16), kerning_array_offset) or_return
		return Subtable6_Short_Values{rows, columns, kerning_array, kerning_vector}, nil
	}
	rows := font_read_read(Lookup_U32, row_data) or_return
	columns := font_read_read(Lookup_U32, column_data) or_return
	kerning_array := safe_read_array_to_end(data, font_types.Big_Endian(i32), kerning_array_offset) or_return
	return Subtable6_Long_Values{rows, columns, kerning_array, kerning_vector}, nil
}

// Returns the kerning adjustment for the given pair, or `ok = false` when
// the subtable has none.
subtable6_kerning :: proc(self: ^Subtable6, left, right: font_types.Glyph_Id) -> (value: i32, ok: bool) {
	if u32(left) > u32(max(u16)) || u32(right) > u32(max(u16)) {
		return
	}
	left := u16(left)
	right := u16(right)
	tuple_kern :: proc(value: i32, vector: Maybe([]font_types.Big_Endian(i16))) -> (kerning: i32, ok: bool) {
		kernings, has_vector := vector.?
		if !has_vector {
			return value, true
		}
		// A negative value sign-extends to an index past any vector.
		index := u64(i64(value)) >> 1
		if index >= u64(len(kernings)) {
			return
		}
		return i32(font_types.big_endian_get(kernings[index])), true
	}
	// The indices come from values of at most 32 bits, so their sums cannot overflow.
	switch &values in self {
	case Subtable6_Short_Values:
		left_idx := int(typed_lookup_value(&values.rows, left) or_else 0)
		right_idx := int(typed_lookup_value(&values.columns, right) or_else 0)
		idx := left_idx + right_idx
		if idx >= len(values.kerning_array) {
			return
		}
		return tuple_kern(i32(font_types.big_endian_get(values.kerning_array[idx])), values.kerning_vector)
	case Subtable6_Long_Values:
		left_idx := int(typed_lookup_value(&values.rows, left) or_else 0)
		right_idx := int(typed_lookup_value(&values.columns, right) or_else 0)
		idx := left_idx + right_idx
		if idx >= len(values.kerning_array) {
			return
		}
		return tuple_kern(font_types.big_endian_get(values.kerning_array[idx]), values.kerning_vector)
	}
	return
}
