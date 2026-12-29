package mln_third_party_read_fonts

// Coordinate representation and rounding policy.
//
// A scale holds the arithmetic that differs between target coordinate types.
// Loading takes the same steps whichever one is in use.
//
// Three are provided:
//
// - `Outline_Scale26_Dot6` matches FreeType: 26.6 coordinates, 16.16
//   deltas, and rounding where FreeType rounds.
// - `Outline_Scale_F32` matches HarfBuzz: floating point throughout, no
//   rounding.
// - `Unscaled` stays in font units, which is what an autohinter needs. It
//   matches `Outline_Scale26_Dot6` at no size, without the round trip
//   through 26.6.
//
// A scale is a type with a member in each of the proc groups
// `outline_scale_<method>`. Generic code also takes the scale's coordinate type
// `C` and delta type `D`: `F26_Dot6` and `Fixed`, `f32` and `f32`, and `i32`
// and `Fixed` respectively. `outline_scale_needs_unscaled($S)` is true if the
// scale keeps a parallel copy of the points in font units, which hinting needs
// and which sparse delta interpolation uses as its reference coordinates.
//
// These are the only scales: `outline_scale_load_simple_points` takes a type
// that this package does not export.

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// The axes of a composite component's offset that are rounded to the pixel
// grid.
//
// This applies when the component has the `ROUND_XY_TO_GRID` flag. The
// hinter selects the axes through `hinter_round_composite_x_offset`.
@(private)
Offset_Rounding :: struct {
	x: bool,
	y: bool,
}

// Everything `outline_scale_load_simple_points` needs beyond the glyph
// itself. `C` and `D` are the scale's coordinate and delta types.
//
// Every slice and pointer borrows the load's buffers or the font data and is
// valid until `outline_scale_load_simple_points` returns.
@(private)
Simple_Pass :: struct($C, $D: typeid) {
	// The glyph being read.
	glyph:        ^Simple_Glyph, // Borrowed: valid until the pass returns.
	// Output coordinates, sized for the glyph's points plus phantom points.
	scaled:       []font_types.Point(C), // Borrowed: valid until the pass returns.
	// Font unit coordinates, empty unless `outline_scale_needs_unscaled`.
	unscaled:     []font_types.Point(i32), // Borrowed: valid until the pass returns.
	// Point flags, the same length as `scaled`.
	flags:        []Point_Flags, // Borrowed: valid until the pass returns.
	// Contour end points, already read and relative to this glyph.
	contours:     []u16, // Borrowed: valid until the pass returns.
	// The phantom points to append, in font units.
	phantom:      [PHANTOM_POINT_COUNT]font_types.Point(C),
	// Delta and interpolation buffers, empty for a static instance.
	deltas:       Delta_Buffers(D),
	// The variation data to apply, or nil if this glyph has none.
	var_data:     Maybe(Glyph_Variation_Data),
	// True if the font varies, whatever this glyph has.
	//
	// A glyph with no variation data still takes the delta path, on zeroed
	// deltas, because the two paths round differently.
	varies:       bool,
	// Normalized variation coordinates, empty for a static instance.
	coords:       []font_types.F2_Dot14, // Borrowed: valid until the pass returns.
	// Cached shared tuple scalars at `coords`.
	gvar_scalars: []font_types.Fixed, // Borrowed: valid until the pass returns.
	// True if the font has `HVAR`, which changes how FreeType rounds the
	// deltas it applies to phantom points.
	has_hvar:     bool,
	// True if the loaded outline will be hinted.
	is_hinted:    bool,
}

// FreeType: 26.6 coordinates, 16.16 deltas.

// Scales font units to 26.6 fixed point, reproducing FreeType's arithmetic.
Outline_Scale26_Dot6 :: struct {
	scale:     font_types.Fixed,
	is_scaled: bool,
}

// Creates a scale for the given size in pixels per em.
//
// nil produces an unscaled outline with coordinates expressed in 26.6.
outline_scale26_dot6_make :: proc(ppem: Maybe(f32), units_per_em: u16) -> Outline_Scale26_Dot6 {
	if ppem, ok := ppem.?; ok && units_per_em > 0 {
		return {
			scale = font_types.fixed_div(
				font_types.Fixed(saturating_cast(i32, ppem * 64)),
				font_types.Fixed(i32(units_per_em)),
			),
			is_scaled = true,
		}
	}
	return {scale = font_types.Fixed(0x10000)}
}

