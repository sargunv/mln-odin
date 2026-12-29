package mln_backends_vulkan

import mln_gfx "mln:gfx"
import vk "vendor:vulkan"

// The Vulkan values of the `Gpu` interface's vertex formats and pipeline state.

@(private, rodata)
VERTEX_FORMATS := [mln_gfx.Attribute_Data_Type]vk.Format {
	.Byte               = .R8_SINT,
	.Byte2              = .R8G8_SINT,
	.Byte3              = .R8G8B8_SINT,
	.Byte4              = .R8G8B8A8_SINT,
	.U_Byte             = .R8_UINT,
	.U_Byte2            = .R8G8_UINT,
	.U_Byte3            = .R8G8B8_UINT,
	.U_Byte4            = .R8G8B8A8_UINT,
	.Short              = .R16_SINT,
	.Short2             = .R16G16_SINT,
	.Short3             = .R16G16B16_SINT,
	.Short4             = .R16G16B16A16_SINT,
	.U_Short            = .R16_UINT,
	.U_Short2           = .R16G16_UINT,
	.U_Short3           = .R16G16B16_UINT,
	.U_Short4           = .R16G16B16A16_UINT,
	.Int                = .R32_SINT,
	.Int2               = .R32G32_SINT,
	.Int3               = .R32G32B32_SINT,
	.Int4               = .R32G32B32A32_SINT,
	.U_Int              = .R32_UINT,
	.U_Int2             = .R32G32_UINT,
	.U_Int3             = .R32G32B32_UINT,
	.U_Int4             = .R32G32B32A32_UINT,
	.Float              = .R32_SFLOAT,
	.Float2             = .R32G32_SFLOAT,
	.Float3             = .R32G32B32_SFLOAT,
	.Float4             = .R32G32B32A32_SFLOAT,
	.U_Byte4_Normalized = .R8G8B8A8_UNORM,
}

@(private, rodata)
PRIMITIVE_TOPOLOGIES := [mln_gfx.Draw_Mode_Type]vk.PrimitiveTopology {
	.Points         = .POINT_LIST,
	.Lines          = .LINE_LIST,
	.Line_Loop      = .LINE_STRIP,
	.Line_Strip     = .LINE_STRIP,
	.Triangles      = .TRIANGLE_LIST,
	.Triangle_Strip = .TRIANGLE_STRIP,
	.Triangle_Fan   = .TRIANGLE_FAN,
}

@(private, rodata)
CULL_MODES := [mln_gfx.Cull_Face_Side_Type]vk.CullModeFlags {
	.Front          = {.FRONT},
	.Back           = {.BACK},
	.Front_And_Back = {.FRONT, .BACK},
}

@(private, rodata)
FRONT_FACES := [mln_gfx.Cull_Face_Winding_Type]vk.FrontFace {
	.Clockwise         = .CLOCKWISE,
	.Counter_Clockwise = .COUNTER_CLOCKWISE,
}

@(private, rodata)
BLEND_OPS := [mln_gfx.Color_Blend_Equation_Type]vk.BlendOp {
	.Add              = .ADD,
	.Subtract         = .SUBTRACT,
	.Reverse_Subtract = .REVERSE_SUBTRACT,
	.Max              = .MAX,
}

@(private, rodata)
BLEND_FACTORS := [mln_gfx.Color_Blend_Factor_Type]vk.BlendFactor {
	.Zero                     = .ZERO,
	.One                      = .ONE,
	.Src_Color                = .SRC_COLOR,
	.One_Minus_Src_Color      = .ONE_MINUS_SRC_COLOR,
	.Src_Alpha                = .SRC_ALPHA,
	.One_Minus_Src_Alpha      = .ONE_MINUS_SRC_ALPHA,
	.Dst_Alpha                = .DST_ALPHA,
	.One_Minus_Dst_Alpha      = .ONE_MINUS_DST_ALPHA,
	.Dst_Color                = .DST_COLOR,
	.One_Minus_Dst_Color      = .ONE_MINUS_DST_COLOR,
	.Src_Alpha_Saturate       = .SRC_ALPHA_SATURATE,
	.Constant_Color           = .CONSTANT_COLOR,
	.One_Minus_Constant_Color = .ONE_MINUS_CONSTANT_COLOR,
	.Constant_Alpha           = .CONSTANT_ALPHA,
	.One_Minus_Constant_Alpha = .ONE_MINUS_CONSTANT_ALPHA,
}

@(private, rodata)
COMPARE_OPS := [mln_gfx.Compare_Function]vk.CompareOp {
	.Never         = .NEVER,
	.Less          = .LESS,
	.Equal         = .EQUAL,
	.Less_Equal    = .LESS_OR_EQUAL,
	.Greater       = .GREATER,
	.Not_Equal     = .NOT_EQUAL,
	.Greater_Equal = .GREATER_OR_EQUAL,
	.Always        = .ALWAYS,
}

@(private, rodata)
STENCIL_OPS := [mln_gfx.Stencil_Op_Type]vk.StencilOp {
	.Zero           = .ZERO,
	.Keep           = .KEEP,
	.Replace        = .REPLACE,
	.Increment      = .INCREMENT_AND_CLAMP,
	.Decrement      = .DECREMENT_AND_CLAMP,
	.Invert         = .INVERT,
	.Increment_Wrap = .INCREMENT_AND_WRAP,
	.Decrement_Wrap = .DECREMENT_AND_WRAP,
}
