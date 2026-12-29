// Package opening_hours evaluates `opening_hours` values of OpenStreetMap, such
// as `Mo-Fr 09:00-18:00; PH off`. It has the evaluator of the opening-hours
// crate 2.1.6 and the calendars of the compact-calendar crate 2.1.6 (both MIT
// or Apache-2.0).
//
// `opening_hours_from_str` parses an expression into an `Opening_Hours`;
// `opening_hours_is_open` and `opening_hours_state` answer for an instant,
// `opening_hours_iter_range` for a range and `opening_hours_schedule_at` for a
// day. Times are local times: the package knows no time zones, and solar events
// are at fixed times. The holidays are those of the `Context`, none by default.
//
// Parsing, the rules' types and the date arithmetic are in
// opening_hours_syntax.
package mln_third_party_opening_hours

import "core:mem"
import "core:time/datetime"

import "mln:support"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// The first instant that expressions cover.
DATE_START :: datetime.DateTime {
	date = {1900, 1, 1},
}

// The end of the time that expressions cover.
DATE_END :: datetime.DateTime {
	date = {10_000, 1, 1},
}

// A parsed opening hours expression and its evaluation context.
//
// Holds a strong reference to its expression and to its context's calendars, so
// a clone is cheap; free with `opening_hours_destroy`. Crosses threads:
// evaluation only reads it.
Opening_Hours :: struct {
	expr: ^Shared_Opening_Hours_Expression, // Strong.
	ctx:  Context,
}

// A parsed expression shared by reference count.
//
// Crosses threads: the count is atomic.
Shared_Opening_Hours_Expression :: struct {
	using arc:                support.Arc,
	opening_hours_expression: opening_hours_syntax.Opening_Hours_Expression, // Owned, on `arc.allocator`.
}

// Takes ownership of `expr`, which must have been built on `allocator`, and
// returns it with one strong reference, in memory from `allocator`; release
// with `support.arc_release`.
shared_opening_hours_expression_create :: proc(
	expr: opening_hours_syntax.Opening_Hours_Expression,
	allocator := context.allocator,
) -> ^Shared_Opening_Hours_Expression {
	return support.arc_create(
		Shared_Opening_Hours_Expression{opening_hours_expression = expr},
		proc(self: ^Shared_Opening_Hours_Expression) {
			opening_hours_syntax.opening_hours_expression_destroy(&self.opening_hours_expression, self.allocator)
		},
		allocator,
	)
}

// Parses `s`, with the default context.
//
// Returns memory from `allocator`; free with `opening_hours_destroy`. An
// error's data lives in temp memory.
opening_hours_from_str :: proc(
	s: string,
	allocator := context.allocator,
) -> (
	oh: Opening_Hours,
	err: opening_hours_syntax.Error,
) {
	expr := opening_hours_syntax.parse(s, allocator) or_return
	return {expr = shared_opening_hours_expression_create(expr, allocator), ctx = context_default(allocator)}, nil
}

// Shares the expression and the calendars. Free the result with
// `opening_hours_destroy`.
opening_hours_clone :: proc(self: ^Opening_Hours) -> Opening_Hours {
	return {expr = support.arc_clone(self.expr), ctx = context_clone(&self.ctx)}
}

// Releases the expression and the context.
opening_hours_destroy :: proc(self: ^Opening_Hours) {
	support.arc_release(self.expr)
	context_destroy(&self.ctx)
	self^ = {}
}

// A date that the next change of the rules that apply does not come before;
// `ok` is false when none is known.
@(private = "file")
opening_hours_next_change_hint :: proc(self: ^Opening_Hours, date: datetime.Date) -> (hint: datetime.Date, ok: bool) {
	if date_less(date, DATE_START.date) {
		return DATE_START.date, true
	}

	if opening_hours_syntax.opening_hours_expression_is_constant(&self.expr.opening_hours_expression) {
		return DATE_END.date, true
	}

	// A rule without a hint, or no rule at all, gives none.
	result: Maybe(datetime.Date)
	for &rule, i in self.expr.opening_hours_expression.rules {
		// The rule's state is the same all day when its times are the full day,
		// or when it applies neither on this day nor on the one before.
		// Otherwise it may change the next day.
		constant_day :=
			time_selector_is_immutable_full_day(&rule.time_selector) ||
			!day_selector_filter_today_or_yesterday(&rule.day_selector, date, &self.ctx)

		hint: Maybe(datetime.Date)
		if constant_day {
			hint = day_selector_next_change_hint(&rule.day_selector, date, &self.ctx)
		} else if succ, exists := opening_hours_syntax.naive_date_succ_opt(date); exists {
			hint = succ
		}

		result = hint if i == 0 else maybe_date_min(result, hint)
	}
	return result.?
}

