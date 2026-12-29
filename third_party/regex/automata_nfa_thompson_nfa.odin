package mln_third_party_regex

import "base:runtime"
import "core:slice"
import "mln:support"

// A byte oriented Thompson non-deterministic finite automaton (NFA).
//
// A Thompson NFA is a finite state machine that permits unconditional epsilon
// transitions, but guarantees that there exists at most one non-epsilon
// transition for each element in the alphabet for each state. This one is byte
// oriented: its alphabet consists of the 256 different byte values.
//
// The Pike VM searches with it. That detects matches, locates them and their
// capturing groups in a single pass of the haystack, and handles multiple
// patterns at once.
//
// It takes linear time (in the size of the pattern string after repetitions
// have been expanded) to build and linear memory usage, where a DFA may take
// exponential time and space. The price is a slower search, since the possible
// transitions of a whole set of states have to be tried for each byte.
//
// It is reference counted, as several structures share it: clone it with
// `nfa_clone`, and release each reference with `nfa_destroy`. Never nil if
// `inner_into_nfa` made it.
//
// Crosses threads: an NFA is immutable once built.
@(private)
NFA :: distinct ^Inner // Strong.

// Another reference to the same NFA. Nil is allowed.
@(private)
nfa_clone :: proc "contextless" (nfa: NFA) -> NFA {
	if nfa != nil {
		support.arc_retain(&nfa.arc)
	}
	return nfa
}

// Releases this reference, freeing the NFA with the last one. Leaves nil.
@(private)
nfa_destroy :: proc(nfa: ^NFA) {
	if nfa^ == nil {
		return
	}
	inner := nfa^
	nfa^ = {}
	support.arc_release(&inner.arc)
}

// Return the state identifier of the initial anchored state for the given
// pattern. `ok` is false if the pattern doesn't exist in this NFA.
//
// If one uses the starting state for a particular pattern, then the only match
// that can be returned is for the corresponding pattern.
//
// The returned identifier is guaranteed to be a valid index into the states of
// the NFA, and is also a valid argument to `nfa_state`.
@(private)
nfa_start_pattern :: #force_inline proc(nfa: NFA, pid: Pattern_ID) -> (sid: State_ID, ok: bool) {
	if int(pid) >= len(nfa.start_pattern) {
		return
	}
	return nfa.start_pattern[pid], true
}

// Return the NFA state of the given ID, which must be a valid one.
//
// Borrowed: valid while the NFA is.
@(private)
nfa_state :: #force_inline proc(nfa: NFA, id: State_ID) -> ^Nfa_State {
	return &nfa.states[id]
}

// Returns true if and only if all starting states for this NFA correspond
// to the beginning of an anchored search.
//
// Typically, an NFA will have both an anchored and an unanchored starting
// state. Namely, because it tends to be useful to have both and the cost
// of having an unanchored starting state is almost zero (for an NFA).
// However, if all patterns in the NFA are themselves anchored, then even
// the unanchored starting state will correspond to an anchored search
// since the pattern doesn't permit anything else.
@(private)
nfa_is_always_start_anchored :: #force_inline proc(nfa: NFA) -> bool {
	return nfa.start_anchored == nfa.start_unanchored
}

// Returns the heap memory usage, in bytes, of this NFA, as
// `COUNTED_SIZE_OF_INNER` says.
@(private)
nfa_memory_usage :: proc(nfa: NFA) -> int {
	return COUNTED_SIZE_OF_INNER + // allocated on the heap via Arc
		len(nfa.states) *
			COUNTED_SIZE_OF_NFA_STATE + len(nfa.start_pattern) * STATE_ID_SIZE + group_info_memory_usage(nfa.group_info) + nfa.memory_extra
}

// The bytes `nfa_memory_usage` counts for each value (`COUNTED_SIZE_OF_*`, also
// in the builder and the captures), which the NFA's size limit is compared
// with. They are the sizes of a 64-bit layout and fixed, not `size_of`, so that
// every target, whatever the layout of these types, admits the same patterns.
@(private)
COUNTED_SIZE_OF_INNER :: 384

@(private)
COUNTED_SIZE_OF_NFA_STATE :: 24

@(private)
COUNTED_SIZE_OF_TRANSITION :: 8

