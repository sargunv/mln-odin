#+test
#+private file
package mln_builtins

// feature: bench
@(require) import "base:runtime"
@(require) import "core:fmt" // feature: bench
@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// The helpers whose names other files of the package have too are outside the
// `when`s below, where Odin rejects them.

// `EXTENT` as a tile coordinate.
E :: i16(mln_style.EXTENT)

// An error ends the test with its text.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, what: string, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, strings.concatenate({what, ": ", err.message}, context.temp_allocator), loc)
	}
}

// The bucket without features and binders of `tile` on a Mercator map, laid out
// as `layout`. Free it with `fill_extrusion_bucket_destroy`.
empty_bucket :: proc(
	layout: mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	granularity: mln_style.Subdivision_Granularity_Setting,
	tile: mln_style.Canonical_Tile_ID,
) -> Fill_Extrusion_Bucket {
	return fill_extrusion_bucket_make(
		layout,
		mln_engine.layer_binders_default(Fill_Extrusion_Binders, fill_extrusion_binders_type.destroy),
		granularity,
		tile_units_per_ground_meter(&mln_style.mercator, tile),
	)
}

// Features of squares: that of the feature `i` starts at x = 1000 i, and its
// properties are the values of `properties[i]` under `keys`. Free them with
// `mln_engine.tile_tile_data_destroy`.
squares_with :: proc(keys: []string, properties: [][]f64) -> mln_engine.Tile_Tile_Data {
	features := make([dynamic]mln_engine.Geo_Json_Feature)
	for values, i in properties {
		x := i16(1000 * i)
		ring := make([dynamic][2]i16)
		append(&ring, [2]i16{x, 0}, [2]i16{x + 500, 0}, [2]i16{x + 500, 500}, [2]i16{x, 500}, [2]i16{x, 0})
		property_map := mln_style.value_object_make(context.allocator)
		for key, k in keys {
			mln_style.sorted_map_insert(
				&property_map,
				strings.clone(key, property_map.allocator),
				mln_style.Feature_Value(values[k]),
			)
		}
		append(
			&features,
			mln_engine.Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.polygon_make(geo_types.Line_String(i16){ring}, nil)),
				properties = mln_style.shared_property_map_create(property_map),
				id = mln_style.Identifier_Null{},
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return mln_engine.shared_geo_json_features_create(features)
}

@(test)
layers__fill_extrusion__bucket__tests__walls_by_clip_lines_keep_their_own_normals :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The edge from (-64, 100) to (-64, 0) is a clip line, and the ring goes
	// on almost straight from it.
	ring := [][2]i16{{-64, 100}, {-64, 0}, {-60, -100}, {-56, -200}}
	shared := shared_wall_normals(ring, proc(a, b: [2]i16) -> bool {
		return a != b && !is_boundary_edge(a, b)
	})
	defer delete(shared, context.allocator)
	testing.expect_value(t, shared[1], nil)
	testing.expect(t, shared[2] != nil)
}

