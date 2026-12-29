#+build !darwin
package mln_backends_glsl

// The packs are made where the system has a Brotli encoder.
@(private)
compress :: proc(content: []u8, allocator := context.allocator) -> (compressed: []u8, err: Maybe(string)) {
	return nil, "Vulkan shader packs are made on macOS, whose Brotli encoder compresses them"
}
