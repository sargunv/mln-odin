package mln_engine

import "base:intrinsics"
import "core:strings"
import "mln:support"

// HTTP response headers: what caching headers allow (RFC 9111), and when a
// rate-limited request may be retried.

// The directives of a response's `Cache-Control` that a private cache
// heeds (RFC 9111 §5.2.2). Durations are in seconds.
@(private)
Cache_Control :: struct {
	max_age:         Maybe(u64),
	must_revalidate: bool,
	// Only the unqualified form: `no-cache="field"` restricts the named
	// fields, not the response (§5.2.2.4).
	no_cache:        bool,
	no_store:        bool,
}

// The largest delta-seconds a cache needs to tell apart (RFC 9111 §1.2.2).
@(private)
MAX_DELTA_SECONDS :: u64(1 << 31)

// `value` as delta-seconds: digits, saturating at `MAX_DELTA_SECONDS`.
@(private = "file", require_results)
delta_seconds :: proc(value: string) -> Maybe(u64) {
	if value == "" {
		return nil
	}
	for b in transmute([]u8)value {
		if !support.is_ascii_digit(b) {
			return nil
		}
	}
	seconds, ok := support.parse_int(u64, value)
	return min(seconds, MAX_DELTA_SECONDS) if ok else MAX_DELTA_SECONDS
}

// The comma-separated elements of a field value, splitting only outside
// quoted strings. The elements borrow from `value`; the list is from
// `allocator`.
@(private = "file", require_results)
list_elements :: proc(value: string, allocator := context.temp_allocator) -> []string {
	elements := make([dynamic]string, allocator)
	start, quoted, escaped := 0, false, false
	for byte_, index in transmute([]u8)value {
		switch {
		case escaped:
			escaped = false
		case byte_ == '\\' && quoted:
			escaped = true
		case byte_ == '"':
			quoted = !quoted
		case byte_ == ',' && !quoted:
			append(&elements, value[start:index])
			start = index + 1
		}
	}
	append(&elements, value[start:])
	return elements[:]
}

// The content of `value` if it is a quoted string, else a copy of `value`.
// Returns memory from `allocator`.
@(private = "file", require_results)
unquote :: proc(value: string, allocator := context.temp_allocator) -> string {
	inner, quoted := support.strip_prefix(value, `"`)
	if quoted {
		inner, quoted = support.strip_suffix(inner, `"`)
	}
	if !quoted {
		return strings.clone(value, allocator)
	}
	unquoted := make([]u8, len(inner), allocator)
	n := 0
	// Going by bytes is enough: of a character's bytes, none past the first is
	// a `\`.
	for i := 0; i < len(inner); i += 1 {
		if inner[i] == '\\' && i + 1 < len(inner) {
			i += 1
		}
		unquoted[n] = inner[i]
		n += 1
	}
	return string(unquoted[:n])
}

// Reads the directives of a `Cache-Control` field value, or of the
// values of its field lines joined with commas (RFC 9110 §5.3).
// Directive names are case-insensitive, and a value may be a token or a
// quoted string. A directive given twice keeps its first value (RFC
// 9111 §4.2.1); one whose value doesn't parse, and unknown ones, don't
// count.
@(private, require_results)
cache_control_parse :: proc(value: string) -> Cache_Control {
	result: Cache_Control
	for element in list_elements(value) {
		name, argument, has_argument := support.split_once(element, "=")
		name = support.trim(name)
		if has_argument {
			argument = unquote(support.trim(argument))
		}
		switch support.to_ascii_lowercase(name, context.temp_allocator) {
		case "max-age":
			if result.max_age == nil && has_argument {
				result.max_age = delta_seconds(argument)
			}
		case "must-revalidate":
			result.must_revalidate = true
		case "no-cache":
			if !has_argument {
				result.no_cache = true
			}
		case "no-store":
			result.no_store = true
		}
	}
	return result
}

// The longest freshness lifetime a heuristic gives a response, in seconds: a
// resource unchanged for years is still checked weekly.
@(private)
MAX_HEURISTIC_LIFETIME :: u64(7 * 24 * 60 * 60)

// The caching headers of a response, as it arrived. Built on the stack, never
// stored.
@(private)
Caching_Headers :: struct {
	cache_control: ^Cache_Control, // Borrowed: valid while the caller holds it.
	// The `Expires` field value; one that isn't a date means expired.
	expires:       Maybe(string), // Borrowed: valid while the caller holds the headers.
	date:          Maybe(Timestamp),
	// The `Age` in seconds.
	age:           Maybe(u64),
	// When the resource last changed, from `Last-Modified` or the cached
	// copy a 304 revalidates; with it a heuristic gives a response without
	// an explicit lifetime one.
	last_modified: Maybe(Timestamp),
}

// What a response's caching headers allow, as times on the local clock.
@(private)
Freshness :: struct {
	// When the response stops being fresh.
	expires:         Timestamp,
	// A stale copy is never used without revalidating it (`must-revalidate`
	// or `no-cache`).
	must_revalidate: bool,
	no_store:        bool,
}

// The response's freshness, received at `received` (RFC 9111 §4.2):
//
// - The lifetime is `no-cache`'s none, else `max-age`, else `Expires`
//   less `Date` (less the local clock without `Date`), else a tenth of
//   the time since `last_modified`, at most a week, else none.
// - It counts from the response's `Age`. The apparent age from `Date`
//   isn't added, since it holds the difference between the clocks.
@(private, require_results)
caching_headers_freshness :: proc(self: ^Caching_Headers, received: Timestamp) -> Freshness {
	cc := self.cache_control
	origin_ := i64(self.date.? or_else received)
	lifetime: u64
	if cc.no_cache {
		lifetime = 0
	} else if max_age, has_max_age := cc.max_age.?; has_max_age {
		lifetime = max_age
	} else if expires_text, has_expires := self.expires.?; has_expires {
		expires := parse_http_date(expires_text).? or_else Timestamp(0)
		lifetime = u64(max(intrinsics.saturating_sub(i64(expires), origin_), 0))
	} else if modified, has_modified := self.last_modified.?; has_modified {
		since := u64(max(intrinsics.saturating_sub(origin_, i64(modified)), 0))
		lifetime = min(since / 10, MAX_HEURISTIC_LIFETIME)
	} else {
		lifetime = 0
	}
	remaining := i64(lifetime) - i64(min(self.age.? or_else 0, MAX_DELTA_SECONDS))
	return {
		expires = Timestamp(intrinsics.saturating_add(i64(received), remaining)),
		must_revalidate = cc.must_revalidate || cc.no_cache,
		no_store = cc.no_store,
	}
}

// When to retry a rate-limited request, from `Retry-After` (seconds or an
// HTTP date) or else `X-Rate-Limit-Reset` (a Unix time). nil when the
// header it reads is absent or doesn't parse.
@(private, require_results)
parse_retry_headers :: proc(retry_after, x_rate_limit_reset: Maybe(string)) -> Maybe(Timestamp) {
	if text, given := retry_after.?; given {
		if secs, ok := support.parse_int(u32, support.trim(text)); ok {
			return Timestamp(i64(now()) + i64(secs))
		}
		return parse_http_date(text)
	}
	if text, given := x_rate_limit_reset.?; given {
		if secs, ok := support.parse_int(i64, support.trim(text)); ok {
			return Timestamp(secs)
		}
	}
	return nil
}
