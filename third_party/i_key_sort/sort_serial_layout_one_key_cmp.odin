package mln_third_party_i_key_sort

import "core:slice"

import "mln:support"

// Sorts `src` by `key`, then `compare`, through the scratch buffer `buf`
// (cleared and resized to `len(src)`); the result ends in `src`.
@(private)
bin_layout_sort_by_one_key_then_by_and_uninit_buffer :: proc(
	layout: ^Bin_Layout($K),
	src: []$T,
	buf: ^[dynamic]T,
	$key: proc(x: ^T) -> K,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem: support.Sort_Element,
) {
	mapper := bin_layout_spread_with_uninit_buffer(layout, src, buf, key)

	if layout.bin_width_is_one {
		// all elements inside bins have the same key1
		// continue sort elements by compare
		mapper_sort_chunks_by(&mapper, src, buf[:], compare, true, elem)
	} else {
		mapper_sort_chunks_by_one_key_then_by(&mapper, src, buf[:], key, compare, true, elem)
	}
}

// Sorts `src` by `key`, then `compare`, through `buf`, of the same length;
// the result ends in `src` when `copy_to_src`, else in `buf`.
@(private)
bin_layout_sort_by_one_key_then_by_and_buffer :: proc(
	layout: ^Bin_Layout($K),
	src: []$T,
	buf: []T,
	$key: proc(x: ^T) -> K,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	copy_to_src: bool,
	elem: support.Sort_Element,
) {
	assert(len(src) == len(buf))

	mapper := bin_layout_spread_with_buffer(layout, src, buf, key)

	if layout.bin_width_is_one {
		// all elements inside bins have the same key1
		// continue sort elements by compare
		mapper_sort_chunks_by(&mapper, src, buf, compare, copy_to_src, elem)
	} else {
		mapper_sort_chunks_by_one_key_then_by(&mapper, src, buf, key, compare, copy_to_src, elem)
	}
}
