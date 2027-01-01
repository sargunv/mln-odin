package mln_backends_gl

// The resources of a `Gl_Gpu`: how it makes, writes and destroys them.

import "core:fmt"
import "core:slice"

import mln_gfx "mln:gfx"
import "mln:support"

// A texture, which the backend deletes with its entry if it made it (`owned`).
@(private)
Object_Texture :: struct {
	name:  u32,
	owned: bool,
	// Whether it is the number of a host's `WebGLTexture`, which its deletion forgets.
	hosts: bool,
}

// A multisampled renderbuffer, which the backend deletes with its entry.
@(private)
Object_Renderbuffer :: distinct u32 // Owned.

// The attachments of a framebuffer made elsewhere, 0 for the default framebuffer, which
// passes draw into as it is.
@(private)
Object_Framebuffer :: distinct u32

// A texture over a plane of a video frame that the backend imported, a
// `GL_TEXTURE_EXTERNAL_OES` one if `external`. Destroying it deletes the GL texture, and
// releases `lease` once the next flush's fence signals.
@(private)
Object_Video :: struct {
	name:     u32, // Owned.
	external: bool,
	lease:    ^mln_gfx.Gpu_Image, // Strong.
}

// What a texture is to GL.
@(private)
Texture_Object :: union #no_nil {
	Object_Texture,
	Object_Renderbuffer,
	Object_Framebuffer,
	Object_Video,
}

// The GL texture, 0 for a renderbuffer or a framebuffer's attachment.
@(private)
@(require_results)
texture_object_name :: proc(self: Texture_Object) -> u32 {
	switch object in self {
	case Object_Texture:
		return object.name
	case Object_Renderbuffer, Object_Framebuffer:
	case Object_Video:
		return object.name
	}
	return 0
}

// A GL texture or renderbuffer that the backend made, which `delete_owned_object` deletes;
// the zero value for none.
@(private)
Owned_Object :: struct {
	name:         u32, // Owned.
	renderbuffer: bool,
}

@(private)
@(require_results)
texture_object_owned :: proc(self: Texture_Object) -> Owned_Object {
	#partial switch object in self {
	case Object_Texture:
		return {name = object.name if object.owned else 0}
	case Object_Renderbuffer:
		return {u32(object), true}
	}
	return {name = texture_object_name(self)}
}

@(private)
delete_owned_object :: proc(gl: ^Gl, state: ^State, object: Owned_Object) {
	if object.name == 0 {
		return
	}
	if object.renderbuffer {
		gl_delete(gl.DeleteRenderbuffers, object.name)
		return
	}
	state_forget_texture(state, object.name)
	gl_delete(gl.DeleteTextures, object.name)
}

@(private)
Texture :: struct {
	object:       Texture_Object,
	size:         mln_gfx.Size,
	format:       mln_gfx.Texture_Format,
	usage:        mln_gfx.Texture_Usage,
	mipmapped:    bool,
	sample_count: u8,
}

@(private)
@(require_results)
texture_info :: proc(self: ^Texture) -> mln_gfx.Texture_Info {
	return {format = self.format, size = self.size, usage = self.usage, sample_count = self.sample_count}
}

@(private)
Sampler :: struct {
	object:      u32, // Owned.
	// The twin without mips of a mipmapped sampler, bound with a texture of one level, so
	// that drivers such as older Mesa llvmpipe don't filter level 0 anisotropically; 0 for
	// none.
	unmipmapped: u32, // Owned.
	// Whether it performs hardware depth comparison.
	compare:     bool,
}

@(private)
Pipeline :: struct {
	program: u32, // Borrowed: valid while the shader lives.
	state:   mln_gfx.Fixed_State,
	tags:    mln_gfx.Pipeline_Tags,
}

// A range of a uniform buffer.
@(private)
Block_Range_Uniform :: struct {
	buffer: mln_gfx.Buffer_Id,
	// The GL buffer, 0 with plain uniforms. Borrowed: valid while the buffer lives.
	object: u32,
	offset: int,
	size:   int,
}

// The element at the draw's global index of a storage buffer's elements, from element
// `first`.
@(private)
Block_Range_Element :: struct {
	elements: Elements_Id,
	first:    u64,
}

// Where a draw reads a uniform block from.
@(private)
Block_Range :: union #no_nil {
	Block_Range_Uniform,
	Block_Range_Element,
}

@(private)
Bound_Block :: struct {
	// The block's binding point.
	id:    mln_gfx.Block_Binding,
	range: Block_Range,
	// The size of the block.
	size:  int,
}

// A texture a draw samples, at the texture unit of its id.
@(private)
Texture_Binding :: struct {
	unit:     u32,
	// The GL texture, 0 for a framebuffer's attachment. Borrowed: valid while the texture
	// lives.
	texture:  u32,
	// Whether the texture is a `GL_TEXTURE_EXTERNAL_OES` one.
	external: bool,
	sampler:  u32, // Borrowed: valid while the sampler lives.
}

// What a program's draws bind: its uniform blocks, in the order of `Program.blocks`, and its
// textures.
@(private)
Bindings :: struct {
	blocks:   [dynamic]Bound_Block, // Owned.
	textures: [dynamic]Texture_Binding, // Owned.
	// Whether a block reads an element of a storage buffer, which the global index picks.
	elements: bool,
	tags:     mln_gfx.Bindings_Tags,
}

@(private)
bindings_destroy :: proc(self: ^Bindings) {
	delete(self.blocks)
	delete(self.textures)
	self^ = {}
}

@(private)
Vertex_Buffer :: struct {
	buffer: mln_gfx.Buffer_Id,
	object: u32, // Borrowed: valid while the buffer lives.
	offset: u64,
}

// The vertex array that draws from a base vertex and a first instance.
@(private)
Vertex_Array :: struct {
	bases:  mln_gfx.Draw_Offsets,
	object: u32, // Owned, deleted with `delete_vertex_arrays`.
}