// What an `NFA` refers to, with procs for adding things to it before it is
// finalized. `thompson_builder_build` controls that construction.
//
// Make one with `inner_default`; `inner_into_nfa` moves it to the heap.
@(private)
Inner :: struct {
	arc:                 support.Arc, // zero until `inner_into_nfa`
	// The state sequence. This sequence is guaranteed to be indexable by all
	// starting state IDs, and it is also guaranteed to contain at most one
	// match state for each pattern compiled into this NFA. (A pattern may not
	// have a corresponding match state if one is impossible to reach.)
	states:              [dynamic]Nfa_State, // Owned, the states' memory too.
	// The anchored starting state of this NFA.
	start_anchored:      State_ID,
	// The unanchored starting state of this NFA.
	start_unanchored:    State_ID,
	// The starting states for each individual pattern, by pattern ID. Starting
	// at any of these states will result in only an anchored search for the
	// corresponding pattern. When the NFA contains a single regex, then
	// `start_pattern[0]` and `start_anchored` are always equivalent.
	start_pattern:       [dynamic]State_ID, // Owned.
	// Info about the capturing groups in this NFA. This is responsible for
	// mapping groups to slots, mapping groups to names and names to groups.
	group_info:          Group_Info, // Strong.
	// Whether this NFA has a `Capture` state anywhere.
	has_capture:         bool,
	// When the empty string is in the language matched by this NFA.
	has_empty:           bool,
	// Whether UTF-8 mode is enabled for this NFA. Briefly, this means that
	// all non-empty matches produced by this NFA correspond to spans of valid
	// UTF-8, and any empty matches produced by this NFA that split a UTF-8
	// encoded codepoint should be filtered out by the corresponding regex
	// engine.
	utf8:                bool,
	// Whether this NFA is meant to be matched in reverse or not.
	reverse:             bool,
	// The matcher to be used for look-around assertions.
	look_matcher:        Look_Matcher,
	// The union of all look-around assertions that occur anywhere within
	// this NFA. If this set is empty, then it means there are precisely zero
	// conditional epsilon transitions in the NFA.
	look_set_any:        Look_Set,
	// The union of all look-around assertions that occur as a zero-length
	// prefix for any of the patterns in this NFA.
	look_set_prefix_any: Look_Set,
	// Heap memory used indirectly by NFA states and other things (like the
	// various capturing group representations above). Since each state
	// might use a different amount of heap, we need to keep track of this
	// incrementally.
	memory_extra:        int,
	allocator:           runtime.Allocator,
}

// An NFA without states, with the default look matcher. Returns memory from
// `allocator`; free with `inner_destroy`.
@(private)
inner_default :: proc(allocator := context.allocator) -> Inner {
	return {
		states = make([dynamic]Nfa_State, allocator),
		start_pattern = make([dynamic]State_ID, allocator),
		look_matcher = LOOK_MATCHER_DEFAULT,
		allocator = allocator,
	}
}

// Frees everything but the block of `inner` itself, whose `arc` stays as it is.
@(private)
inner_destroy :: proc(inner: ^Inner) {
	support.destroy_list(&inner.states, nfa_state_destroy, inner.allocator)
	delete(inner.start_pattern)
	group_info_destroy(&inner.group_info)
	arc := inner.arc
	inner^ = {
		arc = arc,
	}
}

// Runs any last finalization bits and turns this into a full NFA.
//
// Takes ownership of `inner`; the NFA lives in `inner.allocator`.
@(private)
inner_into_nfa :: proc(inner: Inner) -> NFA {
	inner := inner
	// Do epsilon closure from the start state of every pattern in order to
	// compute various properties such as look-around assertions and whether the
	// empty string can be matched.
	stack := make([dynamic]State_ID, inner.allocator)
	defer delete(stack)
	seen := sparse_set_make(len(inner.states), inner.allocator)
	defer sparse_set_destroy(&seen)
	for start_id in inner.start_pattern {
		append(&stack, start_id)
		sparse_set_clear(&seen)
		for len(stack) > 0 {
			sid := pop(&stack)
			if !sparse_set_insert(&seen, sid) {
				continue
			}
			switch state in inner.states[sid] {
			case Nfa_State_Byte_Range, Sparse_Transitions, Dense_Transitions, Nfa_State_Fail:
			case Nfa_State_Match:
				inner.has_empty = true
			case Nfa_State_Look:
				inner.look_set_prefix_any += {state.look}
				append(&stack, state.next)
			case Nfa_State_Union:
				// Order doesn't matter here, since we're just dealing
				// with look-around sets. But if we do richer analysis
				// here that needs to care about preference order, then
				// this should be done in reverse.
				append(&stack, ..state.alternates)
			case Nfa_State_Binary_Union:
				append(&stack, state.alt2)
				append(&stack, state.alt1)
			case Nfa_State_Capture:
				append(&stack, state.next)
			}
		}
	}
	shrink(&inner.states)
	shrink(&inner.start_pattern)
	return NFA(support.arc_create(inner, inner_destroy, inner.allocator))
}

