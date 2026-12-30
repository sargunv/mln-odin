package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// What the renderer makes its buffers and textures with on its backend's `Gpu`,
// with the rendering stats that count them and the queue that they go to when
// they are destroyed, and the handle a layer makes its meshes and targets with
// (`Resources`).

// The renderer's GPU resources, as a layer's hooks make and read them: the
// vertex and index buffers and the textures of its meshes, the meshes it
// draws (`resources_mesh`), and the targets its draws draw into
// (`resources_target`). What it makes stays while the layer keeps a
// handle to it, and the buffers and textures while a mesh reads them.
//
// Stack-built; its pointers are borrowed: valid until the hook returns.
Resources :: struct {
	gpu:      ^mln_gfx.Gpu,
	context_: ^Draw_Context `debug:"context"`,
}

// The mesh that `desc` describes. Takes ownership of `desc`.
@(require_results)
resources_mesh :: proc(self: ^Resources, desc: Mesh_Desc) -> Objects_Mesh {
	return objects_mesh_of(self.context_, desc)
}

// A target of `size`, whose texture's channels are of `kind`, or of
// the type the backend draws into for it, and which clears to `clear_`
// before its draws. Its texture is sampled linearly and clamped to its
// edges.
@(require_results)
resources_target :: proc(
	self: ^Resources,
	size: mln_gfx.Size,
	kind: mln_gfx.Texture_Channel_Data_Type,
	clear_: mln_gfx.Rgba,
) -> Target {
	return target_make(self.context_, size, kind, clear_)
}

// A target of `size` and `format`, which clears to `clear_` before its
// draws. Its texture is sampled linearly and clamped to its edges.
@(require_results)
resources_target_with_format :: proc(
	self: ^Resources,
	size: mln_gfx.Size,
	format: mln_gfx.Texture_Format,
	clear_: mln_gfx.Rgba,
) -> Target {
	return target_make_with_format(self.context_, size, format, clear_)
}

// A buffer of a copy of `vertices`, which the first draw that reads it
// uploads. `V` is plain data without padding.
@(require_results)
resources_vertices :: proc(self: ^Resources, vertices: []$V) -> Vertex_Buffer {
	return draw_context_add_vertices(self.context_, slice.clone_to_dynamic(vertices, self.context_.allocator))
}

// A buffer of a copy of `vertices`, as `resources_vertices`
// makes it, that `resources_update_vertices` replaces
// often: it keeps the vertices' storage for the next update.
@(require_results)
resources_dynamic_vertices :: proc(self: ^Resources, vertices: []$V) -> Vertex_Buffer {
	return draw_context_add_dynamic_vertices(self.context_, vertices)
}

// Replaces the vertices of `buffer`, of the type `V`, with a copy of
// `vertices`, as many, which the next draw that reads them uploads.
// Returns false, leaving them be, for another number of vertices.
resources_update_vertices :: proc(self: ^Resources, buffer: ^Vertex_Buffer, vertices: []$V) -> bool {
	return draw_context_update_vertices(self.context_, buffer, vertices)
}

// A buffer of a copy of `indexes`, which the first draw that reads it
// uploads.
@(require_results)
resources_indexes :: proc(self: ^Resources, indexes: []u16) -> Index_Buffer {
	return draw_context_add_indexes(
		self.context_,
		indexes_make(slice.clone_to_dynamic(indexes, self.context_.allocator)),
	)
}

// A buffer of a copy of `indexes` with room for `capacity` of them, so that
// `resources_update_indexes` writes over it and what draws bind stays the same.
@(require_results)
resources_dynamic_indexes :: proc(self: ^Resources, indexes: []u16, capacity: int) -> Index_Buffer {
	return draw_context_add_indexes(self.context_, indexes_dynamic(indexes, capacity, self.context_.allocator))
}

