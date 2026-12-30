package mln_builtins

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Subdivision for the globe: polygons and lines split where they cross a
// grid of cells over the tile, so that they bend with the sphere. The
// algorithm derives from MapLibre GL JS's.

// A polygon's mesh, with vertices of its own.
//
// `add_tile_border_strips` must not grow the lists of the zero value, which
// have no allocator of their own. Free it with `subdivided_polygon_destroy`.
@(private)
Subdivided_Polygon :: struct {
	vertices:  [dynamic][2]i16, // Owned.
	triangles: [dynamic][3]u32, // Owned.
	// The outlines of the polygon's rings.
	lines:     [dynamic][2]u32, // Owned.
}

@(private)
subdivided_polygon_destroy :: proc(self: ^Subdivided_Polygon) {
	delete(self.vertices)
	delete(self.triangles)
	delete(self.lines)
	self^ = {}
}

when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_HEATMAP {
	// Triangulates `polygon`, an outer ring and its holes, and splits the
	// triangles on a grid of `granularity` cells per axis. On a tile at a pole,
	// the triangles along the pole's edge extend to the pole, and on the zoom 0
	// tile, which spans the antimeridian, triangles and lines that reach
	// outside the tile are dropped. The triangles are counter-clockwise in tile
	// space. `outline` adds the lines of the rings, subdivided as well.
	//
	// Returns memory from `allocator`; free it with `subdivided_polygon_destroy`.
	@(private, require_results)
	subdivide_polygon :: proc(
		polygon: ^mln_style.Tile_Feature_Geometry_Collection,
		canonical: mln_style.Canonical_Tile_ID,
		granularity: u32,
		outline: bool,
		tessellator: ^Tessellator,
		allocator := context.allocator,
	) -> Subdivided_Polygon {
		points := ring_points(polygon, allocator)
		defer delete(points, allocator)
		// The triangles are the tessellator's, valid until it triangulates
		// again: `subdivide_mesh` only reads them.
		triangles := tessellator_triangulate(tessellator, polygon.rings[:])
		mesh, sources := subdivide_mesh(
			points,
			triangles,
			polygon if outline else nil,
			true,
			canonical,
			granularity,
			allocator,
		)
		delete(sources)
		return mesh
	}

	// Splits a polygon and its outline at grid lines without extending the
	// fill beyond its boundary. A heatmap needs both to cover the same area.
	// Returns memory from `allocator`; free it with `subdivided_polygon_destroy`.
	@(private, require_results)
	subdivide_polygon_grid :: proc(
		polygon: ^mln_style.Tile_Feature_Geometry_Collection,
		granularity: u32,
		outline: bool,
		tessellator: ^Tessellator,
		allocator := context.allocator,
	) -> Subdivided_Polygon {
		points := ring_points(polygon, allocator)
		defer delete(points, allocator)
		mesh, sources := subdivide_mesh(
			points,
			tessellator_triangulate(tessellator, polygon.rings[:]),
			polygon if outline else nil,
			true,
			nil,
			granularity,
			allocator,
		)
		delete(sources)
		return mesh
	}
}

// The points of `polygon`'s rings, one after another. Returns memory from
// `allocator`; free it with `delete`.
@(private = "file", require_results)
ring_points :: proc(polygon: ^mln_style.Tile_Feature_Geometry_Collection, allocator := context.allocator) -> [][2]i16 {
	count := 0
	for ring in polygon.rings {
		count += len(ring)
	}
	points := make([dynamic][2]i16, 0, count, allocator)
	for ring in polygon.rings {
		append(&points, ..ring[:])
	}
	return points[:]
}

// Lengthens `sources` to `count`, which is never less than its length, with
// `max(u32)`.
@(private = "file")
resize_sources :: proc(sources: ^[dynamic]u32, count: int) {
	first := len(sources)
	resize(sources, count)
	slice.fill(sources[first:], max(u32))
}

