package mln_third_party_serde_json

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

import "mln:support"

// What kind of failure an `Error` is.
Category :: enum u8 {
	// An I/O failure (no reader or writer of this package fails so).
	Io,
	// Input that is not valid JSON.
	Syntax,
	// Valid JSON of the wrong shape for what reads it (`error_custom` and the
	// errors made with it).
	Data,
	// Input that ends in the middle of a value.
	Eof,
}

// `.Message` carries its text in `Error_Impl.message`.
Error_Code :: enum u8 {
	Message,
	Io,
	Eof_While_Parsing_List,
	Eof_While_Parsing_Object,
	Eof_While_Parsing_String,
	Eof_While_Parsing_Value,
	Expected_Colon,
	Expected_List_Comma_Or_End,
	Expected_Object_Comma_Or_End,
	Expected_Some_Ident,
	Expected_Some_Value,
	Expected_Double_Quote,
	Invalid_Escape,
	Invalid_Number,
	Number_Out_Of_Range,
	Invalid_Unicode_Code_Point,
	Control_Character_While_Parsing_String,
	Key_Must_Be_A_String,
	Expected_Numeric_Key,
	Float_Key_Must_Be_Finite,
	Lone_Leading_Surrogate_In_Hex_Escape,
	Trailing_Comma,
	Trailing_Characters,
	Unexpected_End_Of_Hex_Escape,
	Recursion_Limit_Exceeded,
}

// These texts, and those of the errors below, are serde_json's and serde's.
@(private = "file", rodata)
error_code_text := [Error_Code]string {
	.Message                                = "",
	.Io                                     = "I/O error",
	.Eof_While_Parsing_List                 = "EOF while parsing a list",
	.Eof_While_Parsing_Object               = "EOF while parsing an object",
	.Eof_While_Parsing_String               = "EOF while parsing a string",
	.Eof_While_Parsing_Value                = "EOF while parsing a value",
	.Expected_Colon                         = "expected `:`",
	.Expected_List_Comma_Or_End             = "expected `,` or `]`",
	.Expected_Object_Comma_Or_End           = "expected `,` or `}`",
	.Expected_Some_Ident                    = "expected ident",
	.Expected_Some_Value                    = "expected value",
	.Expected_Double_Quote                  = "expected `\"`",
	.Invalid_Escape                         = "invalid escape",
	.Invalid_Number                         = "invalid number",
	.Number_Out_Of_Range                    = "number out of range",
	.Invalid_Unicode_Code_Point             = "invalid unicode code point",
	.Control_Character_While_Parsing_String = "control character (\\u0000-\\u001F) found while parsing a string",
	.Key_Must_Be_A_String                   = "key must be a string",
	.Expected_Numeric_Key                   = "invalid value: expected key to be a number in quotes",
	.Float_Key_Must_Be_Finite               = "float key must be finite (got NaN or +/-inf)",
	.Lone_Leading_Surrogate_In_Hex_Escape   = "lone leading surrogate in hex escape",
	.Trailing_Comma                         = "trailing comma",
	.Trailing_Characters                    = "trailing characters",
	.Unexpected_End_Of_Hex_Escape           = "unexpected end of hex escape",
	.Recursion_Limit_Exceeded               = "recursion limit exceeded",
}

Error_Impl :: struct {
	code:    Error_Code,
	// `.Message`'s text. Borrowed: temp memory, like the error.
	message: string,
	// Where the reader stopped, counting from 1 (`column` counts bytes);
	// both 0 when the error has no position.
	line:    int,
	column:  int,
}

// Nil is success. The error and its text live in temp memory: whoever keeps a
// message formats it with `error_format` into memory of its own.
Error :: distinct ^Error_Impl

// The line the error is on, counting from 1; 0 when it has no position.
error_line :: proc(err: Error) -> int {
	return err.line if err != nil else 0
}

// The byte column the error is at on its line, counting from 1; 0 when it has
// no position.
error_column :: proc(err: Error) -> int {
	return err.column if err != nil else 0
}

// The kind of failure `err` is.
error_classify :: proc(err: Error) -> Category {
	if err == nil {
		return .Data
	}
	#partial switch err.code {
	case .Message:
		return .Data
	case .Io:
		return .Io
	case .Eof_While_Parsing_List, .Eof_While_Parsing_Object, .Eof_While_Parsing_String, .Eof_While_Parsing_Value:
		return .Eof
	}
	return .Syntax
}

