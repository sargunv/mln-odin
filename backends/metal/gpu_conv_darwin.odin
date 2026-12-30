package mln_backends_metal

// Conversions from `mln_gfx` types to Metal descriptors and enums.

import NS "core:sys/darwin/Foundation"
import mln_gfx "mln:gfx"
import MTL "vendor:darwin/Metal"

// Sets the color attachment of `descriptor` to `format`, blending with
// `blend` (none for `mln_gfx.Blend_Function_Replace`) and writing the
// channels of `mask`.
@(private)
set_color_target :: proc(
	descriptor: ^MTL.RenderPipelineDescriptor,
	format: MTL.PixelFormat,
	blend: mln_gfx.Blend_Function,
	mask: mln_gfx.Mask,
) {
	color := descriptor->colorAttachments()->objectAtIndexedSubscript(0)
	_, replace := blend.(mln_gfx.Blend_Function_Replace)
	operation := MTL.BlendOperation.Add
	src_factor, dst_factor := MTL.BlendFactor.One, MTL.BlendFactor.One
	if !replace {
		operation = blend_operation(mln_gfx.blend_function_equation(blend))
		src_factor = blend_factor(mln_gfx.blend_function_src_factor(blend))
		dst_factor = blend_factor(mln_gfx.blend_function_dst_factor(blend))
	}
	color->setPixelFormat(format)
	color->setBlendingEnabled(!replace)
	color->setRgbBlendOperation(operation)
	color->setAlphaBlendOperation(operation)
	color->setSourceRGBBlendFactor(src_factor)
	color->setSourceAlphaBlendFactor(src_factor)
	color->setDestinationRGBBlendFactor(dst_factor)
	color->setDestinationAlphaBlendFactor(dst_factor)
	write_mask: MTL.ColorWriteMasks
	if mask.r {
		write_mask += {.Red}
	}
	if mask.g {
		write_mask += {.Green}
	}
	if mask.b {
		write_mask += {.Blue}
	}
	if mask.a {
		write_mask += {.Alpha}
	}
	color->setWriteMask(write_mask)
}

@(private = "file")
blend_operation :: proc(equation: mln_gfx.Color_Blend_Equation_Type) -> MTL.BlendOperation {
	switch equation {
	case .Add:
		return .Add
	case .Subtract:
		return .Subtract
	case .Reverse_Subtract:
		return .ReverseSubtract
	case .Max:
		return .Max
	}
	return .Add
}

@(private = "file")
blend_factor :: proc(factor: mln_gfx.Color_Blend_Factor_Type) -> MTL.BlendFactor {
	switch factor {
	case .Zero:
		return .Zero
	case .One:
		return .One
	case .Src_Color:
		return .SourceColor
	case .One_Minus_Src_Color:
		return .OneMinusSourceColor
	case .Src_Alpha:
		return .SourceAlpha
	case .One_Minus_Src_Alpha:
		return .OneMinusSourceAlpha
	case .Dst_Alpha:
		return .DestinationAlpha
	case .One_Minus_Dst_Alpha:
		return .OneMinusDestinationAlpha
	case .Dst_Color:
		return .DestinationColor
	case .One_Minus_Dst_Color:
		return .OneMinusDestinationColor
	case .Src_Alpha_Saturate:
		return .SourceAlphaSaturated
	case .Constant_Color:
		return .BlendColor
	case .One_Minus_Constant_Color:
		return .OneMinusBlendColor
	case .Constant_Alpha:
		return .BlendAlpha
	case .One_Minus_Constant_Alpha:
		return .OneMinusBlendAlpha
	}
	return .Zero
}

@(private)
map_compare_func :: proc(func: mln_gfx.Compare_Function) -> MTL.CompareFunction {
	switch func {
	case .Never:
		return .Never
	case .Less:
		return .Less
	case .Equal:
		return .Equal
	case .Less_Equal:
		return .LessEqual
	case .Greater:
		return .Greater
	case .Not_Equal:
		return .NotEqual
	case .Greater_Equal:
		return .GreaterEqual
	case .Always:
		return .Always
	}
	return .Never
}

@(private)
map_operation :: proc(op: mln_gfx.Stencil_Op_Type) -> MTL.StencilOperation {
	switch op {
	case .Zero:
		return .Zero
	case .Keep:
		return .Keep
	case .Replace:
		return .Replace
	case .Increment:
		return .IncrementClamp
	case .Decrement:
		return .DecrementClamp
	case .Invert:
		return .Invert
	case .Increment_Wrap:
		return .IncrementWrap
	case .Decrement_Wrap:
		return .DecrementWrap
	}
	return .Keep
}

@(private)
map_cull_mode :: proc(side: mln_gfx.Cull_Face_Side_Type) -> MTL.CullMode {
	switch side {
	case .Front:
		return .Front
	case .Back:
		return .Back
	case .Front_And_Back:
		return .None
	}
	return .None
}

@(private)
map_winding_mode :: proc(winding: mln_gfx.Cull_Face_Winding_Type) -> MTL.Winding {
	switch winding {
	case .Clockwise:
		return .Clockwise
	case .Counter_Clockwise:
		return .CounterClockwise
	}
	return .Clockwise
}

