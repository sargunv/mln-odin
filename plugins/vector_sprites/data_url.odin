package mln_plugins_vector_sprites

import "core:encoding/base64"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The document of a `data:image/svg+xml` URI, decoded as the Fetch standard says: a
// `%` and two digits is a byte, tabs and line ends don't count, and a `#` ends it. In
// temp memory.
@(private)
data_url_document :: proc(url: string) -> (document: string, err: mln_plugin.Error) {
	comma := strings.index_byte(url, ',')
	hash := strings.index_byte(url, '#')
	if comma < 0 || hash >= 0 && hash < comma {
		return "", mln_plugin.error_invalid_argument("invalid SVG data URI")
	}
	header := strings.trim_space(url[len("data:"):comma])
	body := strings.trim_space(url[comma + 1:])

	is_base64 := false
	if semicolon := strings.last_index_byte(header, ';'); semicolon >= 0 {
		if support.eq_ignore_ascii_case(strings.trim_space(header[semicolon + 1:]), "base64") {
			header, is_base64 = header[:semicolon], true
		}
	}
	media_type := header
	if parameters := strings.index_byte(header, ';'); parameters >= 0 {
		media_type = header[:parameters]
	}
	if !support.eq_ignore_ascii_case(strings.trim_space(media_type), "image/svg+xml") {
		return "", mln_plugin.error_invalid_argument("expected image/svg+xml")
	}

	hex :: proc(digit: u8) -> (value: u8, ok: bool) {
		switch digit {
		case '0' ..= '9':
			return digit - '0', true
		case 'a' ..= 'f':
			return digit - 'a' + 10, true
		case 'A' ..= 'F':
			return digit - 'A' + 10, true
		}
		return
	}
	decoded := make([dynamic]u8, 0, len(body), context.temp_allocator)
	loop: for i := 0; i < len(body); i += 1 {
		switch body[i] {
		case '#':
			break loop
		case '\t', '\n', '\r':
			continue
		case '%':
			if i + 2 < len(body) {
				high, high_ok := hex(body[i + 1])
				low, low_ok := hex(body[i + 2])
				if high_ok && low_ok {
					append(&decoded, high << 4 | low)
					i += 2
					continue
				}
			}
		}
		append(&decoded, body[i])
	}
	if !is_base64 {
		return string(decoded[:]), nil
	}

	// What the decoder takes: digits of the alphabet, padded to groups of four.
	digits := make([dynamic]u8, 0, len(decoded) + 3, context.temp_allocator)
	for digit in decoded {
		switch digit {
		case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '+', '/':
			append(&digits, digit)
		case ' ', '=', 0x0c:
		case:
			return "", mln_plugin.error_invalid_argument("invalid SVG data")
		}
	}
	if len(digits) % 4 == 1 {
		return "", mln_plugin.error_invalid_argument("invalid SVG data")
	}
	for len(digits) % 4 != 0 {
		append(&digits, '=')
	}
	bytes_, decode_err := base64.decode(string(digits[:]), allocator = context.temp_allocator)
	if decode_err != nil {
		return "", mln_plugin.error_invalid_argument("invalid SVG data")
	}
	return string(bytes_), nil
}
