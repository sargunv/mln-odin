#+test
#+private file
package mln_third_party_httpdate

import "core:testing"

import "mln:support/testkit"

// The parsed time, in seconds since the epoch; fails the test with `msg` on an
// error.
expect_parse :: proc(t: ^testing.T, s: string, msg: string, loc := #caller_location) -> u64 {
	d, err := parse_http_date(s)
	testing.expectf(t, err == nil, "%s: %v", msg, err, loc = loc)
	return d
}

@(test)
port__lib__tests__test_rfc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := u64(784111777)
	testing.expect_value(t, expect_parse(t, "Sun, 06 Nov 1994 08:49:37 GMT", "#1"), d)
	testing.expect_value(t, expect_parse(t, "Sunday, 06-Nov-94 08:49:37 GMT", "#2"), d)
	testing.expect_value(t, expect_parse(t, "Sun Nov  6 08:49:37 1994", "#3"), d)
}

@(test)
port__lib__tests__test_rfc850_requires_space_before_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := parse_http_date("Sunday, 06-Nov-94 08:49:37 GMT")
	testing.expect(t, err == nil)

	for date in ([?]string{"Sunday, 06-Nov-94X08:49:37 GMT", "Sunday, 06-Nov-94\t08:49:37 GMT", "Sunday, 06-Nov-94008:49:37 GMT"}) {
		_, bad := parse_http_date(date)
		testing.expectf(t, bad != nil, "accepted %q", date)
	}
}

@(test)
port__lib__tests__test2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := u64(1475419451)
	testing.expect_value(t, expect_parse(t, "Sun, 02 Oct 2016 14:44:11 GMT", "#1"), d)
	_, err1 := parse_http_date("Sun Nov 10 08:00:00 1000")
	testing.expect(t, err1 != nil)
	_, err2 := parse_http_date("Sun Nov 10 08*00:00 2000")
	testing.expect(t, err2 != nil)
	_, err3 := parse_http_date("Sunday, 06-Nov-94 08+49:37 GMT")
	testing.expect(t, err3 != nil)
}

@(test)
port__lib__tests__test3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := u64(0)
	testing.expect_value(t, expect_parse(t, "Thu, 01 Jan 1970 00:00:00 GMT", "unwrap"), d)
	d += 3600
	testing.expect_value(t, expect_parse(t, "Thu, 01 Jan 1970 01:00:00 GMT", "unwrap"), d)
	d += 86400
	testing.expect_value(t, expect_parse(t, "Fri, 02 Jan 1970 01:00:00 GMT", "unwrap"), d)
	d += 2592000
	testing.expect_value(t, expect_parse(t, "Sun, 01 Feb 1970 01:00:00 GMT", "unwrap"), d)
	d += 2592000
	testing.expect_value(t, expect_parse(t, "Tue, 03 Mar 1970 01:00:00 GMT", "unwrap"), d)
	d += 31536005
	testing.expect_value(t, expect_parse(t, "Wed, 03 Mar 1971 01:00:05 GMT", "unwrap"), d)
	d += 15552000
	testing.expect_value(t, expect_parse(t, "Mon, 30 Aug 1971 01:00:05 GMT", "unwrap"), d)
	d += 6048000
	testing.expect_value(t, expect_parse(t, "Mon, 08 Nov 1971 01:00:05 GMT", "unwrap"), d)
	d += 864000000
	testing.expect_value(t, expect_parse(t, "Fri, 26 Mar 1999 01:00:05 GMT", "unwrap"), d)
}

@(test)
port__lib__tests__size_of :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, size_of(Http_Date), 8)
}

@(test)
port__lib__tests__test_parse_bad_date :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 1994-11-07 is actually a Monday
	_, err := http_date_from_str("Sun, 07 Nov 1994 08:48:37 GMT")
	testing.expect(t, err != nil)
}
