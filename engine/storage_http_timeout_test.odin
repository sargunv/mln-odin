#+test
#+private file
package mln_engine

import "core:testing"
import "core:time"
import "mln:support/testkit"

@(test)
storage__http_timeout__tests__a_failure_waits_by_its_reason_and_count_before_a_retry :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		reason:      Reason,
		failed:      u32,
		retry_after: Maybe(Timestamp),
		timeout:     Maybe(time.Duration),
	}
	now_ := Timestamp(1_000_000)
	in_a_minute := Timestamp(1_000_060)
	a_second_ago := Timestamp(999_999)
	earliest := Timestamp(min(i64))
	cases := []Case {
		{.Not_Found, 1, nil, nil},
		{.Other, 1, nil, nil},
		// Three retries after a second, then a backoff.
		{.Server, 1, nil, 1 * time.Second},
		{.Server, 3, nil, 1 * time.Second},
		{.Server, 4, nil, 2 * time.Second},
		{.Server, 5, nil, 4 * time.Second},
		{.Server, 50, nil, 60 * time.Second},
		// A backoff from the first.
		{.Connection, 1, nil, 1 * time.Second},
		{.Connection, 2, nil, 2 * time.Second},
		{.Connection, 4, nil, 8 * time.Second},
		{.Connection, 7, nil, 60 * time.Second},
		{.Connection, 50, nil, 60 * time.Second},
		{.Connection, 1, in_a_minute, 1 * time.Second},
		{.Rate_Limit, 1, nil, 5 * time.Second},
		// As long as `Retry-After` asks, and a second once it passed.
		{.Rate_Limit, 1, in_a_minute, 60 * time.Second},
		{.Server, 1, in_a_minute, 60 * time.Second},
		{.Rate_Limit, 1, a_second_ago, 1 * time.Second},
		{.Server, 1, a_second_ago, 1 * time.Second},
		// A time so far back that its difference from now overflows.
		{.Rate_Limit, 1, earliest, 1 * time.Second},
	}
	for c in cases {
		timeout := error_retry_timeout(c.reason, c.failed, c.retry_after, now_)
		testing.expectf(
			t,
			timeout == c.timeout,
			"%v after %d failures, retry after %v: %v, not %v",
			c.reason,
			c.failed,
			c.retry_after,
			timeout,
			c.timeout,
		)
		testing.expectf(t, reason_retries(c.reason) == (timeout != nil), "%v", c.reason)
	}
}

// A `time.Duration` doesn't hold the seconds until any timestamp, and an
// overflow would make a far one negative.
@(test)
port__storage__http_timeout__a_time_too_far_off_is_the_longest_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	now_ := Timestamp(1_000_000)
	for far in ([]Timestamp{Timestamp(max(i64)), Timestamp(1_000_000 + 10_000_000_000)}) {
		testing.expect_value(t, until(far, now_), max(time.Duration))
		testing.expect_value(t, error_retry_timeout(.Server, 1, far, now_), max(time.Duration))
	}
}
