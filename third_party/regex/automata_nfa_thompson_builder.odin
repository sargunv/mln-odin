package mln_third_party_regex

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"

// An intermediate NFA state used during construction.
//
// During construction of an NFA, it is often convenient to work with states
// that are amenable to mutation and otherwise carry more information than we
// need once an NFA has been built. `thompson_builder_build` converts these
// states to `Nfa_State`s. The conversion results in a simpler representation,
// and entire classes of states are completely removed (such as
// `Builder_State_Empty`).
//
// The variants with `[dynamic]` fields own memory from their builder's
// allocator.
@(private)
Builder_State :: union #no_nil {
	// An empty state whose only purpose is to forward the automaton to
	// another state via an unconditional epsilon transition.
	//
	// Unconditional epsilon transitions are quite useful during the
	// construction of an NFA, as they permit the insertion of no-op
	// placeholders that make it easier to compose NFA sub-graphs. When
	// the Thompson NFA builder produces a final NFA, all unconditional
	// epsilon transitions are removed, and state identifiers are remapped
	// accordingly.
	Builder_State_Empty,
	// A state that only transitions to another state if the current input
	// byte is in a particular range of bytes.
	Builder_State_Byte_Range,
	// A state with possibly many transitions, represented in a sparse fashion.
	// Transitions must be ordered lexicographically by input range and be
	// non-overlapping. As such, this may only be used when every transition has
	// equal priority. (In practice, this is only used for encoding large UTF-8
	// automata.) In contrast, a `Builder_State_Union` has each alternate in
	// order of priority. Priority is used to implement greedy matching and also
	// alternations themselves, e.g., `abc|a` where `abc` has priority over `a`.
	//
	// A union could represent everything that this state is used for, but with
	// more epsilon transitions than is necessary in the special case of
	// character classes.
	Builder_State_Sparse,
	// A conditional epsilon transition satisfied via some sort of
	// look-around.
	Builder_State_Look,
	// An empty state that records the start of a capture location. This is an
	// unconditional epsilon transition like `Builder_State_Empty`, except it
	// can be used to record position information for a capture group when using
	// the NFA for search.
	Builder_State_Capture_Start,
	// An empty state that records the end of a capture location, as
	// `Builder_State_Capture_Start` does its start.
	Builder_State_Capture_End,
	// An alternation such that there exists an epsilon transition to all
	// states in `alternates`, where matches found via earlier transitions
	// are preferred over later transitions.
	Builder_State_Union,
	// An alternation such that there exists an epsilon transition to all states
	// in `alternates`, where matches found via later transitions are preferred
	// over earlier transitions.
	//
	// This state makes it easy to construct non-greedy combinations of NFA
	// states: adding a state to the end of `alternates` takes amortized
	// constant time, where a `Builder_State_Union` would have to prepend it. At
	// the end of compilation, both become one union state, for which this one's
	// epsilon transitions are reversed.
	Builder_State_Union_Reverse,
	// A state that cannot be transitioned out of. This is useful for cases
	// where you want to prevent matching from occurring. For example, if your
	// regex parser permits empty character classes, then one could choose a
	// fail state to represent it.
	Builder_State_Fail,
	// A match state. There is at most one such occurrence of this state in
	// an NFA for each pattern compiled into the NFA. At time of writing, a
	// match state is always produced for every pattern given, but in theory,
	// if a pattern can never lead to a match, then the match state could be
	// omitted.
	//
	// `pattern_id` refers to the ID of the pattern itself, which corresponds
	// to the pattern's index (starting at 0).
	Builder_State_Match,
}

@(private)
Builder_State_Empty :: struct {
	// The next state that this state should transition to.
	next: State_ID,
}

@(private)
Builder_State_Byte_Range :: struct {
	trans: Nfa_Transition,
}

@(private)
Builder_State_Sparse :: struct {
	transitions: [dynamic]Nfa_Transition, // Owned.
}

@(private)
Builder_State_Look :: struct {
	look: Look,
	next: State_ID,
}

@(private)
Builder_State_Capture_Start :: struct {
	// The ID of the pattern that this capture was defined.
	pattern_id:  Pattern_ID,
	// The index of the group in its pattern.
	group_index: Small_Index,
	// The next state that this state should transition to.
	next:        State_ID,
}

@(private)
Builder_State_Capture_End :: struct {
	// The ID of the pattern that this capture was defined.
	pattern_id:  Pattern_ID,
	// The index of the group in its pattern.
	group_index: Small_Index,
	// The next state that this state should transition to.
	next:        State_ID,
}

