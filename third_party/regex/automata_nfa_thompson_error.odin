package mln_third_party_regex

import "core:fmt"
import "core:strings"

// An error that can occur during the construction of a Thompson NFA, typically
// because a limit has been breached. For example, if the total heap usage of
// the compiled NFA exceeds `Compiler_Config.nfa_size_limit`, then building the
// NFA will fail.
//
// Nil is success. The data lives in temp memory.
@(private)
Thompson_Error_Build_Error :: distinct ^Thompson_Error_Build_Error_Data

// The data of a `Thompson_Error_Build_Error`.
@(private)
Thompson_Error_Build_Error_Data :: struct {
	kind: Thompson_Error_Build_Error_Kind,
}

@(private)
Thompson_Error_Build_Error_Kind :: union #no_nil {
	// An error that occurred while parsing a regular expression. Note that
	// this error may be printed over multiple lines, and is generally
	// intended to be end user readable on its own.
	Thompson_Error_Build_Error_Kind_Syntax,
	// An error that occurs if the capturing groups provided to an NFA builder
	// do not satisfy the documented invariants. For example, things like
	// too many groups, missing groups, having the first (zeroth) group be
	// named or duplicate group names within the same pattern.
	Group_Info_Error,
	// An error that occurs when an NFA contains a Unicode word boundary without
	// the data for dealing with one.
	Unicode_Word_Boundary_Error,
	// An error that occurs if too many patterns were given to the NFA
	// compiler.
	Thompson_Error_Build_Error_Kind_Too_Many_Patterns,
	// An error that occurs if too many states are produced while building an
	// NFA.
	Thompson_Error_Build_Error_Kind_Too_Many_States,
	// An error that occurs when NFA compilation exceeds a configured heap
	// limit.
	Thompson_Error_Build_Error_Kind_Exceeded_Size_Limit,
	// An error that occurs when an invalid capture group index is added to the
	// NFA: one that is too big.
	Thompson_Error_Build_Error_Kind_Invalid_Capture_Index,
	// An error that occurs when one tries to build a reverse NFA with captures
	// enabled, which isn't supported.
	Thompson_Error_Build_Error_Kind_Unsupported_Captures,
	// A wrong sequence of calls to the builder.
	Thompson_Error_Build_Error_Kind_Misuse,
}

@(private)
Thompson_Error_Build_Error_Kind_Syntax :: distinct Regex_Syntax_Error

@(private)
Thompson_Error_Build_Error_Kind_Too_Many_Patterns :: struct {
	// The number of patterns given, which exceeds the limit.
	given: int,
	// The limit on the number of patterns.
	limit: int,
}

@(private)
Thompson_Error_Build_Error_Kind_Too_Many_States :: struct {
	// The minimum number of states that are desired, which exceeds the
	// limit.
	given: int,
	// The limit on the number of states.
	limit: int,
}

@(private)
Thompson_Error_Build_Error_Kind_Exceeded_Size_Limit :: struct {
	// The configured limit, in bytes.
	limit: int,
}

@(private)
Thompson_Error_Build_Error_Kind_Invalid_Capture_Index :: struct {
	// The invalid index that was given.
	index: u32,
}

@(private)
Thompson_Error_Build_Error_Kind_Unsupported_Captures :: struct {}

// What was wrong, a constant or in temp memory.
@(private)
Thompson_Error_Build_Error_Kind_Misuse :: distinct string

// If the NFA exceeded the configured size limit before being built, returns
// that limit, the maximum heap usage in bytes.
@(private)
thompson_error_build_error_size_limit :: proc(err: Thompson_Error_Build_Error) -> (int, bool) {
	if err == nil {
		return {}, false
	}
	kind, ok := err.kind.(Thompson_Error_Build_Error_Kind_Exceeded_Size_Limit)
	return kind.limit, ok
}

// The error's data, in temp memory.
@(private)
thompson_error_build_error_make :: proc(kind: Thompson_Error_Build_Error_Kind) -> Thompson_Error_Build_Error {
	data := new(Thompson_Error_Build_Error_Data, context.temp_allocator)
	data.kind = kind
	return Thompson_Error_Build_Error(data)
}

@(private)
thompson_error_build_error_too_many_patterns :: proc(given: int) -> Thompson_Error_Build_Error {
	return thompson_error_build_error_make(
		Thompson_Error_Build_Error_Kind_Too_Many_Patterns{given = given, limit = PATTERN_ID_LIMIT},
	)
}

@(private)
thompson_error_build_error_too_many_states :: proc(given: int) -> Thompson_Error_Build_Error {
	return thompson_error_build_error_make(
		Thompson_Error_Build_Error_Kind_Too_Many_States{given = given, limit = STATE_ID_LIMIT},
	)
}

@(private)
thompson_error_build_error_exceeded_size_limit :: proc(limit: int) -> Thompson_Error_Build_Error {
	return thompson_error_build_error_make(Thompson_Error_Build_Error_Kind_Exceeded_Size_Limit{limit = limit})
}

@(private)
thompson_error_build_error_invalid_capture_index :: proc(index: u32) -> Thompson_Error_Build_Error {
	return thompson_error_build_error_make(Thompson_Error_Build_Error_Kind_Invalid_Capture_Index{index = index})
}

// The error of a builder misuse. `message` is kept, not copied: a constant, or
// in temp memory.
@(private)
thompson_error_build_error_misuse :: proc(message: string) -> Thompson_Error_Build_Error {
	return thompson_error_build_error_make(Thompson_Error_Build_Error_Kind_Misuse(message))
}

// `thompson_error_build_error_misuse` with formatted text, in temp memory.
@(private)
thompson_error_build_error_misusef :: proc(format: string, args: ..any) -> Thompson_Error_Build_Error {
	return thompson_error_build_error_make(Thompson_Error_Build_Error_Kind_Misuse(fmt.tprintf(format, ..args)))
}

// Writes the error's message. The details of a syntax error or a
// `Group_Info_Error` are not in it.
@(private)
thompson_error_build_error_format :: proc(b: ^strings.Builder, err: Thompson_Error_Build_Error) {
	if err == nil {
		return
	}
	switch kind in err.kind {
	case Thompson_Error_Build_Error_Kind_Syntax:
		strings.write_string(b, "error parsing regex")
	case Group_Info_Error:
		strings.write_string(b, "error with capture groups")
	case Unicode_Word_Boundary_Error:
		strings.write_string(b, "NFA contains Unicode word boundary")
	case Thompson_Error_Build_Error_Kind_Too_Many_Patterns:
		fmt.sbprintf(b, "attempted to compile %d patterns, which exceeds the limit of %d", kind.given, kind.limit)
	case Thompson_Error_Build_Error_Kind_Too_Many_States:
		fmt.sbprintf(b, "attempted to compile %d NFA states, which exceeds the limit of %d", kind.given, kind.limit)
	case Thompson_Error_Build_Error_Kind_Exceeded_Size_Limit:
		fmt.sbprintf(b, "heap usage during NFA compilation exceeded limit of %d", kind.limit)
	case Thompson_Error_Build_Error_Kind_Invalid_Capture_Index:
		fmt.sbprintf(b, "capture group index %d is invalid (too big or discontinuous)", kind.index)
	case Thompson_Error_Build_Error_Kind_Unsupported_Captures:
		strings.write_string(b, "currently captures must be disabled when compiling a reverse NFA")
	case Thompson_Error_Build_Error_Kind_Misuse:
		strings.write_string(b, string(kind))
	}
}
