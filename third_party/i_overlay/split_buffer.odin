package mln_third_party_i_overlay

import "base:runtime"

// Reusable storage for sorting segments, intersection marks and graph end
// points. Free with `sort_buffer_destroy`.
@(private)
Sort_Buffer :: struct($C: typeid) {
	segments: [dynamic]Segment(C), // Owned.
	marks:    [dynamic]Line_Mark, // Owned.
	ends:     [dynamic]End, // Owned.
}

// Allocates later from `allocator`; free with `sort_buffer_destroy`.
@(private)
sort_buffer_make :: proc($C: typeid, allocator: runtime.Allocator) -> Sort_Buffer(C) {
	return {
		segments = make([dynamic]Segment(C), allocator),
		marks = make([dynamic]Line_Mark, allocator),
		ends = make([dynamic]End, allocator),
	}
}

@(private)
sort_buffer_destroy :: proc(self: ^Sort_Buffer($C)) {
	delete(self.segments)
	delete(self.marks)
	delete(self.ends)
	self^ = {}
}