@(private)
Builder_State_Union :: struct {
	alternates: [dynamic]State_ID, // Owned.
}

@(private)
Builder_State_Union_Reverse :: struct {
	alternates: [dynamic]State_ID, // Owned.
}

@(private)
Builder_State_Fail :: struct {}

@(private)
Builder_State_Match :: struct {
	pattern_id: Pattern_ID,
}

// See `COUNTED_SIZE_OF_INNER`.
@(private)
COUNTED_SIZE_OF_BUILDER_STATE :: 32

// If this state is an unconditional epsilon transition, then this returns
// the target of the transition.
@(private = "file")
builder_state_goto :: proc(state: ^Builder_State) -> (next: State_ID, ok: bool) {
	switch s in state^ {
	case Builder_State_Empty:
		return s.next, true
	case Builder_State_Union:
		if len(s.alternates) == 1 {
			return s.alternates[0], true
		}
	case Builder_State_Union_Reverse:
		if len(s.alternates) == 1 {
			return s.alternates[0], true
		}
	case Builder_State_Byte_Range,
	     Builder_State_Sparse,
	     Builder_State_Look,
	     Builder_State_Capture_Start,
	     Builder_State_Capture_End,
	     Builder_State_Fail,
	     Builder_State_Match:
	}
	return
}

// Returns the heap memory usage, in bytes, of this state, as
// `COUNTED_SIZE_OF_INNER` says.
@(private = "file")
builder_state_memory_usage :: proc(state: ^Builder_State) -> int {
	switch s in state^ {
	case Builder_State_Empty,
	     Builder_State_Byte_Range,
	     Builder_State_Look,
	     Builder_State_Capture_Start,
	     Builder_State_Capture_End,
	     Builder_State_Fail,
	     Builder_State_Match:
		return 0
	case Builder_State_Sparse:
		return len(s.transitions) * COUNTED_SIZE_OF_TRANSITION
	case Builder_State_Union:
		return len(s.alternates) * STATE_ID_SIZE
	case Builder_State_Union_Reverse:
		return len(s.alternates) * STATE_ID_SIZE
	}
	return 0
}

// Frees the state's transitions or alternates. Leaves a `Builder_State_Fail`.
@(private)
builder_state_destroy :: proc(state: ^Builder_State) {
	switch s in state^ {
	case Builder_State_Sparse:
		delete(s.transitions)
	case Builder_State_Union:
		delete(s.alternates)
	case Builder_State_Union_Reverse:
		delete(s.alternates)
	case Builder_State_Empty,
	     Builder_State_Byte_Range,
	     Builder_State_Look,
	     Builder_State_Capture_Start,
	     Builder_State_Capture_End,
	     Builder_State_Fail,
	     Builder_State_Match:
	}
	state^ = Builder_State_Fail{}
}

