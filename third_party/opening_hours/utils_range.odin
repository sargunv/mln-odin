package mln_third_party_opening_hours

import "core:slice"
import "core:time/datetime"

import "mln:support"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// A range of local times with the state of the schedule over it.
//
// Free with `date_time_range_destroy` and the allocator of its comment.
Date_Time_Range :: struct {
	range:   support.Range(datetime.DateTime),
	kind:    opening_hours_syntax.Rule_Kind,
	comment: string, // Owned.
}

// The state over the range. Takes ownership of `self`: the comment is the
// caller's, on the range's allocator.
date_time_range_into_state :: proc(self: Date_Time_Range) -> (kind: opening_hours_syntax.Rule_Kind, comment: string) {
	return self.kind, self.comment
}

// Frees the comment with `allocator`, the one the range was made with.
date_time_range_destroy :: proc(self: ^Date_Time_Range, allocator := context.allocator) {
	comment_delete(self.comment, allocator)
	self^ = {}
}

// The union of `ranges`: disjoint ranges by increasing start, each a maximal
// run of ranges that overlap or touch. `cmp` is the order of `T`.
//
// Takes ownership of `ranges` and returns its front, sorted and merged in
// place: free that with the allocator of `ranges`.
//
// The order of ranges with equal starts does not show: their union keeps the
// largest end.
@(private)
ranges_union :: proc(ranges: [dynamic]support.Range($T), cmp: proc(a, b: T) -> slice.Ordering) -> []support.Range(T) {
	// TODO (optimisation): the ranges could come in sorted.
	ranges := ranges
	cmp := cmp
	support.sort_unstable_by_cmp_with_data(
		ranges[:],
		proc(r1, r2: support.Range(T), user_data: rawptr) -> slice.Ordering {
			return (^proc(a, b: T) -> slice.Ordering)(user_data)^(r1.start, r2.start)
		},
		&cmp,
		{not_copy = true},
	)

	kept := 0
	next := 0
	for next < len(ranges) {
		current := ranges[next]
		next += 1

		for next < len(ranges) && cmp(current.end, ranges[next].start) != .Less {
			item := ranges[next]
			next += 1
			if cmp(item.end, current.end) == .Greater {
				current.end = item.end
			}
		}

		ranges[kept] = current
		kept += 1
	}

	return ranges[:kept]
}

// The intersection of two ranges, if it is not empty. `cmp` is the order of
// `T`.
@(private)
range_intersection :: proc(
	range_1: support.Range($T),
	range_2: support.Range(T),
	cmp: proc(a, b: T) -> slice.Ordering,
) -> (
	common: support.Range(T),
	ok: bool,
) {
	result := support.Range(T) {
		start = range_2.start if cmp(range_2.start, range_1.start) != .Less else range_1.start,
		end   = range_2.end if cmp(range_2.end, range_1.end) == .Less else range_1.end,
	}

	if cmp(result.start, result.end) == .Less {
		return result, true
	}
	return
}
