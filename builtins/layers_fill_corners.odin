package mln_builtins

import "base:intrinsics"
import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Fill polygons whose corners `fill-rounded-corner-distance` rounds.
//
// The distance follows the zoom, so a bucket meshes its polygons for any
// distance, and each vertex carries how it moves with it (`Fill_Arc_Vertex`):
// the vertex shaders put it on its corner's arc for the distance a frame
// draws with. Each corner becomes an arc that meets its edges
// `min(distance, max_cut)` from it, where `max_cut` keeps the corner's
// triangle clear of the rest of the polygon. As the distance changes, each
// arc scales about its corner.
//
// A polygon's mesh is a core that doesn't move and, at each rounded corner,
// triangles that move with it alone. The core's rings run through two points
// on the edges of each rounded corner, just past where its arc can meet
// them, and through a concave corner itself. A convex corner fills between
// those points with an ear to the middle vertex of its arc and fans from
// each point to its half of the arc; a concave corner fans from itself to
// its arc. As each corner's triangles move with one corner only, they stay
// whole at every distance, and so do the pieces that the globe subdivides
// them into.

// How a rounded fill's vertex moves with the corner distance, in the
// attribute `arc`: x and y are how far it moves per tile unit of distance,
// in units of 2⁻¹⁴, for the distance clamped between w and z tile units. A
// vertex that doesn't move has zeros, which a draw without the attribute
// binds; one with w and z alike stays put that far along x and y, which
// places it between whole tile units.
@(private)
Fill_Arc_Vertex :: struct {
	a1: [4]i16,
}
#assert(size_of(Fill_Arc_Vertex) == 8)
#assert(offset_of(Fill_Arc_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Arc_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
fill_arc_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "arc", format = .Short4, offset = u32(offset_of(Fill_Arc_Vertex, a1))},
}

// The scale of `Fill_Arc_Vertex`'s offsets.
@(private)
ARC_OFFSET_SCALE :: f64(16384.0)

// Tile units between where a corner's arc can meet an edge and the core's
// point on the edge, so that the two never round to the same point.
@(private = "file")
EDGE_MARGIN :: f64(2.0)

// How far, in tile units, an arc's chords may stray from its circle; a
// corner whose arc would stray no further from it stays sharp. At a tile's
// own zoom a tile unit is 1/16 of a pixel, so this is at most 1/8 of a
// pixel before the next zoom's tile takes over (and larger only when a
// tile draws overscaled past its last zoom).
@(private)
ARC_TOLERANCE :: f64(1.0)

// Fewest edges a polygon has before `Edge_Index` builds a grid over them
// instead of checking them directly.
@(private = "file")
MIN_GRID_EDGES :: 12

// Sine of the smallest turn, 5°, that a corner rounds: a ring that runs on
// almost straight, or turns back almost onto itself, keeps the corner sharp.
@(private = "file")
MIN_TURN_SINE :: f64(0.087_155_742_747_658_17)

// A vertex of a rounded polygon: `base`, and `offset` for each tile unit
// of the corner distance clamped between `min_cut` and `max_cut`.
@(private)
Moving :: struct {
	base:    [2]f64,
	offset:  [2]f64,
	min_cut: f64,
	max_cut: f64,
	// The corner it moves with, unique in the polygon; nil for a vertex
	// that doesn't move.
	corner:  Maybe(u32),
}

@(private, require_results)
moving_fixed :: proc(p: [2]f64) -> Moving {
	return {base = p, offset = {}}
}

// A vertex that stays `distance_` along the unit vector `direction`
// from `from`.
@(private = "file", require_results)
moving_along :: proc(from, direction: [2]f64, distance_: f64) -> Moving {
	return {base = from, offset = direction, min_cut = distance_, max_cut = distance_}
}

// Where it is at a corner distance of `cut` tile units.
@(private, require_results)
moving_at :: proc(self: ^Moving, cut: f64) -> [2]f64 {
	return self.base + self.offset * support.clamp_nan(cut, self.min_cut, self.max_cut)
}

// Where it is when the distance reaches its corner's `max_cut`, which a
// mesh is triangulated and subdivided at.
@(private, require_results)
moving_at_max :: proc(self: ^Moving) -> [2]f64 {
	return self.base + self.offset * self.max_cut
}

