package mln_third_party_read_fonts

// Various types of number parsers.

import font_types "mln:third_party/font_types"

@(private)
parse_int :: proc(cursor: ^Cursor, b0: u8) -> (value: i32, err: Error) {
	// Size   b0 range     Value range              Value calculation
	//--------------------------------------------------------------------------------
	// 1      32 to 246    -107 to +107             b0 - 139
	// 2      247 to 250   +108 to +1131            (b0 - 247) * 256 + b1 + 108
	// 2      251 to 254   -1131 to -108            -(b0 - 251) * 256 - b1 - 108
	// 3      28           -32768 to +32767         b1 << 8 | b2
	// 5      29           -(2^31) to +(2^31 - 1)   b1 << 24 | b2 << 16 | b3 << 8 | b4
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-3-operand-encoding>
	switch b0 {
	case 32 ..= 246:
		return i32(b0) - 139, .None
	case 247 ..= 250:
		b1, read_err := cursor_read(cursor, u8)
		error_from_read_error(read_err) or_return
		return (i32(b0) - 247) * 256 + i32(b1) + 108, .None
	case 251 ..= 254:
		b1, read_err := cursor_read(cursor, u8)
		error_from_read_error(read_err) or_return
		return -(i32(b0) - 251) * 256 - i32(b1) - 108, .None
	case 28:
		v, read_err := cursor_read(cursor, i16)
		error_from_read_error(read_err) or_return
		return i32(v), .None
	case 29:
		v, read_err := cursor_read(cursor, i32)
		error_from_read_error(read_err) or_return
		return v, .None
	case:
		return 0, .Malformed
	}
}

// Various unnamed constants inlined in FreeType's cff_parse_real function
// <<https://gitlab.freedesktop.org/freetype/freetype/-/blob/82090e67c24259c343c83fd9cefe6ff0be7a7eca/src/cff/cffparse.c#L183>>

// Value returned on overflow
@(private)
BCD_OVERFLOW :: font_types.Fixed(0x7FFFFFFF)
// Value returned on underflow
@(private)
BCD_UNDERFLOW :: font_types.FIXED_ZERO
// Limit at which we stop accumulating `number` and increase
// the exponent instead
@(private = "file")
BCD_NUMBER_LIMIT :: i32(0xCCCCCCC)
// Limit for the integral part of the result
@(private = "file")
BCD_INTEGER_LIMIT :: i32(0x7FFF)

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/82090e67c24259c343c83fd9cefe6ff0be7a7eca/src/cff/cffparse.c#L150>
@(private, rodata)
bcd_power_tens := [10]i32{1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000}

// Components for computing a fixed point value for a binary coded decimal
// number.
Bcd_Components :: struct {
	// If overflow or underflow is detected early, then this
	// contains the resulting value and we skip further
	// processing.
	error:        Maybe(font_types.Fixed),
	number:       i32,
	sign:         i32,
	exponent:     i32,
	exponent_add: i32,
	integer_len:  i32,
	fraction_len: i32,
}

// Parse a binary coded decimal number.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/82090e67c24259c343c83fd9cefe6ff0be7a7eca/src/cff/cffparse.c#L183>
@(private)
bcd_components_parse :: proc(cursor: ^Cursor) -> (components: Bcd_Components, err: Error) {
	Phase :: enum u8 {
		Integer,
		Fraction,
		Exponent,
	}
	phase := Phase.Integer
	sign := i32(1)
	exponent_sign := i32(1)
	number, exponent, exponent_add, integer_len, fraction_len: i32
	have_overflow: bool
	// Nibble value    Represents
	//----------------------------------
	// 0 to 9          0 to 9
	// a               . (decimal point)
	// b               E
	// c               E-
	// d               <reserved>
	// e               - (minus)
	// f               end of number
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-5-nibble-definitions>
	outer: for {
		b, read_err := cursor_read(cursor, u8)
		error_from_read_error(read_err) or_return
		for nibble in ([2]u8{(b >> 4) & 0xF, b & 0xF}) {
			switch phase {
			case .Integer:
				switch nibble {
				case 0x0 ..= 0x9:
					if number >= BCD_NUMBER_LIMIT {
						exponent_add += 1
					} else if nibble != 0 || number != 0 {
						number = number * 10 + i32(nibble)
						integer_len += 1
					}
				case 0xE:
					sign = -1
				case 0xA:
					phase = .Fraction
				case 0xB:
					phase = .Exponent
				case 0xC:
					phase = .Exponent
					exponent_sign = -1
				case:
					break outer
				}
			case .Fraction:
				switch nibble {
				case 0x0 ..= 0x9:
					if nibble == 0 && number == 0 {
						exponent_add -= 1
					} else if number < BCD_NUMBER_LIMIT && fraction_len < 9 {
						number = number * 10 + i32(nibble)
						fraction_len += 1
					}
				case 0xB:
					phase = .Exponent
				case 0xC:
					phase = .Exponent
					exponent_sign = -1
				case:
					break outer
				}
			case .Exponent:
				switch nibble {
				case 0x0 ..= 0x9:
					// Arbitrarily limit exponent. Keep consuming
					// nibbles so the cursor ends up after the
					// number
					if exponent > 1000 {
						have_overflow = true
					} else {
						exponent = exponent * 10 + i32(nibble)
					}
				case:
					break outer
				}
			}
		}
	}
	if have_overflow && number != 0 {
		return {error = BCD_UNDERFLOW if exponent_sign == -1 else BCD_OVERFLOW * font_types.Fixed(sign)}, .None
	}
	exponent *= exponent_sign
	return {
			number = number,
			sign = sign,
			exponent = exponent,
			exponent_add = exponent_add,
			integer_len = integer_len,
			fraction_len = fraction_len,
		},
		.None
}