// Splits `triangles`, indices into `points`, on a grid of `granularity`
// cells per axis, as `subdivide_polygon` splits a polygon's, without
// outlines. The mesh's first vertices are `points`, each its own even where
// two are at one place. Also returns, for each vertex of the mesh, the
// index of a triangle of `triangles` that it lies in, or `max(u32)` for a
// vertex that extends the mesh to a pole.
//
// Returns memory from `allocator`; free the mesh with
// `subdivided_polygon_destroy` and `sources` with `delete`.
@(private, require_results)
subdivide_triangles :: proc(
	points: [][2]i16,
	triangles: [][3]u32,
	canonical: mln_style.Canonical_Tile_ID,
	granularity: u32,
	allocator := context.allocator,
) -> (
	mesh: Subdivided_Polygon,
	sources: [dynamic]u32,
) {
	return subdivide_mesh(points, triangles, nil, false, canonical, granularity, allocator)
}

// The mesh of `subdivide_triangles`, with the `outline` of the polygon that
// `points` are the rings of, if any (nil: none), and the points at one place
// one vertex if `share_points`.
@(private = "file", require_results)
subdivide_mesh :: proc(
	points: [][2]i16,
	triangles: [][3]u32,
	outline: ^mln_style.Tile_Feature_Geometry_Collection,
	share_points: bool,
	canonical: Maybe(mln_style.Canonical_Tile_ID),
	granularity: u32,
	allocator := context.allocator,
) -> (
	mesh: Subdivided_Polygon,
	sources: [dynamic]u32,
) {
	subdivider := Subdivider {
		vertices    = make([dynamic][2]i16, allocator),
		allocator   = allocator,
		granularity = granularity,
		cell_size   = f64(mln_style.EXTENT) / f64(granularity),
	}
	defer subdivider_destroy(&subdivider)
	indices := make([]u32, len(points), allocator)
	defer delete(indices, allocator)
	for p, i in points {
		indices[i] = subdivider_index(&subdivider, ([2]f64)(p)) if share_points else subdivider_push(&subdivider, p)
	}
	whole := make([][3]u32, len(triangles), allocator)
	defer delete(whole, allocator)
	for triangle, i in triangles {
		whole[i] = {indices[triangle[0]], indices[triangle[1]], indices[triangle[2]]}
	}
	sources = make([dynamic]u32, allocator)
	resize_sources(&sources, len(subdivider.vertices))
	for triangle, source in whole {
		for i in triangle {
			sources[i] = min(sources[i], u32(source))
		}
	}
	// A vertex that splitting adds takes a source with an area where it
	// lies in one: a triangle whose corners lie on a line has no weights
	// for it.
	flat := make([]bool, len(whole), allocator)
	defer delete(flat, allocator)
	for triangle, i in whole {
		a := subdivider_position(&subdivider, triangle[0])
		b := subdivider_position(&subdivider, triangle[1])
		c := subdivider_position(&subdivider, triangle[2])
		flat[i] = linalg.cross(b - a, c - a) == 0.0
	}
	split, split_sources := subdivider_split_triangles(&subdivider, whole, allocator)
	defer delete(split_sources)
	resize_sources(&sources, len(subdivider.vertices))
	for triangle, at in split {
		source := split_sources[at]
		for i in triangle {
			current := sources[i]
			if current == max(u32) || (flat[current] && !flat[source]) {
				sources[i] = source
			}
		}
	}
	lines :=
		subdivider_outline(&subdivider, outline, allocator) if outline != nil else make([dynamic][2]u32, allocator)

	tile, has_tile := canonical.?
	if has_tile {
		subdivider_move_off_pole_rows(&subdivider)
		subdivider_add_pole_caps(&subdivider, &split, tile)
	}
	if granularity >= 2 && has_tile && tile.z == 0 {
		inside :: proc(vertices: [][2]i16, i: u32) -> bool {
			x := i32(vertices[i].x)
			return 0 <= x && x <= mln_style.EXTENT
		}
		vertices := subdivider.vertices[:]
		kept := 0
		for triangle in split {
			if inside(vertices, triangle[0]) && inside(vertices, triangle[1]) && inside(vertices, triangle[2]) {
				split[kept] = triangle
				kept += 1
			}
		}
		resize(&split, kept)
		kept = 0
		for line in lines {
			if inside(vertices, line[0]) && inside(vertices, line[1]) {
				lines[kept] = line
				kept += 1
			}
		}
		resize(&lines, kept)
	}
	resize_sources(&sources, len(subdivider.vertices))
	mesh = {
		vertices  = subdivider.vertices,
		triangles = split,
		lines     = lines,
	}
	subdivider.vertices = {}
	return mesh, sources
}

