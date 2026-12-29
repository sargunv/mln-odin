package mln_third_party_regex

// A sparse set used for representing ordered NFA states.
//
// This supports constant time addition and membership testing. Clearing an
// entire set can also be done in constant time. Iteration yields elements in
// the order in which they were inserted. The cost is that the capacity of the
// set needs to be known up front.
//
// The data structure is based on: https://research.swtch.com/sparse, but
// doesn't use uninitialized memory. Searches reuse their sets, so the initial
// allocation cost is bearable.
//
// Free with `sparse_set_destroy`.
@(private)
Sparse_Set :: struct {
	// The number of elements currently in this set.
	len:    int,
	// Dense contains the ids in the order in which they were inserted.
	dense:  [dynamic]State_ID, // Owned.
	// Sparse maps ids to their location in dense.
	//
	// A state ID is in the set if and only if
	// sparse[id] < len && id == dense[sparse[id]].
	//
	// Note that these are indices into 'dense'. It's a little weird to use
	// `State_ID` here, but our length can never exceed the bounds of `State_ID`
	// (enforced by `sparse_set_resize`), which is half the size of an `int`.
	sparse: [dynamic]State_ID, // Owned.
}

// Create a new sparse set with the given capacity.
//
// Sparse sets have a fixed size and they cannot grow: `sparse_set_insert`
// returns false for more distinct elements than the capacity.
//
// A capacity bigger than `STATE_ID_LIMIT` is clamped to it. Returns memory from
// `allocator`; free with `sparse_set_destroy`.
@(private)
sparse_set_make :: proc(capacity: int, allocator := context.allocator) -> Sparse_Set {
	set := Sparse_Set {
		dense  = make([dynamic]State_ID, allocator),
		sparse = make([dynamic]State_ID, allocator),
	}
	sparse_set_resize(&set, capacity)
	return set
}

// Resizes this sparse set to have the new capacity given.
//
// This set is automatically cleared.
//
// A capacity bigger than `STATE_ID_LIMIT` is clamped to it.
@(private)
sparse_set_resize :: proc(set: ^Sparse_Set, new_capacity: int) {
	capacity := min(new_capacity, STATE_ID_LIMIT)
	sparse_set_clear(set)
	resize(&set.dense, capacity)
	resize(&set.sparse, capacity)
}

// Returns true if and only if this set is empty.
@(private)
sparse_set_is_empty :: proc(set: ^Sparse_Set) -> bool {
	return set.len == 0
}

// Insert the state ID value into this set and return true if the given
// state ID was not previously in this set.
//
// If the given value is already in this set, then this is a no-op.
//
// In a full set, this returns false and leaves the set unchanged.
@(private)
sparse_set_insert :: #force_inline proc(set: ^Sparse_Set, id: State_ID) -> bool {
	if sparse_set_contains(set, id) {
		return false
	}

	i := set.len
	if i >= len(set.dense) {
		return false
	}
	// OK since the capacity is at most STATE_ID_LIMIT.
	index := State_ID(i)
	set.dense[index] = id
	set.sparse[id] = index
	set.len += 1
	return true
}

// Returns true if and only if this set contains the given value.
@(private)
sparse_set_contains :: proc(set: ^Sparse_Set, id: State_ID) -> bool {
	index := set.sparse[id]
	return int(index) < set.len && set.dense[index] == id
}

// Clear this set such that it has no members.
@(private)
sparse_set_clear :: proc(set: ^Sparse_Set) {
	set.len = 0
}

// The members of the set in insertion order. Borrowed: valid until the set is
// next changed.
@(private)
sparse_set_iter :: proc(set: ^Sparse_Set) -> []State_ID {
	return set.dense[:set.len]
}

// Frees the set.
@(private)
sparse_set_destroy :: proc(set: ^Sparse_Set) {
	delete(set.dense)
	delete(set.sparse)
	set^ = {}
}