// The vertex buffers and index buffer of draws, and a vertex array for each base vertex and
// first instance they draw from, which OpenGL ES 3.0 draws don't take, so the attributes
// start at them.
@(private)
Geometry :: struct {
	// The shader whose program's attribute locations the vertex arrays take.
	shader:         mln_gfx.Shader_Id,
	layouts:        [dynamic]mln_gfx.Vertex_Buffer_Layout, // Owned.
	vertex_buffers: [dynamic]Vertex_Buffer, // Owned.
	// Whether a vertex buffer steps by instance. The driver of Android 8.0's emulator draws
	// nothing when a draw that isn't instanced reads per-instance attributes, so one instance
	// of them is an instanced draw too.
	instanced:      bool,
	index_buffer:   Vertex_Buffer,
	vertex_arrays:  [dynamic]Vertex_Array, // Owned.
	tags:           mln_gfx.Geometry_Tags,
}

// Frees what it lists, not the vertex arrays.
@(private)
geometry_destroy :: proc(self: ^Geometry) {
	support.destroy_list(&self.layouts, mln_gfx.vertex_buffer_layout_destroy)
	delete(self.vertex_buffers)
	delete(self.vertex_arrays)
	self^ = {}
}

@(private)
gl_gpu_buffer_info :: proc(id: mln_gfx.Buffer_Id, data: rawptr) -> (info: mln_gfx.Buffer_Info, ok: bool) {
	buffer := mln_gfx.slot_map_get(&(^Gl_Gpu)(data).buffers, id)
	if buffer == nil {
		return {}, false
	}
	return {usage = buffer.usage, size = buffer.size}, true
}

@(private)
gl_gpu_texture_info :: proc(id: mln_gfx.Texture_Id, data: rawptr) -> (info: mln_gfx.Texture_Info, ok: bool) {
	texture := mln_gfx.slot_map_get(&(^Gl_Gpu)(data).textures, id)
	if texture == nil {
		return {}, false
	}
	return texture_info(texture), true
}

@(private = "file")
gl_gpu_sampler_info :: proc(id: mln_gfx.Sampler_Id, data: rawptr) -> (info: mln_gfx.Sampler_Info, ok: bool) {
	sampler := mln_gfx.slot_map_get(&(^Gl_Gpu)(data).samplers, id)
	if sampler == nil {
		return {}, false
	}
	return {compare = sampler.compare}, true
}

@(private)
gl_gpu_create_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Buffer_Desc,
) -> (
	id: mln_gfx.Buffer_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	if desc.size > u64(max(i32)) - 3 {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%d bytes", desc.size))
	}
	size := support.next_multiple_of(desc.size, 4)
	buffer := Buffer {
		usage = desc.usage,
		size  = size,
	}
	if desc.usage == .Storage {
		elements := Elements {
			data = make([dynamic]u8, int(size), self.allocator),
		}
		buffer.object = mln_gfx.slot_map_insert(&self.elements, elements)
		return mln_gfx.slot_map_insert(&self.buffers, buffer), nil
	}
	if desc.usage == .Uniform {
		buffer.contents = make([dynamic]u8, int(size), self.allocator)
		if self.plain_uniforms {
			buffer.object = Uniform_Contents{}
			return mln_gfx.slot_map_insert(&self.buffers, buffer), nil
		}
	}
	defer if err != nil {
		buffer_destroy(&buffer)
	}
	gl_gpu_enter(self)
	object := gl_generate(self.gl_context.gl.GenBuffers)
	if object == 0 {
		return {}, mln_gfx.Gpu_Error_Invalid("OpenGL made no buffer")
	}
	buffer.object = object
	return mln_gfx.slot_map_insert(&self.buffers, buffer), nil
}

@(private)
gl_gpu_write_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	buffer: mln_gfx.Buffer_Id,
	offset: u64,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.buffers, buffer) or_return
	mln_gfx.check_write(offset, len(data), entry.size) or_return
	switch object in entry.object {
	case u32:
		if entry.usage == .Uniform && !buffer_write_uniform(entry, int(offset), data) {
			return nil
		}
		// The vertex array of calls outside draws takes an index buffer bound here.
		gl_gpu_current(self)
		gl := &self.gl_context.gl
		target := buffer_target(entry.usage)
		if !entry.allocated && offset == 0 && u64(len(data)) == entry.size {
			entry.allocated = true
			gl.BindBuffer(target, object)
			usage := u32(GL_DYNAMIC_DRAW) if entry.usage == .Uniform else GL_STATIC_DRAW
			gl.BufferData(target, len(data), raw_data(data), usage)
			return nil
		}
		buffer_allocate(entry, gl, &self.gl_context.state)
		if len(data) > 0 {
			gl.BindBuffer(target, object)
			gl.BufferSubData(target, int(offset), len(data), raw_data(data))
		}
	case Elements_Id:
		elements := mln_gfx.slot_map_get(&self.elements, object)
		if elements == nil {
			return mln_gfx.Gpu_Error_Unknown_Id("buffer")
		}
		// The open pass's next draw uploads them.
		if elements_write(elements, int(offset), data) {
			if pass, is_open := &self.pass.?; is_open {
				pass.state.bindings = nil
			}
		}
	case Uniform_Contents:
		// The open pass's next draw sets the uniforms.
		if buffer_write_uniform(entry, int(offset), data) {
			if pass, is_open := &self.pass.?; is_open {
				pass.state.bindings = nil
			}
		}
	}
	return nil
}