when FEATURE_LAYER_FILL_EXTRUSION {
	@(test)
	layers__fill_extrusion__bucket__tests__a_polygon_rounded_off_the_tile_adds_nothing :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Only the corner at (0, 100) is on the tile, and rounding cuts it off.
		triangle := collection({{{0, 100}, {-10, 90}, {-10, 110}, {0, 100}}})
		defer mln_style.tile_feature_geometry_collection_destroy(&triangle)
		layout := mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated) {
			fill_extrusion_rounded_corner_distance = f32(100.0),
		}
		tile := mln_style.canonical_tile_id_make(16, 32768, 32768)
		bucket := empty_bucket(layout, mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE, tile)
		defer fill_extrusion_bucket_destroy(&bucket)
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		fill_extrusion_bucket_add_geometry(&bucket, &triangle, tile, &roof_style_flat, &tessellator)
		testing.expect(t, !fill_extrusion_bucket_has_data(&bucket))
	}

	// Extrudes `polygon` on the globe tile `tile`, and checks that every
	// segment has something to draw, stays within its 16-bit indexes and keeps
	// to its own vertices. Free the bucket with `fill_extrusion_bucket_destroy`.
	extrude_on_the_globe :: proc(
		t: ^testing.T,
		polygon: ^mln_style.Tile_Feature_Geometry_Collection,
		tile: mln_style.Canonical_Tile_ID,
	) -> Fill_Extrusion_Bucket {
		bucket := empty_bucket({}, mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE, tile)
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		fill_extrusion_bucket_add_geometry(&bucket, polygon, tile, &roof_style_flat, &tessellator)
		segments_end := 0
		triangles := mln_engine.geometry_list_data(&bucket.triangles)
		for segment in bucket.triangle_segments {
			testing.expect(t, segment.vertex_length <= MAX_SEGMENT_VERTICES)
			testing.expect(t, segment.index_length > 0)
			testing.expect(t, segment.vertex_offset >= segments_end)
			indexes := triangles[segment.index_offset:segment.index_offset + segment.index_length]
			within := true
			for i in indexes {
				within &&= int(i) < segment.vertex_length
			}
			testing.expect(t, within)
			segments_end = segment.vertex_offset + segment.vertex_length
		}
		testing.expect(t, segments_end <= mln_engine.geometry_list_len(&bucket.vertices))
		return bucket
	}

	// A ring with a fine zigzag along two of its sides: about 9,600 vertices on
	// a tile, whatever the granularity. Free it with
	// `mln_style.tile_feature_geometry_collection_destroy`.
	fine_zigzag :: proc() -> mln_style.Tile_Feature_Geometry_Collection {
		ring := make(mln_style.Geometry_Coordinates)
		for x in 0 ..< E {
			append(&ring, [2]i16{x, 0 if x % 2 == 0 else 2})
		}
		for y := i16(0); y < E; y += 6 {
			append(&ring, [2]i16{E if y % 12 == 0 else E - 2, y})
		}
		append(&ring, [2]i16{E, E}, [2]i16{0, E}, [2]i16{0, 0})
		return polygon_of(ring)
	}

	// A collection of one ring. Takes ownership of `ring`.
	polygon_of :: proc(ring: mln_style.Geometry_Coordinates) -> mln_style.Tile_Feature_Geometry_Collection {
		rings := make([dynamic]mln_style.Geometry_Coordinates)
		append(&rings, ring)
		return {rings = rings}
	}

	// The positions of the corners of the triangles that `bucket`'s segments
	// draw, in order. The caller frees them.
	drawn_corners :: proc(bucket: ^Fill_Extrusion_Bucket) -> [][2]i16 {
		vertices := mln_engine.geometry_list_data(&bucket.vertices)
		triangles := mln_engine.geometry_list_data(&bucket.triangles)
		corners := make([dynamic][2]i16)
		for segment in bucket.triangle_segments {
			for i in triangles[segment.index_offset:segment.index_offset + segment.index_length] {
				append(&corners, vertices[segment.vertex_offset + int(i)].a1)
			}
		}
		return corners[:]
	}

	@(test)
	layers__fill_extrusion__bucket__tests__a_roof_beyond_the_index_limit_splits_across_segments :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// At zoom 1 the zigzag's roof needs more vertices than a 16-bit index
		// space holds, so it spreads over several segments, each within its
		// indexes (`extrude_on_the_globe`), which together draw every triangle
		// of the roof that the zoom's granularity subdivides, once.
		polygon := fine_zigzag()
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		tile := mln_style.canonical_tile_id_make(1, 0, 0)
		granularity := mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
			mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.fill,
			tile.z,
		)
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		roof := subdivide_polygon(&polygon, tile, granularity, false, &tessellator)
		defer subdivided_polygon_destroy(&roof)
		testing.expect(t, len(roof.vertices) > MAX_SEGMENT_VERTICES)
		bucket := extrude_on_the_globe(t, &polygon, tile)
		defer fill_extrusion_bucket_destroy(&bucket)
		testing.expect(t, len(bucket.triangle_segments) >= 2)
		roof_corners := make([dynamic][2]i16)
		defer delete(roof_corners)
		for triangle in roof.triangles {
			for i in triangle {
				v := roof.vertices[i]
				append(&roof_corners, v)
			}
		}
		corners := drawn_corners(&bucket)
		defer delete(corners, context.allocator)
		testing.expectf(
			t,
			slice.equal(corners, roof_corners[:]),
			"the segments draw %d corners, the roof has %d, or they differ",
			len(corners),
			len(roof_corners),
		)
	}

	// A bucket of the polygons `polygons`, each under a roof of `shape`. Free it
	// with `fill_extrusion_bucket_destroy`.
	roofed :: proc(
		polygons: []mln_style.Tile_Feature_Geometry_Collection,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
	) -> Fill_Extrusion_Bucket {
		tile := mln_style.canonical_tile_id_make(14, 4824, 6156)
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		bucket := empty_bucket({}, mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE, tile)
		for &polygon in polygons {
			style := roof_style_flat
			style.shape = shape
			fill_extrusion_bucket_add_geometry(&bucket, &polygon, tile, &style, &tessellator)
		}
		return bucket
	}

	// The quads of walls that aren't instanced: each kept vertex and roof once for each corner of
	// the static quad, with its feature's row where it has one.
	@(test)
	port__layers__fill_extrusion__bucket__wall_quads_repeat_each_wall_for_its_corners :: proc(t: ^testing.T) {
		testkit.begin(t)
		first, second := Fill_Extrusion_Layout_Vertex{{1, 2}, {3, 4}}, Fill_Extrusion_Layout_Vertex{{5, 6}, {7, 8}}
		both := Kept_Vertices{{0b101}, 2}
		dropped := Fill_Extrusion_Layout_Vertex{{9, 9}, {9, 9}}
		quads := wall_quad_vertices({first, dropped, second}, both)
		defer delete(quads)
		corners := [4]Fill_Extrusion_Static_Vertex{{1, 0}, {1, 1}, {0, 0}, {0, 1}}
		testing.expect_value(t, len(quads), 8)
		for quad, i in quads {
			testing.expect_value(t, quad, Fill_Extrusion_Wall_Vertex{corners[i % 4], first if i < 4 else second})
		}

		roofs := wall_quad_roofs({{{1, 2, 3, 4}}, {{9, 9, 9, 9}}, {{5, 6, 7, 8}}}, both)
		defer delete(roofs)
		testing.expect_value(t, len(roofs), 8)
		for roof, i in roofs {
			testing.expect_value(t, roof.a1, [4]u16{1, 2, 3, 4} if i < 4 else [4]u16{5, 6, 7, 8})
		}

		of := Extrusion_Row_Vertex{{1, 2}, {3, 4}, 5}
		rows := wall_quad_row_vertices({of}, {{1}, 1})
		defer delete(rows)
		testing.expect_value(t, len(rows), 4)
		for quad, i in rows {
			testing.expect_value(t, quad, Wall_Row_Vertex{corners[i], of})
		}
	}

	when FEATURE_FILL_EXTRUSION_ROOF {
		// An upload keeps the positions of a bucket whose walls the ground may darken, and
		// the bounds of every bucket's, moves the vertices and roofs, and makes quads of
		// the walls where the device doesn't draw them as instances.
		@(test)
		port__layers__fill_extrusion__bucket__an_upload_keeps_positions_and_makes_wall_quads :: proc(t: ^testing.T) {
			testkit.begin(t)
			with_resources(
				t,
				proc(t: ^testing.T, res: ^mln_engine.Resources) {
					for keep in ([2]bool{true, false}) {
						polygons := [1]mln_style.Tile_Feature_Geometry_Collection{square(-20, 30, 300, 170)}
						defer mln_style.tile_feature_geometry_collection_destroy(&polygons[0])
						bucket := roofed(polygons[:], .Hipped)
						defer fill_extrusion_bucket_destroy(&bucket)
						testing.expect(t, fill_extrusion_bucket_has_pitched_roofs(&bucket))
						bucket.keep_positions = keep
						expected := make([dynamic][2]i16)
						defer delete(expected)
						for vertex in mln_engine.geometry_list_data(&bucket.vertices) {
							append(&expected, vertex.a1)
						}

						geometry := mln_engine.bucket_geometry_default()
						defer mln_engine.bucket_geometry_destroy(&geometry)
						up := mln_engine.upload_geometry(&geometry, res)
						mln_engine.upload_caps(&up).cpu_rasterizer = keep
						mln_engine.upload_caps(&up).binds_vertex_buffers = true
						fill_extrusion_bucket_type.upload(&bucket, &up)
						testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.vertices))
						testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.roofs))
						testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.triangles))
						if keep {
							testing.expect(t, slice.equal(bucket.positions[:], expected[:]))
						} else {
							testing.expect_value(t, len(bucket.positions), 0)
						}
						testing.expect_value(
							t,
							bucket.position_bounds,
							Fill_Extrusion_Bucket_Position_Bounds{{-20, 30}, {300, 170}},
						)

						// The walls of hipped roofs that are instances draw no triangles of their own.
						testing.expect_value(t, len(bucket.wall_segments), 1 if keep else 0)
						if !keep {
							continue
						}
						// The square's walls but the one past the tile's edge.
						testing.expect_value(t, bucket.wall_segments[0].index_length, 3 * 6)
						quads, has_quads := mln_engine.derived_vertices(&geometry, &bucket.vertices)
						defer mln_engine.vertex_buffer_destroy(&quads)
						roofs, has_roofs := mln_engine.derived_vertices(&geometry, &bucket.roofs)
						defer mln_engine.vertex_buffer_destroy(&roofs)
						testing.expect(t, has_quads && has_roofs)
						// Four of the vertices start or end those walls. The fifth, and
						// those of the roof's surface, make no quads.
						testing.expect_value(t, quads.count, 4 * 4)
						testing.expect_value(t, roofs.count, 4 * 4)
					}
				},
			)
		}
	}

	// An upload of flat roofs without a pattern keeps what the draws of roofs and walls in
	// one mesh read on the device, and frees the rest, unless a layer draws roofs and walls
	// apart or darkens the ground.
	@(test)
	port__layers__fill_extrusion__bucket__an_upload_of_flat_roofs_makes_one_mesh :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
			Case :: struct {
				pulls, pattern, ground: bool,
			}
			for of in ([?]Case{{pulls = true}, {}, {pulls = true, pattern = true}, {pattern = true}, {ground = true}}) {
				bucket := flat_squares(2)
				defer fill_extrusion_bucket_destroy(&bucket)
				bucket.keep_positions = true
				bucket.has_pattern_layer = of.pattern
				bucket.keep_outline_for_ground = of.ground
				count := mln_engine.geometry_list_len(&bucket.vertices)

				geometry := mln_engine.bucket_geometry_default()
				defer mln_engine.bucket_geometry_destroy(&geometry)
				up := mln_engine.upload_geometry(&geometry, res)
				mln_engine.upload_caps(&up).binds_vertex_buffers = of.pulls
				fill_extrusion_bucket_type.upload(&bucket, &up)
				testing.expect_value(t, len(bucket.unified_ranges), 1)
				testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.unified_indices))
				testing.expect_value(t, mln_engine.geometry_list_is_moved(&bucket.unified_vertices), !of.pulls)
				testing.expect_value(t, len(bucket.unified_positions) != 0, !of.pulls)
				keeps_outline := of.pulls || of.pattern || of.ground
				testing.expect_value(t, mln_engine.geometry_list_is_moved(&bucket.vertices), keeps_outline)
				testing.expect_value(t, mln_engine.geometry_list_len(&bucket.vertices), count if keeps_outline else 0)
				testing.expect_value(t, mln_engine.geometry_list_is_moved(&bucket.triangles), of.pattern)
				testing.expect_value(t, len(bucket.positions), count if of.pulls || of.pattern else 0)
				testing.expect_value(t, len(bucket.wall_segments), 1 if of.pattern && !of.pulls else 0)
			}
		})
	}

	// The draws of a bucket whose roofs are all flat read no roof vertices: it
	// is the bucket of a layer without roof shapes.
	@(test)
	layers__fill_extrusion__bucket__tests__a_bucket_of_flat_roofs_has_no_roof_vertices :: proc(t: ^testing.T) {
		testkit.begin(t)
		polygons := [2]mln_style.Tile_Feature_Geometry_Collection{square(0, 0, 150, 150), square(200, 0, 350, 150)}
		defer for &polygon in polygons {
			mln_style.tile_feature_geometry_collection_destroy(&polygon)
		}
		bucket := roofed(polygons[:], .Flat)
		defer fill_extrusion_bucket_destroy(&bucket)
		testing.expect(t, fill_extrusion_bucket_has_data(&bucket))
		testing.expect(t, !fill_extrusion_bucket_has_pitched_roofs(&bucket))
		testing.expect(t, mln_engine.geometry_list_is_empty(&bucket.roofs))
	}

	// A build without `FEATURE_FILL_EXTRUSION_ROOF` lays out a flat roof for every shape.
	when !FEATURE_FILL_EXTRUSION_ROOF {
		@(test)
		port__layers__fill_extrusion__bucket__a_build_without_roofs_lays_out_flat_ones :: proc(t: ^testing.T) {
			testkit.begin(t)
			polygons := [1]mln_style.Tile_Feature_Geometry_Collection{square(0, 0, 150, 150)}
			defer mln_style.tile_feature_geometry_collection_destroy(&polygons[0])
			for shape in mln_style.Fill_Extrusion_Roof_Shape_Type {
				bucket := roofed(polygons[:], shape)
				defer fill_extrusion_bucket_destroy(&bucket)
				testing.expect(t, fill_extrusion_bucket_has_data(&bucket))
				testing.expect(t, !fill_extrusion_bucket_has_pitched_roofs(&bucket))
			}
		}
	}

	// A roof with more vertices than a segment's indexes address is flat rather
	// than spread over several segments.
	@(test)
	layers__fill_extrusion__bucket__tests__a_roof_too_large_for_a_segment_is_flat :: proc(t: ^testing.T) {
		testkit.begin(t)
		// A dome over a ring of 4,500 vertices rises in steps of as many each.
		ring := make(mln_style.Geometry_Coordinates)
		for i in 0 ..< 4500 {
			angle := f64(math.TAU) * f64(i) / 4500.0
			sin, cos := support.sin_cos(angle)
			append(
				&ring,
				[2]i16 {
					support.saturating_cast(i16, 4096.0 + 4000.0 * cos),
					support.saturating_cast(i16, 4096.0 + 4000.0 * sin),
				},
			)
		}
		append(&ring, ring[0])
		polygons := [1]mln_style.Tile_Feature_Geometry_Collection{polygon_of(ring)}
		defer mln_style.tile_feature_geometry_collection_destroy(&polygons[0])
		bucket := roofed(polygons[:], .Dome)
		defer fill_extrusion_bucket_destroy(&bucket)
		testing.expect(t, fill_extrusion_bucket_has_data(&bucket))
		testing.expect(t, !fill_extrusion_bucket_has_pitched_roofs(&bucket))
	}

	@(test)
	layers__fill_extrusion__bucket__tests__wall_indices_skip_discarded_edges_and_split_across_chunks :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// Vertices a unit apart along x, in rows of 1000, with the words `words`.
		outline :: proc(words: []u16) -> []Fill_Extrusion_Layout_Vertex {
			vertices := make([]Fill_Extrusion_Layout_Vertex, len(words), context.temp_allocator)
			for word, i in words {
				vertices[i] = {
					a1 = {i16(i % 1000), i16(i / 1000)},
					a2 = {word, 0},
				}
			}
			return vertices
		}
		// Two closed squares, each with vertices after it that no wall is of, as a
		// pitched roof's surface has: indices 0 to 4 and 7 to 11 are walls, 4 and 11 are
		// kept as the last ones' ends, and 5, 6, 12 and 13 aren't.
		{
			vertices := outline({0, 0, 0, 0, 1, 1, 1, 2, 0, 0, 0, 1, 1, 1})
			indices, segments, keep, kept := build_wall_indices(vertices)
			defer delete(indices)
			defer delete(segments)
			defer delete(keep)
			testing.expect_value(t, kept, 10)
			testing.expect(t, slice.equal(keep[:], []u64{0b00_1111_1001_1111}))
			testing.expect_value(t, len(segments), 1)
			testing.expect_value(t, segments[0].vertex_offset, 0)
			testing.expect_value(t, segments[0].index_offset, 0)
			testing.expect_value(t, segments[0].index_length, 8 * 6)
			testing.expect_value(t, len(indices), 8 * 6)
			// The first square's last quad is its end vertex's; the second's first
			// wall is the next quad, of the vertices 20 to 24.
			testing.expect(t, slice.equal(indices[4 * 6:5 * 6], []u16{20, 22, 21, 21, 22, 23}))
		}
		// Vertices without a wall make no segments and aren't kept.
		{
			indices, segments, keep, kept := build_wall_indices(outline({1, 1, 1}))
			defer delete(indices)
			defer delete(segments)
			defer delete(keep)
			testing.expect_value(t, len(indices), 0)
			testing.expect_value(t, len(segments), 0)
			testing.expect_value(t, kept, 0)
		}
		// Kept vertices beyond the quads that 16-bit indices address split into
		// chunks, whose indices start over and whose vertex offsets are exact.
		chunk_quads := MAX_SEGMENT_VERTICES / 4
		words := make([]u16, chunk_quads + 4)
		defer delete(words)
		words[chunk_quads + 3] = 1
		indices, segments, keep, kept := build_wall_indices(outline(words))
		defer delete(indices)
		defer delete(segments)
		defer delete(keep)
		testing.expect_value(t, kept, chunk_quads + 4)
		testing.expect_value(t, len(segments), 2)
		offsets :: proc(segment: Segment_Base) -> [3]int {
			return {segment.vertex_offset, segment.index_offset, segment.index_length}
		}
		testing.expect_value(t, offsets(segments[0]), [3]int{0, 0, 6 * chunk_quads})
		testing.expect_value(t, offsets(segments[1]), [3]int{4 * chunk_quads, 6 * chunk_quads, 3 * 6})
		testing.expect(t, slice.equal(indices[6 * chunk_quads:][:12], []u16{0, 2, 1, 1, 2, 3, 4, 6, 5, 5, 6, 7}))
	}

	// The bucket of flat roofs of squares of 100 units, 200 apart. Free it with
	// `fill_extrusion_bucket_destroy`.
	flat_squares :: proc($N: int) -> Fill_Extrusion_Bucket {
		polygons: [N]mln_style.Tile_Feature_Geometry_Collection
		for &polygon, i in polygons {
			x := i16(200 * i)
			polygon = square(x, 0, x + 100, 100)
		}
		defer for &polygon in polygons {
			mln_style.tile_feature_geometry_collection_destroy(&polygon)
		}
		return roofed(polygons[:], .Flat)
	}

	@(test)
	layers__fill_extrusion__bucket__tests__unified_quad_mesh_aligns_centroids_positions_and_index_bounds :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		bucket := flat_squares(2)
		defer fill_extrusion_bucket_destroy(&bucket)
		mesh := build_unified_quad_mesh(
			mln_engine.geometry_list_data(&bucket.vertices),
			mln_engine.geometry_list_data(&bucket.triangles),
			bucket.triangle_segments[:],
			bucket.centroids[:],
			true,
		)
		defer unified_mesh_destroy(&mesh)
		testing.expect(t, len(mesh.segments) != 0)
		testing.expect_value(t, len(mesh.positions), len(mesh.vertices))
		testing.expect_value(t, len(mesh.centroids), len(bucket.centroids))
		of_centroids := 0
		for centroid in mesh.centroids {
			of_centroids += int(centroid.vertex_count)
		}
		testing.expect_value(t, of_centroids, len(mesh.vertices))
		vertices, indices := 0, 0
		for segment in mesh.segments {
			vertices += segment.vertex_length
			indices += segment.index_length
			for index in mesh.indices[segment.index_offset:][:segment.index_length] {
				testing.expect(t, int(index) < segment.vertex_length)
			}
		}
		testing.expect_value(t, vertices, len(mesh.vertices))
		testing.expect_value(t, indices, len(mesh.indices))
	}

	@(test)
	layers__fill_extrusion__bucket__tests__unified_pulled_indices_pack_roofs_and_walls_densely :: proc(t: ^testing.T) {
		testkit.begin(t)
		bucket := flat_squares(3)
		defer fill_extrusion_bucket_destroy(&bucket)
		vertices := mln_engine.geometry_list_data(&bucket.vertices)
		indices, ranges := build_unified_pulled_indices(
			vertices,
			mln_engine.geometry_list_data(&bucket.triangles),
			bucket.triangle_segments[:],
			bucket.centroids[:],
		)
		defer delete(indices)
		defer delete(ranges)
		testing.expect_value(t, len(ranges), 1)
		testing.expect_value(t, ranges[0].first_instance, 0)
		roofs, walls := false, false
		for index in indices {
			testing.expect(t, int(index) < PULLED_INDEX_STRIDE * len(vertices))
			roofs ||= index % PULLED_INDEX_STRIDE == 4
			walls ||= index % PULLED_INDEX_STRIDE < 4
		}
		testing.expect(t, roofs && walls)
	}

	@(test)
	layers__fill_extrusion__bucket__tests__unified_pulled_indices_use_wide_roof_bit_for_oversized_polygon :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		vertices := make([]Fill_Extrusion_Layout_Vertex, MAX_UNIFIED_PULLED_VERTICES + 10)
		defer delete(vertices)
		for &vertex, i in vertices {
			vertex.a1 = {i16(i % 1000), i16(i / 1000)}
		}
		indices, ranges := build_unified_pulled_indices(
			vertices,
			{0, 1, 2},
			{segment_base_with_lengths(0, 0, len(vertices), 3)},
			{{vertex_count = u32(len(vertices))}},
		)
		defer delete(indices)
		defer delete(ranges)
		count := 0
		wide, narrow := false, false
		for range in ranges {
			count += int(range.index_count)
			is_wide := range.first_instance & PULLED_ROOF_WIDE_BIT != 0
			wide ||= is_wide
			narrow ||= !is_wide
		}
		testing.expect_value(t, count, len(indices))
		testing.expect(t, wide && narrow)
	}

	@(test)
	layers__fill_extrusion__bucket__tests__unified_pulled_indices_split_segment_across_chunks_with_exact_local_offsets :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// Two polygons that one triangle segment has room for, but not one
		// pulled draw.
		POLYGON_A :: MAX_UNIFIED_PULLED_VERTICES - 4
		POLYGON_B :: 10
		TOTAL :: POLYGON_A + POLYGON_B
		vertices := make([]Fill_Extrusion_Layout_Vertex, TOTAL)
		defer delete(vertices)
		for &vertex, i in vertices {
			vertex.a1 = {i16(i % 1000), i16(i / 1000)}
		}
		vertices[POLYGON_A - 1].a2[0] = 1
		vertices[TOTAL - 1].a2[0] = 1
		// A roof triangle of each. The second's indices, by
		// `PULLED_INDEX_STRIDE`, don't fit in 16 bits.
		triangles := []u16{0, 1, 2, u16(POLYGON_A + 5), u16(POLYGON_A + 6), u16(POLYGON_A + 7)}
		indices, ranges := build_unified_pulled_indices(
			vertices,
			triangles,
			{segment_base_with_lengths(0, 0, TOTAL, len(triangles))},
			{{vertex_count = u32(POLYGON_A)}, {point = {10, 10}, vertex_count = POLYGON_B}},
		)
		defer delete(indices)
		defer delete(ranges)
		testing.expect_value(t, len(ranges), 2)
		testing.expect_value(t, ranges[0].first_instance, 0)
		testing.expect_value(t, ranges[1].first_instance, u32(POLYGON_A))
		for range, i in ranges {
			for index, k in indices[range.first_index:][:3] {
				testing.expect_value(t, index, u16(PULLED_INDEX_STRIDE * (5 * i + k) + 4))
			}
		}
	}

	@(test)
	layers__fill_extrusion__bucket__tests__packed_wall_normal_round_trips_accurately :: proc(t: ^testing.T) {
		testkit.begin(t)
		for degrees in 0 ..< 360 {
			n := [2]f32{math.cos(math.to_radians(f32(degrees))), math.sin(math.to_radians(f32(degrees)))}
			word := pack_wall_normal_bottom(n)
			testing.expect(t, word != 0, "a wall's normal is never a roof's")
			testing.expect_value(t, word & 3, 2)
			y := (f32(word >> 3) - 4095.0) / 4095.0
			x := (1.0 - abs(y)) * (-1.0 if word & 4 != 0 else 1.0)
			unpacked := linalg.normalize([2]f32{x, y})
			testing.expectf(t, linalg.distance(unpacked, n) < 5e-4, "%d degrees: %v is not %v", degrees, unpacked, n)
		}
	}
}

