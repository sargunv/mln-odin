package mln_third_party_opening_hours

// The date selectors' filters. The groups `date_filter_filter`,
// `date_filter_overrides_kind_to_unknown` and `date_filter_next_change_hint`
// have a proc for each kind of selector and one for a list of them
// (tools/derive_gen writes them from the `impl` markers).
//
// A monthday selector becomes the few intervals around the queried date, in
// order; the first that has not ended by then answers the query.

import "base:intrinsics"
import "core:container/small_array"
import "core:time/datetime"

import "mln:support"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// The date, or the last day of its month when the month is shorter: February 28
// for 2021/02/30.
@(private = "file")
valid_ymd_before :: proc(year: opening_hours_syntax.Year, month: u32, day: u32) -> datetime.Date {
	assert(1 <= day && day <= 31)

	if date, ok := opening_hours_syntax.naive_date_from_ymd_opt(i32(year), month, day); ok {
		return date
	}

	for candidate := i64(day) - 1; candidate >= 28; candidate -= 1 {
		if date, ok := opening_hours_syntax.naive_date_from_ymd_opt(i32(year), month, u32(candidate)); ok {
			return date
		}
	}

	return DATE_END.date
}

// The date, or the first day of the next month when the month is shorter: March
// 1 for 2021/02/30.
@(private = "file")
valid_ymd_after :: proc(year: opening_hours_syntax.Year, month: u32, day: u32) -> datetime.Date {
	assert(1 <= day && day <= 31)

	if date, ok := opening_hours_syntax.naive_date_from_ymd_opt(i32(year), month, day); ok {
		return date
	}

	for candidate := i64(day) - 1; candidate >= 28; candidate -= 1 {
		date := opening_hours_syntax.naive_date_from_ymd_opt(i32(year), month, u32(candidate)) or_continue
		next := opening_hours_syntax.naive_date_succ_opt(date) or_continue
		return next
	}

	return DATE_END.date
}

// The bounds of the years around a date, each later than the one before.
@(private = "file")
Bounds :: small_array.Small_Array(3, datetime.Date)

// Appends `date` unless it is not after the last bound.
@(private = "file")
bounds_push :: proc(self: ^Bounds, date: datetime.Date) {
	n := small_array.len(self^)
	if n == 0 || date_less(small_array.get(self^, n - 1), date) {
		small_array.push(self, date)
	}
}

// The intervals around a date, in order: at most one a year for the leap days
// of the four years on either side of it.
@(private = "file")
Intervals :: small_array.Small_Array(9, support.Range_Inclusive(datetime.Date))

// The intervals between start and end bounds, open towards `DATE_START` when
// there is no start bound and towards `DATE_END` when an end bound is missing.
@(private = "file")
intervals_from_bounds :: proc(bounds_start, bounds_end: ^Bounds) -> (intervals: Intervals) {
	starts, ends := small_array.slice(bounds_start), small_array.slice(bounds_end)
	if len(starts) == 0 && len(ends) > 0 {
		small_array.push(&intervals, {DATE_START.date, ends[0]})
	}
	for start in starts {
		for len(ends) > 0 && date_less(ends[0], start) {
			ends = ends[1:]
		}
		if len(ends) == 0 {
			small_array.push(&intervals, {start, DATE_END.date})
			continue
		}
		small_array.push(&intervals, {start, ends[0]})
		if ends[0] == start {
			ends = ends[1:]
		}
	}
	return
}

@(private = "file")
is_open_from_intervals :: proc(date: datetime.Date, intervals: []support.Range_Inclusive(datetime.Date)) -> bool {
	for interval in intervals {
		if !date_less(interval.end, date) {
			return !date_less(date, interval.start)
		}
	}
	return false
}

@(private = "file")
next_change_from_intervals :: proc(
	date: datetime.Date,
	intervals: []support.Range_Inclusive(datetime.Date),
) -> datetime.Date {
	for interval in intervals {
		if date_less(interval.end, date) {
			continue
		}
		if date_less(date, interval.start) {
			return interval.start
		}
		return opening_hours_syntax.naive_date_succ_opt(interval.end) or_else DATE_END.date
	}
	return DATE_END.date
}

