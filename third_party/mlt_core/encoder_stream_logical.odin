package mln_third_party_mlt_core

// RLE-encode `data` into `target` and return the matching `Rle_Meta`.
//
// `target` is treated as a scratch buffer: cleared before writing.
// `num_logical` is the expanded output length (stored in `Rle_Meta.num_rle_values`).
// `layout` selects the wire layout: the runs, then the values.
@(private)
apply_rle :: proc(
	data: []$T,
	num_logical: int,
	layout: Rle_Layout,
	target: ^[dynamic]T,
) -> (
	meta: Rle_Meta,
	err: Mlt_Error,
) {
	runs_vec, vals_vec := encode_rle(data)
	defer delete(runs_vec, context.allocator)
	defer delete(vals_vec, context.allocator)
	num_rle_values := try_from_int(u32(num_logical), num_logical >= 0 && num_logical <= int(max(u32))) or_return
	clear(target)
	switch layout {
	case .Split:
		append(target, ..runs_vec[:])
		append(target, ..vals_vec[:])
		runs := try_from_int(u32(len(runs_vec)), len(runs_vec) <= int(max(u32))) or_return
		return {runs = runs, num_rle_values = num_rle_values}, nil
	case .Interleaved:
		// Only v2 layers have it, and nothing here writes those.
		return {}, Mlt_Error_Not_Implemented("writing interleaved RLE")
	}
	return
}

Logical_Encoder :: enum u8 {
	None,
	Delta,
	Delta_Rle,
	Rle,
	// FIXME: add more of the LogicalEncoding strategies
}
