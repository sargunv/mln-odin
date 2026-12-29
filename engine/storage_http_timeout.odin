package mln_engine

import "base:intrinsics"
import "mln:support"

import "core:time"

// HTTP retry timeouts, which take a response error's `Reason`.

// How long from `now` until `timestamp`; zero once it has passed.
//
// A time further off than the 292 years that a `time.Duration` holds is
// `max(time.Duration)`, not an overflow.
@(private, require_results)
until :: proc(timestamp: Timestamp, now: Timestamp) -> time.Duration {
	secs := max(intrinsics.saturating_sub(i64(timestamp), i64(now)), 0)
	return time.Duration(support.saturating_mul(secs, i64(time.Second)))
}

// The longest wait between retries after a run of connection or server
// errors, so that a resource comes back soon after a long outage ends.
@(private = "file")
MAXIMUM_ERROR_BACKOFF :: 60 * time.Second

// The shortest wait a server's `Retry-After` gets, so that a retry time
// already past, as a skewed clock makes it, doesn't retry in a loop.
@(private = "file")
MINIMUM_RETRY_AFTER :: 1 * time.Second

// `2^exponent` seconds, at most `MAXIMUM_ERROR_BACKOFF`.
@(private = "file", require_results)
backoff :: proc(exponent: u32) -> time.Duration {
	return min(time.Duration(i64(1) << min(exponent, 31)) * time.Second, MAXIMUM_ERROR_BACKOFF)
}

// How long to wait, from `now`, before retrying a failed request; nil
// when the failure doesn't call for a retry. A server error or rate limit
// waits as long as the server's `Retry-After` asks.
@(private, require_results)
error_retry_timeout :: proc(
	failed_request_reason: Reason,
	failed_requests: u32,
	retry_after: Maybe(Timestamp),
	now: Timestamp,
) -> Maybe(time.Duration) {
	retry_after_, asked := retry_after.?
	switch failed_request_reason {
	case .Server:
		if asked {
			return max(until(retry_after_, now), MINIMUM_RETRY_AFTER)
		}
		// Retry after one second three times, then start exponential backoff.
		return backoff(intrinsics.saturating_sub(failed_requests, 3))
	case .Rate_Limit:
		return max(until(retry_after_, now), MINIMUM_RETRY_AFTER) if asked else DEFAULT_RATE_LIMIT_TIMEOUT
	case .Connection:
		// Immediate exponential backoff.
		return backoff(intrinsics.saturating_sub(failed_requests, 1))
	case .Not_Found, .Other:
	// The reasons without a retry: `reason_retries` names the others.
	}
	return nil
}