// An empty list matches every date, else any selector of the list must.
// impl(DateFilter)
@(private)
slice_filter :: proc(self: []$T, date: datetime.Date, ctx: ^Context) -> bool {
	if len(self) == 0 {
		return true
	}
	for &x in self {
		if date_filter_filter(&x, date, ctx) {
			return true
		}
	}
	return false
}

// impl(DateFilter)
@(private)
slice_overrides_kind_to_unknown :: proc(self: []$T, date: datetime.Date, ctx: ^Context) -> bool {
	for &x in self {
		if date_filter_overrides_kind_to_unknown(&x, date, ctx) {
			return true
		}
	}
	return false
}

// The earliest hint of the list's selectors, nil if one of them has none,
// `DATE_END` for an empty list.
// impl(DateFilter)
@(private)
slice_next_change_hint :: proc(self: []$T, date: datetime.Date, ctx: ^Context) -> Maybe(datetime.Date) {
	if len(self) == 0 {
		return DATE_END.date
	}
	result: Maybe(datetime.Date)
	for &selector, i in self {
		hint := date_filter_next_change_hint(&selector, date, ctx)
		result = hint if i == 0 else maybe_date_min(result, hint)
	}
	return result
}

// Whether the rule applies to `date`.
// impl(DateFilter)
@(private)
day_selector_filter :: proc(self: ^opening_hours_syntax.Day_Selector, date: datetime.Date, ctx: ^Context) -> bool {
	return(
		slice_filter(self.year[:], date, ctx) &&
		slice_filter(self.monthday[:], date, ctx) &&
		slice_filter(self.week[:], date, ctx) &&
		slice_filter(self.weekday[:], date, ctx) \
	)
}

// Whether the rule's state is `.Unknown` on `date` whatever the rule says,
// because it is unknown whether the rule applies then.
// impl(DateFilter)
@(private)
day_selector_overrides_kind_to_unknown :: proc(
	self: ^opening_hours_syntax.Day_Selector,
	date: datetime.Date,
	ctx: ^Context,
) -> bool {
	return(
		slice_overrides_kind_to_unknown(self.year[:], date, ctx) ||
		slice_overrides_kind_to_unknown(self.monthday[:], date, ctx) ||
		slice_overrides_kind_to_unknown(self.week[:], date, ctx) ||
		slice_overrides_kind_to_unknown(self.weekday[:], date, ctx) \
	)
}

// A date that the next change of `day_selector_filter` or
// `day_selector_overrides_kind_to_unknown` does not come before; nil when none
// is known.
// impl(DateFilter)
@(private)
day_selector_next_change_hint :: proc(
	self: ^opening_hours_syntax.Day_Selector,
	date: datetime.Date,
	ctx: ^Context,
) -> Maybe(datetime.Date) {
	// Without a date filter, all dates match.
	if opening_hours_syntax.day_selector_is_empty(self) {
		return DATE_END.date
	}

	hint := slice_next_change_hint(self.year[:], date, ctx)
	hint = maybe_date_min(hint, slice_next_change_hint(self.monthday[:], date, ctx))
	hint = maybe_date_min(hint, slice_next_change_hint(self.week[:], date, ctx))
	hint = maybe_date_min(hint, slice_next_change_hint(self.weekday[:], date, ctx))
	return hint
}

// A step of 0, which the parser refuses, matches no year.
// impl(DateFilter)
@(private)
year_range_filter :: proc(self: ^opening_hours_syntax.Year_Range, date: datetime.Date, ctx: ^Context) -> bool {
	range, step := opening_hours_syntax.year_range_into_parts(self^)
	year := opening_hours_syntax.Year(i32(date.year))
	return range.start <= year && year <= range.end && step != 0 && (i32(year) - i32(range.start)) % i32(step) == 0
}

// impl(DateFilter)
@(private)
year_range_overrides_kind_to_unknown :: proc(
	self: ^opening_hours_syntax.Year_Range,
	date: datetime.Date,
	ctx: ^Context,
) -> bool {
	return false
}

