package mln_engine

import "core:math/linalg"
import "core:slice"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import glam "mln:third_party/glam"

// Engine ground-shadow pass for flat Mercator and globe surfaces (when terrain
// is not active; terrain samples the shadow map directly in
// `programs_terrain` under `SHADOWS`).

// Half the globe depth setback (`8` steps of a 24-bit depth buffer): sits strictly behind zero-height roofs (`0` setback) so roofs win
// the depth test without double darkening, and strictly in front of
// `Globe_Depth_Pass` (`16` steps) so the ground shadow passes depth against the
// globe depth pass.
@(private = "file")
GROUND_DEPTH_SETBACK :: 0.5 * SCENE_DEPTH_SETBACK

// What a globe tile's ground mesh depends on: zoom and pole adjacency.
@(private = "file")
Mesh_Key :: Depth_Pass_Mesh_Key

// Draws shadows onto flat Mercator and globe ground surfaces in the
// translucent pass below the lowest unrouted 3D layer.
//
// Made by `ground_shadow_pass_default`; free it with
// `ground_shadow_pass_destroy`.
@(private)
Ground_Shadow_Pass :: struct {
	meshes:       Ground_Meshes, // Owned.
	frame:        Group, // Owned.
	// Apply the shared multiplier before this layer.
	before_layer: int,
}

@(private)
Ground_Meshes :: struct {
	// Texture key currently bound to cached meshes; rebuilt if the shadow map
	// texture is reallocated.
	texture_key:  Maybe(Texture_Key),
	// Single unit quad covering `[0, EXTENT]^2` for flat Mercator ground.
	flat_mesh:    Maybe(Objects_Mesh), // Owned.
	// Cached globe tile meshes keyed by `(zoom, touches_north, touches_south)`.
	globe_meshes: mln_style.Sorted_Map(Mesh_Key, Evict_Meshes_Mesh(Objects_Mesh)), // Owned.
	frames:       u64,
}

// No meshes and no draws. Returns memory from `allocator`; free it with
// `ground_shadow_pass_destroy`.
@(private, require_results)
ground_shadow_pass_default :: proc(allocator := context.allocator) -> Ground_Shadow_Pass {
	return {
		meshes = {
			globe_meshes = mln_style.sorted_map_make(
				Mesh_Key,
				Evict_Meshes_Mesh(Objects_Mesh),
				nil,
				proc(mesh: ^Evict_Meshes_Mesh(Objects_Mesh)) {objects_mesh_destroy(&mesh.mesh)},
				depth_pass_mesh_key_cmp,
				allocator,
			),
		},
		frame = group_default(allocator),
	}
}

@(private)
ground_shadow_pass_destroy :: proc(self: ^Ground_Shadow_Pass) {
	ground_meshes_clear(&self.meshes)
	mln_style.sorted_map_destroy(&self.meshes.globe_meshes)
	group_destroy(&self.frame)
	self^ = {}
}

