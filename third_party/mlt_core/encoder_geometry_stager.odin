package mln_third_party_mlt_core

// Pushing each feature's geometry into a layer's `Geometry_Values`, wound and optionally vertex-sorted.
//
// A polygon's rings are a `[][][2]i32`, several polygons a `[][][][2]i32`.
// Rings and lines that the stager reverses or rotates live in temp memory.

import "base:runtime"
import "core:math/linalg"
import "core:slice"

import "mln:support"
import geo_types "mln:third_party/geo_types"

// Pushes features one after another, winding rings as MVT does.
// Under vertex sort, each ring, line and `Multi_Point` starts near the vertex stored before it, see `encoder_config_with_vertex_sort`.
// When tracking, it records where each stored vertex of a feature came from, for the values held per vertex.
//
// Free with `geometry_stager_destroy`.
@(private)
Geometry_Stager :: struct {
	values:    ^Geometry_Values, // Borrowed: valid until the stager is destroyed.
	sort:      bool,
	track:     bool,
	// Entry `i` is the position among the feature's stored source vertices of the vertex stored at `i`.
	moved:     [dynamic]int, // Owned.
	// Whether `moved` differs from the source order.
	permuted:  bool,
	// Makes `moved` and every array `values` does not have yet.
	allocator: runtime.Allocator,
}

// Stages into `values` in source order, without recording vertex moves.
//
// Free with `geometry_stager_destroy`.
@(private, require_results)
geometry_stager_make :: proc(values: ^Geometry_Values, allocator := context.allocator) -> Geometry_Stager {
	return Geometry_Stager{values = values, moved = make([dynamic]int, allocator), allocator = allocator}
}

// Frees `moved`.
@(private)
geometry_stager_destroy :: proc(self: ^Geometry_Stager) {
	delete(self.moved)
	self^ = {}
}

// Vertex-sorts each feature when `sort`.
//
// Takes ownership of `self` and returns it.
@(private, require_results)
geometry_stager_vertex_sorted :: proc(self: Geometry_Stager, sort_: bool) -> Geometry_Stager {
	self := self
	self.sort = sort_
	return self
}

// Records where each stored vertex came from when `track`, see `geometry_stager_finish_feature`.
//
// Takes ownership of `self` and returns it.
@(private, require_results)
geometry_stager_tracked :: proc(self: Geometry_Stager, track: bool) -> Geometry_Stager {
	self := self
	self.track = track
	return self
}

// Ends the feature pushed since the last call, returning where each of its stored vertices came from.
// Is `Vertex_Moves_Kept` when not tracking.
//
// Returns memory from the stager's allocator; free it with `vertex_moves_destroy`.
@(private)
geometry_stager_finish_feature :: proc(self: ^Geometry_Stager) -> Vertex_Moves {
	moved := self.moved
	self.moved = make([dynamic]int, self.allocator)
	permuted := self.permuted
	self.permuted = false
	if permuted {
		return moved
	}
	delete(moved)
	return Vertex_Moves_Kept{}
}

@(private)
geometry_stager_geom :: proc(self: ^Geometry_Stager, geom: ^geo_types.Geometry(i32)) {
	switch &g in geom {
	case geo_types.Point(i32):
		geometry_stager_point(self, g.coord)
	case geo_types.Line(i32):
		geometry_stager_line(self, {g.start, g.end})
	case geo_types.Line_String(i32):
		geometry_stager_line(self, g.coords[:])
	case geo_types.Polygon(i32):
		geometry_stager_polygon(self, rings(&g))
	case geo_types.Multi_Point(i32):
		geometry_stager_multi_point(self, slice.reinterpret([][2]i32, g.points[:]))
	case geo_types.Multi_Line_String(i32):
		lines := make([][][2]i32, len(g.lines), context.temp_allocator)
		for &ls, i in g.lines {
			lines[i] = ls.coords[:]
		}
		geometry_stager_multi_line(self, lines)
	case geo_types.Multi_Polygon(i32):
		polygons := make([][][][2]i32, len(g.polygons), context.temp_allocator)
		for &p, i in g.polygons {
			polygons[i] = rings(&p)
		}
		geometry_stager_multi_polygon(self, polygons)
	case geo_types.Triangle(i32):
		polygon := geo_types.triangle_to_polygon(g, context.temp_allocator)
		geometry_stager_polygon(self, rings(&polygon))
	case geo_types.Rect(i32):
		polygon := geo_types.rect_to_polygon(g, context.temp_allocator)
		geometry_stager_polygon(self, rings(&polygon))
	case geo_types.Geometry_Collection(i32):
		for &member in g.geometries {
			geometry_stager_geom(self, &member)
		}
	}
}

