package mln_backends_gl

// The GL enums of the renderer's types.

import mln_gfx "mln:gfx"

@(private)
@(require_results)
draw_mode :: proc(value: mln_gfx.Draw_Mode_Type) -> u32 {
	switch value {
	case .Points:
		return GL_POINTS
	case .Lines:
		return GL_LINES
	case .Line_Loop:
		return GL_LINE_LOOP
	case .Line_Strip:
		return GL_LINE_STRIP
	case .Triangles:
		return GL_TRIANGLES
	case .Triangle_Strip:
		return GL_TRIANGLE_STRIP
	case .Triangle_Fan:
		return GL_TRIANGLE_FAN
	}
	return GL_TRIANGLES
}

@(private)
@(require_results)
color_blend_equation :: proc(value: mln_gfx.Color_Blend_Equation_Type) -> u32 {
	switch value {
	case .Add:
		return GL_FUNC_ADD
	case .Subtract:
		return GL_FUNC_SUBTRACT
	case .Reverse_Subtract:
		return GL_FUNC_REVERSE_SUBTRACT
	case .Max:
		return GL_MAX
	}
	return GL_FUNC_ADD
}

@(private)
@(require_results)
color_blend_factor :: proc(value: mln_gfx.Color_Blend_Factor_Type) -> u32 {
	switch value {
	case .Zero:
		return GL_ZERO
	case .One:
		return GL_ONE
	case .Src_Color:
		return GL_SRC_COLOR
	case .One_Minus_Src_Color:
		return GL_ONE_MINUS_SRC_COLOR
	case .Dst_Color:
		return GL_DST_COLOR
	case .One_Minus_Dst_Color:
		return GL_ONE_MINUS_DST_COLOR
	case .Src_Alpha:
		return GL_SRC_ALPHA
	case .One_Minus_Src_Alpha:
		return GL_ONE_MINUS_SRC_ALPHA
	case .Dst_Alpha:
		return GL_DST_ALPHA
	case .One_Minus_Dst_Alpha:
		return GL_ONE_MINUS_DST_ALPHA
	case .Constant_Color:
		return GL_CONSTANT_COLOR
	case .One_Minus_Constant_Color:
		return GL_ONE_MINUS_CONSTANT_COLOR
	case .Constant_Alpha:
		return GL_CONSTANT_ALPHA
	case .One_Minus_Constant_Alpha:
		return GL_ONE_MINUS_CONSTANT_ALPHA
	case .Src_Alpha_Saturate:
		return GL_SRC_ALPHA_SATURATE
	}
	return GL_ONE
}

@(private)
@(require_results)
compare_function :: proc(value: mln_gfx.Compare_Function) -> u32 {
	switch value {
	case .Never:
		return GL_NEVER
	case .Less:
		return GL_LESS
	case .Equal:
		return GL_EQUAL
	case .Less_Equal:
		return GL_LEQUAL
	case .Greater:
		return GL_GREATER
	case .Not_Equal:
		return GL_NOTEQUAL
	case .Greater_Equal:
		return GL_GEQUAL
	case .Always:
		return GL_ALWAYS
	}
	return GL_ALWAYS
}

@(private)
@(require_results)
stencil_op :: proc(value: mln_gfx.Stencil_Op_Type) -> u32 {
	switch value {
	case .Zero:
		return GL_ZERO
	case .Keep:
		return GL_KEEP
	case .Replace:
		return GL_REPLACE
	case .Increment:
		return GL_INCR
	case .Decrement:
		return GL_DECR
	case .Invert:
		return GL_INVERT
	case .Increment_Wrap:
		return GL_INCR_WRAP
	case .Decrement_Wrap:
		return GL_DECR_WRAP
	}
	return GL_KEEP
}

@(private)
@(require_results)
cull_face_side :: proc(value: mln_gfx.Cull_Face_Side_Type) -> u32 {
	switch value {
	case .Front:
		return GL_FRONT
	case .Back:
		return GL_BACK
	case .Front_And_Back:
		return GL_FRONT_AND_BACK
	}
	return GL_BACK
}

@(private)
@(require_results)
cull_face_winding :: proc(value: mln_gfx.Cull_Face_Winding_Type) -> u32 {
	return GL_CW if value == .Clockwise else GL_CCW
}

@(private)
@(require_results)
texture_filter :: proc(value: mln_gfx.Texture_Filter_Type) -> i32 {
	return GL_NEAREST if value == .Nearest else GL_LINEAR
}

@(private)
@(require_results)
texture_wrap :: proc(value: mln_gfx.Texture_Wrap_Type) -> i32 {
	return GL_CLAMP_TO_EDGE if value == .Clamp else GL_REPEAT
}

// How `glVertexAttribPointer` reads an attribute.
@(private)
Attribute_Format :: struct {
	components: i32,
	kind:       u32,
	normalized: bool,
}

@(private)
@(require_results)
attribute_format :: proc(value: mln_gfx.Attribute_Data_Type) -> Attribute_Format {
	switch value {
	case .Byte:
		return {1, GL_BYTE, false}
	case .Byte2:
		return {2, GL_BYTE, false}
	case .Byte3:
		return {3, GL_BYTE, false}
	case .Byte4:
		return {4, GL_BYTE, false}
	case .U_Byte:
		return {1, GL_UNSIGNED_BYTE, false}
	case .U_Byte2:
		return {2, GL_UNSIGNED_BYTE, false}
	case .U_Byte3:
		return {3, GL_UNSIGNED_BYTE, false}
	case .U_Byte4:
		return {4, GL_UNSIGNED_BYTE, false}
	case .U_Byte4_Normalized:
		return {4, GL_UNSIGNED_BYTE, true}
	case .Short:
		return {1, GL_SHORT, false}
	case .Short2:
		return {2, GL_SHORT, false}
	case .Short3:
		return {3, GL_SHORT, false}
	case .Short4:
		return {4, GL_SHORT, false}
	case .U_Short:
		return {1, GL_UNSIGNED_SHORT, false}
	case .U_Short2:
		return {2, GL_UNSIGNED_SHORT, false}
	case .U_Short3:
		return {3, GL_UNSIGNED_SHORT, false}
	case .U_Short4:
		return {4, GL_UNSIGNED_SHORT, false}
	case .Int:
		return {1, GL_INT, false}
	case .Int2:
		return {2, GL_INT, false}
	case .Int3:
		return {3, GL_INT, false}
	case .Int4:
		return {4, GL_INT, false}
	case .U_Int:
		return {1, GL_UNSIGNED_INT, false}
	case .U_Int2:
		return {2, GL_UNSIGNED_INT, false}
	case .U_Int3:
		return {3, GL_UNSIGNED_INT, false}
	case .U_Int4:
		return {4, GL_UNSIGNED_INT, false}
	case .Float:
		return {1, GL_FLOAT, false}
	case .Float2:
		return {2, GL_FLOAT, false}
	case .Float3:
		return {3, GL_FLOAT, false}
	case .Float4:
		return {4, GL_FLOAT, false}
	}
	return {}
}
