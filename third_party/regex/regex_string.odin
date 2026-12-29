// Package regex searches text with regular expressions. It has the code of the
// regex 1.13.1, regex-automata 0.4.18 and regex-syntax 0.8.11 crates (MIT or
// Apache-2.0) that one Pike VM engine and its Unicode tables need; those
// crates' other engines, literal optimizations and regex sets are left out.
//
// `regex_make` compiles a pattern into a `Regex`. `regex_is_match` tests for a
// match, `regex_captures` gives the first match's capture groups,
// `regex_find_iter` and `regex_captures_iter` all matches, and
// `regex_replace_all` replaces them with a `$`-template.
//
// Haystacks are strings searched as bytes, and every offset is a byte offset.
// In a haystack that is not valid UTF-8, invalid bytes never match a Unicode
// class, and an empty match is only reported at a position that
// `utf8_is_boundary` accepts.
package mln_third_party_regex

import "base:runtime"
import "core:strings"

// A compiled regular expression for searching Unicode haystacks.
//
// A `Regex` can be used to search haystacks or replace substrings in a
// haystack with a different substring. All searching is done with an
// implicit `(?s:.)*?` at the beginning and end of an pattern. To force an
// expression to match the whole string (or a prefix or a suffix), you must
// use an anchor like `^` or `$` (or `\A` and `\z`).
//
// All positions returned are **byte offsets**. In a haystack that is valid
// UTF-8, every byte offset is guaranteed to be at a Unicode code point
// boundary.
//
// The only procs that allocate new strings are the string replacement procs.
// All other procs (searching) return slices of the haystack given.
//
// A `Regex` is immutable after `regex_make` and may be searched from many
// threads at once. Free it with `regex_destroy`.
Regex :: struct {
	meta:      Meta_Regex,
	pattern:   string, // Owned.
	allocator: runtime.Allocator,
}

// Frees the regex.
regex_destroy :: proc(re: ^Regex) {
	meta_regex_destroy(&re.meta)
	delete(re.pattern, re.allocator)
	re^ = {}
}

// Compiles a regular expression. Once compiled, it can be used repeatedly
// to search or replace substrings in a haystack.
//
// Note that regex compilation tends to be a somewhat expensive process, and
// compilation is not automatically cached for you. One should endeavor to
// compile a regex once and then reuse it. For example, it's a bad idea to
// compile the same regex repeatedly in a loop.
//
// # Errors
//
// If an invalid pattern is given, then an error is returned. An error is also
// returned if the pattern is valid, but would produce a regex that is bigger
// than the size limit of 10 MiB.
//
// Returns memory from `allocator`; free with `regex_destroy`. The error's
// text lives in temp memory.
regex_make :: proc(re: string, allocator := context.allocator) -> (regex_: Regex, err: Error) {
	b := regex_builder_make(re, allocator)
	defer regex_builder_destroy(&b)
	return regex_builder_build(&b, allocator)
}

// Returns true if and only if there is a match for the regex anywhere
// in the haystack given.
//
// It is recommended to use this proc if all you need to do is test whether a
// match exists, since it stops at the earliest one.
regex_is_match :: proc(re: ^Regex, haystack: string) -> bool {
	return regex_is_match_at(re, haystack, 0)
}

// Returns an iterator that yields successive non-overlapping matches in
// the given haystack. The iterator yields values of type `Match`.
//
// # Time complexity
//
// Note that since `regex_find_iter` runs potentially many searches on the
// haystack and since each search has worst case `O(m * n)` time complexity,
// the overall worst case time complexity for iteration is `O(m * n^2)`.
//
// The iterator borrows the regex and the haystack and owns nothing.
regex_find_iter :: proc(re: ^Regex, haystack: string) -> Matches {
	return {haystack = haystack, it = meta_regex_find_iter(&re.meta, input_make(haystack))}
}

