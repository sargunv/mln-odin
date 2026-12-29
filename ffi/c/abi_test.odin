#+test
#+private file
package mln_ffi_c

import "core:math"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support/testkit"

Options :: struct {
	size:   u32,
	first:  u32,
	second: u64,
}

OPTIONS_NAME :: "options"
OPTIONS_FIRST_SIZE :: 8

// `read_sized` for `Options`, whose first version ends after `first`.
read_options :: proc(pointer: ^Options) -> (value: Options, err: Error) {
	read_prefix((^u32)(pointer), OPTIONS_NAME, OPTIONS_FIRST_SIZE, ([^]u8)(&value), size_of(Options)) or_return
	return value, nil
}

// `write_sized` for `Options`.
write_options :: proc(pointer: ^Options, value: ^Options) -> Error {
	return write_prefix((^u32)(pointer), OPTIONS_NAME, OPTIONS_FIRST_SIZE, ([^]u8)(value), size_of(Options))
}

@(test)
abi__tests__a_read_zeroes_what_an_older_caller_left_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	older := Options {
		size   = 8,
		first  = 3,
		second = 9,
	}
	read, err := read_options(&older)
	testing.expect(t, err == nil)
	testing.expect_value(t, read, Options{size = 8, first = 3, second = 0})

	current := older
	current.size = size_of(Options)
	read, err = read_options(&current)
	testing.expect(t, err == nil)
	testing.expect_value(t, read, current)
}

@(test)
abi__tests__a_read_rejects_a_size_below_the_first_and_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	small := Options {
		size = 4,
	}
	_, err := read_options(&small)
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "options.size is too small")
	_, err = read_options((^Options)(nil))
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "options must not be null")
}

@(test)
abi__tests__a_write_stays_within_the_callers_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := Options {
		size   = 99,
		first  = 1,
		second = 2,
	}
	older := Options {
		size   = 8,
		first  = 0,
		second = 7,
	}
	testing.expect(t, write_options(&older, &value) == nil)
	testing.expect_value(t, older, Options{size = 8, first = 1, second = 7})

	current := Options {
		size = size_of(Options),
	}
	testing.expect(t, write_options(&current, &value) == nil)
	testing.expect_value(t, current, Options{size = size_of(Options), first = 1, second = 2})

	small: Options
	testing.expect(t, write_options(&small, &value) != nil)
}

// `Fourth` is the bit that `KNOWN_OPTIONS_FIELDS` leaves out.
Options_Field :: enum u32 {
	First,
	Second,
	Third,
	Fourth,
}

Options_Fields :: distinct bit_set[Options_Field;u32]

KNOWN_OPTIONS_FIELDS :: Options_Fields{.First, .Second, .Third}

@(test)
abi__tests__fields_select_the_set_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	fields, err := check_fields(Options_Fields{.First, .Third}, KNOWN_OPTIONS_FIELDS, "options.fields")
	testing.expect(t, err == nil)
	testing.expect(t, .First in fields)
	testing.expect(t, .Second not_in fields)
	_, err = check_fields(Options_Fields{.First, .Fourth}, KNOWN_OPTIONS_FIELDS, "options.fields")
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "options.fields has unknown bits 0x8")
}

@(test)
abi__tests__enum_values_stay_in_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	value, err := enum_value(u32(2), 1, 3, "mode")
	testing.expect(t, err == nil)
	testing.expect_value(t, value, 2)
	_, err = enum_value(u32(0), 1, 3, "mode")
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "mode 0 is out of range")
	_, err = enum_value(u32(4), 1, 3, "mode")
	testing.expect(t, err != nil)
}

@(test)
abi__tests__durations_stay_within_the_native_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_duration :: proc(
		t: ^testing.T,
		duration: time.Duration,
		err: Error,
		expected: time.Duration,
		loc := #caller_location,
	) {
		testing.expect(t, err == nil, loc = loc)
		testing.expect_value(t, duration, expected, loc = loc)
	}
	duration, err := duration_ms(0.0, "d")
	expect_duration(t, duration, err, 0)
	duration, err = duration_ms(1.5, "d")
	expect_duration(t, duration, err, 1_500 * time.Microsecond)
	duration, err = duration_ms(300.0, "d")
	expect_duration(t, duration, err, 300 * time.Millisecond)
	for bad in ([?]f64{-1.0, math.nan_f64(), math.inf_f64(1), 1e300, f64(max(u64)) / 1e6}) {
		_, err = duration_ms(bad, "d")
		testing.expectf(t, err != nil, "%v", bad)
	}
	_, err = positive_duration_ms(0.0, "d")
	testing.expect(t, err != nil)
	duration, err = positive_duration_ms(2.5, "d")
	expect_duration(t, duration, err, 2_500 * time.Microsecond)
}

