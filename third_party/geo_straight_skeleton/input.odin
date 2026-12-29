package mln_third_party_geo_straight_skeleton

// Input validation and preparation: closing points, duplicates, orientation, normalisation,
// self-intersection and hole containment checks.

import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"

import "mln:support"

// The constants are typed so that products of them round to f64 at each step.

// Points closer than this (in normalised units, the larger side of the bounding box being 1)
// are treated as duplicates.
@(private = "file")
DUP_EPS :: f64(1e-12)
// Rings with an area below this (normalised units) are rejected as degenerate.
@(private = "file")
AREA_EPS :: f64(1e-12)
// Distance below which two segments are considered touching (normalised units).
@(private = "file")
TOUCH_EPS :: f64(1e-12)

// A computed vertex in no touch group.
@(private = "file")
NO_GROUP :: max(int)

// One computed (non-degenerate) edge, mapped back to the input.
@(private)
Comp_Edge :: struct {
	// Global index of the input edge (= index of its first vertex in the flattened input).
	orig:  int,
	// Output vertex index at the start of the edge (in the computed orientation).
	start: int,
	// Output vertex index at the end of the edge.
	end:   int,
}

@(private)
Prepared :: struct {
	// Cleaned, oriented rings in normalised coordinates. Ring 0 is counter-clockwise, holes clockwise.
	rings:        [dynamic][dynamic]V2, // Owned.
	// `edges[r][j]` is the edge from `rings[r][j]` to `rings[r][j + 1]`.
	edges:        [dynamic][dynamic]Comp_Edge, // Owned.
	// Input edges of zero length: (global edge index, start vertex, end vertex).
	zero_edges:   [dynamic]Prepared_Zero_Edge, // Owned.
	// All input points (closing points removed), in input order.
	points:       [dynamic][2]f64, // Owned.
	// Groups of computed vertices (indices into the concatenated `rings`) at the same position:
	// rings that touch at a vertex.
	touch_groups: [dynamic][dynamic]int, // Owned.
	center:       V2,
	scale:        f64,
	allocator:    mem.Allocator,
}

// (global edge index, start vertex, end vertex).
@(private)
Prepared_Zero_Edge :: struct {
	edge:  int,
	start: int,
	end:   int,
}

@(private)
prepared_destroy :: proc(self: ^Prepared) {
	for ring in self.rings {
		delete(ring)
	}
	delete(self.rings)
	for edges in self.edges {
		delete(edges)
	}
	delete(self.edges)
	delete(self.zero_edges)
	delete(self.points)
	for g in self.touch_groups {
		delete(g)
	}
	delete(self.touch_groups)
	self^ = {}
}

@(private)
prepared_to_world :: proc(self: ^Prepared, p: V2) -> [2]f64 {
	return p * self.scale + self.center
}

@(private = "file")
Raw_Ring :: struct {
	// offset of the ring's first point in the flattened input
	offset: int,
	len:    int,
}

// The first and last index of a run of duplicate points.
@(private = "file")
Run :: struct {
	start: int,
	end:   int,
}

// The points at `a` and `b` are duplicates.
@(private = "file")
same_point :: proc(pts: []V2, a, b: int) -> bool {
	return linalg.length2(pts[a] - pts[b]) <= DUP_EPS * DUP_EPS
}

// Returns memory from `allocator`; free with `prepared_destroy`. Nothing is
// allocated when an error is returned.
@(private)
prepare :: proc(rings: [][dynamic][2]f64, allocator := context.allocator) -> (prep: Prepared, err: Skeleton_Error) {
	if len(rings) == 0 {
		return {}, Skeleton_Error_Empty_Input{}
	}
	prep.allocator = allocator
	err = prepare_rings(&prep, rings)
	if err != nil {
		prepared_destroy(&prep)
		return {}, err
	}
	return prep, nil
}

