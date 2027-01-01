package mln_engine

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// Draws for the terrain surface, one per tile and drape stack. A depth
// prepass occludes 3D layers that precede the surface. Layers that sample
// ground depth get a separate texture of eye distances.

// The slots of the programs' textures that the draws bind.
//
// The test `port__render__terrain__draws__const_asserts` checks them, and the
// defines after them, against the lookups in `programs_terrain`.
@(private)
SHADOW_MAP_SLOT :: mln_gfx.Texture_Slot(0)
@(private)
GROUND_DEM_SLOT :: mln_gfx.Texture_Slot(2)
@(private)
DRAPE_SLOT :: mln_gfx.Texture_Slot(1)
@(private)
DRAPE_BELOW_SLOT :: mln_gfx.Texture_Slot(3)
@(private)
DRAPE_ABOVE_SLOT :: mln_gfx.Texture_Slot(4)
@(private)
TERRAIN_SHADOWS :: mln_gfx.Define(SHADOWS_DEFINE)
@(private)
TERRAIN_LIGHTING :: mln_gfx.Define(LIGHTING_DEFINE)

// A grid, in the context's stores. Free it with `shared_mesh_destroy`.
@(private = "file")
Shared_Mesh :: struct {
	// Whether it has skirts.
	skirts:       bool,
	// Whether it has a cap to the north and to the south pole.
	poles:        [2]bool,
	vertices:     Vertex_Buffer, // Owned.
	vertex_count: int,
	indexes:      Index_Buffer, // Owned.
	index_count:  int,
}

@(private = "file")
shared_mesh_destroy :: proc(self: ^Shared_Mesh) {
	vertex_buffer_destroy(&self.vertices)
	store_shared_destroy(&self.indexes)
	self^ = {}
}

// The draws of the terrain's tiles for one stack of draped layers.
//
// Made by `stack_draws_default`; free it with `stack_draws_destroy`.
@(private = "file")
Stack_Draws :: struct {
	// The surface program that `tiles` were built with; nil for none.
	// Borrowed: static.
	program: ^mln_gfx.Program,
	// The define of the surface's shading (`surface_shading_define`) that `tiles`
	// were built with.
	define:  Maybe(mln_gfx.Define),
	// The mesh of each tile's draw.
	tiles:   Tile_Map(Objects_Mesh), // Owned.
	// The frame's draws of them.
	frame:   Group, // Owned.
}

// No draws. Returns memory from `allocator`; free it with
// `stack_draws_destroy`.
@(private = "file", require_results)
stack_draws_default :: proc(allocator := context.allocator) -> Stack_Draws {
	return {tiles = tile_map_default(Objects_Mesh, objects_mesh_destroy, allocator), frame = group_default(allocator)}
}

@(private = "file")
stack_draws_destroy :: proc(self: ^Stack_Draws) {
	tile_map_destroy(&self.tiles)
	group_destroy(&self.frame)
	self^ = {}
}

// How the draws and grids were made: the projection variant and whether their
// grids have skirts.
@(private = "file")
Built_For :: struct {
	variant: mln_gfx.Projection_Variant,
	skirts:  bool,
}

// The draws of the terrain's tiles, a set for each stack, which draw in the
// translucent pass, a set of the surface's depth and one of the ground's
// depth, where the frame draws them, nearest the center first,
// testing and writing the 3D depth range. The sets share the grids, the
// DEM textures and each tile's projection and DEM coordinates.
//
// Made by `terrain_draws_default`; free it with `terrain_draws_destroy`.
@(private)
Terrain_Draws :: struct {
	// The draws of each of the frame's stacks.
	stacks:    [dynamic]Stack_Draws, // Owned.
	// The draws of the surface's depth, depth-only, which draw before the
	// frame's layers (`terrain_draws_render_depth`): the same draws as
	// the stacks', so the same depth.
	depth:     Maybe(Stack_Draws), // Owned.
	// The draws of the ground's depth into its texture
	// (`terrain_draws_render_ground`).
	ground:    Maybe(Stack_Draws), // Owned.
	// The draws of the surface without skirts, as the sun sees it, into the
	// shadow map.
	shadow:    Maybe(Stack_Draws), // Owned.
	// The grids the draws hold: on the globe, the tiles of the first and
	// last rows draw grids with caps to the poles.
	meshes:    [dynamic]Shared_Mesh, // Owned.
	// How the draws and the grids were made.
	built_for: Maybe(Built_For),
	// Whether the backend failed to make the surface's shader the last
	// time a frame asked for it.
	failed:    bool,
	allocator: runtime.Allocator,
}

