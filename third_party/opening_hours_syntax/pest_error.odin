package mln_third_party_opening_hours_syntax

// Syntax errors, with the texts of the pest crate's errors.

import "core:fmt"
import "core:strings"
import "mln:support"

// A syntax error; nil is none. It and all that it points at live in temp
// memory: format it before the temp allocator is reset.
Pest_Error :: distinct ^Pest_Error_Data

Pest_Error_Data :: struct {
	variant:  Pest_Error_Variant,
	location: Pest_Input_Location,
	line_col: Pest_Line_Col_Location,
	inner:    ^Pest_Error_Inner, // Owned (temp memory).
}

// What the report quotes of the input.
Pest_Error_Inner :: struct {
	path:           Maybe(string),
	line:           string,
	continued_line: Maybe(string),
}

Pest_Error_Variant :: union {
	Pest_Error_Variant_Parsing_Error,
}

// The rules that were tried where the input stopped matching.
Pest_Error_Variant_Parsing_Error :: struct {
	// Rules that were expected.
	positives: []Rule,
	// Rules that must not match there but did.
	negatives: []Rule,
}

// Where in the input the error is.
Pest_Input_Location :: union {
	// A byte offset.
	Pest_Input_Location_Pos,
}

Pest_Input_Location_Pos :: distinct int

// The line and column of the error.
Pest_Line_Col_Location :: union {
	Pest_Line_Col_Location_Pos,
}

// The line, then the column, both from 1.
Pest_Line_Col_Location_Pos :: distinct [2]int

// An error at `pos`, in temp memory.
//
//	error := pest_error_make_from_pos(
//		Pest_Error_Variant_Parsing_Error{positives = {.Opening_Hours}, negatives = {.EOI}},
//		position_from_start(""),
//	)
pest_error_make_from_pos :: proc(variant: Pest_Error_Variant, pos: Position) -> Pest_Error {
	visualize_ws := position_match_char(pos, '\n') || position_match_char(pos, '\r')
	line_of := position_line_of(pos)
	line: string
	if visualize_ws {
		line = visualize_whitespace(line_of)
	} else {
		line, _ = strings.remove_all(line_of, "\r", context.temp_allocator)
		line, _ = strings.remove_all(line, "\n", context.temp_allocator)
	}
	line_col: Pest_Line_Col_Location_Pos
	line_col[0], line_col[1] = position_line_col(pos)
	inner := new(Pest_Error_Inner, context.temp_allocator)
	inner^ = Pest_Error_Inner {
		line = line,
	}
	data := new(Pest_Error_Data, context.temp_allocator)
	data^ = Pest_Error_Data {
		variant  = variant,
		location = Pest_Input_Location_Pos(pos.pos),
		line_col = line_col,
		inner    = inner,
	}
	return Pest_Error(data)
}

@(private = "file")
pest_error_start :: proc(self: Pest_Error) -> (line: int, col: int) {
	switch line_col in self.line_col {
	case Pest_Line_Col_Location_Pos:
		return line_col[0], line_col[1]
	}
	return
}

@(private = "file")
pest_error_spacing :: proc(self: Pest_Error) -> string {
	line, _ := pest_error_start(self)
	return strings.repeat(" ", len(fmt.tprintf("%d", line)), context.temp_allocator)
}

@(private = "file")
pest_error_underline :: proc(self: Pest_Error) -> string {
	underline := strings.builder_make(context.temp_allocator)

	_, start := pest_error_start(self)
	offset := start - 1

	taken := 0
	for c in self.inner.line {
		if taken >= offset {
			break
		}
		taken += 1
		strings.write_byte(&underline, '\t' if c == '\t' else ' ')
	}

	strings.write_string(&underline, "^---")

	return strings.to_string(underline)
}

@(private = "file")
pest_error_parsing_error_message :: proc(positives: []Rule, negatives: []Rule) -> string {
	switch {
	case len(negatives) != 0 && len(positives) != 0:
		return fmt.tprintf(
			"unexpected %s; expected %s",
			pest_error_enumerate(negatives),
			pest_error_enumerate(positives),
		)
	case len(negatives) != 0:
		return fmt.tprintf("unexpected %s", pest_error_enumerate(negatives))
	case len(positives) != 0:
		return fmt.tprintf("expected %s", pest_error_enumerate(positives))
	case:
		return "unknown parsing error"
	}
}

