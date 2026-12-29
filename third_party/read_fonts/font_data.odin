package mln_third_party_read_fonts

// raw font bytes

import "base:intrinsics"
import "core:slice"
import font_types "mln:third_party/font_types"

// A reference to raw binary font data.
//
// This is a wrapper around a byte slice, that provides convenience methods
// for parsing and validating that data.
Font_Data :: struct {
	bytes: []u8, // Borrowed: valid until the font data is freed.
}

// A cursor for validating bytes during parsing.
//
// Call `cursor_position` when you're done to ensure you're in bounds.
Cursor :: struct {
	pos:  int,
	data: Font_Data,
}

// we reuse a single buffer for all tables, but it gets padded with a u16
// to accurately represent format-1 tables
@(private = "file")
ARR_LEN :: FONT_DATA_NULL_POOL_SIZE + size_of(u16)

// This is [0, 1] ('1' in u16be) followed by NULL_POOL_SIZE zeros.
//
// - this same array is reused both for format-1 tables (which need a leading 1)
//   as well as all other tables, which don't.
@(private = "file", rodata)
empty_table_bytes := [ARR_LEN]u8 {
	1 = 1,
}

// https://github.com/harfbuzz/harfbuzz/blob/aba63bb5/src/hb-null.hh#L40
// The number of bytes required to represent the largest table we have.
//
// This is checked by an assert at compile time, and can be increased as needed:
// generated tables `#assert(<TABLE>_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)`.
@(private)
FONT_DATA_NULL_POOL_SIZE :: 262

// Return all zeroes suitable for the default impl of a table.
@(private)
font_data_default_table_data :: proc "contextless" () -> Font_Data {
	return {empty_table_bytes[2:]}
}

// Return a [0x0, 0x01] byte pair (u16be) and then all zeros, to represent
// the default impl of a format 1 table with u16 format.
@(private)
font_data_default_format_1_u16_table_data :: proc "contextless" () -> Font_Data {
	return {empty_table_bytes[:]}
}

// Return a single 0x01 and then all zeros, to represent the default impl
// of a format 1 table with u8 format.
@(private)
font_data_default_format_1_u8_table_data :: proc "contextless" () -> Font_Data {
	return {empty_table_bytes[1:]}
}

// `true` if the data has a length of zero bytes.
font_data_is_empty :: #force_inline proc "contextless" (self: Font_Data) -> bool {
	return len(self.bytes) == 0
}

// Returns self[pos..]
font_data_split_off :: proc "contextless" (self: Font_Data, pos: int) -> (data: Font_Data, ok: bool) {
	if pos < 0 || pos > len(self.bytes) {
		return
	}
	return {self.bytes[pos:]}, true
}

// returns self[..pos], and updates self to = self[pos..];
font_data_take_up_to :: proc "contextless" (self: ^Font_Data, pos: int) -> (head: Font_Data, ok: bool) {
	if pos < 0 || pos > len(self^.bytes) {
		return
	}
	head_bytes, tail := self.bytes[:pos], self.bytes[pos:]
	self.bytes = tail
	return {head_bytes}, true
}

// Returns self[range], or `ok = false` when the range is out of bounds or
// reversed.
font_data_slice :: proc "contextless" (self: Font_Data, range: Range(int)) -> (data: Font_Data, ok: bool) {
	if range.start < 0 || range.start > range.end || range.end > len(self.bytes) {
		return
	}
	return {self.bytes[range.start:range.end]}, true
}

// Read a scalar at the provided location in the data.
font_data_read_at :: proc(self: Font_Data, $T: typeid, offset: int) -> (value: T, err: Read_Error) {
	end, overflow := intrinsics.overflow_add(offset, size_of(T))
	if overflow || offset < 0 || end > len(self.bytes) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return require_in_bounds(font_types.scalar_read(T, self.bytes[offset:end]))
}

// Reads the field at `range`. `ok` is false if the range is empty, which says that this version or format of the table has
// no such field, or out of bounds.
@(private)
font_data_read_optional :: proc(self: Font_Data, $T: typeid, range: Range(int)) -> (value: T, ok: bool) {
	if range_is_empty(range) {
		return
	}
	read, err := font_data_read_at(self, T, range.start)
	return read, err == nil
}

