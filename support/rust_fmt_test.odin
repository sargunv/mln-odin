#+test
#+private file
package mln_support

import "base:intrinsics"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import "mln:support/testkit"

// The corpus is rebuilt bit for bit from its seeds (testdata/README.md); the
// golden files hold the oracle's text for samples and FNV-1a-64 hashes of it
// for blocks of the corpus.

BLOCK :: 4096

// The golden file's lines, split at tabs, in temp memory.
golden_lines :: proc(t: ^testing.T, name: string) -> (lines: [][]string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	list := make([dynamic][]string, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		append(&list, strings.split(line, "\t", context.temp_allocator))
	}
	return list[:], true
}

display :: proc(x: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_rust_display_f64(&b, x)
	return strings.to_string(b)
}

display32 :: proc(x: f32) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_rust_display_f32(&b, x)
	return strings.to_string(b)
}

debug :: proc(x: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_rust_debug_f64(&b, x)
	return strings.to_string(b)
}

debug32 :: proc(x: f32) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_rust_debug_f32(&b, x)
	return strings.to_string(b)
}

debug_str :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_rust_debug_str(&b, s)
	return strings.to_string(b)
}

// The `pow10` rows of one type: the bits of `1e{k}`.
golden_pow10 :: proc(lines: [][]string, ty: string, $U: typeid) -> []U {
	out := make([dynamic]U, context.temp_allocator)
	for f in lines {
		if f[0] == "pow10" && f[1] == ty {
			bits, _ := strconv.parse_u64(f[3], 16)
			append(&out, U(bits))
		}
	}
	return out[:]
}

corpus_f64 :: proc(cat: string, pow10: []u64) -> []f64 {
	v := make([dynamic]f64, context.temp_allocator)
	fb :: proc(b: u64) -> f64 {return transmute(f64)b}
	switch cat {
	case "pow2":
		for e in -1074 ..= 1023 {
			b := u64(1) << u64(e + 1074) if e < -1022 else u64(e + 1023) << 52
			append(&v, fb(b), fb(b - 1), fb(b + 1), -fb(b))
		}
	case "pow10":
		for b in pow10 {
			append(&v, fb(b), fb(b - 1), fb(b + 1))
		}
	case "random_bits":
		r := Rng{0x5EED_0001}
		for _ in 0 ..< 100_000 {
			append(&v, fb(rng_next(&r)))
		}
	case "decimal":
		r := Rng{0x5EED_0002}
		p10: [23]f64
		p10[0] = 1
		for k in 1 ..< 23 {
			p10[k] = p10[k - 1] * 10
		}
		for _ in 0 ..< 50_000 {
			d := 1 + rng_below(&r, 17)
			limit := u64(1)
			for _ in 0 ..< d {
				limit *= 10
			}
			m := max(rng_below(&r, limit), 1)
			k := rng_below(&r, 23)
			mul := rng_below(&r, 2) == 1
			append(&v, f64(m) * p10[k] if mul else f64(m) / p10[k])
		}
	case "threshold":
		tenth_thousandth := f64(1) / runtime_f64(1e4)
		hundred_thousandth := f64(1) / runtime_f64(1e5)
		bases := [?]f64{tenth_thousandth, 1e16, 1e21, hundred_thousandth, 1e15}
		for base in bases {
			for i in -500 ..= 500 {
				append(&v, fb(u64(i64(transmute(u64)base) + i64(i))))
			}
		}
	case "integers":
		r := Rng{0x5EED_0003}
		for i in -500 ..= 500 {
			append(&v, f64(u64(i64(1) << 53 + i64(i))))
		}
		for _ in 0 ..< 5000 {
			append(&v, f64(rng_next(&r)))
		}
		for _ in 0 ..< 5000 {
			x := i64(rng_next(&r))
			s := rng_below(&r, 64)
			append(&v, f64(x >> s))
		}
	}
	return v[:]
}

