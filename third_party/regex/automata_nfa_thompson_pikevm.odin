package mln_third_party_regex

import "base:runtime"

// The configuration of a `Pikevm_Pike_VM`. The zero value is the default
// configuration.
@(private)
Pikevm_Config :: struct {
	// The match semantics. By default `.Leftmost_First`, those of Perl-like
	// regex engines: when several patterns match at the same leftmost
	// position, the one that appears first in the concrete syntax is chosen.
	// `.All` visits every possible match, which is of use for overlapping
	// searches; the leftmost searches depend on `.Leftmost_First`, which also
	// makes non-greedy matches possible.
	match_kind: Maybe(Match_Kind),
}

// Returns the match semantics set in this configuration.
@(private)
pikevm_config_get_match_kind :: proc "contextless" (c_: Pikevm_Config) -> Match_Kind {
	return c_.match_kind.? or_else .Leftmost_First
}

// A virtual machine for executing regex searches with capturing groups. It
// simulates an NFA and resolves all spans of capturing groups that participate
// in a match.
//
// It never returns an error at search time, supports all `Anchored`
// configurations and works on haystacks of arbitrary length. An `Anchored`
// pattern ID that the NFA doesn't have reports "no match."
//
// It handles any regular expression that compiles to an NFA, whatever its size.
// Regrettably, that makes it slow next to engines that handle fewer of them.
//
// Free it with `pikevm_pike_vm_destroy`.
//
// Crosses threads: a Pike VM is immutable once built.
@(private)
Pikevm_Pike_VM :: struct {
	config: Pikevm_Config,
	nfa:    NFA, // Strong.
}

// Makes a Pike VM that runs `nfa`.
//
// Takes ownership of `nfa`. Free the Pike VM with `pikevm_pike_vm_destroy`;
// the error lives in temp memory.
@(private)
pikevm_pike_vm_make_from_nfa :: proc(
	nfa: NFA,
	config := Pikevm_Config{},
) -> (
	vm: Pikevm_Pike_VM,
	err: Thompson_Error_Build_Error,
) {
	if word_err := look_set_available(nfa.look_set_any); word_err != .None {
		nfa := nfa
		nfa_destroy(&nfa)
		return {}, thompson_error_build_error_make(word_err)
	}
	return {config = config, nfa = nfa}, nil
}

// Releases the NFA.
@(private)
pikevm_pike_vm_destroy :: proc(vm: ^Pikevm_Pike_VM) {
	nfa_destroy(&vm.nfa)
	vm^ = {}
}

// Create a new empty set of capturing groups that is guaranteed to be valid
// for the search APIs on this `Pikevm_Pike_VM`.
//
// A `Util_Captures` value created for a specific Pike VM cannot be used with
// any other Pike VM.
//
// This is a convenience function for `util_captures_all`.
//
// Returns memory from `allocator`; free with `util_captures_destroy`.
@(private)
pikevm_pike_vm_create_captures :: proc(vm: ^Pikevm_Pike_VM, allocator := context.allocator) -> Util_Captures {
	return util_captures_all(group_info_clone(vm.nfa.group_info), allocator)
}

// Reset the given cache such that it can be used for searching with this
// `Pikevm_Pike_VM` (and only this Pike VM).
//
// A cache reset permits reusing memory already allocated in this cache with a
// different Pike VM.
@(private)
pikevm_pike_vm_reset_cache :: proc(vm: ^Pikevm_Pike_VM, cache: ^Pikevm_Cache) {
	pikevm_cache_reset(cache, vm)
}

// Returns the total number of patterns compiled into this `Pikevm_Pike_VM`.
//
// In the case of a Pike VM that contains no patterns, this returns `0`.
@(private)
pikevm_pike_vm_pattern_len :: proc(vm: ^Pikevm_Pike_VM) -> int {
	return len(vm.nfa.start_pattern)
}

// Returns true if and only if this `Pikevm_Pike_VM` matches the given
// haystack.
//
// This routine may short circuit if it knows that scanning future input
// will never lead to a different result. In particular, if the underlying
// NFA enters a match state, then this routine will return `true`
// immediately without inspecting any future input. (Consider how this might
// make a difference given the regex `a+` on the haystack `aaaaaaaaaaaaaaa`.
// This routine can stop after it sees the first `a`, but routines like
// `find` need to continue searching because `+` is greedy by default.)
//
// `is_match` is guaranteed to return `true` whenever a search returns a
// match. This includes searches that are executed entirely within a
// codepoint: `a*` does not match within `☃` (span 1..2) unless UTF-8 mode
// is disabled on the NFA, which lifts the restriction against zero-width
// matches that split a codepoint.
@(private)
pikevm_pike_vm_is_match :: proc(vm: ^Pikevm_Pike_VM, cache: ^Pikevm_Cache, input: Input) -> bool {
	earliest := input_earliest(input, true)
	return pikevm_pike_vm_search_slots(vm, cache, &earliest, nil) != nil
}

