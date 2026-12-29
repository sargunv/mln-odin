package mln_third_party_regex

// Interval sets, the character classes of an `Hir`.
//
// The primary invariant of an interval set is its canonical order: an ordered
// sequence of intervals where no two are overlapping or adjacent. The procs
// here break it on the way, but no caller sees that.
//
// Since case folding breaks that invariant, it is part of this API even though
// it is a little out of place in an otherwise generic interval set.
//
// Some of the complexity here comes from preserving the sequential
// representation without using much additional memory: at most twice the set's,
// and amortized. Character classes, especially Unicode ones, can become quite
// large, and regex compilation should stay fast in debug builds too.
//
// The sets are generic over the two range types of syntax_hir.odin. What
// differs between them are the procs marked as implementations of `Interval`,
// `Bound` and `Ord`, from which tools/derive_gen writes the groups
// `interval_case_fold_simple`, `bound_<name>` and `ord_cmp`.

import "base:intrinsics"
import "core:slice"

// A sorted set of non-overlapping intervals, generic over the two range
// types `Class_Unicode_Range` and `Class_Bytes_Range`.
@(private)
Interval_Set :: struct($I: typeid) {
	// A sorted set of non-overlapping ranges.
	ranges: [dynamic]I, // Owned.
	// While not required at all for correctness, we keep track of whether an
	// interval set has been case folded or not. This helps us avoid doing
	// redundant work if, for example, a set has already been cased folded.
	// And note that whether a set is folded or not is preserved through
	// all of the pairwise set operations. That is, if both interval sets
	// have been case folded, then any of difference, union, intersection or
	// symmetric difference all produce a case folded set.
	//
	// Note that when this is true, it *must* be the case that the set is case
	// folded. But when it's false, the set *may* be case folded. In other
	// words, we only set this to true when we know it to be case, but we're
	// okay with it being false if it would otherwise be costly to determine
	// whether it should be true. This means code cannot assume that a false
	// value necessarily indicates that the set is not case folded.
	//
	// Bottom line: this is a performance optimization.
	folded: bool,
}

// The `folded` property is not part of a set's identity: it is strictly an
// optimization.
@(private)
interval_set_equal :: proc(self, other: ^Interval_Set($I)) -> bool {
	return slice.equal(self.ranges[:], other.ranges[:])
}

// Returns memory from `allocator`; free with `interval_set_destroy`.
@(private)
interval_set_clone :: proc(self: ^Interval_Set($I), allocator := context.allocator) -> Interval_Set(I) {
	ranges := make([dynamic]I, 0, len(self.ranges), allocator)
	append(&ranges, ..self.ranges[:])
	return {ranges = ranges, folded = self.folded}
}

// Frees the ranges.
@(private)
interval_set_destroy :: proc(self: ^Interval_Set($I)) {
	delete(self.ranges)
	self^ = {}
}

// Create a new set from a sequence of intervals. Each interval is
// specified as a pair of bounds, where both bounds are inclusive.
//
// The given ranges do not need to be in any specific order, and ranges
// may overlap.
//
// Returns memory from `allocator`; free with `interval_set_destroy`.
@(private)
interval_set_make :: proc($I: typeid, intervals: []I, allocator := context.allocator) -> Interval_Set(I) {
	set := Interval_Set(I) {
		ranges = make([dynamic]I, 0, len(intervals), allocator),
		folded = len(intervals) == 0, // An empty set is case folded.
	}
	append(&set.ranges, ..intervals)
	interval_set_canonicalize(&set)
	return set
}

// Add a new interval to this set.
@(private)
interval_set_push :: proc(self: ^Interval_Set($I), interval: I) {
	interval := interval
	i, found := slice.binary_search_by(self.ranges[:], interval, proc(a, b: I) -> slice.Ordering {
		return ord_cmp(a, b)
	})
	if found {
		// Exact match, `interval` is already in the set.
		return
	}

	// The search finds us the first index where the previous interval
	// start is less than or equal to the new interval start. Since the
	// existing intervals are non-overlapping we only need to try to union
	// this single preceding interval
	start := i
	if i >= 1 {
		if merged, ok := interval_union(self.ranges[i - 1], interval); ok {
			interval = merged
			start = i - 1
		}
	}
	// `interval` may overlap any number of intervals following the
	// insertion point so will union each of them until we reach the
	// first non-overlapping interval
	end := i
	for after, after_i in self.ranges[i:] {
		merged := interval_union(interval, after) or_break
		interval = merged
		end = i + after_i + 1
	}
	remove_range(&self.ranges, start, end)
	inject_at(&self.ranges, start, interval)

	// We don't know whether the new interval added here is considered
	// case folded, so we conservatively assume that the entire set is
	// no longer case folded if it was previously.
	self.folded = false
}