// A step of 0, which the parser refuses, gives nil inside the range.
// impl(DateFilter)
@(private)
year_range_next_change_hint :: proc(
	self: ^opening_hours_syntax.Year_Range,
	date: datetime.Date,
	ctx: ^Context,
) -> Maybe(datetime.Date) {
	range, step := opening_hours_syntax.year_range_into_parts(self^)
	curr_year := opening_hours_syntax.Year(i32(date.year))

	next_year: opening_hours_syntax.Year
	if range.end < curr_year {
		// After the range: the state never changes again.
		return DATE_END.date
	}
	if curr_year < range.start {
		// Before the range.
		next_year = range.start
	} else if step == 1 {
		// In a range without a step: all its years match.
		next_year = opening_hours_syntax.Year(i32(range.end) + 1)
	} else if step == 0 {
		return nil
	} else if (i32(curr_year) - i32(range.start)) % i32(step) == 0 {
		// On a step of the range.
		next_year = opening_hours_syntax.Year(i32(curr_year) + 1)
	} else {
		// Between two steps of the range.
		round_up :: proc(x: i32, d: i32) -> i32 {
			// The first multiple of `d` that is not less than `x`.
			assert(d > 0)
			return d * ((x + d - 1) / d)
		}

		next_year = opening_hours_syntax.Year(
			i32(range.start) + round_up(i32(curr_year) - i32(range.start), i32(step)),
		)
	}

	return opening_hours_syntax.naive_date_from_ymd_opt(i32(next_year), 1, 1) or_else DATE_END.date
}

// The `nth` (1-based) given weekday of a month, counted from its end when
// negative, if it exists.
@(private = "file")
date_for_nth_wday :: proc(
	year: opening_hours_syntax.Year,
	month: opening_hours_syntax.Month,
	wday: opening_hours_syntax.Weekday,
	nth: i8,
) -> (
	datetime.Date,
	bool,
) {
	if nth >= 0 {
		return opening_hours_syntax.naive_date_from_weekday_of_month_opt(i32(year), u32(month), wday, u8(nth))
	}

	// Every month has each weekday at least 4 times.
	num_occurences: u8 = 4
	if _, ok := opening_hours_syntax.naive_date_from_weekday_of_month_opt(i32(year), u32(month), wday, 5); ok {
		num_occurences = 5
	}

	nth_abs := u8(-i16(nth))

	return opening_hours_syntax.naive_date_from_weekday_of_month_opt(
		i32(year),
		u32(month),
		wday,
		// This is 0, for which there is no date, when the month has fewer such
		// weekdays.
		intrinsics.saturating_sub(num_occurences + 1, nth_abs),
	)
}

// `date` in `for_year`, if it is of no other year; an Easter that names its
// year is of that one. `date_builder` settles a day that the month lacks.
@(private = "file")
date_on_year :: proc(
	date: opening_hours_syntax.Date,
	for_year: opening_hours_syntax.Year,
	date_builder: proc(year: opening_hours_syntax.Year, month: u32, day: u32) -> datetime.Date,
) -> (
	day: datetime.Date,
	ok: bool,
) {
	switch d in date {
	case opening_hours_syntax.Date_Easter:
		return easter(d.year.? or_else for_year)
	case opening_hours_syntax.Date_Fixed:
		if year, dated := d.year.?; dated && year != for_year {
			return
		}

		return date_builder(for_year, u32(d.month), u32(d.day)), true
	case opening_hours_syntax.Date_Weekday:
		if year, dated := d.year.?; dated && year != for_year {
			return
		}

		found := date_for_nth_wday(for_year, d.month, d.wday, d.nth) or_return
		// The date exists, so `date_builder` would not change it.
		assert(date_builder(opening_hours_syntax.Year(i32(found.year)), u32(found.month), u32(found.day)) == found)
		return found, true
	}
	return
}

