package mln_third_party_regex

import "base:runtime"
import "core:slice"
import "mln:support"

// A trie that preserves leftmost-first match semantics.
//
// This is a purpose-built data structure for optimizing 'lit1|lit2|..|litN'
// patterns. It can *only* handle alternations of literals, which makes it
// somewhat restricted in its scope, but literal alternations are fairly common.
//
// More precisely, the main issue is in how alternations are compiled into a
// Thompson NFA. Namely, each alternation gets a single NFA "union" state with
// an epsilon transition for every branch of the alternation pointing to an NFA
// state corresponding to the start of that branch. The main problem with this
// representation is the cost of computing an epsilon closure. Once you hit the
// alternation's start state, it acts as a sort of "clog" that requires you to
// traverse all of the epsilon transitions to compute the full closure.
//
// In the case of an alternation of literals, we can convert that to a prefix
// trie without too much cost, and then compile the trie to a Thompson NFA. For
// example, if you have the pattern 'bar|baz|foo', then using a trie, it is
// transformed to something like 'b(a(r|z))|f'. This reduces the clog by
// reducing the number of epsilon transitions out of the alternation's start
// state from 3 to 2 (it actually gets down to 1 when you use a sparse state,
// which we do below). It's a small effect here, but when your alternation is
// huge, the savings is also huge.
//
// But there is one hiccup. Consider a regex like 'sam|samwise'. How does a
// prefix trie compile that when leftmost-first semantics are used? If
// 'sam|samwise' was the entire regex, then you could just drop the 'samwise'
// branch entirely since it is impossible to match ('sam' will always take
// priority, and since it is a prefix of 'samwise', 'samwise' will never match).
// But what about the regex '\b(sam|samwise)\b'? In that case, you can't remove
// 'samwise' because it might match when 'sam' doesn't fall on a word boundary.
//
// The main idea is that 'sam|samwise' can be translated to 'sam(?:|wise)',
// which is a precisely equivalent regex that also gets rid of the clog. Another
// example is 'zapper|z|zap'. That gets translated to 'z(?:apper||ap)'.
//
// We accomplish this by giving each state in the trie multiple "chunks" of
// transitions. Each chunk barrier represents a match. The idea is that once you
// know a match occurs, none of the transitions after the match can be
// re-ordered and mixed in with the transitions before the match. Otherwise, the
// match semantics could be changed.
//
// See the `Literal_Trie_State` data type for a bit more detail.
@(private)
Literal_Trie :: struct {
	// The set of trie states. Each state contains one or more chunks, where
	// each chunk is a sparse set of transitions to other states. A leaf state
	// is always a match state that contains only empty chunks (i.e., no
	// transitions).
	states:    [dynamic]Literal_Trie_State, // Owned, the states' arrays too.
	allocator: runtime.Allocator,
}

// Create a new literal trie, which adds literals in the forward direction.
//
// Returns memory from `allocator`; free with `literal_trie_destroy`.
@(private)
literal_trie_forward :: proc(allocator := context.allocator) -> Literal_Trie {
	states := make([dynamic]Literal_Trie_State, allocator)
	append(&states, literal_trie_state_make(allocator))
	return {states = states, allocator = allocator}
}

@(private)
literal_trie_destroy :: proc(trie: ^Literal_Trie) {
	for &state in trie.states {
		delete(state.transitions)
		delete(state.chunks)
	}
	delete(trie.states)
	trie^ = {}
}

// Add the given literal to this trie.
//
// If the literal could not be added because the `State_ID` space was
// exhausted, then an error is returned. If an error returns, the trie
// is in an unspecified state.
@(private)
literal_trie_add :: proc(trie: ^Literal_Trie, bytes_: []u8) -> Thompson_Error_Build_Error {
	prev := STATE_ID_ZERO
	for b in bytes_ {
		prev = literal_trie_get_or_add_state(trie, prev, b) or_return
	}
	literal_trie_state_add_match(&trie.states[prev])
	return nil
}

