package mln_third_party_i_key_sort

import "mln:support"

// Copies `src[index]` into `dst[index]`.
@(private)
copy_value_from :: proc(dst: []$T, src: []T, index: int) {
	dst[index] = src[index]
}

// Copies the first `len(dst)` elements of `buffer` into `dst`.
@(private)
copy_from_not_overlap :: proc(dst: []$T, buffer: []T) {
	copy(dst, buffer[:len(dst)])
}

// Copies `buffer` into `dst[range]`.
@(private)
copy_to_range_from_not_overlap :: proc(dst: []$T, buffer: []T, range: support.Range(int)) {
	assert(support.range_len(range) == len(buffer))
	copy_from_not_overlap(dst[range.start:range.end], buffer)
}
