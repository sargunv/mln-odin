#+test
#+private file
package mln_builtins

// feature: bench
@(require) import "base:runtime"
// feature: bench
@(require) import "core:reflect"
import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
import "mln:support/testkit"

@(test)
layers__point_grid__tests__grid_template_covers_unit_square_with_valid_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertices := grid_vertices()
	defer delete(vertices, context.allocator)
	indexes := grid_indexes()
	defer delete(indexes, context.allocator)
	testing.expect_value(t, len(vertices), GRID_VERTICES)
	testing.expect_value(t, len(indexes), int(QUAD_INDEXES + GRID_INDEXES))
	testing.expect_value(t, vertices[0].extrude, [2]f32{-1.0, -1.0})
	testing.expect_value(t, vertices[GRID_VERTICES - 1].extrude, [2]f32{1.0, 1.0})
	quad_corners: [QUAD_INDEXES][2]f32
	for i, at in indexes[:QUAD_INDEXES] {
		quad_corners[at] = vertices[i].extrude
	}
	testing.expect_value(
		t,
		quad_corners,
		[QUAD_INDEXES][2]f32{{-1.0, -1.0}, {1.0, -1.0}, {1.0, 1.0}, {-1.0, -1.0}, {-1.0, 1.0}, {1.0, 1.0}},
	)
	for i in indexes {
		testing.expect(t, int(i) < len(vertices))
	}
}

@(test)
layers__point_grid__tests__needs_globe_grid_matches_sag_threshold :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Globe radius at zoom z is about 81.5 * 2^z pixels (globe_extrude_scale ≈ 1 / R).
	z1 := f32(1.0) / f32(163.0)
	z2 := f32(1.0) / f32(326.0)
	z3 := f32(1.0) / f32(652.0)
	z5 := f32(1.0) / f32(2608.0)
	testing.expect(t, !needs_globe_grid(0.0, z1, 40.0, MAX_QUAD_SAG_PX))
	testing.expect(t, !needs_globe_grid(1.0, z1, 0.0, MAX_QUAD_SAG_PX))
	testing.expect(t, !needs_globe_grid(1.0, z2, 5.0, MAX_QUAD_SAG_PX))
	testing.expect(t, !needs_globe_grid(1.0, z5, 25.0, MAX_QUAD_SAG_PX))
	testing.expect(t, needs_globe_grid(1.0, z1, 24.0, MAX_QUAD_SAG_PX))
	testing.expect(t, needs_globe_grid(1.0, z3, 40.0, MAX_QUAD_SAG_PX))
	// A heatmap draws at half resolution.
	testing.expect(t, !needs_globe_grid(1.0, z2, f32(12.0) * f32(1.28), 2.0 * MAX_QUAD_SAG_PX))
	testing.expect(t, needs_globe_grid(1.0, z1, f32(60.0) * f32(1.28), 2.0 * MAX_QUAD_SAG_PX))
}

// The template's vertices go by rows, x first, and each cell is two triangles
// that share its diagonal, after the two of the quad over them all.
@(test)
port__layers__point_grid__grid_template_goes_by_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	THIRD :: f32(1.0) / f32(3.0)
	vertices := grid_vertices()
	defer delete(vertices, context.allocator)
	testing.expect_value(t, vertices[1].extrude, [2]f32{-THIRD, -1.0})
	testing.expect_value(t, vertices[4].extrude, [2]f32{-1.0, -THIRD})
	testing.expect_value(t, vertices[11].extrude, [2]f32{1.0, THIRD})
	indexes := grid_indexes()
	defer delete(indexes, context.allocator)
	testing.expectf(t, slice.equal(indexes[:6], []u16{0, 3, 15, 0, 12, 15}), "%v", indexes[:6])
	testing.expectf(t, slice.equal(indexes[6:12], []u16{0, 1, 5, 0, 4, 5}), "%v", indexes[6:12])
	testing.expectf(t, slice.equal(indexes[24:30], []u16{4, 5, 9, 4, 8, 9}), "%v", indexes[24:30])
	testing.expectf(t, slice.equal(indexes[54:], []u16{10, 11, 15, 10, 14, 15}), "%v", indexes[54:])

	testing.expect_value(
		t,
		point_grid_template_quad_range(3, 5),
		mln_engine.Draw_Range{index_count = 6, first_instance = 3, instance_count = 5},
	)
	testing.expect_value(
		t,
		point_grid_template_grid_range(3, 5),
		mln_engine.Draw_Range{first_index = 6, index_count = 54, first_instance = 3, instance_count = 5},
	)
	testing.expect_value(
		t,
		point_grid_template_range(5),
		mln_engine.Draw_Range{first_index = 6, index_count = 54, instance_count = 5},
	)
}