#assert(size_of(geo_types.Point(i32)) == size_of([2]i32))

@(private)
geometry_stager_point :: proc(self: ^Geometry_Stager, coord: [2]i32) {
	geometry_stager_keep(self, 1)
	geometry_values_push_point(self.values, coord, self.allocator)
}

@(private)
geometry_stager_multi_point :: proc(self: ^Geometry_Stager, points: [][2]i32) {
	if !self.sort {
		geometry_values_push_multi_point(self.values, points, self.allocator)
		geometry_stager_keep(self, len(points))
		return
	}
	chain := nearest_neighbour_chain(points, geometry_stager_last_vertex(self), context.temp_allocator)
	geometry_stager_record(self, chain)
	placed := make([][2]i32, len(chain), context.temp_allocator)
	for i, j in chain {
		placed[j] = points[i]
	}
	geometry_values_push_multi_point(self.values, placed, self.allocator)
}

@(private)
geometry_stager_line :: proc(self: ^Geometry_Stager, line: [][2]i32) {
	placed := geometry_stager_place_line(self, line, geometry_stager_last_vertex(self))
	geometry_values_push_linestring(self.values, placed, self.allocator)
}

@(private)
geometry_stager_multi_line :: proc(self: ^Geometry_Stager, lines: [][][2]i32) {
	if !self.sort && !self.track {
		geometry_values_push_multi_linestring(self.values, lines, self.allocator)
		return
	}
	last := geometry_stager_last_vertex(self)
	placed := make([][][2]i32, len(lines), context.temp_allocator)
	for line, i in lines {
		placed_line := geometry_stager_place_line(self, line, last)
		if len(placed_line) > 0 {
			last = placed_line[len(placed_line) - 1]
		}
		placed[i] = placed_line
	}
	geometry_values_push_multi_linestring(self.values, placed, self.allocator)
}

// Pushes a polygon given as its rings, exterior first, each open or closed.
@(private)
geometry_stager_polygon :: proc(self: ^Geometry_Stager, rings: [][][2]i32) {
	if !self.sort && !self.track && !any_reversal(rings) {
		geometry_values_push_wound_polygon(self.values, rings, self.allocator)
		return
	}
	last := geometry_stager_last_vertex(self)
	placed := geometry_stager_place_rings(self, rings, &last)
	geometry_values_push_wound_polygon(self.values, placed, self.allocator)
}

// Pushes polygons, each given as its rings like `geometry_stager_polygon`.
@(private)
geometry_stager_multi_polygon :: proc(self: ^Geometry_Stager, polygons: [][][][2]i32) {
	if !self.sort && !self.track && !slice.any_of_proc(polygons, any_reversal) {
		geometry_values_push_wound_multi_polygon(self.values, polygons, self.allocator)
		return
	}
	last := geometry_stager_last_vertex(self)
	placed := make([][][][2]i32, len(polygons), context.temp_allocator)
	for rings, i in polygons {
		placed[i] = geometry_stager_place_rings(self, rings, &last)
	}
	geometry_values_push_wound_multi_polygon(self.values, placed, self.allocator)
}

// The vertex stored last, or the origin the vertex deltas start from.
@(private)
geometry_stager_last_vertex :: proc(self: ^Geometry_Stager) -> [2]i32 {
	return geometry_values_last_vertex(self.values) or_else {}
}

// Records `len` vertices that keep their place.
@(private = "file")
geometry_stager_keep :: proc(self: ^Geometry_Stager, len_: int) {
	if self.track {
		base := len(self.moved)
		for i in base ..< base + len_ {
			append(&self.moved, i)
		}
	}
}

// Records the next part's vertices, stored in `order` of their position in the part.
@(private = "file")
geometry_stager_record :: proc(self: ^Geometry_Stager, order: []int) {
	if !self.track {
		return
	}
	if !self.permuted {
		for at, i in order {
			if i != at {
				self.permuted = true
				break
			}
		}
	}
	base := len(self.moved)
	for at in order {
		append(&self.moved, base + at)
	}
}