// Free it with `subdivider_destroy`.
@(private = "file")
Subdivider :: struct {
	vertices:    [dynamic][2]i16, // Owned.
	// The first vertex at each position, by the position's hash: its index plus
	// one, or 0 for a free slot. At least half of the slots are free, and there
	// are none yet or a power of two. A map of positions would hold the vertices
	// once more, and spend most of the splitting's time.
	slots:       []u32, // Owned.
	granularity: u32,
	cell_size:   f64,
	allocator:   runtime.Allocator,
}

@(private = "file")
subdivider_destroy :: proc(self: ^Subdivider) {
	delete(self.vertices)
	delete(self.slots, self.allocator)
	self^ = {}
}

// The slot of the first vertex at `p`, or the free one where it goes. Valid
// until the next vertex is added.
@(private = "file", require_results)
subdivider_slot :: proc(self: ^Subdivider, p: [2]i16) -> ^u32 {
	key := (u32(u16(p.x)) << 16) | u32(u16(p.y))
	mask := len(self.slots) - 1
	// The product's upper bits depend on all of the key's.
	at := int(u64(key) * 0x9e37_79b9_7f4a_7c15 >> 32)
	for {
		slot := &self.slots[at & mask]
		if slot^ == 0 || self.vertices[slot^ - 1] == p {
			return slot
		}
		at += 1
	}
}

// Makes room in the slots for one more vertex.
@(private = "file")
subdivider_reserve_slot :: proc(self: ^Subdivider) {
	if 2 * (len(self.vertices) + 1) <= len(self.slots) {
		return
	}
	old := self.slots
	self.slots = make([]u32, max(2 * len(old), 64), self.allocator)
	for held in old {
		if held != 0 {
			subdivider_slot(self, self.vertices[held - 1])^ = held
		}
	}
	delete(old, self.allocator)
}

// The index of the vertex at `p`, rounded to tile coordinates, which
// is added if there is none there yet.
@(private = "file")
subdivider_index :: proc(self: ^Subdivider, p: [2]f64) -> u32 {
	// Every point is a tile coordinate, or within a triangle of them,
	// so the casts never saturate.
	p := [2]i16{support.saturating_cast(i16, support.round(p.x)), support.saturating_cast(i16, support.round(p.y))}
	subdivider_reserve_slot(self)
	slot := subdivider_slot(self, p)
	if slot^ == 0 {
		append(&self.vertices, p)
		slot^ = u32(len(self.vertices))
	}
	return slot^ - 1
}

// Adds a vertex at `p`, even if there is one there already, which
// `subdivider_index` then finds if it is the first.
@(private = "file")
subdivider_push :: proc(self: ^Subdivider, p: [2]i16) -> u32 {
	subdivider_reserve_slot(self)
	slot := subdivider_slot(self, p)
	append(&self.vertices, p)
	index := u32(len(self.vertices) - 1)
	if slot^ == 0 {
		slot^ = index + 1
	}
	return index
}

@(private = "file", require_results)
subdivider_position :: proc(self: ^Subdivider, index: u32) -> [2]f64 {
	return ([2]f64)(self.vertices[index])
}