@(private)
gl_gpu_create_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Texture_Desc,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	internal, layout, kind, has_format := texture_format(desc.format)
	if !has_format {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s textures on OpenGL ES 3.0", mln_gfx.texture_format_debug_names[desc.format]))
	}
	size, limit := desc.size, self.caps.max_texture_size
	if mln_gfx.size_is_empty(size) || size.width > limit || size.height > limit {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: a texture of %d by %d pixels", desc.label, size.width, size.height))
	}
	sample_count := mln_gfx.check_samples(desc, self.caps.sample_counts) or_return
	levels := mln_gfx.check_mips(desc) or_return
	gl_gpu_current(self)
	gl, state := &self.gl_context.gl, &self.gl_context.state
	if sample_count > 1 {
		renderbuffer := multisampled_renderbuffer(gl, desc, internal, sample_count) or_return
		return gl_gpu_insert_texture(self, Object_Renderbuffer(renderbuffer), desc), nil
	}
	name := gl_generate(gl.GenTextures)
	if name == 0 {
		return {}, mln_gfx.Gpu_Error_Invalid("OpenGL made no texture")
	}
	state_activate_texture(state, gl, 0, name)
	for level in 0 ..< levels {
		width, height := i32(max(size.width >> level, 1)), i32(max(size.height >> level, 1))
		gl.TexImage2D(GL_TEXTURE_2D, i32(level), i32(internal), width, height, 0, layout, kind, nil)
	}
	// Its levels and no more, so that it is complete.
	gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, i32(levels) - 1)
	return gl_gpu_insert_texture(self, Object_Texture{name = name, owned = true}, desc), nil
}

// A renderbuffer of `desc`'s size with `sample_count` samples of the format `internal`. The
// context is current.
@(private = "file")
@(require_results)
multisampled_renderbuffer :: proc(
	gl: ^Gl,
	desc: ^mln_gfx.Texture_Desc,
	internal: u32,
	sample_count: u8,
) -> (
	renderbuffer: u32,
	err: mln_gfx.Gpu_Error,
) {
	// Errors recorded before belong to other calls.
	log_gl_errors(gl, "OpenGL error before creating a multisampled renderbuffer")
	renderbuffer = gl_generate(gl.GenRenderbuffers)
	if renderbuffer == 0 {
		return 0, mln_gfx.Gpu_Error_Invalid("OpenGL made no renderbuffer")
	}
	gl.BindRenderbuffer(GL_RENDERBUFFER, renderbuffer)
	width, height := i32(desc.size.width), i32(desc.size.height)
	gl.RenderbufferStorageMultisample(GL_RENDERBUFFER, i32(sample_count), internal, width, height)
	gl.BindRenderbuffer(GL_RENDERBUFFER, 0)
	errors := take_errors(gl)
	if len(errors) == 0 {
		return renderbuffer, nil
	}
	gl_delete(gl.DeleteRenderbuffers, renderbuffer)
	exhausted := slice.contains(errors, GL_OUT_OF_MEMORY)
	error := u32(GL_OUT_OF_MEMORY) if exhausted else errors[len(errors) - 1]
	message := fmt.tprintf(
		"%s: a renderbuffer of %d samples of %s (GL error %#x)",
		desc.label,
		sample_count,
		mln_gfx.texture_format_debug_names[desc.format],
		error,
	)
	switch error {
	case GL_OUT_OF_MEMORY:
		return 0, mln_gfx.Gpu_Error_Out_Of_Memory(message)
	case GL_INVALID_OPERATION:
		return 0, mln_gfx.Gpu_Error_Unsupported(message)
	}
	return 0, mln_gfx.Gpu_Error_Invalid(message)
}

@(private)
gl_gpu_insert_texture :: proc(
	self: ^Gl_Gpu,
	object: Texture_Object,
	desc: ^mln_gfx.Texture_Desc,
) -> mln_gfx.Texture_Id {
	texture := Texture{object, desc.size, desc.format, desc.usage, desc.mipmapped, max(desc.sample_count, 1)}
	return mln_gfx.slot_map_insert(&self.textures, texture)
}

// Takes a `GL_TEXTURE_2D` texture made elsewhere, such as a host's in the context's share
// group, of `desc`'s size, format, usage and mips, as a texture of this backend. Destroying
// it forgets it; the texture stays the caller's.
@(private)
gl_gpu_import_texture :: proc(self: ^Gl_Gpu, texture: u32, desc: ^mln_gfx.Texture_Desc) -> mln_gfx.Texture_Id {
	return gl_gpu_insert_texture(self, Object_Texture{name = texture}, desc)
}

// The textures of a framebuffer made elsewhere, which `gl_gpu_import_framebuffer` takes; a
// zero id for an attachment it doesn't have.
@(private)
Framebuffer_Textures :: struct {
	color:         mln_gfx.Texture_Id,
	depth_stencil: mln_gfx.Texture_Id,
}

// Takes a framebuffer made elsewhere, of `size` pixels, such as a window surface's default
// framebuffer (0) or a host's, as textures of this backend: its color attachment of the
// format `color`, which readbacks read, and its depth and stencil attachment of the format
// `depth_stencil`. A pass draws into them together, or into one of them alone. Destroying
// them forgets them; the framebuffer stays the caller's.
@(private)
gl_gpu_import_framebuffer :: proc(
	self: ^Gl_Gpu,
	framebuffer: u32,
	size: mln_gfx.Size,
	color, depth_stencil: Maybe(mln_gfx.Texture_Format),
) -> (
	textures: Framebuffer_Textures,
) {
	desc := mln_gfx.Texture_Desc {
		size = size,
		usage = {render_target = true},
		sample_count = 1,
	}
	if format, has_color := color.?; has_color {
		desc.format, desc.usage.copy_src = format, true
		textures.color = gl_gpu_insert_texture(self, Object_Framebuffer(framebuffer), &desc)
	}
	if format, has_depth := depth_stencil.?; has_depth {
		desc.format, desc.usage.copy_src = format, false
		textures.depth_stencil = gl_gpu_insert_texture(self, Object_Framebuffer(framebuffer), &desc)
	}
	return textures
}