// The intervals of `monthday_range` around `date`.
@(private = "file")
monthday_range_to_intervals :: proc(
	date: datetime.Date,
	monthday_range: ^opening_hours_syntax.Monthday_Range,
) -> (
	intervals: Intervals,
) {
	switch &r in monthday_range {
	case opening_hours_syntax.Monthday_Range_Month:
		if year, has_year := r.year.?; has_year {
			for end_year in ([2]i32{i32(year), i32(year) + 1}) {
				start := opening_hours_syntax.naive_date_from_ymd_opt(i32(year), u32(r.range.start), 1) or_continue
				end := opening_hours_syntax.naive_date_from_ymd_opt(end_year, u32(r.range.end), 1) or_continue

				if !date_less(end, start) {
					small_array.push(&intervals, {start, end})
					break
				}
			}
			return
		}

		range_start, range_end := r.range.start, r.range.end
		year := i32(date.year)
		bounds_start, bounds_end: Bounds
		for y in year - 1 ..= year + 1 {
			if first, ok := opening_hours_syntax.naive_date_from_ymd_opt(y, u32(range_start), 1); ok {
				bounds_push(&bounds_start, first)
			}
		}
		for y in year - 1 ..= year + 1 {
			month := u32(opening_hours_syntax.month_next(range_end))
			first := opening_hours_syntax.naive_date_from_ymd_opt(y, month, 1) or_continue
			if last, ok := opening_hours_syntax.naive_date_pred_opt(first); ok {
				bounds_push(&bounds_end, last)
			}
		}
		return intervals_from_bounds(&bounds_start, &bounds_end)
	case opening_hours_syntax.Monthday_Range_Date:
		start, start_offset := r.start.date, r.start.offset
		end, end_offset := r.end.date, r.end.offset

		// The year that either end names.
		named_year, has_year := opening_hours_syntax.date_year(start)
		if !has_year {
			named_year, has_year = opening_hours_syntax.date_year(end)
		}
		if has_year {
			candidates := [3][2]opening_hours_syntax.Year {
				{named_year, named_year},
				{opening_hours_syntax.Year(i32(named_year) - 1), named_year},
				{named_year, opening_hours_syntax.Year(i32(named_year) + 1)},
			}
			for candidate in candidates {
				year_start := opening_hours_syntax.date_year(start) or_else candidate[0]
				year_end := opening_hours_syntax.date_year(end) or_else candidate[1]

				start_date := date_on_year(start, year_start, valid_ymd_after) or_continue
				start_date = opening_hours_syntax.date_offset_apply(start_offset, start_date)

				end_date := date_on_year(end, year_end, valid_ymd_before) or_continue
				end_date = opening_hours_syntax.date_offset_apply(end_offset, end_date)

				if !date_less(end_date, start_date) {
					small_array.push(&intervals, {start_date, end_date})
					break
				}
			}
			return
		}

		year := i32(date.year)

		feb_29 := opening_hours_syntax.date_md(29, .February)
		if start == feb_29 && end == feb_29 {
			for y in year - 4 ..= year + 4 {
				if d, ok := opening_hours_syntax.naive_date_from_ymd_opt(y, 2, 29); ok {
					small_array.push(
						&intervals,
						{
							opening_hours_syntax.date_offset_apply(start_offset, d),
							opening_hours_syntax.date_offset_apply(end_offset, d),
						},
					)
				}
			}
			return
		}

		bounds_start, bounds_end: Bounds
		for y in year - 1 ..= year + 1 {
			if d, ok := date_on_year(start, opening_hours_syntax.Year(y), valid_ymd_after); ok {
				bounds_push(&bounds_start, opening_hours_syntax.date_offset_apply(start_offset, d))
			}
		}
		for y in year - 1 ..= year + 1 {
			if d, ok := date_on_year(end, opening_hours_syntax.Year(y), valid_ymd_before); ok {
				bounds_push(&bounds_end, opening_hours_syntax.date_offset_apply(end_offset, d))
			}
		}
		return intervals_from_bounds(&bounds_start, &bounds_end)
	}
	return
}