// If the given transition is defined, then return the next state ID.
// Otherwise, add the transition to `from` and point it to a new state.
//
// If a new state ID could not be allocated, then an error is returned.
@(private = "file")
literal_trie_get_or_add_state :: proc(
	trie: ^Literal_Trie,
	from: State_ID,
	byte_: u8,
) -> (
	sid: State_ID,
	err: Thompson_Error_Build_Error,
) {
	active := literal_trie_state_active_chunk(&trie.states[from])
	i, found := slice.binary_search_by(active, byte_, proc(t: Literal_Trie_Transition, b: u8) -> slice.Ordering {
		return slice.cmp(t.byte, b)
	})
	if found {
		return active[i].next, nil
	}
	// Add a new state and get its ID.
	next, id_err := state_id_make(len(trie.states))
	if id_err != nil {
		return 0, thompson_error_build_error_too_many_states(len(trie.states))
	}
	append(&trie.states, literal_trie_state_make(trie.allocator))
	// Offset our position to account for all transitions and not
	// just the ones in the active chunk.
	i += literal_trie_state_active_chunk_start(&trie.states[from])
	inject_at(&trie.states[from].transitions, i, Literal_Trie_Transition{byte = byte_, next = next})
	return next, nil
}

// Compile this literal trie to the NFA builder given.
//
// This forwards any errors that may occur while using the given builder.
@(private)
literal_trie_compile :: proc(
	trie: ^Literal_Trie,
	builder: ^Thompson_Builder,
) -> (
	ref: Thompson_Ref,
	err: Thompson_Error_Build_Error,
) {
	// Compilation proceeds via depth-first traversal of the trie.
	//
	// This is overall pretty brutal. The recursive version of this is
	// deliciously simple. (See 'compile_to_hir' in the tests for what it
	// might look like.) But recursion on a trie means your call stack grows
	// in accordance with the longest literal, which just does not seem
	// appropriate. So we push the call stack to the heap. But as a result,
	// the trie traversal becomes pretty brutal because we essentially
	// have to encode the state of a double for-loop into an explicit call
	// frame. If someone can simplify this without using recursion, that'd
	// be great.

	// 'end' is our match state for this trie, but represented in the the
	// NFA. Any time we see a match in the trie, we insert a transition
	// from the current state we're in to 'end'.
	end := thompson_builder_add_empty(builder) or_return
	stack := make([dynamic]Literal_Trie_Frame, trie.allocator)
	f := literal_trie_frame_make(&trie.states[STATE_ID_ZERO], builder.allocator)
	// Frees the frames still alive on an early return.
	defer {
		literal_trie_frame_destroy(&f)
		support.destroy_list(&stack, literal_trie_frame_destroy)
	}
	for {
		if f.transitions_index < len(f.transitions) {
			t := f.transitions[f.transitions_index]
			f.transitions_index += 1
			if literal_trie_state_is_leaf(&trie.states[t.next]) {
				append(&f.sparse, Nfa_Transition{start = t.byte, end = t.byte, next = end})
			} else {
				append(
					&f.sparse,
					Nfa_Transition {
						start = t.byte,
						end   = t.byte,
						// This is a little funny, but when the frame we create
						// below completes, it will pop this parent frame off
						// and modify this transition to point to the correct
						// state.
						next  = STATE_ID_ZERO,
					},
				)
				append(&stack, f)
				f = literal_trie_frame_make(&trie.states[t.next], builder.allocator)
			}
			continue
		}
		// At this point, we have visited all transitions in f.chunk, so
		// add it as a sparse NFA state. Unless the chunk was empty, in
		// which case, we don't do anything.
		if len(f.sparse) > 0 {
			chunk_id: State_ID
			if len(f.sparse) == 1 {
				chunk_id = thompson_builder_add_range(builder, pop(&f.sparse)) or_return
			} else {
				sparse := f.sparse
				f.sparse = make([dynamic]Nfa_Transition, builder.allocator)
				chunk_id = thompson_builder_add_sparse(builder, sparse) or_return
			}
			append(&f.union_, chunk_id)
		}
		// Now we need to look to see if there are other chunks to visit.
		if chunk, ok := state_chunks_iter_next(&f.chunks); ok {
			// If we're here, it means we're on the second (or greater)
			// chunk, which implies there is a match at this point. So
			// connect this state to the final end state.
			append(&f.union_, end)
			// Advance to the next chunk.
			f.transitions = chunk
			f.transitions_index = 0
			continue
		}
		// Now that we are out of chunks, we have completely visited
		// this state. So turn our union of chunks into an NFA union
		// state, and add that union state to the parent state's current
		// sparse state. (If there is no parent, we're done.)
		union_ := f.union_
		f.union_ = nil
		start := thompson_builder_add_union(builder, union_) or_return
		parent, has_parent := pop_safe(&stack)
		if !has_parent {
			return {start = start, end = end}, nil
		}
		// OK because the only way a frame gets pushed on to the
		// stack (aside from the root) is when a transition has
		// been added to 'sparse'.
		parent.sparse[len(parent.sparse) - 1].next = start
		literal_trie_frame_destroy(&f)
		f = parent
	}
}

