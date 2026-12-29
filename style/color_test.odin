#+test
#+private file
package mln_style

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import mln_wire "mln:wire"

// `parse` keeps straight channels; `to_premultiplied` premultiplies and
// `to_array` scales to 0..255, even where alpha is 0.
@(test)
color__tests__parse_and_views_preserve_straight_and_premultiplied_channels :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		css:           string,
		premultiplied: [4]f32,
		straight:      [4]f64,
	} {
		{"rgba(255, 0, 0, 0.5)", {0.5, 0.0, 0.0, 0.5}, {255.0, 0.0, 0.0, 0.5}},
		{"rgba(255, 51, 0, 1)", {1.0, 0.2, 0.0, 1.0}, {255.0, 51.0, 0.0, 1.0}},
		{"rgba(255, 0, 0, 0)", {0.0, 0.0, 0.0, 0.0}, {255.0, 0.0, 0.0, 0.0}},
	}
	for c_ in cases {
		c, ok := color_parse(c_.css)
		if !testing.expect(t, ok, c_.css) {
			return
		}
		testkit.expect_abs_diff_eq(t, color_to_premultiplied(c), c_.premultiplied, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, color_to_array(c), c_.straight, epsilon = 1e-3)
	}
}

// The `rgba` channels `color_serialize` writes for `c`, which must be an
// `["rgba", r, g, b, a]` array.
serialized_rgba :: proc(t: ^testing.T, c_: Color, loc := #caller_location) -> (rgba_: [4]f64) {
	value := color_serialize(c_, context.temp_allocator)
	a, is_array := value.([dynamic]Feature_Value)
	if !testing.expect(t, is_array, "not an array", loc = loc) {
		return
	}
	if !testing.expect(t, len(a) >= 5, "fewer than 5 elements", loc = loc) {
		return
	}
	head, is_string := a[0].(string)
	testing.expect(t, is_string && head == "rgba", "a[0] is not \"rgba\"", loc = loc)
	n :: proc(t: ^testing.T, v: Feature_Value, loc: runtime.Source_Code_Location) -> f64 {
		d, is_double := v.(f64)
		testing.expect(t, is_double, "not a number", loc = loc)
		return d
	}
	return {n(t, a[1], loc), n(t, a[2], loc), n(t, a[3], loc), n(t, a[4], loc)}
}

