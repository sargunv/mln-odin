package mln_gfx

import "base:runtime"
import "core:strings"

import "mln:support"
import web "mln:sys/web"

// A GPU backend. It owns what its `create_*` calls make, until
// `gpu_destroy`.
//
// An id names a resource of the backend that made it, which keeps it in a
// `Slot_Map`. Another backend's id names nothing there: a call that names
// one fails with `Gpu_Error_Unknown_Id`, and destroying it does nothing.
//
// The caller destroys what was made of a resource before the resource:
// pipelines before their shader, and bindings and geometry before the
// buffers, textures, samplers and shader they were made of. In debug
// builds, destroying a resource that live pipelines, bindings or geometry
// were made of fails with `Gpu_Error_In_Use` and keeps it, as every
// backend checks with `Dependents`; release builds don't
// check, and a draw with what was made of a destroyed resource is then
// the caller's error.
//
// A destroyed resource's id is invalid from the call on: a later call that
// names it fails with `Gpu_Error_Unknown_Id`, and destroying it again
// does nothing. The backend keeps the native object alive while the work
// recorded before the call, flushed or not, still reads it.
//
// A draw reads what the buffers and textures it binds hold when the work
// is flushed, or what they held when it was recorded, for each write since
// it was recorded; work flushed later reads what the writes wrote. A write
// made while a pass is open, to a texture or to a buffer that isn't
// `Uniform` or `Storage`, reaches the work after the pass, but the pass's
// later draws may read what it held before.
//
// Each backend's own type embeds a `Gpu` and points it at the backend's
// vtable.
Gpu :: struct {
	vtable: ^Gpu_VTable,
}