// Add the given state to this NFA after allocating a fresh identifier for it.
// The caller ensures that there are fewer than `STATE_ID_LIMIT` states.
//
// Takes ownership of `state`, whose memory must come from `inner.allocator`.
@(private)
inner_add :: proc(inner: ^Inner, state: Nfa_State) -> State_ID {
	state := state
	switch s in state {
	case Nfa_State_Look:
		inner.look_set_any += {s.look}
	case Nfa_State_Capture:
		inner.has_capture = true
	case Nfa_State_Byte_Range,
	     Sparse_Transitions,
	     Dense_Transitions,
	     Nfa_State_Union,
	     Nfa_State_Binary_Union,
	     Nfa_State_Fail,
	     Nfa_State_Match:
	}

	id := State_ID(len(inner.states))
	inner.memory_extra += nfa_state_memory_usage(&state)
	append(&inner.states, state)
	return id
}

// Set the starting state identifiers for this NFA.
//
// `start_anchored` and `start_unanchored` may be equivalent. When they
// are, then the NFA can only execute anchored searches. This might
// occur, for example, for patterns that are unconditionally anchored.
// e.g., `^foo`.
//
// `start_pattern` is copied.
@(private)
inner_set_starts :: proc(inner: ^Inner, start_anchored, start_unanchored: State_ID, start_pattern: []State_ID) {
	inner.start_anchored = start_anchored
	inner.start_unanchored = start_unanchored
	clear(&inner.start_pattern)
	append(&inner.start_pattern, ..start_pattern)
}

// Set the capturing groups for this NFA: for each pattern, the names of all its
// groups, nil for one without a name. The first group is the anonymous one of
// the whole match. The names are copied.
//
// This returns an error if a corresponding `Group_Info` could not be built,
// leaving the NFA's group info as it was.
@(private)
inner_set_captures :: proc(inner: ^Inner, captures: [][dynamic]Maybe(string)) -> (err: Group_Info_Error) {
	groups := make([][]Maybe(string), len(captures), context.temp_allocator)
	for x, i in captures {
		groups[i] = x[:]
	}
	gi := group_info_make(groups, inner.allocator) or_return
	group_info_destroy(&inner.group_info)
	inner.group_info = gi
	return nil
}

// Remap the transitions in every state of this NFA using the given map.
// The given map should be indexed according to state ID namespace used by
// the transitions of the states currently in this NFA.
//
// This is particularly useful to the NFA builder, since it is convenient
// to add NFA states in order to produce their final IDs. Then, after all
// of the intermediate "empty" states (unconditional epsilon transitions)
// have been removed from the builder's representation, we can re-map all
// of the transitions in the states already added to their final IDs.
@(private)
inner_remap :: proc(inner: ^Inner, old_to_new: []State_ID) {
	for &state in inner.states {
		nfa_state_remap(&state, old_to_new)
	}
	inner.start_anchored = old_to_new[inner.start_anchored]
	inner.start_unanchored = old_to_new[inner.start_unanchored]
	for &id in inner.start_pattern {
		id = old_to_new[id]
	}
}