@(private)
gl_gpu_write_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if !entry.usage.sampled {
		return mln_gfx.Gpu_Error_Invalid("a write to a texture that isn't sampled")
	}
	if _, is_video := entry.object.(Object_Video); is_video {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	region := region
	_ = mln_gfx.texture_region_write_bytes_per_row(&region, entry.size, entry.format, data) or_return
	name := texture_object_name(entry.object)
	if name == 0 {
		return mln_gfx.Gpu_Error_Invalid("a write to a framebuffer")
	}
	_, layout, kind, _ := texture_format(entry.format)
	gl_gpu_current(self)
	gl, state := &self.gl_context.gl, &self.gl_context.state
	state_set_pixel_store_unpack_alignment(state, gl, 1)
	state_activate_texture(state, gl, 0, name)
	gl.TexSubImage2D(
		GL_TEXTURE_2D,
		0,
		i32(region.x),
		i32(region.y),
		i32(region.size.width),
		i32(region.size.height),
		layout,
		kind,
		raw_data(data),
	)
	return nil
}

@(private)
gl_gpu_copy_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	source: mln_gfx.Copy_Source,
	regions: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("copying an image")
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if _, is_video := entry.object.(Object_Video); is_video {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	destination := texture_object_name(entry.object)
	if destination == 0 {
		return mln_gfx.Gpu_Error_Unknown_Id("destination texture")
	}
	if entry.format != .Rgba8_Unorm || !entry.usage.sampled {
		return mln_gfx.Gpu_Error_Invalid("incompatible GL image destination")
	}
	if id, is_own := source.(mln_gfx.Texture_Id); is_own {
		return gl_gpu_copy_own_texture(self, texture, id, regions)
	}
	source, _ := source.(^mln_gfx.Gpu_Image)
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if buffer := mln_gfx.gpu_image_downcast(source, mln_gfx.Hardware_Buffer_Image); buffer != nil {
			for &region in regions {
				mln_gfx.texture_copy_validate(&region, buffer.size, entry.size) or_return
			}
			if len(regions) == 0 {
				return nil
			}
			gl_gpu_current(self)
			name := gl_gpu_hardware_buffer_texture(self, buffer) or_return
			defer delete_texture_object(&self.gl_context.gl, &self.gl_context.state, &name)
			gl_gpu_copy_regions(self, name, destination, regions) or_return
			append(&self.pending_images, support.arc_clone(source))
			return nil
		}
	}
	image := mln_gfx.gpu_image_downcast(source, Gl_Image)
	if image == nil {
		return mln_gfx.Gpu_Error_Unsupported("expected a GL image")
	}
	for &region in regions {
		mln_gfx.texture_copy_validate(&region, image.size, entry.size) or_return
	}
	if len(regions) == 0 {
		return nil
	}
	gl_gpu_current(self)
	gl := &self.gl_context.gl
	when ODIN_OS == .JS {
		name := texture_import(image.texture)
		defer gl_delete(gl.DeleteTextures, name)
	} else {
		name := image.texture
		if name == destination || !gl.IsTexture(name) {
			return mln_gfx.Gpu_Error_Invalid("invalid GL image")
		}
		if image.ready_fence != nil {
			gl.WaitSync(image.ready_fence, 0, GL_TIMEOUT_IGNORED)
		}
	}
	gl_gpu_copy_regions(self, name, destination, regions) or_return
	when ODIN_OS != .JS {
		append(&self.pending_images, support.arc_clone(source))
	}
	return nil
}

// Copies `regions` from `source`, a texture of the backend's, into `destination`, which is
// sampled RGBA8. A texture that passes drew has its top row last, as GL stores it, and a
// sampled one first, which a blit turns over.
@(private = "file")
gl_gpu_copy_own_texture :: proc(
	self: ^Gl_Gpu,
	destination, source: mln_gfx.Texture_Id,
	regions: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	from := mln_gfx.slot_map_require(&self.textures, source) or_return
	to := mln_gfx.slot_map_require(&self.textures, destination) or_return
	if !from.usage.copy_src ||
	   from.format != .Rgba8_Unorm ||
	   from.sample_count != 1 ||
	   source == destination ||
	   texture_object_name(from.object) == texture_object_name(to.object) {
		return mln_gfx.Gpu_Error_Invalid("incompatible GL source")
	}
	size, flips := from.size, from.usage.render_target
	for &region in regions {
		mln_gfx.texture_copy_validate(&region, size, to.size) or_return
	}
	if len(regions) == 0 {
		return nil
	}
	gl_gpu_current(self)
	gl, state := &self.gl_context.gl, &self.gl_context.state
	read := gl_gpu_framebuffer_of(self, source, {}, "copy source") or_return
	draw := gl_gpu_framebuffer_of(self, destination, {}, "copy destination") or_return
	// The scissor clips a blit.
	state_set_scissor(state, gl, nil)
	gl.BindFramebuffer(GL_READ_FRAMEBUFFER, read)
	gl.BindFramebuffer(GL_DRAW_FRAMEBUFFER, draw)
	for region in regions {
		x, y := i32(region.source.x), i32(region.source.y)
		width, height := i32(region.source.size.width), i32(region.source.size.height)
		top, bottom := y, y + height
		if flips {
			top, bottom = i32(size.height) - top, i32(size.height) - bottom
		}
		to_x, to_y := i32(region.x), i32(region.y)
		gl.BlitFramebuffer(
			x,
			top,
			x + width,
			bottom,
			to_x,
			to_y,
			to_x + width,
			to_y + height,
			GL_COLOR_BUFFER_BIT,
			GL_NEAREST,
		)
	}
	state_dirty_framebuffer(state)
	return nil
}

