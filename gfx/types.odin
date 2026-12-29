package mln_gfx

// Color blending equation type
Color_Blend_Equation_Type :: enum u8 {
	// O = sS + dD
	Add,
	// O = sS - dD
	Subtract,
	// O = dD - sS
	Reverse_Subtract,
	// O = max(S, D), whatever the factors
	Max,
}

// Color blending factor type
// derive(Debug)
Color_Blend_Factor_Type :: enum u8 {
	Zero,
	One,
	Src_Color,
	One_Minus_Src_Color,
	Src_Alpha,
	One_Minus_Src_Alpha,
	Dst_Alpha,
	One_Minus_Dst_Alpha,
	Dst_Color,
	One_Minus_Dst_Color,
	Src_Alpha_Saturate,
	Constant_Color,
	One_Minus_Constant_Color,
	Constant_Alpha,
	One_Minus_Constant_Alpha,
}

// Comparison function for depth and stencil tests.
// derive(Debug)
Compare_Function :: enum u8 {
	Never,
	Less,
	Equal,
	Less_Equal,
	Greater,
	Not_Equal,
	Greater_Equal,
	Always,
}

// Depth buffer masking type
Depth_Mask_Type :: enum {
	// The depth buffer is not written to
	Read_Only  = 0,
	// The depth buffer is updated by the new fragments' depth
	Read_Write = 1,
}

// Stencil operation type
// derive(Debug)
Stencil_Op_Type :: enum u8 {
	Zero,
	Keep,
	Replace,
	Increment,
	Decrement,
	Invert,
	Increment_Wrap,
	Decrement_Wrap,
}

// Cull face side
// derive(Debug)
Cull_Face_Side_Type :: enum u8 {
	Front,
	Back,
	Front_And_Back,
}

// Define the orientation of front facing polygons
// derive(Debug)
Cull_Face_Winding_Type :: enum u8 {
	Clockwise,
	Counter_Clockwise,
}

// Texture pixel type
Texture_Pixel_Type :: enum u8 {
	Rgba,
	Alpha,
	Stencil,
	Depth,
	Luminance,
}

// Texture channel data type
Texture_Channel_Data_Type :: enum u8 {
	Unsigned_Byte,
	Half_Float,
	Float,
}

// Texture filter type
// derive(Debug)
Texture_Filter_Type :: enum {
	Nearest,
	Linear,
}

// Texture wrap mode
// derive(Debug)
Texture_Wrap_Type :: enum {
	Clamp,
	Repeat,
}
