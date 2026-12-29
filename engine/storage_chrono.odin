package mln_engine

import "core:fmt"
import "core:time"
import "mln:support"
import httpdate "mln:third_party/httpdate"

// Durations are core:time's `Duration` and the monotonic clock is style's
// `clock_now`; this file has the wall-clock `Timestamp`.

// A wall-clock time: a signed count of seconds since the Unix epoch.
Timestamp :: distinct i64

// Returns the current wall-clock time, truncated toward zero to whole
// seconds.
@(require_results)
now :: proc() -> Timestamp {
	return Timestamp(time.time_to_unix(time.now())) // lint: clock (the wall clock)
}

// Wall-clock formatting and parsing.

// The UTC date and time of `secs`, for `rfc1123`: `wday` counts from Sunday and
// `month` from January, both from 0.
@(private = "file", require_results)
gmtime :: proc(secs: i64) -> (wday: int, mday: i64, month: int, year, hour, min_, sec: i64) {
	days := support.div_euclid(secs, 86400)
	rem := support.rem_euclid(secs, 86400)
	hour, min_, sec = rem / 3600, (rem % 3600) / 60, rem % 60
	// 1970-01-01 was a Thursday.
	wday = int(support.rem_euclid(days + 4, 7))
	// Civil from days (Howard Hinnant's algorithm).
	z := days + 719_468
	era := support.div_euclid(z, 146_097)
	doe := support.rem_euclid(z, 146_097)
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	mday = doy - (153 * mp + 2) / 5 + 1
	month_ := mp + 3 if mp < 10 else mp - 9
	year = yoe + era * 400 + (1 if month_ <= 2 else 0)
	return wday, mday, int(month_ - 1), year, hour, min_, sec
}

// Formats `timestamp` as an RFC 1123 date, e.g. "Sun, 06 Nov 1994 08:49:37
// GMT". It formats any timestamp, such as a cached response's modification
// date, also outside the years 1970 to 9999. Returns memory from `allocator`.
@(private, require_results)
rfc1123 :: proc(timestamp: Timestamp, allocator := context.allocator) -> string {
	week := [7]string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}
	months := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	wday, mday, month, year, hour, min_, sec := gmtime(i64(timestamp))
	return fmt.aprintf(
		"%s, %02d %s %4d %02d:%02d:%02d GMT",
		week[wday],
		mday,
		months[month],
		year,
		hour,
		min_,
		sec,
		allocator = allocator,
	)
}

// An HTTP date (`Expires`, `Last-Modified`, `Retry-After`, ...) in any of
// the three formats RFC 9110 §5.6.7 has recipients accept: IMF-fixdate
// ("Sun, 06 Nov 1994 08:49:37 GMT"), RFC 850 and asctime. nil when it is
// none of them or falls outside the years 1970 to 9999.
@(private, require_results)
parse_http_date :: proc(date: string) -> Maybe(Timestamp) {
	since_epoch, err := httpdate.parse_http_date(date)
	if err != .None {
		return nil
	}
	secs, ok := support.try_int_cast(i64, since_epoch)
	return Timestamp(secs) if ok else nil
}
