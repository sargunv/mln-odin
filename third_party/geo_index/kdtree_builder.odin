package mln_third_party_geo_index

// Used only in generic bodies and parametric types, which a library check without tests does
// not type-check; `@(require)` keeps them from reading as unused there.
@(require) import "base:runtime"
@(require) import "core:c/libc"
@(require) import "core:fmt"
@(require) import "core:math"
@(require) import "core:slice"

@(require) import "mln:support"

// Default node size in `kd_tree_builder_make`.
DEFAULT_KDTREE_NODE_SIZE: u16 : 64

// A builder to create a `KD_Tree`. Free it with `kd_tree_builder_destroy`
// unless `kd_tree_builder_finish` took it.
KD_Tree_Builder :: struct($N: typeid) {
	data:      []u8, // Owned: 8-byte aligned, so the coordinates can be written in place.
	metadata:  KD_Tree_Metadata(N),
	pos:       int,
	allocator: runtime.Allocator,
}

// A builder for `num_items` points with the default node size.
//
// Returns memory from `allocator`; free with `kd_tree_builder_destroy`.
kd_tree_builder_make :: proc($N: typeid, num_items: u32, allocator := context.allocator) -> KD_Tree_Builder(N) {
	// Can't fail: the default node size is valid.
	builder, _ := kd_tree_builder_make_with_node_size(N, num_items, DEFAULT_KDTREE_NODE_SIZE, allocator)
	return builder
}

// A builder for `num_items` points. A `node_size` below 2 is an error.
//
// Returns memory from `allocator`; free with `kd_tree_builder_destroy`.
kd_tree_builder_make_with_node_size :: proc(
	$N: typeid,
	num_items: u32,
	node_size: u16,
	allocator := context.allocator,
) -> (
	builder: KD_Tree_Builder(N),
	err: Geo_Index_Error,
) {
	metadata := kd_tree_metadata_make(N, num_items, node_size) or_return
	return kd_tree_builder_from_metadata(metadata, allocator), nil
}

// A builder for a tree of `metadata`.
//
// Returns memory from `allocator`; free with `kd_tree_builder_destroy`.
kd_tree_builder_from_metadata :: proc(
	metadata: KD_Tree_Metadata($N),
	allocator := context.allocator,
) -> KD_Tree_Builder(N) {
	metadata := metadata
	data := make_aligned([]u8, kd_tree_metadata_data_buffer_length(&metadata), 8, allocator)

	// header
	data[0] = KDBUSH_MAGIC
	data[1] = (KDBUSH_VERSION << 4) + indexable_num_type_index(N)
	slice.reinterpret([]u16, data[2:4])[0] = metadata.node_size
	slice.reinterpret([]u32, data[4:8])[0] = metadata.num_items

	return {data = data, metadata = metadata, allocator = allocator}
}

// Frees the builder's buffer.
kd_tree_builder_destroy :: proc(builder: ^KD_Tree_Builder($N)) {
	delete(builder.data, builder.allocator)
	builder^ = {}
}

// Adds a point and returns its index, which the searches return. Adding more
// points than the builder was made for is a bug, which crashes.
kd_tree_builder_add :: proc(builder: ^KD_Tree_Builder($N), x, y: N) -> u32 {
	pos := builder.pos
	index := pos >> 1
	indices_set(kd_tree_metadata_indices_slice(&builder.metadata, builder.data), index, index)
	coords := kd_tree_metadata_coords_slice(&builder.metadata, builder.data)
	coords[pos], coords[pos + 1] = x, y
	builder.pos += 2

	return u32(index)
}

// Sorts the points and returns the tree. A builder of no points gives an empty
// tree.
//
// Takes ownership of `builder`. A builder that was given another number of
// points than it was made for is an error, and is freed.
//
// Returns memory from the builder's allocator; free with `kd_tree_destroy`.
kd_tree_builder_finish :: proc(builder: KD_Tree_Builder($N)) -> (tree: KD_Tree(N), err: Geo_Index_Error) {
	builder := builder
	if builder.pos >> 1 != int(builder.metadata.num_items) {
		err = Geo_Index_Error_General(
			fmt.tprintf("Added %d items when expected %d.", builder.pos >> 1, builder.metadata.num_items),
		)
		kd_tree_builder_destroy(&builder)
		return {}, err
	}

	tree = {
		buffer    = builder.data,
		metadata  = builder.metadata,
		allocator = builder.allocator,
	}

	// kd-sort both arrays for efficient search
	sort_(
		kd_tree_indices(&tree),
		kd_tree_coords(&tree),
		int(tree.metadata.node_size),
		0,
		int(tree.metadata.num_items) - 1,
		0,
	)

	return tree, nil
}

@(private = "file")
sort_ :: proc(ids: Indices, coords: []$N, node_size: int, left: int, right: int, axis: int) {
	if right - left <= node_size {
		return
	}

	// middle index
	m := (left + right) >> 1

	// sort ids and coords around the middle index so that the halves lie either left/right or
	// top/bottom correspondingly (taking turns)
	select(ids, coords, m, left, right, axis)

	// recursively kd-sort first half and second half on the opposite axis
	sort_(ids, coords, node_size, left, m - 1, 1 - axis)
	sort_(ids, coords, node_size, m + 1, right, 1 - axis)
}

// Custom Floyd-Rivest selection algorithm: sort ids and coords so that [left..k-1] items are
// smaller than k-th item (on either x or y axis)
@(private = "file")
select :: proc(ids: Indices, coords: []$N, k: int, left: int, right: int, axis: int) {
	left, right := left, right
	for right > left {
		if right - left > 600 {
			n := f64(right - left + 1)
			m := f64(k - left + 1)
			z := libc.log(n)
			s := 0.5 * math.exp((2.0 * z) / 3.0)
			sd := 0.5 * math.sqrt((z * s * (n - s)) / n) * (-1.0 if m - n / 2.0 < 0.0 else 1.0)
			new_left := max(left, support.saturating_cast(int, support.floor(f64(k) - (m * s) / n + sd)))
			new_right := min(right, support.saturating_cast(int, support.floor(f64(k) + ((n - m) * s) / n + sd)))
			select(ids, coords, k, new_left, new_right, axis)
		}

		t := coords[2 * k + axis]
		i := left
		j := right

		swap_item(ids, coords, left, k)
		if coords[2 * right + axis] > t {
			swap_item(ids, coords, left, right)
		}

		for i < j {
			swap_item(ids, coords, i, j)
			i += 1
			j -= 1
			for coords[2 * i + axis] < t {
				i += 1
			}
			for coords[2 * j + axis] > t {
				j -= 1
			}
		}

		if coords[2 * left + axis] == t {
			swap_item(ids, coords, left, j)
		} else {
			j += 1
			swap_item(ids, coords, j, right)
		}

		if j <= k {
			left = j + 1
		}
		if k <= j {
			right = j - 1
		}
	}
}

@(private = "file")
swap_item :: proc(ids: Indices, coords: []$N, i, j: int) {
	indices_swap(ids, i, j)
	slice.swap(coords, 2 * i, 2 * j)
	slice.swap(coords, 2 * i + 1, 2 * j + 1)
}
