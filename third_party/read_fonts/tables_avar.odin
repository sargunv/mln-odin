package mln_third_party_read_fonts

// The [Axis Variations](https://docs.microsoft.com/en-us/typography/opentype/spec/avar) table
//
// The generated part is generated_avar.odin.

import font_types "mln:third_party/font_types"

// Applies the piecewise linear mapping to the specified coordinate,
// matching HarfBuzz's extended avar behavior.
segment_maps_apply :: proc(self: ^Segment_Maps, coord: font_types.Fixed) -> font_types.Fixed {
	maps := self.axis_value_maps
	len_ := len(maps)

	// Helpers
	from :: #force_inline proc(m: Axis_Value_Map) -> font_types.Fixed {
		return font_types.f2_dot14_to_fixed(axis_value_map_from_coordinate(m))
	}
	to_ :: #force_inline proc(m: Axis_Value_Map) -> font_types.Fixed {
		return font_types.f2_dot14_to_fixed(axis_value_map_to_coordinate(m))
	}
	shift :: #force_inline proc(coord: font_types.Fixed, m: Axis_Value_Map) -> font_types.Fixed {
		return (coord - from(m)) + to_(m)
	}

	// Special-cases (error-recovery / robustness), as in HB:
	if len_ < 2 {
		if len_ == 0 {
			return coord
		}
		// len == 1: shift by the single mapping delta
		return shift(coord, maps[0])
	}

	// Now we have at least two mappings.
	// Trim "duplicate" -1/+1 caps in the wild (CoreText quirks), like HB:
	neg1 := font_types.fixed_from_i32(-1)
	pos1 := font_types.fixed_from_i32(1)

	start := 0
	end := len_

	if from(maps[start]) == neg1 && to_(maps[start]) == neg1 && from(maps[start + 1]) == neg1 {
		start += 1
	}

	if from(maps[end - 1]) == pos1 && to_(maps[end - 1]) == pos1 && from(maps[end - 2]) == pos1 {
		end -= 1
	}

	// Look for exact match first; handle multiple identical "from" entries.
	i := start
	for i < end && coord != from(maps[i]) {
		i += 1
	}

	if i < end {
		// Found at least one exact match; check if there are consecutive equals.
		j := i
		for j + 1 < end && coord == from(maps[j + 1]) {
			j += 1
		}

		// [i, j] inclusive are exact matches.

		// Spec-compliant case: exactly one -> return its 'to'.
		if i == j {
			return to_(maps[i])
		}

		// Exactly three -> return the middle one.
		if i + 2 == j {
			return to_(maps[i + 1])
		}

		// Otherwise, ignore the middle ones.
		// Return the mapping closer to 0 on the *from* side, following HB:
		if coord < font_types.FIXED_ZERO {
			return to_(maps[j])
		}
		if coord > font_types.FIXED_ZERO {
			return to_(maps[i])
		}

		// coord == 0: choose the one with smaller |to|.
		ti := to_(maps[i])
		tj := to_(maps[j])
		return ti if font_types.fixed_abs(ti) < font_types.fixed_abs(tj) else tj
	}

	// Not an exact match: find the segment for interpolation.
	k := start
	for k < end && coord >= from(maps[k]) {
		k += 1
	}

	if k == start {
		// Before all segments: shift by first mapping delta
		return shift(coord, maps[start])
	}
	if k == end {
		// After all segments: shift by last mapping delta
		return shift(coord, maps[end - 1])
	}

	// Interpolate between maps[k-1] and maps[k].
	before := maps[k - 1]
	after := maps[k]

	bf := from(before)
	bt := to_(before)
	af := from(after)
	at := to_(after)

	denom := af - bf // guaranteed non-zero by construction
	return bt + font_types.fixed_mul_div(at - bt, coord - bf, denom)
}

// impl(VarSize)
segment_maps_read_len_at :: proc(
	$T: typeid,
	data: Font_Data,
	pos: int,
) -> (
	len_: int,
	ok: bool,
) where T ==
	Segment_Maps {
	count, err := font_data_read_at(data, u16, pos)
	if err != nil {
		return 0, false
	}
	return int(count) * size_of(Axis_Value_Map) + size_of(u16), true
}

// impl(FontRead)
segment_maps_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Segment_Maps {
	cursor := font_data_cursor(data)
	position_map_count := cursor_read_be(&cursor, u16) or_return
	axis_value_maps := cursor_read_array(
		&cursor,
		Axis_Value_Map,
		int(font_types.big_endian_get(position_map_count)),
	) or_return
	return {position_map_count = position_map_count, axis_value_maps = axis_value_maps}, nil
}
