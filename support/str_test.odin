#+test
#+private file
package mln_support

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

Utf8_Case :: struct {
	bytes:       string,
	valid_up_to: int,
	error_len:   u8, // 0: incomplete
}

Lcg :: struct {
	state: u64,
}

below :: proc(self: ^Lcg, n: u64) -> u64 {
	self.state = self.state * 6364136223846793005 + 1442695040888963407
	return (self.state >> 33) % n
}

@(test)
port__str__validates_utf8_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	valid := []string{"", "ascii", "é", "€", "𝄞", "\u07ff\u0800\uffff\U00010000\U0010ffff"}
	for v in valid {
		_, ok := utf8_validate(transmute([]u8)(v))
		testing.expectf(t, ok, "%q", v)
	}
	cases := []Utf8_Case {
		{"\x80", 0, 1},
		{"a\xc0\x80", 1, 1}, // overlong
		{"\xc2", 0, 0},
		{"\xc2a", 0, 1},
		{"\xe0\x80\x80", 0, 1}, // overlong
		{"\xed\xa0\x80", 0, 1}, // surrogate
		{"\xe2\x82", 0, 0},
		{"\xe2\x82a", 0, 2},
		{"\xf0\x9d\x84", 0, 0},
		{"\xf0\x9d\x84a", 0, 3},
		{"\xf4\x90\x80\x80", 0, 1}, // past U+10FFFF
		{"\xf5", 0, 1},
		{"ok\xff", 2, 1},
	}
	for c in cases {
		err, ok := utf8_validate(transmute([]u8)(c.bytes))
		testing.expectf(t, !ok && err == Utf8_Error{c.valid_up_to, c.error_len}, "%q: %v", c.bytes, err)
	}
	// ASCII goes a word at a time: an invalid byte at each place around a word.
	for at in 0 ..< 20 {
		text: [20]u8
		text = 'a'
		text[at] = 0xff
		err, ok := utf8_validate(text[:])
		testing.expectf(t, !ok && err == Utf8_Error{at, 1}, "%d: %v", at, err)
	}

	b := strings.builder_make(context.temp_allocator)
	utf8_error_format(&b, {3, 2})
	testing.expect_value(t, strings.to_string(b), "invalid utf-8 sequence of 2 bytes from index 3")
	strings.builder_reset(&b)
	utf8_error_format(&b, {5, 0})
	testing.expect_value(t, strings.to_string(b), "incomplete utf-8 byte sequence from index 5")
}

@(test)
port__str__replaces_invalid_utf8_as_from_utf8_lossy_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain := "plain"
	borrowed := string_from_utf8_lossy(transmute([]u8)(plain))
	testing.expect_value(t, borrowed, "plain")
	testing.expect(t, raw_data(borrowed) == raw_data(plain)) // valid input is borrowed, not copied
	testing.expect_value(
		t,
		string_from_utf8_lossy(transmute([]u8)(string("a\xffb\xe2\x82c\xf0\x9d\x84"))),
		"a\ufffdb\ufffdc\ufffd",
	)
	testing.expect_value(t, string_from_utf8_lossy(transmute([]u8)(string("\xed\xa0\x80"))), "\ufffd\ufffd\ufffd")
	testing.expect_value(
		t,
		string_from_utf8_lossy(transmute([]u8)(string("\xed\xa0\x80\xf4\x90\x80\x80x\xc0\xaf"))),
		"\ufffd\ufffd\ufffd\ufffd\ufffd\ufffd\ufffdx\ufffd\ufffd",
	)
	owned := string_from_utf8_lossy(transmute([]u8)(string("\xff")), context.allocator)
	defer delete(owned)
	testing.expect_value(t, owned, "\ufffd")
}

