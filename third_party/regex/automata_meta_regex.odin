package mln_third_party_regex

import "base:runtime"

// A regex matcher that picks how a search runs, behind an infallible and simple
// API. It is what a `Regex` runs on.
//
// Each search takes a scratch space of its own, which the regex keeps for the
// next one, so one regex may be searched from many threads at once.
//
// Free it with `meta_regex_destroy`.
Meta_Regex :: struct {
	imp:       ^Regex_I, // Owned.
	allocator: runtime.Allocator,
}

// What a `Meta_Regex` holds, in one allocation.
Regex_I :: struct {
	// The core matching engine.
	strat: ^Strategy, // Owned.
	// Metadata about the regexes driving the strategy. The strategy has a copy;
	// this one is read before a search without a virtual call.
	info:  Regex_Info,
}

// Frees the regex.
meta_regex_destroy :: proc(re: ^Meta_Regex) {
	if re.imp == nil {
		return
	}
	strategy_destroy(re.imp.strat)
	free(re.imp, re.allocator)
	re^ = {}
}

// Returns true if and only if this regex matches the given haystack.
//
// This routine may short circuit if it knows that scanning future input
// will never lead to a different result. (Consider how this might make a
// difference given the regex `a+` on the haystack `aaaaaaaaaaaaaaa`. This
// routine _may_ stop after it sees the first `a`, but routines like `find`
// need to continue searching because `+` is greedy by default.)
meta_regex_is_match :: proc(re: ^Meta_Regex, input: Input) -> bool {
	earliest := input_earliest(input, true)
	return strategy_is_match(re.imp.strat, &earliest)
}

// Returns an iterator over all non-overlapping leftmost matches in the given
// haystack. If no match exists, then the iterator yields no elements.
//
// The iterator borrows `re` and the haystack.
meta_regex_find_iter :: proc(re: ^Meta_Regex, input: Input) -> Find_Matches {
	return {re = re, it = {input = input}}
}

// Returns an iterator over all non-overlapping `Util_Captures` values. If no
// match exists, then the iterator yields no elements.
//
// This yields the same matches as `meta_regex_find_iter`, but it includes the
// spans of all capturing groups that participate in each match.
//
// The iterator borrows `re` and the haystack, and owns captures from
// `allocator`; free it with `captures_matches_destroy`.
meta_regex_captures_iter :: proc(re: ^Meta_Regex, input: Input, allocator := context.allocator) -> Captures_Matches {
	caps := meta_regex_create_captures(re, allocator)
	return {re = re, caps = caps, it = {input = input}, allocator = allocator}
}

// Returns the start and end offset of the leftmost match. `ok` is
// false if there is none.
meta_regex_search :: proc(re: ^Meta_Regex, input: ^Input) -> (m: Search_Match, ok: bool) {
	if regex_info_captures_disabled(&re.imp.info) {
		return
	}
	return strategy_search(re.imp.strat, input)
}

// Returns the end offset of the leftmost match. `ok` is false if there is
// none.
//
// This is distinct from `meta_regex_search` in that it only returns the end
// of a match and not the start of the match. Depending on a variety of
// implementation details, this _may_ permit the regex engine to do less
// overall work.
meta_regex_search_half :: proc(re: ^Meta_Regex, input: ^Input) -> (m: Half_Match, ok: bool) {
	if regex_info_captures_disabled(&re.imp.info) {
		return
	}
	return strategy_search_half(re.imp.strat, input)
}

// Executes a leftmost forward search and writes the spans of capturing
// groups that participated in a match into the provided `Util_Captures`
// value. If no match was found, then `util_captures_is_match` is guaranteed
// to return `false`.
meta_regex_search_captures :: proc(re: ^Meta_Regex, input: ^Input, caps: ^Util_Captures) {
	util_captures_set_pattern(caps, nil)
	pid := meta_regex_search_slots(re, input, caps.slots[:])
	util_captures_set_pattern(caps, pid)
}

