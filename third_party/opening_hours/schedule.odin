package mln_third_party_opening_hours

import "core:slice"
import "core:strings"

import "mln:support"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// A period of a day with its state.
//
// Its comment is owned; free with `time_range_destroy` and the allocator it was
// made with (that of its `Schedule`).
Time_Range :: struct {
	range:   support.Range(opening_hours_syntax.Extended_Time),
	kind:    opening_hours_syntax.Rule_Kind,
	comment: string, // Owned.
}

// Returns memory from `allocator`; free with `time_range_destroy`.
time_range_clone :: proc(self: ^Time_Range, allocator := context.allocator) -> Time_Range {
	return {range = self.range, kind = self.kind, comment = comment_clone(self.comment, allocator)}
}

// Frees the comment with `allocator`.
time_range_destroy :: proc(self: ^Time_Range, allocator := context.allocator) {
	comment_delete(self.comment, allocator)
	self^ = {}
}

// The states of a day: the ranges it holds, and closed elsewhere.
// `schedule_into_iter` yields the consecutive ranges of different states,
// without holes.
//
// Owns its ranges and their comments, on the allocator of `inner`; free with
// `schedule_destroy`.
Schedule :: struct {
	// Disjoint, by increasing start.
	inner: [dynamic]Time_Range, // Owned.
}

// A schedule that is always closed.
//
// Returns memory from `allocator`; free with `schedule_destroy`.
schedule_make :: proc(allocator := context.allocator) -> Schedule {
	return {inner = make([dynamic]Time_Range, allocator)}
}

// A schedule that has one state in `ranges`, empty ones left out.
//
// Each range keeps its own copy of `comment`. Returns memory from `allocator`;
// free with `schedule_destroy`.
schedule_from_ranges :: proc(
	ranges: []support.Range(opening_hours_syntax.Extended_Time),
	kind: opening_hours_syntax.Rule_Kind,
	comment: string,
	allocator := context.allocator,
) -> Schedule {
	inner := make([dynamic]Time_Range, 0, len(ranges), allocator)
	for range in ranges {
		if extended_time_less(range.start, range.end) {
			append(&inner, Time_Range{range = range, kind = kind, comment = comment_clone(comment, allocator)})
		}
	}

	// Make the ranges disjoint and increasing.
	if len(inner) > 1 {
		// Which of two ranges with one start comes first decides the merged end
		// below, so the order of equal starts must stay as this sort leaves it.
		support.sort_unstable_by_cmp(inner[:], proc(a, b: Time_Range) -> slice.Ordering {
			return opening_hours_syntax.extended_time_cmp(a.range.start, b.range.start)
		}, {size = 24, not_copy = true})
		i_kept := 0 // the last element to be kept

		for i_next in 1 ..< len(inner) {
			if !extended_time_less(inner[i_kept].range.end, inner[i_next].range.start) {
				inner[i_kept].range.end = inner[i_next].range.end
			} else {
				i_kept += 1
				slice.swap(inner[:], i_kept, i_next)
			}
		}

		for &tr in inner[i_kept + 1:] {
			time_range_destroy(&tr, allocator)
		}
		resize(&inner, i_kept + 1)
	}

	return {inner = inner}
}

// Frees the ranges and their comments.
schedule_destroy :: proc(self: ^Schedule) {
	support.destroy_list(&self.inner, time_range_destroy, self.inner.allocator)
	self^ = {}
}

// Whether the schedule is closed all day, without a comment.
@(private)
schedule_is_always_closed_with_no_comments :: proc(self: ^Schedule) -> bool {
	for &rg in self.inner {
		if !(rg.kind == .Closed && len(rg.comment) == 0) {
			return false
		}
	}
	return true
}