@(test)
port__str__trims_unicode_white_space :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, trim(" \t\n\r\x0b\x0cSELECT 1\u0085\u00a0\u2028\u3000"), "SELECT 1")
	testing.expect_value(t, trim("\u200bSELECT 1"), "\u200bSELECT 1") // zero width space is not White_Space
	testing.expect_value(t, trim("   "), "")
	testing.expect_value(t, trim(""), "")
	testing.expect_value(t, trim(" a b "), "a b")
	b := strings.builder_make(context.temp_allocator)
	nul_error_format(&b, 4)
	testing.expect_value(t, strings.to_string(b), "nul byte found in provided data at position: 4")
}

// rustc 1.99.1's `char::is_whitespace` holds for exactly these chars.
white_space := [?]rune {
	0x9,
	0xa,
	0xb,
	0xc,
	0xd,
	0x20,
	0x85,
	0xa0,
	0x1680,
	0x2000,
	0x2001,
	0x2002,
	0x2003,
	0x2004,
	0x2005,
	0x2006,
	0x2007,
	0x2008,
	0x2009,
	0x200a,
	0x2028,
	0x2029,
	0x202f,
	0x205f,
	0x3000,
}

// `trim` removes a character exactly when `is_whitespace` holds.
@(test)
port__str__trim_removes_exactly_rusts_white_space :: proc(t: ^testing.T) {
	testkit.begin(t)
	next := 0
	mismatches := 0
	b := strings.builder_make(context.temp_allocator)
	for c in rune(0) ..= 0x10ffff {
		if c >= 0xd800 && c <= 0xdfff {
			continue
		}
		white := next < len(white_space) && white_space[next] == c
		if white {
			next += 1
		}
		strings.builder_reset(&b)
		strings.write_rune(&b, c)
		if (trim(strings.to_string(b)) == "") != white {
			mismatches += 1
			if mismatches <= 10 {
				testing.expectf(t, false, "U+%04X: trimmed %v, Rust's is_whitespace %v", c, !white, white)
			}
		}
	}
	testing.expect_value(t, next, len(white_space))
	testing.expectf(t, mismatches == 0, "%d chars trim differently from Rust", mismatches)
}

// Every character's uppercase mapping: the count of the changed characters, and
// the hash of each and what it maps to, are the oracle's.
@(test)
port__str__maps_characters_to_uppercase_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, rune_to_uppercase('i'), [3]rune{'I', 0, 0})
	testing.expect_value(t, rune_to_uppercase('1'), [3]rune{'1', 0, 0})
	testing.expect_value(t, rune_to_uppercase('ß'), [3]rune{'S', 'S', 0})
	testing.expect_value(t, rune_to_uppercase('ŉ'), [3]rune{0x2bc, 'N', 0})
	testing.expect_value(t, rune_to_uppercase('ΐ'), [3]rune{0x399, 0x308, 0x301})
	testing.expect_value(t, rune_to_uppercase('ǅ'), [3]rune{'Ǆ', 0, 0})
	testing.expect_value(t, rune_to_uppercase(0x1e922), [3]rune{0x1e900, 0, 0})

	h := hasher_make()
	changed := 0
	for c in rune(0) ..= 0x10ffff {
		if c >= 0xd800 && c <= 0xdfff {
			continue
		}
		upper := rune_to_uppercase(c)
		if upper == {c, 0, 0} {
			continue
		}
		changed += 1
		hasher_write_u32(&h, u32(c))
		for u in upper {
			if u != 0 {
				hasher_write_u32(&h, u32(u))
			}
		}
	}
	testing.expect_value(t, changed, 1580)
	testing.expect_value(t, hasher_finish(&h), 0x4f1cbc91020aad7a)
}

