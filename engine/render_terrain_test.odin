#+test
#+private file
package mln_engine

import "base:runtime"
import "core:hash"
import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

@(test)
render__terrain__skirt_tests__auto_skirt_length_scales_by_meters_per_unit :: proc(t: ^testing.T) {
	testkit.begin(t)
	crs_ := mln_style.crs_identity()
	crs_.tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{0.0, 200.0}, 200.0}
	crs_.valid_bounds = mln_style.tile_matrix_set_full_bounds(&crs_.tile_matrix_set)
	crs_.meters_per_unit = 0.3048
	world := mln_style.world_mapping_make(support.arc_create(crs_, mln_style.crs_destroy))
	defer mln_style.world_mapping_destroy(&world)
	length, ok := skirt_length(.Auto, 0.0, &world).?
	testing.expect(t, ok)
	testkit.expect_relative_eq(t, length, f64(200.0) * f64(0.3048) / f64(5.0), epsilon = f64(1e-12))
}

// The constants of render_terrain_draws.odin that repeat what the terrain's
// program declares.
@(test)
port__render__terrain__draws__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := &programs_terrain
	slot, ok := mln_gfx.program_texture_slot(program, "shadow_map")
	testing.expect(t, ok)
	testing.expect_value(t, slot, SHADOW_MAP_SLOT)
	slot, ok = mln_gfx.program_texture_slot(program, "ground_dem")
	testing.expect(t, ok)
	testing.expect_value(t, slot, GROUND_DEM_SLOT)
	slot, ok = mln_gfx.program_texture_slot(program, "drape")
	testing.expect(t, ok)
	testing.expect_value(t, slot, DRAPE_SLOT)
	define, declared := mln_gfx.program_define(program, SHADOWS_DEFINE)
	testing.expect(t, declared)
	testing.expect_value(t, define, TERRAIN_SHADOWS)
	// A program that composites has the same textures at the first three slots.
	composite := &terrain_composite_textures
	for texture, index in programs_terrain.textures {
		testing.expect_value(t, composite[index].name, texture.name)
	}
	testing.expect_value(t, composite[DRAPE_BELOW_SLOT].name, "drape_below")
	testing.expect_value(t, composite[DRAPE_ABOVE_SLOT].name, "drape_above")
}

// The skirts' length below zoom 0 is the one at zoom 0, and without skirts there
// is none.
@(test)
port__render__terrain__skirts_grow_with_the_tiles_down_to_zoom_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := &mln_style.mercator
	circumference := mln_style.world_mapping_world_extent_meters(world)
	testing.expect_value(t, skirt_length(.Auto, 0.0, world), circumference / 5.0)
	testing.expect_value(t, skirt_length(.Auto, -1.0, world), circumference / 5.0)
	testing.expect_value(t, skirt_length(.Auto, 2.0, world), circumference / 4.0 / 5.0)
	testing.expect_value(t, skirt_length(.None, 2.0, world), nil)

	// The surface's block, by the FNV-1a hash of its bytes: the oracle's values in
	// the render test `runtime/terrain-shading/default`, and no light or shadow.
	props := Terrain_Props {
		unpack       = {65536.0, 256.0, 1.0, -100000.0},
		unpack_scale = 0.1,
		exaggeration = 1.0,
		skirt_length = f32(skirt_length(.Auto, 11.55649951496926, world).? or_else 0.0),
	}
	block := terrain_surface_ubo_make(&props)
	testing.expect_value(t, hash.fnv64a(mem.ptr_to_bytes(&block)), 0x07f7a8543140828e)
}

// The terrain's draws and its frames. The tests of render_tests_terrain.odin
// look at the cover and the ground, and the render suite at the pixels; these
// look at what each draw is made of.

// What a layer that shades its stack reads of each tile, and of the frame.
lit_tile_block := mln_gfx.Block {
	name    = "TestLitTileUBO",
	size    = 16,
	members = {{name = "tile", ty = mln_gfx.Member_Type_Vec4{}, offset = 0}},
}
lit_block := mln_gfx.Block {
	name    = "TestLitUBO",
	size    = 16,
	members = {{name = "light", ty = mln_gfx.Member_Type_Vec4{}, offset = 0}},
}

// The terrain's program, with a block more of each kind.
lit_program := mln_gfx.Program {
	name             = "TestLitTerrainShader",
	buffers          = []mln_gfx.Program_Buffer {
		terrain_drawable,
		mln_gfx.program_buffer_storage(&lit_tile_block, "litTiles", .Fragment),
		terrain_surface_both,
		mln_gfx.program_buffer_uniform(&lit_block, "lit", 1, .Fragment),
	},
	paint_params     = mln_gfx.Stages.Fragment,
	projection       = .Per_Draw,
	clip_layer_depth = false,
	attributes       = []mln_gfx.Attribute{{name = "pos", format = .Short4}},
	textures         = []mln_gfx.Program_Texture{SHADOW_MAP, {name = "drape", stages = .Fragment}, GROUND_DEM},
	defines          = []string{SHADOWS_DEFINE, LIGHTING_DEFINE},
	sources          = mln_gfx.SOURCES_NONE,
}

// A layer that shades its stack while it is `lit`.
Lit_Layer :: struct {
	using render_layer: Render_Layer,
	surface_shading:    Surface_Shading,
	lit:                bool,
	light:              [4]f32,
	// The tiles that the last update set.
	tiles:              [dynamic]mln_style.Canonical_Tile_ID, // Owned.
}

@(rodata)
lit_layer_vtable := Render_Layer_VTable {
	surface_shading = proc(self: ^Render_Layer, frame: ^Layer_Frame) -> ^Surface_Shading {
		layer := container_of(self, Lit_Layer, "render_layer")
		return &layer.surface_shading if layer.lit else nil
	},
}

