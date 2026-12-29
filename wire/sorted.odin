package mln_wire

import "base:intrinsics"

// Hash maps and sets written in key order, so that the same value always
// encodes to the same bytes. `map_write` writes ordered keys that way; these
// procs are for a field or a caller that asks for the order, and take only
// ordered keys.

// For a map, `wire:"with=mln_wire.sorted_map"`.
sorted_map_write :: proc(self: ^map[$K]$V, w: ^Writer) where intrinsics.type_is_ordered(K) {
	map_write(self, w)
}

// Reads into a map from `context.allocator`.
sorted_map_read :: proc($M: typeid/map[$K]$V, r: ^Reader) -> (value: M, ok: bool) {
	return map_read(M, r)
}

// For a set, `wire:"with=mln_wire.set"`.
set_write :: proc(self: ^map[$T]struct{}, w: ^Writer) where intrinsics.type_is_ordered(T) {
	map_write(self, w)
}

// Reads into a map from `context.allocator`.
set_read :: proc($M: typeid/map[$T]struct{}, r: ^Reader) -> (value: M, ok: bool) {
	return map_read(M, r)
}