// This routine searches for the first match of this regex in the haystack
// given, and if found, returns not only the overall match but also the
// matches of each capture group in the regex. If no match is found, then
// false is returned.
//
// Capture group `0` always corresponds to an implicit unnamed group that
// includes the entire match. If a match is found, this group is always
// present. Subsequent groups may be named and are numbered, starting at 1,
// by the order in which the opening parenthesis appears in the pattern. For
// example, in the pattern `(?<a>.(?<b>.))(?<c>.)`, `a`, `b` and `c`
// correspond to capture group indices `1`, `2` and `3`, respectively.
//
// You should only use `regex_captures` if you need access to the capture
// group matches. Otherwise, `regex_is_match` is faster for discovering
// whether a match exists.
//
// Returns memory from `allocator`; free with `captures_destroy`.
regex_captures :: proc(re: ^Regex, haystack: string, allocator := context.allocator) -> (caps: Captures, ok: bool) {
	return regex_captures_at(re, haystack, 0, allocator)
}

// Returns an iterator that yields successive non-overlapping matches in the
// given haystack. The iterator yields values of type `Captures`.
//
// This is the same as `regex_find_iter`, but instead of only reporting the
// overall match, it also reports the capture group matches of each.
//
// The iterator borrows the regex and the haystack and owns captures from
// `allocator`; free it with `capture_matches_destroy`.
regex_captures_iter :: proc(re: ^Regex, haystack: string, allocator := context.allocator) -> Capture_Matches {
	return {haystack = haystack, it = meta_regex_captures_iter(&re.meta, input_make(haystack), allocator)}
}

// Replaces all non-overlapping matches in the haystack with the replacement
// provided. This is the same as calling `regex_replacen` with `limit` set to
// `0`.
//
// If no match is found, then the haystack itself is returned; otherwise the
// result lives in `context.temp_allocator`.
//
// # Replacement string syntax
//
// All instances of `$ref` in the replacement string are replaced with the
// substring corresponding to the capture group identified by `ref`.
//
// `ref` may be an integer corresponding to the index of the capture group
// (counted by order of opening parenthesis where `0` is the entire match) or
// it can be a name (consisting of letters, digits or underscores)
// corresponding to a named capture group.
//
// If `ref` isn't a valid capture group (whether the name doesn't exist or
// isn't a valid index), then it is replaced with the empty string.
//
// The longest possible name is used. For example, `$1a` looks up the capture
// group named `1a` and not the capture group at index `1`. To exert more
// precise control over the name, use braces, e.g., `${1}a`.
//
// To write a literal `$` use `$$`.
regex_replace_all :: proc(re: ^Regex, haystack: string, rep: string) -> string {
	return regex_replacen(re, haystack, 0, rep)
}

// Replaces at most `limit` non-overlapping matches in the haystack with the
// replacement provided. If `limit` is `0`, then all non-overlapping matches
// are replaced. That is, `regex_replace_all(re, hay, rep)` is equivalent to
// `regex_replacen(re, hay, 0, rep)`.
//
// See `regex_replace_all` for the syntax of `rep` and for where the result
// lives.
regex_replacen :: proc(re: ^Regex, haystack: string, limit: int, rep: string) -> string {
	// If we know that the replacement doesn't have any capture expansions,
	// then we can use the fast path. The fast path can make a tremendous
	// difference:
	//
	//   1) We use `find_iter` instead of `captures_iter`. Not asking for
	//      captures generally makes the regex engines faster.
	//   2) We don't need to look up all of the capture groups and do
	//      replacements inside the replacement string. We just push it
	//      at each match and be done with it.
	if fixed, ok := string_no_expansion(rep); ok {
		it := regex_find_iter(re, haystack)
		m, found := matches_next(&it)
		if !found {
			return haystack
		}
		new_ := strings.builder_make(0, len(haystack), context.temp_allocator)
		last_match := 0
		for i := 0;; i += 1 {
			strings.write_string(&new_, haystack[last_match:m.start])
			strings.write_string(&new_, fixed)
			last_match = m.end
			if limit > 0 && i >= limit - 1 {
				break
			}
			m = matches_next(&it) or_break
		}
		strings.write_string(&new_, haystack[last_match:])
		return strings.to_string(new_)
	}

	// The slower path, which we use if the replacement may need access to
	// capture groups.
	it := regex_captures_iter(re, haystack, context.temp_allocator)
	defer capture_matches_destroy(&it)
	cap_, found := capture_matches_next(&it, context.temp_allocator)
	if !found {
		return haystack
	}
	new_ := strings.builder_make(0, len(haystack), context.temp_allocator)
	last_match := 0
	for i := 0;; i += 1 {
		// Group 0 is always there: captures only reports matches.
		m, _ := captures_get(&cap_, 0)
		strings.write_string(&new_, haystack[last_match:m.start])
		string_replace_append(rep, &cap_, &new_)
		last_match = m.end
		captures_destroy(&cap_)
		if limit > 0 && i >= limit - 1 {
			break
		}
		cap_ = capture_matches_next(&it, context.temp_allocator) or_break
	}
	strings.write_string(&new_, haystack[last_match:])
	return strings.to_string(new_)
}

