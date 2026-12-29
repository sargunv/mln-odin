package mln_third_party_i_overlay

import "core:slice"

import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

// Configuration for clipping lines with rules to determine inclusion or
// exclusion based on boundary and inversion.
Clip_Rule :: struct {
	// If true, inverts the clipping area selection, affecting which lines are
	// included in the output.
	invert:            bool,
	// If true, includes boundary lines in the clipping result. When combined
	// with `invert`, this toggles whether lines on the boundary are
	// considered inside or outside.
	boundary_included: bool,
}

// Walks the graph's clipped string links into paths, consuming their fills.
// Returns memory from `allocator`; free each path, then the array.
@(private)
string_graph_into_clip_string_lines :: proc(self: String_Graph, allocator := context.allocator) -> i_shape.Int_Paths {
	paths := make(i_shape.Int_Paths, allocator)

	links := self.links
	nodes := self.nodes

	link_index := 0
	sub_path := make([dynamic]i_float.Int_Point, allocator)
	defer delete(sub_path)
	for link_index < len(links) {
		link := &links[link_index]
		fill := link.fill & CLIP_ALL
		if fill == 0 {
			link_index += 1
			continue
		}

		// if false we must revert path after build
		is_out_node := overlay_link_visit(link)
		append(&sub_path, link.a.point)
		append(&sub_path, link.b.point)
		a := link.b
		for {
			a = string_graph_find_next_point(nodes, links, a, is_out_node) or_break
			append(&sub_path, a.point)
		}

		if !is_out_node {
			slice.reverse(sub_path[:])
		}

		append(&paths, slice.clone_to_dynamic(sub_path[:], allocator))
		clear(&sub_path)
	}
	return paths
}

@(private = "file")
string_graph_find_next_point :: proc(
	nodes: [][dynamic]int,
	links: []Overlay_Link,
	a: Id_Point,
	is_out_node: bool,
) -> (
	next: Id_Point,
	ok: bool,
) {
	for index in nodes[a.id] {
		link := &links[index]
		b := overlay_link_other(link, a.id)
		is_forward := is_out_node == (i_float.int_point_cmp(a.point, b.point) == .Greater)
		if overlay_link_visit_if_possible(link, is_forward) {
			return b, true
		}
	}
	return
}

@(private = "file")
CLIP_BACK: Segment_Fill : STRING_BACK_CLIP << 2
@(private = "file")
CLIP_FORWARD: Segment_Fill : STRING_FORWARD_CLIP << 2
@(private = "file")
CLIP_ALL: Segment_Fill : CLIP_BACK | CLIP_FORWARD

@(private = "file")
overlay_link_visit_if_possible :: proc(self: ^Overlay_Link, is_forward: bool) -> bool {
	direction := CLIP_FORWARD if is_forward else CLIP_BACK
	is_possible := self.fill & direction != 0
	self.fill &~= direction
	return is_possible
}

@(private = "file")
overlay_link_visit :: proc(self: ^Overlay_Link) -> bool {
	is_back := self.fill & CLIP_BACK == CLIP_BACK
	if is_back {
		self.fill &~= CLIP_BACK
	} else {
		self.fill = 0
	}
	return is_back
}

// Clips the open path `path` by the polygons `self`, filled by `fill_rule`.
//
// Returns the clipped sections of the path, in memory from `allocator`;
// free each path, then the array.
int_clip_clip_path :: proc(
	self: Int_Shape_Resource,
	path: []i_float.Int_Point,
	fill_rule: Fill_Rule,
	clip_rule: Clip_Rule,
	allocator := context.allocator,
) -> i_shape.Int_Paths {
	overlay := string_overlay_from_shape(self, allocator)
	string_overlay_add_string_path(&overlay, path)
	return string_overlay_clip_string_lines(overlay, fill_rule, clip_rule, allocator)
}
