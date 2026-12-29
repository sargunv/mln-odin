package mln_third_party_opening_hours_syntax

// An iterator over the matched rules of one level.
//
// The recognizer's `Pairs` owns the queue: whoever ran the recognizer frees it
// after the last `Pair` or `Pairs` made from it is used.
Pairs :: struct {
	queue: []Queueable_Token, // Borrowed (or the recognizer's own): see above.
	input: string, // Borrowed: valid while the parsed input lives.
	// The token index of the next pair.
	start: int,
	// The token index after the last pair.
	end:   int,
}

// The next pair, if there is one.
pairs_next :: proc(self: ^Pairs) -> (pair: Pair, ok: bool) {
	pair = pairs_peek(self^) or_return

	self.start = pairs_pair(self^) + 1
	return pair, true
}

// The next pair, if there is one, without moving on.
pairs_peek :: proc(self: Pairs) -> (pair: Pair, ok: bool) {
	if self.start < self.end {
		return {self.queue, self.input, self.start}, true
	}
	return {}, false
}

// The index of the next pair's end token.
@(private = "file")
pairs_pair :: proc(self: Pairs) -> int {
	start, ok := self.queue[self.start].(Queueable_Token_Start)
	if !ok {
		// Never happens: a pair starts at a start token.
		return self.start
	}
	return start.end_token_index
}
