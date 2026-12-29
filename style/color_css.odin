package mln_style

import "core:math"
import "core:slice"
import "core:strings"
import "mln:support"

// CSS color strings, in the syntaxes that the style spec's colors take.

// The straight red, green, blue and alpha of a CSS color string: named
// colors, `transparent`, hex with its `#`, `rgb()`, `rgba()`, `hsl()`,
// `hsla()`, `oklch()`, `oklab()` and `color(display-p3 ...)`. Red, green and
// blue are outside 0..1 for a color outside sRGB. `ok` is false when `text` is
// no color.
@(private)
css_parse :: proc(text: string) -> (rgb: Vector3, alpha: f64, ok: bool) {
	css := support.to_ascii_lowercase(support.trim(text), context.temp_allocator)
	if css == "transparent" {
		return {}, 0.0, true
	}
	if i, found := slice.binary_search_by(
		named_colors[:],
		css,
		proc(entry: Named_Colors_Entry, name: string) -> slice.Ordering {
			return slice.cmp(entry.name, name)
		},
	); found {
		return ([3]f64)(named_colors[i].rgb) / 255.0, 1.0, true
	}
	if strings.has_prefix(css, "#") {
		return parse_hex(css[1:])
	}
	open := strings.index_byte(css, '(')
	if !strings.has_suffix(css, ")") || open < 0 {
		return
	}
	function, arguments := css[:open], css[open + 1:len(css) - 1]
	switch function {
	case "rgb", "rgba":
		rgb, alpha = parse_rgb(arguments) or_return
	case "hsl", "hsla":
		rgb, alpha = parse_hsl(arguments) or_return
	case "oklch":
		c := css_components(arguments, {1.0, 0.4, 1.0}, true) or_return
		rgb = oklch_to_srgb(
			support.clamp_nan(c[0], 0.0, 1.0),
			support.max_num(c[1], 0.0),
			math.to_radians(math.mod(c[2], 360.0)),
		)
		alpha = support.clamp_nan(c[3], 0.0, 1.0)
	case "oklab":
		c := css_components(arguments, {1.0, 0.4, 0.4}, false) or_return
		rgb = oklab_via_oklch_to_srgb(support.clamp_nan(c[0], 0.0, 1.0), c[1], c[2])
		alpha = support.clamp_nan(c[3], 0.0, 1.0)
	case "color":
		// color() reads only Display P3.
		p3 := support.trim_start(arguments)
		if !strings.has_prefix(p3, "display-p3") {
			return
		}
		p3 = p3[len("display-p3"):]
		if len(support.trim_start(p3)) == len(p3) {
			return
		}
		c := css_components(p3, {1.0, 1.0, 1.0}, false) or_return
		rgb = display_p3_to_srgb(c.xyz)
		alpha = support.clamp_nan(c[3], 0.0, 1.0)
	case:
		return
	}
	return rgb, alpha, true
}

// `support.is_whitespace` in the calling convention of `strings.index_proc`.
@(private = "file")
is_whitespace_ :: proc(c_: rune) -> bool {
	return support.is_whitespace(c_)
}

// The first word of `text`, empty when there is none, and what follows it. Both
// are slices of `text`.
@(private = "file")
split_whitespace :: proc(text: string) -> (word, rest: string) {
	rest = support.trim_start(text)
	end := strings.index_proc(rest, is_whitespace_)
	if end < 0 {
		end = len(rest)
	}
	return rest[:end], rest[end:]
}

// 3, 4, 6 or 8 hex digits: red, green, blue and an optional alpha.
@(private = "file")
parse_hex :: proc(hex_: string) -> (rgb: Vector3, alpha: f64, ok: bool) {
	digits: int
	switch len(hex_) {
	case 3, 4:
		digits = 1
	case 6, 8:
		digits = 2
	case:
		return
	}
	// The channels, the alpha 255 when it's left out.
	channels := [4]u8{0, 0, 0, 255}
	for i in 0 ..< len(hex_) / digits {
		value: u8
		for c in transmute([]u8)hex_[i * digits:(i + 1) * digits] {
			digit: u8
			switch c {
			case '0' ..= '9':
				digit = c - '0'
			case 'a' ..= 'f':
				digit = c - 'a' + 10
			case 'A' ..= 'F':
				digit = c - 'A' + 10
			case:
				return
			}
			value = value * 16 + digit
		}
		// A single digit stands for itself twice: f is ff.
		channels[i] = value * 17 if digits == 1 else value
	}
	return ([3]f64)(channels.xyz) / 255.0, f64(channels[3]) / 255.0, true
}

