package mln_third_party_i_overlay

import "core:slice"

// The graph of a string overlay: a view of a graph builder's nodes and links,
// never stored. Extracting lines consumes the links' fills.
@(private)
String_Graph :: struct {
	nodes: [][dynamic]int, // Borrowed: valid until the graph builder builds again or is destroyed.
	links: []Overlay_Link, // Borrowed: valid until the graph builder builds again or is destroyed.
}

// The node of the links `indices`. Returns memory from `allocator`; free with
// `delete`.
// impl(GraphNode)
@(private)
dynamic_with_indices :: proc($T: typeid, indices: []int, allocator := context.allocator) -> T where T == [dynamic]int {
	return slice.clone_to_dynamic(indices, allocator)
}

// Frees a string graph node, the `destroy_node` of a string overlay's graph
// builder.
@(private)
string_graph_node_destroy :: proc(node: ^[dynamic]int) {
	delete(node^)
	node^ = nil
}