// Splits each triangle by the rows of cells it crosses, and each row
// by the cell boundaries in it. Also returns the index of the triangle
// each piece was split from. Returns memory from `allocator`; free each list
// with `delete`.
@(private = "file", require_results)
subdivider_split_triangles :: proc(
	self: ^Subdivider,
	triangles: [][3]u32,
	allocator := context.allocator,
) -> (
	split: [dynamic][3]u32,
	sources: [dynamic]u32,
) {
	if self.granularity < 2 {
		split = slice.clone_to_dynamic(triangles, allocator)
		wind_counter_clockwise(self.vertices[:], split[:])
		sources = make([dynamic]u32, len(split), allocator)
		for &source, i in sources {
			source = u32(i)
		}
		return split, sources
	}

	split = make([dynamic][3]u32, allocator)
	sources = make([dynamic]u32, allocator)
	ring := make([dynamic]u32, allocator)
	defer delete(ring)
	for triangle, source in triangles {
		corners := [3][2]f64 {
			subdivider_position(self, triangle[0]),
			subdivider_position(self, triangle[1]),
			subdivider_position(self, triangle[2]),
		}
		min_ := glam.d_vec2_min(glam.d_vec2_min(corners[0], corners[1]), corners[2])
		max_ := glam.d_vec2_max(glam.d_vec2_max(corners[0], corners[1]), corners[2])
		if min_.x == max_.x || min_.y == max_.y {
			continue
		}
		first_row := support.saturating_cast(i32, support.floor(min_.y / self.cell_size))
		end_row := support.saturating_cast(i32, support.ceil(max_.y / self.cell_size))
		for row in first_row ..< end_row {
			subdivider_row_ring(self, row, &corners, triangle, &ring)
			scanline_triangulate_vertex_ring(self.vertices[:], ring[:], &split)
		}
		for len(sources) < len(split) {
			append(&sources, u32(source))
		}
	}
	return split, sources
}

// Makes `ring` the convex ring of the part of the triangle with `corners` and
// vertex `indices` that lies in a row of cells, with a vertex wherever
// its edges cross a cell boundary.
@(private = "file")
subdivider_row_ring :: proc(self: ^Subdivider, row: i32, corners: ^[3][2]f64, indices: [3]u32, ring: ^[dynamic]u32) {
	top := f64(row) * self.cell_size
	bottom := top + self.cell_size
	row := Row {
		top    = top,
		bottom = bottom,
	}
	clear(ring)

	for edge in 0 ..< 3 {
		a := corners[edge]
		b := corners[(edge + 1) % 3]
		c := corners[(edge + 2) % 3]
		b_index := indices[(edge + 1) % 3]
		dir := b - a
		horizontal := dir.y == 0.0
		b_in_row := b.y >= top && b.y <= bottom

		t_top := (top - a.y) / dir.y
		t_bottom := (bottom - a.y) / dir.y
		t_enter := support.min_num(t_top, t_bottom)
		t_exit := support.max_num(t_top, t_bottom)

		if (!horizontal && (t_enter >= 1.0 || t_exit <= 0.0)) || (horizontal && (a.y < top || a.y > bottom)) {
			// The edge misses the row.
			if b_in_row {
				append(ring, b_index)
			}
			continue
		}

		if !horizontal && t_enter > 0.0 {
			append(ring, subdivider_index(self, a + dir * t_enter))
		}
		enter_x := a.x + dir.x * support.max_num(t_enter, 0.0)
		exit_x := a.x + dir.x * support.min_num(t_exit, 1.0)
		if dir.x != 0.0 {
			subdivider_add_edge_crossings(self, ring, a, b, enter_x, exit_x)
		}
		if !horizontal && t_exit < 1.0 {
			append(ring, subdivider_index(self, a + dir * t_exit))
		}
		if horizontal || b_in_row {
			append(ring, b_index)
		}
		if !horizontal && (b.y <= top || b.y >= bottom) {
			subdivider_add_boundary_crossings(self, ring, a, b, c, exit_x, row)
		}
	}
}

// Adds where the edge from `a` to `b` crosses the vertical cell
// boundaries between `enter_x` and `exit_x`, where it is in the row.
@(private = "file")
subdivider_add_edge_crossings :: proc(self: ^Subdivider, ring: ^[dynamic]u32, a, b: [2]f64, enter_x, exit_x: f64) {
	dir := b - a
	from, to := enter_x, exit_x
	if dir.y == 0.0 {
		from, to = a.x, b.x
	}
	cells := subdivider_cells_between(self, from, to)
	for x in subdivider_cells_between_next(&cells) {
		append(ring, subdivider_index(self, {x, a.y + dir.y * (x - a.x) / dir.x}))
	}
}

