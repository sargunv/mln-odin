// Port of the values the circle layer's properties hold (crates/core/style/src/color.rs,
// types.rs), with their `ValueConverter::INTERPOLATED` (expression/value.rs).
package mln_style

import mln_wire "../wire"

// derive(Wire)
Color :: distinct [4]f32

color_black :: proc() -> Color {
	return {0, 0, 0, 1}
}

// derive(Debug, Wire)
Alignment_Type :: enum u8 {
	Map,
	Viewport,
	Auto,
}

// derive(Debug, Wire)
Translate_Anchor_Type :: enum u8 {
	Map,
	Viewport,
}

// Rust `pub type CirclePitchScaleType = TranslateAnchorType`: one type, whose impls derive_gen
// finds through the alias.
Circle_Pitch_Scale_Type :: Translate_Anchor_Type

// Explicit values, as a C enum's: Rust order still gives the Wire tags.
// derive(Debug, Wire)
Text_Writing_Mode_Type :: enum u8 {
	Horizontal = 1,
	Vertical   = 2, // debug:"VerticalMode"
}

// impl(ValueConverter)
f32_interpolated :: proc($T: typeid) -> bool where T == f32 {
	return true
}

// impl(ValueConverter)
color_interpolated :: proc($T: typeid) -> bool where T == Color {
	return true
}

// Rust `impl<T: ValueConverter, const N: usize> ValueConverter for [T; N]`.
// impl(ValueConverter)
array_interpolated :: proc($T: typeid/[$N]$E) -> bool {
	return value_converter_interpolated(E)
}

// Rust `impl<T: Wire + Default + Copy, const N: usize> Wire for [T; N]`, here so that its
// items reach this package's impls.
// impl(Wire)
array_write :: proc(self: ^[$N]$E, w: ^mln_wire.Writer) {
	for &item in self {
		wire_write(&item, w)
	}
}

// impl(Wire)
array_read :: proc($T: typeid/[$N]$E, r: ^mln_wire.Reader) -> (value: T, ok: bool) {
	for &item in value {
		item = wire_read(E, r) or_return
	}
	return value, true
}

// impl(ValueConverter)
alignment_type_interpolated :: proc($T: typeid) -> bool where T == Alignment_Type {
	return false
}

// impl(ValueConverter)
translate_anchor_type_interpolated :: proc($T: typeid) -> bool where T == Translate_Anchor_Type {
	return false
}

// impl(Interpolate)
f32_interpolate :: proc(a, b: f32, t: f64) -> f32 {
	return a + (b - a) * f32(t)
}

// impl(Interpolate)
color_interpolate :: proc(a, b: Color, t: f64) -> Color {
	return a + (b - a) * Color(f32(t))
}