// Whether the selector matches `date` or the day before it.
@(private = "file")
day_selector_filter_today_or_yesterday :: proc(
	day_selector: ^opening_hours_syntax.Day_Selector,
	date: datetime.Date,
	ctx: ^Context,
) -> bool {
	if day_selector_filter(day_selector, date, ctx) {
		return true
	}
	yesterday, ok := opening_hours_syntax.naive_date_pred_opt(date)
	return ok && day_selector_filter(day_selector, yesterday, ctx)
}

// The schedule of `date`: always closed for a date outside `DATE_START` to
// `DATE_END`.
//
// Returns memory from `allocator`; free with `schedule_destroy`.
opening_hours_schedule_at :: proc(
	self: ^Opening_Hours,
	date: datetime.Date,
	allocator := context.allocator,
) -> Schedule {
	if date_less(date, DATE_START.date) || !date_less(date, DATE_END.date) {
		return schedule_make(allocator)
	}

	prev_match := false
	prev_eval: Maybe(Schedule)

	for &rules_seq in self.expr.opening_hours_expression.rules {
		curr_match := day_selector_filter(&rules_seq.day_selector, date, &self.ctx)
		curr_eval := rule_sequence_schedule_at(&rules_seq, date, &self.ctx, allocator)

		new_match: bool
		new_eval: Maybe(Schedule)
		if rules_seq.operator == .Normal && (rules_seq.kind == .Open || rules_seq.kind == .Unknown) {
			// A normal rule that closes acts like an additional rule.
			new_match = curr_match || prev_match
			if curr_match {
				new_eval = curr_eval
				maybe_schedule_destroy(&prev_eval)
			} else {
				// The rules before keep their say unless they are closed all
				// day without a comment.
				if prev, ok := prev_eval.?; ok && !schedule_is_always_closed_with_no_comments(&prev) {
					new_eval = prev_eval
					maybe_schedule_destroy(&curr_eval)
				} else {
					maybe_schedule_destroy(&prev_eval)
					new_eval = curr_eval
				}
			}
		} else if rules_seq.operator == .Additional || (rules_seq.operator == .Normal && rules_seq.kind == .Closed) {
			new_match = prev_match || curr_match
			prev, prev_ok := prev_eval.?
			curr, curr_ok := curr_eval.?
			if prev_ok && curr_ok {
				new_eval = schedule_addition(prev, curr)
			} else if prev_ok {
				// At most one of them exists.
				new_eval = prev
			} else {
				new_eval = curr_eval
			}
		} else {
			// A fallback rule counts when the rules before it leave the day
			// closed.
			prev_always_closed := true
			if prev, ok := prev_eval.?; ok {
				prev_always_closed = schedule_is_always_closed_with_no_comments(&prev)
			}
			if prev_match && !prev_always_closed {
				new_match = prev_match
				new_eval = prev_eval
				maybe_schedule_destroy(&curr_eval)
			} else {
				new_match = curr_match
				new_eval = curr_eval
				maybe_schedule_destroy(&prev_eval)
			}
		}

		prev_match = new_match
		prev_eval = new_eval
	}

	if prev, ok := prev_eval.?; ok {
		return schedule_filter_closed_ranges(prev)
	}
	return schedule_make(allocator)
}

// The ranges of a `Time_Domain_Iterator`, cut to `from` and `to`.
//
// Free with `opening_hours_iter_range_naive_iter_destroy`.
@(private)
Opening_Hours_Iter_Range_Naive_Iter :: struct {
	inner: Time_Domain_Iterator, // Owned.
	from:  datetime.DateTime,
	to:    datetime.DateTime,
	// Whether a range that starts at or after `to` was met.
	done:  bool,
}

