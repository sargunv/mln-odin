#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

flat_tile :: proc(z: u8, x, y: u32) -> Terrain_Tile {
	return Terrain_Tile{id = overscaled_tile_id_make(z, 0, mln_style.canonical_tile_id_make(z, x, y))}
}

// The ground of a frame that drew `tiles`, flat. Free it with
// `frame_ground_destroy`.
frame_ground_of :: proc(tiles: []Terrain_Tile) -> Frame_Ground {
	cover := Terrain_Cover {
		source_id  = strings.clone("dem"),
		tile_size  = 512,
		tiles      = slice.clone_to_dynamic(tiles),
		center     = nil,
		dem_tiles  = make([dynamic]Data_Tile_ID),
		ranges     = elevation_ranges_default(),
		world      = {},
		full_globe = false,
		allocator  = context.allocator,
	}
	defer terrain_cover_destroy(&cover)
	unpack := dem_unpack_of(mln_style.Raster_Encoding_Terrarium{})
	return Frame_Ground{elevation = terrain_elevation_create(&cover, nil, unpack, 1.0), depth = nil}
}

// `ground_heights_is_valid_for` under a ground of `tiles` that lives for the
// call.
is_valid_over :: proc(heights: ^Ground_Heights, tiles: []Terrain_Tile, target: Unwrapped_Tile_ID) -> bool {
	ground := frame_ground_of(tiles)
	defer frame_ground_destroy(&ground)
	return ground_heights_is_valid_for(heights, &ground, target)
}

// Terrain tiles enter and leave the cover as the camera pans, each time
// with a new ground: a tile's heights are sampled again only for a change
// of the ground under its own points.
@(test)
render__terrain__ground__tests__heights_stay_valid_when_an_unrelated_terrain_tile_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		target := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(2, 0, 0)}
		centers := [][2]i16{{0, 0}, {8192, 8192}}
		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		heights: Ground_Heights
		defer ground_heights_destroy(&heights)
		testing.expect(t, !is_valid_over(&heights, {flat_tile(2, 0, 0)}, target))
		{
			ground := frame_ground_of({flat_tile(2, 0, 0)})
			defer frame_ground_destroy(&ground)
			vertices, ok := ground_heights_stand(&heights, &res, &ground, target, centers)
			testing.expect(t, ok)
			vertex_buffer_destroy(&vertices)
		}

		testing.expect(
			t,
			is_valid_over(&heights, {flat_tile(2, 3, 3), flat_tile(2, 0, 0)}, target),
			"a tile elsewhere",
		)
		testing.expect(
			t,
			!is_valid_over(&heights, {flat_tile(2, 0, 0), flat_tile(2, 1, 0)}, target),
			"a tile on its edge",
		)
	})
}

