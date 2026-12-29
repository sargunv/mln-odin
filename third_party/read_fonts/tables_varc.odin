package mln_third_party_read_fonts

// The [VARC (Variable Composite/Component)](https://github.com/harfbuzz/boring-expansion-spec/blob/main/VARC.md) table

import "base:intrinsics"
import "core:c/libc"
import "core:math"
import "mln:support"
import font_types "mln:third_party/font_types"

// The `nth` item of the index that a nullable offset's accessor returned as
// `index`, `index_err` and `ok`: a `Read_Error_Null_Offset` when the offset is
// null, and a `Read_Error_Out_Of_Bounds` when the index has no such item.
@(private = "file")
maybe_get :: proc(index: V2_Index, index_err: Read_Error, ok: bool, nth: int) -> (item: []u8, err: Read_Error) {
	index := index
	if !ok {
		return nil, Read_Error_Null_Offset{}
	}
	if index_err != nil {
		return nil, index_err
	}
	return require_in_bounds(v2_index_get(&index, nth))
}

// Friendlier accessor than directly using raw data via `V2_Index`
varc_axis_indices :: proc(self: ^Varc, nth: int) -> (value: Packed_Deltas, err: Read_Error) {
	index, index_err, ok := varc_axis_indices_list(self)
	raw := maybe_get(index, index_err, ok, nth) or_return
	return packed_deltas_consume_all(Font_Data{raw}), nil
}

// Friendlier accessor than directly using raw data via `V2_Index`
//
// nth would typically be obtained by looking up a `Glyph_Id` in
// `varc_coverage`.
//
// The glyph borrows `self`, which must not move while it lives.
varc_glyph :: proc(self: ^Varc, nth: int) -> (value: Varc_Glyph, err: Read_Error) {
	index, index_err := varc_var_composite_glyphs(self)
	raw := maybe_get(index, index_err, true, nth) or_return
	return {table = self, data = Font_Data{raw}}, nil
}

// Computes a floating point scalar value for this sparse region and the
// specified normalized variation coordinates.
sparse_variation_region_compute_scalar_f32 :: proc(
	self: ^Sparse_Variation_Region,
	coords: []font_types.F2_Dot14,
) -> f32 {
	scalar := f32(1.0)
	axis_coordinates := sparse_variation_region_axis_coordinates(self)
	it := array_of_offsets_iter(&axis_coordinates)
	for {
		axis, axis_err := array_of_offsets_iter_next(&it) or_break
		if axis_err != nil {
			return 0.0
		}
		peak := sparse_region_axis_coordinates_peak(&axis)
		if peak == font_types.F2_DOT14_ZERO {
			continue
		}
		axis_index := int(sparse_region_axis_coordinates_axis_index(&axis))
		coord := coords[axis_index] if axis_index < len(coords) else font_types.F2_DOT14_ZERO
		if coord == peak {
			continue
		}
		if coord == font_types.F2_DOT14_ZERO {
			return 0.0
		}
		start := sparse_region_axis_coordinates_start(&axis)
		end := sparse_region_axis_coordinates_end(&axis)
		if start > peak || peak > end || (start < font_types.F2_DOT14_ZERO && end > font_types.F2_DOT14_ZERO) {
			continue
		}
		if coord < start || coord > end {
			return 0.0
		}
		if coord < peak {
			// Use raw bits - scale factors cancel in the ratio
			numerat := i16(coord) - i16(start)
			if numerat == 0 {
				return 0.0
			}
			denom := i16(peak) - i16(start)
			scalar *= f32(numerat) / f32(denom)
		} else {
			// Use raw bits - scale factors cancel in the ratio
			numerat := i16(end) - i16(coord)
			if numerat == 0 {
				return 0.0
			}
			denom := i16(end) - i16(peak)
			scalar *= f32(numerat) / f32(denom)
		}
	}
	return scalar
}

// A VARC glyph doesn't have any root level attributes, it's just a list of components
//
// <https://github.com/harfbuzz/boring-expansion-spec/blob/main/VARC.md#variable-composite-description>
Varc_Glyph :: struct {
	table: ^Varc, // Borrowed: valid while the table it was made from lives and does not move.
	data:  Font_Data,
}

// The glyph's components, each parsed as it is encountered.
//
// <https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/ttLib/tables/otTables.py#L404-L409>
varc_glyph_components :: proc(self: ^Varc_Glyph) -> Varc_Component_Iter {
	return {table = self.table, cursor = font_data_cursor(self.data)}
}

// The components of a `Varc_Glyph`, parsed one at a time.
Varc_Component_Iter :: struct {
	table:  ^Varc, // Borrowed: valid while the glyph's table lives and does not move.
	cursor: Cursor,
}

// The next component, or its parse error; `ok` is false at the end of the
// glyph's data.
varc_component_iter_next :: proc(it: ^Varc_Component_Iter) -> (component: Varc_Component, err: Read_Error, ok: bool) {
	if cursor_is_empty(&it.cursor) {
		return {}, nil, false
	}
	component, err = varc_component_parse(it.table, &it.cursor)
	return component, err, true
}

