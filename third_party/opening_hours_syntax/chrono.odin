package mln_third_party_opening_hours_syntax

// Dates and times over core:time/datetime.
//
// - A date is a `datetime.Date`, a time a `datetime.Time` and an instant a
//   `datetime.DateTime`, whose `tz` is always nil. A valid one has a year in
//   -262143 ..= 262142, the supported range, and a month and day that exist.
// - `Weekday` counts from Monday, unlike `datetime.Weekday`.
// - `Time_Delta` is a whole number of seconds.
//
// A proc without an `ok` result stops at the end of the supported range where
// the exact result lies beyond it.

import "core:slice"
import "core:time/datetime"

// The day of the week, Monday first.
// derive(Debug)
Weekday :: enum u8 {
	Mon = 0,
	Tue = 1,
	Wed = 2,
	Thu = 3,
	Fri = 4,
	Sat = 5,
	Sun = 6,
}

// The next day.
weekday_succ :: proc(w: Weekday) -> Weekday {
	return Weekday((int(w) + 1) % len(Weekday))
}

// The previous day.
weekday_pred :: proc(w: Weekday) -> Weekday {
	return Weekday((int(w) + 6) % len(Weekday))
}

// Monday is 1, Sunday 7.
weekday_number_from_monday :: proc(w: Weekday) -> u32 {
	return weekday_days_since(w, .Mon) + 1
}

// Monday is 0, Sunday 6.
weekday_num_days_from_monday :: proc(w: Weekday) -> u32 {
	return weekday_days_since(w, .Mon)
}

// The days from `other` forward to `w`, 0 ..= 6.
weekday_days_since :: proc(w: Weekday, other: Weekday) -> u32 {
	lhs := u32(w)
	rhs := u32(other)
	if lhs < rhs {
		return 7 + lhs - rhs
	}
	return lhs - rhs
}

// A number of months to add or subtract.
Months :: distinct u32

// The last year of the supported range.
NAIVE_DATE_MAX_YEAR :: 262142
// The first year of the supported range.
NAIVE_DATE_MIN_YEAR :: -262143

NAIVE_DATE_MIN :: datetime.Date{NAIVE_DATE_MIN_YEAR, 1, 1}
NAIVE_DATE_MAX :: datetime.Date{NAIVE_DATE_MAX_YEAR, 12, 31}

// The day number of 1970-01-01, 0001-01-01 being 1.
@(private = "file")
UNIX_EPOCH_DAY :: 719_163

// Whether `year` has 366 days in the proleptic Gregorian calendar.
@(private = "file")
is_leap :: proc(year: i64) -> bool {
	return year %% 4 == 0 && (year %% 100 != 0 || year %% 400 == 0)
}

// The days in a month of a year; 0 for a month outside 1 ..= 12.
@(private = "file")
days_in_month :: proc(year: i64, month: i64) -> i64 {
	switch month {
	case 1, 3, 5, 7, 8, 10, 12:
		return 31
	case 4, 6, 9, 11:
		return 30
	case 2:
		return 29 if is_leap(year) else 28
	}
	return 0
}

// The day number of a date, 0001-01-01 being 1, for any year.
@(private = "file")
ordinal_of :: proc(year: i64, month: i64, day: i64) -> i64 {
	return datetime.unsafe_date_to_ordinal(datetime.Date{year, i8(month), i8(day)})
}

// The date of a day number, 0001-01-01 being 1, if its year is supported.
@(private = "file")
date_of_ordinal :: proc(ordinal: i64) -> (datetime.Date, bool) {
	if ordinal < ordinal_of(NAIVE_DATE_MIN_YEAR, 1, 1) || ordinal > ordinal_of(NAIVE_DATE_MAX_YEAR, 12, 31) {
		return {}, false
	}
	return datetime.unsafe_ordinal_to_date(ordinal), true
}

// The day of year of a date, January 1 being 1.
@(private = "file")
day_of_year :: proc(d: datetime.Date) -> i64 {
	return ordinal_of(d.year, i64(d.month), i64(d.day)) - ordinal_of(d.year, 1, 1) + 1
}