@(test)
abi__tests__unit_beziers_check_finite_and_x_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	valid := mln_unit_bezier {
		x1 = 0.1,
		y1 = -0.5,
		x2 = 0.9,
		y2 = 1.5,
	}
	interpolator, err := unit_bezier(valid, "easing")
	testing.expect(t, err == nil)
	testing.expect_value(t, interpolator.control_points, [4]f64{0.1, -0.5, 0.9, 1.5})
	bad := [4]mln_unit_bezier{valid, valid, valid, valid}
	bad[0].x1 = -0.1
	bad[1].x2 = 1.1
	bad[2].y1 = math.nan_f64()
	bad[3].y2 = math.inf_f64(1)
	for bezier in bad {
		_, err = unit_bezier(bezier, "easing")
		testing.expect(t, err != nil)
	}
}

@(test)
abi__tests__colors_check_finite_and_unit_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	valid := mln_color {
		r = 0.25,
		g = 0.5,
		b = 0.75,
		a = 1.0,
	}
	got, err := color(valid, "clear_color")
	testing.expect(t, err == nil)
	testing.expect_value(t, got, mln_style.color_rgba(0.25, 0.5, 0.75, 1.0))
	got, err = color(mln_color{r = 0.0, g = 0.0, b = 0.0, a = 0.0}, "clear_color")
	testing.expect(t, err == nil)
	testing.expect_value(t, got, mln_style.Color{})
	bad := [4]mln_color{valid, valid, valid, valid}
	bad[0].r = -0.1
	bad[1].g = 1.1
	bad[2].b = math.nan_f32()
	bad[3].a = math.inf_f32(1)
	for c in bad {
		_, err = color(c, "clear_color")
		testing.expect(t, err != nil)
	}
}

// A header struct whose masked-out members the caller left uninitialized: a
// read doesn't touch them.
@(test)
port__abi__a_read_leaves_unmasked_members_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	Raw :: struct #raw_union {
		bytes:   [size_of(mln_map_options)]u8,
		options: mln_map_options,
	}
	raw: Raw
	for &b in raw.bytes {
		b = 0xAA
	}
	raw.options.size = size_of(mln_map_options)
	raw.options.fields = {.PREFETCH_ZOOM_DELTA}
	raw.options.prefetch_zoom_delta = 3
	read, err := read_sized(&raw.options)
	testing.expect(t, err == nil)
	fields, fields_err := check_fields(read.fields, KNOWN_MAP_OPTION_FIELDS, "mln_map_options.fields")
	testing.expect(t, fields_err == nil)
	testing.expect(t, .PREFETCH_ZOOM_DELTA in fields)
	testing.expect_value(t, read.prefetch_zoom_delta, 3)
	testing.expect(t, .CENTER_CLAMPED_TO_GROUND not_in fields)
	testing.expect(t, .PADDING not_in fields)

	// `size` is read before anything else, and a header struct names itself.
	raw.options.size = size_of(mln_map_options) - 1
	_, err = read_sized(&raw.options)
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "mln_map_options.size is too small")
	testing.expect(t, check_out_size(&raw.options) != nil)
	raw.options.size = size_of(mln_map_options)
	testing.expect(t, check_out_size(&raw.options) == nil)
}

// The whole texts of the checks, and the bounds that a value may still have.
@(test)
port__abi__checks_name_the_value_and_take_its_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	for bound in ([?]u32{1, 3}) {
		value, err := enum_value(bound, 1, 3, "mode")
		testing.expect(t, err == nil && value == bound)
	}
	_, enum_err := enum_value(mln_render_mode(9), .PARTIAL, .FULL, "options.mode")
	testing.expect_value(t, enum_err.message, "options.mode 9 is out of range")

	_, duration_err := duration_ms(-1.0, "options.duration_ms")
	testing.expect_value(
		t,
		duration_err.message,
		"options.duration_ms must be finite, not negative, and fit the native duration range",
	)
	_, duration_err = positive_duration_ms(0.0, "options.duration_ms")
	testing.expect_value(
		t,
		duration_err.message,
		"options.duration_ms must be positive and fit the native duration range",
	)
	for bad in ([?]f64{-1.0, math.nan_f64(), math.inf_f64(1), f64(max(u64)) / 1e6}) {
		_, duration_err = positive_duration_ms(bad, "d")
		testing.expectf(t, duration_err != nil, "%v", bad)
	}
	// The nearest whole nanosecond, and the most that a duration holds.
	duration: time.Duration
	duration, _ = duration_ms(0.0000015, "d")
	testing.expect_value(t, duration, time.Duration(2))
	duration, _ = positive_duration_ms(0.0000025, "d")
	testing.expect_value(t, duration, time.Duration(3))
	duration, _ = duration_ms(1.8e13, "d")
	testing.expect_value(t, duration, max(time.Duration))
	duration, _ = positive_duration_ms(1.8e13, "d")
	testing.expect_value(t, duration, max(time.Duration))

	_, bezier_err := unit_bezier(mln_unit_bezier{x1 = 2.0}, "easing")
	testing.expect_value(t, bezier_err.message, "easing x values must be within [0, 1] and all values must be finite")
	_, color_err := color(mln_color{a = 2.0}, "clear_color")
	testing.expect_value(t, color_err.message, "clear_color channels must be finite and within [0, 1]")
}
