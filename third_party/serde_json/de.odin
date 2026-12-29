package mln_third_party_serde_json

import "base:intrinsics"
import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

import "mln:support"

// A document nests at most 127 arrays and objects.
@(private = "file")
RECURSION_LIMIT :: 128

// The member count up to which an object's duplicate keys are found by
// comparing each pair instead of hashing.
@(private = "file")
SMALL_OBJECT :: 16

@(private = "file")
Parser :: struct {
	text:            string, // Borrowed: valid until the parse returns.
	pos:             int, // the next byte to read
	remaining_depth: int,
	// Whether strings without escapes alias `text`, and an object keeps every
	// member (a `Document`). Otherwise every string is a copy, and a key named
	// twice keeps its first position and last value.
	borrowed:        bool,
	allocator:       runtime.Allocator, // the tree's
	// The scratch stacks below come from the context allocator.
	values:          [dynamic]Value, // pending elements of every open array
	members:         [dynamic]Member, // pending members of every open object
	scratch:         [dynamic]u8, // an escaped string's bytes, a long number's digits
}

// Reads `text`, which must be one JSON value with only whitespace around it.
// Every string is copied, and a key named twice keeps its first position and
// its last value. A string that is not UTF-8 is an error. Returns memory from
// `allocator` (an arena's, or a heap to free with `value_destroy`); on error it
// has freed what it read.
from_str :: proc(text: string, allocator := context.allocator) -> (value: Value, err: Error) {
	return parse(text, false, allocator)
}

// `from_str` over bytes.
from_slice :: proc(bytes_: []u8, allocator := context.allocator) -> (value: Value, err: Error) {
	return parse(string(bytes_), false, allocator)
}

@(private)
parse :: proc(text: string, borrowed: bool, allocator: runtime.Allocator) -> (value: Value, err: Error) {
	p := Parser {
		text            = text,
		remaining_depth = RECURSION_LIMIT,
		borrowed        = borrowed,
		allocator       = allocator,
		// A value takes two bytes of the text or more, a member five.
		values          = make([dynamic]Value, 0, min(64, len(text) / 2 + 1)),
		members         = make([dynamic]Member, 0, min(64, len(text) / 5 + 1)),
		scratch         = make([dynamic]u8, 0, 64),
	}
	defer {
		delete(p.values)
		delete(p.members)
		delete(p.scratch)
	}
	value, err = parse_value(&p)
	if err == nil {
		if _, more := parse_whitespace(&p); more {
			err = peek_error(&p, .Trailing_Characters)
		}
	}
	if err != nil {
		if !borrowed {
			value_destroy(&value, allocator)
			destroy_pending(&p)
		}
		return nil, err
	}
	return value, nil
}

// Frees the elements and members of the arrays and objects that a failed read
// left open.
@(private = "file")
destroy_pending :: proc(p: ^Parser) {
	support.destroy_all(p.values[:], value_destroy, p.allocator)
	for &m in p.members {
		delete(m.key, p.allocator)
		value_destroy(&m.value, p.allocator)
	}
	clear(&p.values)
	clear(&p.members)
}

// The line of byte `i`, and the bytes from that line's start to `i`.
@(private = "file")
position_of_index :: proc(text: string, i: int) -> (line, column: int) {
	line = 1
	start_of_line := 0
	for j in 0 ..< i {
		if text[j] == '\n' {
			line += 1
			start_of_line = j + 1
		}
	}
	return line, i - start_of_line
}

// An error caused by a byte already read.
@(private = "file")
error_here :: proc(p: ^Parser, code: Error_Code) -> Error {
	line, column := position_of_index(p.text, p.pos)
	return error_syntax(code, line, column)
}

// An error caused by the byte about to be read.
@(private = "file")
peek_error :: proc(p: ^Parser, code: Error_Code) -> Error {
	line, column := position_of_index(p.text, min(len(p.text), p.pos + 1))
	return error_syntax(code, line, column)
}

@(private = "file")
peek_or_null :: #force_inline proc(p: ^Parser) -> u8 {
	return p.text[p.pos] if p.pos < len(p.text) else 0
}

// The next byte that is not whitespace, not consumed; `ok` is false at the
// end of the text.
@(private = "file")
parse_whitespace :: proc(p: ^Parser) -> (c_: u8, ok: bool) {
	for p.pos < len(p.text) {
		switch p.text[p.pos] {
		case ' ', '\n', '\t', '\r':
			p.pos += 1
		case:
			return p.text[p.pos], true
		}
	}
	return 0, false
}

@(private = "file")
parse_value :: proc(p: ^Parser) -> (value: Value, err: Error) {
	peek, ok := parse_whitespace(p)
	if !ok {
		return nil, peek_error(p, .Eof_While_Parsing_Value)
	}
	switch peek {
	case 'n':
		p.pos += 1
		parse_ident(p, "ull") or_return
		return nil, nil
	case 't':
		p.pos += 1
		parse_ident(p, "rue") or_return
		return true, nil
	case 'f':
		p.pos += 1
		parse_ident(p, "alse") or_return
		return false, nil
	case '-':
		p.pos += 1
		return number_value(parse_integer(p, false) or_return), nil
	case '0' ..= '9':
		return number_value(parse_integer(p, true) or_return), nil
	case '"':
		p.pos += 1
		return parse_str(p) or_return, nil
	case '[':
		p.remaining_depth -= 1
		if p.remaining_depth == 0 {
			return nil, peek_error(p, .Recursion_Limit_Exceeded)
		}
		p.pos += 1
		value = parse_seq(p) or_return
		p.remaining_depth += 1
		return value, nil
	case '{':
		p.remaining_depth -= 1
		if p.remaining_depth == 0 {
			return nil, peek_error(p, .Recursion_Limit_Exceeded)
		}
		p.pos += 1
		value = parse_map(p) or_return
		p.remaining_depth += 1
		return value, nil
	}
	return nil, peek_error(p, .Expected_Some_Value)
}