// `prepare` from its first numbered step on: fills `prep`, whose allocator is
// set, and may leave it half filled on an error.
@(private = "file")
prepare_rings :: proc(prep: ^Prepared, rings: [][dynamic][2]f64) -> Skeleton_Error {
	allocator := prep.allocator
	// 1. closing points, finiteness, flattened point list
	prep.points = make([dynamic][2]f64, allocator)
	raw := make([dynamic]Raw_Ring, 0, len(rings), allocator)
	defer delete(raw)
	for ring, ri in rings {
		len_ := len(ring)
		if len_ > 1 && ring[0] == ring[len_ - 1] {
			len_ -= 1
		}
		for p, i in ring[:len_] {
			if !support.is_finite(p) {
				return Skeleton_Error_Non_Finite{ring = ri, index = i}
			}
		}
		if len_ < 3 {
			return Skeleton_Error_Too_Few_Vertices{ring = ri}
		}
		append(&raw, Raw_Ring{offset = len(prep.points), len = len_})
		append(&prep.points, ..ring[:len_])
	}
	// 2. normalisation frame from the bounding box of everything
	x0, y0, x1, y1 := math.INF_F64, math.INF_F64, math.NEG_INF_F64, math.NEG_INF_F64
	for p in prep.points {
		x0 = support.min_num(x0, p[0])
		y0 = support.min_num(y0, p[1])
		x1 = support.max_num(x1, p[0])
		y1 = support.max_num(y1, p[1])
	}
	center := V2{0.5 * (x0 + x1), 0.5 * (y0 + y1)}
	scale := support.max_num(x1 - x0, y1 - y0)
	if !support.is_finite(scale) || scale <= 0.0 {
		return Skeleton_Error_Zero_Area{ring = 0}
	}
	inv := 1.0 / scale

	// 3. duplicates (runs of consecutive equal points, cyclic), orientation
	prep.rings = make([dynamic][dynamic]V2, 0, len(raw), allocator)
	prep.edges = make([dynamic][dynamic]Comp_Edge, 0, len(raw), allocator)
	prep.zero_edges = make([dynamic]Prepared_Zero_Edge, allocator)
	zero_area_rings := make([dynamic]int, allocator)
	defer delete(zero_area_rings)
	for rr, ri in raw {
		pts := make([dynamic]V2, 0, rr.len, allocator)
		defer delete(pts)
		for p in prep.points[rr.offset:][:rr.len] {
			append(&pts, (p - center) * inv)
		}
		m := rr.len
		// find a start index that is not a duplicate of its predecessor
		start := -1
		for i in 0 ..< m {
			if !same_point(pts[:], i, (i + m - 1) % m) {
				start = i
				break
			}
		}
		if start < 0 {
			return Skeleton_Error_Too_Few_Vertices{ring = ri}
		}
		runs := make([dynamic]Run, allocator)
		defer delete(runs)
		for k in 0 ..< m {
			i := (start + k) % m
			if k > 0 && same_point(pts[:], i, (i + m - 1) % m) {
				// the first iteration pushed one
				runs[len(runs) - 1].end = i
			} else {
				append(&runs, Run{i, i})
			}
		}
		if len(runs) < 3 {
			return Skeleton_Error_Too_Few_Vertices{ring = ri}
		}
		cleaned := make([dynamic]V2, 0, len(runs), allocator)
		for r in runs {
			append(&cleaned, pts[r.start])
		}
		area2 := ring_area2(cleaned[:])
		if abs(area2) * 0.5 <= AREA_EPS {
			// a figure-eight has zero signed area too: report it as a self-intersection
			if all_collinear(cleaned[:]) {
				delete(cleaned)
				return Skeleton_Error_Zero_Area{ring = ri}
			}
			append(&zero_area_rings, ri)
		}
		// ring 0 counter-clockwise, holes clockwise
		reversed := (area2 > 0.0) != (ri == 0)
		// zero-length input edges inside runs
		for r in runs {
			i := r.start
			for i != r.end {
				j := (i + 1) % m
				s, e := i, j
				if reversed {
					s, e = j, i
				}
				append(&prep.zero_edges, Prepared_Zero_Edge{rr.offset + i, rr.offset + s, rr.offset + e})
				i = j
			}
		}
		n := len(runs)
		ring: [dynamic]V2
		edges: [dynamic]Comp_Edge
		if !reversed {
			edges = make([dynamic]Comp_Edge, 0, n, allocator)
			for j in 0 ..< n {
				a := runs[j]
				b := runs[(j + 1) % n]
				append(
					&edges,
					Comp_Edge{orig = rr.offset + a.end, start = rr.offset + a.end, end = rr.offset + b.start},
				)
			}
			ring = cleaned
		} else {
			delete(cleaned)
			// computed ring = runs in reverse order
			rev := make([dynamic]Run, 0, n, allocator)
			defer delete(rev)
			#reverse for r in runs {
				append(&rev, r)
			}
			ring = make([dynamic]V2, 0, n, allocator)
			for r in rev {
				append(&ring, pts[r.start])
			}
			edges = make([dynamic]Comp_Edge, 0, n, allocator)
			for j in 0 ..< n {
				// computed edge from rev[j] to rev[j+1]; in input order rev[j+1] precedes rev[j]
				a := rev[j]
				b := rev[(j + 1) % n]
				append(
					&edges,
					Comp_Edge{orig = rr.offset + b.end, start = rr.offset + a.start, end = rr.offset + b.end},
				)
			}
		}
		append(&prep.rings, ring)
		append(&prep.edges, edges)
	}

	group_of, touch_groups := find_touches(prep.rings[:], allocator)
	defer delete(group_of)
	prep.touch_groups = touch_groups
	check_simple(prep.rings[:], prep.edges[:], raw[:], group_of[:], allocator) or_return
	if len(zero_area_rings) > 0 {
		return Skeleton_Error_Zero_Area{ring = zero_area_rings[0]}
	}
	check_touch_wedges(prep.rings[:], prep.edges[:], raw[:], prep.touch_groups[:], allocator) or_return
	check_holes(prep.rings[:]) or_return

	prep.center = center
	prep.scale = scale
	return nil
}