// No draws. Returns memory from `allocator`, which is what every update makes
// its draws from; free it with `terrain_draws_destroy`.
@(private, require_results)
terrain_draws_default :: proc(allocator := context.allocator) -> Terrain_Draws {
	return {
		stacks = make([dynamic]Stack_Draws, allocator),
		meshes = make([dynamic]Shared_Mesh, allocator),
		allocator = allocator,
	}
}

@(private)
terrain_draws_destroy :: proc(self: ^Terrain_Draws) {
	terrain_draws_clear(self)
	delete(self.stacks)
	delete(self.meshes)
	self^ = {}
}

// Drops the draws and the grids, and leaves `built_for` as it is.
@(private = "file")
terrain_draws_clear :: proc(self: ^Terrain_Draws) {
	support.destroy_all(self.stacks[:], stack_draws_destroy)
	clear(&self.stacks)
	maybe_stack_draws_destroy(&self.depth)
	maybe_stack_draws_destroy(&self.ground)
	maybe_stack_draws_destroy(&self.shadow)
	support.destroy_all(self.meshes[:], shared_mesh_destroy)
	clear(&self.meshes)
}

// Drops the set, if any, and leaves none.
@(private = "file")
maybe_stack_draws_destroy :: proc(self: ^Maybe(Stack_Draws)) {
	if draws, ok := &self.?; ok {
		stack_draws_destroy(draws)
	}
	self^ = nil
}

// `message`, then the text of `err`, in temp memory.
@(private = "file", require_results)
style_error_message :: proc(message: string, err: mln_style.Error) -> string {
	text := strings.builder_make(context.temp_allocator)
	strings.write_string(&text, message)
	strings.write_string(&text, ": ")
	mln_style.error_format(&text, err)
	return strings.to_string(text)
}

// The frame's cover and the DEM textures its tiles read.
@(private)
Terrain_Draws_Update_Cover :: struct {
	cover:        ^Terrain_Cover, // Borrowed: valid for the call it is passed to.
	dem_bindings: ^Dem_Bindings, // Borrowed: valid for the call it is passed to.
}

