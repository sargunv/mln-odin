#+test
#+private file
package mln_third_party_font_types

import "core:encoding/hex"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// The text `format` writes for `x`, in temp memory.
text :: proc(format: $P, x: $T) -> string {
	b := strings.builder_make(context.temp_allocator)
	format(&b, x)
	return strings.to_string(b)
}

// ---- fixed ----

@(test)
port__fixed__tests__f2dot14_floats :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Examples from https://docs.microsoft.com/en-us/typography/opentype/spec/otff#data-types
	testing.expect_value(t, F2_Dot14(0x7fff), f2_dot14_from_f32(1.999939))
	testing.expect_value(t, F2_Dot14(0x7000), f2_dot14_from_f32(1.75))
	testing.expect_value(t, F2_Dot14(0x0001), f2_dot14_from_f32(0.0000610356))
	testing.expect_value(t, F2_Dot14(0x0000), f2_dot14_from_f32(0.0))
	testing.expect_value(t, F2_Dot14(-1), f2_dot14_from_f32(-0.000061)) // 0xffff
	testing.expect_value(t, F2_Dot14(min(i16)), f2_dot14_from_f32(-2.0)) // 0x8000
}

@(test)
port__fixed__tests__roundtrip_f2dot14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	for i in i32(min(i16)) ..= i32(max(i16)) {
		val := F2_Dot14(i)
		testing.expect_value(t, val, f2_dot14_from_f32(f2_dot14_to_f32(val)))
	}
}

@(test)
port__fixed__tests__round_f2dot14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, f2_dot14_round(F2_Dot14(0x7000)), f2_dot14_from_f32(-2.0))
	testing.expect_value(t, f2_dot14_round(F2_Dot14(0x1F00)), f2_dot14_from_f32(0.0))
	testing.expect_value(t, f2_dot14_round(F2_Dot14(0x2000)), f2_dot14_from_f32(1.0))
}

@(test)
port__fixed__tests__round_fixed :: proc(t: ^testing.T) {
	testkit.begin(t)
	//TODO: make good test cases
	testing.expect_value(t, fixed_round(Fixed(0x0001_7FFE)), Fixed(0x0001_0000))
	testing.expect_value(t, fixed_round(Fixed(0x0001_7FFF)), Fixed(0x0001_0000))
	testing.expect_value(t, fixed_round(Fixed(0x0001_8000)), Fixed(0x0002_0000))
}

@(test)
port__fixed__tests__fixed_floats :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, Fixed(0x7fff_0000), fixed_from_f64(32767.))
	testing.expect_value(t, Fixed(0x7000_0001), fixed_from_f64(28672.00001525879))
	testing.expect_value(t, Fixed(0x0001_0000), fixed_from_f64(1.0))
	testing.expect_value(t, Fixed(0x0000_0000), fixed_from_f64(0.0))
	testing.expect_value(t, Fixed(i32(transmute(i32be)[4]u8{0xff, 0xff, 0xff, 0xff})), fixed_from_f64(-0.000015259))
	testing.expect_value(t, Fixed(0x7fff_ffff), fixed_from_f64(32768.0))
}

// The conversion doesn't call `math.round`: this makes sure that it rounds the
// same way.
@(test)
port__fixed__tests__fixed_floats_rounding :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_round_intrinsic :: proc(x: f64) -> Fixed {
		return Fixed(saturating_cast(i32, math.round(x * 65536.0)))
	}
	// These particular values were tripping up tests
	inputs := [?]f64{0.05, 0.6, 0.2, 0.4, 0.67755}
	for input in inputs {
		testing.expect_value(t, fixed_from_f64(input), with_round_intrinsic(input))
		// Test negated values as well for good measure
		testing.expect_value(t, fixed_from_f64(-input), with_round_intrinsic(-input))
	}
}

@(test)
port__fixed__tests__fixed_to_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, fixed_to_i32(fixed_from_f64(1.0)), 1)
	testing.expect_value(t, fixed_to_i32(fixed_from_f64(1.5)), 2)
	testing.expect_value(t, f26_dot6_to_i32(f26_dot6_from_f64(1.0)), 1)
	testing.expect_value(t, f26_dot6_to_i32(f26_dot6_from_f64(1.5)), 2)
}

@(test)
port__fixed__tests__fixed_from_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, i32(fixed_from_i32(1000)), 1000 << 16)
	testing.expect_value(t, i32(f26_dot6_from_i32(1000)), 1000 << 6)
}

@(test)
port__fixed__tests__fixed_to_f26dot6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, fixed_to_f26dot6(fixed_from_f64(42.5)), f26_dot6_from_f64(42.5))
}

@(test)
port__fixed__tests__fixed_muldiv :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, fixed_mul(fixed_from_f64(0.5), fixed_from_f64(2.0)), fixed_from_f64(1.0))
	testing.expect_value(t, fixed_div(fixed_from_f64(0.5), fixed_from_f64(2.0)), fixed_from_f64(0.25))
}

// OSS Fuzz caught panic with overflow in fixed point division.
// See <https://oss-fuzz.com/testcase-detail/5666843647082496> and
// <https://issues.oss-fuzz.com/issues/443104630>
@(test)
port__fixed__tests__fixed_div_neg_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := fixed_from_f64(-92.5)
	b := fixed_from_f64(0.0028228759765625)
	// Just don't panic with overflow
	_ = fixed_div(a, b)
}

@(test)
port__fixed__tests__fixed_mul_div_neg_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := fixed_from_f64(-92.5)
	b := fixed_from_f64(0.0028228759765625)
	// Just don't panic with overflow
	_ = fixed_mul_div(a, FIXED_ONE, b)
}

@(test)
port__fixed__tests__fixed_div_min_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The magnitude of `min(i32)` doesn't fit an i32
	min_ := Fixed(min(i32))
	one := FIXED_ONE
	// Just don't panic with overflow
	_ = fixed_div(min_, one)
	// Dividing by -1 is also an edge case
	neg_one := Fixed(-i32(FIXED_ONE))
	_ = fixed_div(min_, neg_one)
}

@(test)
port__fixed__tests__fixed_abs_min_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Just don't panic with overflow; we use wrapping arithmetic to
	// match FT.
	testing.expect_value(t, fixed_abs(Fixed(min(i32))), Fixed(min(i32)))
}

@(test)
port__fixed__tests__fixed_neg_min_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Just don't panic with overflow; we use wrapping arithmetic to
	// match FT.
	smallest := Fixed(min(i32))
	testing.expect_value(t, -smallest, smallest)
}

@(test)
port__fixed__tests__f48dot16_floats :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, F48_Dot16(0x0001_0000), f48_dot16_from_f64(1.0))
	testing.expect_value(t, F48_Dot16(0x0000_0000), f48_dot16_from_f64(0.0))
	testing.expect_value(t, F48_Dot16(0x0001_8000), f48_dot16_from_f64(1.5))
	testing.expect_value(t, F48_Dot16(-0x0001_8000), f48_dot16_from_f64(-1.5))
	testing.expect_value(t, F48_Dot16(0x0000_0001), F48_DOT16_EPSILON)
	// Values far outside the 16.16 range are representable.
	testing.expect_value(t, F48_Dot16((i64(1) << 40) * 65536), f48_dot16_from_f64(f64(u64(1) << 40)))
	testing.expect_value(t, f48_dot16_to_f64(f48_dot16_from_f64(1099511627776.5)), 1099511627776.5)
}

@(test)
port__fixed__tests__f48dot16_round :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, f48_dot16_round(F48_Dot16(0x0001_7FFF)), F48_Dot16(0x0001_0000))
	testing.expect_value(t, f48_dot16_round(F48_Dot16(0x0001_8000)), F48_Dot16(0x0002_0000))
	testing.expect_value(t, f48_dot16_round(f48_dot16_from_f64(-1.5)), f48_dot16_from_f64(-1.0))
}

@(test)
port__fixed__tests__f48dot16_to_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, f48_dot16_to_i64(f48_dot16_from_f64(1.0)), 1)
	testing.expect_value(t, f48_dot16_to_i64(f48_dot16_from_f64(1.5)), 2)
	testing.expect_value(t, f48_dot16_to_i64(f48_dot16_from_f64(-1.5)), -1)
	testing.expect_value(t, f48_dot16_to_i64(f48_dot16_from_f64(1099511627776.25)), 1099511627776)
}

@(test)
port__fixed__tests__f48dot16_from_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, i64(f48_dot16_from_i64(1000)), 1000 << 16)
	testing.expect_value(t, i64(f48_dot16_from_i64(1 << 40)), 1 << 56)
}

// Widening from 16.16 is exact over the whole range, and narrowing
// returns exactly when the value fits.
@(test)
port__fixed__tests__f48dot16_fixed_conversions :: proc(t: ^testing.T) {
	testkit.begin(t)
	for bits in ([?]i32{0, 1, -1, 0x1234_5678, max(i32), min(i32)}) {
		fixed := Fixed(bits)
		wide := fixed_to_f48dot16(fixed)
		testing.expect_value(t, i64(wide), i64(bits))
		testing.expect_value(t, f48_dot16_to_fixed(wide), fixed)
	}
	// Out of range narrows truncate, wrapping like the sibling
	// conversions rather than saturating.
	testing.expect_value(t, f48_dot16_to_fixed(F48_Dot16(i64(max(i32)) + 1)), Fixed(min(i32)))
	testing.expect_value(t, f48_dot16_to_fixed(F48_Dot16(i64(min(i32)) - 1)), Fixed(max(i32)))
}

@(test)
port__fixed__tests__f48dot16_mul_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, fixed_mul_i32(fixed_from_f64(0.5), 3), f48_dot16_from_f64(1.5))
	testing.expect_value(t, fixed_mul_i32(FIXED_ONE, -7), f48_dot16_from_i64(-7))
	testing.expect_value(t, fixed_mul_i32(FIXED_ZERO, max(i32)), F48_DOT16_ZERO)
	// The extreme product fits without overflow: |min(i32)| * |min(i32)| is
	// 2^62, inside i64.
	testing.expect_value(t, fixed_mul_i32(Fixed(min(i32)), min(i32)), F48_Dot16(i64(1) << 62))
}