when mln_engine.FEATURE_BENCH && FEATURE_LAYER_FILL_EXTRUSION {
	// The buckets of tile 0/0/0 of `data`, laid out for the layers of
	// `style_json` on the source `source`. Takes ownership of `data`. Free them
	// with `mln_engine.laid_out_destroy`.
	lay_out :: proc(
		t: ^testing.T,
		style_json: string,
		data: mln_engine.Tile_Tile_Data,
		loc := #caller_location,
	) -> mln_engine.Laid_Out {
		data := data
		registry_ := registry()
		defer support.arc_release(registry_)
		style, style_err := mln_style.style_from_json(registry_.style, style_json)
		expect_ok(t, style_err, "the style", loc)
		defer mln_style.style_destroy(&style)
		layout, layout_err := mln_engine.tile_layout_make(
			registry_,
			&style,
			"source",
			proc(type_name: string) -> bool {return true},
			0,
			0,
			0,
			&data,
			proc(url: string, allocator: runtime.Allocator, _: ^testing.T) -> (pbf: [dynamic]u8, ok: bool) {return},
			t,
		)
		expect_ok(t, layout_err, "a layout", loc)
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, data)
		expect_ok(t, run_err, "the layout's buckets", loc)
		return laid_out
	}

	// A bucket's elevation is its tallest extrusion's roof elevation
	// (`max(height, base)`), whether driven by feature or zoom. `height` and `base`
	// are the texts of JSON values.
	a_buckets_elevation_is_its_tallest_extrusions_height :: proc(
		t: ^testing.T,
		height: string,
		base: string,
		expected: f32,
		loc := #caller_location,
	) {
		// The layout tessellates with the thread's shared tessellator.
		defer support.run_thread_destructors()
		style := strings.concatenate(
			{
				`{
        "version": 8,
        "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
        "layers": [{
            "id": "extrusion", "type": "fill-extrusion", "source": "source",
            "paint": {"fill-extrusion-height": `,
				height,
				`, "fill-extrusion-base": `,
				base,
				`}
        }]
    }`,
			},
			context.temp_allocator,
		)
		laid_out := lay_out(t, style, squares_with({"height"}, {{10.0}, {30.0}, {20.0}}), loc)
		defer mln_engine.laid_out_destroy(&laid_out)
		bucket := mln_engine.laid_out_bucket(&laid_out, Fill_Extrusion_Bucket, "extrusion")
		if !testing.expect(t, bucket != nil, loc = loc) {
			return
		}
		testing.expect_value(t, fill_extrusion_bucket_type.max_elevation(bucket), expected, loc)
	}

	@(test)
	layers__fill_extrusion__bucket__tests__a_buckets_elevation_is_its_tallest_extrusions_height__case_1_by_feature :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_buckets_elevation_is_its_tallest_extrusions_height(t, `["get", "height"]`, `0`, 30.0)
	}

	@(test)
	layers__fill_extrusion__bucket__tests__a_buckets_elevation_is_its_tallest_extrusions_height__case_2_by_zoom :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_buckets_elevation_is_its_tallest_extrusions_height(
			t,
			`["interpolate", ["linear"], ["zoom"], 0, 12, 10, 112]`,
			`0`,
			12.0,
		)
	}

	@(test)
	layers__fill_extrusion__bucket__tests__a_buckets_elevation_is_its_tallest_extrusions_height__case_3_base_above_height :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_buckets_elevation_is_its_tallest_extrusions_height(t, `0`, `["get", "height"]`, 30.0)
	}

	// A bucket's minimum elevation tracks each layer's negative data-driven base
	// and height, ignoring constants (which are read from live layer evaluation).
	@(test)
	layers__fill_extrusion__bucket__tests__a_buckets_min_elevation_tracks_negative_data_driven_values_per_layer :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// The layout tessellates with the thread's shared tessellator.
		defer support.run_thread_destructors()
		style :: `{
        "version": 8,
        "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
        "layers": [
            {
                "id": "ground", "type": "fill-extrusion", "source": "source",
                "paint": {"fill-extrusion-base": -50, "fill-extrusion-height": 10}
            },
            {
                "id": "underground", "type": "fill-extrusion", "source": "source",
                "paint": {
                    "fill-extrusion-base": ["get", "base"],
                    "fill-extrusion-height": ["get", "height"]
                }
            }
        ]
    }`
		data := squares_with({"base", "height"}, {{-10.0, -4.0}, {-30.0, -20.0}, {0.0, 12.0}})
		laid_out := lay_out(t, style, data)
		defer mln_engine.laid_out_destroy(&laid_out)
		bucket := mln_engine.laid_out_bucket(&laid_out, Fill_Extrusion_Bucket, "underground")
		if !testing.expect(t, bucket != nil) {
			return
		}
		testing.expect_value(t, fill_extrusion_bucket_type.min_elevation(bucket, "ground"), 0.0)
		testing.expect_value(t, fill_extrusion_bucket_type.min_elevation(bucket, "underground"), -30.0)
	}
}