// The weekday of a day number, 0001-01-01 (a Monday) being 1.
@(private = "file")
weekday_of_ordinal :: proc(ordinal: i64) -> Weekday {
	return Weekday((ordinal - 1) %% 7)
}

// The number of ISO weeks of a year: 53 when it starts on a Thursday, or on a
// Wednesday in a leap year, else 52.
@(private = "file")
iso_weeks_in_year :: proc(year: i64) -> i64 {
	first := weekday_of_ordinal(ordinal_of(year, 1, 1))
	if first == .Thu || (first == .Wed && is_leap(year)) {
		return 53
	}
	return 52
}

// The date, if the year is supported and the month and day exist.
naive_date_from_ymd_opt :: proc(year: i32, month: u32, day: u32) -> (datetime.Date, bool) {
	if year < NAIVE_DATE_MIN_YEAR || year > NAIVE_DATE_MAX_YEAR {
		return {}, false
	}
	if month < 1 || month > 12 || day < 1 || i64(day) > days_in_month(i64(year), i64(month)) {
		return {}, false
	}
	return {i64(year), i8(month), i8(day)}, true
}

// The date of a day number, 0001-01-01 being 1, if its year is supported.
naive_date_from_num_days_from_ce_opt :: proc(days: i32) -> (datetime.Date, bool) {
	return date_of_ordinal(i64(days))
}

// The date of a weekday of an ISO week, if the week exists in that ISO year and
// the date is supported.
naive_date_from_isoywd_opt :: proc(year: i32, week: u32, weekday: Weekday) -> (datetime.Date, bool) {
	nweeks := iso_weeks_in_year(i64(year))
	if week == 0 || i64(week) > nweeks {
		return {}, false
	}
	// Week 1 is the week that holds January 4.
	jan4 := ordinal_of(i64(year), 1, 4)
	week1_monday := jan4 - i64(weekday_num_days_from_monday(weekday_of_ordinal(jan4)))
	return date_of_ordinal(week1_monday + (i64(week) - 1) * 7 + i64(weekday))
}

// The `n`-th (1-based) given weekday of a month, if it exists.
naive_date_from_weekday_of_month_opt :: proc(
	year: i32,
	month: u32,
	weekday: Weekday,
	n: u8,
) -> (
	date: datetime.Date,
	ok: bool,
) {
	if n == 0 {
		return {}, false
	}
	first := naive_date_weekday(naive_date_from_ymd_opt(year, month, 1) or_return)
	first_to_dow := (7 + weekday_number_from_monday(weekday) - weekday_number_from_monday(first)) % 7
	day := u32(n - 1) * 7 + first_to_dow + 1
	return naive_date_from_ymd_opt(year, month, day)
}

naive_date_weekday :: proc(d: datetime.Date) -> Weekday {
	return weekday_of_ordinal(ordinal_of(d.year, i64(d.month), i64(d.day)))
}

// An ISO 8601 week, which may belong to the year before or after its date's.
Iso_Week :: struct {
	year: i32,
	week: u32, // 1 ..= 53
}

naive_date_iso_week :: proc(d: datetime.Date) -> Iso_Week {
	ordinal := day_of_year(d)
	rawweek := (ordinal - i64(weekday_number_from_monday(naive_date_weekday(d))) + 10) / 7
	year := d.year
	week := rawweek
	if rawweek < 1 {
		year = d.year - 1
		week = iso_weeks_in_year(year)
	} else if rawweek > iso_weeks_in_year(d.year) {
		year = d.year + 1
		week = 1
	}
	return {i32(year), u32(week)}
}

// The next day, if it is supported.
naive_date_succ_opt :: proc(d: datetime.Date) -> (datetime.Date, bool) {
	return date_of_ordinal(ordinal_of(d.year, i64(d.month), i64(d.day)) + 1)
}

// The previous day, if it is supported.
naive_date_pred_opt :: proc(d: datetime.Date) -> (datetime.Date, bool) {
	return date_of_ordinal(ordinal_of(d.year, i64(d.month), i64(d.day)) - 1)
}