// impl(DateFilter)
@(private)
monthday_range_filter :: proc(self: ^opening_hours_syntax.Monthday_Range, date: datetime.Date, ctx: ^Context) -> bool {
	intervals := monthday_range_to_intervals(date, self)
	return is_open_from_intervals(date, small_array.slice(&intervals))
}

// impl(DateFilter)
@(private)
monthday_range_overrides_kind_to_unknown :: proc(
	self: ^opening_hours_syntax.Monthday_Range,
	date: datetime.Date,
	ctx: ^Context,
) -> bool {
	return false
}

// impl(DateFilter)
@(private)
monthday_range_next_change_hint :: proc(
	self: ^opening_hours_syntax.Monthday_Range,
	date: datetime.Date,
	ctx: ^Context,
) -> Maybe(datetime.Date) {
	intervals := monthday_range_to_intervals(date, self)
	return next_change_from_intervals(date, small_array.slice(&intervals))
}

// impl(DateFilter)
@(private)
week_day_range_filter :: proc(self: ^opening_hours_syntax.Week_Day_Range, date: datetime.Date, ctx: ^Context) -> bool {
	switch &r in self {
	case opening_hours_syntax.Week_Day_Range_Fixed:
		if u8(r.range.start) > u8(r.range.end) {
			// A range over the end of the week is two ranges.
			head := opening_hours_syntax.Week_Day_Range(
				opening_hours_syntax.Week_Day_Range_Fixed {
					range = {r.range.start, .Sun},
					offset = r.offset,
					nth_from_start = r.nth_from_start,
					nth_from_end = r.nth_from_end,
				},
			)
			if week_day_range_filter(&head, date, ctx) {
				return true
			}
			tail := opening_hours_syntax.Week_Day_Range(
				opening_hours_syntax.Week_Day_Range_Fixed {
					range = {.Mon, r.range.end},
					offset = r.offset,
					nth_from_start = r.nth_from_start,
					nth_from_end = r.nth_from_end,
				},
			)
			return week_day_range_filter(&tail, date, ctx)
		}

		shifted := opening_hours_syntax.naive_date_sub(date, opening_hours_syntax.time_delta_days(i64(r.offset)))
		pos_from_start := (u8(u32(shifted.day)) - 1) / 7
		pos_from_end := (count_days_in_month(shifted) - u8(u32(shifted.day))) / 7
		weekday := u8(opening_hours_syntax.naive_date_weekday(shifted))

		return(
			u8(r.range.start) <= weekday &&
			weekday <= u8(r.range.end) &&
			(r.nth_from_start[pos_from_start] || r.nth_from_end[pos_from_end]) \
		)
	case opening_hours_syntax.Week_Day_Range_Holiday:
		shifted := opening_hours_syntax.naive_date_sub(date, opening_hours_syntax.time_delta_days(i64(r.offset)))

		return(
			compact_calendar_contains(context_holidays_get_for_kind(&ctx.holidays, r.kind), shifted) ||
			compact_calendar_contains(context_holidays_get_for_kind(&ctx.holidays_unknown, r.kind), shifted) \
		)
	}
	return false
}

// impl(DateFilter)
@(private)
week_day_range_overrides_kind_to_unknown :: proc(
	self: ^opening_hours_syntax.Week_Day_Range,
	date: datetime.Date,
	ctx: ^Context,
) -> bool {
	r := self.(opening_hours_syntax.Week_Day_Range_Holiday) or_return
	shifted := opening_hours_syntax.naive_date_sub(date, opening_hours_syntax.time_delta_days(i64(r.offset)))
	return compact_calendar_contains(context_holidays_get_for_kind(&ctx.holidays_unknown, r.kind), shifted)
}