// `opening_hours_iter_range` in local time.
//
// Returns memory from `allocator`; free with
// `opening_hours_iter_range_naive_iter_destroy`.
@(private = "file")
opening_hours_iter_range_naive :: proc(
	self: ^Opening_Hours,
	from: datetime.DateTime,
	to: datetime.DateTime,
	allocator := context.allocator,
) -> Opening_Hours_Iter_Range_Naive_Iter {
	from_clamped := date_time_min(DATE_END, from)
	to_clamped := date_time_min(DATE_END, to)

	return {
		inner = time_domain_iterator_make(self, from_clamped, to_clamped, allocator),
		from = from_clamped,
		to = to_clamped,
	}
}

// The next range, which the caller owns on the iterator's allocator (free it
// with `date_time_range_destroy`).
@(private = "file")
opening_hours_iter_range_naive_iter_next :: proc(
	self: ^Opening_Hours_Iter_Range_Naive_Iter,
) -> (
	item: Date_Time_Range,
	ok: bool,
) {
	if self.done {
		return {}, false
	}

	dtr := time_domain_iterator_next(&self.inner) or_return

	if !date_time_less(dtr.range.start, self.to) {
		self.done = true
		date_time_range_destroy(&dtr, self.inner.allocator)
		return {}, false
	}

	start := date_time_max(dtr.range.start, self.from)
	end := date_time_min(dtr.range.end, self.to)

	// The comment moves to the result.
	return {range = {start, end}, kind = dtr.kind, comment = dtr.comment}, true
}

@(private = "file")
opening_hours_iter_range_naive_iter_destroy :: proc(self: ^Opening_Hours_Iter_Range_Naive_Iter) {
	time_domain_iterator_destroy(&self.inner)
	self^ = {}
}

// The iterator of `opening_hours_iter_range`.
//
// Free with `opening_hours_iter_range_iter_destroy`.
Opening_Hours_Iter_Range_Iter :: struct {
	inner:  Opening_Hours_Iter_Range_Naive_Iter, // Owned.
	locale: No_Location,
}

// The consecutive ranges of different states from an instant on, crossing days.
// Free with `time_domain_iterator_destroy`.
opening_hours_iter_range :: proc(
	self: ^Opening_Hours,
	from: datetime.DateTime,
	to: datetime.DateTime,
	allocator := context.allocator,
) -> Opening_Hours_Iter_Range_Iter {
	locale := self.ctx.locale
	naive_from := date_time_min(DATE_END, no_location_naive(locale, from))
	naive_to := date_time_min(DATE_END, no_location_naive(locale, to))

	return {inner = opening_hours_iter_range_naive(self, naive_from, naive_to, allocator), locale = locale}
}

// The next range, which the caller owns on the iterator's allocator (free it
// with `date_time_range_destroy`).
opening_hours_iter_range_iter_next :: proc(self: ^Opening_Hours_Iter_Range_Iter) -> (item: Date_Time_Range, ok: bool) {
	dtr := opening_hours_iter_range_naive_iter_next(&self.inner) or_return
	return {
			range = {
				no_location_datetime(self.locale, dtr.range.start),
				no_location_datetime(self.locale, dtr.range.end),
			},
			kind = dtr.kind,
			comment = dtr.comment,
		},
		true
}

opening_hours_iter_range_iter_destroy :: proc(self: ^Opening_Hours_Iter_Range_Iter) {
	opening_hours_iter_range_naive_iter_destroy(&self.inner)
	self^ = {}
}

// The state at `current_time`.
//
//	oh, _ := opening_hours_from_str("12:00-18:00 open, 18:00-20:00 unknown")
//	opening_hours_state(&oh, 2024-11-18 15:00) == (.Open, "")
//	opening_hours_state(&oh, 2024-11-18 19:00) == (.Unknown, "")
//
// The caller owns the comment, on `allocator`, which the evaluation also uses
// for its scratch memory, freed before returning.
opening_hours_state :: proc(
	self: ^Opening_Hours,
	current_time: datetime.DateTime,
	allocator := context.allocator,
) -> (
	kind: opening_hours_syntax.Rule_Kind,
	comment: string,
) {
	it := opening_hours_iter_range(
		self,
		current_time,
		opening_hours_syntax.naive_date_time_add(current_time, opening_hours_syntax.time_delta_minutes(1)),
		allocator,
	)
	defer opening_hours_iter_range_iter_destroy(&it)

	if dtr, ok := opening_hours_iter_range_iter_next(&it); ok {
		return date_time_range_into_state(dtr)
	}
	return .Closed, ""
}