// Replaces the indexes of `buffer` with a copy of `indexes`, which the next draw
// that reads it uploads. Returns false, leaving them be, where `buffer` is not of
// `resources_dynamic_indexes`, or has no room for as many.
@(require_results)
resources_update_indexes :: proc(self: ^Resources, buffer: ^Index_Buffer, indexes: []u16) -> bool {
	return draw_context_update_indexes(self.context_, buffer, indexes)
}

// The indexes of as many quads as 16-bit indexes reach, four vertices
// apart, two triangles each, which every mesh that draws such quads
// shares.
@(require_results)
resources_quad_indexes :: proc(self: ^Resources) -> Index_Buffer {
	return draw_context_quad_indexes(self.context_)
}

// A texture of `format`, sampled as `sampler` says, which
// `resources_write_texture` makes and fills.
@(require_results)
resources_texture :: proc(
	self: ^Resources,
	format: mln_gfx.Texture_Format,
	sampler: mln_gfx.Sampler_State,
) -> Texture {
	texture := TEXTURE2_D_DEFAULT
	texture.format = format
	texture2_d_set_sampler(&texture, sampler)
	return draw_context_add_texture(self.context_, texture)
}

// A texture of `image`, sampled as `sampler` says, which the first draw
// that binds it uploads. Takes ownership of the reference `image`.
@(require_results)
resources_image_texture :: proc(
	self: ^Resources,
	image: ^mln_style.Shared_Premultiplied_Image,
	sampler: mln_gfx.Sampler_State,
) -> Texture {
	return add_image_texture(self, image, sampler, false)
}

// A texture of `image` with a full chain of mips, sampled as `sampler`
// says, which the first draw that binds it uploads, making the mips
// from the image, as the upload of an image that
// `resources_set_image` sets does. A `mipmapped` sampler reads the mips.
// Takes ownership of the reference `image`.
@(require_results)
resources_mipmapped_image_texture :: proc(
	self: ^Resources,
	image: ^mln_style.Shared_Premultiplied_Image,
	sampler: mln_gfx.Sampler_State,
) -> Texture {
	return add_image_texture(self, image, sampler, true)
}

// A texture of a raster image, which it shares, with a full chain of
// mips if `mipmapped`, sampled as `sampler` says, which the first draw
// that binds it uploads. Takes ownership of `image`.
@(require_results)
resources_raster_texture :: proc(
	self: ^Resources,
	image: Raster_Image,
	sampler: mln_gfx.Sampler_State,
	mipmapped: bool,
) -> Texture {
	return add_image_texture(self, Texture_Image_Raster(image), sampler, mipmapped)
}

// A texture of `image`, made with a full chain of mips if `mipmapped`, sampled
// as `sampler` says: what the image textures' setups share. Takes ownership of
// `image`.
@(private = "file")
add_image_texture :: proc(
	self: ^Resources,
	image: Texture_Image,
	sampler: mln_gfx.Sampler_State,
	mipmapped: bool,
) -> Texture {
	texture := TEXTURE2_D_DEFAULT
	texture.mipmapped = mipmapped
	texture2_d_set_image(&texture, image)
	texture2_d_set_sampler(&texture, sampler)
	return draw_context_add_texture(self.context_, texture)
}

// Makes `image` what `texture` holds, which the next draw that binds it
// uploads. Takes ownership of the reference `image`.
resources_set_image :: proc(self: ^Resources, texture: ^Texture, image: ^mln_style.Shared_Premultiplied_Image) {
	if texture_mut := draw_context_texture(self.context_, texture); texture_mut != nil {
		texture2_d_set_image(texture_mut, Texture_Image(image))
	} else {
		support.arc_release(image)
	}
}

// Writes `data`, the texels of an image of `size` in rows from the top,
// to the whole of `texture`, first making it of that size.
resources_write_texture :: proc(
	self: ^Resources,
	texture: ^Texture,
	data: []u8,
	size: mln_gfx.Size,
) -> mln_gfx.Gpu_Error {
	if tex := draw_context_texture(self.context_, texture); tex != nil && tex.read_only {
		return mln_gfx.Gpu_Error_Invalid("read-only style image")
	}
	return draw_context_upload_texture_data(self.context_, self.gpu, texture, data, size)
}