// An explicit stack frame used for traversing the trie without using recursion.
//
// Each frame is tied to the traversal of a single trie state, until that state
// (and all of its children) have been visited. The "output" of compiling a
// state is the 'union_' array, which is in turn converted to an NFA union
// state. Each branch of the union corresponds to a chunk in the trie state.
//
// 'sparse' corresponds to the set of transitions for a particular chunk in a
// trie state. It is ultimately converted to an NFA sparse state.
@(private = "file")
Literal_Trie_Frame :: struct {
	// The remaining chunks to visit for a trie state.
	chunks:            State_Chunks_Iter,
	// The transitions of the current chunk that we're iterating over, from
	// `transitions_index` on. Since every trie state has at least one
	// chunk, every frame is initialized with the first chunk's transitions
	// ready to be consumed.
	transitions:       []Literal_Trie_Transition, // Borrowed from the trie.
	transitions_index: int,
	// The NFA state IDs pointing to the start of each chunk compiled by
	// this trie state. This ultimately gets converted to an NFA union once
	// the entire trie state (and all of its children) have been compiled.
	// The order of these matters for leftmost-first match semantics, since
	// earlier matches in the union are preferred over later ones.
	union_:            [dynamic]State_ID, // Owned, from the builder's allocator.
	// The actual NFA transitions for a single chunk in a trie state. This
	// gets converted to an NFA sparse state, and its corresponding NFA state
	// ID should get added to 'union_'.
	sparse:            [dynamic]Nfa_Transition, // Owned, from the builder's allocator.
}

// Create a new stack frame for trie traversal. This initializes the
// 'transitions' iterator to the transitions for the first chunk, with the
// 'chunks' iterator being every chunk after the first one.
@(private = "file")
literal_trie_frame_make :: proc(state: ^Literal_Trie_State, allocator: runtime.Allocator) -> Literal_Trie_Frame {
	chunks := literal_trie_state_chunks(state)
	// every state has at least 1 chunk
	chunk, _ := state_chunks_iter_next(&chunks)
	return {
		chunks = chunks,
		transitions = chunk,
		union_ = make([dynamic]State_ID, allocator),
		sparse = make([dynamic]Nfa_Transition, allocator),
	}
}

@(private = "file")
literal_trie_frame_destroy :: proc(f: ^Literal_Trie_Frame) {
	delete(f.union_)
	delete(f.sparse)
	f^ = {}
}

// A state in a trie.
//
// This uses a sparse representation. Since we don't use literal tries
// for searching, and ultimately (and compilation requires visiting every
// transition anyway), we use a sparse representation for transitions. This
// means we save on memory, at the expense of `literal_trie_add` being
// perhaps a bit slower.
//
// While 'transitions' is pretty standard as far as tries goes, the 'chunks'
// piece here is more unusual. In effect, 'chunks' defines a partitioning
// of 'transitions', where each chunk corresponds to a distinct set of
// transitions. The key invariant is that a transition in one chunk cannot
// be moved to another chunk. This is the secret sauce that preserve
// leftmost-first match semantics.
//
// A new chunk is added whenever we mark a state as a match state. Once a
// new chunk is added, the old active chunk is frozen and is never mutated
// again. The new chunk becomes the active chunk, which is defined as
// 'transitions[chunks[len(chunks)-1].end:]' (or all of 'transitions' when
// 'chunks' is empty). Thus, a state where 'chunks' is empty actually
// contains one chunk. Thus, every state contains at least one (possibly
// empty) chunk.
//
// A "leaf" state is a state that has no outgoing transitions (so
// 'transitions' is empty). Note that there is no way for a leaf state to be a
// non-matching state. (Although while building the trie, within 'add', a leaf
// state may exist while not containing any matches. But this invariant is
// only broken there. Once it returns, the invariant is upheld.)
@(private)
Literal_Trie_State :: struct {
	transitions: [dynamic]Literal_Trie_Transition, // Owned.
	chunks:      [dynamic]Literal_Trie_State_Chunk, // Owned.
}