// What `serialize` and `serialize_string` write parses back to the exact
// same color, for sRGB, translucent, transparent, and wide-gamut colors.
@(test)
color__tests__serialize_round_trips_srgb_and_wide_gamut_colors :: proc(t: ^testing.T) {
	testkit.begin(t)
	srgb_css := [?]string {
		"red",
		"rgba(255, 0, 0, 0.5)",
		"rgba(170, 255, 0, 0.6)",
		"rgba(1, 2, 3, 0.678)",
		"rgba(9, 0, 0, 0.2)",
		"rgba(255, 0, 0, 0)",
		"#123456",
	}
	for css in srgb_css {
		c, ok := color_parse(css)
		if !testing.expect(t, ok, css) {
			return
		}
		rgba_ := serialized_rgba(t, c)
		r, g, b, a := rgba_[0], rgba_[1], rgba_[2], rgba_[3]
		testing.expectf(t, color_from_straight({r / 255.0, g / 255.0, b / 255.0}, a) == c, "%s", css)
		reparsed, reparsed_ok := color_parse(color_serialize_string(c, context.temp_allocator))
		testing.expect(t, reparsed_ok && reparsed == c, css)
	}
	half_red, half_red_ok := color_parse("rgba(255, 0, 0, 0.5)")
	if !testing.expect(t, half_red_ok) {
		return
	}
	testing.expect_value(t, serialized_rgba(t, half_red), [4]f64{255.0, 0.0, 0.0, 0.5})
	dark, dark_ok := color_parse("rgba(1, 2, 3, 0.678)")
	if !testing.expect(t, dark_ok) {
		return
	}
	testing.expect_value(t, serialized_rgba(t, dark), [4]f64{1.0, 2.0, 3.0, f64(f32(0.678))})

	wide_gamut_css := [?]string {
		"color(display-p3 0 1 0)",
		"color(display-p3 0 1 0 / 0.5)",
		"color(display-p3 0 1 0 / 0)",
		"color(display-p3 -0.1 -0.1 -0.1)",
		"color(display-p3 1.2 -0.1 0.3)",
		"oklch(0.7 0.3 140)",
		"oklab(0.7 -0.229813 0.192836)",
	}
	wide_gamut: [len(wide_gamut_css)]Color
	for text, i in wide_gamut_css {
		parsed, ok := color_parse(text)
		if !testing.expect(t, ok, text) {
			return
		}
		wide_gamut[i] = parsed
	}
	for c in wide_gamut {
		css := color_serialize_string(c, context.temp_allocator)
		testing.expectf(t, strings.has_prefix(css, "color(display-p3 "), "%s", css)
		value := color_serialize(c, context.temp_allocator)
		expr, is_array := value.([dynamic]Feature_Value)
		if !testing.expect(t, is_array, "not an array") {
			return
		}
		testing.expect_value(t, len(expr), 2)
		if len(expr) == 2 {
			head, head_is_string := expr[0].(string)
			tail, tail_is_string := expr[1].(string)
			testing.expect(t, head_is_string && head == "to-color")
			testing.expect(t, tail_is_string && tail == css)
		}
		reparsed, ok := color_parse(css)
		if !testing.expectf(t, ok, "failed to reparse %s", css) {
			return
		}
		testing.expectf(t, reparsed == c, "%s", css)
		testing.expect_value(t, color_serialize_string(reparsed, context.temp_allocator), css)
	}

	// Exact-zero channels alongside out-of-gamut channels, and large
	// channel ratios, round-trip through Display P3 within f32 matrix noise.
	for c in ([?]Color{color_rgba(0.0, 1.2, 0.0, 1.0), color_rgba(80_000.0, 0.5, 0.2, 1.0)}) {
		css := color_serialize_string(c, context.temp_allocator)
		reparsed, ok := color_parse(css)
		if !testing.expectf(t, ok, "failed to reparse %s", css) {
			return
		}
		testkit.expect_abs_diff_eq(t, color_straight_rgba(reparsed), color_straight_rgba(c), epsilon = 1e-5)
	}
}

// `actual` is the premultiplied sRGB color `r, g, b, a`, within 1e-5.
assert_color :: proc(t: ^testing.T, actual: Color, expected: [4]f32, loc := #caller_location) {
	testkit.expect_abs_diff_eq(t, expected, color_to_premultiplied(actual), epsilon = 1e-5, loc = loc)
}

// A transparent color keeps its straight channels: they blend, survive
// multiplying alpha to 0, and cross the wire to a worker with the color.
@(test)
color__tests__a_transparent_color_keeps_its_channels :: proc(t: ^testing.T) {
	testkit.begin(t)
	red, red_ok := color_parse("rgba(255,0,0,0)")
	if !testing.expect(t, red_ok) {
		return
	}
	assert_color(t, color_interpolate(red, COLOR_BLUE, 0.5, .Rgb), {0.25, 0.0, 0.25, 0.5})
	testing.expect_value(t, color_mul(COLOR_RED, 0.0), red)
	blue, blue_ok := color_parse("rgba(0,0,255,0)")
	if !testing.expect(t, blue_ok) {
		return
	}
	transparent := color_interpolate(red, blue, 0.5, .Rgb)
	testing.expect_value(t, color_to_array(transparent), [4]f64{127.5, 0.0, 127.5, 0.0})
	// mln_wire's own `to_bytes` and `from_slice` don't know a `Color`.
	w := mln_wire.writer_make()
	wire_write(&red, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	if !testing.expect_value(t, err, nil) {
		return
	}
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	crossed, crossed_ok := wire_read(Color, &r)
	testing.expect(t, crossed_ok)
	testing.expect_value(t, len(r.bytes), 0)
	testing.expect_value(t, crossed, red)
}

// An overshooting easing blends past either end, and the alpha stays
// in `0..=1` in every color space.
@(test)
color__tests__a_blend_past_either_end_keeps_its_alpha_in_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	transparent, ok := color_parse("rgba(0,0,0,0)")
	if !testing.expect(t, ok) {
		return
	}
	for space in ([?]Color_Space{.Rgb, .Lab, .Hcl, .Oklch, .Oklab}) {
		for c in ([?]struct {
				position: f64,
				alpha:    f32,
			}{{1.625, 1.0}, {-0.625, 0.0}}) {
			blend := color_interpolate(transparent, COLOR_BLACK, c.position, space)
			testing.expectf(
				t,
				color_straight_rgba(blend)[3] == c.alpha,
				"%s at %v",
				color_space_debug_names[space],
				c.position,
			)
		}
	}
}

