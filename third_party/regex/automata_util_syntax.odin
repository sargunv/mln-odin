package mln_third_party_regex
import "mln:support"

// Parses many patterns into HIR values with one `Syntax_Config`.
//
// Returns memory from `allocator`: free each HIR with
// `hir_destroy(&hir, allocator)`, then the array. On error nothing is
// returned; the error lives in temp memory.
@(private)
parse_many_with :: proc(
	patterns: []string,
	config: Syntax_Config,
	allocator := context.allocator,
) -> (
	hirs: [dynamic]Hir,
	err: Regex_Syntax_Error,
) {
	builder := PARSER_BUILDER_DEFAULT
	syntax_config_apply(config, &builder)
	parsed := make([dynamic]Hir, allocator)
	defer if err != nil {
		support.destroy_list(&parsed, hir_destroy, allocator)
	}
	for p in patterns {
		parser := parser_builder_build(&builder, allocator)
		defer regex_syntax_parser_destroy(&parser)
		hir := regex_syntax_parser_parse(&parser, p) or_return
		append(&parsed, hir)
	}
	return parsed, nil
}

// A common set of configuration options that apply to the syntax of a regex.
//
// This represents a group of configuration options that specifically apply to
// how the concrete syntax of a regular expression is interpreted.
// `syntax_config_apply` gives them to a `Parser_Builder`.
//
// These options are defined as a group since they apply to every regex engine
// in this package. Instead of re-defining them on every engine's builder, they
// are instead provided here as one cohesive unit.
//
// The zero value isn't the default: make one with `SYNTAX_CONFIG_DEFAULT`.
@(private)
Syntax_Config :: struct {
	case_insensitive:     bool,
	multi_line:           bool,
	dot_matches_new_line: bool,
	crlf:                 bool,
	line_terminator:      u8,
	swap_greed:           bool,
	ignore_whitespace:    bool,
	unicode:              bool,
	utf8:                 bool,
	nest_limit:           u32,
	octal:                bool,
}

// The default syntax configuration, that of the parser.
@(private)
SYNTAX_CONFIG_DEFAULT :: Syntax_Config {
	case_insensitive     = false,
	multi_line           = false,
	dot_matches_new_line = false,
	crlf                 = false,
	line_terminator      = '\n',
	swap_greed           = false,
	unicode              = true,
	utf8                 = true,
	nest_limit           = 250,
}

// Enable or disable the case insensitive flag by default.
//
// When Unicode mode is enabled, case insensitivity is Unicode-aware.
// Specifically, it will apply the "simple" case folding rules as
// specified by Unicode.
//
// By default this is disabled. It may alternatively be selectively
// enabled in the regular expression itself via the `i` flag.
@(private)
syntax_config_case_insensitive :: proc "contextless" (c_: Syntax_Config, yes: bool) -> Syntax_Config {
	out := c_
	out.case_insensitive = yes
	return out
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
syntax_config_line_terminator :: proc "contextless" (c_: Syntax_Config, byte_: u8) -> Syntax_Config {
	out := c_
	out.line_terminator = byte_
	return out
}

// Enable or disable the Unicode flag (`u`) by default.
//
// By default this is **enabled**. It may alternatively be selectively
// disabled in the regular expression itself via the `u` flag.
//
// Note that unless "allow invalid UTF-8" is enabled (it's disabled by
// default), a regular expression will fail to parse if Unicode mode is
// disabled and a sub-expression could possibly match invalid UTF-8.
//
// **WARNING**: Unicode mode can greatly increase the size of the compiled
// DFA, which can noticeably impact both memory usage and compilation
// time. This is especially noticeable if your regex contains character
// classes like `\w` that are impacted by whether Unicode is enabled or
// not. If Unicode is not necessary, you are encouraged to disable it.
@(private)
syntax_config_unicode :: proc "contextless" (c_: Syntax_Config, yes: bool) -> Syntax_Config {
	out := c_
	out.unicode = yes
	return out
}

// When disabled, the builder will permit the construction of a regular
// expression that may match invalid UTF-8.
//
// For example, when `syntax_config_unicode` is disabled, then
// expressions like `[^a]` may match invalid UTF-8 since they can match
// any single byte that is not `a`. By default, these sub-expressions
// are disallowed to avoid returning offsets that split a UTF-8
// encoded codepoint. However, in cases where matching at arbitrary
// locations is desired, this option can be disabled to permit all such
// sub-expressions.
//
// When enabled (the default), the builder is guaranteed to produce a
// regex that will only ever match valid UTF-8 (otherwise, the builder
// will return an error).
@(private)
syntax_config_utf8 :: proc "contextless" (c_: Syntax_Config, yes: bool) -> Syntax_Config {
	out := c_
	out.utf8 = yes
	return out
}

// Applies this configuration to the given parser.
@(private)
syntax_config_apply :: proc(c_: Syntax_Config, builder: ^Parser_Builder) {
	parser_builder_unicode(builder, c_.unicode)
	parser_builder_case_insensitive(builder, c_.case_insensitive)
	parser_builder_multi_line(builder, c_.multi_line)
	parser_builder_dot_matches_new_line(builder, c_.dot_matches_new_line)
	parser_builder_crlf(builder, c_.crlf)
	parser_builder_line_terminator(builder, c_.line_terminator)
	parser_builder_swap_greed(builder, c_.swap_greed)
	parser_builder_ignore_whitespace(builder, c_.ignore_whitespace)
	parser_builder_utf8(builder, c_.utf8)
	parser_builder_nest_limit(builder, c_.nest_limit)
	parser_builder_octal(builder, c_.octal)
}

// Applies this configuration to the given AST parser.
@(private)
syntax_config_apply_ast :: proc(c_: Syntax_Config, builder: ^Parse_Parser_Builder) {
	parse_parser_builder_ignore_whitespace(builder, c_.ignore_whitespace)
	parse_parser_builder_nest_limit(builder, c_.nest_limit)
	parse_parser_builder_octal(builder, c_.octal)
}

// Applies this configuration to the given AST-to-HIR translator.
@(private)
syntax_config_apply_hir :: proc(c_: Syntax_Config, builder: ^Translator_Builder) {
	translator_builder_unicode(builder, c_.unicode)
	translator_builder_case_insensitive(builder, c_.case_insensitive)
	translator_builder_multi_line(builder, c_.multi_line)
	translator_builder_crlf(builder, c_.crlf)
	translator_builder_dot_matches_new_line(builder, c_.dot_matches_new_line)
	translator_builder_line_terminator(builder, c_.line_terminator)
	translator_builder_swap_greed(builder, c_.swap_greed)
	translator_builder_utf8(builder, c_.utf8)
}