// Executes a leftmost forward search and writes the spans of capturing
// groups that participated in a match into the provided `Util_Captures`
// value. If no match was found, then `util_captures_is_match` is guaranteed
// to return `false`.
//
// Providing the bounds of a search within the context of the entire
// haystack, instead of sub-slicing the haystack, lets the search take the
// surrounding context into account: `\b[0-9]{3}\b` matches `123` sliced out
// of `foo123bar`, but not `foo123bar` searched with the span 3..6.
@(private)
pikevm_pike_vm_search :: proc(vm: ^Pikevm_Pike_VM, cache: ^Pikevm_Cache, input: ^Input, caps: ^Util_Captures) {
	util_captures_set_pattern(caps, nil)
	pid := pikevm_pike_vm_search_slots(vm, cache, input, caps.slots[:])
	util_captures_set_pattern(caps, pid)
}

// Executes a leftmost forward search and writes the spans of capturing groups
// that participated in a match into the provided `slots`, and returns the
// matching pattern ID. The contents of the slots for patterns other than the
// matching pattern are unspecified. If no match was found, then nil is returned
// and the contents of `slots` is unspecified.
//
// This is like `pikevm_pike_vm_search`, but it accepts a raw slots slice
// instead of a `Util_Captures` value. This is useful in contexts where you
// don't want or need to allocate a `Util_Captures`.
//
// `slots` may have any length. If the regex engine would otherwise write a slot
// offset that doesn't fit in the provided slice, then it is simply skipped, and
// slots past `group_info_slot_len` keep their values. In general though, there
// are usually three slice lengths you might want to use:
//
// - An empty slice, if you only care about which pattern matched.
// - A slice with two slots a pattern, if you only care about the overall match
//   spans for each matching pattern.
// - A slice with `group_info_slot_len` slots, which permits recording match
//   offsets for every capturing group in every pattern.
//
// 0 in a slot is an absent offset. The overall match offsets of pattern `pid`
// are always at `pid * 2` and `pid * 2 + 1`.
@(private)
pikevm_pike_vm_search_slots :: proc(
	vm: ^Pikevm_Pike_VM,
	cache: ^Pikevm_Cache,
	input: ^Input,
	slots: []Non_Max_Usize,
) -> Maybe(Pattern_ID) {
	// There is an unfortunate special case where if the regex can match the
	// empty string and UTF-8 mode is enabled, the search implementation
	// requires that the slots have at least as much space to report the bounds
	// of any match. This is so zero-width matches that split a codepoint can be
	// filtered out.
	//
	// With one pattern, a stack allocation is enough. Otherwise we resort to a
	// heap allocation, which we convince ourselves we're fine with due to the
	// pathological nature of this case.
	utf8empty := vm.nfa.has_empty && vm.nfa.utf8
	needed := group_info_implicit_slot_len(vm.nfa.group_info) if utf8empty else 0
	if len(slots) >= needed {
		hm, ok := pikevm_pike_vm_search_slots_imp(vm, cache, input, slots)
		return hm.pattern if ok else nil
	}
	one_pattern: [2]Non_Max_Usize
	enough := one_pattern[:]
	if len(vm.nfa.start_pattern) != 1 {
		enough = make([]Non_Max_Usize, needed, context.temp_allocator)
	}
	hm, ok := pikevm_pike_vm_search_slots_imp(vm, cache, input, enough)
	// This is OK because we know `enough` is strictly bigger than `slots`,
	// otherwise this special case isn't reached.
	copy(slots, enough[:len(slots)])
	return hm.pattern if ok else nil
}