// An abstraction for building Thompson NFAs by hand. `Compiler` uses it to
// translate a regex's high-level intermediate representation into an `NFA`.
//
// The primary function of this builder is to abstract away the internal
// representation of an NFA and make it difficult to produce NFAs that are
// internally invalid or inconsistent. It also provides "empty" states,
// unconditional epsilon transitions that `Nfa_State` doesn't have, because they
// make the code for constructing a Thompson NFA logically simpler.
//
// A wrong sequence of calls returns a `Thompson_Error_Build_Error_Kind_Misuse`;
// the other errors occur when things get too big, for the identifier space or
// for the limit of `thompson_builder_set_size_limit`.
//
// Each pattern added to an NFA is a pair of `thompson_builder_start_pattern`
// and `thompson_builder_finish_pattern` calls, with calls in between that add
// the states of that pattern. States other than captures may also be added
// outside such a pair. Every `thompson_builder_add_*` proc adds a single state,
// and `thompson_builder_patch` then sets, or for a union adds, a transition
// from one state to the next.
//
// Make a builder with `thompson_builder_make`; its look matcher is not the zero
// value. Free it with `thompson_builder_destroy`.
@(private)
Thompson_Builder :: struct {
	// The ID of the pattern that we're currently building, set by
	// `thompson_builder_start_pattern` and unset by
	// `thompson_builder_finish_pattern`.
	pattern_id:    Maybe(Pattern_ID),
	// A sequence of intermediate NFA states. Once a state is added to this
	// sequence, it is assigned a state ID equivalent to its index. Once a
	// state is added, it is still expected to be mutated, e.g., to set its
	// transition to a state that didn't exist at the time it was added.
	states:        [dynamic]Builder_State, // Owned, the states' memory too.
	// The starting states for each individual pattern, by pattern ID. Starting
	// at any of these states will result in only an anchored search for the
	// corresponding pattern. When the NFA contains a single regex, then
	// `start_pattern[0]` and `start_anchored` are always equivalent.
	start_pattern: [dynamic]State_ID, // Owned.
	// The names of the capture groups, by pattern ID and then by the group's
	// index in its pattern, nil where a group has none. The first capture group
	// for each pattern is always unnamed.
	captures:      [dynamic][dynamic]Maybe(string), // Owned, the names too.
	// The combined heap memory of the states in `states`, without the size of
	// the states themselves.
	memory_states: int,
	// Whether this NFA only matches UTF-8 and whether regex engines using
	// this NFA for searching should filter out empty matches that split a
	// codepoint. The first is a promise of whoever adds the states and isn't
	// checked; the NFA's graph cannot say the second. Set it when haystacks
	// are valid UTF-8, unless the NFA has no empty matches.
	utf8:          bool,
	// Whether this NFA should be matched in reverse, by moving backwards
	// through a haystack.
	reverse:       bool,
	// The matcher to use for look-around assertions. It has, for example, the
	// line terminator of `(?m:^)` and `(?m:$)`.
	look_matcher:  Look_Matcher,
	// A size limit to respect when building an NFA. If the total heap memory
	// of the intermediate NFA states exceeds (or would exceed) this amount,
	// then an error is returned.
	size_limit:    Maybe(int),
	allocator:     runtime.Allocator,
}

// An empty builder. Its memory comes from `allocator`; free it with
// `thompson_builder_destroy`.
@(private)
thompson_builder_make :: proc(allocator := context.allocator) -> Thompson_Builder {
	return {
		states = make([dynamic]Builder_State, allocator),
		start_pattern = make([dynamic]State_ID, allocator),
		captures = make([dynamic][dynamic]Maybe(string), allocator),
		look_matcher = LOOK_MATCHER_DEFAULT,
		allocator = allocator,
	}
}

// Clear this builder.
//
// Clearing removes all state associated with building an NFA, but does
// not reset configuration (such as size limits and whether the NFA
// should only match UTF-8). After clearing, the builder can be reused to
// assemble an entirely new NFA.
@(private)
thompson_builder_clear :: proc(b: ^Thompson_Builder) {
	b.pattern_id = nil
	support.destroy_all(b.states[:], builder_state_destroy)
	clear(&b.states)
	clear(&b.start_pattern)
	thompson_builder_clear_captures(b)
	b.memory_states = 0
}

// Removes all capture groups and frees their names.
@(private = "file")
thompson_builder_clear_captures :: proc(b: ^Thompson_Builder) {
	for &names in b.captures {
		for name in names {
			if s, ok := name.?; ok {
				delete(s, b.allocator)
			}
		}
		delete(names)
	}
	clear(&b.captures)
}

// An entry of `empties` in `thompson_builder_build`: an empty state and the
// state it points to.
@(private = "file")
Thompson_Builder_Empty :: struct {
	from: State_ID,
	to:   State_ID,
}