// Removes the closed ranges without a comment, which the holes stand for.
//
// Takes ownership of `self` and returns it.
schedule_filter_closed_ranges :: proc(self: Schedule) -> Schedule {
	self := self
	kept := 0
	for i in 0 ..< len(self.inner) {
		rg := &self.inner[i]
		if rg.kind != .Closed || len(rg.comment) != 0 {
			self.inner[kept] = rg^
			kept += 1
		} else {
			time_range_destroy(rg, self.inner.allocator)
		}
	}
	resize(&self.inner, kept)

	return self
}

// The schedule of `self` with the ranges of `other` over it.
//
// Takes ownership of both, which must share an allocator.
schedule_addition :: proc(self: Schedule, other: Schedule) -> Schedule {
	// TODO (optimisation): this takes quadratic time and could be linear.
	self := self
	other := other
	for tr in pop_safe(&other.inner) {
		self = schedule_insert(self, tr)
	}
	schedule_destroy(&other)
	return self
}

// Puts `ins_tr` over the ranges of `self`. Takes ownership of both.
@(private = "file")
schedule_insert :: proc(self: Schedule, ins_tr: Time_Range) -> Schedule {
	self := self
	ins_tr := ins_tr
	allocator := self.inner.allocator

	// The parts of the ranges before and after the inserted one.

	ins_start := ins_tr.range.start
	ins_end := ins_tr.range.end

	before := make([dynamic]Time_Range, allocator)
	for &tr in self.inner {
		if !extended_time_less(tr.range.start, ins_end) {
			continue
		}
		cloned := time_range_clone(&tr, allocator)
		cloned.range.end = extended_time_min(cloned.range.end, ins_tr.range.start)

		if extended_time_less(cloned.range.start, cloned.range.end) {
			append(&before, cloned)
		} else {
			time_range_destroy(&cloned, allocator)
		}
	}

	after := make([dynamic]Time_Range, allocator)
	for &tr in self.inner {
		if !extended_time_less(ins_start, tr.range.end) {
			time_range_destroy(&tr, allocator)
			continue
		}
		tr.range.start = extended_time_max(tr.range.start, ins_tr.range.end)

		if extended_time_less(tr.range.start, tr.range.end) {
			append(&after, tr)
		} else {
			time_range_destroy(&tr, allocator)
		}
	}
	delete(self.inner)
	self.inner = nil

	// Merge it with the ranges of the same state that it touches.

	for len(before) > 0 {
		tr := &before[len(before) - 1]
		if !(tr.range.end == ins_tr.range.start && time_range_same_state(tr, &ins_tr)) {
			break
		}
		ins_tr.range.start = tr.range.start
		time_range_destroy(tr, allocator)
		pop(&before)
	}

	after_index := 0
	for after_index < len(after) {
		tr := &after[after_index]
		if !(ins_tr.range.end == tr.range.start && time_range_same_state(tr, &ins_tr)) {
			break
		}
		ins_tr.range.end = tr.range.end
		time_range_destroy(tr, allocator)
		after_index += 1
	}

	inner := before
	append(&inner, ins_tr)
	append(&inner, ..after[after_index:])
	delete(after)
	return {inner = inner}
}

// An iterator over the schedule's consecutive ranges of different states, from
// 00:00 to 24:00.
//
// Takes ownership of `self`; free the iterator with
// `schedule_into_iter_destroy`.
schedule_into_iter :: proc(self: Schedule) -> Schedule_Into_Iter {
	return {last_end = opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_00, ranges = self.inner}
}

// Return value for `schedule_into_iter`.
//
// Owns the ranges it has not yielded yet; free with
// `schedule_into_iter_destroy`.
Schedule_Into_Iter :: struct {
	last_end: opening_hours_syntax.Extended_Time,
	// The ranges from `index` on are still to come.
	ranges:   [dynamic]Time_Range, // Owned.
	index:    int,
}

// The state of the holes.
@(private = "file")
SCHEDULE_INTO_ITER_HOLES_STATE_KIND :: opening_hours_syntax.Rule_Kind.Closed
@(private = "file")
SCHEDULE_INTO_ITER_HOLES_STATE_COMMENT :: ""