// rgb() and hsl() read each number as the longest run of `[\de.+-]`, and
// fail when the run as a whole isn't a number.

// A value of `rgb()` or `hsl()`, and the unit after it (a slice of `text`).
@(private = "file")
legacy_value :: proc(text: string) -> (value: f64, unit: string, ok: bool) {
	end := 0
	for end < len(text) {
		switch text[end] {
		case '0' ..= '9', 'e', '.', '+', '-':
			end += 1
			continue
		}
		break
	}
	value = support.parse_f64(text[:end]) or_return
	return value, text[end:], true
}

// The alpha of `rgb()` or `hsl()`, a number or a percentage, 1 when it's
// left out.
@(private = "file")
legacy_alpha :: proc(alpha: Maybe(string)) -> (value: f64, ok: bool) {
	text, has_alpha := alpha.?
	if !has_alpha {
		return 1.0, true
	}
	unit: string
	value, unit = legacy_value(text) or_return
	switch unit {
	case "":
	case "%":
		value /= 100.0
	case:
		return {}, false
	}
	return support.clamp_nan(value, 0.0, 1.0), true
}

// The arguments of `rgb()` and `hsl()`: three values and an optional alpha,
// either all separated by spaces with the alpha after a slash, or all by
// commas. The strings are slices of `arguments`.
@(private = "file")
legacy_arguments :: proc(arguments: string) -> (values: [3]string, alpha: Maybe(string), ok: bool) {
	is_separator :: proc(c_: rune) -> bool {
		return support.is_whitespace(c_) || c_ == ',' || c_ == '/'
	}
	rest := support.trim_start(arguments)
	parts: [4]string
	separators := [3]u8{' ', ' ', ' '}
	count := 0
	for {
		end := strings.index_proc(rest, is_separator)
		if end < 0 {
			end = len(rest)
		}
		if count == len(parts) {
			return
		}
		parts[count] = rest[:end]
		count += 1
		after := rest[end:]
		trimmed := support.trim_start(after)
		if trimmed == "" {
			break
		}
		if separator := trimmed[0]; separator == ',' || separator == '/' {
			if count - 1 == len(separators) {
				return
			}
			separators[count - 1] = separator
			rest = support.trim_start(trimmed[1:])
		} else if len(trimmed) < len(after) {
			rest = trimmed
		} else {
			return
		}
	}
	values = {parts[0], parts[1], parts[2]}
	switch count {
	case 3:
		between := separators.xy
		ok = between == {' ', ' '} || between == {',', ','}
	case 4:
		alpha = parts[3]
		ok = separators == {' ', ' ', '/'} || separators == {',', ',', ','}
	}
	return
}

// `rgb()`'s arguments: red, green and blue all numbers 0..255 or all
// percentages, clamped.
@(private = "file")
parse_rgb :: proc(arguments: string) -> (rgb: Vector3, alpha: f64, ok: bool) {
	values, alpha_text := legacy_arguments(arguments) or_return
	units: [3]string
	for value, i in values {
		rgb[i], units[i] = legacy_value(value) or_return
	}
	max_: f64
	switch units {
	case {"", "", ""}:
		max_ = 255.0
	case {"%", "%", "%"}:
		max_ = 100.0
	case:
		return
	}
	for &c in rgb {
		c = support.clamp_nan(c / max_, 0.0, 1.0)
	}
	alpha = legacy_alpha(alpha_text) or_return
	return rgb, alpha, true
}