// Assemble an `NFA` from the states added so far.
//
// After building an NFA, more states may be added and `thompson_builder_build`
// may be called again. To reuse a builder to produce an entirely new NFA from
// scratch, call `thompson_builder_clear` first.
//
// `start_anchored` refers to the ID of the starting state that anchored
// searches should use: searches whose matches are limited to the starting
// position of the search.
//
// `start_unanchored` refers to the ID of the starting state that unanchored
// searches should use. This permits searches to report matches that start after
// the beginning of the search. In cases where unanchored searches are not
// supported, the unanchored starting state ID must be the same as the anchored
// starting state ID.
//
// The NFA allocates from the builder's allocator.
//
// It is an error if the capturing groups added to this builder violate any of
// the invariants documented on `Group_Info`, if a pattern was started and not
// finished, or if a capture state has no group.
@(private)
thompson_builder_build :: proc(
	b: ^Thompson_Builder,
	start_anchored: State_ID,
	start_unanchored: State_ID,
) -> (
	nfa_: NFA,
	err: Thompson_Error_Build_Error,
) {
	if b.pattern_id != nil {
		return {}, thompson_error_build_error_misuse("must call 'finish_pattern' first")
	}

	nfa := inner_default(b.allocator)
	defer inner_destroy(&nfa)
	nfa.utf8 = b.utf8
	nfa.reverse = b.reverse
	nfa.look_matcher = b.look_matcher
	// A set of compiler internal state IDs that correspond to states
	// that are exclusively epsilon transitions, i.e., goto instructions,
	// combined with the state that they point to. This is used to
	// record said states while transforming the compiler's internal NFA
	// representation to the external form.
	empties := make([dynamic]Thompson_Builder_Empty, b.allocator)
	defer delete(empties)
	// A map used to re-map state IDs when translating this builder's
	// internal NFA state representation to the final NFA representation.
	remap := make([]State_ID, len(b.states), b.allocator)
	defer delete(remap, b.allocator)

	inner_set_starts(&nfa, start_anchored, start_unanchored, b.start_pattern[:])
	if gi_err := inner_set_captures(&nfa, b.captures[:]); gi_err != nil {
		return {}, thompson_error_build_error_make(gi_err)
	}
	// The idea here is to convert our intermediate states to their final
	// form. The only real complexity here is the process of converting
	// transitions, which are expressed in terms of state IDs. The new
	// set of states will be smaller because of partial epsilon removal,
	// so the state IDs will not be the same.
	for &state, i in b.states {
		sid := State_ID(i)
		switch s in state {
		case Builder_State_Empty:
			// Since we're removing empty states, we need to handle
			// them later since we don't yet know which new state this
			// empty state will be mapped to.
			append(&empties, Thompson_Builder_Empty{sid, s.next})
		case Builder_State_Byte_Range:
			remap[sid] = inner_add(&nfa, Nfa_State_Byte_Range{trans = s.trans})
		case Builder_State_Sparse:
			switch len(s.transitions) {
			case 0:
				remap[sid] = inner_add(&nfa, Nfa_State_Fail{})
			case 1:
				remap[sid] = inner_add(&nfa, Nfa_State_Byte_Range{trans = s.transitions[0]})
			case:
				transitions := slice.clone(s.transitions[:], b.allocator)
				remap[sid] = inner_add(&nfa, Sparse_Transitions{transitions = transitions})
			}
		case Builder_State_Look:
			remap[sid] = inner_add(&nfa, Nfa_State_Look{look = s.look, next = s.next})
		case Builder_State_Capture_Start:
			// We can't remove this empty state because of the side
			// effect of capturing an offset for this capture slot.
			slot0, slot_ok := group_info_slot(nfa.group_info, s.pattern_id, int(s.group_index))
			if !slot_ok {
				return {}, thompson_error_build_error_misuse("invalid capture index")
			}
			slot, slot_err := small_index_make(slot0)
			if slot_err != nil {
				return {}, thompson_error_build_error_misuse("a small enough slot")
			}
			remap[sid] = inner_add(
				&nfa,
				Nfa_State_Capture{next = s.next, pattern_id = s.pattern_id, group_index = s.group_index, slot = slot},
			)
		case Builder_State_Capture_End:
			// We can't remove this empty state because of the side
			// effect of capturing an offset for this capture slot.
			// Also, this always succeeds because we check that all
			// slot indices are valid for all capture indices when they
			// are initially added.
			slot0, slot_ok := group_info_slot(nfa.group_info, s.pattern_id, int(s.group_index))
			if !slot_ok {
				return {}, thompson_error_build_error_misuse("invalid capture index")
			}
			slot, slot_err := small_index_make(slot0 + 1)
			if slot_err != nil {
				return {}, thompson_error_build_error_misuse("a small enough slot")
			}
			remap[sid] = inner_add(
				&nfa,
				Nfa_State_Capture{next = s.next, pattern_id = s.pattern_id, group_index = s.group_index, slot = slot},
			)
		case Builder_State_Union:
			switch len(s.alternates) {
			case 0:
				remap[sid] = inner_add(&nfa, Nfa_State_Fail{})
			case 1:
				append(&empties, Thompson_Builder_Empty{sid, s.alternates[0]})
				remap[sid] = s.alternates[0]
			case 2:
				remap[sid] = inner_add(&nfa, Nfa_State_Binary_Union{alt1 = s.alternates[0], alt2 = s.alternates[1]})
			case:
				alternates := slice.clone(s.alternates[:], b.allocator)
				remap[sid] = inner_add(&nfa, Nfa_State_Union{alternates = alternates})
			}
		case Builder_State_Union_Reverse:
			switch len(s.alternates) {
			case 0:
				remap[sid] = inner_add(&nfa, Nfa_State_Fail{})
			case 1:
				append(&empties, Thompson_Builder_Empty{sid, s.alternates[0]})
				remap[sid] = s.alternates[0]
			case 2:
				remap[sid] = inner_add(&nfa, Nfa_State_Binary_Union{alt1 = s.alternates[1], alt2 = s.alternates[0]})
			case:
				alternates := slice.clone(s.alternates[:], b.allocator)
				slice.reverse(alternates)
				remap[sid] = inner_add(&nfa, Nfa_State_Union{alternates = alternates})
			}
		case Builder_State_Fail:
			remap[sid] = inner_add(&nfa, Nfa_State_Fail{})
		case Builder_State_Match:
			remap[sid] = inner_add(&nfa, Nfa_State_Match{pattern_id = s.pattern_id})
		}
	}
	// Some of the new states still point to empty state IDs, so we need to
	// follow each of them and remap the empty state IDs to their non-empty
	// state IDs.
	//
	// We also keep track of which states we've already mapped. This helps
	// avoid quadratic behavior in a long chain of empty states. For
	// example, in 'a{0}{50000}'.
	remapped := make([]bool, len(b.states), b.allocator)
	defer delete(remapped, b.allocator)
	for empty in empties {
		empty_id, empty_next := empty.from, empty.to
		if remapped[empty_id] {
			continue
		}
		// empty states can point to other empty states, forming a chain.
		// So we must follow the chain until the end, which must end at
		// a non-empty state, and therefore, a state that is correctly
		// remapped. We are guaranteed to terminate because our compiler
		// never builds a loop among only empty states.
		new_next := empty_next
		for {
			new_next = builder_state_goto(&b.states[new_next]) or_break
		}
		remap[empty_id] = remap[new_next]
		remapped[empty_id] = true

		// Now that we've remapped the main 'empty_id' above, we re-follow
		// the chain from above and remap every empty state we found along
		// the way to our ultimate non-empty target. We are careful to set
		// 'remapped' to true for each such state. We thus will not need
		// to re-compute this chain for any subsequent empty states in
		// 'empties' that are part of this chain.
		next2 := empty_next
		for {
			next := builder_state_goto(&b.states[next2]) or_break
			remap[next2] = remap[new_next]
			remapped[next2] = true
			next2 = next
		}
	}
	// Finally remap all of the state IDs.
	inner_remap(&nfa, remap)
	final_nfa := inner_into_nfa(nfa)
	// `inner_into_nfa` took the states: the deferred destroy frees nothing.
	nfa = {}
	return final_nfa, nil
}

