package mln_backends_gl// lint: os-token (WebGL2 is a browser's)

// What a `Gl_Gpu` has and does in a browser alone.

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// WebGL has no dmabufs.
@(private)
Dma_Buf_Imports :: struct {}

// Whether the browser lost the context since the backend was made. Its GL objects are gone,
// even once the browser restores the context, and nothing it draws shows.
@(require_results)
renderer_backend_context_lost :: proc(self: ^Renderer_Backend) -> bool {
	return web_context_is_lost(self.gpu.gl_context.platform)
}

// The backend's `WebGL2RenderingContext`, for the host to draw with before the backend's
// next frame, which sets the GL state that it needs again. Borrowed: valid while the backend
// lives.
@(require_results)
renderer_backend_webgl2 :: proc(self: ^Renderer_Backend) -> web.Object {
	webgl2 := web_context_webgl2(self.gpu.gl_context.platform)
	webgl2_forget_user(webgl2)
	return webgl2
}

// Takes a host's `WebGLTexture` of `desc`'s size, format, usage and mips as a texture of
// this backend that passes draw into. Destroying it forgets it; the texture stays the
// host's.
@(private)
gl_gpu_import_web_texture :: proc(
	self: ^Gl_Gpu,
	texture: web.Object,
	desc: ^mln_gfx.Texture_Desc,
) -> mln_gfx.Texture_Id {
	gl_gpu_enter(self)
	object := Object_Texture {
		name  = texture_import(texture),
		owned = true,
		hosts = true,
	}
	return gl_gpu_insert_texture(self, object, desc)
}

// Writes from the `Uint8Array`, with one `bufferData` where that is all of a new buffer's
// bytes, except to a storage or uniform buffer, whose bytes are kept in the module's memory.
@(private)
gl_gpu_write_buffer_from_host :: proc(
	gpu: ^mln_gfx.Gpu,
	buffer: mln_gfx.Buffer_Id,
	offset: u64,
	bytes_: web.Object,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.buffers, buffer) or_return
	length := web.bytes_size(bytes_)
	padded := support.next_multiple_of(length, 4)
	mln_gfx.check_write(offset, padded, entry.size) or_return
	object, is_buffer := entry.object.(u32)
	if !is_buffer || entry.usage == .Uniform {
		copied := make([]u8, padded, context.temp_allocator)
		web.bytes_copy(bytes_, 0, copied[:length])
		return gl_gpu_write_buffer(gpu, buffer, offset, copied)
	}
	gl_gpu_current(self)
	gl := &self.gl_context.gl
	target := buffer_target(entry.usage)
	if !entry.allocated && offset == 0 && length > 0 && u64(length) == entry.size {
		entry.allocated = true
		gl.BindBuffer(target, object)
		buffer_fill(target, bytes_, GL_STATIC_DRAW)
		return nil
	}
	buffer_allocate(entry, gl, &self.gl_context.state)
	gl.BindBuffer(target, object)
	buffer_write(target, i32(offset), bytes_)
	// Zeros over the rest of the last word.
	zeros: [4]u8
	if padded > length {
		gl.BufferSubData(target, int(offset) + length, padded - length, raw_data(zeros[:]))
	}
	return nil
}

// Writes the `ImageBitmap` with `texSubImage2D`, which takes its texels as they are.
@(private)
gl_gpu_write_texture_from_bitmap :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	x, y: u32,
	bitmap: web.Object,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if !entry.usage.sampled || entry.format != .Rgba8_Unorm {
		return mln_gfx.Gpu_Error_Invalid("a bitmap written to a texture that isn't sampled RGBA8")
	}
	size: [2]u32
	bitmap_size(bitmap, &size)
	if size.x == 0 || size.y == 0 {
		return mln_gfx.Gpu_Error_Invalid("a bitmap that was closed or transferred")
	}
	if u64(x) + u64(size.x) > u64(entry.size.width) || u64(y) + u64(size.y) > u64(entry.size.height) {
		return mln_gfx.Gpu_Error_Invalid("a bitmap written outside its texture")
	}
	name := texture_object_name(entry.object)
	if name == 0 {
		return mln_gfx.Gpu_Error_Invalid("a write to a framebuffer")
	}
	_, layout, kind, _ := texture_format(entry.format)
	gl_gpu_current(self)
	state_activate_texture(&self.gl_context.state, &self.gl_context.gl, 0, name)
	texture_write_bitmap(x, y, layout, kind, bitmap)
	return nil
}