// A computed vertex and its id.
@(private = "file")
Touch_Point :: struct {
	point: V2,
	id:    int,
}

// Vertices of different rings (or non-consecutive vertices of one ring) at the same position.
// Returns the group of every computed vertex (`NO_GROUP` = alone) and the groups.
@(private = "file")
find_touches :: proc(
	rings: [][dynamic]V2,
	allocator := context.allocator,
) -> (
	group_of: [dynamic]int,
	groups: [dynamic][dynamic]int,
) {
	all := make([dynamic]Touch_Point, allocator)
	defer delete(all)
	for ring in rings {
		for p in ring {
			id := len(all)
			append(&all, Touch_Point{p, id})
		}
	}
	n := len(all)
	order := make([dynamic]int, 0, n, allocator)
	defer delete(order)
	for i in 0 ..< n {
		append(&order, i)
	}
	slice.sort_by_with_data(order[:], proc(a, b: int, data: rawptr) -> bool {
			pts := (^[dynamic]Touch_Point)(data)
			return support.total_cmp(pts[a].point[0], pts[b].point[0]) == .Less
		}, &all)
	group_of = make([dynamic]int, n, allocator)
	for &g in group_of {
		g = NO_GROUP
	}
	groups = make([dynamic][dynamic]int, allocator)
	e2 := DUP_EPS * DUP_EPS
	for i in 0 ..< n {
		a := order[i]
		for b in order[i + 1:] {
			if all[b].point[0] - all[a].point[0] > DUP_EPS {
				break
			}
			if linalg.length2(all[a].point - all[b].point) <= e2 {
				g, h := group_of[a], group_of[b]
				switch {
				case g == NO_GROUP && h == NO_GROUP:
					group_of[a] = len(groups)
					group_of[b] = len(groups)
					pair := make([dynamic]int, 0, 2, allocator)
					append(&pair, a, b)
					append(&groups, pair)
				case h == NO_GROUP:
					group_of[b] = g
					append(&groups[g], b)
				case g == NO_GROUP:
					group_of[a] = h
					append(&groups[h], a)
				case g != h:
					moved := groups[h]
					groups[h] = make([dynamic]int, allocator)
					for m in moved {
						group_of[m] = g
					}
					append(&groups[g], ..moved[:])
					delete(moved)
				}
			}
		}
	}
	kept := 0
	for g in groups {
		if len(g) > 0 {
			groups[kept] = g
			kept += 1
		} else {
			delete(g)
		}
	}
	resize(&groups, kept)
	for &g, k in groups {
		support.sort_unstable(g[:])
		for m in g {
			group_of[m] = k
		}
	}
	return
}

// A ray's angle, whether it is the incoming edge, and its member.
@(private = "file")
Touch_Ray :: struct {
	angle:    f64,
	incoming: bool,
	member:   int,
}

// The ring and index of a computed vertex.
@(private = "file")
Vertex_Loc :: struct {
	ring:  int,
	index: int,
}