// The implementation of `pikevm_pike_vm_search_slots` for enough slots: if the
// NFA has UTF-8 mode enabled and can match the empty string, there must be two
// for each pattern.
@(private = "file")
pikevm_pike_vm_search_slots_imp :: proc(
	vm: ^Pikevm_Pike_VM,
	cache: ^Pikevm_Cache,
	input: ^Input,
	slots: []Non_Max_Usize,
) -> (
	half: Half_Match,
	ok: bool,
) {
	utf8empty := vm.nfa.has_empty && vm.nfa.utf8
	hm := pikevm_pike_vm_search_imp(vm, cache, input, slots) or_return
	if !utf8empty {
		return hm, true
	}
	env := Search_Slots_Imp_Env {
		vm    = vm,
		cache = cache,
		slots = slots,
	}
	value, err := skip_splits_fwd(input, hm, hm.offset, search_slots_imp_find, &env)
	// The Pike VM never returns an error.
	if err != nil {
		return
	}
	return value.?
}

// What `search_slots_imp_find` searches with.
@(private = "file")
Search_Slots_Imp_Env :: struct {
	vm:    ^Pikevm_Pike_VM, // Borrowed: valid until the search ends.
	cache: ^Pikevm_Cache, // Borrowed: valid until the search ends.
	slots: []Non_Max_Usize, // Borrowed: valid until the search ends.
}

// Runs the search on `input` again, for `skip_splits_fwd`.
@(private = "file")
search_slots_imp_find :: proc(
	input: ^Input,
	e: ^Search_Slots_Imp_Env,
) -> (
	value: Half_Match,
	match_offset: int,
	found: bool,
	err: Match_Error,
) {
	hm, ok := pikevm_pike_vm_search_imp(e.vm, e.cache, input, e.slots)
	return hm, hm.offset, ok, nil
}

// The implementation of standard leftmost search.
//
// Capturing group spans are written to `slots`, but only if requested.
// `slots` can be any length. Any slot in the NFA that is activated but which
// is out of bounds for the given `slots` is ignored.
@(private = "file")
pikevm_pike_vm_search_imp :: proc(
	vm: ^Pikevm_Pike_VM,
	cache: ^Pikevm_Cache,
	input: ^Input,
	slots: []Non_Max_Usize,
) -> (
	half: Half_Match,
	ok: bool,
) {
	// The caller may provide more slots than the NFA has. Ignore the excess so
	// that each row in the slot table stays within its bounds.
	slots := slots
	slots = slots[:min(len(slots), group_info_slot_len(vm.nfa.group_info))]
	pikevm_cache_setup_search(cache, len(slots))
	if input_is_done(input) {
		return
	}

	// Whether we want to visit all match states instead of emulating the
	// 'leftmost' semantics of typical backtracking regex engines.
	allmatches := match_kind_continue_past_first_match(pikevm_config_get_match_kind(vm.config))
	anchored, start_id, start_ok := pikevm_pike_vm_start_config(vm, input)
	if !start_ok {
		return
	}

	stack := &cache.stack
	curr := &cache.curr
	next := &cache.next
	hm: Maybe(Half_Match)
	// Yes, our search doesn't end at `input_end`, but includes it. This is
	// necessary because matches are delayed by one byte. The delay is used to
	// handle look-behind assertions. It is implemented by not considering a
	// match to exist until it is visited in `pikevm_pike_vm_nexts`.
	// Technically, we know a match exists in the previous iteration via the
	// epsilon closure.
	for at := input_start(input); at <= input_end(input); at += 1 {
		// If we have no states left to visit, then there are some cases where
		// we know we can quit early.
		if sparse_set_is_empty(&curr.set) {
			// We have a match and we haven't been instructed to continue
			// on even after finding a match, so we can quit.
			if hm != nil && !allmatches {
				break
			}
			// If we're running an anchored search and we've advanced
			// beyond the start position with no other states to try, then
			// we will never observe a match and thus can stop.
			if anchored && at > input_start(input) {
				break
			}
		}
		// Instead of using the NFA's unanchored start state, we actually always
		// use its anchored starting state. As a result, when doing an
		// unanchored search, we need to simulate our own '(?s-u:.)*?' prefix,
		// to permit a match to appear anywhere.
		//
		// Now, we don't *have* to do things this way. We could use the NFA's
		// unanchored starting state and compute one epsilon closure from that
		// starting state before the main loop here. And that is just as
		// correct. However, it turns out to be slower than our approach here
		// because it slightly increases the cost of processing each byte by
		// requiring us to visit more NFA states to deal with the additional NFA
		// states in the unanchored prefix. By simulating it explicitly here, we
		// lower those costs substantially. The cost is itself small, but it
		// adds up for large haystacks.
		//
		// In order to simulate the '(?s-u:.)*?' prefix---which is not
		// greedy---we are careful not to perform an epsilon closure on the
		// start state if we already have a match. Namely, if we did otherwise,
		// we would never reach a terminating condition because there would
		// always be additional states to process.
		//
		// However, when 'allmatches' is true, the caller has asked us to leave
		// in every possible match state. This tends not to make a whole lot of
		// sense in unanchored searches, because it means the search really
		// cannot terminate until the end of the haystack. And often, in that
		// case, you wind up skipping over a bunch of matches and are left with
		// the "last" match. (Generally, 'allmatches' is useful for overlapping
		// searches or leftmost anchored searches to find the longest possible
		// match by ignoring match priority.)
		//
		// Additionally, when we're running an anchored search, this epsilon
		// closure should only be computed at the beginning of the search. If we
		// re-computed it at every position, we would be simulating an
		// unanchored search when we were tasked to perform an anchored search.
		if (hm == nil || allmatches) && (!anchored || at == input_start(input)) {
			// Since we are adding to the 'curr' active states and since this is
			// for the start ID, we use a slots slice that is guaranteed to have
			// the right length but where every element is absent. This is
			// exactly what we want, because this epsilon closure is responsible
			// for simulating an unanchored '(?s:.)*?' prefix. It is
			// specifically outside of any capturing groups, and thus, using
			// slots that are always absent is correct.
			//
			// Note though that we can't just use an empty slice here, since
			// this epsilon closure may traverse through capture states, and
			// thus must be able to write offsets to the slots given which are
			// later copied to slot values in 'curr'.
			start_slots := slot_table_all_absent(&next.slot_table)
			pikevm_pike_vm_epsilon_closure(vm, stack, start_slots, curr, input, at, start_id)
		}
		if pid, matched := pikevm_pike_vm_nexts(vm, stack, curr, next, input, at, slots).?; matched {
			hm = Half_Match {
				pattern = pid,
				offset  = at,
			}
		}
		// Unless the caller asked us to return early, we need to mush on to see
		// if we can extend our match. (But note that `pikevm_pike_vm_nexts`
		// will quit right after seeing a match with `.Leftmost_First`, as is
		// consistent with leftmost-first match priority.)
		if input.earliest && hm != nil {
			break
		}
		curr, next = next, curr
		sparse_set_clear(&next.set)
	}
	return hm.?
}

