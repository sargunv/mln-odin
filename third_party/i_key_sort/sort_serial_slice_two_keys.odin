package mln_third_party_i_key_sort

import "mln:support"

// Sorts `s` by `key1`, then `key2`, through `buf`, of the same length; the
// result ends in `s` when `copy_to_src`, else in `buf`.
@(private)
bin_sort_by_two_keys_and_buffer :: proc(
	s: []$T,
	buf: []T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	copy_to_src: bool,
	elem: support.Sort_Element,
) {
	assert(len(s) == len(buf))
	if layout, ok := bin_layout_with_keys(s, key1); ok {
		bin_layout_sort_by_two_keys_and_buffer(&layout, s, buf, key1, key2, copy_to_src, elem)
	} else {
		// one bin with single key1 for all elements
		bin_sort_by_one_key_and_buffer(s, buf, key2, copy_to_src, elem)
	}
}

// Sorts `s` by `key1`, then `key2`, through the scratch buffer `buf`
// (cleared and resized to `len(s)` when the keys differ); the result ends in
// `s`.
@(private)
bin_sort_by_two_keys_and_uninit_buffer :: proc(
	s: []$T,
	buf: ^[dynamic]T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	elem: support.Sort_Element,
) {
	if layout, ok := bin_layout_with_keys(s, key1); ok {
		bin_layout_sort_by_two_keys_and_uninit_buffer(&layout, s, buf, key1, key2, elem)
	} else {
		// one bin with single key1 for all elements
		bin_sort_by_one_key_and_uninit_buffer(s, buf, key2, elem)
	}
}