@(rodata)
lit_shading_vtable := Surface_Shading_VTable {
	program = proc(self: ^Surface_Shading) -> ^mln_gfx.Program {
		return &lit_program
	},
	uniform_block = proc(self: ^Surface_Shading) -> (block: ^mln_gfx.Block, bytes_: []u8, ok: bool) {
		layer := container_of(self, Lit_Layer, "surface_shading")
		return &lit_block, slice.reinterpret([]u8, layer.light[:]), true
	},
	set_tiles = proc(self: ^Surface_Shading, tiles: []mln_style.Canonical_Tile_ID, world: ^mln_style.World_Mapping) {
		layer := container_of(self, Lit_Layer, "surface_shading")
		clear(&layer.tiles)
		append(&layer.tiles, ..tiles)
	},
	write_tile_block = proc(
		self: ^Surface_Shading,
		tile: mln_style.Canonical_Tile_ID,
		below, above: [4]f32,
		out: ^[dynamic]u8,
	) {
		block := lit_tile_of(tile)
		append(out, ..slice.reinterpret([]u8, block[:]))
	},
}

// What the shading writes for `tile`.
lit_tile_of :: proc(tile: mln_style.Canonical_Tile_ID) -> [4]f32 {
	return {f32(tile.z), f32(tile.x), f32(tile.y), 1.0}
}

// A 1x1 texture. A handle of the caller's.
pixel :: proc(context_: ^Draw_Context) -> Texture {
	image := mln_style.shared_premultiplied_image_create(mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}))
	texture := TEXTURE2_D_DEFAULT
	texture2_d_set_image(&texture, image)
	return draw_context_add_texture(context_, texture)
}

// Puts a drape's texture, a new handle of `texture`, in `slot`.
hold_texture :: proc(slot: ^Maybe($T), texture: ^Texture) {
	slot^ = T {
		texture = store_shared_clone(texture),
		size    = 1,
	}
}

// Puts a stand-in, a new handle of `texture` read at `coords`, in `slot`.
hold_stand_in :: proc(slot: ^Maybe($T), texture: ^Texture, coords: [4]f32) {
	slot^ = T {
		texture      = store_shared_clone(texture),
		uv_transform = coords,
	}
}

tile_id :: proc(z: u8, x, y: u32) -> Overscaled_Tile_ID {
	return overscaled_tile_id_make(z, 0, mln_style.canonical_tile_id_make(z, x, y))
}

// The cover of `ids` in `view`, which bind no DEM. Free it with
// `terrain_cover_destroy`.
cover_of :: proc(view: ^View, ids: []Overscaled_Tile_ID) -> Terrain_Cover {
	tiles := make([dynamic]Terrain_Tile)
	for id in ids {
		append(&tiles, Terrain_Tile{id = id})
	}
	return {
		source_id = strings.clone("dem"),
		tile_size = 512,
		tiles = tiles,
		dem_tiles = make([dynamic]Data_Tile_ID),
		ranges = elevation_ranges_default(),
		full_globe = camera_view_projection_transition(view) >= 1.0,
		allocator = context.allocator,
	}
}

// What draws a frame of the terrain, without a renderer.
Frame_Fixture :: struct {
	clip_masks:      Clip_Masks,
	layer_composite: Layer_Composite,
	frame:           Render_Frame,
	parameters:      Paint_Parameters,
}

// A frame over the center of the world at zoom 3, on the globe or not. The
// fixture stays in place: its parameters point into it.
frame_fixture_init :: proc(t: ^testing.T, self: ^Frame_Fixture, context_: ^Draw_Context, on_globe := false) {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	if on_globe {
		transform_set_projection(&transform, view_projection_vertical_perspective())
	}
	transform_jump_to(&transform, &Camera_Options{zoom = 3.0})
	size := mln_gfx.Size{512, 512}
	self.clip_masks, self.layer_composite = clip_masks_default(), layer_composite_default()
	self.frame = render_frame_make(&transform.state.view, false, nil)
	self.parameters = paint_parameters_make(
		context_,
		&self.clip_masks,
		&self.layer_composite,
		&self.frame,
		{pixel_ratio = 1.0, renderable_size = size, scissor_rect = mln_gfx.scissor_whole(size)},
	)
}

frame_fixture_destroy :: proc(self: ^Frame_Fixture) {
	paint_parameters_destroy(&self.parameters)
	render_frame_destroy(&self.frame)
	clip_masks_destroy(&self.clip_masks)
	layer_composite_destroy(&self.layer_composite)
}

expect_no_failure :: proc(t: ^testing.T, context_: ^Draw_Context, loc := #caller_location) {
	testing.expect_value(t, resources_device_take_failure(&context_.device), nil, loc = loc)
}

// The first `T`s of the buffer `id` of `group`, which can be longer than what
// was last written, in temp memory.
written :: proc(gpu: ^mln_gfx.Gpu, group: ^Group, id: mln_gfx.Buffer_Binding, $T: typeid) -> []T {
	binding_, _ := id.(mln_gfx.Block_Binding)
	buffer := uniform_buffer_array_get(&group.buffers.buffers, binding_)
	if buffer == nil {
		return nil
	}
	bytes_ := fake_gpu_buffer_bytes(container_of(gpu, Fake_Gpu, "gpu"), buffer.id)
	blocks := make([]T, len(bytes_) / size_of(T), context.temp_allocator)
	copy(slice.reinterpret([]u8, blocks), bytes_)
	return blocks
}

// Whether the shader of `key` has the define `name`.
defines :: proc(key: ^mln_gfx.Shader_Key, name: string) -> bool {
	for define in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
		if define.name == name {
			return true
		}
	}
	return false
}

// What one draw of the terrain is expected to be.
Expected_Draw :: struct {
	tile:         Overscaled_Tile_ID,
	program:      ^mln_gfx.Program,
	dem:          ^Texture,
	dem_coords:   [4]f32,
	// nil where the draw binds none.
	drape:        ^Texture,
	drape_coords: [4]f32,
	shadows:      bool,
	lighting:     bool,
	color_mode:   mln_gfx.Color_Mode,
	index_count:  int,
}