// Prepare the surface and the requested depth passes. Release their
// resources when the frame has no terrain `cover` (nil).
@(private)
terrain_draws_update :: proc(
	self: ^Terrain_Draws,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	cover: Maybe(Terrain_Draws_Update_Cover),
	surface: Terrain_Surface,
	drapes: ^Drapes,
	lights: ^Drape_Stacks,
	layers: []^Render_Layer,
	depth_first, ground: bool,
) {
	stacks := drapes_stacks(drapes)
	shadow := parameters.shadow
	draws := stacks > 0 || ground || shadow != nil
	has_shadows := shadow != nil && shadow.fit.params.ground_darkening > 1e-5
	has_lighting := false
	for stack in 0 ..< stacks {
		has_lighting ||= drape_stacks_lighting_mix(lights, stack) > 0.0
	}
	covered, ok := cover.?
	shaders: [2]mln_gfx.Shader_Key
	made := false
	if ok && draws {
		shaders, made = terrain_draws_shaders(
			self,
			gpu,
			parameters.context_,
			&parameters.transform_params.view,
			has_shadows,
			has_lighting,
		)
	}
	if !made {
		terrain_draws_clear(self)
		self.built_for = nil
		return
	}
	defer for &shader in shaders {
		mln_gfx.shader_key_destroy(&shader)
	}
	terrain_cover, dems := covered.cover, covered.dem_bindings
	surface_shader, depth_shader := &shaders[0], &shaders[1]

	// Each stack's, nil without custom shading.
	stack_shadings := make([]^Surface_Shading, stacks, context.temp_allocator)
	{
		frame := paint_parameters_frame(parameters)
		defer layer_frame_destroy(&frame)
		for layer, layer_idx in layers {
			for stack_idx in 0 ..< stacks {
				if drape_stacks_lit_layer(lights, stack_idx) == layer_idx {
					stack_shadings[stack_idx] = render_layer_surface_shading(layer, &frame)
					break
				}
			}
		}
	}
	cull_face_mode := mln_gfx.CULL_FACE_MODE_BACK_CCW
	view, proj_matrix := &parameters.transform_params.view, &parameters.transform_params.proj_matrix
	context_ := parameters.context_
	proj_variant := variant(view)
	built_for := Built_For{proj_variant, surface.skirts}
	if self.built_for != built_for {
		// The draws hold the other variant's shader or the other grids.
		terrain_draws_clear(self)
		self.built_for = built_for
	}

	remap_clip_z := needs_depth_remap(view, context_.caps.clip_depth)
	for index in stacks ..< len(self.stacks) {
		stack_draws_destroy(&self.stacks[index])
	}
	had := len(self.stacks)
	resize(&self.stacks, stacks)
	for index in had ..< stacks {
		self.stacks[index] = stack_draws_default(self.allocator)
	}
	roles := stack_roles(stack_shadings, lights)
	cover_ids := make([dynamic]mln_style.Canonical_Tile_ID, 0, len(terrain_cover.tiles), context.temp_allocator)
	for tile in terrain_cover.tiles {
		append(&cover_ids, tile.id.canonical)
	}
	stack_shaders := make([dynamic]mln_gfx.Shader_Key, 0, stacks, context.temp_allocator)
	defer for &shader in stack_shaders {
		mln_gfx.shader_key_destroy(&shader)
	}
	for &stack, stack_idx in self.stacks {
		program := &programs_terrain
		define: Maybe(mln_gfx.Define)
		if shading := stack_shadings[stack_idx]; shading != nil {
			surface_shading_set_tiles(shading, cover_ids[:], view_world(view))
			if role, composites := roles[stack_idx].(Stack_Role_Composite); composites {
				surface_shading_set_neighbors(shading, role.below != nil, role.above != nil)
			}
			program, define = surface_shading_program(shading), surface_shading_define(shading)
		}
		if stack.program != program || stack.define != define {
			tile_map_clear(&stack.tiles)
			stack.program, stack.define = program, define
		}
		if program == &programs_terrain {
			append(&stack_shaders, mln_gfx.shader_key_clone(surface_shader))
		} else {
			key := draw_context_shader_key(context_, program, {}, proj_variant)
			if added, adds := define.?; adds {
				key = mln_gfx.shader_key_with_define(key, added)
			}
			append(&stack_shaders, key)
		}
	}
	want_set :: proc(set: ^Maybe(Stack_Draws), wanted: bool, allocator: runtime.Allocator) {
		if !wanted {
			maybe_stack_draws_destroy(set)
		} else if set^ == nil {
			set^ = stack_draws_default(allocator)
		}
	}
	want_set(&self.depth, depth_first, self.allocator)
	want_set(&self.ground, ground, self.allocator)
	want_set(&self.shadow, shadow != nil, self.allocator)
	tile_ids := make([dynamic]Overscaled_Tile_ID, 0, len(terrain_cover.tiles), context.temp_allocator)
	for tile in terrain_cover.tiles {
		append(&tile_ids, tile.id)
	}
	tiled := sets(self.stacks[:], &self.depth, &self.ground, &self.shadow)
	for set, draws_ in sets_next(&tiled) {
		if stack, is_stack := set_stack(set); is_stack && roles[stack] == Stack_Role(Stack_Role_Absorbed{}) {
			tile_map_clear(&draws_.tiles)
		} else {
			tile_map_set_tiles(&draws_.tiles, tile_ids[:])
		}
	}
	FLAT_DRAPE_COORDS :: [4]f32{1.0, 0.0, 0.0, 0.0}
	ground_light := ground_light_of(parameters.light, view)
	tile_block := make([dynamic]u8, context.temp_allocator)
	for tile, index in terrain_cover.tiles {
		dem_texture := &dems.flat
		dem_coords, dem_scale: [4]f32
		if read, reads := tile.dem.?; reads {
			if texture, dim, bound := dem_bindings_dem(dems, read.tile_id); bound {
				coords := read.coords
				dem_texture = texture
				dem_coords = {coords.scale, coords.offset[0], coords.offset[1], f32(dim)}
				if has_lighting && dim > 0 {
					dem_scale = dem_texel_scale(tile.id.canonical, read.tile_id.canonical.z, dim, view_world(view))
				}
			}
		}
		unwrapped := overscaled_tile_id_to_unwrapped(tile.id)
		projection := projection_data_ubo_with_depth(
			view_projection_data_with(view, unwrapped, proj_matrix),
			0.0,
			remap_clip_z,
		)
		shadow_tile: Shadow_Tile_Receiver
		shadow_map: ^Texture
		if shadow != nil {
			shadow_tile = frame_shadow_tile_receiver(shadow, unwrapped, TILE_TRANSFORM_NONE)
			shadow_map = &shadow.map_
		}
		// The ground's depth is the surface's without the skirts, which
		// fill the cracks between tiles: a skirt that the camera sees
		// edge-on draws the depth of no ground, as a rasterizer makes it.
		tile_poles := poles(view, tile.id.canonical)
		surface_mesh := mesh(&self.meshes, context_, surface.skirts, tile_poles)
		ground_mesh := -1 // Without draws of the ground or into the shadow map.
		if self.ground != nil || self.shadow != nil {
			ground_mesh = mesh(&self.meshes, context_, false, tile_poles)
		}
		each := sets(self.stacks[:], &self.depth, &self.ground, &self.shadow)
		for set, set_draws in sets_next(&each) {
			stack, is_stack := set_stack(set)
			role: Stack_Role
			if is_stack {
				role = roles[stack]
			}
			if _, absorbed := role.(Stack_Role_Absorbed); absorbed {
				continue
			}
			entry := tile_map_entry(&set_draws.tiles, tile.id) or_continue
			// Where a stack draws nothing in the tile, nor the ones that its draw
			// composites, it has no drape
			// and no draw, but the first stack's draw writes the depth
			// the stacks above test, so it draws transparent there. The
			// surface depth's draws write depth only.
			drape_coords := FLAT_DRAPE_COORDS
			composite, composites := role.(Stack_Role_Composite)
			below_coords, above_coords: [4]f32
			stack_shadow := is_stack && has_shadows
			stack_lighting := is_stack && drape_stacks_lighting_mix(lights, stack) > 0.0
			draw, made_draw := &entry.value.?
			_, is_ground := set.(Set_Ground)
			_, is_shadow := set.(Set_Shadow)
			if is_ground || is_shadow {
				if ground_mesh < 0 {
					continue
				}
				if !made_draw {
					// The sun may see a slope from behind.
					entry.value^ = mesh_objects(
						context_,
						depth_shader,
						mln_gfx.Color_Mode{} if is_shadow else mln_gfx.COLOR_MODE_UNBLENDED,
						&self.meshes[ground_mesh],
						mln_gfx.CULL_FACE_MODE_DISABLED if is_shadow else cull_face_mode,
					)
					draw, _ = &entry.value.?
				}
			} else {
				drape, coords, draped := &dems.flat, FLAT_DRAPE_COORDS, true
				shader, color_mode := surface_shader, mln_gfx.Color_Mode{}
				below, above := &dems.flat, &dems.flat
				if is_stack {
					shader, color_mode = &stack_shaders[stack], mln_gfx.COLOR_MODE_ALPHA_BLENDED
					draped = stack == 0 || composite.below == 0
					if texture, texture_coords, has_drape := drapes_texture(drapes, stack, tile.id); has_drape {
						drape, coords, draped = texture, texture_coords, true
					}
					if neighbor, absorbs := composite.below.?; absorbs {
						if texture, texture_coords, has_drape := drapes_texture(drapes, neighbor, tile.id); has_drape {
							below, below_coords, draped = texture, texture_coords, true
						}
					}
					if neighbor, absorbs := composite.above.?; absorbs {
						if texture, texture_coords, has_drape := drapes_texture(drapes, neighbor, tile.id); has_drape {
							above, above_coords, draped = texture, texture_coords, true
						}
					}
				}
				if !draped {
					if made_draw {
						objects_mesh_destroy(draw)
					}
					entry.value^ = nil
					continue
				}
				drape_coords = coords
				if !made_draw {
					entry.value^ = mesh_objects(
						context_,
						shader,
						color_mode,
						&self.meshes[surface_mesh],
						cull_face_mode,
					)
					draw, _ = &entry.value.?
				}
				if objects := draw_context_mesh(context_, draw); objects != nil {
					draw_objects_set_shader_define(objects, TERRAIN_SHADOWS, stack_shadow)
					draw_objects_set_shader_define(objects, TERRAIN_LIGHTING, stack_lighting)
					draw_objects_set_texture(objects, DRAPE_SLOT, drape)
					draw_objects_set_texture(objects, SHADOW_MAP_SLOT, shadow_map if stack_shadow else nil)
					if composites {
						draw_objects_set_texture(objects, DRAPE_BELOW_SLOT, below)
						draw_objects_set_texture(objects, DRAPE_ABOVE_SLOT, above)
					}
				}
			}
			if objects := draw_context_mesh(context_, draw); objects != nil {
				draw_objects_set_texture(objects, GROUND_DEM_SLOT, dem_texture)
			}
			// Nearest the center first: one draw of each tile.
			frame_draw := DRAW_DEFAULT
			frame_draw.order = i64(index)
			frame_draw.depth = Depth_Volume {
				mask = .Read_Write,
			}
			receiver := shadow_tile if stack_shadow else Shadow_Tile_Receiver{}
			drawable := Terrain_Drawable_UBO {
				dem_coords   = dem_coords,
				drape_coords = drape_coords,
				dem_scale    = dem_scale,
				shadow_flat  = receiver.flat,
				shadow_globe = receiver.globe,
			}
			if is_shadow {
				caster, cascades := frame_shadow_bounded_caster(
					shadow,
					unwrapped,
					TILE_TRANSFORM_NONE,
					{},
					i16(mln_style.EXTENT),
				)
				if cascades != {} {
					group_push_at(
						&set_draws.frame,
						draw,
						tile.id,
						&caster,
						frame_draw,
						{&terrain_drawable_ubo_block},
						drawable,
					)
					group_cast_into(&set_draws.frame, cascades)
				}
				continue
			}
			clear(&tile_block)
			if is_stack && stack_shadings[stack] != nil {
				surface_shading_write_tile_block(
					stack_shadings[stack],
					tile.id.canonical,
					below_coords,
					above_coords,
					&tile_block,
				)
			}
			if len(tile_block) == 0 {
				group_push_at(
					&set_draws.frame,
					draw,
					tile.id,
					&projection,
					frame_draw,
					{&terrain_drawable_ubo_block},
					drawable,
				)
			} else {
				err := group_push_at_raw(
					&set_draws.frame,
					draw,
					tile.id,
					&projection,
					frame_draw,
					{mem.ptr_to_bytes(&drawable), tile_block[:]},
				)
				if err != nil {
					draw_context_fail(
						context_,
						style_error_message("Pushing a custom terrain surface draw failed", err),
					)
				}
			}
		}
	}
	props := surface.props
	projection_transition := f32(camera_view_projection_transition(view))
	finished := sets(self.stacks[:], &self.depth, &self.ground, &self.shadow)
	for set, set_draws in sets_next(&finished) {
		frame := &set_draws.frame
		stack, is_stack := set_stack(set)
		surface_ubo: Terrain_Surface_UBO
		if is_stack {
			surface_ubo = terrain_surface_ubo_for_frame(
				&props,
				&ground_light,
				drape_stacks_lighting_mix(lights, stack),
				projection_transition,
				shadow,
			)
		} else {
			surface_ubo = terrain_surface_ubo_make(&props)
		}
		group_block(frame, &terrain_surface_ubo_block, &surface_ubo)
		if is_stack && stack_shadings[stack] != nil {
			if layout, bytes_, has_block := surface_shading_uniform_block(stack_shadings[stack]); has_block {
				if err := group_block_raw(frame, layout, bytes_); err != nil {
					draw_context_fail(
						context_,
						style_error_message("Binding a custom terrain surface block failed", err),
					)
				}
			}
		}
		if _, is_shadow := set.(Set_Shadow); is_shadow {
			group_project_cascades(frame, shadow.fit.cascades)
		}
		group_finish(frame, gpu, context_, nil, {})
	}
}