// A color outside sRGB clips channel by channel, and interpolation reads
// it unclipped, lightness below 0 included.
@(test)
color__tests__interpolation_reads_a_color_outside_srgb_unclipped :: proc(t: ^testing.T) {
	testkit.begin(t)
	green, ok := color_parse("color(display-p3 0 1 0)")
	if !testing.expect(t, ok) {
		return
	}
	assert_color(t, green, {0.0, 1.0, 0.0, 1.0})
	// Halfway to white from (-0.511_605, 1.018_266, -0.310_675), not from (0, 1, 0).
	assert_color(t, color_interpolate(green, COLOR_WHITE, 0.5, .Rgb), {0.244_197_5, 1.0, 0.344_662_7, 1.0})
	// Halfway from darker than black to as light a gray is black.
	darker_than_black, darker_ok := color_parse("color(display-p3 -0.1 -0.1 -0.1)")
	if !testing.expect(t, darker_ok) {
		return
	}
	dark_gray, gray_ok := color_parse("color(display-p3 0.1 0.1 0.1)")
	if !testing.expect(t, gray_ok) {
		return
	}
	for space in ([?]Color_Space{.Hcl, .Lab}) {
		assert_color(t, color_interpolate(darker_than_black, dark_gray, 0.5, space), {0.0, 0.0, 0.0, 1.0})
	}
}

// Tests of random input, whose results are compared by hash with those of the
// oracle. It takes the sine and cosine of a hue in one call: two calls round
// some differently.

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_byte :: proc(hash_: ^u64, b: u8) {
	hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
}

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		fnv_byte(hash_, b)
	}
}

// Hashes the bits, every NaN as one.
fnv_f64 :: proc(hash_: ^u64, value: f64) {
	fnv_u64(hash_, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
}

fnv_string :: proc(hash_: ^u64, s: string) {
	for i in 0 ..< len(s) {
		fnv_byte(hash_, s[i])
	}
	fnv_byte(hash_, 0xff)
}

// The oracle's xorshift64.
rng_next :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 13
	state^ ~= state^ >> 7
	state^ ~= state^ << 17
	return state^
}

rng_below :: proc(state: ^u64, n: int) -> int {
	return int((rng_next(state) >> 32) % u64(n))
}

// In [0, 1).
rng_unit :: proc(state: ^u64) -> f64 {
	return f64(rng_next(state) >> 11) / 9_007_199_254_740_992.0
}

rng_choice :: proc(state: ^u64, choices: []string) -> string {
	return choices[rng_below(state, len(choices))]
}

SEED :: u64(0x9e3779b97f4a7c15)

