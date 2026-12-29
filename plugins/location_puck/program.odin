package mln_plugins_location_puck

import "base:intrinsics"
import mln_plugin "mln:plugin_sdk"

@(private)
Part_Draw :: struct {
	style:      [4]f32,
	fill:       [4]f32,
	border:     [4]f32,
	ground:     [4]f32,
	globe_axes: [4]f32,
	center:     [2]f32,
	axis_x:     [2]f32,
	axis_y:     [2]f32,
	pad1:       f32,
	pad2:       f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Part_Draw))
#assert(size_of(Part_Draw) == 112)
#assert(offset_of(Part_Draw, style) == 0)
#assert(offset_of(Part_Draw, fill) == 16)
#assert(offset_of(Part_Draw, border) == 32)
#assert(offset_of(Part_Draw, ground) == 48)
#assert(offset_of(Part_Draw, globe_axes) == 64)
#assert(offset_of(Part_Draw, center) == 80)
#assert(offset_of(Part_Draw, axis_x) == 88)
#assert(offset_of(Part_Draw, axis_y) == 96)
#assert(offset_of(Part_Draw, pad1) == 104)
#assert(offset_of(Part_Draw, pad2) == 108)

// Registers the parts' program with `host`, with its shaders for the backends
// of the build. Free the result with `mln_plugin.program_destroy`.
@(private)
create_program :: proc(host: ^mln_plugin.Host) -> (program: ^mln_plugin.Program, err: mln_plugin.Error) {
	members := [?]mln_plugin.Block_Member {
		{"style", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Part_Draw, style))},
		{"fill", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Part_Draw, fill))},
		{"border", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Part_Draw, border))},
		{"ground", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Part_Draw, ground))},
		{"globe_axes", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Part_Draw, globe_axes))},
		{"center", mln_plugin.Block_Member_Type_Vec2{}, u32(offset_of(Part_Draw, center))},
		{"axis_x", mln_plugin.Block_Member_Type_Vec2{}, u32(offset_of(Part_Draw, axis_x))},
		{"axis_y", mln_plugin.Block_Member_Type_Vec2{}, u32(offset_of(Part_Draw, axis_y))},
		{"pad1", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Part_Draw, pad1))},
		{"pad2", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Part_Draw, pad2))},
	}
	buffers := [?]mln_plugin.Buffer_Desc {
		{
			name = "drawableVector",
			kind = .Storage,
			slot = 0,
			stages = .Vertex,
			variants = mln_plugin.Variants_All{},
			block = mln_plugin.Block_Desc{name = "PartDraw", byte_size = size_of(Part_Draw), members = members[:]},
			storage_stride = size_of(Part_Draw),
		},
	}
	attributes := [?]mln_plugin.Attribute_Desc{{name = "pos", format = .Short2}}
	textures := [?]mln_plugin.Texture_Desc {
		{name = "sprite_tex", read = .Filtered, stages = .Fragment, variants = mln_plugin.Variants_All{}},
		{name = "ground_depth", read = .Texels, stages = .Vertex, variants = mln_plugin.Variants_Standing{}},
	}

	desc := mln_plugin.Program_Desc {
		name         = "LocationPuckShader",
		buffers      = buffers[:],
		paint_params = .Both,
		projection   = .Per_Draw,
		attributes   = attributes[:],
		textures     = textures[:],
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