// impl(DateFilter)
@(private)
week_day_range_next_change_hint :: proc(
	self: ^opening_hours_syntax.Week_Day_Range,
	date: datetime.Date,
	ctx: ^Context,
) -> Maybe(datetime.Date) {
	switch &r in self {
	case opening_hours_syntax.Week_Day_Range_Holiday:
		date_with_offset := opening_hours_syntax.naive_date_sub(
			date,
			opening_hours_syntax.time_delta_days(i64(r.offset)),
		)
		calendar := context_holidays_get_for_kind(&ctx.holidays, r.kind)
		calendar_unknown := context_holidays_get_for_kind(&ctx.holidays_unknown, r.kind)

		next_change_for :: proc(
			cal: ^Compact_Calendar,
			date: datetime.Date,
			date_with_offset: datetime.Date,
			offset: i16,
		) -> datetime.Date {
			if compact_calendar_contains(cal, date_with_offset) {
				return opening_hours_syntax.naive_date_succ_opt(date) or_else DATE_END.date
			}
			if following, ok := compact_calendar_first_after(cal, date_with_offset); ok {
				return opening_hours_syntax.naive_date_add(
					following,
					opening_hours_syntax.time_delta_days(i64(offset)),
				)
			}
			return DATE_END.date
		}

		a := next_change_for(calendar, date, date_with_offset, r.offset)
		b := next_change_for(calendar_unknown, date, date_with_offset, r.offset)
		return b if date_less(b, a) else a
	case opening_hours_syntax.Week_Day_Range_Fixed:
		return nil
	}
	return nil
}

// A step of 0, which the parser refuses, matches no week.
// impl(DateFilter)
@(private)
week_range_filter :: proc(self: ^opening_hours_syntax.Week_Range, date: datetime.Date, ctx: ^Context) -> bool {
	week := opening_hours_syntax.Week_Num(u8(opening_hours_syntax.naive_date_iso_week(date).week))
	range, step := opening_hours_syntax.week_range_into_parts(self^)

	return range.start <= week &&
		week <= range.end &&
		// TODO: what happens when week < range.start ?
		step != 0 && intrinsics.saturating_sub(u8(week), u8(range.start)) % step == 0
}

// impl(DateFilter)
@(private)
week_range_overrides_kind_to_unknown :: proc(
	self: ^opening_hours_syntax.Week_Range,
	date: datetime.Date,
	ctx: ^Context,
) -> bool {
	return false
}

// impl(DateFilter)
@(private)
week_range_next_change_hint :: proc(
	self: ^opening_hours_syntax.Week_Range,
	date: datetime.Date,
	ctx: ^Context,
) -> Maybe(datetime.Date) {
	week := u8(opening_hours_syntax.naive_date_iso_week(date).week)
	range, step := opening_hours_syntax.week_range_into_parts(self^)

	if range.start > range.end {
		// TODO: wrapping implemented well?
		return nil
	}

	weeknum: u32
	if range.start <= opening_hours_syntax.Week_Num(week) && opening_hours_syntax.Week_Num(week) <= range.end {
		diff := week - u8(range.start)
		if step == 1 {
			weeknum = u32(u8(range.end) % 54 + 1)
		} else if (step == 0 && diff == 0) || (step != 0 && diff % step == 0) {
			weeknum = u32((u8(opening_hours_syntax.naive_date_iso_week(date).week) % 54) + 1)
		} else {
			return nil
		}
	} else {
		weeknum = u32(range.start)
	}

	res, ok := opening_hours_syntax.naive_date_from_isoywd_opt(
		opening_hours_syntax.naive_date_iso_week(date).year,
		weeknum,
		.Mon,
	)
	if !ok {
		return nil
	}

	for !date_less(date, res) {
		res, ok = opening_hours_syntax.naive_date_from_isoywd_opt(
			opening_hours_syntax.naive_date_iso_week(res).year + 1,
			weeknum,
			.Mon,
		)
		if !ok {
			return nil
		}
	}

	return res
}

// The earlier date; nil if either is nil.
@(private)
maybe_date_min :: proc(a, b: Maybe(datetime.Date)) -> Maybe(datetime.Date) {
	x, x_ok := a.?
	y, y_ok := b.?
	if !x_ok || !y_ok {
		return nil
	}
	return y if date_less(y, x) else x
}

@(private)
date_less :: proc(a, b: datetime.Date) -> bool {
	return opening_hours_syntax.naive_date_cmp(a, b) == .Less
}