// Multiplies a raw value, in font units or 26.6, by the scale factor.
//
// The factor converts as it scales, so this serves both cases.
@(private = "file")
outline_scale26_dot6_mul :: proc(self: ^Outline_Scale26_Dot6, value: i32) -> font_types.F26_Dot6 {
	return font_types.F26_Dot6(i32(font_types.fixed_mul(font_types.Fixed(value), self.scale)))
}

@(private = "file")
outline_scale26_dot6_mul_point :: proc(
	self: ^Outline_Scale26_Dot6,
	value: font_types.Point(i32),
) -> font_types.Point(font_types.F26_Dot6) {
	return {outline_scale26_dot6_mul(self, value.x), outline_scale26_dot6_mul(self, value.y)}
}

// Scales a point in font units that carries a delta, given in 26.6.
//
// The scale factor has an i32 to 26.6 conversion built into it, so the
// product is shifted back down afterwards.
@(private = "file")
outline_scale26_dot6_mul_point_with_delta :: proc(
	self: ^Outline_Scale26_Dot6,
	font_units: font_types.Point(i32),
	delta: font_types.Point(font_types.F26_Dot6),
) -> font_types.Point(font_types.F26_Dot6) {
	sum := font_types.point_add(
		font_types.Point(font_types.F26_Dot6) {
			font_types.f26_dot6_from_i32(font_units.x),
			font_types.f26_dot6_from_i32(font_units.y),
		},
		delta,
	)
	scaled := outline_scale26_dot6_mul_point(self, {i32(sum.x), i32(sum.y)})
	return {
		font_types.F26_Dot6(font_types.f26_dot6_to_i32(scaled.x)),
		font_types.F26_Dot6(font_types.f26_dot6_to_i32(scaled.y)),
	}
}

// impl(OutlineScale)
outline_scale26_dot6_needs_unscaled :: proc($T: typeid) -> bool where T == Outline_Scale26_Dot6 {
	return true
}

// True if a size was supplied. When false the outline comes back in font
// units, expressed in the scale's coordinate type.
// impl(OutlineScale)
outline_scale26_dot6_is_scaled :: proc(self: ^Outline_Scale26_Dot6) -> bool {
	return self.is_scaled
}

// Converts a font unit value into the representation phantom points use
// before they are scaled.
// impl(OutlineScale)
outline_scale26_dot6_phantom_from_font_units :: proc(self: ^Outline_Scale26_Dot6, value: i32) -> font_types.F26_Dot6 {
	return font_types.F26_Dot6(value)
}

// Reinterprets an output coordinate as the integer a hinter's font unit
// buffer holds.
//
// A composite has no font unit points of its own, so FreeType fills that
// buffer with the loaded coordinates as they stand. For
// `Outline_Scale26_Dot6` that means raw fixed point bits rather than font
// units, which is what the interpreter expects.
// impl(OutlineScale)
outline_scale26_dot6_coord_to_hinting_raw :: proc(self: ^Outline_Scale26_Dot6, value: font_types.F26_Dot6) -> i32 {
	return i32(value)
}

// Scales a phantom point that still holds font units.
// impl(OutlineScale)
outline_scale26_dot6_scale_phantom :: proc(
	self: ^Outline_Scale26_Dot6,
	point: font_types.Point(font_types.F26_Dot6),
) -> font_types.Point(font_types.F26_Dot6) {
	if self.is_scaled {
		return outline_scale26_dot6_mul_point(self, {i32(point.x), i32(point.y)})
	}
	return {font_types.f26_dot6_from_i32(i32(point.x)), font_types.f26_dot6_from_i32(i32(point.y))}
}

// Adds a composite glyph's phantom point delta.
// impl(OutlineScale)
outline_scale26_dot6_add_phantom_delta :: proc(
	self: ^Outline_Scale26_Dot6,
	point: font_types.Point(font_types.F26_Dot6),
	delta: font_types.Point(font_types.Fixed),
) -> font_types.Point(font_types.F26_Dot6) {
	// FreeType rounds off the fractional part of a composite's deltas.
	return font_types.point_add(
		point,
		font_types.Point(font_types.F26_Dot6) {
			font_types.F26_Dot6(font_types.fixed_to_i32(delta.x)),
			font_types.F26_Dot6(font_types.fixed_to_i32(delta.y)),
		},
	)
}