// Adds the cell corners along the row's boundary between where the
// edge from `a` to `b` leaves the row, at `exit_x`, and where the
// triangle's next edge that enters it does.
@(private = "file")
subdivider_add_boundary_crossings :: proc(
	self: ^Subdivider,
	ring: ^[dynamic]u32,
	a, b, c_: [2]f64,
	exit_x: f64,
	row: Row,
) {
	next := c_ - b
	if next.y == 0.0 && (c_.y == row.top || c_.y == row.bottom) {
		return
	}

	// Where the next edge enters the row, or the edge after it when the
	// next one stays out of the row; a horizontal next edge never enters
	// it, and has no crossing to compute.
	enter_x: f64
	enters := false
	if next.y != 0.0 {
		t_top := (row.top - b.y) / next.y
		t_bottom := (row.bottom - b.y) / next.y
		t_enter := support.min_num(t_top, t_bottom)
		if t_enter < 1.0 && support.max_num(t_top, t_bottom) > 0.0 {
			enter_x, enters = b.x + next.x * t_enter, true
		}
	}
	if !enters {
		last := a - c_
		enter_x = c_.x + last.x * support.min_num((row.top - c_.y) / last.y, (row.bottom - c_.y) / last.y)
	}

	y := row.bottom if b.y > a.y else row.top
	cells := subdivider_cells_between(self, exit_x, enter_x)
	for x in subdivider_cells_between_next(&cells) {
		append(ring, subdivider_index(self, {x, y}))
	}
}

// The iterator that `subdivider_cells_between` returns: iterate with
// `subdivider_cells_between_next`. It borrows nothing.
@(private = "file")
Subdivider_Cells_Between_Iter :: struct {
	// The boundaries yielded so far, and how many there are.
	k, count:    i32,
	// The first and last cell boundary, from the left.
	left, right: i32,
	forward:     bool,
	cell_size:   f64,
}

// The cell boundaries strictly between `from` and `to`, in order from
// `from`.
@(private = "file", require_results)
subdivider_cells_between :: proc(self: ^Subdivider, from, to: f64) -> Subdivider_Cells_Between_Iter {
	left := support.saturating_cast(i32, support.floor(support.min_num(from, to) / self.cell_size)) + 1
	right := support.saturating_cast(i32, support.ceil(support.max_num(from, to) / self.cell_size)) - 1
	return {
		count = max(right - left + 1, 0),
		left = left,
		right = right,
		forward = from < to,
		cell_size = self.cell_size,
	}
}

// The next cell boundary.
@(private = "file")
subdivider_cells_between_next :: proc(it: ^Subdivider_Cells_Between_Iter) -> (x: f64, ok: bool) {
	if it.k >= it.count {
		return 0.0, false
	}
	cell := it.left + it.k if it.forward else it.right - it.k
	it.k += 1
	return f64(cell) * it.cell_size, true
}

// The lines of the polygon's rings, closed and subdivided. Returns memory from
// `allocator`; free it with `delete`.
@(private = "file", require_results)
subdivider_outline :: proc(
	self: ^Subdivider,
	polygon: ^mln_style.Tile_Feature_Geometry_Collection,
	allocator := context.allocator,
) -> [dynamic][2]u32 {
	lines := make([dynamic][2]u32, allocator)
	for ring in polygon.rings {
		path := subdivide_vertex_line(ring[:], self.granularity, true, allocator)
		defer delete(path)
		for i in 1 ..< len(path) {
			from := subdivider_index(self, ([2]f64)(path[i - 1]))
			to := subdivider_index(self, ([2]f64)(path[i]))
			append(&lines, [2]u32{from, to})
		}
	}
	return lines
}

