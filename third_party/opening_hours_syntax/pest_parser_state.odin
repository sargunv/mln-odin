package mln_third_party_opening_hours_syntax

// The state of the grammar's recognizer (grammar.odin) and the combinators that
// its rules are made of.
//
// Every combinator takes the state by pointer and returns whether it matched.
// One that fails may leave the position moved on; `parser_state_sequence` puts
// it back.

import "core:slice"
import "core:unicode/utf8"
import "mln:support"

// Whether the recognizer is in a lookahead, which consumes no input.
@(private)
Lookahead :: enum u8 {
	// In a positive predicate: `&foo ~ bar` matches a `bar` where `foo` matches
	// too.
	Positive,
	// In a negative predicate: `!foo ~ bar` matches a `bar` where `foo` does
	// not match.
	Negative,
	// Matches consume input.
	None,
}

// Whether the rules inside a rule leave tokens.
@(private)
Atomicity :: enum u8 {
	// They don't: the rule is one token.
	Atomic,
	// They do, inside an atomic rule.
	Compound_Atomic,
	// They do.
	Non_Atomic,
}

// Matches some input at the position of the state, and returns whether it did.
@(private)
Parser_Fn :: proc(state: ^Parser_State) -> bool

// The state of a recognizer.
@(private)
Parser_State :: struct {
	// The end of the input matched so far.
	position:     Position,
	// The tokens of the matched rules. A rule puts its `Queueable_Token_Start`
	// when it is entered, and its `Queueable_Token_End` once what is inside it
	// has matched.
	queue:        [dynamic]Queueable_Token, // Owned.
	lookahead:    Lookahead,
	// Rules that were expected at `attempt_pos` but did not match.
	pos_attempts: [dynamic]Rule, // Owned.
	// Rules that matched at `attempt_pos` though a negative predicate forbids
	// it.
	neg_attempts: [dynamic]Rule, // Owned.
	// The furthest position at which a rule was attempted in vain.
	attempt_pos:  int,
	atomicity:    Atomicity,
}

// Runs the parser function `f` on `input`.
//
// On a match, returns the pairs `f` produced: their queue is memory from
// `allocator`, freed with `delete(pairs.queue, allocator)` once no `Pair` or
// `Pairs` made from it is used. Otherwise returns the error at the furthest
// position a rule was attempted, with the rules attempted there (sorted and
// deduplicated), in temp memory, and frees everything else.
//
//	pairs, err := state("", proc(state: ^Parser_State) -> bool {return true})
//	assert(err == nil)
@(private)
state :: proc(input: string, f: Parser_Fn, allocator := context.allocator) -> (pairs: Pairs, err: Pest_Error) {
	state := parser_state_make(input, allocator)
	defer parser_state_destroy(&state)

	if f(&state) {
		queue := state.queue[:]
		state.queue = {}
		return {queue = queue, input = input, start = 0, end = len(queue)}, nil
	}

	slice.sort(state.pos_attempts[:])
	slice.sort(state.neg_attempts[:])
	variant := Pest_Error_Variant_Parsing_Error {
		positives = slice.clone(slice.unique(state.pos_attempts[:]), context.temp_allocator),
		negatives = slice.clone(slice.unique(state.neg_attempts[:]), context.temp_allocator),
	}
	return {}, pest_error_make_from_pos(variant, position_make_internal(input, state.attempt_pos))
}

// The state a recognizer starts from, at the start of `input`. Its queue and
// attempts come from `allocator`; free them with `parser_state_destroy`.
@(private)
parser_state_make :: proc(input: string, allocator := context.allocator) -> Parser_State {
	return {
		position = position_from_start(input),
		queue = make([dynamic]Queueable_Token, allocator),
		lookahead = .None,
		pos_attempts = make([dynamic]Rule, allocator),
		neg_attempts = make([dynamic]Rule, allocator),
		atomicity = .Non_Atomic,
	}
}

// Frees the state's queue and attempts.
@(private)
parser_state_destroy :: proc(self: ^Parser_State) {
	delete(self.queue)
	delete(self.pos_attempts)
	delete(self.neg_attempts)
	self^ = {}
}

