package mln_gfx

// A width and height in pixels: of a frame, a render target or a texture.
Size :: struct {
	width:  u32,
	height: u32,
}

// Whether the size has no pixels.
@(require_results)
size_is_empty :: proc(s: Size) -> bool {
	return s.width == 0 || s.height == 0
}