Varc_Component :: struct {
	flags:                 Varc_Flags,
	gid:                   font_types.Glyph_Id,
	condition_index:       Maybe(u32),
	axis_indices_index:    Maybe(u32),
	axis_values:           Maybe(Packed_Deltas),
	axis_values_var_index: Maybe(u32),
	transform_var_index:   Maybe(u32),
	transform:             Decomposed_Transform,
}

// Requires access to VARC fields to fully parse.
//
//  * HarfBuzz [VarComponent::get_path_at](https://github.com/harfbuzz/harfbuzz/blob/0c2f5ecd51d11e32836ee136a1bc765d650a4ec0/src/OT/Var/VARC/VARC.cc#L132)
@(private)
varc_component_parse :: proc(table: ^Varc, cursor: ^Cursor) -> (component: Varc_Component, err: Read_Error) {
	raw_flags := cursor_read_u32_var(cursor) or_return
	flags := varc_flags_from_bits_truncate(raw_flags)
	// Ref https://github.com/harfbuzz/boring-expansion-spec/blob/main/VARC.md#variable-component-record

	// This is a GlyphID16 if GID_IS_24BIT bit of flags is clear, else GlyphID24.
	gid: font_types.Glyph_Id
	if varc_flags_contains(flags, VARC_FLAGS_GID_IS_24BIT) {
		gid = font_types.Glyph_Id(font_types.uint24_to_u32(cursor_read(cursor, font_types.Uint24) or_return))
	} else {
		gid = font_types.Glyph_Id(cursor_read(cursor, u16) or_return)
	}

	condition_index: Maybe(u32)
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_CONDITION) {
		condition_index = cursor_read_u32_var(cursor) or_return
	}

	axis_indices_index: Maybe(u32)
	axis_values: Maybe(Packed_Deltas)
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_AXES) {
		// <https://github.com/harfbuzz/harfbuzz/blob/0c2f5ecd51d11e32836ee136a1bc765d650a4ec0/src/OT/Var/VARC/VARC.cc#L195-L206>
		index := cursor_read_u32_var(cursor) or_return
		indices := varc_axis_indices(table, int(index)) or_return
		num_axis_values := packed_deltas_count_or_compute(&indices)
		// we need to consume num_axis_values entries in packed delta format
		if num_axis_values > 0 {
			data := require_in_bounds(cursor_remaining(cursor^)) or_return
			packed := Packed_Deltas {
				data  = data,
				count = num_axis_values,
			}
			cursor^ = delta_run_iter_end(packed_deltas_iter(&packed)) // jump past the packed deltas
			axis_values = packed
		}
		axis_indices_index = index
	}

	axis_values_var_index: Maybe(u32)
	if varc_flags_contains(flags, VARC_FLAGS_AXIS_VALUES_HAVE_VARIATION) {
		axis_values_var_index = cursor_read_u32_var(cursor) or_return
	}

	transform_var_index: Maybe(u32)
	if varc_flags_contains(flags, VARC_FLAGS_TRANSFORM_HAS_VARIATION) {
		transform_var_index = cursor_read_u32_var(cursor) or_return
	}

	transform := DECOMPOSED_TRANSFORM_DEFAULT
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_TRANSLATE_X) {
		transform.translate_x = f32(i16(cursor_read(cursor, font_types.F_Word) or_return))
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_TRANSLATE_Y) {
		transform.translate_y = f32(i16(cursor_read(cursor, font_types.F_Word) or_return))
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_ROTATION) {
		transform.rotation = font_types.f4_dot12_to_f32(cursor_read(cursor, font_types.F4_Dot12) or_return)
	}
	if varc_flags_intersects(flags, VARC_FLAGS_HAVE_SCALE_X | VARC_FLAGS_HAVE_SCALE_Y) {
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_SCALE_X) {
			transform.scale_x = font_types.f6_dot10_to_f32(cursor_read(cursor, font_types.F6_Dot10) or_return)
		}
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_SCALE_Y) {
			transform.scale_y = font_types.f6_dot10_to_f32(cursor_read(cursor, font_types.F6_Dot10) or_return)
		} else {
			transform.scale_y = transform.scale_x
		}
	}
	// Per the spec, SkewX/SkewY are encoded before TCenterX/TCenterY.
	// https://github.com/harfbuzz/boring-expansion-spec/blob/main/VARC.md#variable-component-record
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_SKEW_X) {
		transform.skew_x = font_types.f4_dot12_to_f32(cursor_read(cursor, font_types.F4_Dot12) or_return)
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_SKEW_Y) {
		transform.skew_y = font_types.f4_dot12_to_f32(cursor_read(cursor, font_types.F4_Dot12) or_return)
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_TCENTER_X) {
		transform.center_x = f32(i16(cursor_read(cursor, font_types.F_Word) or_return))
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_TCENTER_Y) {
		transform.center_y = f32(i16(cursor_read(cursor, font_types.F_Word) or_return))
	}

	// Optional, process and discard one uint32var per each set bit in RESERVED_MASK.
	reserved := raw_flags & u32(VARC_FLAGS_RESERVED_MASK)
	for _ in 0 ..< intrinsics.count_ones(reserved) {
		_ = cursor_read_u32_var(cursor) or_return
	}
	return {
			flags = flags,
			gid = gid,
			condition_index = condition_index,
			axis_indices_index = axis_indices_index,
			axis_values = axis_values,
			axis_values_var_index = axis_values_var_index,
			transform_var_index = transform_var_index,
			transform = transform,
		},
		nil
}

