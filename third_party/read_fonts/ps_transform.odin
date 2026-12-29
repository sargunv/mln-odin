package mln_third_party_read_fonts

// Font transform types.

import "base:intrinsics"
import "mln:support"
import font_types "mln:third_party/font_types"

// A fixed point font matrix.
Font_Matrix :: font_types.Matrix(font_types.Fixed)

// Simple fixed point matrix multiplication with a scaling factor.
//
// Note: this transforms the translation component of `b` by the upper 2x2 of
// `a`. This matches the offset transform FreeType uses when concatenating
// the matrices from the top and font dicts.
@(private)
combine_scaled :: proc(a, b: ^Font_Matrix, scale: i32) -> Font_Matrix {
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/base/ftcalc.c#L719>
	ae := font_types.matrix_elements(a)
	be := font_types.matrix_elements(b)
	val := font_types.fixed_from_i32(scale)
	xx := font_types.fixed_mul_div(ae[0], be[0], val) + font_types.fixed_mul_div(ae[2], be[1], val)
	yx := font_types.fixed_mul_div(ae[1], be[0], val) + font_types.fixed_mul_div(ae[3], be[1], val)
	xy := font_types.fixed_mul_div(ae[0], be[2], val) + font_types.fixed_mul_div(ae[2], be[3], val)
	yy := font_types.fixed_mul_div(ae[1], be[2], val) + font_types.fixed_mul_div(ae[3], be[3], val)
	x := be[4]
	y := be[5]
	dx := font_types.fixed_mul_div(x, ae[0], val) + font_types.fixed_mul_div(y, ae[2], val)
	dy := font_types.fixed_mul_div(x, ae[1], val) + font_types.fixed_mul_div(y, ae[3], val)
	return font_types.matrix_from_elements([6]font_types.Fixed{xx, yx, xy, yy, dx, dy})
}

// Check for a degenerate matrix.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/base/ftcalc.c#L725>
@(private)
is_degenerate :: proc(matrix_: ^Font_Matrix) -> bool {
	elements := font_types.matrix_elements(matrix_)
	xx := i64(i32(elements[0]))
	yx := i64(i32(elements[1]))
	xy := i64(i32(elements[2]))
	yy := i64(i32(elements[3]))
	val := abs(xx) | abs(yx) | abs(xy) | abs(yy)
	if val == 0 || val > 0x7FFFFFFF {
		return true
	}
	// Scale the matrix to avoid temp1 overflow
	msb := 32 - u32(intrinsics.count_leading_zeros(i32(val))) - 1
	shift := i32(msb) - 12
	if shift > 0 {
		xx >>= uint(shift)
		xy >>= uint(shift)
		yx >>= uint(shift)
		yy >>= uint(shift)
	}
	temp1 := 32 * abs(xx * yy - xy * yx)
	temp2 := (xx * xx) + (xy * xy) + (yx * yx) + (yy * yy)
	return temp1 <= temp2
}

// Combination of a matrix and optional scale.
//
// Its default is `PS_TRANSFORM_IDENTITY`, not the zero value.
Ps_Transform :: struct {
	// Affine font matrix.
	matrix_: Font_Matrix `debug:"matrix"`,
	// Fixed point scale factor.
	//
	// This is assumed to convert from font units to 26.6 values.
	scale:   Maybe(font_types.Fixed),
}

// The transform that doesn't modify coordinates or metrics.
PS_TRANSFORM_IDENTITY :: Ps_Transform {
	matrix_ = {xx = font_types.FIXED_ONE, yy = font_types.FIXED_ONE},
}

// An identity matrix and no scale.
PS_TRANSFORM_DEFAULT :: PS_TRANSFORM_IDENTITY

// Computes a scale factor for the given ppem and upem values.
ps_transform_compute_scale :: proc(ppem: f32, upem: i32) -> font_types.Fixed {
	return font_types.fixed_div(
		font_types.Fixed(support.saturating_cast(i32, ppem * 64.0)),
		font_types.Fixed(max(upem, 1)),
	)
}

