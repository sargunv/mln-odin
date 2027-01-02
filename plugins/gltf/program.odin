package mln_plugins_gltf

import "base:intrinsics"
import mln_plugin "mln:plugin_sdk"

// Define passed to `GltfShader` for opaque depth-prepass and shadow-caster draws
// so they skip color/lighting work and preserve early-Z.
@(private)
DEPTH_ONLY_DEFINE :: "DEPTH_ONLY"
// Define passed to `GltfShader` for `ALPHA_MODE_MASK` primitives so non-masked
// primitives avoid `discard` and keep early-Z / HSR.
@(private)
ALPHA_MASK_DEFINE :: "ALPHA_MASK"
// Define passed to `GltfShader` when a primitive binds a base-color texture.
@(private)
HAS_TEXTURE_DEFINE :: "HAS_TEXTURE"

// Per-draw storage block (`drawableVector`, read by both vertex and fragment stages).
@(private)
Gltf_Drawable_Ubo :: struct {
	// Linear RGBA base color factor from the glTF material.
	base_color_factor:    [4]f32,
	// `xyz` = linear emissive factor, `w` = alpha test cutoff for `ALPHA_MODE_MASK`.
	emissive_and_cutoff:  [4]f32,
	// Binder zoom interpolation factors: `[heading_t, pitch_t, roll_t, scale_t]`.
	interp_a:             [4]f32,
	// `[altitude_t, color_t, globe_extrude_scale, height_tile_units_per_meter]`.
	interp_b:             [4]f32,
	// `0` = OPAQUE, `1` = MASK, `2` = BLEND.
	alpha_mode:           i32,
	// Non-zero when `KHR_materials_unlit` is active on this primitive.
	unlit:                i32,
	// Non-zero when a base-color texture is bound.
	has_texture:          i32,
	// The tile units that a logical pixel spans at the tile's zoom.
	pixels_to_tile_units: f32,
	// `[origin_u, origin_v, du_dx, du_dy]` for flat Mercator tile shadow coordinates.
	shadow_flat:          [4]f32,
	// `[origin_u, origin_v, origin_z, material_color_t]`: globe anchor-relative
	// shadow coordinates (`xyz`) and per-material color binder interpolation (`w`).
	shadow_globe:         [4]f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Gltf_Drawable_Ubo))
#assert(size_of(Gltf_Drawable_Ubo) == 112)
#assert(offset_of(Gltf_Drawable_Ubo, base_color_factor) == 0)
#assert(offset_of(Gltf_Drawable_Ubo, emissive_and_cutoff) == 16)
#assert(offset_of(Gltf_Drawable_Ubo, interp_a) == 32)
#assert(offset_of(Gltf_Drawable_Ubo, interp_b) == 48)
#assert(offset_of(Gltf_Drawable_Ubo, alpha_mode) == 64)
#assert(offset_of(Gltf_Drawable_Ubo, unlit) == 68)
#assert(offset_of(Gltf_Drawable_Ubo, has_texture) == 72)
#assert(offset_of(Gltf_Drawable_Ubo, pixels_to_tile_units) == 76)
#assert(offset_of(Gltf_Drawable_Ubo, shadow_flat) == 80)
#assert(offset_of(Gltf_Drawable_Ubo, shadow_globe) == 96)

// Layer-wide uniform block (`props`, shared by every draw of the layer in a frame).
@(private)
Gltf_Props_Ubo :: struct {
	// Premultiplied sRGB tint from constant `model-color`.
	color:             [4]f32,
	// `xyz` = directional light direction in `(East, South, Up)`, `w` = light intensity.
	light_dir:         [4]f32,
	// `xyz` = directional light direction in globe unit-sphere frame, `w` = effective layer opacity.
	globe_light_dir:   [4]f32,
	// `xyz` = linear light RGB color, `w` = unused.
	light_color:       [4]f32,
	// Linear ambient RGB and the weight of the neutral hemispheric light.
	ambient_light:     [4]f32,
	heading:           f32,
	pitch:             f32,
	roll:              f32,
	scale:             f32,
	altitude:          f32,
	// `0` = `"meters"`, `1` = `"viewport"`.
	scale_mode:        i32,
	pad1:              f32,
	pad2:              f32,
	// `[intensity, depth_bias, penumbra, texel_size]` when shadows are active.
	shadow_params:     [4]f32,
	// `[foreshortening, dv_dz, depth_scale, depth_offset]` for flat Mercator elevation terms.
	shadow_flat_z:     [4]f32,
	// Rows 0..2 of the globe shadow linear 3×3 transform (`w = 0`).
	shadow_globe_row0: [4]f32,
	shadow_globe_row1: [4]f32,
	shadow_globe_row2: [4]f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Gltf_Props_Ubo))
