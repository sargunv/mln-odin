package mln_third_party_regex

// A DFA that is built from an NFA while it searches. It answers one question
// only, whether there is a match, for the regexes that don't match the empty
// text and whose assertions are all starts and ends of the text. The rest is
// the Pike VM's.
//
// A state stands for the set of NFA states that the Pike VM would have active.
// Each step of a search follows one transition of a table, and the first search
// to need a transition computes it.

import "core:slice"

// What a search needs besides the NFA. Crosses threads: immutable once made.
@(private)
Hybrid_DFA :: struct {
	// False: `hybrid_dfa_is_match` decides nothing for this NFA.
	enabled:     bool,
	// The class of each byte. No transition of the NFA tells two bytes of one
	// class apart.
	classes:     [256]u8,
	class_count: int,
}

// The states built so far and their transitions, for one search at a time.
// The zero value has none and allocates from the first search's `allocator`.
// Free it with `hybrid_cache_destroy`.
@(private)
Hybrid_Cache :: struct {
	// Each state's transitions: one for each class, then one for the end of the
	// haystack.
	transitions: [dynamic]Hybrid_State, // Owned.
	// Where each state's NFA states are in `members`: up to `ends[state]`.
	ends:        [dynamic]int, // Owned.
	members:     [dynamic]State_ID, // Owned.
	// The NFA states visited for the state that is being built, and those still
	// to visit.
	visited:     Sparse_Set, // Owned.
	stack:       [dynamic]State_ID, // Owned.
}

// A state's position, or one of the constants below, which are no states: a
// search ends with `HYBRID_DEAD`, as no match can follow, or `HYBRID_MATCH`.
@(private = "file")
Hybrid_State :: distinct u16
@(private = "file")
HYBRID_UNKNOWN :: Hybrid_State(0) // Not computed yet.
@(private = "file")
HYBRID_DEAD :: Hybrid_State(1)
@(private = "file")
HYBRID_MATCH :: Hybrid_State(2)
// The state at the start of the haystack.
@(private = "file")
HYBRID_FIRST :: Hybrid_State(3)

// How many states a cache holds, and how many NFA states they stand for. A
// search that needs more is the Pike VM's.
@(private = "file")
HYBRID_MAX_STATES :: 256
@(private = "file")
HYBRID_MAX_MEMBERS :: 1 << 15

@(private)
hybrid_dfa_make :: proc(nfa: NFA) -> (dfa: Hybrid_DFA) {
	dfa.enabled = nfa.look_set_any <= {.Start, .End} && !nfa.has_empty
	// Whether a class ends with each byte.
	ends: [256]bool
	end_classes :: proc(ends: ^[256]bool, t: Nfa_Transition) {
		if t.start > 0 {
			ends[t.start - 1] = true
		}
		ends[t.end] = true
	}
	for state in nfa.states {
		#partial switch s in state {
		case Nfa_State_Byte_Range:
			end_classes(&ends, s.trans)
		case Sparse_Transitions:
			for t in s.transitions {
				end_classes(&ends, t)
			}
		case Dense_Transitions:
			ends = true
		}
	}
	for &class, b in dfa.classes {
		class = u8(dfa.class_count)
		if ends[b] || b == 255 {
			dfa.class_count += 1
		}
	}
	return dfa
}

@(private)
hybrid_cache_destroy :: proc(cache: ^Hybrid_Cache) {
	delete(cache.transitions)
	delete(cache.ends)
	delete(cache.members)
	sparse_set_destroy(&cache.visited)
	delete(cache.stack)
	cache^ = {}
}

// Whether `nfa`, which `dfa` was made for, matches anywhere in the haystack.
// `ok` is false when the DFA can't tell: the Pike VM then has to. `cache` is the
// caller's for this search and keeps what it learns, from `allocator`, for the
// next one with the same `dfa`.
@(private)
hybrid_dfa_is_match :: proc(
	dfa: ^Hybrid_DFA,
	nfa: NFA,
	cache: ^Hybrid_Cache,
	input: ^Input,
	allocator := context.allocator,
) -> (
	matched: bool,
	ok: bool,
) {
	_, unanchored := input.anchored.(Anchored_No)
	if !dfa.enabled || !unanchored || input.span != {0, len(input.haystack)} {
		return false, false
	}
	stride := dfa.class_count + 1
	if len(cache.ends) == 0 {
		cache^ = {
			transitions = make([dynamic]Hybrid_State, allocator),
			ends        = make([dynamic]int, allocator),
			members     = make([dynamic]State_ID, allocator),
			visited     = sparse_set_make(len(nfa.states), allocator),
			stack       = make([dynamic]State_ID, allocator),
		}
		// The constants have no members and no transitions.
		resize(&cache.ends, int(HYBRID_FIRST))
		resize(&cache.transitions, int(HYBRID_FIRST) * stride)
		// No match yet, as the NFA doesn't match the empty text.
		_ = hybrid_cache_visit(cache, nfa, nfa.start_anchored, .Start)
		hybrid_cache_add_members(cache, nfa)
		hybrid_cache_add_state(cache, stride)
	}
	state := HYBRID_FIRST
	for b in transmute([]u8)input.haystack {
		next := &cache.transitions[int(state) * stride + int(dfa.classes[b])]
		if next^ == HYBRID_UNKNOWN {
			// May move the transitions.
			target := hybrid_cache_step(cache, nfa, state, b, stride) or_return
			cache.transitions[int(state) * stride + int(dfa.classes[b])] = target
			state = target
		} else {
			state = next^
		}
		if state <= HYBRID_MATCH {
			return state == HYBRID_MATCH, true
		}
	}
	last := &cache.transitions[int(state) * stride + dfa.class_count]
	if last^ == HYBRID_UNKNOWN {
		last^ = HYBRID_MATCH if hybrid_cache_ends_in_match(cache, nfa, state) else HYBRID_DEAD
	}
	return last^ == HYBRID_MATCH, true
}