// Every character's lowercase mapping, and what stands around a capital sigma:
// the count of the characters that change, and the hash of
// `string_to_lowercase` of three strings of each character, are the oracle's
// (testdata/README.md).
@(test)
port__str__maps_strings_to_lowercase_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, string_to_lowercase("ÀB\x00c İ", context.temp_allocator), "àb\x00c i\u0307")
	testing.expect_value(
		t,
		string_to_lowercase("ὈΔΥΣΣΕΎΣ ΌΣ. Σ", context.temp_allocator),
		"ὀδυσσεύς ός. σ",
	)
	testing.expect_value(t, string_to_uppercase("Straße\x00 ŉ", context.temp_allocator), "STRASSE\x00 ʼN")

	h := hasher_make()
	changed := 0
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	for c in rune(0) ..= 0x10ffff {
		if c >= 0xd800 && c <= 0xdfff {
			continue
		}
		if rune_to_lowercase(c) != {c, 0, 0} {
			changed += 1
		}
		for around in ([]string{"", "a", "ab"}) {
			strings.builder_reset(&text)
			if around == "" {
				strings.write_rune(&text, c)
				strings.write_rune(&text, 'Σ')
			} else {
				strings.write_byte(&text, around[0])
				if len(around) == 2 {
					strings.write_rune(&text, c)
				}
				strings.write_rune(&text, 'Σ')
				strings.write_rune(&text, c)
				strings.write_string(&text, around[1:])
			}
			lower := string_to_lowercase(strings.to_string(text))
			hasher_write_string(&h, lower)
			delete(lower)
		}
	}
	testing.expect_value(t, changed, 1488)
	testing.expect_value(t, hasher_finish(&h), 0x8618bdca636fd8ee)
}

// The count of the 200,000 random texts that `parse_f64` reads, and the hash of
// the bits, are the oracle's (testdata/README.md).
@(test)
port__str__parses_floats_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		text:  string,
		value: f64,
	}
	infinity := math.inf_f64(1)
	for c in ([]Case{{"5.", 5.0}, {"-.5e1", -5.0}, {"1e400", infinity}, {"1e99999999999999999999", infinity}, {"1e-99999999999999999999", 0.0}, {"+Infinity", infinity}, {"-iNF", -infinity}}) {
		value, ok := parse_f64(c.text)
		testing.expectf(t, ok && value == c.value, "%q: %v %v", c.text, value, ok)
	}
	nan, nan_ok := parse_f64("-NaN")
	testing.expect(t, nan_ok && math.is_nan(nan) && math.sign_bit(nan))
	zero, zero_ok := parse_f64("-0")
	testing.expect(t, zero_ok && zero == 0.0 && math.sign_bit(zero))
	for text in ([]string{"", "+", ".", "e5", "1e", "1e+", " 1", "1 ", "1_0", "0x1", "0h3c00", "nan(1)", "infin", "+-1"}) {
		_, ok := parse_f64(text)
		testing.expectf(t, !ok, "%q", text)
	}

	parsed, hash_ := parse_random_floats(f64, 4)
	testing.expect_value(t, parsed, 174518)
	testing.expect_value(t, hash_, 0x646433baf1e105b8)
}

// How many of 200,000 random texts read as an `F`, with exponents of fewer than
// `exponent_digits` digits, and the `DefaultHasher` of what they read as.
parse_random_floats :: proc($F: typeid, exponent_digits: u64) -> (parsed: int, hash_: u64) {
	write_digits :: proc(self: ^Lcg, b: ^strings.Builder, max_: u64) {
		count := below(self, max_)
		for _ in 0 ..< count {
			strings.write_byte(b, '0' + u8(below(self, 10)))
		}
	}
	h := hasher_make()
	random := Lcg{1}
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	for _ in 0 ..< 200_000 {
		strings.builder_reset(&text)
		signs := [4]string{"", "-", "+", ""}
		strings.write_string(&text, signs[below(&random, 4)])
		write_digits(&random, &text, 24)
		if below(&random, 2) == 0 {
			strings.write_byte(&text, '.')
		}
		write_digits(&random, &text, 24)
		if below(&random, 2) == 0 {
			exponents := [4]string{"e", "E", "e-", "e+"}
			strings.write_string(&text, exponents[below(&random, 4)])
			write_digits(&random, &text, exponent_digits)
		}
		value: F
		ok: bool
		when F == f64 {
			value, ok = parse_f64(strings.to_string(text))
		} else {
			value, ok = parse_f32(strings.to_string(text))
		}
		if !ok {
			hasher_write_u8(&h, 0)
			continue
		}
		parsed += 1
		when F == f64 {
			hasher_write_u64(&h, transmute(u64)value)
		} else {
			hasher_write_u32(&h, transmute(u32)value)
		}
	}
	return parsed, hasher_finish(&h)
}