// Copies `regions`, which are valid, from the top level of the texture `source` into that of
// `destination`, on the current context.
@(private = "file")
gl_gpu_copy_regions :: proc(
	self: ^Gl_Gpu,
	source, destination: u32,
	regions: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	gl, state := &self.gl_context.gl, &self.gl_context.state
	if self.copy_framebuffer == 0 {
		self.copy_framebuffer = gl_generate(gl.GenFramebuffers)
		if self.copy_framebuffer == 0 {
			return mln_gfx.Gpu_Error_Invalid("OpenGL made no framebuffer")
		}
	}
	state_bind_framebuffer(state, gl, self.copy_framebuffer)
	gl.FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, source, 0)
	state_activate_texture(state, gl, 0, destination)
	for region in regions {
		from := region.source
		gl.CopyTexSubImage2D(
			GL_TEXTURE_2D,
			0,
			i32(region.x),
			i32(region.y),
			i32(from.x),
			i32(from.y),
			i32(from.size.width),
			i32(from.size.height),
		)
	}
	// Detached, so that the framebuffer doesn't keep the image's texture.
	gl.FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, 0, 0)
	return nil
}

@(private)
gl_gpu_generate_mipmaps :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("generating mips")
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	name := texture_object_name(entry.object)
	if name == 0 || !entry.mipmapped {
		return mln_gfx.Gpu_Error_Invalid("generating the mips of a texture without them")
	}
	gl_gpu_current(self)
	gl := &self.gl_context.gl
	state_activate_texture(&self.gl_context.state, gl, 0, name)
	gl.GenerateMipmap(GL_TEXTURE_2D)
	return nil
}

// A GL sampler of `state` that minifies with `min_filter`, or 0 where GL makes none.
@(private = "file")
sampler_object :: proc(gl: ^Gl, state: mln_gfx.Sampler_State, min_filter: i32, anisotropy: f32) -> u32 {
	sampler := gl_generate(gl.GenSamplers)
	if sampler == 0 {
		return 0
	}
	gl.SamplerParameteri(sampler, GL_TEXTURE_MIN_FILTER, min_filter)
	gl.SamplerParameteri(sampler, GL_TEXTURE_MAG_FILTER, texture_filter(state.filter))
	gl.SamplerParameteri(sampler, GL_TEXTURE_WRAP_S, texture_wrap(state.wrap_u))
	gl.SamplerParameteri(sampler, GL_TEXTURE_WRAP_T, texture_wrap(state.wrap_v))
	if anisotropy > 1 {
		gl.SamplerParameterf(sampler, GL_TEXTURE_MAX_ANISOTROPY, anisotropy)
	}
	if compare, compares := state.compare.?; compares {
		gl.SamplerParameteri(sampler, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE)
		gl.SamplerParameteri(sampler, GL_TEXTURE_COMPARE_FUNC, i32(compare_function(compare)))
	}
	return sampler
}

@(private)
gl_gpu_create_sampler :: proc(
	gpu: ^mln_gfx.Gpu,
	state: mln_gfx.Sampler_State,
) -> (
	id: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	mipmapped := mln_gfx.sampler_state_uses_mipmaps(state)
	min_filter := texture_filter(state.filter)
	if mipmapped {
		min_filter = GL_LINEAR_MIPMAP_LINEAR if state.filter == .Linear else GL_NEAREST_MIPMAP_LINEAR
	}
	anisotropy := min(f32(mln_gfx.sampler_state_anisotropy(state)), self.max_anisotropy)
	gl_gpu_current(self)
	gl := &self.gl_context.gl
	sampler := Sampler {
		object  = sampler_object(gl, state, min_filter, anisotropy),
		compare = state.compare != nil,
	}
	if sampler.object != 0 && mipmapped {
		sampler.unmipmapped = sampler_object(gl, state, texture_filter(state.filter), 1)
	}
	if sampler.object == 0 || mipmapped && sampler.unmipmapped == 0 {
		delete_sampler(gl, &self.gl_context.state, sampler)
		return {}, mln_gfx.Gpu_Error_Invalid("OpenGL made no sampler")
	}
	return mln_gfx.slot_map_insert(&self.samplers, sampler), nil
}

@(private)
gl_gpu_create_pipeline :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	id: mln_gfx.Pipeline_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	program := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	for locations, step in program.locations {
		for read in locations {
			if !layouts_give(desc.vertex_buffers, step, read.location) {
				return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s reads attribute %d, which no buffer gives", program.name, read.location))
			}
		}
	}
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, len(desc.vertex_buffers), context.temp_allocator)
	for &layout, i in desc.vertex_buffers {
		layouts[i] = &layout
	}
	pipeline := Pipeline {
		program = program.object,
		state = desc.state,
		tags = {
			shader = desc.shader,
			layout = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
			targets = desc.targets,
		},
	}
	return mln_gfx.dependents_insert_pipeline(&self.dependents, &self.pipelines, desc.shader, pipeline), nil
}

// Whether a buffer of `layouts` that steps by `step` has the attribute at `location`.
@(private = "file")
layouts_give :: proc(layouts: []mln_gfx.Vertex_Buffer_Layout, step: mln_gfx.Vertex_Step, location: u32) -> bool {
	for layout in layouts {
		if layout.step != step {
			continue
		}
		for attribute in layout.attributes {
			if attribute.location == location {
				return true
			}
		}
	}
	return false
}

