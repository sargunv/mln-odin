package mln_engine

import "base:intrinsics"
import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// A fullscreen quad in the translucent pass at `depth`.
//
// Takes ownership of `shader`. Returns memory from `allocator`; free it with
// `single_draw_destroy`.
@(private = "file")
fullscreen_draw :: proc(
	context_: ^Draw_Context,
	shader: mln_gfx.Shader_Key,
	color_mode: mln_gfx.Color_Mode,
	depth: Depth,
	allocator := context.allocator,
) -> Single_Draw {
	corners := [4][2]i16{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}
	vertices := slice.clone_to_dynamic(slice.reinterpret([]u8, corners[:]), allocator)
	geometry := Draw_Geometry {
		vertices     = raw_vertices("pos", vertices, len(corners), .Short2, allocator),
		vertex_count = len(corners),
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		indexes      = indexes_make(render_static_data_quad_triangle_indices(allocator)),
		ranges       = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(6)}, allocator),
	}
	mesh := objects_mesh_make(context_, shader, color_mode, mln_gfx.CULL_FACE_MODE_DISABLED, geometry, {})
	draw := DRAW_DEFAULT
	draw.depth = depth
	return single_draw_make(mesh, draw, allocator)
}

// The direction of the sun in the globe's frame, where the atmosphere traces
// its rays (`view_inverse_globe_view_projection_matrix`). A map-anchored light
// is fixed to the globe, so its direction is already in that frame. A
// viewport-anchored light is fixed to the view, so it goes back through the
// globe's rotation into the view, inverted.
@(private)
sun_position :: proc(light: ^Evaluated_Light, state: ^View, blend: f32) -> [4]f32 {
	position := mln_style.position_cartesian(mln_style.evaluated_uniform(&light.position))
	sun := -([3]f64)(position)

	if mln_style.evaluated_uniform(&light.anchor) == .Viewport {
		center := view_center(state, .Unwrapped)
		view_to_globe := glam.d_mat3_from_rotation_y(center.lon * math.PI / 180.0)
		view_to_globe = glam.d_mat3_mul_mat3(view_to_globe, glam.d_mat3_from_rotation_x(-center.lat * math.PI / 180.0))
		view_to_globe = glam.d_mat3_mul_mat3(view_to_globe, glam.d_mat3_from_rotation_z(-view_bearing_rad(state)))
		view_to_globe = glam.d_mat3_mul_mat3(view_to_globe, glam.d_mat3_from_rotation_x(view_pitch(state)))
		view_to_globe = glam.d_mat3_mul_mat3(view_to_globe, glam.d_mat3_from_rotation_z(-view_roll(state)))
		view_to_globe = glam.d_mat3_mul_mat3(
			view_to_globe,
			glam.d_mat3_from_rotation_z(view_north_orientation_angle(state)),
		)
		sun = glam.d_mat3_mul_vec3(view_to_globe, sun)
	}

	sun, _ = glam.d_vec3_try_normalize(sun)
	return {f32(sun.x), f32(sun.y), f32(sun.z), blend}
}

// Padding in device pixels added around computed sky and atmosphere scissor
// rects so rasterization near the horizon or limb never clips boundary pixels.
@(private = "file")
SCISSOR_PAD :: 2.0

@(private = "file", require_results)
intersect_scissor :: proc(a, b: mln_gfx.Scissor) -> mln_gfx.Scissor {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(intrinsics.saturating_add(a.x, a.width), intrinsics.saturating_add(b.x, b.width))
	y1 := min(intrinsics.saturating_add(a.y, a.height), intrinsics.saturating_add(b.y, b.height))
	return {x = x0, y = y0, width = intrinsics.saturating_sub(x1, x0), height = intrinsics.saturating_sub(y1, y0)}
}

// The bounds in device pixels of `min` and `max`, padded, of a target
// `extent` pixels long.
@(private = "file", require_results)
padded_pixels :: proc(min, max, extent: f64) -> (from, to: u32) {
	from = support.saturating_cast(u32, support.clamp_nan(support.floor(min) - SCISSOR_PAD, 0.0, extent))
	to = support.saturating_cast(u32, support.clamp_nan(support.ceil(max) + SCISSOR_PAD, 0.0, extent))
	return
}