// The fill and the fill extrusion layer's buckets against
// testdata/layers_fill_layouts, which holds what the oracle makes of the same
// tiles (README.md there).

// The text of `file` of the testdata, in temp memory.
golden_text :: proc(t: ^testing.T, file: string) -> string {
	path := testkit.package_file(strings.concatenate({"testdata/layers_fill_layouts/", file}, context.temp_allocator))
	text, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil {
		testing.fail_now(t, path)
	}
	return string(text)
}

// The words of a line of the testdata.
Words :: struct {
	rest: string, // Borrowed: valid while the file's text is.
}

next_word :: proc(words: ^Words) -> string {
	word, ok := support.split_whitespace_next(&words.rest)
	assert(ok, "a word")
	return word
}

next_int :: proc(words: ^Words) -> int {
	value, ok := support.parse_int(int, next_word(words))
	assert(ok, "an integer")
	return value
}

next_f64 :: proc(words: ^Words) -> f64 {
	value, ok := support.parse_f64(next_word(words))
	assert(ok, "a float")
	return value
}

// FNV-1a of `bytes_`.
fnv :: proc(bytes_: []u8) -> u64 {
	hash_ := u64(0xcbf2_9ce4_8422_2325)
	for byte_ in bytes_ {
		hash_ = (hash_ ~ u64(byte_)) * 0x100_0000_01b3
	}
	return hash_
}