// The primitive of `mode`; `ok` is false for the fans and loops Metal lacks.
@(private)
primitive_type :: proc(mode: mln_gfx.Draw_Mode_Type) -> (primitive: MTL.PrimitiveType, ok: bool) {
	switch mode {
	case .Points:
		return .Point, true
	case .Lines:
		return .Line, true
	case .Line_Strip:
		return .LineStrip, true
	case .Triangles:
		return .Triangle, true
	case .Triangle_Strip:
		return .TriangleStrip, true
	case .Line_Loop, .Triangle_Fan:
		return {}, false
	}
	return {}, false
}

@(private)
vertex_format :: proc(kind: mln_gfx.Attribute_Data_Type) -> MTL.VertexFormat {
	switch kind {
	case .Byte:
		return .Char
	case .Byte2:
		return .Char2
	case .Byte3:
		return .Char3
	case .Byte4:
		return .Char4
	case .U_Byte:
		return .UChar
	case .U_Byte2:
		return .UChar2
	case .U_Byte3:
		return .UChar3
	case .U_Byte4:
		return .UChar4
	case .U_Byte4_Normalized:
		return .UChar4Normalized
	case .Short:
		return .Short
	case .Short2:
		return .Short2
	case .Short3:
		return .Short3
	case .Short4:
		return .Short4
	case .U_Short:
		return .UShort
	case .U_Short2:
		return .UShort2
	case .U_Short3:
		return .UShort3
	case .U_Short4:
		return .UShort4
	case .Int:
		return .Int
	case .Int2:
		return .Int2
	case .Int3:
		return .Int3
	case .Int4:
		return .Int4
	case .U_Int:
		return .UInt
	case .U_Int2:
		return .UInt2
	case .U_Int3:
		return .UInt3
	case .U_Int4:
		return .UInt4
	case .Float:
		return .Float
	case .Float2:
		return .Float2
	case .Float3:
		return .Float3
	case .Float4:
		return .Float4
	}
	return .Invalid
}

// The format of textures of `native`, `ok` false for a format the interface has
// no name for.
@(private)
texture_format :: proc(native: MTL.PixelFormat) -> (format: mln_gfx.Texture_Format, ok: bool) {
	for candidate in mln_gfx.TEXTURE_FORMAT_ALL {
		if pixel_format(candidate) == native {
			return candidate, true
		}
	}
	return {}, false
}

// A descriptor of a 2D texture of `size` pixels, neither of them zero. It's
// made with `alloc`/`init`: the factory methods would leave it in the
// caller's autorelease pool. Strong (+1): the caller releases it.
@(private)
texture_descriptor :: proc(format: MTL.PixelFormat, size: mln_gfx.Size) -> ^MTL.TextureDescriptor {
	descriptor := MTL.TextureDescriptor.alloc()->init()
	descriptor->setPixelFormat(format)
	// The size isn't zero, and a texture past the device's limits fails to be
	// made.
	descriptor->setWidth(NS.UInteger(size.width))
	descriptor->setHeight(NS.UInteger(size.height))
	return descriptor
}

@(private)
pixel_format :: proc(format: mln_gfx.Texture_Format) -> MTL.PixelFormat {
	switch format {
	case .R8_Unorm:
		return .R8Unorm
	case .Rg8_Unorm:
		return .RG8Unorm
	case .R16_Float:
		return .R16Float
	case .R32_Float:
		return .R32Float
	case .Rgba8_Unorm:
		return .RGBA8Unorm
	case .Rgba8_Unorm_Srgb:
		return .RGBA8Unorm_sRGB
	case .Bgra8_Unorm:
		return .BGRA8Unorm
	case .Bgra8_Unorm_Srgb:
		return .BGRA8Unorm_sRGB
	case .Rgb10a2_Unorm:
		return .RGB10A2Unorm
	case .Rgba16_Float:
		return .RGBA16Float
	case .Rgba32_Float:
		return .RGBA32Float
	case .Depth16_Unorm:
		return .Depth16Unorm
	case .Depth32_Float:
		return .Depth32Float
	case .Depth24_Plus_Stencil8, .Depth32_Float_Stencil8:
		// Apple GPUs have no 24-bit depth format.
		return .Depth32Float_Stencil8
	}
	return .Invalid
}

@(private)
store_action :: proc(store: mln_gfx.Store_Op) -> MTL.StoreAction {
	switch store {
	case .Store:
		return .Store
	case .Discard:
		return .DontCare
	}
	return .Store
}

// The store action of a color attachment, which `resolves` where the pass has a
// resolve target.
@(private)
color_store_action :: proc(store: mln_gfx.Store_Op, resolves: bool) -> MTL.StoreAction {
	if !resolves {
		return store_action(store)
	}
	return .MultisampleResolve if store == .Discard else .StoreAndMultisampleResolve
}

@(private)
has_stencil :: proc(format: MTL.PixelFormat) -> bool {
	#partial switch format {
	case .Depth32Float_Stencil8, .Depth24Unorm_Stencil8, .Stencil8, .X32_Stencil8, .X24_Stencil8:
		return true
	}
	return false
}