// Executes a leftmost forward search and writes the spans of capturing groups
// that participated in a match into the provided `slots`, and returns the
// matching pattern ID. The contents of the slots for patterns other than the
// matching pattern are unspecified. If no match was found, then nil is returned
// and the contents of `slots` is unspecified.
//
// This is like `meta_regex_search`, but it accepts a raw slots slice instead of
// a `Util_Captures` value. This is useful in contexts where you don't want or
// need to allocate a `Util_Captures`.
//
// It is legal to pass _any_ number of slots to this routine. If the regex
// engine would otherwise write a slot offset that doesn't fit in the provided
// slice, then it is simply skipped. In general though, there are usually two
// slots for every explicit capture group in a pattern, plus two more for the
// implicit capture group. 0 in a slot is an absent offset.
meta_regex_search_slots :: proc(re: ^Meta_Regex, input: ^Input, slots: []Non_Max_Usize) -> Maybe(Pattern_ID) {
	if regex_info_captures_disabled(&re.imp.info) {
		return nil
	}
	return strategy_search_slots(re.imp.strat, input, slots)
}

// Creates a new object for recording capture group offsets. This is used
// by `meta_regex_search_captures`.
//
// This is a convenience routine for
// `util_captures_all(group_info_clone(meta_regex_group_info(re)^))`.
//
// Returns memory from `allocator`; free with `util_captures_destroy`.
meta_regex_create_captures :: proc(re: ^Meta_Regex, allocator := context.allocator) -> Util_Captures {
	return util_captures_all(group_info_clone(meta_regex_group_info(re)^), allocator)
}

// Returns a reference to the underlying group info on this `Meta_Regex`.
//
// The group info returned can be used for mapping capture group indices
// to names, or vice versa. It can also be used to compute the number of
// capture groups in a pattern. Borrowed: valid until the regex is destroyed.
meta_regex_group_info :: proc(re: ^Meta_Regex) -> ^Group_Info {
	return strategy_group_info(re.imp.strat)
}

// What the strategy needs to know of the regexes a meta regex was built from.
// It owns nothing.
@(private)
Regex_Info :: struct {
	config: Meta_Config,
}

@(private = "file")
regex_info_captures_disabled :: proc "contextless" (info: ^Regex_Info) -> bool {
	return meta_config_get_which_captures(info.config) == .None
}

// An iterator over all non-overlapping matches.
//
// The iterator yields a `Search_Match` value until no more matches could be
// found.
//
// This iterator can be created with `meta_regex_find_iter`; it borrows the
// regex and the haystack.
Find_Matches :: struct {
	re: ^Meta_Regex, // Borrowed: valid until the iteration ends.
	it: Searcher,
}

// The next match. `ok` is false at the end.
find_matches_next :: proc(it: ^Find_Matches) -> (m: Search_Match, ok: bool) {
	return searcher_advance(&it.it, find_matches_finder, it.re)
}

@(private = "file")
find_matches_finder :: proc(input: ^Input, re: ^Meta_Regex) -> (m: Search_Match, ok: bool, err: Match_Error) {
	return meta_regex_search(re, input), nil
}

// An iterator over all non-overlapping leftmost matches with their capturing
// groups.
//
// The iterator yields a `Util_Captures` value until no more matches could be
// found.
//
// This iterator can be created with `meta_regex_captures_iter`; it borrows
// the regex and the haystack. Free it with `captures_matches_destroy`.
Captures_Matches :: struct {
	re:        ^Meta_Regex, // Borrowed: valid until the iteration ends.
	caps:      Util_Captures, // Owned.
	it:        Searcher,
	allocator: runtime.Allocator,
}

// Frees the iterator's captures.
captures_matches_destroy :: proc(it: ^Captures_Matches) {
	util_captures_destroy(&it.caps)
}

