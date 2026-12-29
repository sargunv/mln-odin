package mln_third_party_regex

// The parser from a pattern to an `Hir`: the AST parser (syntax_ast_parse.odin)
// followed by the translator (syntax_hir_translate.odin).

// A convenience routine for parsing a regex using default options.
//
// This is equivalent to `regex_syntax_parser_parse` on
// `regex_syntax_parser_make()`.
//
// If you need to set non-default options, then use a `Parser_Builder`.
//
// This routine returns an `Hir` value. Namely, it automatically parses the
// pattern as an `Ast` and then invokes the translator to convert the `Ast`
// into an `Hir`. If you need access to the `Ast`, then you should use a
// `Parse_Parser`.
//
// The `Hir` comes from `allocator`; free it with
// `hir_destroy(&hir, allocator)`. The error lives in temp memory.
@(private)
parse :: proc(pattern: string, allocator := context.allocator) -> (hir: Hir, err: Regex_Syntax_Error) {
	p := regex_syntax_parser_make(allocator)
	defer regex_syntax_parser_destroy(&p)
	return regex_syntax_parser_parse(&p, pattern)
}

// A builder for a regular expression parser.
//
// This builder permits modifying configuration options for the parser.
//
// This type combines the builder options for both the AST
// `Parse_Parser_Builder` and the HIR `Translator_Builder`.
@(private)
Parser_Builder :: struct {
	ast: Parse_Parser_Builder,
	hir: Translator_Builder,
}

@(private)
PARSER_BUILDER_DEFAULT :: Parser_Builder {
	ast = PARSE_PARSER_BUILDER_DEFAULT,
	hir = TRANSLATOR_BUILDER_DEFAULT,
}

// Build a parser from this configuration with the given pattern.
//
// Returns memory from `allocator`; free with `regex_syntax_parser_destroy`.
// Every `Hir` the parser builds comes from `allocator` too.
@(private)
parser_builder_build :: proc(self: ^Parser_Builder, allocator := context.allocator) -> Regex_Syntax_Parser {
	return {
		ast = parse_parser_builder_build(&self.ast, allocator),
		hir = translator_builder_build(&self.hir, allocator),
	}
}

// Set the nesting limit for this parser.
//
// The nesting limit controls how deep the abstract syntax tree is allowed to
// be. If the AST exceeds the given limit (e.g., with too many nested groups),
// then an error is returned by the parser.
//
// The purpose of this limit is to act as a heuristic to prevent stack overflow
// for consumers that do structural induction on an `Ast` using explicit
// recursion. The translation doesn't: it moves the call stack to the heap.
//
// This limit is not checked until the entire Ast is parsed. Therefore, if
// callers want to put a limit on the amount of heap space used, then they
// should impose a limit on the length, in bytes, of the concrete pattern
// string. In particular, this is viable since this parser implementation will
// limit itself to heap space proportional to the length of the pattern string.
//
// Note that a nest limit of `0` will return a nest limit error for most
// patterns but not all. For example, a nest limit of `0` permits `a` but not
// `ab`, since `ab` requires a concatenation, which results in a nest depth of
// `1`. In general, a nest limit is not something that manifests in an obvious
// way in the concrete syntax, therefore, it should not be used in a granular
// way.
@(private)
parser_builder_nest_limit :: proc(self: ^Parser_Builder, limit: u32) -> ^Parser_Builder {
	parse_parser_builder_nest_limit(&self.ast, limit)
	return self
}

// Whether to support octal syntax or not.
//
// Octal syntax is a little-known way of uttering Unicode codepoints in a
// regular expression. For example, `a`, `\x61`, `\u0061` and `\141` are all
// equivalent regular expressions, where the last example shows octal syntax.
//
// While supporting octal syntax isn't in and of itself a problem, it does make
// good error messages harder. That is, in PCRE based regex engines, syntax like
// `\0` invokes a backreference, which is unsupported here. However, many users
// expect it to be supported. Therefore, when octal support is disabled, the
// error message will explicitly mention that backreferences aren't supported.
//
// Octal syntax is disabled by default.
@(private)
parser_builder_octal :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	parse_parser_builder_octal(&self.ast, yes)
	return self
}

// When disabled, translation will permit the construction of a regular
// expression that may match invalid UTF-8.
//
// When enabled (the default), the translator is guaranteed to produce an
// expression that, for non-empty matches, will only ever produce spans
// that are entirely valid UTF-8 (otherwise, the translator will return an
// error).
//
// Perhaps surprisingly, when UTF-8 is enabled, an empty regex or even
// a negated ASCII word boundary (uttered as `(?-u:\B)` in the concrete
// syntax) will be allowed even though they can produce matches that split
// a UTF-8 encoded codepoint. This only applies to zero-width or "empty"
// matches, and it is expected that the regex engine itself must handle
// these cases if necessary (perhaps by suppressing any zero-width matches
// that split a codepoint).
@(private)
parser_builder_utf8 :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	translator_builder_utf8(&self.hir, yes)
	return self
}

// Enable verbose mode in the regular expression.
//
// When enabled, verbose mode permits insignificant whitespace in many
// places in the regular expression, as well as comments. Comments are
// started using `#` and continue until the end of the line.
//
// By default, this is disabled. It may be selectively enabled in the
// regular expression by using the `x` flag regardless of this setting.
@(private)
parser_builder_ignore_whitespace :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	parse_parser_builder_ignore_whitespace(&self.ast, yes)
	return self
}

// Enable or disable the case insensitive flag by default.
//
// By default this is disabled. It may alternatively be selectively
// enabled in the regular expression itself via the `i` flag.
@(private)
parser_builder_case_insensitive :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	translator_builder_case_insensitive(&self.hir, yes)
	return self
}

