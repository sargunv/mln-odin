package mln_plugins_particles

import "base:intrinsics"
import mln_plugin "mln:plugin_sdk"

// Single std140 uniform block for `org.maplibre.mlnrs.plugin.particle-overlay`
// (16 `vec4` lanes = 256 bytes, strictly 16-byte aligned).
@(private)
Particle_Overlay_Ubo :: struct {
	// Camera-relative clip-space origin and ENU basis columns `(C, X, Y, Z)`.
	frame_c:     [4]f32,
	frame_x:     [4]f32,
	frame_y:     [4]f32,
	frame_z:     [4]f32,
	// `(pixels_to_gl_units.x, pixels_to_gl_units.y, camera_to_center_distance, pixel_ratio)`.
	screen:      [4]f32,
	// `(forward_enu.x, forward_enu.y, forward_enu.z, box_px)`.
	volume_eye:  [4]f32,
	// Pool 0: `(phase_east, phase_north, phase_up, scale0)`.
	pool0:       [4]f32,
	// Pool 1: `(phase_east, phase_north, phase_up, scale1)`.
	pool1:       [4]f32,
	// `(weight0, weight1, target_count, ground_clip_z)`.
	// `ground_clip_z < 0` disables sea-level clipping when 3D terrain `ground_depth` is active.
	volume_ctrl: [4]f32,
	// Premultiplied `particle-color` scaled by `particle-opacity`.
	color:       [4]f32,
	// `(axis_east, axis_north, axis_up, scatter)` velocities in px/s, for
	// streak tails (`Totals.rates`).
	motion:      [4]f32,
	// `(turbulence_px, spin_turns, stretch_s, wander_s)`, the spin and
	// turbulence clock wrapped as `Totals` describes.
	dynamics:    [4]f32,
	// `(size_px, blur, seed, m_per_px)`.
	look:        [4]f32,
	// `(sprite_mode, sprite_aspect, spin_settle, 0)`.
	sprite:      [4]f32,
	// Globe tile anchor: `(eye_tile_x, eye_tile_y, eye_alt_m, tu_per_px)`.
	anchor_geo:  [4]f32,
	// `(axis_east, axis_north, axis_up, scatter)` distances travelled, in
	// lattice boxes (`Totals`).
	travel:      [4]f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Particle_Overlay_Ubo))
#assert(size_of(Particle_Overlay_Ubo) == 256)
#assert(offset_of(Particle_Overlay_Ubo, frame_c) == 0)
#assert(offset_of(Particle_Overlay_Ubo, frame_x) == 16)
#assert(offset_of(Particle_Overlay_Ubo, frame_y) == 32)
#assert(offset_of(Particle_Overlay_Ubo, frame_z) == 48)
#assert(offset_of(Particle_Overlay_Ubo, screen) == 64)
#assert(offset_of(Particle_Overlay_Ubo, volume_eye) == 80)
#assert(offset_of(Particle_Overlay_Ubo, pool0) == 96)
#assert(offset_of(Particle_Overlay_Ubo, pool1) == 112)
#assert(offset_of(Particle_Overlay_Ubo, volume_ctrl) == 128)
#assert(offset_of(Particle_Overlay_Ubo, color) == 144)
#assert(offset_of(Particle_Overlay_Ubo, motion) == 160)
#assert(offset_of(Particle_Overlay_Ubo, dynamics) == 176)
#assert(offset_of(Particle_Overlay_Ubo, look) == 192)
#assert(offset_of(Particle_Overlay_Ubo, sprite) == 208)
#assert(offset_of(Particle_Overlay_Ubo, anchor_geo) == 224)
#assert(offset_of(Particle_Overlay_Ubo, travel) == 240)

// Packs camera state, volume lattice, and evaluated properties into the
// uniform block.
@(private, require_results)
particle_overlay_ubo_build :: proc(
	basis: ^Camera_Basis,
	lattice: ^Volume_Lattice,
	screen: [4]f32,
	target_count: f32,
	props: ^Overlay_Props,
	totals: ^Totals,
	sprite: ^Sprite_Binding,
) -> Particle_Overlay_Ubo {
	premul := mln_plugin.color_to_premultiplied(props.color)
	return {
		frame_c = basis.c,
		frame_x = basis.x,
		frame_y = basis.y,
		frame_z = basis.z,
		screen = screen,
		volume_eye = lattice.eye,
		pool0 = lattice.pool0,
		pool1 = lattice.pool1,
		volume_ctrl = {lattice.weights[0], lattice.weights[1], target_count, basis.ground_clip_z},
		color = premul * props.opacity,
		motion = {
			f32(totals.rates.axis_px_s[0]),
			f32(totals.rates.axis_px_s[1]),
			f32(totals.rates.axis_px_s[2]),
			f32(totals.rates.scatter_px_s),
		},
		dynamics = {props.turbulence, f32(totals.spin_turns), props.stretch, f32(totals.wander_s)},
		look = {props.size, props.blur, props.seed, basis.m_per_px},
		sprite = {f32(u8(sprite.mode)), sprite.aspect, f32(totals.spin_settle), 0.0},
		anchor_geo = basis.anchor_geo,
		travel = {f32(totals.axis_box[0]), f32(totals.axis_box[1]), f32(totals.axis_box[2]), f32(totals.scatter_box)},
	}
}