@(private = "file")
parse_ident :: proc(p: ^Parser, ident: string) -> Error {
	for i in 0 ..< len(ident) {
		if p.pos >= len(p.text) {
			return error_here(p, .Eof_While_Parsing_Value)
		}
		c := p.text[p.pos]
		p.pos += 1
		if c != ident[i] {
			return error_here(p, .Expected_Some_Ident)
		}
	}
	return nil
}

// The elements of an array whose `[` was read, through its `]`.
@(private = "file")
parse_seq :: proc(p: ^Parser) -> (value: Value, err: Error) {
	mark := len(p.values)
	first := true
	for {
		peek, ok := parse_whitespace(p)
		if !ok {
			return nil, peek_error(p, .Eof_While_Parsing_List)
		}
		if peek == ']' {
			break
		}
		if first {
			first = false
		} else if peek == ',' {
			p.pos += 1
			next, more := parse_whitespace(p)
			if !more {
				return nil, peek_error(p, .Eof_While_Parsing_Value)
			}
			if next == ']' {
				return nil, peek_error(p, .Trailing_Comma)
			}
		} else {
			return nil, peek_error(p, .Expected_List_Comma_Or_End)
		}
		append(&p.values, parse_value(p) or_return)
	}
	p.pos += 1 // ']'
	n := len(p.values) - mark
	array := make(Array, n, n, p.allocator)
	copy(array[:], p.values[mark:])
	resize(&p.values, mark)
	return array, nil
}

// The members of an object whose `{` was read, through its `}`.
@(private = "file")
parse_map :: proc(p: ^Parser) -> (value: Value, err: Error) {
	mark := len(p.members)
	first := true
	for {
		peek, ok := parse_whitespace(p)
		if !ok {
			return nil, peek_error(p, .Eof_While_Parsing_Object)
		}
		if peek == '}' {
			break
		}
		if first {
			first = false
			if peek != '"' {
				return nil, peek_error(p, .Key_Must_Be_A_String)
			}
		} else if peek == ',' {
			p.pos += 1
			next, more := parse_whitespace(p)
			if !more {
				return nil, peek_error(p, .Eof_While_Parsing_Value)
			}
			switch next {
			case '"':
			case '}':
				return nil, peek_error(p, .Trailing_Comma)
			case:
				return nil, peek_error(p, .Key_Must_Be_A_String)
			}
		} else {
			return nil, peek_error(p, .Expected_Object_Comma_Or_End)
		}
		p.pos += 1 // '"'
		key := parse_str(p) or_return
		// On the stack before its value, so an error frees it.
		append(&p.members, Member{key = key})
		index := len(p.members) - 1
		parse_object_colon(p) or_return
		member_value := parse_value(p) or_return
		p.members[index].value = member_value
	}
	p.pos += 1 // '}'
	n := len(p.members) - mark
	if !p.borrowed {
		n = deduplicate(p, p.members[mark:])
	}
	object := make(Object, n, n, p.allocator)
	copy(object[:], p.members[mark:mark + n])
	resize(&p.members, mark)
	return object, nil
}

// Keeps each key of `members` once, at its first position with its last value;
// frees the keys and values it drops. Returns how many members are left, at the
// front.
@(private = "file")
deduplicate :: proc(p: ^Parser, members: []Member) -> int {
	if len(members) <= SMALL_OBJECT {
		n := 0
		outer: for &m in members {
			for &kept in members[:n] {
				if kept.key == m.key {
					value_destroy(&kept.value, p.allocator)
					kept.value = m.value
					delete(m.key, p.allocator)
					continue outer
				}
			}
			members[n] = m
			n += 1
		}
		return n
	}
	first := make(map[string]int, len(members))
	defer delete(first)
	n := 0
	for m in members {
		if i, seen := first[m.key]; seen {
			value_destroy(&members[i].value, p.allocator)
			members[i].value = m.value
			delete(m.key, p.allocator)
			continue
		}
		first[m.key] = n
		members[n] = m
		n += 1
	}
	return n
}

@(private = "file")
parse_object_colon :: proc(p: ^Parser) -> Error {
	c, ok := parse_whitespace(p)
	if !ok {
		return peek_error(p, .Eof_While_Parsing_Object)
	}
	if c != ':' {
		return peek_error(p, .Expected_Colon)
	}
	p.pos += 1
	return nil
}

// Whether `a * 10 + b` is over `most`.
@(private = "file")
overflows :: #force_inline proc(a, b, most: $T) -> bool {
	return a >= most / 10 && (a > most / 10 || b > most % 10)
}

// A number whose sign was read.
@(private = "file")
parse_integer :: proc(p: ^Parser, positive: bool) -> (n: Number, err: Error) {
	if p.pos >= len(p.text) {
		return n, error_here(p, .Eof_While_Parsing_Value)
	}
	c := p.text[p.pos]
	p.pos += 1
	switch c {
	case '0':
		// There can be only one leading '0'.
		if next := peek_or_null(p); next >= '0' && next <= '9' {
			return n, peek_error(p, .Invalid_Number)
		}
		return parse_number(p, positive, 0)
	case '1' ..= '9':
		significand := u64(c - '0')
		for {
			next := peek_or_null(p)
			if next < '0' || next > '9' {
				return parse_number(p, positive, significand)
			}
			digit := u64(next - '0')
			// Too large for a u64: the number is read as a float.
			if overflows(significand, digit, max(u64)) {
				return parse_long_integer(p, positive, significand) or_return, nil
			}
			p.pos += 1
			significand = significand * 10 + digit
		}
	}
	return n, error_here(p, .Invalid_Number)
}

