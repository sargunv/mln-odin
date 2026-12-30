package mln_builtins

// A tile's draw, with the quads of the tile's mask, is built again when the
// tile's mask or its DEM's border changes. The tile's value keeps the texture
// of its DEM's heights, which the tile's next value takes while the DEM is the
// same, rewriting only its border where a neighbour backfilled that. The
// heights are decoded on the CPU into half floats, which a GPU filters as
// heights; filtering the DEM's encoded channels instead interpolates bytes,
// which some GPUs round to 8 bits, so the height would jump inside texels where
// a higher byte differs. The tiles are made in the frame's encode, so the
// decode is of whole DEMs only when they're new. The elevation stops
// texture is made anew when the ramp changes, since its size changes with the
// ramp. Where every color of the ramp is opaque and so is the layer, the draws
// draw in the opaque pass.

@(require) import "base:intrinsics" // feature: layer-color-relief
@(require) import "base:runtime" // feature: layer-color-relief
@(require) import "core:math" // feature: layer-color-relief
@(require) import "core:slice" // feature: layer-color-relief
@(require) import "core:strings" // feature: layer-color-relief
@(require) import mln_engine "mln:engine" // feature: layer-color-relief
@(require) import mln_gfx "mln:gfx" // feature: layer-color-relief
@(require) import mln_style "mln:style" // feature: layer-color-relief
@(require) import "mln:support" // feature: layer-color-relief