FUNCTIONS :: [?]string {
	"rgb(",
	"rgba(",
	"hsl(",
	"HSLA(",
	"oklch(",
	"oklch(",
	"oklab(",
	"OkLab(",
	"color(display-p3 ",
	"color( display-p3\t",
	"lab(",
	"rgb (",
}
SPACES :: [?]string{" ", "  ", "\t", "\u00a0", "\u3000", "\u0085"}
COMMAS :: [?]string{",", ", ", " ,", " , "}
SLASHES :: [?]string{"/", " / ", " /", "/ ", " "}
UNITS :: [?]string{"", "%", "deg", "grad", "rad", "turn", "DEG", "x", "e"}
ODD :: [?]string {
	"none",
	"",
	".",
	"+",
	"-",
	"1.",
	"-.5",
	"e5",
	"1e",
	"1e+",
	"1e999",
	"-1e999",
	"4.9e-324",
	"1.7976931348623159e308",
}

write_digits :: proc(state: ^u64, b: ^strings.Builder, max_: int) {
	last := rng_below(state, max_)
	for _ in 0 ..= last {
		strings.write_byte(b, '0' + u8(rng_below(state, 10)))
	}
}

write_number :: proc(state: ^u64, b: ^strings.Builder) {
	odd := ODD
	switch rng_below(state, 12) {
	case 0:
		strings.write_string(b, rng_choice(state, odd[:]))
		return
	case 1, 2:
		strings.write_string(b, rng_choice(state, {"-", "+"}))
	}
	kind := rng_below(state, 16)
	if kind != 1 {
		write_digits(state, b, 40 if kind == 0 else 3)
	}
	if kind < 10 {
		strings.write_byte(b, '.')
		write_digits(state, b, 800 if kind == 0 else 17)
	}
	if kind >= 14 {
		strings.write_string(b, rng_choice(state, {"e", "E"}))
		if rng_below(state, 2) == 0 {
			strings.write_string(b, rng_choice(state, {"-", "+"}))
		}
		write_digits(state, b, 1 if kind == 14 else 3)
	}
}

// Bit for bit: the straight colors of random strings, most of them malformed.
@(test)
port__color__css__random_strings_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions, spaces, commas, slashes, all_units := FUNCTIONS, SPACES, COMMAS, SLASHES, UNITS
	state := SEED
	hash_ := FNV_OFFSET
	colors := 0
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 400_000 {
		strings.builder_reset(&b)
		if rng_below(&state, 8) == 0 {
			strings.write_string(&b, rng_choice(&state, spaces[:]))
		}
		strings.write_string(&b, rng_choice(&state, functions[:]))
		by_commas := rng_below(&state, 3) == 0
		units: [3]int
		if rng_below(&state, 2) != 0 {
			units = {rng_below(&state, 3), 1, 1}
		}
		count := rng_below(&state, 5) if rng_below(&state, 16) == 0 else 3
		for i in 0 ..< count {
			if i > 0 {
				by_comma := by_commas != (rng_below(&state, 32) == 0)
				strings.write_string(&b, rng_choice(&state, commas[:] if by_comma else spaces[:]))
			}
			write_number(&state, &b)
			unit := rng_below(&state, len(all_units)) if rng_below(&state, 16) == 0 else units[i % 3]
			strings.write_string(&b, all_units[unit])
		}
		if rng_below(&state, 2) == 0 {
			by_slash := rng_below(&state, 32) >= (0 if by_commas else 16) + 1
			strings.write_string(&b, rng_choice(&state, slashes[:] if by_slash else commas[:]))
			write_number(&state, &b)
			strings.write_string(&b, rng_choice(&state, {"", "%"}))
		}
		strings.write_string(&b, "" if rng_below(&state, 32) == 0 else ")")
		if color, ok := color_parse_straight(strings.to_string(b)); ok {
			colors += 1
			for c in color {
				fnv_f64(&hash_, c)
			}
		} else {
			fnv_u64(&hash_, 1)
		}
		runtime.free_all(context.temp_allocator)
	}
	testing.expect_value(t, colors, 65059)
	testing.expectf(t, testkit.golden_hash(hash_, 0x1a67fcb449fa3b58), "0x%x", hash_)
}