// Process the active states in 'curr' to find the states (written to 'next') we
// should process for the next byte in the haystack.
//
// 'stack' is used to perform a depth first traversal of the NFA when computing
// an epsilon closure.
//
// When a match is found, the slots for that match state (in 'curr') are copied
// to 'slots'. Moreover, once a match is seen, processing for 'curr' stops
// (unless the Pike VM was configured with `.All` semantics).
@(private = "file")
pikevm_pike_vm_nexts :: #force_inline proc(
	vm: ^Pikevm_Pike_VM,
	stack: ^[dynamic]Follow_Epsilon,
	curr: ^Active_States,
	next: ^Active_States,
	input: ^Input,
	at: int,
	slots: []Non_Max_Usize,
) -> Maybe(Pattern_ID) {
	pid: Maybe(Pattern_ID)
	for sid in sparse_set_iter(&curr.set) {
		pid = pikevm_pike_vm_next(vm, stack, &curr.slot_table, next, input, at, sid) or_continue
		// Both have `slots_for_captures` slots.
		copy(slots, slot_table_for_state(&curr.slot_table, sid))
		if !match_kind_continue_past_first_match(pikevm_config_get_match_kind(vm.config)) {
			break
		}
	}
	return pid
}

// Starting from 'sid', if the position 'at' in the 'input' haystack has a
// transition defined out of 'sid', then add the state transitioned to and
// its epsilon closure to the 'next' set of states to explore.
//
// 'stack' is used by the epsilon closure computation to perform a depth
// first traversal of the NFA.
//
// 'curr_slot_table' should be the table of slots for the current set of
// states being explored. If there is a transition out of 'sid', then
// sid's row in the slot table is used to perform the epsilon closure.
@(private = "file")
pikevm_pike_vm_next :: #force_inline proc(
	vm: ^Pikevm_Pike_VM,
	stack: ^[dynamic]Follow_Epsilon,
	curr_slot_table: ^Slot_Table,
	next: ^Active_States,
	input: ^Input,
	at: int,
	sid: State_ID,
) -> (
	Pattern_ID,
	bool,
) {
	switch &state in nfa_state(vm.nfa, sid)^ {
	case Nfa_State_Fail, Nfa_State_Look, Nfa_State_Union, Nfa_State_Binary_Union, Nfa_State_Capture:
	case Nfa_State_Byte_Range:
		if nfa_transition_matches(state.trans, input.haystack, at) {
			slots := slot_table_for_state(curr_slot_table, sid)
			pikevm_pike_vm_epsilon_closure(vm, stack, slots, next, input, at + 1, state.trans.next)
		}
	case Sparse_Transitions:
		if next_sid, ok := sparse_transitions_matches(&state, input.haystack, at); ok {
			slots := slot_table_for_state(curr_slot_table, sid)
			pikevm_pike_vm_epsilon_closure(vm, stack, slots, next, input, at + 1, next_sid)
		}
	case Dense_Transitions:
		if next_sid, ok := dense_transitions_matches(&state, input.haystack, at); ok {
			slots := slot_table_for_state(curr_slot_table, sid)
			pikevm_pike_vm_epsilon_closure(vm, stack, slots, next, input, at + 1, next_sid)
		}
	case Nfa_State_Match:
		return state.pattern_id, true
	}
	return {}, false
}

