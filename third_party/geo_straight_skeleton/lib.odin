// Package geo_straight_skeleton computes the straight skeleton of polygons with
// holes in f64, robust against simultaneous events. It follows the
// geo-straight-skeleton crate 0.1.1 (MIT or Apache-2.0), which is checked
// against CGAL, and gives the same bits.
//
// `skeleton_build` returns the `Skeleton`, one face per input edge, or the
// `Skeleton_Error` that says why it refused the polygon. A point is `[2]f64{x,
// y}`; a skeleton vertex is `[3]f64{x, y, time}`.
package mln_third_party_geo_straight_skeleton

import "core:mem"
import "core:slice"

import "mln:support"

// The straight skeleton of a polygon with holes.
Skeleton :: struct {
	// Skeleton vertices as `[x, y, time]`. The first entries are the input points, in input order
	// (closing points removed, rings one after another, `time` = 0); the skeleton nodes follow.
	// `time` is the offset distance at which the wavefront reaches the vertex, in input units.
	vertices:  [dynamic][3]f64, // Owned.
	// One face per input edge: `faces[k]` belongs to the edge that starts at input point `k`
	// (and ends at the next point of the same ring).
	faces:     [dynamic]Face, // Owned.
	// For every vertex, the representative of the input points treated as one
	// point (duplicates, rings touching at a vertex); skeleton nodes represent
	// themselves.
	same:      [dynamic]int, // Owned.
	allocator: mem.Allocator,
}

// The face swept by one input edge.
Face :: struct {
	// Indices of the edge's two input points, oriented so that the polygon interior lies on the
	// left (counter-clockwise outer ring, clockwise holes). For a ring given in the opposite
	// orientation this is `(k + 1, k)` instead of `(k, k + 1)`.
	edge:     Face_Edge,
	// Vertex indices of the face, counter-clockwise, starting with `edge.end` and ending with
	// `edge.start` (the same order as CGAL's straight skeleton faces). A zero-length input edge
	// (consecutive duplicate points) gets the two-vertex face `[edge.end, edge.start]`.
	vertices: [dynamic]int, // Owned (by the skeleton's allocator).
}

// The indices of an edge's two input points.
Face_Edge :: struct {
	start: int,
	end:   int,
}

// An interior arc of the skeleton, `a < b`.
Skeleton_Arcs_Result :: struct {
	a: int,
	b: int,
}

// Why a polygon was rejected; nil is success. Rings are numbered as given (0 = outer ring);
// point and edge indices count within the ring, closing point excluded (edge `k` starts at point
// `k`).
Skeleton_Error :: union {
	Skeleton_Error_Empty_Input,
	Skeleton_Error_Too_Few_Vertices,
	Skeleton_Error_Non_Finite,
	Skeleton_Error_Zero_Area,
	Skeleton_Error_Self_Intersection,
	Skeleton_Error_Hole_Outside,
	Skeleton_Error_Nested_Hole,
	Skeleton_Error_Numerical,
}

// No rings were given.
Skeleton_Error_Empty_Input :: struct {}

// A ring has fewer than three distinct points.
Skeleton_Error_Too_Few_Vertices :: struct {
	ring: int,
}

// A coordinate is NaN or infinite.
Skeleton_Error_Non_Finite :: struct {
	ring:  int,
	// The point within the ring.
	index: int,
}

// A ring has (almost) zero area: all its points are collinear.
Skeleton_Error_Zero_Area :: struct {
	ring: int,
}

// Two edges cross, overlap, or touch away from a vertex shared by both rings; or two rings
// that share a vertex overlap there.
Skeleton_Error_Self_Intersection :: struct {
	// Ring of the first edge.
	ring_a: int,
	// First edge, by the index of its first point.
	edge_a: int,
	// Ring of the second edge.
	ring_b: int,
	// Second edge, by the index of its first point.
	edge_b: int,
}

// A hole is not inside the outer ring.
Skeleton_Error_Hole_Outside :: struct {
	ring: int,
}

// A hole lies inside another hole.
Skeleton_Error_Nested_Hole :: struct {
	// The inner hole.
	ring:  int,
	// The hole containing it.
	outer: int,
}

// The computation failed numerically (a bug: please report the input).
Skeleton_Error_Numerical :: struct {}

