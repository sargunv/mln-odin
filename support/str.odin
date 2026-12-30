package mln_support

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// The order of two strings, by their bytes. `slice.cmp` compares them twice.
@(require_results)
string_cmp :: proc(a, b: string) -> slice.Ordering {
	return slice.Ordering(runtime.string_cmp(a, b))
}

// Why bytes are not UTF-8.
Utf8_Error :: struct {
	// The bytes before the first invalid sequence, which are valid UTF-8.
	valid_up_to: int,
	// The length of the invalid sequence; 0 when the input ended in the middle
	// of a sequence.
	error_len:   u8,
}

utf8_error_format :: proc(b: ^strings.Builder, err: Utf8_Error) {
	if err.error_len != 0 {
		fmt.sbprintf(b, "invalid utf-8 sequence of %d bytes from index %d", err.error_len, err.valid_up_to)
	} else {
		fmt.sbprintf(b, "incomplete utf-8 byte sequence from index %d", err.valid_up_to)
	}
}

// What `utf8_error_format` writes. Returns memory from `allocator`.
@(require_results)
utf8_error_text :: proc(err: Utf8_Error, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	utf8_error_format(&b, err)
	return strings.to_string(b)
}

// The position of the first NUL in bytes meant for a C string.
Nul_Error :: distinct int

nul_error_format :: proc(b: ^strings.Builder, err: Nul_Error) {
	fmt.sbprintf(b, "nul byte found in provided data at position: %d", int(err))
}

// Ok when `v` is UTF-8, else the first invalid sequence. Overlong forms,
// surrogates and code points past U+10FFFF are invalid.
@(require_results)
utf8_validate :: proc "contextless" (v: []u8) -> (err: Utf8_Error, ok: bool) {
	index := 0
	for index < len(v) {
		first := v[index]
		if first < 0x80 {
			index += 1
			// Text is mostly ASCII: a word at a time.
			for len(v) - index >= 8 && intrinsics.unaligned_load((^u64)(&v[index])) & 0x8080_8080_8080_8080 == 0 {
				index += 8
			}
			continue
		}
		width: int
		// The bounds of the next byte: some first bytes narrow them for the second.
		lo, hi := u8(0x80), u8(0xbf)
		switch first {
		case 0xc2 ..= 0xdf:
			width = 2
		case 0xe0:
			width, lo = 3, 0xa0
		case 0xe1 ..= 0xec, 0xee ..= 0xef:
			width = 3
		case 0xed:
			width, hi = 3, 0x9f
		case 0xf0:
			width, lo = 4, 0x90
		case 0xf1 ..= 0xf3:
			width = 4
		case 0xf4:
			width, hi = 4, 0x8f
		case:
			return {index, 1}, false
		}
		for i in 1 ..< width {
			if index + i >= len(v) {
				return {index, 0}, false
			}
			if b := v[index + i]; b < lo || b > hi {
				return {index, u8(i)}, false
			}
			lo, hi = 0x80, 0xbf
		}
		index += width
	}
	return {}, true
}

// `v` with each invalid sequence, and an incomplete one at the end, replaced by
// one U+FFFD. Returns `v` itself when it is valid, else memory from
// `allocator`.
@(require_results)
string_from_utf8_lossy :: proc(v: []u8, allocator := context.temp_allocator) -> string {
	rest := v
	if _, ok := utf8_validate(rest); ok {
		return string(rest)
	}
	b := strings.builder_make(allocator)
	for len(rest) > 0 {
		err, ok := utf8_validate(rest)
		if ok {
			strings.write_bytes(&b, rest)
			break
		}
		strings.write_bytes(&b, rest[:err.valid_up_to])
		strings.write_rune(&b, utf8.RUNE_ERROR)
		if err.error_len == 0 {
			break
		}
		rest = rest[err.valid_up_to + int(err.error_len):]
	}
	return strings.to_string(b)
}

// Whether `c_` has the property White_Space of Unicode 17.0.
@(require_results)
is_whitespace :: proc "contextless" (c_: rune) -> bool {
	switch c_ {
	case ' ', '\t' ..= '\r':
		return true
	case 0 ..= 0x84:
		return false
	}
	return unicode_is_white_space(c_)
}

// Whether `c_` has the property Alphabetic of Unicode 17.0.
@(require_results)
is_alphabetic :: proc "contextless" (c_: rune) -> bool {
	switch c_ {
	case 'a' ..= 'z', 'A' ..= 'Z':
		return true
	case 0 ..= 0xa9:
		return false
	case 0xaa ..= 0x10ffff:
		return unicode_is_alphabetic(c_)
	}
	return false // no Unicode scalar value
}

