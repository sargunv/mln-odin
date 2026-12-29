package mln_third_party_read_fonts

// Arrays of offsets with dynamic resolution
//
// This module provides a number of types that wrap arrays of offsets, dynamically
// resolving individual offsets as they are accessed.

import font_types "mln:third_party/font_types"

// An array of offsets that can be resolved on access.
//
// This bundles up the raw offsets with the data used to resolve them, along
// with any arguments needed to resolve those offsets; it provides a simple
// ergonomic interface that unburdens the user from needing to manually
// determine the appropriate input data and arguments for a raw offset.
//
// `O` is the offset type; `A` is the type of the arguments that reading a `T`
// takes.
Array_Of_Offsets :: struct($T: typeid, $O: typeid, $A: typeid) {
	offsets: []font_types.Big_Endian(O), // Borrowed: valid until the font data is freed.
	data:    Font_Data,
	args:    A,
}

// An array of nullable offsets that can be resolved on access.
//
// This is identical to `Array_Of_Offsets`, except that each offset is
// allowed to be null.
Array_Of_Nullable_Offsets :: struct($T: typeid, $O: typeid, $A: typeid) {
	offsets: []font_types.Big_Endian(font_types.Nullable(O)), // Borrowed: valid until the font data is freed.
	data:    Font_Data,
	args:    A,
}

// An array whose items need no external state to be read.
@(private)
array_of_offsets_make :: proc(
	$T: typeid,
	offsets: []font_types.Big_Endian($O),
	data: Font_Data,
) -> Array_Of_Offsets(T, O, struct {}) {
	return {offsets = offsets, data = data}
}

@(private)
array_of_offsets_make_with_args :: proc(
	$T: typeid,
	offsets: []font_types.Big_Endian($O),
	data: Font_Data,
	args: $A,
) -> Array_Of_Offsets(T, O, A) {
	return {offsets = offsets, data = data, args = args}
}

// The number of offsets in the array
array_of_offsets_len :: proc(self: ^Array_Of_Offsets($T, $O, $A)) -> int {
	return len(self.offsets)
}

// `true` if the array is empty
array_of_offsets_is_empty :: proc(self: ^Array_Of_Offsets($T, $O, $A)) -> bool {
	return len(self.offsets) == 0
}

// Resolve the offset at the provided index,
// `Read_Error_Invalid_Collection_Index` if there is none.
array_of_offsets_get :: proc(self: ^Array_Of_Offsets($T, $O, $A), idx: int) -> (value: T, err: Read_Error) {
	if idx < 0 || idx >= len(self.offsets) {
		return {}, Read_Error_Invalid_Collection_Index(u32(idx))
	}
	return offset_resolve_with_args(font_types.big_endian_get(self.offsets[idx]), T, self.data, self.args)
}

// The cursor of `array_of_offsets_iter`.
Array_Of_Offsets_Iter :: struct($T: typeid, $O: typeid, $A: typeid) {
	offsets: []font_types.Big_Endian(O), // Borrowed: valid until the font data is freed.
	index:   int,
	data:    Font_Data,
	args:    A,
}

// Iterate over all of the offset targets, each resolved as it is encountered.
array_of_offsets_iter :: proc(self: ^Array_Of_Offsets($T, $O, $A)) -> Array_Of_Offsets_Iter(T, O, A) {
	return {offsets = self.offsets, data = self.data, args = self.args}
}

array_of_offsets_iter_next :: proc(it: ^Array_Of_Offsets_Iter($T, $O, $A)) -> (value: T, err: Read_Error, ok: bool) {
	if it.index >= len(it.offsets) {
		return
	}
	off := it.offsets[it.index]
	it.index += 1
	value, err = offset_resolve_with_args(font_types.big_endian_get(off), T, it.data, it.args)
	return value, err, true
}

// The cursor of `array_of_offsets_iter_as_nullable`.
@(private)
Array_Of_Offsets_Iter_As_Nullable :: struct($T: typeid, $O: typeid, $A: typeid) {
	inner: Array_Of_Offsets_Iter(T, O, A),
}