// A state in an NFA.
//
// In theory, it can help to conceptualize an `NFA` as a graph consisting of
// `Nfa_State`s. Each state contains its complete set of outgoing transitions.
//
// In practice, it can help to conceptualize an `NFA` as a sequence of
// instructions for a virtual machine. Each state says what to do and where to
// go next.
//
// Strictly speaking, the practical interpretation is the most correct one,
// because of the `Nfa_State_Capture` state. Namely, a capture state always
// forwards execution to another state unconditionally. Its only purpose is to
// cause a side effect: the recording of the current input position at a
// particular location in memory. In this sense, an `NFA` has more power than a
// theoretical non-deterministic finite automaton.
//
// The variants own memory from their NFA's allocator: free a state that no NFA
// holds with `nfa_state_destroy`.
@(private)
Nfa_State :: union #no_nil {
	// A state with a single transition that can only be taken if the current
	// input symbol is in a particular range of bytes.
	Nfa_State_Byte_Range,
	// A state with possibly many transitions represented in a sparse fashion.
	// Transitions are non-overlapping and ordered lexicographically by input
	// range.
	//
	// In practice, this is used for encoding UTF-8 automata. Its presence is
	// primarily an optimization that avoids many additional unconditional
	// epsilon transitions (via `Nfa_State_Union` states), and thus
	// decreases the overhead of traversing the NFA. This can improve both
	// matching time and memory usage.
	Sparse_Transitions,
	// A dense representation of a state with multiple transitions.
	Dense_Transitions,
	// A conditional epsilon transition satisfied via some sort of
	// look-around. Look-around is limited to anchor and word boundary
	// assertions.
	//
	// Look-around states are meant to be evaluated while performing epsilon
	// closure (computing the set of states reachable from a particular state
	// via only epsilon transitions). If the current position in the haystack
	// satisfies the look-around assertion, then you're permitted to follow
	// that epsilon transition.
	Nfa_State_Look,
	// An alternation such that there exists an epsilon transition to all
	// states in `alternates`, where matches found via earlier transitions
	// are preferred over later transitions.
	Nfa_State_Union,
	// An alternation such that there exists precisely two unconditional
	// epsilon transitions, where matches found via `alt1` are preferred over
	// matches found via `alt2`.
	//
	// This state exists as a common special case of Union where there are
	// only two alternates. In this case, we don't need any allocations to
	// represent the state. This saves a bit of memory and also saves an
	// additional memory access when traversing the NFA.
	Nfa_State_Binary_Union,
	// An empty state that records a capture location.
	//
	// From the perspective of finite automata, this is precisely equivalent
	// to an unconditional epsilon transition, but serves the purpose of
	// instructing NFA simulations to record additional state when the finite
	// state machine passes through this epsilon transition.
	//
	// `slot` in this context refers to the specific capture group slot
	// offset that is being recorded. Each capturing group has two slots
	// corresponding to the start and end of the matching portion of that
	// group.
	//
	// The pattern ID and capture group index are also included in this state
	// in case they are useful. But mostly, all you'll need is `next` and
	// `slot`.
	Nfa_State_Capture,
	// A state that cannot be transitioned out of. This is useful for cases
	// where you want to prevent matching from occurring. For example, if your
	// regex parser permits empty character classes, then one could choose
	// a fail state to represent them. (An empty character class can be
	// thought of as an empty set. Since nothing is in an empty set, they can
	// never match anything.)
	Nfa_State_Fail,
	// A match state. There is at least one such occurrence of this state for
	// each regex that can match that is in this NFA.
	Nfa_State_Match,
}

@(private)
Nfa_State_Byte_Range :: struct {
	// The transition from this state to the next.
	trans: Nfa_Transition,
}

@(private)
Nfa_State_Look :: struct {
	// The look-around assertion that must be satisfied before moving
	// to `next`.
	look: Look,
	// The state to transition to if the look-around assertion is
	// satisfied.
	next: State_ID,
}

@(private)
Nfa_State_Union :: struct {
	// An ordered sequence of unconditional epsilon transitions to other
	// states. Transitions earlier in the sequence are preferred over
	// transitions later in the sequence.
	alternates: []State_ID, // Owned.
}

@(private)
Nfa_State_Binary_Union :: struct {
	// An unconditional epsilon transition to another NFA state. This
	// is preferred over `alt2`.
	alt1: State_ID,
	// An unconditional epsilon transition to another NFA state. Matches
	// reported via this transition should only be reported if no matches
	// were found by following `alt1`.
	alt2: State_ID,
}

