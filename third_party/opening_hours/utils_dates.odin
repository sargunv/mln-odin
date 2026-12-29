package mln_third_party_opening_hours

import "core:time/datetime"

import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// The number of days in the month of `date`; 31 in the last month that dates
// reach.
@(private)
count_days_in_month :: proc(date: datetime.Date) -> u8 {
	date_next_month, next_ok := opening_hours_syntax.naive_date_checked_add_months(date, 1)
	if !next_ok {
		// December of the last supported year.
		return 31
	}

	first_this_month, this_ok := opening_hours_syntax.naive_date_with_day(date, 1)
	first_next_month, first_ok := opening_hours_syntax.naive_date_with_day(date_next_month, 1)
	if !this_ok || !first_ok {
		return 31
	}

	days := opening_hours_syntax.time_delta_num_days(
		opening_hours_syntax.naive_date_signed_duration_since(first_next_month, first_this_month),
	)
	if days < 0 || days > i64(max(u8)) {
		return 31
	}
	return u8(days)
}

// The date of Easter in `year`.
//
// See
// https://en.wikipedia.org/wiki/Date_of_Easter#Anonymous_Gregorian_algorithm
@(private)
easter :: proc(year: opening_hours_syntax.Year) -> (sunday: datetime.Date, ok: bool) {
	year := i32(year)
	a := year % 19
	b := year / 100
	c := year % 100
	d := b / 4
	e := b % 4
	f := (b + 8) / 25
	g := (b - f + 1) / 3
	h := (19 * a + b - d - g + 15) % 30
	i := c / 4
	k := c % 4
	l := (32 + 2 * e + 2 * i - h - k) % 7
	m := (a + 11 * h + 22 * l) / 451
	n := (h + l - 7 * m + 114) / 31
	o := (h + l - 7 * m + 114) % 31

	if n < 0 || o + 1 < 0 {
		return
	}
	return opening_hours_syntax.naive_date_from_ymd_opt(year, u32(n), u32(o + 1))
}