// Drops the draws' meshes of tiles that left the cover, with their bindings.
@(private)
terrain_draws_clear_offscreen :: proc(self: ^Terrain_Draws) {
	it := sets(self.stacks[:], &self.depth, &self.ground, &self.shadow)
	for _, stack in sets_next(&it) {
		tile_map_clear_offscreen(&stack.tiles, self.allocator)
		group_sweep_bindings(&stack.frame)
	}
}

// The surface's shader and the ground depth's in `view`'s projection,
// made on `gpu` in `context_` the first time, keys of the caller's to drop
// with `mln_gfx.shader_key_destroy`; false where the backend
// failed to make either, logged when it starts failing. The context
// keeps what it made and what the backend refused
// (`draw_context_shader`), so asking again costs no build.
@(private)
terrain_draws_shaders :: proc(
	self: ^Terrain_Draws,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	view: ^View,
	shadows, lighting: bool,
) -> (
	shaders: [2]mln_gfx.Shader_Key,
	ok: bool,
) {
	projection := variant(view)
	shaders = {
		draw_context_shader_key(context_, &programs_terrain, {}, projection),
		draw_context_shader_key(context_, &programs_terrain_depth, {}, projection),
	}
	err: mln_gfx.Gpu_Error
	for &shader in shaders {
		_, err = draw_context_shader(context_, gpu, &shader)
		if err != nil {
			break
		}
	}
	if err == nil && (shadows || lighting) {
		active := mln_gfx.shader_key_clone(&shaders[0])
		defer mln_gfx.shader_key_destroy(&active)
		if shadows {
			active = mln_gfx.shader_key_with_define(active, TERRAIN_SHADOWS)
		}
		if lighting {
			active = mln_gfx.shader_key_with_define(active, TERRAIN_LIGHTING)
		}
		_, err = draw_context_shader(context_, gpu, &active)
	}
	if err != nil {
		if !self.failed {
			support.log_event(
				.Warn,
				LOG_TARGET_RENDER,
				"Terrain draws nothing on this backend",
				{"error", gpu_error_text(err)},
			)
		}
		self.failed = true
		support.destroy_all(shaders[:], mln_gfx.shader_key_destroy)
		return {}, false
	}
	self.failed = false
	return shaders, true
}

