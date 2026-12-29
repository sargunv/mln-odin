package mln_third_party_geo_index

// Used only in generic bodies and parametric types, which a library check without tests does
// not type-check; `@(require)` keeps them from reading as unused there.
@(require) import "base:runtime"
@(require) import "core:fmt"
@(require) import "core:slice"

// The default node size used by `r_tree_builder_make`
DEFAULT_RTREE_NODE_SIZE: u16 : 16

// A builder to create an `R_Tree`. Free it with `r_tree_builder_destroy`
// unless `r_tree_builder_finish` took it.
//
//     builder := r_tree_builder_make(f64, 3)
//     r_tree_builder_add(&builder, 0, 0, 2, 2)
//     r_tree_builder_add(&builder, 1, 1, 3, 3)
//     r_tree_builder_add(&builder, 2, 2, 4, 4)
//     tree, _ := r_tree_builder_finish(builder)
R_Tree_Builder :: struct($N: typeid) {
	data:      []u8, // Owned: 8-byte aligned, so the boxes can be written in place.
	metadata:  R_Tree_Metadata(N), // Owned.
	pos:       int,
	min_x:     N,
	min_y:     N,
	max_x:     N,
	max_y:     N,
	allocator: runtime.Allocator,
}

// A builder for `num_items` boxes with the default node size.
//
// Returns memory from `allocator`; free with `r_tree_builder_destroy`.
r_tree_builder_make :: proc($N: typeid, num_items: u32, allocator := context.allocator) -> R_Tree_Builder(N) {
	// Can't fail: the default node size is valid.
	builder, _ := r_tree_builder_make_with_node_size(N, num_items, DEFAULT_RTREE_NODE_SIZE, allocator)
	return builder
}

// A builder for `num_items` boxes. A `node_size` below 2 is an error.
//
// Returns memory from `allocator`; free with `r_tree_builder_destroy`.
r_tree_builder_make_with_node_size :: proc(
	$N: typeid,
	num_items: u32,
	node_size: u16,
	allocator := context.allocator,
) -> (
	builder: R_Tree_Builder(N),
	err: Geo_Index_Error,
) {
	metadata := r_tree_metadata_make(N, num_items, node_size, allocator) or_return
	return r_tree_builder_from_metadata(metadata, allocator), nil
}

// A builder for a tree of `metadata`, which it takes ownership of.
//
// Returns memory from `allocator`; free with `r_tree_builder_destroy`.
r_tree_builder_from_metadata :: proc(
	metadata: R_Tree_Metadata($N),
	allocator := context.allocator,
) -> R_Tree_Builder(N) {
	metadata := metadata
	data := make_aligned([]u8, r_tree_metadata_data_buffer_length(&metadata), 8, allocator)

	// header
	data[0] = 0xfb
	data[1] = (VERSION << 4) + indexable_num_type_index(N)
	slice.reinterpret([]u16, data[2:4])[0] = metadata.node_size
	slice.reinterpret([]u32, data[4:8])[0] = metadata.num_items

	return {
		data = data,
		metadata = metadata,
		min_x = max(N),
		min_y = max(N),
		max_x = min(N),
		max_y = min(N),
		allocator = allocator,
	}
}

// Frees the builder's buffer and metadata.
r_tree_builder_destroy :: proc(builder: ^R_Tree_Builder($N)) {
	delete(builder.data, builder.allocator)
	r_tree_metadata_destroy(&builder.metadata)
	builder^ = {}
}

// Adds a box and returns its index, which `r_tree_search` returns. Adding more
// boxes than the builder was made for is a bug, which crashes.
r_tree_builder_add :: proc(builder: ^R_Tree_Builder($N), min_x, min_y, max_x, max_y: N) -> u32 {
	index := builder.pos >> 2
	indices_set(r_tree_metadata_indices_slice(&builder.metadata, builder.data), index, index)
	boxes := r_tree_metadata_boxes_slice(&builder.metadata, builder.data)
	push_box(boxes, &builder.pos, min_x, min_y, max_x, max_y)

	if min_x < builder.min_x {
		builder.min_x = min_x
	}
	if min_y < builder.min_y {
		builder.min_y = min_y
	}
	if max_x > builder.max_x {
		builder.max_x = max_x
	}
	if max_y > builder.max_y {
		builder.max_y = max_y
	}

	return u32(index)
}

// Writes the box at `pos` and moves `pos` past it.
@(private = "file")
push_box :: proc(boxes: []$N, pos: ^int, min_x, min_y, max_x, max_y: N) {
	i := pos^
	boxes[i], boxes[i + 1], boxes[i + 2], boxes[i + 3] = min_x, min_y, max_x, max_y
	pos^ += 4
}

// Sorts the boxes along a Hilbert curve and returns the tree.
//
// Takes ownership of `builder`. A builder that was given another number of
// boxes than it was made for is an error, and is freed.
//
// Returns memory from the builder's allocator; free with `r_tree_destroy`.
r_tree_builder_finish :: proc(builder: R_Tree_Builder($N)) -> (tree: R_Tree(N), err: Geo_Index_Error) {
	builder := builder
	if builder.pos >> 2 != int(builder.metadata.num_items) {
		err = Geo_Index_Error_General(
			fmt.tprintf("Added %d items when expected %d.", builder.pos >> 2, builder.metadata.num_items),
		)
		r_tree_builder_destroy(&builder)
		return {}, err
	}

	tree = {
		buffer    = builder.data,
		metadata  = builder.metadata,
		allocator = builder.allocator,
	}
	num_items, node_size := int(tree.metadata.num_items), int(tree.metadata.node_size)
	if num_items <= 1 {
		// Empty or only one item, we don't even have a root node to fill
		return tree, nil
	}

	boxes, indices := r_tree_boxes(&tree), r_tree_indices(&tree)
	if num_items <= node_size {
		// only one node, skip sorting and just fill the root box
		push_box(boxes, &builder.pos, builder.min_x, builder.min_y, builder.max_x, builder.max_y)
		return tree, nil
	}

	sort_params := Sort_Params(N) {
		num_items = num_items,
		node_size = node_size,
		min_x     = builder.min_x,
		min_y     = builder.min_y,
		max_x     = builder.max_x,
		max_y     = builder.max_y,
	}
	hilbert_sort(&sort_params, boxes, indices, builder.allocator)

	// generate nodes at each tree level, bottom-up
	pos := 0
	level_bounds := tree.metadata.level_bounds[:]
	for end in level_bounds[:len(level_bounds) - 1] {
		for pos < end {
			node_index := pos

			// calculate bbox for the new node
			min_x, min_y, max_x, max_y := boxes[pos], boxes[pos + 1], boxes[pos + 2], boxes[pos + 3]
			pos += 4
			for _ in 1 ..< node_size {
				if pos >= end {
					break
				}

				if boxes[pos] < min_x {
					min_x = boxes[pos]
				}
				if boxes[pos + 1] < min_y {
					min_y = boxes[pos + 1]
				}
				if boxes[pos + 2] > max_x {
					max_x = boxes[pos + 2]
				}
				if boxes[pos + 3] > max_y {
					max_y = boxes[pos + 3]
				}
				pos += 4
			}

			// add the new node to the tree data
			indices_set(indices, builder.pos >> 2, node_index)
			push_box(boxes, &builder.pos, min_x, min_y, max_x, max_y)
		}
	}

	return tree, nil
}