// The procs of a backend. Call them through `gpu_<name>`, which stands in for a
// nil slot.
Gpu_VTable :: struct {
	caps:                      proc(gpu: ^Gpu) -> ^Caps,
	// Optional: true without it.
	preserves_alpha:           proc(gpu: ^Gpu, color: Texture_Id) -> bool,
	create_buffer:             proc(gpu: ^Gpu, desc: ^Buffer_Desc) -> (id: Buffer_Id, err: Gpu_Error),
	write_buffer:              proc(gpu: ^Gpu, buffer: Buffer_Id, offset: u64, data: []u8) -> Gpu_Error,
	// Optional, and a browser's alone: without it the call goes through the
	// module's memory.
	write_buffer_from_host:    proc(gpu: ^Gpu, buffer: Buffer_Id, offset: u64, bytes: web.Object) -> Gpu_Error,
	create_texture:            proc(gpu: ^Gpu, desc: ^Texture_Desc) -> (id: Texture_Id, err: Gpu_Error),
	write_texture:             proc(gpu: ^Gpu, texture: Texture_Id, region: Texture_Region, data: []u8) -> Gpu_Error,
	// Optional: without it the call fails with `Gpu_Error_Unsupported`.
	copy_texture:              proc(
		gpu: ^Gpu,
		texture: Texture_Id,
		source: Copy_Source,
		regions: []Texture_Copy,
	) -> Gpu_Error,
	// Optional, and a browser's alone: without it the call fails with
	// `Gpu_Error_Unsupported`.
	write_texture_from_bitmap: proc(gpu: ^Gpu, texture: Texture_Id, x, y: u32, bitmap: web.Object) -> Gpu_Error,
	generate_mipmaps:          proc(gpu: ^Gpu, texture: Texture_Id) -> Gpu_Error,
	create_sampler:            proc(gpu: ^Gpu, state: Sampler_State) -> (id: Sampler_Id, err: Gpu_Error),
	create_shader:             proc(gpu: ^Gpu, key: ^Shader_Key) -> (id: Shader_Id, err: Gpu_Error),
	// Optional: no job without it.
	prepare_shader:            proc(gpu: ^Gpu, key: ^Shader_Key) -> Compile_Job,
	// Optional: false without it.
	prepares_shaders:          proc(gpu: ^Gpu) -> bool,
	create_pipeline:           proc(gpu: ^Gpu, desc: ^Pipeline_Desc) -> (id: Pipeline_Id, err: Gpu_Error),
	// Optional: no job without it.
	prepare_pipeline:          proc(gpu: ^Gpu, desc: ^Pipeline_Desc) -> Compile_Job,
	// Optional: false without it.
	prepares_pipelines:        proc(gpu: ^Gpu) -> bool,
	create_bindings:           proc(gpu: ^Gpu, desc: ^Bindings_Desc) -> (id: Bindings_Id, err: Gpu_Error),
	create_geometry:           proc(gpu: ^Gpu, desc: ^Geometry_Desc) -> (id: Geometry_Id, err: Gpu_Error),
	// Optional: without it the call fails with `Gpu_Error_Unsupported`.
	import_sampled_planes:     proc(
		gpu: ^Gpu,
		source: ^Gpu_Image,
		allocator: runtime.Allocator,
	) -> (
		planes: Imported_Planes,
		err: Gpu_Error,
	),
	destroy:                   proc(gpu: ^Gpu, resource: Resource_Id) -> Gpu_Error,
	begin_pass:                proc(gpu: ^Gpu, desc: ^Pass_Desc) -> Gpu_Error,
	draw:                      proc(gpu: ^Gpu, draw: ^Draw) -> Gpu_Error,
	// Optional: without it the call fails with `Gpu_Error_Unsupported`.
	clear_stencil:             proc(gpu: ^Gpu, value: u32) -> Gpu_Error,
	lend:                      proc(gpu: ^Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> Gpu_Error,
	end_pass:                  proc(gpu: ^Gpu) -> Gpu_Error,
	flush:                     proc(gpu: ^Gpu, wait: Wait) -> Gpu_Error,
	read_texture:              proc(
		gpu: ^Gpu,
		texture: Texture_Id,
		region: Texture_Region,
	) -> (
		readback: Readback_Id,
		err: Gpu_Error,
	),
	take_readback:             proc(
		gpu: ^Gpu,
		readback: Readback_Id,
		wait: Wait,
		allocator: runtime.Allocator,
	) -> (
		texels: Maybe([dynamic]u8),
		err: Gpu_Error,
	),
}

gpu_caps :: proc(gpu: ^Gpu) -> ^Caps {
	return gpu.vtable.caps(gpu)
}

// Whether a draw can read the destination alpha written by earlier
// draws to this color attachment, including through fixed-function blending.
gpu_preserves_alpha :: proc(gpu: ^Gpu, color: Texture_Id) -> bool {
	if gpu.vtable.preserves_alpha == nil {
		return true
	}
	return gpu.vtable.preserves_alpha(gpu, color)
}

// Makes a buffer of `desc`, whose contents are undefined until written.
gpu_create_buffer :: proc(gpu: ^Gpu, desc: ^Buffer_Desc) -> (id: Buffer_Id, err: Gpu_Error) {
	return gpu.vtable.create_buffer(gpu, desc)
}

// Writes `data` at `offset` bytes into `buffer`. `offset` and the
// length of `data` are multiples of 4.
gpu_write_buffer :: proc(gpu: ^Gpu, buffer: Buffer_Id, offset: u64, data: []u8) -> Gpu_Error {
	return gpu.vtable.write_buffer(gpu, buffer, offset, data)
}

// Makes a texture of `desc`. Fails as `check_mips` does, and for a size or
// format the backend doesn't make.
gpu_create_texture :: proc(gpu: ^Gpu, desc: ^Texture_Desc) -> (id: Texture_Id, err: Gpu_Error) {
	return gpu.vtable.create_texture(gpu, desc)
}

// Writes `data`, the region's texels in rows from the top with no
// padding, to `region` of `texture`, which is `sampled`.
gpu_write_texture :: proc(gpu: ^Gpu, texture: Texture_Id, region: Texture_Region, data: []u8) -> Gpu_Error {
	return gpu.vtable.write_texture(gpu, texture, region, data)
}

// Copies premultiplied RGBA8 texels from a backend-native image into
// a sampled RGBA8 texture, outside a pass. Coordinates use the same
// row order as `gpu_write_texture`. Keep the source alive until completion.
gpu_write_texture_from_gpu :: proc(
	gpu: ^Gpu,
	texture: Texture_Id,
	source: ^Gpu_Image,
	regions: []Texture_Copy,
) -> Gpu_Error {
	return gpu_copy_texture(gpu, texture, source, regions)
}

// Copies premultiplied RGBA8 texels of the top level of `source` into that of a
// sampled RGBA8 texture, outside a pass. Coordinates count from the top, as those
// of `gpu_write_texture` do. A texture of this `Gpu` must be `copy_src` and have one
// sample; the copy comes after the passes before it and before the draws after it.
gpu_copy_texture :: proc(gpu: ^Gpu, texture: Texture_Id, source: Copy_Source, regions: []Texture_Copy) -> Gpu_Error {
	if gpu.vtable.copy_texture == nil {
		return Gpu_Error_Unsupported("GPU image import")
	}
	return gpu.vtable.copy_texture(gpu, texture, source, regions)
}

// Copies `bitmap`, a browser's `ImageBitmap` of premultiplied texels, to `x` and
// `y` of `texture`, a sampled RGBA8 one. Fails for a bitmap that is closed or
// goes past the texture, and with `Gpu_Error_Unsupported` on a backend without
// such copies.
gpu_write_texture_from_bitmap :: proc(gpu: ^Gpu, texture: Texture_Id, x, y: u32, bitmap: web.Object) -> Gpu_Error {
	if gpu.vtable.write_texture_from_bitmap == nil {
		return Gpu_Error_Unsupported("image bitmap uploads")
	}
	return gpu.vtable.write_texture_from_bitmap(gpu, texture, x, y, bitmap)
}

// Fills mip levels 1 and on of `texture`, which is `mipmapped`, each with
// the average of the texels of the level before, from what level 0 holds
// once the work recorded so far is done. Fails while a pass is open, and
// for a texture without mips.
gpu_generate_mipmaps :: proc(gpu: ^Gpu, texture: Texture_Id) -> Gpu_Error {
	return gpu.vtable.generate_mipmaps(gpu, texture)
}

gpu_create_sampler :: proc(gpu: ^Gpu, state: Sampler_State) -> (id: Sampler_Id, err: Gpu_Error) {
	return gpu.vtable.create_sampler(gpu, state)
}

// Compiles the program of `key`. Fails with `Gpu_Error_Unsupported`
// for a program the backend has no source for.
gpu_create_shader :: proc(gpu: ^Gpu, key: ^Shader_Key) -> (id: Shader_Id, err: Gpu_Error) {
	return gpu.vtable.create_shader(gpu, key)
}

// Starts compiling the program of `key` ahead of a `gpu_create_shader` of
// it, for a caller that expects to draw with it: returns the part of the
// compile the backend does off the calling thread, as a job for the caller
// to run on another thread, or none (the zero `Compile_Job`) where it has
// none, as by default, or where its API compiles on threads of its own
// once the call returns. A later `gpu_create_shader` of `key` takes what
// the compile made, waiting for it only while it runs, and compiles as it
// would have without it where the job hasn't started or the caller destroyed
// it. Either way it fails as it would have without the call.
gpu_prepare_shader :: proc(gpu: ^Gpu, key: ^Shader_Key) -> Compile_Job {
	if gpu.vtable.prepare_shader == nil {
		return {}
	}
	return gpu.vtable.prepare_shader(gpu, key)
}

// Whether `gpu_prepare_shader` starts compiles, which a caller works out
// the keys of the shaders it expects to draw with for: not by default.
gpu_prepares_shaders :: proc(gpu: ^Gpu) -> bool {
	if gpu.vtable.prepares_shaders == nil {
		return false
	}
	return gpu.vtable.prepares_shaders(gpu)
}

// Makes a pipeline of `desc`'s shader and state. Fails with
// `Gpu_Error_Unsupported` for a primitive the backend doesn't draw.
gpu_create_pipeline :: proc(gpu: ^Gpu, desc: ^Pipeline_Desc) -> (id: Pipeline_Id, err: Gpu_Error) {
	return gpu.vtable.create_pipeline(gpu, desc)
}

// Starts compiling the pipeline of `desc` ahead of a `gpu_create_pipeline`
// of an equal `desc`, as `gpu_prepare_shader` starts a shader's: returns
// the part of the compile the backend does off the calling thread, as a
// job for the caller to run on another thread, or none (the zero
// `Compile_Job`) where it has none, as by default. The later
// `gpu_create_pipeline` takes what the job made, and fails as it would
// have without the job; one that comes while the job runs waits for it or
// compiles the pipeline itself, as the backend does. The job may read
// `desc.shader`'s objects: the caller runs or destroys it before it destroys
// the shader.
gpu_prepare_pipeline :: proc(gpu: ^Gpu, desc: ^Pipeline_Desc) -> Compile_Job {
	if gpu.vtable.prepare_pipeline == nil {
		return {}
	}
	return gpu.vtable.prepare_pipeline(gpu, desc)
}

// Whether `gpu_prepare_pipeline` returns jobs, which a caller works out
// the keys of its pipelines for: not by default.
gpu_prepares_pipelines :: proc(gpu: ^Gpu) -> bool {
	if gpu.vtable.prepares_pipelines == nil {
		return false
	}
	return gpu.vtable.prepares_pipelines(gpu)
}

// Makes the bindings of `desc`'s entries that its shader reads. Fails as
// `check_bindings` does: for an entry of a buffer of another usage than
// `Uniform` or `Storage`, or `Vertex` where `Caps.binds_vertex_buffers` says,
// a range outside its buffer or at an offset the backend doesn't align, a
// texture that isn't `sampled`, two entries of one id, or a buffer or texture
// the shader reads and no entry binds.
gpu_create_bindings :: proc(gpu: ^Gpu, desc: ^Bindings_Desc) -> (id: Bindings_Id, err: Gpu_Error) {
	return gpu.vtable.create_bindings(gpu, desc)
}

// Makes geometry of `desc`'s buffers. Fails as `check_geometry` does: for a
// buffer of another usage than `Vertex` or the index buffer's `Index`, an
// offset past a buffer's end, or a buffer for each layout but not one.
gpu_create_geometry :: proc(gpu: ^Gpu, desc: ^Geometry_Desc) -> (id: Geometry_Id, err: Gpu_Error) {
	return gpu.vtable.create_geometry(gpu, desc)
}

// Imports an external image's plane(s) for sampling in a conversion pass
// (for multi-planar YUV or BGRA buffers that cannot use
// `gpu_write_texture_from_gpu`).
// The backend retains `source` (and any owners attached via
// `gpu_image_with_owner`) until all GPU reads finish. Unsupported
// formats fail with `Gpu_Error_Unsupported`, letting a decoder switch
// to frames in memory.
//
// Returns memory from `allocator`; free with `imported_planes_destroy`.
gpu_import_sampled_planes :: proc(
	gpu: ^Gpu,
	source: ^Gpu_Image,
	allocator := context.allocator,
) -> (
	planes: Imported_Planes,
	err: Gpu_Error,
) {
	if gpu.vtable.import_sampled_planes == nil {
		return {}, Gpu_Error_Unsupported("importing external video planes")
	}
	return gpu.vtable.import_sampled_planes(gpu, source, allocator)
}

// Destroys `resource`, a readback without reading it. Fails, destroying
// nothing, as `dependents_remove` does.
gpu_destroy :: proc(gpu: ^Gpu, resource: Resource_Id) -> Gpu_Error {
	return gpu.vtable.destroy(gpu, resource)
}

// Begins a pass over `desc`'s attachments, which are render targets of
// one size, a color one and a depth one, at least one of them. Fails
// while a pass is open.
gpu_begin_pass :: proc(gpu: ^Gpu, desc: ^Pass_Desc) -> Gpu_Error {
	return gpu.vtable.begin_pass(gpu, desc)
}

// Draws `draw` into the open pass. Fails, drawing nothing, outside a
// pass, for a pipeline of other target formats than the pass's
// attachments, for bindings or geometry made for another shader or
// vertex layouts than the pipeline's, for indices or instances past
// the geometry's buffers, and for a global index past the elements of
// the storage buffers the bindings bind. The contents of the indices
// are the caller's to keep inside the vertex buffers.
gpu_draw :: proc(gpu: ^Gpu, draw: ^Draw) -> Gpu_Error {
	return gpu.vtable.draw(gpu, draw)
}

// Sets the whole stencil of the open pass's depth attachment to
// `value`, keeping its depth and color, as the draws after it see it;
// nothing for a pass without a stencil. Fails outside a pass, and with
// `Gpu_Error_Unsupported` on a backend whose `Caps.stencil_clear` isn't
// `Stencil_Clear_Method.Command`.
gpu_clear_stencil :: proc(gpu: ^Gpu, value: u32) -> Gpu_Error {
	if gpu.vtable.clear_stencil == nil {
		return Gpu_Error_Unsupported("clearing the stencil inside a pass")
	}
	return gpu.vtable.clear_stencil(gpu, value)
}

// Lends the backend's own commands to `f`: inside the open pass, its
// `Custom_Layer_Pass`, which records into the pass after its draws so
// far; outside a pass, its `Custom_Layer_Encoder`, which records after
// the work so far. The comments of each say what `f` may record.
//
// `f` is called before the call returns, and the commands are valid until `f`
// returns.
gpu_lend :: proc(gpu: ^Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> Gpu_Error {
	return gpu.vtable.lend(gpu, f)
}

// Ends the open pass, storing its color attachment, and its depth and
// stencil as their `Store_Op`s say.
gpu_end_pass :: proc(gpu: ^Gpu) -> Gpu_Error {
	return gpu.vtable.end_pass(gpu)
}

// Sends the work recorded so far to the GPU; with `Wait.Until_Done`,
// then blocks until the GPU has finished it, on a backend that can block.
// Fails while a pass is open.
gpu_flush :: proc(gpu: ^Gpu, wait: Wait) -> Gpu_Error {
	return gpu.vtable.flush(gpu, wait)
}

// Starts copying `region` of `texture`, whose `y` counts rows from the
// top as passes do, out of the GPU, once the work recorded so far is
// done, which it flushes: later work and writes don't change what the
// copy holds. `gpu_take_readback` reads it. Fails while a pass is open,
// as `check_readback` does, or with `Gpu_Error_Unsupported`
// for a format the backend reads no texels of.
gpu_read_texture :: proc(
	gpu: ^Gpu,
	texture: Texture_Id,
	region: Texture_Region,
) -> (
	readback: Readback_Id,
	err: Gpu_Error,
) {
	return gpu.vtable.read_texture(gpu, texture, region)
}

// The texels that `readback` copied, in the texture's format and with
// no padding, as `gpu_write_texture` takes them, in rows from the top as
// passes count them. (A backend that stores what passes draw bottom row
// first reads a written texture's rows back in the other order.) nil
// while the GPU hasn't finished the copy; with `Wait.Until_Done`, the call
// blocks until it has, except on a backend that can't block, which returns
// nil as with `Wait.No`. Once the call returns texels or fails, `readback`
// is gone.
//
// Returns memory from `allocator`; free the texels with `delete`.
gpu_take_readback :: proc(
	gpu: ^Gpu,
	readback: Readback_Id,
	wait: Wait,
	allocator := context.allocator,
) -> (
	texels: Maybe([dynamic]u8),
	err: Gpu_Error,
) {
	return gpu.vtable.take_readback(gpu, readback, wait, allocator)
}

// The texels of `region` of `texture` once the work recorded so far is
// done: `gpu_read_texture`, then a `gpu_take_readback` that waits. Fails
// with `Gpu_Error_Unsupported` on a backend that can't block.
//
// Returns memory from `allocator`; free it with `delete`.
read_texels :: proc(
	gpu: ^Gpu,
	texture: Texture_Id,
	region: Texture_Region,
	allocator := context.allocator,
) -> (
	texels: [dynamic]u8,
	err: Gpu_Error,
) {
	readback := gpu_read_texture(gpu, texture, region) or_return
	if read, ok := (gpu_take_readback(gpu, readback, .Until_Done, allocator) or_return).?; ok {
		return read, nil
	}
	gpu_destroy(gpu, readback) or_return
	return nil, Gpu_Error_Unsupported("waiting for a readback")
}

// Destroys `resources`, of which no bindings or geometry were made, such as
// a frame target's textures and readbacks. Logs a failure, which only a
// caller that made bindings or geometry of one of them causes.
destroy_unused :: proc(gpu: ^Gpu, resources: []Resource_Id) {
	for resource in resources {
		if err := gpu_destroy(gpu, resource); err != nil {
			resource_text := strings.builder_make(context.temp_allocator)
			resource_id_debug_format(&resource_text, resource)
			error_text := strings.builder_make(context.temp_allocator)
			gpu_error_format(&error_text, err)
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Destroying a GPU resource failed",
				{"resource", strings.to_string(resource_text)},
				{"error", strings.to_string(error_text)},
			)
		}
	}
}
