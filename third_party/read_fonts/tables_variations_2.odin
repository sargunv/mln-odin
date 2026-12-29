package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

// What the callbacks that accumulate sparse deltas write to.
@(private = "file")
Accumulate_Env :: struct($D: typeid) {
	deltas: []font_types.Point(D),
	flags:  []Point_Flags,
	scalar: font_types.Fixed,
}

// Reads the set of deltas from this tuple variation.
//
// This is significantly faster than using `tuple_variation_deltas`
// but requires preallocated memory to store deltas and
// flags.
//
// This should only be used when the tuple variation is dense,
// that is, `tuple_variation_has_deltas_for_all_points` returns true.
//
// The size of `deltas` must be the same as the target value set to
// which the variation is applied. For simple outlines, this is
// `num_points + 4` and for composites it is `num_components + 4`
// (where the `+ 4` is to accommodate phantom points).
//
// The `deltas` slice will not be zeroed before accumulation and each
// delta will be multiplied by the given `scalar`.
tuple_variation_accumulate_dense_deltas :: proc(
	self: ^Tuple_Variation(Glyph_Delta),
	deltas: []font_types.Point($D),
	scalar: font_types.Fixed,
) -> Read_Error {
	_, packed_deltas := tuple_variation_point_numbers_and_packed_deltas(self)
	cursor := font_data_cursor(packed_deltas)
	if scalar == font_types.FIXED_ONE {
		// scalar of 1.0 is common so avoid the costly conversions and
		// multiplications per coord
		read_dense_deltas(&cursor, deltas, proc(delta: ^font_types.Point(D), new_delta: i32, _: font_types.Fixed) {
				delta.x += point_coord_from_i32(D, new_delta)
			}, scalar) or_return
		read_dense_deltas(&cursor, deltas, proc(delta: ^font_types.Point(D), new_delta: i32, _: font_types.Fixed) {
				delta.y += point_coord_from_i32(D, new_delta)
			}, scalar) or_return
	} else {
		read_dense_deltas(
			&cursor,
			deltas,
			proc(delta: ^font_types.Point(D), new_delta: i32, scalar: font_types.Fixed) {
				delta.x += point_coord_from_fixed(
					D,
					font_types.fixed_mul(font_types.fixed_from_i32(new_delta), scalar),
				)
			},
			scalar,
		) or_return
		read_dense_deltas(
			&cursor,
			deltas,
			proc(delta: ^font_types.Point(D), new_delta: i32, scalar: font_types.Fixed) {
				delta.y += point_coord_from_fixed(
					D,
					font_types.fixed_mul(font_types.fixed_from_i32(new_delta), scalar),
				)
			},
			scalar,
		) or_return
	}
	return nil
}

// Reads the set of deltas from this tuple variation.
//
// This is significantly faster than using `tuple_variation_deltas`
// but requires preallocated memory to store deltas and
// flags.
//
// This should only be used when the tuple variation is sparse,
// that is, `tuple_variation_has_deltas_for_all_points` returns false.
//
// The size of `deltas` must be the same as the target value set to
// which the variation is applied. For simple outlines, this is
// `num_points + 4` and for composites it is `num_components + 4`
// (where the `+ 4` is to accommodate phantom points).
//
// The `deltas` and `flags` slices must be the same size. Modifications
// to `deltas` will be sparse and for each entry that is modified, the
// `Point_Flag.Has_Delta` marker will be set for the corresponding
// entry in the `flags` slice.
//
// The `deltas` slice will not be zeroed before accumulation and each
// delta will be multiplied by the given `scalar`.
tuple_variation_accumulate_sparse_deltas :: proc(
	self: ^Tuple_Variation(Glyph_Delta),
	deltas: []font_types.Point($D),
	flags: []Point_Flags,
	scalar: font_types.Fixed,
) -> Read_Error {
	point_numbers, packed_deltas := tuple_variation_point_numbers_and_packed_deltas(self)
	cursor := font_data_cursor(packed_deltas)
	count := int(packed_point_numbers_count(&point_numbers))
	env := Accumulate_Env(D) {
		deltas = deltas,
		flags  = flags,
		scalar = scalar,
	}
	if scalar == font_types.FIXED_ONE {
		// scalar of 1.0 is common so avoid the costly conversions and
		// multiplications per coord
		read_sparse_deltas(&cursor, &point_numbers, count, proc(ix: int, new_delta: i32, env: ^Accumulate_Env(D)) {
				if ix < len(env.deltas) && ix < len(env.flags) {
					env.deltas[ix].x += point_coord_from_i32(D, new_delta)
					env.flags[ix] |= {.Has_Delta}
				}
			}, &env) or_return
		read_sparse_deltas(&cursor, &point_numbers, count, proc(ix: int, new_delta: i32, env: ^Accumulate_Env(D)) {
				if ix < len(env.deltas) {
					env.deltas[ix].y += point_coord_from_i32(D, new_delta)
				}
			}, &env) or_return
	} else {
		read_sparse_deltas(&cursor, &point_numbers, count, proc(ix: int, new_delta: i32, env: ^Accumulate_Env(D)) {
				if ix < len(env.deltas) && ix < len(env.flags) {
					env.deltas[ix].x += point_coord_from_fixed(
						D,
						font_types.fixed_mul(font_types.fixed_from_i32(new_delta), env.scalar),
					)
					env.flags[ix] |= {.Has_Delta}
				}
			}, &env) or_return
		read_sparse_deltas(&cursor, &point_numbers, count, proc(ix: int, new_delta: i32, env: ^Accumulate_Env(D)) {
				if ix < len(env.deltas) {
					env.deltas[ix].y += point_coord_from_fixed(
						D,
						font_types.fixed_mul(font_types.fixed_from_i32(new_delta), env.scalar),
					)
				}
			}, &env) or_return
	}
	return nil
}
