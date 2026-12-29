package mln_third_party_regex

// The compiler uses Thompson's construction algorithm: it takes an `Hir` and
// emits an NFA graph that a virtual machine can execute.
//
// It works with a slightly larger set of states (`Builder_State`) than a final
// NFA has (`Nfa_State`). Notably, there are empty states with one
// unconditional epsilon transition, a "goto" if one sees the NFA as bytecode.
// They make the construction much simpler, and `thompson_builder_build`
// removes them, since they would cost a search a lot.
//
// Only forward NFAs are compiled, the ones the Pike VM runs.

import "base:runtime"
import "core:slice"

// The configuration used for a Thompson NFA compiler.
//
// Every option is a `Maybe` so that "default" and "not set" can be told apart;
// the `compiler_config_get_*` procs apply the defaults.
@(private)
Compiler_Config :: struct {
	// Whether regex engines are to filter out empty matches that split a
	// codepoint. With `Syntax_Config.utf8`, which refuses a pattern that can
	// match invalid UTF-8, no match then has a span that isn't valid UTF-8.
	// Enabled by default. It makes sense only for haystacks that are valid
	// UTF-8: on others the behavior is unspecified.
	utf8:              Maybe(bool),
	// An approximate limit on the bytes of heap that the NFA uses, none by
	// default. It is applied during compilation, to an intermediate form that
	// can be slightly bigger than the final NFA, and it leaves out the memory
	// that only the compilation uses.
	nfa_size_limit:    Maybe(Maybe(int)),
	// Which capture groups get `Nfa_State_Capture` states. `.All` by default;
	// `.Implicit` saves memory where only the overall match is needed.
	which_captures:    Maybe(Which_Captures),
	// How look-around assertions match, for example the line terminator of
	// `(?m:^)` and `(?m:$)`, `\n` by default.
	look_matcher:      Maybe(Look_Matcher),
	// Whether to compile an unanchored prefix. Only tests can turn it off.
	unanchored_prefix: Compiler_Config_Unanchored_Prefix,
}

when ODIN_TEST {
	@(private)
	Compiler_Config_Unanchored_Prefix :: Maybe(bool)
} else {
	@(private)
	Compiler_Config_Unanchored_Prefix :: struct {}
}

// Returns whether this configuration has enabled UTF-8 mode.
@(private)
compiler_config_get_utf8 :: proc "contextless" (c_: Compiler_Config) -> bool {
	return c_.utf8.? or_else true
}

// Return the configured NFA size limit, if it exists, in the number of
// bytes of heap used.
@(private)
compiler_config_get_nfa_size_limit :: proc "contextless" (c_: Compiler_Config) -> Maybe(int) {
	return c_.nfa_size_limit.? or_else nil
}

// Return what kinds of capture states will be compiled into an NFA.
@(private)
compiler_config_get_which_captures :: proc "contextless" (c_: Compiler_Config) -> Which_Captures {
	return c_.which_captures.? or_else .All
}

// Return the look-around matcher for this NFA.
@(private)
compiler_config_get_look_matcher :: proc(c_: Compiler_Config) -> Look_Matcher {
	return c_.look_matcher.? or_else LOOK_MATCHER_DEFAULT
}

// Return whether NFA compilation is configured to include an unanchored
// prefix.
//
// This is always true when not in test mode.
@(private = "file")
compiler_config_get_unanchored_prefix :: proc "contextless" (c_: Compiler_Config) -> bool {
	when ODIN_TEST {
		return c_.unanchored_prefix.? or_else true
	} else {
		return true
	}
}

// A builder for compiling an NFA from a regex's high-level intermediate
// representation (HIR), configured by its `config`.
//
// Note that a compiler is not the same as a `Thompson_Builder`, which permits
// stitching together an NFA by hand.
//
// Make one with `compiler_make`; free it with `compiler_destroy`. The NFAs it
// builds allocate from its allocator.
@(private)
Compiler :: struct {
	// The compiler configuration.
	config:     Compiler_Config,
	// The builder for actually constructing an NFA. This provides a
	// convenient abstraction for writing a compiler.
	builder:    Thompson_Builder, // Owned.
	// State used for compiling character classes to UTF-8 byte automata.
	// State is not retained between character class compilations. This just
	// serves to amortize allocation to the extent possible.
	utf8_state: Utf8_State, // Owned.
	allocator:  runtime.Allocator,
}

// Create a new compiler with its default configuration.
//
// Returns memory from `allocator`; free with `compiler_destroy`.
@(private)
compiler_make :: proc(allocator := context.allocator) -> Compiler {
	return {builder = thompson_builder_make(allocator), utf8_state = utf8_state_make(allocator), allocator = allocator}
}