@(test)
port__render__terrain__draws__each_set_draws_what_its_tiles_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fixture: Frame_Fixture
			frame_fixture_init(t, &fixture, context_)
			defer frame_fixture_destroy(&fixture)
			parameters := &fixture.parameters
			view := &parameters.transform_params.view

			// Four textures of the drapes, the DEM's, the flat one and the shadow map.
			textures: [7]Texture
			for &texture in textures {
				texture = pixel(context_)
			}
			defer for &texture in textures {
				store_shared_destroy(&texture)
			}
			dem, flat, shadow_map := &textures[4], &textures[5], &textures[6]

			// Of the tiles, only the first two read a DEM, and the second's has no
			// texture yet.
			ids := [3]Overscaled_Tile_ID{tile_id(3, 4, 4), tile_id(3, 3, 4), tile_id(3, 4, 3)}
			terrain := render_terrain_default()
			defer render_terrain_destroy(&terrain)
			cover := cover_of(view, ids[:])
			dem_id := tile_id(2, 2, 2)
			cover.tiles[0].dem = Terrain_Tile_Dem {
				overscaled_tile_id_data_id(dem_id),
				{scale = 0.5, offset = {0.25, 0.75}},
			}
			cover.tiles[1].dem = Terrain_Tile_Dem {
				overscaled_tile_id_data_id(tile_id(2, 1, 2)),
				{scale = 0.5, offset = {0.5, 0.0}},
			}
			terrain.cover = cover
			bindings := Dem_Bindings {
				textures = make(map[mln_style.Canonical_Tile_ID]Dem_Bindings_Texture),
				flat     = store_shared_clone(flat),
			}
			bindings.textures[dem_id.canonical] = {store_shared_clone(dem), 260}
			terrain.dems = bindings
			terrain.surface = {
				props = {unpack = {1.0, 2.0, 3.0, 4.0}, unpack_scale = 5.0, exaggeration = 6.0, skirt_length = 7.0},
				skirts = true,
			}

			// The first stack has a drape in the first tile and an ancestor's in the
			// second; the second one has drapes in the last two.
			drapes_begin(&terrain.drapes, view, view_projection_matrix(view), 1.0, &terrain.cover.?, 2, max(u64), 4096)
			hold_texture(&terrain.drapes.drapes[0].stacks[0].texture, &textures[0])
			hold_stand_in(&terrain.drapes.drapes[1].stacks[0].stand_in, &textures[1], {0.5, 0.0, 0.5, 0.0})
			hold_texture(&terrain.drapes.drapes[1].stacks[1].texture, &textures[2])
			hold_texture(&terrain.drapes.drapes[2].stacks[1].texture, &textures[3])

			// The surface shades the second stack, whose layer is the style's third,
			// and the terrain's program lights the first.
			stacks := Drape_Stacks {
				layers = slice.clone_to_dynamic([]u32{0, 2}),
				ends   = slice.clone_to_dynamic([]Drape_Stacks_End{{1, false, 0.5, 0}, {2, true, nil, 1}}),
			}
			defer drape_stacks_destroy(&stacks)
			plain, lit: Lit_Layer
			for layer in ([2]^Lit_Layer{&plain, &lit}) {
				layer.render_layer.vtable = &lit_layer_vtable
				layer.surface_shading.vtable = &lit_shading_vtable
				layer.lit = true
			}
			defer delete(plain.tiles)
			defer delete(lit.tiles)
			lit.light = {0.1, 0.2, 0.3, 0.4}
			layers := [3]^Render_Layer{&plain.render_layer, &plain.render_layer, &lit.render_layer}

			fit := Shadow_Fit {
				params = {intensity = 0.9, ground_darkening = 0.5, depth_bias = 0.25, penumbra = 0.125},
				frame_receiver = {
					flat_z = {1.0, 2.0, 3.0, 4.0},
					globe_rows = {{5.0, 6.0, 7.0, 0.0}, {8.0, 9.0, 10.0, 0.0}, {11.0, 12.0, 13.0, 0.0}},
				},
				flat_receiver_matrix = glam.d_mat4_from_scale({0.25, 0.5, 1.0}),
			}
			shadow := support.arc_create(
				Frame_Shadow{map_ = store_shared_clone(shadow_map), fit = fit, view = view_clone(view)},
				frame_shadow_destroy,
			)
			parameters.shadow = shadow // The parameters release it.

			update :: proc(
				terrain: ^Render_Terrain,
				gpu: ^mln_gfx.Gpu,
				parameters: ^Paint_Parameters,
				stacks: ^Drape_Stacks,
				layers: []^Render_Layer,
			) {
				render_terrain_update_draws(terrain, gpu, parameters, stacks, layers, true, true)
			}
			// Checks the draws of `group`, and what they and the frame wrote.
			expect_draws :: proc(
				t: ^testing.T,
				gpu: ^mln_gfx.Gpu,
				parameters: ^Paint_Parameters,
				group: ^Group,
				shadow: ^Frame_Shadow,
				expected: []Expected_Draw,
				lit := true,
				loc := #caller_location,
			) {
				context_ := parameters.context_
				if !testing.expect_value(t, len(group.draws), len(expected), loc = loc) {
					return
				}
				drawables := written(gpu, group, terrain_drawable.id, Terrain_Drawable_UBO)
				testing.expect_value(t, len(group.projections), len(expected), loc = loc)
				proj_matrix := &parameters.transform_params.proj_matrix
				view := &parameters.transform_params.view
				remap := needs_depth_remap(view, context_.caps.clip_depth)
				for &want, i in expected {
					draw := &group.draws[i]
					testing.expect_value(t, draw.tile, want.tile, loc = loc)
					unwrapped := overscaled_tile_id_to_unwrapped(want.tile)
					projection := projection_data_ubo_with_depth(
						view_projection_data_with(view, unwrapped, proj_matrix),
						0.0,
						remap,
					)
					testing.expect_value(t, group.projections[i], projection, loc = loc)
					testing.expect_value(t, draw.depth, Depth(Depth_Volume{mask = .Read_Write}), loc = loc)
					testing.expect(t, draw.mesh.program == want.program, "the program", loc = loc)
					objects := draw_context_mesh(context_, &draw.mesh)
					testing.expect(t, objects.color_mode == want.color_mode, "the color mode", loc = loc)
					testing.expect(
						t,
						objects.cull_face_mode == mln_gfx.CULL_FACE_MODE_BACK_CCW,
						"the culled faces",
						loc = loc,
					)
					testing.expect_value(t, defines(&objects.shader, SHADOWS_DEFINE), want.shadows, loc = loc)
					testing.expect_value(t, defines(&objects.shader, LIGHTING_DEFINE), want.lighting, loc = loc)
					testing.expect_value(t, objects.shader.projection, mln_gfx.Projection_Variant.Mercator, loc = loc)
					testing.expect_value(t, len(objects.ranges), 1, loc = loc)
					testing.expect_value(t, objects.ranges[0], draw_range_indexes(want.index_count), loc = loc)
					same_texture :: proc(bound, want: ^Texture) -> bool {
						return(
							bound == nil && want == nil ||
							bound != nil && want != nil && store_shared_equal(bound, want) \
						)
					}
					shadow_map := &shadow.map_ if want.shadows else nil
					testing.expect(
						t,
						same_texture(draw_objects_texture(objects, GROUND_DEM_SLOT), want.dem),
						"the DEM's texture",
						loc = loc,
					)
					testing.expect(
						t,
						same_texture(draw_objects_texture(objects, DRAPE_SLOT), want.drape),
						"the drape's texture",
						loc = loc,
					)
					testing.expect(
						t,
						same_texture(draw_objects_texture(objects, SHADOW_MAP_SLOT), shadow_map),
						"the shadow map",
						loc = loc,
					)
					receiver: Shadow_Tile_Receiver
					if want.shadows {
						receiver = frame_shadow_tile_receiver(shadow, unwrapped, TILE_TRANSFORM_NONE)
						testing.expect(t, receiver.flat != {}, "the shadow falls on the tile", loc = loc)
					}
					drawable := Terrain_Drawable_UBO {
						dem_coords   = want.dem_coords,
						drape_coords = want.drape_coords,
						// The next check's.
						dem_scale    = drawables[i].dem_scale,
						shadow_flat  = receiver.flat,
						shadow_globe = receiver.globe,
					}
					testing.expect_value(t, drawables[i], drawable, loc = loc)
					// The tile that reads a DEM is south of the equator, which its
					// north edge is on; its south edge is at a height of pi / 4 of
					// Mercator's map of the unit sphere.
					dem_scale: [4]f32
					if lit && want.dem_coords != {} {
						extent := mln_style.world_mapping_world_extent_meters(view_world(view))
						north := f32(260.0 * 4.0 / extent)
						south := north * f32(support.cosh(f64(math.PI) / 4.0))
						dem_scale = {north, north, south, south}
					}
					for scale, axis in dem_scale {
						testkit.expect_relative_eq(t, drawables[i].dem_scale[axis], scale, epsilon = 1e-7, loc = loc)
					}
				}
			}
			GRID :: 128 * 128 * 6
			SKIRTS :: 4 * 128 * 6
			WHOLE :: [4]f32{1.0, 0.0, 0.0, 0.0}
			DEM_COORDS :: [4]f32{0.5, 0.25, 0.75, 260.0}
			blended, unblended := mln_gfx.COLOR_MODE_ALPHA_BLENDED, mln_gfx.COLOR_MODE_UNBLENDED
			plain_program := &programs_terrain
			lit_program := &lit_program

			update(&terrain, gpu, parameters, &stacks, layers[:])
			expect_no_failure(t, context_)
			draws := &terrain.draws
			testing.expect_value(t, len(draws.stacks), 2)
			// The first stack draws in every tile, transparent where it has no drape.
			first := []Expected_Draw {
				{ids[0], plain_program, dem, DEM_COORDS, &textures[0], WHOLE, true, true, blended, GRID + SKIRTS},
				{
					ids[1],
					plain_program,
					flat,
					{},
					&textures[1],
					{0.5, 0.0, 0.5, 0.0},
					true,
					true,
					blended,
					GRID + SKIRTS,
				},
				{ids[2], plain_program, flat, {}, flat, WHOLE, true, true, blended, GRID + SKIRTS},
			}
			expect_draws(t, gpu, parameters, &draws.stacks[0].frame, shadow, first)
			second := []Expected_Draw {
				{ids[1], lit_program, flat, {}, &textures[2], WHOLE, true, false, blended, GRID + SKIRTS},
				{ids[2], lit_program, flat, {}, &textures[3], WHOLE, true, false, blended, GRID + SKIRTS},
			}
			expect_draws(t, gpu, parameters, &draws.stacks[1].frame, shadow, second)
			flat_draws := make([dynamic]Expected_Draw, context.temp_allocator)
			ground_draws := make([dynamic]Expected_Draw, context.temp_allocator)
			for want in first {
				want := want
				want.drape, want.drape_coords = flat, WHOLE
				want.shadows, want.lighting = false, false
				want.color_mode = mln_gfx.Color_Mode{}
				append(&flat_draws, want)
				// Without the skirts.
				want.program, want.drape = &programs_terrain_depth, nil
				want.color_mode, want.index_count = unblended, GRID
				append(&ground_draws, want)
			}
			depth, has_depth := &draws.depth.?
			testing.expect(t, has_depth)
			expect_draws(t, gpu, parameters, &depth.frame, shadow, flat_draws[:])
			ground, has_ground := &draws.ground.?
			testing.expect(t, has_ground)
			expect_draws(t, gpu, parameters, &ground.frame, shadow, ground_draws[:])

			// The blocks that the draws share.
			light := ground_light_of(parameters.light, view)
			surface := Terrain_Surface_UBO {
				unpack            = {1.0, 2.0, 3.0, 4.0},
				unpack_scale      = 5.0,
				exaggeration      = 6.0,
				skirt_length      = 7.0,
				ground_darkening  = 0.5,
				light_dir         = {light.map_dir.x, light.map_dir.y, light.map_dir.z, 0.5},
				globe_light_dir   = {light.globe_dir.x, light.globe_dir.y, light.globe_dir.z, 0.0},
				light_ambient     = {light.ambient.r, light.ambient.g, light.ambient.b, 0.9},
				light_direct      = {light.direct.r, light.direct.g, light.direct.b, 0.25},
				shadow_filter     = {0.125, 0.0, 0.0, 0.0},
				shadow_flat_z     = {1.0, 2.0, 3.0, 4.0},
				shadow_globe_row0 = {5.0, 6.0, 7.0, 0.0},
				shadow_globe_row1 = {8.0, 9.0, 10.0, 0.0},
				shadow_globe_row2 = {11.0, 12.0, 13.0, 0.0},
			}
			// `surface` is the first stack's. The second has no mix, and the depths
			// neither a light nor a shadow.
			expect_blocks :: proc(
				t: ^testing.T,
				gpu: ^mln_gfx.Gpu,
				draws: ^Terrain_Draws,
				surface: Terrain_Surface_UBO,
				loc := #caller_location,
			) {
				expect_block :: proc(
					t: ^testing.T,
					gpu: ^mln_gfx.Gpu,
					group: ^Group,
					surface: Terrain_Surface_UBO,
					loc: runtime.Source_Code_Location,
				) {
					blocks := written(gpu, group, terrain_surface.id, Terrain_Surface_UBO)
					testing.expect_value(t, blocks[0], surface, loc = loc)
				}
				expect_block(t, gpu, &draws.stacks[0].frame, surface, loc)
				unlit := surface
				unlit.light_dir.w = 0.0
				expect_block(t, gpu, &draws.stacks[1].frame, unlit, loc)
				bare := Terrain_Surface_UBO {
					unpack       = surface.unpack,
					unpack_scale = surface.unpack_scale,
					exaggeration = surface.exaggeration,
					skirt_length = surface.skirt_length,
				}
				depth, has_depth := &draws.depth.?
				testing.expect(t, has_depth, loc = loc)
				expect_block(t, gpu, &depth.frame, bare, loc)
				ground, has_ground := &draws.ground.?
				testing.expect(t, has_ground, loc = loc)
				expect_block(t, gpu, &ground.frame, bare, loc)
			}
			expect_blocks(t, gpu, draws, surface)
			lit_frame := &draws.stacks[1].frame
			lit_blocks := written(gpu, lit_frame, lit_program.buffers[3].id, [4]f32)
			testing.expect(t, slice.equal(lit_blocks[:1], [][4]f32{lit.light}), "the shading's block")
			lit_tiles := written(gpu, lit_frame, lit_program.buffers[1].id, [4]f32)
			testing.expect(
				t,
				slice.equal(lit_tiles[:2], [][4]f32{lit_tile_of(ids[1].canonical), lit_tile_of(ids[2].canonical)}),
				"the shading's blocks of the tiles",
			)
			testing.expect(
				t,
				slice.equal(
					lit.tiles[:],
					[]mln_style.Canonical_Tile_ID{ids[0].canonical, ids[1].canonical, ids[2].canonical},
				),
				"the tiles it shades",
			)
			testing.expect_value(t, len(plain.tiles), 0)

			// The tiles cast shadows without their skirts, and from both sides.
			casters := terrain_draws_shadow_group(draws)
			testing.expect(t, casters != nil)
			testing.expect_value(t, len(casters.draws), len(ids))
			for &draw, i in casters.draws {
				testing.expect_value(t, draw.tile, ids[i])
				testing.expect(t, draw.mesh.program == &programs_terrain_depth)
				objects := draw_context_mesh(context_, &draw.mesh)
				testing.expect(t, objects.color_mode == mln_gfx.Color_Mode{})
				testing.expect(t, objects.cull_face_mode == mln_gfx.CULL_FACE_MODE_DISABLED)
				testing.expect_value(t, objects.ranges[0], draw_range_indexes(GRID))
				bound := draw_objects_texture(objects, GROUND_DEM_SLOT)
				testing.expect(t, store_shared_equal(bound, dem if i == 0 else flat))
			}

			// A shadow too faint to see, and then none, draws as none. The layer no
			// longer shades its stack, whose drape in the third tile then goes, and
			// no stack mixes in the light.
			shadow.fit.params.ground_darkening = 1e-6
			stacks.ends[0].surface_mix = 0.0
			lit.lit = false
			for faint in ([2]bool{true, false}) {
				if !faint {
					support.arc_release(parameters.shadow)
					parameters.shadow = nil
					last := &terrain.drapes.drapes[2].stacks[1].texture
					gone, _ := &last.?
					store_shared_destroy(&gone.texture)
					last^ = nil
				}
				update(&terrain, gpu, parameters, &stacks, layers[:])
				expect_no_failure(t, context_)
				for &want in first {
					want.shadows, want.lighting = false, false
				}
				expect_draws(t, gpu, parameters, &draws.stacks[0].frame, nil, first, lit = false)
				for &want in second {
					want.program, want.shadows = plain_program, false
				}
				expect_draws(
					t,
					gpu,
					parameters,
					&draws.stacks[1].frame,
					nil,
					second if faint else second[:1],
					lit = false,
				)
				entry, held := tile_map_entry(&draws.stacks[1].tiles, ids[2])
				testing.expect(t, held && (entry.value^ != nil) == faint, "nothing is kept without a drape")
				testing.expect(t, (terrain_draws_shadow_group(draws) != nil) == faint)
				unshadowed := surface
				unshadowed.light_dir.w = 0.0
				unshadowed.ground_darkening = 1e-6
				if !faint {
					unshadowed.ground_darkening = 0.0
					unshadowed.light_ambient.a, unshadowed.light_direct.a = 0.0, 0.0
					unshadowed.shadow_filter = {}
					unshadowed.shadow_flat_z = {}
					unshadowed.shadow_globe_row0, unshadowed.shadow_globe_row1 = {}, {}
					unshadowed.shadow_globe_row2 = {}
				}
				expect_blocks(t, gpu, draws, unshadowed)
			}

			// Each set renders its draws: the surface's depth and the stacks in the
			// open pass, the ground's in one of its own.
			fake := container_of(gpu, Fake_Gpu, "gpu")
			render_terrain_upload(&terrain, gpu, context_)
			texture := ground_ground_depth_texture(&terrain.ground_depth, context_, parameters.renderable_size)
			store_shared_destroy(&texture) // The terrain holds the other handle.
			render_terrain_render_ground(&terrain, gpu, parameters)
			testing.expect_value(t, len(fake.passes), 1)
			testing.expect_value(t, fake.passes[0].label, "ground depth")
			testing.expect_value(t, len(fake.scissors), 3)
			pass, made := ground_ground_depth_pass(&terrain.ground_depth, gpu, context_)
			testing.expect(t, made)
			state := pass_state_make(
				.Translucent,
				LAYER_DEPTH_LAYOUT_DEFAULT,
				paint_parameters_frame_scissor_in(parameters, pass.size),
			)
			outer, pass_err := paint_parameters_enter_pass(parameters, gpu, pass, state)
			testing.expectf(t, pass_err == nil, "%v", pass_err)
			render_terrain_render_depth(&terrain, gpu, parameters)
			render_terrain_render(&terrain, 1, gpu, parameters)
			render_terrain_render(&terrain, 2, gpu, parameters) // No such stack.
			pass_err = paint_parameters_leave_pass(parameters, gpu, outer)
			testing.expectf(t, pass_err == nil, "%v", pass_err)
			testing.expect_value(t, len(fake.scissors), 3 + 3 + 1)
			expect_no_failure(t, context_)
			// A pass that doesn't begin fails the frame.
			fake.in_pass = true
			render_terrain_render_ground(&terrain, gpu, parameters)
			fake.in_pass = false
			testing.expect(t, terrain.ground_depth.rendered == nil)
			failure, _ := resources_device_take_failure(&context_.device).?
			testing.expectf(
				t,
				strings.has_prefix(failure, "Rendering the ground's pass failed: "),
				"the failure %q",
				failure,
			)

			// Without skirts, the draws and their grids are made anew; and a frame
			// that doesn't ask for the depths has none, nor a pass of the ground's.
			terrain.surface.skirts = false
			update(&terrain, gpu, parameters, &stacks, layers[:])
			for &want in first {
				want.index_count = GRID
			}
			expect_draws(t, gpu, parameters, &draws.stacks[0].frame, nil, first, lit = false)
			testing.expect_value(t, len(draws.meshes), 1)
			render_terrain_update_draws(&terrain, gpu, parameters, &stacks, layers[:], false, false)
			testing.expect(t, draws.depth == nil && draws.ground == nil)
			passes := len(fake.passes)
			render_terrain_render_ground(&terrain, gpu, parameters)
			testing.expect_value(t, len(fake.passes), passes)
			expect_no_failure(t, context_)

			// A frame without the DEM's bindings, one without stacks to draw, and one
			// without terrain hold no draws.
			dems := terrain.dems
			terrain.dems = nil
			update(&terrain, gpu, parameters, &stacks, layers[:])
			testing.expect(t, len(draws.stacks) == 0 && draws.depth == nil && draws.ground == nil)
			testing.expect(t, len(draws.meshes) == 0 && draws.built_for == nil)
			terrain.dems = dems
			update(&terrain, gpu, parameters, &stacks, layers[:])
			testing.expect_value(t, len(draws.stacks), 2)
			testing.expect(t, render_terrain_begin_drapes(&terrain, parameters, 0) == nil)
			testing.expect_value(t, len(terrain.drapes.drapes), 0)
			render_terrain_update_draws(&terrain, gpu, parameters, &stacks, layers[:], true, false)
			testing.expect(t, len(draws.stacks) == 0 && draws.depth == nil && len(draws.meshes) == 0)
			testing.expect(t, render_terrain_begin_drapes(&terrain, parameters, 1) != nil)
			testing.expect_value(t, len(terrain.drapes.drapes), 3)
			render_terrain_handle_wrap_jump(&terrain)
			testing.expect_value(t, len(terrain.drapes.drapes), 0)
			expect_no_failure(t, context_)
		},
	)
}

