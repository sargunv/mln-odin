package mln_third_party_mlt_core

// Disjoint sets, after the union-find crate 0.4.4. They group the string columns
// that share a dictionary.

// Which set becomes the root of the joined one, with the joined payload.
Union_Result :: union #no_nil {
	Union_Result_Left,
	Union_Result_Right,
}

Union_Result_Left :: distinct Union_By_Size
Union_Result_Right :: distinct Union_By_Size

// Creates `len_` sets of one key each.
//
// Returns memory from `allocator`; free it with `quick_union_uf_destroy`.
@(require_results)
quick_union_uf_make :: proc(len_: int, allocator := context.allocator) -> Quick_Union_Uf {
	values := make([]Union_By_Size, len_, context.temp_allocator)
	for &v in values {
		v = UNION_BY_SIZE_DEFAULT
	}
	return quick_union_uf_from_iter(values, allocator)
}