#assert(size_of(Gltf_Props_Ubo) == 192)
#assert(offset_of(Gltf_Props_Ubo, color) == 0)
#assert(offset_of(Gltf_Props_Ubo, light_dir) == 16)
#assert(offset_of(Gltf_Props_Ubo, globe_light_dir) == 32)
#assert(offset_of(Gltf_Props_Ubo, light_color) == 48)
#assert(offset_of(Gltf_Props_Ubo, ambient_light) == 64)
#assert(offset_of(Gltf_Props_Ubo, heading) == 80)
#assert(offset_of(Gltf_Props_Ubo, pitch) == 84)
#assert(offset_of(Gltf_Props_Ubo, roll) == 88)
#assert(offset_of(Gltf_Props_Ubo, scale) == 92)
#assert(offset_of(Gltf_Props_Ubo, altitude) == 96)
#assert(offset_of(Gltf_Props_Ubo, scale_mode) == 100)
#assert(offset_of(Gltf_Props_Ubo, pad1) == 104)
#assert(offset_of(Gltf_Props_Ubo, pad2) == 108)
#assert(offset_of(Gltf_Props_Ubo, shadow_params) == 112)
#assert(offset_of(Gltf_Props_Ubo, shadow_flat_z) == 128)
#assert(offset_of(Gltf_Props_Ubo, shadow_globe_row0) == 144)
#assert(offset_of(Gltf_Props_Ubo, shadow_globe_row1) == 160)
#assert(offset_of(Gltf_Props_Ubo, shadow_globe_row2) == 176)

@(private)
Gltf_Programs :: struct {
	program:         ^mln_plugin.Program, // Owned.
	base_color_slot: mln_plugin.Texture_Slot,
	shadow_map_slot: mln_plugin.Texture_Slot,
}

// Shares the host program. Free the result with `gltf_programs_destroy`.
@(private, require_results)
gltf_programs_clone :: proc(self: ^Gltf_Programs) -> Gltf_Programs {
	return {
		program = mln_plugin.program_clone(self.program),
		base_color_slot = self.base_color_slot,
		shadow_map_slot = self.shadow_map_slot,
	}
}

@(private)
gltf_programs_destroy :: proc(self: ^Gltf_Programs) {
	mln_plugin.program_destroy(self.program)
	self^ = {}
}

