package mln_third_party_i_key_sort

import "mln:support"

// Sort a slice lexicographically by two integer-like keys.
//
// - First bins by `key1`, then within bins by `key2`.
// - Has two variants: allocate internally or reuse a buffer.
// - `elem` is for the unstable sort of small slices and bins: which of several
//   equal elements comes first depends on it.
//
// Example:
//
//	v := []Pair{{2, 1}, {1, 2}, {1, 0}}
//	sort_by_two_keys(v, proc(x: ^Pair) -> i32 {return x.row}, proc(x: ^Pair) -> i32 {return x.column})
//	// v == {{1, 0}, {1, 2}, {2, 1}}
//
// The internal buffer is allocated from `context.allocator` and freed before
// returning.
sort_by_two_keys :: proc(
	s: []$T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	elem := support.Sort_Element{},
) {
	if len(s) < BIN_SORT_MIN {
		sort_unstable_by_two_keys(s, key1, key2, elem)
		return
	}
	reusable_buffer := make([dynamic]T)
	defer delete(reusable_buffer)
	bin_sort_by_two_keys_and_uninit_buffer(s, &reusable_buffer, key1, key2, elem)
}

// `sort_by_two_keys` with a caller-owned scratch buffer, which it clears,
// grows with the buffer's own allocator, and leaves holding scratch data.
sort_by_two_keys_and_buffer :: proc(
	s: []$T,
	reusable_buffer: ^[dynamic]T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	elem := support.Sort_Element{},
) {
	if len(s) < BIN_SORT_MIN {
		sort_unstable_by_two_keys(s, key1, key2, elem)
		return
	}
	bin_sort_by_two_keys_and_uninit_buffer(s, reusable_buffer, key1, key2, elem)
}

@(private)
sort_unstable_by_two_keys :: proc(
	s: []$T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	elem: support.Sort_Element,
) {
	support.sort_unstable_by(s, proc(a, b: T) -> bool {
			a, b := a, b
			k1a := key1(&a)
			k1b := key1(&b)
			if k1a != k1b {
				return k1a < k1b
			}
			return key2(&a) < key2(&b)
		}, elem)
}
