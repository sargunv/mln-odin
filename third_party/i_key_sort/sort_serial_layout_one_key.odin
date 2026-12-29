package mln_third_party_i_key_sort

import "mln:support"

// Sorts `src` by `key` through the scratch buffer `buf` (cleared and resized
// to `len(src)`); the result ends in `src`.
@(private)
bin_layout_sort_by_one_key_and_uninit_buffer :: proc(
	layout: ^Bin_Layout($K),
	src: []$T,
	buf: ^[dynamic]T,
	$key: proc(x: ^T) -> K,
	elem: support.Sort_Element,
) {
	mapper := bin_layout_spread_with_uninit_buffer(layout, src, buf, key)

	if layout.bin_width_is_one {
		// all elements inside bins have the same key
		// sort is finished
		// move all data from buffer to src
		copy_from_not_overlap(src, buf[:])
	} else {
		mapper_sort_chunks_by_one_key(&mapper, src, buf[:], key, true, elem)
	}
}

// Sorts `src` by `key` through `buf`, of the same length; the result ends in
// `src` when `copy_to_src`, else in `buf`.
@(private)
bin_layout_sort_by_one_key_and_buffer :: proc(
	layout: ^Bin_Layout($K),
	src: []$T,
	buf: []T,
	$key: proc(x: ^T) -> K,
	copy_to_src: bool,
	elem: support.Sort_Element,
) {
	assert(len(src) == len(buf))

	mapper := bin_layout_spread_with_buffer(layout, src, buf, key)

	if layout.bin_width_is_one {
		// all elements inside bins have the same key
		// sort is finished
		if copy_to_src {
			copy_from_not_overlap(src, buf)
		}
	} else {
		mapper_sort_chunks_by_one_key(&mapper, src, buf, key, copy_to_src, elem)
	}
}
