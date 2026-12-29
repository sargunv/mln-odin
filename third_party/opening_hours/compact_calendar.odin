package mln_third_party_opening_hours

// Sets of days, as the holiday selectors look them up. A lookup of a month
// outside 1 ..= 12 or a day outside 1 ..= 31 finds nothing.

import "core:container/queue"
import "core:math/bits"
import "core:time/datetime"

import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// A set of days in a range of years, with a bit for each day.
//
// Owns its years; free with `compact_calendar_destroy`.
Compact_Calendar :: struct {
	first_year: i32,
	calendar:   queue.Queue(Compact_Year), // Owned.
}

// A calendar without any day. Returns memory from `allocator`; free with
// `compact_calendar_destroy`.
compact_calendar_default :: proc(allocator := context.allocator) -> Compact_Calendar {
	self: Compact_Calendar
	queue.init(&self.calendar, 0, allocator)
	return self
}

// Frees the years.
compact_calendar_destroy :: proc(self: ^Compact_Calendar) {
	queue.destroy(&self.calendar)
	self^ = {}
}

// The year of `date`, borrowed from `self`; nil when the calendar does not
// cover it.
compact_calendar_year_for :: proc(self: ^Compact_Calendar, date: datetime.Date) -> ^Compact_Year {
	year0 := int(i32(date.year) - self.first_year)
	if year0 < 0 || year0 >= queue.len(self.calendar) {
		return nil
	}
	return queue.get_ptr(&self.calendar, year0)
}

// Whether the calendar includes `date`.
compact_calendar_contains :: proc(self: ^Compact_Calendar, date: datetime.Date) -> bool {
	year := compact_calendar_year_for(self, date)
	return year != nil && compact_year_contains(year, u32(date.month), u32(date.day))
}

// The first day of the calendar after `date`, if there is one. A day stored for
// a date that does not exist ends the search.
compact_calendar_first_after :: proc(
	self: ^Compact_Calendar,
	date: datetime.Date,
) -> (
	first: datetime.Date,
	ok: bool,
) {
	// Where the years start that follow the date from their first day on.
	following := 0
	if year := compact_calendar_year_for(self, date); year != nil {
		if month, day, found := compact_year_first_after(year, u32(date.month), u32(date.day)); found {
			return opening_hours_syntax.naive_date_from_ymd_opt(i32(date.year), month, day)
		}
		following = int(i32(date.year) - self.first_year) + 1
	} else if i32(date.year) >= self.first_year {
		return
	}
	for i in following ..< queue.len(self.calendar) {
		month, day := compact_year_first(queue.get_ptr(&self.calendar, i)) or_continue
		return opening_hours_syntax.naive_date_from_ymd_opt(self.first_year + i32(i), month, day)
	}
	return
}

// A set of days of a year, month by month. The zero value has no day.
Compact_Year :: distinct [12]Compact_Month

// Whether the year includes the day.
compact_year_contains :: proc(self: ^Compact_Year, month: u32, day: u32) -> bool {
	if month < 1 || month > 12 || day < 1 || day > 31 {
		return false
	}
	return compact_month_contains(self[month - 1], day)
}

// The month and day of the first day in the year, if there is one.
compact_year_first :: proc(self: ^Compact_Year) -> (month: u32, day: u32, ok: bool) {
	for m, i in self^ {
		first := compact_month_first(m) or_continue
		return u32(i + 1), first, true
	}
	return 0, 0, false
}

// The month and day of the first day in the year after the given one, if there
// is one.
compact_year_first_after :: proc(
	self: ^Compact_Year,
	month: u32,
	day: u32,
) -> (
	res_month: u32,
	res_day: u32,
	ok: bool,
) {
	if month < 1 || month > 12 || day < 1 || day > 31 {
		return 0, 0, false
	}
	month0 := int(month - 1)

	if res, res_ok := compact_month_first_after(self[month0], day); res_ok {
		return month, res, true
	}
	for m, i in self[month0 + 1:] {
		first := compact_month_first(m) or_continue
		return u32(i + month0 + 2), first, true
	}
	return 0, 0, false
}

// A set of days of a month: bit 0 is the first. The zero value has no day.
Compact_Month :: distinct u32

// Whether the month includes the day.
compact_month_contains :: proc(self: Compact_Month, day: u32) -> bool {
	if day < 1 || day > 31 {
		return false
	}
	return self & (1 << (day - 1)) != 0
}

// The first day in the month, if there is one.
compact_month_first :: proc(self: Compact_Month) -> (day: u32, ok: bool) {
	if self == 0 {
		return
	}
	return u32(bits.count_trailing_zeros(u32(self))) + 1, true
}

// The first day in the month after `day`, if there is one.
compact_month_first_after :: proc(self: Compact_Month, day: u32) -> (next_day: u32, ok: bool) {
	if day < 1 || day > 31 {
		return
	}
	shifted := u32(self) >> day

	if shifted == 0 {
		return
	}
	return day + u32(bits.count_trailing_zeros(shifted)) + 1, true
}
