package mln_plugins_vector_sprites

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"
import "mln:support"

// The values of SVG's properties: numbers, lengths, colors and transforms, and what
// the style sheets and attributes of a document give an element.

// The rules of a document's style sheets that are kept.
@(private = "file")
MAX_RULES :: 4096

// A rule of a style sheet whose selector is an element's name, classes and id. Others
// are left out.
@(private)
Css_Rule :: struct {
	element:      string, // "" or "*" for any.
	id:           string, // "" for any.
	classes:      []string,
	specificity:  int,
	declarations: string,
}

// Appends the rules of `sheet`, whose text they borrow.
@(private)
css_parse :: proc(rules: ^[dynamic]Css_Rule, sheet: string, allocator: runtime.Allocator) {
	// The sheet without its comments.
	b := strings.builder_make(0, len(sheet), allocator)
	rest := sheet
	for {
		start := strings.index(rest, "/*")
		if start < 0 {
			strings.write_string(&b, rest)
			break
		}
		strings.write_string(&b, rest[:start])
		strings.write_byte(&b, ' ')
		end := strings.index(rest[start + 2:], "*/")
		if end < 0 {
			break
		}
		rest = rest[start + 2 + end + 2:]
	}
	rest = strings.to_string(b)
	for {
		rest = strings.trim_space(rest)
		if strings.has_prefix(rest, "@") {
			rest = css_after_at_rule(rest)
			continue
		}
		open := strings.index_byte(rest, '{')
		if open < 0 {
			return
		}
		selectors := rest[:open]
		close := strings.index_byte(rest[open:], '}')
		if close < 0 {
			return
		}
		declarations := rest[open + 1:open + close]
		rest = rest[open + close + 1:]
		for selector in strings.split_iterator(&selectors, ",") {
			if rule, ok := css_selector(strings.trim_space(selector), allocator); ok && len(rules) < MAX_RULES {
				rule.declarations = declarations
				append(rules, rule)
			}
		}
	}
}

// What follows the at-rule that `rest` begins with, which ends with a semicolon or a
// block.
@(private = "file")
css_after_at_rule :: proc(rest: string) -> string {
	depth := 0
	for i in 0 ..< len(rest) {
		switch rest[i] {
		case ';':
			if depth == 0 {
				return rest[i + 1:]
			}
		case '{':
			depth += 1
		case '}':
			depth -= 1
			if depth <= 0 {
				return rest[i + 1:]
			}
		}
	}
	return ""
}

@(private = "file")
css_selector :: proc(selector: string, allocator: runtime.Allocator) -> (rule: Css_Rule, ok: bool) {
	if selector == "" || strings.index_any(selector, " \t\r\n>+~:[") >= 0 {
		return
	}
	classes := make([dynamic]string, allocator)
	rest := selector
	kind := u8('e')
	for rest != "" {
		end := strings.index_any(rest, ".#")
		if end < 0 {
			end = len(rest)
		}
		name := rest[:end]
		switch kind {
		case 'e':
			rule.element = name if name != "*" else ""
			rule.specificity += int(rule.element != "")
		case '.':
			append(&classes, name)
			rule.specificity += 100
		case '#':
			rule.id = name
			rule.specificity += 10_000
		}
		if end == len(rest) {
			break
		}
		kind = rest[end]
		rest = rest[end + 1:]
		if rest == "" {
			return
		}
	}
	rule.classes = classes[:]
	return rule, true
}

@(private = "file", require_results)
css_matches :: proc(rule: ^Css_Rule, element: ^Xml_Element) -> bool {
	if rule.element != "" && rule.element != element.name {
		return false
	}
	if rule.id != "" {
		if id, _ := xml_attribute(element, "id"); id != rule.id {
			return false
		}
	}
	if len(rule.classes) > 0 {
		names, _ := xml_attribute(element, "class")
		classes: for class in rule.classes {
			rest := names
			for name in strings.fields_iterator(&rest) {
				if name == class {
					continue classes
				}
			}
			return false
		}
	}
	return true
}