// Moves any vertex on a pole's row off it, so that the caps get pole
// vertices of their own. The vertex's index moves with it, or a cap
// would find the moved one again at its old position.
@(private = "file")
subdivider_move_off_pole_rows :: proc(self: ^Subdivider) {
	on_pole :: proc(p: [2]i16) -> bool {
		return p.y == mln_engine.GLOBE_NORTH_POLE_Y || p.y == mln_engine.GLOBE_SOUTH_POLE_Y
	}
	// Those already where one moves to come first.
	slice.zero(self.slots)
	for vertex, index in self.vertices {
		if slot := subdivider_slot(self, vertex); !on_pole(vertex) && slot^ == 0 {
			slot^ = u32(index) + 1
		}
	}
	for &vertex, index in self.vertices {
		if !on_pole(vertex) {
			continue
		}
		vertex.y += 1 if vertex.y == mln_engine.GLOBE_NORTH_POLE_Y else -1
		if slot := subdivider_slot(self, vertex); slot^ == 0 {
			slot^ = u32(index) + 1
		}
	}
}

// On a tile at a pole, extends every triangle edge on the pole's edge
// of the tile to the pole, with a quad.
@(private = "file")
subdivider_add_pole_caps :: proc(self: ^Subdivider, triangles: ^[dynamic][3]u32, tile: mln_style.Canonical_Tile_ID) {
	Pole :: struct {
		at_pole: bool,
		edge_y:  i16,
		pole_y:  i16,
	}

	last_row := (u32(1) << (tile.z & 31)) - 1
	poles := [2]Pole {
		{tile.y == 0, 0, mln_engine.GLOBE_NORTH_POLE_Y},
		{tile.y == last_row, i16(mln_style.EXTENT), mln_engine.GLOBE_SOUTH_POLE_Y},
	}
	count := len(triangles)
	for i in 0 ..< count {
		triangle := triangles[i]
		for pole in poles {
			if !pole.at_pole {
				continue
			}
			for e in 0 ..< 3 {
				i0, i1 := triangle[e], triangle[(e + 1) % 3]
				v0, v1 := self.vertices[i0], self.vertices[i1]
				if v0.y == pole.edge_y && v1.y == pole.edge_y {
					p0 := subdivider_index(self, {f64(v0.x), f64(pole.pole_y)})
					p1 := subdivider_index(self, {f64(v1.x), f64(pole.pole_y)})
					if (v0.x > v1.x) == (pole.pole_y == mln_engine.GLOBE_NORTH_POLE_Y) {
						append(triangles, [3]u32{i1, i0, p0}, [3]u32{p1, i1, p0})
					} else {
						append(triangles, [3]u32{i0, i1, p0}, [3]u32{i1, p1, p0})
					}
				}
			}
		}
	}
}

// A row of cells' top and bottom.
@(private = "file")
Row :: struct {
	top:    f64,
	bottom: f64,
}

// How far past the tile border `add_tile_border_strips` reaches: several
// times the widest sliver between the meshes of neighboring zoom levels
// (about 2π units with the globe's granularities), and inside the stencil
// masks' border.
@(private)
TILE_BORDER_STRIP_WIDTH :: i16(mln_style.EXTENT / 256)