// Rounds a phantom point, which FreeType does before hinting.
// impl(OutlineScale)
outline_scale26_dot6_round_phantom :: proc(
	self: ^Outline_Scale26_Dot6,
	point: font_types.Point(font_types.F26_Dot6),
) -> font_types.Point(font_types.F26_Dot6) {
	return {font_types.f26_dot6_round(point.x), font_types.f26_dot6_round(point.y)}
}

// Sets the phantom points of a glyph with no outline.
//
// `deltas` are this glyph's phantom point deltas, if the font is variable
// and has them. They apply whether or not the font has
// `HVAR`: the phantom points are seeded from unvaried metrics, so `gvar` is
// their only source of variation.
// impl(OutlineScale)
outline_scale26_dot6_load_empty_phantom :: proc(
	self: ^Outline_Scale26_Dot6,
	phantom: ^[PHANTOM_POINT_COUNT]font_types.Point(font_types.F26_Dot6),
	deltas: Maybe([PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed)),
) {
	font_units: [PHANTOM_POINT_COUNT]font_types.Point(i32)
	for point, i in phantom {
		font_units[i] = {i32(point.x), i32(point.y)}
	}
	if deltas, ok := deltas.?; ok {
		font_types.point_add_assign(
			&font_units[0],
			font_types.Point(i32){font_types.fixed_to_i32(deltas[0].x), font_types.fixed_to_i32(deltas[0].y)},
		)
		font_types.point_add_assign(
			&font_units[1],
			font_types.Point(i32){font_types.fixed_to_i32(deltas[1].x), font_types.fixed_to_i32(deltas[1].y)},
		)
	}
	for &out, i in phantom {
		if self.is_scaled {
			out = outline_scale26_dot6_mul_point(self, font_units[i])
		} else {
			out = {font_types.f26_dot6_from_i32(font_units[i].x), font_types.f26_dot6_from_i32(font_units[i].y)}
		}
	}
}

// Reads a simple glyph's points, applies variation deltas, appends the
// phantom points and writes the scaled result.
//
// Returns the phantom points as they ended up, which the caller carries
// forward.
// impl(OutlineScale)
outline_scale26_dot6_load_simple_points :: proc(
	self: ^Outline_Scale26_Dot6,
	pass: Simple_Pass(font_types.F26_Dot6, font_types.Fixed),
) -> (
	phantom: [PHANTOM_POINT_COUNT]font_types.Point(font_types.F26_Dot6),
	err: Error,
) {
	pass := pass
	glyph := pass.glyph
	scaled := pass.scaled
	unscaled := pass.unscaled
	flags := pass.flags
	contours := pass.contours
	deltas := &pass.deltas
	phantom_start := simple_glyph_num_points(glyph)
	// Phantom points hold font units in the low bits until they are scaled.
	raw_phantom: [PHANTOM_POINT_COUNT]font_types.Point(i32)
	for point, i in pass.phantom {
		raw_phantom[i] = {i32(point.x), i32(point.y)}
	}
	error_from_read_error(read_points_and_phantom(glyph, unscaled, flags, &raw_phantom)) or_return
	have_deltas :=
		pass.varies && simple_deltas(pass.var_data, pass.coords, pass.gvar_scalars, unscaled, flags, contours, deltas)
	if self.is_scaled {
		if have_deltas {
			for i in 0 ..< min(len(scaled), len(unscaled), len(deltas.deltas)) {
				delta := deltas.deltas[i]
				scaled[i] = outline_scale26_dot6_mul_point_with_delta(
					self,
					unscaled[i],
					{font_types.fixed_to_f26dot6(delta.x), font_types.fixed_to_f26dot6(delta.y)},
				)
			}
			// FreeType applies different rounding to HVAR deltas. Since we
			// only use gvar, mimic that for phantom point deltas when an
			// HVAR table is present.
			if pass.has_hvar {
				phantom_scaled := scaled[phantom_start:]
				phantom_unscaled := unscaled[phantom_start:]
				phantom_deltas := deltas.deltas[phantom_start:]
				for i in 0 ..< min(len(phantom_scaled), len(phantom_unscaled), len(phantom_deltas)) {
					// Whole font units, rather than the 26.6 above.
					delta := phantom_deltas[i]
					phantom_scaled[i] = outline_scale26_dot6_mul_point_with_delta(
						self,
						phantom_unscaled[i],
						{
							font_types.f26_dot6_from_i32(font_types.fixed_to_i32(delta.x)),
							font_types.f26_dot6_from_i32(font_types.fixed_to_i32(delta.y)),
						},
					)
				}
			}
			if pass.is_hinted {
				// Hinting reads the font unit points, so those need the
				// deltas as well.
				fold_deltas_into_font_units(unscaled, deltas.deltas)
			}
		} else {
			for i in 0 ..< min(len(scaled), len(unscaled)) {
				scaled[i] = outline_scale26_dot6_mul_point(self, unscaled[i])
			}
		}
	} else {
		if have_deltas {
			fold_deltas_into_font_units(unscaled, deltas.deltas)
		}
		// Unlike FreeType, we also return unscaled outlines in 26.6.
		for i in 0 ..< min(len(scaled), len(unscaled)) {
			scaled[i] = {font_types.f26_dot6_from_i32(unscaled[i].x), font_types.f26_dot6_from_i32(unscaled[i].y)}
		}
	}
	if !copy_phantom(phantom[:], scaled, phantom_start) {
		return {}, .Malformed
	}
	return phantom, .None
}

