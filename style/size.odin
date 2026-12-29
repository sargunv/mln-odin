package mln_style

// A width/height pair in (logical or physical) pixels.
// derive(Wire)
Size :: struct {
	width:  u32,
	height: u32,
}

// The area, in square pixels.
@(require_results)
size_area :: proc(s: Size) -> u64 {
	return u64(s.width) * u64(s.height)
}

@(require_results)
size_aspect_ratio :: proc(s: Size) -> f32 {
	return f32(s.width) / f32(s.height)
}

@(require_results)
size_is_empty :: proc(s: Size) -> bool {
	return s.width == 0 || s.height == 0
}