// Expand this interval set such that it contains all case folded
// characters. For example, if this class consists of the range `a-z`,
// then applying case folding will result in the class containing both the
// ranges `a-z` and `A-Z`.
//
// This returns an error if the necessary case mapping data is not
// available.
@(private)
interval_set_case_fold_simple :: proc(self: ^Interval_Set($I)) -> (err: Case_Fold_Error) {
	if self.folded {
		return .None
	}
	defer interval_set_canonicalize(self)
	original_len := len(self.ranges)
	for i in 0 ..< original_len {
		interval_case_fold_simple(self.ranges[i], &self.ranges) or_return
	}
	self.folded = true
	return .None
}

// Union this set with the given set, in place.
@(private)
interval_set_union :: proc(self: ^Interval_Set($I), other: ^Interval_Set(I)) {
	if len(other.ranges) == 0 || slice.equal(self.ranges[:], other.ranges[:]) {
		return
	}
	// This could almost certainly be done more efficiently.
	append(&self.ranges, ..other.ranges[:])
	interval_set_canonicalize(self)
	self.folded = self.folded && other.folded
}

// Intersect this set with the given set, in place.
@(private)
interval_set_intersect :: proc(self: ^Interval_Set($I), other: ^Interval_Set(I)) {
	if len(self.ranges) == 0 {
		return
	}
	if len(other.ranges) == 0 {
		clear(&self.ranges)
		// An empty set is case folded.
		self.folded = true
		return
	}

	// There should be a way to do this in-place with constant memory,
	// but I couldn't figure out a simple way to do it. So just append
	// the intersection to the end of this range, and then drain it before
	// we're done.
	drain_end := len(self.ranges)

	a, b := 0, 0
	for a < drain_end && b < len(other.ranges) {
		if ab, ok := interval_intersect(self.ranges[a], other.ranges[b]); ok {
			append(&self.ranges, ab)
		}
		if self.ranges[a].end < other.ranges[b].end {
			a += 1
		} else {
			b += 1
		}
	}
	remove_range(&self.ranges, 0, drain_end)
	self.folded = self.folded && other.folded
}

// Subtract the given set from this set, in place.
@(private)
interval_set_difference :: proc(self: ^Interval_Set($I), other: ^Interval_Set(I)) {
	if len(self.ranges) == 0 || len(other.ranges) == 0 {
		return
	}

	// This algorithm is (to me) surprisingly complex. A search of the
	// interwebs indicate that this is a potentially interesting problem.
	// Folks seem to suggest interval or segment trees, but I'd like to
	// avoid the overhead (both runtime and conceptual) of that.
	//
	// The following is basically my Shitty First Draft. Therefore, in
	// order to grok it, you probably need to read each line carefully.
	// Simplifications are most welcome!
	//
	// Remember, we can assume the canonical format invariant here, which
	// says that all ranges are sorted, not overlapping and not adjacent in
	// each class.
	drain_end := len(self.ranges)
	a, b := 0, 0
	loop: for a < drain_end && b < len(other.ranges) {
		// Basically, the easy cases are when neither range overlaps with
		// each other. If the `b` range is less than our current `a`
		// range, then we can skip it and move on.
		if other.ranges[b].end < self.ranges[a].start {
			b += 1
			continue
		}
		// ... similarly for the `a` range. If it's less than the smallest
		// `b` range, then we can add it as-is.
		if self.ranges[a].end < other.ranges[b].start {
			append(&self.ranges, self.ranges[a])
			a += 1
			continue
		}
		// Otherwise, we have overlapping ranges.

		// This part is tricky and was non-obvious to me without looking
		// at explicit examples (see the tests). The trickiness stems from
		// two things: 1) subtracting a range from another range could
		// yield two ranges and 2) after subtracting a range, it's possible
		// that future ranges can have an impact. The loop below advances
		// the `b` ranges until they can't possible impact the current
		// range.
		//
		// For example, if our `a` range is `a-t` and our next three `b`
		// ranges are `a-c`, `g-i`, `r-t` and `x-z`, then we need to apply
		// subtraction three times before moving on to the next `a` range.
		range := self.ranges[a]
		for b < len(other.ranges) && !interval_is_intersection_empty(range, other.ranges[b]) {
			old_range := range
			left, right := interval_difference(range, other.ranges[b])
			lower, any_left := left.?
			if !any_left {
				// We lost the entire range, so move on to the next
				// without adding this one.
				a += 1
				continue loop
			}
			range = lower
			if rest, ok := right.?; ok {
				append(&self.ranges, range)
				range = rest
			}
			// It's possible that the `b` range has more to contribute
			// here. In particular, if it is greater than the original
			// range, then it might impact the next `a` range *and* it
			// has impacted the current `a` range as much as possible,
			// so we can quit. We don't bump `b` so that the next `a`
			// range can apply it.
			if other.ranges[b].end > old_range.end {
				break
			}
			// Otherwise, the next `b` range might apply to the current
			// `a` range.
			b += 1
		}
		append(&self.ranges, range)
		a += 1
	}
	for i in a ..< drain_end {
		append(&self.ranges, self.ranges[i])
	}
	remove_range(&self.ranges, 0, drain_end)
	self.folded = self.folded && other.folded
}

