package mln_third_party_mlt_core

import "core:slice"

// Disjoint sets with quick union.
//
// Owns its arrays; free it with `quick_union_uf_destroy`.
Quick_Union_Uf :: struct {
	link_parent: [dynamic]int,
	payload:     [dynamic]Maybe(Union_By_Size),
}

// Returns memory from `allocator`; free it with `quick_union_uf_destroy`.
@(require_results)
quick_union_uf_clone :: proc(self: ^Quick_Union_Uf, allocator := context.allocator) -> Quick_Union_Uf {
	return {
		link_parent = slice.clone_to_dynamic(self.link_parent[:], allocator),
		payload = slice.clone_to_dynamic(self.payload[:], allocator),
	}
}

// Adds a set of one key, and returns the key.
quick_union_uf_insert :: proc(self: ^Quick_Union_Uf, data: Union_By_Size) -> int {
	key := len(self.payload)
	append(&self.link_parent, key)
	append(&self.payload, data)
	return key
}

// Joins the sets of the two keys. Returns whether they were different sets.
quick_union_uf_union :: proc(self: ^Quick_Union_Uf, key0: int, key1: int) -> bool {
	k0 := quick_union_uf_find(self, key0)
	k1 := quick_union_uf_find(self, key1)
	if k0 == k1 {
		return false
	}

	// A set's root always holds its payload.
	v0, ok0 := self.payload[k0].?
	v1, ok1 := self.payload[k1].?
	if !ok0 || !ok1 {
		return false
	}
	self.payload[k0] = nil
	self.payload[k1] = nil

	parent, child: int
	val: Union_By_Size
	switch r in union_by_size_union(v0, v1) {
	case Union_Result_Left:
		parent, child, val = k0, k1, Union_By_Size(r)
	case Union_Result_Right:
		parent, child, val = k1, k0, Union_By_Size(r)
	}
	self.payload[parent] = val
	self.link_parent[child] = parent

	return true
}

// The root of the key's set, which stands for the set.
quick_union_uf_find :: proc(self: ^Quick_Union_Uf, key: int) -> int {
	k := key
	p := self.link_parent[k]
	for p != k {
		pp := self.link_parent[p]
		self.link_parent[k] = pp
		k = p
		p = pp
	}
	return k
}

// The payload of the key's set. Borrowed: valid until the sets change.
quick_union_uf_get :: proc(self: ^Quick_Union_Uf, key: int) -> ^Union_By_Size {
	value, _ := &self.payload[quick_union_uf_find(self, key)].?
	return value
}

// One set per payload. Returns memory from `allocator`; free it with
// `quick_union_uf_destroy`.
@(require_results)
quick_union_uf_from_iter :: proc(iterator: []Union_By_Size, allocator := context.allocator) -> Quick_Union_Uf {
	uf := Quick_Union_Uf {
		link_parent = make([dynamic]int, allocator),
		payload     = make([dynamic]Maybe(Union_By_Size), allocator),
	}
	quick_union_uf_extend(&uf, iterator)
	return uf
}

// Adds one set per payload.
quick_union_uf_extend :: proc(self: ^Quick_Union_Uf, iterable: []Union_By_Size) {
	for v in iterable {
		quick_union_uf_insert(self, v)
	}
}

quick_union_uf_destroy :: proc(self: ^Quick_Union_Uf) {
	delete(self.link_parent)
	delete(self.payload)
	self^ = {}
}