// Conservative screen-space scissor covering the flat-Mercator sky half-plane
// (`dot(pixel - horizon, normal) > 0`), padded by 2 px and intersected with
// `frame_scissor`. Not ok when the horizon lies completely off-screen or
// outside `frame_scissor`.
@(private, require_results)
mercator_sky_scissor :: proc(
	viewport_size: mln_gfx.Size,
	frame_scissor: mln_gfx.Scissor,
	normal: [2]f64,
	horizon_distance: f64,
) -> (
	scissor: mln_gfx.Scissor,
	ok: bool,
) {
	clipped_frame := mln_gfx.scissor_clamp(frame_scissor, viewport_size)
	if mln_gfx.scissor_is_empty(clipped_frame) {
		return {}, false
	}
	w := f64(viewport_size.width)
	h := f64(viewport_size.height)
	if math.is_nan(horizon_distance) || !support.is_finite(normal) {
		return clipped_frame, true
	}
	if 0.5 * w * abs(normal.x) + 0.5 * h * abs(normal.y) - horizon_distance <= 0.0 {
		return {}, false
	}

	bounds := [2][2]f64{math.INF_F64, math.NEG_INF_F64}
	include :: proc(bounds: ^[2][2]f64, point: [2]f64) {
		bounds[0] = linalg.min(bounds[0], point)
		bounds[1] = linalg.max(bounds[1], point)
	}
	for corner in ([4][2]f64{{0.0, 0.0}, {w, 0.0}, {0.0, h}, {w, h}}) {
		if (corner.x - 0.5 * w) * normal.x + (corner.y - 0.5 * h) * normal.y - horizon_distance >= 0.0 {
			include(&bounds, corner)
		}
	}
	if normal.y != 0.0 {
		left := 0.5 * h + (horizon_distance + 0.5 * w * normal.x) / normal.y
		if left >= 0.0 && left <= h {
			include(&bounds, {0.0, left})
		}
		right := 0.5 * h + (horizon_distance - 0.5 * w * normal.x) / normal.y
		if right >= 0.0 && right <= h {
			include(&bounds, {w, right})
		}
	}
	if normal.x != 0.0 {
		bottom := 0.5 * w + (horizon_distance + 0.5 * h * normal.y) / normal.x
		if bottom >= 0.0 && bottom <= w {
			include(&bounds, {bottom, 0.0})
		}
		top := 0.5 * w + (horizon_distance - 0.5 * h * normal.y) / normal.x
		if top >= 0.0 && top <= w {
			include(&bounds, {top, h})
		}
	}
	if !support.is_finite(bounds[0]) {
		return {}, false
	}

	// The shader's `pixel.y` increases bottom-to-top (`(ndc_y * 0.5 + 0.5) * h`),
	// while the scissor's `y` is from the top.
	x0, x1 := padded_pixels(bounds[0].x, bounds[1].x, w)
	y0, y1 := padded_pixels(h - bounds[1].y, h - bounds[0].y, h)
	rect := mln_gfx.Scissor {
		x      = x0,
		y      = y0,
		width  = intrinsics.saturating_sub(x1, x0),
		height = intrinsics.saturating_sub(y1, y0),
	}
	scissor = intersect_scissor(rect, clipped_frame)
	return scissor, !mln_gfx.scissor_is_empty(scissor)
}