// The same month on another day, if that day exists.
naive_date_with_day :: proc(d: datetime.Date, day: u32) -> (datetime.Date, bool) {
	return naive_date_from_ymd_opt(i32(d.year), u32(d.month), day)
}

// The same day `months` months later, or the last day of a shorter month, if it
// is supported.
naive_date_checked_add_months :: proc(d: datetime.Date, months: Months) -> (datetime.Date, bool) {
	if months == 0 {
		return d, true
	}
	if u64(months) > u64(max(i32)) {
		return {}, false
	}
	return diff_months(d, i64(months))
}

// The same day `months` months earlier, or the last day of a shorter month, if
// it is supported.
naive_date_checked_sub_months :: proc(d: datetime.Date, months: Months) -> (datetime.Date, bool) {
	if months == 0 {
		return d, true
	}
	if u64(months) > u64(max(i32)) {
		return {}, false
	}
	return diff_months(d, -i64(months))
}

@(private = "file")
diff_months :: proc(d: datetime.Date, months: i64) -> (datetime.Date, bool) {
	total := d.year * 12 + i64(d.month) - 1 + months
	if total < i64(min(i32)) || total > i64(max(i32)) {
		return {}, false
	}
	year := (total - total %% 12) / 12
	month := total %% 12 + 1

	day_max := days_in_month(year, month)
	day := i64(d.day)
	if day > day_max {
		day = day_max
	}
	return naive_date_from_ymd_opt(i32(year), u32(month), u32(day))
}

// The date the whole days of `rhs` later, if it is supported.
naive_date_checked_add_signed :: proc(d: datetime.Date, rhs: Time_Delta) -> (datetime.Date, bool) {
	days := time_delta_num_days(rhs)
	if days < i64(min(i32)) || days > i64(max(i32)) {
		return {}, false
	}
	return date_of_ordinal(ordinal_of(d.year, i64(d.month), i64(d.day)) + days)
}

// The date the whole days of `rhs` earlier, if it is supported.
naive_date_checked_sub_signed :: proc(d: datetime.Date, rhs: Time_Delta) -> (datetime.Date, bool) {
	days := -time_delta_num_days(rhs)
	if days < i64(min(i32)) || days > i64(max(i32)) {
		return {}, false
	}
	return date_of_ordinal(ordinal_of(d.year, i64(d.month), i64(d.day)) + days)
}

// The date the whole days of `rhs` later; `NAIVE_DATE_MAX`, or `NAIVE_DATE_MIN`
// for a negative `rhs`, beyond the supported range.
naive_date_add :: proc(d: datetime.Date, rhs: Time_Delta) -> datetime.Date {
	if r, ok := naive_date_checked_add_signed(d, rhs); ok {
		return r
	}
	return NAIVE_DATE_MAX if rhs > 0 else NAIVE_DATE_MIN
}

// The date the whole days of `rhs` earlier; `NAIVE_DATE_MIN`, or
// `NAIVE_DATE_MAX` for a negative `rhs`, beyond the supported range.
naive_date_sub :: proc(d: datetime.Date, rhs: Time_Delta) -> datetime.Date {
	if r, ok := naive_date_checked_sub_signed(d, rhs); ok {
		return r
	}
	return NAIVE_DATE_MIN if rhs > 0 else NAIVE_DATE_MAX
}

// The whole days from `rhs` to `d`.
naive_date_signed_duration_since :: proc(d: datetime.Date, rhs: datetime.Date) -> Time_Delta {
	days := ordinal_of(d.year, i64(d.month), i64(d.day)) - ordinal_of(rhs.year, i64(rhs.month), i64(rhs.day))
	return Time_Delta(days * SECS_PER_DAY)
}

naive_date_cmp :: proc(a, b: datetime.Date) -> slice.Ordering {
	if a.year != b.year {
		return .Less if a.year < b.year else .Greater
	}
	if a.month != b.month {
		return .Less if a.month < b.month else .Greater
	}
	if a.day != b.day {
		return .Less if a.day < b.day else .Greater
	}
	return .Equal
}