// Compute the symmetric difference of the two sets, in place.
//
// This computes the symmetric difference of two interval sets. This
// removes all elements in this set that are also in the given set,
// but also adds all elements from the given set that aren't in this
// set. That is, the set will contain all elements in either set,
// but will not contain any elements that are in both sets.
@(private)
interval_set_symmetric_difference :: proc(self: ^Interval_Set($I), other: ^Interval_Set(I)) {
	// TODO(burntsushi): Fix this so that it amortizes allocation.
	intersection := interval_set_clone(self, self.ranges.allocator)
	defer interval_set_destroy(&intersection)
	interval_set_intersect(&intersection, other)
	interval_set_union(self, other)
	interval_set_difference(self, &intersection)
}

// Negate this interval set.
//
// For all `x` where `x` is any element, if `x` was in this set, then it
// will not be in this set after negation.
@(private)
interval_set_negate :: proc(self: ^Interval_Set($I)) {
	min_value := bound_min_value(type_of(I{}.start))
	max_value := bound_max_value(type_of(I{}.start))
	if len(self.ranges) == 0 {
		append(&self.ranges, interval_make(I, min_value, max_value))
		// The set containing everything must case folded.
		self.folded = true
		return
	}

	// There should be a way to do this in-place with constant memory,
	// but I couldn't figure out a simple way to do it. So just append
	// the negation to the end of this range, and then drain it before
	// we're done.
	drain_end := len(self.ranges)

	// We do checked arithmetic below because of the canonical ordering
	// invariant.
	if self.ranges[0].start > min_value {
		upper := bound_decrement(self.ranges[0].start)
		append(&self.ranges, interval_make(I, min_value, upper))
	}
	for i in 1 ..< drain_end {
		lower := bound_increment(self.ranges[i - 1].end)
		upper := bound_decrement(self.ranges[i].start)
		append(&self.ranges, interval_make(I, lower, upper))
	}
	if self.ranges[drain_end - 1].end < max_value {
		lower := bound_increment(self.ranges[drain_end - 1].end)
		append(&self.ranges, interval_make(I, lower, max_value))
	}
	remove_range(&self.ranges, 0, drain_end)
	// We don't need to update whether this set is folded or not, because
	// it is conservatively preserved through negation. Namely, if a set
	// is not folded, then it is possible that its negation is folded, for
	// example, [^☃]. But we're fine with assuming that the set is not
	// folded in that case. (`folded` permits false negatives but not false
	// positives.)
	//
	// But what about when a set is folded, is its negation also
	// necessarily folded? Yes. Because if a set is folded, then for every
	// character in the set, it necessarily included its equivalence class
	// of case folded characters. Negating it in turn means that all
	// equivalence classes in the set are negated, and any equivalence
	// class that was previously not in the set is now entirely in the set.
}

// Converts this set into a canonical ordering.
@(private = "file")
interval_set_canonicalize :: proc(self: ^Interval_Set($I)) {
	if interval_set_is_canonical(self) {
		return
	}
	slice.sort_by_cmp(self.ranges[:], proc(a, b: I) -> slice.Ordering {
		return ord_cmp(a, b)
	})

	// Is there a way to do this in-place with constant memory? I couldn't
	// figure out a way to do it. So just append the canonicalization to
	// the end of this range, and then drain it before we're done.
	drain_end := len(self.ranges)
	for oldi in 0 ..< drain_end {
		// If we've added at least one new range, then check if we can
		// merge this range in the previously added range.
		if len(self.ranges) > drain_end {
			last := &self.ranges[len(self.ranges) - 1]
			if merged, ok := interval_union(last^, self.ranges[oldi]); ok {
				last^ = merged
				continue
			}
		}
		append(&self.ranges, self.ranges[oldi])
	}
	remove_range(&self.ranges, 0, drain_end)
}

