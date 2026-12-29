package mln_third_party_geo_index

import "core:slice"

// A tree's indices, `u16` in a small tree and `u32` in a large one, to save
// space. Borrowed: valid until the buffer it views is freed.
Indices :: union #no_nil {
	[]u16,
	[]u32,
}

// Views `buf` as `u16` indices when the tree has fewer than 16384 nodes, else as `u32`.
@(private)
indices_make :: proc(buf: []u8, num_nodes: int) -> Indices {
	if num_nodes < 16384 {
		return slice.reinterpret([]u16, buf)
	}
	return slice.reinterpret([]u32, buf)
}

@(private)
indices_swap :: proc(indices: Indices, a, b: int) {
	switch arr in indices {
	case []u16:
		slice.swap(arr, a, b)
	case []u32:
		slice.swap(arr, a, b)
	}
}

// Stores `value`, which fits the element type: a tree sizes its indices for
// the largest value it stores.
@(private)
indices_set :: proc(indices: Indices, index: int, value: int) {
	switch arr in indices {
	case []u16:
		arr[index] = u16(value)
	case []u32:
		arr[index] = u32(value)
	}
}

indices_len :: proc(indices: Indices) -> int {
	switch arr in indices {
	case []u16:
		return len(arr)
	case []u32:
		return len(arr)
	}
	return 0
}

indices_get :: proc(indices: Indices, index: int) -> int {
	switch arr in indices {
	case []u16:
		return int(arr[index])
	case []u32:
		return int(arr[index])
	}
	return 0
}