// Applies a component's 2x2 transform to points that have already been
// placed.
//
// Takes the whole slice so a scale converts the transform once rather than
// once per point.
// impl(OutlineScale)
outline_scale26_dot6_transform_points :: proc(
	self: ^Outline_Scale26_Dot6,
	points: []font_types.Point(font_types.F26_Dot6),
	transform: ^Transform,
) {
	t := fixed_transform_make(transform)
	if self.is_scaled {
		for &point in points {
			p := font_types.Point(font_types.Fixed){font_types.Fixed(i32(point.x)), font_types.Fixed(i32(point.y))}
			x := font_types.fixed_mul(p.x, t.xx) + font_types.fixed_mul(p.y, t.xy)
			y := font_types.fixed_mul(p.x, t.yx) + font_types.fixed_mul(p.y, t.yy)
			point = {font_types.F26_Dot6(i32(x)), font_types.F26_Dot6(i32(y))}
		}
	} else {
		// This juggling is necessary because, unlike FreeType, we also
		// return unscaled outlines in 26.6 format.
		for &point in points {
			p := font_types.Point(font_types.Fixed) {
				font_types.Fixed(font_types.f26_dot6_to_i32(point.x)),
				font_types.Fixed(font_types.f26_dot6_to_i32(point.y)),
			}
			x := font_types.fixed_mul(p.x, t.xx) + font_types.fixed_mul(p.y, t.xy)
			y := font_types.fixed_mul(p.x, t.yx) + font_types.fixed_mul(p.y, t.yy)
			point = {font_types.f26_dot6_from_i32(i32(x)), font_types.f26_dot6_from_i32(i32(y))}
		}
	}
}

// Computes the translation for a component given as an offset.
//
// `scale_offset` is set when the component carries
// `SCALED_COMPONENT_OFFSET` without `UNSCALED_COMPONENT_OFFSET`, `delta` is
// the component's variation delta if there is one, and `rounding` selects
// the axes that are rounded to the pixel grid. No axis is rounded unless the
// component carries `ROUND_XY_TO_GRID` and the outline is being hinted.
// impl(OutlineScale)
outline_scale26_dot6_component_offset :: proc(
	self: ^Outline_Scale26_Dot6,
	offset: font_types.Point(i32),
	transform: ^Transform,
	scale_offset: bool,
	delta: Maybe(font_types.Point(font_types.Fixed)),
	rounding: Offset_Rounding,
) -> font_types.Point(font_types.F26_Dot6) {
	x, y := offset.x, offset.y
	if scale_offset {
		t := fixed_transform_make(transform)
		// FreeType uses a fixed point multiplication here. Scale x by the
		// magnitude of the x basis and y by the y basis.
		x = i32(font_types.fixed_mul(font_types.Fixed(x), hypot_fixed(t.xx, t.xy)))
		y = i32(font_types.fixed_mul(font_types.Fixed(y), hypot_fixed(t.yy, t.yx)))
	}
	if delta, ok := delta.?; ok {
		// For composite glyphs, we copy FreeType and round off the
		// fractional parts of deltas.
		x += font_types.fixed_to_i32(delta.x)
		y += font_types.fixed_to_i32(delta.y)
	}
	if self.is_scaled {
		offset := outline_scale26_dot6_mul_point(self, {x, y})
		if rounding.x {
			offset.x = font_types.f26_dot6_round(offset.x)
		}
		if rounding.y {
			offset.y = font_types.f26_dot6_round(offset.y)
		}
		return offset
	}
	return {font_types.f26_dot6_from_i32(x), font_types.f26_dot6_from_i32(y)}
}

