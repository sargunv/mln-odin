package mln_third_party_mlt_core

// Deduplicate `values` preserving insertion order.
// Returns `(unique_strings, per_value_index)` where each entry in `per_value_index` is the
// index into `unique_strings` for the corresponding input value.
//
// The unique strings borrow `values`. Returns memory from `allocator`; free
// both arrays with `delete`.
@(private)
dedup_strings :: proc(
	values: []string,
	allocator := context.allocator,
) -> (
	unique: [dynamic]string,
	indices: [dynamic]u32,
	err: Mlt_Error,
) {
	unique = make([dynamic]string, allocator)
	// Only looked up, never iterated.
	index := make(map[string]u32, allocator)
	defer delete(index)
	indices = make([dynamic]u32, 0, len(values), allocator)
	for value in values {
		idx, found := index[value]
		if !found {
			idx, err = maybe_or_overflow(u32(len(unique)), len(unique) <= int(max(u32)))
			if err != nil {
				delete(unique)
				delete(indices)
				return nil, nil, err
			}
			append(&unique, value)
			index[value] = idx
		}
		append(&indices, idx)
	}
	return unique, indices, nil
}

when ODIN_TEST {
	// Encodes floating-point values (`f32` / `f64`) into a stream as raw little-endian bytes.
	//
	// Returns memory from `allocator`; free with `encoded_stream_destroy`.
	@(private)
	encoded_stream_encode_floats :: proc(
		values: []$T,
		allocator := context.allocator,
	) -> (
		stream: Encoded_Stream,
		err: Mlt_Error,
	) where T == f32 ||
		T == f64 {
		meta := stream_meta_make_none(Dictionary_Type.None, .Float, len(values)) or_return
		data := make([dynamic]u8, 0, size_of(T) * len(values), allocator)
		for v in values {
			when T == f32 {
				le := transmute([4]u8)u32le(transmute(u32)v)
			} else {
				le := transmute([8]u8)u64le(transmute(u64)v)
			}
			append(&data, ..le[:])
		}
		return {meta = meta, data = data}, nil
	}
}