corpus_f32 :: proc(cat: string, pow10: []u32) -> []f32 {
	v := make([dynamic]f32, context.temp_allocator)
	fb :: proc(b: u32) -> f32 {return transmute(f32)b}
	switch cat {
	case "pow2":
		for e in -149 ..= 127 {
			b := u32(1) << u32(e + 149) if e < -126 else u32(e + 127) << 23
			append(&v, fb(b), fb(b - 1), fb(b + 1), -fb(b))
		}
	case "pow10":
		for b in pow10 {
			append(&v, fb(b), fb(b - 1), fb(b + 1))
		}
	case "random_bits":
		r := Rng{0x5EED_0011}
		for _ in 0 ..< 50_000 {
			append(&v, fb(u32(rng_next(&r) >> 32)))
		}
	case "decimal":
		r := Rng{0x5EED_0012}
		p10: [11]f32
		p10[0] = 1
		for k in 1 ..< 11 {
			p10[k] = p10[k - 1] * 10
		}
		for _ in 0 ..< 20_000 {
			d := 1 + rng_below(&r, 9)
			limit := u64(1)
			for _ in 0 ..< d {
				limit *= 10
			}
			m := max(rng_below(&r, limit), 1)
			k := rng_below(&r, 11)
			mul := rng_below(&r, 2) == 1
			append(&v, f32(m) * p10[k] if mul else f32(m) / p10[k])
		}
	case "threshold":
		tenth_thousandth := f32(1) / f32(runtime_f64(1e4))
		hundred_thousandth := f32(1) / f32(runtime_f64(1e5))
		bases := [?]f32{tenth_thousandth, f32(1e16), hundred_thousandth}
		for base in bases {
			for i in -500 ..= 500 {
				append(&v, fb(u32(i64(transmute(u32)base) + i64(i))))
			}
		}
	case "integers":
		r := Rng{0x5EED_0013}
		for i in -500 ..= 500 {
			append(&v, f32(u32(i64(1) << 24 + i64(i))))
		}
		for _ in 0 ..< 3000 {
			append(&v, f32(u32(rng_next(&r) >> 32)))
		}
		for _ in 0 ..< 3000 {
			x := i32(u32(rng_next(&r) & 0xffff_ffff))
			s := rng_below(&r, 32)
			append(&v, f32(x >> s))
		}
	}
	return v[:]
}

// A float that the optimizer cannot fold.
runtime_f64 :: proc(x: f64) -> f64 {
	x := x
	return intrinsics.volatile_load(&x)
}

// Feeds `{}` and `{:?}` of `x` into the two hashes, through one builder.
hash_texts :: proc(b: ^strings.Builder, x: $F, display_hash, debug_hash: ^u64) {
	strings.builder_reset(b)
	when F == f64 {
		write_rust_display_f64(b, x)
	} else {
		write_rust_display_f32(b, x)
	}
	fnv_line(display_hash, strings.to_string(b^))
	strings.builder_reset(b)
	when F == f64 {
		write_rust_debug_f64(b, x)
	} else {
		write_rust_debug_f32(b, x)
	}
	fnv_line(debug_hash, strings.to_string(b^))
}

categories := [?]string{"pow2", "pow10", "random_bits", "decimal", "threshold", "integers"}

// Display and Debug text of the f64 and f32 samples, spelled out in the golden
// file.
@(test)
port__rust_fmt__float_samples_print_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := golden_lines(t, "rust_fmt_floats.golden")
	if !ok {
		return
	}
	samples := 0
	for f in lines {
		if f[0] != "sample" {
			continue
		}
		bits, _ := strconv.parse_u64(f[2], 16)
		if f[1] == "f64" {
			x := transmute(f64)bits
			testing.expectf(t, display(x) == f[3], "Display of %s: %q, Rust %q", f[2], display(x), f[3])
			testing.expectf(t, debug(x) == f[4], "Debug of %s: %q, Rust %q", f[2], debug(x), f[4])
		} else {
			x := transmute(f32)u32(bits)
			testing.expectf(t, display32(x) == f[3], "Display of f32 %s: %q, Rust %q", f[2], display32(x), f[3])
			testing.expectf(t, debug32(x) == f[4], "Debug of f32 %s: %q, Rust %q", f[2], debug32(x), f[4])
		}
		samples += 1
	}
	testing.expect(t, samples > 80)
}