// Start the assembly of a pattern in this NFA.
//
// Upon success, this returns the identifier for the new pattern. Identifiers
// start at `0` and are incremented by 1 for each new pattern.
//
// It is necessary to call this routine before adding capturing states.
// Otherwise, any other NFA state may be added before starting a pattern.
//
// It is an error if the pattern identifier space is exhausted or if another
// pattern is being assembled, i.e., `thompson_builder_finish_pattern` was not
// called.
@(private)
thompson_builder_start_pattern :: proc(b: ^Thompson_Builder) -> (pid: Pattern_ID, err: Thompson_Error_Build_Error) {
	if b.pattern_id != nil {
		return 0, thompson_error_build_error_misuse("must call 'finish_pattern' first")
	}

	proposed := len(b.start_pattern)
	new_pid, pid_err := pattern_id_make(proposed)
	if pid_err != nil {
		return 0, thompson_error_build_error_too_many_patterns(proposed)
	}
	b.pattern_id = new_pid
	// This gets filled in when 'finish_pattern' is called.
	append(&b.start_pattern, STATE_ID_ZERO)
	return new_pid, nil
}

// Finish the assembly of a pattern in this NFA, which starts at `start_id`, and
// return its identifier, the one that the corresponding
// `thompson_builder_start_pattern` call returned.
//
// Pairs of these calls cannot be interleaved or nested. Without a pattern to
// finish, this returns a misuse error. It otherwise never fails.
@(private)
thompson_builder_finish_pattern :: proc(
	b: ^Thompson_Builder,
	start_id: State_ID,
) -> (
	pid: Pattern_ID,
	err: Thompson_Error_Build_Error,
) {
	pid = thompson_builder_current_pattern_id(b) or_return
	b.start_pattern[pid] = start_id
	b.pattern_id = nil
	return pid, nil
}