// Matches `rule` with `f`: on a match it leaves the tokens of the rule, else it
// notes the attempt for the error.
//
//	pairs, _ := state("a", proc(state: ^Parser_State) -> bool {
//		return parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {return true})
//	})
//	// one pair
@(private)
parser_state_rule :: proc(self: ^Parser_State, rule: Rule, f: Parser_Fn) -> bool {
	actual_pos := self.position.pos
	index := len(self.queue)

	// The attempts noted before this rule: 0 while those in the lists are of
	// another position.
	pos_attempts_index, neg_attempts_index: int
	if actual_pos == self.attempt_pos {
		pos_attempts_index, neg_attempts_index = len(self.pos_attempts), len(self.neg_attempts)
	}

	if self.lookahead == .None && self.atomicity != .Atomic {
		// The index of the end token is set once `f` has matched.
		append(&self.queue, Queueable_Token_Start{end_token_index = 0, input_pos = actual_pos})
	}

	attempts := parser_state_attempts_at(self, actual_pos)

	if f(self) {
		if self.lookahead == .Negative {
			parser_state_track(self, rule, actual_pos, pos_attempts_index, neg_attempts_index, attempts)
		}

		if self.lookahead == .None && self.atomicity != .Atomic {
			new_index := len(self.queue)
			switch &token in self.queue[index] {
			case Queueable_Token_Start:
				token.end_token_index = new_index
			case Queueable_Token_End:
			// Never happens: the token at `index` is the start token pushed
			// above.
			}

			new_pos := self.position.pos

			append(&self.queue, Queueable_Token_End{start_token_index = index, rule = rule, input_pos = new_pos})
		}

		return true
	}
	if self.lookahead != .Negative {
		parser_state_track(self, rule, actual_pos, pos_attempts_index, neg_attempts_index, attempts)
	}

	if self.lookahead == .None && self.atomicity != .Atomic {
		resize(&self.queue, index)
	}

	return false
}

// The number of attempts noted at `pos`.
@(private = "file")
parser_state_attempts_at :: proc(self: ^Parser_State, pos: int) -> int {
	if self.attempt_pos == pos {
		return len(self.pos_attempts) + len(self.neg_attempts)
	}
	return 0
}

@(private = "file")
parser_state_track :: proc(
	self: ^Parser_State,
	rule: Rule,
	pos: int,
	pos_attempts_index: int,
	neg_attempts_index: int,
	prev_attempts: int,
) {
	if self.atomicity == .Atomic {
		return
	}

	// A single attempt inside the rule says more than the rule itself.
	curr_attempts := parser_state_attempts_at(self, pos)
	if curr_attempts > prev_attempts && curr_attempts - prev_attempts == 1 {
		return
	}

	if pos == self.attempt_pos {
		if pos_attempts_index < len(self.pos_attempts) {
			resize(&self.pos_attempts, pos_attempts_index)
		}
		if neg_attempts_index < len(self.neg_attempts) {
			resize(&self.neg_attempts, neg_attempts_index)
		}
	}

	if pos > self.attempt_pos {
		clear(&self.pos_attempts)
		clear(&self.neg_attempts)
		self.attempt_pos = pos
	}

	attempts := &self.pos_attempts if self.lookahead != .Negative else &self.neg_attempts

	if pos == self.attempt_pos {
		append(attempts, rule)
	}
}

// Runs `f`. When it fails, the position and the token queue are again what they
// were before, so `f` may be a sequence of parser functions joined by `&&` that
// only match together.
//
//	pairs, _ := state("a", proc(state: ^Parser_State) -> bool {
//		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
//			return parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {return true}) &&
//				parser_state_match_string(state, "b")
//		}) || true
//	})
//	// no pairs
@(private)
parser_state_sequence :: proc(self: ^Parser_State, f: Parser_Fn) -> bool {
	token_index := len(self.queue)
	initial_pos := self.position

	if f(self) {
		return true
	}
	self.position = initial_pos
	resize(&self.queue, token_index)
	return false
}

// Runs `f` until it fails. Always succeeds.
//
//	state := parser_state_make("aab")
//	parser_state_repeat(&state, proc(state: ^Parser_State) -> bool {return parser_state_match_string(state, "a")})
//	assert(state.position.pos == 2)
@(private)
parser_state_repeat :: proc(self: ^Parser_State, f: Parser_Fn) -> bool {
	for f(self) {
	}
	return true
}

// Runs `f`. Always succeeds.
//
//	state := parser_state_make("ab")
//	assert(parser_state_optional(&state, proc(state: ^Parser_State) -> bool {return parser_state_match_string(state, "ac")}))
@(private)
parser_state_optional :: proc(self: ^Parser_State, f: Parser_Fn) -> bool {
	_ = f(self)
	return true
}

