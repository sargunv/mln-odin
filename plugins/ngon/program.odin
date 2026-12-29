package mln_plugins_ngon

import "base:intrinsics"
import mln_plugin "mln:plugin_sdk"

@(private)
Ngon_Drawable_Ubo :: struct {
	matrix_:             [16]f32 `debug:"matrix"`,
	extrude_scale:       [2]f32,
	radius_t:            f32,
	corners_t:           f32,
	rotate_t:            f32,
	color_t:             f32,
	blur_t:              f32,
	opacity_t:           f32,
	stroke_width_t:      f32,
	stroke_color_t:      f32,
	stroke_opacity_t:    f32,
	globe_extrude_scale: f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Ngon_Drawable_Ubo))
#assert(size_of(Ngon_Drawable_Ubo) == 112)
#assert(offset_of(Ngon_Drawable_Ubo, matrix_) == 0)
#assert(offset_of(Ngon_Drawable_Ubo, extrude_scale) == 64)
#assert(offset_of(Ngon_Drawable_Ubo, radius_t) == 72)
#assert(offset_of(Ngon_Drawable_Ubo, corners_t) == 76)
#assert(offset_of(Ngon_Drawable_Ubo, rotate_t) == 80)
#assert(offset_of(Ngon_Drawable_Ubo, color_t) == 84)
#assert(offset_of(Ngon_Drawable_Ubo, blur_t) == 88)
#assert(offset_of(Ngon_Drawable_Ubo, opacity_t) == 92)
#assert(offset_of(Ngon_Drawable_Ubo, stroke_width_t) == 96)
#assert(offset_of(Ngon_Drawable_Ubo, stroke_color_t) == 100)
#assert(offset_of(Ngon_Drawable_Ubo, stroke_opacity_t) == 104)
#assert(offset_of(Ngon_Drawable_Ubo, globe_extrude_scale) == 108)

@(private)
Ngon_Evaluated_Props_Ubo :: struct {
	color:          [4]f32,
	stroke_color:   [4]f32,
	radius:         f32,
	corners:        f32,
	rotate:         f32,
	blur:           f32,
	opacity:        f32,
	stroke_width:   f32,
	stroke_opacity: f32,
	scale_with_map: i32,
	pitch_with_map: i32,
	pad1:           f32,
	pad2:           f32,
	pad3:           f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Ngon_Evaluated_Props_Ubo))
#assert(size_of(Ngon_Evaluated_Props_Ubo) == 80)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, color) == 0)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, stroke_color) == 16)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, radius) == 32)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, corners) == 36)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, rotate) == 40)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, blur) == 44)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, opacity) == 48)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, stroke_width) == 52)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, stroke_opacity) == 56)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, scale_with_map) == 60)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, pitch_with_map) == 64)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, pad1) == 68)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, pad2) == 72)
#assert(offset_of(Ngon_Evaluated_Props_Ubo, pad3) == 76)