// The properties that a style sheet and the `style` attribute give an element, the
// last one of a name first.
@(private, require_results)
element_declarations :: proc(
	rules: []Css_Rule,
	element: ^Xml_Element,
	allocator: runtime.Allocator,
) -> []Xml_Attribute {
	found := make([dynamic]Xml_Attribute, allocator)
	add :: proc(found: ^[dynamic]Xml_Attribute, text: string) {
		rest := text
		for declaration in strings.split_iterator(&rest, ";") {
			colon := strings.index_byte(declaration, ':')
			if colon < 0 {
				continue
			}
			value := strings.trim_space(declaration[colon + 1:])
			if bang := strings.index_byte(value, '!'); bang >= 0 {
				value = strings.trim_space(value[:bang])
			}
			append(found, Xml_Attribute{strings.trim_space(declaration[:colon]), value})
		}
	}
	matched := make([dynamic]^Css_Rule, allocator)
	for &rule in rules {
		if css_matches(&rule, element) {
			append(&matched, &rule)
		}
	}
	// A stable sort: of equal rules the later one counts.
	slice.stable_sort_by(matched[:], proc(a, b: ^Css_Rule) -> bool {return a.specificity < b.specificity})
	for rule in matched {
		add(&found, rule.declarations)
	}
	if style, ok := xml_attribute(element, "style"); ok {
		add(&found, style)
	}
	for i, j := 0, len(found) - 1; i < j; i, j = i + 1, j - 1 {
		found[i], found[j] = found[j], found[i]
	}
	return found[:]
}

// Takes the number that `rest` begins with, after spaces.
@(private)
take_number :: proc(rest: ^string) -> (number: f64, ok: bool) {
	text := strings.trim_left_space(rest^)
	i := 0
	if i < len(text) && (text[i] == '+' || text[i] == '-') {
		i += 1
	}
	digits := 0
	for i < len(text) && text[i] >= '0' && text[i] <= '9' {
		i += 1
		digits += 1
	}
	if i < len(text) && text[i] == '.' {
		i += 1
		for i < len(text) && text[i] >= '0' && text[i] <= '9' {
			i += 1
			digits += 1
		}
	}
	if digits == 0 {
		return
	}
	// An exponent, but not the unit `em` or `ex`.
	if i + 1 < len(text) && (text[i] == 'e' || text[i] == 'E') {
		j := i + 1
		if text[j] == '+' || text[j] == '-' {
			j += 1
		}
		if j < len(text) && text[j] >= '0' && text[j] <= '9' {
			for j < len(text) && text[j] >= '0' && text[j] <= '9' {
				j += 1
			}
			i = j
		}
	}
	number = strconv.parse_f64(text[:i]) or_return
	if !support.is_finite(number) {
		return 0, false
	}
	rest^ = text[i:]
	return number, true
}

// Skips spaces and one comma.
@(private)
skip_comma :: proc(rest: ^string) {
	rest^ = strings.trim_left_space(rest^)
	if strings.has_prefix(rest^, ",") {
		rest^ = strings.trim_left_space(rest^[1:])
	}
}

// The numbers of a list, as `points` and `viewBox` have them: up to the first thing
// that isn't one.
@(private, require_results)
parse_numbers :: proc(text: string, allocator: runtime.Allocator) -> []f64 {
	numbers := make([dynamic]f64, allocator)
	rest := text
	for {
		number := take_number(&rest) or_break
		append(&numbers, number)
		skip_comma(&rest)
	}
	return numbers[:]
}