@(private)
gl_gpu_create_bindings :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Bindings_Desc,
) -> (
	id: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	program := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	lookup := mln_gfx.Lookup {
		buffer  = gl_gpu_buffer_info,
		texture = gl_gpu_texture_info,
		sampler = gl_gpu_sampler_info,
		data    = self,
	}
	elements := mln_gfx.check_bindings(
		desc,
		program.reads[:],
		self.caps.buffer_offset_alignment,
		self.caps.binds_vertex_buffers,
		&lookup,
	) or_return
	bindings := Bindings {
		blocks = make([dynamic]Bound_Block, 0, len(program.blocks), self.allocator),
		textures = make([dynamic]Texture_Binding, 0, len(program.textures), self.allocator),
		tags = {shader = desc.shader, elements = elements},
	}
	defer if err != nil {
		bindings_destroy(&bindings)
	}
	for &block in program.blocks {
		range := gl_gpu_block_range(self, desc, program, &block) or_return
		if _, reads_element := range.(Block_Range_Element); reads_element {
			bindings.elements = true
		}
		append(&bindings.blocks, Bound_Block{block.id, range, block.size})
	}
	for slot in program.textures {
		texture_id, sampler_id, is_bound := mln_gfx.bindings_desc_texture(desc, slot)
		if !is_bound {
			return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s samples texture %d, which no entry binds", program.name, slot))
		}
		texture := mln_gfx.slot_map_require(&self.textures, texture_id) or_return
		sampler := mln_gfx.slot_map_require(&self.samplers, sampler_id) or_return
		video, is_video := texture.object.(Object_Video)
		binding := Texture_Binding {
			unit     = u32(slot),
			texture  = texture_object_name(texture.object),
			external = is_video && video.external,
			sampler  = sampler.object,
		}
		if !texture.mipmapped && sampler.unmipmapped != 0 {
			binding.sampler = sampler.unmipmapped
		}
		append(&bindings.textures, binding)
	}
	return mln_gfx.dependents_insert_bindings(&self.dependents, &self.bindings, desc, bindings), nil
}

// Where `block` of `program` reads what `desc` binds for it.
@(private = "file")
gl_gpu_block_range :: proc(
	self: ^Gl_Gpu,
	desc: ^mln_gfx.Bindings_Desc,
	program: ^Program,
	block: ^Block,
) -> (
	range: Block_Range,
	err: mln_gfx.Gpu_Error,
) {
	bound, is_bound := mln_gfx.bindings_desc_buffer(desc, block.id)
	if !is_bound {
		return {}, block_error(desc, program, block, "no entry binds it")
	}
	buffer := mln_gfx.slot_map_require(&self.buffers, bound.buffer) or_return
	switch object in buffer.object {
	case u32, Uniform_Contents:
		if block.element_size > 0 {
			return {}, block_error(desc, program, block, "a uniform buffer bound to a block of a storage buffer's elements")
		}
		name, _ := buffer.object.(u32)
		return Block_Range_Uniform{bound.buffer, name, int(bound.offset), int(bound.size)}, nil
	case Elements_Id:
		if block.element_size == 0 {
			return {}, block_error(desc, program, block, "a storage buffer bound to a block that reads no elements")
		}
		if bound.offset % u64(block.element_size) != 0 {
			return {}, block_error(desc, program, block, "a storage buffer bound between elements")
		}
		return Block_Range_Element{object, bound.offset / u64(block.element_size)}, nil
	}
	return {}, nil
}

@(private = "file")
block_error :: proc(
	desc: ^mln_gfx.Bindings_Desc,
	program: ^Program,
	block: ^Block,
	problem: string,
) -> mln_gfx.Gpu_Error {
	return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s block %d: %s", desc.label, program.name, block.id, problem))
}

// The GL buffer of `id`, a vertex or index buffer.
@(private = "file")
gl_gpu_geometry_buffer :: proc(self: ^Gl_Gpu, id: mln_gfx.Buffer_Id) -> (object: u32, err: mln_gfx.Gpu_Error) {
	buffer := mln_gfx.slot_map_require(&self.buffers, id) or_return
	is_buffer: bool
	object, is_buffer = buffer.object.(u32)
	if !is_buffer {
		return 0, mln_gfx.Gpu_Error_Invalid("geometry of a uniform or storage buffer")
	}
	return object, nil
}

@(private)
gl_gpu_create_geometry :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Geometry_Desc,
) -> (
	id: mln_gfx.Geometry_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	mln_gfx.slot_map_check(&self.shaders, desc.shader) or_return
	ranges := mln_gfx.check_geometry(desc, gl_gpu_buffer_info, rawptr(self)) or_return
	geometry := Geometry {
		shader         = desc.shader,
		layouts        = make([dynamic]mln_gfx.Vertex_Buffer_Layout, 0, len(desc.vertex_buffers), self.allocator),
		vertex_buffers = make([dynamic]Vertex_Buffer, 0, len(desc.vertex_buffers), self.allocator),
		index_buffer   = {desc.index_buffer, gl_gpu_geometry_buffer(self, desc.index_buffer) or_return, 0},
		vertex_arrays  = make([dynamic]Vertex_Array, self.allocator),
	}
	defer if err != nil {
		geometry_destroy(&geometry)
	}
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, len(desc.vertex_buffers), context.temp_allocator)
	for binding, i in desc.vertex_buffers {
		object := gl_gpu_geometry_buffer(self, binding.slice.buffer) or_return
		layouts[i] = binding.layout
		append(&geometry.layouts, mln_gfx.vertex_buffer_layout_clone(binding.layout, self.allocator))
		append(&geometry.vertex_buffers, Vertex_Buffer{binding.slice.buffer, object, binding.slice.offset})
		geometry.instanced ||= binding.layout.step == .Instance
	}
	geometry.tags = {
		layout = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
		ranges = ranges,
	}
	return mln_gfx.dependents_insert_geometry(&self.dependents, &self.geometries, desc, geometry), nil
}

