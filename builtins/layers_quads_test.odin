#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"

// `EXTENT` as a tile coordinate.
EXTENT_I16 :: i16(mln_style.EXTENT)

// A part's zoom, x and y.
Mask_Part :: struct {
	zoom: u8,
	x, y: u32,
}

// The caller frees the mask with `mln_engine.tile_mask_destroy`.
mask :: proc(parts: []Mask_Part) -> mln_engine.Tile_Mask {
	ids := make([dynamic]mln_style.Canonical_Tile_ID, 0, len(parts))
	defer delete(ids)
	for part in parts {
		append(&ids, mln_style.canonical_tile_id_make(part.zoom, part.x, part.y))
	}
	return mln_engine.tile_mask_from_iter(ids[:])
}

// Whether the sets have the same members.
sets_equal :: proc(a, b: map[i16]struct{}) -> bool {
	if len(a) != len(b) {
		return false
	}
	for value in a {
		if value not_in b {
			return false
		}
	}
	return true
}

@(test)
layers__quads__tests__a_masked_globe_mesh_keeps_the_uncovered_parts_gridded_like_their_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := mln_style.canonical_tile_id_make(1, 0, 0)
	uncovered := mask({{1, 1, 0}, {1, 0, 1}, {1, 1, 1}})
	defer mln_engine.tile_mask_destroy(&uncovered)
	masked := globe_mesh_data(tile, &uncovered)
	defer globe_mesh_data_destroy(&masked)
	whole: mln_engine.Tile_Mask = mln_engine.Tile_Mask_Whole{}
	child := globe_mesh_data(mln_style.canonical_tile_id_make(2, 0, 0), &whole)
	defer globe_mesh_data_destroy(&child)
	vertices := masked.vertices[:]
	indices := masked.indices[:]
	testing.expect_value(t, len(masked.segments), 1)

	for at := 0; at + 3 <= len(indices); at += 3 {
		x := 0.0
		y := 0.0
		for index in indices[at:at + 3] {
			x += f64(vertices[index].a1[0]) / 3.0
			y += f64(vertices[index].a1[1]) / 3.0
		}
		testing.expectf(
			t,
			!(x < f64(mln_style.EXTENT / 2) && y >= 0.0 && y < f64(mln_style.EXTENT / 2)),
			"triangle in the covered quadrant at %v, %v",
			x,
			y,
		)
	}

	masked_edge := make(map[i16]struct{})
	defer delete(masked_edge)
	for vertex in vertices {
		if vertex.a1[0] == EXTENT_I16 / 2 && vertex.a1[1] >= 0 && vertex.a1[1] <= EXTENT_I16 / 2 {
			masked_edge[vertex.a1[1]] = {}
		}
	}
	child_edge := make(map[i16]struct{})
	defer delete(child_edge)
	for vertex in child.vertices {
		if vertex.a1[0] == EXTENT_I16 && vertex.a1[1] >= 0 {
			child_edge[vertex.a1[1] / 2] = {}
		}
	}
	testing.expectf(t, sets_equal(child_edge, masked_edge), "%v != %v", child_edge, masked_edge)
	testing.expect_value(t, len(masked_edge), 33)

	north_pole := 0
	for vertex in vertices {
		if vertex.a1[1] == mln_engine.GLOBE_NORTH_POLE_Y {
			testing.expect(t, vertex.a1[0] >= EXTENT_I16 / 2)
			north_pole += 1
		}
	}
	testing.expect_value(t, north_pole, 33)

	full := globe_mesh_data(tile, &whole)
	defer globe_mesh_data_destroy(&full)
	grid := mln_engine.tile_mesh(tile, false, mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.tile)
	defer mln_engine.tile_mesh_destroy(&grid)
	testing.expect_value(t, len(full.vertices), len(grid.vertices))
	for grid_vertex, i in grid.vertices[:min(len(grid.vertices), len(full.vertices))] {
		testing.expect_value(t, full.vertices[i].a1, grid_vertex)
	}
	testing.expect(t, slice.equal(slice.reinterpret([]u16, grid.triangles[:]), full.indices[:]))

	empty: mln_engine.Tile_Mask = mln_engine.Tile_Mask_Empty{}
	covered := globe_mesh_data(tile, &empty)
	defer globe_mesh_data_destroy(&covered)
	testing.expect_value(t, len(covered.vertices), 0)
}