// Takes the length that `rest` begins with, in pixels: `whole` is what a percentage
// is of, and `font_size` what an `em` is.
@(private)
take_length :: proc(rest: ^string, whole, font_size: f64) -> (length: f64, ok: bool) {
	number := take_number(rest) or_return
	end := 0
	for end < len(rest) && (rest[end] >= 'a' && rest[end] <= 'z' || rest[end] >= 'A' && rest[end] <= 'Z') {
		end += 1
	}
	unit := rest[:end]
	if end == 0 && strings.has_prefix(rest^, "%") {
		rest^ = rest[1:]
		return number * whole / 100, true
	}
	rest^ = rest[end:]
	switch unit {
	case "", "px":
		return number, true
	case "pt":
		return number * 4 / 3, true
	case "pc":
		return number * 16, true
	case "in":
		return number * 96, true
	case "cm":
		return number * 96 / 2.54, true
	case "mm":
		return number * 96 / 25.4, true
	case "em":
		return number * font_size, true
	case "ex":
		return number * font_size / 2, true
	}
	return 0, false
}

@(private, require_results)
parse_length :: proc(text: string, whole, font_size: f64) -> (length: f64, ok: bool) {
	rest := text
	length = take_length(&rest, whole, font_size) or_return
	return length, strings.trim_space(rest) == ""
}

// An opacity, or a stop's offset: a number or a percentage, between 0 and 1.
@(private, require_results)
parse_fraction :: proc(text: string) -> (fraction: f64, ok: bool) {
	rest := text
	fraction = take_number(&rest) or_return
	if strings.has_prefix(rest, "%") {
		fraction /= 100
	}
	return clamp(fraction, 0, 1), true
}

// A color's channels, from 0 to 1, and its opacity.
@(private)
Svg_Color :: distinct [4]f64

@(private)
SVG_BLACK :: Svg_Color{0, 0, 0, 1}

@(private, require_results)
parse_color :: proc(value: string) -> (color: Svg_Color, ok: bool) {
	text := strings.trim_space(value)
	if strings.has_prefix(text, "#") {
		digits, parsed := strconv.parse_u64_of_base(text[1:], 16)
		if !parsed || strings.index_any(text, "_+-") >= 0 {
			return
		}
		shifts: [4]uint
		bits: uint
		switch len(text) - 1 {
		case 3:
			shifts, bits, digits = {12, 8, 4, 0}, 4, digits << 4 | 15
		case 4:
			shifts, bits = {12, 8, 4, 0}, 4
		case 6:
			shifts, bits, digits = {24, 16, 8, 0}, 8, digits << 8 | 255
		case 8:
			shifts, bits = {24, 16, 8, 0}, 8
		case:
			return
		}
		limit := u64(1) << bits - 1
		for shift, i in shifts {
			color[i] = f64(digits >> shift & limit) / f64(limit)
		}
		return color, true
	}
	if open := strings.index_byte(text, '('); open >= 0 && strings.has_suffix(text, ")") {
		rest := text[open + 1:len(text) - 1]
		values: [4]f64
		percent: [4]bool
		count := 0
		for count < 4 {
			values[count] = take_number(&rest) or_break
			if strings.has_prefix(rest, "%") {
				percent[count] = true
				rest = rest[1:]
			} else if strings.has_prefix(rest, "deg") {
				rest = rest[3:]
			}
			count += 1
			skip_comma(&rest)
			if strings.has_prefix(rest, "/") {
				rest = rest[1:]
			}
		}
		if count < 3 || strings.trim_space(rest) != "" {
			return
		}
		color.a = 1
		if count == 4 {
			color.a = clamp(values[3] / 100 if percent[3] else values[3], 0, 1)
		}
		switch strings.to_lower(strings.trim_space(text[:open]), context.temp_allocator) {
		case "rgb", "rgba":
			for i in 0 ..< 3 {
				color[i] = clamp(values[i] / (100 if percent[i] else 255), 0, 1)
			}
			return color, true
		case "hsl", "hsla":
			hue := values[0] - 360 * support.floor(values[0] / 360)
			saturation, lightness := clamp(values[1] / 100, 0, 1), clamp(values[2] / 100, 0, 1)
			for offset, i in ([3]f64{0, 8, 4}) {
				k := math.mod(offset + hue / 30, 12)
				color[i] = lightness - saturation * min(lightness, 1 - lightness) * max(-1, min(k - 3, 9 - k, 1))
			}
			return color, true
		}
		return
	}
	name := strings.to_lower(text, context.temp_allocator)
	if name == "transparent" {
		return {}, true
	}
	for known in named_colors {
		if known.name == name {
			for shift, i in ([3]uint{16, 8, 0}) {
				color[i] = f64(known.rgb >> shift & 255) / 255
			}
			color.a = 1
			return color, true
		}
	}
	return
}

