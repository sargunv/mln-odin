package mln_third_party_i_tree

import "base:intrinsics"

// Maps the range `min ..= max` onto the 32 leaves of a heap. `R` is a type with
// a member in the group `layout_number_offset_from`.
@(private)
Layout :: struct($R: typeid) {
	min:   R,
	max:   R,
	scale: u32,
}

// The least span of a range that gets a layout: one leaf per value.
@(private = "file")
HEAP_MIN_SPAN :: 31

// `ok` is false when the range is reversed or spans fewer than `HEAP_MIN_SPAN`
// values.
@(private)
layout_make :: proc(start, end: $R) -> (layout: Layout(R), ok: bool) {
	if end < start {
		return
	}
	span := layout_number_offset_from(end, start)
	if span < HEAP_MIN_SPAN {
		return
	}
	// The bits the span takes, at least `HEAP32_POWER` of them.
	bits := size_of(span) * 8 - u32(intrinsics.count_leading_zeros(span))
	return {min = start, max = end, scale = bits - HEAP32_POWER}, true
}

@(private)
layout_index :: proc(self: ^Layout($R), value: R) -> u32 {
	return u32(layout_number_offset_from(value, self.min) >> self.scale)
}

@(private)
layout_count :: proc(self: ^Layout($R)) -> int {
	order := layout_index(self, self.max)
	return int(heap32_order_to_heap_index(order)) + 1
}

@(private)
layout_insert_mask :: proc(self: ^Layout($R), min_: R, max_: R) -> u64 {
	return heap32_range_to_place_mask(layout_index(self, min_), layout_index(self, max_))
}

@(private)
layout_intersect_mask :: proc(self: ^Layout($R), min_: R, max_: R) -> u64 {
	return heap32_range_to_intersect_mask(layout_index(self, min_), layout_index(self, max_))
}
