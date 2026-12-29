package mln_gfx

Primitive_Type :: enum u8 {
	Point,
	Line,
	Triangle,
}

// derive(Debug)
Draw_Mode_Type :: enum u8 {
	Points,
	Lines,
	Line_Loop,
	Line_Strip,
	Triangles,
	Triangle_Strip,
	Triangle_Fan,
}

// The type and the number of the components of a vertex attribute.
// derive(Debug)
Attribute_Data_Type :: enum u8 {
	Byte,
	Byte2,
	Byte3,
	Byte4,
	U_Byte,
	U_Byte2,
	U_Byte3,
	U_Byte4,
	Short,
	Short2,
	Short3,
	Short4,
	U_Short,
	U_Short2,
	U_Short3,
	U_Short4,
	Int,
	Int2,
	Int3,
	Int4,
	U_Int,
	U_Int2,
	U_Int3,
	U_Int4,
	Float,
	Float2,
	Float3,
	Float4,
	U_Byte4_Normalized,
}

// The bytes a value of the type takes in a vertex buffer.
@(require_results)
attribute_data_type_stride :: proc(t: Attribute_Data_Type) -> int {
	switch t {
	case .Byte, .U_Byte:
		return 1
	case .Byte2, .U_Byte2, .Short, .U_Short:
		return 2
	case .Byte3, .U_Byte3:
		return 3
	case .Byte4, .U_Byte4, .U_Byte4_Normalized, .Short2, .U_Short2, .Int, .U_Int, .Float:
		return 4
	case .Short3, .U_Short3:
		return 6
	case .Short4, .U_Short4, .Int2, .U_Int2, .Float2:
		return 8
	case .Int3, .U_Int3, .Float3:
		return 12
	case .Int4, .U_Int4, .Float4:
		return 16
	}
	return 0
}