// The bytes that `type` writes `bucket` as. Free them with `delete`.
written :: proc(bucket: ^$B, type: ^mln_engine.Bucket_Type(B)) -> []u8 {
	w := mln_wire.writer_make()
	type.write(bucket, &w)
	return w.bytes[:]
}

// Reads the bucket that the oracle wrote as `bytes_`, whose clone writes the
// same bytes. One cut short fails to read, and leaks nothing.
bucket_reads_and_writes :: proc(
	t: ^testing.T,
	name: string,
	bytes_: []u8,
	functions: ^mln_style.Functions,
	type: ^mln_engine.Bucket_Type($B),
) {
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = parts[:],
	}
	bucket, ok := type.read(&r)
	if !testing.expectf(t, ok && len(r.bytes) == 0, "%s: %s, %d bytes left", name, r.error, len(r.bytes)) {
		type.destroy(&bucket)
		return
	}
	clone := type.clone(&bucket)
	type.destroy(&bucket)
	defer type.destroy(&clone)
	bytes_again := written(&clone, type)
	defer delete(bytes_again, context.allocator)
	testing.expectf(t, slice.equal(bytes_again, bytes_), "%s: the clone writes other bytes", name)

	for cut := 0; cut < len(bytes_); cut += 1 if cut < 400 else 37 {
		cut_reader := mln_wire.Reader {
			bytes    = bytes_[:cut],
			context_ = parts[:],
		}
		cut_bucket, cut_ok := type.read(&cut_reader)
		testing.expectf(t, !cut_ok, "%s: read of %d bytes", name, cut)
		type.destroy(&cut_bucket)
	}
}

