package mln_third_party_geo_index

// Used only in generic bodies and parametric types, which a library check without tests does
// not type-check; `@(require)` keeps them from reading as unused there.
@(require) import "base:runtime"
@(require) import "core:slice"

// The sizes of a tree. `N` is the coordinate type.
KD_Tree_Metadata :: struct($N: typeid) {
	node_size:            u16,
	num_items:            u32,
	indices_byte_size:    int,
	pad_coords_byte_size: int,
	coords_byte_size:     int,
}

// The metadata of a tree of `num_items` points. A `node_size` below 2 is an
// error.
kd_tree_metadata_make :: proc(
	$N: typeid,
	num_items: u32,
	node_size: u16,
) -> (
	metadata: KD_Tree_Metadata(N),
	err: Geo_Index_Error,
) {
	if node_size < 2 {
		return {}, Geo_Index_Error_General("assertion failed: (2..=65535).contains(&node_size)")
	}

	coords_byte_size := int(num_items) * 2 * size_of(N)
	indices_bytes_per_element := 2 if num_items < 65536 else 4
	indices_byte_size := int(num_items) * indices_bytes_per_element
	pad_coords_byte_size := (8 - (indices_byte_size % 8)) % 8

	return {
			node_size = node_size,
			num_items = num_items,
			indices_byte_size = indices_byte_size,
			pad_coords_byte_size = pad_coords_byte_size,
			coords_byte_size = coords_byte_size,
		},
		nil
}

// The size of the tree's buffer in bytes.
kd_tree_metadata_data_buffer_length :: proc(metadata: ^KD_Tree_Metadata($N)) -> int {
	return KDBUSH_HEADER_SIZE + metadata.coords_byte_size + metadata.indices_byte_size + metadata.pad_coords_byte_size
}

// The coordinates in a tree's buffer `data`, which must be 8-byte aligned.
// Borrowed: valid as long as `data`.
kd_tree_metadata_coords_slice :: proc(metadata: ^KD_Tree_Metadata($N), data: []u8) -> []N {
	start := KDBUSH_HEADER_SIZE + metadata.indices_byte_size + metadata.pad_coords_byte_size
	return slice.reinterpret([]N, data[start:start + metadata.coords_byte_size])
}

// The indices in a tree's buffer `data`. Borrowed: valid as long as `data`.
kd_tree_metadata_indices_slice :: proc(metadata: ^KD_Tree_Metadata($N), data: []u8) -> Indices {
	indices_buf := data[KDBUSH_HEADER_SIZE:KDBUSH_HEADER_SIZE + metadata.indices_byte_size]

	if metadata.num_items < 65536 {
		return slice.reinterpret([]u16, indices_buf)
	}
	return slice.reinterpret([]u32, indices_buf)
}

// An immutable k-d tree of points. `kd_tree_builder_finish` makes it; free it
// with `kd_tree_destroy`.
KD_Tree :: struct($N: typeid) {
	buffer:    []u8, // Owned: 8-byte aligned, so the coordinates can be read in place.
	metadata:  KD_Tree_Metadata(N),
	allocator: runtime.Allocator,
}

// Frees the tree's buffer.
kd_tree_destroy :: proc(tree: ^KD_Tree($N)) {
	delete(tree.buffer, tree.allocator)
	tree^ = {}
}
