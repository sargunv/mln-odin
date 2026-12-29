package mln_third_party_i_key_sort

import "core:slice"

import "mln:support"

// Sorts each bin of `buf` by `key1`, then `key2`, then `compare`; the result
// ends in `src` when `copy_to_src`, else in `buf`.
@(private)
mapper_sort_chunks_by_two_keys_then_by :: proc(
	m: ^Mapper,
	src: []$T,
	buf: []T,
	$key1: proc(x: ^T) -> $K1,
	$key2: proc(x: ^T) -> $K2,
	$compare: proc(a, b: ^T) -> slice.Ordering,
	copy_to_src: bool,
	elem: support.Sort_Element,
) {

	for &chunk in m.chunks[:m.count] {
		range := chunk_as_range(&chunk)
		switch support.range_len(range) {
		case 0:
			continue
		case 1:
			if copy_to_src {
				copy_value_from(src, buf, range.start)
			}
		case 2 ..< BIN_SORT_MIN:
			sub_buf := buf[range.start:range.end]
			sort_unstable_by_two_keys_then_by(sub_buf, key1, key2, compare, elem)

			if copy_to_src {
				copy_to_range_from_not_overlap(src, sub_buf, range)
			}
		case:
			sub_src, sub_buf := src[range.start:range.end], buf[range.start:range.end]
			bin_sort_by_two_keys_then_by_and_buffer(sub_buf, sub_src, key1, key2, compare, !copy_to_src, elem)
		}
	}
}
