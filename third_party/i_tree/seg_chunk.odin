package mln_third_party_i_tree

import "base:runtime"

@(private)
Chunk :: struct($V: typeid) {
	buffer: [dynamic]Seg_Entity(V), // Owned.
}

// Returns memory from `allocator`; free with `chunk_destroy`.
@(private)
chunk_make :: proc($V: typeid, allocator: runtime.Allocator) -> Chunk(V) {
	return {buffer = make([dynamic]Seg_Entity(V), allocator)}
}

@(private)
chunk_is_empty :: proc(self: ^Chunk($V)) -> bool {
	return len(self.buffer) == 0
}

@(private)
chunk_entity :: proc(self: ^Chunk($V), index: int) -> ^Seg_Entity(V) {
	return &self.buffer[index]
}

@(private)
chunk_insert :: proc(self: ^Chunk($V), entity: Seg_Entity(V)) {
	append(&self.buffer, entity)
}

@(private)
chunk_clear :: proc(self: ^Chunk($V)) {
	clear(&self.buffer)
}

@(private)
chunk_destroy :: proc(self: ^Chunk($V)) {
	delete(self.buffer)
	self^ = {}
}
