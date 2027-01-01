package mln_builtins

@(require) import "base:runtime" // feature: layer-background
@(require) import "core:math/linalg" // feature: layer-background
@(require) import "core:slice" // feature: layer-background
@(require) import mln_engine "mln:engine" // feature: layer-background
@(require) import mln_gfx "mln:gfx" // feature: layer-background
@(require) import mln_style "mln:style" // feature: layer-background
@(require) import "mln:support" // feature: layer-background

when FEATURE_LAYER_BACKGROUND {
	// The slot of the pattern program's `image`.
	// `port__layers__background__layer__const_asserts` checks it against the
	// program.
	@(private)
	BACKGROUND_PATTERN_IMAGE_SLOT :: mln_gfx.Texture_Slot(0)

	// What the layer keeps of a tile: its mesh, and the passes it was built
	// for and whether with a pattern. Free it with `background_tile_destroy`.
	@(private)
	Background_Tile :: struct {
		mesh:      mln_engine.Objects_Mesh, // Owned.
		built_for: Background_Tile_Built_For,
	}

	// What `render_background_layer_built_for` returned when a tile was built.
	@(private)
	Background_Tile_Built_For :: struct {
		passes:      mln_engine.Passes,
		has_pattern: bool,
	}

	@(private)
	background_tile_destroy :: proc(self: ^Background_Tile) {
		mln_engine.objects_mesh_destroy(&self.mesh)
		self^ = {}
	}

	// The active `background-pattern` crossfade pair leased from the shared atlas.
	// Free it with `background_patterns_destroy`.
	@(private = "file")
	Background_Patterns :: struct {
		from:  ^mln_style.Style_Image, // Strong.
		to:    ^mln_style.Style_Image, // Strong.
		lease: mln_engine.Pattern_Lease, // Owned.
	}

	@(private = "file")
	background_patterns_destroy :: proc(self: ^Background_Patterns) {
		support.arc_release(self.from)
		support.arc_release(self.to)
		mln_engine.pattern_lease_destroy(&self.lease)
		self^ = {}
	}

	// Shared GPU buffers for a background tile: either the Mercator quad or a
	// globe grid for a `(granularity, is_north_pole, is_south_pole)` shape. Free
	// them with `tile_buffers_destroy`.
	@(private = "file")
	Tile_Buffers :: struct {
		vertices:     mln_engine.Vertex_Buffer, // Owned.
		vertex_count: int,
		indexes:      mln_engine.Index_Buffer, // Owned.
		range:        mln_engine.Draw_Range,
	}

	@(private = "file")
	tile_buffers_destroy :: proc(self: ^Tile_Buffers) {
		mln_engine.vertex_buffer_destroy(&self.vertices)
		mln_engine.store_shared_destroy(&self.indexes)
		self^ = {}
	}

	// The key of `Background_Geometry.globe_meshes`: a grid's granularity,
	// whether its tile is in the row at the north pole, and in that at the
	// south pole.
	@(private)
	Background_Geometry_Globe_Mesh :: struct {
		granularity:   u32,
		at_north_pole: bool,
		at_south_pole: bool,
	}

	// The order of `Background_Geometry.globe_meshes`.
	@(private = "file", require_results)
	background_geometry_globe_mesh_cmp :: proc(a, b: Background_Geometry_Globe_Mesh) -> slice.Ordering {
		if order := slice.cmp(a.granularity, b.granularity); order != .Equal {
			return order
		}
		if order := slice.cmp(int(a.at_north_pole), int(b.at_north_pole)); order != .Equal {
			return order
		}
		return slice.cmp(int(a.at_south_pole), int(b.at_south_pole))
	}

	// Cached tile buffers shared across background tiles.
	//
	// Make one with `background_geometry_default`; free it with
	// `background_geometry_destroy`.
	@(private)
	Background_Geometry :: struct {
		quad:         Maybe(Tile_Buffers), // Owned.
		globe_meshes: mln_style.Sorted_Map(Background_Geometry_Globe_Mesh, Tile_Buffers), // Owned.
	}

	// A geometry without buffers. Returns memory from `allocator`; free with
	// `background_geometry_destroy`.
	@(private, require_results)
	background_geometry_default :: proc(allocator := context.allocator) -> Background_Geometry {
		return {
			globe_meshes = mln_style.sorted_map_make(
				Background_Geometry_Globe_Mesh,
				Tile_Buffers,
				nil,
				tile_buffers_destroy,
				background_geometry_globe_mesh_cmp,
				allocator,
			),
		}
	}

	@(private)
	background_geometry_destroy :: proc(self: ^Background_Geometry) {
		if quad, ok := &self.quad.?; ok {
			tile_buffers_destroy(quad)
		}
		mln_style.sorted_map_destroy(&self.globe_meshes)
		self^ = {}
	}

	// The buffers of the tile `canonical` in the projection `variant`, made
	// through `res` the first time. Borrowed: valid until the geometry changes.
	@(private, require_results)
	background_geometry_get :: proc(
		self: ^Background_Geometry,
		res: ^mln_engine.Resources,
		canonical: mln_style.Canonical_Tile_ID,
		variant: mln_gfx.Projection_Variant,
	) -> ^Tile_Buffers {
		if variant == .Globe {
			granularity := mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.tile
			at_south_pole := canonical.z < 32 && canonical.y == (u32(1) << canonical.z) - 1
			key := Background_Geometry_Globe_Mesh {
				mln_style.subdivision_granularity_expression_granularity_for_zoom_level(granularity, canonical.z),
				canonical.y == 0,
				at_south_pole,
			}
			if made, ok := mln_style.sorted_map_get(&self.globe_meshes, key); ok {
				return made
			}
			// The background is not depth tested, so it needs no tile border.
			mesh := mln_engine.tile_mesh(canonical, false, granularity)
			defer mln_engine.tile_mesh_destroy(&mesh)
			indexes := slice.reinterpret([]u16, mesh.triangles[:])
			mln_style.sorted_map_insert(
				&self.globe_meshes,
				key,
				Tile_Buffers {
					vertex_count = len(mesh.vertices),
					vertices = mln_engine.resources_vertices(res, mesh.vertices[:]),
					indexes = mln_engine.resources_indexes(res, indexes),
					range = mln_engine.draw_range_indexes(len(indexes)),
				},
			)
			buffers, _ := mln_style.sorted_map_get(&self.globe_meshes, key)
			return buffers
		}
		if self.quad == nil {
			vertices := tile_vertices()
			defer delete(vertices, context.allocator)
			indexes := quad_triangle_indices()
			defer delete(indexes, context.allocator)
			self.quad = Tile_Buffers {
				vertex_count = len(vertices),
				vertices     = mln_engine.resources_vertices(res, vertices),
				indexes      = mln_engine.resources_indexes(res, indexes),
				range        = QUAD_RANGE,
			}
		}
		quad, _ := &self.quad.?
		return quad
	}

	// Lets go of the globe's grids in a frame of plain Mercator.
	@(private)
	background_geometry_prepare :: proc(self: ^Background_Geometry, projection: mln_gfx.Projection_Variant) {
		if projection == .Mercator {
			mln_style.sorted_map_clear(&self.globe_meshes)
		}
	}

	// Made by the `new` of its table, `render_background_layer_type`; free it
	// with `render_background_layer_destroy`.
	@(private)
	Render_Background_Layer :: struct {
		// The patterns of `background-pattern`, packed onto one shared atlas page.
		patterns: Maybe(Background_Patterns), // Owned.
		// Shared Mercator quad and cached globe grid buffers.
		geometry: Background_Geometry, // Owned.
	}

	@(private = "file")
	render_background_layer_destroy :: proc(self: ^Render_Background_Layer) {
		render_background_layer_drop_patterns(self)
		background_geometry_destroy(&self.geometry)
		self^ = {}
	}

	@(private = "file")
	render_background_layer_drop_patterns :: proc(self: ^Render_Background_Layer) {
		if patterns, ok := &self.patterns.?; ok {
			background_patterns_destroy(patterns)
		}
		self.patterns = nil
	}

	// The passes a tile's draw draws in with the layer's `values`, and
	// whether it draws a pattern: whenever `background-pattern` is set,
	// even to a name that no image has, which draws nothing.
	@(private = "file", require_results)
	render_background_layer_built_for :: proc(
		values: ^mln_engine.Layer_Values(mln_style.Background),
	) -> (
		render_passes: mln_engine.Passes,
		has_pattern: bool,
	) {
		layer := values.evaluated
		has_pattern = !mln_style.transitioning_value_is_undefined(&values.transitioning.background_pattern)
		return layer.render_passes, has_pattern
	}

	// The mesh of the draw of the tile `tile_id`, with `shader` and
	// `color_mode`, in the projection `variant`. Takes ownership of `shader`. Free
	// the mesh with `mln_engine.objects_mesh_destroy`.
	@(private = "file", require_results)
	render_background_layer_build_tile :: proc(
		geometry: ^Background_Geometry,
		res: ^mln_engine.Resources,
		tile_id: mln_engine.Overscaled_Tile_ID,
		shader: mln_gfx.Shader_Key,
		color_mode: mln_gfx.Color_Mode,
		variant: mln_gfx.Projection_Variant,
	) -> mln_engine.Objects_Mesh {
		buffers := background_geometry_get(geometry, res, tile_id.canonical, variant)
		vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
		append(&vertices, positions(&buffers.vertices))
		ranges := make([dynamic]mln_engine.Draw_Range, 0, 1)
		append(&ranges, buffers.range)
		return mln_engine.resources_mesh(
			res,
			{
				shader = shader,
				color_mode = color_mode,
				cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
				mode = mln_gfx.DRAW_MODE_TRIANGLES,
				vertices = vertices,
				vertex_count = buffers.vertex_count,
				indexes = mln_engine.store_shared_clone(&buffers.indexes),
				ranges = ranges,
			},
		)
	}

	// The block of the draw of `tile_id` (for a pattern layer; nil for
	// another), and its projection.
	@(private = "file", require_results)
	render_background_layer_uniforms :: proc(
		tile_id: mln_engine.Overscaled_Tile_ID,
		pattern: bool,
		frame: ^mln_engine.Layer_Frame,
	) -> (
		draw_ubo: Maybe(Background_Pattern_Drawable_UBO),
		projection: mln_gfx.Projection_UBO,
	) {
		unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile_id)
		projection = mln_engine.tile_projection_ubo(unwrapped, frame, mln_engine.TILE_TRANSFORM_NONE)
		if pattern {
			state := frame.view
			int_zoom := mln_engine.view_integer_zoom(state)
			pixel_coord_upper, pixel_coord_lower := pattern_pixel_coord(unwrapped, int_zoom)
			pix_to_tile := mln_engine.unwrapped_tile_id_pixels_to_tile_units(unwrapped, 1.0, f32(int_zoom))
			draw_ubo = Background_Pattern_Drawable_UBO {
				pixel_coord_upper    = pixel_coord_upper,
				pixel_coord_lower    = pixel_coord_lower,
				tile_units_to_pixels = 0.0 if pix_to_tile == 0.0 else 1.0 / pix_to_tile,
			}
		}
		return draw_ubo, projection
	}

	// The program of a layer with a pattern if `has_pattern`.
	@(private = "file", require_results)
	background_program :: proc(has_pattern: bool) -> ^mln_gfx.Program {
		return &programs_background_pattern if has_pattern else &programs_background
	}

	@(private = "file")
	render_background_layer_crossfades :: proc(values: ^mln_engine.Layer_Values(mln_style.Background)) -> bool {
		pattern := &values.transitioning.background_pattern
		return(
			!mln_style.transitioning_value_is_undefined(pattern) ||
			mln_style.transitioning_value_has_transition(pattern) \
		)
	}

	// Returns memory from `allocator`; free with `render_background_layer_destroy`.
	@(private = "file")
	render_background_layer_make :: proc(
		values: ^mln_engine.Layer_Values(mln_style.Background),
		allocator: runtime.Allocator,
	) -> Render_Background_Layer {
		return {geometry = background_geometry_default(allocator)}
	}

	// Keeps a tile's draw built for the passes and pattern the layer draws
	// in this frame.
	@(private = "file")
	render_background_layer_keeps :: proc(
		self: ^Render_Background_Layer,
		cx: ^mln_engine.Tile_Cx(mln_style.Background),
		tile: ^Background_Tile,
	) -> bool {
		render_passes, has_pattern := render_background_layer_built_for(cx.values)
		return tile.built_for == Background_Tile_Built_For{render_passes, has_pattern}
	}

	// The shader of the color, or of the pattern.
	@(private = "file")
	render_background_layer_shaders :: proc(
		self: ^Render_Background_Layer,
		cx: ^mln_engine.Shaders_Cx(mln_style.Background),
	) {
		_, has_pattern := render_background_layer_built_for(cx.values)
		key := mln_engine.resources_shader_key(&cx.res, background_program(has_pattern), {}, cx.projection)
		mln_engine.shaders_cx_add(cx, key)
	}

	// Pushes the frame's draws of the layer, one of each tile it picked:
	// the tiles that cover the view, or a drape's tile. It builds the mesh
	// of a tile it keeps none of.
	@(private = "file")
	render_background_layer_prepare :: proc(
		self: ^Render_Background_Layer,
		cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Background, Background_Tile),
		tiles: []mln_engine.Frame_Tile(mln_engine.No_Tiles),
		out: ^mln_engine.Draws,
	) {
		geometry := &self.geometry
		background_geometry_prepare(geometry, cx.base.projection_variant)
		draw_passes, has_pattern := render_background_layer_built_for(cx.values)
		built_for := Background_Tile_Built_For{draw_passes, has_pattern}
		layer := cx.values.evaluated
		evaluated := &layer.paint

		faded := mln_style.evaluated_faded(&evaluated.background_pattern)
		// Set where `has_pattern`: the places of the crossfade's images in the
		// atlas, and the atlas's texture and size.
		from, to: ^mln_engine.Image_Position
		texture: mln_engine.Texture
		defer mln_engine.store_shared_destroy(&texture)
		texsize: mln_style.Size
		if has_pattern {
			cached, ok := &self.patterns.?
			if !ok {
				// The pattern isn't valid: the layer draws nothing.
				return
			}
			from = mln_engine.pattern_lease_position(&cached.lease, faded.from.image_id)
			to = mln_engine.pattern_lease_position(&cached.lease, faded.to.image_id)
			has_texture: bool
			texture, has_texture = mln_engine.render_layer_prepare_cx_pattern_texture(cx, &cached.lease)
			if from == nil || to == nil || !has_texture {
				return
			}
			texsize = cached.lease.pixel_size
		}

		res := &cx.res
		variant := cx.base.projection_variant
		shader := mln_engine.resources_shader_key(res, background_program(has_pattern), {}, variant)
		defer mln_gfx.shader_key_destroy(&shader)

		translucent := draw_passes == {.Translucent}
		color_mode := mln_gfx.COLOR_MODE_ALPHA_BLENDED if translucent else mln_gfx.COLOR_MODE_UNBLENDED
		for tile_id in cx.picked {
			entry := mln_engine.tile_map_entry(cx.tiles, tile_id) or_continue
			if entry.value^ == nil {
				entry.value^ = Background_Tile {
					mesh      = render_background_layer_build_tile(
						geometry,
						res,
						tile_id,
						mln_gfx.shader_key_clone(&shader),
						color_mode,
						variant,
					),
					built_for = built_for,
				}
			}
			cached, _ := &entry.value.?
			if has_pattern {
				mln_engine.objects_mesh_set_texture(&cached.mesh, res, BACKGROUND_PATTERN_IMAGE_SLOT, &texture)
			}
			draw := mln_engine.DRAW_DEFAULT
			draw.order = mln_engine.objects_mesh_seq(&cached.mesh)
			draw.opaque = .Opaque in draw_passes
			draw.depth = mln_engine.Depth_Layer {
				sub_layer = .L0,
				mask      = .Read_Write,
			}
			group := &out.main
			draw_ubo, projection := render_background_layer_uniforms(tile_id, has_pattern, cx.frame)
			if block, ok := draw_ubo.?; ok {
				mln_engine.group_push_at(
					group,
					&cached.mesh,
					tile_id,
					&projection,
					draw,
					{&background_pattern_drawable_ubo_block},
					block,
				)
			} else {
				mln_engine.group_push_at(group, &cached.mesh, tile_id, &projection, draw)
			}
		}

		opacity := mln_style.evaluated_uniform(&evaluated.background_opacity)
		lighting_mix := layer_lighting_mix(cx.frame, mln_style.evaluated_uniform(&evaluated.background_lighting_mix))
		group := &out.main
		if has_pattern {
			crossfade := &layer.crossfade
			props := Background_Pattern_Props_UBO {
				pattern_tl_a   = ([2]f32)(mln_engine.image_position_tl(from)),
				pattern_br_a   = ([2]f32)(mln_engine.image_position_br(from)),
				pattern_tl_b   = ([2]f32)(mln_engine.image_position_tl(to)),
				pattern_br_b   = ([2]f32)(mln_engine.image_position_br(to)),
				pattern_size_a = mln_engine.image_position_display_size(from),
				pattern_size_b = mln_engine.image_position_display_size(to),
				scale_a        = crossfade.from_scale,
				scale_b        = crossfade.to_scale,
				mix            = crossfade.t,
				opacity        = opacity,
				texsize        = {f32(texsize.width), f32(texsize.height)},
				lighting_mix   = lighting_mix,
			}
			mln_engine.group_block(group, &background_pattern_props_ubo_block, &props)
		} else {
			props := Background_Props_UBO {
				color        = mln_style.color_to_premultiplied(
					mln_style.evaluated_uniform(&evaluated.background_color),
				),
				opacity      = opacity,
				lighting_mix = lighting_mix,
			}
			mln_engine.group_block(group, &background_props_ubo_block, &props)
		}
	}

	// Draws nothing where the layer is transparent, and in the opaque pass
	// too where it is opaque, for the layers below the frame's opaque pass
	// cutoff. Without a pattern and where it shows, it is one solid color.
	@(private = "file")
	render_background_layer_evaluate :: proc(
		self: ^Render_Background_Layer,
		cx: mln_engine.Evaluate_Cx(mln_style.Background),
	) -> mln_engine.Evaluation {
		evaluated := &cx.evaluated.paint
		opacity := mln_style.evaluated_uniform(&evaluated.background_opacity)
		color := mln_style.evaluated_uniform(&evaluated.background_color)
		pattern := !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.background_pattern)
		evaluation: mln_engine.Evaluation
		if opacity == 0.0 {
			evaluation = mln_engine.EVALUATION_NONE
		} else if pattern || opacity < 1.0 || color.a < 1.0 {
			evaluation = mln_engine.EVALUATION_TRANSLUCENT
		} else {
			evaluation = mln_engine.EVALUATION_OPAQUE
		}
		evaluation.solid = nil
		if !pattern && opacity > 0.0 {
			evaluation.solid = mln_style.color_mul(color, opacity)
		}
		evaluation.drapes_by_zoom = opacity > 0.0 && pattern
		evaluation.lighting_mix = draped_lighting_mix(mln_style.evaluated_uniform(&evaluated.background_lighting_mix))
		return evaluation
	}

	// Picks the tiles that cover the view, which the layer draws, having no
	// source, and packs its patterns, again those whose images the style
	// replaced.
	@(private = "file")
	render_background_layer_update :: proc(
		self: ^Render_Background_Layer,
		cx: ^mln_engine.Render_Layer_Update_Cx(mln_style.Background),
		tiles: []mln_engine.Frame_Tile(mln_engine.No_Tiles),
	) {
		state, update_parameters := cx.parameters.view, cx.parameters.update_parameters
		zoom := mln_engine.view_integer_zoom(state)
		cover := mln_engine.tile_store_tile_cover(
			&{
				view              = state,
				zoom_tolerance    = update_parameters.tile_lod_zoom_tolerance,
				// A background tile fills only itself.
				content_overflows = false,
			},
			zoom,
			mln_style.Range(u8){min = 0, max = zoom},
			nil,
		)
		defer delete(cover, context.allocator)
		mln_engine.render_layer_update_cx_pick_tiles(cx, cover)

		evaluated := &cx.values.evaluated.paint
		faded := mln_style.evaluated_faded(&evaluated.background_pattern)
		from, to: ^mln_style.Style_Image
		if to_id := faded.to.image_id; to_id != "" {
			from = mln_engine.render_layer_update_cx_style_image(cx, faded.from.image_id, .Pattern)
			to = mln_engine.render_layer_update_cx_style_image(cx, to_id, .Pattern)
		}
		if from != nil && to != nil {
			// `patterns` keeps the images it packed alive, so an equal pointer
			// is the same image.
			cached, had_old := &self.patterns.?
			unchanged := had_old && cached.from == from && cached.to == to
			if !unchanged {
				// Drop the old lease first so its bins can be reused by `pack_patterns`.
				render_background_layer_drop_patterns(self)
				lease, packed := mln_engine.render_layer_update_cx_pack_patterns(cx, {from, to})
				if packed {
					self.patterns = Background_Patterns {
						from  = support.arc_clone(from),
						to    = support.arc_clone(to),
						lease = lease,
					}
				} else if had_old {
					mln_engine.render_layer_update_cx_mark_draws_dirty(cx)
				}
			}
		} else if self.patterns != nil {
			render_background_layer_drop_patterns(self)
			mln_engine.render_layer_update_cx_mark_draws_dirty(cx)
		}
	}

	// The table of `Render_Background_Layer`. Not written after start.
	@(private)
	render_background_layer_type := mln_engine.Layer_Type(
		Render_Background_Layer,
		mln_style.Background,
		mln_engine.No_Tiles,
		Background_Tile,
	) {
		style        = &mln_style.background_style_layer_type,
		RETAIN_DRAWS = true,
		crossfades   = render_background_layer_crossfades,
		TERRAIN      = mln_engine.On_Terrain_Drapes{},
		PICKS_TILES  = true,
		new          = render_background_layer_make,
		keeps        = render_background_layer_keeps,
		shaders      = render_background_layer_shaders,
		prepare      = render_background_layer_prepare,
		evaluate     = render_background_layer_evaluate,
		update       = render_background_layer_update,
		destroy      = render_background_layer_destroy,
		destroy_tile = background_tile_destroy,
	}

}