// Uploads the meshes of the frame's draws.
@(private)
terrain_draws_upload :: proc(self: ^Terrain_Draws, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	each := sets(self.stacks[:], &self.depth, &self.ground, &self.shadow)
	for _, draws in sets_next(&each) {
		group_upload(&draws.frame, gpu, context_, nil)
	}
}

// Draws the frame's draws of `stack` into the open pass of `gpu`, the
// context's.
@(private)
terrain_draws_render :: proc(self: ^Terrain_Draws, stack: int, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	if stack < len(self.stacks) {
		group_render(&self.stacks[stack].frame, gpu, parameters)
	}
}

// The draws into the shadow map, nil where the frame has none. Borrowed: valid
// until the next update.
@(private, require_results)
terrain_draws_shadow_group :: proc(self: ^Terrain_Draws) -> ^Group {
	shadow, ok := &self.shadow.?
	return &shadow.frame if ok else nil
}

// Whether the frame's draws draw the ground's depth.
@(private, require_results)
terrain_draws_draws_ground :: proc(self: ^Terrain_Draws) -> bool {
	return self.ground != nil
}

// Draws the frame's draws of the surface's depth, if it made them, into
// the open pass of `gpu`, the context's: the frame's pass, before its
// layers.
@(private)
terrain_draws_render_depth :: proc(self: ^Terrain_Draws, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	if draws, ok := &self.depth.?; ok {
		group_render(&draws.frame, gpu, parameters)
	}
}