// Whether `err` is an I/O failure.
error_is_io :: proc(err: Error) -> bool {
	return err != nil && error_classify(err) == .Io
}

// Whether `err` is input that is not valid JSON.
error_is_syntax :: proc(err: Error) -> bool {
	return err != nil && error_classify(err) == .Syntax
}

// Whether `err` is valid JSON of the wrong shape (`error_custom`).
error_is_data :: proc(err: Error) -> bool {
	return err != nil && error_classify(err) == .Data
}

// Whether `err` is input that ends in the middle of a value.
error_is_eof :: proc(err: Error) -> bool {
	return err != nil && error_classify(err) == .Eof
}

// Writes the message of `err`, then ` at line L column C` when it has a
// position.
error_format :: proc(b: ^strings.Builder, err: Error) {
	if err == nil {
		return
	}
	if err.code == .Message {
		strings.write_string(b, err.message)
	} else {
		strings.write_string(b, error_code_text[err.code])
	}
	if err.line != 0 {
		strings.write_string(b, " at line ")
		strings.write_int(b, err.line)
		strings.write_string(b, " column ")
		strings.write_int(b, err.column)
	}
}

// The text of `error_format`, empty for nil. Memory from `allocator`.
error_text :: proc(err: Error, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	error_format(&b, err)
	return strings.to_string(b)
}

// A `.Data` error with the text `message`. A message that ends in ` at line L
// column C` (another error's text) takes that position. Copies `message` into
// temp memory.
error_custom :: proc(message: string) -> Error {
	e := new(Error_Impl, context.temp_allocator)
	e.code = .Message
	e.message = strings.clone(message, context.temp_allocator)
	if line, column, start, ok := parse_line_col(e.message); ok {
		e.message = e.message[:start]
		e.line = line
		e.column = column
	}
	return Error(e)
}

// A syntax or EOF error at a position.
@(private)
error_syntax :: proc(code: Error_Code, line, column: int) -> Error {
	e := new(Error_Impl, context.temp_allocator)
	e.code = code
	e.line = line
	e.column = column
	return Error(e)
}

// The position in a message's ` at line L column C` suffix, and where the
// suffix starts.
@(private = "file")
parse_line_col :: proc(msg: string) -> (line, column, start: int, ok: bool) {
	start = strings.last_index(msg, " at line ")
	if start < 0 {
		return
	}
	start_of_line := start + len(" at line ")
	end_of_line := start_of_line
	for end_of_line < len(msg) && msg[end_of_line] >= '0' && msg[end_of_line] <= '9' {
		end_of_line += 1
	}
	if !strings.has_prefix(msg[end_of_line:], " column ") {
		return
	}
	start_of_column := end_of_line + len(" column ")
	end_of_column := start_of_column
	for end_of_column < len(msg) && msg[end_of_column] >= '0' && msg[end_of_column] <= '9' {
		end_of_column += 1
	}
	if end_of_column < len(msg) {
		return
	}
	line = parse_usize(msg[start_of_line:end_of_line]) or_return
	column = parse_usize(msg[start_of_column:end_of_column]) or_return
	return line, column, start, true
}

@(private = "file")
parse_usize :: proc(digits: string) -> (value: int, ok: bool) {
	if digits == "" {
		return
	}
	v := strconv.parse_u64_of_base(digits, 10) or_return
	return int(v), v <= u64(max(int))
}

// What a reader found instead of what it expected.
Unexpected :: union #no_nil {
	bool,
	u64,
	i64,
	f64,
	rune,
	Unexpected_Str,
	[]u8,
	Unexpected_Unit,
	Unexpected_Option,
	Unexpected_Newtype_Struct,
	Unexpected_Seq,
	Unexpected_Map,
	Unexpected_Enum,
	Unexpected_Unit_Variant,
	Unexpected_Newtype_Variant,
	Unexpected_Tuple_Variant,
	Unexpected_Struct_Variant,
	Unexpected_Other,
}
Unexpected_Str :: distinct string
Unexpected_Unit :: struct {}
Unexpected_Option :: struct {}
Unexpected_Newtype_Struct :: struct {}
Unexpected_Seq :: struct {}
Unexpected_Map :: struct {}
Unexpected_Enum :: struct {}
Unexpected_Unit_Variant :: struct {}
Unexpected_Newtype_Variant :: struct {}
Unexpected_Tuple_Variant :: struct {}
Unexpected_Struct_Variant :: struct {}
Unexpected_Other :: distinct string