// Buckets that the oracle laid out and wrote
// (testdata/layers_fill_layouts/buckets.txt) read back, and their clones write
// the same bytes.
@(test)
port__layers__fill__bucket__rusts_buckets_read_and_write :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := mln_style.functions_make()
	defer mln_style.functions_destroy(&functions)
	if err := mln_style.register_builtin_functions(&functions); err != nil {
		testing.fail_now(t, "register_builtin_functions failed")
	}
	text := golden_text(t, "buckets.txt")
	fills, extrusions := 0, 0
	for line in support.lines_next(&text) {
		words := Words{line}
		kind, name, digits := next_word(&words), next_word(&words), next_word(&words)
		bytes_ := make([]u8, len(digits) / 2)
		defer delete(bytes_)
		for &byte_, i in bytes_ {
			value, ok := support.parse_int_radix(u8, digits[2 * i:2 * i + 2], 16)
			assert(ok, "a byte")
			byte_ = value
		}
		if kind == "fill" {
			bucket_reads_and_writes(t, name, bytes_, &functions, &fill_bucket_type)
			fills += 1
		} else {
			bucket_reads_and_writes(t, name, bytes_, &functions, &fill_extrusion_bucket_type)
			extrusions += 1
		}
	}
	testing.expect(t, fills == 11 && extrusions == 8)
}

