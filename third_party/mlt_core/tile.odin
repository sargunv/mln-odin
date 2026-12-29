package mln_third_party_mlt_core

// Owned, row-oriented tile model.
//
// This is the representation tiles are built in and converted to/from:
// it is independent of the wire format.
// The decoder's columnar types live in the decoder files.
//
// This file holds `Extent`, `Column_Role` and `Prop_Kind`; the rows are in
// tile_2.odin.

// Non-zero tile extent.
//
// Use `extent_make` to validate raw integer input before storing it in
// owned row or staged layer structures.
Extent :: distinct u32

extent_make :: proc(value: u32) -> (extent: Extent, err: Mlt_Error) {
	if value == 0 {
		return {}, Mlt_Error_Invalid_Extent(value)
	}
	return Extent(value), nil
}

// The kind of column a name belongs to, which a layer's names are unique across.
Column_Role :: enum u8 {
	// An ordinary column of values, a shared dictionary's children included.
	Property,
}

// How an error message names a role.
@(private, rodata)
column_role_display_names := [Column_Role]string {
	.Property = "property",
}

// The data type of one property column.
// derive(Debug)
Prop_Kind :: enum u8 {
	Bool,
	I8,
	U8,
	I32,
	U32,
	I64,
	U64,
	F32,
	F64,
	Str,
}

@(private, rodata)
prop_kind_static_strs := [Prop_Kind]string {
	.Bool = "bool",
	.I8   = "i8",
	.U8   = "u8",
	.I32  = "i32",
	.U32  = "u32",
	.I64  = "i64",
	.U64  = "u64",
	.F32  = "f32",
	.F64  = "f64",
	.Str  = "str",
}

@(private = "file")
prop_kind_is_signed_int :: proc(self: Prop_Kind) -> bool {
	return self == .I8 || self == .I32 || self == .I64
}

@(private = "file")
prop_kind_is_unsigned_int :: proc(self: Prop_Kind) -> bool {
	return self == .U8 || self == .U32 || self == .U64
}

@(private = "file")
prop_kind_is_float :: proc(self: Prop_Kind) -> bool {
	return self == .F32 || self == .F64
}

// The kind of a column holding values of both kinds.
//
// Equal kinds stay as they are, signed integers widen to `I64`, unsigned integers to `U64`,
// signed mixed with unsigned to `I64`, floats to `F64`, integers mixed with floats to `F64`,
// and any other mix to `Str`.
@(require_results)
prop_kind_merge :: proc(self, other: Prop_Kind) -> Prop_Kind {
	int_ :: proc(k: Prop_Kind) -> bool {
		return prop_kind_is_signed_int(k) || prop_kind_is_unsigned_int(k)
	}
	if self == other {
		return self
	}
	if int_(self) && int_(other) {
		if prop_kind_is_unsigned_int(self) && prop_kind_is_unsigned_int(other) {
			return .U64
		}
		return .I64
	}
	if (prop_kind_is_float(self) || int_(self)) && (prop_kind_is_float(other) || int_(other)) {
		return .F64
	}
	return .Str
}