// A draw keeps to its quad until a frame asks for the grid, which it builds
// once; a grid that can't be built leaves the quad.
@(test)
port__layers__point_grid__a_point_draw_builds_its_grid_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
		Build :: struct {
			res:   ^mln_engine.Resources,
			fails: bool,
			calls: int,
		}
		point_mesh :: proc(res: ^mln_engine.Resources) -> mln_engine.Objects_Mesh {
			return mln_engine.resources_mesh(
				res,
				{
					shader = mln_engine.resources_shader_key(res, &programs_symbol_icon, {}, .Globe),
					color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
					cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
					mode = mln_gfx.DRAW_MODE_TRIANGLES,
					indexes = mln_engine.resources_quad_indexes(res),
				},
			)
		}
		build_grid :: proc(heights: ^mln_engine.Vertex_Buffer, build: ^Build) -> Maybe(mln_engine.Objects_Mesh) {
			build.calls += 1
			if heights != nil || build.fails {
				return nil
			}
			return point_mesh(build.res)
		}

		draw := Point_Draw {
			quad = point_mesh(res),
		}
		defer point_draw_destroy(&draw)
		build := Build {
			res   = res,
			fails = true,
		}
		testing.expect(t, point_draw_mesh(&draw, false, build_grid, &build) == &draw.quad)
		testing.expect_value(t, build.calls, 0)
		testing.expect(t, point_draw_mesh(&draw, true, build_grid, &build) == &draw.quad)
		testing.expect_value(t, build.calls, 1)

		build.fails = false
		grid := point_draw_mesh(&draw, true, build_grid, &build)
		testing.expect(t, grid != &draw.quad)
		testing.expect(t, point_draw_mesh(&draw, true, build_grid, &build) == grid)
		testing.expect_value(t, build.calls, 2)
		testing.expect(t, point_draw_mesh(&draw, false, build_grid, &build) == &draw.quad)
	})
}

