package mln_third_party_read_fonts

// Parsing for PostScript INDEX objects.
//
// See
// <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#5-index-data>
//
// The raw tables, `V1_Index` and `V2_Index`, are in generated_cff.odin and
// generated_cff2.odin.

import font_types "mln:third_party/font_types"

// Common type for uniform access to CFF and CFF2 index formats. The zero value
// is an empty index.
Cff_Index :: union #no_nil {
	Cff_Index_Empty,
	V1_Index,
	V2_Index,
}

Cff_Index_Empty :: struct {}

// Creates a new index from the given data.
//
// The caller must specify whether the data comes from a `CFF2` table.
cff_index_make :: proc(data: []u8, is_cff2: bool) -> (index: Cff_Index, err: Error) {
	data := Font_Data{data}
	if is_cff2 {
		if len(data.bytes) == 4 {
			first, read_err := font_data_read_at(data, u32, 0)
			error_from_read_error(read_err) or_return
			if first == 0 {
				return Cff_Index_Empty{}, .None
			}
		}
		ix, read_err := font_read_read(V2_Index, data)
		error_from_read_error(read_err) or_return
		return ix, .None
	}
	if len(data.bytes) == 2 {
		first, read_err := font_data_read_at(data, u16, 0)
		error_from_read_error(read_err) or_return
		if first == 0 {
			return Cff_Index_Empty{}, .None
		}
	}
	ix, read_err := font_read_read(V1_Index, data)
	error_from_read_error(read_err) or_return
	return ix, .None
}

// Returns the number of objects in the index.
cff_index_count :: proc(self: ^Cff_Index) -> u32 {
	switch &ix in self {
	case Cff_Index_Empty:
		return 0
	case V1_Index:
		return u32(v1_index_count(&ix))
	case V2_Index:
		return v2_index_count(&ix)
	}
	return 0
}

// Computes a bias that is added to a subroutine operator in a
// charstring.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#9-local-and-global-subr-indexes>
cff_index_subr_bias :: proc(self: ^Cff_Index) -> i32 {
	count := cff_index_count(self)
	if count < 1240 {
		return 107
	}
	if count < 33900 {
		return 1131
	}
	return 32768
}

// Returns the total size in bytes of the index table; `ok` is false if its last
// offset can't be read.
cff_index_size_in_bytes :: proc(self: ^Cff_Index) -> (size: int, ok: bool) {
	switch &ix in self {
	case Cff_Index_Empty:
		return 0, true
	case V1_Index:
		return v1_index_size_in_bytes(&ix)
	case V2_Index:
		return v2_index_size_in_bytes(&ix)
	}
	return
}

// Returns the offset at the given index; `ok` is false if it is out of bounds
// or malformed.
cff_index_get_offset :: proc(self: ^Cff_Index, index: int) -> (offset: int, ok: bool) {
	switch &ix in self {
	case Cff_Index_Empty:
		return 0, false
	case V1_Index:
		return v1_index_get_offset(&ix, index)
	case V2_Index:
		return v2_index_get_offset(&ix, index)
	}
	return
}

// Returns the data for the object at the given index; `ok` is false if there is
// none or its offsets are malformed (an object may be empty). The data borrows
// the font data.
cff_index_get :: proc(self: ^Cff_Index, index: int) -> (object: []u8, ok: bool) {
	switch &ix in self {
	case Cff_Index_Empty:
		return nil, false
	case V1_Index:
		return v1_index_get(&ix, index)
	case V2_Index:
		return v2_index_get(&ix, index)
	}
	return
}

cff_index_off_size :: proc(self: ^Cff_Index) -> u8 {
	switch &ix in self {
	case Cff_Index_Empty:
		return 0
	case V1_Index:
		return v1_index_off_size(&ix)
	case V2_Index:
		return v2_index_off_size(&ix)
	}
	return 0
}

// Returns the total size in bytes of the index table; `ok` is false if its last
// offset can't be read.
v1_index_size_in_bytes :: proc(self: ^V1_Index) -> (size: int, ok: bool) {
	// 2 byte count + 1 byte off_size
	HEADER_SIZE :: 3
	// An empty CFF index contains only a 2 byte count field
	EMPTY_SIZE :: 2
	count := int(v1_index_count(self))
	if count == 0 {
		return EMPTY_SIZE, true
	}
	offset := v1_index_get_offset(self, count) or_return
	return HEADER_SIZE + len(v1_index_offsets(self)) + offset, true
}