@(private)
compiler_destroy :: proc(c_: ^Compiler) {
	thompson_builder_destroy(&c_.builder)
	utf8_state_destroy(&c_.utf8_state)
	c_^ = {}
}

// Compile a single HIR expression into an NFA; see `compiler_compile`.
@(private)
compiler_build_from_hir :: proc(c_: ^Compiler, expr: ^Hir) -> (nfa_: NFA, err: Thompson_Error_Build_Error) {
	exprs := [1]^Hir{expr}
	return compiler_compile(c_, exprs[:])
}

// Compile the sequence of HIR expressions given into one NFA. Pattern IDs are
// allocated starting from 0, in correspondence with the slice given.
//
// It is legal to provide an empty slice. In that case, the NFA returned has no
// patterns and will never match anything.
//
// It is an error if the compiled regex would exceed the configured size limit,
// or if any part of the NFA would exceed the integer representations used.
//
// The NFA allocates from the compiler's allocator; release it with
// `nfa_destroy`. The error lives in temp memory.
@(private)
compiler_compile :: proc(c_: ^Compiler, exprs: []^Hir) -> (nfa_: NFA, err: Thompson_Error_Build_Error) {
	if len(exprs) > PATTERN_ID_LIMIT {
		return {}, thompson_error_build_error_too_many_patterns(len(exprs))
	}

	thompson_builder_clear(&c_.builder)
	c_.builder.utf8 = compiler_config_get_utf8(c_.config)
	c_.builder.reverse = false
	c_.builder.look_matcher = compiler_config_get_look_matcher(c_.config)
	thompson_builder_set_size_limit(&c_.builder, compiler_config_get_nfa_size_limit(c_.config)) or_return

	// We always add an unanchored prefix unless we were specifically told
	// not to (for tests only), or if we know that the regex is anchored
	// for all matches. When an unanchored prefix is not added, then the
	// NFA's anchored and unanchored start states are equivalent.
	all_anchored := true
	for e in exprs {
		if .Start not_in e.props.look_set_prefix {
			all_anchored = false
			break
		}
	}
	anchored := !compiler_config_get_unanchored_prefix(c_.config) || all_anchored
	unanchored_prefix: Thompson_Ref
	if anchored {
		unanchored_prefix = compiler_c_empty(c_) or_return
	} else {
		dot := hir_dot(Dot_Any_Byte{}, c_.allocator)
		defer hir_destroy(&dot, c_.allocator)
		unanchored_prefix = compiler_c_at_least(c_, &dot, false, 0) or_return
	}

	it: Compile_Iter = Compile_Iter_Patterns {
		exprs = exprs,
	}
	compiled := compiler_c_alt_iter(c_, &it) or_return
	compiler_patch(c_, unanchored_prefix.end, compiled.start) or_return
	return thompson_builder_build(&c_.builder, compiled.start, unanchored_prefix.start)
}

// A sequence of sub-expressions to compile, each compiled when it is asked for.
@(private = "file")
Compile_Iter :: union #no_nil {
	Compile_Iter_Exprs,
	Compile_Iter_Repeat,
	Compile_Iter_Bytes,
	Compile_Iter_Patterns,
}

// Each expression of a slice.
@(private = "file")
Compile_Iter_Exprs :: struct {
	exprs: []Hir, // Borrowed: valid until the compilation ends.
	index: int,
}

// One expression, `n` times.
@(private = "file")
Compile_Iter_Repeat :: struct {
	expr:  ^Hir, // Borrowed: valid until the compilation ends.
	n:     u32,
	index: u32,
}

// Each byte of a string.
@(private = "file")
Compile_Iter_Bytes :: struct {
	bytes: []u8, // Borrowed: valid until the compilation ends.
	index: int,
}

// The patterns of an NFA, each compiled as an implicit capture group followed
// by its match state.
@(private = "file")
Compile_Iter_Patterns :: struct {
	exprs: []^Hir, // Borrowed: valid until the compilation ends.
	index: int,
}

// Compiles the next item of `it`: `ok` is false when there is none.
@(private = "file")
compile_iter_next :: proc(
	c_: ^Compiler,
	it: ^Compile_Iter,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
	ok: bool,
) {
	switch &x in it^ {
	case Compile_Iter_Exprs:
		if x.index >= len(x.exprs) {
			return
		}
		e := &x.exprs[x.index]
		x.index += 1
		ref, err = compiler_c(c_, e)
		return ref, err, true
	case Compile_Iter_Repeat:
		if x.index >= x.n {
			return
		}
		x.index += 1
		ref, err = compiler_c(c_, x.expr)
		return ref, err, true
	case Compile_Iter_Bytes:
		if x.index >= len(x.bytes) {
			return
		}
		b := x.bytes[x.index]
		x.index += 1
		ref, err = compiler_c_range(c_, b, b)
		return ref, err, true
	case Compile_Iter_Patterns:
		if x.index >= len(x.exprs) {
			return
		}
		e := x.exprs[x.index]
		x.index += 1
		ref, err = compile_pattern(c_, e)
		return ref, err, true
	}
	return
}

