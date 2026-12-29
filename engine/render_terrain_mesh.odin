package mln_engine

import mln_style "mln:style"

// The grid every terrain tile draws, the skirts that hide the cracks
// between neighbors at different zooms, and on the globe the caps that
// close the poles.

// The quads along each side of a tile's grid.
@(private)
MESH_SIZE :: u16(128)

// The y of a vertex at the north pole, which the globe's projection puts
// there.
@(private)
MESH_NORTH_POLE_Y :: min(i16)
// The y of a vertex at the south pole.
@(private)
MESH_SOUTH_POLE_Y :: max(i16)

// A vertex of the grid: x and y in tile units, 1 on a skirt's lower edge
// and 0 elsewhere, and 0.
@(private)
Terrain_Vertex :: [4]i16

// The grid of a terrain tile: `MESH_SIZE`² quads over the tile, with or
// without skirts on its four edges, and with caps from its north or south
// edge to the pole for a tile of the first or last row on the globe.
//
// Made by `terrain_mesh_make`; free it with `terrain_mesh_destroy`.
@(private)
Terrain_Mesh :: struct {
	vertices: [dynamic]Terrain_Vertex, // Owned.
	// Triangles, counterclockwise in clip space.
	indices:  [dynamic]u16, // Owned.
}

@(private)
terrain_mesh_destroy :: proc(self: ^Terrain_Mesh) {
	delete(self.vertices)
	delete(self.indices)
	self^ = {}
}

// The grid, with `skirts`, and with a cap to the north and the south
// pole where `poles` says so. A cap takes the place of its edge's skirt.
// Returns memory from `allocator`; free it with `terrain_mesh_destroy`.
@(private, require_results)
terrain_mesh_make :: proc(skirts: bool, poles: [2]bool, allocator := context.allocator) -> Terrain_Mesh {
	size := MESH_SIZE
	delta := i16(mln_style.EXTENT / i32(size))
	mesh := Terrain_Mesh {
		vertices = make([dynamic]Terrain_Vertex, allocator),
		indices  = make([dynamic]u16, allocator),
	}
	for y in 0 ..= i16(size) {
		for x in 0 ..= i16(size) {
			append(&mesh.vertices, Terrain_Vertex{x * delta, y * delta, 0, 0})
		}
	}
	row := size + 1
	for y := u16(0); y < size * size; y += row {
		for x in 0 ..< size {
			i := x + y
			append(&mesh.indices, i, i + row, i + row + 1)
			append(&mesh.indices, i, i + row + 1, i + 1)
		}
	}
	// The caps are the north and south skirts moved to the poles.
	extent := i16(mln_style.EXTENT)
	north, south: Maybe([2]i16)
	if poles[0] {
		north = [2]i16{MESH_NORTH_POLE_Y, 0}
	} else if skirts {
		north = [2]i16{0, 1}
	}
	if poles[1] {
		south = [2]i16{MESH_SOUTH_POLE_Y, 0}
	} else if skirts {
		south = [2]i16{extent, 1}
	}
	terrain_mesh_add_walls(&mesh, delta, north, south)
	if skirts {
		terrain_mesh_add_side_skirts(&mesh, delta)
	}
	return mesh
}

// The north and south walls: from the grid's first
// and last rows to the vertices at `north` and `south`, each a y and a
// skirt flag (1 for a skirt, whose lower vertices the vertex stage
// lowers, 0 for a cap to a pole); none for nil.
@(private = "file")
terrain_mesh_add_walls :: proc(self: ^Terrain_Mesh, delta: i16, north, south: Maybe([2]i16)) {
	size := MESH_SIZE
	row := size + 1
	// The index of the first vertex of `wall`'s.
	add_wall :: proc(self: ^Terrain_Mesh, delta: i16, wall: Maybe([2]i16)) -> (start: u16, ok: bool) {
		at := wall.? or_return
		start = u16(len(self.vertices))
		for x in 0 ..= i16(MESH_SIZE) {
			append(&self.vertices, Terrain_Vertex{x * delta, at[0], at[1], 0})
		}
		return start, true
	}
	top, has_top := add_wall(self, delta, north)
	bottom, has_bottom := add_wall(self, delta, south)
	top_edge, bottom_edge := u16(0), row * size
	for x in 0 ..< size {
		if has_bottom {
			append(&self.indices, bottom_edge + x, bottom + x, bottom + x + 1)
			append(&self.indices, bottom_edge + x, bottom + x + 1, bottom_edge + x + 1)
		}
		if has_top {
			append(&self.indices, top_edge + x, top + x + 1, top + x)
			append(&self.indices, top_edge + x, top_edge + x + 1, top + x + 1)
		}
	}
}

// The west and east skirts.
@(private = "file")
terrain_mesh_add_side_skirts :: proc(self: ^Terrain_Mesh, delta: i16) {
	size := MESH_SIZE
	row := size + 1
	extent := i16(mln_style.EXTENT)

	// The west and east walls have vertices of their own at the top too,
	// in pairs down each side.
	left := u16(len(self.vertices))
	right := left + row * 2
	for x in ([2]i16{0, extent}) {
		for y in 0 ..= i16(size) {
			for skirt in ([2]i16{0, 1}) {
				append(&self.vertices, Terrain_Vertex{x, y * delta, skirt, 0})
			}
		}
	}
	for y := u16(0); y < size * 2; y += 2 {
		append(&self.indices, left + y, left + y + 1, left + y + 3)
		append(&self.indices, left + y, left + y + 3, left + y + 2)
		append(&self.indices, right + y, right + y + 3, right + y + 1)
		append(&self.indices, right + y, right + y + 2, right + y + 3)
	}
}