rng_channel :: proc(state: ^u64) -> f32 {
	switch rng_below(state, 8) {
	case 0:
		return 0.0
	case 1:
		return 1.0
	case 2:
		return f32(rng_unit(state) * 2.0 - 0.5)
	case 3:
		return f32((rng_unit(state) - 0.5) * 1e-3)
	case 4:
		return f32(f64(rng_below(state, 256)) / 255.0)
	}
	return f32(rng_unit(state))
}

rng_color :: proc(state: ^u64) -> Color {
	r := rng_channel(state)
	g := rng_channel(state)
	b := rng_channel(state)
	if rng_below(state, 6) == 0 {
		g, b = r, r
	}
	alphas := [3]f32{0.0, 1.0, f32(rng_unit(state))}
	return color_rgba(r, g, b, alphas[rng_below(state, 3)])
}

// Bit for bit: blends of random colors in each space, and what the views and
// the serializers make of random colors.
@(test)
port__color__random_colors_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hashes: [Color_Space]u64
	for &hash_ in hashes {
		hash_ = FNV_OFFSET
	}
	for _ in 0 ..< 100_000 {
		from := rng_color(&state)
		to := rng_color(&state)
		at := rng_unit(&state) * 1.5 - 0.25
		for &hash_, space in hashes {
			for c in color_straight_rgba(color_interpolate(from, to, at, space)) {
				fnv_f64(&hash_, f64(c))
			}
		}
	}
	expected := [Color_Space]u64 {
		.Rgb   = 0x7c5b5fb5f03966a4,
		.Lab   = 0xfeeda7af6e1fe8ab,
		.Hcl   = 0xe4f58c73d164fcd5,
		.Oklch = 0x998515a30db3c05e,
		.Oklab = 0x5a87feb2d462cb81,
	}
	for hash_, space in hashes {
		testing.expectf(
			t,
			testkit.golden_hash(hash_, expected[space]),
			"%s: 0x%x",
			color_space_debug_names[space],
			hash_,
		)
	}

	hash_ := FNV_OFFSET
	for _ in 0 ..< 50_000 {
		color := rng_color(&state)
		color = color_mul(color, f32(rng_unit(&state)))
		for c in color_to_array(color) {
			fnv_f64(&hash_, c)
		}
		for c in color_to_premultiplied(color) {
			fnv_f64(&hash_, f64(c))
		}
		fnv_string(&hash_, color_stringify(color, context.temp_allocator))
		value := color_serialize(color, context.temp_allocator)
		items, is_array := value.([dynamic]Feature_Value)
		testing.expect(t, is_array)
		for item in items {
			#partial switch v in item {
			case string:
				fnv_string(&hash_, v)
			case f64:
				fnv_f64(&hash_, v)
			case:
				testing.fail(t)
			}
		}
		runtime.free_all(context.temp_allocator)
	}
	testing.expectf(t, testkit.golden_hash(hash_, 0xa60908dd0aab31ff), "0x%x", hash_)
}

// Bit for bit: blends of random numbers and locations, and interpolation
// factors.
@(test)
port__interpolate__random_values_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hash_ := FNV_OFFSET
	for i in 0 ..< 100_000 {
		at := rng_unit(&state) * 1.5 - 0.25
		a := rng_unit(&state) * 1e3 - 5e2
		b := rng_unit(&state) * 1e3 - 5e2
		fnv_f64(&hash_, interpolate(a, b, at))
		fnv_f64(&hash_, f64(interpolate(f32(a), NO_NUMBER if i % 16 == 0 else f32(b), at)))
		from, from_err := lat_lng_make(a / 6.0, a * 2.0)
		to, to_err := lat_lng_make(b / 6.0, b * 2.0)
		testing.expect(t, from_err == nil && to_err == nil)
		blend := interpolate(from, to, at)
		fnv_f64(&hash_, blend.lat)
		fnv_f64(&hash_, blend.lon)
		bases := [4]f64{1.0, 0.5, 1.5, rng_unit(&state) * 3.0}
		zoom := rng_unit(&state) * 20.0
		factor := interpolation_factor(
			bases[i % 4],
			Range(f64){min = zoom, max = zoom + f64(i % 5)},
			rng_unit(&state) * 24.0,
		)
		fnv_f64(&hash_, factor)
	}
	testing.expectf(t, testkit.golden_hash(hash_, 0x3b2c5907dd39d1e0), "0x%x", hash_)
}

