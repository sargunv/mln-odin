package mln_engine

import "base:intrinsics"
import "base:runtime"
import "mln:support"

// Bounded, optionally weighted O(1) LRU cache shared across storage and
// worker caches.
//
// `map_` finds an entry's node in `nodes`, a pool whose nodes link into a list
// from the least to the most recently used entry.
//
// What only the memory cache calls is built with its feature, `memory-cache`,
// and in test builds, whose tests call all of it.

// The value and the weight of an entry of `Lru`.
@(private)
Lru_Map :: struct($V: typeid) {
	cached: V, // Owned.
	weight: u64,
}

// An entry of an `Lru`, or a free node of its pool.
@(private = "file")
Lru_Node :: struct($K, $V: typeid) {
	key:   K, // Owned.
	entry: Lru_Map(V),
	// The nodes used just before and just after this one, as positions in
	// `nodes`; `nodes[0]` for the list's ends. A free node links the next free
	// one through `next`, 0 for none.
	prev:  int,
	next:  int,
}

// An O(1) least-recently-used cache bounded by both total entry weight
// (`budget`) and entry count (`max_entries`).
//
// It owns its keys and values: `destroy_k`/`destroy_v` drop each one it lets go
// of, except the value that `lru_remove` hands to the caller. They run with
// `context.allocator` set to the cache's `allocator`, whoever changes or
// destroys the cache, so a key or value that owns memory comes from there. Free
// it with `lru_destroy`.
@(private)
Lru :: struct($K, $V: typeid) {
	// The position in `nodes` of each key's entry. Its keys are the nodes',
	// which own them.
	map_:        map[K]int `debug:"map"`, // Owned.
	// `nodes[0]` holds no entry: its `next` is the least recently used entry
	// and its `prev` the most recently used one.
	nodes:       [dynamic]Lru_Node(K, V), // Owned.
	// The first free node; 0 for none.
	free_node:   int,
	weight:      u64,
	budget:      u64,
	max_entries: int,
	// Drops a key the cache drops; nil when `K` owns nothing.
	destroy_k:   proc(key: ^K),
	// Drops a value the cache drops; nil when `V` owns nothing.
	destroy_v:   proc(value: ^V),
	allocator:   runtime.Allocator,
}

// A cache bounded by entry count (`max_entries`) with unbounded weight.
// Returns memory from `allocator`; free with `lru_destroy`.
@(private)
@(require_results)
lru_with_capacity :: proc(
	$K, $V: typeid,
	max_entries: int,
	destroy_k: proc(key: ^K),
	destroy_v: proc(value: ^V),
	allocator := context.allocator,
) -> Lru(K, V) {
	return lru_with_limits(K, V, max(u64), max_entries, destroy_k, destroy_v, allocator)
}

when ODIN_TEST || FEATURE_MEMORY_CACHE {
	// A cache bounded by total weight (`budget`) with unbounded entry count.
	// Returns memory from `allocator`; free with `lru_destroy`.
	@(private)
	@(require_results)
	lru_with_budget :: proc(
		$K, $V: typeid,
		budget: u64,
		destroy_k: proc(key: ^K),
		destroy_v: proc(value: ^V),
		allocator := context.allocator,
	) -> Lru(K, V) {
		return lru_with_limits(K, V, budget, max(int), destroy_k, destroy_v, allocator)
	}
}

// A cache bounded by both total weight (`budget`) and entry count
// (`max_entries`). Returns memory from `allocator`; free with `lru_destroy`.
@(private)
@(require_results)
lru_with_limits :: proc(
	$K, $V: typeid,
	budget: u64,
	max_entries: int,
	destroy_k: proc(key: ^K),
	destroy_v: proc(value: ^V),
	allocator := context.allocator,
) -> Lru(K, V) {
	nodes := make([dynamic]Lru_Node(K, V), allocator)
	append(&nodes, Lru_Node(K, V){})
	return {
		map_ = make(map[K]int, allocator),
		nodes = nodes,
		budget = budget,
		max_entries = max_entries,
		destroy_k = destroy_k,
		destroy_v = destroy_v,
		allocator = allocator,
	}
}

// Drops every entry, the most recently used first, and frees the cache's
// memory.
@(private)
lru_destroy :: proc(self: ^Lru($K, $V)) {
	lru_destroy_entries(self)
	delete(self.map_)
	delete(self.nodes)
	self^ = {}
}

// Looks up `key` and marks it most recently used without cloning `key`; nil
// if the cache has none. Borrowed: valid until the cache changes.
@(private)
lru_get :: proc(self: ^Lru($K, $V), key: K) -> ^V {
	node := self.map_[key] or_else 0
	if node == 0 {
		return nil
	}
	lru_to_back(self, node)
	return &self.nodes[node].entry.cached
}

// Inserts or replaces `key` with `value` and `weight`, evicting least
// recently used entries until both `budget` and `max_entries` hold. A
// replaced entry keeps the key the cache has and drops `key`.
//
// Rejects entries whose own `weight` exceeds `budget` (or when
// `max_entries == 0`), removing any prior entry for `key` and returning
// `false`.
//
// Takes ownership of `key` and `value`, a rejected entry's too: what they own
// is from the cache's allocator.
@(private)
lru_try_insert :: proc(self: ^Lru($K, $V), key: K, value: V, weight: u64) -> bool {
	key_, value_ := key, value
	if self.max_entries == 0 || weight > self.budget {
		if old, ok := lru_remove(self, key_); ok {
			lru_destroy_value(self, &old)
		}
		lru_destroy_value(self, &value_)
		lru_destroy_key(self, &key_)
		return false
	}
	if node, ok := self.map_[key_]; ok {
		lru_to_back(self, node)
		old := self.nodes[node].entry
		self.nodes[node].entry = {value_, weight}
		lru_destroy_key(self, &key_)
		self.weight = intrinsics.saturating_sub(self.weight, old.weight)
		lru_destroy_value(self, &old.cached)
	} else {
		node = self.free_node
		if node != 0 {
			self.free_node = self.nodes[node].next
		} else {
			node = len(self.nodes)
			append(&self.nodes, Lru_Node(K, V){})
		}
		self.nodes[node].key = key_
		self.nodes[node].entry = {value_, weight}
		lru_attach_back(self, node)
		self.map_[key_] = node
	}
	self.weight = intrinsics.saturating_add(self.weight, weight)
	for self.weight > self.budget || len(self.map_) > self.max_entries {
		evicted := lru_pop_front(self) or_break
		self.weight = intrinsics.saturating_sub(self.weight, evicted)
	}
	return true
}