// On the globe the tiles of the first and the last row close the poles, with a
// grid that each kind shares.
@(test)
port__render__terrain__draws__the_grids_of_the_globe_close_the_poles :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			for on_globe in ([2]bool{false, true}) {
				fixture: Frame_Fixture
				frame_fixture_init(t, &fixture, context_, on_globe)
				defer frame_fixture_destroy(&fixture)
				view := &fixture.parameters.transform_params.view
				terrain := render_terrain_default()
				defer render_terrain_destroy(&terrain)
				terrain.cover = cover_of(
					view,
					{tile_id(2, 0, 0), tile_id(2, 1, 0), tile_id(2, 0, 1), tile_id(2, 0, 3), tile_id(0, 0, 0)},
				)
				terrain.dems = Dem_Bindings {
					flat = pixel(context_),
				}
				stacks: Drape_Stacks
				render_terrain_update_draws(&terrain, gpu, &fixture.parameters, &stacks, nil, false, true)
				expect_no_failure(t, context_)
				ground, ok := &terrain.draws.ground.?
				if !testing.expect(t, ok) {
					return
				}
				testing.expect_value(t, len(ground.frame.draws), 5)
				for caps, i in ([5]int{1, 1, 0, 1, 2}) {
					objects := draw_context_mesh(context_, &ground.frame.draws[i].mesh)
					count := 128 * 128 * 6 + (caps * 128 * 6 if on_globe else 0)
					testing.expect_value(t, objects.ranges[0], draw_range_indexes(count))
					testing.expect_value(
						t,
						objects.shader.projection,
						mln_gfx.Projection_Variant.Globe if on_globe else .Mercator,
					)
				}
				// The mesh of the frame's stacks, of which there are none, too.
				testing.expect_value(t, len(terrain.draws.meshes), 4 if on_globe else 1)
				last := &terrain.draws.meshes[len(terrain.draws.meshes) - 1]
				testing.expect_value(t, last.poles, [2]bool{on_globe, on_globe})
			}
		},
	)
}

