package mln_third_party_opening_hours_syntax

// The day selectors of a rule.

import "core:time/datetime"
import "mln:support"

// A number that is no month. `.None` is success.
Invalid_Month :: enum u8 {
	None,
	Invalid,
}

// The day part of a rule: every non-empty list must match a date.
//
// Owns its lists; free with `day_selector_destroy`.
Day_Selector :: struct {
	year:     [dynamic]Year_Range, // Owned.
	monthday: [dynamic]Monthday_Range, // Owned.
	week:     [dynamic]Week_Range, // Owned.
	weekday:  [dynamic]Week_Day_Range, // Owned.
}

// Whether the selector matches every date.
day_selector_is_empty :: proc(self: ^Day_Selector) -> bool {
	return len(self.year) == 0 && len(self.monthday) == 0 && len(self.week) == 0 && len(self.weekday) == 0
}

// A selector that matches every date. Returns memory from `allocator`; free
// with `day_selector_destroy`.
day_selector_default :: proc(allocator := context.allocator) -> Day_Selector {
	return {
		year = make([dynamic]Year_Range, allocator),
		monthday = make([dynamic]Monthday_Range, allocator),
		week = make([dynamic]Week_Range, allocator),
		weekday = make([dynamic]Week_Day_Range, allocator),
	}
}

// Frees the lists.
day_selector_destroy :: proc(self: ^Day_Selector) {
	delete(self.year)
	delete(self.monthday)
	delete(self.week)
	delete(self.weekday)
	self^ = {}
}

Year :: distinct i32

// Every `step`-th year of a range, its bounds in order.
Year_Range :: struct {
	range: support.Range_Inclusive(Year),
	step:  u16,
}

// `ok` is false when the bounds are not in order. A step longer than the range
// becomes 1.
year_range_make :: proc(range: support.Range_Inclusive(Year), step: u16) -> (Year_Range, bool) {
	step := step
	if range.start > range.end {
		return {}, false
	}

	if u32(i64(range.end) - i64(range.start)) < u32(step) {
		step = 1
	}

	return {range, step}, true
}

year_range_into_parts :: proc(self: Year_Range) -> (range: support.Range_Inclusive(Year), step: u16) {
	return self.range, self.step
}

// A range of months (in a year, or every year) or of dates.
Monthday_Range :: union #no_nil {
	Monthday_Range_Month,
	Monthday_Range_Date,
}

Monthday_Range_Month :: struct {
	range: support.Range_Inclusive(Month),
	year:  Maybe(Year),
}

Monthday_Range_Date :: struct {
	start: Monthday_Range_Date_Start,
	end:   Monthday_Range_Date_End,
}

// A date and its shift.
Monthday_Range_Date_Start :: struct {
	date:   Date,
	offset: Date_Offset,
}

Monthday_Range_Date_End :: Monthday_Range_Date_Start

// A day of a month: fixed, the n-th weekday of a month, or Easter.
Date :: union #no_nil {
	Date_Fixed,
	Date_Weekday,
	Date_Easter,
}

Date_Fixed :: struct {
	year:  Maybe(Year),
	month: Month,
	day:   u8,
}

Date_Weekday :: struct {
	year:  Maybe(Year),
	month: Month,
	wday:  Weekday,
	nth:   i8,
}

Date_Easter :: struct {
	year: Maybe(Year),
}

date_ymd :: proc(day: u8, month: Month, year: Year) -> Date {
	return Date_Fixed{day = day, month = month, year = year}
}

date_md :: proc(day: u8, month: Month) -> Date {
	return Date_Fixed{day = day, month = month}
}

// The year that the date names, if any.
date_year :: proc(self: Date) -> (year: Year, ok: bool) {
	switch d in self {
	case Date_Fixed:
		return d.year.?
	case Date_Weekday:
		return d.year.?
	case Date_Easter:
		return d.year.?
	}
	return
}

// A shift of a date: to a weekday before or after it, then by days.
Date_Offset :: struct {
	wday_offset: Week_Day_Offset,
	day_offset:  i16,
}

