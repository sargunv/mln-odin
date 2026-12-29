#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"

@(test)
storage__http_header__tests__cache_control_parses_max_age_and_must_revalidate :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value:           string,
		max_age:         Maybe(u64),
		must_revalidate: bool,
	}
	cases := []Case {
		{"", nil, false},
		{"max-age=34", 34, false},
		{"max-age =34", 34, false},
		{",max-age=1", 1, false},
		{"MAX-AGE=5", 5, false},
		{`max-age="7"`, 7, false},
		{"max-age=-1", nil, false},
		{"max-age=foo", nil, false},
		{"max-age=99999999999999999999", MAX_DELTA_SECONDS, false},
		{"max-age=3, max-age=4", 3, false},
		{`foo="max-age=3, bar", max-age=4`, 4, false},
		{"max-age-x=3", nil, false},
		{"private, max-age=0, no-cache", 0, false},
		{"max-age=3600, must-revalidate", 3600, true},
		{`no-cache="Expires,Via",max-age=3600, must-revalidate`, 3600, true},
	}
	for c in cases {
		cc := cache_control_parse(c.value)
		testing.expectf(t, cc.max_age == c.max_age, "%s: %v", c.value, cc.max_age)
		testing.expectf(t, cc.must_revalidate == c.must_revalidate, "%s: %v", c.value, cc.must_revalidate)
	}
}

@(test)
storage__http_header__tests__cache_control_parses_no_store_and_no_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	cc := cache_control_parse("public,max-age=300,stale-if-error=86400, No-Store")
	testing.expect_value(t, cc.max_age, 300)
	testing.expect(t, cc.no_store && !cc.no_cache)
	testing.expect(t, cache_control_parse("no-cache").no_cache)
	testing.expect(t, !cache_control_parse(`no-cache="Set-Cookie"`).no_cache)
}

freshness :: proc(
	cache_control: string,
	expires: Maybe(string),
	date: Maybe(i64),
	age: Maybe(u64),
	modified: Maybe(i64),
) -> Freshness {
	from_secs :: proc(secs: Maybe(i64)) -> Maybe(Timestamp) {
		value, ok := secs.?
		return Timestamp(value) if ok else nil
	}
	cc := cache_control_parse(cache_control)
	headers := Caching_Headers {
		cache_control = &cc,
		expires       = expires,
		date          = from_secs(date),
		age           = age,
		last_modified = from_secs(modified),
	}
	return caching_headers_freshness(&headers, Timestamp(RECEIVED))
}

RECEIVED :: i64(100_000_000)

at :: proc(offset: i64) -> Timestamp {
	return Timestamp(RECEIVED + offset)
}

@(test)
storage__http_header__tests__max_age_counts_from_the_age_and_wins_over_expires :: proc(t: ^testing.T) {
	testkit.begin(t)
	// tile.openstreetmap.org's headers.
	f := freshness(
		"max-age=88823, stale-while-revalidate=604800, stale-if-error=604800",
		"Thu, 01 Jan 1970 00:00:00 GMT",
		nil,
		67981,
		nil,
	)
	testing.expect_value(t, f.expires, at(88823 - 67981))
	testing.expect(t, !f.must_revalidate)
}

@(test)
storage__http_header__tests__expires_counts_from_the_date :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The server's clock is an hour ahead of ours.
	server_now := RECEIVED + 3600
	expires := rfc1123(Timestamp(server_now + 600), context.temp_allocator)
	f := freshness("public", expires, server_now, 30, nil)
	testing.expect_value(t, f.expires, at(570))
	// Without a date it counts from our clock.
	f = freshness("", expires, nil, nil, nil)
	testing.expect_value(t, f.expires, Timestamp(server_now + 600))
	// An invalid date is in the past: stale at once.
	testing.expect_value(t, freshness("", "0", nil, nil, nil).expires, at(0))
}

@(test)
storage__http_header__tests__without_a_lifetime_a_heuristic_or_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	f := freshness("", nil, nil, nil, RECEIVED - 1000)
	testing.expect_value(t, f.expires, at(100))
	// From the server's date.
	f = freshness("", nil, RECEIVED + 1000, nil, RECEIVED - 1000)
	testing.expect_value(t, f.expires, at(200))
	f = freshness("", nil, nil, nil, 0)
	testing.expect_value(t, f.expires, at(i64(MAX_HEURISTIC_LIFETIME)))
	testing.expect_value(t, freshness("public", nil, nil, nil, nil).expires, at(0))
}