// A vertex of `moving_mix` and its weight.
@(private)
Moving_Mix_Vertex :: struct {
	weight: f64,
	moving: ^Moving, // Borrowed: valid until `moving_mix` returns.
}

// The weighted sum of `vertices`, if they move with the same corner or
// not at all; `ok` is false otherwise.
@(private, require_results)
moving_mix :: proc(vertices: []Moving_Mix_Vertex) -> (mixed: Moving, ok: bool) {
	first: ^Moving
	for vertex in vertices {
		v := vertex.moving
		if v.corner == nil {
			continue
		}
		if first == nil {
			first = v
		} else if v.corner != first.corner {
			return {}, false
		}
	}
	base, offset: [2]f64
	for vertex in vertices {
		w, v := vertex.weight, vertex.moving
		if v.corner != nil {
			base += v.base * w
			offset += v.offset * w
		} else {
			// A vertex that stays put adds its place.
			base += moving_at(v, 0.0) * w
		}
	}
	if first == nil {
		return moving_fixed(base), true
	}
	mixed = first^
	mixed.base, mixed.offset = base, offset
	return mixed, true
}

// The vertex's attributes.
@(private, require_results)
moving_vertex :: proc(self: ^Moving) -> (pos: Fill_Layout_Vertex, arc: Fill_Arc_Vertex) {
	round :: proc(v: f64) -> i16 {
		return support.saturating_cast(i16, support.round(v))
	}
	pos = {
		a1 = {round(self.base.x), round(self.base.y)},
	}
	if self.offset == {} {
		return pos, {}
	}
	offset := self.offset * ARC_OFFSET_SCALE
	return pos, {a1 = {round(offset.x), round(offset.y), round(self.max_cut), round(self.min_cut)}}
}

// A polygon with rounded corners, before it is drawn: its vertices, the
// rings of its core, the triangles of its corners, and its outlines.
//
// Free it with `rounded_polygon_destroy`.
@(private)
Rounded_Polygon :: struct {
	vertices: [dynamic]Moving, // Owned.
	// The core's rings, an outer ring and its holes, as indices of
	// `vertices` that don't move.
	core:     Rounded_Rings, // Owned.
	// The corners' triangles, each of vertices that move with one corner or
	// not at all.
	corners:  [dynamic][3]u32, // Owned.
	// The outline of each ring along its arcs, which closes back to its
	// first vertex.
	outlines: Rounded_Rings, // Owned.
}

@(private)
rounded_polygon_destroy :: proc(self: ^Rounded_Polygon) {
	delete(self.vertices)
	delete(self.core.indices)
	delete(self.core.ends)
	delete(self.corners)
	delete(self.outlines.indices)
	delete(self.outlines.ends)
	self^ = {}
}

// Rings of vertices, one after the other.
@(private)
Rounded_Rings :: struct {
	indices: [dynamic]u32, // Owned.
	// Where each ring ends in `indices`.
	ends:    [dynamic]int, // Owned.
}

// The ring `index`. Borrowed: valid while the rings don't change.
@(private, require_results)
rounded_ring :: proc(self: Rounded_Rings, index: int) -> []u32 {
	return self.indices[self.ends[index - 1] if index > 0 else 0:self.ends[index]]
}

// The arc that rounds a corner, at a distance of one tile unit.
@(private = "file")
Arc :: struct {
	// Where its vertices' offsets from the corner lie in the polygon's
	// offsets, from the edge before it to the edge after it.
	offsets: support.Range(int),
	max_cut: f64,
	// Whether the polygon's interior lies inside the angle at the corner:
	// rounding cuts area away from a convex corner and adds area to a
	// concave one.
	convex:  bool,
}

