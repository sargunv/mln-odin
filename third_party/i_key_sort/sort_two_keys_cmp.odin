package mln_third_party_i_key_sort

import "core:slice"

import "mln:support"

// Sort a slice lexicographically by two integer-like keys, then by a
// comparator.
//
// This is the most general API: primary key, secondary key, and a
// tiebreaking comparator.
//
// - Two variants: allocate internally or reuse a buffer.
// - `elem` is for the unstable sort of small slices and bins: which of several
//   equal elements comes first depends on it.
//
// Example:
//
//	v := []Triple{{1, 0, 9}, {1, 0, 3}, {1, 1, 1}}
//	sort_by_two_keys_then_by(
//		v,
//		proc(x: ^Triple) -> u32 {return x.row},
//		proc(x: ^Triple) -> i32 {return x.column},
//		proc(a, b: ^Triple) -> slice.Ordering {return slice.cmp(a.id, b.id)},
//	)
//	// v == {{1, 0, 3}, {1, 0, 9}, {1, 1, 1}}
//
// The internal buffer is allocated from `context.allocator` and freed before
// returning.
sort_by_two_keys_then_by :: proc(
	s: []$T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem := support.Sort_Element{},
) {
	if len(s) < BIN_SORT_MIN {
		sort_unstable_by_two_keys_then_by(s, key1, key2, compare, elem)
		return
	}
	reusable_buffer := make([dynamic]T)
	defer delete(reusable_buffer)
	bin_sort_by_two_keys_then_by_and_uninit_buffer(s, &reusable_buffer, key1, key2, compare, elem)
}

// `sort_by_two_keys_then_by` with a caller-owned scratch buffer, which it
// clears, grows with the buffer's own allocator, and leaves holding scratch
// data.
sort_by_two_keys_then_by_and_buffer :: proc(
	s: []$T,
	reusable_buffer: ^[dynamic]T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem := support.Sort_Element{},
) {
	if len(s) < BIN_SORT_MIN {
		sort_unstable_by_two_keys_then_by(s, key1, key2, compare, elem)
		return
	}
	bin_sort_by_two_keys_then_by_and_uninit_buffer(s, reusable_buffer, key1, key2, compare, elem)
}

@(private)
sort_unstable_by_two_keys_then_by :: proc(
	s: []$T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem: support.Sort_Element,
) {
	support.sort_unstable_by(s, proc(a, b: T) -> bool {
			a, b := a, b
			k1a := key1(&a)
			k1b := key1(&b)
			if k1a != k1b {
				return k1a < k1b
			}
			k2a := key2(&a)
			k2b := key2(&b)
			if k2a != k2b {
				return k2a < k2b
			}
			return compare(&a, &b) == .Less
		}, elem)
}