// Display and Debug text of 257K floats: powers of two and ten and their
// neighbours, random bit patterns (subnormals, NaN payloads, infinities), short
// decimals, values around Debug's 1e-4 and 1e16 switch, and integers.
@(test)
port__rust_fmt__float_corpus_prints_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := golden_lines(t, "rust_fmt_floats.golden")
	if !ok {
		return
	}
	pow10_f64 := golden_pow10(lines, "f64", u64)
	pow10_f32 := golden_pow10(lines, "f32", u32)
	values := 0
	blocks := 0
	b := strings.builder_make(context.temp_allocator)
	for cat in categories {
		v64 := corpus_f64(cat, pow10_f64)
		v32 := corpus_f32(cat, pow10_f32)
		for f in lines {
			if f[0] != "block" || f[2] != cat {
				continue
			}
			index, _ := strconv.parse_int(f[3])
			count, _ := strconv.parse_int(f[4])
			want_display, _ := strconv.parse_u64(f[5], 16)
			want_debug, _ := strconv.parse_u64(f[6], 16)
			got_display, got_debug := FNV_OFFSET, FNV_OFFSET
			n := 0
			if f[1] == "f64" {
				chunk := v64[min(index * BLOCK, len(v64)):min((index + 1) * BLOCK, len(v64))]
				for x in chunk {
					hash_texts(&b, x, &got_display, &got_debug)
				}
				n = len(chunk)
			} else {
				chunk := v32[min(index * BLOCK, len(v32)):min((index + 1) * BLOCK, len(v32))]
				for x in chunk {
					hash_texts(&b, x, &got_display, &got_debug)
				}
				n = len(chunk)
			}
			testing.expectf(t, n == count, "%s %s block %d: %d values, Rust %d", f[1], cat, index, n, count)
			testing.expectf(
				t,
				got_display == want_display,
				"%s %s block %d: Display differs from Rust (dump it with the oracle's dump-float)",
				f[1],
				cat,
				index,
			)
			testing.expectf(
				t,
				got_debug == want_debug,
				"%s %s block %d: Debug differs from Rust (dump it with the oracle's dump-float)",
				f[1],
				cat,
				index,
			)
			values += n
			blocks += 1
		}
	}
	testing.expectf(t, values >= 200_000, "only %d values checked", values)
	testing.expect(t, blocks > 60)
}

// Debug text of every character, alone in a string: printable ones as
// themselves, the six backslash escapes, and `\u{hex}` for the rest.
@(test)
port__rust_fmt__every_char_escapes_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := golden_lines(t, "rust_fmt_strings.golden")
	if !ok {
		return
	}
	Escape :: struct {
		first, last: rune,
		text:        string, // the backslash escape; "" for `\u{hex}`
	}
	escapes := make([dynamic]Escape, context.temp_allocator)
	for f in lines {
		if f[0] != "escape" {
			continue
		}
		first, _ := strconv.parse_u64(f[1], 16)
		last, _ := strconv.parse_u64(f[2], 16)
		append(&escapes, Escape{rune(first), rune(last), f[4] if f[3] == "b" else ""})
	}
	testing.expect(t, len(escapes) > 500)

	next := 0
	mismatches := 0
	got := strings.builder_make(context.temp_allocator)
	want := strings.builder_make(context.temp_allocator)
	for c in rune(0) ..= 0x10ffff {
		if c >= 0xd800 && c <= 0xdfff {
			continue
		}
		for next < len(escapes) && escapes[next].last < c {
			next += 1
		}
		strings.builder_reset(&want)
		strings.write_byte(&want, '"')
		if next < len(escapes) && escapes[next].first <= c {
			if escapes[next].text != "" {
				strings.write_string(&want, escapes[next].text)
			} else {
				strings.write_string(&want, `\u{`)
				strings.write_u64(&want, u64(c), 16)
				strings.write_byte(&want, '}')
			}
		} else {
			strings.write_rune(&want, c)
		}
		strings.write_byte(&want, '"')

		strings.builder_reset(&got)
		buf, n := utf8.encode_rune(c)
		write_rust_debug_str(&got, string(buf[:n]))
		if strings.to_string(got) != strings.to_string(want) {
			mismatches += 1
			if mismatches <= 10 {
				testing.expectf(t, false, "U+%04X: %q, Rust %q", c, strings.to_string(got), strings.to_string(want))
			}
		}
	}
	testing.expectf(t, mismatches == 0, "%d chars print differently from Rust", mismatches)
}