// Deletes the GL objects of `resource`, which GL keeps until the commands so far are done
// with them. An attachment of the open pass goes when the pass ends.
//
// Deleting binds nothing, so the open pass's state stays.
@(private)
gl_gpu_destroy_resource :: proc(gpu: ^mln_gfx.Gpu, resource: mln_gfx.Resource_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	mln_gfx.dependents_remove(&self.dependents, resource) or_return
	gl, state := &self.gl_context.gl, &self.gl_context.state
	switch id in resource {
	case mln_gfx.Buffer_Id:
		buffer := mln_gfx.slot_map_remove(&self.buffers, id) or_break
		object: u32
		switch what in buffer.object {
		case u32:
			object = what
		case Elements_Id:
			elements := mln_gfx.slot_map_remove(&self.elements, what) or_break
			object = elements.object
			elements_destroy(&elements)
		case Uniform_Contents:
		}
		buffer_destroy(&buffer)
		if object != 0 {
			gl_gpu_enter(self)
			delete_buffer(gl, state, object)
		}
	case mln_gfx.Texture_Id:
		texture := mln_gfx.slot_map_remove(&self.textures, id) or_break
		if video, is_video := texture.object.(Object_Video); is_video {
			append(&self.pending_images, video.lease)
		}
		owned := texture_object_owned(texture.object)
		pass, is_open := &self.pass.?
		if is_open && (pass.color == id || pass.depth_stencil == id || pass.resolve_target == id) {
			append(&pass.destroyed, Destroyed_Texture{id, owned})
		} else {
			gl_gpu_delete_texture(self, id, owned)
		}
	case mln_gfx.Sampler_Id:
		sampler := mln_gfx.slot_map_remove(&self.samplers, id) or_break
		gl_gpu_enter(self)
		delete_sampler(gl, state, sampler)
	case mln_gfx.Shader_Id:
		program := mln_gfx.slot_map_remove(&self.shaders, id) or_break
		gl_gpu_enter(self)
		delete_program(gl, state, program.object)
		program_destroy(&program)
	case mln_gfx.Pipeline_Id:
		_, _ = mln_gfx.slot_map_remove(&self.pipelines, id)
	case mln_gfx.Bindings_Id:
		bindings := mln_gfx.slot_map_remove(&self.bindings, id) or_break
		bindings_destroy(&bindings)
	case mln_gfx.Geometry_Id:
		geometry := mln_gfx.slot_map_remove(&self.geometries, id) or_break
		gl_gpu_enter(self)
		delete_vertex_arrays(gl, state, &geometry)
		geometry_destroy(&geometry)
	case mln_gfx.Readback_Id:
		texels := mln_gfx.slot_map_remove(&self.readbacks, id) or_break
		delete(texels)
	}
	return nil
}

// Deletes the framebuffers that draw into `texture`, and `owned`, its GL object if the
// backend made it.
@(private)
gl_gpu_delete_texture :: proc(self: ^Gl_Gpu, texture: mln_gfx.Texture_Id, owned: Owned_Object) {
	gl_gpu_enter(self)
	gl, state := &self.gl_context.gl, &self.gl_context.state
	#reverse for framebuffer, index in self.framebuffers {
		if framebuffer.color == texture || framebuffer.depth_stencil == texture {
			state_forget_framebuffer(state, framebuffer.object)
			gl_delete(gl.DeleteFramebuffers, framebuffer.object)
			unordered_remove(&self.framebuffers, index)
		}
	}
	delete_owned_object(gl, state, owned)
}

// The framebuffer of `color` and `depth_stencil`, a zero id for none, made on first use, for
// what `label` names, or the imported framebuffer they are of. The context is current.
@(private)
gl_gpu_framebuffer_of :: proc(
	self: ^Gl_Gpu,
	color, depth_stencil: mln_gfx.Texture_Id,
	label: string,
) -> (
	framebuffer: u32,
	err: mln_gfx.Gpu_Error,
) {
	color_texture := mln_gfx.slot_map_get(&self.textures, color)
	depth_texture := mln_gfx.slot_map_get(&self.textures, depth_stencil)
	color_import, imports_color := imported_framebuffer(color_texture)
	depth_import, imports_depth := imported_framebuffer(depth_texture)
	switch {
	case !imports_color && !imports_depth:
	case imports_color && depth_stencil == {}:
		return color_import, nil
	case imports_depth && color == {}:
		return depth_import, nil
	case imports_color && imports_depth && color_import == depth_import:
		return color_import, nil
	case:
		return 0, mln_gfx.Gpu_Error_Invalid(
			fmt.tprintf("%s: an attachment of an imported framebuffer with another framebuffer's", label),
		)
	}
	for made in self.framebuffers {
		if made.color == color && made.depth_stencil == depth_stencil {
			return made.object, nil
		}
	}
	gl, state := &self.gl_context.gl, &self.gl_context.state
	framebuffer = gl_generate(gl.GenFramebuffers)
	if framebuffer == 0 {
		return 0, mln_gfx.Gpu_Error_Invalid("OpenGL made no framebuffer")
	}
	state_bind_framebuffer(state, gl, framebuffer)
	if color_texture != nil {
		attach(gl, GL_COLOR_ATTACHMENT0, color_texture.object)
	} else {
		// Desktop OpenGL 3.3 finds a framebuffer incomplete where a draw or read buffer has no
		// attachment.
		none := u32(GL_NONE)
		gl.DrawBuffers(1, &none)
		gl.ReadBuffer(GL_NONE)
	}
	if depth_texture != nil {
		has_stencil := mln_gfx.texture_format_has_stencil(depth_texture.format)
		attach(gl, GL_DEPTH_STENCIL_ATTACHMENT if has_stencil else GL_DEPTH_ATTACHMENT, depth_texture.object)
	}
	if CHECKS_EVERY_FRAMEBUFFER || !surely_attaches(color_texture) || !surely_attaches(depth_texture) {
		if status := gl.CheckFramebufferStatus(GL_FRAMEBUFFER); status != GL_FRAMEBUFFER_COMPLETE {
			state_forget_framebuffer(state, framebuffer)
			gl_delete(gl.DeleteFramebuffers, framebuffer)
			return 0, mln_gfx.Gpu_Error_Invalid(
				fmt.tprintf("%s: GL can't draw into its attachments (%#x)", label, status),
			)
		}
	}
	append(&self.framebuffers, Framebuffer{color, depth_stencil, framebuffer})
	return framebuffer, nil
}

