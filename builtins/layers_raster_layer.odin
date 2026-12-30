package mln_builtins

@(require) import "base:intrinsics" // feature: layer-raster
@(require) import "base:runtime" // feature: layer-raster
@(require) import "core:math" // feature: layer-raster
@(require) import "core:slice" // feature: layer-raster
@(require) import "core:time" // feature: layer-raster
@(require) import mln_engine "mln:engine" // feature: layer-raster
@(require) import mln_gfx "mln:gfx" // feature: layer-raster
@(require) import mln_style "mln:style" // feature: layer-raster
@(require) import "mln:support" // feature: layer-raster

// A tile's draw, with the quads of the tile's mask, stays until the tile's
// mask, or an image source's mesh, changes, and is then built again. The
// tile's value keeps the texture of its image, in the context's store, which
// the tile's next value takes while the image is the same. A raster tile's
// texture has mips whatever the layer's resampling, which only a linear
// sampler reads, so that a change of resampling keeps it. An image source's
// has none: its render tests expect the sharpness of its full-size texels,
// which mips blur. While a tile fades with its parent's image, its value
// also keeps a draw of the same geometry that binds that image as the
// second. A texture keeps whether every texel of its image is opaque, which
// lets a draw of it at full opacity draw in the opaque pass.

when FEATURE_LAYER_RASTER {
	// The slots of the program's textures that the draws bind.
	// `port__layers__raster__layer__const_asserts` checks them against the
	// program.
	@(private = "file")
	IMAGE0_SLOT :: mln_gfx.Texture_Slot(0)
	@(private = "file")
	IMAGE1_SLOT :: mln_gfx.Texture_Slot(1)

	when ODIN_TEST {
		// The slots above for the test that checks them.
		@(private)
		RASTER_LAYER_IMAGE0_SLOT :: IMAGE0_SLOT
		@(private)
		RASTER_LAYER_IMAGE1_SLOT :: IMAGE1_SLOT

		// The file-private math, for the tests of
		// layers_raster_layer_test.odin.

		// `fade_make`: the fields of the `Fade`.
		@(private)
		raster_layer_test_fade :: proc(
			tile: mln_engine.Overscaled_Tile_ID,
			parent: Maybe(mln_engine.Overscaled_Tile_ID),
			shown: f32,
		) -> (
			fade_t: f32,
			tl_parent: [2]f32,
			scale_parent: f32,
			opacity: f32,
		) {
			fade := fade_make(tile, parent, shown)
			return fade.fade_t, fade.tl_parent, fade.scale_parent, fade.opacity
		}

		// `render_raster_layer_tile_fade` of a layer whose `raster-fade-duration`
		// is `milliseconds`.
		@(private)
		raster_layer_test_tile_fade :: proc(milliseconds: f32) -> time.Duration {
			values: mln_engine.Evaluated_Layer(mln_style.Raster)
			values.paint.raster_fade_duration = milliseconds
			return render_raster_layer_tile_fade(&values)
		}
	}

	// The most samples that the layer's linear sampler takes along a pixel's
	// footprint, as many as most devices allow.
	@(private = "file")
	MAX_ANISOTROPY :: u8(16)

	// Make it with `render_raster_layer_make`; free it with
	// `render_raster_layer_destroy`.
	@(private)
	Render_Raster_Layer :: struct {
		geometry:        Masked_Tile_Geometry, // Owned.
		// The textures of the images that the frame's tiles fade with, of
		// parents that the layer doesn't draw, by image.
		parent_textures: map[mln_engine.Image_Id]Image_Texture, // Owned.
	}

	@(private)
	render_raster_layer_destroy :: proc(self: ^Render_Raster_Layer) {
		masked_tile_geometry_destroy(&self.geometry)
		for _, &texture in self.parent_textures {
			image_texture_destroy(&texture)
		}
		delete(self.parent_textures)
		self^ = {}
	}

	// The texture of an image, and whether every texel of the image is opaque.
	//
	// Free it with `image_texture_destroy`.
	@(private = "file")
	Image_Texture :: struct {
		texture: mln_engine.Texture, // Owned.
		opaque:  bool,
	}

	// Another handle of the same texture. Free it with `image_texture_destroy`.
	@(private = "file", require_results)
	image_texture_clone :: proc(self: ^Image_Texture) -> Image_Texture {
		return {texture = mln_engine.store_shared_clone(&self.texture), opaque = self.opaque}
	}

	@(private = "file")
	image_texture_destroy :: proc(self: ^Image_Texture) {
		mln_engine.store_shared_destroy(&self.texture)
		self^ = {}
	}

	// What the layer keeps of a tile: the draw of its image, and the image's
	// texture, with the image's id and whether the texture has mips.
	//
	// Free it with `image_draw_destroy`.
	@(private)
	Image_Draw :: struct {
		mesh:      mln_engine.Objects_Mesh, // Owned.
		image:     mln_engine.Image_Id,
		texture:   Image_Texture, // Owned.
		mipmapped: bool,
		// The draw's program and geometry, which the draw that fades with a
		// parent's image draws too.
		shader:    mln_gfx.Shader_Key, // Owned.
		geometry:  Tile_Geometry, // Owned.
		// While the tile fades with a parent's image, the draw that blends with
		// it, with the image's id and whether that image is opaque.
		faded:     Maybe(Image_Draw_Faded), // Owned.
	}

	// The draw of a tile that fades with the image `parent`, and whether that
	// image is opaque.
	@(private)
	Image_Draw_Faded :: struct {
		parent: mln_engine.Image_Id,
		opaque: bool,
		mesh:   mln_engine.Objects_Mesh, // Owned.
	}

	@(private)
	image_draw_destroy :: proc(self: ^Image_Draw) {
		mln_engine.objects_mesh_destroy(&self.mesh)
		image_texture_destroy(&self.texture)
		mln_gfx.shader_key_destroy(&self.shader)
		tile_geometry_destroy(&self.geometry)
		image_draw_clear_faded(self)
		self^ = {}
	}

	@(private = "file")
	image_draw_clear_faded :: proc(self: ^Image_Draw) {
		if faded, ok := &self.faded.?; ok {
			mln_engine.objects_mesh_destroy(&faded.mesh)
		}
		self.faded = nil
	}

	// The texture of `data`'s image, with mips if `mipmapped`, and with
	// `sampler`: `previous`'s, if that is of the same image, or a new one. `ok`
	// is false before a dynamic image source has its first texture.
	//
	// Takes ownership of `previous`. Free the texture with
	// `image_texture_destroy`.
	@(private = "file", require_results)
	render_raster_layer_texture :: proc(
		previous: Maybe(Image_Draw),
		sampler: mln_gfx.Sampler_State,
		mipmapped: bool,
		res: ^mln_engine.Resources,
		data: mln_engine.Raster_Tile,
	) -> (
		texture: Image_Texture,
		ok: bool,
	) {
		previous := previous
		defer if draw, held := &previous.?; held {
			image_draw_destroy(draw)
		}
		// Shared source-owned GPU textures (dynamic image sources and video
		// sources) carry no per-layer upload cost, so always read the current
		// handle in case a resolution change replaced it.
		content := mln_engine.raster_tile_content(data) or_return
		switch &held in content {
		case ^mln_engine.Texture:
			return {texture = mln_engine.store_shared_clone(held)}, true
		case mln_engine.Raster_Image:
			if draw, kept := &previous.?; kept && draw.image == mln_engine.raster_tile_id(data) {
				mln_engine.raster_image_destroy(&held)
				texture = draw.texture
				draw.texture = {}
				return texture, true
			}
			// Browser `ImageBitmap` tiles keep their pixels off the CPU,
			// so we can't verify every alpha byte without a readback and
			// treat them as translucent.
			pixels := mln_engine.raster_image_pixels(&held)
			texture.opaque = pixels != nil && opaque_image(pixels)
			texture.texture = mln_engine.resources_raster_texture(res, held, sampler, mipmapped)
			return texture, true
		}
		return
	}

	// How the draws of the layer of `values` composite onto the frame: as
	// one surface, for a `raster-layer-blend` other than `normal`.
	@(private = "file", require_results)
	render_raster_layer_composite :: proc(
		values: ^mln_engine.Evaluated_Layer(mln_style.Raster),
	) -> Maybe(mln_engine.Composite) {
		return mln_engine.composite_of(1.0, mln_style.evaluated_uniform(&values.paint.raster_layer_blend))
	}

	// Whether the layer of `values` draws opaque images opaque: at full
	// opacity, straight onto the frame rather than through a layer
	// composite, which a layer draws only in the translucent pass.
	@(private = "file", require_results)
	render_raster_layer_draws_opaque :: proc(values: ^mln_engine.Evaluated_Layer(mln_style.Raster)) -> bool {
		return(
			mln_style.evaluated_uniform(&values.paint.raster_opacity) >= 1.0 &&
			render_raster_layer_composite(values) == nil \
		)
	}

	// Whether any color adjustment property of `values` differs from
	// identity.
	@(private = "file", require_results)
	render_raster_layer_color_adjusted :: proc(values: ^mln_engine.Evaluated_Layer(mln_style.Raster)) -> bool {
		paint := &values.paint
		return(
			mln_style.evaluated_uniform(&paint.raster_hue_rotate) != 0.0 ||
			mln_style.evaluated_uniform(&paint.raster_saturation) != 0.0 ||
			mln_style.evaluated_uniform(&paint.raster_contrast) != 0.0 ||
			mln_style.evaluated_uniform(&paint.raster_brightness_min) != 0.0 ||
			mln_style.evaluated_uniform(&paint.raster_brightness_max) != 1.0 \
		)
	}

	// The sampler of the layer's tile textures for the evaluated
	// properties of `values`, of textures with mips if `mipmapped`. A
	// linear one reads their mips, anisotropically, so that a tile seen at a
	// pitch, or smaller than its texture, doesn't alias. A nearest one reads
	// their first level only, as a sampler's one filter is its minifying
	// one too.
	@(private = "file", require_results)
	render_raster_layer_sampler_state :: proc(
		values: ^mln_engine.Layer_Values(mln_style.Raster),
		mipmapped: bool,
	) -> mln_gfx.Sampler_State {
		evaluated := &values.evaluated.paint
		// Either property asking for Nearest draws Nearest.
		nearest :=
			mln_style.evaluated_uniform(&evaluated.raster_resampling) == .Nearest ||
			mln_style.evaluated_uniform(&evaluated.resampling) == .Nearest
		return {
			filter = .Nearest if nearest else .Linear,
			wrap_u = .Clamp,
			wrap_v = .Clamp,
			max_anisotropy = MAX_ANISOTROPY,
			mipmapped = mipmapped && !nearest,
		}
	}

	// The block and the projection of a draw of `tile_id`, which fades as
	// `fade` says.
	@(private = "file", require_results)
	render_raster_layer_uniforms :: proc(
		tile_id: mln_engine.Unwrapped_Tile_ID,
		fade: Fade,
		frame: ^mln_engine.Layer_Frame,
	) -> (
		drawable: Raster_Drawable_UBO,
		projection: mln_gfx.Projection_UBO,
	) {
		transform := mln_engine.TILE_TRANSFORM_NONE
		transform.matrix_ = .Main if frame.camera_moving else .Pixel_Aligned
		projection = mln_engine.tile_projection_ubo(tile_id, frame, transform)
		drawable = {
			tl_parent    = fade.tl_parent,
			scale_parent = fade.scale_parent,
			fade_t       = fade.fade_t,
			fade_opacity = fade.opacity,
		}
		return drawable, projection
	}

	// Whether `tile` is of an image source rather than a raster one.
	@(private = "file", require_results)
	is_image_source :: proc(tile: mln_engine.Raster_Tile) -> bool {
		_, ok := tile.(^mln_engine.Image_Tile)
		return ok
	}

	// The texture of `image`, the image of the tile `parent` that a tile
	// fades with: the layer's own of the tile, if it keeps one of the
	// image, or one it keeps for the frame's fades. A handle of its own: free
	// it with `image_texture_destroy`.
	@(private = "file", require_results)
	render_raster_layer_parent_texture :: proc(
		self: ^Render_Raster_Layer,
		cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Raster, Image_Draw),
		parent: mln_engine.Overscaled_Tile_ID,
		image: mln_engine.Raster_Tile,
	) -> (
		texture: Image_Texture,
		ok: bool,
	) {
		image_id := mln_engine.raster_tile_id(image)
		if kept := mln_engine.tile_map_find(cx.tiles, parent); kept != nil && kept.image == image_id {
			return image_texture_clone(&kept.texture), true
		}
		mipmapped := !is_image_source(image)
		sampler := render_raster_layer_sampler_state(cx.values, mipmapped)
		if existing, found := &self.parent_textures[image_id]; found {
			return image_texture_clone(existing), true
		}
		created := render_raster_layer_texture(nil, sampler, mipmapped, &cx.res, image) or_return
		self.parent_textures[image_id] = image_texture_clone(&created)
		return created, true
	}

	// Gives the frame's draws of the layer of `values`, in `group`, what
	// they share: how they composite, and their block, which puts their
	// vertices on `quad`.
	@(private = "file")
	render_raster_layer_share_frame_draws :: proc(
		values: ^mln_engine.Layer_Values(mln_style.Raster),
		frame: ^mln_engine.Layer_Frame,
		group: ^mln_engine.Group,
		quad: ^mln_engine.Image_Quad,
	) {
		composite := render_raster_layer_composite(values.evaluated)
		evaluated := &values.evaluated.paint
		props := Raster_Evaluated_Props_UBO {
			spin_weights      = spin_weights(mln_style.evaluated_uniform(&evaluated.raster_hue_rotate)),
			opacity           = mln_style.evaluated_uniform(&evaluated.raster_opacity),
			brightness_low    = mln_style.evaluated_uniform(&evaluated.raster_brightness_min),
			brightness_high   = mln_style.evaluated_uniform(&evaluated.raster_brightness_max),
			saturation_factor = saturation_factor(mln_style.evaluated_uniform(&evaluated.raster_saturation)),
			contrast_factor   = contrast_factor(mln_style.evaluated_uniform(&evaluated.raster_contrast)),
			lighting_mix      = layer_lighting_mix(frame, mln_style.evaluated_uniform(&evaluated.raster_lighting_mix)),
			coords_top        = quad.coords_top,
			coords_bottom     = quad.coords_bottom,
			image_warp        = quad.warp,
		}
		mln_engine.group_composite(group, composite)
		mln_engine.group_block(group, &raster_evaluated_props_ubo_block, &props)
	}

	// Pushes the frame's draw of the tile `tile_id` with `mesh`, a draw the
	// layer keeps of it, which fades as `fade` says and draws `opaque` or not
	// (`opaque_2d`), into `group`.
	@(private = "file")
	raster_draw :: proc(
		res: ^mln_engine.Resources,
		mesh: ^mln_engine.Objects_Mesh,
		opaque: bool,
		tile_id: mln_engine.Overscaled_Tile_ID,
		fade: Fade,
		frame: ^mln_engine.Layer_Frame,
		group: ^mln_engine.Group,
	) {
		color_mode, draw := opaque_2d(opaque, mln_engine.objects_mesh_seq(mesh))
		mln_engine.objects_mesh_set_color_mode(mesh, res, color_mode)
		drawable, projection := render_raster_layer_uniforms(
			mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
			fade,
			frame,
		)
		mln_engine.group_push_at(group, mesh, tile_id, &projection, draw, {&raster_drawable_ubo_block}, drawable)
	}

	// How a draw of a tile fades: how much of its parent's image it shows,
	// where the tile is in the parent's texture, and its opacity.
	@(private = "file")
	Fade :: struct {
		fade_t:       f32,
		tl_parent:    [2]f32,
		scale_parent: f32,
		opacity:      f32,
	}

	// A draw that shows only its tile's image.
	@(private = "file")
	FADE_NONE :: Fade {
		tl_parent    = {0.0, 0.0},
		scale_parent = 1.0,
		opacity      = 1.0,
	}

	// The fade of `tile` that shows `shown` of it: blended with `parent`'s
	// image, or as its opacity without a parent.
	@(private = "file", require_results)
	fade_make :: proc(
		tile: mln_engine.Overscaled_Tile_ID,
		parent: Maybe(mln_engine.Overscaled_Tile_ID),
		shown: f32,
	) -> Fade {
		parent, ok := parent.?
		if !ok {
			fade := FADE_NONE
			fade.opacity = shown
			return fade
		}
		levels := u32(intrinsics.saturating_sub(tile.canonical.z, parent.canonical.z))
		scale := support.powi(f32(0.5), i32(levels))
		corner :: proc(at, parent_at, levels: u32, scale: f32) -> f32 {
			// Only the low five bits of `levels` shift.
			return f32(intrinsics.saturating_sub(at, parent_at << (levels & 31))) * scale
		}
		return {
			fade_t = 1.0 - shown,
			tl_parent = {
				corner(tile.canonical.x, parent.canonical.x, levels, scale),
				corner(tile.canonical.y, parent.canonical.y, levels, scale),
			},
			scale_parent = scale,
			opacity = 1.0,
		}
	}

	@(private, require_results)
	spin_weights :: proc(spin: f32) -> [4]f32 {
		s, c := support.sin_cos(mln_style.deg2radf(spin))
		sqrt3 := math.sqrt(f32(3.0))
		return {(2.0 * c + 1.0) / 3.0, (-sqrt3 * s - c + 1.0) / 3.0, (sqrt3 * s - c + 1.0) / 3.0, 0.0}
	}

	@(private, require_results)
	saturation_factor :: proc(saturation: f32) -> f32 {
		return 1.0 - 1.0 / (1.001 - saturation) if saturation > 0.0 else -saturation
	}

	@(private, require_results)
	contrast_factor :: proc(contrast: f32) -> f32 {
		return 1.0 / (1.0 - contrast) if contrast > 0.0 else 1.0 + contrast
	}

	// The mesh of a raster draw of `geometry` with `shader`, which binds
	// `texture` as its first image and `parent`, the image it fades with, as
	// its second, or no second where `parent` is nil. It blends until a frame's
	// draw of it says otherwise (`raster_draw`).
	//
	// Borrows its arguments: the mesh has handles and copies of its own. Free it
	// with `mln_engine.objects_mesh_destroy`.
	@(private = "file", require_results)
	new_mesh :: proc(
		res: ^mln_engine.Resources,
		shader: ^mln_gfx.Shader_Key,
		geometry: ^Tile_Geometry,
		texture: ^mln_engine.Texture,
		parent: ^mln_engine.Texture,
	) -> mln_engine.Objects_Mesh {
		textures: mln_engine.Textures
		textures[IMAGE0_SLOT] = mln_engine.store_shared_clone(texture)
		if parent != nil {
			textures[IMAGE1_SLOT] = mln_engine.store_shared_clone(parent)
		}
		// The mesh owns the clone's handle of the indexes and its ranges.
		drawn := tile_geometry_clone(geometry)
		defer mln_engine.vertex_buffer_destroy(&drawn.vertices)
		vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
		append(
			&vertices,
			mln_engine.vertex_binding_of(
				mln_engine.Raster_Layout_Vertex,
				&drawn.vertices,
				mln_engine.raster_layout_vertex_attributes[:],
			),
		)
		return mln_engine.resources_mesh(
			res,
			{
				shader = mln_gfx.shader_key_clone(shader),
				color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
				cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
				mode = mln_gfx.DRAW_MODE_TRIANGLES,
				vertices = vertices,
				vertex_count = drawn.vertex_count,
				indexes = drawn.indexes,
				ranges = drawn.ranges,
				textures = textures,
			},
		)
	}

	// Returns memory from `allocator`; free with `render_raster_layer_destroy`.
	@(private = "file", require_results)
	render_raster_layer_make :: proc(
		values: ^mln_engine.Layer_Values(mln_style.Raster),
		allocator: runtime.Allocator,
	) -> Render_Raster_Layer {
		return {
			geometry = {globe_meshes = globe_tile_mesh_cache_make(allocator)},
			parent_textures = make(map[mln_engine.Image_Id]Image_Texture, allocator),
		}
	}

	@(private = "file", require_results)
	render_raster_layer_tile_fade :: proc(values: ^mln_engine.Evaluated_Layer(mln_style.Raster)) -> time.Duration {
		milliseconds := f64(support.max_num(mln_style.evaluated_uniform(&values.paint.raster_fade_duration), 0.0))
		return support.duration_try_from_secs_f64(milliseconds / 1000.0) or_else max(time.Duration)
	}

	// The layer may draw in the opaque pass where it draws opaque images
	// opaque (`render_raster_layer_draws_opaque`): each draw of an image
	// with a transparent texel still blends in the translucent pass.
	@(private = "file", require_results)
	render_raster_layer_evaluate :: proc(
		self: ^Render_Raster_Layer,
		cx: mln_engine.Evaluate_Cx(mln_style.Raster),
	) -> mln_engine.Evaluation {
		evaluated := cx.evaluated
		if mln_style.evaluated_uniform(&evaluated.paint.raster_opacity) <= 0.0 {
			return mln_engine.EVALUATION_NONE
		}
		draws_opaque := render_raster_layer_draws_opaque(evaluated)
		evaluation := mln_engine.EVALUATION_OPAQUE if draws_opaque else mln_engine.EVALUATION_TRANSLUCENT
		evaluation.drapes_by_zoom = false
		evaluation.lighting_mix = draped_lighting_mix(
			mln_style.evaluated_uniform(&evaluated.paint.raster_lighting_mix),
		)
		return evaluation
	}

	// The images' shader.
	@(private = "file")
	render_raster_layer_shaders :: proc(self: ^Render_Raster_Layer, cx: ^mln_engine.Shaders_Cx(mln_style.Raster)) {
		key := mln_engine.resources_shader_key(&cx.res, &programs_raster, {}, cx.projection)
		if render_raster_layer_color_adjusted(cx.values.evaluated) {
			key = mln_gfx.shader_key_with_define(key, RASTER_COLOR_ADJUST)
		}
		if render_raster_layer_tile_fade(cx.values.evaluated) != 0 {
			faded := mln_gfx.shader_key_with_define(mln_gfx.shader_key_clone(&key), RASTER_FADE)
			mln_engine.shaders_cx_add(cx, faded)
		}
		mln_engine.shaders_cx_add(cx, key)
		if render_raster_layer_composite(cx.values.evaluated) != nil {
			mln_engine.shaders_cx_add_composite(cx)
		}
	}

	// The draw of a tile's image, with the texture of the tile's previous
	// value where that is of the same image; none for an image source's
	// image that has no mesh yet. Takes ownership of `previous`.
	@(private = "file", require_results)
	render_raster_layer_tile :: proc(
		self: ^Render_Raster_Layer,
		cx: ^mln_engine.Tile_Cx(mln_style.Raster),
		tile: mln_engine.Frame_Tile(mln_engine.Raster_Tiles),
		data: mln_engine.Raster_Tile,
		previous: Maybe(Image_Draw),
	) -> Maybe(Image_Draw) {
		previous := previous
		defer if draw, ok := &previous.?; ok {
			image_draw_destroy(draw)
		}
		mipmapped := !is_image_source(data)
		sampler := render_raster_layer_sampler_state(cx.values, mipmapped)
		res := &cx.res
		raster_shader := mln_engine.resources_shader_key(res, &programs_raster, {}, cx.base.projection_variant)
		if render_raster_layer_color_adjusted(cx.values.evaluated) {
			raster_shader = mln_gfx.shader_key_with_define(raster_shader, RASTER_COLOR_ADJUST)
		}
		tile_id := mln_engine.frame_tile_draw_id(tile)
		draw_geometry: Tile_Geometry
		if image, ok := data.(^mln_engine.Image_Tile); ok {
			// An image source's image draws on its mesh, once it has one.
			mesh := mln_engine.image_tile_mesh(image)
			if mesh == nil {
				mln_gfx.shader_key_destroy(&raster_shader)
				return nil
			}
			draw_geometry = {
				vertices     = mln_engine.vertex_buffer_clone(&mesh.vertices),
				vertex_count = mesh.vertices.count,
				indexes      = mln_engine.store_shared_clone(&mesh.indexes),
				ranges       = slice.clone_to_dynamic([]mln_engine.Draw_Range{mesh.range}),
			}
		} else {
			draw_geometry = masked_tile_geometry_of_mask(
				&self.geometry,
				res,
				cx.base.projection_variant,
				tile_id.canonical,
				&tile.tile.mask,
			)
		}
		texture, has_texture := render_raster_layer_texture(previous, sampler, mipmapped, res, data)
		previous = nil
		if !has_texture {
			tile_geometry_destroy(&draw_geometry)
			mln_gfx.shader_key_destroy(&raster_shader)
			return nil
		}
		mesh := new_mesh(res, &raster_shader, &draw_geometry, &texture.texture, nil)
		mln_engine.objects_mesh_set_sampler(&mesh, res, IMAGE0_SLOT, sampler)
		return Image_Draw {
			mesh = mesh,
			image = mln_engine.raster_tile_id(data),
			texture = texture,
			mipmapped = mipmapped,
			shader = raster_shader,
			geometry = draw_geometry,
		}
	}

	// Pushes the frame's draws of the layer, one of each of its tiles,
	// which put the tiles' vertices on their source's quad.
	@(private = "file")
	render_raster_layer_prepare :: proc(
		self: ^Render_Raster_Layer,
		cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Raster, Image_Draw),
		render_tiles: []mln_engine.Frame_Tile(mln_engine.Raster_Tiles),
		out: ^mln_engine.Draws,
	) {
		masked_tile_geometry_prepare(&self.geometry, cx.base.projection_variant)
		duration := render_raster_layer_tile_fade(cx.values.evaluated)
		draws_opaque := render_raster_layer_draws_opaque(cx.values.evaluated)
		color_adjusted := render_raster_layer_color_adjusted(cx.values.evaluated)
		parent_images := make([dynamic]mln_engine.Image_Id, context.temp_allocator)
		for tile in render_tiles {
			tile_fade, fades := tile.fade.?
			parent_id: Maybe(mln_engine.Overscaled_Tile_ID)
			parent_image: mln_engine.Image_Id
			parent_texture: Image_Texture
			defer image_texture_destroy(&parent_texture)
			if fades {
				if id, data, has_parent := mln_engine.tile_tile_fade_parent(tile_fade); has_parent {
					if texture, ok := render_raster_layer_parent_texture(self, cx, id, data); ok {
						parent_image = mln_engine.raster_tile_id(data)
						append(&parent_images, parent_image)
						parent_id, parent_texture = id, texture
					}
				}
			}
			kept := mln_engine.tile_map_find(cx.tiles, mln_engine.frame_tile_id(tile))
			if kept == nil {
				continue
			}
			res := &cx.res
			sampler := render_raster_layer_sampler_state(cx.values, kept.mipmapped)
			mln_engine.objects_mesh_set_sampler(&kept.mesh, res, IMAGE0_SLOT, sampler)
			mln_engine.objects_mesh_set_shader_define(&kept.mesh, res, RASTER_COLOR_ADJUST, color_adjusted)
			fade := FADE_NONE
			if fades {
				shown := mln_engine.tile_tile_fade_shown(tile_fade, duration)
				fade = fade_make(mln_engine.frame_tile_id(tile), parent_id, shown)
			}
			// The draw covers what is under it where each image it shows is
			// opaque, and it shows them at full opacity.
			opaque := draws_opaque && kept.texture.opaque && fade.opacity >= 1.0
			mesh: ^mln_engine.Objects_Mesh
			if parent_id != nil && fade.fade_t > 0.0 {
				if faded, ok := &kept.faded.?; ok && faded.parent != parent_image {
					image_draw_clear_faded(kept)
				}
				if kept.faded == nil {
					faded_shader := mln_gfx.shader_key_with_define(mln_gfx.shader_key_clone(&kept.shader), RASTER_FADE)
					defer mln_gfx.shader_key_destroy(&faded_shader)
					mln_gfx.shader_key_set_define(&faded_shader, RASTER_COLOR_ADJUST, color_adjusted)
					kept.faded = Image_Draw_Faded {
						parent = parent_image,
						opaque = parent_texture.opaque,
						mesh   = new_mesh(
							res,
							&faded_shader,
							&kept.geometry,
							&kept.texture.texture,
							&parent_texture.texture,
						),
					}
				}
				faded, _ := &kept.faded.?
				mesh = &faded.mesh
				mln_engine.objects_mesh_set_shader_define(mesh, res, RASTER_COLOR_ADJUST, color_adjusted)
				mln_engine.objects_mesh_set_sampler(mesh, res, IMAGE0_SLOT, sampler)
				mln_engine.objects_mesh_set_sampler(mesh, res, IMAGE1_SLOT, sampler)
				opaque = opaque && faded.opaque
			} else {
				image_draw_clear_faded(kept)
				mesh = &kept.mesh
			}
			raster_draw(res, mesh, opaque, mln_engine.frame_tile_draw_id(tile), fade, cx.frame, &out.main)
		}
		unused := make([dynamic]mln_engine.Image_Id, context.temp_allocator)
		for image in self.parent_textures {
			if !slice.contains(parent_images[:], image) {
				append(&unused, image)
			}
		}
		for image in unused {
			_, texture := delete_key(&self.parent_textures, image)
			image_texture_destroy(&texture)
		}

		quad := mln_engine.IMAGE_QUAD_TILE
		for tile in render_tiles {
			if data, ok := tile.data.?; ok {
				quad = mln_engine.raster_tile_quad(data)
				break
			}
		}
		render_raster_layer_share_frame_draws(cx.values, cx.frame, &out.main, &quad)
	}

	// The table of the raster layer type. Not written after start.
	@(private)
	render_raster_layer_type := mln_engine.Layer_Type(
		Render_Raster_Layer,
		mln_style.Raster,
		mln_engine.Raster_Tiles,
		Image_Draw,
	) {
		style        = &mln_style.raster_style_layer_type,
		TERRAIN      = mln_engine.On_Terrain_Drapes{},
		RETAIN_DRAWS = true,
		new          = render_raster_layer_make,
		tile_fade    = render_raster_layer_tile_fade,
		evaluate     = render_raster_layer_evaluate,
		shaders      = render_raster_layer_shaders,
		tile         = render_raster_layer_tile,
		prepare      = render_raster_layer_prepare,
		destroy      = render_raster_layer_destroy,
		destroy_tile = image_draw_destroy,
	}
}