// HarfBuzz: floating point throughout.

// Scales font units to floating point pixels, reproducing HarfBuzz's
// arithmetic.
Outline_Scale_F32 :: struct {
	scale: f32,
}

// Creates a scale for the given size in pixels per em.
outline_scale_f32_make :: proc(ppem: Maybe(f32), units_per_em: u16) -> Outline_Scale_F32 {
	if ppem, ok := ppem.?; ok && units_per_em > 0 {
		return {scale = ppem / f32(units_per_em)}
	}
	return {scale = 1}
}

// impl(OutlineScale)
outline_scale_f32_needs_unscaled :: proc($T: typeid) -> bool where T == Outline_Scale_F32 {
	return false
}

// impl(OutlineScale)
outline_scale_f32_is_scaled :: proc(self: ^Outline_Scale_F32) -> bool {
	return self.scale != 1.0
}

// impl(OutlineScale)
outline_scale_f32_phantom_from_font_units :: proc(self: ^Outline_Scale_F32, value: i32) -> f32 {
	return f32(value)
}

// impl(OutlineScale)
outline_scale_f32_coord_to_hinting_raw :: proc(self: ^Outline_Scale_F32, value: f32) -> i32 {
	return saturating_cast(i32, value)
}

// impl(OutlineScale)
outline_scale_f32_scale_phantom :: proc(
	self: ^Outline_Scale_F32,
	point: font_types.Point(f32),
) -> font_types.Point(f32) {
	if self.scale != 1.0 {
		return font_types.point_mul_scalar(point, self.scale)
	}
	return point
}

// impl(OutlineScale)
outline_scale_f32_add_phantom_delta :: proc(
	self: ^Outline_Scale_F32,
	point: font_types.Point(f32),
	delta: font_types.Point(f32),
) -> font_types.Point(f32) {
	return font_types.point_add(point, delta)
}

// impl(OutlineScale)
outline_scale_f32_round_phantom :: proc(
	self: ^Outline_Scale_F32,
	point: font_types.Point(f32),
) -> font_types.Point(f32) {
	return point
}

// impl(OutlineScale)
outline_scale_f32_load_empty_phantom :: proc(
	self: ^Outline_Scale_F32,
	phantom: ^[PHANTOM_POINT_COUNT]font_types.Point(f32),
	deltas: Maybe([PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed)),
) {
	font_units := phantom^
	// HarfBuzz has no equivalent of this, so it follows FreeType.
	if deltas, ok := deltas.?; ok {
		font_types.point_add_assign(
			&font_units[0],
			font_types.Point(f32){font_types.fixed_to_f32(deltas[0].x), font_types.fixed_to_f32(deltas[0].y)},
		)
		font_types.point_add_assign(
			&font_units[1],
			font_types.Point(f32){font_types.fixed_to_f32(deltas[1].x), font_types.fixed_to_f32(deltas[1].y)},
		)
	}
	for &out, i in phantom {
		out = font_types.point_mul_scalar(font_units[i], self.scale)
	}
}

