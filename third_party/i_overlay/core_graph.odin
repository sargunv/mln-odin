package mln_third_party_i_overlay

import "core:slice"

// The edges that an overlay rule keeps of the subject and clip polygons, as links
// between the points where they meet. The result's contours are its closed walks.
//
// It is a view of a graph builder's nodes and links: never store one.
@(private)
Overlay_Graph :: struct {
	options: Int_Overlay_Options,
	nodes:   []Overlay_Node, // Borrowed: valid until the graph builder builds again or is destroyed.
	links:   []Overlay_Link, // Borrowed: valid until the graph builder builds again or is destroyed.
}

// The indices of the links meeting at a point of the graph: `[2]int` when
// exactly two do. Free with `overlay_node_destroy`.
@(private)
Overlay_Node :: union #no_nil {
	[2]int,
	[dynamic]int,
}

// The node of the links `indices`. Returns memory from `allocator`; free with
// `overlay_node_destroy`.
// impl(GraphNode)
@(private)
overlay_node_with_indices :: proc(
	$T: typeid,
	indices: []int,
	allocator := context.allocator,
) -> T where T ==
	Overlay_Node {
	if len(indices) == 2 {
		return [2]int{indices[0], indices[1]}
	}
	return slice.clone_to_dynamic(indices, allocator)
}

@(private)
overlay_node_destroy :: proc(self: ^Overlay_Node) {
	if cross, ok := self.([dynamic]int); ok {
		delete(cross)
	}
	self^ = [2]int{}
}