// Returns the same as `regex_is_match`, but starts the search at the given
// offset.
//
// The significance of the starting point is that it takes the surrounding
// context into consideration. For example, the `\A` anchor can only match
// when `start == 0`.
//
// Returns false when `start > len(haystack)`.
regex_is_match_at :: proc(re: ^Regex, haystack: string, start: int) -> bool {
	input := input_span(input_earliest(input_make(haystack), true), {start, len(haystack)}) or_return
	_, found := meta_regex_search_half(&re.meta, &input)
	return found
}

// Returns the same as `regex_captures`, but starts the search at the given
// offset.
//
// The significance of the starting point is that it takes the surrounding
// context into consideration. For example, the `\A` anchor can only match
// when `start == 0`.
//
// Returns false when `start > len(haystack)`. Returns memory from `allocator`;
// free with `captures_destroy`.
regex_captures_at :: proc(
	re: ^Regex,
	haystack: string,
	start: int,
	allocator := context.allocator,
) -> (
	caps: Captures,
	ok: bool,
) {
	input := input_span(input_make(haystack), {start, len(haystack)}) or_return
	c := meta_regex_create_captures(&re.meta, allocator)
	meta_regex_search_captures(&re.meta, &input, &c)
	if !util_captures_is_match(&c) {
		util_captures_destroy(&c)
		return {}, false
	}
	return {haystack = haystack, caps = c}, true
}

// Represents a single match of a regex in a haystack.
//
// A `Match` contains both the start and end byte offsets of the match and
// the actual substring corresponding to the range of those byte offsets. It
// is guaranteed that `start <= end`. When `start == end`, the match is empty.
//
// In a haystack that is valid UTF-8, the byte offsets for a `Match` are
// guaranteed to fall on valid codepoint boundaries. That is, slicing a string
// with `match_range` is guaranteed to never split a codepoint.
Match :: struct {
	haystack: string, // Borrowed: valid as long as the haystack.
	start:    int,
	end:      int,
}

// Returns the starting and ending byte offsets of the match in the haystack.
match_range :: proc "contextless" (m: Match) -> (start, end: int) {
	return m.start, m.end
}

// Returns the substring of the haystack that matched.
match_as_str :: proc "contextless" (m: Match) -> string {
	return m.haystack[m.start:m.end]
}

// Represents the capture groups for a single match.
//
// Capture groups refer to parts of a regex enclosed in parentheses. They
// can be optionally named. The purpose of capture groups is to be able to
// reference different parts of a match based on the original pattern. In
// essence, a `Captures` is a container of `Match` values for each group that
// participated in a regex match. Each `Match` can be looked up by either its
// capture group index or name (if it has one).
//
// A `Captures` value is created by `regex_captures` or
// `regex_captures_iter`; it borrows the haystack. Free it with
// `captures_destroy`.
Captures :: struct {
	haystack: string, // Borrowed: valid until the captures are destroyed.
	caps:     Util_Captures, // Owned.
}