// Draws the frame's draws of the ground's depth, if it made them, into
// the open pass of `gpu`, the context's: the ground's pass.
@(private)
terrain_draws_render_ground :: proc(self: ^Terrain_Draws, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	if draws, ok := &self.ground.?; ok {
		group_render(&draws.frame, gpu, parameters)
	}
}

// How a stack takes part in the surface's draws. The zero value is standalone.
@(private)
Stack_Role :: union #no_nil {
	// It has draws of its own.
	Stack_Role_Standalone,
	// Its custom shading composites the drapes of its neighbors in its draws.
	Stack_Role_Composite,
	// A neighbor composites its drapes, so it has no draws.
	Stack_Role_Absorbed,
}

@(private)
Stack_Role_Standalone :: struct {}

// The stacks that it absorbs under and over it, if any.
@(private)
Stack_Role_Composite :: struct {
	below: Maybe(int),
	above: Maybe(int),
}

@(private)
Stack_Role_Absorbed :: struct {}

// The role of each stack: one whose shading can composite its neighbors
// (`surface_shading_composites_neighbors`) absorbs the plain stacks next to it that
// no other layer draws between, and that the surface lights alike. `shadings` has
// each stack's custom shading, or nil. Returns temp memory.
@(private, require_results)
stack_roles :: proc(shadings: []^Surface_Shading, lights: ^Drape_Stacks) -> []Stack_Role {
	// Makes `other` absorbed by `stack` if that can be.
	absorb :: proc(
		shadings: []^Surface_Shading,
		lights: ^Drape_Stacks,
		roles: []Stack_Role,
		stack, other: int,
	) -> Maybe(int) {
		if other < 0 ||
		   other >= len(shadings) ||
		   shadings[other] != nil ||
		   roles[other] != Stack_Role(Stack_Role_Standalone{}) ||
		   drape_stacks_lights_before_blending(lights, other) ||
		   !drape_stacks_same_run(lights, stack, other) ||
		   transmute(u32)drape_stacks_lighting_mix(lights, stack) !=
			   transmute(u32)drape_stacks_lighting_mix(lights, other) {
			return nil
		}
		roles[other] = Stack_Role_Absorbed{}
		return other
	}
	roles := make([]Stack_Role, len(shadings), context.temp_allocator)
	for shading, stack in shadings {
		if shading == nil || !surface_shading_composites_neighbors(shading) {
			continue
		}
		roles[stack] = Stack_Role_Composite {
			below = absorb(shadings, lights, roles, stack, stack - 1),
			above = absorb(shadings, lights, roles, stack, stack + 1),
		}
	}
	return roles
}