// Whether the state at `current_time` is `.Open`.
//
//	oh, _ := opening_hours_from_str("12:00-18:00 open, 18:00-20:00 unknown")
//	opening_hours_is_open(&oh, 2024-11-18 15:00) == true
//	opening_hours_is_open(&oh, 2024-11-18 19:00) == false
//
// The evaluation's scratch memory comes from `context.allocator` and is freed
// before returning.
opening_hours_is_open :: proc(self: ^Opening_Hours, current_time: datetime.DateTime) -> bool {
	kind, comment := opening_hours_state(self, current_time)
	comment_delete(comment)
	return kind == .Open
}

// The schedule that one rule gives `date`, with the times that run over from
// the day before; nil when the rule applies on neither day.
//
// Returns memory from `allocator`; free with `schedule_destroy`.
@(private = "file")
rule_sequence_schedule_at :: proc(
	rule_sequence: ^opening_hours_syntax.Rule_Sequence,
	date: datetime.Date,
	ctx: ^Context,
	allocator := context.allocator,
) -> Maybe(Schedule) {

	intervals_today := time_selector_intervals_at(ctx, &rule_sequence.time_selector, date, allocator)
	schedule_from_today := build_from_rules_at_date(rule_sequence, date, ctx, intervals_today, allocator)
	delete(intervals_today, allocator)

	// A time may run up to 48:00, so the rule of the day before can reach into
	// this one.
	schedule_from_yesterday: Maybe(Schedule)
	if yesterday, ok := opening_hours_syntax.naive_date_pred_opt(date); ok {
		intervals := time_selector_intervals_at_next_day(ctx, &rule_sequence.time_selector, yesterday, allocator)
		schedule_from_yesterday = build_from_rules_at_date(rule_sequence, yesterday, ctx, intervals, allocator)
		delete(intervals, allocator)
	}

	sched_1, ok_1 := schedule_from_today.?
	sched_2, ok_2 := schedule_from_yesterday.?
	if ok_1 && ok_2 {
		return schedule_addition(sched_1, sched_2)
	}
	if ok_1 {
		return sched_1
	}
	return schedule_from_yesterday
}

// The schedule of `intervals` with the rule's state; nil when the rule does not
// apply on `date`.
//
// Returns memory from `allocator`; free with `schedule_destroy`.
@(private = "file")
build_from_rules_at_date :: proc(
	rule_sequence: ^opening_hours_syntax.Rule_Sequence,
	date: datetime.Date,
	ctx: ^Context,
	intervals: []support.Range(opening_hours_syntax.Extended_Time),
	allocator := context.allocator,
) -> Maybe(Schedule) {
	if !day_selector_filter(&rule_sequence.day_selector, date, ctx) {
		return nil
	}

	kind := rule_sequence.kind
	if day_selector_overrides_kind_to_unknown(&rule_sequence.day_selector, date, ctx) {
		kind = .Unknown
	}
	return schedule_from_ranges(intervals, kind, rule_sequence.comment, allocator)
}

// The consecutive ranges of different states from an instant on, crossing days.
// Free with `time_domain_iterator_destroy`.
@(private)
Time_Domain_Iterator :: struct {
	opening_hours: Opening_Hours, // Owned (a clone).
	curr_date:     datetime.Date,
	curr_schedule: Peekable_Schedule_Into_Iter, // Owned.
	end_datetime:  datetime.DateTime,
	// The allocator of the schedules and of the yielded ranges.
	allocator:     mem.Allocator,
}

