package mln_third_party_read_fonts

// The [cvar (CVT Variations)](https://learn.microsoft.com/en-us/typography/opentype/spec/cvar)
// table.
//
// The generated part is generated_cvar.odin.

import font_types "mln:third_party/font_types"

// Variation data specialized for the CVT variation table.
Cvt_Variation_Data :: Tuple_Variation_Data(Cvt_Delta)

// Returns the variation data containing the tuples and deltas for the control
// value table.
//
// This table doesn't contain an axis count field so this must be provided by
// the user and can be read from the `fvar` table.
//
// `ok` is false when the serialized data cannot be read.
cvar_variation_data :: proc(self: ^Cvar, axis_count: u16) -> (value: Cvt_Variation_Data, ok: bool) {
	count := cvar_tuple_variation_count(self)
	data, err := cvar_data(self)
	if err != nil {
		return {}, false
	}
	value = {
		tuple_count     = count,
		axis_count      = axis_count,
		header_data     = cvar_raw_tuple_header_data(self),
		serialized_data = data,
	}
	// if there are shared point numbers, get them now
	if tuple_variation_count_shared_point_numbers(count) {
		value.shared_point_numbers, value.serialized_data = packed_point_numbers_split_off_front(data)
	}
	return value, true
}

// Computes the accumulated deltas for the given set of normalized coordinates
// and stores them in `deltas`.
//
// The `axis_count` parameter expects the value from the `fvar` table.
//
// The `deltas` slice should have a length greater than or equal to the number
// of values in the `cvt` table. The values are computed in 16.16 format.
//
// Returns false when the variation data cannot be read.
cvar_deltas :: proc(self: ^Cvar, axis_count: u16, coords: []font_types.F2_Dot14, deltas: []i32) -> bool {
	var_data := cvar_variation_data(self, axis_count) or_return
	tuples := tuple_variation_data_active_tuples_at(&var_data, coords)
	for tuple, scalar in active_tuple_variation_iter_next(&tuples) {
		tuple := tuple
		delta_iter := tuple_variation_deltas(&tuple)
		for delta in tuple_delta_iter_next(&delta_iter) {
			ix := int(delta.position)
			if ix < len(deltas) {
				deltas[ix] += i32(cvt_delta_apply_scalar(delta, scalar))
			}
		}
	}
	return true
}

@(private = "file")
cvar_raw_tuple_header_data :: proc(self: ^Cvar) -> Font_Data {
	range := cvar_tuple_variation_headers_byte_range(self)
	// The range starts at `CVAR_MIN_SIZE`, which every table holds.
	data, _ := font_data_split_off(cvar_offset_data(self), range.start)
	return data
}

// Delta for an entry in the control value table.
Cvt_Delta :: struct {
	// The index in the CVT.
	position: u16,
	// The delta to apply to the value in the CVT.
	value:    i32,
}

// Applies a tuple scalar to this delta.
cvt_delta_apply_scalar :: proc(self: Cvt_Delta, scalar: font_types.Fixed) -> font_types.Fixed {
	return font_types.fixed_mul(font_types.fixed_from_i32(self.value), scalar)
}

// impl(TupleDelta)
cvt_delta_is_point :: proc($T: typeid) -> bool where T == Cvt_Delta {
	return false
}

// impl(TupleDelta)
cvt_delta_make :: proc($T: typeid, position: u16, x, _y: i32) -> T where T == Cvt_Delta {
	return Cvt_Delta{position = position, value = x}
}
