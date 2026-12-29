package mln_third_party_regex

import "base:runtime"
import "core:slice"

// The constants of the FNV-1a hash.
@(private = "file")
PRIME: u64 : 1099511628211
@(private = "file")
INIT: u64 : 14695981039346656037

// A bounded hash map where the key is a sequence of NFA transitions and the
// value is a pre-existing NFA state ID. Daciuk's algorithm uses it to construct
// an (almost) minimal automaton for large Unicode character classes in linear
// time.
//
// It is a cache rather than a true map: inserting a new entry may remove an old
// entry. That has less overhead than `map` and bounds the memory by the number
// of slots. The only effect of losing an entry is that the resulting NFA may be
// bigger than it otherwise would be.
//
// The caller hashes a key once, with `utf8_bounded_map_hash`, for both the
// lookup and the insertion.
//
// It is quite possible that there is a better way to approach this problem. For
// example, if there happens to be a very common state that collides with a lot
// of less frequent states, then we could wind up with very poor caching
// behavior. Ad hoc experiments suggest that it is good enough.
//
// Free with `utf8_bounded_map_destroy`.
@(private)
Utf8_Bounded_Map :: struct {
	// The current version of this map. Only entries with matching versions
	// are considered during lookups. If an entry is found with a mismatched
	// version, then the map behaves as if the entry does not exist.
	//
	// This makes it possible to clear the map by simply incrementing the
	// version number instead of actually deallocating any storage.
	version:   u16,
	// The total number of entries this map can store.
	capacity:  int,
	// The actual entries, keyed by hash. Collisions between different states
	// result in the old state being dropped.
	map_:      [dynamic]Utf8_Bounded_Entry `debug:"map"`, // Owned, the keys too.
	allocator: runtime.Allocator,
}

// An entry in this map. The zero value is an empty one.
@(private = "file")
Utf8_Bounded_Entry :: struct {
	// The version of the map used to produce this entry. If this entry's
	// version does not match the current version of the map, then the map
	// should behave as if this entry does not exist.
	version: u16,
	// The key, which is a sorted sequence of non-overlapping NFA transitions.
	key:     [dynamic]Nfa_Transition, // Owned.
	// The state ID corresponding to the state containing the transitions in
	// this entry.
	val:     State_ID,
}

// Create a new bounded map with the given capacity, at least 1. The map will
// never grow beyond the given size.
//
// Note that this does not allocate. Instead, callers must call
// `utf8_bounded_map_clear` before using this map, which allocates from
// `allocator` if necessary. This avoids the need to pay for the allocation of
// this map when compiling regexes that lack large Unicode character classes.
//
// Free it with `utf8_bounded_map_destroy`.
@(private)
utf8_bounded_map_make :: proc(capacity: int, allocator := context.allocator) -> Utf8_Bounded_Map {
	return {capacity = max(capacity, 1), map_ = make([dynamic]Utf8_Bounded_Entry, allocator), allocator = allocator}
}

// Clear this map of all entries, but permit the reuse of allocation
// if possible.
//
// This must be called before the map can be used.
@(private)
utf8_bounded_map_clear :: proc(m: ^Utf8_Bounded_Map) {
	if len(m.map_) == 0 {
		utf8_bounded_map_reset_entries(m)
		return
	}
	m.version += 1
	// If we loop back to version 0, then we forcefully clear the
	// entire map. Otherwise, it might be possible to incorrectly
	// match entries used to generate other NFAs.
	if m.version == 0 {
		utf8_bounded_map_reset_entries(m)
	}
}

// Makes every entry an empty one and frees the old keys.
@(private = "file")
utf8_bounded_map_reset_entries :: proc(m: ^Utf8_Bounded_Map) {
	for &entry in m.map_ {
		delete(entry.key)
	}
	clear(&m.map_)
	resize(&m.map_, m.capacity)
}

// Return a hash of the given transitions, an index into the map's slots: 0
// before the first `utf8_bounded_map_clear`.
@(private)
utf8_bounded_map_hash :: proc(m: ^Utf8_Bounded_Map, key: []Nfa_Transition) -> int {
	if len(m.map_) == 0 {
		return 0
	}
	h := INIT
	for t in key {
		h = (h ~ u64(t.start)) * PRIME
		h = (h ~ u64(t.end)) * PRIME
		h = (h ~ u64(t.next)) * PRIME
	}
	return int(h % u64(len(m.map_)))
}

// Retrieve the cached state ID corresponding to the given key. `ok` is false if
// there is none. `hash_` must be the key's `utf8_bounded_map_hash`.
@(private)
utf8_bounded_map_get :: proc(m: ^Utf8_Bounded_Map, key: []Nfa_Transition, hash_: int) -> (val: State_ID, ok: bool) {
	entry := &m.map_[hash_]
	if entry.version != m.version {
		return
	}
	// There may be a hash collision, so we need to confirm real equality.
	if !slice.equal(entry.key[:], key) {
		return
	}
	return entry.val, true
}

// Add a cached state to this map with the given key. Callers should ensure that
// `state_id` points to a state that contains precisely the NFA transitions
// given. `hash_` must be the key's `utf8_bounded_map_hash`.
//
// Takes ownership of `key`, which must come from the map's allocator.
@(private)
utf8_bounded_map_set :: proc(m: ^Utf8_Bounded_Map, key: [dynamic]Nfa_Transition, hash_: int, state_id: State_ID) {
	entry := &m.map_[hash_]
	delete(entry.key)
	entry^ = {
		version = m.version,
		key     = key,
		val     = state_id,
	}
}

@(private)
utf8_bounded_map_destroy :: proc(m: ^Utf8_Bounded_Map) {
	for &entry in m.map_ {
		delete(entry.key)
	}
	delete(m.map_)
	m^ = {}
}