// The values below, and the hashes of the random ones, are the oracle's
// (testdata/README.md): ties between two f32s in the text, which an f64 read
// first would round twice.
@(test)
port__str__parses_f32s_with_one_rounding :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		text: string,
		bits: u32,
	}
	for c in ([]Case{{"0", 0x0}, {"-0", 0x80000000}, {"5.", 0x40a00000}, {"-.5e1", 0xc0a00000}, {"1e39", 0x7f800000}, {"3.4028235e38", 0x7f7fffff}, {"3.4028235677973366e38", 0x7f7fffff}, {"3.4028236e38", 0x7f800000}, {"1e-46", 0x0}, {"7.006492321624085e-46", 0x0}, {"7.006492321624086e-46", 0x1}, {"1.4e-45", 0x1}, {"16777217", 0x4b800000}, {"16777217.0000000000000000000000001", 0x4b800001}, {"0.1", 0x3dcccccd}, {"inf", 0x7f800000}, {"-NaN", 0xffc00000}, {"1.00000017881393432617187499999", 0x3f800001}, {"1.000000178813934326171875", 0x3f800002}, {"1.00000017881393432617187500001", 0x3f800002}, {"1e99999999999999999999", 0x7f800000}}) {
		value, ok := parse_f32(c.text)
		testing.expectf(t, ok && transmute(u32)value == c.bits, "%q: %x %v", c.text, transmute(u32)value, ok)
	}
	for text in ([]string{"", "+", ".", "1e", " 1", "1_0", "0x1", "0h3f800000"}) {
		_, ok := parse_f32(text)
		testing.expectf(t, !ok, "%q", text)
	}
	parsed, hash_ := parse_random_floats(f32, 3)
	testing.expect_value(t, parsed, 166041)
	testing.expect_value(t, hash_, 0x48103806dffe96ba)
}

// Each of `texts` that `parse_int` reads, as `text=value`.
parse_ints :: proc($T: typeid) -> string {
	texts := []string {
		"0",
		"7",
		"+7",
		"-7",
		"127",
		"128",
		"255",
		"256",
		"-0",
		"-128",
		"-129",
		"",
		"+",
		"-",
		"++1",
		"+-1",
		"1_0",
		"0x1",
		" 7",
		"7 ",
		"007",
		"00000000000000000255",
		"1.0",
		"1e2",
		"\u0663",
		"18446744073709551615",
		"18446744073709551616",
		"-9223372036854775808",
		"-9223372036854775809",
		"9223372036854775807",
		"9223372036854775808",
	}
	b := strings.builder_make(context.temp_allocator)
	for text in texts {
		if value, ok := parse_int(T, text); ok {
			fmt.sbprintf(&b, "%s=%d ", text, value)
		} else if value != 0 {
			fmt.sbprintf(&b, "%s failed with %d ", text, value)
		}
	}
	return strings.trim_suffix(strings.to_string(b), " ")
}

