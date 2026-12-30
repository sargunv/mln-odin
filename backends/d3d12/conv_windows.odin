package mln_backends_d3d12

// The D3D12 values of the interface's formats and pipeline state.

import mln_gfx "mln:gfx"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

@(private, rodata)
TEXTURE_FORMATS := [mln_gfx.Texture_Format]dxgi.FORMAT {
	.R8_Unorm               = .R8_UNORM,
	.Rg8_Unorm              = .R8G8_UNORM,
	.R16_Float              = .R16_FLOAT,
	.R32_Float              = .R32_FLOAT,
	.Rgba8_Unorm            = .R8G8B8A8_UNORM,
	.Rgba8_Unorm_Srgb       = .R8G8B8A8_UNORM_SRGB,
	.Bgra8_Unorm            = .B8G8R8A8_UNORM,
	.Bgra8_Unorm_Srgb       = .B8G8R8A8_UNORM_SRGB,
	.Rgb10a2_Unorm          = .R10G10B10A2_UNORM,
	.Rgba16_Float           = .R16G16B16A16_FLOAT,
	.Rgba32_Float           = .R32G32B32A32_FLOAT,
	.Depth16_Unorm          = .D16_UNORM,
	.Depth32_Float          = .D32_FLOAT,
	.Depth24_Plus_Stencil8  = .D24_UNORM_S8_UINT,
	.Depth32_Float_Stencil8 = .D32_FLOAT_S8X24_UINT,
}

// The typeless DXGI resource format of a depth texture that is also sampled.
@(private)
@(require_results)
depth_resource_format :: proc(format: mln_gfx.Texture_Format) -> (found: dxgi.FORMAT, ok: bool) {
	#partial switch format {
	case .Depth16_Unorm:
		return .R16_TYPELESS, true
	case .Depth32_Float:
		return .R32_TYPELESS, true
	}
	return .UNKNOWN, false
}

// The format of the shader resource view of a sampled depth texture.
@(private)
@(require_results)
depth_srv_format :: proc(format: mln_gfx.Texture_Format) -> (found: dxgi.FORMAT, ok: bool) {
	#partial switch format {
	case .Depth16_Unorm:
		return .R16_UNORM, true
	case .Depth32_Float:
		return .R32_FLOAT, true
	}
	return .UNKNOWN, false
}

// The format of `format`, nil for one that the interface has no name for.
@(private)
@(require_results)
from_texture_format :: proc(format: dxgi.FORMAT) -> Maybe(mln_gfx.Texture_Format) {
	for known in mln_gfx.TEXTURE_FORMAT_ALL {
		if TEXTURE_FORMATS[known] == format {
			return known
		}
	}
	return nil
}

// The formats of the vertex inputs. `UNKNOWN` for the ones DXGI has no format of:
// the three-component 8- and 16-bit ones.
@(private, rodata)
VERTEX_FORMATS := [mln_gfx.Attribute_Data_Type]dxgi.FORMAT {
	.Byte               = .R8_SINT,
	.Byte2              = .R8G8_SINT,
	.Byte3              = .UNKNOWN,
	.Byte4              = .R8G8B8A8_SINT,
	.U_Byte             = .R8_UINT,
	.U_Byte2            = .R8G8_UINT,
	.U_Byte3            = .UNKNOWN,
	.U_Byte4            = .R8G8B8A8_UINT,
	.U_Byte4_Normalized = .R8G8B8A8_UNORM,
	.Short              = .R16_SINT,
	.Short2             = .R16G16_SINT,
	.Short3             = .UNKNOWN,
	.Short4             = .R16G16B16A16_SINT,
	.U_Short            = .R16_UINT,
	.U_Short2           = .R16G16_UINT,
	.U_Short3           = .UNKNOWN,
	.U_Short4           = .R16G16B16A16_UINT,
	.Int                = .R32_SINT,
	.Int2               = .R32G32_SINT,
	.Int3               = .R32G32B32_SINT,
	.Int4               = .R32G32B32A32_SINT,
	.U_Int              = .R32_UINT,
	.U_Int2             = .R32G32_UINT,
	.U_Int3             = .R32G32B32_UINT,
	.U_Int4             = .R32G32B32A32_UINT,
	.Float              = .R32_FLOAT,
	.Float2             = .R32G32_FLOAT,
	.Float3             = .R32G32B32_FLOAT,
	.Float4             = .R32G32B32A32_FLOAT,
}

