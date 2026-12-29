#+test
#+private file
package mln_engine

import "core:hash"
import "core:slice"
import "core:testing"
import "mln:support/testkit"

triangle :: proc(mesh: ^Terrain_Mesh, n: int) -> [3]u16 {
	return {mesh.indices[3 * n], mesh.indices[3 * n + 1], mesh.indices[3 * n + 2]}
}

@(test)
render__terrain__mesh__tests__every_index_names_a_vertex :: proc(t: ^testing.T) {
	testkit.begin(t)
	for skirts in ([2]bool{false, true}) {
		for poles in ([4][2]bool{{false, false}, {true, false}, {false, true}, {true, true}}) {
			mesh := terrain_mesh_make(skirts, poles)
			defer terrain_mesh_destroy(&mesh)
			all := true
			for i in mesh.indices {
				all &&= int(i) < len(mesh.vertices)
			}
			testing.expect(t, all)
		}
	}
}

// Twice the signed area of a triangle, in tile units, y down: negative
// for the grid's own triangles.
winding :: proc(mesh: ^Terrain_Mesh, corners: [3]u16) -> i64 {
	a := mesh.vertices[corners[0]]
	b := mesh.vertices[corners[1]]
	c := mesh.vertices[corners[2]]
	ax, ay := i64(a[0]), i64(a[1])
	bx, by := i64(b[0]), i64(b[1])
	cx, cy := i64(c[0]), i64(c[1])
	return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
}

// The tiles of the first and last rows close the globe: every quad of
// their north or south edge has a triangle to the pole, at sea level and
// facing as the grid does, with skirts or without. A tile without poles,
// as on Mercator, reaches no pole.
@(test)
render__terrain__mesh__tests__terrain_meshes_close_the_poles :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The y of a grid's edge and that of the pole beside it.
	Edge_Pole :: struct {
		edge, pole: i16,
	}
	delta := i16(64)
	for skirts in ([2]bool{false, true}) {
		mesh := terrain_mesh_make(skirts, {true, true})
		defer terrain_mesh_destroy(&mesh)
		triangles := make([dynamic][3]u16)
		defer delete(triangles)
		for n in 0 ..< len(mesh.indices) / 3 {
			append(&triangles, triangle(&mesh, n))
		}
		testing.expect(t, winding(&mesh, triangles[0]) < 0)
		for edge_pole in ([2]Edge_Pole{{0, MESH_NORTH_POLE_Y}, {8192, MESH_SOUTH_POLE_Y}}) {
			edge, pole := edge_pole.edge, edge_pole.pole
			for x in 0 ..< i16(MESH_SIZE) {
				// The quad from the edge's two vertices to the pole's two.
				left, right := Terrain_Vertex{x * delta, edge, 0, 0}, Terrain_Vertex{(x + 1) * delta, edge, 0, 0}
				pole_left, pole_right :=
					Terrain_Vertex{x * delta, pole, 0, 0}, Terrain_Vertex{(x + 1) * delta, pole, 0, 0}
				quad := [4]Terrain_Vertex{left, right, pole_left, pole_right}
				caps := make([dynamic][3]u16)
				defer delete(caps)
				for corners in triangles {
					in_quad, at_pole := true, false
					for i in corners {
						vertex := mesh.vertices[i]
						in_quad &&= slice.contains(quad[:], vertex)
						at_pole ||= vertex[1] == pole
					}
					if in_quad && at_pole {
						append(&caps, corners)
					}
				}
				testing.expectf(t, len(caps) == 2, "%d caps: skirts %v, y %d, quad %d", len(caps), skirts, edge, x)
				facing := true
				// Together they cover the quad.
				area := i64(0)
				for corners in caps {
					facing &&= winding(&mesh, corners) < 0
					area += winding(&mesh, corners)
				}
				testing.expectf(t, facing, "skirts %v, y %d, quad %d", skirts, edge, x)
				testing.expect_value(t, area, -2 * i64(delta) * abs(i64(pole) - i64(edge)))
			}
		}
		for vertex in mesh.vertices {
			if vertex[1] == MESH_NORTH_POLE_Y || vertex[1] == MESH_SOUTH_POLE_Y {
				testing.expectf(t, vertex[2] == 0, "a pole's vertex hangs no skirt: %v", vertex)
			}
		}
		// The skirts of the west and east edges stay.
		hung := 0
		for vertex in mesh.vertices {
			if vertex[2] == 1 {
				hung += 1
			}
		}
		testing.expect_value(t, hung, 2 * (int(MESH_SIZE) + 1) if skirts else 0)
	}
	for skirts in ([2]bool{false, true}) {
		mesh := terrain_mesh_make(skirts, {false, false})
		defer terrain_mesh_destroy(&mesh)
		inside := true
		for vertex in mesh.vertices {
			inside &&= 0 <= vertex[1] && vertex[1] <= 8192
		}
		testing.expect(t, inside)
	}
}

// The bytes of each grid are the oracle's, by the FNV-1a hashes of the buffers
// that the terrain's render tests upload.
@(test)
port__render__terrain__mesh__the_grids_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	Grid :: struct {
		skirts:            bool,
		poles:             [2]bool,
		vertices, indices: u64,
	}
	grids := []Grid {
		{false, {false, false}, 0x11447ca0258a8385, 0xd748589fd654e9f9},
		{false, {true, false}, 0x74198b9d03fa8bc5, 0x6c155826f4aabef9},
		{false, {false, true}, 0x3cd90ef97b1f031b, 0x3fa6e398b10e1946},
		{false, {true, true}, 0x9d5ef0ec8deb215b, 0x4d0db67fb01ef2b6},
		{true, {false, false}, 0x18175003269db905, 0x7e6975673930623a},
		{true, {true, false}, 0xe82dcec5b87d6c54, 0x7e6975673930623a},
		{true, {false, true}, 0xcec6a0a18703632a, 0x7e6975673930623a},
		{true, {true, true}, 0x5d822f283f83bf5b, 0x7e6975673930623a},
	}
	for grid in grids {
		mesh := terrain_mesh_make(grid.skirts, grid.poles)
		defer terrain_mesh_destroy(&mesh)
		vertices := hash.fnv64a(slice.reinterpret([]u8, mesh.vertices[:]))
		indices := hash.fnv64a(slice.reinterpret([]u8, mesh.indices[:]))
		testing.expectf(
			t,
			vertices == grid.vertices,
			"skirts %v, poles %v: vertices %x",
			grid.skirts,
			grid.poles,
			vertices,
		)
		testing.expectf(
			t,
			indices == grid.indices,
			"skirts %v, poles %v: indices %x",
			grid.skirts,
			grid.poles,
			indices,
		)
	}
}