// However many masks the tiles go through while they load, a layer's cache of
// globe meshes stays bounded.
@(test)
layers__quads__tests__globe_mesh_cache_stays_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
		cache := globe_tile_mesh_cache_make()
		defer globe_tile_mesh_cache_destroy(&cache)
		tile := mln_style.canonical_tile_id_make(3, 2, 2)
		for i in u32(0) ..< 1000 {
			child := i % 256
			part := mask({{4, child % 16, child / 16}})
			defer mln_engine.tile_mask_destroy(&part)
			_ = globe_tile_mesh_cache_get(&cache, res, tile, &part)
			testing.expectf(t, mln_style.sorted_map_len(&cache.meshes) <= 64, "%d", i)
		}
	})
}

// A frame draws most tiles whole while one loading tile goes through a new
// mask each time: the whole tile's mesh, used every frame, outlasts the
// masks.
@(test)
layers__quads__tests__globe_mesh_cache_keeps_the_meshes_in_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
		cache := globe_tile_mesh_cache_make()
		defer globe_tile_mesh_cache_destroy(&cache)
		tile := mln_style.canonical_tile_id_make(3, 2, 2)
		whole: mln_engine.Tile_Mask = mln_engine.Tile_Mask_Whole{}
		vertices := mln_engine.vertex_buffer_clone(&globe_tile_mesh_cache_get(&cache, res, tile, &whole).vertices)
		defer mln_engine.vertex_buffer_destroy(&vertices)
		for i in u32(0) ..< 256 {
			part := mask({{4, i % 16, i / 16}})
			defer mln_engine.tile_mask_destroy(&part)
			_ = globe_tile_mesh_cache_get(&cache, res, tile, &part)
			kept := globe_tile_mesh_cache_get(&cache, res, tile, &whole)
			testing.expectf(t, mln_engine.vertex_buffer_equal(&vertices, &kept.vertices), "%d", i)
		}
	})
}

// `quads` are the rectangles of the quads, left, top, right and bottom.
a_mask_draws_a_quad_for_each_of_its_parts :: proc(t: ^testing.T, parts: []Mask_Part, quads: [][4]i16) {
	kept := mask(parts)
	defer mln_engine.tile_mask_destroy(&kept)
	vertices, indices, segments := mask_quads(&kept)
	defer {
		delete(vertices)
		delete(indices)
		delete(segments)
	}
	corner :: proc(x, y: i16) -> mln_engine.Raster_Layout_Vertex {
		return mln_engine.Raster_Layout_Vertex{{x, y}, {u16(x), u16(y)}}
	}
	expected_vertices := make([dynamic]mln_engine.Raster_Layout_Vertex)
	defer delete(expected_vertices)
	expected_indices := make([dynamic]u16)
	defer delete(expected_indices)
	for quad, q in quads {
		l, t_, r, b := quad[0], quad[1], quad[2], quad[3]
		append(&expected_vertices, corner(l, t_), corner(r, t_), corner(l, b), corner(r, b))
		for i in ([6]u16{0, 1, 2, 1, 2, 3}) {
			append(&expected_indices, 4 * u16(q) + i)
		}
	}
	testing.expectf(
		t,
		slice.equal(vertices[:], expected_vertices[:]),
		"vertices: %v, not %v",
		vertices[:],
		expected_vertices[:],
	)
	testing.expectf(
		t,
		slice.equal(indices[:], expected_indices[:]),
		"indices: %v, not %v",
		indices[:],
		expected_indices[:],
	)
	if len(quads) == 0 {
		testing.expect_value(t, len(segments), 0)
		return
	}
	if !testing.expect_value(t, len(segments), 1) {
		return
	}
	testing.expect_value(t, segments[0].vertex_offset, 0)
	testing.expect_value(t, segments[0].index_offset, 0)
	testing.expect_value(t, segments[0].vertex_length, 4 * len(quads))
	testing.expect_value(t, segments[0].index_length, 6 * len(quads))
}