// Writes `data`, the texels of a sub-rectangle of `size` in rows from the
// top, at `(x, y)` of `texture`.
resources_write_texture_region :: proc(
	self: ^Resources,
	texture: ^Texture,
	data: []u8,
	x, y: u32,
	size: mln_gfx.Size,
) -> mln_gfx.Gpu_Error {
	if tex := draw_context_texture(self.context_, texture); tex != nil && tex.read_only {
		return mln_gfx.Gpu_Error_Invalid("read-only style image")
	}
	return draw_context_upload_texture_region(self.context_, self.gpu, texture, data, size, x, y)
}

// Samples `texture` as `sampler` says, where a mesh doesn't say
// otherwise (`objects_mesh_set_sampler`).
resources_set_sampler :: proc(self: ^Resources, texture: ^Texture, sampler: mln_gfx.Sampler_State) {
	if texture_mut := draw_context_texture(self.context_, texture); texture_mut != nil {
		texture2_d_set_sampler(texture_mut, sampler)
	}
}

// The size of `texture`, empty before it has one.
@(require_results)
resources_texture_size :: proc(self: ^Resources, texture: ^Texture) -> mln_gfx.Size {
	tex := draw_context_texture(self.context_, texture)
	return tex.size if tex != nil else {}
}

// The key of the variant of `program` that reads its properties of
// `uniforms` from their uniforms, for `projection`.
@(require_results)
resources_shader_key :: proc(
	self: ^Resources,
	program: ^mln_gfx.Program,
	uniforms: Uniforms,
	projection: mln_gfx.Projection_Variant,
) -> mln_gfx.Shader_Key {
	return draw_context_shader_key(self.context_, program, uniforms, projection)
}

// Fails the frame being encoded with `message`, for a GPU operation of
// a layer that failed. Borrows `message`.
resources_fail :: proc(self: ^Resources, message: string) {
	draw_context_fail(self.context_, message)
}

// A texture of the context's `Gpu`, which goes to the context's release queue
// when it is destroyed, as a `Buffer` does. Draws that share one hold it as a
// `Shared_Gpu_Texture`.
//
// Free one held by value, whose header `arc` is zero, with
// `gpu_texture_destroy`; the zero value owns nothing.
@(private)
Gpu_Texture :: struct {
	using arc: support.Arc,
	id:        mln_gfx.Texture_Id,
	// The bytes the rendering stats count it with, nil where they don't.
	counted:   Maybe(int),
	queue:     ^Release_Queue, // Strong.
}

