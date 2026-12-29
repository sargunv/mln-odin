package mln_third_party_harfrust

import "base:intrinsics"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Converts font units to the configured font scale.
//
// The conversion uses the scale set on `Shaper_Font` and follows HarfBuzz's
// rounding rules for glyph metrics and shaping. `SCALE_DEFAULT` changes
// nothing.
Scale :: struct {
	x_mult:  i64,
	y_mult:  i64,
	x_multf: f32,
	y_multf: f32,
}

// The identity conversion.
SCALE_DEFAULT :: Scale {
	x_mult  = 1 << 16,
	y_mult  = 1 << 16,
	x_multf = 1.0,
	y_multf = 1.0,
}

// Creates a conversion from font units to the requested scale (`{x, y}`).
//
// Returns an identity conversion if `scale` is nil or `upem` is zero.
scale_make :: proc "contextless" (scale: Maybe([2]i32), upem: i32) -> Scale {
	xy, has_scale := scale.?
	if !has_scale || upem == 0 {
		// When scale is not configured, or upem is zero, return results
		// in font units.
		return SCALE_DEFAULT
	}
	return {
		x_mult = (i64(xy.x) << 16) / i64(upem),
		y_mult = (i64(xy.y) << 16) / i64(upem),
		x_multf = f32(xy.x) / f32(upem),
		y_multf = f32(xy.y) / f32(upem),
	}
}

// Converts a horizontal distance from font units.
scale_scale_x :: #force_inline proc "contextless" (self: ^Scale, x: i32) -> i32 {
	return scale_by_mult(x, self.x_mult)
}

// Converts a vertical distance from font units.
scale_scale_y :: #force_inline proc "contextless" (self: ^Scale, y: i32) -> i32 {
	return scale_by_mult(y, self.y_mult)
}

// Scales a fractional (font-unit) value, matching HarfBuzz's `em_scalef`
// (`roundf(v * scale / upem)`).
@(private)
scale_x_f :: #force_inline proc "contextless" (self: ^Scale, x: f32) -> i32 {
	return support.saturating_cast(i32, support.round(x * self.x_multf))
}

@(private)
scale_y_f :: #force_inline proc "contextless" (self: ^Scale, y: f32) -> i32 {
	return support.saturating_cast(i32, support.round(y * self.y_multf))
}

// Clamps a scaled advance to the sign of its scale. This applies the
// unsigned font-unit bound while preserving deliberately negative scales.
@(private)
scale_clamp_x_advance :: proc "contextless" (self: ^Scale, advance: i32) -> i32 {
	return scale_clamp_advance(advance, self.x_multf)
}

@(private)
scale_clamp_y_advance :: proc "contextless" (self: ^Scale, advance: i32) -> i32 {
	return scale_clamp_advance(advance, self.y_multf)
}

@(private = "file")
scale_clamp_advance :: proc "contextless" (advance: i32, scale: f32) -> i32 {
	return min(advance, 0) if scale < 0 else max(advance, 0)
}

// Scales glyph extents using HarfBuzz's corner rounding.
//
// Floors the near corners and ceils the far corners before calculating
// width and height.
scale_extents :: proc "contextless" (self: ^Scale, extents: Glyph_Extents) -> Glyph_Extents {
	extents := extents
	x1 := f32(extents.x_bearing) * self.x_multf
	y1 := f32(extents.y_bearing) * self.y_multf
	x2 := f32(i64(extents.x_bearing) + i64(extents.width)) * self.x_multf
	y2 := f32(i64(extents.y_bearing) + i64(extents.height)) * self.y_multf
	rx1 := support.floor(x1)
	ry1 := support.floor(y1)
	rx2 := support.ceil(x2)
	ry2 := support.ceil(y2)
	extents.x_bearing = support.saturating_cast(i32, rx1)
	extents.y_bearing = support.saturating_cast(i32, ry1)
	extents.width = support.saturating_cast(i32, f64(rx2) - f64(rx1))
	extents.height = support.saturating_cast(i32, f64(ry2) - f64(ry1))
	return extents
}

@(private = "file")
scale_by_mult :: #force_inline proc "contextless" (value: i32, mult: i64) -> i32 {
	return i32((i64(value) * mult + 32768) >> 16) // Keeps the low 32 bits.
}

// What `read_fonts.glyph_metrics_scaled` takes beside a `Scale`.
@(private, rodata)
scale_type := read_fonts.Scale_Type(Scale, i32) {
	add = proc(a, b: i32) -> i32 {return intrinsics.saturating_add(a, b)},
	sub = proc(a, b: i32) -> i32 {return intrinsics.saturating_sub(a, b)},
	half = proc(value: i32) -> i32 {return value >> 1},
	scale_x = proc(self: ^Scale, value: font_types.F48_Dot16) -> i32 {
		if intrinsics.count_trailing_zeros(i64(value)) >= 16 {
			return scale_scale_x(self, font_types.f48_dot16_to_i32(value))
		}
		return scale_x_f(self, font_types.f48_dot16_to_f32(value))
	},
	scale_y = proc(self: ^Scale, value: font_types.F48_Dot16) -> i32 {
		if intrinsics.count_trailing_zeros(i64(value)) >= 16 {
			return scale_scale_y(self, font_types.f48_dot16_to_i32(value))
		}
		return scale_y_f(self, font_types.f48_dot16_to_f32(value))
	},
	scale_glyph_extents = scale_scale_glyph_extents,
	scale_rect = scale_scale_rect,
}

@(private = "file")
scale_scale_glyph_extents :: proc(
	self: ^Scale,
	extents: read_fonts.Glyph_Extents(font_types.F48_Dot16),
) -> read_fonts.Glyph_Extents(i32) {
	left := support.floor(font_types.f48_dot16_to_f32(extents.x_bearing) * self.x_multf)
	top := support.floor(font_types.f48_dot16_to_f32(extents.y_bearing) * self.y_multf)
	right := support.ceil(font_types.f48_dot16_to_f32(extents.x_bearing + extents.width) * self.x_multf)
	bottom := support.ceil(font_types.f48_dot16_to_f32(extents.y_bearing - extents.height) * self.y_multf)
	return {
		x_bearing = support.saturating_cast(i32, left),
		y_bearing = support.saturating_cast(i32, top),
		width = support.saturating_cast(i32, f64(right) - f64(left)),
		height = support.saturating_cast(i32, f64(top) - f64(bottom)),
	}
}

@(private = "file")
scale_scale_rect :: proc(
	self: ^Scale,
	bounds: font_types.Bounding_Box(font_types.F48_Dot16),
) -> font_types.Bounding_Box(i32) {
	return {
		x_min = scale_x_f(self, font_types.f48_dot16_to_f32(bounds.x_min)),
		y_min = scale_y_f(self, font_types.f48_dot16_to_f32(bounds.y_min)),
		x_max = scale_x_f(self, font_types.f48_dot16_to_f32(bounds.x_max)),
		y_max = scale_y_f(self, font_types.f48_dot16_to_f32(bounds.y_max)),
	}
}