// The line, reversed under vertex sort when its end is nearer `last` than its start.
//
// Returns `line` itself, or a reversed copy in temp memory.
@(private = "file")
geometry_stager_place_line :: proc(self: ^Geometry_Stager, line: [][2]i32, last: [2]i32) -> [][2]i32 {
	reverse := false
	if self.sort && len(line) > 0 {
		first, end := line[0], line[len(line) - 1]
		reverse = distance(last, end) < distance(last, first)
	}
	if !reverse {
		geometry_stager_keep(self, len(line))
		return line
	}
	order := make([]int, len(line), context.temp_allocator)
	for i in 0 ..< len(line) {
		order[i] = len(line) - 1 - i
	}
	geometry_stager_record(self, order)
	reversed := make([][2]i32, len(line), context.temp_allocator)
	for c, i in line {
		reversed[len(line) - 1 - i] = c
	}
	return reversed
}

// The rings of one polygon, each wound and, under vertex sort, rotated to start near the vertex stored before it.
//
// The slice, and each ring the stager changed, live in temp memory.
@(private = "file")
geometry_stager_place_rings :: proc(self: ^Geometry_Stager, rings: [][][2]i32, last: ^[2]i32) -> [][][2]i32 {
	out := make([][][2]i32, len(rings), context.temp_allocator)
	for ring, i in rings {
		placed_ring := geometry_stager_place_ring(self, ring, i == 0, last^)
		stored := placed_ring[:stored_len(placed_ring)]
		if len(stored) > 0 {
			last^ = stored[len(stored) - 1]
		}
		out[i] = placed_ring
	}
	return out
}

// The ring wound for its role and, under vertex sort, rotated to start at its stored vertex nearest `last`.
// Only rings of 3 or more stored vertices are rotated.
// A changed ring comes back closed.
//
// Returns `ring` itself, or a changed copy in temp memory.
@(private = "file")
geometry_stager_place_ring :: proc(self: ^Geometry_Stager, ring: [][2]i32, exterior: bool, last: [2]i32) -> [][2]i32 {
	len_ := stored_len(ring)
	stored := ring[:len_]
	reverse := needs_reversal(ring, exterior)
	wound :: proc(i: int, reverse: bool, len_: int) -> int {
		return reversed_position(i, len_) if reverse else i
	}
	start := 0
	if self.sort && len_ >= 3 {
		// The first of equally near ones.
		best := distance(last, stored[wound(0, reverse, len_)])
		for i in 1 ..< len_ {
			d := distance(last, stored[wound(i, reverse, len_)])
			if d < best {
				best = d
				start = i
			}
		}
	}
	if !reverse && start == 0 {
		geometry_stager_keep(self, len_)
		return ring
	}
	order := make([]int, len_, context.temp_allocator)
	for i in 0 ..< len_ {
		order[i] = wound((i + start) % len_, reverse, len_)
	}
	geometry_stager_record(self, order)
	placed := make([dynamic][2]i32, 0, len_ + 1, context.temp_allocator)
	for i in order {
		append(&placed, stored[i])
	}
	if len(placed) > 0 {
		append(&placed, placed[0])
	}
	return placed[:]
}

// Whether any ring of the polygon winds against MVT.
@(private = "file")
any_reversal :: proc(rings: [][][2]i32) -> bool {
	for ring, i in rings {
		if needs_reversal(ring, i == 0) {
			return true
		}
	}
	return false
}

// The Manhattan distance between two vertices.
@(private)
distance :: proc(a, b: [2]i32) -> u64 {
	return u64(abs(i64(a.x) - i64(b.x)) + abs(i64(a.y) - i64(b.y)))
}