// Compute the epsilon closure of 'sid', writing the closure into 'next'
// while copying slot values from 'curr_slots' into corresponding states in
// 'next'. 'curr_slots' should be the slot values corresponding to 'sid'.
//
// The given 'stack' is used to perform a depth first traversal of the NFA
// by recursively following all epsilon transitions out of 'sid'.
// Conditional epsilon transitions are followed if and only if they are
// satisfied for the position 'at' in the 'input' haystack.
//
// While this routine may write to 'curr_slots', once it returns, any writes
// are undone and the original values (even if absent) are restored.
@(private = "file")
pikevm_pike_vm_epsilon_closure :: #force_inline proc(
	vm: ^Pikevm_Pike_VM,
	stack: ^[dynamic]Follow_Epsilon,
	curr_slots: []Non_Max_Usize,
	next: ^Active_States,
	input: ^Input,
	at: int,
	sid: State_ID,
) {
	append(stack, Follow_Epsilon(sid))
	for len(stack) > 0 {
		switch f in pop(stack) {
		case Follow_Epsilon_Restore_Capture:
			curr_slots[f.slot] = f.offset
		case State_ID:
			pikevm_pike_vm_epsilon_closure_explore(vm, stack, curr_slots, next, input, at, f)
		}
	}
}

// Explore all of the epsilon transitions out of 'sid'. This is mostly split out
// from `pikevm_pike_vm_epsilon_closure` in order to clearly delineate the
// actual work of computing an epsilon closure from the stack book-keeping.
//
// This will push any additional explorations needed on to 'stack'.
//
// 'curr_slots' should refer to the slots for the currently active NFA state.
// That is, the current state we are stepping through. These slots are mutated
// in place as new capture states are traversed during epsilon closure, but the
// slots are restored to their original values once the full epsilon closure is
// completed. The ultimate use of 'curr_slots' is to copy them to the
// corresponding row of 'next', so that the capturing group spans are forwarded
// from the currently active state to the next.
//
// 'next' refers to the next set of active states. Computing an epsilon closure
// may increase the next set of active states.
//
// 'input' refers to the caller's input configuration and 'at' refers to the
// current position in the haystack. These are used to check whether conditional
// epsilon transitions (like look-around) are satisfied at the current position.
// If they aren't, then the epsilon closure won't include them.
@(private = "file")
pikevm_pike_vm_epsilon_closure_explore :: #force_inline proc(
	vm: ^Pikevm_Pike_VM,
	stack: ^[dynamic]Follow_Epsilon,
	curr_slots: []Non_Max_Usize,
	next: ^Active_States,
	input: ^Input,
	at: int,
	sid: State_ID,
) {
	sid := sid
	// We can avoid pushing some state IDs on to our stack in precisely
	// the cases where a 'push(x)' would be immediately followed by a 'x
	// = pop()'. This is achieved by this outer-loop. We simply set 'sid'
	// to be the next state ID we want to explore once we're done with
	// our initial exploration. In practice, this avoids a lot of stack
	// thrashing.
	for {
		// Record this state as part of our next set of active states. If
		// we've already explored it, then no need to do it again.
		if !sparse_set_insert(&next.set, sid) {
			return
		}
		switch &state in nfa_state(vm.nfa, sid)^ {
		case Nfa_State_Fail, Nfa_State_Match, Nfa_State_Byte_Range, Sparse_Transitions, Dense_Transitions:
			// Both have `slots_for_captures` slots.
			copy(slot_table_for_state(&next.slot_table, sid), curr_slots)
			return
		case Nfa_State_Look:
			// The Pike VM was only built if the data that a Unicode word
			// boundary needs is there.
			if !look_matcher_matches_inline(&vm.nfa.look_matcher, state.look, input.haystack, at) {
				return
			}
			sid = state.next
		case Nfa_State_Union:
			if len(state.alternates) == 0 {
				return
			}
			sid = state.alternates[0]
			#reverse for alt in state.alternates[1:] {
				append(stack, Follow_Epsilon(alt))
			}
		case Nfa_State_Binary_Union:
			sid = state.alt1
			append(stack, Follow_Epsilon(state.alt2))
		case Nfa_State_Capture:
			// There's no need to do anything with slots that ultimately won't
			// be copied into the caller-provided slots. So we just skip dealing
			// with them at all.
			if int(state.slot) < len(curr_slots) {
				append(
					stack,
					Follow_Epsilon(Follow_Epsilon_Restore_Capture{slot = state.slot, offset = curr_slots[state.slot]}),
				)
				curr_slots[state.slot] = non_max_usize_make(at)
			}
			sid = state.next
		}
	}
}

