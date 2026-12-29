package mln_third_party_i_key_sort

import "core:slice"

import "mln:support"

// Sorts `src` by `key1`, then `key2`, then `compare`, through the scratch
// buffer `buf` (cleared and resized to `len(src)`); the result ends in `src`.
@(private)
bin_layout_sort_by_two_keys_then_by_and_uninit_buffer :: proc(
	layout: ^Bin_Layout($K1),
	src: []$T,
	buf: ^[dynamic]T,
	$key1: proc(x: ^T) -> K1,
	$key2: proc(x: ^T) -> $K2,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	elem: support.Sort_Element,
) {
	mapper := bin_layout_spread_with_uninit_buffer(layout, src, buf, key1)

	if layout.bin_width_is_one {
		// all elements inside bins have the same key1
		// continue sort elements inside bins by key2
		mapper_sort_chunks_by_one_key_then_by(&mapper, src, buf[:], key2, compare, true, elem)
	} else {
		mapper_sort_chunks_by_two_keys_then_by(&mapper, src, buf[:], key1, key2, compare, true, elem)
	}
}

// Sorts `src` by `key1`, then `key2`, then `compare`, through `buf`, of the
// same length; the result ends in `src` when `copy_to_src`, else in `buf`.
@(private)
bin_layout_sort_by_two_keys_then_by_and_buffer :: proc(
	layout: ^Bin_Layout($K1),
	src: []$T,
	buf: []T,
	$key1: proc(x: ^T) -> K1,
	$key2: proc(x: ^T) -> $K2,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	copy_to_src: bool,
	elem: support.Sort_Element,
) {
	assert(len(src) == len(buf))

	mapper := bin_layout_spread_with_buffer(layout, src, buf, key1)

	if layout.bin_width_is_one {
		// all elements inside bins have the same key1
		// continue sort elements inside bins by key2
		mapper_sort_chunks_by_one_key_then_by(&mapper, src, buf, key2, compare, copy_to_src, elem)
	} else {
		mapper_sort_chunks_by_two_keys_then_by(&mapper, src, buf, key1, key2, compare, copy_to_src, elem)
	}
}