// The variation delta shape: raw deltas scaled and summed exactly,
// then rounded once at the end.
@(test)
port__fixed__tests__f48dot16_delta_accumulation :: proc(t: ^testing.T) {
	testkit.begin(t)
	deltas := [?]i32{100, -250, 37}
	scalars := [?]Fixed{fixed_from_f64(1.0), fixed_from_f64(0.5), fixed_from_f64(0.25)}
	accum := F48_DOT16_ZERO
	for delta, i in deltas {
		accum += fixed_mul_i32(scalars[i], delta)
	}
	// 100 - 125 + 9.25 = -15.75, which rounds to the nearest integer.
	testing.expect_value(t, accum, f48_dot16_from_f64(-15.75))
	testing.expect_value(t, f48_dot16_to_i64(accum), -16)
	testing.expect_value(t, f48_dot16_round(accum), f48_dot16_from_f64(-16.0))
}

// Applying a delta computes exactly base + raw * (1 / quantum), through an f64
// raw count.
@(test)
port__fixed__tests__f48dot16_apply_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	raws := [?]i64{0, 1, -1, 100, -32768, 65536, 1 << 40, -(1 << 40)}
	for raw_bits in raws {
		delta := F48_Dot16(raw_bits)
		raw := f48_dot16_to_f64(delta)
		// Fixed targets scale by 1/65536.
		base := fixed_from_f64(1.5)
		testing.expect_value(t, fixed_apply_delta(base, delta), fixed_to_f32(base) + f32(raw * (1.0 / 65536.0)))
		// 2.14 targets scale by 1/16384.
		base_ := f2_dot14_from_f32(0.25)
		testing.expect_value(
			t,
			f2_dot14_apply_delta(base_, delta),
			f2_dot14_to_f32(base_) + f32(raw * (1.0 / 16384.0)),
		)
	}
	// Spot values: one quantum of delta moves a target by one quantum.
	testing.expect_value(t, fixed_apply_delta(FIXED_ZERO, f48_dot16_from_i64(1)), 1.0 / 65536.0)
	testing.expect_value(t, f2_dot14_apply_delta(f2_dot14_from_f32(0.0), f48_dot16_from_i64(1)), 1.0 / 16384.0)
	testing.expect_value(
		t,
		f2_dot14_apply_delta(f2_dot14_from_f32(0.5), f48_dot16_from_f64(-0.5)),
		0.5 - 0.5 / 16384.0,
	)
}

@(test)
port__fixed__tests__f26dot6_muldiv :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, f26_dot6_mul(f26_dot6_from_f64(0.5), f26_dot6_from_f64(2.0)), f26_dot6_from_f64(1.0))
	testing.expect_value(t, f26_dot6_mul(f26_dot6_from_f64(0.5), f26_dot6_from_f64(-2.4)), f26_dot6_from_f64(-1.2))
	testing.expect_value(t, f26_dot6_mul(F26_DOT6_ONE, F26_DOT6_ONE), F26_DOT6_ONE)
	testing.expect_value(t, f26_dot6_div(f26_dot6_from_f64(0.5), f26_dot6_from_f64(2.0)), f26_dot6_from_f64(0.25))
	testing.expect_value(
		t,
		f26_dot6_div(f26_dot6_from_f64(0.5), f26_dot6_from_f64(-2.4)),
		f26_dot6_from_f64(-0.20833333333333334),
	)
	testing.expect_value(
		t,
		f26_dot6_div(f26_dot6_from_f64(2.0), f26_dot6_from_f64(3.0)),
		f26_dot6_from_f64(0.6666666666666666),
	)
	testing.expect_value(t, f26_dot6_div(F26_DOT6_ONE, F26_DOT6_ONE), F26_DOT6_ONE)
	testing.expect_value(t, f26_dot6_div(F26_DOT6_ONE, F26_DOT6_ZERO), F26_Dot6(0x7FFFFFFF))
	testing.expect_value(t, f26_dot6_div(-F26_DOT6_ONE, F26_DOT6_ZERO), F26_Dot6(-0x7FFFFFFF))
}

// ---- fixed: display ----

@(test)
port__fixed__tests__display__f2dot14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value:    F2_Dot14,
		expected: string,
	}
	cases := [?]Case {
		{F2_Dot14(9830), "0.6"},
		{F2_Dot14(-10139), "-0.61884"},
		{F2_DOT14_ONE, "1"},
		{F2_DOT14_NEG_ONE, "-1"},
		{F2_DOT14_ZERO, "0"},
		{F2_DOT14_MIN, "-2"},
		{F2_DOT14_MAX, "1.99994"},
		{F2_DOT14_EPSILON, "0.00006"},
		{F2_Dot14(-1), "-0.00006"},
		{f2_dot14_from_f32(0.5), "0.5"},
		{f2_dot14_from_f32(-0.25), "-0.25"},
	}
	for c in cases {
		got := text(f2_dot14_format, c.value)
		testing.expectf(t, got == c.expected, "%q != %q: %d", got, c.expected, i16(c.value))
	}
}

@(test)
port__fixed__tests__display__f4dot12_f6dot10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, text(f4_dot12_format, f4_dot12_from_f32(0.6)), "0.6")
	testing.expect_value(t, text(f4_dot12_format, F4_DOT12_MIN), "-8")
	testing.expect_value(t, text(f4_dot12_format, F4_DOT12_MAX), "7.9998")
	testing.expect_value(t, text(f6_dot10_format, f6_dot10_from_f32(-0.6)), "-0.6")
	testing.expect_value(t, text(f6_dot10_format, F6_DOT10_MIN), "-32")
	testing.expect_value(t, text(f6_dot10_format, F6_DOT10_MAX), "31.999")
}

@(test)
port__fixed__tests__display__fixed :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value:    Fixed,
		expected: string,
	}
	cases := [?]Case {
		{fixed_from_f64(0.6), "0.6"},
		{fixed_from_f64(-0.6), "-0.6"},
		{fixed_from_f64(-1.5), "-1.5"},
		{fixed_from_i32(1000), "1000"},
		{fixed_from_f64(32767.5), "32767.5"},
		{FIXED_MAX, "32767.99998"},
		{FIXED_MIN, "-32768"},
		{FIXED_EPSILON, "0.00002"},
		{Fixed(-1), "-0.00002"},
	}
	for c in cases {
		got := text(fixed_format, c.value)
		testing.expectf(t, got == c.expected, "%q != %q: %d", got, c.expected, i32(c.value))
	}
}

@(test)
port__fixed__tests__display__f26dot6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value:    F26_Dot6,
		expected: string,
	}
	cases := [?]Case {
		{F26_Dot6(1), "0.02"},
		{F26_Dot6(-3), "-0.05"},
		{F26_Dot6(32), "0.5"},
		{F26_Dot6(65), "1.02"},
		{F26_Dot6(-96), "-1.5"},
		{F26_Dot6(100 * 64 + 16), "100.25"},
		{f26_dot6_from_i32(-7), "-7"},
		{F26_DOT6_MIN, "-33554432"},
		{F26_DOT6_MAX, "33554431.98"},
	}
	for c in cases {
		got := text(f26_dot6_format, c.value)
		testing.expectf(t, got == c.expected, "%q != %q: %d", got, c.expected, i32(c.value))
	}
}

@(test)
port__fixed__tests__display__f48dot16 :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value:    F48_Dot16,
		expected: string,
	}
	cases := [?]Case {
		{f48_dot16_from_f64(0.6), "0.6"},
		{f48_dot16_from_i64(1 << 40), "1099511627776"},
		{f48_dot16_from_f64(-1099511627776.5), "-1099511627776.5"},
		{F48_DOT16_MAX, "140737488355327.99998"},
		{F48_DOT16_MIN, "-140737488355328"},
		{F48_Dot16(min(i64) + 1), "-140737488355327.99998"},
	}
	for c in cases {
		got := text(f48_dot16_format, c.value)
		testing.expectf(t, got == c.expected, "%q != %q: %d", got, c.expected, i64(c.value))
	}
}

// Checks that `text_` parses back to `raw` and is as short as possible.
//
// A decimal with one fewer place that also round-trips would lie
// within half a step of the value, and then so would one of the two
// such decimals nearest it. `checked_from_f64` fails for inputs `from_f64`
// would saturate, since those don't round-trip in any real sense.
check_shortest :: proc(
	t: ^testing.T,
	raw: i64,
	text_: string,
	fract_bits: u32,
	from_f64: Checked_From_F64($T),
) -> bool {
	testing.expect(t, text_ != "-0") or_return
	parsed, parsed_ok := strconv.parse_f64(text_)
	testing.expect(t, parsed_ok) or_return
	got, got_ok := checked_from_f64(from_f64, parsed)
	testing.expectf(t, got_ok && got == raw, "%s does not round-trip", text_) or_return
	places: u32 = 0
	if dot := strings.index_byte(text_, '.'); dot >= 0 {
		places = u32(len(text_) - dot - 1)
	}
	if places == 0 {
		return true
	}
	pow := i128(1)
	for _ in 0 ..< places - 1 {
		pow *= 10
	}
	floor := div_euclid_i128(i128(raw) * pow, i128(1) << fract_bits)
	for shorter in ([2]i128{floor, floor + 1}) {
		shorter_ := f64(shorter) / f64(pow)
		bits, ok := checked_from_f64(from_f64, shorter_)
		testing.expectf(t, !(ok && bits == raw), "%s could be %v", text_, shorter_) or_return
	}
	return true
}

// A type's conversion from f64 for the inputs between `min` and `max`, which
// don't saturate; the others fail.
Checked_From_F64 :: struct($T: typeid) {
	from_f64: proc(x: f64) -> T,
	min, max: f64,
}

checked_from_f64 :: proc(c_: Checked_From_F64($T), x: f64) -> (bits_: i64, ok: bool) {
	if !(c_.min < x && x < c_.max) {
		return
	}
	return i64(c_.from_f64(x)), true
}

// `a / b` rounded down, for a positive `b`.
div_euclid_i128 :: proc(a, b: i128) -> i128 {
	q := a / b
	if a % b < 0 {
		q -= 1
	}
	return q
}

// Runs `check_shortest` over `raws`.
check_all :: proc(
	t: ^testing.T,
	$T: typeid,
	raws: []i64,
	format: proc(b: ^strings.Builder, x: T),
	from_f64: proc(x: f64) -> T,
	one_bits, min_bits, max_bits: i64,
	fract_bits: u32,
) {
	one := f64(one_bits)
	checked := Checked_From_F64(T){from_f64, (f64(min_bits) - 0.5) / one, (f64(max_bits) + 0.5) / one}
	for raw in raws {
		if !check_shortest(t, raw, text(format, T(raw)), fract_bits, checked) {
			return
		}
		free_all(context.temp_allocator)
	}
}

all_i16 :: proc() -> []i64 {
	raws := make([]i64, 1 << 16, context.allocator)
	for i in 0 ..< 1 << 16 {
		raws[i] = i64(min(i16)) + i64(i)
	}
	return raws
}