// Returns the pattern identifier of the current pattern, or a misuse error if
// there is none: this must be called between `thompson_builder_start_pattern`
// and `thompson_builder_finish_pattern`.
@(private)
thompson_builder_current_pattern_id :: proc(
	b: ^Thompson_Builder,
) -> (
	pid: Pattern_ID,
	err: Thompson_Error_Build_Error,
) {
	current, ok := b.pattern_id.?
	if !ok {
		return 0, thompson_error_build_error_misuse("must call 'start_pattern' first")
	}
	return current, nil
}

// Add an "empty" NFA state.
//
// An "empty" NFA state is a state with a single unconditional epsilon
// transition to another NFA state. Such empty states are removed before
// building the final `NFA` (which has no such "empty" states), but they can be
// quite useful in the construction process of an NFA.
//
// This and the other procs that add a state return an error if the state
// identifier space is exhausted, or if the configured heap size limit has been
// exceeded.
@(private)
thompson_builder_add_empty :: proc(b: ^Thompson_Builder) -> (State_ID, Thompson_Error_Build_Error) {
	return thompson_builder_add(b, Builder_State_Empty{next = STATE_ID_ZERO})
}

// Add a "union" NFA state.
//
// A "union" NFA state contains zero or more unconditional epsilon transitions
// to other NFA states. The order of these transitions reflects a priority order
// where earlier transitions are preferred over later transitions.
//
// Callers may provide an empty set of alternates to this method call, and then
// later add transitions via `thompson_builder_patch`. At final build time, a
// "union" state with no alternates is converted to a "fail" state, and a
// "union" state with exactly one alternate is treated as if it were an "empty"
// state.
//
// Takes ownership of `alternates`, which must come from the builder's allocator
// (a nil `alternates` takes it).
@(private)
thompson_builder_add_union :: proc(
	b: ^Thompson_Builder,
	alternates: [dynamic]State_ID,
) -> (
	sid: State_ID,
	err: Thompson_Error_Build_Error,
) {
	alternates := alternates
	if alternates.allocator.procedure == nil {
		alternates.allocator = b.allocator
	}
	return thompson_builder_add(b, Builder_State_Union{alternates = alternates})
}

// Add a "reverse union" NFA state: like `thompson_builder_add_union`, but with
// later transitions preferred over earlier ones. This is useful, for example,
// for implementing non-greedy repetition operators.
//
// Takes ownership of `alternates`, which must come from the builder's allocator
// (a nil `alternates` takes it).
@(private)
thompson_builder_add_union_reverse :: proc(
	b: ^Thompson_Builder,
	alternates: [dynamic]State_ID,
) -> (
	sid: State_ID,
	err: Thompson_Error_Build_Error,
) {
	alternates := alternates
	if alternates.allocator.procedure == nil {
		alternates.allocator = b.allocator
	}
	return thompson_builder_add(b, Builder_State_Union_Reverse{alternates = alternates})
}

// Add a "range" NFA state.
//
// A "range" NFA state is a state with one outgoing transition to another state,
// where that transition may only be followed if the current input byte falls
// between a range of bytes given.
@(private)
thompson_builder_add_range :: proc(
	b: ^Thompson_Builder,
	trans: Nfa_Transition,
) -> (
	State_ID,
	Thompson_Error_Build_Error,
) {
	return thompson_builder_add(b, Builder_State_Byte_Range{trans = trans})
}

// Add a "sparse" NFA state.
//
// A "sparse" NFA state contains zero or more outgoing transitions, where the
// transition to be followed (if any) is chosen based on whether the current
// input byte falls in the range of one such transition. The transitions given
// *must* be non-overlapping and in ascending order, which is not checked. (A
// "sparse" state with no transitions is equivalent to a "fail" state.)
//
// A "sparse" state is like adding a "union" state and pointing it at a bunch of
// "range" states, except that the different alternates have equal priority.
//
// Note that a "sparse" state is the only state that cannot be patched, since
// `thompson_builder_patch` has no way to say which of its transitions to
// change. All outgoing transitions for this state must be given here.
//
// Takes ownership of `transitions`, which must come from the builder's
// allocator (a nil `transitions` takes it).
@(private)
thompson_builder_add_sparse :: proc(
	b: ^Thompson_Builder,
	transitions: [dynamic]Nfa_Transition,
) -> (
	sid: State_ID,
	err: Thompson_Error_Build_Error,
) {
	transitions := transitions
	if transitions.allocator.procedure == nil {
		transitions.allocator = b.allocator
	}
	return thompson_builder_add(b, Builder_State_Sparse{transitions = transitions})
}

