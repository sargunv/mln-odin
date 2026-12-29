package mln_third_party_i_key_sort

import "core:slice"

import "mln:support"

// Sorts `s` by `key1`, then `key2`, then `compare`, through `buf`, of the
// same length; the result ends in `s` when `copy_to_src`, else in `buf`.
@(private)
bin_sort_by_two_keys_then_by_and_buffer :: proc(
	s: []$T,
	buf: []T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	copy_to_src: bool,
	elem: support.Sort_Element,
) {
	assert(len(s) == len(buf))
	if layout, ok := bin_layout_with_keys(s, key1); ok {
		bin_layout_sort_by_two_keys_then_by_and_buffer(&layout, s, buf, key1, key2, compare, copy_to_src, elem)
	} else {
		// already sorted by key1
		bin_sort_by_one_key_then_by_and_buffer(s, buf, key2, compare, copy_to_src, elem)
	}
}

// Sorts `s` by `key1`, then `key2`, then `compare`, through the scratch
// buffer `buf` (cleared and resized to `len(s)` when a layout is needed); the
// result ends in `s`.
@(private)
bin_sort_by_two_keys_then_by_and_uninit_buffer :: proc(
	s: []$T,
	buf: ^[dynamic]T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem: support.Sort_Element,
) {
	if layout, ok := bin_layout_with_keys(s, key1); ok {
		bin_layout_sort_by_two_keys_then_by_and_uninit_buffer(&layout, s, buf, key1, key2, compare, elem)
	} else {
		// all bins already sorted by key1
		bin_sort_by_one_key_then_by_and_uninit_buffer(s, buf, key2, compare, elem)
	}
}