// The names of `rules` as a list: `a, b, or c`.
@(private = "file")
pest_error_enumerate :: proc(rules: []Rule) -> string {
	switch l := len(rules); l {
	case 0:
		return ""
	case 1:
		return rule_debug_names[rules[0]]
	case 2:
		return fmt.tprintf("%s or %s", rule_debug_names[rules[0]], rule_debug_names[rules[1]])
	case:
		non_separated := rule_debug_names[rules[l - 1]]
		separated := strings.builder_make(context.temp_allocator)
		for rule, i in rules[:l - 1] {
			if i > 0 {
				strings.write_string(&separated, ", ")
			}
			strings.write_string(&separated, rule_debug_names[rule])
		}
		return fmt.tprintf("%s, or %s", strings.to_string(separated), non_separated)
	}
}

// The error's report: its place, the line with a mark below it, and the
// message.
@(private)
pest_error_text :: proc(self: Pest_Error) -> string {
	spacing := pest_error_spacing(self)
	path := ""
	if p, ok := self.inner.path.?; ok {
		path = fmt.tprintf("%s:", p)
	}

	line, col := pest_error_start(self)
	return fmt.tprintf(
		"%s--> %s%d:%d\n%s |\n%d | %s\n%s | %s\n%s |\n%s = %s",
		spacing,
		path,
		line,
		col,
		spacing,
		line,
		self.inner.line,
		spacing,
		pest_error_underline(self),
		spacing,
		spacing,
		pest_error_variant_message(self.variant),
	)
}

// The message, in temp memory: `unexpected a; expected b or c`.
pest_error_variant_message :: proc(self: Pest_Error_Variant) -> string {
	switch v in self {
	case Pest_Error_Variant_Parsing_Error:
		return pest_error_parsing_error_message(v.positives, v.negatives)
	}
	return ""
}

pest_error_format :: proc(b: ^strings.Builder, self: Pest_Error) {
	strings.write_string(b, pest_error_text(self))
}

// Writes the fields of the error, as `Error { variant: ParsingError { .. }, ..
// }`.
pest_error_debug_format :: proc(b: ^strings.Builder, self: Pest_Error) {
	strings.write_string(b, "Error { variant: ")
	switch v in self.variant {
	case Pest_Error_Variant_Parsing_Error:
		strings.write_string(b, "ParsingError { positives: ")
		write_debug_rules(b, v.positives)
		strings.write_string(b, ", negatives: ")
		write_debug_rules(b, v.negatives)
		strings.write_string(b, " }")
	}
	strings.write_string(b, ", location: ")
	switch l in self.location {
	case Pest_Input_Location_Pos:
		fmt.sbprintf(b, "Pos(%d)", int(l))
	}
	strings.write_string(b, ", line_col: ")
	switch l in self.line_col {
	case Pest_Line_Col_Location_Pos:
		fmt.sbprintf(b, "Pos((%d, %d))", l[0], l[1])
	}
	strings.write_string(b, ", inner: ErrorInner { path: ")
	support.write_rust_debug_maybe(b, self.inner.path, support.write_rust_debug_str)
	strings.write_string(b, ", line: ")
	support.write_rust_debug_str(b, self.inner.line)
	strings.write_string(b, ", continued_line: ")
	support.write_rust_debug_maybe(b, self.inner.continued_line, support.write_rust_debug_str)
	strings.write_string(b, ", parse_attempts: None } }")
}

@(private = "file")
write_debug_rules :: proc(b: ^strings.Builder, rules: []Rule) {
	strings.write_byte(b, '[')
	for rule, i in rules {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		strings.write_string(b, rule_debug_names[rule])
	}
	strings.write_byte(b, ']')
}

@(private = "file")
visualize_whitespace :: proc(input: string) -> string {
	s, _ := strings.replace_all(input, "\r", "␍", context.temp_allocator)
	s, _ = strings.replace_all(s, "\n", "␊", context.temp_allocator)
	return s
}
