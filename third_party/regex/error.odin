package mln_third_party_regex

import "core:fmt"
import "core:strings"

// An error that occurred during parsing or compiling a regular expression.
//
// nil is success. The text of an `Error_Syntax` lives in temp memory; keepers
// clone it.
Error :: union {
	Error_Syntax,
	Error_Compiled_Too_Big,
}

// A syntax error.
Error_Syntax :: distinct string

// The compiled program exceeded this size limit, in bytes.
//
// The regex has been compiled to an intermediate state that is too big. It is
// important to note that exceeding this limit does _not_ mean the regex is too
// big to _work_, but rather, the regex is big enough that it may wind up being
// surprisingly slow when used in a search. In other words, this error is meant
// to be a practical heuristic for avoiding a performance footgun, and
// especially so for the case where the regex pattern is coming from an
// untrusted source.
Error_Compiled_Too_Big :: distinct int

// Converts the meta engine's build error into the public one. The text of an
// `Error_Syntax` lives in temp memory.
@(private)
error_from_meta_build_error :: proc(err: Meta_Error_Build_Error) -> Error {
	if size_limit, ok := meta_error_build_error_size_limit(err); ok {
		return Error_Compiled_Too_Big(size_limit)
	}
	b := strings.builder_make(context.temp_allocator)
	if syntax_err := meta_error_build_error_syntax_error(err); syntax_err != nil {
		regex_syntax_error_format(&b, syntax_err)
	} else {
		// This is a little suspect. Technically there are more ways for a meta
		// regex to fail to build other than "exceeded size limit" and "syntax
		// error." For example, if there are too many states or even too many
		// patterns. The worst thing that happens is that `Error_Syntax`
		// represents an error that isn't technically a syntax error, but the
		// actual message will still be shown.
		meta_error_build_error_format(&b, err)
	}
	return Error_Syntax(strings.to_string(b))
}

error_format :: proc(b: ^strings.Builder, err: Error) {
	switch e in err {
	case Error_Syntax:
		strings.write_string(b, string(e))
	case Error_Compiled_Too_Big:
		fmt.sbprintf(b, "Compiled regex exceeds size limit of %d bytes.", int(e))
	}
}