// Conservative screen-space scissor covering the globe + atmosphere bounding
// sphere (`r = 1.0 + ATMOSPHERE_HEIGHT`), padded by 2 px and intersected with
// `frame_scissor`. Falls back to `frame_scissor` when the camera is inside or
// near the sphere or the sphere crosses the camera eye plane.
@(private, require_results)
atmosphere_scissor :: proc(
	view: ^View,
	camera: [3]f64,
	viewport_size: mln_gfx.Size,
	frame_scissor: mln_gfx.Scissor,
) -> mln_gfx.Scissor {
	clipped_frame := mln_gfx.scissor_clamp(frame_scissor, viewport_size)
	radius :: 1.0 + ATMOSPHERE_HEIGHT
	if linalg.length(camera) <= radius * 1.01 {
		return clipped_frame
	}
	view_projection := view_globe_view_projection_matrix(view)
	row_x := glam.d_mat4_row(view_projection, 0)
	row_y := glam.d_mat4_row(view_projection, 1)
	row_w := glam.d_mat4_row(view_projection, 3)

	// Every point on the sphere must lie strictly in front of the camera eye
	// plane (`W(p) = row_w.xyz · p + row_w.w > 0` for all `|p| <= radius`).
	w_min := row_w.w - radius * linalg.length(row_w.xyz)
	if !support.is_finite(w_min) || w_min <= 1e-6 {
		return clipped_frame
	}
	r2 :: f64(radius * radius)
	a := row_w.w * row_w.w - r2 * linalg.dot(row_w.xyz, row_w.xyz)
	if !support.is_finite(a) || a <= 0.0 {
		return clipped_frame
	}
	axis_bounds :: proc(row, row_w: [4]f64, a: f64) -> (lo, hi: f64, ok: bool) {
		b := row.w * row_w.w - r2 * linalg.dot(row.xyz, row_w.xyz)
		c := row.w * row.w - r2 * linalg.dot(row.xyz, row.xyz)
		root := math.sqrt(support.max_num(b * b - a * c, 0.0))
		lo = (b - root) / a
		hi = (b + root) / a
		return lo, hi, support.is_finite(lo) && support.is_finite(hi)
	}
	ndc_x0, ndc_x1, ok_x := axis_bounds(row_x, row_w, a)
	ndc_y0, ndc_y1, ok_y := axis_bounds(row_y, row_w, a)
	if !ok_x || !ok_y {
		return clipped_frame
	}

	w := f64(viewport_size.width)
	h := f64(viewport_size.height)
	x0, x1 := padded_pixels((ndc_x0 * 0.5 + 0.5) * w, (ndc_x1 * 0.5 + 0.5) * w, w)
	y0, y1 := padded_pixels((0.5 - 0.5 * ndc_y1) * h, (0.5 - 0.5 * ndc_y0) * h, h)
	rect := mln_gfx.Scissor {
		x      = x0,
		y      = y0,
		width  = intrinsics.saturating_sub(x1, x0),
		height = intrinsics.saturating_sub(y1, y0),
	}
	return intersect_scissor(rect, clipped_frame)
}

// The atmosphere's height in the globe's radii: 100 km over the Earth's.
@(private)
ATMOSPHERE_HEIGHT :: f64(100_000.0) / f64(6_371_000.0)

// How much of the atmosphere's glow shows from a camera `altitude` radii
// above sea level. Seen from inside, the atmosphere is the sky rather than a
// glow around the planet: none of it shows within its height, and all of it
// from ten times its height up, eased between.
@(private = "file")
atmosphere_altitude_blend :: proc(altitude: f64) -> f64 {
	x := support.clamp_nan((altitude - ATMOSPHERE_HEIGHT) / (9.0 * ATMOSPHERE_HEIGHT), 0.0, 1.0)
	return x * x * (3.0 - 2.0 * x)
}

// A cached fullscreen draw paired with its scissor for the current frame, which
// alone says whether the draw runs.
@(private)
Scissored_Draw :: struct {
	draw:    Maybe(Single_Draw), // Owned.
	scissor: Maybe(mln_gfx.Scissor),
}

@(private = "file")
scissored_draw_destroy :: proc(self: ^Scissored_Draw) {
	if draw, ok := &self.draw.?; ok {
		single_draw_destroy(draw)
	}
	self^ = {}
}

@(private = "file", require_results)
scissored_draw_active :: proc(self: ^Scissored_Draw) -> ^Single_Draw {
	draw, ok := &self.draw.?
	return draw if ok && self.scissor != nil else nil
}

