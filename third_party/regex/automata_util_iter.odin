package mln_third_party_regex

// A searcher for creating iterators and performing lower level iteration.
//
// This searcher encapsulates the logic required for finding all successive
// non-overlapping matches in a haystack. In theory, iteration would look
// something like this:
//
// 1. Setting the start position to `0`.
// 2. Execute a regex search. If no match, end iteration.
// 3. Report the match and set the start position to the end of the match.
// 4. Go back to (2).
//
// Unfortunately, because a regex may match the empty string, the above logic
// won't work for all possible regexes. Namely, if an empty match is found, then
// step (3) would set the start position of the search to the position it was
// at. Thus, iteration would never end.
//
// Instead, a `Searcher` knows how to detect these cases and forcefully
// advance iteration in the case of an empty match that overlaps with a
// previous match.
//
// Note that regex engines are expected to deal with empty matches that split
// a codepoint in UTF-8 mode themselves (`skip_splits_fwd`); the searcher may
// start a search in the middle of a codepoint.
Searcher :: struct {
	// The input parameters to give to each regex engine call.
	//
	// The start position of the search is mutated during iteration.
	input:          Input,
	// Records the end offset of the most recent match. This is necessary to
	// handle a corner case for preventing empty matches from overlapping with
	// the ending bounds of a prior match.
	last_match_end: Maybe(int),
}

// Return the next match for an infallible search if one exists, and advance
// to the next position.
//
// This ends the iteration where the finder reports an error. No engine of this
// package reports one.
searcher_advance :: proc(
	s: ^Searcher,
	finder: proc(input: ^Input, data: ^$D) -> (m: Search_Match, ok: bool, err: Match_Error),
	data: ^D,
) -> (
	m: Search_Match,
	ok: bool,
) {
	err: Match_Error
	m, ok, err = searcher_try_advance(s, finder, data)
	return m, ok && err == nil
}

// Return the next match for a fallible search if one exists, and advance to
// the next position.
//
// This is like `searcher_advance`, except it permits callers to handle
// errors during iteration.
searcher_try_advance :: proc(
	s: ^Searcher,
	finder: proc(input: ^Input, data: ^$D) -> (m: Search_Match, ok: bool, err: Match_Error),
	data: ^D,
) -> (
	m: Search_Match,
	ok: bool,
	err: Match_Error,
) {
	m, ok = finder(&s.input, data) or_return
	if !ok {
		return
	}
	if last, matched := s.last_match_end.?; matched && search_match_is_empty(m) && search_match_end(m) == last {
		m, ok = searcher_handle_overlapping_empty_match(s, m, finder, data) or_return
		if !ok {
			return
		}
	}
	input_set_start(&s.input, search_match_end(m))
	s.last_match_end = search_match_end(m)
	return m, true, nil
}

// Handles the special case of an empty match by ensuring that 1) the
// iterator always advances and 2) empty matches never overlap with other
// matches.
//
// (1) is necessary because we principally make progress by setting the
// starting location of the next search to the ending location of the last
// match. But if a match is empty, then this results in a search that does
// not advance and thus does not terminate.
//
// (2) is not strictly necessary, but makes intuitive sense and matches
// the presiding behavior of most general purpose regex engines. The
// "intuitive sense" here is that we want to report NON-overlapping
// matches. So for example, given a regex 'a|(?:)' against a haystack
// 'a', without the special handling, you'd get the matches [0, 1) and [1,
// 1), where the latter overlaps with the end bounds of the former.
//
// Handling empty matches like this is extremely rare and does require quite a
// bit of code, comparatively. Keeping this code out of the main iterator proc
// keeps it smaller.
@(private = "file")
searcher_handle_overlapping_empty_match :: proc(
	s: ^Searcher,
	last: Search_Match,
	finder: proc(input: ^Input, data: ^$D) -> (m: Search_Match, ok: bool, err: Match_Error),
	data: ^D,
) -> (
	m: Search_Match,
	ok: bool,
	err: Match_Error,
) {
	assert(search_match_is_empty(last))
	input_set_start(&s.input, input_start(&s.input) + 1)
	return finder(&s.input, data)
}
