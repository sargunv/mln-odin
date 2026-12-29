package mln_engine

import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// A draw of `shader`, which reads the view's corners as the vertex attribute
// `vertex_attribute`, in the translucent pass at `depth`.
//
// Takes ownership of `shader`; `vertex_attribute` is static. Returns memory
// from `allocator`; free it with `single_draw_destroy`.
@(private = "file")
fullscreen_draw :: proc(
	context_: ^Draw_Context,
	shader: mln_gfx.Shader_Key,
	vertex_attribute: string,
	depth: Depth,
	allocator := context.allocator,
) -> Single_Draw {
	corners := [4][2]i16{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}
	vertices := slice.clone_to_dynamic(slice.reinterpret([]u8, corners[:]), allocator)
	geometry := Draw_Geometry {
		vertices     = raw_vertices(vertex_attribute, vertices, len(corners), .Short2, allocator),
		vertex_count = len(corners),
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		indexes      = indexes_make(render_static_data_quad_triangle_indices(allocator)),
		ranges       = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(6)}, allocator),
	}
	mesh := objects_mesh_make(
		context_,
		shader,
		mln_gfx.COLOR_MODE_ALPHA_BLENDED,
		mln_gfx.CULL_FACE_MODE_DISABLED,
		geometry,
		{},
	)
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

	return {f32(sun.x), f32(sun.y), f32(sun.z), blend}
}

// The atmosphere's height in the globe's radii: 100 km over the Earth's.
@(private = "file")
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
	sky:        Maybe(Single_Draw), // Owned.
	atmosphere: Maybe(Single_Draw), // Owned.
}

@(private)
sky_pass_destroy :: proc(self: ^Sky_Pass) {
	destroy_draw(&self.sky)
	destroy_draw(&self.atmosphere)
}

@(private = "file")
destroy_draw :: proc(draw: ^Maybe(Single_Draw)) {
	if single, ok := &draw.?; ok {
		single_draw_destroy(single)
	}
	draw^ = nil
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
	pixel_ratio := parameters.pixel_ratio
	light := parameters.light
	context_ := parameters.context_

	if evaluated == nil || mln_gfx.size_is_empty(viewport_size) {
		destroy_draw(&self.sky)
		destroy_draw(&self.atmosphere)
		return
	}

	projection_transition := support.clamp_nan(camera_view_projection_transition(state), 0.0, 1.0)
	globe_camera: Maybe([3]f64)
	atmosphere_shown: f64
	if view_is_globe(state) {
		camera := view_globe_camera_position(state)
		globe_camera = camera
		atmosphere_shown = atmosphere_altitude_blend(linalg.length(camera) - 1.0)
	}
	atmosphere_blend := mln_style.evaluated_uniform(&evaluated.atmosphere_blend) * f32(atmosphere_shown)

	if self.sky == nil {
		shader := draw_context_shader_key(context_, &programs_sky, {}, .Mercator)
		depth := Depth_Layer {
			sub_layer = .L0,
			mask      = .Read_Write,
		}
		self.sky = fullscreen_draw(context_, shader, "pos", depth, allocator)
	}
	sky, _ := &self.sky.?
	horizon_distance := view_sky_horizon(state) * f64(pixel_ratio)
	up_the_map := view_up_the_map(state)
	normal := ([2]f32)(up_the_map)
	horizon := [2]f32 {
		f32(f64(viewport_size.width) * 0.5 + f64(normal[0]) * horizon_distance),
		f32(f64(viewport_size.height) * 0.5 + f64(normal[1]) * horizon_distance),
	}
	// The rays go from the camera, so the matrix moves it to the origin
	// in f64, where the unit sphere's coordinates of the camera and of
	// points a pixel from it would round to the same f32s.
	inv_view_projection := linalg.MATRIX4F64_IDENTITY
	globe_center: [4]f32
	if camera, ok := globe_camera.?; ok {
		inv_view_projection = glam.d_mat4_mul_mat4(
			glam.d_mat4_from_translation(-camera),
			view_inverse_globe_view_projection_matrix(state),
		)
		globe_center = {f32(-camera.x), f32(-camera.y), f32(-camera.z), 0.0}
	}
	props := Sky_Props_UBO {
		sky_color           = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.sky_color)),
		horizon_color       = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.horizon_color)),
		horizon             = horizon,
		horizon_normal      = normal,
		viewport_size       = {f32(viewport_size.width), f32(viewport_size.height)},
		sky_horizon_blend   = mln_style.evaluated_uniform(
			&evaluated.sky_horizon_blend,
		) * f32(viewport_size.height) * 0.5,
		sky_blend           = f32(projection_transition),
		inv_view_projection = glam.mat4_to_cols_array(glam.d_mat4_as_mat4(inv_view_projection)),
		globe_center        = globe_center,
		pixels_per_radian   = f32(view_camera_to_center_distance(state)),
		pixel_ratio         = pixel_ratio,
		atmosphere_blend    = atmosphere_blend,
	}
	single_draw_block(sky, &sky_props_ubo_block, &props)
	single_draw_write(sky, gpu, context_)

	atmosphere_blend *= f32(projection_transition)
	camera, ok := globe_camera.?
	if !ok || !(atmosphere_blend > 0.0) {
		destroy_draw(&self.atmosphere)
		return
	}

	if self.atmosphere == nil {
		shader := draw_context_shader_key(context_, &programs_atmosphere, {}, .Globe)
		self.atmosphere = fullscreen_draw(context_, shader, "pos", Depth_Volume{mask = .Read_Only}, allocator)
	}
	atmosphere, _ := &self.atmosphere.?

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
	sky, _ := &self.sky.?
	return sky
}

// The globe's atmosphere, which draws after the layers, if the frame
// draws it, else nil. Borrowed: valid until the next `sky_pass_update`.
@(private, require_results)
sky_pass_atmosphere :: proc(self: ^Sky_Pass) -> ^Single_Draw {
	atmosphere, _ := &self.atmosphere.?
	return atmosphere
}

@(private, require_results)
sky_pass_has_atmosphere :: proc(self: ^Sky_Pass) -> bool {
	return self.atmosphere != nil
}
