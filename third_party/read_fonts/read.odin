package mln_third_party_read_fonts

// How the types of this package are read from font data: proc groups that
// dispatch on the type `T`, each with one proc per type.
//
// - `font_read_read_with_args($T, data, args) -> (T, Read_Error)` reads a `T`
//   from the start of `data`. It takes what the type needs beside the data as
//   `args`: a scalar or a struct, and an empty struct if it needs nothing,
//   which `font_read_read` passes. For a table it checks that the data is
//   consistent: the fields that the version requires are there, and no array is
//   out of bounds.
// - `font_read_at_read_at($T, data, offset, args) -> (T, Read_Error)` reads a
//   `T` at a position within enclosing data, for an item whose offsets count
//   from the start of that data rather than from the item. A GPOS value
//   record's device offsets count from the start of the table that holds the
//   record. Such a type keeps the enclosing data and its position.
// - `compute_size($T, args) -> (int, Read_Error)` is the size of a type whose
//   size depends on `args`.
// - `var_size_read_len_at($T, data, pos) -> (len: int, ok: bool)` is the size
//   of a type that stores its length, as a rule in its first field.
//
// A table with several formats has a constant `<TYPE>_FORMAT` for each. A table
// with offsets to subtables of several types reads which one it holds with a
// `<t>_read_discriminant(data) -> (u16, Read_Error)`.

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import font_types "mln:third_party/font_types"

// Reads a `T` from `data`, for a type that needs nothing else to be read.
font_read_read :: proc($T: typeid, data: Font_Data) -> (value: T, err: Read_Error) {
	no_args: struct{}
	return font_read_read_with_args(T, data, no_args)
}

// The size of the first `count` items of type `T` in `data`.
var_size_total_len_for_count :: proc($T: typeid, data: Font_Data, count: int) -> (total: int, err: Read_Error) {
	current_pos := 0
	for _ in 0 ..< count {
		len_ := require_in_bounds(var_size_read_len_at(T, data, current_pos)) or_return
		// If length is 0 then this will spin until we've completed
		// `count` iterations so just bail out early.
		// See <https://github.com/harfbuzz/harfrust/issues/203>
		if len_ == 0 {
			return current_pos, nil
		}
		next, overflow := intrinsics.overflow_add(current_pos, len_)
		if overflow {
			return 0, Read_Error_Out_Of_Bounds{}
		}
		current_pos = next
	}
	return current_pos, nil
}

// An error that occurs when reading font data. nil is success.
Read_Error :: union {
	Read_Error_Out_Of_Bounds,
	// i64 is flexible enough to store any value we might encounter
	Read_Error_Invalid_Format,
	Read_Error_Invalid_Sfnt,
	Read_Error_Invalid_Ttc,
	Read_Error_Invalid_Collection_Index,
	Read_Error_Invalid_Array_Len,
	Read_Error_Validation_Error,
	Read_Error_Null_Offset,
	Read_Error_Table_Is_Missing,
	Read_Error_Malformed_Data,
}
Read_Error_Out_Of_Bounds :: struct {}
Read_Error_Invalid_Format :: distinct i64
Read_Error_Invalid_Sfnt :: distinct u32
Read_Error_Invalid_Ttc :: distinct font_types.Tag
Read_Error_Invalid_Collection_Index :: distinct u32
Read_Error_Invalid_Array_Len :: struct {}
Read_Error_Validation_Error :: struct {}
Read_Error_Null_Offset :: struct {}
Read_Error_Table_Is_Missing :: distinct font_types.Tag
// A static string.
Read_Error_Malformed_Data :: distinct string

// Writes nothing for nil.
read_error_format :: proc(b: ^strings.Builder, err: Read_Error) {
	switch e in err {
	case Read_Error_Out_Of_Bounds:
		strings.write_string(b, "An offset was out of bounds")
	case Read_Error_Invalid_Format:
		fmt.sbprintf(b, "Invalid format '%d'", i64(e))
	case Read_Error_Invalid_Sfnt:
		fmt.sbprintf(b, "Invalid sfnt version 0x%08X", u32(e))
	case Read_Error_Invalid_Ttc:
		strings.write_string(b, "Invalid ttc tag ")
		font_types.tag_format(b, font_types.Tag(e))
	case Read_Error_Invalid_Collection_Index:
		fmt.sbprintf(b, "Invalid index %d for font collection", u32(e))
	case Read_Error_Invalid_Array_Len:
		strings.write_string(b, "Specified array length not a multiple of item size")
	case Read_Error_Validation_Error:
		strings.write_string(b, "A validation error occurred")
	case Read_Error_Null_Offset:
		strings.write_string(b, "An offset was unexpectedly null")
	case Read_Error_Table_Is_Missing:
		strings.write_string(b, "the ")
		font_types.tag_format(b, font_types.Tag(e))
		strings.write_string(b, " table is missing")
	case Read_Error_Malformed_Data:
		fmt.sbprintf(b, "Malformed data: '%s'", string(e))
	}
}