// Returns the offset of the object at the given index; `ok` is false if it is
// out of bounds or malformed. The index `count` gives the end of the last
// object.
v1_index_get_offset :: proc(self: ^V1_Index, index: int) -> (offset: int, ok: bool) {
	return read_offset(index, int(v1_index_count(self)), v1_index_off_size(self), v1_index_offsets(self))
}

// Returns the data for the object at the given index; `ok` is false if there is
// none or its offsets are malformed (an object may be empty). The data borrows
// the font data.
v1_index_get :: proc(self: ^V1_Index, index: int) -> (object: []u8, ok: bool) {
	start := v1_index_get_offset(self, index) or_return
	end := v1_index_get_offset(self, index + 1) or_return
	data := v1_index_data(self)
	if start > end || end > len(data) {
		return nil, false
	}
	return data[start:end], true
}

// Returns the total size in bytes of the index table; `ok` is false if its last
// offset can't be read.
v2_index_size_in_bytes :: proc(self: ^V2_Index) -> (size: int, ok: bool) {
	// 4 byte count + 1 byte off_size
	HEADER_SIZE :: 5
	// An empty CFF2 index contains only a 4 byte count field
	EMPTY_SIZE :: 4
	count := int(v2_index_count(self))
	if count == 0 {
		return EMPTY_SIZE, true
	}
	offset := v2_index_get_offset(self, count) or_return
	return HEADER_SIZE + len(v2_index_offsets(self)) + offset, true
}

// Returns the offset of the object at the given index; `ok` is false if it is
// out of bounds or malformed. The index `count` gives the end of the last
// object.
v2_index_get_offset :: proc(self: ^V2_Index, index: int) -> (offset: int, ok: bool) {
	return read_offset(index, int(v2_index_count(self)), v2_index_off_size(self), v2_index_offsets(self))
}

// Returns the data for the object at the given index; `ok` is false if there is
// none or its offsets are malformed (an object may be empty). The data borrows
// the font data.
v2_index_get :: proc(self: ^V2_Index, index: int) -> (object: []u8, ok: bool) {
	start := v2_index_get_offset(self, index) or_return
	end := v2_index_get_offset(self, index + 1) or_return
	data := v2_index_data(self)
	if start > end || end > len(data) {
		return nil, false
	}
	return data[start:end], true
}

// Reads an offset which is encoded as a variable sized integer.
@(private = "file")
read_offset :: proc(index: int, count: int, offset_size: u8, offset_data: []u8) -> (offset: int, ok: bool) {
	// There are actually count + 1 entries in the offset array.
	//
	// "Offsets in the offset array are relative to the byte that precedes
	// the object data. Therefore the first element of the offset array is
	// always 1. (This ensures that every object has a corresponding offset
	// which is always nonzero and permits the efficient implementation of
	// dynamic object loading.)"
	//
	// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-7-index-format>
	if index < 0 || index > count {
		return
	}
	data_offset := index * int(offset_size)
	offset_data := Font_Data{offset_data}
	value: int
	switch offset_size {
	case 1:
		v, err := font_data_read_at(offset_data, u8, data_offset)
		if err != nil {
			return
		}
		value = int(v)
	case 2:
		v, err := font_data_read_at(offset_data, u16, data_offset)
		if err != nil {
			return
		}
		value = int(v)
	case 3:
		v, err := font_data_read_at(offset_data, font_types.Uint24, data_offset)
		if err != nil {
			return
		}
		value = int(font_types.uint24_to_u32(v))
	case 4:
		v, err := font_data_read_at(offset_data, u32, data_offset)
		if err != nil {
			return
		}
		value = int(v)
	case:
		// the spec allows only 1 through 4
		return
	}
	// As above, subtract one to get the actual offset. A zero is malformed:
	// the spec says the first entry is always 1.
	if value < 1 {
		return
	}
	return value - 1, true
}
