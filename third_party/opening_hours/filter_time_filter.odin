package mln_third_party_opening_hours

// The time selectors' ranges on a date. The groups
// `time_filter_is_immutable_full_day` and `time_filter_as_naive` have a proc
// for each kind of selector (tools/derive_gen writes them from the `impl`
// markers).

import "core:time/datetime"

import "mln:support"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// The union of the time selector's ranges on `date`, cut to the day
// (00:00 to 24:00), by increasing start.
//
// Returns memory from `allocator`; free with `delete(list, allocator)`.
@(private)
time_selector_intervals_at :: proc(
	ctx: ^Context,
	time_selector: ^opening_hours_syntax.Time_Selector,
	date: datetime.Date,
	allocator := context.allocator,
) -> []support.Range(opening_hours_syntax.Extended_Time) {
	ranges := make([dynamic]support.Range(opening_hours_syntax.Extended_Time), allocator)
	naive := time_selector_as_naive(time_selector, ctx, date)
	for range in naive_time_selector_iterator_next(&naive) {
		r := range_intersection(
			range,
			support.Range(opening_hours_syntax.Extended_Time) {
				opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_00,
				opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_24,
			},
			opening_hours_syntax.extended_time_cmp,
		) or_continue
		append(&ranges, r)
	}
	return ranges_union(ranges, opening_hours_syntax.extended_time_cmp)
}

// The union of the parts of the time selector's ranges on `date` that
// overflow on the next day (24:00 to 48:00), moved to that day, by
// increasing start.
//
// Returns memory from `allocator`; free with `delete(list, allocator)`.
@(private)
time_selector_intervals_at_next_day :: proc(
	ctx: ^Context,
	time_selector: ^opening_hours_syntax.Time_Selector,
	date: datetime.Date,
	allocator := context.allocator,
) -> []support.Range(opening_hours_syntax.Extended_Time) {
	ranges := make([dynamic]support.Range(opening_hours_syntax.Extended_Time), allocator)
	naive := time_selector_as_naive(time_selector, ctx, date)
	for range in naive_time_selector_iterator_next(&naive) {
		r := range_intersection(
			range,
			support.Range(opening_hours_syntax.Extended_Time) {
				opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_24,
				opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_48,
			},
			opening_hours_syntax.extended_time_cmp,
		) or_continue
		start := opening_hours_syntax.extended_time_add_hours(r.start, -24) or_continue
		end := opening_hours_syntax.extended_time_add_hours(r.end, -24) or_continue
		append(&ranges, support.Range(opening_hours_syntax.Extended_Time){start, end})
	}
	return ranges_union(ranges, opening_hours_syntax.extended_time_cmp)
}

// Whether the selector is the full day on every date.
// impl(TimeFilter)
@(private)
time_selector_is_immutable_full_day :: proc(self: ^opening_hours_syntax.Time_Selector) -> bool {
	for &span in self.spans {
		if !time_span_is_immutable_full_day(&span) {
			return false
		}
	}
	return true
}

// The selector's ranges on `date`. The iterator borrows `self` and `ctx`.
// impl(TimeFilter)
@(private)
time_selector_as_naive :: proc(
	self: ^opening_hours_syntax.Time_Selector,
	ctx: ^Context,
	date: datetime.Date,
) -> Naive_Time_Selector_Iterator {
	return {date = date, ctx = ctx, inner = self.spans[:]}
}

// impl(TimeFilter)
@(private)
time_span_is_immutable_full_day :: proc(self: ^opening_hours_syntax.Time_Span) -> bool {
	return(
		self^ ==
		opening_hours_syntax.time_span_fixed_range(
			opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_00,
			opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_24,
		) \
	)
}

// impl(TimeFilter)
@(private)
time_span_as_naive :: proc(
	self: ^opening_hours_syntax.Time_Span,
	ctx: ^Context,
	date: datetime.Date,
) -> (
	range: support.Range(opening_hours_syntax.Extended_Time),
	ok: bool,
) {
	start, start_ok := time_as_naive(&self.range.start, ctx, date)
	end, end_ok := time_as_naive(&self.range.end, ctx, date)
	// From March 20 to September 21.
	month, day := u32(date.month), u32(date.day)
	is_summer := (month > 3 || (month == 3 && day >= 20)) && (month < 9 || (month == 9 && day < 22))

	switch {
	case start_ok && end_ok:
	case !start_ok && end_ok:
		event := opening_hours_syntax.time_as_time_event(self.range.start) or_return
		is_morning_event := event == .Sunrise || event == .Dawn

		if is_morning_event != is_summer {
			return {}, false
		}
		start = opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_00
	case start_ok && !end_ok:
		event := opening_hours_syntax.time_as_time_event(self.range.end) or_return
		is_morning_event := event == .Sunrise || event == .Dawn

		if is_morning_event == is_summer {
			return {}, false
		}
		end = opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_24
	case:
		if (opening_hours_syntax.time_cmp(self.range.start, self.range.end) != .Greater) != is_summer {
			return {}, false
		}
		start, end = opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_00, opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_24
	}

	// An end that is not after the start is on the next day.
	if opening_hours_syntax.extended_time_cmp(start, end) != .Less {
		// What lies beyond the end of the next day is cut off.
		end =
			opening_hours_syntax.extended_time_add_hours(
				end,
				24,
			) or_else opening_hours_syntax.EXTENDED_TIME_MIDNIGHT_48
	}

	assert(opening_hours_syntax.extended_time_cmp(start, end) != .Greater)
	return {start, end}, true
}

// impl(TimeFilter)
@(private)
time_as_naive :: proc(
	self: ^opening_hours_syntax.Time,
	ctx: ^Context,
	date: datetime.Date,
) -> (
	opening_hours_syntax.Extended_Time,
	bool,
) {
	switch &t in self {
	case opening_hours_syntax.Extended_Time:
		return t, true
	case opening_hours_syntax.Variable_Time:
		return variable_time_as_naive(&t, ctx, date)
	}
	return {}, false
}

// impl(TimeFilter)
@(private)
variable_time_as_naive :: proc(
	self: ^opening_hours_syntax.Variable_Time,
	ctx: ^Context,
	date: datetime.Date,
) -> (
	opening_hours_syntax.Extended_Time,
	bool,
) {
	return opening_hours_syntax.extended_time_add_minutes(time_event_as_naive(&self.event, ctx, date), self.offset)
}

// impl(TimeFilter)
@(private)
time_event_as_naive :: proc(
	self: ^opening_hours_syntax.Time_Event,
	ctx: ^Context,
	date: datetime.Date,
) -> opening_hours_syntax.Extended_Time {
	return opening_hours_syntax.extended_time_from_naive_time(no_location_event_time(ctx.locale, date, self^))
}

// The ranges of a selector's spans that have one on the date, in order.
//
// Borrows the selector's spans and the context.
@(private)
Naive_Time_Selector_Iterator :: struct {
	date:  datetime.Date,
	ctx:   ^Context, // Borrowed: valid until the iterator is dropped.
	inner: []opening_hours_syntax.Time_Span, // Borrowed: the selector's spans not yet read.
}

@(private)
naive_time_selector_iterator_next :: proc(
	self: ^Naive_Time_Selector_Iterator,
) -> (
	item: support.Range(opening_hours_syntax.Extended_Time),
	ok: bool,
) {
	for len(self.inner) > 0 {
		span := &self.inner[0]
		self.inner = self.inner[1:]
		item = time_span_as_naive(span, self.ctx, self.date) or_continue
		return item, true
	}

	return
}