// What the oracle reads from these texts (testdata/README.md).
@(test)
port__str__parses_integers_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, parse_ints(u8), "0=0 7=7 +7=7 127=127 128=128 255=255 007=7 00000000000000000255=255")
	testing.expect_value(t, parse_ints(i8), "0=0 7=7 +7=7 -7=-7 127=127 -0=0 -128=-128 007=7")
	U64 :: "0=0 7=7 +7=7 127=127 128=128 255=255 256=256 007=7 00000000000000000255=255 18446744073709551615=18446744073709551615 9223372036854775807=9223372036854775807 9223372036854775808=9223372036854775808"
	testing.expect_value(t, parse_ints(u64), U64)
	testing.expect_value(t, parse_ints(uint), U64)
	testing.expect_value(
		t,
		parse_ints(i64),
		"0=0 7=7 +7=7 -7=-7 127=127 128=128 255=255 256=256 -0=0 -128=-128 -129=-129 007=7 00000000000000000255=255 -9223372036854775808=-9223372036854775808 9223372036854775807=9223372036854775807",
	)

	Radix_Case :: struct {
		text:  string,
		radix: int,
		u:     Maybe(u8),
		i:     Maybe(i32),
	}
	for c in ([]Radix_Case{{"ff", 16, 255, 255}, {"FF", 16, 255, 255}, {"+fF", 16, 255, 255}, {"0xff", 16, nil, nil}, {"g", 16, nil, nil}, {"100", 16, nil, 256}, {"-f", 16, nil, -15}, {"z", 36, 35, 35}, {"12", 2, nil, nil}}) {
		u, u_ok := parse_int_radix(u8, c.text, c.radix)
		testing.expectf(t, u_ok == (c.u != nil) && u == (c.u.? or_else 0), "%q in base %d: %d", c.text, c.radix, u)
		i, i_ok := parse_int_radix(i32, c.text, c.radix)
		testing.expectf(t, i_ok == (c.i != nil) && i == (c.i.? or_else 0), "%q in base %d: %d", c.text, c.radix, i)
	}
}

// How many of 100,000 random texts, with digits below `letters`, read as a `T`
// in base `radix`, and the `DefaultHasher` of what they read as.
parse_random_ints :: proc($T: typeid, radix: int, letters: u64, seed: u64) -> (parsed: int, hash_: u64) {
	h := hasher_make()
	random := Lcg{seed}
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	for _ in 0 ..< 100_000 {
		strings.builder_reset(&text)
		signs := [8]string{"", "", "", "", "+", "-", " ", "_"}
		strings.write_string(&text, signs[below(&random, 8)])
		count := below(&random, 24)
		for _ in 0 ..< count {
			digit := u8(below(&random, letters))
			upper := below(&random, 2) == 0
			strings.write_byte(&text, '0' + digit if digit < 10 else ('A' if upper else 'a') + digit - 10)
		}
		s := strings.to_string(text)
		s = s[:min(len(s), 1 + int(below(&random, 24)))]
		if value, ok := parse_int_radix(T, s, radix); ok {
			parsed += 1
			hasher_write_u64(&h, u64(value))
		} else {
			hasher_write_u8(&h, 0)
		}
	}
	return parsed, hasher_finish(&h)
}

@(test)
port__str__parses_random_integers_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(
		t: ^testing.T,
		$T: typeid,
		radix: int,
		letters: u64,
		seed: u64,
		parsed: int,
		hash_: u64,
	) where intrinsics.type_is_integer(T) {
		actual_parsed, actual_hash := parse_random_ints(T, radix, letters, seed)
		testing.expectf(
			t,
			actual_parsed == parsed && actual_hash == hash_,
			"%v in base %d: %d %x",
			typeid_of(T),
			radix,
			actual_parsed,
			actual_hash,
		)
	}
	check(t, u8, 10, 10, 1, 11157, 0x9406ac8481a2c6b7)
	check(t, i8, 10, 10, 2, 12540, 0x33e78b168204d09c)
	check(t, u32, 10, 10, 3, 38118, 0xcee60d8b1ad5f48)
	check(t, i64, 10, 10, 4, 68504, 0x58d287a489b92ec3)
	check(t, u64, 10, 10, 5, 57578, 0x52ac24303514ff71)
	check(t, u32, 16, 17, 6, 26542, 0x71f1f21ac1751c7d)
	check(t, i64, 16, 17, 7, 42674, 0xace7111376b74ece)
}