// Updates the ground-shadow draws for the current frame.
//
// Releases cached meshes and clears draws when the frame has no shadow, when
// terrain is active (terrain samples the shadow map directly), or when
// ground darkening is effectively zero, so the shadow map texture is not
// retained while inactive.
@(private)
ground_shadow_pass_update :: proc(
	self: ^Ground_Shadow_Pass,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	update_parameters: ^Update_Parameters,
	background_mix: Maybe(f32),
	layers: []^Render_Layer,
	globe_cover: []Overscaled_Tile_ID,
) {
	shadow := parameters.shadow
	volume := -1 // None.
	raised := false
	if shadow != nil && !parameters.terrain && shadow.fit.params.ground_darkening > 1e-5 {
		for layer, index in layers {
			if render_layer_is_routed(layer) || !render_layer_is_renderable(layer) {
				continue
			}
			ends := false
			switch render_layer_geometry(layer) {
			case .Volume:
				ends = true
			case .Planar:
				ends = render_layer_casts_shadow(layer)
			case .Raised:
				raised = true
			}
			if ends {
				volume = index
				break
			}
		}
		// A raised receiver ends shared darkening but ground layers
		// above it can still receive shadows until the first volume.
		if volume < 0 && raised {
			volume = len(layers)
		}
	}
	if volume < 0 {
		if self.meshes.texture_key != nil {
			for layer in layers {
				group_drop_ground_shadow(render_layer_main_group(layer))
			}
		}
		ground_shadow_pass_clear(self)
		return
	}

	context_, transform := parameters.context_, parameters.transform_params
	light := parameters.light
	Darkening :: struct {
		ground: Ground_Light,
		shadow: ^Frame_Shadow,
	}
	darkens := Darkening{ground_light_of(light, &transform.view), shadow}
	darkening :: proc(self: ^Darkening, mix: f32) -> [3]f32 {
		params := &self.shadow.fit.params
		return ground_light_shadow_darkening_rgb(&self.ground, params.intensity, params.ground_darkening, mix)
	}
	props :: proc(shadow: ^Frame_Shadow, rgb: [3]f32) -> Ground_Shadow_Props_UBO {
		receiver := &shadow.fit.frame_receiver
		return {
			shadow_params = {rgb.r, rgb.g, rgb.b, shadow.fit.params.depth_bias},
			shadow_filter = {shadow.fit.params.penumbra, 0.0, 0.0, 0.0},
			shadow_flat_z = receiver.flat_z,
			shadow_globe_row0 = receiver.globe_rows[0],
			shadow_globe_row1 = receiver.globe_rows[1],
			shadow_globe_row2 = receiver.globe_rows[2],
		}
	}

	// One multiply covers the bottom layers while their shadow colors
	// agree. Once they differ, shadow each new source before blending:
	// multiplying the accumulated color would also darken the backdrop.
	// It would darken raised lines too, which take their own shadows.
	shared: Maybe([3]f32)
	if mix, ok := background_mix.?; ok {
		shared = darkening(&darkens, mix)
	}
	groups := make([dynamic]^Group, 0, 4, context.temp_allocator)
	self.before_layer = volume
	for layer, index in layers {
		receiver := index < volume && render_layer_is_renderable(layer) && !render_layer_is_routed(layer)
		group := render_layer_main_group(layer)
		if receiver && render_layer_geometry(layer) == .Raised && group_draws(group) {
			self.before_layer = min(self.before_layer, index)
		} else if receiver && group_draws(group) {
			rgb := darkening(&darkens, render_layer_resolved_lighting_mix(layer, light))
			base, has_base := shared.?
			if !has_base {
				shared, base = rgb, rgb
			}
			difference := linalg.abs(base - rgb)
			if index >= self.before_layer || difference.r > 1e-6 || difference.g > 1e-6 || difference.b > 1e-6 {
				self.before_layer = min(self.before_layer, index)
				ground_shadow := group_with_ground_shadow(group)
				block := props(shadow, rgb)
				group_block(ground_shadow, &ground_shadow_props_ubo_block, &block)
				append(&groups, ground_shadow)
				continue
			}
		}
		group_drop_ground_shadow(group)
	}
	block := props(shadow, shared.? or_else shadow.fit.params.ground_darkening)
	group_block(&self.frame, &ground_shadow_props_ubo_block, &block)

	append(&groups, &self.frame)
	key := shadow.map_.holder.key
	if texture_key, ok := self.meshes.texture_key.?; !ok || texture_key != key {
		ground_meshes_clear(&self.meshes)
		self.meshes.texture_key = key
	}

	if view_is_globe(&transform.view) {
		ground_meshes_push_globe_draws(
			&self.meshes,
			context_,
			transform,
			update_parameters,
			shadow,
			globe_cover,
			groups[:],
		)
	} else {
		ground_meshes_push_flat_draw(&self.meshes, context_, transform, shadow, groups[:])
	}
	for group in groups {
		group_finish(group, gpu, context_, nil, nil)
	}
}

// Releases cached meshes (and their references to the shadow map texture)
// and clears the frame's draws.
@(private)
ground_shadow_pass_clear :: proc(self: ^Ground_Shadow_Pass) {
	group_clear(&self.frame)
	ground_meshes_clear(&self.meshes)
}

// Drops the meshes, and keeps no texture key.
@(private = "file")
ground_meshes_clear :: proc(self: ^Ground_Meshes) {
	if mesh, ok := &self.flat_mesh.?; ok {
		objects_mesh_destroy(mesh)
	}
	self.flat_mesh = nil
	mln_style.sorted_map_clear(&self.globe_meshes)
	self.texture_key = nil
	self.frames = 0
}