@(private)
Nfa_State_Capture :: struct {
	// The state to transition to, unconditionally.
	next:        State_ID,
	// The pattern ID that this capture belongs to.
	pattern_id:  Pattern_ID,
	// The capture group index that this capture belongs to. Capture group
	// indices are local to each pattern. For example, when capturing
	// groups are enabled, every pattern has a capture group at index
	// `0`.
	group_index: Small_Index,
	// The slot index for this capture. Every capturing group has two
	// slots: one for the start haystack offset and one for the end
	// haystack offset. Unlike capture group indices, slot indices are
	// global across all patterns in this NFA. That is, each slot belongs
	// to a single pattern, but there is only one slot at index `i`.
	slot:        Small_Index,
}

@(private)
Nfa_State_Fail :: struct {}

@(private)
Nfa_State_Match :: struct {
	// The matching pattern ID.
	pattern_id: Pattern_ID,
}

// Returns the heap memory usage, in bytes, of this NFA state, as
// `COUNTED_SIZE_OF_INNER` says.
@(private = "file")
nfa_state_memory_usage :: proc(state: ^Nfa_State) -> int {
	switch s in state^ {
	case Nfa_State_Byte_Range,
	     Nfa_State_Look,
	     Nfa_State_Binary_Union,
	     Nfa_State_Capture,
	     Nfa_State_Match,
	     Nfa_State_Fail:
		return 0
	case Sparse_Transitions:
		return len(s.transitions) * COUNTED_SIZE_OF_TRANSITION
	case Dense_Transitions:
		return 256 * STATE_ID_SIZE
	case Nfa_State_Union:
		return len(s.alternates) * STATE_ID_SIZE
	}
	return 0
}

// Remap the transitions in this state using the given map, which is indexed by
// the old state IDs.
@(private = "file")
nfa_state_remap :: proc(state: ^Nfa_State, remap: []State_ID) {
	switch &s in state^ {
	case Nfa_State_Byte_Range:
		s.trans.next = remap[s.trans.next]
	case Sparse_Transitions:
		for &t in s.transitions {
			t.next = remap[t.next]
		}
	case Dense_Transitions:
		for &sid in s.transitions {
			sid = remap[sid]
		}
	case Nfa_State_Look:
		s.next = remap[s.next]
	case Nfa_State_Union:
		for &alt in s.alternates {
			alt = remap[alt]
		}
	case Nfa_State_Binary_Union:
		s.alt1 = remap[s.alt1]
		s.alt2 = remap[s.alt2]
	case Nfa_State_Capture:
		s.next = remap[s.next]
	case Nfa_State_Fail, Nfa_State_Match:
	}
}

// Whether both are the same variant with equal fields.
@(private)
nfa_state_equal :: proc(a, b: ^Nfa_State) -> bool {
	switch x in a^ {
	case Nfa_State_Byte_Range:
		y := b.(Nfa_State_Byte_Range) or_return
		return x == y
	case Sparse_Transitions:
		y := b.(Sparse_Transitions) or_return
		return slice.equal(x.transitions, y.transitions)
	case Dense_Transitions:
		y := b.(Dense_Transitions) or_return
		return slice.equal(x.transitions, y.transitions)
	case Nfa_State_Look:
		y := b.(Nfa_State_Look) or_return
		return x == y
	case Nfa_State_Union:
		y := b.(Nfa_State_Union) or_return
		return slice.equal(x.alternates, y.alternates)
	case Nfa_State_Binary_Union:
		y := b.(Nfa_State_Binary_Union) or_return
		return x == y
	case Nfa_State_Capture:
		y := b.(Nfa_State_Capture) or_return
		return x == y
	case Nfa_State_Fail:
		_, ok := b.(Nfa_State_Fail)
		return ok
	case Nfa_State_Match:
		y := b.(Nfa_State_Match) or_return
		return x == y
	}
	return false
}

// Frees the state's transitions or alternates, which came from `allocator`.
// Leaves a `Nfa_State_Fail`.
@(private)
nfa_state_destroy :: proc(state: ^Nfa_State, allocator: runtime.Allocator) {
	switch s in state^ {
	case Sparse_Transitions:
		delete(s.transitions, allocator)
	case Dense_Transitions:
		delete(s.transitions, allocator)
	case Nfa_State_Union:
		delete(s.alternates, allocator)
	case Nfa_State_Byte_Range,
	     Nfa_State_Look,
	     Nfa_State_Binary_Union,
	     Nfa_State_Capture,
	     Nfa_State_Fail,
	     Nfa_State_Match:
	}
	state^ = Nfa_State_Fail{}
}