// Matches `string_`, advancing the position past it.
//
//	state := parser_state_make("ab")
//	assert(parser_state_match_string(&state, "ab"))
//	assert(state.position.pos == 2)
@(private)
parser_state_match_string :: proc(self: ^Parser_State, string_: string) -> bool {
	return position_match_string(&self.position, string_)
}

// Matches `string_` ASCII-case-insensitively, advancing the position past it.
//
//	state := parser_state_make("ab")
//	assert(parser_state_match_insensitive(&state, "AB"))
//	assert(state.position.pos == 2)
@(private)
parser_state_match_insensitive :: proc(self: ^Parser_State, string_: string) -> bool {
	return position_match_insensitive(&self.position, string_)
}

// Matches a character of `start ..= end`, advancing the position past it.
//
//	state := parser_state_make("ab")
//	assert(parser_state_match_range(&state, 'a', 'z'))
//	assert(state.position.pos == 1)
@(private)
parser_state_match_range :: proc(self: ^Parser_State, start: rune, end: rune) -> bool {
	return position_match_range(&self.position, start, end)
}

// Matches any `n` characters, advancing the position past them.
//
//	state := parser_state_make("ab")
//	assert(parser_state_skip(&state, 1))
//	assert(state.position.pos == 1)
@(private)
parser_state_skip :: proc(self: ^Parser_State, n: int) -> bool {
	return position_skip(&self.position, n)
}

@(private)
parser_state_start_of_input :: proc(self: ^Parser_State) -> bool {
	return position_at_start(self.position)
}

@(private)
parser_state_end_of_input :: proc(self: ^Parser_State) -> bool {
	return position_at_end(self.position)
}

// Whether `f` matches, or doesn't if `is_positive` is false. The position stays
// where it was, and `f` leaves no tokens.
//
//	pairs, _ := state("a", proc(state: ^Parser_State) -> bool {
//		return parser_state_lookahead(state, true, proc(state: ^Parser_State) -> bool {
//			return parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {return true})
//		})
//	})
//	// no pairs
@(private)
parser_state_lookahead :: proc(self: ^Parser_State, is_positive: bool, f: Parser_Fn) -> bool {
	initial_lookahead := self.lookahead

	if is_positive {
		self.lookahead = .Negative if initial_lookahead == .Negative else .Positive
	} else {
		self.lookahead = .Positive if initial_lookahead == .Negative else .Negative
	}

	initial_pos := self.position

	result := f(self)

	self.position = initial_pos
	self.lookahead = initial_lookahead

	return result if is_positive else !result
}

// Runs `f` with `atomicity`, which says whether the rules inside leave tokens.
//
//	pairs, _ := state("a", proc(state: ^Parser_State) -> bool {
//		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
//			return parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {return true})
//		})
//	})
//	// no pairs
@(private)
parser_state_atomic :: proc(self: ^Parser_State, atomicity: Atomicity, f: Parser_Fn) -> bool {
	initial_atomicity := self.atomicity
	should_toggle := self.atomicity != atomicity

	if should_toggle {
		self.atomicity = atomicity
	}

	result := f(self)

	if should_toggle {
		self.atomicity = initial_atomicity
	}
	return result
}

@(private)
position_at_start :: proc(self: Position) -> bool {
	return self.pos == 0
}

@(private)
position_at_end :: proc(self: Position) -> bool {
	return self.pos == len(self.input)
}

// Skips `n` characters, if there are that many.
@(private)
position_skip :: proc(self: ^Position, n: int) -> bool {
	skipped := 0
	rest := self.input[self.pos:]
	for _ in 0 ..< n {
		if skipped >= len(rest) {
			return false
		}
		_, width := utf8.decode_rune_in_string(rest[skipped:])
		skipped += width
	}

	self.pos += skipped
	return true
}

@(private)
position_match_string :: proc(self: ^Position, string_: string) -> bool {
	to := self.pos + len(string_)

	if to <= len(self.input) && self.input[self.pos:to] == string_ {
		self.pos = to
		return true
	}
	return false
}

@(private)
position_match_insensitive :: proc(self: ^Position, string_: string) -> bool {
	rest := self.input[self.pos:]
	if len(string_) <= len(rest) && support.eq_ignore_ascii_case(rest[:len(string_)], string_) {
		self.pos += len(string_)
		return true
	}
	return false
}

// The range `start ..= end` is inclusive.
@(private)
position_match_range :: proc(self: ^Position, start: rune, end: rune) -> bool {
	if self.pos < len(self.input) {
		c, width := utf8.decode_rune_in_string(self.input[self.pos:])
		if start <= c && c <= end {
			self.pos += width
			return true
		}
	}

	return false
}