// Return the starting configuration of a Pike VM search.
//
// The "start config" is basically whether the search should be anchored or not
// and the NFA state ID at which to begin the search. The state ID returned
// always corresponds to an anchored starting state even when the search is
// unanchored. This is because the search loop deals with unanchored searches
// with an explicit epsilon closure out of the start state.
//
// This routine accounts for both the caller's `Input` configuration and the
// pattern itself. For example, even if the caller asks for an unanchored
// search, if the pattern itself is anchored, then this will always return
// 'true' because implementing an unanchored search in that case would be
// incorrect.
//
// Similarly, if the caller requests an anchored search for a particular
// pattern, then the starting state ID returned will reflect that. If that
// pattern is not in this regex, then `ok` is false.
@(private = "file")
pikevm_pike_vm_start_config :: proc(
	vm: ^Pikevm_Pike_VM,
	input: ^Input,
) -> (
	anchored: bool,
	start_id: State_ID,
	ok: bool,
) {
	switch mode in input.anchored {
	case Anchored_No:
		// Only way we're unanchored is if both the caller asked for an
		// unanchored search *and* the pattern is itself not anchored.
		return nfa_is_always_start_anchored(vm.nfa), vm.nfa.start_anchored, true
	case Anchored_Yes:
		return true, vm.nfa.start_anchored, true
	case Pattern_ID:
		sid := nfa_start_pattern(vm.nfa, mode) or_return
		return true, sid, true
	}
	return false, 0, false
}

// A cache represents mutable state that a `Pikevm_Pike_VM` requires during a
// search. `pikevm_cache_make` makes the cache of a given Pike VM; free it with
// `pikevm_cache_destroy`.
//
// It may only be used with that Pike VM. A cache and its allocations may be
// re-purposed via `pikevm_cache_reset`, in which case, it can only be used with
// the new Pike VM (and not the old one).
@(private)
Pikevm_Cache :: struct {
	// Stack used while computing epsilon closure. This effectively lets us
	// move what is more naturally expressed through recursion to a stack
	// on the heap.
	stack:     [dynamic]Follow_Epsilon, // Owned.
	// The current active states being explored for the current byte in the
	// haystack.
	curr:      Active_States, // Owned.
	// The next set of states we're building that will be explored for the
	// next byte in the haystack.
	next:      Active_States, // Owned.
	allocator: runtime.Allocator,
}

// Create a new `Pikevm_Pike_VM` cache.
//
// If you want to reuse the returned cache with some other Pike VM, then you
// must call `pikevm_cache_reset` with the desired Pike VM.
//
// Returns memory from `allocator`; free with `pikevm_cache_destroy`.
@(private)
pikevm_cache_make :: proc(re: ^Pikevm_Pike_VM, allocator := context.allocator) -> Pikevm_Cache {
	return {
		stack = make([dynamic]Follow_Epsilon, allocator),
		curr = active_states_make(re, allocator),
		next = active_states_make(re, allocator),
		allocator = allocator,
	}
}

// Reset this cache such that it can be used for searching with a different
// `Pikevm_Pike_VM`.
//
// A cache reset permits reusing memory already allocated in this cache with
// a different Pike VM.
@(private)
pikevm_cache_reset :: proc(cache: ^Pikevm_Cache, re: ^Pikevm_Pike_VM) {
	active_states_reset(&cache.curr, re)
	active_states_reset(&cache.next, re)
}

