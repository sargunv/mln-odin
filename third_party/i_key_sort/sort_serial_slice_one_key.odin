package mln_third_party_i_key_sort

import "mln:support"

// Sorts `s` by `key` through `buf`, of the same length; the result ends in
// `s` when `copy_to_src`, else in `buf`.
@(private)
bin_sort_by_one_key_and_buffer :: proc(
	s: []$T,
	buf: []T,
	$key: proc(x: ^T) -> $K,
	copy_to_src: bool,
	elem: support.Sort_Element,
) {
	assert(len(s) == len(buf))
	if layout, ok := bin_layout_with_keys(s, key); ok {
		bin_layout_sort_by_one_key_and_buffer(&layout, s, buf, key, copy_to_src, elem)
	} else if !copy_to_src {
		copy_from_not_overlap(buf, s)
	}
}

// Sorts `s` by `key` through the scratch buffer `buf` (cleared and resized
// to `len(s)` when the keys differ); the result ends in `s`.
@(private)
bin_sort_by_one_key_and_uninit_buffer :: proc(
	s: []$T,
	buf: ^[dynamic]T,
	$key: proc(x: ^T) -> $K,
	elem: support.Sort_Element,
) {
	if layout, ok := bin_layout_with_keys(s, key); ok {
		bin_layout_sort_by_one_key_and_uninit_buffer(&layout, s, buf, key, elem)
	}
}