@(private = "file")
parse_number :: proc(p: ^Parser, positive: bool, significand: u64) -> (n: Number, err: Error) {
	switch peek_or_null(p) {
	case '.':
		return parse_decimal(p, positive, significand, 0) or_return, nil
	case 'e', 'E':
		return parse_exponent(p, positive, significand, 0) or_return, nil
	}
	if positive {
		return significand, nil
	}
	neg := -i64(significand)
	// A float on underflow, and for `-0`.
	if neg >= 0 {
		return -f64(significand), nil
	}
	return neg, nil
}

@(private = "file")
parse_decimal :: proc(
	p: ^Parser,
	positive: bool,
	significand: u64,
	exponent_before_decimal_point: i32,
) -> (
	f: f64,
	err: Error,
) {
	significand := significand
	p.pos += 1 // '.'
	exponent_after_decimal_point: i32
	for {
		c := peek_or_null(p)
		if c < '0' || c > '9' {
			break
		}
		digit := u64(c - '0')
		if overflows(significand, digit, max(u64)) {
			exponent := exponent_before_decimal_point + exponent_after_decimal_point
			return parse_decimal_overflow(p, positive, significand, exponent)
		}
		p.pos += 1
		significand = significand * 10 + digit
		exponent_after_decimal_point -= 1
	}
	// At least one digit after the decimal point.
	if exponent_after_decimal_point == 0 {
		if p.pos < len(p.text) {
			return 0, peek_error(p, .Invalid_Number)
		}
		return 0, peek_error(p, .Eof_While_Parsing_Value)
	}
	exponent := exponent_before_decimal_point + exponent_after_decimal_point
	switch peek_or_null(p) {
	case 'e', 'E':
		return parse_exponent(p, positive, significand, exponent)
	}
	return f64_from_parts(p, positive, significand, exponent)
}

// The `e`, its sign and its digits; `next_char` errors point at the byte
// read.
@(private = "file")
parse_exponent_digits :: proc(p: ^Parser) -> (positive_exp: bool, first: i32, err: Error) {
	p.pos += 1 // 'e' or 'E'
	positive_exp = true
	switch peek_or_null(p) {
	case '+':
		p.pos += 1
	case '-':
		p.pos += 1
		positive_exp = false
	}
	if p.pos >= len(p.text) {
		return positive_exp, 0, error_here(p, .Eof_While_Parsing_Value)
	}
	c := p.text[p.pos]
	p.pos += 1
	// A digit follows the exponent's sign.
	if c < '0' || c > '9' {
		return positive_exp, 0, error_here(p, .Invalid_Number)
	}
	return positive_exp, i32(c - '0'), nil
}

@(private = "file")
parse_exponent :: proc(p: ^Parser, positive: bool, significand: u64, starting_exp: i32) -> (f: f64, err: Error) {
	positive_exp, exp := parse_exponent_digits(p) or_return
	for {
		c := peek_or_null(p)
		if c < '0' || c > '9' {
			break
		}
		p.pos += 1
		digit := i32(c - '0')
		if overflows(exp, digit, max(i32)) {
			return parse_exponent_overflow(p, positive, significand == 0, positive_exp)
		}
		exp = exp * 10 + digit
	}
	exp = exp if positive_exp else -exp
	return f64_from_parts(p, positive, significand, intrinsics.saturating_add(starting_exp, exp))
}

// An exponent past `i32`: zero, or out of range for a non-zero number with a
// positive exponent.
@(private = "file")
parse_exponent_overflow :: proc(p: ^Parser, positive, zero_significand, positive_exp: bool) -> (f: f64, err: Error) {
	if !zero_significand && positive_exp {
		return 0, error_here(p, .Number_Out_Of_Range)
	}
	ignore_digits(p)
	return f if positive else -f, nil
}

// An integer with more digits than a u64 holds, all of them in `scratch`.
@(private = "file")
parse_long_integer :: proc(p: ^Parser, positive: bool, partial_significand: u64) -> (f: f64, err: Error) {
	clear(&p.scratch)
	append_u64(&p.scratch, partial_significand)
	for {
		c := peek_or_null(p)
		switch c {
		case '0' ..= '9':
			append(&p.scratch, c)
			p.pos += 1
		case '.':
			p.pos += 1
			return parse_long_decimal(p, positive, len(p.scratch))
		case 'e', 'E':
			return parse_long_exponent(p, positive, len(p.scratch))
		case:
			return f64_long_from_parts(p, positive, len(p.scratch), 0)
		}
	}
}

@(private = "file")
append_u64 :: proc(out: ^[dynamic]u8, v: u64) {
	buf: [20]u8
	append(out, ..transmute([]u8)strconv.write_uint(buf[:], v, 10))
}

@(private = "file")
parse_long_decimal :: proc(p: ^Parser, positive: bool, integer_end: int) -> (f: f64, err: Error) {
	at_least_one_digit := integer_end < len(p.scratch)
	for {
		c := peek_or_null(p)
		if c < '0' || c > '9' {
			break
		}
		append(&p.scratch, c)
		p.pos += 1
		at_least_one_digit = true
	}
	if !at_least_one_digit {
		if p.pos < len(p.text) {
			return 0, peek_error(p, .Invalid_Number)
		}
		return 0, peek_error(p, .Eof_While_Parsing_Value)
	}
	switch peek_or_null(p) {
	case 'e', 'E':
		return parse_long_exponent(p, positive, integer_end)
	}
	return f64_long_from_parts(p, positive, integer_end, 0)
}