// `polygon`, an outer ring and its holes, with its corners rounded; `ok` is
// false if it has none to round.
//
// A corner stays sharp where either of its edges lies on a line the tile
// was clipped at, since the neighbouring tile draws the rest of the feature
// and the two have to meet; where the ring turns by under 5° or turns back
// within 5° of itself; where the rest of the polygon comes too close to
// round it; and where its arc would stay within `ARC_TOLERANCE` of it. A
// corner rounds over at most half its shorter edge, and no further than
// the triangle it cuts or adds stays clear of the polygon's other edges.
//
// Borrows `polygon`. Returns memory from `allocator`; free it with
// `rounded_polygon_destroy`.
@(private, require_results)
round_polygon :: proc(
	polygon: []mln_style.Geometry_Coordinates,
	allocator := context.allocator,
) -> (
	rounded: Rounded_Polygon,
	ok: bool,
) {
	rings := make([dynamic][dynamic][2]f64, 0, len(polygon), allocator)
	defer {
		for points in rings {
			delete(points)
		}
		delete(rings)
	}
	total_points := 0
	for ring in polygon {
		points := distinct_points(ring[:], allocator)
		total_points += len(points)
		append(&rings, points)
	}
	edges := edge_index_make(rings[:], total_points, allocator)
	defer edge_index_destroy(&edges)
	arcs := make([dynamic]Maybe(Arc), 0, total_points, allocator)
	defer delete(arcs)
	offsets := make([dynamic][2]f64, allocator)
	defer delete(offsets)
	for points, ring_index in rings {
		ring_arcs(points[:], ring_index, &edges, &arcs, &offsets)
	}
	if len(offsets) == 0 {
		return {}, false
	}
	// A corner that rounds adds its arc and up to two vertices besides its
	// own: the core's points on its edges, and a concave corner keeps its
	// own.
	rounding := 0
	for arc in arcs {
		if arc != nil {
			rounding += 1
		}
	}
	rounded = {
		vertices = make([dynamic]Moving, 0, total_points + 2 * rounding + len(offsets), allocator),
		core = {
			indices = make([dynamic]u32, 0, total_points + 2 * rounding, allocator),
			ends = make([dynamic]int, 0, len(rings), allocator),
		},
		corners = make([dynamic][3]u32, 0, len(offsets), allocator),
		outlines = {
			indices = make([dynamic]u32, 0, total_points + rounding + len(offsets), allocator),
			ends = make([dynamic]int, 0, len(rings), allocator),
		},
	}
	corners := u32(0)
	arc_start := 0
	for points in rings {
		arc_end := arc_start + len(points)
		add_ring(&rounded, points[:], arcs[arc_start:arc_end], offsets[:], &corners)
		arc_start = arc_end
	}
	return rounded, true
}

// The points of `ring` without the ones that repeat the one before, or its
// first at the end. Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
distinct_points :: proc(ring: [][2]i16, allocator := context.allocator) -> [dynamic][2]f64 {
	points := make([dynamic][2]f64, 0, len(ring), allocator)
	for point_ in ring {
		p := ([2]f64)(point_)
		if len(points) == 0 || points[len(points) - 1] != p {
			append(&points, p)
		}
	}
	for len(points) > 1 && points[0] == points[len(points) - 1] {
		pop(&points)
	}
	return points
}

// Adds to `arcs` the arc of each corner of the ring `points`, the
// polygon's ring `ring_index` (a hole after the first), that rounds, with
// their vertices' offsets added to `offsets`; nil for a corner that doesn't.
@(private = "file")
ring_arcs :: proc(
	points: [][2]f64,
	ring_index: int,
	edges: ^Edge_Index,
	arcs: ^[dynamic]Maybe(Arc),
	offsets: ^[dynamic][2]f64,
) {
	n := len(points)
	if n < 3 {
		resize(arcs, len(arcs) + n)
		return
	}
	area := 0.0
	for i in 0 ..< n {
		area += linalg.cross(points[(i + n - 1) % n], points[i])
	}
	if area == 0.0 {
		resize(arcs, len(arcs) + n)
		return
	}
	// A hole's interior is outside the polygon, so its corners turn the
	// other way.
	interior_turn := -support.signum(area) if ring_index > 0 else support.signum(area)
	for i in 0 ..< n {
		append(arcs, corner_arc(points, ring_index, i, interior_turn, edges, offsets))
	}
}

