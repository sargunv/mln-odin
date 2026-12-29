package mln_third_party_geo_index

// Used only in generic bodies and parametric types, which a library check without tests does
// not type-check; `@(require)` keeps them from reading as unused there.
@(require) import "core:container/queue"

// The boxes of the tree, four numbers each: the inserted ones, then the
// internal nodes'. Borrowed: valid until the tree is destroyed.
r_tree_boxes :: proc(tree: ^R_Tree($N)) -> []N {
	return r_tree_metadata_boxes_slice(&tree.metadata, tree.buffer)
}

// For each box, its insertion index, or for an internal node's the position of
// its first child's box. Borrowed: valid until the tree is destroyed.
r_tree_indices :: proc(tree: ^R_Tree($N)) -> Indices {
	return r_tree_metadata_indices_slice(&tree.metadata, tree.buffer)
}

// The indices of the inserted boxes that intersect the given box, borders
// included, in memory from `allocator`.
r_tree_search :: proc(tree: ^R_Tree($N), min_x, min_y, max_x, max_y: N, allocator := context.allocator) -> []u32 {
	boxes := r_tree_boxes(tree)
	indices := r_tree_indices(tree)
	if len(boxes) == 0 {
		return nil
	}

	q: queue.Queue(int)
	queue.init(&q, int(tree.metadata.node_size), allocator)
	defer queue.destroy(&q)
	results := make([dynamic]u32, allocator)

	// The root is the last box.
	if len(boxes) >= 4 {
		queue.push_back(&q, len(boxes) - 4)
	}
	for node_index in queue.pop_front_safe(&q) {
		// find the end index of the node
		end := min(
			node_index + int(tree.metadata.node_size) * 4,
			upper_bound(node_index, tree.metadata.level_bounds[:]),
		)

		// search through child nodes
		for pos := node_index; pos < end; pos += 4 {
			node_min_x := boxes[pos]
			node_min_y := boxes[pos + 1]
			node_max_x := boxes[pos + 2]
			node_max_y := boxes[pos + 3]

			// check if the query box disjoint with the node box
			if max_x < node_min_x || max_y < node_min_y || min_x > node_max_x || min_y > node_max_y {
				continue
			}

			index := indices_get(indices, pos >> 2)

			if node_index >= int(tree.metadata.num_items) * 4 {
				queue.push_back(&q, index) // node; add it to the search queue
			} else {
				append(&results, u32(index)) // leaf item
			}
		}
	}

	return results[:]
}