// Whether `c_` has the property Alphabetic of Unicode 17.0, or its general
// category is Nd, Nl or No.
@(require_results)
is_alphanumeric :: proc "contextless" (c_: rune) -> bool {
	switch c_ {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9':
		return true
	case 0 ..= 0xa9:
		return false
	case 0xaa ..= 0x10ffff:
		return unicode_is_alphabetic(c_) || unicode_is_number(c_)
	}
	return false // no Unicode scalar value
}

// The one to three characters of `c_`'s full, locale-independent uppercase
// mapping in Unicode 17.0 (`ß` gives `SS`), padded with 0.
@(require_results)
rune_to_uppercase :: proc "contextless" (c_: rune) -> [3]rune {
	if c_ < 0xb5 {
		return {c_ - ('a' - 'A') if c_ >= 'a' && c_ <= 'z' else c_, 0, 0}
	}
	return unicode_to_uppercase(c_)
}

// The one or two characters of `c_`'s full, locale-independent lowercase
// mapping in Unicode 17.0 (`İ` gives `i` and U+0307), padded with 0.
// `string_to_lowercase` maps a string: a capital sigma's mapping depends on
// where in a word it stands.
@(private, require_results)
rune_to_lowercase :: proc "contextless" (c_: rune) -> [3]rune {
	if c_ < 0xc0 {
		return {c_ + ('a' - 'A') if c_ >= 'A' && c_ <= 'Z' else c_, 0, 0}
	}
	return unicode_to_lowercase(c_)
}

// Whether `c_` is uppercase, lowercase or titlecase in Unicode 17.0.
@(private = "file")
is_cased :: proc "contextless" (c_: rune) -> bool {
	switch c_ {
	case 'a' ..= 'z', 'A' ..= 'Z':
		return true
	case 0 ..= 0xa9:
		return false
	}
	return unicode_is_lowercase(c_) || unicode_is_uppercase(c_) || unicode_is_titlecase(c_)
}

// Whether `c_` has the property Case_Ignorable of Unicode 17.0.
@(private = "file")
is_case_ignorable :: proc "contextless" (c_: rune) -> bool {
	if c_ < 0x80 {
		return c_ == '\'' || c_ == '.' || c_ == ':' || c_ == '^' || c_ == '`'
	}
	return unicode_is_case_ignorable(c_)
}

// `rune_to_uppercase` of each character. Returns memory from `allocator`.
@(require_results)
string_to_uppercase :: proc(s: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(s), allocator)
	for c in s {
		write_case_mapping(&b, rune_to_uppercase(c))
	}
	return strings.to_string(b)
}

// `rune_to_lowercase` of each character, but `ς` for a `Σ` that ends a word
// (Unicode's Final_Sigma). Returns memory from `allocator`.
@(require_results)
string_to_lowercase :: proc(s: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(s), allocator)
	for c, i in s {
		if c == 'Σ' {
			strings.write_rune(&b, map_uppercase_sigma(s, i))
		} else {
			write_case_mapping(&b, rune_to_lowercase(c))
		}
	}
	return strings.to_string(b)
}

@(private = "file")
write_case_mapping :: proc(b: ^strings.Builder, mapped: [3]rune) {
	for c, i in mapped {
		// The first character may be U+0000 itself; a 0 after it is padding.
		if i == 0 || c != 0 {
			strings.write_rune(b, c)
		}
	}
}

// What the `Σ` at byte `i` of `from` maps to: `ς` at the end of a word (after a
// cased character and not before one, whatever case-ignorable characters stand
// between), else `σ`.
@(private = "file")
map_uppercase_sigma :: proc(from: string, i: int) -> rune {
	before, after := false, false
	#reverse for c in from[:i] {
		if !is_case_ignorable(c) {
			before = is_cased(c)
			break
		}
	}
	for c in from[i + len("Σ"):] {
		if !is_case_ignorable(c) {
			after = is_cased(c)
			break
		}
	}
	return 'ς' if before && !after else 'σ'
}

// Reads all of `s` as
// `[+-]?((\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?|inf|infinity|nan)`, the words in
// any case; not ok for anything else. Correctly rounded, and infinite past the
// largest f64.
@(require_results)
parse_f64 :: proc(s: string) -> (value: f64, ok: bool) {
	return parse_float(f64, s)
}

// As `parse_f64`, rounded once to the nearest f32 (an f64 converted to f32
// rounds twice).
@(require_results)
parse_f32 :: proc(s: string) -> (value: f32, ok: bool) {
	return parse_float(f32, s)
}

