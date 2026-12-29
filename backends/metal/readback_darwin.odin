package mln_backends_metal

// Readbacks blit a texture into shared memory, which reads private textures
// too, where `getBytes` would need a synchronized managed texture.

import NS "core:sys/darwin/Foundation"
import mln_gfx "mln:gfx"
import MTL "vendor:darwin/Metal"

// Encodes a copy of `region` of `texture`, which is inside it, into
// `buffer`, rows `bytes_per_row` apart. False if the command buffer has no
// blit encoder to give.
@(private)
encode_region_copy :: proc(
	command_buffer: ^MTL.CommandBuffer,
	texture: ^MTL.Texture,
	region: mln_gfx.Texture_Region,
	bytes_per_row: int,
	buffer: ^MTL.Buffer,
) -> bool {
	width, height := int(region.size.width), int(region.size.height)
	assert(int(buffer->length()) >= bytes_per_row * height)
	blit := command_buffer->blitCommandEncoder()
	if blit == nil {
		return false
	}
	blit->copyFromTexture(
		texture,
		0,
		0,
		MTL.Origin{x = NS.UInteger(region.x), y = NS.UInteger(region.y), z = 0},
		MTL.Size{width = NS.UInteger(width), height = NS.UInteger(height), depth = 1},
		buffer,
		0,
		NS.UInteger(bytes_per_row),
		NS.UInteger(bytes_per_row * height),
	)
	blit->endEncoding()
	return true
}

// The first `length` bytes of a shared buffer that no GPU work writes.
// Borrowed: valid while the buffer lives and no GPU work writes it.
@(private)
buffer_bytes :: proc(buffer: ^MTL.Buffer, length: int) -> []u8 {
	assert(int(buffer->length()) >= length)
	// The buffer is shared memory of at least `length` bytes, and no GPU work
	// writes it while the slice lives.
	return ([^]u8)(buffer->contents())[:length]
}
