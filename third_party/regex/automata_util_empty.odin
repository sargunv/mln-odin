package mln_third_party_regex

// Helper routines for dealing with zero-width matches.
//
// The main problem being solved here is this:
//
// 1. The caller wants to search something that they know is valid UTF-8, such
//    as an Odin `string`.
// 2. The regex used by the caller can match the empty string. For example,
//    `a*`.
// 3. The caller should never get match offsets returned that occur within the
//    encoding of a UTF-8 codepoint. It is logically incorrect, and also means
//    that, e.g., slicing the string at those offsets splits a codepoint.
//
// The NFA underlying the regex engine is byte oriented, so an empty match can
// occur between the code units of a codepoint (`(?-u:\B)` on `a☃` matches at
// 2, 3 and 4). The approach is pushed down to the lowest layer of each regex
// engine:
//
// * If this corner case doesn't apply, don't do anything. (For example, if
//   UTF-8 mode isn't enabled or if the regex cannot match the empty string.)
// * If an empty match is reported, explicitly check if it splits a codepoint.
// * If it doesn't, we're done, return the match.
// * If it does, then ignore the match and re-run the search.
// * Repeat the above process until the end of the haystack is reached or a
//   match is found that doesn't split a codepoint or isn't zero width.

// Given a match found at `match_offset` in `input` (`init_value` its value),
// reruns `find` past every empty match that splits a codepoint
// and returns the first value whose match offset falls on a codepoint
// boundary, or nil when there is none.
@(private)
skip_splits_fwd :: proc(
	input: ^Input,
	init_value: Half_Match,
	match_offset: int,
	find: proc(input: ^Input, data: ^$D) -> (value: Half_Match, match_offset: int, found: bool, err: Match_Error),
	data: ^D,
) -> (
	result: Maybe(Half_Match),
	err: Match_Error,
) {
	match_offset := match_offset
	// If our config says to do an anchored search, then we're definitely
	// done. We just need to determine whether we have a valid match or
	// not. If we don't, then we're not allowed to continue, so we report
	// no match.
	//
	// This is actually quite a subtle correctness thing. The key here is that
	// if we got an empty match that splits a codepoint after doing an anchored
	// search in UTF-8 mode, then that implies that we must have *started* the
	// search at a location that splits a codepoint. This follows from the fact
	// that if a match is reported from an anchored search, then the start
	// offset of the match *must* match the start offset of the search.
	//
	// It also follows that no other non-empty match is possible. For
	// example, you might write a regex like '(?:)|SOMETHING' and start its
	// search in the middle of a codepoint. The first branch is an empty
	// regex that will bubble up a match at the first position, and then
	// get rejected here and report no match. But what if 'SOMETHING' could
	// have matched? We reason that such a thing is impossible, because
	// if it does, it must report a match that starts in the middle of a
	// codepoint. This in turn implies that a match is reported whose span
	// does not correspond to valid UTF-8, and this breaks the promise
	// made when UTF-8 mode is enabled. (That promise *can* be broken, for
	// example, by enabling UTF-8 mode but building an by hand NFA that
	// produces non-empty matches that span invalid UTF-8. This is an unchecked
	// but documented precondition violation of UTF-8 mode, and is documented
	// to have unspecified behavior.)
	//
	// I believe this actually means that if an anchored search is run, and
	// UTF-8 mode is enabled and the start position splits a codepoint,
	// then it is correct to immediately report no match without even
	// executing the regex engine. But it doesn't really seem worth writing
	// out that case in every regex engine to save a tiny bit of work in an
	// extremely pathological case, so we just handle it here.
	if anchored_is_anchored(input.anchored) {
		return init_value if input_is_char_boundary(input, match_offset) else nil, nil
	}
	// Otherwise, we have an unanchored search, so just keep looking for
	// matches until we have one that does not split a codepoint or we hit
	// EOI.
	value := init_value
	search := input^
	for !input_is_char_boundary(&search, match_offset) {
		// The start may pass the end by one, which the search reads as done.
		input_set_start(&search, input_start(&search) + 1)
		found: bool
		value, match_offset, found = find(&search, data) or_return
		if !found {
			return nil, nil
		}
	}
	return value, nil
}
