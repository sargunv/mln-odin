package mln_third_party_i_overlay

import "core:slice"

import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

// How the contour walk has used a link.
@(private)
Visit_State :: enum u8 {
	Unvisited    = 0,
	Skipped      = 1,
	Hole_Visited = 2,
	Hull_Visited = 3,
}

// Reusable scratch of contour extraction. Free with
// `boolean_extraction_buffer_destroy`.
Boolean_Extraction_Buffer :: struct {
	points:  [dynamic]i_float.Int_Point, // Owned.
	visited: [dynamic]Visit_State, // Owned.
}

// Allocates later from `allocator`; free with
// `boolean_extraction_buffer_destroy`.
boolean_extraction_buffer_default :: proc(allocator := context.allocator) -> Boolean_Extraction_Buffer {
	return {points = make([dynamic]i_float.Int_Point, allocator), visited = make([dynamic]Visit_State, allocator)}
}

boolean_extraction_buffer_destroy :: proc(self: ^Boolean_Extraction_Buffer) {
	delete(self.points)
	delete(self.visited)
	self^ = {}
}

// Extracts the result of `overlay_rule`, which the graph was built for, with
// `buffer` as scratch.
//
// Returns memory from `allocator`; free with `i_shape.int_shapes_destroy`.
@(private)
overlay_graph_extract_shapes :: proc(
	self: ^Overlay_Graph,
	overlay_rule: Overlay_Rule,
	buffer: ^Boolean_Extraction_Buffer,
	allocator := context.allocator,
) -> i_shape.Int_Shapes {
	slice_filter_by_overlay_into(self.links, overlay_rule, &buffer.visited)
	shapes := overlay_graph_extract(self, overlay_rule, buffer, allocator)
	// Only now: the holes find their shapes by the shared vertices.
	if !self.options.preserve_output_collinear {
		i_shape.int_shapes_simplify_contour(&shapes)
	}
	return shapes
}

@(private = "file")
overlay_graph_extract :: proc(
	self: ^Overlay_Graph,
	overlay_rule: Overlay_Rule,
	buffer: ^Boolean_Extraction_Buffer,
	allocator := context.allocator,
) -> i_shape.Int_Shapes {
	clockwise := self.options.output_direction == .Clockwise

	shapes := make(i_shape.Int_Shapes, allocator)
	holes := make([dynamic]i_shape.Int_Contour, allocator)
	anchors := make([dynamic]Id_Segment, allocator)

	reserve(&buffer.points, len(buffer.visited))

	link_index := 0
	for link_index < len(buffer.visited) {
		if slice_is_visited(buffer.visited[:], link_index) {
			link_index += 1
			continue
		}

		// `link_index` walks 0..len(buffer.visited), and len(buffer.visited) <= len(self.links).
		left_top_link := graph_util_find_left_top_link(self.links, self.nodes, link_index, buffer.visited[:])

		link := &self.links[left_top_link]
		is_hole := overlay_rule_is_fill_top(overlay_rule, link.fill)
		visited_state: Visit_State = .Hole_Visited if is_hole else .Hull_Visited

		direction := is_hole == clockwise
		start_data := start_path_data_make(direction, link, left_top_link)

		overlay_graph_find_contour(self, &start_data, direction, visited_state, buffer.visited[:], &buffer.points)
		if !int_contour_validate(&buffer.points, self.options.min_output_area) {
			link_index += 1
			continue
		}

		contour := slice.clone_to_dynamic(buffer.points[:], allocator)

		if is_hole {
			left_bottom := contour[1] if clockwise else contour[0]
			v_segment := int_contour_left_bottom_segment_from(&contour, left_bottom)

			assert(v_segment == int_contour_left_bottom_segment(&contour))
			append(&anchors, Id_Segment{contour_index = contour_index_make_hole(len(holes)), v_segment = v_segment})
			append(&holes, contour)
		} else {
			shape := make(i_shape.Int_Shape, 0, 1, allocator)
			append(&shape, contour)
			append(&shapes, shape)
		}
	}

	dynamic_join_sorted_holes(&shapes, holes, anchors, clockwise)

	return shapes
}

// Walks the closed tour from `start_data`, turning `clockwise` at every
// node, marking its links `visited_state` and collecting its points.
@(private)
overlay_graph_find_contour :: proc(
	self: ^Overlay_Graph,
	start_data: ^Start_Path_Data,
	clockwise: bool,
	visited_state: Visit_State,
	visited: []Visit_State,
	points: ^[dynamic]i_float.Int_Point,
) {
	link_id := start_data.link_id
	node_id := start_data.node_id
	last_node_id := start_data.last_node_id

	slice_visit_edge(visited, link_id, visited_state)
	clear(points)
	append(points, start_data.begin)

	last_link_id := graph_util_next_link(self.links, self.nodes, link_id, last_node_id, !clockwise, visited)

	// Find a closed tour
	for link_id != last_link_id {
		link_id = graph_util_next_link(self.links, self.nodes, link_id, node_id, clockwise, visited)

		link := &self.links[link_id]
		node_id = int_contour_push_node_and_get_other(points, link, node_id)

		slice_visit_edge(visited, link_id, visited_state)
	}
}

// Where a contour walk starts.
@(private)
Start_Path_Data :: struct {
	begin:        i_float.Int_Point,
	node_id:      int,
	link_id:      int,
	last_node_id: int,
}