// Read a big-endian value at the provided location in the data.
font_data_read_be_at :: proc(
	self: Font_Data,
	$T: typeid,
	offset: int,
) -> (
	value: font_types.Big_Endian(T),
	err: Read_Error,
) {
	end, overflow := intrinsics.overflow_add(offset, size_of(T))
	if overflow || offset < 0 || end > len(self.bytes) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return require_in_bounds(font_types.big_endian_from_slice(T, self.bytes[offset:end]))
}

// Reads a `T` from self[range].
font_data_read_with_args :: proc(
	self: Font_Data,
	$T: typeid,
	range: Range(int),
	args: $A,
) -> (
	value: T,
	err: Read_Error,
) {
	data := require_in_bounds(font_data_slice(self, range)) or_return
	return font_read_read_with_args(T, data, args)
}

// The result of a lookup in the data that finds nothing out of bounds, as a
// read: `Read_Error_Out_Of_Bounds` where `ok` is false.
@(private)
require_in_bounds :: #force_inline proc "contextless" (found: $T, ok: bool) -> (value: T, err: Read_Error) {
	if !ok {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return found, nil
}

// The table at the start of `data`, whose header is an `H`. Fails with
// `Read_Error_Out_Of_Bounds` if the data is shorter than `min_size`, the size
// of the table's fixed part, which is at least the header's.
@(private)
table_data_read :: #force_inline proc(
	$H: typeid,
	data: Font_Data,
	min_size: int,
) -> (
	value: font_types.Table_Data(H),
	err: Read_Error,
) {
	if len(data.bytes) < min_size {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return require_in_bounds(font_types.table_data_make(H, data.bytes))
}

@(private = "file")
font_data_check_in_bounds :: proc "contextless" (self: Font_Data, offset: int) -> Read_Error {
	if offset < 0 || offset > len(self.bytes) {
		return Read_Error_Out_Of_Bounds{}
	}
	return nil
}

// Interpret the bytes at the provided offset as a reference to `T`.
//
// Returns an error if the slice `offset..` is shorter than `size_of(T)`.
//
// `T` must not be zero-sized, must have an alignment of one, and must have no
// internal padding.
font_data_read_ref_at :: proc(self: Font_Data, $T: typeid, offset: int) -> (value: ^T, err: Read_Error) {
	#assert(size_of(T) > 0 && align_of(T) == 1, "read_ref_at reads a non-empty type of alignment one")
	end, overflow := intrinsics.overflow_add(offset, size_of(T))
	if overflow {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	if offset < 0 || end > len(self.bytes) {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	return (^T)(raw_data(self.bytes[offset:end])), nil
}

// Interpret the bytes at the provided offset as a slice of `T`.
//
// Returns an error if `range` is out of bounds for the underlying data, or if
// the length of the range is not a multiple of `size_of(T)`.
//
// `T` must have an alignment of one and no internal padding.
font_data_read_array :: proc(self: Font_Data, $T: typeid, range: Range(int)) -> (value: []T, err: Read_Error) {
	#assert(align_of(T) == 1, "read_array reads a type of alignment one")
	if range.start < 0 || range.start > range.end || range.end > len(self.bytes) {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	bytes := self.bytes[range.start:range.end]
	when size_of(T) == 0 {
		// No length is a multiple of zero.
		return nil, Read_Error_Invalid_Array_Len{}
	} else {
		if len(bytes) % size_of(T) != 0 {
			return nil, Read_Error_Invalid_Array_Len{}
		}
		return slice.reinterpret([]T, bytes), nil
	}
}

@(private)
font_data_cursor :: proc "contextless" (self: Font_Data) -> Cursor {
	return {pos = 0, data = self}
}

@(private)
cursor_advance :: proc "contextless" (self: ^Cursor, $T: typeid) {
	self.pos = intrinsics.saturating_add(self.pos, size_of(T))
}

@(private)
cursor_advance_by :: proc "contextless" (self: ^Cursor, n_bytes: int) {
	self.pos = intrinsics.saturating_add(self.pos, n_bytes)
}

// Read a variable length u32 and advance the cursor
@(private)
cursor_read_u32_var :: proc(self: ^Cursor) -> (value: u32, err: Read_Error) {
	next :: proc(self: ^Cursor) -> (u32, Read_Error) {
		v, err := cursor_read(self, u8)
		return u32(v), err
	}
	b0 := next(self) or_return
	// TODO this feels possible to simplify, e.g. compute length, loop taking one and shifting and or'ing
	switch {
	case b0 < 0x80:
		return b0, nil
	case b0 < 0xC0:
		b1 := next(self) or_return
		return ((b0 - 0x80) << 8) | b1, nil
	case b0 < 0xE0:
		b1 := next(self) or_return
		b2 := next(self) or_return
		return ((b0 - 0xC0) << 16) | (b1 << 8) | b2, nil
	case b0 < 0xF0:
		b1 := next(self) or_return
		b2 := next(self) or_return
		b3 := next(self) or_return
		return ((b0 - 0xE0) << 24) | (b1 << 16) | (b2 << 8) | b3, nil
	case:
		// 0xF0 is a dedicated 5-byte prefix; high bits are carried entirely
		// by the following 4 bytes.
		b1 := next(self) or_return
		b2 := next(self) or_return
		b3 := next(self) or_return
		b4 := next(self) or_return
		return (b1 << 24) | (b2 << 16) | (b3 << 8) | b4, nil
	}
}

// Read a scalar and advance the cursor.
@(private)
cursor_read :: proc(self: ^Cursor, $T: typeid) -> (value: T, err: Read_Error) {
	value, err = font_data_read_at(self.data, T, self.pos)
	cursor_advance(self, T)
	return
}

// Read a big-endian value and advance the cursor.
@(private)
cursor_read_be :: proc(self: ^Cursor, $T: typeid) -> (value: font_types.Big_Endian(T), err: Read_Error) {
	value, err = font_data_read_be_at(self.data, T, self.pos)
	cursor_advance(self, T)
	return
}

// Read an item positioned at the cursor and advance past it.
//
// The item is given the cursor's whole data plus its position,
// rather than data sliced to it, so it can resolve offsets
// relative to the enclosing table.
@(private)
cursor_read_at_with_args :: proc(self: ^Cursor, $T: typeid, args: $A) -> (value: T, err: Read_Error) {
	len_ := compute_size(T, args) or_return
	// check the item actually fits before handing out a handle to it
	range_end, overflow := intrinsics.overflow_add(self.pos, len_)
	if overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	font_data_check_in_bounds(self.data, range_end) or_return
	value, err = font_read_at_read_at(T, self.data, self.pos, args)
	cursor_advance_by(self, len_)
	return
}

// only used in records that contain arrays :/
@(private)
cursor_read_computed_array :: proc(
	self: ^Cursor,
	$T: typeid,
	len_: int,
	args: $A,
) -> (
	value: Computed_Array(T, A),
	err: Read_Error,
) {
	item_len := compute_size(T, args) or_return
	byte_len, mul_overflow := intrinsics.overflow_mul(len_, item_len)
	if mul_overflow || byte_len < 0 {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	range_end, add_overflow := intrinsics.overflow_add(self.pos, byte_len)
	if add_overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	value, err = computed_array_make(T, self.data, {self.pos, range_end}, args)
	cursor_advance_by(self, byte_len)
	return
}

@(private)
cursor_read_array :: proc(self: ^Cursor, $T: typeid, n_elem: int) -> (value: []T, err: Read_Error) {
	len_, mul_overflow := intrinsics.overflow_mul(n_elem, size_of(T))
	if mul_overflow || len_ < 0 {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	end, add_overflow := intrinsics.overflow_add(self.pos, len_)
	if add_overflow {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	value, err = font_data_read_array(self.data, T, {self.pos, end})
	cursor_advance_by(self, len_)
	return
}

// return the current position, or an error if we are out of bounds
@(private)
cursor_position :: proc "contextless" (self: ^Cursor) -> (pos: int, err: Read_Error) {
	font_data_check_in_bounds(self.data, self.pos) or_return
	return self.pos, nil
}

// used when handling fields with an implicit length, which must be at the
// end of a table.
@(private)
cursor_remaining_bytes :: proc "contextless" (self: ^Cursor) -> int {
	return usize_saturating_sub(len(self.data.bytes), self.pos)
}

@(private)
cursor_remaining :: proc "contextless" (self: Cursor) -> (data: Font_Data, ok: bool) {
	return font_data_split_off(self.data, self.pos)
}

cursor_is_empty :: proc "contextless" (self: ^Cursor) -> bool {
	return self.pos >= len(self.data.bytes)
}

// useful so we can have offsets that are just to data
// impl(FontRead)
font_data_font_read_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Font_Data {
	return data, nil
}
