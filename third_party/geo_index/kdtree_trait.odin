package mln_third_party_geo_index

// The tree's coordinates, x and y in turn. Borrowed: valid until the tree is
// destroyed.
kd_tree_coords :: proc(tree: ^KD_Tree($N)) -> []N {
	return kd_tree_metadata_coords_slice(&tree.metadata, tree.buffer)
}

// The points' insertion indices, in the order of the coordinates. Borrowed:
// valid until the tree is destroyed.
kd_tree_indices :: proc(tree: ^KD_Tree($N)) -> Indices {
	return kd_tree_metadata_indices_slice(&tree.metadata, tree.buffer)
}

// The indices of the points within the bounding box, borders included, in
// memory from `allocator`.
kd_tree_range :: proc(tree: ^KD_Tree($N), min_x, min_y, max_x, max_y: N, allocator := context.allocator) -> []u32 {
	indices := kd_tree_indices(tree)
	coords := kd_tree_coords(tree)
	node_size := tree.metadata.node_size

	stack := make([dynamic]int, 0, 33, allocator)
	defer delete(stack)
	append(&stack, 0, indices_len(indices) - 1, 0)

	result := make([dynamic]u32, allocator)

	// recursively search for items in range in the kd-sorted arrays
	for len(stack) > 0 {
		axis := pop(&stack)
		right := pop(&stack)
		left := pop(&stack)

		// if we reached "tree node", search linearly
		if right - left <= int(node_size) {
			for i in left ..= right {
				x := coords[2 * i]
				y := coords[2 * i + 1]
				if x >= min_x && x <= max_x && y >= min_y && y <= max_y {
					append(&result, u32(indices_get(indices, i)))
				}
			}
			continue
		}

		// otherwise find the middle index
		m := (left + right) >> 1

		// include the middle item if it's in range
		x := coords[2 * m]
		y := coords[2 * m + 1]
		if x >= min_x && x <= max_x && y >= min_y && y <= max_y {
			append(&result, u32(indices_get(indices, m)))
		}

		// queue search in halves that intersect the query
		if (min_x <= x if axis == 0 else min_y <= y) {
			// Note: these are pushed in backwards order to what gets popped
			append(&stack, left, m - 1, 1 - axis)
		}

		if (max_x >= x if axis == 0 else max_y >= y) {
			// Note: these are pushed in backwards order to what gets popped
			append(&stack, m + 1, right, 1 - axis)
		}
	}

	return result[:]
}

// The indices of the points at most `r` away from (`qx`, `qy`), in memory from
// `allocator`.
kd_tree_within :: proc(tree: ^KD_Tree($N), qx, qy, r: N, allocator := context.allocator) -> []u32 {
	indices := kd_tree_indices(tree)
	coords := kd_tree_coords(tree)
	node_size := tree.metadata.node_size

	stack := make([dynamic]int, 0, 33, allocator)
	defer delete(stack)
	append(&stack, 0, indices_len(indices) - 1, 0)

	result := make([dynamic]u32, allocator)
	r2 := r * r

	// recursively search for items within radius in the kd-sorted arrays
	for len(stack) > 0 {
		axis := pop(&stack)
		right := pop(&stack)
		left := pop(&stack)

		// if we reached "tree node", search linearly
		if right - left <= int(node_size) {
			for i in left ..= right {
				if sq_dist(coords[2 * i], coords[2 * i + 1], qx, qy) <= r2 {
					append(&result, u32(indices_get(indices, i)))
				}
			}
			continue
		}

		// otherwise find the middle index
		m := (left + right) >> 1

		// include the middle item if it's in range
		x := coords[2 * m]
		y := coords[2 * m + 1]
		if sq_dist(x, y, qx, qy) <= r2 {
			append(&result, u32(indices_get(indices, m)))
		}

		// queue search in halves that intersect the query
		if (qx - r <= x if axis == 0 else qy - r <= y) {
			append(&stack, left, m - 1, 1 - axis)
		}

		if (qx + r >= x if axis == 0 else qy + r >= y) {
			append(&stack, m + 1, right, 1 - axis)
		}
	}
	return result[:]
}

@(private)
sq_dist :: proc(ax, ay, bx, by: $N) -> N {
	dx := ax - bx
	dy := ay - by
	return dx * dx + dy * dy
}
