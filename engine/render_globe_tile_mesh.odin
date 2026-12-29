package mln_engine

import "core:slice"
import mln_style "mln:style"

@(private = "file")
EXTENT_STENCIL_BORDER :: mln_style.EXTENT / 128

@(private)
Tile_Mesh_Options :: struct {
	// Quads per axis; 1 is the plain tile quad. Capped so that every index
	// fits in 16 bits.
	granularity:          u32,
	// Adds a ring of quads `EXTENT / 128` units outside the tile, for
	// stencil masks.
	generate_borders:     bool,
	// Replaces the north border with geometry reaching the north pole
	// vertex.
	extend_to_north_pole: bool,
	extend_to_south_pole: bool,
}

// A grid over a tile on the globe: its vertices' `x, y` in tile units,
// and its triangles, counter-clockwise in tile space, of 16-bit indexes.
// A vertex at `GLOBE_NORTH_POLE_Y` or `GLOBE_SOUTH_POLE_Y` is at the pole.
//
// Free it with `tile_mesh_destroy`.
Tile_Mesh :: struct {
	vertices:  [dynamic][2]i16, // Owned.
	triangles: [dynamic][3]u16, // Owned.
}

// Returns memory from `allocator`; free it with `tile_mesh_destroy`.
@(require_results)
tile_mesh_clone :: proc(self: ^Tile_Mesh, allocator := context.allocator) -> Tile_Mesh {
	return {
		vertices = slice.clone_to_dynamic(self.vertices[:], allocator),
		triangles = slice.clone_to_dynamic(self.triangles[:], allocator),
	}
}

tile_mesh_destroy :: proc(self: ^Tile_Mesh) {
	delete(self.vertices)
	delete(self.triangles)
	self^ = {}
}

// Whether both have the same vertices and the same triangles.
@(require_results)
tile_mesh_equal :: proc(a, b: ^Tile_Mesh) -> bool {
	return slice.equal(a.vertices[:], b.vertices[:]) && slice.equal(a.triangles[:], b.triangles[:])
}

// The grid that draws the tile `canonical` on the globe, subdivided as
// `granularity` says at its zoom, reaching the poles where it touches
// them, and with a border outside the tile if `generate_borders`, for
// stencil masks. Returns memory from `allocator`; free it with
// `tile_mesh_destroy`.
@(require_results)
tile_mesh :: proc(
	canonical: mln_style.Canonical_Tile_ID,
	generate_borders: bool,
	granularity: mln_style.Subdivision_Granularity_Expression,
	allocator := context.allocator,
) -> Tile_Mesh {
	return create_tile_mesh(
		{
			granularity = mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
				granularity,
				canonical.z,
			),
			generate_borders = generate_borders,
			extend_to_north_pole = canonical.y == 0,
			extend_to_south_pole = canonical.y == (u32(1) << (canonical.z & 31)) - 1,
		},
		allocator,
	)
}

// A grid mesh covering one tile, optionally with borders and pole caps.
// Triangles are counter-clockwise in tile space. Returns memory from
// `allocator`; free it with `tile_mesh_destroy`.
@(private, require_results)
create_tile_mesh :: proc(options: Tile_Mesh_Options, allocator := context.allocator) -> Tile_Mesh {
	extra_quads_x := i32(2) if options.generate_borders else 0
	extra_quads_y :=
		i32(options.extend_to_north_pole || options.generate_borders) +
		i32(options.extend_to_south_pole || options.generate_borders)
	// At most 256 vertices per axis, so every index fits in 16 bits.
	max_granularity := 255 - max(extra_quads_x, extra_quads_y)
	granularity := i32(clamp(options.granularity, 1, u32(max_granularity)))
	quads_per_axis_x := granularity + extra_quads_x
	quads_per_axis_y := granularity + extra_quads_y
	vertices_per_axis_x := quads_per_axis_x + 1
	vertices_per_axis_y := quads_per_axis_y + 1
	offset_x := i32(-1) if options.generate_borders else 0
	offset_y := i32(-1) if options.generate_borders || options.extend_to_north_pole else 0
	end_x := granularity + i32(options.generate_borders)
	end_y := granularity + i32(options.generate_borders || options.extend_to_south_pole)

	mesh := Tile_Mesh {
		vertices  = make([dynamic][2]i16, 0, int(vertices_per_axis_x) * int(vertices_per_axis_y), allocator),
		triangles = make([dynamic][3]u16, 0, int(quads_per_axis_x) * int(quads_per_axis_y) * 2, allocator),
	}
	for y in offset_y ..= end_y {
		for x in offset_x ..= end_x {
			vx := x * mln_style.EXTENT / granularity
			if x == -1 {
				vx = -EXTENT_STENCIL_BORDER
			}
			if x == granularity + 1 {
				vx = mln_style.EXTENT + EXTENT_STENCIL_BORDER
			}
			vy := y * mln_style.EXTENT / granularity
			if y == -1 {
				vy = i32(GLOBE_NORTH_POLE_Y) if options.extend_to_north_pole else -EXTENT_STENCIL_BORDER
			}
			if y == granularity + 1 {
				vy =
					i32(GLOBE_SOUTH_POLE_Y) if options.extend_to_south_pole else mln_style.EXTENT + EXTENT_STENCIL_BORDER
			}
			append(&mesh.vertices, [2]i16{i16(vx), i16(vy)})
		}
	}

	for y in 0 ..< quads_per_axis_y {
		for x in 0 ..< quads_per_axis_x {
			v0 := u16(x + y * vertices_per_axis_x)
			v1 := u16((x + 1) + y * vertices_per_axis_x)
			v2 := u16(x + (y + 1) * vertices_per_axis_x)
			v3 := u16((x + 1) + (y + 1) * vertices_per_axis_x)
			append(&mesh.triangles, [3]u16{v0, v2, v1}, [3]u16{v1, v2, v3})
		}
	}
	return mesh
}