// Returns memory from `allocator`; free with `time_domain_iterator_destroy`.
@(private = "file")
time_domain_iterator_make :: proc(
	opening_hours: ^Opening_Hours,
	start_datetime: datetime.DateTime,
	end_datetime: datetime.DateTime,
	allocator := context.allocator,
) -> Time_Domain_Iterator {
	opening_hours := opening_hours_clone(opening_hours)
	start_date := start_datetime.date
	start_time := opening_hours_syntax.extended_time_from_naive_time(start_datetime.time)
	curr_schedule := Peekable_Schedule_Into_Iter {
		iter = schedule_into_iter(opening_hours_schedule_at(&opening_hours, start_date, allocator)),
	}

	if !date_time_less(start_datetime, end_datetime) {
		for {
			tr := peekable_schedule_into_iter_next(&curr_schedule) or_break
			time_range_destroy(&tr, allocator)
		}
	}

	for {
		tr := peekable_schedule_into_iter_peek(&curr_schedule)
		if tr == nil || extended_time_range_contains(tr.range, start_time) {
			break
		}
		next, _ := peekable_schedule_into_iter_next(&curr_schedule)
		time_range_destroy(&next, allocator)
	}

	return {
		opening_hours = opening_hours,
		curr_date = start_date,
		curr_schedule = curr_schedule,
		end_datetime = end_datetime,
		allocator = allocator,
	}
}

// Releases the clone of the expression and frees the current schedule.
@(private = "file")
time_domain_iterator_destroy :: proc(self: ^Time_Domain_Iterator) {
	opening_hours_destroy(&self.opening_hours)
	peekable_schedule_into_iter_destroy(&self.curr_schedule)
	self^ = {}
}

// Moves on to the first range with another state than the given one, or to the
// end. Stops early when the range exceeds `approx_bound_interval_size`.
@(private = "file")
time_domain_iterator_consume_until_next_state :: proc(
	self: ^Time_Domain_Iterator,
	curr_state_kind: opening_hours_syntax.Rule_Kind,
	curr_state_comment: string,
) {
	start_date := self.curr_date

	for {
		tr := peekable_schedule_into_iter_peek(&self.curr_schedule)
		if tr == nil || !(tr.kind == curr_state_kind && tr.comment == curr_state_comment) {
			break
		}

		if max_interval_size, ok := self.opening_hours.ctx.approx_bound_interval_size.?; ok {
			// No difference of two dates exceeds a bound that overflows.
			bound, bound_ok := opening_hours_syntax.time_delta_checked_add(
				max_interval_size,
				opening_hours_syntax.time_delta_days(1),
			)
			if bound_ok && opening_hours_syntax.naive_date_signed_duration_since(self.curr_date, start_date) > bound {
				return
			}
		}

		next, _ := peekable_schedule_into_iter_next(&self.curr_schedule)
		time_range_destroy(&next, self.allocator)

		if peekable_schedule_into_iter_peek(&self.curr_schedule) == nil {
			next_change_hint: datetime.Date
			if hint, hint_ok := opening_hours_next_change_hint(&self.opening_hours, self.curr_date); hint_ok {
				next_change_hint = hint
			} else if succ, succ_ok := opening_hours_syntax.naive_date_succ_opt(self.curr_date); succ_ok {
				next_change_hint = succ
			} else {
				return
			}

			if !date_less(self.curr_date, next_change_hint) {
				// Guards against a hint that does not move on.
				return
			}
			self.curr_date = next_change_hint

			if date_less(self.end_datetime.date, self.curr_date) || !date_less(self.curr_date, DATE_END.date) {
				break
			}

			peekable_schedule_into_iter_destroy(&self.curr_schedule)
			self.curr_schedule = Peekable_Schedule_Into_Iter {
				iter = schedule_into_iter(
					opening_hours_schedule_at(&self.opening_hours, self.curr_date, self.allocator),
				),
			}
		}
	}
}