// Whether each framebuffer is asked whether it is complete. `checkFramebufferStatus` waits
// for the browser's GPU process, and the drapes and offscreen targets of a frame make many
// framebuffers, so in a browser an optimized build asks only of those that may not be.
@(private = "file")
CHECKS_EVERY_FRAMEBUFFER :: ODIN_OS != .JS || !ODIN_DISABLE_ASSERT

// Whether WebGL2 draws into `format` without an extension, which it needs for colors of
// floats.
@(private)
@(require_results)
webgl2_renders_into :: proc(format: mln_gfx.Texture_Format) -> bool {
	#partial switch format {
	case .R8_Unorm, .Rg8_Unorm, .Rgba8_Unorm, .Rgba8_Unorm_Srgb, .Rgb10a2_Unorm:
		return true
	case .Depth16_Unorm, .Depth32_Float, .Depth24_Plus_Stencil8, .Depth32_Float_Stencil8:
		return true
	}
	return false
}

// Whether `texture`, nil for no attachment, attaches to any framebuffer of WebGL2: one that
// the backend made, of a format that WebGL2 draws into.
@(private = "file")
@(require_results)
surely_attaches :: proc(texture: ^Texture) -> bool {
	if texture == nil {
		return true
	}
	#partial switch object in texture.object {
	case Object_Texture:
		return object.owned && !object.hosts && webgl2_renders_into(texture.format)
	case Object_Renderbuffer:
		return webgl2_renders_into(texture.format)
	}
	return false
}

@(private = "file")
imported_framebuffer :: proc(texture: ^Texture) -> (framebuffer: u32, ok: bool) {
	if texture == nil {
		return 0, false
	}
	object := texture.object.(Object_Framebuffer) or_return
	return u32(object), true
}

// The framebuffer that a pass resolves into on its way to the default framebuffer, whose
// format may be another than the samples', which OpenGL ES doesn't resolve them into. It
// lasts until another pass needs one of another size or format.
@(private)
Resolve_Scratch :: struct {
	framebuffer:  u32, // Owned; 0 before the first.
	renderbuffer: u32, // Owned.
	size:         mln_gfx.Size,
	format:       mln_gfx.Texture_Format,
}

@(private)
resolve_scratch_destroy :: proc(self: ^Resolve_Scratch, gl: ^Gl, state: ^State) {
	if self.framebuffer != 0 {
		state_forget_framebuffer(state, self.framebuffer)
		gl_delete(gl.DeleteFramebuffers, self.framebuffer)
	}
	if self.renderbuffer != 0 {
		gl_delete(gl.DeleteRenderbuffers, self.renderbuffer)
	}
	self^ = {}
}

// The scratch framebuffer of `size` and `format`, with one sample. The context is current.
@(private)
gl_gpu_resolve_scratch_of :: proc(
	self: ^Gl_Gpu,
	size: mln_gfx.Size,
	format: mln_gfx.Texture_Format,
) -> (
	framebuffer: u32,
	err: mln_gfx.Gpu_Error,
) {
	scratch := &self.resolve_scratch
	if scratch.framebuffer != 0 && scratch.size == size && scratch.format == format {
		return scratch.framebuffer, nil
	}
	internal, _, _, has_format := texture_format(format)
	if !has_format {
		return 0, mln_gfx.Gpu_Error_Unsupported(
			fmt.tprintf("resolving %s on OpenGL ES 3.0", mln_gfx.texture_format_debug_names[format]),
		)
	}
	gl, state := &self.gl_context.gl, &self.gl_context.state
	resolve_scratch_destroy(scratch, gl, state)
	defer if err != nil {
		resolve_scratch_destroy(scratch, gl, state)
	}
	scratch^ = {
		renderbuffer = gl_generate(gl.GenRenderbuffers),
		framebuffer  = gl_generate(gl.GenFramebuffers),
		size         = size,
		format       = format,
	}
	if scratch.renderbuffer == 0 || scratch.framebuffer == 0 {
		return 0, mln_gfx.Gpu_Error_Invalid("OpenGL made no framebuffer to resolve into")
	}
	gl.BindRenderbuffer(GL_RENDERBUFFER, scratch.renderbuffer)
	gl.RenderbufferStorage(GL_RENDERBUFFER, internal, i32(size.width), i32(size.height))
	gl.BindRenderbuffer(GL_RENDERBUFFER, 0)
	state_bind_framebuffer(state, gl, scratch.framebuffer)
	gl.FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, scratch.renderbuffer)
	if CHECKS_EVERY_FRAMEBUFFER || !webgl2_renders_into(format) {
		if status := gl.CheckFramebufferStatus(GL_FRAMEBUFFER); status != GL_FRAMEBUFFER_COMPLETE {
			return 0, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("GL can't resolve into a renderbuffer (%#x)", status))
		}
	}
	return scratch.framebuffer, nil
}

// Attaches a texture that passes draw into to the bound framebuffer.
@(private = "file")
attach :: proc(gl: ^Gl, attachment: u32, object: Texture_Object) {
	// A video frame's plane is only sampled, so no pass or readback attaches it.
	#partial switch it in object {
	case Object_Texture:
		gl.FramebufferTexture2D(GL_FRAMEBUFFER, attachment, GL_TEXTURE_2D, it.name, 0)
	case Object_Renderbuffer:
		gl.FramebufferRenderbuffer(GL_FRAMEBUFFER, attachment, GL_RENDERBUFFER, u32(it))
	}
}
