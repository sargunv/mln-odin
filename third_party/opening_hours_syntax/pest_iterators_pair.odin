package mln_third_party_opening_hours_syntax

// The recognizer's flat record of a parse. A matched rule is a start token, the
// tokens of the rules it contains, then its end token; each points at the
// other.
Queueable_Token :: union #no_nil {
	Queueable_Token_Start,
	Queueable_Token_End,
}

Queueable_Token_Start :: struct {
	end_token_index: int,
	input_pos:       int,
}

Queueable_Token_End :: struct {
	start_token_index: int,
	rule:              Rule,
	input_pos:         int,
}

// A matched rule: its tokens and those between them. Borrows the token queue of
// the `Pairs` that the recognizer returned.
Pair :: struct {
	queue: []Queueable_Token, // Borrowed: valid while the recognizer's queue lives.
	input: string, // Borrowed: valid while the parsed input lives.
	// The index of the pair's start token in the queue.
	start: int,
}

pair_as_rule :: proc(self: Pair) -> Rule {
	end, ok := self.queue[pair_pair(self)].(Queueable_Token_End)
	if !ok {
		// Never happens: a start token points at an end token.
		return .EOI
	}
	return end.rule
}

// The input that the rule matched, borrowed.
pair_as_str :: proc(self: Pair) -> string {
	start := pair_pos(self, self.start)
	end := pair_pos(self, pair_pair(self))

	return self.input[start:end]
}

// The pairs of the rules directly inside this one.
pair_into_inner :: proc(self: Pair) -> Pairs {
	pair := pair_pair(self)

	return {queue = self.queue, input = self.input, start = self.start + 1, end = pair}
}

// The index of the pair's end token.
@(private = "file")
pair_pair :: proc(self: Pair) -> int {
	start, ok := self.queue[self.start].(Queueable_Token_Start)
	if !ok {
		// Never happens: a pair starts at a start token.
		return self.start
	}
	return start.end_token_index
}

@(private = "file")
pair_pos :: proc(self: Pair, index: int) -> int {
	switch token in self.queue[index] {
	case Queueable_Token_Start:
		return token.input_pos
	case Queueable_Token_End:
		return token.input_pos
	}
	return 0
}