@(private = "file")
parse_long_exponent :: proc(p: ^Parser, positive: bool, integer_end: int) -> (f: f64, err: Error) {
	positive_exp, exp := parse_exponent_digits(p) or_return
	for {
		c := peek_or_null(p)
		if c < '0' || c > '9' {
			break
		}
		p.pos += 1
		digit := i32(c - '0')
		if overflows(exp, digit, max(i32)) {
			zero_significand := true
			for d in p.scratch {
				if d != '0' {
					zero_significand = false
				}
			}
			return parse_exponent_overflow(p, positive, zero_significand, positive_exp)
		}
		exp = exp * 10 + digit
	}
	return f64_long_from_parts(p, positive, integer_end, exp if positive_exp else -exp)
}

// A fraction with more digits than a u64 holds: the digits so far go to
// `scratch`, and the rest of the number is read as a long one.
@(private = "file")
parse_decimal_overflow :: proc(p: ^Parser, positive: bool, significand: u64, exponent: i32) -> (f: f64, err: Error) {
	buf: [20]u8
	digits := strconv.write_uint(buf[:], significand, 10)
	fraction_digits := int(-exponent)
	clear(&p.scratch)
	for _ in len(digits) ..< fraction_digits {
		append(&p.scratch, '0')
	}
	append(&p.scratch, ..transmute([]u8)digits)
	integer_end := len(p.scratch) - fraction_digits
	return parse_long_decimal(p, positive, integer_end)
}

// `significand × 10^exponent`, correctly rounded; out of range when it rounds
// to infinity.
@(private = "file")
f64_from_parts :: proc(p: ^Parser, positive: bool, significand: u64, exponent: i32) -> (f: f64, err: Error) {
	// Clinger's fast path: the significand and the power of ten are exact
	// f64s, so one multiplication or division rounds correctly.
	@(static, rodata)
	POW10 := [23]f64 {
		1e0,
		1e1,
		1e2,
		1e3,
		1e4,
		1e5,
		1e6,
		1e7,
		1e8,
		1e9,
		1e10,
		1e11,
		1e12,
		1e13,
		1e14,
		1e15,
		1e16,
		1e17,
		1e18,
		1e19,
		1e20,
		1e21,
		1e22,
	}
	if significand <= 1 << 53 && exponent >= -22 && exponent <= 22 {
		f = f64(significand) // exact
		if exponent >= 0 {
			f *= POW10[exponent]
		} else {
			f /= POW10[-exponent]
		}
		return f if positive else -f, nil
	}
	buf: [48]u8
	b := strings.builder_from_bytes(buf[:])
	strings.write_u64(&b, significand)
	strings.write_byte(&b, 'e')
	strings.write_i64(&b, i64(exponent))
	return checked_float(p, positive, strings.to_string(b))
}

// `<integer>.<fraction> × 10^exponent` from `scratch`, correctly rounded.
@(private = "file")
f64_long_from_parts :: proc(p: ^Parser, positive: bool, integer_end: int, exponent: i32) -> (f: f64, err: Error) {
	text := make([dynamic]u8, 0, len(p.scratch) + 16, context.temp_allocator)
	if integer_end == 0 {
		append(&text, '0')
	} else {
		append(&text, ..p.scratch[:integer_end])
	}
	if integer_end < len(p.scratch) {
		append(&text, '.')
		append(&text, ..p.scratch[integer_end:])
	}
	append(&text, 'e')
	buf: [16]u8
	append(&text, ..transmute([]u8)strconv.write_int(buf[:], i64(exponent), 10))
	return checked_float(p, positive, string(text[:]))
}

// Reads `text`, a decimal the grammar above has checked, with core's
// correctly rounded parser; infinity is out of range.
@(private = "file")
checked_float :: proc(p: ^Parser, positive: bool, text: string) -> (f: f64, err: Error) {
	f, _ = strconv.parse_f64(text)
	if !support.is_finite(f) {
		return 0, error_here(p, .Number_Out_Of_Range)
	}
	return f if positive else -f, nil
}

@(private = "file")
is_escape :: #force_inline proc(char: u8) -> bool {
	return char == '"' || char == '\\' || char < 0x20
}

// A string whose `"` was read, through its closing `"`.
@(private = "file")
parse_str :: proc(p: ^Parser) -> (s: string, err: Error) {
	text := p.text
	start := p.pos
	escaped := false
	clear(&p.scratch)
	for {
		for p.pos < len(text) && !is_escape(text[p.pos]) {
			p.pos += 1
		}
		if p.pos == len(text) {
			return "", error_here(p, .Eof_While_Parsing_String)
		}
		switch text[p.pos] {
		case '"':
			if !escaped {
				bytes := text[start:p.pos]
				p.pos += 1
				check_utf8(p, transmute([]u8)bytes) or_return
				return bytes if p.borrowed else strings.clone(bytes, p.allocator), nil
			}
			append(&p.scratch, text[start:p.pos])
			p.pos += 1
			check_utf8(p, p.scratch[:]) or_return
			return strings.clone(string(p.scratch[:]), p.allocator), nil
		case '\\':
			append(&p.scratch, text[start:p.pos])
			escaped = true
			p.pos += 1
			parse_escape(p) or_return
			start = p.pos
		case:
			p.pos += 1
			return "", error_here(p, .Control_Character_While_Parsing_String)
		}
	}
}