// A copy of the next match's captures; `ok` is false at the end. Returns memory
// from `allocator`; free with `util_captures_destroy`.
captures_matches_next :: proc(
	it: ^Captures_Matches,
	allocator := context.allocator,
) -> (
	caps: Util_Captures,
	ok: bool,
) {
	_, _ = searcher_advance(&it.it, captures_matches_finder, it)
	if util_captures_is_match(&it.caps) {
		return util_captures_clone(&it.caps, allocator), true
	}
	return {}, false
}

@(private = "file")
captures_matches_finder :: proc(
	input: ^Input,
	it: ^Captures_Matches,
) -> (
	m: Search_Match,
	ok: bool,
	err: Match_Error,
) {
	meta_regex_search_captures(it.re, input, &it.caps)
	return util_captures_get_match(&it.caps), nil
}

// The configuration of a `Meta_Regex`: every option that isn't about syntax.
// Every option is a `Maybe` so that "default" and "not set" can be told apart,
// and so that `meta_config_overwrite` can combine configurations without
// default values overwriting explicit ones; the `meta_config_get_*` procs apply
// the defaults.
//
// Which regex engines run (`hybrid`, `dfa`, `onepass`, `backtrack` and their
// limits) and `autopre` have no effect: every search runs on the Pike VM.
Meta_Config :: struct {
	match_kind:            Maybe(Match_Kind),
	utf8_empty:            Maybe(bool),
	autopre:               Maybe(bool),
	which_captures:        Maybe(Which_Captures),
	nfa_size_limit:        Maybe(Maybe(int)),
	onepass_size_limit:    Maybe(Maybe(int)),
	hybrid_cache_capacity: Maybe(int),
	hybrid:                Maybe(bool),
	dfa:                   Maybe(bool),
	dfa_size_limit:        Maybe(Maybe(int)),
	dfa_state_limit:       Maybe(Maybe(int)),
	onepass:               Maybe(bool),
	backtrack:             Maybe(bool),
	byte_classes:          Maybe(bool),
	line_terminator:       Maybe(u8),
}

// Set the semantics of a regex.
//
// The default is `.Leftmost_First`.
meta_config_match_kind :: proc "contextless" (c_: Meta_Config, kind: Match_Kind) -> Meta_Config {
	out := c_
	out.match_kind = kind
	return out
}

// Toggles whether empty matches must fall on the boundaries of UTF-8 encoded
// codepoints.
//
// This should be enabled when the haystack is known to be valid UTF-8, and
// disabled in all other cases: if the haystack is not valid UTF-8 and this is
// enabled, then behavior is unspecified.
//
// By default, this is enabled.
meta_config_utf8_empty :: proc "contextless" (c_: Meta_Config, yes: bool) -> Meta_Config {
	out := c_
	out.utf8_empty = yes
	return out
}

// Sets the size limit, in bytes, to enforce on the construction of every
// NFA build by the meta regex engine.
//
// Setting it to nil disables the limit. This is not recommended if you're
// compiling untrusted patterns.
//
// Note that this limit is applied to _each_ NFA built, and if any of
// them exceed the limit, then construction will fail. This limit does
// _not_ correspond to the total memory used by all NFAs in the meta regex
// engine.
//
// This defaults to some reasonable number that permits most reasonable
// patterns.
meta_config_nfa_size_limit :: proc "contextless" (c_: Meta_Config, limit: Maybe(int)) -> Meta_Config {
	out := c_
	out.nfa_size_limit = limit
	return out
}

// Sets `hybrid_cache_capacity`, which has no effect: see `Meta_Config`.
meta_config_hybrid_cache_capacity :: proc "contextless" (c_: Meta_Config, limit: int) -> Meta_Config {
	out := c_
	out.hybrid_cache_capacity = limit
	return out
}