// A backend that doesn't make the terrain's shaders draws no terrain, which it
// logs once until it makes them.
@(test)
port__render__terrain__draws__a_backend_without_the_shaders_draws_no_terrain :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			logs := log_capture_make()
			defer log_capture_destroy(&logs)
			context.logger = logs.logger
			WARNING :: "Terrain draws nothing on this backend error=unsupported: no terrain"
			fake := container_of(gpu, Fake_Gpu, "gpu")
			fixture: Frame_Fixture
			frame_fixture_init(t, &fixture, context_)
			defer frame_fixture_destroy(&fixture)
			terrain := render_terrain_default()
			defer render_terrain_destroy(&terrain)

			plain := render_tests_update_parameters(
				mln_style.shared_style_create(style_of(`{"version": 8, "sources": {}, "layers": []}`)),
				view_clone(&fixture.parameters.transform_params.view),
				.Continuous,
			)
			defer update_parameters_destroy(&plain)
			parameters := terrain_update_parameters(&fixture.parameters.transform_params.view)
			defer update_parameters_destroy(&parameters)
			// Neither without a terrain nor in tile mode does it make them.
			render_terrain_make_shader(&terrain, gpu, context_, &plain)
			parameters.mode = .Tile
			render_terrain_make_shader(&terrain, gpu, context_, &parameters)
			testing.expect_value(t, len(fake.shader_calls), 0)
			parameters.mode = .Continuous

			fake_gpu_fail_builds(fake, .Shaders, mln_gfx.Gpu_Error_Unsupported("no terrain"))
			for _ in 0 ..< 2 {
				render_terrain_make_shader(&terrain, gpu, context_, &parameters)
				testing.expect(t, terrain.draws.failed)
				testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_RENDER, WARNING), 1)
			}
			// The map draws flat, without looking at the source.
			looked := 0
			dem :: proc(source_id: string, looked: ^int) -> ^Source_Tiles {
				looked^ += 1
				return nil
			}
			testing.expect(t, render_terrain_update(&terrain, &parameters, dem, &looked) == nil)
			testing.expect_value(t, looked, 0)

			// The backend makes them, and with shadows a third.
			failing, _ := &fake.failing.?
			mln_gfx.gpu_error_destroy(&failing.error, fake.allocator)
			fake.failing = nil
			draw_context_forget_failed_builds(context_)
			made := fake.shaders_made
			render_terrain_make_shader(&terrain, gpu, context_, &parameters)
			testing.expect(t, !terrain.draws.failed)
			testing.expect_value(t, fake.shaders_made, made + 2)
			keys, ok := terrain_draws_shaders(&terrain.draws, gpu, context_, &parameters.view, true, false)
			testing.expect(t, ok)
			testing.expect_value(t, fake.shaders_made, made + 3)
			for &key in keys {
				testing.expect(t, !defines(&key, SHADOWS_DEFINE), "a set's key has no shadows")
				mln_gfx.shader_key_destroy(&key)
			}
			testing.expect(t, render_terrain_update(&terrain, &parameters, dem, &looked) == nil)
			testing.expect_value(t, looked, 1)
		},
	)
}