// Add a "look" NFA state.
//
// A "look" NFA state corresponds to a state with exactly one *conditional*
// epsilon transition to another NFA state. Namely, it represents one of a small
// set of simplistic look-around operators.
//
// Callers may provide a "dummy" state ID (typically `STATE_ID_ZERO`), and then
// change it later with `thompson_builder_patch`.
@(private)
thompson_builder_add_look :: proc(
	b: ^Thompson_Builder,
	next: State_ID,
	look: Look,
) -> (
	sid: State_ID,
	err: Thompson_Error_Build_Error,
) {
	return thompson_builder_add(b, Builder_State_Look{look = look, next = next})
}

// Add a "start capture" NFA state.
//
// A "start capture" NFA state corresponds to a state with exactly one outgoing
// unconditional epsilon transition to another state. Unlike "empty" states, it
// also carries with it an instruction for saving the current position of input
// to a particular location in memory. The Pike VM uses this information to
// report the match locations of capturing groups in a regex pattern.
//
// If the corresponding capturing group has a name, then callers should include
// it here; the builder copies it.
//
// Callers may provide a "dummy" state ID (typically `STATE_ID_ZERO`), and then
// change it later with `thompson_builder_patch`.
//
// Note that unlike patterns, capturing start and end states may be interleaved.
// Indeed, it is typical for many "start capture" NFA states to appear before
// the first "end capture" state.
//
// This also returns an error if `group_index` is too big, and a misuse error
// outside a pattern. Groups that break the rules of `Group_Info`, for example
// two in one pattern with the same name, are reported only by
// `thompson_builder_build`.
@(private)
thompson_builder_add_capture_start :: proc(
	b: ^Thompson_Builder,
	next: State_ID,
	group_index: u32,
	name: Maybe(string),
) -> (
	sid: State_ID,
	err: Thompson_Error_Build_Error,
) {
	pid := thompson_builder_current_pattern_id(b) or_return
	group_index_, index_err := small_index_make(int(group_index))
	if index_err != nil {
		return 0, thompson_error_build_error_invalid_capture_index(group_index)
	}
	// Make sure we have space for the name of the group in this pattern.
	for len(b.captures) <= int(pid) {
		append(&b.captures, make([dynamic]Maybe(string), b.allocator))
	}
	// Otherwise, we are adding a duplicate capture group. This is somewhat
	// weird, but permissible because the capture group itself can be repeated
	// in the syntax. For example, '([a-z]){4}' will produce 4 capture groups.
	// In practice, only the last will be set at search time when a match
	// occurs. For duplicates, we don't need to push anything other than a
	// capture state.
	if int(group_index_) >= len(b.captures[pid]) {
		// For discontiguous indices, push placeholders for earlier capture
		// groups that weren't explicitly added.
		for len(b.captures[pid]) < int(group_index_) {
			append(&b.captures[pid], nil)
		}
		owned: Maybe(string)
		if s, ok := name.?; ok {
			owned = strings.clone(s, b.allocator)
		}
		append(&b.captures[pid], owned)
	}
	return thompson_builder_add(
		b,
		Builder_State_Capture_Start{pattern_id = pid, group_index = group_index_, next = next},
	)
}

// Add an "end capture" NFA state: the counterpart of
// `thompson_builder_add_capture_start`, with the same rules and errors.
@(private)
thompson_builder_add_capture_end :: proc(
	b: ^Thompson_Builder,
	next: State_ID,
	group_index: u32,
) -> (
	sid: State_ID,
	err: Thompson_Error_Build_Error,
) {
	pid := thompson_builder_current_pattern_id(b) or_return
	group_index_, index_err := small_index_make(int(group_index))
	if index_err != nil {
		return 0, thompson_error_build_error_invalid_capture_index(group_index)
	}
	return thompson_builder_add(
		b,
		Builder_State_Capture_End{pattern_id = pid, group_index = group_index_, next = next},
	)
}

// Adds a "fail" NFA state.
//
// A "fail" state is simply a state that has no outgoing transitions. It acts as
// a way to cause a search to stop without reporting a match. For example, one
// way to represent an NFA with zero patterns is with a single "fail" state.
@(private)
thompson_builder_add_fail :: proc(b: ^Thompson_Builder) -> (State_ID, Thompson_Error_Build_Error) {
	return thompson_builder_add(b, Builder_State_Fail{})
}