// Removes `key` from the cache if present, dropping the cache's key; the
// caller owns the value it returns.
@(private)
lru_remove :: proc(self: ^Lru($K, $V), key: K) -> (value: V, ok: bool) {
	node := self.map_[key] or_return
	k, entry := lru_remove_entry(self, node)
	lru_destroy_key(self, &k)
	self.weight = intrinsics.saturating_sub(self.weight, entry.weight)
	return entry.cached, true
}

when ODIN_TEST || FEATURE_MEMORY_CACHE {
	// Updates the weight budget and evicts oldest entries until the cache
	// fits.
	@(private)
	lru_set_budget :: proc(self: ^Lru($K, $V), budget: u64) {
		self.budget = budget
		if budget == 0 {
			lru_clear(self)
			return
		}
		for self.weight > self.budget {
			evicted := lru_pop_front(self) or_break
			self.weight = intrinsics.saturating_sub(self.weight, evicted)
		}
	}

	// `lru_values`'s iterator: the values from the least to the most recently
	// used, by address. Borrows the cache, which must not change while it is
	// used.
	@(private)
	Lru_Values_Iter :: struct($K, $V: typeid) {
		lru:  ^Lru(K, V), // Borrowed: valid until the iteration ends.
		// The next value's node; 0 at the end.
		node: int,
	}

	// Visits every cached value mutably without changing recency order.
	@(private)
	@(require_results)
	lru_values :: proc(self: ^Lru($K, $V)) -> Lru_Values_Iter(K, V) {
		return {self, self.nodes[0].next if len(self.nodes) > 0 else 0}
	}

	@(private)
	lru_values_next :: proc(it: ^Lru_Values_Iter($K, $V)) -> (value: ^V, ok: bool) {
		if it.node == 0 {
			return nil, false
		}
		node := &it.lru.nodes[it.node]
		it.node = node.next
		return &node.entry.cached, true
	}

	// Removes all entries, dropping them in `lru_destroy`'s order.
	@(private)
	lru_clear :: proc(self: ^Lru($K, $V)) {
		lru_destroy_entries(self)
		self.weight = 0
	}
}

// Removes the least recently used entry and drops it, returning its weight.
// `ok` is false when the cache is empty.
@(private = "file")
lru_pop_front :: proc(self: ^Lru($K, $V)) -> (weight: u64, ok: bool) {
	if len(self.map_) == 0 {
		return 0, false
	}
	key, entry := lru_remove_entry(self, self.nodes[0].next)
	lru_destroy_key(self, &key)
	lru_destroy_value(self, &entry.cached)
	return entry.weight, true
}

// Marks the entry at `node` most recently used.
@(private = "file")
lru_to_back :: proc(self: ^Lru($K, $V), node: int) {
	lru_detach_node(self, node)
	lru_attach_back(self, node)
}

// Takes `node` out of the list.
@(private = "file")
lru_detach_node :: proc(self: ^Lru($K, $V), node: int) {
	prev, next := self.nodes[node].prev, self.nodes[node].next
	self.nodes[prev].next = next
	self.nodes[next].prev = prev
}

// Puts `node`, which is in no list, at the most recently used end.
@(private = "file")
lru_attach_back :: proc(self: ^Lru($K, $V), node: int) {
	last := self.nodes[0].prev
	self.nodes[node].prev, self.nodes[node].next = last, 0
	self.nodes[last].next = node
	self.nodes[0].prev = node
}

// Takes the entry at `node` out of the map, the list and the pool, and hands it
// to the caller.
@(private = "file")
lru_remove_entry :: proc(self: ^Lru($K, $V), node: int) -> (key: K, entry: Lru_Map(V)) {
	key, entry = self.nodes[node].key, self.nodes[node].entry
	delete_key(&self.map_, key)
	lru_detach_node(self, node)
	self.nodes[node] = {
		next = self.free_node,
	}
	self.free_node = node
	return key, entry
}

@(private = "file")
lru_destroy_entries :: proc(self: ^Lru($K, $V)) {
	for len(self.map_) > 0 {
		key, entry := lru_remove_entry(self, self.nodes[0].prev)
		lru_destroy_key(self, &key)
		lru_destroy_value(self, &entry.cached)
	}
}

// Drops a key the cache lets go of, from the cache's allocator.
@(private = "file")
lru_destroy_key :: proc(self: ^Lru($K, $V), key: ^K) {
	if self.destroy_k != nil {
		support.destroy_with(key, self.destroy_k, self.allocator)
	}
}

// Drops a value the cache lets go of, from the cache's allocator.
@(private = "file")
lru_destroy_value :: proc(self: ^Lru($K, $V), value: ^V) {
	if self.destroy_v != nil {
		support.destroy_with(value, self.destroy_v, self.allocator)
	}
}