// Writes `unexpected` as an error names it.
unexpected_format :: proc(b: ^strings.Builder, unexpected: Unexpected) {
	switch u in unexpected {
	case bool:
		strings.write_string(b, "boolean `true`" if u else "boolean `false`")
	case u64:
		strings.write_string(b, "integer `")
		strings.write_u64(b, u)
		strings.write_byte(b, '`')
	case i64:
		strings.write_string(b, "integer `")
		strings.write_i64(b, u)
		strings.write_byte(b, '`')
	case f64:
		strings.write_string(b, "floating point `")
		switch {
		case math.is_nan(u):
			strings.write_string(b, "NaN")
		case math.is_inf(u):
			strings.write_string(b, "inf" if u > 0 else "-inf")
		case:
			write_f64(b, u)
		}
		strings.write_byte(b, '`')
	case rune:
		strings.write_string(b, "character `")
		strings.write_rune(b, u)
		strings.write_byte(b, '`')
	case Unexpected_Str:
		strings.write_string(b, "string ")
		support.write_rust_debug_str(b, string(u))
	case []u8:
		strings.write_string(b, "byte array")
	case Unexpected_Unit:
		strings.write_string(b, "null")
	case Unexpected_Option:
		strings.write_string(b, "Option value")
	case Unexpected_Newtype_Struct:
		strings.write_string(b, "newtype struct")
	case Unexpected_Seq:
		strings.write_string(b, "sequence")
	case Unexpected_Map:
		strings.write_string(b, "map")
	case Unexpected_Enum:
		strings.write_string(b, "enum")
	case Unexpected_Unit_Variant:
		strings.write_string(b, "unit variant")
	case Unexpected_Newtype_Variant:
		strings.write_string(b, "newtype variant")
	case Unexpected_Tuple_Variant:
		strings.write_string(b, "tuple variant")
	case Unexpected_Struct_Variant:
		strings.write_string(b, "struct variant")
	case Unexpected_Other:
		strings.write_string(b, string(u))
	}
}

// "invalid type: <unexpected>, expected <expected>".
error_invalid_type :: proc(unexpected: Unexpected, expected: string) -> Error {
	return error_unexpected("invalid type: ", unexpected, expected)
}

// "invalid value: <unexpected>, expected <expected>".
error_invalid_value :: proc(unexpected: Unexpected, expected: string) -> Error {
	return error_unexpected("invalid value: ", unexpected, expected)
}

@(private = "file")
error_unexpected :: proc(what: string, unexpected: Unexpected, expected: string) -> Error {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, what)
	unexpected_format(&b, unexpected)
	strings.write_string(&b, ", expected ")
	strings.write_string(&b, expected)
	return error_custom(strings.to_string(b))
}

// "invalid length <len>, expected <expected>".
error_invalid_length :: proc(len: int, expected: string) -> Error {
	message := fmt.tprintf("invalid length %d, expected %s", len, expected)
	return error_custom(message)
}

// The error of a variant name that none of `expected` is.
error_unknown_variant :: proc(variant: string, expected: []string) -> Error {
	return error_unknown("variant", variant, expected)
}

// The error of a field name that none of `expected` is.
error_unknown_field :: proc(field: string, expected: []string) -> Error {
	return error_unknown("field", field, expected)
}

@(private = "file")
error_unknown :: proc(what, name: string, expected: []string) -> Error {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "unknown %s `%s`, ", what, name)
	switch len(expected) {
	case 0:
		fmt.sbprintf(&b, "there are no %ss", what)
	case 1:
		fmt.sbprintf(&b, "expected `%s`", expected[0])
	case 2:
		fmt.sbprintf(&b, "expected `%s` or `%s`", expected[0], expected[1])
	case:
		strings.write_string(&b, "expected one of ")
		for other, i in expected {
			fmt.sbprintf(&b, "%s`%s`", "" if i == 0 else ", ", other)
		}
	}
	return error_custom(strings.to_string(b))
}

// "missing field `<field>`".
error_missing_field :: proc(field: string) -> Error {
	return error_custom(strings.concatenate({"missing field `", field, "`"}, context.temp_allocator))
}

// "duplicate field `<field>`".
error_duplicate_field :: proc(field: string) -> Error {
	return error_custom(strings.concatenate({"duplicate field `", field, "`"}, context.temp_allocator))
}