// Registers the models' program with `host`: its drawable and props blocks,
// attributes, `base_color` and `shadow_map` textures and its shaders for the
// backends of the build. Free the result with `gltf_programs_destroy`.
@(private)
create_programs :: proc(host: ^mln_plugin.Host) -> (programs: Gltf_Programs, err: mln_plugin.Error) {
	drawable_members := [?]mln_plugin.Block_Member {
		{
			"base_color_factor",
			mln_plugin.Block_Member_Type_Vec4{},
			u32(offset_of(Gltf_Drawable_Ubo, base_color_factor)),
		},
		{
			"emissive_and_cutoff",
			mln_plugin.Block_Member_Type_Vec4{},
			u32(offset_of(Gltf_Drawable_Ubo, emissive_and_cutoff)),
		},
		{"interp_a", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Drawable_Ubo, interp_a))},
		{"interp_b", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Drawable_Ubo, interp_b))},
		{"alpha_mode", mln_plugin.Block_Member_Type_Int{}, u32(offset_of(Gltf_Drawable_Ubo, alpha_mode))},
		{"unlit", mln_plugin.Block_Member_Type_Int{}, u32(offset_of(Gltf_Drawable_Ubo, unlit))},
		{"has_texture", mln_plugin.Block_Member_Type_Int{}, u32(offset_of(Gltf_Drawable_Ubo, has_texture))},
		{
			"pixels_to_tile_units",
			mln_plugin.Block_Member_Type_Float{},
			u32(offset_of(Gltf_Drawable_Ubo, pixels_to_tile_units)),
		},
		{"shadow_flat", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Drawable_Ubo, shadow_flat))},
		{"shadow_globe", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Drawable_Ubo, shadow_globe))},
	}

	props_members := [?]mln_plugin.Block_Member {
		{"color", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, color))},
		{"light_dir", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, light_dir))},
		{"globe_light_dir", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, globe_light_dir))},
		{"light_color", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, light_color))},
		{"ambient_light", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, ambient_light))},
		{"heading", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Gltf_Props_Ubo, heading))},
		{"pitch", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Gltf_Props_Ubo, pitch))},
		{"roll", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Gltf_Props_Ubo, roll))},
		{"scale", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Gltf_Props_Ubo, scale))},
		{"altitude", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Gltf_Props_Ubo, altitude))},
		{"scale_mode", mln_plugin.Block_Member_Type_Int{}, u32(offset_of(Gltf_Props_Ubo, scale_mode))},
		{"pad1", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Gltf_Props_Ubo, pad1))},
		{"pad2", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Gltf_Props_Ubo, pad2))},
		{"shadow_params", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, shadow_params))},
		{"shadow_flat_z", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, shadow_flat_z))},
		{"shadow_globe_row0", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, shadow_globe_row0))},
		{"shadow_globe_row1", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, shadow_globe_row1))},
		{"shadow_globe_row2", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Gltf_Props_Ubo, shadow_globe_row2))},
	}

	buffers := [?]mln_plugin.Buffer_Desc {
		{
			name = "drawableVector",
			kind = .Storage,
			slot = 0,
			stages = .Both,
			variants = mln_plugin.Variants_All{},
			block = mln_plugin.Block_Desc {
				name = "GltfDrawableUBO",
				byte_size = size_of(Gltf_Drawable_Ubo),
				members = drawable_members[:],
			},
			storage_stride = size_of(Gltf_Drawable_Ubo),
		},
		{
			name = "props",
			kind = .Uniform,
			slot = 1,
			stages = .Both,
			variants = mln_plugin.Variants_All{},
			block = mln_plugin.Block_Desc {
				name = "GltfPropsUBO",
				byte_size = size_of(Gltf_Props_Ubo),
				members = props_members[:],
			},
		},
	}

	attributes := [?]mln_plugin.Attribute_Desc {
		{name = "pos_u", format = .Float4},
		{name = "normal_v", format = .Float4},
		{name = "vertex_color", format = .U_Byte4_Normalized},
	}

	instance_attributes := [?]mln_plugin.Attribute_Desc {
		{name = "anchor", format = .Short2},
		{name = "ground_frame", format = .Float4},
		{name = "heading", format = .Float2},
		{name = "pitch", format = .Float2},
		{name = "roll", format = .Float2},
		{name = "scale", format = .Float2},
		{name = "altitude", format = .Float2},
		{name = "color", format = .Float4},
		{name = "material_color", format = .Float4},
		mln_plugin.attribute_desc_standing("ground_height", .Float),
	}

	textures := [?]mln_plugin.Texture_Desc {
		{name = "base_color", read = .Filtered, stages = .Fragment, variants = HAS_TEXTURE_DEFINE},
		{name = "shadow_map", read = .Depth_Compare, stages = .Fragment, variants = mln_plugin.SHADOWS_DEFINE},
	}

	properties := [?]string{"heading", "pitch", "roll", "scale", "altitude", "color", "material_color"}

	desc := mln_plugin.Program_Desc {
		name                = "GltfShader",
		buffers             = buffers[:],
		paint_params        = mln_plugin.Shader_Stages.Both,
		projection          = .Per_Draw,
		attributes          = attributes[:],
		instance_attributes = instance_attributes[:],
		textures            = textures[:],
		properties          = properties[:],
	}
	when mln_plugin.FEATURE_WGSL {
		desc.wgsl = mln_plugin.Wgsl_Source {
			vertex   = WGSL_VERTEX,
			fragment = mln_plugin.SHADOW_SAMPLE_WGSL + WGSL_FRAGMENT,
			prelude  = WGSL_PRELUDE,
		}
	}
	when mln_plugin.FEATURE_HLSL {
		desc.hlsl = mln_plugin.Hlsl_Source {
			shared   = HLSL_SHARED,
			vertex   = HLSL_VERTEX,
			fragment = mln_plugin.SHADOW_SAMPLE_HLSL + HLSL_FRAGMENT,
		}
	}
	when mln_plugin.FEATURE_SPIRV {
		desc.spirv = #load("shader.br")
	}
	when mln_plugin.FEATURE_GLSL_ES {
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex   = GLSL_VERTEX,
			fragment = mln_plugin.SHADOW_SAMPLE_GLSL + GLSL_FRAGMENT,
		}
	}
	when mln_plugin.FEATURE_MSL {
		desc.msl = mln_plugin.Msl_Source {
			vertex_main_function   = "vertexMain",
			fragment_main_function = "fragmentMain",
			source                 = mln_plugin.SHADOW_SAMPLE_MSL + SOURCE,
			fast_math              = true,
		}
	}
	program := mln_plugin.host_create_program(host, &desc) or_return
	defer if err != nil {
		mln_plugin.program_destroy(program)
	}

	base_color_slot := mln_plugin.program_texture_slot(program, "base_color") or_return
	shadow_map_slot := mln_plugin.program_texture_slot(program, "shadow_map") or_return
	return {program = program, base_color_slot = base_color_slot, shadow_map_slot = shadow_map_slot}, nil
}