// The colors' texture holds their texels in rows of 1024, the last one's rest
// empty, and a single empty texel where there are none. Its texels are read one
// at a time.
@(test)
port__layers__fill_extrusion__elevation__the_texture_wraps_the_texels_into_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources) {
			for expected in ([][3]int{{0, 1, 1}, {2, 2, 1}, {1024, 1024, 1}, {1026, 1024, 2}, {2050, 1024, 3}}) {
				count, width, height := expected[0], expected[1], expected[2]
				colors: Elevation_Colors
				defer delete(colors.texels)
				for i in 0 ..< 4 * count {
					append(&colors.texels, u8(i % 251 + 1))
				}
				texture := elevation_colors_texture(&colors, res)
				defer mln_engine.store_shared_destroy(&texture)
				// The texture's entry in the context's store of them, whose image no
				// draw uploaded yet.
				entry := texture.holder.key
				chunks := res.context_.textures.chunks[:]
				held := &chunks[entry.slot / len(chunks[0].slots)].slots[entry.slot % len(chunks[0].slots)].value
				held_image, _ := held.image.?
				shared, is_shared := held_image.(^mln_style.Shared_Premultiplied_Image)
				if !testing.expect(t, is_shared) {
					continue
				}
				image := &shared.premultiplied_image
				testing.expect_value(t, image.size, {u32(width), u32(height)})
				testing.expect(t, slice.equal(image.data[:4 * count], colors.texels[:]))
				testing.expect_value(t, len(image.data), 4 * width * height)
				for byte in image.data[4 * count:] {
					testing.expect_value(t, byte, 0)
				}
				testing.expect_value(
					t,
					held.sampler,
					mln_gfx.Sampler_State{filter = .Nearest, wrap_u = .Clamp, wrap_v = .Clamp, max_anisotropy = 1},
				)
			}
		},
	)
}