// Debug text of every character as a rune: the escapes are those of a string
// but for the quotes, so the golden file's `escape` lines hold for it with `'`
// and `"` swapped.
@(test)
port__rust_fmt__every_char_debug_prints_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := golden_lines(t, "rust_fmt_strings.golden")
	if !ok {
		return
	}
	Escape :: struct {
		first, last: rune,
		text:        string, // the backslash escape; "" for `\u{hex}`
	}
	escapes := make([dynamic]Escape, context.temp_allocator)
	for f in lines {
		if f[0] != "escape" {
			continue
		}
		first, _ := strconv.parse_u64(f[1], 16)
		last, _ := strconv.parse_u64(f[2], 16)
		append(&escapes, Escape{rune(first), rune(last), f[4] if f[3] == "b" else ""})
	}
	testing.expect(t, len(escapes) > 500)

	next := 0
	mismatches := 0
	got := strings.builder_make(context.temp_allocator)
	want := strings.builder_make(context.temp_allocator)
	for c in rune(0) ..= 0x10ffff {
		if c >= 0xd800 && c <= 0xdfff {
			continue
		}
		for next < len(escapes) && escapes[next].last < c {
			next += 1
		}
		strings.builder_reset(&want)
		strings.write_byte(&want, '\'')
		switch {
		case c == '"':
			strings.write_byte(&want, '"')
		case c == '\'':
			strings.write_string(&want, `\'`)
		case next < len(escapes) && escapes[next].first <= c:
			if escapes[next].text != "" {
				strings.write_string(&want, escapes[next].text)
			} else {
				strings.write_string(&want, `\u{`)
				strings.write_u64(&want, u64(c), 16)
				strings.write_byte(&want, '}')
			}
		case:
			strings.write_rune(&want, c)
		}
		strings.write_byte(&want, '\'')

		strings.builder_reset(&got)
		write_rust_debug_rune(&got, c)
		if strings.to_string(got) != strings.to_string(want) {
			mismatches += 1
			if mismatches <= 10 {
				testing.expectf(t, false, "U+%04X: %q, Rust %q", c, strings.to_string(got), strings.to_string(want))
			}
		}
	}
	testing.expectf(t, mismatches == 0, "%d chars print differently from Rust", mismatches)
}

ESCAPES := [?]u32{0x22, 0x5c, 0x0a, 0x0d, 0x09, 0x00, 0x01, 0x1f, 0x7f, 0x27, 0x7e}

random_char :: proc(r: ^Rng) -> rune {
	roll := rng_below(r, 100)
	c: u32
	switch {
	case roll < 40:
		c = 0x20 + u32(rng_below(r, 95))
	case roll < 55:
		c = ESCAPES[rng_below(r, len(ESCAPES))]
	case roll < 70:
		c = 0x80 + u32(rng_below(r, 0x800 - 0x80))
	case roll < 85:
		c = 0x800 + u32(rng_below(r, 0x10000 - 0x800))
		if c >= 0xd800 && c <= 0xdfff {
			c -= 0x800
		}
	case:
		c = 0x10000 + u32(rng_below(r, 0x110000 - 0x10000))
	}
	return rune(c)
}

// Debug text of 5000 random strings mixing printable ASCII, escapes and
// characters from every plane, and of the spelled-out samples.
@(test)
port__rust_fmt__strings_print_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := golden_lines(t, "rust_fmt_strings.golden")
	if !ok {
		return
	}
	r := Rng{0x5EED_0021}
	hash := FNV_OFFSET
	s := strings.builder_make(context.temp_allocator)
	out := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 5000 {
		strings.builder_reset(&s)
		n := rng_below(&r, 41)
		for _ in 0 ..< n {
			strings.write_rune(&s, random_char(&r))
		}
		strings.builder_reset(&out)
		write_rust_debug_str(&out, strings.to_string(s))
		fnv_line(&hash, strings.to_string(out))
	}
	samples := 0
	for f in lines {
		switch f[0] {
		case "mixed":
			want, _ := strconv.parse_u64(f[2], 16)
			testing.expect_value(t, f[1], "5000")
			testing.expectf(t, hash == want, "the random strings print differently from Rust")
		case "sample":
			strings.builder_reset(&s)
			if f[1] != "" {
				for cp in strings.split(f[1], ",", context.temp_allocator) {
					c, _ := strconv.parse_u64(cp, 16)
					strings.write_rune(&s, rune(c))
				}
			}
			testing.expectf(
				t,
				debug_str(strings.to_string(s)) == f[2],
				"%q: %q, Rust %q",
				strings.to_string(s),
				debug_str(strings.to_string(s)),
				f[2],
			)
			samples += 1
		}
	}
	testing.expect(t, samples > 20)
}