// Adds a "match" NFA state.
//
// A "match" state has no outgoing transitions (just like a "fail" state), but
// it has special significance in that if a search enters this state, then a
// match has been found. The match state that is added automatically has the
// current pattern ID associated with it. This is used to report the matching
// pattern ID at search time.
//
// Outside a pattern this returns a misuse error.
@(private)
thompson_builder_add_match :: proc(b: ^Thompson_Builder) -> (sid: State_ID, err: Thompson_Error_Build_Error) {
	pattern_id := thompson_builder_current_pattern_id(b) or_return
	return thompson_builder_add(b, Builder_State_Match{pattern_id = pattern_id})
}

// The common implementation of "add a state." It handles the common
// error cases of state ID exhausting (by owning state ID allocation) and
// whether the size limit has been exceeded.
//
// Takes ownership of `state`, also when it fails.
@(private = "file")
thompson_builder_add :: proc(
	b: ^Thompson_Builder,
	state: Builder_State,
) -> (
	sid: State_ID,
	err: Thompson_Error_Build_Error,
) {
	state := state
	id, id_err := state_id_make(len(b.states))
	if id_err != nil {
		builder_state_destroy(&state)
		return 0, thompson_error_build_error_too_many_states(len(b.states))
	}
	b.memory_states += builder_state_memory_usage(&state)
	append(&b.states, state)
	thompson_builder_check_size_limit(b) or_return
	return id, nil
}

// Add a transition from one state to another.
//
// This routine is called "patch" since it is very common to add the states you
// want, typically with "dummy" state ID transitions, and then "patch" in the
// real state IDs later. This is because you don't always know all of the
// necessary state IDs to add because they might not exist yet.
//
// A union state gets a further alternate; "fail" and "match" states have no
// transition and stay as they are.
//
// This may error if patching leads to an increase in heap usage beyond the
// configured size limit, which only a union can cause. It returns a misuse
// error if `from` is a "sparse" state.
@(private)
thompson_builder_patch :: proc(b: ^Thompson_Builder, from, to: State_ID) -> Thompson_Error_Build_Error {
	old_memory_states := b.memory_states
	switch &s in b.states[from] {
	case Builder_State_Empty:
		s.next = to
	case Builder_State_Byte_Range:
		s.trans.next = to
	case Builder_State_Sparse:
		return thompson_error_build_error_misuse("cannot patch from a sparse NFA state")
	case Builder_State_Look:
		s.next = to
	case Builder_State_Union:
		append(&s.alternates, to)
		b.memory_states += STATE_ID_SIZE
	case Builder_State_Union_Reverse:
		append(&s.alternates, to)
		b.memory_states += STATE_ID_SIZE
	case Builder_State_Capture_Start:
		s.next = to
	case Builder_State_Capture_End:
		s.next = to
	case Builder_State_Fail, Builder_State_Match:
	}
	if old_memory_states != b.memory_states {
		thompson_builder_check_size_limit(b) or_return
	}
	return nil
}

// Set the size limit on this builder.
//
// Setting the size limit will also check whether the NFA built so far
// fits within the given size limit. If it doesn't, then an error is
// returned.
//
// By default, there is no configured size limit.
@(private)
thompson_builder_set_size_limit :: proc(b: ^Thompson_Builder, limit: Maybe(int)) -> Thompson_Error_Build_Error {
	b.size_limit = limit
	return thompson_builder_check_size_limit(b)
}

// Returns the heap memory usage, in bytes, used by the NFA states added so far,
// as `COUNTED_SIZE_OF_INNER` says.
//
// Note that this is an approximation of how big the final NFA will be. In
// practice, the final NFA will likely be a bit smaller because of its simpler
// state representation.
@(private)
thompson_builder_memory_usage :: proc(b: ^Thompson_Builder) -> int {
	return len(b.states) * COUNTED_SIZE_OF_BUILDER_STATE + b.memory_states
}

@(private = "file")
thompson_builder_check_size_limit :: proc(b: ^Thompson_Builder) -> Thompson_Error_Build_Error {
	if limit, ok := b.size_limit.?; ok && thompson_builder_memory_usage(b) > limit {
		return thompson_error_build_error_exceeded_size_limit(limit)
	}
	return nil
}

// Frees the builder with its states and capture names.
@(private)
thompson_builder_destroy :: proc(b: ^Thompson_Builder) {
	thompson_builder_clear(b)
	delete(b.states)
	delete(b.start_pattern)
	delete(b.captures)
	b^ = {}
}
