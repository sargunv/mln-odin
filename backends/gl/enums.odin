package mln_backends_gl

// The GL enums of the renderer's types.

import mln_gfx "mln:gfx"

// The types of a vertex attribute's components. `vendor:OpenGL` has them too,
// but doesn't build for browsers.
@(private)
GL_BYTE :: 0x1400
@(private)
GL_UNSIGNED_BYTE :: 0x1401
@(private)
GL_SHORT :: 0x1402
@(private)
GL_UNSIGNED_SHORT :: 0x1403
@(private)
GL_INT :: 0x1404
@(private)
GL_UNSIGNED_INT :: 0x1405
@(private)
GL_FLOAT :: 0x1406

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