// The order a walk from `start` visits `points` in, always stepping to the nearest point not yet visited, the earliest of equally near ones.
// Distinct points are bucketed in a grid of about one per cell, and copies of a point are visited together.
//
// Returns memory from `allocator`.
@(private = "file")
nearest_neighbour_chain :: proc(points: [][2]i32, start: [2]i32, allocator: runtime.Allocator) -> []int {
	by_coord := make([]int, len(points), context.temp_allocator)
	for i in 0 ..< len(points) {
		by_coord[i] = i
	}
	// By x, then y, then position.
	points_ := points
	support.sort_unstable_by_with_data(by_coord, proc(a, b: int, user_data: rawptr) -> bool {
			points := (^[][2]i32)(user_data)^
			pa, pb := points[a], points[b]
			if pa.x != pb.x {
				return pa.x < pb.x
			}
			if pa.y != pb.y {
				return pa.y < pb.y
			}
			return a < b
		}, &points_)
	// The runs of equal points.
	copies := make([dynamic][]int, context.temp_allocator)
	for begin := 0; begin < len(by_coord); {
		end := begin + 1
		for end < len(by_coord) && points[by_coord[end - 1]] == points[by_coord[end]] {
			end += 1
		}
		append(&copies, by_coord[begin:end])
		begin = end
	}
	// Numbered by first appearance, the nearest site tie-breaks to the earliest point.
	support.sort_unstable_by_key(copies[:], proc(same: []int) -> int {return same[0]})
	sites := make([][2]i32, len(copies), context.temp_allocator)
	for same, i in copies {
		sites[i] = points[same[0]]
	}
	chain := make([dynamic]int, 0, len(points), allocator)
	grid, ok := grid_make(sites, context.temp_allocator)
	if !ok {
		return chain[:]
	}
	defer grid_destroy(&grid)
	at := start
	for {
		site := grid_take_nearest(&grid, sites, at) or_break
		append(&chain, ..copies[site])
		at = sites[site]
	}
	return chain[:]
}

// The points not yet visited, by grid cell.
//
// Free with `grid_destroy`.
@(private = "file")
Grid :: struct {
	min:    [2]i64,
	max:    [2]i64,
	// How many cells each axis has.
	side:   i64,
	cell:   [2]i64,
	// Point indexes, grouped by cell.
	items:  [dynamic]u32, // Owned.
	// Where each cell's group starts in `items`.
	starts: [dynamic]u32, // Owned.
	// How many points of each cell's group are not yet visited, which come first in it.
	live:   [dynamic]u32, // Owned.
	// Where each point is in `items`.
	slots:  [dynamic]u32, // Owned.
	left:   int,
}

// A grid of all `points`, or `ok = false` when there are none.
//
// Returns memory from `allocator`; free it with `grid_destroy`.
@(private = "file")
grid_make :: proc(points: [][2]i32, allocator: runtime.Allocator) -> (grid: Grid, ok: bool) {
	if len(points) == 0 {
		return {}, false
	}
	first := points[0]
	min_ := ([2]i64)(first)
	max_ := min_
	for p in points {
		min_ = linalg.min(min_, ([2]i64)(p))
		max_ = linalg.max(max_, ([2]i64)(p))
	}
	side := i64(max(isqrt(len(points)), 1))
	cell := (max_ - min_) / side + 1
	grid = Grid {
		min    = min_,
		max    = max_,
		side   = side,
		cell   = cell,
		items  = make([dynamic]u32, len(points), allocator),
		starts = make([dynamic]u32, allocator),
		live   = make([dynamic]u32, int(side * side), allocator),
		slots  = make([dynamic]u32, len(points), allocator),
		left   = len(points),
	}
	cells := make([]int, len(points), context.temp_allocator)
	for p, i in points {
		cells[i] = grid_index(&grid, grid_cell_of(&grid, ([2]i64)(p)))
	}
	for c in cells {
		grid.live[c] += 1
	}
	next := u32(0)
	reserve(&grid.starts, len(grid.live))
	for count in grid.live {
		append(&grid.starts, next)
		next += count
	}
	fill := slice.clone(grid.starts[:], context.temp_allocator)
	for c, point in cells {
		slot := fill[c]
		fill[c] += 1
		grid.items[slot] = u32(point)
		grid.slots[point] = slot
	}
	return grid, true
}

// Frees the grid's arrays.
@(private = "file")
grid_destroy :: proc(self: ^Grid) {
	delete(self.items)
	delete(self.starts)
	delete(self.live)
	delete(self.slots)
	self^ = {}
}

@(private = "file")
grid_cell_of :: proc(self: ^Grid, p: [2]i64) -> [2]i64 {
	return (p - self.min) / self.cell
}