// One pattern: an implicit capture group around it, followed by a match state.
@(private = "file")
compile_pattern :: proc(c_: ^Compiler, e: ^Hir) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	thompson_builder_start_pattern(&c_.builder) or_return
	one := compiler_c_cap(c_, 0, nil, e) or_return
	match_state_id := thompson_builder_add_match(&c_.builder) or_return
	compiler_patch(c_, one.end, match_state_id) or_return
	thompson_builder_finish_pattern(&c_.builder, one.start) or_return
	return {start = one.start, end = match_state_id}, nil
}

// Compile an arbitrary HIR expression.
@(private = "file")
compiler_c :: proc(c_: ^Compiler, expr: ^Hir) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	switch &k in expr.kind {
	case Hir_Kind_Empty:
		return compiler_c_empty(c_)
	case Hir_Literal:
		return compiler_c_literal(c_, ([]u8)(k))
	case Class:
		switch &cls in k {
		case Class_Bytes:
			return compiler_c_byte_class(c_, &cls)
		case Hir_Class_Unicode:
			return compiler_c_unicode_class(c_, &cls)
		}
	case Look:
		return compiler_c_look(c_, k)
	case Hir_Repetition:
		return compiler_c_repetition(c_, &k)
	case Capture:
		return compiler_c_cap(c_, k.index, k.name, k.sub)
	case Hir_Kind_Concat:
		it: Compile_Iter = Compile_Iter_Exprs {
			exprs = k[:],
		}
		return compiler_c_concat(c_, &it)
	case Hir_Kind_Alternation:
		return compiler_c_alt_slice(c_, k[:])
	}
	return
}

// Compile a concatenation of the sub-expressions yielded by the given
// iterator. If the iterator yields no elements, then this compiles down
// to an "empty" state that always matches.
@(private = "file")
compiler_c_concat :: proc(c_: ^Compiler, it: ^Compile_Iter) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	first, first_err, first_ok := compile_iter_next(c_, it)
	if !first_ok {
		return compiler_c_empty(c_)
	}
	if first_err != nil {
		return {}, first_err
	}
	start, end := first.start, first.end
	for compiled, next_err in compile_iter_next(c_, it) {
		if next_err != nil {
			return {}, next_err
		}
		compiler_patch(c_, end, compiled.start) or_return
		end = compiled.end
	}
	return {start = start, end = end}, nil
}

// Compile an alternation of the given HIR values.
//
// If all of the HIR values are literals, a trie re-shuffles them to make NFA
// epsilon closures substantially faster.
@(private = "file")
compiler_c_alt_slice :: proc(c_: ^Compiler, exprs: []Hir) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	literal_count := 0
	for &e in exprs {
		if _, ok := e.kind.(Hir_Literal); ok {
			literal_count += 1
		}
	}
	if literal_count <= 1 || literal_count < len(exprs) {
		it: Compile_Iter = Compile_Iter_Exprs {
			exprs = exprs,
		}
		return compiler_c_alt_iter(c_, &it)
	}

	trie := literal_trie_forward(c_.allocator)
	defer literal_trie_destroy(&trie)
	for &expr in exprs {
		literal, ok := expr.kind.(Hir_Literal)
		if !ok {
			return {}, thompson_error_build_error_misuse("internal error: entered unreachable code")
		}
		literal_trie_add(&trie, ([]u8)(literal)) or_return
	}
	return literal_trie_compile(&trie, &c_.builder)
}

// Compile an alternation, where each element yielded by the given
// iterator represents an item in the alternation. If the iterator yields
// no elements, then this compiles down to a "fail" state.
//
// In an alternation, expressions appearing earlier are "preferred" at
// match time over expressions appearing later. At least, this is true
// when using "leftmost first" match semantics. (If "leftmost longest" are
// ever added in the future, then this preference order of priority would
// not apply in that mode.)
@(private = "file")
compiler_c_alt_iter :: proc(c_: ^Compiler, it: ^Compile_Iter) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	first, first_err, first_ok := compile_iter_next(c_, it)
	if !first_ok {
		return compiler_c_fail(c_)
	}
	if first_err != nil {
		return {}, first_err
	}
	second, second_err, second_ok := compile_iter_next(c_, it)
	if !second_ok {
		return first, nil
	}
	if second_err != nil {
		return {}, second_err
	}

	union_ := compiler_add_union(c_, greedy = true) or_return
	end := compiler_add_empty(c_) or_return
	compiler_patch(c_, union_, first.start) or_return
	compiler_patch(c_, first.end, end) or_return
	compiler_patch(c_, union_, second.start) or_return
	compiler_patch(c_, second.end, end) or_return
	for compiled, next_err in compile_iter_next(c_, it) {
		if next_err != nil {
			return {}, next_err
		}
		compiler_patch(c_, union_, compiled.start) or_return
		compiler_patch(c_, compiled.end, end) or_return
	}
	return {start = union_, end = end}, nil
}