// Registers the shader program for
// `org.maplibre.mlnrs.plugin.particle-overlay`, with its shaders for the
// backends of the build. Free the result with `mln_plugin.program_destroy`.
@(private)
create_program :: proc(host: ^mln_plugin.Host) -> (program: ^mln_plugin.Program, err: mln_plugin.Error) {
	members := [?]mln_plugin.Block_Member {
		{"frame_c", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, frame_c))},
		{"frame_x", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, frame_x))},
		{"frame_y", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, frame_y))},
		{"frame_z", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, frame_z))},
		{"screen", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, screen))},
		{"volume_eye", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, volume_eye))},
		{"pool0", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, pool0))},
		{"pool1", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, pool1))},
		{"volume_ctrl", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, volume_ctrl))},
		{"color", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, color))},
		{"motion", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, motion))},
		{"dynamics", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, dynamics))},
		{"look", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, look))},
		{"sprite", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, sprite))},
		{"anchor_geo", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, anchor_geo))},
		{"travel", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Particle_Overlay_Ubo, travel))},
	}
	buffers := [?]mln_plugin.Buffer_Desc {
		{
			name = "props",
			kind = .Uniform,
			slot = 0,
			stages = .Both,
			variants = mln_plugin.Variants_All{},
			block = mln_plugin.Block_Desc {
				name = "ParticleOverlayUBO",
				byte_size = size_of(Particle_Overlay_Ubo),
				members = members[:],
			},
		},
	}
	attributes := [?]mln_plugin.Attribute_Desc{{name = "corner", format = .Short2}}
	instance_attributes := [?]mln_plugin.Attribute_Desc{{name = "slot", format = .Float}}
	textures := [?]mln_plugin.Texture_Desc {
		{name = "sprite_tex", read = .Filtered, stages = .Fragment, variants = mln_plugin.Variants_All{}},
		{name = "ground_depth", read = .Texels, stages = .Fragment, variants = mln_plugin.Variants_Standing{}},
	}

	desc := mln_plugin.Program_Desc {
		name                = "ParticleOverlayShader",
		buffers             = buffers[:],
		paint_params        = mln_plugin.Shader_Stages.Fragment,
		projection          = .Per_Draw,
		attributes          = attributes[:],
		instance_attributes = instance_attributes[:],
		textures            = textures[:],
	}
	when mln_plugin.FEATURE_WGSL {
		desc.wgsl = mln_plugin.Wgsl_Source {
			vertex   = WGSL_VERTEX,
			fragment = mln_plugin.GROUND_VISIBILITY_WGSL + WGSL_FRAGMENT,
		}
	}
	when mln_plugin.FEATURE_HLSL {
		desc.hlsl = mln_plugin.Hlsl_Source {
			shared   = HLSL_SHARED,
			vertex   = HLSL_VERTEX,
			fragment = mln_plugin.GROUND_VISIBILITY_HLSL + HLSL_FRAGMENT,
		}
	}
	when mln_plugin.FEATURE_SPIRV {
		desc.spirv = #load("shader.br")
	}
	when mln_plugin.FEATURE_GLSL_ES {
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex         = GLSL_VERTEX,
			fragment       = mln_plugin.GROUND_VISIBILITY_GLSL + GLSL_FRAGMENT,
			highp_samplers = {"ground_depth"},
		}
	}
	when mln_plugin.FEATURE_MSL {
		desc.msl = mln_plugin.Msl_Source {
			vertex_main_function   = "vertexMain",
			fragment_main_function = "fragmentMain",
			source                 = mln_plugin.GROUND_VISIBILITY_MSL + VERTEX + FRAGMENT,
			fast_math              = true,
		}
	}
	return mln_plugin.host_create_program(host, &desc)
}
