package mln_support

import "base:intrinsics"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

// The text of Rust's `{}` (Display) and `{:?}` (Debug), byte for byte:
// messages, diagnostics, log fields and what plugins read have it, and Odin's
// `fmt` writes other text for floats and quoted strings (`1e+21`, `1.5e-07` and
// `1`, where Display is `1000000000000000000000` and `0.00000015`, and Debug
// `1.0`). rust_fmt_test.odin checks it against testdata/rust_fmt_*.golden.

// The shortest digits that round-trip, never in exponent form: `1e21` is
// `1000000000000000000000`, `-0.0` is `-0`, and there are `inf` and `NaN`.
write_rust_display_f64 :: proc(b: ^strings.Builder, x: f64) {
	write_rust_float(b, x, debug = false)
}

// As `write_rust_display_f64`, with the shortest digits for an `f32`.
write_rust_display_f32 :: proc(b: ^strings.Builder, x: f32) {
	write_rust_float(b, x, debug = false)
}

// As Display, but always with a fraction (`1.0`), and in exponent form when `x`
// is not zero and its magnitude is below `1e-4` or at least `1e16` (`1.5e-7`,
// `1e16`).
write_rust_debug_f64 :: proc(b: ^strings.Builder, x: f64) {
	write_rust_float(b, x, debug = true)
}

// As `write_rust_debug_f64`, with the shortest digits for an `f32`.
write_rust_debug_f32 :: proc(b: ^strings.Builder, x: f32) {
	write_rust_float(b, x, debug = true)
}

// `s` in double quotes, with `\"`, `\\`, `\n`, `\r`, `\t`, `\0`, and `\u{hex}`
// for controls, white space other than the space, private use, grapheme
// extenders, default-ignorable, format and unassigned code points of Unicode
// 17.0. A byte that is not valid UTF-8 prints as U+FFFD.
write_rust_debug_str :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for r in s {
		write_escape_debug(b, r, {.Double})
	}
	strings.write_byte(b, '"')
}

// `c_` in single quotes, escaped as `write_rust_debug_str` escapes a character,
// except that `'` prints as `\'` and `"` as itself. A rune that is no Unicode
// scalar value (a surrogate, or past U+10FFFF) prints as U+FFFD.
write_rust_debug_rune :: proc(b: ^strings.Builder, c_: rune) {
	strings.write_byte(b, '\'')
	write_escape_debug(b, scalar_or_replacement(c_), {.Single})
	strings.write_byte(b, '\'')
}

// `c_` without quotes, escaped as `write_rust_debug_str` escapes a character,
// with both `'` and `"` escaped. A rune that is no Unicode scalar value prints
// as U+FFFD.
write_rust_escape_debug_rune :: proc(b: ^strings.Builder, c_: rune) {
	write_escape_debug(b, scalar_or_replacement(c_), {.Single, .Double})
}

// The quotes that `write_escape_debug` escapes.
@(private = "file")
Escaped_Quotes :: bit_set[enum {
	Single,
	Double,
}]

// `c_` as itself, a backslash escape or `\u{hex}`.
@(private = "file")
write_escape_debug :: proc(b: ^strings.Builder, c_: rune, quotes: Escaped_Quotes) {
	switch {
	case c_ == '"' && .Double in quotes:
		strings.write_string(b, `\"`)
	case c_ == '\'' && .Single in quotes:
		strings.write_string(b, `\'`)
	case c_ == '\\':
		strings.write_string(b, `\\`)
	case c_ == '\n':
		strings.write_string(b, `\n`)
	case c_ == '\t':
		strings.write_string(b, `\t`)
	case c_ == '\r':
		strings.write_string(b, `\r`)
	case c_ == 0:
		strings.write_string(b, `\0`)
	// Printable ASCII, and U+FF9E and U+FF9F, which are never escaped although
	// they are grapheme extenders.
	case (c_ >= 0x20 && c_ <= 0x7e) || c_ == 0xff9e || c_ == 0xff9f:
		strings.write_rune(b, c_)
	case needs_unicode_escape(c_):
		strings.write_string(b, `\u{`)
		strings.write_u64(b, u64(c_), 16)
		strings.write_byte(b, '}')
	case:
		strings.write_rune(b, c_)
	}
}

