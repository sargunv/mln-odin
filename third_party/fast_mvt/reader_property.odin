package mln_third_party_fast_mvt

// A feature's properties: each tag's key and value, borrowed from the layer
// they are in, and from the tile.
//
// Read it with `mvt_property_iter_next`. Every tag pair, including a malformed
// trailing one, yields exactly one item: `mvt_property_iter_len` is how many
// are left.
Mvt_Property_Iter :: struct {
	keys:   []string, // Borrowed: valid until the layer is destroyed; the strings until the tile's bytes are freed.
	values: []Mvt_Value_Ref, // Borrowed: valid until the layer is destroyed.
	tags:   Packed_U32,
}

// The next tag's key and value, or the error that makes it malformed; `ok =
// false` at the end.
mvt_property_iter_next :: #force_inline proc(
	it: ^Mvt_Property_Iter,
) -> (
	key: string,
	value: Mvt_Value_Ref,
	err: Mvt_Error,
	ok: bool,
) {
	key_idx := packed_u32_next(&it.tags) or_return
	value_idx, paired := packed_u32_next(&it.tags)
	if !paired {
		return "", {}, Mvt_Error_Invalid_Tags_Length(1), true
	}
	if u64(key_idx) >= u64(len(it.keys)) {
		return "", {}, Mvt_Error_Invalid_Key_Index(key_idx), true
	}
	if u64(value_idx) >= u64(len(it.values)) {
		return "", {}, Mvt_Error_Invalid_Value_Index(value_idx), true
	}
	return it.keys[key_idx], it.values[value_idx], nil, true
}

// How many items are left.
mvt_property_iter_len :: proc(it: Mvt_Property_Iter) -> int {
	return (it.tags.remaining + 1) / 2
}