// Pushes the texture to the queue, then gives up the queue. Leaves the zero
// value but for `arc`.
@(private)
gpu_texture_destroy :: proc(self: ^Gpu_Texture) {
	if self.queue == nil {
		return
	}
	release: Draw_Release
	if bytes_, counted := self.counted.?; counted {
		release = Draw_Release_Texture{self.id, bytes_}
	} else {
		release = mln_gfx.Resource_Id(self.id)
	}
	release_queue_push(self.queue, release)
	support.arc_release(self.queue)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// A texture of the context's `Gpu` that draws share: a `Texture2_D`'s, which
// bindings made of it hold after the texture replaces it.
//
// A strong reference, nil for none, made by `support.arc_create(texture,
// gpu_texture_destroy, allocator)`.
@(private)
Shared_Gpu_Texture :: ^Gpu_Texture

// What the renderer makes its buffers and textures with: the rendering stats
// that count them, the queue that they go to when they are destroyed, the
// epochs of its uniform buffer arrays, and what failed on the GPU in the frame
// being encoded.
//
// Make it with `resources_device_default`; free it with
// `resources_device_destroy`.
@(private)
Resources_Device :: struct {
	stats:               mln_gfx.Rendering_Stats,
	queue:               ^Release_Queue, // Strong.
	// The last epoch a uniform buffer array took.
	uniform_epoch:       u64,
	// Incremented whenever a failed submission may have dropped pending
	// uniform writes, so cached uniform bytes must be rewritten.
	write_failure_epoch: u64,
	// Why the first GPU failure since `resources_device_take_failure`
	// failed.
	failure:             Maybe(string), // Owned.
	allocator:           runtime.Allocator,
}

// A device with a queue of its own. Returns memory from `allocator`; free with
// `resources_device_destroy`.
@(private, require_results)
resources_device_default :: proc(allocator := context.allocator) -> Resources_Device {
	return {
		queue = support.arc_create(release_queue_default(allocator), release_queue_destroy, allocator),
		allocator = allocator,
	}
}

// Gives up the queue, which the resources not yet destroyed keep, and frees the
// failure.
@(private)
resources_device_destroy :: proc(self: ^Resources_Device) {
	support.arc_release(self.queue)
	if failure, ok := self.failure.?; ok {
		delete(failure, self.allocator)
	}
	self^ = {}
}

// Logs `message`, why something of the frame being encoded failed on
// the GPU, and keeps a copy as the frame's failure unless one came first.
@(private)
resources_device_fail :: proc(self: ^Resources_Device, message: string) {
	support.log_event(
		.Error,
		LOG_TARGET_RENDER,
		"A GPU operation of the frame failed",
		{"error", support.Str(message)},
	)
	if self.failure == nil {
		self.failure = strings.clone(message, self.allocator)
	}
}

// Whether something failed since the last `resources_device_take_failure`.
@(private)
resources_device_failed :: proc(self: ^Resources_Device) -> bool {
	return self.failure != nil
}

// Why the first GPU failure since the last call failed, if one did. The text
// lives in temp memory.
@(private)
resources_device_take_failure :: proc(self: ^Resources_Device) -> Maybe(string) {
	failure, ok := self.failure.?
	if !ok {
		return nil
	}
	self.failure = nil
	defer delete(failure, self.allocator)
	return strings.clone(failure, context.temp_allocator)
}

// An epoch for a uniform buffer array that changed, one that no array
// of the device has had, and never 0.
@(private)
resources_device_next_uniform_epoch :: proc(self: ^Resources_Device) -> u64 {
	self.uniform_epoch += 1
	return self.uniform_epoch
}

// Invalidates cached uniform buffer writes after a failed submission.
@(private)
resources_device_invalidate_uniform_writes :: proc(self: ^Resources_Device) {
	self.write_failure_epoch += 1
}

// A buffer of `gpu` of `usage` holding `data`.
@(private)
resources_device_buffer :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	usage: mln_gfx.Buffer_Usage,
	data: []u8,
) -> (
	buffer: Buffer,
	err: mln_gfx.Gpu_Error,
) {
	return resources_device_buffer_of_size(self, gpu, usage, data, len(data))
}

// A buffer of `gpu` of `usage` and `size` bytes, at least `data`'s,
// holding `data` at its start.
@(private)
resources_device_buffer_of_size :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	usage: mln_gfx.Buffer_Usage,
	data: []u8,
	size: int,
) -> (
	buffer: Buffer,
	err: mln_gfx.Gpu_Error,
) {
	made := resources_device_allocate(self, gpu, usage, size) or_return
	if write_err := write_bytes(gpu, &made, 0, data); write_err != nil {
		buffer_destroy(&made)
		return {}, write_err
	}
	count_write(&self.stats, usage, len(data), false)
	return made, nil
}

// A buffer of `usage` holding the bytes of `data`, written from the JavaScript
// array they are in.
@(private)
resources_device_buffer_from_host :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	usage: mln_gfx.Buffer_Usage,
	data: ^mln_wire.Host_Bytes,
) -> (
	buffer: Buffer,
	err: mln_gfx.Gpu_Error,
) {
	made := resources_device_allocate(self, gpu, usage, data.len) or_return
	when ODIN_OS == .JS {
		if data.len > 0 {
			if write_err := mln_gfx.gpu_write_buffer_from_host(gpu, made.id, 0, data.array); write_err != nil {
				buffer_destroy(&made)
				return {}, write_err
			}
		}
	}
	return made, nil
}