@(test)
layers__quads__tests__a_mask_draws_a_quad_for_each_of_its_parts__case_1_no_parts :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_mask_draws_a_quad_for_each_of_its_parts(t, {}, {})
}

@(test)
layers__quads__tests__a_mask_draws_a_quad_for_each_of_its_parts__case_2_the_whole_tile_draws_the_tiles_own_quad :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_mask_draws_a_quad_for_each_of_its_parts(t, {{0, 0, 0}}, {})
}

@(test)
layers__quads__tests__a_mask_draws_a_quad_for_each_of_its_parts__case_3_two_quarters :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_mask_draws_a_quad_for_each_of_its_parts(
		t,
		{{1, 0, 0}, {1, 1, 1}},
		{{0, 0, 4096, 4096}, {4096, 4096, 8192, 8192}},
	)
}

@(test)
layers__quads__tests__a_mask_draws_a_quad_for_each_of_its_parts__case_4_parts_of_three_zooms :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_mask_draws_a_quad_for_each_of_its_parts(
		t,
		{{1, 0, 1}, {1, 1, 0}, {2, 2, 3}, {2, 3, 2}, {3, 6, 7}, {3, 7, 6}},
		{
			{0, 4096, 4096, 8192},
			{4096, 0, 8192, 4096},
			{4096, 6144, 6144, 8192},
			{6144, 4096, 8192, 6144},
			{6144, 7168, 7168, 8192},
			{7168, 6144, 8192, 7168},
		},
	)
}

@(test)
layers__quads__tests__a_mask_draws_its_quads_the_whole_tile_or_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
		geometry := Masked_Tile_Geometry {
			globe_meshes = globe_tile_mesh_cache_make(context.allocator),
		}
		defer masked_tile_geometry_destroy(&geometry)
		draws :: proc(
			geometry: ^Masked_Tile_Geometry,
			res: ^mln_engine.Resources,
			parts: []Mask_Part,
		) -> (
			vertex_count: int,
			ranges: int,
		) {
			tile := mln_style.canonical_tile_id_make(0, 0, 0)
			kept := mask(parts)
			defer mln_engine.tile_mask_destroy(&kept)
			drawn := masked_tile_geometry_of_mask(geometry, res, .Mercator, tile, &kept)
			defer tile_geometry_destroy(&drawn)
			return drawn.vertex_count, len(drawn.ranges)
		}
		vertex_count, ranges := draws(&geometry, res, {{1, 0, 0}, {1, 1, 1}})
		testing.expectf(t, vertex_count == 8 && ranges == 1, "the mask's quads: %d, %d", vertex_count, ranges)
		vertex_count, ranges = draws(&geometry, res, {{0, 0, 0}})
		testing.expectf(
			t,
			vertex_count == 4 && ranges == 1,
			"the whole tile draws the tile's quad: %d, %d",
			vertex_count,
			ranges,
		)
		vertex_count, ranges = draws(&geometry, res, {})
		testing.expectf(
			t,
			vertex_count == 0 && ranges == 0,
			"a covered tile draws nothing: %d, %d",
			vertex_count,
			ranges,
		)
	})
}

// A covered tile's draw on the globe binds indexes that upload: the tile's
// quad's, as in Mercator, not a grid of no triangles.
@(test)
layers__quads__tests__a_covered_tile_draws_nothing_from_the_quad_on_the_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
		geometry := Masked_Tile_Geometry {
			globe_meshes = globe_tile_mesh_cache_make(context.allocator),
		}
		defer masked_tile_geometry_destroy(&geometry)
		tile := mln_style.canonical_tile_id_make(3, 1, 2)
		empty: mln_engine.Tile_Mask = mln_engine.Tile_Mask_Empty{}
		covered := masked_tile_geometry_of_mask(&geometry, res, .Globe, tile, &empty)
		defer tile_geometry_destroy(&covered)
		testing.expect_value(t, covered.vertex_count, 0)
		testing.expect_value(t, len(covered.ranges), 0)
		quad := masked_tile_geometry_quad(&geometry, res)
		defer tile_geometry_destroy(&quad)
		testing.expect(t, mln_engine.store_shared_equal(&covered.indexes, &quad.indexes))
	})
}

