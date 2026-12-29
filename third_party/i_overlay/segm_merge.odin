package mln_third_party_i_overlay

// Merges runs of equal `x_segment`s of the sorted `self` into one segment with
// the summed count, dropping segments whose count is empty. Returns whether any
// segments merged.
@(private)
dynamic_merge_if_needed_with_store :: proc(self: ^[dynamic]Segment($C)) -> bool {
	if len(self) < 2 {
		return false
	}

	prev := self[0].x_segment
	for i in 1 ..< len(self) {
		this := self[i].x_segment
		if prev == this {
			resize(self, merge(self[:], i))
			return true
		}
		prev = this
	}

	return false
}

when ODIN_TEST {
	@(private)
	dynamic_merge_if_needed :: proc(self: ^[dynamic]Segment($C)) -> bool {
		return dynamic_merge_if_needed_with_store(self)
	}
}

@(private = "file")
merge :: proc(segments: []Segment($C), after: int) -> int {
	j := after - 1
	prev := segments[j]

	for segment in segments[after:] {
		if prev.x_segment == segment.x_segment {
			prev.count = winding_count_add(prev.count, segment.count)
			continue
		}
		if winding_count_is_not_empty(prev.count) {
			segments[j] = prev
			j += 1
		}
		prev = segment
	}

	if winding_count_is_not_empty(prev.count) {
		segments[j] = prev
		j += 1
	}

	return j
}
