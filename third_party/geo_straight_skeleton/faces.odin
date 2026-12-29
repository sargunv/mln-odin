package mln_third_party_geo_straight_skeleton

// Assemble one face per input edge from the arcs traced by the wavefront vertices.

import "core:math"
import "core:slice"

import "mln:support"

// A computed edge's start and end node.
@(private)
Assemble_Edge_Node :: struct {
	start: u32,
	end:   u32,
}

// A directed half-arc (face, from, to).
@(private = "file")
Half_Arc :: struct {
	face: u32,
	from: u32,
	to:   u32,
}

// By `face`, then `from`, then `to`.
@(private = "file")
half_arc_cmp :: proc(a, b: Half_Arc) -> slice.Ordering {
	if a.face != b.face {
		return .Less if a.face < b.face else .Greater
	}
	if a.from != b.from {
		return .Less if a.from < b.from else .Greater
	}
	if a.to != b.to {
		return .Less if a.to < b.to else .Greater
	}
	return .Equal
}

// The representative of node `n`; a node past `canon` represents itself.
@(private = "file")
canon_of :: #force_inline proc(canon: []u32, n: u32) -> u32 {
	return canon[n] if int(n) < len(canon) else n
}

@(private)
node_faces_destroy :: proc(faces: ^[dynamic][dynamic]u32) {
	for face in faces {
		delete(face)
	}
	delete(faces^)
	faces^ = {}
}

// Faces of the computed edges, as node sequences `[end, ...skeleton nodes..., start]`.
// `canon` maps every node to a representative: input vertices at the same position (rings that
// touch) share one. On failure `err` is the face that could not be assembled and nothing is
// returned. Returns memory from `allocator`; free with `node_faces_destroy`.
@(private)
assemble :: proc(
	nodes: []Node,
	arcs: []Arc,
	edge_nodes: []Assemble_Edge_Node,
	canon: []u32,
	allocator := context.allocator,
) -> (
	faces: [dynamic][dynamic]u32,
	err: Maybe(int),
) {
	n_faces := len(edge_nodes)
	// directed half-arcs per face: (face, from, to)
	half := make([dynamic]Half_Arc, 0, len(arcs) * 2, allocator)
	defer delete(half)
	for a in arcs {
		na, nb := canon_of(canon, a.a), canon_of(canon, a.b)
		if na == nb {
			continue
		}
		append(&half, Half_Arc{a.left, na, nb}, Half_Arc{a.right, nb, na})
	}
	support.sort_unstable_by_cmp(half[:], half_arc_cmp)
	resize(&half, len(slice.unique(half[:])))
	first := make([]int, n_faces + 1, allocator)
	defer delete(first, allocator)
	for h in half {
		first[int(h.face) + 1] += 1
	}
	for f in 0 ..< n_faces {
		first[f + 1] += first[f]
	}
	used := make([]bool, len(half), allocator)
	defer delete(used, allocator)
	faces = make([dynamic][dynamic]u32, 0, n_faces, allocator)
	for en, f in edge_nodes {
		start, end := canon_of(canon, en.start), canon_of(canon, en.end)
		lo := first[f]
		hi := first[f + 1]
		hs := half[lo:hi]
		out := make([dynamic]u32, allocator)
		append(&out, end)
		cur := end
		prev_dir := nodes[end].pos - nodes[start].pos
		steps := 0
		for cur != start {
			steps += 1
			if steps > len(hs) + 1 {
				delete(out)
				node_faces_destroy(&faces)
				return nil, f
			}
			// candidates leaving `cur`: the first arc whose `from` is not below
			// it
			k0, _ := support.binary_search_by(hs, cur, proc(h: Half_Arc, cur: u32) -> slice.Ordering {
				return .Less if h.from < cur else .Greater
			})
			best: Maybe(int)
			best_ang := math.INF_F64
			back := -prev_dir
			for k := k0; k < len(hs) && hs[k].from == cur; k += 1 {
				if !used[lo + k] {
					dir := nodes[hs[k].to].pos - nodes[cur].pos
					// first candidate clockwise from the reversed incoming direction
					a := ccw_angle(dir, back)
					a = TAU if a <= 0.0 else a
					if best == nil || a < best_ang {
						best = k
						best_ang = a
					}
				}
			}
			best_k, found := best.?
			if !found {
				delete(out)
				node_faces_destroy(&faces)
				return nil, f
			}
			used[lo + best_k] = true
			nx := hs[best_k].to
			prev_dir = nodes[nx].pos - nodes[cur].pos
			cur = nx
			append(&out, cur)
		}
		append(&faces, out)
	}
	return faces, nil
}