// Frees the captures.
captures_destroy :: proc(caps: ^Captures) {
	util_captures_destroy(&caps.caps)
	caps^ = {}
}

// Returns the `Match` associated with the capture group at index `i`. If
// `i` does not correspond to a capture group, or if the capture group did
// not participate in the match, then false is returned.
//
// When `i == 0`, this is guaranteed to return a non-empty result since it
// corresponds to the entire match.
captures_get :: proc(caps: ^Captures, i: int) -> (m: Match, ok: bool) {
	sp := util_captures_get_group(&caps.caps, i) or_return
	return {haystack = caps.haystack, start = sp.start, end = sp.end}, true
}

// Returns the `Match` associated with the capture group named `name`. If
// `name` isn't a valid capture group or it refers to a group that didn't
// match, then false is returned.
captures_name :: proc(caps: ^Captures, name: string) -> (m: Match, ok: bool) {
	sp := util_captures_get_group_by_name(&caps.caps, name) or_return
	return {haystack = caps.haystack, start = sp.start, end = sp.end}, true
}

// Expands all instances of `$ref` in `replacement` to the corresponding
// capture group, and writes them to the `dst` buffer given. A `ref` can be
// a capture group index or a name. If `ref` doesn't refer to a capture group
// that participated in the match, then it is replaced with the empty string.
//
// See `regex_replace_all` for the replacement string syntax.
captures_expand :: proc(caps: ^Captures, replacement: string, dst: ^strings.Builder) {
	util_captures_interpolate_string_into(&caps.caps, caps.haystack, replacement, dst)
}

// Get a matching capture group's haystack substring by name.
//
// Returns false if there is no matching group at the given name.
captures_index_name :: proc(caps: ^Captures, name: string) -> (s: string, ok: bool) {
	m := captures_name(caps, name) or_return
	return match_as_str(m), true
}

// An iterator over all non-overlapping matches in a haystack.
//
// This iterator yields `Match` values. The iterator stops when no more
// matches can be found.
//
// It borrows the regex and the haystack; it is created by
// `regex_find_iter`.
Matches :: struct {
	haystack: string, // Borrowed: valid until the iteration ends.
	it:       Find_Matches,
}

// The next match, or false at the end.
matches_next :: proc(it: ^Matches) -> (m: Match, ok: bool) {
	sp := find_matches_next(&it.it) or_return
	return {haystack = it.haystack, start = search_match_start(sp), end = search_match_end(sp)}, true
}

// An iterator over all non-overlapping capture matches in a haystack.
//
// This iterator yields `Captures` values. The iterator stops when no more
// matches can be found.
//
// It borrows the regex and the haystack; it is created by
// `regex_captures_iter`. Free it with `capture_matches_destroy`.
Capture_Matches :: struct {
	haystack: string, // Borrowed: valid until the iteration ends.
	it:       Captures_Matches, // Owned.
}

// Frees the iterator.
capture_matches_destroy :: proc(it: ^Capture_Matches) {
	captures_matches_destroy(&it.it)
}

// The next match's captures, or false at the end. Returns memory from
// `allocator`; free with `captures_destroy`.
capture_matches_next :: proc(it: ^Capture_Matches, allocator := context.allocator) -> (caps: Captures, ok: bool) {
	c := captures_matches_next(&it.it, allocator) or_return
	return {haystack = it.haystack, caps = c}, true
}

// Appends the template `rep`, expanded with `caps`, to `dst`.
string_replace_append :: proc(rep: string, caps: ^Captures, dst: ^strings.Builder) {
	captures_expand(caps, rep, dst)
}

// Quickly checks the given replacement string for whether interpolation
// should be done on it. It returns false if a `$` was found anywhere in the
// given string, which suggests interpolation needs to be done. But if there's
// no `$` anywhere, then interpolation definitely does not need to be done. In
// that case, the given string is returned.
string_no_expansion :: proc "contextless" (rep: string) -> (fixed: string, ok: bool) {
	if strings.index_byte(rep, '$') >= 0 {
		return "", false
	}
	return rep, true
}