// Compile the given capture sub-expression. `expr` should be the
// sub-expression contained inside the capture. If "capture" states are
// enabled, then they are added as appropriate.
//
// This accepts the pieces of a capture instead of a `Capture` so that it's
// easy to manufacture a "fake" group when necessary, e.g., for adding the
// entire pattern as if it were a group in order to create appropriate
// "capture" states in the NFA.
@(private = "file")
compiler_c_cap :: proc(
	c_: ^Compiler,
	index: u32,
	name: Maybe(string),
	expr: ^Hir,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
) {
	switch compiler_config_get_which_captures(c_.config) {
	case .None:
		// No capture states means we always skip them.
		return compiler_c(c_, expr)
	case .Implicit:
		// Implicit captures states means we only add when index==0 since
		// index==0 implies the group is implicit.
		if index > 0 {
			return compiler_c(c_, expr)
		}
	case .All:
	}

	start := thompson_builder_add_capture_start(&c_.builder, STATE_ID_ZERO, index, name) or_return
	inner := compiler_c(c_, expr) or_return
	end := thompson_builder_add_capture_end(&c_.builder, STATE_ID_ZERO, index) or_return
	compiler_patch(c_, start, inner.start) or_return
	compiler_patch(c_, inner.end, end) or_return
	return {start = start, end = end}, nil
}

// Compile the given repetition expression. This handles all types of
// repetitions and greediness.
@(private = "file")
compiler_c_repetition :: proc(
	c_: ^Compiler,
	rep: ^Hir_Repetition,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
) {
	max_, has_max := rep.max.?
	switch {
	case rep.min == 0 && has_max && max_ == 1:
		return compiler_c_zero_or_one(c_, rep.sub, rep.greedy)
	case !has_max:
		return compiler_c_at_least(c_, rep.sub, rep.greedy, rep.min)
	case rep.min == max_:
		return compiler_c_exactly(c_, rep.sub, rep.min)
	case:
		return compiler_c_bounded(c_, rep.sub, rep.greedy, rep.min, max_)
	}
}

// Compile the given expression such that it matches at least `min` times,
// but no more than `max` times.
//
// When `greedy` is true, then the preference is for the expression to
// match as much as possible. Otherwise, it will match as little as
// possible.
@(private = "file")
compiler_c_bounded :: proc(
	c_: ^Compiler,
	expr: ^Hir,
	greedy: bool,
	min_, max_: u32,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
) {
	prefix := compiler_c_exactly(c_, expr, min_) or_return
	if min_ == max_ {
		return prefix, nil
	}

	// It is tempting here to compile the rest here as a concatenation
	// of zero-or-one matches. i.e., for `a{2,5}`, compile it as if it
	// were `aaa?a?a?`. The problem here is that it leads to this program:
	//
	//     >000000: 61 => 01
	//      000001: 61 => 02
	//      000002: union(03, 04)
	//      000003: 61 => 04
	//      000004: union(05, 06)
	//      000005: 61 => 06
	//      000006: union(07, 08)
	//      000007: 61 => 08
	//      000008: MATCH
	//
	// And effectively, once you hit state 2, the epsilon closure will
	// include states 3, 5, 6, 7 and 8, which is quite a bit. It is better
	// to instead compile it like so:
	//
	//     >000000: 61 => 01
	//      000001: 61 => 02
	//      000002: union(03, 08)
	//      000003: 61 => 04
	//      000004: union(05, 08)
	//      000005: 61 => 06
	//      000006: union(07, 08)
	//      000007: 61 => 08
	//      000008: MATCH
	//
	// So that the epsilon closure of state 2 is now just 3 and 8.
	empty := compiler_add_empty(c_) or_return
	prev_end := prefix.end
	for _ in min_ ..< max_ {
		union_ := compiler_add_union(c_, greedy) or_return
		compiled := compiler_c(c_, expr) or_return
		compiler_patch(c_, prev_end, union_) or_return
		compiler_patch(c_, union_, compiled.start) or_return
		compiler_patch(c_, union_, empty) or_return
		prev_end = compiled.end
	}
	compiler_patch(c_, prev_end, empty) or_return
	return {start = prefix.start, end = empty}, nil
}