// Iterate over all of the offset targets, each resolved as it is encountered.
//
// A null offset is not an error here: its `present` is false.
@(private)
array_of_offsets_iter_as_nullable :: proc(
	self: ^Array_Of_Offsets($T, $O, $A),
) -> Array_Of_Offsets_Iter_As_Nullable(T, O, A) {
	return {inner = array_of_offsets_iter(self)}
}

@(private)
array_of_offsets_iter_as_nullable_next :: proc(
	it: ^Array_Of_Offsets_Iter_As_Nullable($T, $O, $A),
) -> (
	value: T,
	err: Read_Error,
	present: bool,
	ok: bool,
) {
	value, err, ok = array_of_offsets_iter_next(&it.inner)
	if !ok {
		return
	}
	if _, is_null := err.(Read_Error_Null_Offset); is_null {
		return {}, nil, false, true
	}
	return value, err, true, true
}

// An array whose items need no external state to be read.
@(private)
array_of_nullable_offsets_make :: proc(
	$T: typeid,
	offsets: []font_types.Big_Endian(font_types.Nullable($O)),
	data: Font_Data,
) -> Array_Of_Nullable_Offsets(T, O, struct {}) {
	return {offsets = offsets, data = data}
}

@(private)
array_of_nullable_offsets_make_with_args :: proc(
	$T: typeid,
	offsets: []font_types.Big_Endian(font_types.Nullable($O)),
	data: Font_Data,
	args: $A,
) -> Array_Of_Nullable_Offsets(T, O, A) {
	return {offsets = offsets, data = data, args = args}
}

// The number of offsets in the array
array_of_nullable_offsets_len :: proc(self: ^Array_Of_Nullable_Offsets($T, $O, $A)) -> int {
	return len(self.offsets)
}

// `true` if the array is empty
array_of_nullable_offsets_is_empty :: proc(self: ^Array_Of_Nullable_Offsets($T, $O, $A)) -> bool {
	return len(self.offsets) == 0
}

// Resolve the offset at the provided index.
//
// `ok` is false only if the offset *exists*, but is null. If the provided index
// does not exist, the error is `Read_Error_Invalid_Collection_Index`.
array_of_nullable_offsets_get :: proc(
	self: ^Array_Of_Nullable_Offsets($T, $O, $A),
	idx: int,
) -> (
	value: T,
	err: Read_Error,
	ok: bool,
) {
	if idx < 0 || idx >= len(self.offsets) {
		return {}, Read_Error_Invalid_Collection_Index(u32(idx)), true
	}
	offset := self.offsets[idx]
	return nullable_resolve_with_args(font_types.big_endian_get(offset), T, self.data, self.args)
}

// The cursor of `array_of_nullable_offsets_iter`.
Array_Of_Nullable_Offsets_Iter :: struct($T: typeid, $O: typeid, $A: typeid) {
	offsets: []font_types.Big_Endian(font_types.Nullable(O)), // Borrowed: valid until the font data is freed.
	index:   int,
	data:    Font_Data,
	args:    A,
}

// Iterate over all of the offset targets, each resolved as it is encountered.
array_of_nullable_offsets_iter :: proc(
	self: ^Array_Of_Nullable_Offsets($T, $O, $A),
) -> Array_Of_Nullable_Offsets_Iter(T, O, A) {
	return {offsets = self.offsets, data = self.data, args = self.args}
}

array_of_nullable_offsets_iter_next :: proc(
	it: ^Array_Of_Nullable_Offsets_Iter($T, $O, $A),
) -> (
	value: T,
	err: Read_Error,
	present: bool,
	ok: bool,
) {
	if it.index >= len(it.offsets) {
		return
	}
	off := it.offsets[it.index]
	it.index += 1
	value, err, present = nullable_resolve_with_args(font_types.big_endian_get(off), T, it.data, it.args)
	return value, err, present, true
}