when FEATURE_LAYER_COLOR_RELIEF {
	// The slots of the program's textures that the draws bind.
	// `port__layers__color_relief__layer__const_asserts` checks them against
	// the program.
	@(private)
	COLOR_STOPS_SLOT :: mln_gfx.Texture_Slot(2)
	@(private)
	ELEVATION_STOPS_SLOT :: mln_gfx.Texture_Slot(1)
	@(private = "file")
	IMAGE_SLOT :: mln_gfx.Texture_Slot(0)

	when ODIN_TEST {
		// The constant that shares its name with other files', for the test
		// that checks it.
		@(private)
		COLOR_RELIEF_IMAGE_SLOT :: IMAGE_SLOT
	}

	// What the layer keeps of a tile: the mesh that colors its DEM, with the
	// DEM's properties it was built with and the texture of its heights. Free it
	// with `relief_tile_destroy`.
	@(private)
	Relief_Tile :: struct {
		mesh:       mln_engine.Objects_Mesh, // Owned.
		tile_props: Color_Relief_Tile_Props_UBO,
		dem:        Dem_Texture, // Owned.
	}

	@(private = "file")
	relief_tile_destroy :: proc(self: ^Relief_Tile) {
		mln_engine.objects_mesh_destroy(&self.mesh)
		dem_texture_destroy(&self.dem)
		self^ = {}
	}

	// The texture of the heights of a DEM's current, possibly backfilled,
	// image, with the id of the tile's contents and the generation of the DEM's
	// border it was made at. Free it with `dem_texture_destroy`.
	@(private = "file")
	Dem_Texture :: struct {
		id:         mln_engine.Image_Id,
		generation: u64,
		texture:    mln_engine.Texture, // Owned.
	}

	@(private = "file")
	dem_texture_destroy :: proc(self: ^Dem_Texture) {
		mln_engine.store_shared_destroy(&self.texture)
		self^ = {}
	}

	// Made by the `new` of its table, `render_color_relief_layer_type`; free it
	// with `render_color_relief_layer_destroy`.
	@(private)
	Render_Color_Relief_Layer :: struct {
		// Color ramp data
		ramp_mode:               u32,
		color_ramp_size:         u32,
		ramp_min_elevation:      f32,
		ramp_inv_step:           f32,
		ramp_opaque:             bool,
		color_ramp_changed:      bool,
		color_ramp_state:        Color_Ramp_State, // Owned.

		// Inline stop elevations and premultiplied RGBA colors for mode 0.
		ubo_elevations:          [UBO_ELEVATION_VECTORS][4]f32,
		ubo_colors:              [UBO_MAX_STOPS][4]f32,

		// Elevation values for each stop (RGBA floats, elevation in R), mode 2.
		elevation_stops_data:    [dynamic]f32, // Owned.
		// Premultiplied RGBA colors for each stop, modes 1 and 2.
		color_stops:             mln_style.Premultiplied_Image, // Owned.

		// GPU textures
		elevation_stops_texture: Maybe(mln_engine.Texture), // Owned.
		color_stops_texture:     Maybe(mln_engine.Texture), // Owned.
		geometry:                Masked_Tile_Geometry, // Owned.
	}

	@(private = "file")
	render_color_relief_layer_destroy :: proc(self: ^Render_Color_Relief_Layer) {
		color_ramp_state_destroy(&self.color_ramp_state)
		delete(self.elevation_stops_data)
		mln_style.bitmap_image_destroy(&self.color_stops)
		if texture, ok := &self.elevation_stops_texture.?; ok {
			mln_engine.store_shared_destroy(texture)
		}
		if texture, ok := &self.color_stops_texture.?; ok {
			mln_engine.store_shared_destroy(texture)
		}
		masked_tile_geometry_destroy(&self.geometry)
		self^ = {}
	}

	// If `elevations` form a strictly ascending uniform grid of at least 2
	// stops, returns the first and the inverse of the step between them.
	@(private, require_results)
	uniform_grid :: proc(elevations: []f32) -> (min_elevation, inv_step: f32, ok: bool) {
		if len(elevations) < 2 {
			return
		}
		first, last := elevations[0], elevations[len(elevations) - 1]
		if last <= first {
			return
		}
		step := (last - first) / f32(len(elevations) - 1)
		if step <= 0.0 || math.is_nan(step) || math.is_inf(step) {
			return
		}
		tolerance := step * 1e-4
		for elevation, i in elevations {
			if !(abs(elevation - (first + f32(i) * step)) <= tolerance) {
				return
			}
		}
		return first, 1.0 / step, true
	}

	// Makes the ramps of the layer's `values`, in the allocators of the last ones.
	@(private = "file")
	render_color_relief_layer_update_color_ramp :: proc(
		self: ^Render_Color_Relief_Layer,
		values: ^mln_engine.Layer_Values(mln_style.Color_Relief),
	) {
		// Get the color property value, using default if undefined
		color_value := mln_style.color_ramp_property_value_clone(&values.transitioning.color_relief_color.value)
		defer mln_style.color_ramp_property_value_destroy(&color_value)
		if mln_style.color_ramp_property_value_is_undefined(&color_value) {
			color_value = {}
			if mln_style.color_ramp_property_value_is_undefined(&color_value) {
				// If even the default is undefined, we can't proceed
				return
			}
		}

		elevation_stops_vector := make([dynamic]f32, context.temp_allocator)
		color_stops_vector := make([dynamic]mln_style.Color, context.temp_allocator)

		expr := mln_style.color_ramp_property_value_expression(&color_value)
		if expr == nil {
			return
		}

		if interpolate := mln_style.expr_as_interpolate(expr); interpolate != nil {
			stop_count := mln_style.interpolate_stop_count(interpolate)

			reserve(&elevation_stops_vector, stop_count)
			reserve(&color_stops_vector, stop_count)

			// Extract elevation values from stops
			for elevation in interpolate.stops.keys[:] {
				append(&elevation_stops_vector, f32(elevation))
			}

			// Evaluate expression at each elevation to get colors
			for elevation in elevation_stops_vector {
				// Create evaluation context with elevation as color ramp
				// parameter
				context_ := mln_style.Evaluation_Context {
					color_ramp_parameter = f64(elevation),
					global_state         = color_ramp_state_global_state(&self.color_ramp_state),
					camera               = self.color_ramp_state.camera,
				}

				// Default to transparent black
				color: mln_style.Color
				if result, err := mln_style.expr_evaluate(expr, &context_); err == nil {
					color = mln_style.from_expression_value(mln_style.Color, &result) or_else {}
					mln_style.expression_value_destroy(&result)
				}

				append(&color_stops_vector, color)
			}
		} else {
			// Fallback: Sample the color ramp uniformly
			NUM_SAMPLES :: u32(256)
			MIN_ELEVATION :: f32(-500.0)
			MAX_ELEVATION :: f32(9000.0)

			reserve(&elevation_stops_vector, int(NUM_SAMPLES))
			reserve(&color_stops_vector, int(NUM_SAMPLES))

			for i in 0 ..< NUM_SAMPLES {
				t := f32(i) / f32(NUM_SAMPLES - 1)
				elevation := MIN_ELEVATION + t * (MAX_ELEVATION - MIN_ELEVATION)
				append(&elevation_stops_vector, elevation)

				color := mln_style.color_ramp_property_value_evaluate_ramp_with_camera(
					&color_value,
					f64(elevation),
					color_ramp_state_global_state(&self.color_ramp_state),
					self.color_ramp_state.camera,
				)
				append(&color_stops_vector, color)
			}
		}

		ramp_size := u32(len(elevation_stops_vector))
		if ramp_size == 0 {
			return
		}

		self.color_ramp_size = ramp_size
		self.ramp_opaque = true
		for color in color_stops_vector {
			self.ramp_opaque &&= mln_style.color_to_premultiplied(color).a >= 1.0
		}
		self.ramp_min_elevation, self.ramp_inv_step = 0.0, 0.0

		if ramp_size <= UBO_MAX_STOPS {
			self.ramp_mode = RAMP_MODE_UBO
			self.ubo_elevations, self.ubo_colors = {}, {}
			for elevation, i in elevation_stops_vector {
				self.ubo_elevations[i / 4][i % 4] = elevation
				self.ubo_colors[i] = mln_style.color_to_premultiplied(color_stops_vector[i])
			}
		} else {
			if min_elevation, inv_step, uniform := uniform_grid(elevation_stops_vector[:]); uniform {
				self.ramp_mode = RAMP_MODE_UNIFORM_TEXTURE
				self.ramp_min_elevation = min_elevation
				self.ramp_inv_step = inv_step
			} else {
				self.ramp_mode = RAMP_MODE_TEXTURE_SEARCH
				resize(&self.elevation_stops_data, int(ramp_size) * 4)
				for elevation, i in elevation_stops_vector {
					texel := [4]f32{elevation, 0.0, 0.0, 1.0}
					copy(self.elevation_stops_data[i * 4:], texel[:])
				}
			}

			color_stops := mln_style.bitmap_image_make(
				mln_style.Premultiplied,
				{ramp_size, 1},
				self.color_stops.data.allocator,
			)
			for color, i in color_stops_vector {
				rgba := mln_style.color_to_premultiplied(color)
				color_stops.data[i * 4] = support.saturating_cast(u8, rgba.r * 255.0)
				color_stops.data[i * 4 + 1] = support.saturating_cast(u8, rgba.g * 255.0)
				color_stops.data[i * 4 + 2] = support.saturating_cast(u8, rgba.b * 255.0)
				color_stops.data[i * 4 + 3] = support.saturating_cast(u8, rgba.a * 255.0)
			}
			mln_style.bitmap_image_destroy(&self.color_stops)
			self.color_stops = color_stops
		}

		self.color_ramp_changed = true
	}

	// Whether the layer, at `opacity`, covers what is under it: every
	// color of its ramp, which its draws mix between and clamp to, is
	// opaque.
	@(private = "file", require_results)
	render_color_relief_layer_draws_opaque :: proc(self: ^Render_Color_Relief_Layer, opacity: f32) -> bool {
		return opacity >= 1.0 && self.ramp_opaque
	}

	// Makes the ramps' textures again if the ramps changed since.
	@(private = "file")
	render_color_relief_layer_update_ramp_textures :: proc(
		self: ^Render_Color_Relief_Layer,
		res: ^mln_engine.Resources,
	) {
		if !self.color_ramp_changed {
			return
		}
		// RGBA32F rather than R32F, which llvmpipe can't sample.
		nearest := mln_gfx.SAMPLER_STATE_DEFAULT
		nearest.filter = .Nearest
		nearest.wrap_u = .Clamp
		nearest.wrap_v = .Clamp
		if self.ramp_mode == RAMP_MODE_TEXTURE_SEARCH {
			elevation_stops := mln_engine.resources_texture(res, .Rgba32_Float, nearest)
			data := slice.reinterpret([]u8, self.elevation_stops_data[:])
			if err := mln_engine.resources_write_texture(res, &elevation_stops, data, {self.color_ramp_size, 1});
			   err != nil {
				fail(res, "Uploading the elevation stops failed", err)
			}
			if texture, ok := &self.elevation_stops_texture.?; ok {
				mln_engine.store_shared_destroy(texture)
			}
			self.elevation_stops_texture = elevation_stops
		} else if self.elevation_stops_texture == nil {
			// Modes 0 and 1 don't sample `elevation_stops`, but the shared shader
			// layout still binds a texture at its slot.
			placeholder := mln_engine.resources_texture(res, .Rgba32_Float, nearest)
			zero: [4]f32
			if err := mln_engine.resources_write_texture(res, &placeholder, slice.reinterpret([]u8, zero[:]), {1, 1});
			   err != nil {
				fail(res, "Uploading the elevation stops placeholder failed", err)
			}
			self.elevation_stops_texture = placeholder
		}

		linear := mln_gfx.SAMPLER_STATE_DEFAULT
		linear.filter = .Linear
		linear.wrap_u = .Clamp
		linear.wrap_v = .Clamp
		if self.ramp_mode != RAMP_MODE_UBO {
			color_stops := mln_style.shared_premultiplied_image_create(mln_style.bitmap_image_clone(&self.color_stops))
			if texture, ok := &self.color_stops_texture.?; ok {
				mln_engine.resources_set_image(res, texture, color_stops)
				mln_engine.resources_set_sampler(res, texture, linear)
			} else {
				self.color_stops_texture = mln_engine.resources_image_texture(res, color_stops, linear)
			}
		} else if self.color_stops_texture == nil {
			placeholder := mln_style.shared_premultiplied_image_create(
				mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}),
			)
			self.color_stops_texture = mln_engine.resources_image_texture(res, placeholder, linear)
		}

		self.color_ramp_changed = false
	}

	// Fails the frame being encoded with `message` and the text of `err`.
	@(private = "file")
	fail :: proc(res: ^mln_engine.Resources, message: string, err: mln_gfx.Gpu_Error) {
		text := strings.builder_make(context.temp_allocator)
		strings.write_string(&text, message)
		strings.write_string(&text, ": ")
		mln_gfx.gpu_error_format(&text, err)
		mln_engine.resources_fail(res, strings.to_string(text))
	}

	// The texture of `dem`'s heights: `previous`, if that was made of the same
	// DEM, with its border written again if that changed since, or a new one.
	// Takes ownership of `previous`. Free it with `dem_texture_destroy`.
	@(private = "file", require_results)
	dem_texture :: proc(
		previous: Maybe(Dem_Texture),
		res: ^mln_engine.Resources,
		dem: ^mln_engine.Dem_Contents,
	) -> Dem_Texture {
		id, generation := mln_engine.Image_Id(dem.id), dem.generation
		data := &dem.dem
		unpack, image := mln_engine.dem_unpack_of(data.encoding), &data.image.premultiplied_image
		previous := previous
		old, has_old := &previous.?
		if has_old && old.id == id {
			if old.generation != generation {
				write_border(res, &old.texture, unpack, image)
			}
			old.generation = generation
			return old^
		}
		made := Dem_Texture {
			id         = id,
			generation = generation,
			texture    = height_texture(res, unpack, image),
		}
		if has_old {
			dem_texture_destroy(old)
		}
		return made
	}

	// A texture of the heights of a DEM's `image`, whose texels decode by
	// `unpack`. The caller drops the handle.
	@(private = "file", require_results)
	height_texture :: proc(
		res: ^mln_engine.Resources,
		unpack: mln_engine.Dem_Unpack,
		image: ^mln_style.Premultiplied_Image,
	) -> mln_engine.Texture {
		texture := mln_engine.resources_texture(res, .R16_Float, mln_gfx.SAMPLER_STATE_DEFAULT)
		heights := half_heights(unpack, slice.reinterpret([][4]u8, image.data[:]))
		defer delete(heights)
		size := mln_gfx.Size{image.size.width, image.size.height}
		if err := mln_engine.resources_write_texture(res, &texture, half_bytes(heights[:]), size); err != nil {
			fail(res, "Uploading a color relief's heights failed", err)
		}
		return texture
	}

	// Writes the heights of the border of a DEM's `image`, the texels a
	// neighbour backfills, to `texture`, a `height_texture` of the image.
	@(private = "file")
	write_border :: proc(
		res: ^mln_engine.Resources,
		texture: ^mln_engine.Texture,
		unpack: mln_engine.Dem_Unpack,
		image: ^mln_style.Premultiplied_Image,
	) {
		strips := border(unpack, image)
		defer delete(strips, context.allocator)
		for &strip in strips {
			if err := mln_engine.resources_write_texture_region(
				res,
				texture,
				half_bytes(strip.heights[:]),
				strip.x,
				strip.y,
				strip.size,
			); err != nil {
				fail(res, "Uploading a color relief's heights failed", err)
			}
			strip_destroy(&strip)
		}
	}

	// The heights of a region of `size` at `(x, y)` of a DEM, in rows from the
	// top. Free it with `strip_destroy`.
	@(private)
	Strip :: struct {
		heights: [dynamic]f16, // Owned.
		x:       u32,
		y:       u32,
		size:    mln_gfx.Size,
	}

	@(private)
	strip_destroy :: proc(self: ^Strip) {
		delete(self.heights)
		self^ = {}
	}

	// The heights of the border of a DEM's `image`, whose texels decode by
	// `unpack`: its first and last two rows, then the rest of its first and last
	// two columns. Empty for an image too small to have a two-pixel border.
	// Returns memory from `allocator`; free each strip with `strip_destroy`, then
	// the list with `delete`.
	@(private, require_results)
	border :: proc(
		unpack: mln_engine.Dem_Unpack,
		image: ^mln_style.Premultiplied_Image,
		allocator := context.allocator,
	) -> []Strip {
		width, height := image.size.width, image.size.height
		texels := slice.reinterpret([][4]u8, image.data[:])
		if width < 4 || height < 4 || len(texels) != int(width) * int(height) {
			return nil
		}
		rows :: proc(
			unpack: mln_engine.Dem_Unpack,
			texels: [][4]u8,
			width, y: u32,
			allocator: runtime.Allocator,
		) -> Strip {
			return {
				heights = half_heights(unpack, texels[int(y * width):int((y + 2) * width)], allocator),
				x = 0,
				y = y,
				size = {width, 2},
			}
		}
		strips := make([dynamic]Strip, 0, 4, allocator)
		append(&strips, rows(unpack, texels, width, 0, allocator), rows(unpack, texels, width, height - 2, allocator))
		if height > 4 {
			columns :: proc(
				unpack: mln_engine.Dem_Unpack,
				texels: [][4]u8,
				width, height, x: u32,
				allocator: runtime.Allocator,
			) -> Strip {
				column := make([dynamic][4]u8, 0, 2 * (int(height) - 4), allocator)
				defer delete(column)
				for y in 2 ..< height - 2 {
					row := int(y * width + x)
					append(&column, texels[row], texels[row + 1])
				}
				return {heights = half_heights(unpack, column[:], allocator), x = x, y = 2, size = {2, height - 4}}
			}
			append(&strips, columns(unpack, texels, width, height, 0, allocator))
			append(&strips, columns(unpack, texels, width, height, width - 2, allocator))
		}
		return strips[:]
	}

	// The heights in meters of `texels`, which decode by `unpack`, as half
	// floats. Heights beyond a half float's range clamp to it. Returns memory from
	// `allocator`; free it with `delete`.
	@(private, require_results)
	half_heights :: proc(
		unpack: mln_engine.Dem_Unpack,
		texels: [][4]u8,
		allocator := context.allocator,
	) -> [dynamic]f16 {
		unpack := unpack
		max_ := f32(max(f16))
		heights := make([dynamic]f16, len(texels), allocator)
		for texel, i in texels {
			heights[i] = f16(support.clamp_nan(mln_engine.dem_unpack_decode(&unpack, texel), -max_, max_))
		}
		return heights
	}

	// The bytes of `heights`, for a texture of them. Borrowed: valid while
	// `heights` is.
	@(private = "file", require_results)
	half_bytes :: proc(heights: []f16) -> []u8 {
		return slice.reinterpret([]u8, heights)
	}

	// Returns memory from `allocator`; free with
	// `render_color_relief_layer_destroy`.
	@(private = "file")
	render_color_relief_layer_make :: proc(
		values: ^mln_engine.Layer_Values(mln_style.Color_Relief),
		allocator: runtime.Allocator,
	) -> Render_Color_Relief_Layer {
		layer := Render_Color_Relief_Layer {
			ramp_mode = RAMP_MODE_UBO,
			color_ramp_changed = true,
			elevation_stops_data = make([dynamic]f32, allocator),
			color_stops = mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}, allocator),
			geometry = {globe_meshes = globe_tile_mesh_cache_make(allocator)},
		}

		// Initialize with default color ramp immediately to avoid
		// uninitialized state
		render_color_relief_layer_update_color_ramp(&layer, values)
		return layer
	}

	@(private = "file")
	render_color_relief_layer_evaluate :: proc(
		self: ^Render_Color_Relief_Layer,
		cx: mln_engine.Evaluate_Cx(mln_style.Color_Relief),
	) -> mln_engine.Evaluation {
		// Build the ramp here rather than in transition(), which has no global state.
		color := &cx.values.transitioning.color_relief_color.value
		ramp_changed := color_ramp_state_update(&self.color_ramp_state, color, cx.parameters)
		if ramp_changed {
			render_color_relief_layer_update_color_ramp(self, cx.values)
		}
		opacity := mln_style.evaluated_uniform(&cx.evaluated.paint.color_relief_opacity)
		if opacity <= 0.0 {
			return {changed = ramp_changed}
		}
		opaque := render_color_relief_layer_draws_opaque(self, opacity)
		evaluation := mln_engine.EVALUATION_OPAQUE if opaque else mln_engine.EVALUATION_TRANSLUCENT
		evaluation.drapes_by_zoom = false
		evaluation.changed = ramp_changed
		evaluation.lighting_mix = draped_lighting_mix(
			mln_style.evaluated_uniform(&cx.evaluated.paint.color_relief_lighting_mix),
		)
		return evaluation
	}

	// The shader that colors the DEM.
	@(private = "file")
	render_color_relief_layer_shaders :: proc(
		self: ^Render_Color_Relief_Layer,
		cx: ^mln_engine.Shaders_Cx(mln_style.Color_Relief),
	) {
		key := mln_engine.resources_shader_key(&cx.res, &programs_color_relief, {}, cx.projection)
		mln_engine.shaders_cx_add(cx, key)
	}

	// The draw that colors a tile's DEM with the ramps, with the DEM's
	// texture of the tile's previous value where that is of the same DEM;
	// none for a tile without a DEM to draw, or before the ramps have
	// textures. Takes ownership of `previous`.
	@(private = "file")
	render_color_relief_layer_tile :: proc(
		self: ^Render_Color_Relief_Layer,
		cx: ^mln_engine.Tile_Cx(mln_style.Color_Relief),
		tile: mln_engine.Frame_Tile(mln_engine.Dem_Tiles),
		dem: intrinsics.type_field_type(mln_engine.Dem_Tiles, "data"),
		previous: Maybe(Relief_Tile),
	) -> Maybe(Relief_Tile) {
		previous := previous
		defer if value, ok := &previous.?; ok {
			relief_tile_destroy(value)
		}
		if !mln_engine.dem_contents_has_data(dem) {
			return nil
		}
		res := &cx.res
		render_color_relief_layer_update_ramp_textures(self, res)

		color_relief_shader := mln_engine.resources_shader_key(
			res,
			&programs_color_relief,
			{},
			cx.base.projection_variant,
		)
		elevation_stops_texture, has_elevation_stops := &self.elevation_stops_texture.?
		color_stops_texture, has_color_stops := &self.color_stops_texture.?
		if !has_elevation_stops || !has_color_stops {
			mln_gfx.shader_key_destroy(&color_relief_shader)
			return nil
		}

		tile_id := mln_engine.frame_tile_draw_id(tile)
		dem_data := &dem.dem
		tile_props := Color_Relief_Tile_Props_UBO {
			// Use stride (dim + 4) for dimension, as the texture includes a
			// 2-pixel border
			dimension = {f32(dem_data.stride), f32(dem_data.stride)},
		}
		previous_dem: Maybe(Dem_Texture)
		if value, ok := &previous.?; ok {
			previous_dem = value.dem
			value.dem = {}
			relief_tile_destroy(value)
			previous = nil
		}
		dem_texture_ := dem_texture(previous_dem, res, dem)

		geometry := masked_tile_geometry_of_mask(
			&self.geometry,
			res,
			cx.base.projection_variant,
			tile_id.canonical,
			&tile.tile.mask,
		)
		defer mln_engine.vertex_buffer_destroy(&geometry.vertices)
		draw_textures: mln_engine.Textures
		draw_textures[IMAGE_SLOT] = mln_engine.store_shared_clone(&dem_texture_.texture)
		draw_textures[ELEVATION_STOPS_SLOT] = mln_engine.store_shared_clone(elevation_stops_texture)
		draw_textures[COLOR_STOPS_SLOT] = mln_engine.store_shared_clone(color_stops_texture)
		vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
		append(
			&vertices,
			mln_engine.vertex_binding_of(
				mln_engine.Raster_Layout_Vertex,
				&geometry.vertices,
				mln_engine.raster_layout_vertex_attributes[:],
			),
		)
		mesh := mln_engine.resources_mesh(
			res,
			{
				shader         = color_relief_shader,
				color_mode     = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
				cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
				mode           = mln_gfx.DRAW_MODE_TRIANGLES,
				vertices       = vertices,
				vertex_count   = geometry.vertex_count,
				// The mesh owns the geometry's handle of its indexes and its ranges.
				indexes        = geometry.indexes,
				ranges         = geometry.ranges,
				textures       = draw_textures,
			},
		)
		return Relief_Tile{mesh = mesh, tile_props = tile_props, dem = dem_texture_}
	}

	// Pushes the frame's draws of the layer, one of each of its tiles.
	@(private = "file")
	render_color_relief_layer_prepare :: proc(
		self: ^Render_Color_Relief_Layer,
		cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Color_Relief, Relief_Tile),
		render_tiles: []mln_engine.Frame_Tile(mln_engine.Dem_Tiles),
		out: ^mln_engine.Draws,
	) {
		masked_tile_geometry_prepare(&self.geometry, cx.base.projection_variant)
		render_color_relief_layer_update_ramp_textures(self, &cx.res)
		opacity := mln_style.evaluated_uniform(&cx.values.evaluated.paint.color_relief_opacity)
		color_mode, draw := opaque_2d(render_color_relief_layer_draws_opaque(self, opacity), 0)

		// Skip rendering if color ramp textures aren't ready
		elevation_stops_texture, has_elevation_stops := &self.elevation_stops_texture.?
		color_stops_texture, has_color_stops := &self.color_stops_texture.?
		if !has_elevation_stops || !has_color_stops {
			return
		}

		resampling := mln_style.evaluated_uniform(&cx.values.evaluated.paint.resampling)
		dem_sampler := mln_gfx.SAMPLER_STATE_DEFAULT
		dem_sampler.filter = .Linear if resampling == .Linear else .Nearest
		dem_sampler.wrap_u = .Clamp
		dem_sampler.wrap_v = .Clamp

		for tile in render_tiles {
			tile_id := mln_engine.frame_tile_draw_id(tile)
			dem, ok := tile.data.?
			if !ok || !mln_engine.dem_contents_has_data(dem) {
				mln_engine.tile_map_destroy_value(cx.tiles, mln_engine.frame_tile_id(tile))
				continue
			}
			cached := mln_engine.tile_map_find(cx.tiles, mln_engine.frame_tile_id(tile))
			if cached == nil {
				continue
			}
			res := &cx.res
			texture := &cached.dem.texture
			mln_engine.resources_set_sampler(res, texture, dem_sampler)
			// The ramps' textures change with the ramps.
			mln_engine.objects_mesh_set_texture(&cached.mesh, res, IMAGE_SLOT, texture)
			mln_engine.objects_mesh_set_texture(&cached.mesh, res, ELEVATION_STOPS_SLOT, elevation_stops_texture)
			mln_engine.objects_mesh_set_texture(&cached.mesh, res, COLOR_STOPS_SLOT, color_stops_texture)
			projection := mln_engine.tile_projection_ubo(
				mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
				cx.frame,
				mln_engine.TILE_TRANSFORM_NONE,
			)
			mln_engine.objects_mesh_set_color_mode(&cached.mesh, res, color_mode)
			draw.order = mln_engine.objects_mesh_seq(&cached.mesh)
			mln_engine.group_push_at(
				&out.main,
				&cached.mesh,
				tile_id,
				&projection,
				draw,
				{&color_relief_tile_props_ubo_block},
				cached.tile_props,
			)
		}

		props := Color_Relief_Evaluated_Props_UBO {
			opacity       = opacity,
			ramp_mode     = self.ramp_mode,
			stop_count    = self.color_ramp_size,
			min_elevation = self.ramp_min_elevation,
			inv_step      = self.ramp_inv_step,
			lighting_mix  = layer_lighting_mix(
				cx.frame,
				mln_style.evaluated_uniform(&cx.values.evaluated.paint.color_relief_lighting_mix),
			),
			elevations    = self.ubo_elevations,
			colors        = self.ubo_colors,
		}
		mln_engine.group_block(&out.main, &color_relief_evaluated_props_ubo_block, &props)
	}

	// The table of `Render_Color_Relief_Layer`. Not written after start.
	@(private)
	render_color_relief_layer_type := mln_engine.Layer_Type(
		Render_Color_Relief_Layer,
		mln_style.Color_Relief,
		mln_engine.Dem_Tiles,
		Relief_Tile,
	) {
		style        = &mln_style.color_relief_style_layer_type,
		TERRAIN      = mln_engine.On_Terrain_Drapes{},
		RETAIN_DRAWS = true,
		new          = render_color_relief_layer_make,
		evaluate     = render_color_relief_layer_evaluate,
		shaders      = render_color_relief_layer_shaders,
		tile         = render_color_relief_layer_tile,
		prepare      = render_color_relief_layer_prepare,
		destroy      = render_color_relief_layer_destroy,
		destroy_tile = relief_tile_destroy,
	}

}