// Where rings touch at a vertex, their wedges must not overlap: around the point, every
// vertex's exterior gap (from its incoming to its outgoing edge, counter-clockwise) must contain
// no edge of another vertex there.
@(private = "file")
check_touch_wedges :: proc(
	rings: [][dynamic]V2,
	edges: [][dynamic]Comp_Edge,
	raw: []Raw_Ring,
	groups: [][dynamic]int,
	allocator := context.allocator,
) -> Skeleton_Error {
	loc := make([dynamic]Vertex_Loc, allocator)
	defer delete(loc)
	for ring, r in rings {
		for j in 0 ..< len(ring) {
			append(&loc, Vertex_Loc{r, j})
		}
	}
	for g in groups {
		// rays: (angle, is_in, member)
		rays := make([dynamic]Touch_Ray, allocator)
		defer delete(rays)
		for v, k in g {
			r, j := loc[v].ring, loc[v].index
			ring := rings[r]
			n := len(ring)
			p := ring[j]
			prev := ring[(j + n - 1) % n]
			next := ring[(j + 1) % n]
			append(&rays, Touch_Ray{angle(prev - p), true, k}, Touch_Ray{angle(next - p), false, k})
		}
		slice.sort_by(rays[:], proc(a, b: Touch_Ray) -> bool {
			return support.total_cmp(a.angle, b.angle) == .Less
		})
		// each In ray must be followed directly by the Out ray of the same vertex
		for ray, i in rays {
			next := rays[(i + 1) % len(rays)]
			if !ray.incoming || (!next.incoming && next.member == ray.member && next.angle != ray.angle) {
				continue
			}
			ra, ja := loc[g[0]].ring, loc[g[0]].index
			rb, jb := loc[g[1]].ring, loc[g[1]].index
			return Skeleton_Error_Self_Intersection {
				ring_a = ra,
				edge_a = edges[ra][ja].orig - raw[ra].offset,
				ring_b = rb,
				edge_b = edges[rb][jb].orig - raw[rb].offset,
			}
		}
	}
	return nil
}

@(private = "file")
all_collinear :: proc(pts: []V2) -> bool {
	a := pts[0]
	far := a
	for p in pts {
		if linalg.length2(p - a) > linalg.length2(far - a) {
			far = p
		}
	}
	d := far - a
	l := norm(d)
	if l == 0.0 {
		return true
	}
	for p in pts {
		if !(abs(linalg.cross(d, p - a) / l) <= TOUCH_EPS) {
			return false
		}
	}
	return true
}

@(private = "file")
orient :: #force_inline proc(a, b, c_: V2) -> f64 {
	return linalg.cross(b - a, c_ - a)
}

@(private = "file")
point_seg_dist2 :: proc(p, a, b: V2) -> f64 {
	ab := b - a
	l2 := linalg.dot(ab, ab)
	t := support.clamp_nan(linalg.dot(p - a, ab) / l2, 0.0, 1.0) if l2 > 0.0 else 0.0
	return linalg.length2(p - (a + ab * t))
}

@(private = "file")
segs_touch :: proc(a, b, c_, d: V2) -> bool {
	d1 := orient(c_, d, a)
	d2 := orient(c_, d, b)
	d3 := orient(a, b, c_)
	d4 := orient(a, b, d)
	if ((d1 > 0.0 && d2 < 0.0) || (d1 < 0.0 && d2 > 0.0)) && ((d3 > 0.0 && d4 < 0.0) || (d3 < 0.0 && d4 > 0.0)) {
		return true
	}
	e2 := TOUCH_EPS * TOUCH_EPS
	return(
		point_seg_dist2(a, c_, d) <= e2 ||
		point_seg_dist2(b, c_, d) <= e2 ||
		point_seg_dist2(c_, a, b) <= e2 ||
		point_seg_dist2(d, a, b) <= e2 \
	)
}

// A computed edge, for `check_simple`.
@(private = "file")
Seg :: struct {
	ring: int,
	j:    int,
	// global ids of the endpoints
	ia:   int,
	ib:   int,
	a:    V2,
	b:    V2,
	xmin: f64,
	xmax: f64,
	ymin: f64,
	ymax: f64,
}

// The computed vertices `x` and `y` are one point.
@(private = "file")
same_group :: proc(group_of: []int, x, y: int) -> bool {
	return group_of[x] != NO_GROUP && group_of[x] == group_of[y]
}

// The self-intersection of `s` and `t`, in terms of the input.
@(private = "file")
seg_error :: proc(edges: [][dynamic]Comp_Edge, raw: []Raw_Ring, s, t: ^Seg) -> Skeleton_Error {
	ea := edges[s.ring][s.j].orig - raw[s.ring].offset
	eb := edges[t.ring][t.j].orig - raw[t.ring].offset
	return Skeleton_Error_Self_Intersection{ring_a = s.ring, edge_a = ea, ring_b = t.ring, edge_b = eb}
}