// The axis values, or nil when the component has none.
varc_component_axis_values :: proc(self: ^Varc_Component) -> ^Packed_Deltas {
	values, _ := &self.axis_values.?
	return values
}

// A component's transform, by its parts.
//
// Its default is `DECOMPOSED_TRANSFORM_DEFAULT`, with scales of 1, not the zero
// value.
//
// <https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/misc/transform.py#L410>
Decomposed_Transform :: struct {
	translate_x: f32,
	translate_y: f32,
	rotation:    f32, // multiples of Pi, counter-clockwise
	scale_x:     f32,
	scale_y:     f32,
	skew_x:      f32, // multiples of Pi, clockwise
	skew_y:      f32, // multiples of Pi, counter-clockwise
	center_x:    f32,
	center_y:    f32,
}

// The identity.
DECOMPOSED_TRANSFORM_DEFAULT :: Decomposed_Transform {
	scale_x = 1.0,
	scale_y = 1.0,
}

// Convert decomposed form to 2x3 matrix form.
//
// The first two values are x,y x-basis vector,
// the second 2 values are x,y y-basis vector, and the third 2 are translation.
//
// In augmented matrix
// form, if this proc returns `[a, b, c, d, e, f]` that is taken as:
//
// ```text
// | a c e |
// | b d f |
// | 0 0 1 |
// ```
//
// References:
//   FontTools Python implementation <https://github.com/fonttools/fonttools/blob/5e6b12d12fa08abafbeb7570f47707fbedf69a45/Lib/fontTools/misc/transform.py#L484-L500>
// * Wikipedia [affine transformation](https://en.wikipedia.org/wiki/Affine_transformation)
decomposed_transform_matrix :: proc(self: ^Decomposed_Transform) -> font_types.Matrix(f32) {
	PI :: f32(math.PI)
	// Python: t.translate(self.translateX + self.tCenterX, self.translateY + self.tCenterY)
	transform := font_types.matrix_identity(f32)
	transform.dx = self.translate_x + self.center_x
	transform.dy = self.translate_y + self.center_y

	// TODO: this produces very small floats for rotations, e.g. 90 degree rotation a basic scale
	// puts 1.2246467991473532e-16 into [0]. Should we special case? Round?

	// Python: t = t.rotate(self.rotation * math.pi)
	if self.rotation != 0.0 {
		s, c := support.sin_cos(self.rotation * PI)
		font_types.matrix_mul_assign(&transform, font_types.matrix_from_elements([6]f32{c, s, -s, c, 0.0, 0.0}))
	}

	// Python: t = t.scale(self.scaleX, self.scaleY)
	if self.scale_x != 1.0 || self.scale_y != 1.0 {
		font_types.matrix_mul_assign(
			&transform,
			font_types.matrix_from_elements([6]f32{self.scale_x, 0.0, 0.0, self.scale_y, 0.0, 0.0}),
		)
	}

	// Python: t = t.skew(-self.skewX * math.pi, self.skewY * math.pi)
	if self.skew_x != 0.0 || self.skew_y != 0.0 {
		font_types.matrix_mul_assign(
			&transform,
			font_types.matrix_from_elements(
				[6]f32{1.0, libc.tanf(self.skew_y * PI), libc.tanf(-self.skew_x * PI), 1.0, 0.0, 0.0},
			),
		)
	}

	// Python: t = t.translate(-self.tCenterX, -self.tCenterY)
	if self.center_x != 0.0 || self.center_y != 0.0 {
		font_types.matrix_mul_assign(
			&transform,
			font_types.matrix_from_elements([6]f32{1.0, 0.0, 0.0, 1.0, -self.center_x, -self.center_y}),
		)
	}

	return transform
}

// Read a specific delta set.
//
// Equivalent to calling `multi_item_variation_data_delta_sets`, fetching
// item i, and parsing as `Packed_Deltas`
multi_item_variation_data_delta_set :: proc(
	self: ^Multi_Item_Variation_Data,
	i: int,
) -> (
	value: Packed_Deltas,
	err: Read_Error,
) {
	index := multi_item_variation_data_delta_sets(self) or_return
	raw_deltas := require_in_bounds(v2_index_get(&index, i)) or_return
	return packed_deltas_consume_all(Font_Data{raw_deltas}), nil
}
