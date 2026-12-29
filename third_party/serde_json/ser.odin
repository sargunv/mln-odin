package mln_third_party_serde_json

import "core:strconv"
import "core:strings"

// Writes JSON one token at a time: compact, or pretty with two-space indents. A
// `<type>_to_json` streams its fields through one; writing a `Value` is
// `serializer_value`. Calls must nest as JSON does: each `begin_array` element
// starts with `serializer_element`, each object member with `serializer_key`.
Serializer :: struct {
	b:              ^strings.Builder, // Borrowed: valid until the last call.
	pretty:         bool,
	current_indent: int,
	has_value:      bool,
	first:          bool, // no element or member yet in the open array or object
	// Writes a finite `f64`; nil is the procedure `write_f64`.
	write_f64:      proc(b: ^strings.Builder, value: f64),
}

@(private = "file")
write_indent :: proc(s: ^Serializer) {
	for _ in 0 ..< s.current_indent {
		strings.write_string(s.b, "  ")
	}
}

// Writes `null`.
serializer_null :: proc(s: ^Serializer) {
	strings.write_string(s.b, "null")
}

// Writes `true` or `false`.
serializer_bool :: proc(s: ^Serializer, v: bool) {
	strings.write_string(s.b, "true" if v else "false")
}

// Writes an unsigned integer.
serializer_u64 :: proc(s: ^Serializer, v: u64) {
	strings.write_u64(s.b, v)
}

// Writes a signed integer.
serializer_i64 :: proc(s: ^Serializer, v: i64) {
	strings.write_i64(s.b, v)
}

// Writes an `f64`: `null` when it is NaN or infinite.
serializer_f64 :: proc(s: ^Serializer, v: f64) {
	if v - v != 0 {
		serializer_null(s)
	} else if s.write_f64 != nil {
		s.write_f64(s.b, v)
	} else {
		write_f64(s.b, v)
	}
}

// Writes an `f32` in its own shortest text (`0.1`, not the `f64` text of
// the widened value): `null` when it is NaN or infinite.
serializer_f32 :: proc(s: ^Serializer, v: f32) {
	if v - v != 0 {
		serializer_null(s)
	} else {
		write_f32(s.b, v)
	}
}

// Writes a string, quoted and escaped.
serializer_str :: proc(s: ^Serializer, v: string) {
	write_str(s.b, v)
}

// Opens an array.
serializer_begin_array :: proc(s: ^Serializer) {
	s.current_indent += 1
	s.has_value = false
	s.first = true
	strings.write_byte(s.b, '[')
}

// Starts the next element of the open array; write the element next.
serializer_element :: proc(s: ^Serializer) {
	if s.pretty {
		strings.write_string(s.b, "\n" if s.first else ",\n")
		write_indent(s)
	} else if !s.first {
		strings.write_byte(s.b, ',')
	}
	s.first = false
	// Set here, as the element's own tokens can't.
	s.has_value = true
}

// Closes the open array.
serializer_end_array :: proc(s: ^Serializer) {
	s.current_indent -= 1
	if s.pretty && s.has_value {
		strings.write_byte(s.b, '\n')
		write_indent(s)
	}
	strings.write_byte(s.b, ']')
	s.has_value = true
	s.first = false
}

// Opens an object.
serializer_begin_object :: proc(s: ^Serializer) {
	s.current_indent += 1
	s.has_value = false
	s.first = true
	strings.write_byte(s.b, '{')
}

// Starts the next member of the open object with its key; write the value
// next.
serializer_key :: proc(s: ^Serializer, key: string) {
	if s.pretty {
		strings.write_string(s.b, "\n" if s.first else ",\n")
		write_indent(s)
	} else if !s.first {
		strings.write_byte(s.b, ',')
	}
	s.first = false
	write_str(s.b, key)
	strings.write_string(s.b, ": " if s.pretty else ":")
	s.has_value = true
}

// Closes the open object.
serializer_end_object :: proc(s: ^Serializer) {
	s.current_indent -= 1
	if s.pretty && s.has_value {
		strings.write_byte(s.b, '\n')
		write_indent(s)
	}
	strings.write_byte(s.b, '}')
	s.has_value = true
	s.first = false
}

// Writes `v`, members in their order (a `Document`'s duplicates included).
serializer_value :: proc(s: ^Serializer, v: Value) {
	switch x in v {
	case nil:
		serializer_null(s)
	case bool:
		serializer_bool(s, x)
	case u64:
		serializer_u64(s, x)
	case i64:
		serializer_i64(s, x)
	case f64:
		serializer_f64(s, x)
	case string:
		serializer_str(s, x)
	case Array:
		serializer_begin_array(s)
		for element in x {
			serializer_element(s)
			serializer_value(s, element)
		}
		serializer_end_array(s)
	case Object:
		serializer_begin_object(s)
		for m in x {
			serializer_key(s, m.key)
			serializer_value(s, m.value)
		}
		serializer_end_object(s)
	}
}

// `value` as JSON, written with `write`: compact, or pretty with two-space
// indents. Returns memory from `allocator`.
@(require_results)
write_document :: proc(
	value: ^$T,
	write: proc(self: ^T, s: ^Serializer),
	pretty := false,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(allocator)
	s := Serializer {
		b      = &b,
		pretty = pretty,
	}
	write(value, &s)
	return strings.to_string(b)
}