// A buffer of `usage` that writes of up to `size` bytes fit in, which
// the stats count until the context destroys it.
@(private = "file")
resources_device_allocate :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	usage: mln_gfx.Buffer_Usage,
	size: int,
) -> (
	buffer: Buffer,
	err: mln_gfx.Gpu_Error,
) {
	allocated := allocated_size(usage, size)
	desc := mln_gfx.Buffer_Desc {
		label = label(usage),
		usage = usage,
		size  = u64(allocated),
	}
	id := mln_gfx.gpu_create_buffer(gpu, &desc) or_return
	count(&self.stats, usage, allocated, 1)
	self.stats.total_buffers += 1
	self.stats.total_buffer_objs += 1
	return buffer_make(id, usage, size, self.queue), nil
}

// Writes `data` at the start of `buffer`, and counts the write. Fails
// if `data` is longer than the buffer.
@(private)
resources_device_write :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	buffer: ^Buffer,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	return resources_device_write_at(self, gpu, buffer, 0, data)
}

// Writes `data` at `offset` bytes into `buffer`, and counts the write.
// Fails for an `offset` that isn't a multiple of 4, and if `data`
// doesn't fit in the buffer from there.
@(private)
resources_device_write_at :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	buffer: ^Buffer,
	offset: int,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	write_bytes(gpu, buffer, offset, data) or_return
	count_write(&self.stats, buffer.usage, len(data), true)
	return nil
}

// Writes `data` to the uniform or, with `storage`, storage buffer in
// `slot`, first making one if the slot has none or `data` doesn't fit
// in it: a storage buffer that replaces a smaller one at least doubles
// its size. Returns whether it made one in place of one the slot had,
// whose bindings its owner then drops.
@(private)
resources_device_write_uniforms :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	slot: ^Maybe(Buffer),
	data: []u8,
	storage: bool,
) -> (
	replaced: bool,
) {
	usage := mln_gfx.Buffer_Usage.Storage if storage else .Uniform
	old, had := &slot.?
	if had && old.usage == usage && old.size >= len(data) {
		if err := resources_device_write(self, gpu, old, data); err != nil {
			resources_device_fail(self, draw_error_message("Writing a buffer failed", err))
		}
		return false
	}
	size := len(data)
	if had && storage && old.usage == usage {
		size = max(len(data), 2 * old.size)
	}
	buffer, err := resources_device_buffer_of_size(self, gpu, usage, data, size)
	if err != nil {
		resources_device_fail(self, draw_error_message("Making a buffer failed", err))
	}
	if had {
		buffer_destroy(old)
	}
	slot^ = buffer if err == nil else nil
	return had
}

// A texture of `gpu` of `desc`, which the stats count with `counted`
// bytes, or not at all with nil, until the context destroys it.
@(private)
resources_device_texture :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Texture_Desc,
	counted: Maybe(int),
) -> (
	texture: Gpu_Texture,
	err: mln_gfx.Gpu_Error,
) {
	id := mln_gfx.gpu_create_texture(gpu, desc) or_return
	if bytes_, ok := counted.?; ok {
		self.stats.num_created_textures += 1
		self.stats.num_active_textures += 1
		self.stats.mem_textures = intrinsics.saturating_add(self.stats.mem_textures, bytes_)
	}
	return {id = id, counted = counted, queue = support.arc_clone(self.queue)}, nil
}

// A texture of `size` and `format` that passes draw into and nothing
// samples, such as a target's depth and stencil. The stats don't count
// it.
@(private)
resources_device_attachment :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	label: string,
	size: mln_gfx.Size,
	format: mln_gfx.Texture_Format,
) -> (
	texture: Gpu_Texture,
	err: mln_gfx.Gpu_Error,
) {
	return resources_device_multisampled_attachment(self, gpu, label, size, format, 1, false)
}