// `c_` if it is a Unicode scalar value, else U+FFFD.
@(private = "file")
scalar_or_replacement :: proc "contextless" (c_: rune) -> rune {
	return c_ if utf8.valid_rune(c_) else utf8.RUNE_ERROR
}

// `Some(<value>)` or `None`; `write` prints the value (`write_rust_debug_f64`,
// `write_rust_debug_str`, ...).
write_rust_debug_maybe :: proc(b: ^strings.Builder, m: Maybe($T), write: proc(b: ^strings.Builder, v: T)) {
	if v, ok := m.?; ok {
		strings.write_string(b, "Some(")
		write(b, v)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
}

// The number of the largest of `s`, `ms`, `µs` and `ns` that is not 0 in `d`,
// with the rest as a fraction without trailing zeros (`90s`, `1.5s`, `2µs`,
// `0ns`). A negative duration prints as `0ns`.
write_rust_debug_duration :: proc(b: ^strings.Builder, d: time.Duration) {
	nanoseconds := u64(max(d, 0))
	unit, suffix := u64(1), "ns"
	switch {
	case nanoseconds >= 1_000_000_000:
		unit, suffix = 1_000_000_000, "s"
	case nanoseconds >= 1_000_000:
		unit, suffix = 1_000_000, "ms"
	case nanoseconds >= 1_000:
		unit, suffix = 1_000, "µs"
	}
	strings.write_u64(b, nanoseconds / unit)
	if rest := nanoseconds % unit; rest != 0 {
		strings.write_byte(b, '.')
		for rest != 0 {
			unit /= 10
			strings.write_byte(b, '0' + u8(rest / unit))
			rest %= unit
		}
	}
	strings.write_string(b, suffix)
}

// Whether `c_`, outside printable ASCII and the backslash escapes, prints as
// `\u{hex}`.
@(private = "file")
needs_unicode_escape :: proc "contextless" (c_: rune) -> bool {
	// Controls (Cc), which never change.
	if c_ <= 0x1f || (c_ >= 0x7f && c_ <= 0x9f) {
		return true
	}
	// Private use (Co), which never changes either.
	if (c_ >= 0xe000 && c_ <= 0xf8ff) || (c_ >= 0xf0000 && c_ <= 0xffffd) || (c_ >= 0x100000 && c_ <= 0x10fffd) {
		return true
	}
	// White space: the ASCII ones are handled by the caller or are controls,
	// and nothing else below U+0085 is.
	if c_ > 0x84 && unicode_is_white_space(c_) {
		return true
	}
	if c_ > 0x2ff && unicode_is_grapheme_extend(c_) {
		return true
	}
	if c_ > 0xac && unicode_is_default_ignorable(c_) {
		return true
	}
	if c_ > 0xac && unicode_is_format(c_) {
		return true
	}
	return !is_assigned(c_)
}

// Whether `c_` is an assigned code point. The planes without any are left out.
@(private = "file")
is_assigned :: proc "contextless" (c_: rune) -> bool {
	switch c_ {
	case 0 ..= 0x377:
		return true
	case 0x378 ..= 0x3fffd:
		return !unicode_is_unassigned(c_)
	case 0xe0001, 0xe0020 ..= 0xe007f, 0xe0100 ..= 0xe01ef, 0xf0000 ..= 0xffffd, 0x100000 ..= 0x10fffd:
		return true
	}
	return false
}

// Writes `x` with the fewest digits that read back as `x`, as Debug text when
// `debug`, else as Display text.
@(private = "file")
write_rust_float :: proc(b: ^strings.Builder, x: $F, debug: bool) where F == f64 || F == f32 {
	when F == f64 {
		negative := transmute(u64)x >> 63 != 0
	} else {
		negative := transmute(u32)x >> 31 != 0
	}
	if x != x {
		strings.write_string(b, "NaN") // without its sign
		return
	}
	if negative {
		strings.write_byte(b, '-')
	}
	magnitude := abs(x)
	if math.is_inf(magnitude) {
		strings.write_string(b, "inf")
		return
	}
	if magnitude == 0 {
		strings.write_string(b, "0.0" if debug else "0")
		return
	}

	// Shortest round-trip digits, as `d.ddde±XX`.
	buf: [64]u8
	e := string(strconv.generic_ftoa(buf[:], f64(magnitude), 'e', -1, 8 * size_of(F), {}))
	digits_buf: [32]u8
	n_digits := 0
	at := 0
	for at < len(e) && e[at] != 'e' {
		if e[at] != '.' {
			digits_buf[n_digits] = e[at]
			n_digits += 1
		}
		at += 1
	}
	for n_digits > 1 && digits_buf[n_digits - 1] == '0' {
		n_digits -= 1
	}
	exp10 := 0 // value = d.ddd × 10^exp10
	exp_negative := e[at + 1] == '-'
	for c in transmute([]u8)e[at + 2:] {
		exp10 = exp10 * 10 + int(c - '0')
	}
	if exp_negative {
		exp10 = -exp10
	}
	// core:strconv breaks a tie between two equally short and equally close
	// digit strings toward the even one; this text rounds up.
	if shortest_digits_tie(magnitude, digits_buf[:n_digits], exp10) {
		i := n_digits - 1
		for i >= 0 && digits_buf[i] == '9' {
			digits_buf[i] = '0'
			i -= 1
		}
		if i >= 0 {
			digits_buf[i] += 1
		} else {
			digits_buf[0] = '1'
			digits_buf[n_digits] = '0'
			n_digits += 1
			exp10 += 1
		}
	}
	digits := string(digits_buf[:n_digits])

	if debug && (magnitude < F(1e-4) || magnitude >= F(1e16)) {
		// `d[.ddd]e<exp>`.
		strings.write_byte(b, digits[0])
		if len(digits) > 1 {
			strings.write_byte(b, '.')
			strings.write_string(b, digits[1:])
		}
		strings.write_byte(b, 'e')
		strings.write_int(b, exp10)
		return
	}
	// The digits before the decimal point: `x` is 0.ddd × 10^point.
	point := exp10 + 1
	switch {
	case point <= 0:
		strings.write_string(b, "0.")
		for _ in 0 ..< -point {
			strings.write_byte(b, '0')
		}
		strings.write_string(b, digits)
	case point < len(digits):
		strings.write_string(b, digits[:point])
		strings.write_byte(b, '.')
		strings.write_string(b, digits[point:])
	case:
		strings.write_string(b, digits)
		for _ in 0 ..< point - len(digits) {
			strings.write_byte(b, '0')
		}
		if debug {
			strings.write_string(b, ".0")
		}
	}
}

// Whether the positive finite `x` lies exactly halfway between `digits` ×
// 10^k (the last digit's unit, k = exp10 - len(digits) + 1) and the next
// string up: `x == (10 * digits + 5) × 10^(k - 1)`. With `x = m × 2^e`, `m`
// odd, and `N = 10 * digits + 5` odd, that holds exactly when `e == k - 1`
// and `m == N × 5^(k-1)` (k > 0) or `m × 5^(1-k) == N` (k <= 0).
@(private = "file")
shortest_digits_tie :: proc "contextless" (x: $F, digits: []u8, exp10: int) -> bool {
	when F == f64 {
		bits := transmute(u64)x
		field := int(bits >> 52) & 0x7ff
		m := bits & (1 << 52 - 1)
		e := -1074
		if field != 0 {
			m |= 1 << 52
			e = field - 1075
		}
	} else {
		bits := u64(transmute(u32)x)
		field := int(bits >> 23) & 0xff
		m := bits & (1 << 23 - 1)
		e := -149
		if field != 0 {
			m |= 1 << 23
			e = field - 150
		}
	}
	tz := int(intrinsics.count_trailing_zeros(m))
	m >>= u64(tz)
	e += tz

	n: u64
	for d in digits {
		n = n * 10 + u64(d - '0')
	}
	n = n * 10 + 5
	j := exp10 - len(digits) // k - 1
	if e != j {
		return false
	}
	if j >= 0 {
		p := n
		for _ in 0 ..< j {
			if p > m / 5 {
				return false
			}
			p *= 5
		}
		return p == m
	}
	p := m
	for _ in 0 ..< -j {
		if p > n / 5 {
			return false
		}
		p *= 5
	}
	return p == n
}