// Compile the given expression such that it may be matched `n` or more
// times, where `n` can be any integer. (Although a particularly large
// integer is likely to run afoul of any configured size limits.)
//
// When `greedy` is true, then the preference is for the expression to
// match as much as possible. Otherwise, it will match as little as
// possible.
@(private = "file")
compiler_c_at_least :: proc(
	c_: ^Compiler,
	expr: ^Hir,
	greedy: bool,
	n: u32,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
) {
	if n == 0 {
		// When the expression cannot match the empty string, then we
		// can get away with something much simpler: just one 'alt'
		// instruction that optionally repeats itself. But if the expr
		// can match the empty string... see below.
		if min_len, ok := expr.props.minimum_len.?; ok && min_len > 0 {
			union_ := compiler_add_union(c_, greedy) or_return
			compiled := compiler_c(c_, expr) or_return
			compiler_patch(c_, union_, compiled.start) or_return
			compiler_patch(c_, compiled.end, union_) or_return
			return {start = union_, end = union_}, nil
		}

		// What's going on here? Shouldn't x* be simpler than this? It
		// turns out that when implementing leftmost-first (Perl-like)
		// match semantics, x* results in an incorrect preference order
		// when computing the transitive closure of states if and only if
		// 'x' can match the empty string. So instead, we compile x* as
		// (x+)?, which preserves the correct preference order.
		//
		// See: https://github.com/rust-lang/regex/issues/779
		compiled := compiler_c(c_, expr) or_return
		plus := compiler_add_union(c_, greedy) or_return
		compiler_patch(c_, compiled.end, plus) or_return
		compiler_patch(c_, plus, compiled.start) or_return

		question := compiler_add_union(c_, greedy) or_return
		empty := compiler_add_empty(c_) or_return
		compiler_patch(c_, question, compiled.start) or_return
		compiler_patch(c_, question, empty) or_return
		compiler_patch(c_, plus, empty) or_return
		return {start = question, end = empty}, nil
	}
	if n == 1 {
		compiled := compiler_c(c_, expr) or_return
		union_ := compiler_add_union(c_, greedy) or_return
		compiler_patch(c_, compiled.end, union_) or_return
		compiler_patch(c_, union_, compiled.start) or_return
		return {start = compiled.start, end = union_}, nil
	}
	prefix := compiler_c_exactly(c_, expr, n - 1) or_return
	last := compiler_c(c_, expr) or_return
	union_ := compiler_add_union(c_, greedy) or_return
	compiler_patch(c_, prefix.end, last.start) or_return
	compiler_patch(c_, last.end, union_) or_return
	compiler_patch(c_, union_, last.start) or_return
	return {start = prefix.start, end = union_}, nil
}

// Compile the given expression such that it may be matched zero or one
// times.
//
// When `greedy` is true, then the preference is for the expression to
// match as much as possible. Otherwise, it will match as little as
// possible.
@(private = "file")
compiler_c_zero_or_one :: proc(
	c_: ^Compiler,
	expr: ^Hir,
	greedy: bool,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
) {
	union_ := compiler_add_union(c_, greedy) or_return
	compiled := compiler_c(c_, expr) or_return
	empty := compiler_add_empty(c_) or_return
	compiler_patch(c_, union_, compiled.start) or_return
	compiler_patch(c_, union_, empty) or_return
	compiler_patch(c_, compiled.end, empty) or_return
	return {start = union_, end = empty}, nil
}

// Compile the given HIR expression exactly `n` times.
@(private = "file")
compiler_c_exactly :: proc(c_: ^Compiler, expr: ^Hir, n: u32) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	it: Compile_Iter = Compile_Iter_Repeat {
		expr = expr,
		n    = n,
	}
	return compiler_c_concat(c_, &it)
}

// Compile the given byte oriented character class.
//
// This uses "sparse" states to represent an alternation between ranges in
// this character class. We can use "sparse" states instead of stitching
// together a "union" state because all ranges in a character class have
// equal priority *and* are non-overlapping (thus, only one can match, so
// there's never a question of priority in the first place). This saves a
// fair bit of overhead when traversing an NFA.
//
// This routine compiles an empty character class into a "fail" state.
@(private = "file")
compiler_c_byte_class :: proc(
	c_: ^Compiler,
	cls: ^Class_Bytes,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
) {
	end := compiler_add_empty(c_) or_return
	trans := make([dynamic]Nfa_Transition, 0, len(class_bytes_ranges(cls)), c_.builder.allocator)
	for r in class_bytes_iter(cls) {
		append(&trans, Nfa_Transition{start = r.start, end = r.end, next = end})
	}
	start := thompson_builder_add_sparse(&c_.builder, trans) or_return
	return {start = start, end = end}, nil
}