// The date shifted by `day_offset` days, then to the weekday that `wday_offset`
// names. It stops at the ends of the supported range.
date_offset_apply :: proc(self: Date_Offset, date: datetime.Date) -> datetime.Date {
	shifted := naive_date_add(date, time_delta_days(i64(self.day_offset)))

	switch target in self.wday_offset {
	case Week_Day_Offset_None:
	case Week_Day_Offset_Prev:
		diff :=
			(7 + weekday_days_since(naive_date_weekday(shifted), .Mon) - weekday_days_since(Weekday(target), .Mon)) % 7

		shifted = naive_date_sub(shifted, time_delta_days(i64(diff)))
		assert(naive_date_weekday(shifted) == Weekday(target) || shifted == NAIVE_DATE_MIN)
	case Week_Day_Offset_Next:
		diff :=
			(7 + weekday_days_since(Weekday(target), .Mon) - weekday_days_since(naive_date_weekday(shifted), .Mon)) % 7

		shifted = naive_date_add(shifted, time_delta_days(i64(diff)))
		assert(naive_date_weekday(shifted) == Weekday(target) || shifted == NAIVE_DATE_MAX)
	}

	return shifted
}

// The weekday that a `Date_Offset` moves to, if any.
Week_Day_Offset :: union #no_nil {
	Week_Day_Offset_None,
	Week_Day_Offset_Next,
	Week_Day_Offset_Prev,
}

Week_Day_Offset_None :: struct {}
Week_Day_Offset_Next :: distinct Weekday
Week_Day_Offset_Prev :: distinct Weekday

// A range of weekdays (optionally the n-th of their month, shifted by
// days), or holidays.
Week_Day_Range :: union #no_nil {
	Week_Day_Range_Fixed,
	Week_Day_Range_Holiday,
}

Week_Day_Range_Fixed :: struct {
	range:          support.Range_Inclusive(Weekday),
	offset:         i16,
	nth_from_start: [5]bool,
	nth_from_end:   [5]bool,
}

Week_Day_Range_Holiday :: struct {
	kind:   Holiday_Kind,
	offset: i16,
}

// derive(Debug)
Holiday_Kind :: enum {
	Public,
	School,
}

// An ISO week number.
Week_Num :: distinct u8

// A range of ISO weeks with a step, its bounds in order.
// TODO: ensure there can't be wrapping with step
Week_Range :: struct {
	range: support.Range_Inclusive(Week_Num),
	step:  u8,
}

// `ok` is false when the bounds are not in order. A step longer than the range
// becomes 1.
week_range_make :: proc(range: support.Range_Inclusive(Week_Num), step: u8) -> (Week_Range, bool) {
	step := step
	if range.start > range.end {
		return {}, false
	}

	if u8(range.end) - u8(range.start) < step {
		step = 1
	}

	return {range, step}, true
}

week_range_into_parts :: proc(self: Week_Range) -> (range: support.Range_Inclusive(Week_Num), step: u8) {
	return self.range, self.step
}

// derive(Debug)
Month :: enum u8 {
	January   = 1,
	February  = 2,
	March     = 3,
	April     = 4,
	May       = 5,
	June      = 6,
	July      = 7,
	August    = 8,
	September = 9,
	October   = 10,
	November  = 11,
	December  = 12,
}

// The following month, December wrapping to January.
month_next :: proc(self: Month) -> Month {
	num := u8(self)
	return Month((num % 12) + 1)
}

// The preceding month, January wrapping to December.
month_prev :: proc(self: Month) -> Month {
	num := u8(self)
	return Month(((num + 10) % 12) + 1)
}

// The name of the month: `"January"`, `"February"`, ...
month_as_str :: proc(self: Month) -> string {
	@(static, rodata)
	names := [Month]string {
		.January   = "January",
		.February  = "February",
		.March     = "March",
		.April     = "April",
		.May       = "May",
		.June      = "June",
		.July      = "July",
		.August    = "August",
		.September = "September",
		.October   = "October",
		.November  = "November",
		.December  = "December",
	}
	return names[self]
}

// The month numbered `value`, 1 to 12.
month_try_from_integer :: proc(value: $T) -> (month: Month, err: Invalid_Month) {
	if value < 1 || value > 12 {
		return {}, .Invalid
	}
	return Month(value), .None
}