// impl(OutlineScale)
outline_scale_f32_load_simple_points :: proc(
	self: ^Outline_Scale_F32,
	pass: Simple_Pass(f32, f32),
) -> (
	phantom: [PHANTOM_POINT_COUNT]font_types.Point(f32),
	err: Error,
) {
	pass := pass
	glyph := pass.glyph
	scaled := pass.scaled
	flags := pass.flags
	contours := pass.contours
	deltas := &pass.deltas
	// `Outline_Scale_F32` works in place: the points start out as font units
	// and are scaled at the end.
	phantom_start := simple_glyph_num_points(glyph)
	error_from_read_error(read_points_and_phantom(glyph, scaled, flags, &pass.phantom)) or_return
	if pass.varies && simple_deltas(pass.var_data, pass.coords, pass.gvar_scalars, scaled, flags, contours, deltas) {
		for i in 0 ..< min(len(scaled), len(deltas.deltas)) {
			font_types.point_add_assign(&scaled[i], deltas.deltas[i])
		}
	}
	if self.scale != 1.0 {
		for &point in scaled {
			font_types.point_mul_assign_scalar(&point, self.scale)
		}
	}
	if !copy_phantom(phantom[:], scaled, phantom_start) {
		return {}, .Malformed
	}
	return phantom, .None
}

// impl(OutlineScale)
outline_scale_f32_transform_points :: proc(
	self: ^Outline_Scale_F32,
	points: []font_types.Point(f32),
	transform: ^Transform,
) {
	xx, yx, xy, yy :=
		font_types.f2_dot14_to_f32(transform.xx),
		font_types.f2_dot14_to_f32(transform.yx),
		font_types.f2_dot14_to_f32(transform.xy),
		font_types.f2_dot14_to_f32(transform.yy)
	for &point in points {
		point = {point.x * xx + point.y * xy, point.x * yx + point.y * yy}
	}
}

// impl(OutlineScale)
outline_scale_f32_component_offset :: proc(
	self: ^Outline_Scale_F32,
	offset: font_types.Point(i32),
	transform: ^Transform,
	scale_offset: bool,
	delta: Maybe(font_types.Point(f32)),
	_rounding: Offset_Rounding,
) -> font_types.Point(f32) {
	x, y := f32(offset.x), f32(offset.y)
	if scale_offset {
		// FreeType implements hypot; we can just use the one of the C library.
		// Scale x by the magnitude of the x-basis, y by the y-basis.
		x *= support.hypot(font_types.f2_dot14_to_f32(transform.xx), font_types.f2_dot14_to_f32(transform.xy))
		y *= support.hypot(font_types.f2_dot14_to_f32(transform.yx), font_types.f2_dot14_to_f32(transform.yy))
	}
	offset := font_types.Point(f32){x, y}
	if delta, ok := delta.?; ok {
		// Composite deltas are in font units too, so this stays consistent.
		font_types.point_add_assign(&offset, delta)
	}
	// The component's points have already been scaled, so the offset has to
	// be as well.
	return font_types.point_mul_scalar(offset, self.scale)
}

// Font units, unscaled.

// Leaves coordinates in font units.
//
// Variations still apply, and composite components are still transformed and
// placed, but nothing is scaled or rounded to a pixel grid. This is what an
// autohinter wants: the outline as the designer drew it, at the requested
// location in variation space.
//
// The arithmetic matches `Outline_Scale26_Dot6` at no size, without the round
// trip through 26.6 that getting font units back out would otherwise need.
Unscaled :: struct {}

// The output is already in font units, so there is nothing to keep a
// second copy of; the points serve as their own interpolation reference.
// impl(OutlineScale)
unscaled_needs_unscaled :: proc($T: typeid) -> bool where T == Unscaled {
	return false
}

// impl(OutlineScale)
unscaled_is_scaled :: proc(self: ^Unscaled) -> bool {
	return false
}

// impl(OutlineScale)
unscaled_phantom_from_font_units :: proc(self: ^Unscaled, value: i32) -> i32 {
	return value
}

// impl(OutlineScale)
unscaled_coord_to_hinting_raw :: proc(self: ^Unscaled, value: i32) -> i32 {
	return value
}

// impl(OutlineScale)
unscaled_scale_phantom :: proc(self: ^Unscaled, point: font_types.Point(i32)) -> font_types.Point(i32) {
	return point
}

// impl(OutlineScale)
unscaled_add_phantom_delta :: proc(
	self: ^Unscaled,
	point: font_types.Point(i32),
	delta: font_types.Point(font_types.Fixed),
) -> font_types.Point(i32) {
	return font_types.point_add(
		point,
		font_types.Point(i32){font_types.fixed_to_i32(delta.x), font_types.fixed_to_i32(delta.y)},
	)
}