// Compile the given Unicode character class.
//
// This routine specifically tries to use various types of compression, since
// UTF-8 automata of large classes can get quite large.
//
// Aside from repetitions causing lots of repeat group, this is like the single
// most expensive part of regex compilation. Therefore, a large part of the
// expense of compilation may be reduced by disabling Unicode in the pattern.
//
// This routine compiles an empty character class into a "fail" state.
@(private = "file")
compiler_c_unicode_class :: proc(
	c_: ^Compiler,
	cls: ^Hir_Class_Unicode,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
) {
	// If all we have are ASCII ranges wrapped in a Unicode package, then
	// there is zero reason to bring out the big guns. We can fit all ASCII
	// ranges within a single sparse state.
	if hir_class_unicode_is_ascii(cls) {
		end := compiler_add_empty(c_) or_return
		trans := make([dynamic]Nfa_Transition, 0, len(hir_class_unicode_ranges(cls)), c_.builder.allocator)
		for r in hir_class_unicode_iter(cls) {
			// The conversions below are OK because we've verified that this
			// class only contains ASCII codepoints.
			append(&trans, Nfa_Transition{start = u8(r.start), end = u8(r.end), next = end})
		}
		start := thompson_builder_add_sparse(&c_.builder, trans) or_return
		return {start = start, end = end}, nil
	}

	// We stream the UTF-8 automaton right into the UTF-8 compiler, which
	// shrinks it with almost no downside (in either memory or time).
	utf8c := utf8_compiler_make(&c_.builder, &c_.utf8_state) or_return
	for rng in hir_class_unicode_iter(cls) {
		seqs := utf8_sequences_make(rng.start, rng.end, c_.allocator)
		defer utf8_sequences_destroy(&seqs)
		for seq in utf8_sequences_next(&seqs) {
			seq := seq
			utf8_compiler_add(&utf8c, utf8_sequence_as_slice(&seq)) or_return
		}
	}
	return utf8_compiler_finish(&utf8c)

	// For reference, the "naive" version of compiling a UTF-8 automaton (an
	// alternation of the concatenated byte ranges of each sequence) is
	// deliciously simple, but will unfortunately produce very large NFAs. The
	// size difference can sometimes be an order of magnitude. For example, the
	// '\w' regex will generate about ~3000 NFA states using the naive approach,
	// but only 283 states when using the approach above. This is because the
	// approach above actually compiles a *minimal* (or near minimal, because of
	// the bounded hashmap for reusing equivalent states) UTF-8 automaton.
}

// Compile the given HIR look-around assertion to an NFA look-around
// assertion.
@(private = "file")
compiler_c_look :: proc(c_: ^Compiler, look: Look) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	id := thompson_builder_add_look(&c_.builder, STATE_ID_ZERO, look) or_return
	return {start = id, end = id}, nil
}

// Compile the given byte string to a concatenation of bytes.
@(private = "file")
compiler_c_literal :: proc(c_: ^Compiler, bytes_: []u8) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	it: Compile_Iter = Compile_Iter_Bytes {
		bytes = bytes_,
	}
	return compiler_c_concat(c_, &it)
}

// Compile a "range" state with one transition that may only be followed
// if the input byte is in the (inclusive) range given.
//
// Both the `start` and `end` locations point to the state created.
// Callers will likely want to keep the `start`, but patch the `end` to
// point to some other state.
@(private = "file")
compiler_c_range :: proc(c_: ^Compiler, start, end: u8) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	id := thompson_builder_add_range(&c_.builder, {start = start, end = end, next = STATE_ID_ZERO}) or_return
	return {start = id, end = id}, nil
}

// Compile an "empty" state with one unconditional epsilon transition.
//
// Both the `start` and `end` locations point to the state created.
// Callers will likely want to keep the `start`, but patch the `end` to
// point to some other state.
@(private = "file")
compiler_c_empty :: proc(c_: ^Compiler) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	id := compiler_add_empty(c_) or_return
	return {start = id, end = id}, nil
}

// Compile a "fail" state that can never have any outgoing transitions.
@(private = "file")
compiler_c_fail :: proc(c_: ^Compiler) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	id := thompson_builder_add_fail(&c_.builder) or_return
	return {start = id, end = id}, nil
}

@(private = "file")
compiler_patch :: proc(c_: ^Compiler, from, to: State_ID) -> Thompson_Error_Build_Error {
	return thompson_builder_patch(&c_.builder, from, to)
}

@(private = "file")
compiler_add_empty :: proc(c_: ^Compiler) -> (State_ID, Thompson_Error_Build_Error) {
	return thompson_builder_add_empty(&c_.builder)
}

