package mln_third_party_geo_index

// Used only in generic bodies and parametric types, which a library check without tests does
// not type-check; `@(require)` keeps them from reading as unused there.
@(require) import "core:slice"

@(require) import "mln:support"

// Partition `arr` into blocks of size `k` such that all elements in block `i`
// are at most all elements in block `i+1`, in O(n log(n/k)) with a recursion
// depth of log2(n/k). `arr` is left as it is when `k` is not positive.
@(private)
k_block_sort_by :: proc(arr: []$T, k: int, compare: proc(a, b: T) -> slice.Ordering) {
	if k == 1 {
		// No need to partition into blocks if block size is 1, just sort the whole array.
		support.sort_unstable_by_cmp(arr, compare)
	} else if k > 1 {
		do_k_block_sort_by(arr, k, compare)
	}
}

@(private = "file")
do_k_block_sort_by :: proc(arr: []$T, k: int, compare: proc(a, b: T) -> slice.Ordering) {
	if len(arr) <= k {
		return
	}

	num_blocks := len(arr) / k
	if num_blocks < 2 {
		// One full block + a partial remainder. Partition so the first k elements
		// are the smallest block.
		support.select_nth_unstable_by_cmp(arr, k, compare)
		return
	}

	mid := num_blocks / 2 * k
	support.select_nth_unstable_by_cmp(arr, mid, compare)
	do_k_block_sort_by(arr[:mid], k, compare)
	do_k_block_sort_by(arr[mid:], k, compare)
}

// A permutation is a `[]u32` or the packed buffer of a sort, `[]Perm_Pair(T)`;
// `perm_indices_get` reads both. Position `i` holds the original index of the
// element that should be moved to `i`.

// A sort key and the original index it belongs to.
@(private)
Perm_Pair :: struct($T: typeid) {
	key:   T,
	index: u32,
}

// impl(PermIndices, get)
@(private)
slice_u32_get :: proc(perm: []u32, i: int) -> u32 {
	return perm[i]
}

// impl(PermIndices, get)
@(private)
slice_perm_pair_get :: proc(perm: []Perm_Pair($T), i: int) -> u32 {
	return perm[i].index
}

// Reorders `boxes` and `indices`: position `i` gets the element that was at
// `perm[i]`. The scratch comes from `allocator`.
@(private)
apply_permutation :: proc(perm: $P, boxes: []$N, indices: Indices, allocator := context.allocator) {
	switch idx in indices {
	case []u16:
		do_apply_permutation(perm, boxes, idx, allocator)
	case []u32:
		do_apply_permutation(perm, boxes, idx, allocator)
	}
}

@(private = "file")
do_apply_permutation :: proc(perm: $P, boxes: []$N, indices: []$I, allocator := context.allocator) {
	n := len(perm)

	new_boxes := make([]N, n * 4, allocator)
	defer delete(new_boxes, allocator)
	new_indices := make([]I, n, allocator)
	defer delete(new_indices, allocator)

	for i in 0 ..< n {
		src := int(perm_indices_get(perm, i))
		copy(new_boxes[i * 4:], boxes[src * 4:][:4])
		new_indices[i] = indices[src]
	}

	copy(boxes, new_boxes)
	copy(indices, new_indices)
}