// The time, if the hour is 0 ..= 23 and the minute and second 0 ..= 59.
naive_time_from_hms_opt :: proc(hour: u32, min_: u32, sec: u32) -> (datetime.Time, bool) {
	if hour >= 24 || min_ >= 60 || sec >= 60 {
		return {}, false
	}
	return {i8(hour), i8(min_), i8(sec), 0}, true
}

// The seconds from midnight of a time.
@(private = "file")
secs_of_day :: proc(t: datetime.Time) -> i64 {
	return i64(t.hour) * 3600 + i64(t.minute) * 60 + i64(t.second)
}

naive_time_cmp :: proc(a, b: datetime.Time) -> slice.Ordering {
	sa, sb := secs_of_day(a), secs_of_day(b)
	if sa != sb {
		return .Less if sa < sb else .Greater
	}
	if a.nano != b.nano {
		return .Less if a.nano < b.nano else .Greater
	}
	return .Equal
}

// The instant `rhs` later, if it is supported.
naive_date_time_checked_add_signed :: proc(
	dt: datetime.DateTime,
	rhs: Time_Delta,
) -> (
	sum: datetime.DateTime,
	ok: bool,
) {
	total := secs_of_day(dt.time) + i64(rhs)
	days := total / SECS_PER_DAY
	secs := total - days * SECS_PER_DAY
	if secs < 0 {
		days -= 1
		secs += SECS_PER_DAY
	}
	date := date_of_ordinal(ordinal_of(dt.year, i64(dt.month), i64(dt.day)) + days) or_return
	time := datetime.Time{i8(secs / 3600), i8(secs / 60 % 60), i8(secs % 60), dt.nano}
	return {date = date, time = time}, true
}

// The instant `rhs` later; the last second of the supported range, or the first
// for a negative `rhs`, beyond it.
naive_date_time_add :: proc(dt: datetime.DateTime, rhs: Time_Delta) -> datetime.DateTime {
	if r, ok := naive_date_time_checked_add_signed(dt, rhs); ok {
		return r
	}
	if rhs > 0 {
		return {date = NAIVE_DATE_MAX, time = {23, 59, 59, 0}}
	}
	return {date = NAIVE_DATE_MIN}
}

// The time from `rhs` to `dt`.
naive_date_time_signed_duration_since :: proc(dt: datetime.DateTime, rhs: datetime.DateTime) -> Time_Delta {
	days := naive_date_signed_duration_since(dt.date, rhs.date)
	return days + Time_Delta(secs_of_day(dt.time) - secs_of_day(rhs.time))
}

naive_date_time_cmp :: proc(a, b: datetime.DateTime) -> slice.Ordering {
	if c := naive_date_cmp(a.date, b.date); c != .Equal {
		return c
	}
	return naive_time_cmp(a.time, b.time)
}

// The UTC instant `secs` seconds after 1970-01-01T00:00:00, if it is supported
// and `nsecs` is below 2_000_000_000 (from 1_000_000_000 on, a leap second,
// only on a minute's last second).
date_time_from_timestamp :: proc(secs: i64, nsecs: u32) -> (dt: datetime.DateTime, ok: bool) {
	days := secs / SECS_PER_DAY
	rem := secs - days * SECS_PER_DAY
	if rem < 0 {
		days -= 1
		rem += SECS_PER_DAY
	}
	days += UNIX_EPOCH_DAY
	if days < i64(min(i32)) || days > i64(max(i32)) {
		return {}, false
	}
	date := naive_date_from_num_days_from_ce_opt(i32(days)) or_return
	if nsecs >= 2_000_000_000 || (nsecs >= 1_000_000_000 && rem % 60 != 59) {
		return {}, false
	}
	time := datetime.Time{i8(rem / 3600), i8(rem / 60 % 60), i8(rem % 60), i32(nsecs)}
	return {date = date, time = time}, true
}