@(private = "file")
ground_meshes_push_flat_draw :: proc(
	self: ^Ground_Meshes,
	context_: ^Draw_Context,
	transform: ^Transform_Parameters,
	shadow: ^Frame_Shadow,
	groups: []^Group,
) {
	if self.flat_mesh == nil {
		self.flat_mesh = flat_ground_mesh(context_, &shadow.map_)
	}
	mesh, _ := &self.flat_mesh.?
	fit := &shadow.fit
	min_xy, max_xy := fit.flat_ground_bounds.min, fit.flat_ground_bounds.max
	side := (max_xy - min_xy) / f64(mln_style.EXTENT)
	quad_to_world := glam.d_mat4_from_cols(
		{side.x, 0.0, 0.0, 0.0},
		{0.0, side.y, 0.0, 0.0},
		{0.0, 0.0, 1.0, 0.0},
		{min_xy.x, min_xy.y, 0.0, 1.0},
	)
	cam_matrix := glam.d_mat4_mul_mat4(transform.near_clipped_proj_matrix, quad_to_world)
	adjust_clip_depth(&cam_matrix, GROUND_DEPTH_SETBACK, context_.caps.clip_depth == .Negative_One_To_One)
	matrix_ := glam.mat4_to_cols_array(glam.d_mat4_as_mat4(cam_matrix))
	projection := mln_gfx.Projection_UBO {
		matrix_         = matrix_,
		fallback_matrix = matrix_,
	}

	drawable := Ground_Shadow_Drawable_UBO {
		shadow_flat = shadow_fit_flat_tile_for_world_matrix(fit, &quad_to_world),
	}
	draw := Draw {
		order = objects_mesh_seq(mesh),
		depth = Depth_Volume{mask = .Read_Only},
		clip = false,
	}
	tile := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	for group in groups {
		group_push_at(group, mesh, tile, &projection, draw, {&ground_shadow_drawable_ubo_block}, drawable)
	}
}

@(private = "file")
ground_meshes_push_globe_draws :: proc(
	self: ^Ground_Meshes,
	context_: ^Draw_Context,
	transform: ^Transform_Parameters,
	update_parameters: ^Update_Parameters,
	shadow: ^Frame_Shadow,
	globe_cover: []Overscaled_Tile_ID,
	groups: []^Group,
) {
	map_ := &shadow.map_
	view := &transform.view
	shader := draw_context_shader_key(context_, &programs_ground_shadow, {}, .Globe)
	defer mln_gfx.shader_key_destroy(&shader)
	self.frames += 1
	frame_no := self.frames

	owned_cover: []Overscaled_Tile_ID
	defer delete(owned_cover, context.allocator)
	cover := globe_cover
	if len(globe_cover) == 0 {
		owned_cover = globe_ground_cover(view, update_parameters)
		cover = owned_cover
	}

	for tile_id in cover {
		canonical := tile_id.canonical
		last_row := (u32(1) << (canonical.z & 31)) - 1
		mesh_key := Mesh_Key{canonical.z, canonical.y == 0, canonical.y == last_row}
		mesh, found := mln_style.sorted_map_get(&self.globe_meshes, mesh_key)
		if !found {
			mln_style.sorted_map_insert(
				&self.globe_meshes,
				mesh_key,
				Evict_Meshes_Mesh(Objects_Mesh){globe_ground_mesh(context_, &shader, canonical, map_), frame_no},
			)
			mesh, _ = mln_style.sorted_map_get(&self.globe_meshes, mesh_key)
		}
		mesh.last_drawn = frame_no

		projection_ubo := globe_ground_projection(
			view,
			&transform.near_clipped_proj_matrix,
			tile_id,
			GROUND_DEPTH_SETBACK,
		)
		tile_rx := frame_shadow_tile_receiver(shadow, overscaled_tile_id_to_unwrapped(tile_id), TILE_TRANSFORM_NONE)
		drawable := Ground_Shadow_Drawable_UBO {
			shadow_flat  = tile_rx.flat,
			shadow_globe = tile_rx.globe,
		}
		draw := Draw {
			order = objects_mesh_seq(&mesh.mesh),
			depth = Depth_Volume{mask = .Read_Only},
			// Clip with volume stencil so adjacent globe tiles never darken seams twice.
			clip = true,
		}
		for group in groups {
			group_push_at(
				group,
				&mesh.mesh,
				tile_id,
				&projection_ubo,
				draw,
				{&ground_shadow_drawable_ubo_block},
				drawable,
			)
		}
	}

	evict_meshes(&self.globe_meshes, frame_no)
}