@(test)
port__fixed__tests__display__shortest_all_f2dot14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	raws := all_i16()
	defer delete(raws)
	check_all(
		t,
		F2_Dot14,
		raws,
		f2_dot14_format,
		f2_dot14_from_f64,
		i64(F2_DOT14_ONE),
		i64(F2_DOT14_MIN),
		i64(F2_DOT14_MAX),
		F2_DOT14_FRACT_BITS,
	)
}

@(test)
port__fixed__tests__display__shortest_all_f4dot12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	raws := all_i16()
	defer delete(raws)
	check_all(
		t,
		F4_Dot12,
		raws,
		f4_dot12_format,
		f4_dot12_from_f64,
		i64(F4_DOT12_ONE),
		i64(F4_DOT12_MIN),
		i64(F4_DOT12_MAX),
		F4_DOT12_FRACT_BITS,
	)
}

@(test)
port__fixed__tests__display__shortest_all_f6dot10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	raws := all_i16()
	defer delete(raws)
	check_all(
		t,
		F6_Dot10,
		raws,
		f6_dot10_format,
		f6_dot10_from_f64,
		i64(F6_DOT10_ONE),
		i64(F6_DOT10_MIN),
		i64(F6_DOT10_MAX),
		F6_DOT10_FRACT_BITS,
	)
}

// Both ends of the range, a band around zero, and a stride through the whole
// range.
sampled_i32 :: proc() -> []i64 {
	raws := make([dynamic]i64, context.allocator)
	for i in i64(min(i32)) ..= i64(min(i32)) + 2000 {
		append(&raws, i)
	}
	for i in i64(-200_000) ..= 200_000 {
		append(&raws, i)
	}
	for i := i64(min(i32)); i <= i64(max(i32)); i += 65_521 {
		append(&raws, i)
	}
	for i in i64(max(i32)) - 2000 ..= i64(max(i32)) {
		append(&raws, i)
	}
	return raws[:]
}

@(test)
port__fixed__tests__display__shortest_sampled_fixed :: proc(t: ^testing.T) {
	testkit.begin(t)
	raws := sampled_i32()
	defer delete(raws, context.allocator)
	check_all(
		t,
		Fixed,
		raws,
		fixed_format,
		fixed_from_f64,
		i64(FIXED_ONE),
		i64(FIXED_MIN),
		i64(FIXED_MAX),
		FIXED_FRACT_BITS,
	)
}

@(test)
port__fixed__tests__display__shortest_sampled_f26dot6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	raws := sampled_i32()
	defer delete(raws, context.allocator)
	check_all(
		t,
		F26_Dot6,
		raws,
		f26_dot6_format,
		f26_dot6_from_f64,
		i64(F26_DOT6_ONE),
		i64(F26_DOT6_MIN),
		i64(F26_DOT6_MAX),
		F26_DOT6_FRACT_BITS,
	)
}

@(test)
port__fixed__tests__display__formatter_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := F2_Dot14(9830)
	testing.expect_value(t, text(f2_dot14_debug_format, value), "0.6")
	// Where the shortest decimal is also what f64 prints, the two agree.
	Case :: struct {
		value: F2_Dot14,
		float: string,
	}
	for c in ([?]Case{{f2_dot14_from_f32(-1.5), "-1.5"}, {F2_DOT14_ONE, "1"}}) {
		testing.expect_value(t, text(f2_dot14_format, c.value), c.float)
	}
}

// ---- fword ----

// Font unit targets take the accumulated delta unscaled.
@(test)
port__fword__tests__apply_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, f_word_apply_delta(F_Word(100), f48_dot16_from_f64(2.5)), 102.5)
	testing.expect_value(t, f_word_apply_delta(F_Word(-100), f48_dot16_from_f64(-0.25)), -100.25)
	testing.expect_value(t, uf_word_apply_delta(Uf_Word(1000), f48_dot16_from_f64(-1.5)), 998.5)
	testing.expect_value(t, uf_word_apply_delta(Uf_Word(0), F48_DOT16_ZERO), 0.0)
}

// ---- int24 ----

@(test)
port__int24__tests__constructor :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, INT24_MAX, int24_make(max(i32)))
	testing.expect_value(t, INT24_MIN, int24_make(min(i32)))
	testing.expect_value(t, -10, int24_to_i32(int24_make(-10)))
	testing.expect_value(t, 10, int24_to_i32(int24_make(10)))
}

@(test)
port__int24__tests__to_be_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, int24_make(0).be, [3]u8{0b00000000, 0b00000000, 0b00000000})

	testing.expect_value(t, int24_make(123_456).be, [3]u8{0b00000001, 0b11100010, 0b01000000})
	testing.expect_value(t, int24_make(-123_456).be, [3]u8{0b11111110, 0b00011101, 0b11000000})

	testing.expect_value(t, int24_make(0x7F_FF_FF).be, [3]u8{0b01111111, 0b11111111, 0b11111111})
	testing.expect_value(t, int24_make(-0x80_00_00).be, [3]u8{0b10000000, 0b00000000, 0b00000000})
}

@(test)
port__int24__tests__from_be_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, int24_from_be_bytes({0b00000000, 0b00000000, 0b00000000}), int24_make(0))

	testing.expect_value(t, int24_from_be_bytes({0b00000001, 0b11100010, 0b01000000}), int24_make(123_456))
	testing.expect_value(t, int24_from_be_bytes({0b11111110, 0b00011101, 0b11000000}), int24_make(-123_456))

	testing.expect_value(t, int24_from_be_bytes({0b01111111, 0b11111111, 0b11111111}), int24_make(0x7F_FF_FF))
	testing.expect_value(t, int24_from_be_bytes({0b10000000, 0b00000000, 0b00000000}), int24_make(-0x80_00_00))
}

@(test)
port__int24__tests__round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	for v in int24_to_i32(INT24_MIN) ..= int24_to_i32(INT24_MAX) {
		int_ := int24_make(v)
		bytes := int_.be
		int_prime := int24_from_be_bytes(bytes)
		if int_prime != int_ {
			testing.expect_value(t, int_prime, int_)
			return
		}
	}
}

// ---- uint24 ----

@(test)
port__uint24__tests__constructor :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, UINT24_MAX, uint24_make(max(u32)))
	_, ok := uint24_make_checked(max(u32))
	testing.expect(t, !ok)
}

@(test)
port__uint24__tests__be_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := [3]u8{0xff, 0b10101010, 0b11001100}
	val := uint24_from_be_bytes(bytes)
	testing.expect_value(t, val.be, bytes)
}

// ---- matrix ----

@(test)
port__matrix__tests__mul_matrix_identity_and_known_product :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := matrix_from_elements([6]f32{0.5, 1.0, -2.0, 0.25, 7.0, -3.0})
	testing.expect_value(t, matrix_mul(matrix_identity(f32), a), a)
	testing.expect_value(t, matrix_mul(a, matrix_identity(f32)), a)
	translate := matrix_from_elements([6]f32{1.0, 0.0, 0.0, 1.0, 10.0, 20.0})
	scale := matrix_from_elements([6]f32{2.0, 0.0, 0.0, 3.0, 0.0, 0.0})
	translate_scale := matrix_mul(translate, scale)
	testing.expect_value(t, matrix_elements(&translate_scale), [6]f32{2.0, 0.0, 0.0, 3.0, 10.0, 20.0})
	scale_translate := matrix_mul(scale, translate)
	testing.expect_value(t, matrix_elements(&scale_translate), [6]f32{2.0, 0.0, 0.0, 3.0, 20.0, 60.0})
}

@(test)
port__matrix__tests__transform_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	translate := matrix_from_elements([6]f32{1.0, 0.0, 0.0, 1.0, 10.0, 20.0})
	scale := matrix_from_elements([6]f32{2.0, 0.0, 0.0, 3.0, 0.0, 0.0})
	translate_scale := matrix_mul(translate, scale)
	scale_translate := matrix_mul(scale, translate)
	p := Point(f32){5.0, -22.0}
	testing.expect_value(t, matrix_mul_point(translate, p), Point(f32){15.0, -2.0})
	testing.expect_value(t, matrix_mul_point(scale, p), Point(f32){10.0, -66.0})
	testing.expect_value(t, matrix_mul_point(translate_scale, p), Point(f32){20.0, -46.0})
	testing.expect_value(t, matrix_mul_point(scale_translate, p), Point(f32){30.0, -6.0})
}

// ---- point ----

@(test)
port__point__tests__map :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		point_map(Point(f64){42.5, 20.1}, f26_dot6_from_f64),
		Point(F26_Dot6){f26_dot6_from_f64(42.5), f26_dot6_from_f64(20.1)},
	)
}

@(test)
port__point__tests__add :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, point_add(Point(int){1, 2}, Point(int){3, 4}), Point(int){4, 6})
	point := Point(int){1, 2}
	point_add_assign(&point, Point(int){3, 4})
	testing.expect_value(t, point, Point(int){4, 6})
}

@(test)
port__point__tests__sub :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, point_sub(Point(int){1, 2}, Point(int){3, 4}), Point(int){-2, -2})
	point := Point(int){1, 2}
	point_sub_assign(&point, Point(int){3, 4})
	testing.expect_value(t, point, Point(int){-2, -2})
}

@(test)
port__point__tests__mul :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, point_mul(Point(int){1, 2}, Point(int){3, 4}), Point(int){3, 8})
	point := Point(int){1, 2}
	point_mul_assign(&point, Point(int){3, 4})
	testing.expect_value(t, point, Point(int){3, 8})
	testing.expect_value(t, point_mul_scalar(Point(int){1, 2}, 8), Point(int){8, 16})
}

@(test)
port__point__tests__div :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, point_div(Point(int){10, 16}, Point(int){2, 3}), Point(int){5, 5})
	point := Point(int){10, 16}
	point_div_assign(&point, Point(int){2, 3})
	testing.expect_value(t, point, Point(int){5, 5})
	testing.expect_value(t, point_div_scalar(Point(int){10, 16}, 2), Point(int){5, 8})
}

@(test)
port__point__tests__neg :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, point_neg(Point(int){1, -2}), Point(int){-1, 2})
}

// ---- bbox ----

@(test)
port__bbox__tests__normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	bbox := Bounding_Box(int) {
		x_min = 10,
		y_min = 20,
		x_max = 5,
		y_max = 15,
	}
	testing.expect(t, !bounding_box_is_normalized(bbox))
	normalized := bounding_box_normalize(bbox)
	testing.expect(t, bounding_box_is_normalized(normalized))
	testing.expect_value(t, normalized.x_min, 5)
	testing.expect_value(t, normalized.y_min, 15)
	testing.expect_value(t, normalized.x_max, 10)
	testing.expect_value(t, normalized.y_max, 20)
}