// An error unless `bytes_`, a string that was just read, are UTF-8. It points
// at the first byte that is not, counting back from the closing quote.
@(private = "file")
check_utf8 :: proc(p: ^Parser, bytes_: []u8) -> Error {
	utf8_err, ok := support.utf8_validate(bytes_)
	if ok {
		return nil
	}
	line, column := position_of_index(p.text, p.pos)
	column = max(column - (len(bytes_) - utf8_err.valid_up_to), 0)
	return error_syntax(.Invalid_Unicode_Code_Point, line, column)
}

@(private = "file")
parse_escape :: proc(p: ^Parser) -> Error {
	if p.pos >= len(p.text) {
		return error_here(p, .Eof_While_Parsing_String)
	}
	c := p.text[p.pos]
	p.pos += 1
	switch c {
	case '"', '\\', '/':
		append(&p.scratch, c)
	case 'b':
		append(&p.scratch, '\b')
	case 'f':
		append(&p.scratch, '\f')
	case 'n':
		append(&p.scratch, '\n')
	case 'r':
		append(&p.scratch, '\r')
	case 't':
		append(&p.scratch, '\t')
	case 'u':
		return parse_unicode_escape(p)
	case:
		return error_here(p, .Invalid_Escape)
	}
	return nil
}

@(private = "file")
decode_hex_escape :: proc(p: ^Parser) -> (n: u16, err: Error) {
	if p.pos + 4 > len(p.text) {
		p.pos = len(p.text)
		return 0, error_here(p, .Eof_While_Parsing_String)
	}
	digits := p.text[p.pos:p.pos + 4]
	p.pos += 4
	for c in transmute([]u8)digits {
		d: u16
		switch c {
		case '0' ..= '9':
			d = u16(c - '0')
		case 'a' ..= 'f':
			d = u16(c - 'a' + 10)
		case 'A' ..= 'F':
			d = u16(c - 'A' + 10)
		case:
			return 0, error_here(p, .Invalid_Escape)
		}
		n = n << 4 | d
	}
	return n, nil
}

// A `\u` escape; a surrogate must be a leading one followed by an escaped
// trailing one.
@(private = "file")
parse_unicode_escape :: proc(p: ^Parser) -> Error {
	n := decode_hex_escape(p) or_return
	if n >= 0xdc00 && n <= 0xdfff {
		// A trailing surrogate on its own, though the message says "leading".
		return error_here(p, .Lone_Leading_Surrogate_In_Hex_Escape)
	}
	if n < 0xd800 || n > 0xdbff {
		append_rune(&p.scratch, rune(n))
		return nil
	}
	for expected in ([]u8{'\\', 'u'}) {
		if p.pos >= len(p.text) {
			return error_here(p, .Eof_While_Parsing_String)
		}
		c := p.text[p.pos]
		p.pos += 1
		if c != expected {
			return error_here(p, .Unexpected_End_Of_Hex_Escape)
		}
	}
	n2 := decode_hex_escape(p) or_return
	if n2 < 0xdc00 || n2 > 0xdfff {
		return error_here(p, .Lone_Leading_Surrogate_In_Hex_Escape)
	}
	append_rune(&p.scratch, ((rune(n) - 0xd800) << 10 | (rune(n2) - 0xdc00)) + 0x1_0000)
	return nil
}

@(private = "file")
append_rune :: proc(out: ^[dynamic]u8, r: rune) {
	bytes, width := utf8.encode_rune(r)
	append(out, ..bytes[:width])
}

// A reader of JSON text, one token at a time, for types whose readers must
// report where in the text an error is. `deserializer_begin_map` and
// `deserializer_finish_map` bracket the members of an object,
// `deserializer_begin_seq` and `deserializer_finish_seq` the elements of an
// array. Errors that the caller makes in between (`error_custom` and the like)
// have no position until a `finish` proc or `deserializer_fix_position` gives
// them where the reader stands. read.odin has readers of whole values over it.

// The strings and values it reads come from the allocator it is made with, map
// keys from temp memory. Free it with `deserializer_destroy`.
Deserializer :: struct {
	parser: Parser,
}

// A reader at the start of `text`, which must outlive it.
deserializer_from_str :: proc(text: string, allocator := context.allocator) -> Deserializer {
	return Deserializer {
		parser = Parser {
			text = text,
			remaining_depth = RECURSION_LIMIT,
			allocator = allocator,
			values = make([dynamic]Value, 0, 16),
			members = make([dynamic]Member, 0, 16),
			scratch = make([dynamic]u8, 0, 64),
		},
	}
}

// Frees the reader's scratch stacks.
deserializer_destroy :: proc(d: ^Deserializer) {
	delete(d.parser.values)
	delete(d.parser.members)
	delete(d.parser.scratch)
	d^ = {}
}

// Only whitespace may follow the value.
deserializer_end :: proc(d: ^Deserializer) -> Error {
	if _, more := parse_whitespace(&d.parser); more {
		return peek_error(&d.parser, .Trailing_Characters)
	}
	return nil
}

// The next byte that is not whitespace, not consumed; `ok` is false at the end
// of the text.
deserializer_parse_whitespace :: proc(d: ^Deserializer) -> (c_: u8, ok: bool) {
	return parse_whitespace(&d.parser)
}

// Consumes the byte `deserializer_parse_whitespace` returned.
deserializer_eat_char :: proc(d: ^Deserializer) {
	d.parser.pos += 1
}