// A node with no output vertex yet.
@(private = "file")
NO_VERTEX :: max(int)

skeleton_destroy :: proc(self: ^Skeleton) {
	delete(self.vertices)
	for &f in self.faces {
		delete(f.vertices)
	}
	delete(self.faces)
	delete(self.same)
	self^ = {}
}

// Compute the straight skeleton of a polygon.
//
// `rings[0]` is the outer boundary, the other rings are holes. Rings may be given in either
// orientation (they are fixed internally), with or without a closing point equal to the first
// point. Consecutive duplicate points are ignored. Collinear points are kept: each one gets its
// own face, separated from its neighbour by a skeleton arc perpendicular to the edge (CGAL does
// the same).
//
// Returns memory from `allocator` (also used for scratch); free with `skeleton_destroy`. Nothing
// is allocated when an error is returned.
skeleton_build :: proc(
	rings: [][dynamic][2]f64,
	allocator := context.allocator,
) -> (
	skeleton: Skeleton,
	err: Skeleton_Error,
) {
	prep := prepare(rings, allocator) or_return
	defer prepared_destroy(&prep)
	eng := engine_make(prep.rings[:], allocator)
	out, eng_err := engine_run(eng, prep.touch_groups[:])
	defer output_destroy(&out)
	if eng_err != .None {
		return {}, Skeleton_Error_Numerical{}
	}
	// computed edge -> (start node, end node)
	edge_nodes := make([dynamic]Assemble_Edge_Node, allocator)
	defer delete(edge_nodes)
	comp_edges := make([dynamic]Comp_Edge, allocator)
	defer delete(comp_edges)
	base: u32
	for ring, r in prep.rings {
		n := u32(len(ring))
		for j in 0 ..< n {
			append(&edge_nodes, Assemble_Edge_Node{base + j, base + (j + 1) % n})
			append(&comp_edges, prep.edges[r][j])
		}
		base += n
	}
	n_input_nodes := int(base)
	// the face areas must add up to the polygon: a cheap guard against a wrong
	// result
	ring_areas := -0.0
	for r in prep.rings {
		ring_areas += ring_area2(r[:])
	}
	polygon_area := ring_areas * 0.5
	canon := make([]u32, n_input_nodes, allocator)
	defer delete(canon, allocator)
	for &c, i in canon {
		c = u32(i)
	}
	for g in prep.touch_groups {
		for v in g {
			canon[v] = u32(g[0])
		}
	}
	node_faces, face_err := assemble(out.nodes[:], out.arcs[:], edge_nodes[:], canon, allocator)
	if face_err != nil {
		return {}, Skeleton_Error_Numerical{}
	}
	defer node_faces_destroy(&node_faces)
	faces_area := -0.0
	for f in node_faces {
		pts := make([dynamic]V2, 0, len(f), allocator)
		for n in f {
			append(&pts, out.nodes[n].pos)
		}
		faces_area += ring_area2(pts[:]) * 0.5
		delete(pts)
	}
	if !support.is_finite(faces_area) || abs(faces_area - polygon_area) > 1e-7 * abs(polygon_area) + 1e-14 {
		return {}, Skeleton_Error_Numerical{}
	}

	n_pts := len(prep.points)
	vertices := make([dynamic][3]f64, 0, n_pts, allocator)
	for p in prep.points {
		append(&vertices, [3]f64{p[0], p[1], 0.0})
	}
	// input nodes: computed vertex k is the start of computed edge k
	node_out := make([]int, len(out.nodes), allocator)
	defer delete(node_out, allocator)
	slice.fill(node_out, NO_VERTEX)
	for ce, k in comp_edges {
		node_out[k] = ce.start
	}
	faces_out := make([]Maybe(Face), n_pts, allocator)
	defer delete(faces_out, allocator)
	for nf, k in node_faces {
		ce := comp_edges[k]
		vs := make([dynamic]int, 0, len(nf), allocator)
		last := len(nf) - 1
		for nd, i in nf {
			idx: int
			if i == 0 {
				idx = ce.end
			} else if i == last {
				idx = ce.start
			} else {
				ndi := int(nd)
				if node_out[ndi] == NO_VERTEX {
					node := out.nodes[ndi]
					w := prepared_to_world(&prep, node.pos)
					node_out[ndi] = len(vertices)
					append(&vertices, [3]f64{w[0], w[1], node.t * prep.scale})
				}
				assert(ndi >= n_input_nodes || node_out[ndi] != NO_VERTEX)
				idx = node_out[ndi]
			}
			append(&vs, idx)
		}
		face_slot_set(&faces_out[ce.orig], Face{edge = {ce.start, ce.end}, vertices = vs})
	}
	for ze in prep.zero_edges {
		vs := make([dynamic]int, 0, 2, allocator)
		append(&vs, ze.end, ze.start)
		face_slot_set(&faces_out[ze.edge], Face{edge = {ze.start, ze.end}, vertices = vs})
	}
	faces := make([dynamic]Face, 0, n_pts, allocator)
	for &slot in faces_out {
		f, ok := slot.?
		if !ok {
			for &fo in faces_out {
				if g, has_face := fo.?; has_face {
					delete(g.vertices)
				}
			}
			for &g in faces {
				delete(g.vertices)
			}
			delete(faces)
			delete(vertices)
			return {}, Skeleton_Error_Numerical{}
		}
		append(&faces, f)
		slot = nil
	}
	// identity of input points: duplicate runs and vertices where rings touch are one point
	parent := make([]int, len(vertices), allocator)
	defer delete(parent, allocator)
	for &p, i in parent {
		p = i
	}
	for ze in prep.zero_edges {
		union_(parent, ze.start, ze.end)
	}
	ring_base := 0
	for ring in prep.rings {
		n := len(ring)
		for j in 0 ..< n {
			// computed vertex base + j ends edge j - 1 and starts edge j
			prev := comp_edges[ring_base + (j + n - 1) % n].end
			union_(parent, prev, comp_edges[ring_base + j].start)
		}
		ring_base += n
	}
	for g in prep.touch_groups {
		for m in g[1:] {
			union_(parent, comp_edges[g[0]].start, comp_edges[m].start)
		}
	}
	same := make([dynamic]int, len(vertices), allocator)
	for &s, i in same {
		s = find(parent, i)
	}
	return {vertices = vertices, faces = faces, same = same, allocator = allocator}, nil
}

