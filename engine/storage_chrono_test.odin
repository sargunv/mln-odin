#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"

@(test)
storage__chrono__tests__rfc1123_formats_and_parses_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, rfc1123(Timestamp(784_111_777), context.temp_allocator), "Sun, 06 Nov 1994 08:49:37 GMT")
	testing.expect_value(t, rfc1123(Timestamp(0), context.temp_allocator), "Thu, 01 Jan 1970 00:00:00 GMT")
	testing.expect_value(t, rfc1123(Timestamp(951_782_400), context.temp_allocator), "Tue, 29 Feb 2000 00:00:00 GMT")
	testing.expect_value(
		t,
		parse_http_date(rfc1123(Timestamp(1_445_412_480), context.temp_allocator)),
		Maybe(Timestamp)(Timestamp(1_445_412_480)),
	)
}

@(test)
storage__chrono__tests__an_http_date_parses_in_each_of_its_formats :: proc(t: ^testing.T) {
	testkit.begin(t)
	date := Maybe(Timestamp)(Timestamp(784_111_777))
	none: Maybe(Timestamp)
	testing.expect_value(t, parse_http_date("Sun, 06 Nov 1994 08:49:37 GMT"), date)
	testing.expect_value(t, parse_http_date("Sunday, 06-Nov-94 08:49:37 GMT"), date)
	testing.expect_value(t, parse_http_date("Sun Nov  6 08:49:37 1994"), date)
	testing.expect_value(
		t,
		parse_http_date("Fri, 01 Jan 2100 00:00:00 GMT"),
		Maybe(Timestamp)(Timestamp(4_102_444_800)),
	)
	testing.expect_value(t, parse_http_date("Thu, 01 Jan 1960 00:00:00 GMT"), none)
	testing.expect_value(t, parse_http_date("Sun, 06 Nov 1994 08:49:37 +0100"), none)
	testing.expect_value(t, parse_http_date("0"), none)
	testing.expect_value(t, parse_http_date(""), none)
}

// Dates before the epoch, and past the years a date has four digits for: spaces
// pad a year to four.
@(test)
port__storage__chrono__any_timestamp_has_a_date :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		secs: i64,
		date: string,
	}
	cases := []Case {
		{-1, "Wed, 31 Dec 1969 23:59:59 GMT"},
		{-86_401, "Tue, 30 Dec 1969 23:59:59 GMT"},
		{4_107_542_399, "Sun, 28 Feb 2100 23:59:59 GMT"},
		{-62_135_596_800, "Mon, 01 Jan    1 00:00:00 GMT"},
		{-62_167_219_201, "Fri, 31 Dec   -1 23:59:59 GMT"},
		{-70_000_000_000, "Fri, 15 Oct -249 19:33:20 GMT"},
		{253_402_300_800, "Sat, 01 Jan 10000 00:00:00 GMT"},
		{min(i64), "Sun, 27 Jan -292277022657 08:29:52 GMT"},
		{max(i64), "Sun, 04 Dec 292277026596 15:30:07 GMT"},
	}
	for c in cases {
		testing.expect_value(t, rfc1123(Timestamp(c.secs), context.temp_allocator), c.date)
	}
	// 2020, before any run of this test.
	testing.expect(t, now() > Timestamp(1_577_836_800))
}