// Adds a union without alternates, which prefers the first of those patched
// in when `greedy`, else the last.
@(private = "file")
compiler_add_union :: proc(c_: ^Compiler, greedy: bool) -> (State_ID, Thompson_Error_Build_Error) {
	if greedy {
		return thompson_builder_add_union(&c_.builder, nil)
	}
	return thompson_builder_add_union_reverse(&c_.builder, nil)
}

// A value that represents the result of compiling a sub-expression of a
// regex's HIR. Specifically, this represents a sub-graph of the NFA that
// has an initial state at `start` and a final state at `end`.
@(private)
Thompson_Ref :: struct {
	start: State_ID,
	end:   State_ID,
}

// A UTF-8 compiler based on Daciuk's algorithm for compiling minimal DFAs from
// a lexicographically sorted sequence of strings in linear time.
//
// The trick here is that any Unicode codepoint range can be converted to a
// sequence of byte ranges that form a UTF-8 automaton. Connecting them together
// via an alternation is trivial, and indeed, it works. However, there is a lot
// of redundant structure in many UTF-8 automatons. Since our UTF-8 ranges are
// in lexicographic order, we can use Daciuk's algorithm to build nearly minimal
// DFAs in linear time. (They are only nearly minimal because we use a bounded
// cache of previously built DFA states.)
//
// The high level idea is described here:
// https://blog.burntsushi.net/transducers/#finite-state-machines-as-data-structures
@(private = "file")
Utf8_Compiler :: struct {
	builder: ^Thompson_Builder, // Borrowed: valid until `utf8_compiler_finish`.
	state:   ^Utf8_State, // Borrowed: valid until `utf8_compiler_finish`.
	target:  State_ID,
}

// The state of a `Utf8_Compiler`, kept by the `Compiler` between classes to
// amortize allocation.
@(private)
Utf8_State :: struct {
	compiled:   Utf8_Bounded_Map, // Owned.
	uncompiled: [dynamic]Utf8_Node, // Owned, the nodes' transitions too.
	allocator:  runtime.Allocator,
}

@(private)
Utf8_Node :: struct {
	trans: [dynamic]Nfa_Transition, // Owned.
	last:  Maybe(Utf8_Last_Transition),
}

@(private)
Utf8_Last_Transition :: struct {
	start: u8,
	end:   u8,
}

// Returns memory from `allocator`; free with `utf8_state_destroy`.
@(private)
utf8_state_make :: proc(allocator := context.allocator) -> Utf8_State {
	return {
		compiled = utf8_bounded_map_make(10_000, allocator),
		uncompiled = make([dynamic]Utf8_Node, allocator),
		allocator = allocator,
	}
}

@(private)
utf8_state_clear :: proc(state: ^Utf8_State) {
	utf8_bounded_map_clear(&state.compiled)
	for node in state.uncompiled {
		delete(node.trans)
	}
	clear(&state.uncompiled)
}

@(private)
utf8_state_destroy :: proc(state: ^Utf8_State) {
	utf8_bounded_map_destroy(&state.compiled)
	for node in state.uncompiled {
		delete(node.trans)
	}
	delete(state.uncompiled)
	state^ = {}
}

@(private = "file")
utf8_compiler_make :: proc(
	builder: ^Thompson_Builder,
	state: ^Utf8_State,
) -> (
	utf8c: Utf8_Compiler,
	err: Thompson_Error_Build_Error,
) {
	target := thompson_builder_add_empty(builder) or_return
	utf8_state_clear(state)
	utf8c = Utf8_Compiler {
		builder = builder,
		state   = state,
		target  = target,
	}
	utf8_compiler_add_empty(&utf8c)
	return utf8c, nil
}

@(private = "file")
utf8_compiler_finish :: proc(utf8c: ^Utf8_Compiler) -> (ref: Thompson_Ref, err: Thompson_Error_Build_Error) {
	utf8_compiler_compile_from(utf8c, 0) or_return
	node := utf8_compiler_pop_root(utf8c) or_return
	start := utf8_compiler_compile(utf8c, node) or_return
	return {start = start, end = utf8c.target}, nil
}

@(private = "file")
utf8_compiler_add :: proc(utf8c: ^Utf8_Compiler, ranges: []Utf8_Range) -> Thompson_Error_Build_Error {
	prefix_len := 0
	for range, i in ranges {
		if i >= len(utf8c.state.uncompiled) {
			break
		}
		last := utf8c.state.uncompiled[i].last.? or_break
		if last.start != range.start || last.end != range.end {
			break
		}
		prefix_len += 1
	}
	if prefix_len >= len(ranges) {
		return thompson_error_build_error_misuse("assertion failed: prefix_len < ranges.len()")
	}
	utf8_compiler_compile_from(utf8c, prefix_len) or_return
	return utf8_compiler_add_suffix(utf8c, ranges[prefix_len:])
}