@(test)
port__str__compares_and_lowercases_only_ascii_letters :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		a, b:  string,
		equal: bool,
	}
	for c in ([]Case{{"", "", true}, {"a", "", false}, {"Content-Type", "content-type", true}, {"ABCxyz", "abcXYZ", true}, {"K", "\u212a", false}, {"k", "\u212a", false}, {"s", "\u017f", false}, {"É", "é", false}, {"é", "é", true}, {"éA", "éa", true}, {"[", "{", false}, {"@", "`", false}, {"a", "b", false}, {"ab", "a", false}, {"\x00", " ", false}, {"0", "P", false}}) {
		testing.expectf(t, eq_ignore_ascii_case(c.a, c.b) == c.equal, "%q and %q", c.a, c.b)
		testing.expectf(t, eq_ignore_ascii_case(c.b, c.a) == c.equal, "%q and %q", c.b, c.a)
	}
	// Of all pairs of bytes, each byte with itself and the 26 letters with their
	// other case, in both orders.
	equal := 0
	for a in 0 ..< 256 {
		for b in 0 ..< 256 {
			x, y := [1]u8{u8(a)}, [1]u8{u8(b)}
			if eq_ignore_ascii_case(string(x[:]), string(y[:])) {
				equal += 1
				low, high := min(a, b), max(a, b)
				testing.expect(t, low == high || (low >= 'A' && low <= 'Z' && high == low + 32))
			}
		}
	}
	testing.expect_value(t, equal, 308)
	testing.expect_value(t, to_ascii_lowercase("ÀBC-xyzΣ[\x00Z", context.temp_allocator), "Àbc-xyzΣ[\x00z")

	letters, digits, alphanumeric := 0, 0, 0
	for b in 0 ..< 256 {
		c := u8(b)
		letters += int(is_ascii_alphabetic(c))
		digits += int(is_ascii_digit(c))
		alphanumeric += int(is_ascii_alphanumeric(c))
		testing.expect_value(t, is_ascii_alphabetic(rune(b)), is_ascii_alphabetic(c))
		testing.expect_value(t, is_ascii_digit(rune(b)), is_ascii_digit(c))
		testing.expect_value(t, is_ascii_alphanumeric(rune(b)), is_ascii_alphanumeric(c))
	}
	testing.expect_value(t, letters, 52)
	testing.expect_value(t, digits, 10)
	testing.expect_value(t, alphanumeric, 62)
	testing.expect(t, !is_ascii_alphabetic(rune('é')) && !is_ascii_digit('\u0663'))
}

@(test)
port__str__finds_characters_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [?]bool{true, true, false, true, false, false, true, false, false}
	for boundary, i in expected {
		testing.expectf(t, is_char_boundary("aé€", i) == boundary, "%d", i)
	}
	testing.expect(t, !is_char_boundary("aé€", -1))
	expected_wide := [?]bool{true, false, false, false, true, false}
	for boundary, i in expected_wide {
		testing.expectf(t, is_char_boundary("𝄞", i) == boundary, "%d", i)
	}
	testing.expect(t, is_char_boundary("", 0) && !is_char_boundary("", 1))
	for value in ([]u32{0, 0x41, 0xd7ff, 0xe000, 0x10ffff}) {
		c, ok := rune_from_u32(value)
		testing.expectf(t, ok && c == rune(value), "%x", value)
	}
	for value in ([]u32{0xd800, 0xdfff, 0x110000, max(u32)}) {
		c, ok := rune_from_u32(value)
		testing.expectf(t, !ok && c == 0, "%x", value)
	}
}