// Extends every triangle edge that lies on the tile border with nothing
// beyond it by a strip `width` units outside the tile.
//
// Tiles of neighboring zoom levels split their shared edge at different
// points, and only the stencil masks' borders cover the slivers between the
// two meshes. The strip lets a fill that ends exactly at the tile border
// reach them, as the geometry of a tile with a buffer does. An edge with
// triangles on both sides of the border belongs to a tile with a buffer and
// gets none, and neither do pole borders or the zoom 0 tile's antimeridian
// edges.
@(private)
add_tile_border_strips :: proc(mesh: ^Subdivided_Polygon, canonical: mln_style.Canonical_Tile_ID, width: i16) {
	Border_Edge :: struct {
		a, b: u32,
		// The outward direction, -1, 0 or 1 on each axis.
		out:  [2]i16,
		uses: u32,
	}

	extent := i16(mln_style.EXTENT)
	north_pole_tile := canonical.y == 0
	south_pole_tile := canonical.y == (u32(1) << (canonical.z & 31)) - 1
	wraps_x := canonical.z == 0
	vertices := &mesh.vertices

	edges := make([dynamic]Border_Edge)
	defer delete(edges)
	edge_indices := make(map[[2]u32]int)
	defer delete(edge_indices)
	for triangle in mesh.triangles {
		for e in 0 ..< 3 {
			a, b := triangle[e], triangle[(e + 1) % 3]
			pa, pb := vertices[a], vertices[b]
			out: [2]i16
			if pa.x == pb.x && !wraps_x {
				switch pa.x {
				case 0:
					out.x = -1
				case extent:
					out.x = 1
				}
			}
			if pa.y == pb.y {
				switch {
				case pa.y == 0 && !north_pole_tile:
					out.y = -1
				case pa.y == extent && !south_pole_tile:
					out.y = 1
				}
			}
			if out == {} {
				continue
			}
			_, index, just_inserted, _ := map_entry(&edge_indices, [2]u32{min(a, b), max(a, b)})
			if just_inserted {
				append(&edges, Border_Edge{a = a, b = b, out = out})
				index^ = len(edges) - 1
			}
			edges[index^].uses += 1
		}
	}

	// A vertex of the border, and the direction it was moved in.
	Outer_Vertex :: struct {
		index: u32,
		out:   [2]i16,
	}
	outer :: proc(
		outer_vertices: ^map[Outer_Vertex]u32,
		vertices: ^[dynamic][2]i16,
		width: i16,
		index: u32,
		out: [2]i16,
	) -> u32 {
		_, held, just_inserted, _ := map_entry(outer_vertices, Outer_Vertex{index = index, out = out})
		if just_inserted {
			p := vertices[index]
			append(vertices, p + out * width)
			held^ = u32(len(vertices) - 1)
		}
		return held^
	}
	outer_vertices := make(map[Outer_Vertex]u32)
	defer delete(outer_vertices)
	first_strip := len(mesh.triangles)
	for edge in edges {
		if edge.uses != 1 {
			continue
		}
		outer_a := outer(&outer_vertices, vertices, width, edge.a, edge.out)
		outer_b := outer(&outer_vertices, vertices, width, edge.b, edge.out)
		append(&mesh.triangles, [3]u32{edge.a, edge.b, outer_b}, [3]u32{edge.a, outer_b, outer_a})
	}
	wind_counter_clockwise(vertices[:], mesh.triangles[first_strip:])
}

// Inserts a vertex wherever the line crosses a cell boundary; `is_ring`
// closes the line first. Returns memory from `allocator`; free it with
// `delete`.
@(private, require_results)
subdivide_vertex_line :: proc(
	line: [][2]i16,
	granularity: u32,
	is_ring: bool,
	allocator := context.allocator,
) -> mln_style.Geometry_Coordinates {
	if len(line) < 2 {
		return make(mln_style.Geometry_Coordinates, allocator)
	}
	close_ring := is_ring && line[0] != line[len(line) - 1]
	if granularity < 2 {
		whole := make(mln_style.Geometry_Coordinates, 0, len(line) + 1, allocator)
		append(&whole, ..line)
		if close_ring {
			append(&whole, line[0])
		}
		return whole
	}

	cell_size := support.floor(f64(mln_style.EXTENT) / f64(granularity))
	result := slice.clone_to_dynamic(line[:1], allocator)
	// The values are integral and in range.
	push :: proc(result: ^mln_style.Geometry_Coordinates, p: [2]f64) {
		p := [2]i16{support.saturating_cast(i16, p.x), support.saturating_cast(i16, p.y)}
		if result[len(result) - 1] != p {
			append(result, p)
		}
	}

	segments := len(line) if close_ring else len(line) - 1
	for i in 0 ..< segments {
		p0, p1 := line[i], line[(i + 1) % len(line)]
		grid_crossings(p0, p1, cell_size, &result, proc(result: ^mln_style.Geometry_Coordinates, _: f64, p: [2]f64) {
			push(result, p)
		})
		push(&result, ([2]f64)(p1))
	}
	return result
}