// The topology type of a pipeline of `mode`, and the topology that its draws set.
// Not `ok` for the primitives that D3D12 doesn't draw: fans and loops.
@(private)
@(require_results)
topology :: proc(
	mode: mln_gfx.Draw_Mode_Type,
) -> (
	type: d3d12.PRIMITIVE_TOPOLOGY_TYPE,
	drawn: d3d12.PRIMITIVE_TOPOLOGY,
	ok: bool,
) {
	switch mode {
	case .Points:
		return .POINT, .POINTLIST, true
	case .Lines:
		return .LINE, .LINELIST, true
	case .Line_Strip:
		return .LINE, .LINESTRIP, true
	case .Triangles:
		return .TRIANGLE, .TRIANGLELIST, true
	case .Triangle_Strip:
		return .TRIANGLE, .TRIANGLESTRIP, true
	case .Line_Loop, .Triangle_Fan:
	}
	return .UNDEFINED, .UNDEFINED, false
}

@(private = "file", rodata)
BLEND_OPS := [mln_gfx.Color_Blend_Equation_Type]d3d12.BLEND_OP {
	.Add              = .ADD,
	.Subtract         = .SUBTRACT,
	.Reverse_Subtract = .REV_SUBTRACT,
	.Max              = .MAX,
}

// `OMSetBlendFactor`'s constant is the blend factor. A color factor of its alpha
// (`D3D12_BLEND_ALPHA_FACTOR`) needs a newer runtime than D3D12's first, and the
// renderer blends with no constant.
@(private = "file", rodata)
BLEND_FACTORS := [mln_gfx.Color_Blend_Factor_Type]d3d12.BLEND {
	.Zero                     = .ZERO,
	.One                      = .ONE,
	.Src_Color                = .SRC_COLOR,
	.One_Minus_Src_Color      = .INV_SRC_COLOR,
	.Src_Alpha                = .SRC_ALPHA,
	.One_Minus_Src_Alpha      = .INV_SRC_ALPHA,
	.Dst_Alpha                = .DEST_ALPHA,
	.One_Minus_Dst_Alpha      = .INV_DEST_ALPHA,
	.Dst_Color                = .DEST_COLOR,
	.One_Minus_Dst_Color      = .INV_DEST_COLOR,
	.Src_Alpha_Saturate       = .SRC_ALPHA_SAT,
	.Constant_Color           = .BLEND_FACTOR,
	.One_Minus_Constant_Color = .INV_BLEND_FACTOR,
	.Constant_Alpha           = .BLEND_FACTOR,
	.One_Minus_Constant_Alpha = .INV_BLEND_FACTOR,
}

// The factor that blends alpha for `factor`: D3D12 blends it with the alpha factors
// only.
@(private = "file")
@(require_results)
alpha_factor :: proc(factor: mln_gfx.Color_Blend_Factor_Type) -> d3d12.BLEND {
	#partial switch factor {
	case .Src_Color:
		return .SRC_ALPHA
	case .One_Minus_Src_Color:
		return .INV_SRC_ALPHA
	case .Dst_Color:
		return .DEST_ALPHA
	case .One_Minus_Dst_Color:
		return .INV_DEST_ALPHA
	}
	return BLEND_FACTORS[factor]
}