@(private = "file")
parse_float :: proc($F: typeid, s: string) -> (value: F, ok: bool) where F == f64 || F == f32 {
	skip_digits :: proc(s: string, i: ^int) -> (count: int) {
		for i^ < len(s) && s[i^] >= '0' && s[i^] <= '9' {
			i^ += 1
			count += 1
		}
		return
	}
	i := int(len(s) > 0 && (s[0] == '+' || s[0] == '-'))
	negative := i == 1 && s[0] == '-'
	switch word := s[i:]; {
	case eq_ignore_ascii_case(word, "inf"), eq_ignore_ascii_case(word, "infinity"):
		return F(math.inf_f64(-1 if negative else 1)), true
	case eq_ignore_ascii_case(word, "nan"):
		return F(math.copy_sign_f64(math.nan_f64(), -1 if negative else 1)), true
	}
	digits := skip_digits(s, &i)
	if i < len(s) && s[i] == '.' {
		i += 1
		digits += skip_digits(s, &i)
	}
	if digits == 0 {
		return
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		if skip_digits(s, &i) == 0 {
			return
		}
	}
	if i != len(s) {
		return
	}
	// core gives the infinity of a number past the largest `F`, and says it is
	// out of range.
	when F == f64 {
		value, _ = strconv.parse_f64(s)
	} else {
		value, _ = strconv.parse_f32(s)
	}
	return value, true
}

// Reads an integer: an optional `+`, or `-` where `T` is signed, then ASCII
// digits only, at least one. Not ok for anything else and past `T`'s range.
// core:strconv's integer parsers also take `_`, base prefixes and a `-` before
// an unsigned number.
//
// For a count or an index name `uint`, as `int` would take a `-`, and convert
// it with `try_int_cast(int, n)`.
@(require_results)
parse_int :: proc "contextless" ($T: typeid, s: string) -> (value: T, ok: bool) where intrinsics.type_is_integer(T) {
	return parse_int_radix(T, s, 10)
}

// `parse_int` in base `radix` (2 to 36), with the letters of either case as the
// digits past 9 and no prefix.
@(require_results)
parse_int_radix :: proc "contextless" (
	$T: typeid,
	s: string,
	radix: int,
) -> (
	value: T,
	ok: bool,
) where intrinsics.type_is_integer(T) {
	digits := s
	negative := false
	if len(s) > 0 {
		switch s[0] {
		case '+':
			digits = s[1:]
		case '-':
			when !intrinsics.type_is_unsigned(T) {
				negative = true
				digits = s[1:]
			}
		}
	}
	if len(digits) == 0 {
		return
	}
	total: T
	for i in 0 ..< len(digits) {
		digit: int
		switch c := digits[i]; c {
		case '0' ..= '9':
			digit = int(c - '0')
		case 'a' ..= 'z':
			digit = int(c - 'a') + 10
		case 'A' ..= 'Z':
			digit = int(c - 'A') + 10
		case:
			return
		}
		if digit >= radix {
			return
		}
		scaled, scaled_overflow := intrinsics.overflow_mul(total, T(radix))
		sum: T
		sum_overflow: bool
		if negative {
			sum, sum_overflow = intrinsics.overflow_sub(scaled, T(digit))
		} else {
			sum, sum_overflow = intrinsics.overflow_add(scaled, T(digit))
		}
		if scaled_overflow || sum_overflow {
			return
		}
		total = sum
	}
	return total, true
}

// Whether `a` and `b` are the same bytes but for the case of ASCII letters.
// `strings.equal_fold` also folds the others (`k` and U+212A).
@(require_results)
eq_ignore_ascii_case :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x != y && (x ~ y != 0x20 || !is_ascii_alphabetic(x)) {
			return false
		}
	}
	return true
}

// `s` with only the ASCII letters lowercased (`strings.to_lower` maps every
// letter). Returns memory from `allocator`.
@(require_results)
to_ascii_lowercase :: proc(s: string, allocator := context.allocator) -> string {
	lower := make([]u8, len(s), allocator)
	for &c, i in lower {
		c = s[i]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
	}
	return string(lower)
}

// `A-Z`, `a-z`.
@(require_results)
is_ascii_alphabetic :: proc "contextless" (c_: $T) -> bool where T == u8 || T == rune {
	return (c_ >= 'a' && c_ <= 'z') || (c_ >= 'A' && c_ <= 'Z')
}

// `0-9`.
@(require_results)
is_ascii_digit :: proc "contextless" (c_: $T) -> bool where T == u8 || T == rune {
	return c_ >= '0' && c_ <= '9'
}

// `A-Z`, `a-z`, `0-9`.
@(require_results)
is_ascii_alphanumeric :: proc "contextless" (c_: $T) -> bool where T == u8 || T == rune {
	return is_ascii_alphabetic(c_) || is_ascii_digit(c_)
}

// Not ok for a surrogate and past U+10FFFF.
@(require_results)
rune_from_u32 :: proc "contextless" (value: u32) -> (c_: rune, ok: bool) {
	// A `u32` past `max(rune)` would come out negative.
	if value > utf8.MAX_RUNE || !utf8.valid_rune(rune(value)) {
		return
	}
	return rune(value), true
}

