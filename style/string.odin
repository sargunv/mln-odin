package mln_style

import "core:math"
import "core:strings"
import "mln:support"

// Number formatting, and the longest number prefix of a string.

// `value` as JavaScript's `Number.prototype.toString()` writes it: the
// shortest digits that read back as `value`, positional from `1e-6` up to
// `1e21` and with an exponent outside that range (`1e+21`, `1.5e-7`). `-0`
// is `"0"`; NaN and infinities are `"NaN"`, `"Infinity"` and `"-Infinity"`.
// When two shortest forms are equally close to `value`, the last digit can
// differ from JavaScript's, which picks the even one.
//
// Returns memory from `allocator`.
@(require_results)
to_string_double :: proc(value: f64, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	magnitude := abs(value)
	switch {
	case value == 0.0:
		strings.write_string(&b, "0")
	case magnitude >= 1e-6 && magnitude < 1e21:
		// The shortest digits that read back, without an exponent.
		support.write_rust_display_f64(&b, value)
	case magnitude < math.INF_F64:
		// The same digits, with an exponent: "1.5e-7" or "1e21".
		digits := strings.builder_make(context.temp_allocator)
		support.write_rust_debug_f64(&digits, value)
		s := strings.to_string(digits)
		if e := strings.index_byte(s, 'e'); strings.contains(s, "e-") {
			strings.write_string(&b, s)
		} else {
			strings.write_string(&b, s[:e])
			strings.write_string(&b, "e+")
			strings.write_string(&b, s[e + 1:])
		}
	case math.is_nan(value):
		strings.write_string(&b, "NaN")
	case value > 0.0:
		strings.write_string(&b, "Infinity")
	case:
		strings.write_string(&b, "-Infinity")
	}
	return strings.to_string(b)
}

// The longest prefix of `s`, after leading whitespace, that is a number
// `support.parse_f32` and `support.parse_f64` accept: an optional sign, then
// decimal digits with an optional `.` and exponent, or `inf`, `infinity` or
// `nan` in any case. Empty when `s` doesn't start with one. Borrows from `s`.
@(require_results)
float_prefix :: proc(s: string) -> string {
	digits :: proc(b: string, from: int) -> (count: int) {
		for from + count < len(b) && b[from + count] >= '0' && b[from + count] <= '9' {
			count += 1
		}
		return
	}

	// It trims the end too, which no number prefix reaches.
	b := support.trim(s)
	end := int(len(b) > 0 && (b[0] == '+' || b[0] == '-'))
	for word in ([]string{"infinity", "inf", "nan"}) {
		if len(b) >= end + len(word) && strings.equal_fold(b[end:end + len(word)], word) {
			return b[:end + len(word)]
		}
	}
	int_ := digits(b, end)
	end += int_
	if end < len(b) && b[end] == '.' {
		frac := digits(b, end + 1)
		if int_ + frac == 0 {
			return ""
		}
		end += 1 + frac
	} else if int_ == 0 {
		return ""
	}
	if end < len(b) && (b[end] == 'e' || b[end] == 'E') {
		sign := int(end + 1 < len(b) && (b[end + 1] == '+' || b[end + 1] == '-'))
		exp := digits(b, end + 1 + sign)
		if exp > 0 {
			end += 1 + sign + exp
		}
	}
	return b[:end]
}