// An update of a style whose terrain is raised by 2 over the source "dem", which
// takes DEM tiles from up to 4 zoom levels above. Free it with
// `update_parameters_destroy`.
terrain_update_parameters :: proc(view: ^View) -> Update_Parameters {
	style := style_of(
		`{
            "version": 8,
            "terrain": {"source": "dem", "exaggeration": 2},
            "sources": {"dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10}},
            "layers": []
        }`,
	)
	mln_style.style_source(&style, "dem").common.max_overscale_factor = 4
	return render_tests_update_parameters(mln_style.shared_style_create(style), view_clone(view), .Continuous)
}

Test_Dem_Origin :: struct {
	kind: Tile_Kind,
}

test_dem_origin_type := Tile_Origin_Type(Test_Dem_Origin, struct {}, struct {}) {
	kind = proc(self: ^Test_Dem_Origin) -> Tile_Kind {return self.kind},
	update = proc(self: ^Test_Dem_Origin, update: ^Origin_Update) -> Maybe(Cover) {return nil},
	start = proc(self: ^Test_Dem_Origin, cx: ^Load_Context) -> struct{} {return {}},
	receive = proc(self: ^Test_Dem_Origin, tile: ^struct{}, reply: struct{}, cx: ^Load_Context) {},
}

// The tiles of the source "dem", none yet, of zoom levels up to 10. Free them
// with `source_tiles_destroy`.
source_of :: proc(kind: Tile_Kind) -> Source_Tiles {
	info := source_info_make(
		Source_Key(1),
		strings.clone("dem"),
		erased_origin_create(Test_Dem_Origin{kind}, &test_dem_origin_type),
	)
	info.cover = Cover {
		tile_size = 256,
		zoom_range = mln_style.Range(u8){min = 0, max = 10},
	}
	return source_tiles_make(info)
}

