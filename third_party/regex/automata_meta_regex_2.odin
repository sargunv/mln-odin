package mln_third_party_regex
import "mln:support"

// The configuration of the Thompson compiler that follows from this one.
@(private)
meta_config_to_thompson_config :: proc(c_: Meta_Config) -> Compiler_Config {
	lookm := LOOK_MATCHER_DEFAULT
	look_matcher_set_line_terminator(&lookm, meta_config_get_line_terminator(c_))
	return {
		utf8 = meta_config_get_utf8_empty(c_),
		nfa_size_limit = meta_config_get_nfa_size_limit(c_),
		which_captures = meta_config_get_which_captures(c_),
		look_matcher = lookm,
	}
}

// A builder for configuring and constructing a `Meta_Regex`.
//
// `meta_builder_configure` sets the options of a `Meta_Config`, and
// `meta_builder_syntax` those of a `Syntax_Config`, which apply only when a
// regex is built from pattern strings. Then one of these makes the regex:
//
// - `meta_builder_build` from a single pattern string;
// - `meta_builder_build_many` from many pattern strings;
// - `meta_builder_build_many_from_hir` from many `Hir` values, without a detour
//   through pattern strings.
//
// A builder owns no memory.
@(private)
Meta_Builder :: struct {
	config: Meta_Config,
	ast:    Parse_Parser_Builder,
	hir:    Translator_Builder,
}

// A builder with the default configuration.
@(private)
META_BUILDER_DEFAULT :: Meta_Builder {
	ast = PARSE_PARSER_BUILDER_DEFAULT,
	hir = TRANSLATOR_BUILDER_DEFAULT,
}

// Builds a `Meta_Regex` from a single pattern string.
//
// If there was a problem parsing the pattern or a problem turning it into
// a regex matcher, then an error is returned.
//
// The regex allocates from `allocator`; free it with `meta_regex_destroy`.
// The error lives in temp memory.
@(private)
meta_builder_build :: proc(
	b: ^Meta_Builder,
	pattern: string,
	allocator := context.allocator,
) -> (
	re: Meta_Regex,
	err: Meta_Error_Build_Error,
) {
	patterns := [1]string{pattern}
	return meta_builder_build_many(b, patterns[:], allocator)
}

// Builds a `Meta_Regex` from many pattern strings.
//
// If there was a problem parsing any of the patterns or a problem turning
// them into a regex matcher, then an error is returned.
//
// The regex allocates from `allocator`; free it with `meta_regex_destroy`.
// The error lives in temp memory.
@(private)
meta_builder_build_many :: proc(
	b: ^Meta_Builder,
	patterns: []string,
	allocator := context.allocator,
) -> (
	re: Meta_Regex,
	err: Meta_Error_Build_Error,
) {
	if len(patterns) > PATTERN_ID_LIMIT {
		return {}, meta_error_build_error_make(thompson_error_build_error_misusef("cannot create iterator for PatternID when number of elements exceed %d", PATTERN_ID_LIMIT))
	}
	asts := make([dynamic]Ast, 0, len(patterns), allocator)
	hirs := make([dynamic]Hir, 0, len(patterns), allocator)
	defer {
		support.destroy_list(&hirs, hir_destroy, allocator)
		support.destroy_list(&asts, ast_destroy, allocator)
	}
	for p, i in patterns {
		pid := Pattern_ID(i)
		parser := parse_parser_builder_build(&b.ast, allocator)
		ast_, ast_err := parse_parser_parse(&parser, p)
		parse_parser_destroy(&parser)
		if ast_err != nil {
			return {}, meta_error_build_error_ast(pid, ast_err)
		}
		append(&asts, ast_)
	}
	for p, i in patterns {
		pid := Pattern_ID(i)
		translator := translator_builder_build(&b.hir, allocator)
		hir, hir_err := translator_translate(&translator, p, &asts[i])
		translator_destroy(&translator)
		if hir_err != nil {
			return {}, meta_error_build_error_hir(pid, hir_err)
		}
		append(&hirs, hir)
	}
	hir_refs := make([]^Hir, len(hirs), context.temp_allocator)
	for &h, i in hirs {
		hir_refs[i] = &h
	}
	return meta_builder_build_many_from_hir(b, hir_refs, allocator)
}

// Builds a `Meta_Regex` directly from many `Hir` expressions. The options set
// via `meta_builder_syntax` are ignored: they only apply when parsing a pattern
// string.
//
// Unlike `meta_builder_build_many`, this can only fail while building the
// underlying matcher, so the error doesn't say which `Hir` expression caused
// the failure.
//
// The regex allocates from `allocator`; free it with `meta_regex_destroy`. The
// error lives in temp memory.
@(private)
meta_builder_build_many_from_hir :: proc(
	b: ^Meta_Builder,
	hirs: []^Hir,
	allocator := context.allocator,
) -> (
	re: Meta_Regex,
	err: Meta_Error_Build_Error,
) {
	info := Regex_Info {
		config = b.config,
	}
	strat := strategy_create(&info, hirs, allocator) or_return
	imp := new(Regex_I, allocator)
	imp^ = {
		strat = strat,
		info  = info,
	}
	return {imp = imp, allocator = allocator}, nil
}

// Configure the behavior of a `Meta_Regex`: all options that aren't about
// syntax, for example the line terminator or whether empty matches can split a
// codepoint. An option that `config` doesn't set stays as it was.
@(private)
meta_builder_configure :: proc(b: ^Meta_Builder, config: Meta_Config) -> ^Meta_Builder {
	b.config = meta_config_overwrite(b.config, config)
	return b
}

// Configure the syntax options when parsing a pattern string while
// building a `Meta_Regex`.
//
// These options _only_ apply when `meta_builder_build` or
// `meta_builder_build_many` are used. The other build methods accept `Hir`
// values, which have already been parsed.
@(private)
meta_builder_syntax :: proc(b: ^Meta_Builder, config: Syntax_Config) -> ^Meta_Builder {
	syntax_config_apply_ast(config, &b.ast)
	syntax_config_apply_hir(config, &b.hir)
	return b
}