@(test)
port__str__trims_and_strips_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	for c in ([][3]string{{"", "", ""}, {"   ", "", ""}, {" a b ", "a b ", " a b"}, {"\t\u00a0x\u3000\n", "x\u3000\n", "\t\u00a0x"}, {"\ufeffx\ufeff", "\ufeffx\ufeff", "\ufeffx\ufeff"}, {"\u200bx\u200b", "\u200bx\u200b", "\u200bx\u200b"}, {"\u0085x\u2028", "x\u2028", "\u0085x"}, {"é ", "é ", "é"}}) {
		testing.expect_value(t, trim_start(c[0]), c[1])
		testing.expect_value(t, trim_end(c[0]), c[2])
	}
	for c in ([][4]string{{"././a", "./", "a", "././a"}, {"a", "./", "a", "a"}, {"././", "./", "", ""}, {"aaa", "aa", "a", "a"}, {"0.5000", "0", ".5000", "0.5"}, {"éxé", "é", "xé", "éx"}, {"abc", "", "abc", "abc"}, {"", "a", "", ""}, {"...", ".", "", ""}}) {
		testing.expect_value(t, trim_start_matches(c[0], c[1]), c[2])
		testing.expect_value(t, trim_end_matches(c[0], c[1]), c[3])
	}

	Strip_Case :: struct {
		s, pattern:     string,
		prefix, suffix: Maybe(string),
	}
	for c in ([]Strip_Case{{"abab", "ab", "ab", "ab"}, {"abab", "b", nil, "aba"}, {"abab", "", "abab", "abab"}, {"", "a", nil, nil}, {"", "", "", ""}, {"ab", "ab", "", ""}, {"a", "ab", nil, nil}}) {
		rest, ok := strip_prefix(c.s, c.pattern)
		testing.expect_value(t, ok, c.prefix != nil)
		testing.expect_value(t, rest, c.prefix.? or_else c.s)
		rest, ok = strip_suffix(c.s, c.pattern)
		testing.expect_value(t, ok, c.suffix != nil)
		testing.expect_value(t, rest, c.suffix.? or_else c.s)
	}
}

@(test)
port__str__splits_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	Once_Case :: struct {
		s, separator: string,
		ok:           bool,
		first, last:  [2]string,
	}
	for c in ([]Once_Case{{"a=b=c", "=", true, {"a", "b=c"}, {"a=b", "c"}}, {"abc", "=", false, {"abc", ""}, {"abc", ""}}, {"", "=", false, {"", ""}, {"", ""}}, {"=", "=", true, {"", ""}, {"", ""}}, {"a://b://c", "://", true, {"a", "b://c"}, {"a://b", "c"}}, {"abc", "", true, {"", "abc"}, {"abc", ""}}, {"aaa", "aa", true, {"", "a"}, {"a", ""}}, {"", "", true, {"", ""}, {"", ""}}}) {
		before, after, ok := split_once(c.s, c.separator)
		testing.expectf(t, ok == c.ok && [2]string{before, after} == c.first, "%q at %q", c.s, c.separator)
		before, after, ok = rsplit_once(c.s, c.separator)
		testing.expectf(t, ok == c.ok && [2]string{before, after} == c.last, "%q at the last %q", c.s, c.separator)
	}

	Items_Case :: struct {
		s:     string,
		items: []string,
	}
	for c in ([]Items_Case{{"", {}}, {"\n", {""}}, {"a", {"a"}}, {"a\n", {"a"}}, {"a\n\n", {"a", ""}}, {"\na", {"", "a"}}, {"a\r\nb\r", {"a", "b\r"}}, {"a\r\r\nb", {"a\r", "b"}}, {"\r\n", {""}}, {"\r", {"\r"}}, {"a\rb\nc", {"a\rb", "c"}}}) {
		items := make([dynamic]string, context.temp_allocator)
		rest := c.s
		for line in lines_next(&rest) {
			append(&items, line)
		}
		testing.expectf(t, slice.equal(items[:], c.items), "%q: %q", c.s, items[:])
	}
	for c in ([]Items_Case{{"", {}}, {"  ", {}}, {"a", {"a"}}, {" a  b\u3000c\u0085", {"a", "b", "c"}}, {"a\u200bb\ufeffc d", {"a\u200bb\ufeffc", "d"}}}) {
		items := make([dynamic]string, context.temp_allocator)
		rest := c.s
		for word in split_whitespace_next(&rest) {
			append(&items, word)
		}
		testing.expectf(t, slice.equal(items[:], c.items), "%q: %q", c.s, items[:])
	}
}