// Adds to `source` the DEM tile `id`, 2 px wide and 10 meters high.
add_dem :: proc(t: ^testing.T, source: ^Source_Tiles, id: Data_Tile_ID) {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
	defer mln_style.bitmap_image_destroy(&image)
	for start := 0; start < len(image.data); start += 4 {
		texel := [4]u8{128, 10, 0, 255}
		copy(image.data[start:], texel[:])
	}
	dem, err := dem_data_make(&image, mln_style.Raster_Encoding_Terrarium{})
	testing.expectf(t, err == nil, "a DEM: %v", err)
	tile := Tile {
		id       = id,
		load     = tile_store_loading_load_make(),
		pipeline = pipeline_make(.Dem, mln_style.Raster_Encoding_Terrarium{}, 0, {}),
	}
	tile.shown = shown_make(dem_contents_make(dem), 0)
	source_tiles_insert(source, tile)
}

// A terrain updates from its source, tells the map of the ground it binds, and
// makes the DEM's textures while a tile reads them.
@(test)
port__render__terrain__a_frame_reads_the_dem_its_tiles_bind :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fixture: Frame_Fixture
			frame_fixture_init(t, &fixture, context_)
			defer frame_fixture_destroy(&fixture)
			parameters := terrain_update_parameters(&fixture.parameters.transform_params.view)
			defer update_parameters_destroy(&parameters)
			terrain := render_terrain_default()
			defer render_terrain_destroy(&terrain)
			events := make([dynamic]Renderer_Event)
			defer {
				support.destroy_list(&events, renderer_event_destroy)
			}
			dem_of :: proc(source_id: string, source: ^Source_Tiles) -> ^Source_Tiles {
				return source if source_id == "dem" else nil
			}
			// The ground of the only event since the last call, lent by `events`;
			// `told` is false for none.
			told_ground :: proc(events: ^[dynamic]Renderer_Event) -> (ground: ^Elevation, told: bool) {
				if len(events) != 1 {
					return nil, false
				}
				event := events[0].(Renderer_Event_Terrain_Elevation) or_return
				ground = (^Elevation)(event)
				renderer_event_destroy(&events[0])
				clear(events)
				return ground, true
			}

			// No terrain from a source whose tiles aren't raster-dem, or that has no
			// cover yet; nor in tile mode.
			raster := source_of(.Raster)
			defer source_tiles_destroy(&raster)
			testing.expect(t, render_terrain_update(&terrain, &parameters, dem_of, &raster) == nil)
			source := source_of(.Dem)
			defer source_tiles_destroy(&source)
			covering := source.info.cover
			source.info.cover = nil
			testing.expect(t, render_terrain_update(&terrain, &parameters, dem_of, &source) == nil)
			source.info.cover = covering
			parameters.mode = .Tile
			testing.expect(t, render_terrain_update(&terrain, &parameters, dem_of, &source) == nil)
			parameters.mode = .Continuous
			add_dem(t, &source, data_tile_id_make(0, mln_style.canonical_tile_id_make(0, 0, 0)))
			parameters.terrain.drape_memory_limit = 1 << 20
			cover := render_terrain_update(&terrain, &parameters, dem_of, &source)
			if !testing.expect(t, cover != nil) {
				return
			}
			testing.expect_value(t, cover.source_id, "dem")
			testing.expect_value(t, cover.ranges.max_overscale, 4)
			testing.expect_value(t, cover.ranges.exaggeration, 2.0)
			testing.expect_value(t, terrain.drape_memory_limit, 1 << 20)
			tile_width := mln_style.world_mapping_world_extent_meters(&mln_style.mercator) / 8.0
			surface := Terrain_Surface {
				props = {
					unpack = {65536.0, 256.0, 1.0, -100000.0},
					unpack_scale = 0.1,
					exaggeration = 2.0,
					skirt_length = f32(tile_width / 5.0),
				},
				skirts = true,
			}
			testing.expect_value(t, terrain.surface, surface)

			// The map hears of the ground, on whose DEM a camera stands off the tiles
			// drawn too.
			testing.expect(t, !render_terrain_bind(&terrain, dem_of, &source, &parameters, &events))
			ground, told := told_ground(&events)
			testing.expect(t, told && ground == &terrain.elevation.elevation)
			testing.expect_value(t, len(terrain.elevation.clearance), 1)
			testing.expect(t, terrain.elevation == terrain.elevation)
			drawn := terrain.elevation
			testing.expect(t, !render_terrain_bind(&terrain, dem_of, &source, &parameters, &events))
			ground, told = told_ground(&events)
			testing.expect(t, told && terrain.elevation == drawn && ground == &drawn.elevation, "the same ground")

			// The tiles share the texture of the DEM they all read, which goes once
			// none does.
			for &tile in cover.tiles {
				tile.dem = Terrain_Tile_Dem {
					data_tile_id_make(0, mln_style.canonical_tile_id_make(0, 0, 0)),
					{scale = 1.0},
				}
			}
			render_terrain_update_dems(&terrain, &fixture.parameters, dem_of, &source)
			bindings, bound := &terrain.dems.?
			testing.expect(t, bound && len(bindings.textures) == 1 && len(terrain.dem_textures.textures) == 1)
			texture, dim, found := dem_bindings_dem(bindings, cover.tiles[0].dem.?.tile_id)
			testing.expect(t, found && texture != nil)
			testing.expect_value(t, dim, 2)
			for &tile in cover.tiles {
				tile.dem = nil
			}
			render_terrain_update_dems(&terrain, &fixture.parameters, dem_of, &source)
			bindings, bound = &terrain.dems.?
			testing.expect(t, bound && len(bindings.textures) == 0 && len(terrain.dem_textures.textures) == 0)
			testing.expect(t, &bindings.flat != nil)

			// The frame's ground, where a layer stands on it, and its depth, where one
			// reads it.
			testing.expect(t, render_terrain_update_ground(&terrain, &fixture.parameters, false, true) == nil)
			frame_ground := render_terrain_update_ground(&terrain, &fixture.parameters, true, true)
			testing.expect(t, frame_ground != nil && frame_ground.elevation == terrain.elevation)
			testing.expect(t, frame_ground_depth(frame_ground) != nil && terrain.ground_depth.texture != nil)
			support.arc_release(frame_ground)
			frame_ground = render_terrain_update_ground(&terrain, &fixture.parameters, true, false)
			testing.expect(t, frame_ground != nil && frame_ground_depth(frame_ground) == nil)
			testing.expect(t, terrain.ground_depth.texture == nil, "the depth goes with its last reader")
			support.arc_release(frame_ground)

			// Without terrain the map hears that its ground is gone, once, though the
			// update carries none.
			apply_err := mln_style.style_apply(&parameters.style.style, mln_style.Edit_Set_Terrain{})
			testing.expectf(t, apply_err == nil, "%v", apply_err)
			testing.expect(t, render_terrain_update(&terrain, &parameters, dem_of, &source) == nil)
			testing.expect(t, render_terrain_update_ground(&terrain, &fixture.parameters, true, true) == nil)
			testing.expect(t, render_terrain_bind(&terrain, dem_of, &source, &parameters, &events))
			ground, told = told_ground(&events)
			testing.expect(t, told && ground == nil)
			testing.expect(t, render_terrain_bind(&terrain, dem_of, &source, &parameters, &events))
			testing.expect_value(t, len(events), 0)
			render_terrain_update_dems(&terrain, &fixture.parameters, dem_of, &source)
			testing.expect(t, terrain.dems == nil && terrain.dem_textures.flat == nil)
		},
	)
}