// Reads the rest of a `null`, `true` or `false` whose first byte was eaten.
deserializer_parse_ident :: proc(d: ^Deserializer, ident: string) -> Error {
	return parse_ident(&d.parser, ident)
}

// Reads a number whose sign, if any, was eaten.
deserializer_parse_any_number :: proc(d: ^Deserializer, positive: bool) -> (n: Number, err: Error) {
	return parse_integer(&d.parser, positive)
}

// Reads a string whose `"` was eaten, through its closing `"`. Returns memory
// from `allocator`.
deserializer_parse_str :: proc(d: ^Deserializer, allocator := context.allocator) -> (s: string, err: Error) {
	tree := d.parser.allocator
	d.parser.allocator = allocator
	s, err = parse_str(&d.parser)
	d.parser.allocator = tree
	return
}

// An error caused by a byte already read.
deserializer_error :: proc(d: ^Deserializer, code: Error_Code) -> Error {
	return error_here(&d.parser, code)
}

// An error caused by the byte about to be read.
deserializer_peek_error :: proc(d: ^Deserializer, code: Error_Code) -> Error {
	return peek_error(&d.parser, code)
}

// `err` at where the reader stands, unless it has a position already. Nil stays
// nil.
deserializer_fix_position :: proc(d: ^Deserializer, err: Error) -> Error {
	if err == nil || err.line != 0 {
		return err
	}
	line, column := position_of_index(d.parser.text, d.parser.pos)
	e := new_clone(err^, context.temp_allocator)
	e.line = line
	e.column = column
	return Error(e)
}

// Reads the scalar about to be read, and says what it is and that `expected`
// was expected; an array or object is left unread.
deserializer_peek_invalid_type :: proc(d: ^Deserializer, expected: string) -> Error {
	p := &d.parser
	unexpected: Unexpected
	switch peek_or_null(p) {
	case 'n':
		p.pos += 1
		parse_ident(p, "ull") or_return
		unexpected = Unexpected_Unit{}
	case 't':
		p.pos += 1
		parse_ident(p, "rue") or_return
		unexpected = true
	case 'f':
		p.pos += 1
		parse_ident(p, "alse") or_return
		unexpected = false
	case '-':
		p.pos += 1
		n := parse_integer(p, false) or_return
		unexpected = value_unexpected(number_value(n))
	case '0' ..= '9':
		n := parse_integer(p, true) or_return
		unexpected = value_unexpected(number_value(n))
	case '"':
		p.pos += 1
		s := deserializer_parse_str(d, context.temp_allocator) or_return
		unexpected = Unexpected_Str(s)
	case '[':
		unexpected = Unexpected_Seq{}
	case '{':
		unexpected = Unexpected_Map{}
	case:
		return deserializer_fix_position(d, peek_error(p, .Expected_Some_Value))
	}
	return deserializer_fix_position(d, error_invalid_type(unexpected, expected))
}

// To call before an array or object's `[` or `{` is eaten: an error once 127
// are open.
deserializer_enter_recursion :: proc(d: ^Deserializer) -> Error {
	d.parser.remaining_depth -= 1
	if d.parser.remaining_depth == 0 {
		return peek_error(&d.parser, .Recursion_Limit_Exceeded)
	}
	return nil
}

// To call once the elements or members of the array or object were read.
deserializer_leave_recursion :: proc(d: ^Deserializer) {
	d.parser.remaining_depth += 1
}

// Reads the `]` that closes an array whose elements were read (consuming a
// trailing `,` and the whitespace after it on error).
deserializer_end_seq :: proc(d: ^Deserializer) -> Error {
	p := &d.parser
	c, ok := parse_whitespace(p)
	if !ok {
		return peek_error(p, .Eof_While_Parsing_List)
	}
	switch c {
	case ']':
		p.pos += 1
		return nil
	case ',':
		p.pos += 1
		if next, more := parse_whitespace(p); more && next == ']' {
			return peek_error(p, .Trailing_Comma)
		}
		return peek_error(p, .Trailing_Characters)
	}
	return peek_error(p, .Trailing_Characters)
}

// Reads the `}` that closes an object whose members were read.
deserializer_end_map :: proc(d: ^Deserializer) -> Error {
	p := &d.parser
	c, ok := parse_whitespace(p)
	if !ok {
		return peek_error(p, .Eof_While_Parsing_Object)
	}
	switch c {
	case '}':
		p.pos += 1
		return nil
	case ',':
		return peek_error(p, .Trailing_Comma)
	}
	return peek_error(p, .Trailing_Characters)
}

// Reads the `:` between a key and its value.
deserializer_parse_object_colon :: proc(d: ^Deserializer) -> Error {
	return parse_object_colon(&d.parser)
}

// The next value, its strings and containers from the reader's allocator. Free
// it with `value_destroy`.
deserializer_any_value :: proc(d: ^Deserializer) -> (value: Value, err: Error) {
	p := &d.parser
	value, err = parse_value(p)
	if err != nil {
		value_destroy(&value, p.allocator)
		destroy_pending(p)
		return nil, err
	}
	return value, nil
}

