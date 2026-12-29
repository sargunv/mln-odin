package mln_third_party_i_key_sort

import "core:slice"

import "mln:support"

// Sort a slice by a primary integer-like key, then by a comparator.
//
// Useful when you want "group by key, then custom order inside groups".
//
// - Accepts a key extractor and a comparator.
// - Provides two variants: allocates internally, or reuse a buffer.
// - `elem` is for the unstable sort of small slices and bins: which of several
//   equal elements comes first depends on it.
//
// Example:
//
//	v := []Pair{{'b', 2}, {'a', 3}, {'a', 1}}
//	sort_by_one_key_then_by(v, proc(x: ^Pair) -> u8 {return x.key}, proc(a, b: ^Pair) -> slice.Ordering {
//		return slice.cmp(a.id, b.id)
//	})
//	// v == {{'a', 1}, {'a', 3}, {'b', 2}}
//
// The internal buffer is allocated from `context.allocator` and freed before
// returning.
sort_by_one_key_then_by :: proc(
	s: []$T,
	$key: proc(x: ^T) -> $K,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem := support.Sort_Element{},
) {
	if len(s) < BIN_SORT_MIN {
		sort_unstable_by_one_key_then_by(s, key, compare, elem)
		return
	}
	reusable_buffer := make([dynamic]T)
	defer delete(reusable_buffer)
	bin_sort_by_one_key_then_by_and_uninit_buffer(s, &reusable_buffer, key, compare, elem)
}

// `sort_by_one_key_then_by` with a caller-owned scratch buffer, which it
// clears, grows with the buffer's own allocator, and leaves holding scratch
// data.
sort_by_one_key_then_by_and_buffer :: proc(
	s: []$T,
	reusable_buffer: ^[dynamic]T,
	$key: proc(x: ^T) -> $K,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem := support.Sort_Element{},
) {
	if len(s) < BIN_SORT_MIN {
		sort_unstable_by_one_key_then_by(s, key, compare, elem)
		return
	}
	bin_sort_by_one_key_then_by_and_uninit_buffer(s, reusable_buffer, key, compare, elem)
}

@(private)
sort_unstable_by_one_key_then_by :: proc(
	s: []$T,
	$key: proc(x: ^T) -> $K,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem: support.Sort_Element,
) {
	support.sort_unstable_by(s, proc(a, b: T) -> bool {
			a, b := a, b
			ka := key(&a)
			kb := key(&b)
			if ka != kb {
				return ka < kb
			}
			return compare(&a, &b) == .Less
		}, elem)
}