@(test)
render__terrain__ground__tests__ground_depth_cache_skips_stationary_and_invalidates_on_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, _: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			// Free the view with `view_destroy`.
			make_view :: proc(pitch: f64) -> View {
				state := transform_state_default()
				defer transform_state_destroy(&state)
				transform_state_set_size(&state, {512, 512})
				transform_state_set_pitch(&state, pitch)
				return view_clone(&state.view)
			}
			make_texture :: proc(ground_depth: ^Ground_Ground_Depth, context_: ^Draw_Context, size: mln_gfx.Size) {
				texture := ground_ground_depth_texture(ground_depth, context_, size)
				store_shared_destroy(&texture) // The ground's depth holds the other handle.
			}
			size := mln_gfx.Size{512, 512}
			scissor := mln_gfx.scissor_whole({256, 256})
			view, other_view := make_view(0.5), make_view(0.6)
			defer view_destroy(&view)
			defer view_destroy(&other_view)
			ground, other_ground := frame_ground_of({flat_tile(2, 0, 0)}), frame_ground_of({flat_tile(2, 0, 0)})
			defer frame_ground_destroy(&ground)
			defer frame_ground_destroy(&other_ground)
			elevation := ground.elevation
			surface := Terrain_Surface {
				props = {exaggeration = 1.0, skirt_length = 100.0},
				skirts = true,
			}

			ground_depth: Ground_Ground_Depth
			defer ground_ground_depth_destroy(&ground_depth)
			make_texture(&ground_depth, context_, size)
			testing.expect(t, !ground_ground_depth_is_current(&ground_depth, &view, size, scissor, elevation, surface))

			// Stationary repaint hits the cache.
			ground_ground_depth_mark_rendered(&ground_depth, &view, size, scissor, elevation, surface)
			testing.expect(t, ground_ground_depth_is_current(&ground_depth, &view, size, scissor, elevation, surface))

			// Any input change misses the cache.
			testing.expect(
				t,
				!ground_ground_depth_is_current(&ground_depth, &other_view, size, scissor, elevation, surface),
				"view",
			)
			testing.expect(
				t,
				!ground_ground_depth_is_current(&ground_depth, &view, {511, 512}, scissor, elevation, surface),
				"size",
			)
			testing.expect(
				t,
				!ground_ground_depth_is_current(&ground_depth, &view, size, {1, 0, 255, 256}, elevation, surface),
				"scissor",
			)
			testing.expect(
				t,
				!ground_ground_depth_is_current(&ground_depth, &view, size, scissor, other_ground.elevation, surface),
				"another ground",
			)
			raised := surface
			raised.props.exaggeration = 2.0
			testing.expect(
				t,
				!ground_ground_depth_is_current(&ground_depth, &view, size, scissor, elevation, raised),
				"surface",
			)

			// Failed submit invalidation misses until re-rendered.
			ground_ground_depth_invalidate(&ground_depth)
			testing.expect(t, !ground_ground_depth_is_current(&ground_depth, &view, size, scissor, elevation, surface))

			// Resizing the target texture clears the cache too.
			ground_ground_depth_mark_rendered(&ground_depth, &view, size, scissor, elevation, surface)
			make_texture(&ground_depth, context_, {1024, 1024})
			testing.expect(t, !ground_ground_depth_is_current(&ground_depth, &view, size, scissor, elevation, surface))
		},
	)
}

// A ground that drew nothing over a DEM of the world, whose heights rise east.
// Free it with `frame_ground_destroy`.
rising_ground :: proc() -> Frame_Ground {
	unpack := dem_unpack_of(mln_style.Raster_Encoding_Terrarium{})
	elevation := terrain_elevation_of_drawn(make([dynamic]Drawn_Tile), unpack, 1.0, {}, false)
	texels := make([dynamic]u8, 0, 8 * 8 * 4)
	for i in 0 ..< 8 * 8 {
		append(&texels, 128 + u8(i % 8), 0, 0, 255)
	}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {8, 8},
		data = texels,
	}
	elevation.clearance[mln_style.canonical_tile_id_make(0, 0, 0)] = {
		mln_style.shared_premultiplied_image_create(image),
		4,
		1,
	}
	append(&elevation.clearance_zooms, 0)
	return Frame_Ground{elevation = elevation, depth = nil}
}

// The values of `vertices`, of which there are `count`, that the GPU has once
// they upload.
uploaded_heights :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	vertices: ^Vertex_Buffer,
	count: int,
) -> []f32 {
	buffer, ok, err := draw_context_upload_vertices(context_, gpu, vertices)
	testing.expectf(t, ok && err == nil, "uploads: %v", err)
	bytes_ := fake_gpu_buffer_bytes(container_of(gpu, Fake_Gpu, "gpu"), buffer)
	return slice.reinterpret([]f32, bytes_[:count * size_of(f32)])
}

