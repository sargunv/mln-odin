package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"
import i_key_sort "mln:third_party/i_key_sort"

// Joins the links at shared points: rebuilds the nodes, one per distinct
// link end point in point order, each holding the indices of the links
// starting there and then of those ending there, and sets every link's
// `a.id` and `b.id` to its nodes. The links must be sorted by `a`.
// `ends_buffer` is scratch.
@(private)
graph_builder_build_nodes_and_connect_links :: proc(self: ^Graph_Builder($C, $N), ends_buffer: ^[dynamic]End) {
	n := len(self.links)
	if n == 0 {
		return
	}

	graph_builder_build_ends(self, ends_buffer)

	for &node in self.nodes {
		self.destroy_node(&node)
	}
	clear(&self.nodes)
	reserve(&self.nodes, n)

	ai := 0
	bi := 0
	indices := &self.indices

	for ai < n || bi < n {
		clear(indices)
		// The least point that has no node yet.
		point: i_float.Int_Point
		switch {
		case bi == n:
			point = self.links[ai].a.point
		case ai == n:
			point = self.ends[bi].point
		case:
			a, b := self.links[ai].a.point, self.ends[bi].point
			point = a if i_float.int_point_cmp(a, b) == .Less else b
		}

		node_id := len(self.nodes)

		for ai < n && self.links[ai].a.point == point {
			self.links[ai].a.id = node_id
			append(indices, ai)
			ai += 1
		}

		for bi < n && self.ends[bi].point == point {
			link_index := self.ends[bi].index
			self.links[link_index].b.id = node_id
			append(indices, link_index)
			bi += 1
		}

		assert(len(indices) != 0)
		append(&self.nodes, graph_node_with_indices(N, indices[:], self.allocator))
	}
}

// Rebuilds `ends`: every link's `b` end with the link's index, sorted by
// point. `ends_buffer` is scratch.
@(private = "file")
graph_builder_build_ends :: proc(self: ^Graph_Builder($C, $N), ends_buffer: ^[dynamic]End) {
	clear(&self.ends)
	reserve(&self.ends, len(self.links))
	for link, i in self.links {
		append(&self.ends, End{index = i, point = link.b.point})
	}
	i_key_sort.sort_by_two_keys_and_buffer(
		self.ends[:],
		ends_buffer,
		proc(e: ^End) -> i32 {return e.point.x},
		proc(e: ^End) -> i32 {return e.point.y},
	)
}