// The bounds of a chunk: `transitions[start:end]`.
@(private)
Literal_Trie_State_Chunk :: struct {
	start: int,
	end:   int,
}

@(private = "file")
literal_trie_state_make :: proc(allocator: runtime.Allocator) -> Literal_Trie_State {
	return {
		transitions = make([dynamic]Literal_Trie_Transition, allocator),
		chunks = make([dynamic]Literal_Trie_State_Chunk, allocator),
	}
}

// Mark this state as a match state and freeze the active chunk such that it can
// not be further mutated.
@(private = "file")
literal_trie_state_add_match :: proc(state: ^Literal_Trie_State) {
	// This is not strictly necessary, but there's no point in recording another
	// match by adding another chunk if the state has no transitions. Note
	// though that we only skip this if we already know this is a match state,
	// which is only true if 'chunks' is not empty. Without this, nothing would
	// change semantically, but we'd end up pushing another chunk and
	// potentially allocating.
	if len(state.transitions) == 0 && len(state.chunks) > 0 {
		return
	}
	start := literal_trie_state_active_chunk_start(state)
	append(&state.chunks, Literal_Trie_State_Chunk{start = start, end = len(state.transitions)})
}

// Returns true if and only if this state is a leaf state. That is, a
// state that has no outgoing transitions.
@(private = "file")
literal_trie_state_is_leaf :: proc(state: ^Literal_Trie_State) -> bool {
	return len(state.transitions) == 0
}

// Returns an iterator over all of the chunks (including the currently
// active chunk) in this state. Since the active chunk is included, the
// iterator is guaranteed to always yield at least one chunk (although the
// chunk may be empty).
@(private)
literal_trie_state_chunks :: proc(state: ^Literal_Trie_State) -> State_Chunks_Iter {
	return {
		transitions = state.transitions[:],
		chunks = state.chunks[:],
		active = literal_trie_state_active_chunk(state),
	}
}

// Returns the active chunk as a slice of transitions.
@(private = "file")
literal_trie_state_active_chunk :: proc(state: ^Literal_Trie_State) -> []Literal_Trie_Transition {
	return state.transitions[literal_trie_state_active_chunk_start(state):]
}

// Returns the index into 'transitions' where the active chunk starts.
@(private = "file")
literal_trie_state_active_chunk_start :: proc(state: ^Literal_Trie_State) -> int {
	if len(state.chunks) == 0 {
		return 0
	}
	return state.chunks[len(state.chunks) - 1].end
}

// An iterator over all of the chunks in a state, including the active chunk.
//
// This iterator is created by `literal_trie_state_chunks`. We name this
// iterator so that we can include it in the `Literal_Trie_Frame` type for
// non-recursive trie traversal.
@(private)
State_Chunks_Iter :: struct {
	transitions:  []Literal_Trie_Transition, // Borrowed from the state.
	chunks:       []Literal_Trie_State_Chunk, // Borrowed from the state.
	chunks_index: int,
	// The active chunk, until `active_taken` is set. (A `Maybe` of a slice
	// would read an empty chunk as nil.)
	active:       []Literal_Trie_Transition, // Borrowed from the state.
	active_taken: bool,
}

@(private)
state_chunks_iter_next :: proc(it: ^State_Chunks_Iter) -> (chunk: []Literal_Trie_Transition, ok: bool) {
	if it.chunks_index < len(it.chunks) {
		c := it.chunks[it.chunks_index]
		it.chunks_index += 1
		return it.transitions[c.start:c.end], true
	}
	if !it.active_taken {
		it.active_taken = true
		return it.active, true
	}
	return nil, false
}

// A single transition in a trie to another state.
@(private)
Literal_Trie_Transition :: struct {
	byte: u8,
	next: State_ID,
}