// Frees the ranges not yielded yet.
schedule_into_iter_destroy :: proc(self: ^Schedule_Into_Iter) {
	for &tr in self.ranges[self.index:] {
		time_range_destroy(&tr, self.ranges.allocator)
	}
	delete(self.ranges)
	self^ = {}
}

// `value`, once it is noted as yielded. An empty range ends the iteration.
@(private = "file")
schedule_into_iter_yielded :: proc(self: ^Schedule_Into_Iter, value: Time_Range) -> (item: Time_Range, ok: bool) {
	value := value
	if !extended_time_less(value.range.start, value.range.end) {
		time_range_destroy(&value, self.ranges.allocator)
		self.last_end = opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_24
		return {}, false
	}

	self.last_end = value.range.end
	return value, true
}

// The next range, which the caller owns on the schedule's allocator (free it
// with `time_range_destroy`); `ok` false once 24:00 is reached.
schedule_into_iter_next :: proc(self: ^Schedule_Into_Iter) -> (item: Time_Range, ok: bool) {
	if !extended_time_less(self.last_end, opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_24) {
		return {}, false
	}

	allocator := self.ranges.allocator
	yielded_range: Time_Range
	if self.index < len(self.ranges) && self.ranges[self.index].range.start == self.last_end {
		// Start from an interval
		yielded_range = self.ranges[self.index]
		self.index += 1
	} else {
		// Start from a hole
		start := self.last_end
		end := self.ranges[self.index].range.start if self.index < len(self.ranges) else start
		yielded_range = Time_Range {
			range   = {start, end},
			kind    = SCHEDULE_INTO_ITER_HOLES_STATE_KIND,
			comment = "",
		}
	}

	for self.index < len(self.ranges) {
		next_range := &self.ranges[self.index]
		if extended_time_less(yielded_range.range.end, next_range.range.start) {
			// A closed range goes on through the hole; any other ends before
			// it.
			if time_range_is_holes_state(&yielded_range) {
				yielded_range.range.end = next_range.range.start
			} else {
				return schedule_into_iter_yielded(self, yielded_range)
			}
		}

		if !time_range_same_state(&yielded_range, next_range) {
			return schedule_into_iter_yielded(self, yielded_range)
		}
		self.index += 1

		yielded_range.range.end = next_range.range.end
		time_range_destroy(next_range, allocator)
	}

	if time_range_is_holes_state(&yielded_range) {
		// The last hole.
		yielded_range.range.end = opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_24
	}

	return schedule_into_iter_yielded(self, yielded_range)
}

@(private)
time_range_same_state :: proc(a, b: ^Time_Range) -> bool {
	return a.kind == b.kind && a.comment == b.comment
}

@(private = "file")
time_range_is_holes_state :: proc(tr: ^Time_Range) -> bool {
	return tr.kind == SCHEDULE_INTO_ITER_HOLES_STATE_KIND && tr.comment == SCHEDULE_INTO_ITER_HOLES_STATE_COMMENT
}

// A copy on `allocator`; the empty comment is never allocated.
@(private)
comment_clone :: proc(comment: string, allocator := context.allocator) -> string {
	if len(comment) == 0 {
		return ""
	}
	return strings.clone(comment, allocator)
}

// Frees a comment that `comment_clone` made.
@(private)
comment_delete :: proc(comment: string, allocator := context.allocator) {
	if len(comment) > 0 {
		delete(comment, allocator)
	}
}

@(private)
extended_time_less :: proc(a, b: opening_hours_syntax.Extended_Time) -> bool {
	return opening_hours_syntax.extended_time_cmp(a, b) == .Less
}

@(private = "file")
extended_time_min :: proc(a, b: opening_hours_syntax.Extended_Time) -> opening_hours_syntax.Extended_Time {
	return b if extended_time_less(b, a) else a
}

@(private = "file")
extended_time_max :: proc(a, b: opening_hours_syntax.Extended_Time) -> opening_hours_syntax.Extended_Time {
	return a if extended_time_less(b, a) else b
}