// The arc of the corner `i`, whose vertices' offsets it adds to `offsets`; nil
// if it doesn't round.
@(private = "file", require_results)
corner_arc :: proc(
	points: [][2]f64,
	ring_index, i: int,
	interior_turn: f64,
	edges: ^Edge_Index,
	offsets: ^[dynamic][2]f64,
) -> Maybe(Arc) {
	n := len(points)
	previous, corner, next := points[(i + n - 1) % n], points[i], points[(i + 1) % n]
	if on_clip_line(previous, corner) || on_clip_line(corner, next) {
		return nil
	}
	incoming, outgoing := corner - previous, next - corner
	incoming_length, outgoing_length := linalg.length(incoming), linalg.length(outgoing)
	turn := linalg.cross(incoming, outgoing)
	if abs(turn) < MIN_TURN_SINE * incoming_length * outgoing_length {
		return nil
	}
	towards_previous, towards_next := -incoming / incoming_length, outgoing / outgoing_length
	// The core's points on the edges lie `EDGE_MARGIN` past the
	// cut, within half of each edge and short of anything else.
	half_edge := 0.5 * support.min_num(incoming_length, outgoing_length)
	clearance := edge_index_clearance(edges, corner, towards_previous, towards_next, half_edge, {ring_index, i})
	max_cut := support.floor(support.min_num(half_edge, clearance - 1.0) - EDGE_MARGIN)
	if max_cut < 1.0 {
		return nil
	}
	start := len(offsets)
	if !add_arc_offsets(towards_previous, towards_next, max_cut, 4 * n, offsets) {
		return nil
	}
	return Arc{offsets = {start, len(offsets)}, max_cut = max_cut, convex = support.signum(turn) == interior_turn}
}

// Whether the edge from `a` to `b` runs along a line the tile was clipped
// at (`is_boundary_edge`).
@(private = "file", require_results)
on_clip_line :: proc(a, b: [2]f64) -> bool {
	// The points are a ring's, of tile coordinates.
	tile_point :: proc(p: [2]f64) -> [2]i16 {
		return {support.saturating_cast(i16, p.x), support.saturating_cast(i16, p.y)}
	}
	return is_boundary_edge(tile_point(a), tile_point(b))
}

// The edges of a polygon's rings, on a grid over their bounds when there
// are enough edges to pay for one. Free it with `edge_index_destroy`.
@(private = "file")
Edge_Index :: struct {
	rings: [][dynamic][2]f64, // Borrowed: valid until `round_polygon` returns.
	grid:  Maybe(Edge_Grid), // Owned.
}

@(private = "file")
edge_index_destroy :: proc(self: ^Edge_Index) {
	if grid, ok := &self.grid.?; ok {
		edge_grid_destroy(grid)
	}
	self^ = {}
}

// A grid over a polygon's bounds holding its edges cell by cell. Free it with
// `edge_grid_destroy`.
@(private = "file")
Edge_Grid :: struct {
	min:            [2]f64,
	cell_size:      f64,
	cells_per_side: int,
	// The edges, as (ring, first vertex), cell by cell.
	edges:          [dynamic][2]int, // Owned.
	// Where each cell's edges start in `edges`, and after the last cell's,
	// where they end.
	cell_starts:    [dynamic]int, // Owned.
}

@(private = "file")
edge_grid_destroy :: proc(self: ^Edge_Grid) {
	delete(self.edges)
	delete(self.cell_starts)
	self^ = {}
}

// Borrows `rings`. The grid's memory is from `allocator`; free the index with
// `edge_index_destroy`.
@(private = "file", require_results)
edge_index_make :: proc(rings: [][dynamic][2]f64, edge_count: int, allocator := context.allocator) -> Edge_Index {
	grid: Maybe(Edge_Grid)
	if edge_count >= MIN_GRID_EDGES {
		grid = edge_grid_make(rings, edge_count, allocator)
	}
	return {rings = rings, grid = grid}
}