// Returns the fixed point value for the precomputed components,
// optionally using an internal scale factor of 1000 to
// increase fractional precision.
bcd_components_value :: proc(self: ^Bcd_Components, scale_by_1000: bool) -> font_types.Fixed {
	if error, ok := self.error.?; ok {
		return error
	}
	number := self.number
	if number == 0 {
		return font_types.FIXED_ZERO
	}
	exponent := self.exponent + self.exponent_add
	if scale_by_1000 {
		exponent += 3
	}
	integer_len := self.integer_len + exponent
	fraction_len := self.fraction_len - exponent
	if integer_len > 5 {
		return BCD_OVERFLOW
	}
	if integer_len < -5 {
		return BCD_UNDERFLOW
	}
	// Remove non-significant digits
	if integer_len < 0 {
		number /= bcd_power_tens[-integer_len]
		fraction_len += integer_len
	}
	// Can only happen if exponent was non-zero
	if fraction_len == 10 {
		number /= 10
		fraction_len -= 1
	}
	// Convert to fixed
	result: i32
	if fraction_len > 0 {
		b := bcd_power_tens[fraction_len]
		if number / b > BCD_INTEGER_LIMIT {
			result = 0
		} else {
			result = i32(font_types.fixed_div(font_types.Fixed(number), font_types.Fixed(b)))
		}
	} else {
		number *= bcd_power_tens[-fraction_len]
		if number > BCD_INTEGER_LIMIT {
			return BCD_OVERFLOW
		}
		result = number << 16
	}
	if scale_by_1000 {
		// FreeType stores the scaled value and does a fixed division by
		// 1000 when the blue metrics are requested. We just do it here
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/psaux/psft.c#L554>
		result = i32(font_types.fixed_div(font_types.Fixed(result), font_types.fixed_from_i32(1000)))
	}
	return font_types.Fixed(result * self.sign)
}

// Returns the fixed point value for the components along with a
// dynamically determined scale factor.
//
// Use for processing FontMatrix components.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/cff/cffparse.c#L332>
@(private)
bcd_components_dynamically_scaled_value :: proc(self: ^Bcd_Components) -> (value: font_types.Fixed, scaling: i32) {
	if error, ok := self.error.?; ok {
		return error, 0
	}
	number := self.number
	if number == 0 {
		return font_types.FIXED_ZERO, 0
	}
	exponent := self.exponent + self.exponent_add + self.integer_len
	fraction_len := self.fraction_len + self.integer_len
	result: font_types.Fixed
	if fraction_len <= 5 {
		if number > BCD_INTEGER_LIMIT {
			result = font_types.fixed_div(font_types.Fixed(number), font_types.Fixed(10))
			scaling = exponent - fraction_len + 1
		} else {
			if exponent > 0 {
				// Make scaling as small as possible
				new_fraction_len := min(exponent, 5)
				shift := new_fraction_len - fraction_len
				if shift > 0 {
					exponent -= new_fraction_len
					number *= bcd_power_tens[shift]
					if number > BCD_INTEGER_LIMIT {
						number /= 10
						exponent += 1
					}
				} else {
					exponent -= fraction_len
				}
			} else {
				exponent -= fraction_len
			}
			result = font_types.Fixed(number << 16)
			scaling = exponent
		}
	} else if (number / bcd_power_tens[fraction_len - 5]) > BCD_INTEGER_LIMIT {
		result = font_types.fixed_div(font_types.Fixed(number), font_types.Fixed(bcd_power_tens[fraction_len - 4]))
		scaling = exponent - 4
	} else {
		result = font_types.fixed_div(font_types.Fixed(number), font_types.Fixed(bcd_power_tens[fraction_len - 5]))
		scaling = exponent - 5
	}
	return font_types.Fixed(i32(result) * self.sign), scaling
}

// Parse a fixed point value with a dynamic scaling factor.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/cff/cffparse.c#L580>
@(private)
parse_fixed_dynamic :: proc(cursor: ^Cursor) -> (value: font_types.Fixed, scaling: i32, err: Error) {
	b0, read_err := cursor_read(cursor, u8)
	error_from_read_error(read_err) or_return
	switch b0 {
	case 30:
		components := bcd_components_parse(cursor) or_return
		value, scaling = bcd_components_dynamically_scaled_value(&components)
		return value, scaling, .None
	case 28, 29, 32 ..= 254:
		num := parse_int(cursor, b0) or_return
		int_len := 10
		if num > BCD_INTEGER_LIMIT {
			for i in 5 ..< len(bcd_power_tens) {
				if num < bcd_power_tens[i] {
					int_len = i
					break
				}
			}
			scaling_index := int_len - 5
			if num - bcd_power_tens[scaling_index] > BCD_INTEGER_LIMIT {
				scaling_index += 1
			}
			return font_types.fixed_div(font_types.Fixed(num), font_types.Fixed(bcd_power_tens[scaling_index])),
				i32(scaling_index),
				.None
		}
		return font_types.Fixed(num << 16), 0, .None
	case:
		return 0, 0, .Malformed
	}
}