// The `href` that a `url(#id)` names.
@(private, require_results)
parse_reference :: proc(value: string) -> (id: string, rest: string, ok: bool) {
	text := strings.trim_space(value)
	if !strings.has_prefix(text, "url(") {
		return
	}
	end := strings.index_byte(text, ')')
	if end < 0 {
		return
	}
	id = strings.trim(strings.trim_space(text[4:end]), "\"'")
	if !strings.has_prefix(id, "#") {
		return
	}
	return id[1:], strings.trim_space(text[end + 1:]), true
}

@(private = "file")
Named_Color :: struct {
	name: string,
	rgb:  u32,
}

@(private = "file", rodata)
named_colors := [?]Named_Color {
	{"aliceblue", 0xf0f8ff},
	{"antiquewhite", 0xfaebd7},
	{"aqua", 0x00ffff},
	{"aquamarine", 0x7fffd4},
	{"azure", 0xf0ffff},
	{"beige", 0xf5f5dc},
	{"bisque", 0xffe4c4},
	{"black", 0x000000},
	{"blanchedalmond", 0xffebcd},
	{"blue", 0x0000ff},
	{"blueviolet", 0x8a2be2},
	{"brown", 0xa52a2a},
	{"burlywood", 0xdeb887},
	{"cadetblue", 0x5f9ea0},
	{"chartreuse", 0x7fff00},
	{"chocolate", 0xd2691e},
	{"coral", 0xff7f50},
	{"cornflowerblue", 0x6495ed},
	{"cornsilk", 0xfff8dc},
	{"crimson", 0xdc143c},
	{"cyan", 0x00ffff},
	{"darkblue", 0x00008b},
	{"darkcyan", 0x008b8b},
	{"darkgoldenrod", 0xb8860b},
	{"darkgray", 0xa9a9a9},
	{"darkgreen", 0x006400},
	{"darkgrey", 0xa9a9a9},
	{"darkkhaki", 0xbdb76b},
	{"darkmagenta", 0x8b008b},
	{"darkolivegreen", 0x556b2f},
	{"darkorange", 0xff8c00},
	{"darkorchid", 0x9932cc},
	{"darkred", 0x8b0000},
	{"darksalmon", 0xe9967a},
	{"darkseagreen", 0x8fbc8f},
	{"darkslateblue", 0x483d8b},
	{"darkslategray", 0x2f4f4f},
	{"darkslategrey", 0x2f4f4f},
	{"darkturquoise", 0x00ced1},
	{"darkviolet", 0x9400d3},
	{"deeppink", 0xff1493},
	{"deepskyblue", 0x00bfff},
	{"dimgray", 0x696969},
	{"dimgrey", 0x696969},
	{"dodgerblue", 0x1e90ff},
	{"firebrick", 0xb22222},
	{"floralwhite", 0xfffaf0},
	{"forestgreen", 0x228b22},
	{"fuchsia", 0xff00ff},
	{"gainsboro", 0xdcdcdc},
	{"ghostwhite", 0xf8f8ff},
	{"gold", 0xffd700},
	{"goldenrod", 0xdaa520},
	{"gray", 0x808080},
	{"green", 0x008000},
	{"greenyellow", 0xadff2f},
	{"grey", 0x808080},
	{"honeydew", 0xf0fff0},
	{"hotpink", 0xff69b4},
	{"indianred", 0xcd5c5c},
	{"indigo", 0x4b0082},
	{"ivory", 0xfffff0},
	{"khaki", 0xf0e68c},
	{"lavender", 0xe6e6fa},
	{"lavenderblush", 0xfff0f5},
	{"lawngreen", 0x7cfc00},
	{"lemonchiffon", 0xfffacd},
	{"lightblue", 0xadd8e6},
	{"lightcoral", 0xf08080},
	{"lightcyan", 0xe0ffff},
	{"lightgoldenrodyellow", 0xfafad2},
	{"lightgray", 0xd3d3d3},
	{"lightgreen", 0x90ee90},
	{"lightgrey", 0xd3d3d3},
	{"lightpink", 0xffb6c1},
	{"lightsalmon", 0xffa07a},
	{"lightseagreen", 0x20b2aa},
	{"lightskyblue", 0x87cefa},
	{"lightslategray", 0x778899},
	{"lightslategrey", 0x778899},
	{"lightsteelblue", 0xb0c4de},
	{"lightyellow", 0xffffe0},
	{"lime", 0x00ff00},
	{"limegreen", 0x32cd32},
	{"linen", 0xfaf0e6},
	{"magenta", 0xff00ff},
	{"maroon", 0x800000},
	{"mediumaquamarine", 0x66cdaa},
	{"mediumblue", 0x0000cd},
	{"mediumorchid", 0xba55d3},
	{"mediumpurple", 0x9370db},
	{"mediumseagreen", 0x3cb371},
	{"mediumslateblue", 0x7b68ee},
	{"mediumspringgreen", 0x00fa9a},
	{"mediumturquoise", 0x48d1cc},
	{"mediumvioletred", 0xc71585},
	{"midnightblue", 0x191970},
	{"mintcream", 0xf5fffa},
	{"mistyrose", 0xffe4e1},
	{"moccasin", 0xffe4b5},
	{"navajowhite", 0xffdead},
	{"navy", 0x000080},
	{"oldlace", 0xfdf5e6},
	{"olive", 0x808000},
	{"olivedrab", 0x6b8e23},
	{"orange", 0xffa500},
	{"orangered", 0xff4500},
	{"orchid", 0xda70d6},
	{"palegoldenrod", 0xeee8aa},
	{"palegreen", 0x98fb98},
	{"paleturquoise", 0xafeeee},
	{"palevioletred", 0xdb7093},
	{"papayawhip", 0xffefd5},
	{"peachpuff", 0xffdab9},
	{"peru", 0xcd853f},
	{"pink", 0xffc0cb},
	{"plum", 0xdda0dd},
	{"powderblue", 0xb0e0e6},
	{"purple", 0x800080},
	{"red", 0xff0000},
	{"rosybrown", 0xbc8f8f},
	{"royalblue", 0x4169e1},
	{"saddlebrown", 0x8b4513},
	{"salmon", 0xfa8072},
	{"sandybrown", 0xf4a460},
	{"seagreen", 0x2e8b57},
	{"seashell", 0xfff5ee},
	{"sienna", 0xa0522d},
	{"silver", 0xc0c0c0},
	{"skyblue", 0x87ceeb},
	{"slateblue", 0x6a5acd},
	{"slategray", 0x708090},
	{"slategrey", 0x708090},
	{"snow", 0xfffafa},
	{"springgreen", 0x00ff7f},
	{"steelblue", 0x4682b4},
	{"tan", 0xd2b48c},
	{"teal", 0x008080},
	{"thistle", 0xd8bfd8},
	{"tomato", 0xff6347},
	{"transparent", 0x000000},
	{"turquoise", 0x40e0d0},
	{"violet", 0xee82ee},
	{"wheat", 0xf5deb3},
	{"white", 0xffffff},
	{"whitesmoke", 0xf5f5f5},
	{"yellow", 0xffff00},
	{"yellowgreen", 0x9acd32},
}