// Returns true if and only if this class is in a canonical ordering.
@(private = "file")
interval_set_is_canonical :: proc(self: ^Interval_Set($I)) -> bool {
	for i in 1 ..< len(self.ranges) {
		a, b := self.ranges[i - 1], self.ranges[i]
		if ord_cmp(a, b) != .Less || interval_is_contiguous(a, b) {
			return false
		}
	}
	return true
}

// Creates the interval between two bounds, in either order.
@(private)
interval_make :: proc($I: typeid, lower, upper: $B) -> I {
	return {start = min(lower, upper), end = max(lower, upper)}
}

// The union of two ranges; `ok` is false if they aren't contiguous.
@(private)
interval_union :: proc(self, other: $I) -> (merged: I, ok: bool) {
	if !interval_is_contiguous(self, other) {
		return
	}
	return {start = min(self.start, other.start), end = max(self.end, other.end)}, true
}

// The intersection of two ranges; `ok` is false if it is empty.
@(private)
interval_intersect :: proc(self, other: $I) -> (common: I, ok: bool) {
	lower := max(self.start, other.start)
	upper := min(self.end, other.end)
	if lower > upper {
		return
	}
	return {start = lower, end = upper}, true
}

// What is left of this range without the other one: none, one or two ranges,
// the lower one first.
@(private)
interval_difference :: proc(self, other: $I) -> (first, second: Maybe(I)) {
	if interval_is_subset(self, other) {
		return nil, nil
	}
	if interval_is_intersection_empty(self, other) {
		return self, nil
	}
	if other.start > self.start {
		first = interval_make(I, self.start, bound_decrement(other.start))
	}
	if other.end < self.end {
		upper := interval_make(I, bound_increment(other.end), self.end)
		if first == nil {
			first = upper
		} else {
			second = upper
		}
	}
	return
}

// Returns true if and only if the two ranges are contiguous. Two ranges
// are contiguous if and only if the ranges are either overlapping or
// adjacent.
@(private)
interval_is_contiguous :: proc(self, other: $I) -> bool {
	lower := max(u32(self.start), u32(other.start))
	upper := min(u32(self.end), u32(other.end))
	return lower <= intrinsics.saturating_add(upper, 1)
}

// Returns true if and only if the intersection of this range and the
// other range is empty.
@(private)
interval_is_intersection_empty :: proc(self, other: $I) -> bool {
	return max(self.start, other.start) > min(self.end, other.end)
}

// Returns true if and only if this range is a subset of the other range.
@(private)
interval_is_subset :: proc(self, other: $I) -> bool {
	lower1, upper1 := self.start, self.end
	lower2, upper2 := other.start, other.end
	return (lower2 <= lower1 && lower1 <= upper2) && (lower2 <= upper1 && upper1 <= upper2)
}

// impl(Bound)
@(private)
u8_min_value :: proc($T: typeid) -> u8 where T == u8 {
	return 0
}

// impl(Bound)
@(private)
u8_max_value :: proc($T: typeid) -> u8 where T == u8 {
	return max(u8)
}

// Saturates; the canonical ordering keeps callers below the maximum.
//
// impl(Bound)
@(private)
u8_increment :: proc(self: u8) -> u8 {
	return intrinsics.saturating_add(self, 1)
}

// Saturates; the canonical ordering keeps callers above 0.
//
// impl(Bound)
@(private)
u8_decrement :: proc(self: u8) -> u8 {
	return intrinsics.saturating_sub(self, 1)
}

// impl(Bound)
@(private)
rune_min_value :: proc($T: typeid) -> rune where T == rune {
	return 0x00
}

// impl(Bound)
@(private)
rune_max_value :: proc($T: typeid) -> rune where T == rune {
	return 0x10FFFF
}

// The next Unicode scalar value, skipping the surrogates. Saturates at
// U+10FFFF; the canonical ordering keeps callers below it.
//
// impl(Bound)
@(private)
rune_increment :: proc(self: rune) -> rune {
	switch self {
	case 0xD7FF:
		return 0xE000
	case:
		return min(self + 1, 0x10FFFF)
	}
}

// The previous Unicode scalar value, skipping the surrogates. Saturates at
// U+0000; the canonical ordering keeps callers above it.
//
// impl(Bound)
@(private)
rune_decrement :: proc(self: rune) -> rune {
	switch self {
	case 0xE000:
		return 0xD7FF
	case:
		return max(self - 1, 0)
	}
}