@(private = "file")
scissored_draw_render :: proc(self: ^Scissored_Draw, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, layer: u32) {
	draw := scissored_draw_active(self)
	if draw == nil {
		return
	}
	parameters.pass_state.pass = .Translucent
	parameters.pass_state.current_layer = layer
	previous := parameters.pass_state.scissor_rect
	parameters.pass_state.scissor_rect = self.scissor.? or_else previous
	single_draw_render(draw, gpu, parameters)
	parameters.pass_state.scissor_rect = previous
}

// Owns the source-independent fullscreen passes used by the root `sky` style property.
//
// The sky is rendered before style layers: above a flat horizon on Mercator,
// and above the planet's limb on the globe, where it shows only from within
// the atmosphere. The physical atmosphere is rendered after them, against the
// globe depth prepass, so the planet correctly occludes it.
//
// The zero value draws nothing; free it with `sky_pass_destroy`.
@(private)
Sky_Pass :: struct {
	sky:        Scissored_Draw, // Owned.
	atmosphere: Scissored_Draw, // Owned.
}

@(private)
sky_pass_destroy :: proc(self: ^Sky_Pass) {
	scissored_draw_destroy(&self.sky)
	scissored_draw_destroy(&self.atmosphere)
}

// `evaluated` is nil for a style without a sky. What the draws keep comes from
// `allocator`.
@(private)
sky_pass_update :: proc(
	self: ^Sky_Pass,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	evaluated: ^Evaluated_Sky,
	allocator := context.allocator,
) {
	state := &parameters.transform_params.view
	viewport_size := parameters.renderable_size
	frame_scissor := parameters.frame_scissor
	pixel_ratio := parameters.pixel_ratio
	light := parameters.light
	context_ := parameters.context_

	if evaluated == nil || mln_gfx.size_is_empty(viewport_size) {
		sky_pass_destroy(self)
		return
	}

	projection_transition := support.clamp_nan(camera_view_projection_transition(state), 0.0, 1.0)
	sky_blend := f32(projection_transition)
	globe := view_is_globe(state)
	camera: [3]f64
	camera_altitude, atmosphere_shown: f64
	if globe {
		camera = view_globe_camera_position(state)
		camera_altitude = linalg.length(camera) - 1.0
		atmosphere_shown = atmosphere_altitude_blend(camera_altitude)
	}
	atmosphere_blend := mln_style.evaluated_uniform(&evaluated.atmosphere_blend) * f32(atmosphere_shown)

	sky_color := mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.sky_color))
	horizon_color := mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.horizon_color))
	horizon_distance := view_sky_horizon(state) * f64(pixel_ratio)
	up_the_map := view_up_the_map(state)

	sky_transparent := sky_color[3] == 0.0 && horizon_color[3] == 0.0
	sky_above_globe_atmosphere := sky_blend >= 1.0 && globe && camera_altitude >= 10.0 * ATMOSPHERE_HEIGHT

	self.sky.scissor = nil
	if sky_transparent || sky_above_globe_atmosphere {
		// Nothing of it shows.
	} else if sky_blend == 0.0 {
		if scissor, ok := mercator_sky_scissor(viewport_size, frame_scissor, up_the_map, horizon_distance); ok {
			self.sky.scissor = scissor
		}
	} else if clipped := mln_gfx.scissor_clamp(frame_scissor, viewport_size); !mln_gfx.scissor_is_empty(clipped) {
		self.sky.scissor = clipped
	}

	if self.sky.scissor != nil {
		if self.sky.draw == nil {
			shader := draw_context_shader_key(context_, &programs_sky, {}, .Mercator)
			depth := Depth_Layer {
				sub_layer = .L0,
				mask      = .Read_Write,
			}
			self.sky.draw = fullscreen_draw(context_, shader, mln_gfx.COLOR_MODE_ALPHA_BLENDED, depth, allocator)
		}
		normal := ([2]f32)(up_the_map)
		horizon := [2]f32 {
			f32(f64(viewport_size.width) * 0.5 + f64(normal[0]) * horizon_distance),
			f32(f64(viewport_size.height) * 0.5 + f64(normal[1]) * horizon_distance),
		}
		inv_view_projection := linalg.MATRIX4F64_IDENTITY
		globe_center: [4]f32
		if globe {
			inv_view_projection = globe_ray_matrix(state)
			globe_center = {f32(-camera.x), f32(-camera.y), f32(-camera.z), 0.0}
		}
		props := Sky_Props_UBO {
			sky_color           = sky_color,
			horizon_color       = horizon_color,
			horizon             = horizon,
			horizon_normal      = normal,
			viewport_size       = {f32(viewport_size.width), f32(viewport_size.height)},
			sky_horizon_blend   = mln_style.evaluated_uniform(
				&evaluated.sky_horizon_blend,
			) * f32(viewport_size.height) * 0.5,
			sky_blend           = sky_blend,
			inv_view_projection = glam.mat4_to_cols_array(glam.d_mat4_as_mat4(inv_view_projection)),
			globe_center        = globe_center,
			pixels_per_radian   = f32(view_camera_to_center_distance(state)),
			pixel_ratio         = pixel_ratio,
			atmosphere_blend    = atmosphere_blend,
		}
		sky := scissored_draw_active(&self.sky)
		single_draw_block(sky, &sky_props_ubo_block, &props)
		single_draw_write(sky, gpu, context_)
	}

	atmosphere_blend *= sky_blend
	self.atmosphere.scissor = nil
	if globe && atmosphere_blend > 0.0 {
		scissor := atmosphere_scissor(state, camera, viewport_size, frame_scissor)
		if !mln_gfx.scissor_is_empty(scissor) {
			self.atmosphere.scissor = scissor
		}
	}
	if self.atmosphere.scissor == nil {
		return
	}

	if self.atmosphere.draw == nil {
		shader := draw_context_shader_key(context_, &programs_atmosphere, {}, .Globe)
		// Scattered light can be brighter than the fraction of light absorbed.
		// Screen preserves highlights instead of clipping them to white.
		self.atmosphere.draw = fullscreen_draw(
			context_,
			shader,
			mln_gfx.COLOR_MODE_SCREEN,
			Depth_Volume{mask = .Read_Only},
			allocator,
		)
	}
	atmosphere := scissored_draw_active(&self.atmosphere)
	atmosphere_props := Atmosphere_Props_UBO {
		inv_view_projection = glam.mat4_to_cols_array(
			glam.d_mat4_as_mat4(view_inverse_globe_view_projection_matrix(state)),
		),
		camera_position     = {f32(camera.x), f32(camera.y), f32(camera.z), 0.0},
		sun_position        = sun_position(light, state, atmosphere_blend),
	}
	single_draw_block(atmosphere, &atmosphere_props_ubo_block, &atmosphere_props)
	single_draw_write(atmosphere, gpu, context_)
}

// The sky, which draws before the layers, if the frame draws it, else nil.
// Borrowed: valid until the next `sky_pass_update`.
@(private, require_results)
sky_pass_sky :: proc(self: ^Sky_Pass) -> ^Single_Draw {
	return scissored_draw_active(&self.sky)
}

// The globe's atmosphere, which draws after the layers, if the frame
// draws it, else nil. Borrowed: valid until the next `sky_pass_update`.
@(private, require_results)
sky_pass_atmosphere :: proc(self: ^Sky_Pass) -> ^Single_Draw {
	return scissored_draw_active(&self.atmosphere)
}

// Renders the sky into the open pass with its computed scissor rect.
@(private)
sky_pass_render_sky :: proc(self: ^Sky_Pass, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, layer: u32) {
	scissored_draw_render(&self.sky, gpu, parameters, layer)
}

// Renders the atmosphere into the open pass with its computed scissor rect.
@(private)
sky_pass_render_atmosphere :: proc(self: ^Sky_Pass, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, layer: u32) {
	scissored_draw_render(&self.atmosphere, gpu, parameters, layer)
}

@(private, require_results)
sky_pass_has_atmosphere :: proc(self: ^Sky_Pass) -> bool {
	return self.atmosphere.scissor != nil
}
