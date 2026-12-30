package mln_gfx

// A color of four floats, each 0 to 1 in a draw's color space: a clear's
// color or a blend's constant.
Rgba :: struct {
	r: f32,
	g: f32,
	b: f32,
	a: f32,
}

// No color and no coverage: all four zero.
RGBA_TRANSPARENT :: Rgba{0.0, 0.0, 0.0, 0.0}

// The factors of a linear blend. The equation is the `Blend_Function`
// variant that holds them.
Linear_Blend :: struct {
	src_factor: Color_Blend_Factor_Type,
	dst_factor: Color_Blend_Factor_Type,
}

// A blend equation and its factors.
Blend_Function :: union #no_nil {
	Blend_Function_Replace,
	Blend_Function_Add,
	Blend_Function_Subtract,
	Blend_Function_Reverse_Subtract,
	// The greater of the source and the destination, in each channel.
	Blend_Function_Max,
}
Blend_Function_Replace :: struct {}
Blend_Function_Add :: distinct Linear_Blend
Blend_Function_Subtract :: distinct Linear_Blend
Blend_Function_Reverse_Subtract :: distinct Linear_Blend
// The greater of the source and the destination, in each channel.
Blend_Function_Max :: struct {}

@(private)
@(require_results)
blend_function_which :: proc(f: Blend_Function) -> int {
	switch _ in f {
	case Blend_Function_Replace:
		return 0
	case Blend_Function_Add:
		return 1
	case Blend_Function_Subtract:
		return 2
	case Blend_Function_Reverse_Subtract:
		return 3
	case Blend_Function_Max:
		return 4
	}
	return 0
}

// The equation that combines the factors: `Replace` adds.
@(require_results)
blend_function_equation :: proc(f: Blend_Function) -> Color_Blend_Equation_Type {
	switch _ in f {
	case Blend_Function_Replace, Blend_Function_Add:
		return .Add
	case Blend_Function_Subtract:
		return .Subtract
	case Blend_Function_Reverse_Subtract:
		return .Reverse_Subtract
	case Blend_Function_Max:
		return .Max
	}
	return .Add
}

// The source blend factor (`One` for `Replace` and for `Max`, which
// reads none).
@(require_results)
blend_function_src_factor :: proc(f: Blend_Function) -> Color_Blend_Factor_Type {
	switch b in f {
	case Blend_Function_Replace, Blend_Function_Max:
		return .One
	case Blend_Function_Add:
		return b.src_factor
	case Blend_Function_Subtract:
		return b.src_factor
	case Blend_Function_Reverse_Subtract:
		return b.src_factor
	}
	return .One
}

// The destination blend factor (`Zero` for `Replace`; `One` for `Max`,
// which reads none).
@(require_results)
blend_function_dst_factor :: proc(f: Blend_Function) -> Color_Blend_Factor_Type {
	switch b in f {
	case Blend_Function_Replace:
		return .Zero
	case Blend_Function_Max:
		return .One
	case Blend_Function_Add:
		return b.dst_factor
	case Blend_Function_Subtract:
		return b.dst_factor
	case Blend_Function_Reverse_Subtract:
		return b.dst_factor
	}
	return .Zero
}

Mask :: struct {
	r: bool,
	g: bool,
	b: bool,
	a: bool,
}

// How a draw's colors blend into its target, and the channels it writes. The
// zero value writes none.
Color_Mode :: struct {
	blend_function: Blend_Function,
	blend_color:    Rgba,
	mask:           Mask,
}

@(private = "file")
MASK_ALL :: Mask {
	r = true,
	g = true,
	b = true,
	a = true,
}

COLOR_MODE_UNBLENDED :: Color_Mode {
	mask = MASK_ALL,
}

COLOR_MODE_ALPHA_BLENDED :: Color_Mode {
	blend_function = Blend_Function_Add{src_factor = .One, dst_factor = .One_Minus_Src_Alpha},
	mask = MASK_ALL,
}

// Screen adds each source channel in proportion to how far the
// destination channel is from white. Alpha combines as source over.
COLOR_MODE_SCREEN :: Color_Mode {
	blend_function = Blend_Function_Add{src_factor = .One, dst_factor = .One_Minus_Src_Color},
	mask = MASK_ALL,
}

// Premultiplied destination over source, including the alpha channel.
COLOR_MODE_DESTINATION_OVER :: Color_Mode {
	blend_function = Blend_Function_Add{src_factor = .One_Minus_Dst_Alpha, dst_factor = .One},
	mask = MASK_ALL,
}

COLOR_MODE_ADDITIVE :: Color_Mode {
	blend_function = Blend_Function_Add{src_factor = .One, dst_factor = .One},
	mask = MASK_ALL,
}

// Keeps the greater of what is drawn and what was there, in each
// channel.
COLOR_MODE_MAX :: Color_Mode {
	blend_function = Blend_Function_Max{},
	mask           = MASK_ALL,
}

// A hash of the mode, for a pipeline cache key.
@(require_results)
color_mode_hash :: proc(m: ^Color_Mode) -> u64 {
	return hash_(
		[]u64 {
			u64(blend_function_which(m.blend_function)),
			u64(transmute(u32)m.blend_color.r),
			u64(transmute(u32)m.blend_color.g),
			u64(transmute(u32)m.blend_color.b),
			u64(transmute(u32)m.blend_color.a),
			u64(m.mask.r),
			u64(m.mask.g),
			u64(m.mask.b),
			u64(m.mask.a),
		},
	)
}