// The array of `items` as JSON, each written with `write`: compact, or pretty
// with two-space indents. Returns memory from `allocator`.
@(require_results)
write_document_list :: proc(
	items: []$T,
	write: proc(self: ^T, s: ^Serializer),
	pretty := false,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(allocator)
	s := Serializer {
		b      = &b,
		pretty = pretty,
	}
	serializer_list(&s, items, write)
	return strings.to_string(b)
}

// Writes an array, each of its elements with `write`.
serializer_list :: proc(s: ^Serializer, items: []$T, write: proc(self: ^T, s: ^Serializer)) {
	serializer_begin_array(s)
	for &item in items {
		serializer_element(s)
		write(&item, s)
	}
	serializer_end_array(s)
}

// Appends `v` as compact JSON.
write :: proc(b: ^strings.Builder, v: Value) {
	s := Serializer {
		b = b,
	}
	serializer_value(&s, v)
}

// Appends `v` as pretty JSON, with two-space indents.
write_pretty :: proc(b: ^strings.Builder, v: Value) {
	s := Serializer {
		b      = b,
		pretty = true,
	}
	serializer_value(&s, v)
}

// `v` as compact JSON. Returns memory from `allocator`.
to_string :: proc(v: Value, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	write(&b, v)
	return strings.to_string(b)
}

// `v` as pretty JSON. Returns memory from `allocator`.
to_string_pretty :: proc(v: Value, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	write_pretty(&b, v)
	return strings.to_string(b)
}

// `v` as compact JSON bytes. Returns memory from `allocator`.
to_bytes :: proc(v: Value, allocator := context.allocator) -> []u8 {
	return transmute([]u8)to_string(v, allocator)
}

// `v` as pretty JSON bytes. Returns memory from `allocator`.
to_bytes_pretty :: proc(v: Value, allocator := context.allocator) -> []u8 {
	return transmute([]u8)to_string_pretty(v, allocator)
}

// Appends `s` quoted, escaping `"`, `\` and the control characters.
write_str :: proc(b: ^strings.Builder, s: string) {
	@(static, rodata)
	HEX := "0123456789abcdef"
	strings.write_byte(b, '"')
	run := 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 0x20 && c != '"' && c != '\\' {
			continue
		}
		strings.write_string(b, s[run:i])
		run = i + 1
		switch c {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\b':
			strings.write_string(b, `\b`)
		case '\f':
			strings.write_string(b, `\f`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case:
			strings.write_string(b, `\u00`)
			strings.write_byte(b, HEX[c >> 4])
			strings.write_byte(b, HEX[c & 0xf])
		}
	}
	strings.write_string(b, s[run:])
	strings.write_byte(b, '"')
}

// Appends a finite `f64`: its shortest round-trip digits, in decimal notation
// for exponents -5 to 15 with at least one fraction digit (`1.0`, `0.00001`),
// else as `1.5e+16` or `1e-7`. The text is serde_json's.
write_f64 :: proc(b: ^strings.Builder, value: f64) {
	write_float(b, value, 64, -5, 15)
}

// Appends a finite `f32`: its own shortest round-trip digits, in decimal
// notation for exponents -6 to 12.
write_f32 :: proc(b: ^strings.Builder, value: f32) {
	write_float(b, f64(value), 32, -6, 12)
}

@(private = "file")
write_float :: proc(b: ^strings.Builder, value: f64, bit_size: int, fixed_min, fixed_max: int) {
	if transmute(u64)value >> 63 != 0 {
		strings.write_byte(b, '-')
	}
	if value == 0 {
		strings.write_string(b, "0.0")
		return
	}
	// core's shortest digits: "d.ddde±XX".
	buf: [40]u8
	sci := strconv.write_float(buf[:], abs(value), 'e', -1, bit_size, flags = {})
	e := strings.index_byte(sci, 'e')
	digits_buf: [24]u8
	n := 0
	for c in transmute([]u8)sci[:e] {
		if c != '.' {
			digits_buf[n] = c
			n += 1
		}
	}
	digits := string(digits_buf[:n])
	exponent, _ := strconv.parse_int(sci[e + 1:], 10)
	if exponent >= fixed_min && exponent <= fixed_max {
		switch {
		case n - 1 <= exponent:
			// 1234e7 -> 12340000000.0
			strings.write_string(b, digits)
			for _ in 0 ..< exponent - (n - 1) {
				strings.write_byte(b, '0')
			}
			strings.write_string(b, ".0")
		case exponent >= 0:
			// 1234e-2 -> 12.34
			strings.write_string(b, digits[:exponent + 1])
			strings.write_byte(b, '.')
			strings.write_string(b, digits[exponent + 1:])
		case:
			// 1234e-6 -> 0.001234
			strings.write_string(b, "0.")
			for _ in 0 ..< -exponent - 1 {
				strings.write_byte(b, '0')
			}
			strings.write_string(b, digits)
		}
		return
	}
	// 1234e30 -> 1.234e+33
	strings.write_byte(b, digits[0])
	if n > 1 {
		strings.write_byte(b, '.')
		strings.write_string(b, digits[1:])
	}
	strings.write_string(b, "e+" if exponent >= 0 else "e-")
	strings.write_int(b, abs(exponent))
}