// The ranges draw every quad from the start of the shared quad indexes,
// which address no more vertices than 16 bits do.
@(test)
layers__quads__tests__quad_ranges_draw_every_quad_within_the_index_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	most := MAX_SEGMENT_VERTICES / 4
	none := quads_ranges(0)
	defer delete(none)
	testing.expect_value(t, len(none), 0)
	most_u32, most_i32 := u32(most), i32(most)
	ranges := quads_ranges(most + 2)
	defer delete(ranges)
	testing.expectf(
		t,
		slice.equal(
			ranges[:],
			[]mln_engine.Draw_Range {
				{base_vertex = 0, first_instance = 0, first_index = 0, index_count = 6 * most_u32, instance_count = 1},
				{
					base_vertex = 4 * most_i32,
					first_instance = 0,
					first_index = 0,
					index_count = 12,
					instance_count = 1,
				},
			},
		),
		"%v",
		ranges[:],
	)
	// A shader that pulls each quad by its number starts each range at its
	// first quad's instance instead.
	pulled := pulled_quads_ranges(most + 2)
	defer delete(pulled)
	testing.expectf(
		t,
		slice.equal(
			pulled[:],
			[]mln_engine.Draw_Range {
				{base_vertex = 0, first_instance = 0, first_index = 0, index_count = 6 * most_u32, instance_count = 1},
				{base_vertex = 0, first_instance = most_u32, first_index = 0, index_count = 12, instance_count = 1},
			},
		),
		"%v",
		pulled[:],
	)
}

// The cache tells the tiles at each pole and those between apart, whose
// grids cap the poles, shares a grid among a zoom's tiles of one kind, and
// lets go of its grids in a frame of plain Mercator alone.
@(test)
port__layers__quads__globe_mesh_cache_tells_the_pole_rows_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
		geometry := Masked_Tile_Geometry {
			globe_meshes = globe_tile_mesh_cache_make(context.allocator),
		}
		defer masked_tile_geometry_destroy(&geometry)
		vertices :: proc(
			geometry: ^Masked_Tile_Geometry,
			res: ^mln_engine.Resources,
			z: u8,
			x, y: u32,
		) -> mln_engine.Vertex_Buffer {
			whole: mln_engine.Tile_Mask = mln_engine.Tile_Mask_Whole{}
			mesh := masked_tile_geometry_of_mask(
				geometry,
				res,
				.Globe,
				mln_style.canonical_tile_id_make(z, x, y),
				&whole,
			)
			defer tile_geometry_destroy(&mesh)
			return mln_engine.vertex_buffer_clone(&mesh.vertices)
		}
		kinds := [?]mln_engine.Vertex_Buffer {
			vertices(&geometry, res, 3, 1, 0),
			vertices(&geometry, res, 3, 1, 3),
			vertices(&geometry, res, 3, 1, 7),
			vertices(&geometry, res, 4, 1, 7),
		}
		defer for &kind in kinds {
			mln_engine.vertex_buffer_destroy(&kind)
		}
		for &a, i in kinds {
			for &b, j in kinds {
				testing.expect_value(t, mln_engine.vertex_buffer_equal(&a, &b), i == j)
			}
		}
		same := vertices(&geometry, res, 3, 6, 4)
		defer mln_engine.vertex_buffer_destroy(&same)
		testing.expect(t, mln_engine.vertex_buffer_equal(&same, &kinds[1]))
		testing.expect_value(t, mln_style.sorted_map_len(&geometry.globe_meshes.meshes), 4)

		masked_tile_geometry_prepare(&geometry, .Globe)
		testing.expect_value(t, mln_style.sorted_map_len(&geometry.globe_meshes.meshes), 4)
		masked_tile_geometry_prepare(&geometry, .Mercator)
		testing.expect_value(t, mln_style.sorted_map_len(&geometry.globe_meshes.meshes), 0)
	})
}