// impl(OutlineScale)
unscaled_round_phantom :: proc(self: ^Unscaled, point: font_types.Point(i32)) -> font_types.Point(i32) {
	return point
}

// impl(OutlineScale)
unscaled_load_empty_phantom :: proc(
	self: ^Unscaled,
	phantom: ^[PHANTOM_POINT_COUNT]font_types.Point(i32),
	deltas: Maybe([PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed)),
) {
	if deltas, ok := deltas.?; ok {
		font_types.point_add_assign(
			&phantom[0],
			font_types.Point(i32){font_types.fixed_to_i32(deltas[0].x), font_types.fixed_to_i32(deltas[0].y)},
		)
		font_types.point_add_assign(
			&phantom[1],
			font_types.Point(i32){font_types.fixed_to_i32(deltas[1].x), font_types.fixed_to_i32(deltas[1].y)},
		)
	}
}

// impl(OutlineScale)
unscaled_load_simple_points :: proc(
	self: ^Unscaled,
	pass: Simple_Pass(i32, font_types.Fixed),
) -> (
	phantom: [PHANTOM_POINT_COUNT]font_types.Point(i32),
	err: Error,
) {
	pass := pass
	glyph := pass.glyph
	scaled := pass.scaled
	flags := pass.flags
	contours := pass.contours
	deltas := &pass.deltas
	// The points are their own font unit copy, so this works in place.
	phantom_start := simple_glyph_num_points(glyph)
	error_from_read_error(read_points_and_phantom(glyph, scaled, flags, &pass.phantom)) or_return
	if pass.varies && simple_deltas(pass.var_data, pass.coords, pass.gvar_scalars, scaled, flags, contours, deltas) {
		fold_deltas_into_font_units(scaled, deltas.deltas)
	}
	if !copy_phantom(phantom[:], scaled, phantom_start) {
		return {}, .Malformed
	}
	return phantom, .None
}

// impl(OutlineScale)
unscaled_transform_points :: proc(self: ^Unscaled, points: []font_types.Point(i32), transform: ^Transform) {
	t := fixed_transform_make(transform)
	// Font units are treated as raw 16.16 for the multiply, which is what
	// FreeType does for an unscaled outline.
	for &point in points {
		p := font_types.Point(font_types.Fixed){font_types.Fixed(point.x), font_types.Fixed(point.y)}
		x := font_types.fixed_mul(p.x, t.xx) + font_types.fixed_mul(p.y, t.xy)
		y := font_types.fixed_mul(p.x, t.yx) + font_types.fixed_mul(p.y, t.yy)
		point = {i32(x), i32(y)}
	}
}

// impl(OutlineScale)
unscaled_component_offset :: proc(
	self: ^Unscaled,
	offset: font_types.Point(i32),
	transform: ^Transform,
	scale_offset: bool,
	delta: Maybe(font_types.Point(font_types.Fixed)),
	_rounding: Offset_Rounding,
) -> font_types.Point(i32) {
	offset := offset
	if scale_offset {
		t := fixed_transform_make(transform)
		offset = {
			i32(font_types.fixed_mul(font_types.Fixed(offset.x), hypot_fixed(t.xx, t.xy))),
			i32(font_types.fixed_mul(font_types.Fixed(offset.y), hypot_fixed(t.yy, t.yx))),
		}
	}
	if delta, ok := delta.?; ok {
		font_types.point_add_assign(
			&offset,
			font_types.Point(i32){font_types.fixed_to_i32(delta.x), font_types.fixed_to_i32(delta.y)},
		)
	}
	return offset
}

// Shared helpers.

// Copies the points from `phantom_start` to the end; false unless they are as
// many as `out` holds.
@(private = "file")
copy_phantom :: proc(out: []font_types.Point($C), scaled: []font_types.Point(C), phantom_start: int) -> bool {
	if phantom_start > len(scaled) || len(scaled) - phantom_start != len(out) {
		return false
	}
	copy(out, scaled[phantom_start:])
	return true
}