// Clears this cache. This should be called at the start of every search to
// ensure we start with a clean slate.
//
// This also sets the number of slots per state that `slot_table_for_state`
// returns, which are as many as the caller of the search wants: fewer than
// there are when, for example, only the overall match offsets are needed. This
// in turn permits less copying of capturing group spans.
@(private = "file")
pikevm_cache_setup_search :: proc(cache: ^Pikevm_Cache, captures_slot_len: int) {
	clear(&cache.stack)
	active_states_setup_search(&cache.curr, captures_slot_len)
	active_states_setup_search(&cache.next, captures_slot_len)
}

@(private)
pikevm_cache_destroy :: proc(cache: ^Pikevm_Cache) {
	delete(cache.stack)
	active_states_destroy(&cache.curr)
	active_states_destroy(&cache.next)
	cache^ = {}
}

// A set of active states used to "simulate" the execution of an NFA via the
// Pike VM.
//
// There are two sets of these used during NFA simulation. One set corresponds
// to the "current" set of states being traversed for the current position in a
// haystack. The other set corresponds to the "next" set of states being built,
// which will become the new "current" set for the next position in the
// haystack. These two sets correspond to CLIST and NLIST in Thompson's original
// paper regexes:
// https://dl.acm.org/doi/pdf/10.1145/363347.363387
//
// In addition to representing a set of NFA states, this also maintains slot
// values for each state. These slot values are what turn the NFA simulation
// into the "Pike VM." Namely, they track capturing group values for each state.
// During the computation of epsilon closure, we copy slot values from states in
// the "current" set to the "next" set. Eventually, once a match is found, the
// slot values for that match state are what we write to the caller provided
// slots.
@(private = "file")
Active_States :: struct {
	// The set of active NFA states. This set preserves insertion order,
	// which is critical for simulating the match semantics of backtracking
	// regex engines.
	set:        Sparse_Set, // Owned.
	// The slots for every NFA state, where each slot stores a (possibly
	// absent) offset. Every capturing group has two slots. One for a start
	// offset and one for an end offset.
	slot_table: Slot_Table, // Owned.
}

// Create a new set of active states for the given Pike VM, which may only be
// used with it until `active_states_reset`.
@(private = "file")
active_states_make :: proc(re: ^Pikevm_Pike_VM, allocator: runtime.Allocator) -> Active_States {
	active := Active_States {
		set        = sparse_set_make(0, allocator),
		slot_table = slot_table_make(allocator),
	}
	active_states_reset(&active, re)
	return active
}

// Reset this set of active states such that it can be used with the given Pike
// VM (and only that Pike VM).
@(private = "file")
active_states_reset :: proc(active: ^Active_States, re: ^Pikevm_Pike_VM) {
	sparse_set_resize(&active.set, len(re.nfa.states))
	slot_table_reset(&active.slot_table, re)
}

// Set up this set of active states for a new search with the given number of
// caller provided slots, which may be zero.
@(private = "file")
active_states_setup_search :: proc(active: ^Active_States, captures_slot_len: int) {
	sparse_set_clear(&active.set)
	slot_table_setup_search(&active.slot_table, captures_slot_len)
}

@(private = "file")
active_states_destroy :: proc(active: ^Active_States) {
	sparse_set_destroy(&active.set)
	slot_table_destroy(&active.slot_table)
	active^ = {}
}

// A table of slots, where each row represents a state in an NFA. Thus, the
// table has room for storing slots for every single state in an NFA.
//
// This table is represented with a single contiguous allocation. In general,
// the notion of "capturing group" doesn't really exist at this level of
// abstraction, hence the name "slot" instead. (Indeed, every capturing group
// maps to a pair of slots, one for the start offset and one for the end
// offset.) Slots are indexed by `Nfa_State_Capture.slot`.
//
// Not every state actually needs a row of slots. Namely, states that only have
// epsilon transitions currently never have anything written to their rows in
// this table. Thus, the table is somewhat wasteful in its heap usage. However,
// it is important to maintain fast random access by state ID, which means one
// giant table tends to work well.
@(private = "file")
Slot_Table :: struct {
	// The actual table of offsets (0 is an absent one).
	table:              [dynamic]Non_Max_Usize, // Owned.
	// The number of slots per state, i.e., the table's stride or the length
	// of each row.
	slots_per_state:    int,
	// The number of slots that the caller of the current search provided.
	// Setting this to 'slots_per_state' is always correct, but may be wasteful.
	slots_for_captures: int,
}

