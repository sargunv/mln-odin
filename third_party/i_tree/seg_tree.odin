package mln_third_party_i_tree

import "base:intrinsics"

// A segment tree of values over ranges of `R` that expire: an iteration drops
// the values whose expiration is before its time.
//
// `expiration` is when a value expires.
Seg_Exp_Tree :: struct($R, $E, $V: typeid) {
	layout:     Layout(R),
	chunks:     [dynamic]Chunk(V), // Owned.
	expiration: proc(val: V) -> E,
}

// `ok` is false when the range spans fewer than 31 values. Returns memory from
// `allocator`; free with `seg_exp_tree_destroy`.
seg_exp_tree_make :: proc(
	$R, $E, $V: typeid,
	range: Seg_Range(R),
	expiration: proc(val: V) -> E,
	allocator := context.allocator,
) -> (
	tree: Seg_Exp_Tree(R, E, V),
	ok: bool,
) {
	layout := layout_make(range.min, range.max) or_return
	count := layout_count(&layout)

	chunks := make([dynamic]Chunk(V), count, allocator)
	for &chunk in chunks {
		chunk = chunk_make(V, allocator)
	}

	return Seg_Exp_Tree(R, E, V){layout = layout, chunks = chunks, expiration = expiration}, true
}

seg_exp_tree_destroy :: proc(self: ^Seg_Exp_Tree($R, $E, $V)) {
	for &chunk in self.chunks {
		chunk_destroy(&chunk)
	}
	delete(self.chunks)
	self^ = {}
}

@(private = "file")
seg_exp_tree_chunk :: proc(self: ^Seg_Exp_Tree($R, $E, $V), index: int) -> ^Chunk(V) {
	return &self.chunks[index]
}

seg_exp_tree_insert_by_range :: proc(self: ^Seg_Exp_Tree($R, $E, $V), range: Seg_Range(R), val: V) {
	mask := layout_insert_mask(&self.layout, range.min, range.max)
	entity := Seg_Entity(V) {
		val  = val,
		mask = mask,
	}
	bit_iter := Bit_Iter{mask}
	for index in bit_iter_next(&bit_iter) {
		chunk_insert(seg_exp_tree_chunk(self, index), entity)
	}
}

// The values whose ranges meet `range`, each once, dropping on the way those
// whose expiration is before `time`. The iterator borrows the tree until its
// last `seg_exp_tree_iterator_next`.
seg_exp_tree_iter_by_range :: proc(
	self: ^Seg_Exp_Tree($R, $E, $V),
	range: Seg_Range(R),
	time_: E,
) -> Seg_Exp_Tree_Iterator(R, E, V) {
	mask := layout_intersect_mask(&self.layout, range.min, range.max)
	iter := Seg_Exp_Tree_Iterator(R, E, V) {
		tree     = self,
		time     = time_,
		mask     = mask,
		bit_iter = Bit_Iter{mask},
	}
	iter.i0 = seg_exp_tree_iterator_find_next_not_empty_chunk(&iter)
	return iter
}

seg_exp_tree_clear :: proc(self: ^Seg_Exp_Tree($R, $E, $V)) {
	for &chunk in self.chunks {
		chunk_clear(&chunk)
	}
}

// The iterator that `seg_exp_tree_iter_by_range` returns;
// `seg_exp_tree_iterator_next` steps it.
Seg_Exp_Tree_Iterator :: struct($R, $E, $V: typeid) {
	tree:     ^Seg_Exp_Tree(R, E, V), // Borrowed: valid until the iteration ends.
	time:     E,
	i0:       int,
	i1:       int,
	mask:     u64,
	bit_iter: Bit_Iter,
}

@(private = "file")
seg_exp_tree_iterator_find_next_not_empty_chunk :: proc(self: ^Seg_Exp_Tree_Iterator($R, $E, $V)) -> int {
	for next in bit_iter_next(&self.bit_iter) {
		if !chunk_is_empty(seg_exp_tree_chunk(self.tree, next)) {
			return next
		}
	}
	return max(int)
}

seg_exp_tree_iterator_next :: proc(self: ^Seg_Exp_Tree_Iterator($R, $E, $V)) -> (val: V, ok: bool) {
	for self.i0 < len(self.tree.chunks) {
		chunk := seg_exp_tree_chunk(self.tree, self.i0)
		i := self.i1
		for i < len(chunk.buffer) {
			item := chunk_entity(chunk, i)^

			if self.tree.expiration(item.val) < self.time {
				unordered_remove(&chunk.buffer, i)
				continue
			}
			i += 1

			// we must return same pair only once,
			first_index := int(intrinsics.count_trailing_zeros(item.mask & self.mask))

			// we will return only for first index
			if first_index == self.i0 {
				self.i1 = i
				return item.val, true
			}
		}

		self.i0 = seg_exp_tree_iterator_find_next_not_empty_chunk(self)
		self.i1 = 0
	}

	return
}
