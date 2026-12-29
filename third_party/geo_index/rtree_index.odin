// Package geo_index has two immutable spatial indexes, each stored in one byte
// buffer: `R_Tree` for boxes and `KD_Tree` for points. It follows the geo-index
// crate 0.4.0 (MIT or Apache-2.0), and the buffers are those of the JavaScript
// libraries flatbush and kdbush.
//
// Make a tree with a builder (`r_tree_builder_make`, `kd_tree_builder_make`),
// then search it with `r_tree_search`, `kd_tree_range` or `kd_tree_within`. NaN
// coordinates are not supported.
package mln_third_party_geo_index

// Used only in generic bodies and parametric types, which a library check without tests does
// not type-check; `@(require)` keeps them from reading as unused there.
@(require) import "base:runtime"
@(require) import "core:slice"

// The sizes of a tree. `N` is the coordinate type. Free it with
// `r_tree_metadata_destroy` unless a builder took it.
R_Tree_Metadata :: struct($N: typeid) {
	node_size:           u16,
	num_items:           u32,
	num_nodes:           int,
	level_bounds:        [dynamic]int, // Owned.
	nodes_byte_length:   int,
	indices_byte_length: int,
}

// The metadata of a tree of `num_items` boxes. A `node_size` below 2 is an
// error.
//
// Returns memory from `allocator`; free with `r_tree_metadata_destroy`.
r_tree_metadata_make :: proc(
	$N: typeid,
	num_items: u32,
	node_size: u16,
	allocator := context.allocator,
) -> (
	metadata: R_Tree_Metadata(N),
	err: Geo_Index_Error,
) {
	if node_size < 2 {
		return {}, Geo_Index_Error_General("assertion failed: (2..=65535).contains(&node_size)")
	}

	num_nodes, level_bounds := compute_num_nodes(num_items, node_size, allocator)

	indices_bytes_per_element := 2 if num_nodes < 16384 else 4
	nodes_byte_length := num_nodes * 4 * size_of(N)
	indices_byte_length := num_nodes * indices_bytes_per_element

	return {
			node_size = node_size,
			num_items = num_items,
			num_nodes = num_nodes,
			level_bounds = level_bounds,
			nodes_byte_length = nodes_byte_length,
			indices_byte_length = indices_byte_length,
		},
		nil
}

r_tree_metadata_destroy :: proc(metadata: ^R_Tree_Metadata($N)) {
	delete(metadata.level_bounds)
	metadata^ = {}
}

// The size of the tree's buffer in bytes.
r_tree_metadata_data_buffer_length :: proc(metadata: ^R_Tree_Metadata($N)) -> int {
	return 8 + metadata.nodes_byte_length + metadata.indices_byte_length
}

// The boxes in a tree's buffer `data`, which must be 8-byte aligned. Borrowed:
// valid as long as `data`.
r_tree_metadata_boxes_slice :: proc(metadata: ^R_Tree_Metadata($N), data: []u8) -> []N {
	return slice.reinterpret([]N, data[8:8 + metadata.nodes_byte_length])
}

// The indices in a tree's buffer `data`. Borrowed: valid as long as `data`.
r_tree_metadata_indices_slice :: proc(metadata: ^R_Tree_Metadata($N), data: []u8) -> Indices {
	start := 8 + metadata.nodes_byte_length
	return indices_make(data[start:start + metadata.indices_byte_length], metadata.num_nodes)
}

// An immutable R-tree of boxes. `r_tree_builder_finish` makes it; free it with
// `r_tree_destroy`.
R_Tree :: struct($N: typeid) {
	buffer:    []u8, // Owned: 8-byte aligned, so the boxes can be read in place.
	metadata:  R_Tree_Metadata(N), // Owned.
	allocator: runtime.Allocator,
}

// Frees the tree's buffer and metadata.
r_tree_destroy :: proc(tree: ^R_Tree($N)) {
	delete(tree.buffer, tree.allocator)
	r_tree_metadata_destroy(&tree.metadata)
	tree^ = {}
}