// Create a new slot table, to be given its size by `slot_table_reset` before
// use.
@(private = "file")
slot_table_make :: proc(allocator: runtime.Allocator) -> Slot_Table {
	return {table = make([dynamic]Non_Max_Usize, allocator)}
}

// Reset this slot table such that it can be used with the given Pike VM (and
// only that Pike VM).
@(private = "file")
slot_table_reset :: proc(st: ^Slot_Table, re: ^Pikevm_Pike_VM) {
	st.slots_per_state = group_info_slot_len(re.nfa.group_info)
	// This is always correct, but `slot_table_setup_search` may reduce it for a
	// particular search that wants fewer slots, e.g., none at all or only slots
	// for tracking the overall match instead of all slots for every group.
	st.slots_for_captures = max(st.slots_per_state, len(re.nfa.start_pattern) * 2)
	// Add space to account for scratch space used during a search, a row that
	// `slot_table_all_absent` returns. New slots are zero, absent.
	resize(&st.table, len(re.nfa.states) * st.slots_per_state + st.slots_for_captures)
}

// Sets the number of slots given by the caller of a search (if any at all).
// This number may be smaller than the total number of slots available, e.g.,
// when the caller is only interested in tracking the overall match and not the
// spans of every matching capturing group. Only tracking the overall match can
// save a substantial amount of time copying capturing spans during a search.
@(private = "file")
slot_table_setup_search :: proc(st: ^Slot_Table, captures_slot_len: int) {
	st.slots_for_captures = captures_slot_len
}

// Return the slots for the given state: as many as `slot_table_setup_search`
// was given, which may be fewer than are available for this state.
@(private = "file")
slot_table_for_state :: #force_inline proc(st: ^Slot_Table, sid: State_ID) -> []Non_Max_Usize {
	i := int(sid) * st.slots_per_state
	return st.table[i:i + st.slots_for_captures]
}

// Return a slice of slots of appropriate length where every slot offset is
// guaranteed to be absent. This is useful in cases where you need to
// compute an epsilon closure outside of the user supplied regex, and thus
// never want it to have any capturing slots set.
@(private = "file")
slot_table_all_absent :: proc(st: ^Slot_Table) -> []Non_Max_Usize {
	return st.table[len(st.table) - st.slots_for_captures:]
}

@(private = "file")
slot_table_destroy :: proc(st: ^Slot_Table) {
	delete(st.table)
	st^ = {}
}

// Represents a stack frame for use while computing an epsilon closure.
//
// (An "epsilon closure" refers to the set of reachable NFA states from a single
// state without consuming any input. That is, the set of all epsilon
// transitions not only from that single state, but from every other state
// reachable by an epsilon transition as well. This is why it's called a
// "closure.")
//
// Computing the epsilon closure in a Thompson NFA proceeds via a depth first
// traversal over all epsilon transitions from a particular state. (A depth
// first traversal is important because it emulates the same priority of matches
// that is typically found in backtracking regex engines.) This depth first
// traversal is naturally expressed using recursion, but to avoid a call stack
// size proportional to the size of a regex, we put our stack on the heap
// instead.
//
// The typical frame is a `State_ID`, which instructs epsilon closure to explore
// the epsilon transitions from that state. (Subsequent epsilon transitions are
// then pushed on to the stack as more such frames.) If the state being explored
// has no epsilon transitions, then the capturing group slots are copied from
// the original state that sparked the epsilon closure to the state being
// explored. This way, capturing group slots are forwarded from the previous
// state to the next.
//
// A `Follow_Epsilon_Restore_Capture` instructs the epsilon closure to set a
// particular slot back to an old offset. This frame is pushed when a capture
// state is explored, which sets its slot to the current offset. Thus, the new
// offset is only used until the epsilon closure comes back to this frame. In
// effect, this gives the capture its "scope" to only states that come "after"
// it during depth first traversal.
@(private = "file")
Follow_Epsilon :: union #no_nil {
	// Explore the epsilon transitions from a state ID.
	State_ID,
	// Reset the given `slot` to the given `offset` (which might be absent).
	Follow_Epsilon_Restore_Capture,
}

@(private = "file")
Follow_Epsilon_Restore_Capture :: struct {
	slot:   Small_Index,
	offset: Non_Max_Usize, // 0 is an absent one.
}