@(test)
port__render__terrain__ground__heights_are_the_grounds_under_the_centers :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			target := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(1, 0, 0)}
			beside := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(1, 1, 0)}
			centers := [][2]i16{{8000, 100}, {-50, 8200}, {4096, 4096}}
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			ground := rising_ground()
			defer frame_ground_destroy(&ground)
			expect_heights :: proc(
				t: ^testing.T,
				ground: ^Frame_Ground,
				tile: Unwrapped_Tile_ID,
				centers: [][2]i16,
				heights: []f32,
				loc := #caller_location,
			) {
				tile_ground := frame_ground_tile(ground, tile)
				for center, i in centers {
					expected := tile_ground_height(&tile_ground, ([2]f32)(center))
					testing.expect(t, expected > 200.0, loc = loc)
					testkit.expect_abs_diff_eq(t, heights[i], expected, epsilon = 1e-3, loc = loc)
				}
			}

			mesh := standing_mesh(context_)
			draw := Standing_Draw {
				mesh = mesh,
			}
			defer standing_draw_destroy(&draw)
			// Without ground it stands on nothing.
			standing_draw_stand(&draw, &res, nil, target, "height", centers)
			testing.expect(t, draw.heights.cached == nil)
			standing_draw_stand(&draw, &res, &ground, target, "height", centers)
			cached := &draw.heights.cached.?
			testing.expect_value(t, cached.tile.bounds, [2][2]i16{{-50, 100}, {8000, 8200}})
			expect_heights(t, &ground, target, centers, uploaded_heights(t, gpu, context_, &cached.vertices, 3))
			attrs := objects_mesh_change_vertex_attributes(&draw.mesh, context_)
			slot, bound := vertex_attribute_array_slot_of(attrs, "height")
			if testing.expect(t, bound, "the mesh reads the heights") {
				shared, is_shared := &vertex_attribute_array_at(attrs, slot).(Shared_Attribute)
				testing.expect(t, is_shared && shared.vertices == cached.vertices && shared.data_type == .Float)
				testing.expect(t, shared.offset == 0 && shared.stride == 4)
			}

			// Valid for its tile, not for one beside it.
			testing.expect(t, ground_heights_is_valid_for(&draw.heights, &ground, target))
			testing.expect(t, !ground_heights_is_valid_for(&draw.heights, &ground, beside))
			testing.expect(
				t,
				testkit.maybe(ground_heights_stand(&draw.heights, &res, &ground, target, centers)) == nil,
			)

			// As many heights are written over the ones before, others in a new buffer.
			before := vertex_buffer_clone(&cached.vertices)
			defer vertex_buffer_destroy(&before)
			testing.expect(
				t,
				testkit.maybe(ground_heights_stand(&draw.heights, &res, &ground, beside, centers)) == nil,
			)
			cached = &draw.heights.cached.?
			testing.expect(t, cached.vertices == before && cached.tile.tile == beside)
			expect_heights(t, &ground, beside, centers, uploaded_heights(t, gpu, context_, &cached.vertices, 3))
			fewer, ok := ground_heights_stand(&draw.heights, &res, &ground, target, centers[:2])
			testing.expect(t, ok && fewer != before && draw.heights.cached.?.vertices == fewer)
			vertex_buffer_destroy(&fewer)

			// The same ground made again is the one they are of from then on.
			again := rising_ground()
			defer frame_ground_destroy(&again)
			testing.expect(t, ground_heights_is_valid_for(&draw.heights, &again, target))
			of := support.weak_upgrade(draw.heights.cached.?.of)
			defer support.arc_release(of)
			testing.expect(t, of == again.elevation)
		},
	)
}

// On the full globe, where a stamp tells the tiles that drew and no place, a
// tile's heights are still no other's.
@(test)
port__render__terrain__ground__heights_on_the_globe_are_of_their_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		globe_ground :: proc() -> Frame_Ground {
			tiles := make([dynamic]Drawn_Tile)
			append(&tiles, Drawn_Tile{id = flat_tile(0, 0, 0).id, drawn = true})
			unpack := dem_unpack_of(mln_style.Raster_Encoding_Terrarium{})
			return Frame_Ground{elevation = terrain_elevation_of_drawn(tiles, unpack, 1.0, {}, true), depth = nil}
		}
		target := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(1, 0, 0)}
		beside := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(1, 1, 0)}
		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		heights: Ground_Heights
		defer ground_heights_destroy(&heights)
		ground, again := globe_ground(), globe_ground()
		defer frame_ground_destroy(&ground)
		defer frame_ground_destroy(&again)
		vertices, ok := ground_heights_stand(&heights, &res, &ground, target, {{0, 0}, {8192, 8192}})
		testing.expect(t, ok)
		defer vertex_buffer_destroy(&vertices)
		testing.expect(t, !ground_heights_is_valid_for(&heights, &again, beside))
		testing.expect(t, ground_heights_is_valid_for(&heights, &again, target))
	})
}

@(test)
port__render__terrain__ground__point_bounds_and_centers :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, point_bounds(nil), [2][2]i16{})
	testing.expect_value(t, point_bounds({{5, -7}}), [2][2]i16{{5, -7}, {5, -7}})
	testing.expect_value(t, point_bounds({{5, 3}, {-2, 9}, {7, -4}}), [2][2]i16{{-2, -4}, {7, 9}})
	// Doubled, plus a corner of 0 or 1, for positions of either sign.
	testing.expect_value(t, point_center({11, -5}), [2]i16{5, -3})
	testing.expect_value(t, point_center({-6, 10}), [2]i16{-3, 5})
}

