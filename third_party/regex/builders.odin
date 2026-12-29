package mln_third_party_regex

import "base:runtime"
import "core:fmt"
import "core:strings"

// A builder for constructing a `Regex`.
//
// This is essentially the implementation of `Regex_Builder`.
@(private)
Builders_Builder :: struct {
	pats:      [dynamic]string, // Owned, the patterns too.
	metac:     Meta_Config,
	syntaxc:   Syntax_Config,
	allocator: runtime.Allocator,
}

// A builder without a pattern. Returns memory from `allocator`; free with
// `builders_builder_destroy`.
@(private)
builders_builder_default :: proc(allocator := context.allocator) -> Builders_Builder {
	metac := meta_config_hybrid_cache_capacity(meta_config_nfa_size_limit({}, 10 * (1 << 20)), 2 * (1 << 20))
	return {
		pats = make([dynamic]string, allocator),
		metac = metac,
		syntaxc = SYNTAX_CONFIG_DEFAULT,
		allocator = allocator,
	}
}

// Create a builder for the given patterns, which are copied. Returns memory
// from `allocator`; free with `builders_builder_destroy`.
@(private)
builders_builder_make :: proc(patterns: []string, allocator := context.allocator) -> Builders_Builder {
	b := builders_builder_default(allocator)
	for p in patterns {
		append(&b.pats, strings.clone(p, allocator))
	}
	return b
}

// Frees the patterns.
@(private)
builders_builder_destroy :: proc(b: ^Builders_Builder) {
	for p in b.pats {
		delete(p, b.allocator)
	}
	delete(b.pats)
	b^ = {}
}

// Compiles the builder's one pattern into a `Regex`. Returns memory from
// `allocator`; free with `regex_destroy`. The error lives in temp memory.
//
// A builder that doesn't hold exactly one pattern is a syntax error, as is any
// build failure that is neither a size limit nor a syntax error.
@(private)
builders_builder_build_one_string :: proc(
	b: ^Builders_Builder,
	allocator := context.allocator,
) -> (
	re: Regex,
	err: Error,
) {
	if len(b.pats) != 1 {
		return {}, Error_Syntax(fmt.tprintf("assertion `left == right` failed\n  left: 1\n right: %d", len(b.pats)))
	}
	metac := meta_config_utf8_empty(meta_config_match_kind(b.metac, .Leftmost_First), true)
	syntaxc := syntax_config_utf8(b.syntaxc, true)
	mb := META_BUILDER_DEFAULT
	meta_builder_configure(&mb, metac)
	meta_builder_syntax(&mb, syntaxc)
	meta, meta_err := meta_builder_build(&mb, b.pats[0], allocator)
	if meta_err != nil {
		return {}, error_from_meta_build_error(meta_err)
	}
	return {meta = meta, pattern = strings.clone(b.pats[0], allocator), allocator = allocator}, nil
}

// A configurable builder for a `Regex`.
//
// It has only the default configuration. Free it with `regex_builder_destroy`.
Regex_Builder :: struct {
	builder: Builders_Builder,
}

// Create a new builder with a default configuration for the given pattern.
//
// If the pattern is invalid or exceeds the configured size limits, then an
// error will be returned when `regex_builder_build` is called. Returns memory
// from `allocator`; free with `regex_builder_destroy`.
regex_builder_make :: proc(pattern: string, allocator := context.allocator) -> Regex_Builder {
	return {builder = builders_builder_make({pattern}, allocator)}
}

// Frees the builder.
regex_builder_destroy :: proc(rb: ^Regex_Builder) {
	builders_builder_destroy(&rb.builder)
}

// Compiles the pattern given to `regex_builder_make`.
//
// If the pattern isn't a valid regex or if a configured size limit was
// exceeded, then an error is returned. Returns memory from `allocator`; free
// with `regex_destroy`.
regex_builder_build :: proc(rb: ^Regex_Builder, allocator := context.allocator) -> (re: Regex, err: Error) {
	return builders_builder_build_one_string(&rb.builder, allocator)
}