// Whether the pass has draws for the current frame.
@(private, require_results)
ground_shadow_pass_is_active :: proc(self: ^Ground_Shadow_Pass) -> bool {
	return group_draws(&self.frame)
}

// Prepares pipelines for the ground-shadow draws. The caller owns the jobs
// that this appends to `jobs`.
@(private)
ground_shadow_pass_prepare_pipelines :: proc(
	self: ^Ground_Shadow_Pass,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	layer_composite: ^Layer_Composite,
	targets: mln_gfx.Target_Formats,
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) {
	group_prepare_pipelines(&self.frame, gpu, context_, layer_composite, targets, false, jobs)
}

// Uploads meshes and per-draw projections for the current frame.
@(private)
ground_shadow_pass_upload :: proc(self: ^Ground_Shadow_Pass, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	group_upload(&self.frame, gpu, context_, nil)
}

// Renders the ground shadow pass into the currently open translucent pass.
@(private)
ground_shadow_pass_render :: proc(self: ^Ground_Shadow_Pass, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	group_render(&self.frame, gpu, parameters)
}

// Multiplicative RGB darkening preserving destination alpha (`dst.rgb *= src.rgb`).
@(private = "file")
MULTIPLY_COLOR_MODE :: mln_gfx.Color_Mode {
	blend_function = mln_gfx.Blend_Function_Add{src_factor = .Zero, dst_factor = .Src_Color},
	mask = {r = true, g = true, b = true, a = false},
}

// The textures of a ground-shadow mesh, with a handle of their own to `map_`.
// The caller owns them.
@(private = "file")
shadow_textures :: proc(map_: ^Texture) -> Textures {
	textures: Textures
	// Always there: `programs_ground_shadow` names the texture.
	slot, _ := mln_gfx.program_texture_slot(&programs_ground_shadow, "shadow_map")
	textures[slot] = store_shared_clone(map_)
	return textures
}

// The caller owns the handle: free it with `objects_mesh_destroy`.
@(private = "file")
flat_ground_mesh :: proc(context_: ^Draw_Context, map_: ^Texture) -> Objects_Mesh {
	shader := draw_context_shader_key(context_, &programs_ground_shadow, {}, .Mercator)
	e := i16(mln_style.EXTENT)
	vertices := [4][2]i16{{0, 0}, {e, 0}, {e, e}, {0, e}}
	allocator := context_.allocator
	indices := slice.clone_to_dynamic([]u16{0, 1, 2, 0, 2, 3}, allocator)
	geometry := Draw_Geometry {
		vertices     = raw_vertices(
			"pos",
			slice.clone_to_dynamic(slice.reinterpret([]u8, vertices[:]), allocator),
			len(vertices),
			.Short2,
			allocator,
		),
		vertex_count = len(vertices),
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		ranges       = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(len(indices))}, allocator),
		indexes      = indexes_make(indices),
	}
	return objects_mesh_make(
		context_,
		shader,
		MULTIPLY_COLOR_MODE,
		mln_gfx.CULL_FACE_MODE_DISABLED,
		geometry,
		shadow_textures(map_),
	)
}

// The caller owns the handle: free it with `objects_mesh_destroy`.
@(private = "file")
globe_ground_mesh :: proc(
	context_: ^Draw_Context,
	shader: ^mln_gfx.Shader_Key,
	canonical: mln_style.Canonical_Tile_ID,
	map_: ^Texture,
) -> Objects_Mesh {
	return objects_mesh_make(
		context_,
		mln_gfx.shader_key_clone(shader),
		MULTIPLY_COLOR_MODE,
		mln_gfx.CULL_FACE_MODE_BACK_CCW,
		globe_ground_geometry(canonical, context_.allocator),
		shadow_textures(map_),
	)
}
