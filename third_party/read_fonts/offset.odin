package mln_third_party_read_fonts

// Resolving offsets
//
// `offset_to_usize` is a proc group with a member for each width of offset.
// `offset_resolve` reads the target of an offset, and `nullable_resolve` that
// of one that may be null.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// impl(Offset)
offset16_to_usize :: #force_inline proc(self: font_types.Offset16) -> int {
	return int(u32(self))
}

// impl(Offset)
offset24_to_usize :: #force_inline proc(self: font_types.Offset24) -> int {
	return int(font_types.offset24_to_u32(self))
}

// impl(Offset)
offset32_to_usize :: #force_inline proc(self: font_types.Offset32) -> int {
	return int(u32(self))
}

// The offset, or `ok = false` when it is null.
offset_non_null :: proc(self: $O) -> (offset: int, ok: bool) {
	offset = offset_to_usize(self)
	return offset, offset != 0
}

// Reads a `T` at the offset from the start of `data`. A null offset is
// `Read_Error_Null_Offset`.
offset_resolve_with_args :: proc(self: $O, $T: typeid, data: Font_Data, args: $A) -> (value: T, err: Read_Error) {
	off, ok := offset_non_null(self)
	if !ok {
		return {}, Read_Error_Null_Offset{}
	}
	target := require_in_bounds(font_data_split_off(data, off)) or_return
	return font_read_read_with_args(T, target, args)
}

// Resolve an offset to a target requiring no arguments.
offset_resolve :: proc(self: $O, $T: typeid, data: Font_Data) -> (value: T, err: Read_Error) {
	no_args: struct{}
	return offset_resolve_with_args(self, T, data, no_args)
}

// Reads a `T` at the offset from the start of `data`; `ok` is false for a null
// offset.
nullable_resolve_with_args :: proc(
	self: font_types.Nullable($O),
	$T: typeid,
	data: Font_Data,
	args: $A,
) -> (
	value: T,
	err: Read_Error,
	ok: bool,
) {
	value, err = offset_resolve_with_args(self.offset, T, data, args)
	#partial switch _ in err {
	case nil:
		return value, nil, true
	case Read_Error_Null_Offset:
		return {}, nil, false
	}
	return {}, err, true
}

// Resolve an offset to a target requiring no arguments.
nullable_resolve :: proc(
	self: font_types.Nullable($O),
	$T: typeid,
	data: Font_Data,
) -> (
	value: T,
	err: Read_Error,
	ok: bool,
) {
	no_args: struct{}
	return nullable_resolve_with_args(self, T, data, no_args)
}

// Helper for performing checked sequences of arithmetic operations on
// offsets: nil once one of them has overflowed.
@(private)
Checked_Offset :: Maybe(int)

@(private, require_results)
checked_offset_add :: proc "contextless" (self: Checked_Offset, x: int) -> Checked_Offset {
	o, ok := self.?
	if !ok {
		return {}
	}
	sum, overflow := intrinsics.overflow_add(o, x)
	if overflow {
		return {}
	}
	return sum
}

@(private, require_results)
checked_offset_mul :: proc "contextless" (self: Checked_Offset, x: int) -> Checked_Offset {
	o, ok := self.?
	if !ok {
		return {}
	}
	product, overflow := intrinsics.overflow_mul(o, x)
	if overflow {
		return {}
	}
	return product
}

@(private)
checked_offset_ok_or_oob :: proc "contextless" (self: Checked_Offset) -> (offset: int, err: Read_Error) {
	o, ok := self.?
	if !ok {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	return o, nil
}
