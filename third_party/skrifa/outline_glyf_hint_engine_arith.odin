package mln_third_party_skrifa

// Arithmetic and math instructions.
//
// Implements 10 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#arithmetic-and-math-instructions>

import read_fonts "mln:third_party/read_fonts"

// ADD[] (0x60)
//
// Pops: n1, n2 (F26Dot6)
// Pushes: (n2 + n1)
//
// Pops n1 and n2 off the stack and pushes the sum of the two elements
// onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#add>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2866>
@(private)
engine_op_add :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return a + b, nil
		},
	)
}

// SUB[] (0x61)
//
// Pops: n1, n2 (F26Dot6)
// Pushes: (n2 - n1)
//
// Pops n1 and n2 off the stack and pushes the difference of the two
// elements onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#subtract>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2879>
@(private)
engine_op_sub :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return a - b, nil
		},
	)
}

// DIV[] (0x62)
//
// Pops: n1, n2 (F26Dot6)
// Pushes: (n2 / n1)
//
// Pops n1 and n2 off the stack and pushes onto the stack the quotient
// obtained by dividing n2 by n1. Note that this truncates rather than
// rounds the value.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#divide>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2892>
@(private)
engine_op_div :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			if b == 0 {
				return 0, read_fonts.Hint_Error_Kind_Divide_By_Zero{}
			}
			return mul_div_no_round(a, 64, b), nil
		},
	)
}

// MUL[] (0x63)
//
// Pops: n1, n2 (F26Dot6)
// Pushes: (n2 * n1)
//
// Pops n1 and n2 off the stack and pushes onto the stack the product of
// the two elements.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#multiply>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2909>
@(private)
engine_op_mul :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return mul_div(a, b, 64), nil
		},
	)
}

// ABS[] (0x64)
//
// Pops: n
// Pushes: |n|: absolute value of n (F26Dot6)
//
// Pops n off the stack and pushes onto the stack the absolute value of n.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#absolute-value>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2922>
@(private)
engine_op_abs :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_unary(
		&self.value_stack,
		proc(n: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return abs(n), nil // abs(min(i32)) is min(i32).
		},
	)
}

// NEG[] (0x65)
//
// Pops: n1
// Pushes: -n1: negation of n1 (F26Dot6)
//
// This instruction pops n1 off the stack and pushes onto the stack the
// negated value of n1.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#negate>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2936>
@(private)
engine_op_neg :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_unary(
		&self.value_stack,
		proc(n1: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return -n1, nil // -min(i32) is min(i32).
		},
	)
}

// FLOOR[] (0x66)
//
// Pops: n1: number whose floor is desired (F26Dot6)
// Pushes: n: floor of n1 (F26Dot6)
//
// Pops n1 and returns n, the greatest integer value less than or equal to n1.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#floor>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2949>
@(private)
engine_op_floor :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_unary(&self.value_stack, proc(n1: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
		return floor(n1), nil
	})
}

// CEILING[] (0x67)
//
// Pops: n1: number whose ceiling is desired (F26Dot6)
// Pushes: n: ceiling of n1 (F26Dot6)
//
// Pops n1 and returns n, the least integer value greater than or equal to n1.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#ceiling>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2962>
@(private)
engine_op_ceiling :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_unary(&self.value_stack, proc(n1: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
		return ceil(n1), nil
	})
}

// MAX[] (0x8B)
//
// Pops: e1, e2
// Pushes: maximum of e1 and e2
//
// Pops two elements, e1 and e2, from the stack and pushes the larger of
// these two quantities onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#maximum-of-top-two-stack-elements>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3171>
@(private)
engine_op_max :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return max(a, b), nil
		},
	)
}

// MIN[] (0x8C)
//
// Pops: e1, e2
// Pushes: minimum of e1 and e2
//
// Pops two elements, e1 and e2, from the stack and pushes the smaller
// of these two quantities onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#minimum-of-top-two-stack-elements>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3185>
@(private)
engine_op_min :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return min(a, b), nil
		},
	)
}