when mln_engine.FEATURE_BENCH && FEATURE_LAYER_FILL && FEATURE_LAYER_FILL_EXTRUSION {
	// The registrations that the layouts need. Release it with `support.arc_release`.
	fill_registry :: proc(t: ^testing.T) -> ^mln_engine.Registry {
		register :: proc(builder: ^mln_engine.Registry_Builder) -> mln_style.Register_Error {
			mln_style.register_builtin_functions(&builder.functions) or_return
			mln_engine.register_builtin_projections(builder) or_return
			fill_register(builder) or_return
			fill_extrusion_register(builder) or_return
			return mln_engine.registry_builder_add_source_type(builder, &vector_source_type)
		}
		builder := mln_engine.registry_builder_make()
		if err := register(&builder); err != nil {
			mln_engine.registry_builder_destroy(&builder)
			testing.fail_now(t, "the types register into an empty builder")
		}
		return mln_engine.registry_builder_build(builder)
	}

	// The feature of a line `feature ..` of layouts.txt.
	feature_of :: proc(words: ^Words) -> mln_engine.Geo_Json_Feature {
		id := mln_style.Identifier(mln_style.Identifier_Null{})
		if word := next_word(words); word != "null" {
			value, ok := support.parse_int(u64, word)
			assert(ok, "an id")
			id = value
		}
		properties := mln_style.value_object_make(context.allocator)
		allocator := properties.allocator
		property_count := next_int(words)
		for _ in 0 ..< property_count {
			name := strings.clone(next_word(words), allocator)
			word := next_word(words)
			value: mln_style.Feature_Value
			ok := true
			switch word[0] {
			case 'u':
				value, ok = support.parse_int(u64, word[1:])
			case 'i':
				value, ok = support.parse_int(i64, word[1:])
			case 'd':
				value, ok = support.parse_f64(word[1:])
			case:
				value = strings.clone(word[1:], allocator)
			}
			assert(ok, "a value")
			mln_style.sorted_map_insert(&properties, name, value)
		}
		polygons := make([dynamic]geo_types.Polygon(i16))
		polygon_count := next_int(words)
		for _ in 0 ..< polygon_count {
			outer: geo_types.Line_String(i16)
			holes := make([dynamic]geo_types.Line_String(i16))
			ring_count := next_int(words)
			for r in 0 ..< ring_count {
				ring := make([dynamic][2]i16)
				point_count := next_int(words)
				for _ in 0 ..< point_count {
					x := next_int(words)
					append(&ring, [2]i16{i16(x), i16(next_int(words))})
				}
				if r == 0 {
					outer = geo_types.Line_String(i16){ring}
				} else {
					append(&holes, geo_types.Line_String(i16){ring})
				}
			}
			append(&polygons, geo_types.polygon_make(outer, holes))
		}
		geometry: geo_types.Geometry(i16)
		if len(polygons) == 1 {
			geometry = polygons[0]
			delete(polygons)
		} else {
			geometry = geo_types.Multi_Polygon(i16){polygons}
		}
		return {
			geometry = geometry,
			properties = mln_style.shared_property_map_create(properties),
			id = id,
			destroy_p = mln_style.shared_property_map_release,
		}
	}

	add_image :: proc(t: ^testing.T, style: ^mln_style.Style, id: string, sdf: bool) {
		image, image_err := mln_style.style_image_make(
			strings.clone(id),
			mln_style.bitmap_image_make(mln_style.Premultiplied, {8, 6}),
			2.0,
			sdf,
			make(mln_style.Image_Stretches),
			make(mln_style.Image_Stretches),
			nil,
			nil,
			nil,
		)
		if image_err != nil {
			testing.fail_now(t, image_err.message)
		}
		edit := mln_style.Edit(support.arc_create(image, mln_style.style_image_destroy))
		if err := mln_style.style_apply(style, edit); err != nil {
			testing.fail_now(t, err.message)
		}
	}

	// Checks the bucket of the layer `id` against the line `bucket ..` of its case.
	bucket_is_as_rusts :: proc(
		t: ^testing.T,
		laid_out: ^mln_engine.Laid_Out,
		id, case_: string,
		overscaled_z: u8,
		type: ^mln_engine.Bucket_Type($B),
		words: ^Words,
	) {
		bucket := mln_engine.laid_out_bucket(laid_out, B, id)
		first := next_word(words)
		if first == "none" {
			testing.expectf(t, bucket == nil, "%s, %s: a bucket", case_, id)
			return
		}
		if !testing.expectf(t, bucket != nil, "%s, %s: no bucket", case_, id) {
			return
		}
		bytes_ := written(bucket, type)
		defer delete(bytes_, context.allocator)
		length := fmt.tprint(len(bytes_))
		testing.expectf(t, length == first, "%s, %s: %s bytes, not %s", case_, id, length, first)
		hash_, _ := support.parse_int_radix(u64, next_word(words), 16)
		testing.expectf(t, fnv(bytes_) == hash_, "%s, %s: other bytes", case_, id)
		max_elevation, min_elevation: f32
		if type.max_elevation != nil {
			max_elevation = type.max_elevation(bucket)
		}
		if type.min_elevation != nil {
			min_elevation = type.min_elevation(bucket, id)
		}
		testing.expectf(t, max_elevation == f32(next_f64(words)), "%s, %s: up to %v", case_, id, max_elevation)
		testing.expectf(t, min_elevation == f32(next_f64(words)), "%s, %s: from %v", case_, id, min_elevation)
		// How far between the colors of the tile's zoom and the next each zoom is.
		when B == Fill_Extrusion_Bucket {
			binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, id)
			for past in ([5]f32{-0.5, 0.0, 0.3, 0.75, 1.5}) {
				factor := fill_extrusion_color_binder_interpolation_factor(
					&binders.fill_extrusion_color,
					f32(overscaled_z) + past,
				)
				expected := f32(next_f64(words))
				testing.expectf(t, factor == expected, "%s, %s: %v past %v, not %v", case_, id, factor, past, expected)
			}
		}
	}

	// Every generated tile (testdata/layers_fill_layouts/layouts.txt) lays out
	// the buckets, bit by bit, that the oracle lays out: walls, roofs,
	// outlines, rounded corners, segments, centroids, paint values, patterns
	// and colors by elevation, in the order of the
	// features' sort keys.
	@(test)
	port__layers__fill_extrusion__bucket__tiles_lay_out_as_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The layouts tessellate with the thread's shared tessellator.
		defer support.run_thread_destructors()
		registry_ := fill_registry(t)
		defer support.arc_release(registry_)
		text := golden_text(t, "layouts.txt")
		lines := strings.split_lines(strings.trim_suffix(text, "\n"), context.temp_allocator)
		cases, buckets := 0, 0
		for at := 0; at < len(lines); {
			case_ := lines[at]
			words := Words{case_}
			next_word(&words)
			next_word(&words)
			next_word(&words)
			overscaled_z, z := u8(next_int(&words)), u8(next_int(&words))
			x, y := u32(next_int(&words)), u32(next_int(&words))
			style, style_err := mln_style.style_from_json(
				registry_.style,
				strings.trim_prefix(lines[at + 1], "style "),
			)
			if style_err != nil {
				testing.fail_now(t, style_err.message)
			}
			defer mln_style.style_destroy(&style)
			add_image(t, &style, "sdf", true)
			add_image(t, &style, "rgb", false)

			at += 2
			features := make([dynamic]mln_engine.Geo_Json_Feature)
			for ; strings.has_prefix(lines[at], "feature "); at += 1 {
				line := Words{strings.trim_prefix(lines[at], "feature ")}
				append(&features, feature_of(&line))
			}
			data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
			defer mln_engine.tile_tile_data_destroy(&data)
			layout, layout_err := mln_engine.tile_layout_overscaled(
				registry_,
				&style,
				"source",
				proc(type_name: string) -> bool {return true},
				z,
				x,
				y,
				overscaled_z,
				&data,
				proc(
					url: string,
					allocator: runtime.Allocator,
					_: ^testing.T,
				) -> (
					pbf: [dynamic]u8,
					ok: bool,
				) {return},
				t,
			)
			if layout_err != nil {
				testing.fail_now(t, layout_err.message)
			}
			defer mln_engine.tile_layout_destroy(&layout)
			laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
			if run_err != nil {
				testing.fail_now(t, run_err.message)
			}
			defer mln_engine.laid_out_destroy(&laid_out)
			for ; at < len(lines) && strings.has_prefix(lines[at], "bucket "); at += 1 {
				line := Words{strings.trim_prefix(lines[at], "bucket ")}
				id := next_word(&line)
				if strings.contains(case_, " fill/") {
					bucket_is_as_rusts(t, &laid_out, id, case_, overscaled_z, &fill_bucket_type, &line)
				} else {
					bucket_is_as_rusts(t, &laid_out, id, case_, overscaled_z, &fill_extrusion_bucket_type, &line)
				}
				buckets += 1
			}
			cases += 1
		}
		testing.expect_value(t, cases, 97)
		testing.expect_value(t, buckets, 125)
	}
}