// Skips the next value, checking only its grammar. A number out of range, a
// string that is not UTF-8 or has a lone surrogate, and any depth of nesting
// pass.
deserializer_ignore_value :: proc(d: ^Deserializer) -> Error {
	p := &d.parser
	// The arrays and objects that are open around `enclosing`.
	clear(&p.scratch)
	enclosing: Maybe(u8)
	for {
		peek, ok := parse_whitespace(p)
		if !ok {
			return peek_error(p, .Eof_While_Parsing_Value)
		}
		opened := false
		switch peek {
		case 'n':
			p.pos += 1
			parse_ident(p, "ull") or_return
		case 't':
			p.pos += 1
			parse_ident(p, "rue") or_return
		case 'f':
			p.pos += 1
			parse_ident(p, "alse") or_return
		case '-':
			p.pos += 1
			ignore_integer(p) or_return
		case '0' ..= '9':
			ignore_integer(p) or_return
		case '"':
			p.pos += 1
			ignore_str(p) or_return
		case '[', '{':
			if outer, nested := enclosing.?; nested {
				append(&p.scratch, outer)
				enclosing = nil
			}
			p.pos += 1
			opened = true
		case:
			return peek_error(p, .Expected_Some_Value)
		}

		accept_comma := !opened
		frame := peek
		if !opened {
			if outer, nested := enclosing.?; nested {
				enclosing = nil
				frame = outer
			} else {
				frame = pop_safe(&p.scratch) or_break
			}
		}

		for {
			c, more := parse_whitespace(p)
			if !more {
				return peek_error(p, .Eof_While_Parsing_List if frame == '[' else .Eof_While_Parsing_Object)
			}
			if c == ',' && accept_comma {
				p.pos += 1
				break
			}
			if !(c == ']' && frame == '[') && !(c == '}' && frame == '{') {
				if accept_comma {
					return peek_error(
						p,
						.Expected_List_Comma_Or_End if frame == '[' else .Expected_Object_Comma_Or_End,
					)
				}
				break
			}
			p.pos += 1
			if len(p.scratch) == 0 {
				return nil
			}
			frame = pop(&p.scratch)
			accept_comma = true
		}

		if frame == '{' {
			c, more := parse_whitespace(p)
			if !more {
				return peek_error(p, .Eof_While_Parsing_Object)
			}
			if c != '"' {
				return peek_error(p, .Key_Must_Be_A_String)
			}
			p.pos += 1
			ignore_str(p) or_return
			parse_object_colon(p) or_return
		}
		enclosing = frame
	}
	return nil
}

// Skips a number whose sign was read.
@(private = "file")
ignore_integer :: proc(p: ^Parser) -> Error {
	c := peek_or_null(p)
	if p.pos < len(p.text) {
		p.pos += 1
	}
	switch c {
	case '0':
		// There can be only one leading '0'.
		if next := peek_or_null(p); next >= '0' && next <= '9' {
			return peek_error(p, .Invalid_Number)
		}
	case '1' ..= '9':
		ignore_digits(p)
	case:
		return error_here(p, .Invalid_Number)
	}
	switch peek_or_null(p) {
	case '.':
		p.pos += 1
		if !ignore_digits(p) {
			return peek_error(p, .Invalid_Number)
		}
		switch peek_or_null(p) {
		case 'e', 'E':
			return ignore_exponent(p)
		}
	case 'e', 'E':
		return ignore_exponent(p)
	}
	return nil
}

// Skips digits; false when there are none.
@(private = "file")
ignore_digits :: proc(p: ^Parser) -> (ok: bool) {
	for {
		c := peek_or_null(p)
		if c < '0' || c > '9' {
			return ok
		}
		p.pos += 1
		ok = true
	}
}

@(private = "file")
ignore_exponent :: proc(p: ^Parser) -> Error {
	p.pos += 1 // 'e' or 'E'
	switch peek_or_null(p) {
	case '+', '-':
		p.pos += 1
	}
	// A digit follows the exponent place.
	c := peek_or_null(p)
	if p.pos < len(p.text) {
		p.pos += 1
	}
	if c < '0' || c > '9' {
		return error_here(p, .Invalid_Number)
	}
	ignore_digits(p)
	return nil
}

// Skips the rest of a string whose `"` was read.
@(private = "file")
ignore_str :: proc(p: ^Parser) -> Error {
	for {
		for p.pos < len(p.text) && !is_escape(p.text[p.pos]) {
			p.pos += 1
		}
		if p.pos == len(p.text) {
			return error_here(p, .Eof_While_Parsing_String)
		}
		switch p.text[p.pos] {
		case '"':
			p.pos += 1
			return nil
		case '\\':
			p.pos += 1
			ignore_escape(p) or_return
		case:
			return error_here(p, .Control_Character_While_Parsing_String)
		}
	}
}

@(private = "file")
ignore_escape :: proc(p: ^Parser) -> Error {
	if p.pos >= len(p.text) {
		return error_here(p, .Eof_While_Parsing_String)
	}
	c := p.text[p.pos]
	p.pos += 1
	switch c {
	case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
	case 'u':
		// Whether the code point is valid doesn't matter here.
		decode_hex_escape(p) or_return
	case:
		return error_here(p, .Invalid_Escape)
	}
	return nil
}

// Eats the `[` of an array, or returns an error that names what was found and
// `expected`. When it returns nil, read the elements with
// `deserializer_seq_has_next_element`, then call `deserializer_finish_seq` with
// the error of an element, if any.
deserializer_begin_seq :: proc(d: ^Deserializer, expected: string) -> Error {
	c, ok := parse_whitespace(&d.parser)
	if !ok {
		return peek_error(&d.parser, .Eof_While_Parsing_Value)
	}
	if c != '[' {
		return deserializer_fix_position(d, deserializer_peek_invalid_type(d, expected))
	}
	deserializer_enter_recursion(d) or_return
	d.parser.pos += 1
	return nil
}

// Reads the closing `]` of an array whose elements were read with the error
// `visit_err`. Returns that error, else its own, at where the reader stands
// when it has no position.
deserializer_finish_seq :: proc(d: ^Deserializer, visit_err: Error) -> Error {
	deserializer_leave_recursion(d)
	end_err := deserializer_end_seq(d)
	err := visit_err if visit_err != nil else end_err
	return deserializer_fix_position(d, err)
}