// Whether byte `index` of `s` starts a character or is its end; false past the
// end.
@(require_results)
is_char_boundary :: proc "contextless" (s: string, index: int) -> bool {
	if index == 0 || index == len(s) {
		return true
	}
	return index > 0 && index < len(s) && s[index] & 0xc0 != 0x80
}

// `s` without its leading and trailing White_Space (`strings.trim_space` knows
// only ASCII's). Returns a slice of `s`.
@(require_results)
trim :: proc(s: string) -> string {
	return trim_end(trim_start(s))
}

// `s` without its leading White_Space. Returns a slice of `s`.
@(require_results)
trim_start :: proc(s: string) -> string {
	s := s
	for len(s) > 0 {
		r, n := utf8.decode_rune_in_string(s)
		if !is_whitespace(r) {
			break
		}
		s = s[n:]
	}
	return s
}

// `s` without its trailing White_Space. Returns a slice of `s`.
@(require_results)
trim_end :: proc(s: string) -> string {
	s := s
	for len(s) > 0 {
		r, n := utf8.decode_last_rune_in_string(s)
		if !is_whitespace(r) {
			break
		}
		s = s[:len(s) - n]
	}
	return s
}

// `s` without every `pattern` it starts with (`strings.trim_prefix` removes
// one). Returns a slice of `s`.
@(require_results)
trim_start_matches :: proc(s: string, pattern: string) -> string {
	s := s
	for pattern != "" && strings.has_prefix(s, pattern) {
		s = s[len(pattern):]
	}
	return s
}

// `s` without every `pattern` it ends with (`strings.trim_suffix` removes one).
// Returns a slice of `s`.
@(require_results)
trim_end_matches :: proc(s: string, pattern: string) -> string {
	s := s
	for pattern != "" && strings.has_suffix(s, pattern) {
		s = s[:len(s) - len(pattern)]
	}
	return s
}

// The rest of `s` after `prefix`, or `s` and not ok when it doesn't start with
// it. Returns a slice of `s`.
@(require_results)
strip_prefix :: proc(s: string, prefix: string) -> (rest: string, ok: bool) {
	if !strings.has_prefix(s, prefix) {
		return s, false
	}
	return s[len(prefix):], true
}

// What stands before `suffix`, or `s` and not ok when it doesn't end with it.
// Returns a slice of `s`.
@(require_results)
strip_suffix :: proc(s: string, suffix: string) -> (rest: string, ok: bool) {
	if !strings.has_suffix(s, suffix) {
		return s, false
	}
	return s[:len(s) - len(suffix)], true
}

// What stands before and after the first `separator`; `s`, an empty string and
// not ok without one. Returns slices of `s`.
@(require_results)
split_once :: proc(s: string, separator: string) -> (before, after: string, ok: bool) {
	at := strings.index(s, separator)
	if at < 0 {
		return s, "", false
	}
	return s[:at], s[at + len(separator):], true
}

// What stands before and after the last `separator`; `s`, an empty string and
// not ok without one. Returns slices of `s`.
@(require_results)
rsplit_once :: proc(s: string, separator: string) -> (before, after: string, ok: bool) {
	at := strings.last_index(s, separator)
	if at < 0 {
		return s, "", false
	}
	return s[:at], s[at + len(separator):], true
}

// The next word of a text, split at runs of White_Space (`strings.fields`
// splits at U+FEFF too). Advances `rest`; the word is a slice of it.
//
//	rest := text
//	for word in support.split_whitespace_next(&rest) {..}
split_whitespace_next :: proc(rest: ^string) -> (word: string, ok: bool) {
	text := trim_start(rest^)
	if text == "" {
		rest^ = ""
		return
	}
	end := len(text)
	for c, i in text {
		if is_whitespace(c) {
			end = i
			break
		}
	}
	rest^ = text[end:]
	return text[:end], true
}

// The next line of a text, without its `\n` or `\r\n`. A text that ends with
// one has no empty line after it (`strings.split_lines` gives one), and a last
// line keeps a `\r` that no `\n` follows (`strings.split_lines_iterator` drops
// it). Advances `rest`; the line is a slice of it.
//
//	rest := text
//	for line in support.lines_next(&rest) {..}
lines_next :: proc(rest: ^string) -> (line: string, ok: bool) {
	if rest^ == "" {
		return
	}
	end := strings.index_byte(rest^, '\n')
	if end < 0 {
		line = rest^
		rest^ = ""
		return line, true
	}
	line = strings.trim_suffix(rest[:end], "\r")
	rest^ = rest[end + 1:]
	return line, true
}