// A set of the terrain's draws.
@(private = "file")
Set :: union #no_nil {
	// The surface of the stack of draped layers at this index.
	int,
	Set_Depth,
	Set_Ground,
	Set_Shadow,
}

// The surface's depth, in the frame's pass.
@(private = "file")
Set_Depth :: struct {}

// The ground's depth, in its own pass.
@(private = "file")
Set_Ground :: struct {}

// The surface without skirts, in the shadow map.
@(private = "file")
Set_Shadow :: struct {}

// The stack, for a stack's set.
@(private = "file", require_results)
set_stack :: proc(self: Set) -> (stack: int, ok: bool) {
	return self.(int)
}

// The cursor of `sets`. Borrows the sets.
@(private = "file")
Sets_Iter :: struct {
	stacks: []Stack_Draws, // Borrowed: valid while the draws keep their sets.
	depth:  ^Maybe(Stack_Draws), // Borrowed: valid while the draws keep their sets.
	ground: ^Maybe(Stack_Draws), // Borrowed: valid while the draws keep their sets.
	shadow: ^Maybe(Stack_Draws), // Borrowed: valid while the draws keep their sets.
	// The next set: of `stacks`, then `len(stacks)` for `depth` and the ones
	// after it for `ground` and `shadow`.
	index:  int,
}

// The sets of draws: each of `stacks`, then `depth`, `ground` and `shadow` where
// the frame has them. Loop with `for set, draws in sets_next(&it)`.
@(private = "file", require_results)
sets :: proc(stacks: []Stack_Draws, depth, ground, shadow: ^Maybe(Stack_Draws)) -> Sets_Iter {
	return {stacks = stacks, depth = depth, ground = ground, shadow = shadow}
}

@(private = "file")
sets_next :: proc(it: ^Sets_Iter) -> (set: Set, draws: ^Stack_Draws, ok: bool) {
	if it.index < len(it.stacks) {
		set, draws = it.index, &it.stacks[it.index]
		it.index += 1
		return set, draws, true
	}
	if it.index == len(it.stacks) {
		it.index += 1
		if depth, drawn := &it.depth.?; drawn {
			return Set_Depth{}, depth, true
		}
	}
	if it.index == len(it.stacks) + 1 {
		it.index += 1
		if ground, drawn := &it.ground.?; drawn {
			return Set_Ground{}, ground, true
		}
	}
	if it.index == len(it.stacks) + 2 {
		it.index += 1
		if shadow, drawn := &it.shadow.?; drawn {
			return Set_Shadow{}, shadow, true
		}
	}
	return {}, nil, false
}