// Puts `face` into the slot, and frees the face it held.
@(private = "file")
face_slot_set :: proc(slot: ^Maybe(Face), face: Face) {
	if old, ok := slot.?; ok {
		delete(old.vertices)
	}
	slot^ = face
}

// The representative of `x` in the union-find forest `p`.
@(private = "file")
find :: proc(p: []int, x: int) -> int {
	x := x
	for p[x] != x {
		p[x] = p[p[x]]
		x = p[x]
	}
	return x
}

// Joins the sets of `a` and `b` in the union-find forest `p`.
@(private = "file")
union_ :: proc(p: []int, a, b: int) {
	ra, rb := find(p, a), find(p, b)
	if ra != rb {
		p[max(ra, rb)] = min(ra, rb)
	}
}

// By `a`, then `b`.
@(private = "file")
skeleton_arcs_result_cmp :: proc(a, b: Skeleton_Arcs_Result) -> slice.Ordering {
	if a.a != b.a {
		return .Less if a.a < b.a else .Greater
	}
	if a.b != b.b {
		return .Less if a.b < b.b else .Greater
	}
	return .Equal
}

// The interior arcs of the skeleton: every edge of a face that has at least one endpoint with
// `time > 0`, once, as `(a, b)` with `a < b`. Input edges are not included.
//
// Returns memory from `allocator`; free with `delete(list, allocator)`.
skeleton_arcs :: proc(self: ^Skeleton, allocator := context.allocator) -> []Skeleton_Arcs_Result {
	out := make([dynamic]Skeleton_Arcs_Result, allocator)
	for f in self.faces {
		m := len(f.vertices)
		for i in 0 ..< m {
			a := f.vertices[i]
			b := f.vertices[(i + 1) % m]
			if a == b || (self.vertices[a][2] <= 0.0 && self.vertices[b][2] <= 0.0) {
				continue
			}
			append(&out, Skeleton_Arcs_Result{a, b} if a < b else Skeleton_Arcs_Result{b, a})
		}
	}
	support.sort_unstable_by_cmp(out[:], skeleton_arcs_result_cmp)
	resize(&out, len(slice.unique(out[:])))
	return out[:]
}