// The ground comes from `mln_engine.bench_ground`, which exists with the
// `bench` feature.
when mln_engine.FEATURE_BENCH {
	// Ground over the tile 10/540/368, whose DEM tile it is: 16 pixels a side
	// that rise 7 m a pixel eastward and 3 m southward from `base`. Release it
	// with `support.arc_release`.
	slope_ground :: proc(t: ^testing.T, base: u16) -> ^mln_engine.Terrain_Elevation {
		tile := mln_engine.overscaled_tile_id_make(10, 0, mln_style.canonical_tile_id_make(10, 540, 368))
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
		defer mln_style.bitmap_image_destroy(&image)
		for i in 0 ..< len(image.data) / 4 {
			height := base + 7 * u16(i % 16) + 3 * u16(i / 16) + 32768
			copy(image.data[4 * i:], []u8{u8(height >> 8), u8(height & 0xff), 0, 255})
		}
		ground, err := mln_engine.bench_ground(tile, tile, &image, mln_style.Raster_Encoding_Terrarium{}, 1.0)
		if message, failed := err.?; failed {
			testing.fail_now(t, message)
		}
		return ground
	}

	// The heights that `buffer` holds, which no upload took yet. In temp memory.
	heights_of :: proc(res: ^mln_engine.Resources, buffer: ^mln_engine.Vertex_Buffer) -> []f32 {
		// The buffer's entry in the context's store of vertices, whose bytes are
		// in a dynamic array of one of a few types.
		entry := buffer.handle.holder.key
		chunks := res.context_.vertices.chunks[:]
		chunk := chunks[entry.slot / len(chunks[0].slots)]
		vertices := &chunk.slots[entry.slot % len(chunk.slots)].value
		data := (^runtime.Raw_Dynamic_Array)(reflect.get_union_variant(vertices.data).data)
		bytes_ := ([^]u8)(data.data)[:vertices.count * vertices.vertex_size]
		return slice.clone(slice.reinterpret([]f32, bytes_), context.temp_allocator)
	}

	// Checks that the only attribute `attributes` hold is `name`, a height each
	// `stride` bytes of `buffer`, or that they hold none where `buffer` is nil.
	expect_heights :: proc(
		t: ^testing.T,
		attributes: ^$A,
		name: string,
		buffer: ^mln_engine.Vertex_Buffer,
		stride: u32,
		loc := #caller_location,
	) {
		for attribute, slot in attributes.attrs {
			if slot != 0 || buffer == nil {
				testing.expectf(t, attribute == nil, "slot %d", slot, loc = loc)
				continue
			}
			if !testing.expect(t, attribute != nil, loc = loc) {
				continue
			}
			testing.expect_value(t, attribute.name, name, loc)
			shared := reflect.get_union_variant(attribute.source)
			vertices := reflect.struct_field_value_by_name(shared, "vertices").(mln_engine.Vertex_Buffer)
			testing.expect(t, mln_engine.store_shared_equal(&vertices.handle, &buffer.handle), loc = loc)
			field :: proc(shared: any, $T: typeid, name: string) -> T {
				return reflect.struct_field_value_by_name(shared, name).(T)
			}
			testing.expect_value(
				t,
				field(shared, mln_gfx.Attribute_Data_Type, "data_type"),
				mln_gfx.Attribute_Data_Type.Float,
				loc,
			)
			testing.expect_value(t, field(shared, u32, "stride"), stride, loc)
			testing.expect_value(t, field(shared, u32, "offset"), 0, loc)
			testing.expect_value(t, field(shared, u32, "vertex_offset"), 0, loc)
		}
	}

	// Over terrain, each vertex of a point's quad and each instance of its grid
	// reads the height of the ground under the point's center. The heights stay
	// while the ground does, and move to another buffer only with more points.
	@(test)
	port__layers__point_grid__a_point_draw_stands_its_points_on_the_ground :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_resources(
			t,
			proc(t: ^testing.T, res: ^mln_engine.Resources) {
				NAME :: "ground_height"
				mesh_of :: proc(
					res: ^mln_engine.Resources,
					instances: Maybe([dynamic]mln_engine.Vertex_Binding),
				) -> mln_engine.Objects_Mesh {
					return mln_engine.resources_mesh(
						res,
						{
							shader = mln_engine.resources_shader_key(res, &programs_heatmap_grid, {}, .Globe),
							color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
							cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
							mode = mln_gfx.DRAW_MODE_TRIANGLES,
							instances = instances,
							indexes = mln_engine.resources_quad_indexes(res),
						},
					)
				}
				grid :: proc(
					heights: ^mln_engine.Vertex_Buffer,
					res: ^mln_engine.Resources,
				) -> Maybe(mln_engine.Objects_Mesh) {
					return mesh_of(res, make([dynamic]mln_engine.Vertex_Binding))
				}
				// The heights of the ground under `centers`, four of each.
				expect_ground :: proc(
					t: ^testing.T,
					res: ^mln_engine.Resources,
					draw: ^Point_Draw,
					ground: ^mln_engine.Frame_Ground,
					tile: mln_engine.Unwrapped_Tile_ID,
					centers: [][2]i16,
					loc := #caller_location,
				) {
					buffer, ok := &draw.heights_buffer.?
					if !testing.expect(t, ok, loc = loc) {
						return
					}
					heights := heights_of(res, buffer)
					if !testing.expect_value(t, len(heights), 4 * len(centers), loc) {
						return
					}
					tile_ground := mln_engine.frame_ground_tile(ground, tile)
					for center, i in centers {
						height := mln_engine.tile_ground_height(&tile_ground, ([2]f32)(center))
						for corner in heights[4 * i:][:4] {
							testing.expect_value(t, corner, height, loc)
						}
					}
				}

				low, high := slope_ground(t, 100), slope_ground(t, 500)
				defer support.arc_release(low)
				defer support.arc_release(high)
				low_frame := mln_engine.Frame_Ground {
					elevation = low,
				}
				high_frame := mln_engine.Frame_Ground {
					elevation = high,
				}
				tile := mln_engine.unwrapped_tile_id_make(10, 540, 368)
				next := mln_engine.unwrapped_tile_id_make(10, 541, 368)
				centers := [][2]i16{{1000, 1000}, {7000, 1000}, {1000, 7000}}

				draw := Point_Draw {
					quad = mesh_of(res, nil),
				}
				defer point_draw_destroy(&draw)
				grid_mesh := point_draw_mesh(&draw, true, grid, res)
				// The meshes' objects, in the context's store of them, which a frame
				// hasn't uploaded.
				chunks := res.context_.meshes.chunks[:]
				slots := len(chunks[0].slots)
				quad_entry, grid_entry := draw.quad.key.holder.key, grid_mesh.key.holder.key
				quad := &chunks[quad_entry.slot / slots].slots[quad_entry.slot % slots].value.vertex_attributes
				grid_objects := chunks[grid_entry.slot / slots].slots[grid_entry.slot % slots].value
				points, has_points := &grid_objects.instance_attributes.?
				if !testing.expect(t, has_points) {
					return
				}
				point_draw_stand(&draw, res, nil, tile, NAME, centers)
				testing.expect(t, draw.heights_buffer == nil)
				expect_heights(t, quad, NAME, nil, 0)
				expect_heights(t, points, NAME, nil, 0)

				point_draw_stand(&draw, res, &low_frame, tile, NAME, centers)
				expect_ground(t, res, &draw, &low_frame, tile, centers)
				first, _ := &draw.heights_buffer.?
				id := first.handle.holder
				expect_heights(t, quad, NAME, first, 4)
				expect_heights(t, points, NAME, first, 16)
				heights := heights_of(res, first)
				testing.expectf(
					t,
					100 < heights[0] && heights[0] + 35 < heights[4] && heights[0] + 15 < heights[8],
					"%v",
					heights,
				)

				// The heights of the same ground stay, so nothing samples it again.
				point_draw_stand(&draw, res, &low_frame, tile, NAME, {{7000, 7000}, {7000, 7000}, {7000, 7000}})
				expect_ground(t, res, &draw, &low_frame, tile, centers)
				// Those of another ground and of another tile are written over them.
				point_draw_stand(&draw, res, &high_frame, tile, NAME, centers)
				expect_ground(t, res, &draw, &high_frame, tile, centers)
				testing.expect_value(t, heights_of(res, &draw.heights_buffer.?)[0], heights[0] + 400)
				point_draw_stand(&draw, res, &high_frame, next, NAME, centers)
				expect_ground(t, res, &draw, &high_frame, next, centers)
				after, _ := &draw.heights_buffer.?
				testing.expect(t, after.handle.holder == id)

				// More points take a buffer of their own, which both meshes read.
				more := [][2]i16{{1000, 1000}, {7000, 1000}, {1000, 7000}, {4096, 4096}}
				point_draw_stand(&draw, res, &high_frame, tile, NAME, more)
				expect_ground(t, res, &draw, &high_frame, tile, more)
				second, _ := &draw.heights_buffer.?
				expect_heights(t, quad, NAME, second, 4)
				expect_heights(t, points, NAME, second, 16)

				// The paint of the quads' vertices is the grid's by quad.
				values := mln_engine.resources_vertices(res, []f32{1, 1, 1, 1})
				defer mln_engine.vertex_buffer_destroy(&values)
				paint := mln_engine.height_binding(&values, NAME)
				defer mln_engine.vertex_binding_destroy(&paint)
				point_draw_set_paint(&draw, res, &paint)
				expect_heights(t, quad, NAME, &values, 4)
				expect_heights(t, points, NAME, &values, 16)

				// Without points there is no ground to read.
				empty := Point_Draw {
					quad = mesh_of(res, nil),
				}
				defer point_draw_destroy(&empty)
				point_draw_stand(&empty, res, &high_frame, tile, NAME, {})
				expect_ground(t, res, &empty, &high_frame, tile, {})
			},
		)
	}
}