// Reciprocal horizontal meters per DEM texel along the grid axes at the
// tile's north and south edges: `{inv_mx_n, inv_my_n, inv_mx_s, inv_my_s}`.
@(private = "file", require_results)
dem_texel_scale :: proc(
	tile: mln_style.Canonical_Tile_ID,
	dem_z: u8,
	dim: u32,
	world: ^mln_style.World_Mapping,
) -> [4]f32 {
	tiles := support.powi(f64(2.0), i32(tile.z))
	x := (f64(tile.x) + 0.5) / tiles
	y_n := f64(tile.y) / tiles
	y_s := (f64(tile.y) + 1.0) / tiles
	y_c := (f64(tile.y) + 0.5) / tiles
	unavailable := mln_style.Local_Ground_Frame(mln_style.Local_Ground_Frame_Unavailable{})
	frames := [3]mln_style.Local_Ground_Frame{unavailable, unavailable, unavailable}
	mln_style.world_mapping_local_ground_frames(world, {{x, y_n}, {x, y_s}, {x, y_c}}, frames[:])
	dem_texels_per_world := f64(dim) * support.powi(f64(2.0), i32(dem_z))
	inv_m :: proc(frame: mln_style.Local_Ground_Frame, dem_texels_per_world: f64) -> (scale: [2]f32, ok: bool) {
		metric := mln_style.local_ground_frame_metric_frame(frame) or_return
		units := mln_style.ground_frame_grid_units_per_meter(metric) or_return
		scale = ([2]f32)(units * dem_texels_per_world)
		return scale, support.is_finite(scale.x) && support.is_finite(scale.y)
	}
	center, has_center := inv_m(frames[2], dem_texels_per_world)
	if !has_center {
		center = {}
	}
	north, has_north := inv_m(frames[0], dem_texels_per_world)
	if !has_north {
		north = center
	}
	south, has_south := inv_m(frames[1], dem_texels_per_world)
	if !has_south {
		south = center
	}
	return {north.x, north.y, south.x, south.y}
}

// The variant of the surface's shader in `view`: the globe's while it
// draws the globe, through its handover to Mercator too.
@(private = "file", require_results)
variant :: proc(view: ^View) -> mln_gfx.Projection_Variant {
	return .Globe if view_is_globe(view) else .Mercator
}

// Whether the grid of `tile` in `view` closes the north and the south
// pole: on the globe, for a tile of the first or the last row.
@(private = "file", require_results)
poles :: proc(view: ^View, tile: mln_style.Canonical_Tile_ID) -> [2]bool {
	last := (u32(1) << tile.z) - 1
	return {view_is_globe(view) && tile.y == 0, view_is_globe(view) && tile.y == last}
}

// The index in `meshes` of the grid with `skirts` and the caps of `poles`,
// made in the stores of `context_` the first time.
@(private = "file", require_results)
mesh :: proc(meshes: ^[dynamic]Shared_Mesh, context_: ^Draw_Context, skirts: bool, poles: [2]bool) -> int {
	for made, index in meshes {
		if made.skirts == skirts && made.poles == poles {
			return index
		}
	}
	made := terrain_mesh_make(skirts, poles, context_.allocator)
	vertex_count, index_count := len(made.vertices), len(made.indices)
	append(
		meshes,
		Shared_Mesh {
			skirts = skirts,
			poles = poles,
			vertex_count = vertex_count,
			vertices = draw_context_add_vertices(context_, made.vertices),
			index_count = index_count,
			indexes = draw_context_add_indexes(context_, indexes_make(made.indices)),
		},
	)
	return len(meshes) - 1
}

// The mesh of a tile's draw of the grid `mesh` with `shader`, in
// `color_mode`, culling as `cull_face_mode` says. The handle is the caller's:
// free it with `objects_mesh_destroy`.
@(private = "file", require_results)
mesh_objects :: proc(
	context_: ^Draw_Context,
	shader: ^mln_gfx.Shader_Key,
	color_mode: mln_gfx.Color_Mode,
	mesh: ^Shared_Mesh,
	cull_face_mode: mln_gfx.Cull_Face_Mode,
) -> Objects_Mesh {
	vertices := vertex_attribute_array_make(context_.allocator)
	vertex_attribute_array_set(
		&vertices,
		"pos",
		shared_attribute_make(vertex_buffer_clone(&mesh.vertices), .Short4, 0, size_of(Terrain_Vertex)),
	)
	geometry := Draw_Geometry {
		vertices     = vertices,
		vertex_count = mesh.vertex_count,
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		indexes      = store_shared_clone(&mesh.indexes),
		ranges       = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(mesh.index_count)}, context_.allocator),
	}
	return objects_mesh_make(context_, mln_gfx.shader_key_clone(shader), color_mode, cull_face_mode, geometry, {})
}