@(test)
port__bbox__tests__normalize_negative_scaled :: proc(t: ^testing.T) {
	testkit.begin(t)
	bbox := Bounding_Box(int) {
		x_min = 5,
		y_min = 5,
		x_max = 10,
		y_max = 10,
	}
	testing.expect_value(t, bounding_box_normalize(bbox), bbox)
	scaled := bounding_box_scale(bbox, -2)
	testing.expect(t, !bounding_box_is_normalized(scaled))
	normalized := bounding_box_normalize(scaled)
	testing.expect_value(t, normalized.x_min, -20)
	testing.expect_value(t, normalized.y_min, -20)
	testing.expect_value(t, normalized.x_max, -10)
	testing.expect_value(t, normalized.y_max, -10)
}

// ---- table_data ----

Header :: struct #packed {
	a: Big_Endian(u16),
	b: Big_Endian(u32),
}

@(test)
port__table_data__tests__reads_header :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := [?]u8{0, 1, 0, 0, 0, 2, 0xff}
	table, ok := table_data_make(Header, data[:])
	testing.expect(t, ok)
	testing.expect_value(t, big_endian_get(table_data_header(table).a), 1)
	testing.expect_value(t, big_endian_get(table_data_header(table).b), 2)
	testing.expect_value(t, len(table.data), 7)
}

@(test)
port__table_data__tests__rejects_short_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	short := [?]u8{0, 1, 0, 0, 0}
	_, short_ok := table_data_make(Header, short[:])
	testing.expect(t, !short_ok)
	exact := [?]u8{0, 1, 0, 0, 0, 2}
	_, exact_ok := table_data_make(Header, exact[:])
	testing.expect(t, exact_ok)
}

@(test)
port__table_data__tests__reads_unaligned_header :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := [?]u8{0xff, 0, 3, 0, 0, 0, 4}
	table, ok := table_data_make(Header, data[1:])
	testing.expect(t, ok)
	testing.expect_value(t, big_endian_get(table_data_header(table).a), 3)
	testing.expect_value(t, big_endian_get(table_data_header(table).b), 4)
}

// ---- tag ----

@(test)
port__tag__tests__smoke_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	is_ok :: proc(src: []u8) -> bool {
		_, err := tag_make_checked(src)
		return err == nil
	}
	_ = Tag{'h', 'e', 'a', 'd'}
	testing.expect(t, !is_ok(transmute([]u8)string("")))
	testing.expect(t, !is_ok(transmute([]u8)string(" ")))
	testing.expect(t, is_ok(transmute([]u8)string("a")))
	testing.expect(t, is_ok(transmute([]u8)string("ab")))
	testing.expect(t, is_ok(transmute([]u8)string("abc")))
	testing.expect(t, is_ok(transmute([]u8)string("abcd")))
	testing.expect(t, !is_ok(transmute([]u8)string("abcde")))
	testing.expect(t, !is_ok(transmute([]u8)string(" bc"))) // space invalid in first position
	testing.expect(t, !is_ok(transmute([]u8)string("b c"))) // non-space cannot follow space
	tag, err := tag_make_checked(transmute([]u8)string("bc"))
	testing.expect(t, err == nil)
	testing.expect_value(t, tag, Tag{'b', 'c', ' ', ' '})

	// ascii only:
	b19, b21, b7e, b7f := [1]u8{0x19}, [1]u8{0x21}, [1]u8{0x7E}, [1]u8{0x7F}
	testing.expect(t, !is_ok(b19[:]))
	testing.expect(t, is_ok(b21[:]))
	testing.expect(t, is_ok(b7e[:]))
	testing.expect(t, !is_ok(b7f[:]))
}

@(test)
port__tag__tests__validate_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, tag_validate(Tag{' ', ' ', ' ', ' '}) != nil)
	testing.expect(t, tag_validate(Tag{'a', ' ', ' ', ' '}) == nil)
	testing.expect(t, tag_validate(Tag{'a', 'b', ' ', ' '}) == nil)
	testing.expect(t, tag_validate(Tag{'a', 'b', 'c', ' '}) == nil)
	testing.expect(t, tag_validate(Tag{'a', 'b', 'c', 'd'}) == nil)
	testing.expect(t, tag_validate(Tag{' ', 'b', 'c', 'c'}) != nil) // space invalid in first position
	testing.expect(t, tag_validate(Tag{'b', ' ', 'c', 'c'}) != nil) // non-space cannot follow space

	// ascii only:
	testing.expect(t, tag_validate(Tag{0x19, 0x33, 0x33, 0x33}) != nil)
	testing.expect(t, tag_validate(Tag{0x21, 0x33, 0x33, 0x33}) == nil)
	testing.expect(t, tag_validate(Tag{0x7E, 0x33, 0x33, 0x33}) == nil)
	testing.expect(t, tag_validate(Tag{0x7F, 0x33, 0x33, 0x33}) != nil)
}

@(test)
port__tag__tests__display :: proc(t: ^testing.T) {
	testkit.begin(t)
	bad_tag := Tag{0x19, 'z', '@', 0x7F}
	testing.expect_value(t, text(tag_format, bad_tag), "{0x19}z@{0x7F}")
}

// ---- version ----

@(test)
port__version__tests__version_smoke_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	major, minor := version16_dot16_to_major_minor(Version16_Dot16(0x00005000))
	testing.expect_value(t, [2]u16{major, minor}, [2]u16{0, 5})
	major, minor = version16_dot16_to_major_minor(Version16_Dot16(0x00011000))
	testing.expect_value(t, [2]u16{major, minor}, [2]u16{1, 1})
	testing.expect_value(t, u32(version16_dot16_make(0, 5)), 0x00005000)
	testing.expect_value(t, u32(version16_dot16_make(1, 1)), 0x00011000)
}

@(test)
port__version__tests__minor_version_clamped_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	for minor in u16(0) ..= 9 {
		major_, minor_ := version16_dot16_to_major_minor(version16_dot16_make(1, minor))
		testing.expect_value(t, [2]u16{major_, minor_}, [2]u16{1, minor})
	}
	// Minor versions above 9 should be clamped
	for minor in ([?]u16{10, max(u16)}) {
		major_, minor_ := version16_dot16_to_major_minor(version16_dot16_make(1, minor))
		testing.expect_value(t, [2]u16{major_, minor_}, [2]u16{1, 9})
	}
}

// ---- constants, layouts and iterators ----

// The constants, which are written out, agree with the procs that make such
// values.
@(test)
port__lib__constants_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, TTC_HEADER_TAG, Tag{'t', 't', 'c', 'f'})
	testing.expect_value(t, VERSION16_DOT16_VERSION_0_5, version16_dot16_make(0, 5))
	testing.expect_value(t, VERSION16_DOT16_VERSION_1_0, version16_dot16_make(1, 0))
	testing.expect_value(t, VERSION16_DOT16_VERSION_1_1, version16_dot16_make(1, 1))
	testing.expect_value(t, VERSION16_DOT16_VERSION_2_0, version16_dot16_make(2, 0))
	testing.expect_value(t, VERSION16_DOT16_VERSION_2_5, version16_dot16_make(2, 5))
	testing.expect_value(t, VERSION16_DOT16_VERSION_3_0, version16_dot16_make(3, 0))
	testing.expect_value(t, F2_DOT14_NEG_ONE, f2_dot14_from_f32(-1.0))
	testing.expect_value(t, FIXED_NEG_ONE, fixed_from_f64(-1.0))
	testing.expect_value(t, F48_DOT16_NEG_ONE, f48_dot16_from_f64(-1.0))
	testing.expect_value(t, GLYPH_ID24_NOTDEF, glyph_id24_make(0))
}

// Every scalar's raw bytes are as long as its encoding, so `Big_Endian` holds
// a font file's bytes; and the reads of the wrong length fail.
@(test)
port__raw__scalars_are_as_long_as_their_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, size_of(Offset24), 3)
	testing.expect_value(t, size_of(Big_Endian(Offset24)), 3)
	testing.expect_value(t, align_of(Big_Endian(Fixed)), 1)
	testing.expect_value(t, size_of(Int24), 3)
	testing.expect_value(t, size_of(Glyph_Id24), 3)
	testing.expect_value(t, size_of(Nullable(Offset24)), 3)
	testing.expect_value(t, size_of(Major_Minor), 4)
	testing.expect_value(t, size_of(Long_Date_Time), 8)
	bytes := [?]u8{0, 1, 2, 3, 4}
	_, short := scalar_read(u32, bytes[:3])
	testing.expect(t, !short)
	_, long := scalar_read(u32, bytes[:])
	testing.expect(t, !long)
	value, ok := scalar_read(u32, bytes[1:])
	testing.expect(t, ok)
	testing.expect_value(t, value, 0x01020304)
	_, from_ok := big_endian_from_slice(Uint24, bytes[:4])
	testing.expect(t, !from_ok)
	be, be_ok := big_endian_from_slice(Uint24, bytes[:3])
	testing.expect(t, be_ok)
	testing.expect_value(t, uint24_to_u32(big_endian_get(be)), 0x000102)
	big_endian_set(&be, uint24_make(0xabcdef))
	testing.expect_value(t, be.raw[:][0], 0xab)
	testing.expect(t, big_endian_equal(be, uint24_make(0xabcdef)))
	testing.expect_value(t, big_endian_get(big_endian_default(Tag)), TAG_DEFAULT)
	testing.expect_value(t, big_endian_get(big_endian_default(Name_Id)), NAME_ID_DEFAULT)
	testing.expect_value(t, big_endian_get(big_endian_default(Fixed)), FIXED_ZERO)
	testing.expect_value(t, matrix_identity(Fixed), matrix_identity(Fixed))
}

// The predefined name identifiers: 0 to 14, then 16 to 25.
@(test)
port__name_id__predefined_skips_fifteen :: proc(t: ^testing.T) {
	testkit.begin(t)
	it: Name_Id_Predefined_Iter
	expected: u16 = 0
	count := 0
	for id in name_id_predefined_next(&it) {
		if expected == 15 {
			expected = 16
		}
		testing.expect_value(t, u16(id), expected)
		expected += 1
		count += 1
	}
	testing.expect_value(t, count, 25)
	_, more := name_id_predefined_next(&it)
	testing.expect(t, !more)
}

// ---- Differential tests against testdata/scalars.tsv ----