// `hsl()`'s arguments: a hue in degrees, with or without `deg`, and the
// saturation and lightness as percentages, clamped.
@(private = "file")
parse_hsl :: proc(arguments: string) -> (rgb: Vector3, alpha: f64, ok: bool) {
	values, alpha_text := legacy_arguments(arguments) or_return
	hue, hue_unit := legacy_value(values[0]) or_return
	if hue_unit != "" && hue_unit != "deg" {
		return
	}
	saturation, saturation_unit := legacy_value(values[1]) or_return
	if saturation_unit != "%" {
		return
	}
	lightness, lightness_unit := legacy_value(values[2]) or_return
	if lightness_unit != "%" {
		return
	}
	// Deviation: an infinite hue is no angle. The spec reads it, as NaN
	// channels.
	if !support.is_finite(hue) {
		return
	}
	rgb = hsl_to_srgb(hue, support.clamp_nan(saturation, 0.0, 100.0), support.clamp_nan(lightness, 0.0, 100.0))
	alpha = legacy_alpha(alpha_text) or_return
	return rgb, alpha, true
}

// CSS Color 4's HSL to sRGB, the saturation and lightness 0..100.
@(private)
hsl_to_srgb :: proc(hue, saturation, lightness: f64) -> Vector3 {
	wrapped := math.mod(hue, 360.0)
	if wrapped < 0.0 {
		wrapped += 360.0
	}
	s, l := saturation / 100.0, lightness / 100.0
	a := s * support.min_num(l, 1.0 - l)
	f :: proc(n, hue, l, a: f64) -> f64 {
		k := math.mod(n + hue / 30.0, 12.0)
		return l - a * support.clamp_nan(support.min_num(k - 3.0, 9.0 - k), -1.0, 1.0)
	}
	return {f(0.0, wrapped, l, a), f(8.0, wrapped, l, a), f(4.0, wrapped, l, a)}
}

// CSS Color 4's oklch(), oklab() and color(display-p3 ...): space-separated
// numbers, percentages and `none` (0), an optional alpha after a slash, and
// the hue's angle units.

// `[+-]?(\d+(\.\d+)?|\.\d+)(e[+-]?\d+)?` at the start of `text`, and what
// follows it (a slice of `text`).
@(private = "file")
css_number :: proc(text: string) -> (value: f64, rest: string, ok: bool) {
	digits :: proc(text: string, from: int) -> (count: int) {
		for from + count < len(text) && text[from + count] >= '0' && text[from + count] <= '9' {
			count += 1
		}
		return
	}
	end := int(len(text) > 0 && (text[0] == '+' || text[0] == '-'))
	whole := digits(text, end)
	end += whole
	if end < len(text) && text[end] == '.' {
		fraction := digits(text, end + 1)
		if fraction == 0 {
			return
		}
		end += 1 + fraction
	} else if whole == 0 {
		return
	}
	if end < len(text) && text[end] == 'e' {
		sign := int(end + 1 < len(text) && (text[end + 1] == '+' || text[end + 1] == '-'))
		exponent := digits(text, end + 1 + sign)
		if exponent > 0 {
			end += 1 + sign + exponent
		}
	}
	value = support.parse_f64(text[:end]) or_return
	return value, text[end:], true
}

// A component: `none` is 0, a percentage that share of `percent`, and with
// `angle` an angle in degrees, its unit's turns wrapped.
@(private = "file")
css_component :: proc(text: string, percent: f64, angle: bool) -> (value: f64, ok: bool) {
	if text == "none" {
		return 0.0, true
	}
	number, unit := css_number(text) or_return
	degrees_per_unit: f64
	switch {
	case unit == "":
		return number, true
	case unit == "%" && !angle:
		return number / 100.0 * percent, true
	case unit == "deg" && angle:
		degrees_per_unit = 1.0
	case unit == "grad" && angle:
		degrees_per_unit = 0.9
	case unit == "rad" && angle:
		degrees_per_unit = f64(180.0) / f64(math.PI)
	case unit == "turn" && angle:
		degrees_per_unit = 360.0
	case:
		return {}, false
	}
	return math.mod(number, 360.0 / degrees_per_unit) * degrees_per_unit, true
}