// How far, up to `reach`, the triangle of the corner `corner` (the
// vertex `corner_at[1]` of the ring `corner_at[0]`) and the points that far
// along its edges, towards `towards_previous` and `towards_next`, grows before
// it meets another edge of the polygon.
@(private = "file", require_results)
edge_index_clearance :: proc(
	self: ^Edge_Index,
	corner: [2]f64,
	towards_previous: [2]f64,
	towards_next: [2]f64,
	reach: f64,
	corner_at: [2]int,
) -> f64 {
	r, i := corner_at[0], corner_at[1]
	n := len(self.rings[r])
	previous := (i + n - 1) % n
	clearance := reach
	if grid, ok := &self.grid.?; ok {
		p, q := corner + towards_previous * reach, corner + towards_next * reach
		cells := edge_grid_cells_over(
			grid,
			glam.d_vec2_min(glam.d_vec2_min(corner, p), q),
			glam.d_vec2_max(glam.d_vec2_max(corner, p), q),
		)
		for cell in edge_grid_cells_over_next(&cells) {
			for edge in grid.edges[grid.cell_starts[cell]:grid.cell_starts[cell + 1]] {
				er, ei := edge[0], edge[1]
				if er == r && (ei == previous || ei == i) {
					continue
				}
				ring := self.rings[er][:]
				a, b := ring[ei], ring[(ei + 1) % len(ring)]
				clearance = support.min_num(clearance, cone_distance(corner, towards_previous, towards_next, a, b))
			}
		}
	} else {
		for ring, er in self.rings {
			for ei in 0 ..< len(ring) {
				if er == r && (ei == previous || ei == i) {
					continue
				}
				a, b := ring[ei], ring[(ei + 1) % len(ring)]
				clearance = support.min_num(clearance, cone_distance(corner, towards_previous, towards_next, a, b))
			}
		}
	}
	return clearance
}

// Returns memory from `allocator`; free it with `edge_grid_destroy`.
@(private = "file", require_results)
edge_grid_make :: proc(rings: [][dynamic][2]f64, edge_count: int, allocator := context.allocator) -> Edge_Grid {
	min_, max_: [2]f64 = math.INF_F64, math.NEG_INF_F64
	for ring in rings {
		for point_ in ring {
			min_ = glam.d_vec2_min(min_, point_)
			max_ = glam.d_vec2_max(max_, point_)
		}
	}
	cells_per_side := clamp(support.saturating_cast(int, support.ceil(math.sqrt(f64(edge_count)))), 1, 64)
	cell_size := support.max_num(glam.d_vec2_max_element(max_ - min_) / f64(cells_per_side), 1.0)
	cell_count := cells_per_side * cells_per_side
	grid := Edge_Grid {
		min            = min_,
		cell_size      = cell_size,
		cells_per_side = cells_per_side,
		cell_starts    = make([dynamic]int, cell_count + 1, allocator),
	}
	// Counts each cell's edges, then places them after those of the
	// cells before it.
	for ring in rings {
		for a, i in ring {
			b := ring[(i + 1) % len(ring)]
			cells := edge_grid_cells_over(&grid, glam.d_vec2_min(a, b), glam.d_vec2_max(a, b))
			for cell in edge_grid_cells_over_next(&cells) {
				grid.cell_starts[cell + 1] += 1
			}
		}
	}
	for cell in 0 ..< cell_count {
		grid.cell_starts[cell + 1] += grid.cell_starts[cell]
	}
	next := slice.clone(grid.cell_starts[:], allocator)
	defer delete(next, allocator)
	grid.edges = make([dynamic][2]int, grid.cell_starts[cell_count], allocator)
	for ring, r in rings {
		for a, i in ring {
			b := ring[(i + 1) % len(ring)]
			cells := edge_grid_cells_over(&grid, glam.d_vec2_min(a, b), glam.d_vec2_max(a, b))
			for cell in edge_grid_cells_over_next(&cells) {
				grid.edges[next[cell]] = {r, i}
				next[cell] += 1
			}
		}
	}
	return grid
}

// The iterator that `edge_grid_cells_over` returns: iterate with
// `edge_grid_cells_over_next`. It borrows nothing.
@(private = "file")
Edge_Grid_Cells_Over_Iter :: struct {
	// The next cell's column and row.
	x, y:       int,
	// The first and last columns, and the last row.
	x0, x1, y1: int,
	side:       int,
}