@(private = "file")
check_simple :: proc(
	rings: [][dynamic]V2,
	edges: [][dynamic]Comp_Edge,
	raw: []Raw_Ring,
	group_of: []int,
	allocator := context.allocator,
) -> Skeleton_Error {
	segs := make([dynamic]Seg, allocator)
	defer delete(segs)
	base := 0
	for ring, r in rings {
		n := len(ring)
		for j in 0 ..< n {
			a := ring[j]
			b := ring[(j + 1) % n]
			append(
				&segs,
				Seg {
					ring = r,
					j = j,
					ia = base + j,
					ib = base + (j + 1) % n,
					a = a,
					b = b,
					xmin = support.min_num(a[0], b[0]),
					xmax = support.max_num(a[0], b[0]),
					ymin = support.min_num(a[1], b[1]),
					ymax = support.max_num(a[1], b[1]),
				},
			)
		}
		base += n
	}
	slice.sort_by(segs[:], proc(p, q: Seg) -> bool {
		return support.total_cmp(p.xmin, q.xmin) == .Less
	})
	for i in 0 ..< len(segs) {
		s := &segs[i]
		for &t in segs[i + 1:] {
			if t.xmin > s.xmax + TOUCH_EPS {
				break
			}
			if t.ymin > s.ymax + TOUCH_EPS || s.ymin > t.ymax + TOUCH_EPS {
				continue
			}
			if s.ring == t.ring {
				n := len(rings[s.ring])
				if (s.j + 1) % n == t.j || (t.j + 1) % n == s.j {
					// adjacent: they share one endpoint; they must not fold back onto each other
					first, second := s, &t
					if (s.j + 1) % n != t.j {
						first, second = &t, s
					}
					e2 := TOUCH_EPS * TOUCH_EPS
					// shared vertex is first.b == second.a
					folds :=
						point_seg_dist2(second.b, first.a, first.b) <= e2 ||
						point_seg_dist2(first.a, second.a, second.b) <= e2
					if folds {
						return seg_error(edges, raw, s, &t)
					}
					continue
				}
			}
			if segs_touch(s.a, s.b, t.a, t.b) {
				// allowed: the two edges only share an endpoint where rings touch at a vertex
				shared := 0
				pairs := [4][2]int{{s.ia, t.ia}, {s.ia, t.ib}, {s.ib, t.ia}, {s.ib, t.ib}}
				for pair in pairs {
					if same_group(group_of, pair[0], pair[1]) {
						shared += 1
					}
				}
				if shared == 1 {
					e2 := TOUCH_EPS * TOUCH_EPS
					u, w: V2
					if same_group(group_of, s.ia, t.ia) {
						u, w = s.b, t.b
					} else if same_group(group_of, s.ia, t.ib) {
						u, w = s.b, t.a
					} else if same_group(group_of, s.ib, t.ia) {
						u, w = s.a, t.b
					} else {
						u, w = s.a, t.a
					}
					// the far endpoints must stay off the other edge (no overlap)
					if point_seg_dist2(u, t.a, t.b) > e2 && point_seg_dist2(w, s.a, s.b) > e2 {
						continue
					}
				}
				return seg_error(edges, raw, s, &t)
			}
		}
	}
	return nil
}

@(private = "file")
point_in_ring :: proc(p: V2, ring: []V2) -> bool {
	inside := false
	b := ring[len(ring) - 1]
	for a in ring {
		if (a[1] > p[1]) != (b[1] > p[1]) {
			x := a[0] + (p[1] - a[1]) * (b[0] - a[0]) / (b[1] - a[1])
			if p[0] < x {
				inside = !inside
			}
		}
		b = a
	}
	return inside
}

@(private = "file")
check_holes :: proc(rings: [][dynamic]V2) -> Skeleton_Error {
	for h in 1 ..< len(rings) {
		// edges only touch at shared vertices, so the middle of an edge decides containment
		p := (rings[h][0] + rings[h][1]) * 0.5
		if !point_in_ring(p, rings[0][:]) {
			return Skeleton_Error_Hole_Outside{ring = h}
		}
		for g in 1 ..< len(rings) {
			if g != h && point_in_ring(p, rings[g][:]) {
				return Skeleton_Error_Nested_Hole{ring = h, outer = g}
			}
		}
	}
	return nil
}