// A signed span of whole seconds, within `TIME_DELTA_MIN` ..= `TIME_DELTA_MAX`.
Time_Delta :: distinct i64

@(private = "file")
SECS_PER_DAY :: 86_400
@(private = "file")
SECS_PER_HOUR :: 3_600
@(private = "file")
SECS_PER_MINUTE :: 60

// The whole seconds of `max(i64)` milliseconds.
TIME_DELTA_MAX :: Time_Delta(max(i64) / 1000)
TIME_DELTA_MIN :: -TIME_DELTA_MAX

// `ok` is false for a span that `Time_Delta` does not cover.
time_delta_try_seconds :: proc(seconds: i64) -> (Time_Delta, bool) {
	if seconds < i64(TIME_DELTA_MIN) || seconds > i64(TIME_DELTA_MAX) {
		return {}, false
	}
	return Time_Delta(seconds), true
}

// `ok` is false for a span that `Time_Delta` does not cover.
time_delta_try_minutes :: proc(minutes: i64) -> (Time_Delta, bool) {
	seconds, overflow := mul_overflow(minutes, SECS_PER_MINUTE)
	if overflow {
		return {}, false
	}
	return time_delta_try_seconds(seconds)
}

// `ok` is false for a span that `Time_Delta` does not cover.
time_delta_try_hours :: proc(hours: i64) -> (Time_Delta, bool) {
	seconds, overflow := mul_overflow(hours, SECS_PER_HOUR)
	if overflow {
		return {}, false
	}
	return time_delta_try_seconds(seconds)
}

// `ok` is false for a span that `Time_Delta` does not cover.
time_delta_try_days :: proc(days: i64) -> (Time_Delta, bool) {
	seconds, overflow := mul_overflow(days, SECS_PER_DAY)
	if overflow {
		return {}, false
	}
	return time_delta_try_seconds(seconds)
}

// `a * b` and whether it overflowed i64.
@(private = "file")
mul_overflow :: proc(a, b: i64) -> (product: i64, overflow: bool) {
	if a != 0 && (abs_u64(a) > u64(max(i64)) / u64(b)) {
		return 0, true
	}
	return a * b, false
}

@(private = "file")
abs_u64 :: proc(a: i64) -> u64 {
	return u64(a) if a >= 0 else u64(-(a + 1)) + 1
}

@(private = "file")
saturate :: proc(d: Time_Delta, ok: bool, negative: bool) -> Time_Delta {
	if ok {
		return d
	}
	return TIME_DELTA_MIN if negative else TIME_DELTA_MAX
}

// Stops at `TIME_DELTA_MAX` or `TIME_DELTA_MIN`.
time_delta_minutes :: proc(minutes: i64) -> Time_Delta {
	return saturate(time_delta_try_minutes(minutes), minutes < 0)
}

// Stops at `TIME_DELTA_MAX` or `TIME_DELTA_MIN`.
time_delta_hours :: proc(hours: i64) -> Time_Delta {
	return saturate(time_delta_try_hours(hours), hours < 0)
}

// Stops at `TIME_DELTA_MAX` or `TIME_DELTA_MIN`.
time_delta_days :: proc(days: i64) -> Time_Delta {
	return saturate(time_delta_try_days(days), days < 0)
}

// Whole minutes, rounded toward zero.
time_delta_num_minutes :: proc(d: Time_Delta) -> i64 {
	return i64(d) / SECS_PER_MINUTE
}

// Whole hours, rounded toward zero.
time_delta_num_hours :: proc(d: Time_Delta) -> i64 {
	return i64(d) / SECS_PER_HOUR
}

// Whole days, rounded toward zero.
time_delta_num_days :: proc(d: Time_Delta) -> i64 {
	return i64(d) / SECS_PER_DAY
}

// `ok` is false for a sum that `Time_Delta` does not cover.
time_delta_checked_add :: proc(a, b: Time_Delta) -> (Time_Delta, bool) {
	// The sum of two spans fits an i64.
	return time_delta_try_seconds(i64(a) + i64(b))
}