// Registers the polygons' program with `host`: its drawable and evaluated-props
// blocks, attributes, `ground_depth` texture and its shaders for the backends
// of the build. Free the result with `mln_plugin.program_destroy`.
@(private)
create_program :: proc(host: ^mln_plugin.Host) -> (program: ^mln_plugin.Program, err: mln_plugin.Error) {
	drawable_members := [?]mln_plugin.Block_Member {
		{"matrix", mln_plugin.Block_Member_Type_Mat4{}, u32(offset_of(Ngon_Drawable_Ubo, matrix_))},
		{"extrude_scale", mln_plugin.Block_Member_Type_Vec2{}, u32(offset_of(Ngon_Drawable_Ubo, extrude_scale))},
		{"radius_t", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Drawable_Ubo, radius_t))},
		{"corners_t", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Drawable_Ubo, corners_t))},
		{"rotate_t", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Drawable_Ubo, rotate_t))},
		{"color_t", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Drawable_Ubo, color_t))},
		{"blur_t", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Drawable_Ubo, blur_t))},
		{"opacity_t", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Drawable_Ubo, opacity_t))},
		{"stroke_width_t", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Drawable_Ubo, stroke_width_t))},
		{"stroke_color_t", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Drawable_Ubo, stroke_color_t))},
		{
			"stroke_opacity_t",
			mln_plugin.Block_Member_Type_Float{},
			u32(offset_of(Ngon_Drawable_Ubo, stroke_opacity_t)),
		},
		{
			"globe_extrude_scale",
			mln_plugin.Block_Member_Type_Float{},
			u32(offset_of(Ngon_Drawable_Ubo, globe_extrude_scale)),
		},
	}
	props_members := [?]mln_plugin.Block_Member {
		{"color", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, color))},
		{"stroke_color", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, stroke_color))},
		{"radius", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, radius))},
		{"corners", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, corners))},
		{"rotate", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, rotate))},
		{"blur", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, blur))},
		{"opacity", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, opacity))},
		{"stroke_width", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, stroke_width))},
		{
			"stroke_opacity",
			mln_plugin.Block_Member_Type_Float{},
			u32(offset_of(Ngon_Evaluated_Props_Ubo, stroke_opacity)),
		},
		{
			"scale_with_map",
			mln_plugin.Block_Member_Type_Int{},
			u32(offset_of(Ngon_Evaluated_Props_Ubo, scale_with_map)),
		},
		{
			"pitch_with_map",
			mln_plugin.Block_Member_Type_Int{},
			u32(offset_of(Ngon_Evaluated_Props_Ubo, pitch_with_map)),
		},
		{"pad1", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, pad1))},
		{"pad2", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, pad2))},
		{"pad3", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Ngon_Evaluated_Props_Ubo, pad3))},
	}

	buffers := [?]mln_plugin.Buffer_Desc {
		{
			name = "drawableVector",
			kind = .Storage,
			slot = 0,
			stages = .Vertex,
			variants = mln_plugin.Variants_All{},
			block = mln_plugin.Block_Desc {
				name = "NgonDrawableUBO",
				byte_size = size_of(Ngon_Drawable_Ubo),
				members = drawable_members[:],
			},
			storage_stride = size_of(Ngon_Drawable_Ubo),
		},
		{
			name = "props",
			kind = .Uniform,
			slot = 0,
			stages = .Both,
			variants = mln_plugin.Variants_All{},
			block = mln_plugin.Block_Desc {
				name = "NgonEvaluatedPropsUBO",
				byte_size = size_of(Ngon_Evaluated_Props_Ubo),
				members = props_members[:],
			},
		},
	}
	attributes := [?]mln_plugin.Attribute_Desc {
		{name = "pos", format = .Short2},
		{name = "radius", format = .Float2},
		{name = "corners", format = .Float2},
		{name = "rotate", format = .Float2},
		{name = "color", format = .Float4},
		{name = "blur", format = .Float2},
		{name = "opacity", format = .Float2},
		{name = "stroke_width", format = .Float2},
		{name = "stroke_color", format = .Float4},
		{name = "stroke_opacity", format = .Float2},
		mln_plugin.attribute_desc_standing("ground_height", .Float),
	}
	textures := [?]mln_plugin.Texture_Desc {
		mln_plugin.TEXTURE_DESC_UNUSED,
		{name = "ground_depth", read = .Texels, stages = .Vertex, variants = mln_plugin.Variants_Standing{}},
	}
	properties := [?]string {
		"radius",
		"corners",
		"rotate",
		"color",
		"blur",
		"opacity",
		"stroke_width",
		"stroke_color",
		"stroke_opacity",
	}

	desc := mln_plugin.Program_Desc {
		name         = "NgonShader",
		buffers      = buffers[:],
		paint_params = mln_plugin.Shader_Stages.Both,
		projection   = .Per_Draw,
		attributes   = attributes[:],
		textures     = textures[:],
		properties   = properties[:],
	}
	when mln_plugin.FEATURE_WGSL {
		desc.wgsl = mln_plugin.Wgsl_Source {
			vertex   = mln_plugin.GROUND_VISIBILITY_WGSL + WGSL_VERTEX,
			fragment = WGSL_FRAGMENT,
			prelude  = WGSL_PRELUDE,
		}
	}
	when mln_plugin.FEATURE_HLSL {
		desc.hlsl = mln_plugin.Hlsl_Source {
			shared   = HLSL_SHARED,
			vertex   = mln_plugin.GROUND_VISIBILITY_HLSL + HLSL_VERTEX,
			fragment = HLSL_FRAGMENT,
		}
	}
	when mln_plugin.FEATURE_SPIRV {
		desc.spirv = #load("shader.br")
	}
	when mln_plugin.FEATURE_GLSL_ES {
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex         = mln_plugin.GROUND_VISIBILITY_GLSL + GLSL_VERTEX,
			fragment       = GLSL_FRAGMENT,
			highp_samplers = {"ground_depth"},
		}
	}
	when mln_plugin.FEATURE_MSL {
		desc.msl = mln_plugin.Msl_Source {
			vertex_main_function   = "vertexMain",
			fragment_main_function = "fragmentMain",
			source                 = mln_plugin.GROUND_VISIBILITY_MSL + SOURCE,
			fast_math              = true,
		}
	}
	return mln_plugin.host_create_program(host, &desc)
}
