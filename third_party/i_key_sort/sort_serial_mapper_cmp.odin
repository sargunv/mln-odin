package mln_third_party_i_key_sort

import "core:slice"

import "mln:support"

// Sorts each bin of `buf` by `compare`; the result ends in `src` when
// `copy_to_src`, else in `buf`.
@(private)
mapper_sort_chunks_by :: proc(
	m: ^Mapper,
	src: []$T,
	buf: []T,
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
		case:
			sub_buf := buf[range.start:range.end]
			support.sort_unstable_by(sub_buf, proc(a, b: T) -> bool {
					a, b := a, b
					return compare(&a, &b) == .Less
				}, elem)
			if copy_to_src {
				copy_to_range_from_not_overlap(src, sub_buf, range)
			}
		}
	}
}