// Enable or disable the multi-line matching flag by default.
//
// By default this is disabled. It may alternatively be selectively
// enabled in the regular expression itself via the `m` flag.
@(private)
parser_builder_multi_line :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	translator_builder_multi_line(&self.hir, yes)
	return self
}

// Enable or disable the "dot matches any character" flag by default.
//
// By default this is disabled. It may alternatively be selectively
// enabled in the regular expression itself via the `s` flag.
@(private)
parser_builder_dot_matches_new_line :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	translator_builder_dot_matches_new_line(&self.hir, yes)
	return self
}

// Enable or disable the CRLF mode flag by default.
//
// By default this is disabled. It may alternatively be selectively
// enabled in the regular expression itself via the `R` flag.
//
// When CRLF mode is enabled, the following happens:
//
// * Unless `dot_matches_new_line` is enabled, `.` will match any character
// except for `\r` and `\n`.
// * When `multi_line` mode is enabled, `^` and `$` will treat `\r\n`,
// `\r` and `\n` as line terminators. And in particular, neither will
// match between a `\r` and a `\n`.
@(private)
parser_builder_crlf :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	translator_builder_crlf(&self.hir, yes)
	return self
}

// Sets the line terminator for use with `(?u-s:.)` and `(?-us:.)`.
//
// Namely, instead of `.` (by default) matching everything except for `\n`,
// this will cause `.` to match everything except for the byte given.
//
// If `.` is used in a context where Unicode mode is enabled and this byte
// isn't ASCII, then an error will be returned. When Unicode mode is
// disabled, then any byte is permitted, but will return an error if UTF-8
// mode is enabled and it is a non-ASCII byte.
//
// In short, any ASCII value for a line terminator is always okay. But a
// non-ASCII byte might result in an error depending on whether Unicode
// mode or UTF-8 mode are enabled.
//
// Note that if `R` mode is enabled then it always takes precedence and
// the line terminator will be treated as `\r` and `\n` simultaneously.
//
// Note also that this *doesn't* impact the look-around assertions
// `(?m:^)` and `(?m:$)`. That's usually controlled by additional
// configuration in the regex engine itself.
@(private)
parser_builder_line_terminator :: proc(self: ^Parser_Builder, byte_: u8) -> ^Parser_Builder {
	translator_builder_line_terminator(&self.hir, byte_)
	return self
}

// Enable or disable the "swap greed" flag by default.
//
// By default this is disabled. It may alternatively be selectively
// enabled in the regular expression itself via the `U` flag.
@(private)
parser_builder_swap_greed :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	translator_builder_swap_greed(&self.hir, yes)
	return self
}

// Enable or disable the Unicode flag (`u`) by default.
//
// By default this is **enabled**. It may alternatively be selectively
// disabled in the regular expression itself via the `u` flag.
//
// Note that unless `utf8` is disabled (it's enabled by default), a
// regular expression will fail to parse if Unicode mode is disabled and a
// sub-expression could possibly match invalid UTF-8.
@(private)
parser_builder_unicode :: proc(self: ^Parser_Builder, yes: bool) -> ^Parser_Builder {
	translator_builder_unicode(&self.hir, yes)
	return self
}

// A convenience parser for regular expressions.
//
// This parser takes as input a regular expression pattern string (the
// "concrete syntax") and returns a high-level intermediate representation
// (the HIR) suitable for most types of analysis. In particular, this parser
// hides the intermediate state of producing an AST (the "abstract syntax").
// The AST is itself far more complex than the HIR, so this parser serves as a
// convenience for never having to deal with it at all.
//
// If callers have more fine grained use cases that need an AST, then please
// see `Parse_Parser`.
//
// A `Regex_Syntax_Parser` can be configured in more detail via a
// `Parser_Builder`.
@(private)
Regex_Syntax_Parser :: struct {
	ast: Parse_Parser, // Owned.
	hir: Translator, // Owned.
}

// Create a new parser with a default configuration.
//
// The parser can be run with `regex_syntax_parser_parse`. The parse method
// returns a high level intermediate representation of the given regular
// expression.
//
// To set configuration options on the parser, use `Parser_Builder`.
//
// Returns memory from `allocator`; free with `regex_syntax_parser_destroy`.
@(private)
regex_syntax_parser_make :: proc(allocator := context.allocator) -> Regex_Syntax_Parser {
	b := PARSER_BUILDER_DEFAULT
	return parser_builder_build(&b, allocator)
}

// Parse the regular expression into a high level intermediate
// representation.
//
// The `Hir` comes from the parser's allocator; free it with
// `hir_destroy(&hir, self.hir.allocator)`. The error lives in temp memory.
@(private)
regex_syntax_parser_parse :: proc(self: ^Regex_Syntax_Parser, pattern: string) -> (hir: Hir, err: Regex_Syntax_Error) {
	ast_, ast_err := parse_parser_parse(&self.ast, pattern)
	if ast_err != nil {
		return {}, Regex_Syntax_Error_Parse(ast_err)
	}
	defer ast_destroy(&ast_, self.ast.allocator)
	hir_, hir_err := translator_translate(&self.hir, pattern, &ast_)
	if hir_err != nil {
		return {}, Regex_Syntax_Error_Translate(hir_err)
	}
	return hir_, nil
}

// Frees the parser's state.
@(private)
regex_syntax_parser_destroy :: proc(self: ^Regex_Syntax_Parser) {
	parse_parser_destroy(&self.ast)
	translator_destroy(&self.hir)
	self^ = {}
}
