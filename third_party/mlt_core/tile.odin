package mln_third_party_mlt_core

// Owned, row-oriented tile model.
//
// This is the representation tiles are built in and converted to/from:
// it is independent of the wire format.
// The decoder's columnar types live in the decoder files.
//
// This file holds `Extent`, the vertical axis, `Column_Role` and `Prop_Kind`;
// the rows are in tile_2.odin.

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
	// A vertex- or triangle-scoped column, which only a v2 layer holds.
	M_Value,
	// A nested column, which only a v2 layer holds.
	Nested,
}

// How an error message names a role.
@(private, rodata)
column_role_display_names := [Column_Role]string {
	.Property = "property",
	.M_Value  = "m-value",
	.Nested   = "nested",
}

// What an m-value column holds a value for.
M_Value_Scope :: enum u8 {
	// Every vertex of every feature that the column marks present.
	Vertex,
	// Every triangle of every mesh that the column marks present.
	Triangle,
}

@(private)
m_value_scope_from_byte :: proc(value: u8) -> (scope: M_Value_Scope, err: Mlt_Error) {
	if value > u8(max(M_Value_Scope)) {
		return {}, Mlt_Error_Invalid_M_Value_Scope(value)
	}
	return M_Value_Scope(value), nil
}

// The height of one unit of a z coordinate: 10 to this power of meters, from
// -3 to 4.
Z_Step :: distinct i8

// The height that `z` units of this step reach, in meters.
//
// Always the `f64` closest to the exact decimal: every scale is exact.
@(require_results)
z_step_elevation :: proc(self: Z_Step, z: i32) -> f64 {
	scale := f64(1)
	for _ in 0 ..< abs(i8(self)) {
		scale *= 10
	}
	return f64(z) / scale if self < 0 else f64(z) * scale
}

// What a height is measured from.
// derive(Debug)
Height_Mode :: enum u8 {
	// The datum of the tileset, such as sea level.
	Absolute,
	// The ground below the vertex.
	Ground,
}

// How the z coordinates of a layer read as heights.
Z_Axis :: struct {
	step: Z_Step,
	mode: Height_Mode,
}

// The byte's bits that hold the step, as its power of 10 less the least one.
@(private = "file")
Z_CODE_STEP_MASK :: u8(0b0111)

// Set for heights above the ground.
@(private = "file")
Z_CODE_GROUND :: u8(0b1000)

@(private)
z_axis_from_code :: proc(code: u8) -> (axis: Z_Axis, err: Mlt_Error) {
	if code & ~(Z_CODE_STEP_MASK | Z_CODE_GROUND) != 0 {
		return {}, Mlt_Error_Invalid_Z_Code(code)
	}
	return {step = Z_Step(code & Z_CODE_STEP_MASK) - 3, mode = .Ground if code & Z_CODE_GROUND != 0 else .Absolute},
		nil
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