// Applies the transform to a horizontal metric such as an advance
// width.
ps_transform_h_metric :: proc(self: ^Ps_Transform, metric: font_types.Fixed) -> font_types.Fixed {
	m := font_types.Fixed(font_types.fixed_to_i32(metric))
	if self.matrix_.xx != font_types.FIXED_ONE {
		// x scale
		font_types.fixed_mul_assign(&m, self.matrix_.xx)
	}
	// x translation
	m += self.matrix_.dx
	if scale, ok := self.scale.?; ok {
		// Multiplying by scale converts to 26.6 but we want to keep the
		// result in 16.16
		return font_types.fixed_mul(m, scale) << 10
	}
	// Metric is currently in font units. Convert back to 16.16
	return m << 16
}

// An affine matrix with a scaling factor.
Scaled_Font_Matrix :: struct {
	// The matrix.
	matrix_: Font_Matrix `debug:"matrix"`,
	// The dynamic scale factor used when parsing this matrix.
	scale:   i32,
}

// Parses a font matrix using dynamic scaling factors.
//
// Returns the matrix and an adjusted upem factor; `ok` is false for a malformed
// or singular matrix, and where the factors differ too much.
@(private)
scaled_font_matrix_parse :: proc(cursor: ^Cursor) -> (value: Scaled_Font_Matrix, ok: bool) {
	values: [6]font_types.Fixed
	scalings: [6]i32
	max_scaling := min(i32)
	min_scaling := max(i32)
	for &v, i in values {
		err: Error
		v, scalings[i], err = parse_fixed_dynamic(cursor)
		if err != .None {
			return
		}
		if v != font_types.FIXED_ZERO {
			max_scaling = max(max_scaling, scalings[i])
			min_scaling = min(min_scaling, scalings[i])
		}
	}
	if !(-9 <= max_scaling && max_scaling <= 0) || (max_scaling - min_scaling < 0) || (max_scaling - min_scaling) > 9 {
		return
	}
	for &v, i in values {
		if v == font_types.FIXED_ZERO {
			continue
		}
		divisor := bcd_power_tens[max_scaling - scalings[i]]
		half_divisor := divisor >> 1
		if v < font_types.FIXED_ZERO {
			half_divisor = -half_divisor
		}
		v = font_types.Fixed(intrinsics.saturating_add(i32(v), half_divisor) / divisor)
	}
	matrix_ := font_types.matrix_from_elements(values)
	// Check for a degenerate matrix
	if is_degenerate(&matrix_) {
		return
	}
	return {matrix_ = matrix_, scale = bcd_power_tens[-max_scaling]}, true
}

// Concatenates this matrix, from a top dictionary, with `sub`, from a
// font dictionary, and normalizes the result.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/cff/cffobjs.c#L746>
@(require_results)
scaled_font_matrix_combine :: proc(self: ^Scaled_Font_Matrix, sub: ^Scaled_Font_Matrix) -> Scaled_Font_Matrix {
	scaling := min(self.scale, sub.scale) if self.scale > 1 && sub.scale > 1 else 1
	matrix_ := combine_scaled(&self.matrix_, &sub.matrix_, scaling)
	scale := font_types.fixed_mul_div(
		font_types.Fixed(sub.scale),
		font_types.Fixed(self.scale),
		font_types.Fixed(scaling),
	)
	combined := Scaled_Font_Matrix {
		matrix_ = matrix_,
		scale   = i32(scale),
	}
	return scaled_font_matrix_normalize(&combined)
}

// Compute a new font matrix and UPEM scale factor where the Y scale of
// the matrix is 1.0.
@(require_results)
scaled_font_matrix_normalize :: proc(self: ^Scaled_Font_Matrix) -> Scaled_Font_Matrix {
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/cff/cffobjs.c#L727>
	matrix_ := font_types.matrix_elements(&self.matrix_)
	scaled_upem := self.scale
	// Use yx if yy is zero
	factor := font_types.fixed_abs(matrix_[3] if matrix_[3] != font_types.FIXED_ZERO else matrix_[1])
	if factor != font_types.FIXED_ONE {
		scaled_upem = i32(font_types.fixed_div(font_types.Fixed(scaled_upem), factor))
		for &value in matrix_ {
			font_types.fixed_div_assign(&value, factor)
		}
	}
	// FT shifts off the fractional parts of the translation?
	for &offset in matrix_[4:6] {
		offset >>= 16
	}
	return {matrix_ = font_types.matrix_from_elements(matrix_), scale = scaled_upem}
}