// The blend of a pipeline's one render target.
@(private)
@(require_results)
blend_desc :: proc(state: ^mln_gfx.Fixed_State) -> d3d12.BLEND_DESC {
	mask := state.color_mask
	write_mask: u8
	write_mask |= u8(mask.r) << u8(d3d12.COLOR_WRITE_ENABLE.RED)
	write_mask |= u8(mask.g) << u8(d3d12.COLOR_WRITE_ENABLE.GREEN)
	write_mask |= u8(mask.b) << u8(d3d12.COLOR_WRITE_ENABLE.BLUE)
	write_mask |= u8(mask.a) << u8(d3d12.COLOR_WRITE_ENABLE.ALPHA)
	// It writes the fragment's color as it is.
	_, replaces := state.blend.(mln_gfx.Blend_Function_Replace)
	op := BLEND_OPS[mln_gfx.blend_function_equation(state.blend)]
	src := mln_gfx.blend_function_src_factor(state.blend)
	dst := mln_gfx.blend_function_dst_factor(state.blend)
	target := d3d12.RENDER_TARGET_BLEND_DESC {
		BlendEnable           = d3d12.BOOL(!replaces),
		SrcBlend              = BLEND_FACTORS[src],
		DestBlend             = BLEND_FACTORS[dst],
		BlendOp               = op,
		SrcBlendAlpha         = alpha_factor(src),
		DestBlendAlpha        = alpha_factor(dst),
		BlendOpAlpha          = op,
		LogicOp               = .NOOP,
		RenderTargetWriteMask = write_mask,
	}
	desc: d3d12.BLEND_DESC
	for &each in desc.RenderTarget {
		each = target
	}
	return desc
}

// The rasterizer state, of a pipeline that draws more than one sample where `multisample`:
// GL's winding, as clip space is y-up as GL's.
@(private)
@(require_results)
rasterizer_desc :: proc(state: ^mln_gfx.Fixed_State, multisample: bool) -> d3d12.RASTERIZER_DESC {
	cull := state.cull
	cull_mode := d3d12.CULL_MODE.NONE
	if cull.enabled {
		switch cull.side {
		case .Front:
			cull_mode = .FRONT
		case .Back, .Front_And_Back:
			// D3D12 can't cull both faces, which draws nothing but depth and stencil of
			// points and lines; the renderer doesn't ask for it.
			cull_mode = .BACK
		}
	}
	return {
		FillMode = .SOLID,
		CullMode = cull_mode,
		FrontCounterClockwise = d3d12.BOOL(cull.winding == .Counter_Clockwise),
		DepthClipEnable = true,
		MultisampleEnable = d3d12.BOOL(multisample),
		ConservativeRaster = .OFF,
	}
}

@(private, rodata)
COMPARISON_FUNCS := [mln_gfx.Compare_Function]d3d12.COMPARISON_FUNC {
	.Never         = .NEVER,
	.Less          = .LESS,
	.Equal         = .EQUAL,
	.Less_Equal    = .LESS_EQUAL,
	.Greater       = .GREATER,
	.Not_Equal     = .NOT_EQUAL,
	.Greater_Equal = .GREATER_EQUAL,
	.Always        = .ALWAYS,
}

@(private = "file", rodata)
STENCIL_OPS := [mln_gfx.Stencil_Op_Type]d3d12.STENCIL_OP {
	.Zero           = .ZERO,
	.Keep           = .KEEP,
	.Replace        = .REPLACE,
	.Increment      = .INCR_SAT,
	.Decrement      = .DECR_SAT,
	.Invert         = .INVERT,
	.Increment_Wrap = .INCR,
	.Decrement_Wrap = .DECR,
}

// The depth and stencil state, of a pass with a depth-stencil attachment or without.
@(private)
@(require_results)
depth_stencil_desc :: proc(state: ^mln_gfx.Fixed_State, has_depth_stencil: bool) -> d3d12.DEPTH_STENCIL_DESC {
	stencil := &state.stencil
	face := d3d12.DEPTH_STENCILOP_DESC {
		StencilFailOp      = STENCIL_OPS[stencil.fail],
		StencilDepthFailOp = STENCIL_OPS[stencil.depth_fail],
		StencilPassOp      = STENCIL_OPS[stencil.pass],
		StencilFunc        = COMPARISON_FUNCS[mln_gfx.test_func(stencil.test)],
	}
	return {
		DepthEnable = d3d12.BOOL(has_depth_stencil),
		DepthWriteMask = .ALL if state.depth.write else .ZERO,
		DepthFunc = COMPARISON_FUNCS[state.depth.compare],
		StencilEnable = d3d12.BOOL(has_depth_stencil && !mln_gfx.stencil_state_is_disabled(stencil)),
		StencilReadMask = u8(mln_gfx.test_masked(stencil.test) or_else 0xFF),
		StencilWriteMask = u8(stencil.write_mask),
		FrontFace = face,
		BackFace = face,
	}
}