// The NFA states that `state` stands for.
@(private = "file")
hybrid_cache_members :: proc(cache: ^Hybrid_Cache, state: Hybrid_State) -> []State_ID {
	return cache.members[cache.ends[int(state) - 1]:cache.ends[state]]
}

// Where `b` leads from `state`. `ok` is false when the cache is full.
@(private = "file")
hybrid_cache_step :: proc(
	cache: ^Hybrid_Cache,
	nfa: NFA,
	state: Hybrid_State,
	b: u8,
	stride: int,
) -> (
	next: Hybrid_State,
	ok: bool,
) {
	sparse_set_clear(&cache.visited)
	for id in hybrid_cache_members(cache, state) {
		target: State_ID
		follows: bool
		#partial switch &s in nfa_state(nfa, id)^ {
		case Nfa_State_Byte_Range:
			target, follows = s.trans.next, nfa_transition_matches_byte(s.trans, b)
		case Sparse_Transitions:
			target, follows = sparse_transitions_matches_byte(&s, b)
		case Dense_Transitions:
			target, follows = dense_transitions_matches_byte(&s, b)
		}
		if follows && hybrid_cache_visit(cache, nfa, target, nil) {
			return HYBRID_MATCH, true
		}
	}
	// A match may start at any position.
	if hybrid_cache_visit(cache, nfa, nfa.start_anchored, nil) {
		return HYBRID_MATCH, true
	}
	start := len(cache.members)
	members := hybrid_cache_add_members(cache, nfa)
	next = HYBRID_DEAD
	if len(members) > 0 {
		next = HYBRID_FIRST
		for int(next) < len(cache.ends) && !slice.equal(hybrid_cache_members(cache, next), members) {
			next += 1
		}
		if int(next) == len(cache.ends) {
			if len(cache.ends) < HYBRID_MAX_STATES && len(cache.members) <= HYBRID_MAX_MEMBERS {
				return hybrid_cache_add_state(cache, stride), true
			}
			next = HYBRID_UNKNOWN
		}
	}
	resize(&cache.members, start)
	return next, next != HYBRID_UNKNOWN
}

// Whether the end of the haystack, after `state`, completes a match.
@(private = "file")
hybrid_cache_ends_in_match :: proc(cache: ^Hybrid_Cache, nfa: NFA, state: Hybrid_State) -> bool {
	sparse_set_clear(&cache.visited)
	for id in hybrid_cache_members(cache, state) {
		if look, is_look := nfa_state(nfa, id)^.(Nfa_State_Look); is_look {
			// Never the text's start as well, as the NFA doesn't match the empty text.
			if hybrid_cache_visit(cache, nfa, look.next, .End) {
				return true
			}
		}
	}
	return false
}

// Adds to `cache.visited` the states that `from` reaches without a byte, where
// `satisfied` is the assertion that holds; true when a match is among them.
@(private = "file")
hybrid_cache_visit :: proc(cache: ^Hybrid_Cache, nfa: NFA, from: State_ID, satisfied: Maybe(Look)) -> bool {
	clear(&cache.stack)
	append(&cache.stack, from)
	for len(cache.stack) > 0 {
		id := pop(&cache.stack)
		if !sparse_set_insert(&cache.visited, id) {
			continue
		}
		switch s in nfa_state(nfa, id)^ {
		case Nfa_State_Byte_Range, Sparse_Transitions, Dense_Transitions, Nfa_State_Fail:
		case Nfa_State_Match:
			return true
		case Nfa_State_Look:
			if s.look == satisfied {
				append(&cache.stack, s.next)
			}
		case Nfa_State_Union:
			append(&cache.stack, ..s.alternates)
		case Nfa_State_Binary_Union:
			append(&cache.stack, s.alt1, s.alt2)
		case Nfa_State_Capture:
			append(&cache.stack, s.next)
		}
	}
	return false
}

// Appends to `cache.members`, sorted, what matters of `cache.visited`: the
// states that take a byte, and the ends of the text, for after the last byte.
// Returns what it appended.
@(private = "file")
hybrid_cache_add_members :: proc(cache: ^Hybrid_Cache, nfa: NFA) -> []State_ID {
	start := len(cache.members)
	for id in sparse_set_iter(&cache.visited) {
		#partial switch s in nfa_state(nfa, id)^ {
		case Nfa_State_Byte_Range, Sparse_Transitions, Dense_Transitions:
			append(&cache.members, id)
		case Nfa_State_Look:
			if s.look == .End {
				append(&cache.members, id)
			}
		}
	}
	added := cache.members[start:]
	slice.sort(added)
	return added
}

// Adds a state of the members added last.
@(private = "file")
hybrid_cache_add_state :: proc(cache: ^Hybrid_Cache, stride: int) -> Hybrid_State {
	append(&cache.ends, len(cache.members))
	resize(&cache.transitions, len(cache.transitions) + stride)
	return Hybrid_State(len(cache.ends) - 1)
}