// A sequence of transitions used to represent a sparse state.
//
// This is the primary representation of a `Sparse_Transitions` state.
// It corresponds to a sorted sequence of transitions with non-overlapping
// byte ranges. If the byte at the current position in the haystack matches
// one of the byte ranges, then the finite state machine should take the
// corresponding transition.
@(private)
Sparse_Transitions :: struct {
	// The sorted sequence of non-overlapping transitions.
	transitions: []Nfa_Transition, // Owned.
}

// Follows the transition whose byte range has the byte at the position `at` in
// `haystack`. There is at most one; `ok` is false if there is none or if `at`
// is outside the haystack.
@(private)
sparse_transitions_matches :: #force_inline proc(
	sparse: ^Sparse_Transitions,
	haystack: string,
	at: int,
) -> (
	next: State_ID,
	ok: bool,
) {
	if at < 0 || at >= len(haystack) {
		return
	}
	return sparse_transitions_matches_byte(sparse, haystack[at])
}

// Follows the transition whose byte range has `byte_`. There is at most one;
// `ok` is false if there is none.
@(private)
sparse_transitions_matches_byte :: #force_inline proc(
	sparse: ^Sparse_Transitions,
	byte_: u8,
) -> (
	next: State_ID,
	ok: bool,
) {
	for t in sparse.transitions {
		if t.start > byte_ {
			break
		}
		if nfa_transition_matches_byte(t, byte_) {
			return t.next, true
		}
	}
	return

	/*
	This is an alternative implementation that uses binary search. In
	some ad hoc experiments, like

	  regex-cli find match pikevm -b -p '\b\w+\b' non-ascii-file

	I could not observe any improvement, and in fact, things seemed to
	be a bit slower. I can see an improvement in at least one benchmark:

	  regex-cli find match pikevm -b -p '\pL{100}' all-codepoints-utf8

	Where total search time goes from 3.2s to 2.4s when using binary
	search.
	*/
}

// A sequence of transitions used to represent a dense state.
//
// It provides constant time matching: a byte in a haystack is an index.
// `Sparse_Transitions` has to look for the byte's range, but usually requires
// (much) less heap memory. The builder makes no dense states.
@(private)
Dense_Transitions :: struct {
	// A dense representation of this state's transitions on the heap. This
	// always has length 256.
	transitions: []State_ID, // Owned.
}

// Follows the transition for the byte at the position `at` in `haystack`. `ok`
// is false if it leads to `STATE_ID_ZERO` or if `at` is outside the haystack.
@(private)
dense_transitions_matches :: #force_inline proc(
	dense: ^Dense_Transitions,
	haystack: string,
	at: int,
) -> (
	next: State_ID,
	ok: bool,
) {
	if at < 0 || at >= len(haystack) {
		return
	}
	return dense_transitions_matches_byte(dense, haystack[at])
}

// Follows the transition for `byte_`. `ok` is false if it leads to
// `STATE_ID_ZERO`.
@(private)
dense_transitions_matches_byte :: #force_inline proc(
	dense: ^Dense_Transitions,
	byte_: u8,
) -> (
	next: State_ID,
	ok: bool,
) {
	next = dense.transitions[byte_]
	return next, next != STATE_ID_ZERO
}

// A single transition to another state.
//
// This transition may only be followed if the current byte in the haystack
// falls in the inclusive range of bytes specified.
@(private)
Nfa_Transition :: struct {
	// The inclusive start of the byte range.
	start: u8,
	// The inclusive end of the byte range.
	end:   u8,
	// The identifier of the state to transition to.
	next:  State_ID,
}

// Returns true if the position `at` in `haystack` falls in this
// transition's range of bytes.
//
// If `at >= len(haystack)`, then this returns `false`.
@(private)
nfa_transition_matches :: #force_inline proc(t: Nfa_Transition, haystack: string, at: int) -> bool {
	if at < 0 || at >= len(haystack) {
		return false
	}
	return nfa_transition_matches_byte(t, haystack[at])
}

// Returns true if the given byte falls in this transition's range of
// bytes.
@(private)
nfa_transition_matches_byte :: #force_inline proc(t: Nfa_Transition, byte_: u8) -> bool {
	return t.start <= byte_ && byte_ <= t.end
}