// Whether the array has another element, eating the `,` before it. `first`
// starts true for each array.
deserializer_seq_has_next_element :: proc(d: ^Deserializer, first: ^bool) -> (more: bool, err: Error) {
	p := &d.parser
	peek, ok := parse_whitespace(p)
	if !ok {
		return false, peek_error(p, .Eof_While_Parsing_List)
	}
	if peek == ']' {
		return false, nil
	}
	if first^ {
		first^ = false
		return true, nil
	}
	if peek == ',' {
		p.pos += 1
		next, more_ := parse_whitespace(p)
		if !more_ {
			return false, peek_error(p, .Eof_While_Parsing_Value)
		}
		if next == ']' {
			return false, peek_error(p, .Trailing_Comma)
		}
		return true, nil
	}
	return false, peek_error(p, .Expected_List_Comma_Or_End)
}

// Eats the `{` of an object, or returns an error that names what was found and
// `expected`. When it returns nil, read the members with
// `deserializer_map_has_next_key`, `deserializer_map_key` and
// `deserializer_parse_object_colon`, then call `deserializer_finish_map` with
// the error of a member, if any.
deserializer_begin_map :: proc(d: ^Deserializer, expected: string) -> Error {
	c, ok := parse_whitespace(&d.parser)
	if !ok {
		return peek_error(&d.parser, .Eof_While_Parsing_Value)
	}
	if c != '{' {
		return deserializer_fix_position(d, deserializer_peek_invalid_type(d, expected))
	}
	deserializer_enter_recursion(d) or_return
	d.parser.pos += 1
	return nil
}

// Reads the closing `}` of an object whose members were read with the error
// `visit_err`. Returns that error, else its own, at where the reader stands
// when it has no position.
deserializer_finish_map :: proc(d: ^Deserializer, visit_err: Error) -> Error {
	deserializer_leave_recursion(d)
	end_err := deserializer_end_map(d)
	err := visit_err if visit_err != nil else end_err
	return deserializer_fix_position(d, err)
}

// Whether the object has another member, eating the `,` before it. `first`
// starts true for each object.
deserializer_map_has_next_key :: proc(d: ^Deserializer, first: ^bool) -> (more: bool, err: Error) {
	p := &d.parser
	peek, ok := parse_whitespace(p)
	if !ok {
		return false, peek_error(p, .Eof_While_Parsing_Object)
	}
	if peek == '}' {
		return false, nil
	}
	if first^ {
		first^ = false
		if peek == '"' {
			return true, nil
		}
		return false, peek_error(p, .Key_Must_Be_A_String)
	}
	if peek == ',' {
		p.pos += 1
		next, more_ := parse_whitespace(p)
		if !more_ {
			return false, peek_error(p, .Eof_While_Parsing_Value)
		}
		switch next {
		case '"':
			return true, nil
		case '}':
			return false, peek_error(p, .Trailing_Comma)
		}
		return false, peek_error(p, .Key_Must_Be_A_String)
	}
	return false, peek_error(p, .Expected_Object_Comma_Or_End)
}

// The key whose `"` is next. Returns temp memory.
deserializer_map_key :: proc(d: ^Deserializer) -> (key: string, err: Error) {
	d.parser.pos += 1
	return deserializer_parse_str(d, context.temp_allocator)
}

// Whether a value follows (`ok`), or a `null` was read.
deserializer_option :: proc(d: ^Deserializer) -> (ok: bool, err: Error) {
	if c, more := parse_whitespace(&d.parser); more && c == 'n' {
		d.parser.pos += 1
		parse_ident(&d.parser, "ull") or_return
		return false, nil
	}
	return true, nil
}

// The string, or an error that names what was found and `expected`. Returns
// temp memory. A caller that refuses the string gives its error a position with
// `deserializer_fix_position`.
deserializer_str :: proc(d: ^Deserializer, expected: string) -> (s: string, err: Error) {
	c, ok := parse_whitespace(&d.parser)
	if !ok {
		return "", peek_error(&d.parser, .Eof_While_Parsing_Value)
	}
	if c != '"' {
		return "", deserializer_fix_position(d, deserializer_peek_invalid_type(d, expected))
	}
	d.parser.pos += 1
	return deserializer_parse_str(d, context.temp_allocator)
}

// The number, or an error that names what was found and
// `expected`. A caller that refuses the number gives its error a position with
// `deserializer_fix_position`.
deserializer_number :: proc(d: ^Deserializer, expected: string) -> (n: Number, err: Error) {
	c, ok := parse_whitespace(&d.parser)
	if !ok {
		return n, peek_error(&d.parser, .Eof_While_Parsing_Value)
	}
	switch c {
	case '-':
		d.parser.pos += 1
		return parse_integer(&d.parser, false)
	case '0' ..= '9':
		return parse_integer(&d.parser, true)
	}
	return n, deserializer_fix_position(d, deserializer_peek_invalid_type(d, expected))
}

// A `null`, or an error that names what was found and `expected`.
deserializer_unit :: proc(d: ^Deserializer, expected: string) -> Error {
	c, ok := parse_whitespace(&d.parser)
	if !ok {
		return peek_error(&d.parser, .Eof_While_Parsing_Value)
	}
	if c == 'n' {
		d.parser.pos += 1
		return parse_ident(&d.parser, "ull")
	}
	return deserializer_fix_position(d, deserializer_peek_invalid_type(d, expected))
}