// A few of the above, readable (rustc 1.99.1's text).
@(test)
port__rust_fmt__examples_print_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, display(1e21), "1000000000000000000000")
	testing.expect_value(t, display(1.5e-7), "0.00000015")
	testing.expect_value(t, display(1.0), "1")
	testing.expect_value(t, display(-0.0), "-0")
	tenth := runtime_f64(0.1) // a runtime value: constants fold exactly
	testing.expect_value(t, display(tenth + 0.2), "0.30000000000000004")
	testing.expect_value(t, display(math.inf_f64(-1)), "-inf")
	testing.expect_value(t, display(math.nan_f64()), "NaN")
	testing.expect_value(t, debug(1.0), "1.0")
	testing.expect_value(t, debug(0.0), "0.0")
	testing.expect_value(t, debug(-2.5), "-2.5")
	testing.expect_value(t, debug(1e16), "1e16")
	testing.expect_value(t, debug(1.5e-7), "1.5e-7")
	testing.expect_value(t, debug(0.0001), "0.0001")
	testing.expect_value(t, debug(123456789012345680.0), "1.2345678901234568e17")
	testing.expect_value(t, display32(0.1), "0.1")
	testing.expect_value(t, debug32(1e-4), "0.0001")
	testing.expect_value(t, debug32(16777216), "16777216.0")

	testing.expect_value(t, debug_str("a\"b\\\n\x01"), `"a\"b\\\n\u{1}"`)
	testing.expect_value(t, debug_str("it's é\u0301"), `"it's é\u{301}"`)
	testing.expect_value(t, debug_str("\xff"), "\"\uFFFD\"")

	// rustc 1.99.1's `{:?}` of these chars, in order.
	chars := []rune{'\'', '"', 'a', '\n', 0x301, 0, 0x7f, 'é', 0x200b, 0x10ffff, '\\', ' ', 0xe000, 0x1f600}
	rust := `'\'' '"' 'a' '\n' '\u{301}' '\0' '\u{7f}' 'é' '\u{200b}' '\u{10ffff}' '\\' ' ' '\u{e000}' '😀' `
	runes := strings.builder_make(context.temp_allocator)
	for c in chars {
		write_rust_debug_rune(&runes, c)
		strings.write_byte(&runes, ' ')
	}
	testing.expect_value(t, strings.to_string(runes), rust)
	strings.builder_reset(&runes)
	write_rust_debug_rune(&runes, 0xd800) // a surrogate: U+FFFD
	testing.expect_value(t, strings.to_string(runes), "'\uFFFD'")

	b := strings.builder_make(context.temp_allocator)
	write_rust_debug_maybe(&b, Maybe(f64)(2), write_rust_debug_f64)
	strings.write_string(&b, ", ")
	write_rust_debug_maybe(&b, Maybe(f64){}, write_rust_debug_f64)
	strings.write_string(&b, ", ")
	write_rust_debug_maybe(&b, Maybe(string)("x"), write_rust_debug_str)
	testing.expect_value(t, strings.to_string(b), `Some(2.0), None, Some("x")`)
}

// rustc 1.99.1's `{:?}` of these durations.
@(test)
port__rust_fmt__a_duration_prints_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := []struct {
		nanoseconds: time.Duration,
		expected:    string,
	} {
		{0, "0ns"},
		{1, "1ns"},
		{999, "999ns"},
		{1_000, "1µs"},
		{1_050, "1.05µs"},
		{999_999, "999.999µs"},
		{1_000_000, "1ms"},
		{1_000_001, "1.000001ms"},
		{300_000_000, "300ms"},
		{1_000_000_000, "1s"},
		{1_000_000_001, "1.000000001s"},
		{1_500_000_000, "1.5s"},
		{90_000_000_000, "90s"},
		{max(time.Duration), "9223372036.854775807s"},
	}
	for c in cases {
		b := strings.builder_make(context.temp_allocator)
		write_rust_debug_duration(&b, c.nanoseconds)
		testing.expect_value(t, strings.to_string(b), c.expected)
	}
}
