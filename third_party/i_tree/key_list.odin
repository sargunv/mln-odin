package mln_third_party_i_tree

import "core:slice"
import "mln:support"

// A sorted list of keys that expire: each query first drops the keys whose
// expiration is not after its time.
//
// `expiration` is when a key expires and `cmp` the order of the keys.
Key_Exp_List :: struct($K, $E, $V: typeid) {
	buffer:     [dynamic]Key_Entity(K, V), // Owned.
	min_exp:    E,
	expiration: proc(key: K) -> E,
	cmp:        proc(a, b: K) -> slice.Ordering,
}

// Returns memory from `allocator`; free with `key_exp_list_destroy`.
key_exp_list_make :: proc(
	$K, $E, $V: typeid,
	capacity: int,
	expiration: proc(key: K) -> E,
	cmp: proc(a, b: K) -> slice.Ordering,
	allocator := context.allocator,
) -> Key_Exp_List(K, E, V) {
	return Key_Exp_List(K, E, V) {
		buffer = make([dynamic]Key_Entity(K, V), 0, capacity, allocator),
		min_exp = max(E),
		expiration = expiration,
		cmp = cmp,
	}
}

key_exp_list_reserve_capacity :: proc(self: ^Key_Exp_List($K, $E, $V), capacity: int) {
	if capacity > cap(self.buffer) {
		reserve(&self.buffer, capacity)
	}
}

// impl(KeyExpCollection)
key_exp_list_insert :: proc(self: ^Key_Exp_List($K, $E, $V), key: K, val: V, time_: E) {
	key_exp_list_clear_expired(self, time_)
	self.min_exp = min(self.min_exp, self.expiration(key))
	inject_at(&self.buffer, key_exp_list_search(self, key), Key_Entity(K, V){key = key, val = val})
}

// impl(KeyExpCollection)
key_exp_list_first_less :: proc(self: ^Key_Exp_List($K, $E, $V), time_: E, default: V, key: K) -> V {
	key_exp_list_clear_expired(self, time_)
	index := key_exp_list_search(self, key)
	return self.buffer[index - 1].val if index > 0 else default
}

// The value of the key that `f` calls equal, else of the greatest below it, else
// `default`. `f` orders a key, given `data`, against the place searched for.
// impl(KeyExpCollection)
key_exp_list_first_less_or_equal_by :: proc(
	self: ^Key_Exp_List($K, $E, $V),
	time_: E,
	default: V,
	$f: proc(key: K, data: $D) -> slice.Ordering,
	data: D,
) -> V {
	key_exp_list_clear_expired(self, time_)
	index, found := binary_search_keys_by(self.buffer[:], f, data)
	if found {
		return self.buffer[index].val
	}
	return self.buffer[index - 1].val if index > 0 else default
}

// impl(KeyExpCollection)
key_exp_list_clear :: proc(self: ^Key_Exp_List($K, $E, $V)) {
	self.min_exp = max(E)
	clear(&self.buffer)
}

@(private = "file")
key_exp_list_clear_expired :: proc(self: ^Key_Exp_List($K, $E, $V), time_: E) {
	if self.min_exp > time_ {
		return
	}
	new_min_exp := max(E)
	kept := 0
	for entity in self.buffer {
		exp := self.expiration(entity.key)
		if exp > time_ {
			new_min_exp = min(new_min_exp, exp)
			self.buffer[kept] = entity
			kept += 1
		}
	}
	resize(&self.buffer, kept)
	self.min_exp = new_min_exp
}

key_exp_list_destroy :: proc(self: ^Key_Exp_List($K, $E, $V)) {
	delete(self.buffer)
	self^ = {}
}

// The index of `key`, or where it would be inserted.
@(private = "file")
key_exp_list_search :: proc(self: ^Key_Exp_List($K, $E, $V), key: K) -> int {
	Search :: struct {
		cmp: proc(a, b: K) -> slice.Ordering,
		key: K,
	}
	index, _ := binary_search_keys_by(self.buffer[:], proc(e: K, s: Search) -> slice.Ordering {
		return s.cmp(e, s.key)
	}, Search{self.cmp, key})
	return index
}

// The index of a key that `f` calls equal, else (`found` is false) the index
// where one would be inserted.
@(private = "file")
binary_search_keys_by :: proc(
	buffer: []Key_Entity($K, $V),
	$f: proc(key: K, data: $D) -> slice.Ordering,
	data: D,
) -> (
	index: int,
	found: bool,
) {
	return support.binary_search_by(buffer, data, proc(e: Key_Entity(K, V), data: D) -> slice.Ordering {
		return f(e.key, data)
	})
}