// The ground's depth draws into a texture of half the frame's size, which stays
// while the size does, with a depth of its own.
@(test)
port__render__terrain__ground__depth_draws_at_half_the_frames_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			depth: Ground_Ground_Depth
			defer ground_ground_depth_destroy(&depth)
			testing.expect(
				t,
				testkit.maybe(ground_ground_depth_pass(&depth, gpu, context_)) == nil,
				"no texture, no pass",
			)

			first := ground_ground_depth_texture(&depth, context_, {65, 1})
			defer store_shared_destroy(&first)
			made := draw_context_texture(context_, &first)
			testing.expect_value(t, made.size, mln_gfx.Size{33, 1})
			testing.expect_value(t, made.format, mln_gfx.Texture_Format.Rgba8_Unorm)
			sampler := made.sampler
			testing.expect(t, sampler.filter == .Nearest && sampler.wrap_u == .Clamp && sampler.wrap_v == .Clamp)
			testing.expect(t, made.render_target)
			pass, open := ground_ground_depth_pass(&depth, gpu, context_)
			testing.expect(t, open)
			testing.expect(t, pass.label == "ground depth" && pass.size == {33, 1})
			testing.expect(
				t,
				pass.targets == {color = .Rgba8_Unorm, depth_stencil = .Depth24_Plus_Stencil8, sample_count = 1},
			)
			color, stencil := pass.color.?, pass.depth_stencil.?
			testing.expect(t, color.load == {0.0, 0.0, 0.0, 0.0})
			testing.expect(t, stencil == mln_gfx.depth_stencil_attachment_cleared(stencil.texture, .Discard))

			// A frame of the same half size draws into the same textures.
			same := ground_ground_depth_texture(&depth, context_, {66, 2})
			defer store_shared_destroy(&same)
			testing.expect(t, store_shared_equal(&first, &same))
			again := testkit.maybe(ground_ground_depth_pass(&depth, gpu, context_)).?
			testing.expect(t, again.color.?.texture == color.texture)
			testing.expect(t, again.depth_stencil.?.texture == stencil.texture)

			// Another makes them again.
			other := ground_ground_depth_texture(&depth, context_, {66, 3})
			defer store_shared_destroy(&other)
			testing.expect(t, !store_shared_equal(&first, &other) && depth.depth == nil)
			testing.expect_value(t, draw_context_texture(context_, &other).size, mln_gfx.Size{33, 2})
			fake := container_of(gpu, Fake_Gpu, "gpu")
			fake.next_texture_creation_error = mln_gfx.Gpu_Error_Out_Of_Memory("a texture")
			testing.expect(t, testkit.maybe(ground_ground_depth_pass(&depth, gpu, context_)) == nil)
			failure, failed := resources_device_take_failure(&context_.device).?
			testing.expect(t, failed)
			testing.expectf(
				t,
				strings.has_prefix(failure, "Making the ground's depth failed: ") &&
				strings.contains(failure, "a texture"),
				"%s",
				failure,
			)
			pass, open = ground_ground_depth_pass(&depth, gpu, context_)
			testing.expect(t, open && pass.size == {33, 2} && pass.depth_stencil != nil)

			ground_ground_depth_destroy(&depth)
			testing.expect(t, depth.texture == nil && depth.depth == nil)
		},
	)
}

standing_program := mln_gfx.Program {
	name       = "TestStandingProgram",
	projection = .None,
	attributes = []mln_gfx.Attribute{POS},
	sources    = mln_gfx.SOURCES_NONE,
}

// A mesh of three vertices. The caller frees it with `objects_mesh_destroy`.
standing_mesh :: proc(context_: ^Draw_Context) -> Objects_Mesh {
	shader := draw_context_shader_key(context_, &standing_program, Uniforms{}, .Mercator)
	vertices := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{0, 0}, {1, 0}, {0, 1}}))
	attrs := vertex_attribute_array_make()
	vertex_attribute_array_set(&attrs, "pos", shared_attribute_make(vertices, .Short2, 0, 4))
	return objects_mesh_make(
		context_,
		shader,
		mln_gfx.COLOR_MODE_ALPHA_BLENDED,
		mln_gfx.CULL_FACE_MODE_DISABLED,
		{
			vertices = attrs,
			vertex_count = 3,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			indexes = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
			ranges = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(3)}),
			instances = nil,
		},
		Textures{},
	)
}