// Reads a simple glyph's points into `dest` and appends the phantom points
// after them.
//
// `dest` and `flags` cover the glyph's points plus the four phantom points.
// The staging type differs by scale -- font units for 26.6, the output
// coordinates themselves for the floating point one -- so this is generic over
// it, with the caller supplying phantom points already in that form.
@(private = "file")
read_points_and_phantom :: proc(
	glyph: ^Simple_Glyph,
	dest: []font_types.Point($C),
	flags: []Point_Flags,
	phantom: ^[PHANTOM_POINT_COUNT]font_types.Point(C),
) -> Read_Error {
	point_count := simple_glyph_num_points(glyph)
	if point_count + PHANTOM_POINT_COUNT > len(dest) || point_count + PHANTOM_POINT_COUNT > len(flags) {
		return Read_Error_Out_Of_Bounds{}
	}
	simple_glyph_read_points_fast(glyph, dest[:point_count], flags[:point_count]) or_return
	for point, i in phantom {
		dest[point_count + i] = point
		flags[point_count + i] = {}
	}
	return nil
}

// Folds variation deltas into the font unit points, rounding them off the way
// FreeType does.
@(private = "file")
fold_deltas_into_font_units :: proc(
	font_units: []font_types.Point(i32),
	deltas: []font_types.Point(font_types.Fixed),
) {
	for i in 0 ..< min(len(font_units), len(deltas)) {
		font_types.point_add_assign(
			&font_units[i],
			font_types.Point(i32){font_types.fixed_to_i32(deltas[i].x), font_types.fixed_to_i32(deltas[i].y)},
		)
	}
}

// A component's 2x2 transform in the 16.16 form FreeType uses.
@(private = "file")
Fixed_Transform :: struct {
	xx: font_types.Fixed,
	yx: font_types.Fixed,
	xy: font_types.Fixed,
	yy: font_types.Fixed,
}

@(private = "file")
fixed_transform_make :: proc(transform: ^Transform) -> Fixed_Transform {
	widen :: proc(x: font_types.F2_Dot14) -> font_types.Fixed {
		return font_types.Fixed(i32(i16(x)) * 4)
	}
	return {xx = widen(transform.xx), yx = widen(transform.yx), xy = widen(transform.xy), yy = widen(transform.yy)}
}

// Approximate magnitude of a transform basis vector.
//
// According to FreeType this algorithm is a "guess" that works better than the
// one Apple documents, so both fixed point modes use it to scale a component
// offset that asks to be scaled.
//
// <https://github.com/freetype/freetype/blob/b1c90733ee6a04882b133101d61b12e352eeb290/src/truetype/ttgload.c#L1259>
@(private = "file")
hypot_fixed :: proc(a, b: font_types.Fixed) -> font_types.Fixed {
	a := abs(i32(a))
	b := abs(i32(b))
	if a > b {
		return font_types.Fixed(a + ((3 * b) >> 3))
	}
	return font_types.Fixed(b + ((3 * a) >> 3))
}

// Computes the deltas for a simple glyph of a varying font, and reports
// whether the caller should take its delta path.
//
// The glyph takes that path even with no variation data of its own, on
// zeroed deltas. That looks wasteful and is not: `Outline_Scale26_Dot6`
// scales `(font units + delta)` and shifts back down, which does not round
// the same way as scaling the font units alone, so a whole 26.6 unit rides on
// which path runs. FreeType makes the same distinction.
@(private = "file")
simple_deltas :: proc(
	var_data: Maybe(Glyph_Variation_Data),
	coords: []font_types.F2_Dot14,
	gvar_scalars: []font_types.Fixed,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> bool {
	if var_data, ok := var_data.?; ok {
		var_data := var_data
		return glyph_variation_data_simple_deltas_with_scalars(
			&var_data,
			coords,
			gvar_scalars,
			points,
			flags,
			contours,
			buffers,
		)
	}
	slice.zero(buffers.deltas)
	return true
}

// Converts `x`, clamped to `T`'s bounds; NaN gives 0. A copy of
// `support.saturating_cast`, as this package doesn't depend on support.
@(private = "file")
saturating_cast :: #force_inline proc($T: typeid, x: $F) -> T where intrinsics.type_is_integer(T),
	intrinsics.type_is_float(F) {
	if x != x {
		return 0
	}
	// `F(min(T))` is exact (a negative power of two); `F(max(T))` rounds up
	// to a power of two, so the comparison catches every float that does not
	// fit.
	if x <= F(min(T)) {
		return min(T)
	}
	if x >= F(max(T)) {
		return max(T)
	}
	return T(x)
}