// The next range, which the caller owns on the iterator's allocator (free it
// with `date_time_range_destroy`).
@(private = "file")
time_domain_iterator_next :: proc(self: ^Time_Domain_Iterator) -> (item: Date_Time_Range, ok: bool) {
	peeked := peekable_schedule_into_iter_peek(&self.curr_schedule)
	if peeked == nil {
		return {}, false
	}
	curr_tr := time_range_clone(peeked, self.allocator)

	start_time, start_ok := opening_hours_syntax.naive_time_try_from_extended_time(curr_tr.range.start)
	if !start_ok {
		time_range_destroy(&curr_tr, self.allocator)
		return {}, false
	}
	start := datetime.DateTime {
		date = self.curr_date,
		time = start_time,
	}

	time_domain_iterator_consume_until_next_state(self, curr_tr.kind, curr_tr.comment)
	end_date := self.curr_date

	end_time := opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_00
	if tr := peekable_schedule_into_iter_peek(&self.curr_schedule); tr != nil {
		end_time = tr.range.start
	}

	end_naive_time, end_ok := opening_hours_syntax.naive_time_try_from_extended_time(end_time)
	if !end_ok {
		time_range_destroy(&curr_tr, self.allocator)
		return {}, false
	}
	end := date_time_min(self.end_datetime, datetime.DateTime{date = end_date, time = end_naive_time})

	// A range that is long enough counts as infinite.
	if max_interval_size, approx := self.opening_hours.ctx.approx_bound_interval_size.?; approx {
		if opening_hours_syntax.naive_date_time_signed_duration_since(end, start) > max_interval_size {
			return {range = {start, DATE_END}, kind = curr_tr.kind, comment = curr_tr.comment}, true
		}
	}

	// The comment moves to the result.
	return {range = {start, end}, kind = curr_tr.kind, comment = curr_tr.comment}, true
}

// A schedule's iterator with one range of look-ahead.
//
// Free with `peekable_schedule_into_iter_destroy`.
@(private = "file")
Peekable_Schedule_Into_Iter :: struct {
	iter:        Schedule_Into_Iter, // Owned.
	// Whether the next item has been read ahead.
	has_peeked:  bool,
	// Whether that item exists; it is `peeked` then, which owns it.
	peeked_some: bool,
	peeked:      Time_Range,
}

// The next range, borrowed until the next call; nil at the end.
@(private = "file")
peekable_schedule_into_iter_peek :: proc(self: ^Peekable_Schedule_Into_Iter) -> ^Time_Range {
	if !self.has_peeked {
		self.peeked, self.peeked_some = schedule_into_iter_next(&self.iter)
		self.has_peeked = true
	}
	if self.peeked_some {
		return &self.peeked
	}
	return nil
}

// The next range, which the caller owns.
@(private = "file")
peekable_schedule_into_iter_next :: proc(self: ^Peekable_Schedule_Into_Iter) -> (item: Time_Range, ok: bool) {
	if !self.has_peeked {
		return schedule_into_iter_next(&self.iter)
	}
	self.has_peeked = false
	if !self.peeked_some {
		return {}, false
	}
	self.peeked_some = false
	item = self.peeked
	self.peeked = {}
	return item, true
}

@(private = "file")
peekable_schedule_into_iter_destroy :: proc(self: ^Peekable_Schedule_Into_Iter) {
	if self.peeked_some {
		time_range_destroy(&self.peeked, self.iter.ranges.allocator)
	}
	schedule_into_iter_destroy(&self.iter)
	self^ = {}
}

// Destroys the schedule of `s`, if any, and leaves nil.
@(private = "file")
maybe_schedule_destroy :: proc(s: ^Maybe(Schedule)) {
	if schedule, ok := &s.?; ok {
		schedule_destroy(schedule)
	}
	s^ = nil
}

@(private = "file")
extended_time_range_contains :: proc(
	range: support.Range(opening_hours_syntax.Extended_Time),
	time_: opening_hours_syntax.Extended_Time,
) -> bool {
	return !extended_time_less(time_, range.start) && extended_time_less(time_, range.end)
}

@(private = "file")
date_time_less :: proc(a, b: datetime.DateTime) -> bool {
	return opening_hours_syntax.naive_date_time_cmp(a, b) == .Less
}

@(private = "file")
date_time_min :: proc(a, b: datetime.DateTime) -> datetime.DateTime {
	return b if date_time_less(b, a) else a
}

@(private = "file")
date_time_max :: proc(a, b: datetime.DateTime) -> datetime.DateTime {
	return a if date_time_less(b, a) else b
}
