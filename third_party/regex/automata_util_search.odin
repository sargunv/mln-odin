package mln_third_party_regex

// The parameters for a regex search including the haystack to search.
//
// `input_make` gives the haystack and the defaults of the other parameters: the
// span of the haystack to search, whether the search is anchored and whether to
// stop at the earliest match.
//
// The haystack need not be valid UTF-8; all offsets are byte offsets. The
// `set_*` procs return false, leaving the input unchanged, for an invalid span.
Input :: struct {
	haystack: string, // Borrowed: valid until the search ends.
	span:     Span,
	anchored: Anchored,
	earliest: bool,
}

// Create a new search configuration for the given haystack.
input_make :: proc "contextless" (haystack: string) -> Input {
	return {haystack = haystack, span = {0, len(haystack)}, anchored = Anchored_No{}}
}

// Set the span for this search.
//
// Returns false and the input unchanged if the span given is not a valid range
// for this search's haystack: see `input_set_span`.
input_span :: proc "contextless" (input: Input, span: Span) -> (out: Input, ok: bool) {
	out = input
	ok = input_set_span(&out, span)
	return
}

// Set the anchor mode of a search.
input_anchored :: proc "contextless" (input: Input, mode: Anchored) -> Input {
	out := input
	input_set_anchored(&out, mode)
	return out
}

// Whether to execute an "earliest" search or not.
//
// When running a non-overlapping search, an "earliest" search will return
// the match location as early as possible. For example, given a pattern of
// `foo[0-9]+` and a haystack of `foo12345`, a normal leftmost search will
// return `foo12345` as a match. But an "earliest" search for regex engines
// that support "earliest" semantics will return `foo1` as a match, since as
// soon as the first digit following `foo` is seen, it is known to have found
// a match.
input_earliest :: proc "contextless" (input: Input, yes: bool) -> Input {
	out := input
	input_set_earliest(&out, yes)
	return out
}

// Set the span for this search configuration.
//
// This is like `input_span`, except this changes the span in place.
//
// Returns false, leaving the span unchanged, when the end of the span is
// greater than the length of the haystack or the start is greater than the end
// plus one.
input_set_span :: proc "contextless" (input: ^Input, span: Span) -> bool {
	if span.end > len(input.haystack) || span.start > span.end + 1 {
		return false
	}
	input.span = span
	return true
}

// Set the starting offset for the span for this search configuration.
//
// Returns false, leaving the span unchanged, when the new span is invalid.
input_set_start :: proc "contextless" (input: ^Input, start: int) -> bool {
	return input_set_span(input, {start, input.span.end})
}

// Set the ending offset for the span for this search configuration.
//
// Returns false, leaving the span unchanged, when the new span is invalid.
input_set_end :: proc "contextless" (input: ^Input, end: int) -> bool {
	return input_set_span(input, {input.span.start, end})
}

// Set the anchor mode of a search.
input_set_anchored :: proc "contextless" (input: ^Input, mode: Anchored) {
	input.anchored = mode
}

// Set whether the search should execute in "earliest" mode or not.
input_set_earliest :: proc "contextless" (input: ^Input, yes: bool) {
	input.earliest = yes
}

// Return the start position of this search.
input_start :: proc "contextless" (input: ^Input) -> int {
	return input.span.start
}

// Return the end position of this search.
input_end :: proc "contextless" (input: ^Input) -> int {
	return input.span.end
}

// Return true if and only if this search can never return any other
// matches.
//
// This occurs when the start position of this search is greater than the end
// position of the search.
input_is_done :: proc "contextless" (input: ^Input) -> bool {
	return input.span.start > input.span.end
}

// Returns true if and only if the given offset in this search's haystack
// falls on a valid UTF-8 encoded codepoint boundary.
//
// If the haystack is not valid UTF-8, then the behavior of this routine is
// unspecified.
input_is_char_boundary :: proc "contextless" (input: ^Input, offset: int) -> bool {
	return utf8_is_boundary(input.haystack, offset)
}

// A representation of a span reported by a regex engine.
//
// A span corresponds to the starting and ending _byte offsets_ of a
// contiguous region of bytes. The starting offset is inclusive while the
// ending offset is exclusive. That is, a span is a half-open interval.
Span :: struct {
	// The start offset of the span, inclusive.
	start: int,
	// The end offset of the span, exclusive.
	end:   int,
}