@(private = "file")
grid_index :: proc(self: ^Grid, cell: [2]i64) -> int {
	// Every cell that is asked for is in the grid.
	return int(cell.y * self.side + cell.x)
}

// Removes and returns the point nearest `at`, the earliest of equally near ones.
//
// `ok = false` once every point is taken.
@(private = "file")
grid_take_nearest :: proc(self: ^Grid, points: [][2]i32, at: [2]i32) -> (nearest: int, ok: bool) {
	if self.left == 0 {
		return 0, false
	}
	// Every point lies in the bounding box, so the nearest to `at` is the nearest to `at` clamped into it.
	clamped := [2]i64{clamp(i64(at.x), self.min.x, self.max.x), clamp(i64(at.y), self.min.y, self.max.y)}
	origin := grid_cell_of(self, clamped)
	from := ([2]i32)(clamped)
	step := u64(min(self.cell.x, self.cell.y))
	Best :: struct {
		d:     u64,
		point: u32,
	}
	best: Maybe(Best)
	for r in 0 ..< self.side {
		// A point in a cell `r` cells away along an axis is more than `r - 1` cells away along it.
		if b, has := best.?; has && r >= 1 && b.d <= u64(r - 1) * step {
			break
		}
		it := ring_cells(origin, r, self.side)
		for cell in ring_cells_next(&it) {
			c := grid_index(self, cell)
			start := int(self.starts[c])
			for point in self.items[start:start + int(self.live[c])] {
				d := distance(from, points[point])
				b, has := best.?
				if !has || d < b.d || (d == b.d && point < b.point) {
					best = Best{d, point}
				}
			}
		}
	}
	// `left > 0`, so a point was found.
	b := best.? or_else {}
	grid_remove(self, points, int(b.point))
	return int(b.point), true
}

@(private = "file")
grid_remove :: proc(self: ^Grid, points: [][2]i32, point: int) {
	p := points[point]
	c := grid_index(self, grid_cell_of(self, ([2]i64)(p)))
	slot := int(self.slots[point])
	last := int(self.starts[c] + self.live[c] - 1)
	self.items[slot], self.items[last] = self.items[last], self.items[slot]
	self.slots[self.items[slot]] = u32(slot)
	self.slots[point] = u32(last)
	self.live[c] -= 1
	self.left -= 1
}

// The square root of `n`, rounded down.
@(private = "file")
isqrt :: proc(n: int) -> int {
	if n < 2 {
		return n
	}
	// Newton's method from above, which ends at the floor of the root.
	x := n
	y := (x + 1) / 2
	for y < x {
		x = y
		y = (x + n / x) / 2
	}
	return x
}

// The cells of the square ring `r` cells around `origin`, within a grid of
// `side` cells per axis, as a cursor: the row below, the row above (unless `r`
// is 0), then the column left and the column right of the rows between them,
// each in increasing order.
@(private = "file")
Ring_Cells_Iter :: struct {
	origin: [2]i64,
	r:      i64,
	side:   i64,
	// The next of the ring's cells, counting the rows' first.
	index:  i64,
}

@(private = "file")
ring_cells :: proc(origin: [2]i64, r: i64, side: i64) -> Ring_Cells_Iter {
	return Ring_Cells_Iter{origin = origin, r = r, side = side}
}

@(private = "file")
ring_cells_next :: proc(it: ^Ring_Cells_Iter) -> (cell: [2]i64, ok: bool) {
	r := it.r
	lo, hi := it.origin.x - r, it.origin.x + r
	row_len := hi - lo + 1
	rows: i64 = 1 if r == 0 else 2
	col_len := max(2 * r - 1, 0)
	cols: i64 = 0 if r == 0 else 2
	total := rows * row_len + cols * col_len
	for it.index < total {
		k := it.index
		it.index += 1
		c: [2]i64
		if k < rows * row_len {
			row := k / row_len
			c = {lo + k % row_len, it.origin.y - r if row == 0 else it.origin.y + r}
		} else {
			side_k := k - rows * row_len
			col := side_k / col_len
			c = {lo if col == 0 else hi, it.origin.y - r + 1 + side_k % col_len}
		}
		if 0 <= c.x && c.x < it.side && 0 <= c.y && c.y < it.side {
			return c, true
		}
	}
	return {}, false
}