// The lines of testdata/scalars.tsv whose op starts with one of `prefixes`
// replay through `eval` to the oracle's results.
replay :: proc(t: ^testing.T, prefixes: []string, eval: proc(op: string, a: []string) -> (got: string, known: bool)) {
	path := testkit.package_file("testdata/scalars.tsv")
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	defer delete(data)
	content := string(data)
	lines, failures := 0, 0
	for line in strings.split_lines_iterator(&content) {
		if line == "" {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		op := fields[0]
		wanted := false
		for p in prefixes {
			if strings.has_prefix(op, p) {
				wanted = true
			}
		}
		if !wanted {
			continue
		}
		lines += 1
		got, known := eval(op, fields[1:len(fields) - 1])
		want := fields[len(fields) - 1]
		if !known || got != want {
			failures += 1
			if failures <= 20 {
				testing.expectf(t, false, "%s: got %q (known: %v), want %q", line, got, known, want)
			}
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, failures == 0, "%d of %d lines differ", failures, lines)
	testing.expectf(t, lines > 0, "no lines for %v", prefixes)
}

arg_int :: proc(s: string) -> i64 {
	v, _ := strconv.parse_i64(s)
	return v
}

arg_u64 :: proc(s: string) -> u64 {
	v, _ := strconv.parse_u64(s)
	return v
}

arg_f32 :: proc(s: string) -> f32 {
	v, _ := strconv.parse_u64_of_base(s[2:], 16)
	return transmute(f32)u32(v)
}

arg_f64 :: proc(s: string) -> f64 {
	v, _ := strconv.parse_u64_of_base(s[2:], 16)
	return transmute(f64)v
}

arg_bytes :: proc(s: string) -> []u8 {
	bytes, _ := hex.decode(transmute([]u8)s, context.temp_allocator)
	return bytes
}

arg_raw :: proc($N: int, s: string) -> (raw: [N]u8) {
	copy(raw[:], arg_bytes(s))
	return
}

int_text :: proc(v: $T) -> string {
	return fmt.tprintf("%d", v)
}

f32_text :: proc(v: f32) -> string {
	return fmt.tprintf("0x%08x", transmute(u32)v)
}

f64_text :: proc(v: f64) -> string {
	return fmt.tprintf("0x%016x", transmute(u64)v)
}

hex_text :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for x in bytes_ {
		fmt.sbprintf(&b, "%02x", x)
	}
	return strings.to_string(b)
}

order_text :: proc(o: slice.Ordering) -> string {
	switch o {
	case .Less:
		return "Less"
	case .Equal:
		return "Equal"
	case .Greater:
		return "Greater"
	}
	return ""
}

// The value an op of testdata/scalars.tsv computes from its arguments, as
// the oracle writes it; `known` is false for an op this file does not know.
eval_fixed_point :: proc(op: string, a: []string) -> (got: string, known: bool) {
	switch op {
	case "f2dot14.round":
		return int_text(f2_dot14_round(F2_Dot14(arg_int(a[0])))), true
	case "f2dot14.abs":
		return int_text(f2_dot14_abs(F2_Dot14(arg_int(a[0])))), true
	case "f2dot14.floor":
		return int_text(f2_dot14_floor(F2_Dot14(arg_int(a[0])))), true
	case "f2dot14.fract":
		return int_text(f2_dot14_fract(F2_Dot14(arg_int(a[0])))), true
	case "f2dot14.neg":
		return int_text(-F2_Dot14(arg_int(a[0]))), true
	case "f2dot14.to_be_bytes":
		bytes := f2_dot14_to_be_bytes(F2_Dot14(arg_int(a[0])))
		return hex_text(bytes[:]), true
	case "f2dot14.display":
		return text(f2_dot14_format, F2_Dot14(arg_int(a[0]))), true
	case "f2dot14.wrapping_add":
		return int_text(F2_Dot14(arg_int(a[0])) + F2_Dot14(arg_int(a[1]))), true
	case "f2dot14.saturating_add":
		return int_text(f2_dot14_saturating_add(F2_Dot14(arg_int(a[0])), F2_Dot14(arg_int(a[1])))), true
	case "f2dot14.wrapping_sub":
		return int_text(F2_Dot14(arg_int(a[0])) - F2_Dot14(arg_int(a[1]))), true
	case "f2dot14.saturating_sub":
		return int_text(f2_dot14_saturating_sub(F2_Dot14(arg_int(a[0])), F2_Dot14(arg_int(a[1])))), true
	case "f2dot14.add":
		return int_text(F2_Dot14(arg_int(a[0])) + F2_Dot14(arg_int(a[1]))), true
	case "f2dot14.sub":
		return int_text(F2_Dot14(arg_int(a[0])) - F2_Dot14(arg_int(a[1]))), true
	case "f2dot14.checked_add":
		v, ok := f2_dot14_checked_add(F2_Dot14(arg_int(a[0])), F2_Dot14(arg_int(a[1])))
		return int_text(v) if ok else "None", true
	case "f4dot12.round":
		return int_text(f4_dot12_round(F4_Dot12(arg_int(a[0])))), true
	case "f4dot12.abs":
		return int_text(f4_dot12_abs(F4_Dot12(arg_int(a[0])))), true
	case "f4dot12.floor":
		return int_text(f4_dot12_floor(F4_Dot12(arg_int(a[0])))), true
	case "f4dot12.fract":
		return int_text(f4_dot12_fract(F4_Dot12(arg_int(a[0])))), true
	case "f4dot12.neg":
		return int_text(-F4_Dot12(arg_int(a[0]))), true
	case "f4dot12.to_be_bytes":
		bytes := f4_dot12_to_be_bytes(F4_Dot12(arg_int(a[0])))
		return hex_text(bytes[:]), true
	case "f4dot12.display":
		return text(f4_dot12_format, F4_Dot12(arg_int(a[0]))), true
	case "f4dot12.wrapping_add":
		return int_text(F4_Dot12(arg_int(a[0])) + F4_Dot12(arg_int(a[1]))), true
	case "f4dot12.saturating_add":
		return int_text(f4_dot12_saturating_add(F4_Dot12(arg_int(a[0])), F4_Dot12(arg_int(a[1])))), true
	case "f4dot12.wrapping_sub":
		return int_text(F4_Dot12(arg_int(a[0])) - F4_Dot12(arg_int(a[1]))), true
	case "f4dot12.saturating_sub":
		return int_text(f4_dot12_saturating_sub(F4_Dot12(arg_int(a[0])), F4_Dot12(arg_int(a[1])))), true
	case "f4dot12.add":
		return int_text(F4_Dot12(arg_int(a[0])) + F4_Dot12(arg_int(a[1]))), true
	case "f4dot12.sub":
		return int_text(F4_Dot12(arg_int(a[0])) - F4_Dot12(arg_int(a[1]))), true
	case "f4dot12.checked_add":
		v, ok := f4_dot12_checked_add(F4_Dot12(arg_int(a[0])), F4_Dot12(arg_int(a[1])))
		return int_text(v) if ok else "None", true
	case "f6dot10.round":
		return int_text(f6_dot10_round(F6_Dot10(arg_int(a[0])))), true
	case "f6dot10.abs":
		return int_text(f6_dot10_abs(F6_Dot10(arg_int(a[0])))), true
	case "f6dot10.floor":
		return int_text(f6_dot10_floor(F6_Dot10(arg_int(a[0])))), true
	case "f6dot10.fract":
		return int_text(f6_dot10_fract(F6_Dot10(arg_int(a[0])))), true
	case "f6dot10.neg":
		return int_text(-F6_Dot10(arg_int(a[0]))), true
	case "f6dot10.to_be_bytes":
		bytes := f6_dot10_to_be_bytes(F6_Dot10(arg_int(a[0])))
		return hex_text(bytes[:]), true
	case "f6dot10.display":
		return text(f6_dot10_format, F6_Dot10(arg_int(a[0]))), true
	case "f6dot10.wrapping_add":
		return int_text(F6_Dot10(arg_int(a[0])) + F6_Dot10(arg_int(a[1]))), true
	case "f6dot10.saturating_add":
		return int_text(f6_dot10_saturating_add(F6_Dot10(arg_int(a[0])), F6_Dot10(arg_int(a[1])))), true
	case "f6dot10.wrapping_sub":
		return int_text(F6_Dot10(arg_int(a[0])) - F6_Dot10(arg_int(a[1]))), true
	case "f6dot10.saturating_sub":
		return int_text(f6_dot10_saturating_sub(F6_Dot10(arg_int(a[0])), F6_Dot10(arg_int(a[1])))), true
	case "f6dot10.add":
		return int_text(F6_Dot10(arg_int(a[0])) + F6_Dot10(arg_int(a[1]))), true
	case "f6dot10.sub":
		return int_text(F6_Dot10(arg_int(a[0])) - F6_Dot10(arg_int(a[1]))), true
	case "f6dot10.checked_add":
		v, ok := f6_dot10_checked_add(F6_Dot10(arg_int(a[0])), F6_Dot10(arg_int(a[1])))
		return int_text(v) if ok else "None", true
	case "fixed.round":
		return int_text(fixed_round(Fixed(arg_int(a[0])))), true
	case "fixed.abs":
		return int_text(fixed_abs(Fixed(arg_int(a[0])))), true
	case "fixed.floor":
		return int_text(fixed_floor(Fixed(arg_int(a[0])))), true
	case "fixed.fract":
		return int_text(fixed_fract(Fixed(arg_int(a[0])))), true
	case "fixed.neg":
		return int_text(-Fixed(arg_int(a[0]))), true
	case "fixed.to_be_bytes":
		bytes := fixed_to_be_bytes(Fixed(arg_int(a[0])))
		return hex_text(bytes[:]), true
	case "fixed.display":
		return text(fixed_format, Fixed(arg_int(a[0]))), true
	case "fixed.wrapping_add":
		return int_text(Fixed(arg_int(a[0])) + Fixed(arg_int(a[1]))), true
	case "fixed.saturating_add":
		return int_text(fixed_saturating_add(Fixed(arg_int(a[0])), Fixed(arg_int(a[1])))), true
	case "fixed.wrapping_sub":
		return int_text(Fixed(arg_int(a[0])) - Fixed(arg_int(a[1]))), true
	case "fixed.saturating_sub":
		return int_text(fixed_saturating_sub(Fixed(arg_int(a[0])), Fixed(arg_int(a[1])))), true
	case "fixed.add":
		return int_text(Fixed(arg_int(a[0])) + Fixed(arg_int(a[1]))), true
	case "fixed.sub":
		return int_text(Fixed(arg_int(a[0])) - Fixed(arg_int(a[1]))), true
	case "fixed.checked_add":
		v, ok := fixed_checked_add(Fixed(arg_int(a[0])), Fixed(arg_int(a[1])))
		return int_text(v) if ok else "None", true
	case "f26dot6.round":
		return int_text(f26_dot6_round(F26_Dot6(arg_int(a[0])))), true
	case "f26dot6.abs":
		return int_text(f26_dot6_abs(F26_Dot6(arg_int(a[0])))), true
	case "f26dot6.floor":
		return int_text(f26_dot6_floor(F26_Dot6(arg_int(a[0])))), true
	case "f26dot6.fract":
		return int_text(f26_dot6_fract(F26_Dot6(arg_int(a[0])))), true
	case "f26dot6.neg":
		return int_text(-F26_Dot6(arg_int(a[0]))), true
	case "f26dot6.to_be_bytes":
		bytes := f26_dot6_to_be_bytes(F26_Dot6(arg_int(a[0])))
		return hex_text(bytes[:]), true
	case "f26dot6.display":
		return text(f26_dot6_format, F26_Dot6(arg_int(a[0]))), true
	case "f26dot6.wrapping_add":
		return int_text(F26_Dot6(arg_int(a[0])) + F26_Dot6(arg_int(a[1]))), true
	case "f26dot6.saturating_add":
		return int_text(f26_dot6_saturating_add(F26_Dot6(arg_int(a[0])), F26_Dot6(arg_int(a[1])))), true
	case "f26dot6.wrapping_sub":
		return int_text(F26_Dot6(arg_int(a[0])) - F26_Dot6(arg_int(a[1]))), true
	case "f26dot6.saturating_sub":
		return int_text(f26_dot6_saturating_sub(F26_Dot6(arg_int(a[0])), F26_Dot6(arg_int(a[1])))), true
	case "f26dot6.add":
		return int_text(F26_Dot6(arg_int(a[0])) + F26_Dot6(arg_int(a[1]))), true
	case "f26dot6.sub":
		return int_text(F26_Dot6(arg_int(a[0])) - F26_Dot6(arg_int(a[1]))), true
	case "f26dot6.checked_add":
		v, ok := f26_dot6_checked_add(F26_Dot6(arg_int(a[0])), F26_Dot6(arg_int(a[1])))
		return int_text(v) if ok else "None", true
	case "f48dot16.round":
		return int_text(f48_dot16_round(F48_Dot16(arg_int(a[0])))), true
	case "f48dot16.abs":
		return int_text(f48_dot16_abs(F48_Dot16(arg_int(a[0])))), true
	case "f48dot16.floor":
		return int_text(f48_dot16_floor(F48_Dot16(arg_int(a[0])))), true
	case "f48dot16.fract":
		return int_text(f48_dot16_fract(F48_Dot16(arg_int(a[0])))), true
	case "f48dot16.neg":
		return int_text(-F48_Dot16(arg_int(a[0]))), true
	case "f48dot16.to_be_bytes":
		bytes := f48_dot16_to_be_bytes(F48_Dot16(arg_int(a[0])))
		return hex_text(bytes[:]), true
	case "f48dot16.display":
		return text(f48_dot16_format, F48_Dot16(arg_int(a[0]))), true
	case "f48dot16.wrapping_add":
		return int_text(F48_Dot16(arg_int(a[0])) + F48_Dot16(arg_int(a[1]))), true
	case "f48dot16.saturating_add":
		return int_text(f48_dot16_saturating_add(F48_Dot16(arg_int(a[0])), F48_Dot16(arg_int(a[1])))), true
	case "f48dot16.wrapping_sub":
		return int_text(F48_Dot16(arg_int(a[0])) - F48_Dot16(arg_int(a[1]))), true
	case "f48dot16.saturating_sub":
		return int_text(f48_dot16_saturating_sub(F48_Dot16(arg_int(a[0])), F48_Dot16(arg_int(a[1])))), true
	case "f48dot16.add":
		return int_text(F48_Dot16(arg_int(a[0])) + F48_Dot16(arg_int(a[1]))), true
	case "f48dot16.sub":
		return int_text(F48_Dot16(arg_int(a[0])) - F48_Dot16(arg_int(a[1]))), true
	case "f48dot16.checked_add":
		v, ok := f48_dot16_checked_add(F48_Dot16(arg_int(a[0])), F48_Dot16(arg_int(a[1])))
		return int_text(v) if ok else "None", true
	case "f2dot14.from_f32":
		return int_text(f2_dot14_from_f32(arg_f32(a[0]))), true
	case "f2dot14.to_f32":
		return f32_text(f2_dot14_to_f32(F2_Dot14(arg_int(a[0])))), true
	case "f2dot14.from_f64":
		return int_text(f2_dot14_from_f64(arg_f64(a[0]))), true
	case "f2dot14.to_f64":
		return f64_text(f2_dot14_to_f64(F2_Dot14(arg_int(a[0])))), true
	case "f4dot12.from_f32":
		return int_text(f4_dot12_from_f32(arg_f32(a[0]))), true
	case "f4dot12.to_f32":
		return f32_text(f4_dot12_to_f32(F4_Dot12(arg_int(a[0])))), true
	case "f4dot12.from_f64":
		return int_text(f4_dot12_from_f64(arg_f64(a[0]))), true
	case "f4dot12.to_f64":
		return f64_text(f4_dot12_to_f64(F4_Dot12(arg_int(a[0])))), true
	case "f6dot10.from_f32":
		return int_text(f6_dot10_from_f32(arg_f32(a[0]))), true
	case "f6dot10.to_f32":
		return f32_text(f6_dot10_to_f32(F6_Dot10(arg_int(a[0])))), true
	case "f6dot10.from_f64":
		return int_text(f6_dot10_from_f64(arg_f64(a[0]))), true
	case "f6dot10.to_f64":
		return f64_text(f6_dot10_to_f64(F6_Dot10(arg_int(a[0])))), true
	case "fixed.from_f64":
		return int_text(fixed_from_f64(arg_f64(a[0]))), true
	case "fixed.to_f64":
		return f64_text(fixed_to_f64(Fixed(arg_int(a[0])))), true
	case "f26dot6.from_f64":
		return int_text(f26_dot6_from_f64(arg_f64(a[0]))), true
	case "f26dot6.to_f64":
		return f64_text(f26_dot6_to_f64(F26_Dot6(arg_int(a[0])))), true
	case "f48dot16.from_f64":
		return int_text(f48_dot16_from_f64(arg_f64(a[0]))), true
	case "f48dot16.to_f64":
		return f64_text(f48_dot16_to_f64(F48_Dot16(arg_int(a[0])))), true
	case "f2dot14.to_fixed":
		return int_text(f2_dot14_to_fixed(F2_Dot14(arg_int(a[0])))), true
	case "f2dot14.apply_delta":
		return f32_text(f2_dot14_apply_delta(F2_Dot14(arg_int(a[0])), F48_Dot16(arg_int(a[1])))), true
	case "fixed.from_i32":
		return int_text(fixed_from_i32(i32(arg_int(a[0])))), true
	case "fixed.to_i32":
		return int_text(fixed_to_i32(Fixed(arg_int(a[0])))), true
	case "fixed.to_f26dot6":
		return int_text(fixed_to_f26dot6(Fixed(arg_int(a[0])))), true
	case "fixed.to_f2dot14":
		return int_text(fixed_to_f2dot14(Fixed(arg_int(a[0])))), true
	case "fixed.to_f32":
		return f32_text(fixed_to_f32(Fixed(arg_int(a[0])))), true
	case "fixed.to_f48dot16":
		return int_text(fixed_to_f48dot16(Fixed(arg_int(a[0])))), true
	case "fixed.apply_delta":
		return f32_text(fixed_apply_delta(Fixed(arg_int(a[0])), F48_Dot16(arg_int(a[1])))), true
	case "fixed.mul_i32":
		return int_text(fixed_mul_i32(Fixed(arg_int(a[0])), i32(arg_int(a[1])))), true
	case "fixed.mul":
		return int_text(fixed_mul(Fixed(arg_int(a[0])), Fixed(arg_int(a[1])))), true
	case "fixed.div":
		return int_text(fixed_div(Fixed(arg_int(a[0])), Fixed(arg_int(a[1])))), true
	case "fixed.mul_div":
		return int_text(fixed_mul_div(Fixed(arg_int(a[0])), Fixed(arg_int(a[1])), Fixed(arg_int(a[2])))), true
	case "f26dot6.from_i32":
		return int_text(f26_dot6_from_i32(i32(arg_int(a[0])))), true
	case "f26dot6.to_i32":
		return int_text(f26_dot6_to_i32(F26_Dot6(arg_int(a[0])))), true
	case "f26dot6.to_f32":
		return f32_text(f26_dot6_to_f32(F26_Dot6(arg_int(a[0])))), true
	case "f26dot6.mul":
		return int_text(f26_dot6_mul(F26_Dot6(arg_int(a[0])), F26_Dot6(arg_int(a[1])))), true
	case "f26dot6.div":
		return int_text(f26_dot6_div(F26_Dot6(arg_int(a[0])), F26_Dot6(arg_int(a[1])))), true
	case "f48dot16.from_i64":
		return int_text(f48_dot16_from_i64(arg_int(a[0]))), true
	case "f48dot16.from_i32":
		return int_text(f48_dot16_from_i32(i32(arg_int(a[0])))), true
	case "f48dot16.to_i64":
		return int_text(f48_dot16_to_i64(F48_Dot16(arg_int(a[0])))), true
	case "f48dot16.to_i32":
		return int_text(f48_dot16_to_i32(F48_Dot16(arg_int(a[0])))), true
	case "f48dot16.to_f32":
		return f32_text(f48_dot16_to_f32(F48_Dot16(arg_int(a[0])))), true
	case "f48dot16.to_fixed":
		return int_text(f48_dot16_to_fixed(F48_Dot16(arg_int(a[0])))), true
	case "fword.apply_delta":
		return f32_text(f_word_apply_delta(F_Word(arg_int(a[0])), F48_Dot16(arg_int(a[1])))), true
	case "ufword.apply_delta":
		return f32_text(uf_word_apply_delta(Uf_Word(arg_int(a[0])), F48_Dot16(arg_int(a[1])))), true
	case "fword.display":
		return text(f_word_format, F_Word(arg_int(a[0]))), true
	case "ufword.display":
		return text(uf_word_format, Uf_Word(arg_int(a[0]))), true
	}
	return "", false
}

eval_integers :: proc(op: string, a: []string) -> (got: string, known: bool) {
	switch op {
	case "int24.new":
		return int_text(int24_to_i32(int24_make(i32(arg_int(a[0]))))), true
	case "int24.checked_new":
		v, ok := int24_make_checked(i32(arg_int(a[0])))
		return int_text(int24_to_i32(v)) if ok else "None", true
	case "int24.to_be_bytes":
		bytes := int24_make(i32(arg_int(a[0]))).be
		return hex_text(bytes[:]), true
	case "int24.display":
		return text(int24_format, int24_make(i32(arg_int(a[0])))), true
	case "int24.from_be_bytes":
		return int_text(int24_to_i32(int24_from_be_bytes(arg_raw(3, a[0])))), true
	case "uint24.new":
		return int_text(uint24_to_u32(uint24_make(u32(arg_int(a[0]))))), true
	case "uint24.checked_new":
		v, ok := uint24_make_checked(u32(arg_int(a[0])))
		return int_text(uint24_to_u32(v)) if ok else "None", true
	case "uint24.to_be_bytes":
		bytes := uint24_make(u32(arg_int(a[0]))).be
		return hex_text(bytes[:]), true
	case "uint24.display":
		return text(uint24_format, uint24_make(u32(arg_int(a[0])))), true
	case "uint24.from_be_bytes":
		return int_text(uint24_to_u32(uint24_from_be_bytes(arg_raw(3, a[0])))), true
	case "uint24.try_from":
		v, err := uint24_try_from_int(int(arg_u64(a[0])))
		if err != .None {
			return text(try_from_uint24_error_format, err), true
		}
		return int_text(uint24_to_u32(v)), true
	case "glyphid24.new":
		return int_text(glyph_id24_to_u32(glyph_id24_make(u32(arg_int(a[0]))))), true
	case "glyphid24.checked_new":
		v, ok := glyph_id24_make_checked(u32(arg_int(a[0])))
		return int_text(glyph_id24_to_u32(v)) if ok else "None", true
	case "glyphid24.display":
		return text(glyph_id24_format, glyph_id24_make(u32(arg_int(a[0])))), true
	case "glyphid24.from_be_bytes":
		return int_text(glyph_id24_to_u32(glyph_id24_from_be_bytes(arg_raw(3, a[0])))), true
	case "glyphid.display":
		return text(glyph_id_format, Glyph_Id(u32(arg_int(a[0])))), true
	case "glyphid16.display":
		return text(glyph_id16_format, Glyph_Id16(u16(arg_int(a[0])))), true
	case "glyphid16.try_from":
		v, err := glyph_id16_try_from_glyph_id(Glyph_Id(u32(arg_int(a[0]))))
		if err != nil {
			return text(try_from_glyph_id_error_format, err), true
		}
		return int_text(u16(v)), true
	case "glyphid24.try_from":
		v, err := glyph_id24_try_from_glyph_id(Glyph_Id(u32(arg_int(a[0]))))
		if err != nil {
			return text(try_from_glyph_id_error_format, err), true
		}
		return int_text(glyph_id24_to_u32(v)), true
	case "nameid.debug":
		return text(name_id_debug_format, Name_Id(u16(arg_int(a[0])))), true
	case "nameid.display":
		return text(name_id_format, Name_Id(u16(arg_int(a[0])))), true
	case "nameid.is_reserved":
		return fmt.tprint(name_id_is_reserved(Name_Id(u16(arg_int(a[0]))))), true
	case "nameid.checked_add":
		v, ok := name_id_checked_add(Name_Id(u16(arg_int(a[0]))), u16(arg_int(a[1])))
		return int_text(u16(v)) if ok else "None", true
	}
	return "", false
}

invalid_tag_text :: proc(err: Invalid_Tag) -> string {
	return fmt.tprintf("Err %s", text(invalid_tag_format, err))
}

eval_tags :: proc(op: string, a: []string) -> (got: string, known: bool) {
	switch op {
	case "tag.new_checked":
		tag, err := tag_make_checked(arg_bytes(a[0]))
		if err != nil {
			return invalid_tag_text(err), true
		}
		bytes := ([4]u8)(tag)
		return hex_text(bytes[:]), true
	case "tag.validate":
		err := tag_validate(Tag(arg_raw(4, a[0])))
		return invalid_tag_text(err) if err != nil else "Ok", true
	case "tag.display":
		return text(tag_format, Tag(arg_raw(4, a[0]))), true
	case "tag.debug":
		return text(tag_debug_format, Tag(arg_raw(4, a[0]))), true
	case "tag.from_u32":
		bytes := ([4]u8)(tag_from_u32(u32(arg_int(a[0]))))
		return hex_text(bytes[:]), true
	case "tag.cmp":
		return order_text(tag_cmp(Tag(arg_raw(4, a[0])), Tag(arg_raw(4, a[1])))), true
	}
	return "", false
}

eval_versions :: proc(op: string, a: []string) -> (got: string, known: bool) {
	switch op {
	case "version16dot16.new":
		return int_text(u32(version16_dot16_make(u16(arg_int(a[0])), u16(arg_int(a[1]))))), true
	case "version16dot16.to_major_minor":
		major, minor := version16_dot16_to_major_minor(Version16_Dot16(arg_int(a[0])))
		return fmt.tprintf("%d,%d", major, minor), true
	case "version16dot16.display":
		return text(version16_dot16_format, Version16_Dot16(arg_int(a[0]))), true
	case "version16dot16.debug":
		return text(version16_dot16_debug_format, Version16_Dot16(arg_int(a[0]))), true
	case "version16dot16.compatible":
		return fmt.tprint(version16_dot16_compatible(Version16_Dot16(arg_int(a[0])), Version16_Dot16(arg_int(a[1])))),
			true
	case "version16dot16.compatible_tuple2":
		return fmt.tprint(
				version16_dot16_compatible_tuple2(
					Version16_Dot16(arg_int(a[0])),
					u16(arg_int(a[1])),
					u16(arg_int(a[2])),
				),
			),
			true
	case "majorminor.display":
		return text(major_minor_format, Major_Minor{u16(arg_int(a[0])), u16(arg_int(a[1]))}), true
	case "majorminor.compatible":
		m := Major_Minor{u16(arg_int(a[0])), u16(arg_int(a[1]))}
		other_major, other_minor := u16(arg_int(a[2])), u16(arg_int(a[3]))
		compatible := major_minor_compatible(m, Major_Minor{other_major, other_minor})
		if compatible != major_minor_compatible_tuple2(m, other_major, other_minor) {
			return "tuple2 differs", true
		}
		return fmt.tprint(compatible), true
	case "u16.compatible":
		return fmt.tprint(u16_compatible(u16(arg_int(a[0])), u16(arg_int(a[1])))), true
	}
	return "", false
}

// `Big_Endian(T)` over the raw bytes of `s`, after checking that `T`'s
// `scalar_to_raw` gives the bytes back.
be_of :: proc($T: typeid, s: string) -> (be: Big_Endian(T), round_trips: bool) {
	be = Big_Endian(T){arg_raw(size_of(T), s)}
	return be, big_endian_from(big_endian_get(be)).raw == be.raw
}

// The oracle's text of a `Big_Endian` read, or of its failure to write back.
be_text :: proc($T: typeid, s: string, repr: proc(v: T) -> string) -> string {
	be, round_trips := be_of(T, s)
	if !round_trips {
		return "to_raw differs"
	}
	return repr(big_endian_get(be))
}

// `be_text` of an integer-valued `T`.
be_int_text :: proc($T: typeid, s: string) -> string {
	be, round_trips := be_of(T, s)
	if !round_trips {
		return "to_raw differs"
	}
	return int_text(big_endian_get(be))
}

// The Display (or Debug) text of `Big_Endian(T)` over the raw bytes of `s`.
be_format_text :: proc($T: typeid, s: string, debug: bool) -> string {
	be, _ := be_of(T, s)
	b := strings.builder_make(context.temp_allocator)
	if debug {
		big_endian_debug_format(&b, be)
	} else {
		big_endian_format(&b, be)
	}
	return strings.to_string(b)
}

be_cmp_text :: proc($T: typeid, a: []string) -> string {
	x, _ := be_of(T, a[0])
	y, _ := be_of(T, a[1])
	return order_text(big_endian_cmp(x, y))
}

nullable_text :: proc(v: Nullable($T)) -> string {
	return fmt.tprintf("%d,%v", offset_u32(v.offset), nullable_is_null(v))
}

offset_u32 :: proc {
	offset16_to_u32,
	offset24_to_u32,
	offset32_to_u32,
}

eval_big_endian :: proc(op: string, a: []string) -> (got: string, known: bool) {
	switch op {
	case "be.u8":
		return be_int_text(u8, a[0]), true
	case "be.i8":
		return be_int_text(i8, a[0]), true
	case "be.u16":
		return be_int_text(u16, a[0]), true
	case "be.i16":
		return be_int_text(i16, a[0]), true
	case "be.u32":
		return be_int_text(u32, a[0]), true
	case "be.i32":
		return be_int_text(i32, a[0]), true
	case "be.i64":
		return be_int_text(i64, a[0]), true
	case "be.uint24":
		return be_text(Uint24, a[0], proc(v: Uint24) -> string {return int_text(uint24_to_u32(v))}), true
	case "be.int24":
		return be_text(Int24, a[0], proc(v: Int24) -> string {return int_text(int24_to_i32(v))}), true
	case "be.f2dot14":
		return be_int_text(F2_Dot14, a[0]), true
	case "be.f4dot12":
		return be_int_text(F4_Dot12, a[0]), true
	case "be.f6dot10":
		return be_int_text(F6_Dot10, a[0]), true
	case "be.fixed":
		return be_int_text(Fixed, a[0]), true
	case "be.fword":
		return be_int_text(F_Word, a[0]), true
	case "be.ufword":
		return be_int_text(Uf_Word, a[0]), true
	case "be.glyphid16":
		return be_int_text(Glyph_Id16, a[0]), true
	case "be.glyphid24":
		return be_text(Glyph_Id24, a[0], proc(v: Glyph_Id24) -> string {return int_text(glyph_id24_to_u32(v))}), true
	case "be.longdatetime":
		return be_text(Long_Date_Time, a[0], proc(v: Long_Date_Time) -> string {return int_text(i64(v))}), true
	case "be.nameid":
		return be_int_text(Name_Id, a[0]), true
	case "be.offset16":
		return be_text(Offset16, a[0], proc(v: Offset16) -> string {return int_text(u32(v))}), true
	case "be.offset24":
		return be_text(Offset24, a[0], proc(v: Offset24) -> string {return int_text(offset24_to_u32(v))}), true
	case "be.offset32":
		return be_text(Offset32, a[0], proc(v: Offset32) -> string {return int_text(u32(v))}), true
	case "be.nullable_offset16":
		return be_text(Nullable(Offset16), a[0], nullable_text), true
	case "be.nullable_offset24":
		return be_text(Nullable(Offset24), a[0], nullable_text), true
	case "be.nullable_offset32":
		return be_text(Nullable(Offset32), a[0], nullable_text), true
	case "be.tag":
		return be_text(Tag, a[0], proc(v: Tag) -> string {
				bytes := ([4]u8)(v)
				return hex_text(bytes[:])
			}), true
	case "be.version16dot16":
		return be_text(Version16_Dot16, a[0], proc(v: Version16_Dot16) -> string {
				bytes := version16_dot16_to_be_bytes(v)
				return hex_text(bytes[:])
			}), true
	case "be.majorminor":
		return be_text(Major_Minor, a[0], proc(v: Major_Minor) -> string {
				return fmt.tprintf("%d,%d", v.major, v.minor)
			}), true
	case "be.cmp.u8":
		return be_cmp_text(u8, a), true
	case "be.cmp.i8":
		return be_cmp_text(i8, a), true
	case "be.cmp.u16":
		return be_cmp_text(u16, a), true
	case "be.cmp.i16":
		return be_cmp_text(i16, a), true
	case "be.cmp.u32":
		return be_cmp_text(u32, a), true
	case "be.cmp.i32":
		return be_cmp_text(i32, a), true
	case "be.cmp.i64":
		return be_cmp_text(i64, a), true
	case "be.cmp.uint24":
		return be_cmp_text(Uint24, a), true
	case "be.cmp.int24":
		return be_cmp_text(Int24, a), true
	case "be.cmp.f2dot14":
		return be_cmp_text(F2_Dot14, a), true
	case "be.cmp.f4dot12":
		return be_cmp_text(F4_Dot12, a), true
	case "be.cmp.f6dot10":
		return be_cmp_text(F6_Dot10, a), true
	case "be.cmp.fixed":
		return be_cmp_text(Fixed, a), true
	case "be.cmp.fword":
		return be_cmp_text(F_Word, a), true
	case "be.cmp.ufword":
		return be_cmp_text(Uf_Word, a), true
	case "be.cmp.glyphid16":
		return be_cmp_text(Glyph_Id16, a), true
	case "be.cmp.glyphid24":
		return be_cmp_text(Glyph_Id24, a), true
	case "be.cmp.longdatetime":
		return be_cmp_text(Long_Date_Time, a), true
	case "be.cmp.nameid":
		return be_cmp_text(Name_Id, a), true
	case "be.cmp.offset16":
		return be_cmp_text(Offset16, a), true
	case "be.cmp.offset24":
		return be_cmp_text(Offset24, a), true
	case "be.cmp.offset32":
		return be_cmp_text(Offset32, a), true
	case "be.cmp.tag":
		return be_cmp_text(Tag, a), true
	case "be.cmp.version16dot16":
		return be_cmp_text(Version16_Dot16, a), true
	case "be.cmp.majorminor":
		return be_cmp_text(Major_Minor, a), true
	case "be.display.f2dot14":
		return be_format_text(F2_Dot14, a[0], debug = false), true
	case "be.display.fixed":
		return be_format_text(Fixed, a[0], debug = false), true
	case "be.display.int24":
		return be_format_text(Int24, a[0], debug = false), true
	case "be.display.tag":
		return be_format_text(Tag, a[0], debug = false), true
	case "be.display.nameid":
		return be_format_text(Name_Id, a[0], debug = false), true
	case "be.display.version16dot16":
		return be_format_text(Version16_Dot16, a[0], debug = false), true
	case "be.display.majorminor":
		return be_format_text(Major_Minor, a[0], debug = false), true
	case "be.debug.fixed":
		return be_format_text(Fixed, a[0], debug = true), true
	case "be.debug.tag":
		return be_format_text(Tag, a[0], debug = true), true
	case "be.debug.nameid":
		return be_format_text(Name_Id, a[0], debug = true), true
	case "be.debug.version16dot16":
		return be_format_text(Version16_Dot16, a[0], debug = true), true
	}
	return "", false
}

// The point ops of `T` over the arguments `a, b, c, d, k`: `(a, b)` and
// `(c, d)` are the points and `k` the scalar. The `_assign` forms must agree
// with the plain ones.
eval_point :: proc(
	$T: typeid,
	op: string,
	a: []string,
	arg: proc(s: string) -> T,
	repr: proc(v: T) -> string,
) -> (
	got: string,
	known: bool,
) {
	p := Point(T){arg(a[0]), arg(a[1])}
	q := Point(T){arg(a[2]), arg(a[3])}
	k := arg(a[4])
	r, assigned: Point(T)
	assigned = p
	switch op {
	case "add":
		r = point_add(p, q)
		point_add_assign(&assigned, q)
	case "sub":
		r = point_sub(p, q)
		point_sub_assign(&assigned, q)
	case "mul":
		r = point_mul(p, q)
		point_mul_assign(&assigned, q)
	case "mul_scalar":
		r = point_mul_scalar(p, k)
		point_mul_assign_scalar(&assigned, k)
	case "div":
		r = point_div(p, q)
		point_div_assign(&assigned, q)
	case "div_scalar":
		r = point_div_scalar(p, k)
		point_div_assign_scalar(&assigned, k)
	case "neg":
		r = point_neg(p)
		assigned = r
	case:
		return "", false
	}
	if transmute([size_of(Point(T))]u8)r != transmute([size_of(Point(T))]u8)assigned {
		return "assign differs", true
	}
	return fmt.tprintf("%s,%s", repr(r.x), repr(r.y)), true
}

// The bounding box ops of `T` over the arguments `x_min, y_min, x_max,
// y_max, k`.
eval_bbox :: proc(
	$T: typeid,
	op: string,
	a: []string,
	arg: proc(s: string) -> T,
	repr: proc(v: T) -> string,
) -> (
	got: string,
	known: bool,
) {
	bb := Bounding_Box(T) {
		x_min = arg(a[0]),
		y_min = arg(a[1]),
		x_max = arg(a[2]),
		y_max = arg(a[3]),
	}
	r: Bounding_Box(T)
	switch op {
	case "normalize":
		r = bounding_box_normalize(bb)
	case "scale":
		r = bounding_box_scale(bb, arg(a[4]))
	case "is_normalized":
		return fmt.tprint(bounding_box_is_normalized(bb)), true
	case:
		return "", false
	}
	return fmt.tprintf("%s,%s,%s,%s", repr(r.x_min), repr(r.y_min), repr(r.x_max), repr(r.y_max)), true
}

// The matrix ops of `T` over 6 elements of `a`, 6 of `b`, then `x, y`.
eval_matrix :: proc(
	$T: typeid,
	op: string,
	args: []string,
	arg: proc(s: string) -> T,
	repr: proc(v: T) -> string,
) -> (
	got: string,
	known: bool,
) {
	ea, eb: [6]T
	for i in 0 ..< 6 {
		ea[i] = arg(args[i])
		eb[i] = arg(args[6 + i])
	}
	a := matrix_from_elements(ea)
	b := matrix_from_elements(eb)
	x, y := arg(args[12]), arg(args[13])
	switch op {
	case "mul":
		r := matrix_mul(a, b)
		assigned := a
		matrix_mul_assign(&assigned, b)
		if transmute([size_of(Matrix(T))]u8)r != transmute([size_of(Matrix(T))]u8)assigned {
			return "assign differs", true
		}
		e := matrix_elements(&r)
		return fmt.tprintf(
				"%s,%s,%s,%s,%s,%s",
				repr(e[0]),
				repr(e[1]),
				repr(e[2]),
				repr(e[3]),
				repr(e[4]),
				repr(e[5]),
			),
			true
	case "transform":
		tx, ty := matrix_transform(&a, x, y)
		return fmt.tprintf("%s,%s", repr(tx), repr(ty)), true
	case "mul_point":
		p := matrix_mul_point(a, Point(T){x, y})
		return fmt.tprintf("%s,%s", repr(p.x), repr(p.y)), true
	}
	return "", false
}

eval_geometry :: proc(op: string, a: []string) -> (got: string, known: bool) {
	dot := strings.index_byte(op, '.')
	kind, name := op[:dot], op[dot + 1:]
	fixed_arg :: proc(s: string) -> Fixed {return Fixed(arg_int(s))}
	fixed_text :: proc(v: Fixed) -> string {return int_text(v)}
	f26_text :: proc(v: F26_Dot6) -> string {return int_text(v)}
	i32_text :: proc(v: i32) -> string {return int_text(v)}
	f26_arg :: proc(s: string) -> F26_Dot6 {return F26_Dot6(arg_int(s))}
	i32_arg :: proc(s: string) -> i32 {return i32(arg_int(s))}
	switch kind {
	case "point_f32":
		return eval_point(f32, name, a, arg_f32, f32_text)
	case "point_fixed":
		return eval_point(Fixed, name, a, fixed_arg, fixed_text)
	case "point_f26dot6":
		return eval_point(F26_Dot6, name, a, f26_arg, f26_text)
	case "point_i32":
		return eval_point(i32, name, a, i32_arg, i32_text)
	case "bbox_f32":
		return eval_bbox(f32, name, a, arg_f32, f32_text)
	case "bbox_i32":
		return eval_bbox(i32, name, a, i32_arg, i32_text)
	case "bbox_fixed":
		return eval_bbox(Fixed, name, a, fixed_arg, fixed_text)
	case "matrix_f32":
		return eval_matrix(f32, name, a, arg_f32, f32_text)
	case "matrix_f64":
		return eval_matrix(f64, name, a, arg_f64, f64_text)
	case "matrix_fixed":
		return eval_matrix(Fixed, name, a, fixed_arg, fixed_text)
	}
	return "", false
}

@(test)
port__fixed__fixed_point_matches_font_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(
		t,
		{"f2dot14.", "f4dot12.", "f6dot10.", "fixed.", "f26dot6.", "f48dot16.", "fword.", "ufword."},
		eval_fixed_point,
	)
}

@(test)
port__int24__integers_and_ids_match_font_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, {"int24.", "uint24.", "glyphid", "nameid."}, eval_integers)
}

@(test)
port__tag__tags_match_font_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, {"tag."}, eval_tags)
}

@(test)
port__version__versions_match_font_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, {"version16dot16.", "majorminor.", "u16."}, eval_versions)
}

@(test)
port__raw__big_endian_reads_match_font_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, {"be."}, eval_big_endian)
}

@(test)
port__point__geometry_matches_font_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, {"point_", "bbox_", "matrix_"}, eval_geometry)
}