// Returns true when this span is empty. That is, when `start >= end`.
span_is_empty :: proc "contextless" (span: Span) -> bool {
	return span.start >= span.end
}

// A representation of "half" of a match.
//
// This is called a "half" match because it only includes the end location of a
// match.
Half_Match :: struct {
	pattern: Pattern_ID,
	offset:  int,
}

// A representation of a match reported by a regex engine.
//
// A match has two essential pieces of information: the `Pattern_ID` that
// matches, and the `Span` of the match in a haystack.
//
// `Match` is the public type of a match, which also has the haystack.
Search_Match :: struct {
	pattern: Pattern_ID,
	span:    Span,
}

// Create a new match from a pattern ID and a span.
//
// Returns false when `span.start > span.end`.
search_match_make :: proc "contextless" (pattern: Pattern_ID, span: Span) -> (m: Search_Match, ok: bool) {
	if span.start > span.end {
		return {}, false
	}
	return {pattern = pattern, span = span}, true
}

// The starting position of the match.
search_match_start :: proc "contextless" (m: Search_Match) -> int {
	return m.span.start
}

// The ending position of the match.
search_match_end :: proc "contextless" (m: Search_Match) -> int {
	return m.span.end
}

// Returns true when the span in this match is empty.
search_match_is_empty :: proc "contextless" (m: Search_Match) -> bool {
	return span_is_empty(m.span)
}

// The type of anchored search to perform.
//
// This is *almost* a boolean option. That is, you can either do an unanchored
// search for any pattern in a regex, or you can do an anchored search for any
// pattern in a regex. A third option, `Pattern_ID`, permits doing an anchored
// search for a single pattern.
Anchored :: union #no_nil {
	Anchored_No,
	Anchored_Yes,
	Pattern_ID,
}

// Run an unanchored search. This means a match may occur anywhere at or
// after the start position of the search.
Anchored_No :: struct {}

// Run an anchored search. This means that a match must begin at the start
// position of the search.
Anchored_Yes :: struct {}

// Returns true if and only if this anchor mode corresponds to any kind of
// anchored search.
anchored_is_anchored :: proc "contextless" (mode: Anchored) -> bool {
	switch _ in mode {
	case Anchored_Yes, Pattern_ID:
		return true
	case Anchored_No:
		return false
	}
	return false
}

// The kind of match semantics to use for a regex pattern.
//
// The default match kind is `Leftmost_First`; a config stores it as a `Maybe`
// so that the default applies when unset.
Match_Kind :: enum u8 {
	// Report all possible matches.
	All            = 0,
	// Report only the leftmost matches. When multiple leftmost matches exist,
	// report the match corresponding to the part of the regex that appears
	// first in the syntax.
	Leftmost_First = 1,
}

match_kind_continue_past_first_match :: proc "contextless" (kind: Match_Kind) -> bool {
	return kind == .All
}

// An error indicating that a search stopped before reporting whether a
// match exists or not.
//
// None of the engines of this package reports one; the type exists for the
// search plumbing (`Searcher`, `skip_splits_fwd`) whose signatures carry it.
// Lives in temp memory; nil is success.
Match_Error :: distinct ^Match_Error_Kind

// The underlying kind of a `Match_Error`.
Match_Error_Kind :: union #no_nil {
	Match_Error_Kind_Quit,
	Match_Error_Kind_Gave_Up,
	Match_Error_Kind_Haystack_Too_Long,
	Match_Error_Kind_Unsupported_Anchored,
}

// The search saw a "quit" byte at which it was instructed to stop
// searching.
Match_Error_Kind_Quit :: struct {
	// The "quit" byte that was observed that caused the search to stop.
	byte:   u8,
	// The offset at which the quit byte was observed.
	offset: int,
}

// The search, based on heuristics, determined that it would be better
// to stop, typically to provide the caller an opportunity to use an
// alternative regex engine.
Match_Error_Kind_Gave_Up :: struct {
	// The offset at which the search stopped. This corresponds to the
	// position immediately following the last byte scanned.
	offset: int,
}

// This error occurs if the haystack given to the regex engine was too
// long to be searched.
Match_Error_Kind_Haystack_Too_Long :: struct {
	// The length of the haystack that exceeded the limit.
	len: int,
}

// An error indicating that a particular type of anchored search was
// requested, but that the regex engine does not support it.
Match_Error_Kind_Unsupported_Anchored :: struct {
	// The anchor mode given that is unsupported.
	mode: Anchored,
}
