// Package httpdate parses the date of an HTTP header field, such as `Fri, 15
// May 2015 15:34:21 GMT`. It has the parser of the httpdate crate 1.0.4 (MIT or
// Apache-2.0).
//
// `parse_http_date` returns whole seconds since the Unix epoch and not a
// `time.Time`, which ends in 2262: an HTTP date may name the year 9999. An
// `Http_Date` is a date by its fields. The package doesn't write dates.
package mln_third_party_httpdate

import "core:strings"

// An opaque error type for all parsing errors. `.None` is success.
Error :: enum u8 {
	None,
	Invalid,
}

// Writes the text of `err`, nothing for `.None`.
error_format :: proc(b: ^strings.Builder, err: Error) {
	if err == .None {
		return
	}
	strings.write_string(b, "string contains no or an invalid date")
}

// Parses the date of an HTTP header field into seconds since the Unix epoch.
//
// Takes the preferred IMF-fixdate and the legacy RFC 850 and asctime formats. A
// year of two digits is one of 1970 to 2069.
parse_http_date :: proc(s: string) -> (secs_since_epoch: u64, err: Error) {
	d := http_date_from_str(s) or_return
	ok: bool
	secs_since_epoch, ok = system_time_from_http_date(d)
	if !ok {
		// Never happens: `http_date_from_str` returns only dates that convert.
		return 0, .Invalid
	}
	return secs_since_epoch, nil
}