// The cells that the box from `min_` to `max_` overlaps, row by row.
@(private = "file", require_results)
edge_grid_cells_over :: proc(self: ^Edge_Grid, min_, max_: [2]f64) -> Edge_Grid_Cells_Over_Iter {
	cell_of :: proc(self: ^Edge_Grid, v: f64) -> int {
		cell := support.saturating_cast(int, support.max_num(support.floor(v / self.cell_size), 0.0))
		return min(cell, self.cells_per_side - 1)
	}
	from, to := min_ - self.min, max_ - self.min
	x0, y0 := cell_of(self, from.x), cell_of(self, from.y)
	x1, y1 := cell_of(self, to.x), cell_of(self, to.y)
	return {x = x0, y = y0, x0 = x0, x1 = x1, y1 = y1, side = self.cells_per_side}
}

// The next cell.
@(private = "file")
edge_grid_cells_over_next :: proc(it: ^Edge_Grid_Cells_Over_Iter) -> (cell: int, ok: bool) {
	if it.y > it.y1 || it.x0 > it.x1 {
		return 0, false
	}
	cell = it.y * it.side + it.x
	if it.x < it.x1 {
		it.x += 1
	} else {
		it.x = it.x0
		it.y += 1
	}
	return cell, true
}

// The least `s` for which the segment from `a` to `b` meets the triangle
// of `corner` and the points `s` along `u` and `v` from it, or infinity if
// it lies outside their angle.
@(private = "file", require_results)
cone_distance :: proc(corner, u, v, a, b: [2]f64) -> f64 {
	// A point's coordinates along u and v, which the triangle bounds by
	// x ≥ 0, y ≥ 0 and x + y ≤ s.
	coordinates :: proc(corner, u, v: [2]f64, det: f64, p: [2]f64) -> [2]f64 {
		d := p - corner
		return {linalg.cross(d, v) / det, linalg.cross(u, d) / det}
	}
	det := linalg.cross(u, v)
	a_, b_ := coordinates(corner, u, v, det, a), coordinates(corner, u, v, det, b)
	// The part of the segment in the angle, from t0 to t1.
	t0, t1 := 0.0, 1.0
	for from, axis in a_ {
		to := b_[axis]
		if from < 0.0 && to < 0.0 {
			return math.inf_f64(1)
		}
		t := from / (from - to)
		if from < 0.0 {
			t0 = support.max_num(t0, t)
		} else if to < 0.0 {
			t1 = support.min_num(t1, t)
		}
	}
	if t0 > t1 {
		return math.inf_f64(1)
	}
	at0, at1 := a_ + (b_ - a_) * t0, a_ + (b_ - a_) * t1
	return support.max_num(support.min_num(glam.d_vec2_element_sum(at0), glam.d_vec2_element_sum(at1)), 0.0)
}

// Adds to `offsets` the offsets from a corner of the vertices of its arc
// at a distance of one, where `towards_previous` and `towards_next` are
// the unit vectors along its edges: a circle's arc that meets each edge
// one unit from the corner, tangent to it, in as few steps as keep the arc
// within `ARC_TOLERANCE` of the circle at a distance of `max_cut`. Adds
// none, and `ok` is false, if that arc would stay within the tolerance
// of the corner itself.
@(private = "file", require_results)
add_arc_offsets :: proc(
	towards_previous: [2]f64,
	towards_next: [2]f64,
	max_cut: f64,
	initial_capacity: int,
	offsets: ^[dynamic][2]f64,
) -> (
	ok: bool,
) {
	cos := linalg.dot(towards_previous, towards_next)
	// The centre lies on the bisector, 1 / cos(θ/2) from the corner.
	bisector := glam.d_vec2_normalize(towards_previous + towards_next)
	center := bisector / math.sqrt(support.midpoint(1.0, cos))
	from, to := towards_previous - center, towards_next - center
	sweep := support.atan2(linalg.cross(from, to), linalg.dot(from, to))
	radius := linalg.length(from) * max_cut
	// The arc's middle lies radius·(1 / cos(sweep/2) - 1) from the corner.
	if radius * (1.0 / math.cos(0.5 * sweep) - 1.0) <= ARC_TOLERANCE {
		return false
	}
	// A chord that turns by `step` strays radius·(1 - cos(step/2)) from
	// the circle.
	step := 2.0 * support.acos(1.0 - ARC_TOLERANCE / radius) if ARC_TOLERANCE < radius else f64(math.PI)
	// The epsilon keeps rounding error from adding a step at a multiple of
	// the step.
	steps := support.saturating_cast(int, support.max_num(support.ceil(abs(sweep) / step - 1e-6), 1.0))
	if len(offsets) == 0 {
		reserve(offsets, max(initial_capacity, steps + 1))
	}
	rotation := glam.d_vec2_from_angle(sweep / f64(steps))
	append(offsets, towards_previous)
	radial := from
	for _ in 1 ..< steps {
		radial = glam.d_vec2_rotate(rotation, radial)
		append(offsets, center + radial)
	}
	append(offsets, towards_next)
	return true
}

