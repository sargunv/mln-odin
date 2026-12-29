package mln_third_party_regex

import "core:fmt"
import "core:strings"

// An error that occurs when construction of a `Meta_Regex` fails: a pattern
// doesn't parse, or the regex matcher can't be built, usually because it gets
// too big for a limit like `meta_config_nfa_size_limit`.
//
// Nil is success. The data lives in temp memory.
@(private)
Meta_Error_Build_Error :: distinct ^Meta_Error_Build_Error_Data

// The data of a `Meta_Error_Build_Error`.
@(private)
Meta_Error_Build_Error_Data :: struct {
	kind: Meta_Error_Build_Error_Kind,
}

@(private)
Meta_Error_Build_Error_Kind :: union #no_nil {
	Meta_Error_Build_Error_Kind_Syntax,
	Thompson_Error_Build_Error,
}

// The pattern `pid` failed to parse.
@(private)
Meta_Error_Build_Error_Kind_Syntax :: struct {
	pid: Pattern_ID,
	err: Regex_Syntax_Error,
}

// Returns the ID of the pattern that caused this build error. Every error that
// occurs while parsing a pattern has one.
@(private)
meta_error_build_error_pattern :: proc(err: Meta_Error_Build_Error) -> (Pattern_ID, bool) {
	if err == nil {
		return {}, false
	}
	syntax, ok := err.kind.(Meta_Error_Build_Error_Kind_Syntax)
	return syntax.pid, ok
}

// If the regex exceeded the configured size limit before being built, returns
// that limit, the maximum heap usage in bytes.
@(private)
meta_error_build_error_size_limit :: proc(err: Meta_Error_Build_Error) -> (int, bool) {
	if err == nil {
		return {}, false
	}
	thompson_err, _ := err.kind.(Thompson_Error_Build_Error)
	return thompson_error_build_error_size_limit(thompson_err)
}

// Returns the syntax error if this is one, else nil. It lives in temp memory.
@(private)
meta_error_build_error_syntax_error :: proc(err: Meta_Error_Build_Error) -> Regex_Syntax_Error {
	if err == nil {
		return nil
	}
	syntax, _ := err.kind.(Meta_Error_Build_Error_Kind_Syntax)
	return syntax.err
}

// The error's data, in temp memory.
@(private)
meta_error_build_error_make :: proc(kind: Meta_Error_Build_Error_Kind) -> Meta_Error_Build_Error {
	data := new(Meta_Error_Build_Error_Data, context.temp_allocator)
	data.kind = kind
	return Meta_Error_Build_Error(data)
}

@(private)
meta_error_build_error_ast :: proc(pid: Pattern_ID, err: Ast_Error) -> Meta_Error_Build_Error {
	return meta_error_build_error_make(
		Meta_Error_Build_Error_Kind_Syntax{pid = pid, err = Regex_Syntax_Error_Parse(err)},
	)
}

@(private)
meta_error_build_error_hir :: proc(pid: Pattern_ID, err: Hir_Error) -> Meta_Error_Build_Error {
	return meta_error_build_error_make(
		Meta_Error_Build_Error_Kind_Syntax{pid = pid, err = Regex_Syntax_Error_Translate(err)},
	)
}

// Writes the error's message. The syntax error or the NFA's error, which has
// the details, is not in it.
@(private)
meta_error_build_error_format :: proc(b: ^strings.Builder, err: Meta_Error_Build_Error) {
	if err == nil {
		return
	}
	switch kind in err.kind {
	case Meta_Error_Build_Error_Kind_Syntax:
		fmt.sbprintf(b, "error parsing pattern %d", int(kind.pid))
	case Thompson_Error_Build_Error:
		strings.write_string(b, "error building NFA")
	}
}