// Visits the interior grid crossings of the segment from `p0` to `p1` in
// order: calls `push` with `env`, the fraction of the segment before rounding
// the crossing to tile coordinates, and the crossing. Borrows `env`.
@(private)
grid_crossings :: proc(p0, p1: [2]i16, cell_size: f64, env: ^$E, $push: proc(env: ^E, t: f64, at: [2]f64)) {
	// The distance to the next boundary on an axis, as a fraction of
	// the segment: infinite on an axis the segment doesn't move along.
	next_boundary :: proc(cell_size, at, dir: f64) -> f64 {
		if dir > 0.0 {
			return (support.floor(at / cell_size) + 1.0) * cell_size
		}
		return (support.ceil(at / cell_size) - 1.0) * cell_size
	}
	fraction :: proc(to_boundary, dir: f64) -> f64 {
		return math.INF_F64 if dir == 0.0 else to_boundary / abs(dir)
	}

	v0, v1 := ([2]f64)(p0), ([2]f64)(p1)
	dir := v1 - v0
	if dir == {0.0, 0.0} {
		return
	}
	at := v0
	for {
		boundary := [2]f64{next_boundary(cell_size, at.x, dir.x), next_boundary(cell_size, at.y, dir.y)}
		to_boundary := linalg.abs(at - boundary)
		to_end := linalg.abs(at - v1)
		fraction_x, fraction_y := fraction(to_boundary.x, dir.x), fraction(to_boundary.y, dir.y)

		if (to_end.x <= to_boundary.x || dir.x == 0.0) && (to_end.y <= to_boundary.y || dir.y == 0.0) {
			break
		}
		if (fraction_x < fraction_y && dir.x != 0.0) || dir.y == 0.0 {
			at = {boundary.x, at.y + dir.y * fraction_x}
			push(env, (at.x - v0.x) / dir.x, {at.x, support.round(at.y)})
		} else {
			at = {at.x + dir.x * fraction_y, boundary.y}
			push(env, (at.y - v0.y) / dir.y, {support.round(at.x), at.y})
		}
	}
}

// Reorders every triangle to counter-clockwise winding in tile space.
@(private)
wind_counter_clockwise :: proc(vertices: [][2]i16, triangles: [][3]u32) {
	for &triangle in triangles {
		a := ([2]f64)(vertices[triangle[0]])
		b := ([2]f64)(vertices[triangle[1]])
		c := ([2]f64)(vertices[triangle[2]])
		if linalg.cross(b - a, c - a) > 0.0 {
			triangle[1], triangle[2] = triangle[2], triangle[1]
		}
	}
}

// Triangulates an ordered convex ring of vertex indices by walking outward
// from its leftmost vertex. An empty ring adds no triangles.
@(private)
scanline_triangulate_vertex_ring :: proc(vertices: [][2]i16, ring: []u32, triangles: ^[dynamic][3]u32) {
	if len(ring) == 0 {
		return
	}
	leftmost := 0
	for i, at in ring {
		if vertices[i].x < vertices[ring[leftmost]].x {
			leftmost = at
		}
	}
	n := len(ring)

	// The edge between the two sides walked so far, from one to the other.
	edge_a, edge_b := leftmost, (leftmost + 1) % n
	for {
		candidate_a := (edge_a + n - 1) % n
		candidate_b := (edge_b + 1) % n
		a, b := ([2]f64)(vertices[ring[edge_a]]), ([2]f64)(vertices[ring[edge_b]])
		ca, cb := ([2]f64)(vertices[ring[candidate_a]]), ([2]f64)(vertices[ring[candidate_b]])
		// The leftmost candidate, or of two level ones, the one furthest to
		// the edge's right.
		pick_a: bool
		if ca.x == cb.x {
			normal := glam.d_vec2_perp(b - a) * (-1.0 if a.y < b.y else 1.0)
			pick_a = linalg.dot(ca - a, normal) > linalg.dot(cb - a, normal)
		} else {
			pick_a = ca.x < cb.x
		}

		ia, ib := ring[edge_a], ring[edge_b]
		c := ring[candidate_a if pick_a else candidate_b]
		if c != ia && c != ib && ia != ib {
			append(triangles, [3]u32{ib, ia, c})
		}
		if pick_a {
			edge_a = candidate_a
		} else {
			edge_b = candidate_b
		}
		if candidate_a == candidate_b {
			break
		}
	}
}