// The walk along `link` from `a` to `b` when `direction`, else from `b` to `a`.
@(private)
start_path_data_make :: proc(direction: bool, link: ^Overlay_Link, link_id: int) -> Start_Path_Data {
	if direction {
		return {begin = link.b.point, node_id = link.a.id, link_id = link_id, last_node_id = link.b.id}
	}
	return {begin = link.a.point, node_id = link.b.id, link_id = link_id, last_node_id = link.a.id}
}

// Whether the contour has at least three points and an area of at least
// `min_output_area`.
@(private)
int_contour_validate :: proc(self: ^[dynamic]i_float.Int_Point, min_output_area: u64) -> bool {
	if len(self) < 3 {
		return false
	}

	if min_output_area == 0 {
		return true
	}
	return i_float.i64_unsigned_abs(i_shape.unsafe_area(self[:])) >> 1 >= min_output_area
}

// Appends the end of `link` at `node_id` and returns the other end's node.
@(private)
int_contour_push_node_and_get_other :: proc(
	self: ^[dynamic]i_float.Int_Point,
	link: ^Overlay_Link,
	node_id: int,
) -> int {
	if link.a.id == node_id {
		append(self, link.a.point)
		return link.b.id
	}
	append(self, link.b.point)
	return link.a.id
}

@(private)
visit_state_make :: proc(skipped: bool) -> Visit_State {
	return .Skipped if skipped else .Unvisited
}

@(private)
slice_is_visited :: proc(self: []Visit_State, index: int) -> bool {
	return self[index] != .Unvisited
}

@(private)
slice_is_not_visited :: proc(self: []Visit_State, index: int) -> bool {
	return self[index] == .Unvisited
}

@(private)
slice_visit_edge :: proc(self: []Visit_State, index: int, state: Visit_State) {
	self[index] = state
}

// The index of the leftmost-top unvisited link leaving the left node of the
// link `link_index`, which must be direct.
@(private)
graph_util_find_left_top_link :: proc(
	links: []Overlay_Link,
	nodes: []Overlay_Node,
	link_index: int,
	visited: []Visit_State,
) -> int {
	top := &links[link_index]
	node := &nodes[top.a.id]

	assert(overlay_link_is_direct(top))

	switch &n in node {
	case [2]int:
		return graph_util_find_left_top_link_on_bridge(links, &n)
	case [dynamic]int:
		return graph_util_find_left_top_link_on_indices(links, top, link_index, n[:], visited)
	}
	return link_index
}

@(private = "file")
graph_util_find_left_top_link_on_indices :: proc(
	links: []Overlay_Link,
	link: ^Overlay_Link,
	link_index: int,
	indices: []int,
	visited: []Visit_State,
) -> int {
	top_index := link_index
	top := link

	// find most top link

	for i in indices {
		if i == link_index {
			continue
		}
		candidate := &links[i]
		if !overlay_link_is_direct(candidate) ||
		   i_float.triangle_is_clockwise(top.a.point, top.b.point, candidate.b.point) ||
		   slice_is_visited(visited, i) {
			continue
		}

		top_index = i
		top = candidate
	}

	return top_index
}

@(private = "file")
graph_util_find_left_top_link_on_bridge :: proc(links: []Overlay_Link, bridge: ^[2]int) -> int {
	l0, l1 := &links[bridge[0]], &links[bridge[1]]
	return bridge[0] if i_float.triangle_is_clockwise(l0.a.point, l0.b.point, l1.b.point) else bridge[1]
}

// The link to take after `link_id` at the node `node_id`: a bridge's other
// link, or the unvisited link nearest by rotation (`clockwise` or not).
@(private)
graph_util_next_link :: proc(
	links: []Overlay_Link,
	nodes: []Overlay_Node,
	link_id: int,
	node_id: int,
	clockwise: bool,
	visited: []Visit_State,
) -> int {
	node := &nodes[node_id]
	switch &n in node {
	case [2]int:
		return n[1] if n[0] == link_id else n[0]
	case [dynamic]int:
		return graph_util_find_nearest_link_to(links, link_id, node_id, clockwise, n[:], visited)
	}
	return link_id
}

// Assumes: `indices` comes from a cross node built by the graph builder, so
// every element is a valid index into `links`, and at least one of them is
// still unvisited when we enter.
@(private = "file")
graph_util_find_nearest_link_to :: proc(
	links: []Overlay_Link,
	target_index: int,
	node_id: int,
	clockwise: bool,
	indices: []int,
	visited: []Visit_State,
) -> int {
	is_first := true
	first_index := 0
	second_index := max(int)
	pos := 0
	for link_index, i in indices {
		if slice_is_not_visited(visited, link_index) {
			if is_first {
				first_index = link_index
				is_first = false
			} else {
				second_index = link_index
				pos = i
				break
			}
		}
	}

	if second_index == max(int) {
		return first_index
	}

	target := &links[target_index]
	c, a: i_float.Int_Point
	if target.a.id == node_id {
		c, a = target.a.point, target.b.point
	} else {
		c, a = target.b.point, target.a.point
	}

	b := overlay_link_other(&links[first_index], node_id).point
	vector_solver := nearest_vector_make(c, a, b, first_index, clockwise)

	// add second vector
	nearest_vector_add(&vector_solver, overlay_link_other(&links[second_index], node_id).point, second_index)

	// check the rest vectors
	for link_index in indices[pos + 1:] {
		if slice_is_not_visited(visited, link_index) {
			p := overlay_link_other(&links[link_index], node_id).point
			nearest_vector_add(&vector_solver, p, link_index)
		}
	}

	return vector_solver.best_id
}