// The finite components of a function's arguments `a b c [/ alpha]`, a
// percentage of each channel a share of `percents`, the third an angle when
// `angle`. An alpha left out is 1.
@(private = "file")
css_components :: proc(arguments: string, percents: [3]f64, angle: bool) -> (components: [4]f64, ok: bool) {
	channels, alpha := arguments, ""
	slash := strings.index_byte(arguments, '/')
	if slash >= 0 {
		channels, alpha = arguments[:slash], support.trim(arguments[slash + 1:])
	}
	for percent, i in percents {
		channel: string
		channel, channels = split_whitespace(channels)
		// `split_whitespace` ends with an empty word, which is no component.
		components[i] = css_component(channel, percent, angle && i == 2) or_return
	}
	if support.trim_start(channels) != "" {
		return {}, false
	}
	components[3] = 1.0
	if slash >= 0 {
		if strings.index_proc(alpha, is_whitespace_) >= 0 {
			return {}, false
		}
		components[3] = css_component(alpha, 1.0, false) or_return
	}
	return components, support.is_finite(components)
}

// An entry of `named_colors`: a name and its red, green and blue.
@(private)
Named_Colors_Entry :: struct {
	name: string,
	rgb:  [3]u8,
}

// CSS Color 4's named colors (<https://drafts.csswg.org/css-color-4/#named-colors>),
// sorted by name.
@(private, rodata)
named_colors := [148]Named_Colors_Entry {
	{"aliceblue", {240, 248, 255}},
	{"antiquewhite", {250, 235, 215}},
	{"aqua", {0, 255, 255}},
	{"aquamarine", {127, 255, 212}},
	{"azure", {240, 255, 255}},
	{"beige", {245, 245, 220}},
	{"bisque", {255, 228, 196}},
	{"black", {0, 0, 0}},
	{"blanchedalmond", {255, 235, 205}},
	{"blue", {0, 0, 255}},
	{"blueviolet", {138, 43, 226}},
	{"brown", {165, 42, 42}},
	{"burlywood", {222, 184, 135}},
	{"cadetblue", {95, 158, 160}},
	{"chartreuse", {127, 255, 0}},
	{"chocolate", {210, 105, 30}},
	{"coral", {255, 127, 80}},
	{"cornflowerblue", {100, 149, 237}},
	{"cornsilk", {255, 248, 220}},
	{"crimson", {220, 20, 60}},
	{"cyan", {0, 255, 255}},
	{"darkblue", {0, 0, 139}},
	{"darkcyan", {0, 139, 139}},
	{"darkgoldenrod", {184, 134, 11}},
	{"darkgray", {169, 169, 169}},
	{"darkgreen", {0, 100, 0}},
	{"darkgrey", {169, 169, 169}},
	{"darkkhaki", {189, 183, 107}},
	{"darkmagenta", {139, 0, 139}},
	{"darkolivegreen", {85, 107, 47}},
	{"darkorange", {255, 140, 0}},
	{"darkorchid", {153, 50, 204}},
	{"darkred", {139, 0, 0}},
	{"darksalmon", {233, 150, 122}},
	{"darkseagreen", {143, 188, 143}},
	{"darkslateblue", {72, 61, 139}},
	{"darkslategray", {47, 79, 79}},
	{"darkslategrey", {47, 79, 79}},
	{"darkturquoise", {0, 206, 209}},
	{"darkviolet", {148, 0, 211}},
	{"deeppink", {255, 20, 147}},
	{"deepskyblue", {0, 191, 255}},
	{"dimgray", {105, 105, 105}},
	{"dimgrey", {105, 105, 105}},
	{"dodgerblue", {30, 144, 255}},
	{"firebrick", {178, 34, 34}},
	{"floralwhite", {255, 250, 240}},
	{"forestgreen", {34, 139, 34}},
	{"fuchsia", {255, 0, 255}},
	{"gainsboro", {220, 220, 220}},
	{"ghostwhite", {248, 248, 255}},
	{"gold", {255, 215, 0}},
	{"goldenrod", {218, 165, 32}},
	{"gray", {128, 128, 128}},
	{"green", {0, 128, 0}},
	{"greenyellow", {173, 255, 47}},
	{"grey", {128, 128, 128}},
	{"honeydew", {240, 255, 240}},
	{"hotpink", {255, 105, 180}},
	{"indianred", {205, 92, 92}},
	{"indigo", {75, 0, 130}},
	{"ivory", {255, 255, 240}},
	{"khaki", {240, 230, 140}},
	{"lavender", {230, 230, 250}},
	{"lavenderblush", {255, 240, 245}},
	{"lawngreen", {124, 252, 0}},
	{"lemonchiffon", {255, 250, 205}},
	{"lightblue", {173, 216, 230}},
	{"lightcoral", {240, 128, 128}},
	{"lightcyan", {224, 255, 255}},
	{"lightgoldenrodyellow", {250, 250, 210}},
	{"lightgray", {211, 211, 211}},
	{"lightgreen", {144, 238, 144}},
	{"lightgrey", {211, 211, 211}},
	{"lightpink", {255, 182, 193}},
	{"lightsalmon", {255, 160, 122}},
	{"lightseagreen", {32, 178, 170}},
	{"lightskyblue", {135, 206, 250}},
	{"lightslategray", {119, 136, 153}},
	{"lightslategrey", {119, 136, 153}},
	{"lightsteelblue", {176, 196, 222}},
	{"lightyellow", {255, 255, 224}},
	{"lime", {0, 255, 0}},
	{"limegreen", {50, 205, 50}},
	{"linen", {250, 240, 230}},
	{"magenta", {255, 0, 255}},
	{"maroon", {128, 0, 0}},
	{"mediumaquamarine", {102, 205, 170}},
	{"mediumblue", {0, 0, 205}},
	{"mediumorchid", {186, 85, 211}},
	{"mediumpurple", {147, 112, 219}},
	{"mediumseagreen", {60, 179, 113}},
	{"mediumslateblue", {123, 104, 238}},
	{"mediumspringgreen", {0, 250, 154}},
	{"mediumturquoise", {72, 209, 204}},
	{"mediumvioletred", {199, 21, 133}},
	{"midnightblue", {25, 25, 112}},
	{"mintcream", {245, 255, 250}},
	{"mistyrose", {255, 228, 225}},
	{"moccasin", {255, 228, 181}},
	{"navajowhite", {255, 222, 173}},
	{"navy", {0, 0, 128}},
	{"oldlace", {253, 245, 230}},
	{"olive", {128, 128, 0}},
	{"olivedrab", {107, 142, 35}},
	{"orange", {255, 165, 0}},
	{"orangered", {255, 69, 0}},
	{"orchid", {218, 112, 214}},
	{"palegoldenrod", {238, 232, 170}},
	{"palegreen", {152, 251, 152}},
	{"paleturquoise", {175, 238, 238}},
	{"palevioletred", {219, 112, 147}},
	{"papayawhip", {255, 239, 213}},
	{"peachpuff", {255, 218, 185}},
	{"peru", {205, 133, 63}},
	{"pink", {255, 192, 203}},
	{"plum", {221, 160, 221}},
	{"powderblue", {176, 224, 230}},
	{"purple", {128, 0, 128}},
	{"rebeccapurple", {102, 51, 153}},
	{"red", {255, 0, 0}},
	{"rosybrown", {188, 143, 143}},
	{"royalblue", {65, 105, 225}},
	{"saddlebrown", {139, 69, 19}},
	{"salmon", {250, 128, 114}},
	{"sandybrown", {244, 164, 96}},
	{"seagreen", {46, 139, 87}},
	{"seashell", {255, 245, 238}},
	{"sienna", {160, 82, 45}},
	{"silver", {192, 192, 192}},
	{"skyblue", {135, 206, 235}},
	{"slateblue", {106, 90, 205}},
	{"slategray", {112, 128, 144}},
	{"slategrey", {112, 128, 144}},
	{"snow", {255, 250, 250}},
	{"springgreen", {0, 255, 127}},
	{"steelblue", {70, 130, 180}},
	{"tan", {210, 180, 140}},
	{"teal", {0, 128, 128}},
	{"thistle", {216, 191, 216}},
	{"tomato", {255, 99, 71}},
	{"turquoise", {64, 224, 208}},
	{"violet", {238, 130, 238}},
	{"wheat", {245, 222, 179}},
	{"white", {255, 255, 255}},
	{"whitesmoke", {245, 245, 245}},
	{"yellow", {255, 255, 0}},
	{"yellowgreen", {154, 205, 50}},
}