// Every named color, and random strings of hex digits.
@(test)
port__color__css__names_and_hex_digits_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	hash_ := FNV_OFFSET
	for entry in named_colors {
		color, ok := color_parse_straight(entry.name)
		testing.expectf(t, ok, "%s", entry.name)
		fnv_string(&hash_, entry.name)
		for c in color {
			fnv_f64(&hash_, c)
		}
	}
	testing.expect_value(t, hash_, 0x8d63e72943099c08)

	hex_digits := "0123456789abcdefABCDEF"
	state := SEED
	hash_ = FNV_OFFSET
	colors := 0
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 100_000 {
		strings.builder_reset(&b)
		strings.write_byte(&b, '#')
		count := rng_below(&state, 10)
		for _ in 0 ..< count {
			strings.write_byte(&b, 'g' if rng_below(&state, 64) == 0 else hex_digits[rng_below(&state, 22)])
		}
		if color, ok := color_parse_straight(strings.to_string(b)); ok {
			colors += 1
			for c in color {
				fnv_f64(&hash_, c)
			}
		}
		runtime.free_all(context.temp_allocator)
	}
	testing.expect_value(t, colors, 36943)
	testing.expect_value(t, hash_, 0xcf43525086fee97b)
}

// Bit for bit: blends of colors about as gray as HCL's and OKLCH's limits
// for a hue.
@(test)
port__color__near_grays_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	gray :: proc(state: ^u64) -> Color {
		base := rng_unit(state) * 0.9
		spreads := [2]f64{3e-5, 3e-4}
		spread := spreads[rng_below(state, 2)]
		r := f32(base + rng_unit(state) * spread)
		g := f32(base + rng_unit(state) * spread)
		b := f32(base + rng_unit(state) * spread)
		return color_rgba(r, g, b, 1.0)
	}
	state := SEED
	hash_ := FNV_OFFSET
	for _ in 0 ..< 100_000 {
		from := gray(&state)
		to := gray(&state)
		at := rng_unit(&state)
		for space in ([2]Color_Space{.Hcl, .Oklch}) {
			for c in color_straight_rgba(color_interpolate(from, to, at, space)) {
				fnv_f64(&hash_, f64(c))
			}
		}
	}
	testing.expect_value(t, hash_, 0xd047c0b32a5ca748)
}

@(test)
port__color__constants_zeros_and_tags_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, COLOR_NONE, Color{r = min(f32)})
	// No channel is a negative zero, whichever way it came to be.
	neg_zero := math.copy_sign(f32(0), -1)
	zero := color_rgba(neg_zero, neg_zero, neg_zero, neg_zero)
	for c in color_straight_rgba(zero) {
		testing.expect_value(t, transmute(u32)c, 0)
	}
	testing.expect_value(t, transmute(u32)color_mul(COLOR_RED, neg_zero).a, 0)
	testing.expect_value(t, color_mul(COLOR_RED, 0.5), color_rgba(1.0, 0.0, 0.0, 0.5))
	testing.expect_value(t, COLOR_BLACK, Color{0.0, 0.0, 0.0, 1.0})
	testing.expect_value(t, COLOR_GREEN, Color{0.0, 1.0, 0.0, 1.0})
	for space, i in ([5]Color_Space{.Rgb, .Lab, .Hcl, .Oklch, .Oklab}) {
		testing.expect_value(t, int(space), i)
	}
	// The name of the color space ends at a space.
	_, parsed := color_parse("color(display-p30 0 0)")
	testing.expect(t, !parsed)
}