// Adds the ring `points`, with the `arcs` of its corners and their
// `offsets`, to `rounded`, numbering the corners on from `corners`.
@(private = "file")
add_ring :: proc(rounded: ^Rounded_Polygon, points: [][2]f64, arcs: []Maybe(Arc), offsets: [][2]f64, corners: ^u32) {
	core_start := len(rounded.core.indices)
	for corner, i in points {
		arc, rounds := arcs[i].?
		if !rounds {
			add_core_vertex(rounded, core_start, moving_fixed(corner))
			continue
		}
		id := corners^
		corners^ += 1
		reach := arc.max_cut + EDGE_MARGIN
		arc_offsets := offsets[arc.offsets.start:arc.offsets.end]
		first, last := arc_offsets[0], arc_offsets[len(arc_offsets) - 1]
		before := add_core_vertex(rounded, core_start, moving_along(corner, first, reach))
		// The arc's vertices follow each other.
		arc_start := u32(len(rounded.vertices))
		for offset in arc_offsets {
			add_vertex(&rounded.vertices, {base = corner, offset = offset, max_cut = arc.max_cut, corner = id})
		}
		arc_vertices := support.Range(u32){arc_start, u32(len(rounded.vertices))}
		for vertex in arc_vertices.start ..< arc_vertices.end {
			append(&rounded.outlines.indices, vertex)
		}
		concave_corner: Maybe(u32)
		if !arc.convex {
			vertex := add_vertex(&rounded.vertices, moving_fixed(corner))
			append(&rounded.core.indices, vertex)
			concave_corner = vertex
		}
		after := add_core_vertex(rounded, core_start, moving_along(corner, last, reach))
		if vertex, concave := concave_corner.?; concave {
			add_fan(&rounded.corners, vertex, arc_vertices)
		} else {
			middle := arc_vertices.start + (arc_vertices.end - arc_vertices.start) / 2
			append(&rounded.corners, [3]u32{before, middle, after})
			add_fan(&rounded.corners, before, {arc_vertices.start, middle + 1})
			add_fan(&rounded.corners, after, {middle, arc_vertices.end})
		}
	}
	append(&rounded.core.ends, len(rounded.core.indices))
	append(&rounded.outlines.ends, len(rounded.outlines.indices))
}

// Adds `vertex`, and returns its index.
@(private = "file")
add_vertex :: proc(vertices: ^[dynamic]Moving, vertex: Moving) -> u32 {
	append(vertices, vertex)
	return u32(len(vertices) - 1)
}

// Adds `point_`, a point of the core that stays put, which the outline
// runs through too, unless the last point of the core's ring, which starts at
// `core_start`, is there, and returns its vertex.
@(private = "file")
add_core_vertex :: proc(rounded: ^Rounded_Polygon, core_start: int, point_: Moving) -> u32 {
	point_ := point_
	core := &rounded.core.indices
	if len(core) > core_start {
		last := core[len(core) - 1]
		if linalg.length(moving_at(&rounded.vertices[last], 0.0) - moving_at(&point_, 0.0)) < 1e-6 {
			return last
		}
	}
	vertex := add_vertex(&rounded.vertices, point_)
	append(core, vertex)
	append(&rounded.outlines.indices, vertex)
	return vertex
}

// Adds to `corners` the triangles from the vertex `from` to each step between
// the consecutive vertices `steps` of an arc.
@(private = "file")
add_fan :: proc(corners: ^[dynamic][3]u32, from: u32, steps: support.Range(u32)) {
	for v in steps.start ..< max(steps.end, 1) - 1 {
		append(corners, [3]u32{from, v, v + 1})
	}
}
