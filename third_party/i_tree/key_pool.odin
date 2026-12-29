package mln_third_party_i_tree

import "base:runtime"

// The nodes of a tree. `unused` holds the indices of the free ones.
@(private)
Pool :: struct($K, $V: typeid) {
	buffer: [dynamic]Node(K, V), // Owned.
	unused: [dynamic]u32, // Owned.
}

// Returns memory from `allocator`; free with `pool_destroy`.
@(private)
pool_make :: proc($K, $V: typeid, capacity: int, allocator: runtime.Allocator) -> Pool(K, V) {
	capacity_ := max(capacity, 8)
	store := Pool(K, V) {
		buffer = make([dynamic]Node(K, V), 0, capacity_, allocator),
		unused = make([dynamic]u32, 0, capacity_, allocator),
	}
	pool_reserve(&store, capacity_)
	return store
}

@(private)
pool_reserve :: proc(self: ^Pool($K, $V), additional: int) {
	assert(additional > 0)
	first := len(self.buffer)
	list_reserve(&self.buffer, additional)
	resize(&self.buffer, first + additional)
	list_reserve(&self.unused, additional)
	#reverse for _, i in self.buffer[first:] {
		append(&self.unused, u32(first + i))
	}
}

@(private)
pool_get_free_index :: proc(self: ^Pool($K, $V)) -> u32 {
	if len(self.unused) == 0 {
		pool_reserve(self, cap(self.unused))
	}
	return pop(&self.unused)
}

@(private)
pool_put_back :: proc(self: ^Pool($K, $V), index: u32) {
	list_push(&self.unused, index)
}

@(private)
pool_destroy :: proc(self: ^Pool($K, $V)) {
	delete(self.buffer)
	delete(self.unused)
	self^ = {}
}

// Makes room for `additional` more, at least doubling the capacity:
// `pool_get_free_index` grows the pool by the capacity of the free list.
@(private = "file")
list_reserve :: proc(v: ^[dynamic]$T, additional: int) {
	required := len(v) + additional
	if cap(v) >= required {
		return
	}
	MIN_NON_ZERO_CAP :: 8 when size_of(T) == 1 else 4 when size_of(T) <= 1024 else 1
	reserve(v, max(cap(v) * 2, required, MIN_NON_ZERO_CAP))
}

@(private = "file")
list_push :: proc(v: ^[dynamic]$T, value: T) {
	list_reserve(v, 1)
	append(v, value)
}