// Set the line terminator to be used by the `^` and `$` anchors in
// multi-line mode.
//
// This option has no effect when CRLF mode is enabled. That is,
// regardless of this setting, `(?Rm:^)` and `(?Rm:$)` will always treat
// `\r` and `\n` as line terminators (and will never match between a `\r`
// and a `\n`).
//
// By default, `\n` is the line terminator.
//
// **Warning**: This does not change the behavior of `.`. To do that, you'll
// need to configure the syntax option `line_terminator` in addition to this.
// Otherwise, `.` will continue to match any character other than `\n`.
meta_config_line_terminator :: proc "contextless" (c_: Meta_Config, byte_: u8) -> Meta_Config {
	out := c_
	out.line_terminator = byte_
	return out
}

// Returns the match kind on this configuration, as set by
// `meta_config_match_kind`.
//
// If it was not explicitly set, then a default value is returned.
meta_config_get_match_kind :: proc "contextless" (c_: Meta_Config) -> Match_Kind {
	return c_.match_kind.? or_else .Leftmost_First
}

// Returns whether empty matches must fall on valid UTF-8 boundaries, as
// set by `meta_config_utf8_empty`.
//
// If it was not explicitly set, then a default value is returned.
meta_config_get_utf8_empty :: proc "contextless" (c_: Meta_Config) -> bool {
	return c_.utf8_empty.? or_else true
}

// Returns the capture configuration.
//
// If it was not explicitly set, then a default value is returned.
meta_config_get_which_captures :: proc "contextless" (c_: Meta_Config) -> Which_Captures {
	return c_.which_captures.? or_else .All
}

// Returns NFA size limit, as set by `meta_config_nfa_size_limit`.
//
// If it was not explicitly set, then a default value is returned.
meta_config_get_nfa_size_limit :: proc "contextless" (c_: Meta_Config) -> Maybe(int) {
	return c_.nfa_size_limit.? or_else 10 * (1 << 20)
}

// Returns the line terminator for this configuration, as set by
// `meta_config_line_terminator`.
//
// If it was not explicitly set, then a default value is returned.
meta_config_get_line_terminator :: proc "contextless" (c_: Meta_Config) -> u8 {
	return c_.line_terminator.? or_else '\n'
}

// Overwrite the default configuration such that the options in `o` are
// always used. If an option in `o` is not set, then the corresponding
// option in `c` is used. If it's not set in `c` either, then it remains
// not set.
@(private)
meta_config_overwrite :: proc "contextless" (c_: Meta_Config, o: Meta_Config) -> Meta_Config {
	return {
		match_kind = o.match_kind if o.match_kind != nil else c_.match_kind,
		utf8_empty = o.utf8_empty if o.utf8_empty != nil else c_.utf8_empty,
		autopre = o.autopre if o.autopre != nil else c_.autopre,
		which_captures = o.which_captures if o.which_captures != nil else c_.which_captures,
		nfa_size_limit = o.nfa_size_limit if o.nfa_size_limit != nil else c_.nfa_size_limit,
		onepass_size_limit = o.onepass_size_limit if o.onepass_size_limit != nil else c_.onepass_size_limit,
		hybrid_cache_capacity = o.hybrid_cache_capacity if o.hybrid_cache_capacity != nil else c_.hybrid_cache_capacity,
		hybrid = o.hybrid if o.hybrid != nil else c_.hybrid,
		dfa = o.dfa if o.dfa != nil else c_.dfa,
		dfa_size_limit = o.dfa_size_limit if o.dfa_size_limit != nil else c_.dfa_size_limit,
		dfa_state_limit = o.dfa_state_limit if o.dfa_state_limit != nil else c_.dfa_state_limit,
		onepass = o.onepass if o.onepass != nil else c_.onepass,
		backtrack = o.backtrack if o.backtrack != nil else c_.backtrack,
		byte_classes = o.byte_classes if o.byte_classes != nil else c_.byte_classes,
		line_terminator = o.line_terminator if o.line_terminator != nil else c_.line_terminator,
	}
}