// A texture as `resources_device_attachment` makes, of `sample_count`. Every
// pass over a `transient` one clears it when it begins and discards it when it
// ends, which lets a backend keep it in on-chip tile memory.
@(private)
resources_device_multisampled_attachment :: proc(
	self: ^Resources_Device,
	gpu: ^mln_gfx.Gpu,
	label: string,
	size: mln_gfx.Size,
	format: mln_gfx.Texture_Format,
	sample_count: u8,
	transient: bool,
) -> (
	texture: Gpu_Texture,
	err: mln_gfx.Gpu_Error,
) {
	desc := mln_gfx.Texture_Desc {
		label = label,
		size = size,
		format = format,
		usage = {render_target = true, transient = transient},
		sample_count = sample_count,
	}
	return resources_device_texture(self, gpu, &desc, nil)
}

// The bytes a texture of `size` and `format` that passes draw into takes,
// as `mln_gfx.Rendering_Stats` counts it: a depth and stencil format at 4
// bytes a texel, or 8 with a 32-bit depth and a stencil, though a backend may
// store it in more.
@(private)
attachment_bytes :: proc(size: mln_gfx.Size, format: mln_gfx.Texture_Format) -> u64 {
	texel: u64
	#partial switch format {
	case .Depth32_Float, .Depth24_Plus_Stencil8:
		texel = 4
	case .Depth32_Float_Stencil8:
		texel = 8
	case:
		texel = u64(mln_gfx.texture_format_bytes_per_texel(format) or_else 4)
	}
	return u64(size.width) * u64(size.height) * texel
}

// Writes `data` at `offset` bytes into `buffer` through `gpu`. Fails for
// an `offset` that isn't a multiple of 4, and if `data` doesn't fit in the
// buffer from there.
@(private = "file")
write_bytes :: proc(gpu: ^mln_gfx.Gpu, buffer: ^Buffer, offset: int, data: []u8) -> mln_gfx.Gpu_Error {
	end, overflow := intrinsics.overflow_add(offset, len(data))
	if offset < 0 || offset % 4 != 0 || overflow || end > buffer.size {
		return mln_gfx.Gpu_Error_Invalid(
			fmt.tprintf("a write of %d bytes at %d to a buffer of %d", len(data), offset, buffer.size),
		)
	}
	if len(data) == 0 {
		return nil
	}
	// `gpu_write_buffer` takes whole 4-byte words, which the buffer's
	// size is rounded up to.
	if len(data) % 4 == 0 {
		return mln_gfx.gpu_write_buffer(gpu, buffer.id, u64(offset), data)
	}
	padded := make([]u8, support.next_multiple_of(len(data), 4))
	defer delete(padded)
	copy(padded, data)
	return mln_gfx.gpu_write_buffer(gpu, buffer.id, u64(offset), padded)
}

// `message`, a colon and the text of `error`, in temp memory.
@(private)
draw_error_message :: proc(message: string, error: mln_gfx.Gpu_Error) -> string {
	text := strings.builder_make(context.temp_allocator)
	strings.write_string(&text, message)
	strings.write_string(&text, ": ")
	mln_gfx.gpu_error_format(&text, error)
	return strings.to_string(text)
}

// What the tests of a package of layer types run resources over.
when FEATURE_TESTING {
	// Runs `f` with resources over a fake GPU, which it then tears down.
	//
	// For the tests of the packages that import this one.
	resources_with_test_resources :: proc(f: proc(res: ^Resources, data: $D), data: D) {
		gpu := fake_gpu_default()
		defer fake_gpu_destroy(&gpu)
		context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
		defer draw_context_destroy(&context_)
		res := Resources {
			gpu      = &gpu.gpu,
			context_ = &context_,
		}
		f(&res, data)
		draw_context_tear_down(&context_, &gpu.gpu)
	}

	// Marks `target` as holding or not holding what was drawn into it, for
	// tests.
	resources_set_target_holds :: proc(self: ^Resources, target: ^Target, holds: bool) {
		objects := draw_context_target(self.context_, target)
		if objects == nil {
			return
		}
		if holds {
			target_objects_declare(objects)
		} else {
			target_objects_end(objects, false)
		}
	}
}