@(test)
storage__http_header__tests__times_at_the_ends_of_the_clock_saturate :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A modified time as early as the clock goes gets the longest heuristic.
	f := freshness("", nil, nil, nil, min(i64))
	testing.expect_value(t, f.expires, at(i64(MAX_HEURISTIC_LIFETIME)))
	// A lifetime past the clock's end expires at its end.
	cc := cache_control_parse("max-age=600")
	headers := Caching_Headers {
		cache_control = &cc,
	}
	received := Timestamp(max(i64) - 1)
	testing.expect_value(t, caching_headers_freshness(&headers, received).expires, Timestamp(max(i64)))
}

@(test)
storage__http_header__tests__no_cache_is_stale_at_once_and_must_revalidate :: proc(t: ^testing.T) {
	testkit.begin(t)
	f := freshness("no-cache, max-age=600", nil, nil, nil, 0)
	testing.expect_value(t, f.expires, at(0))
	testing.expect(t, f.must_revalidate)
}

// What else a server may send: escapes in a quoted string, quotes that never
// close, and letters that only Unicode folds to ASCII.
@(test)
port__storage__http_header__quoted_strings_unescape :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, cache_control_parse(`max-age="\1\2"`).max_age, 12)
	testing.expect_value(t, cache_control_parse(`max-age="1`).max_age, nil)
	testing.expect_value(t, cache_control_parse(`max-age="`).max_age, nil)
	testing.expect_value(t, cache_control_parse(`x="a\", max-age=1, b", max-age=2`).max_age, 2)
	testing.expect_value(t, cache_control_parse(`x=\, max-age=1`).max_age, 1)
	testing.expect_value(t, cache_control_parse("max-age=2147483649").max_age, MAX_DELTA_SECONDS)
	testing.expect_value(t, cache_control_parse("max-age=x, max-age=4").max_age, 4)
	testing.expect_value(t, cache_control_parse("max-age, max-age=4").max_age, 4)
	testing.expect_value(t, cache_control_parse("max-age=+4").max_age, nil)
	testing.expect(t, !cache_control_parse("no-\u017Ftore").no_store)
	testing.expect(t, cache_control_parse(" No-Store = 1 ").no_store)
	testing.expect(t, !cache_control_parse("no-cache=").no_cache)
}

// The ages and dates past what a cache tells apart.
@(test)
port__storage__http_header__an_age_is_capped :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 2^31 seconds at most, so a lifetime of as many ends at once.
	testing.expect_value(t, freshness("max-age=2147483648", nil, nil, max(u64), nil).expires, at(0))
	testing.expect_value(t, freshness("max-age=10", nil, nil, 30, nil).expires, at(-20))
	// `Expires` before `Date` is no lifetime, not a negative one.
	past := rfc1123(at(-500), context.temp_allocator)
	testing.expect_value(t, freshness("", past, RECEIVED, 5, RECEIVED - 1000).expires, at(-5))
	f := freshness("no-store, must-revalidate, max-age=1", nil, nil, nil, nil)
	testing.expect_value(t, f, Freshness{expires = at(1), must_revalidate = true, no_store = true})
}

// `Retry-After` is a number of seconds or a date, and hides
// `X-Rate-Limit-Reset` even when it is neither.
@(test)
port__storage__http_header__a_retry_time_is_seconds_a_date_or_a_reset :: proc(t: ^testing.T) {
	testkit.begin(t)
	before := i64(now())
	seconds, ok := parse_retry_headers(" 120 ", "5").?
	after := i64(now())
	secs := i64(seconds)
	testing.expect(t, ok && before + 120 <= secs && secs <= after + 120)
	date := rfc1123(at(7), context.temp_allocator)
	testing.expect_value(t, parse_retry_headers(date, "5"), at(7))
	testing.expect_value(t, parse_retry_headers("soon", "5"), nil)
	testing.expect_value(t, parse_retry_headers("4294967296", "5"), nil)
	testing.expect_value(t, parse_retry_headers(nil, " 1420070400 "), Timestamp(1_420_070_400))
	testing.expect_value(t, parse_retry_headers(nil, "-7"), Timestamp(-7))
	testing.expect_value(t, parse_retry_headers(nil, "1.5"), nil)
	testing.expect_value(t, parse_retry_headers(nil, nil), nil)
}