@(private = "file")
utf8_compiler_compile_from :: proc(utf8c: ^Utf8_Compiler, from: int) -> Thompson_Error_Build_Error {
	next := utf8c.target
	for from + 1 < len(utf8c.state.uncompiled) {
		node := utf8_compiler_pop_freeze(utf8c, next) or_return
		next = utf8_compiler_compile(utf8c, node) or_return
	}
	return utf8_compiler_top_last_freeze(utf8c, next)
}

// Takes ownership of `node`, which must come from the state's allocator.
@(private = "file")
utf8_compiler_compile :: proc(
	utf8c: ^Utf8_Compiler,
	node: [dynamic]Nfa_Transition,
) -> (
	id: State_ID,
	err: Thompson_Error_Build_Error,
) {
	node := node
	hash := utf8_bounded_map_hash(&utf8c.state.compiled, node[:])
	if cached, ok := utf8_bounded_map_get(&utf8c.state.compiled, node[:], hash); ok {
		delete(node)
		return cached, nil
	}
	added, add_err := thompson_builder_add_sparse(
		utf8c.builder,
		slice.clone_to_dynamic(node[:], utf8c.builder.allocator),
	)
	if add_err != nil {
		delete(node)
		return 0, add_err
	}
	utf8_bounded_map_set(&utf8c.state.compiled, node, hash, added)
	return added, nil
}

@(private = "file")
utf8_compiler_add_suffix :: proc(utf8c: ^Utf8_Compiler, ranges: []Utf8_Range) -> Thompson_Error_Build_Error {
	if len(ranges) == 0 {
		return thompson_error_build_error_misuse("assertion failed: !ranges.is_empty()")
	}
	last := len(utf8c.state.uncompiled) - 1
	if last < 0 {
		return thompson_error_build_error_misuse("non-empty nodes")
	}
	if utf8c.state.uncompiled[last].last != nil {
		return thompson_error_build_error_misuse("assertion failed: self.state.uncompiled[last].last.is_none()")
	}
	utf8c.state.uncompiled[last].last = Utf8_Last_Transition {
		start = ranges[0].start,
		end   = ranges[0].end,
	}
	for r in ranges[1:] {
		append(
			&utf8c.state.uncompiled,
			Utf8_Node {
				trans = make([dynamic]Nfa_Transition, utf8c.state.allocator),
				last = Utf8_Last_Transition{start = r.start, end = r.end},
			},
		)
	}
	return nil
}

@(private = "file")
utf8_compiler_add_empty :: proc(utf8c: ^Utf8_Compiler) {
	append(&utf8c.state.uncompiled, Utf8_Node{trans = make([dynamic]Nfa_Transition, utf8c.state.allocator)})
}

// Returns the popped node's transitions, which the caller owns.
@(private = "file")
utf8_compiler_pop_freeze :: proc(
	utf8c: ^Utf8_Compiler,
	next: State_ID,
) -> (
	trans: [dynamic]Nfa_Transition,
	err: Thompson_Error_Build_Error,
) {
	uncompiled, ok := pop_safe(&utf8c.state.uncompiled)
	if !ok {
		return nil, thompson_error_build_error_misuse("called `Option::unwrap()` on a `None` value")
	}
	utf8_node_set_last_transition(&uncompiled, next)
	return uncompiled.trans, nil
}

// Returns the root node's transitions, which the caller owns.
@(private = "file")
utf8_compiler_pop_root :: proc(
	utf8c: ^Utf8_Compiler,
) -> (
	trans: [dynamic]Nfa_Transition,
	err: Thompson_Error_Build_Error,
) {
	if len(utf8c.state.uncompiled) != 1 {
		return nil, thompson_error_build_error_misuse("assertion failed: self.state.uncompiled.len() == 1")
	}
	if utf8c.state.uncompiled[0].last != nil {
		return nil, thompson_error_build_error_misuse("assertion failed: self.state.uncompiled[0].last.is_none()")
	}
	root := pop(&utf8c.state.uncompiled)
	return root.trans, nil
}

@(private = "file")
utf8_compiler_top_last_freeze :: proc(utf8c: ^Utf8_Compiler, next: State_ID) -> Thompson_Error_Build_Error {
	last := len(utf8c.state.uncompiled) - 1
	if last < 0 {
		return thompson_error_build_error_misuse("non-empty nodes")
	}
	utf8_node_set_last_transition(&utf8c.state.uncompiled[last], next)
	return nil
}

@(private = "file")
utf8_node_set_last_transition :: proc(node: ^Utf8_Node, next: State_ID) {
	if last, ok := node.last.?; ok {
		node.last = nil
		append(&node.trans, Nfa_Transition{start = last.start, end = last.end, next = next})
	}
}
