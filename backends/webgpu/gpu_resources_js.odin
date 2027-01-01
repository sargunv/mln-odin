package mln_backends_webgpu

// The resources of a `Web_Gpu`: how it makes, writes and destroys them.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// The words of an entry of `bind_group_create`.
@(private)
BIND_GROUP_WORDS :: 5

// The pages that a small buffer goes to.
@(private)
Page_Kind :: enum {
	Uniform,
	Storage,
	Geometry,
}

@(private = "file", rodata)
page_kinds := [mln_gfx.Buffer_Usage]Page_Kind {
	.Vertex  = .Geometry,
	.Index   = .Geometry,
	.Uniform = .Uniform,
	.Storage = .Storage,
}

@(private = "file", rodata)
page_usages := [Page_Kind]Buffer_Usages {
	.Uniform  = {.Uniform, .Storage, .Copy_Dst},
	.Storage  = {.Uniform, .Storage, .Copy_Dst},
	.Geometry = {.Vertex, .Storage, .Index, .Copy_Dst},
}

@(private)
Buffer :: struct {
	// Borrowed from its page, or Owned by a buffer without a slot.
	buffer:  Object,
	usage:   mln_gfx.Buffer_Usage,
	offset:  u64,
	size:    u64,
	// Where it is in its page; nil for a buffer of its own.
	slot:    Maybe(mln_gfx.Page_Slot),
	// The end of what was written to its slot.
	written: u64,
}

@(private)
buffer_destroy :: proc(self: ^Buffer) {
	if self.slot == nil {
		object_destroy_resource(self.buffer)
	}
	self^ = {}
}

@(private)
Texture :: struct {
	texture:      Object, // Owned.
	// Whether the `GPUTexture` is destroyed with the entry, rather than imported.
	made:         bool,
	// Whether it has no memory, so that no pass can store or load it.
	transient:    bool,
	format:       Maybe(mln_gfx.Texture_Format),
	size:         mln_gfx.Size,
	usage:        mln_gfx.Texture_Usage,
	sample_count: u8,
	// Every level, which shaders read, and passes draw into without mips.
	view:         Object, // Owned.
	// Level 0 of a texture with mips, which passes draw into.
	attachment:   Object, // Owned.
	// The levels of a texture with mips, 0 of one without.
	mip_levels:   u32,
	compute_mips: bool,
	// What makes the mips; the zero object before the first time.
	mip_chain:    Object, // Owned.
}

@(private)
texture_destroy :: proc(self: ^Texture) {
	texture_destroy_views(self)
	if self.made {
		object_destroy_resource(self.texture)
	} else {
		web.object_destroy(&self.texture)
	}
	self^ = {}
}

@(private = "file")
texture_destroy_views :: proc(self: ^Texture) {
	web.object_destroy(&self.view)
	web.object_destroy(&self.attachment)
	web.object_destroy(&self.mip_chain)
}

// What a pass draws into. Borrowed: valid while the texture lives.
@(private, require_results)
texture_attachment :: proc(self: ^Texture) -> Object {
	return self.view if self.attachment == {} else self.attachment
}

@(private, require_results)
texture_checked_info :: proc(self: ^Texture) -> mln_gfx.Texture_Info {
	return {format = self.format, size = self.size, usage = self.usage, sample_count = self.sample_count}
}

@(private)
Sampler :: struct {
	object:  Object, // Owned.
	compare: bool,
}

@(private)
Shader :: struct {
	program:         ^mln_gfx.Program, // Borrowed: static.
	vertex:          Object, // Owned.
	fragment:        Object, // Owned.
	// The layouts of the two groups, each the zero object where it has no entry.
	// Borrowed from `Web_Gpu.group_layouts`.
	layouts:         [BIND_GROUPS]Object,
	pipeline_layout: Object, // Owned.
	index:           mln_gfx.Webgpu_Draw_Index,
	reads:           [dynamic]mln_gfx.Shader_Binding, // Owned.
	// How many of `reads` are buffers, which come first.
	buffer_count:    int,
}

@(private)
shader_destroy :: proc(self: ^Shader) {
	web.object_destroy(&self.vertex)
	web.object_destroy(&self.fragment)
	web.object_destroy(&self.pipeline_layout)
	delete(self.reads)
	self^ = {}
}

@(private)
Pipeline :: struct {
	pipeline:                Object, // Owned.
	tags:                    mln_gfx.Pipeline_Tags,
	// Whether what a draw sets of these changes what it draws.
	reads_stencil_reference: bool,
	reads_blend_constant:    bool,
}

@(private)
pipeline_destroy :: proc(self: ^Pipeline) {
	web.object_destroy(&self.pipeline)
	self^ = {}
}

// How many groups bindings have: `mln_gfx.WEBGPU_BUFFER_GROUP` and
// `mln_gfx.WEBGPU_TEXTURE_GROUP`.
@(private)
BIND_GROUPS :: 2

// A `GPUBindGroup` that bindings of the same resources share, which goes with the
// last of them.
@(private)
Bind_Group :: struct {
	object: Object, // Owned.
	// The layout, then the words of its entries. Owned: the bytes are the key of its
	// entry in `Web_Gpu.bind_groups`.
	key:    []u32,
	// The live bindings that share it.
	users:  int,
}

@(private)
bind_group_free :: proc(self: ^Bind_Group, allocator: runtime.Allocator) {
	web.object_destroy(&self.object)
	delete(self.key, allocator)
	free(self, allocator)
}

@(private)
Bindings :: struct {
	// Shares, for `web_gpu_release_groups`; nil where the shader reads nothing of a
	// group.
	groups:  [BIND_GROUPS]^Bind_Group,
	// The shader's. Borrowed: compared alone.
	layouts: [BIND_GROUPS]Object,
	index:   mln_gfx.Webgpu_Draw_Index,
	tags:    mln_gfx.Bindings_Tags,
}

@(private)
Vertex_Buffer :: struct {
	buffer: Object, // Borrowed: valid while the `Buffer` lives.
	offset: u32,
	size:   u32,
}

@(private)
Geometry :: struct {
	vertex_buffers: [dynamic]Vertex_Buffer, // Owned.
	index_buffer:   Object, // Borrowed: valid while the `Buffer` lives.
	// The first index in the page, which draws bind whole, so that geometry of
	// one page shares the binding. The checks of a draw keep it in the buffer.
	first_index:    u32,
	tags:           mln_gfx.Geometry_Tags,
}

@(private)
geometry_destroy :: proc(self: ^Geometry) {
	delete(self.vertex_buffers)
	self^ = {}
}

@(private)
web_gpu_buffer_info :: proc(id: mln_gfx.Buffer_Id, data: rawptr) -> (info: mln_gfx.Buffer_Info, ok: bool) {
	buffer := mln_gfx.slot_map_get(&(^Web_Gpu)(data).buffers, id)
	if buffer == nil {
		return {}, false
	}
	return {usage = buffer.usage, size = buffer.size}, true
}

@(private)
web_gpu_texture_info :: proc(id: mln_gfx.Texture_Id, data: rawptr) -> (info: mln_gfx.Texture_Info, ok: bool) {
	texture := mln_gfx.slot_map_get(&(^Web_Gpu)(data).textures, id)
	if texture == nil {
		return {}, false
	}
	return texture_checked_info(texture), true
}

@(private = "file")
web_gpu_sampler_info :: proc(id: mln_gfx.Sampler_Id, data: rawptr) -> (info: mln_gfx.Sampler_Info, ok: bool) {
	sampler := mln_gfx.slot_map_get(&(^Web_Gpu)(data).samplers, id)
	if sampler == nil {
		return {}, false
	}
	return {compare = sampler.compare}, true
}

@(private)
web_gpu_create_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Buffer_Desc,
) -> (
	id: mln_gfx.Buffer_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	info := &self.device.shared.info
	// The device's limit is below 2^32, so rounding a size within it up can't
	// overflow.
	size := desc.size
	if size <= u64(info.max_buffer_size) {
		size = support.next_multiple_of(size, COPY_BUFFER_ALIGNMENT)
	}
	if size > u64(info.max_buffer_size) {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s exceeds the WebGPU buffer size limit", desc.label))
	}
	kind := page_kinds[desc.usage]
	Making :: struct {
		device: Object,
		kind:   Page_Kind,
	}
	make_ :: proc(size: int, data: ^Making) -> (buffer: Object, err: mln_gfx.Gpu_Error) {
		return buffer_create(data.device, f64(size), page_usages[data.kind]), nil
	}
	making := Making{info.device, kind}
	if size > u64(page_sizes[kind] / 4) {
		buffer := make_(int(size), &making) or_return
		return mln_gfx.slot_map_insert(&self.buffers, Buffer{buffer = buffer, usage = desc.usage, size = size}), nil
	}
	alignment: int
	switch desc.usage {
	case .Vertex, .Storage:
		alignment = self.storage_alignment
	case .Index:
		alignment = COPY_BUFFER_ALIGNMENT
	case .Uniform:
		alignment = UNIFORM_ALIGNMENT
	}
	taken := max(int(size), COPY_BUFFER_ALIGNMENT)
	if kind != .Geometry {
		taken = support.next_multiple_of(taken, alignment)
	}
	buffer, slot := mln_gfx.pages_allocate(&self.pages[kind], taken, alignment, make_, &making) or_return
	return mln_gfx.slot_map_insert(
			&self.buffers,
			Buffer{buffer = buffer, usage = desc.usage, offset = u64(slot.range.start), size = size, slot = slot},
		),
		nil
}

@(private)
web_gpu_write_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	buffer: mln_gfx.Buffer_Id,
	offset: u64,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.buffers, buffer) or_return
	mln_gfx.check_write(offset, len(data), entry.size) or_return
	end := offset + u64(len(data))
	padded := u64(len(data))
	// A write that ends what its slot holds goes on through the slot's padding, so
	// that writes to slots side by side make one copy.
	if slot, in_page := entry.slot.?; in_page && end >= entry.written {
		entry.written = end
		padded = u64(slot.range.end - slot.range.start) - offset
	}
	writes_write(&self.writes, &self.device, entry.buffer, entry.offset + offset, data, padded)
	return nil
}

// A buffer's last bytes past a multiple of 4 go through the module's memory.
@(private)
web_gpu_write_buffer_from_host :: proc(
	gpu: ^mln_gfx.Gpu,
	buffer: mln_gfx.Buffer_Id,
	offset: u64,
	array: web.Object,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.buffers, buffer) or_return
	size := web.bytes_size(array)
	mln_gfx.check_write(offset, support.next_multiple_of(size, COPY_BUFFER_ALIGNMENT), entry.size) or_return
	if entry.slot != nil {
		entry.written = max(entry.written, offset + u64(size))
	}
	at := entry.offset + offset
	aligned := size &~ (COPY_BUFFER_ALIGNMENT - 1)
	writes_write_from_host(&self.writes, &self.device, entry.buffer, at, array, aligned) or_return
	if aligned < size {
		tail: [COPY_BUFFER_ALIGNMENT]u8
		web.bytes_copy(array, aligned, tail[:size - aligned])
		writes_write(&self.writes, &self.device, entry.buffer, at + u64(aligned), tail[:], COPY_BUFFER_ALIGNMENT)
	}
	return nil
}

@(private)
web_gpu_create_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Texture_Desc,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	info := &self.device.shared.info
	size, limit := desc.size, self.caps.max_texture_size
	if mln_gfx.size_is_empty(size) || size.width > limit || size.height > limit {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: a texture of %d by %d pixels", desc.label, size.width, size.height))
	}
	if desc.usage.sampled && mln_gfx.texture_format_has_stencil(desc.format) {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s: sampling a %s texture", desc.label, mln_gfx.texture_format_debug_names[desc.format]))
	}
	sample_count := mln_gfx.check_samples(desc, self.caps.sample_counts) or_return
	levels := mln_gfx.check_mips(desc) or_return
	if desc.format == .Depth32_Float_Stencil8 && !info.has_depth32_float_stencil8 {
		return {}, mln_gfx.Gpu_Error_Unsupported("depth32float-stencil8")
	}
	depth := mln_gfx.texture_format_is_depth(desc.format)
	usage: Texture_Usages
	if desc.usage.sampled {
		usage += {.Texture_Binding}
		if !depth {
			usage += {.Copy_Dst}
		}
		// `copyExternalImageToTexture` writes only where passes draw too.
		if desc.format == .Rgba8_Unorm {
			usage += {.Render_Attachment}
		}
	}
	if desc.usage.render_target {
		usage += {.Render_Attachment}
	}
	if desc.usage.copy_src {
		usage += {.Copy_Src}
	}
	compute_mips := false
	if desc.mipmapped {
		if desc.format == .Rgba8_Unorm && device_info_supports_compute_mipmaps(info) {
			usage += {.Storage_Binding}
			compute_mips = true
		} else {
			usage += {.Render_Attachment}
		}
	}
	transient :=
		(desc.usage.transient || depth && sample_count == 1) &&
		usage == {.Render_Attachment} &&
		bool(info.transient_attachments)
	if transient {
		usage += {.Transient_Attachment}
	}
	texture := texture_create(
		info.device,
		size.width,
		size.height,
		levels,
		u32(sample_count),
		format_code(desc.format),
		usage,
	)
	made := Texture {
		texture      = texture,
		made         = true,
		transient    = transient,
		format       = desc.format,
		size         = size,
		usage        = desc.usage,
		sample_count = sample_count,
		view         = texture_view_create(texture, 0, 0),
		compute_mips = compute_mips,
	}
	if desc.mipmapped {
		made.mip_levels = levels
		made.attachment = texture_view_create(texture, 0, 1)
	}
	return mln_gfx.slot_map_insert(&self.textures, made), nil
}

// Takes a `GPUTexture` made elsewhere, such as a canvas's or a host's, as a
// texture of the `Gpu`, which doesn't destroy it. Takes ownership of `texture`.
@(private)
web_gpu_import_texture :: proc(
	self: ^Web_Gpu,
	texture: Object,
	size: mln_gfx.Size,
	format: mln_gfx.Texture_Format,
	usage: mln_gfx.Texture_Usage,
) -> mln_gfx.Texture_Id {
	return mln_gfx.slot_map_insert(
		&self.textures,
		Texture {
			texture = texture,
			format = format,
			size = size,
			usage = usage,
			sample_count = 1,
			view = texture_view_create(texture, 0, 0),
		},
	)
}

// The `GPUTextureView` of the whole texture; false for a texture that isn't
// there. Borrowed: valid while the texture lives.
@(private)
web_gpu_texture_view :: proc(self: ^Web_Gpu, id: mln_gfx.Texture_Id) -> (view: Object, ok: bool) {
	texture := mln_gfx.slot_map_get(&self.textures, id)
	if texture == nil {
		return {}, false
	}
	return texture.view, true
}

@(private)
web_gpu_write_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	format, known := entry.format.?
	if !entry.usage.sampled || (known && mln_gfx.texture_format_is_depth(format)) {
		return mln_gfx.Gpu_Error_Invalid("texture does not take writes")
	}
	if !known {
		return mln_gfx.Gpu_Error_Invalid("unknown texture format")
	}
	region := region
	bytes_per_row := mln_gfx.texture_region_write_bytes_per_row(&region, entry.size, format, data) or_return
	texture_write(
		device_queue(&self.device),
		entry.texture,
		region.x,
		region.y,
		region.size.width,
		region.size.height,
		u32(bytes_per_row),
		raw_data(data),
		i32(len(data)),
	)
	self.writes.queue_writes = true
	return nil
}

@(private)
web_gpu_copy_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	source: mln_gfx.Copy_Source,
	regions: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("copying an image")
	}
	src: web.Object // Borrowed: valid for the call.
	size: mln_gfx.Size
	external, is_external := source.(^mln_gfx.Gpu_Image)
	if id, is_own := source.(mln_gfx.Texture_Id); is_own {
		from := mln_gfx.slot_map_require(&self.textures, id) or_return
		if !from.usage.copy_src || from.format != .Rgba8_Unorm {
			return mln_gfx.Gpu_Error_Invalid("incompatible WebGPU source")
		}
		src, size = from.texture, from.size
	} else {
		image := mln_gfx.gpu_image_downcast(external, Web_Gpu_Image)
		if image == nil {
			return mln_gfx.Gpu_Error_Unsupported("expected a WebGPU image")
		}
		if !device_equal(&image.device, &self.device) {
			return mln_gfx.Gpu_Error_Invalid("wrong WebGPU device")
		}
		src, size = image.texture, image.size
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if !entry.usage.sampled || entry.format != .Rgba8_Unorm || web.object_equal(src, entry.texture) {
		return mln_gfx.Gpu_Error_Invalid("incompatible WebGPU image")
	}
	words := make([dynamic]u32, 0, len(regions) * 6, context.temp_allocator)
	for &region in regions {
		mln_gfx.texture_copy_validate(&region, size, entry.size) or_return
		from := region.source
		append(&words, from.x, from.y, region.x, region.y, from.size.width, from.size.height)
	}
	if len(words) == 0 {
		return nil
	}
	texture_copy(web_gpu_encoder(self), src, entry.texture, raw_data(words), i32(len(words)))
	if is_external {
		append(&self.image_sources, support.arc_clone(external))
	}
	return nil
}

@(private)
web_gpu_write_texture_from_bitmap :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	x, y: u32,
	bitmap: web.Object,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if !entry.usage.sampled || entry.format != .Rgba8_Unorm {
		return mln_gfx.Gpu_Error_Invalid("bitmap requires a sampled RGBA8 texture")
	}
	size: [2]u32
	bitmap_size(bitmap, &size)
	if size.x == 0 ||
	   size.y == 0 ||
	   u64(x) + u64(size.x) > u64(entry.size.width) ||
	   u64(y) + u64(size.y) > u64(entry.size.height) {
		return mln_gfx.Gpu_Error_Invalid("bitmap is closed or outside the texture")
	}
	if error := bitmap_copy(device_queue(&self.device), entry.texture, x, y, size.x, size.y, bitmap); error != 0 {
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("copying an ImageBitmap: %s", take_text(error)))
	}
	self.writes.queue_writes = true
	return nil
}

@(private)
web_gpu_generate_mipmaps :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("generating mips")
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	format, known := entry.format.?
	if entry.mip_levels == 0 || !known {
		return mln_gfx.Gpu_Error_Invalid("texture has no mip chain")
	}
	compute := entry.compute_mips
	device := device_object(&self.device)
	if entry.mip_chain == {} {
		// A device makes the mips of a format in one way.
		pipeline := &self.mip_pipelines[format]
		if pipeline^ == {} {
			code: string = mln_gfx.WEBGPU_MIPMAP_COMPUTE_SHADER if compute else mln_gfx.WEBGPU_MIPMAP_SHADER
			pipeline^ = mip_pipeline_create(device, raw_data(code), i32(len(code)), format_code(format), b32(compute))
		}
		entry.mip_chain = mip_chain_create(device, pipeline^, entry.texture, entry.mip_levels, b32(compute))
	}
	mip_chain_run(web_gpu_encoder(self), entry.mip_chain, entry.size.width, entry.size.height, b32(compute))
	return nil
}

@(private)
web_gpu_create_sampler :: proc(
	gpu: ^mln_gfx.Gpu,
	state: mln_gfx.Sampler_State,
) -> (
	id: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	flags := u32(state.filter == .Linear)
	flags |= u32(state.wrap_u == .Repeat) << 1
	flags |= u32(state.wrap_v == .Repeat) << 2
	flags |= u32(mln_gfx.sampler_state_uses_mipmaps(state)) << 3
	comparison, compare := state.compare.?
	object := sampler_create(
		device_object(&self.device),
		flags,
		u32(mln_gfx.sampler_state_anisotropy(state)),
		i32(comparison) if compare else -1,
	)
	return mln_gfx.slot_map_insert(&self.samplers, Sampler{object, compare}), nil
}

// The bytes of `words`, as the key of a map. Borrowed: valid as long as `words`.
@(private = "file", require_results)
words_key :: proc(words: []u32) -> string {
	return string(slice.to_bytes(words))
}

// The layout of a bind group's `entries`, made on first use, or the zero object for
// none. Borrowed: valid while `self` lives.
@(private = "file", require_results)
web_gpu_group_layout :: proc(self: ^Web_Gpu, entries: []mln_gfx.Webgpu_Layout_Entry) -> Object {
	if len(entries) == 0 {
		return {}
	}
	words := make([dynamic]u32, 0, len(entries) * 3, context.temp_allocator)
	for entry in entries {
		stages: Shader_Stages
		switch entry.visibility {
		case .Vertex:
			stages = {.Vertex}
		case .Fragment:
			stages = {.Fragment}
		case .Both:
			stages = {.Vertex, .Fragment}
		}
		append(&words, entry.binding, transmute(u32)stages, u32(entry.kind))
	}
	key := words_key(words[:])
	layout, made := self.group_layouts[key]
	if !made {
		layout = bind_group_layout_create(device_object(&self.device), raw_data(words), i32(len(words)))
		self.group_layouts[strings.clone(key, self.allocator)] = layout
	}
	return layout
}

@(private)
web_gpu_create_shader :: proc(
	gpu: ^mln_gfx.Gpu,
	key: ^mln_gfx.Shader_Key,
) -> (
	id: mln_gfx.Shader_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	program := key.program
	if program.sources.wgsl == nil {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s has no WGSL", program.name))
	}
	device := device_object(&self.device)
	immediates := bool(self.device.shared.info.immediates)
	source := mln_gfx.webgpu_specialize(key, program.sources.wgsl, immediates, context.temp_allocator) or_return
	declaration := &source.declaration
	shader := Shader {
		program      = program,
		index        = declaration.index,
		buffer_count = len(declaration.buffers),
		reads        = make([dynamic]mln_gfx.Shader_Binding, 0, len(declaration.reads), self.allocator),
	}
	append(&shader.reads, ..declaration.reads)
	shader.layouts[mln_gfx.WEBGPU_BUFFER_GROUP] = web_gpu_group_layout(self, declaration.buffers)
	shader.layouts[mln_gfx.WEBGPU_TEXTURE_GROUP] = web_gpu_group_layout(self, declaration.textures)
	// The draw's index has the group after them, or a free one of theirs.
	layouts: [BIND_GROUPS + 1]Object
	copy(layouts[:], shader.layouts[:])
	immediate_size: u32
	switch index in declaration.index {
	case mln_gfx.Webgpu_Draw_Index_Immediate:
		immediate_size = size_of(u32)
	case mln_gfx.Webgpu_Draw_Index_Uniform:
		if table, ok := &self.index_table.?; ok {
			layouts[index] = table.layout
		}
	}
	count := len(layouts)
	for count > 0 && layouts[count - 1] == {} {
		count -= 1
	}
	module :: proc(device: Object, code: string) -> Object {
		return shader_module_create(device, raw_data(code), i32(len(code)))
	}
	shader.vertex = module(device, source.vertex)
	shader.fragment = module(device, source.fragment)
	shader.pipeline_layout = pipeline_layout_create(device, raw_data(layouts[:]), i32(count), immediate_size)
	return mln_gfx.slot_map_insert(&self.shaders, shader), nil
}

@(private)
web_gpu_create_pipeline :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	id: mln_gfx.Pipeline_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	sample_count := desc.targets.sample_count
	switch sample_count {
	case 1, 2, 4, 8, 16:
	case:
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("invalid sample count %d", sample_count))
	}
	if !mln_gfx.sample_counts_contains(self.caps.sample_counts, sample_count) {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("WebGPU sample count %d", sample_count))
	}
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	words := pipeline_words(shader, desc) or_return
	pipeline := render_pipeline_create(
		device_object(&self.device),
		shader.pipeline_layout,
		shader.vertex,
		shader.fragment,
		raw_data(words),
		i32(len(words)),
	)
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, len(desc.vertex_buffers), context.temp_allocator)
	for &layout, i in desc.vertex_buffers {
		layouts[i] = &layout
	}
	tags := mln_gfx.Pipeline_Tags {
		shader  = desc.shader,
		layout  = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
		targets = desc.targets,
	}
	return mln_gfx.dependents_insert_pipeline(
			&self.dependents,
			&self.pipelines,
			desc.shader,
			Pipeline {
				pipeline = pipeline,
				tags = tags,
				reads_stencil_reference = reads_stencil_reference(desc),
				reads_blend_constant = reads_blend_constant(desc),
			},
		),
		nil
}

@(private = "file", require_results)
reads_stencil_reference :: proc(desc: ^mln_gfx.Pipeline_Desc) -> bool {
	format, attached := desc.targets.depth_stencil.?
	stencil := &desc.state.stencil
	if !attached || !mln_gfx.texture_format_has_stencil(format) || mln_gfx.stencil_state_is_disabled(stencil) {
		return false
	}
	#partial switch mln_gfx.test_func(stencil.test) {
	case .Always, .Never:
		return stencil.fail == .Replace || stencil.depth_fail == .Replace || stencil.pass == .Replace
	}
	return true
}

@(private = "file", require_results)
reads_blend_constant :: proc(desc: ^mln_gfx.Pipeline_Desc) -> bool {
	reads :: proc(factor: mln_gfx.Color_Blend_Factor_Type) -> bool {
		#partial switch factor {
		case .Constant_Color, .One_Minus_Constant_Color, .Constant_Alpha, .One_Minus_Constant_Alpha:
			return true
		}
		return false
	}
	blend := desc.state.blend
	return reads(mln_gfx.blend_function_src_factor(blend)) || reads(mln_gfx.blend_function_dst_factor(blend))
}

// What `render_pipeline_create` makes the pipeline of: 21 words, then for each
// vertex buffer three, and three for each of its attributes. In temp memory.
@(private = "file")
pipeline_words :: proc(
	shader: ^Shader,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	words: [dynamic]u32,
	err: mln_gfx.Gpu_Error,
) {
	state := &desc.state
	#partial switch state.primitive {
	case .Line_Loop, .Triangle_Fan:
		return nil, mln_gfx.Gpu_Error_Unsupported(
			fmt.tprintf("WebGPU topology %s", mln_gfx.draw_mode_type_debug_names[state.primitive]),
		)
	}
	cull: u32
	if state.cull.enabled {
		cull = 1 if state.cull.side == .Front else 2
	}
	mask := state.color_mask
	_, replaces := state.blend.(mln_gfx.Blend_Function_Replace)
	stencil_mask, masked := mln_gfx.test_masked(state.stencil.test)
	words = make([dynamic]u32, 0, 21 + len(desc.vertex_buffers) * 12, context.temp_allocator)
	append(
		&words,
		u32(format_code(desc.targets.color)),
		u32(format_code(desc.targets.depth_stencil)),
		u32(desc.targets.sample_count),
		u32(mask.r) | u32(mask.g) << 1 | u32(mask.b) << 2 | u32(mask.a) << 3,
		u32(!replaces),
		u32(mln_gfx.blend_function_equation(state.blend)),
		u32(mln_gfx.blend_function_src_factor(state.blend)),
		u32(mln_gfx.blend_function_dst_factor(state.blend)),
		u32(state.primitive),
		u32(state.cull.winding != .Counter_Clockwise),
		cull,
		u32(state.depth.write),
		u32(state.depth.compare),
		u32(!mln_gfx.stencil_state_is_disabled(&state.stencil)),
		u32(mln_gfx.test_func(state.stencil.test)),
		u32(state.stencil.fail),
		u32(state.stencil.depth_fail),
		u32(state.stencil.pass),
		stencil_mask if masked else 0xff,
		state.stencil.write_mask,
		u32(len(desc.vertex_buffers)),
	)
	for &layout in desc.vertex_buffers {
		append(&words, layout.stride, u32(layout.step == .Instance), u32(len(layout.attributes)))
		for attribute in layout.attributes {
			#partial switch attribute.format {
			case .Byte3, .U_Byte3, .Short3, .U_Short3:
				return nil, mln_gfx.Gpu_Error_Unsupported(
					fmt.tprintf("WebGPU vertex format %s", mln_gfx.attribute_data_type_debug_names[attribute.format]),
				)
			}
			step, _, found := mln_gfx.program_attribute_at(shader.program, int(attribute.location))
			if !found || step != layout.step {
				return nil, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("unknown vertex attribute %d", attribute.location))
			}
			append(&words, u32(attribute.format), attribute.offset, attribute.location)
		}
	}
	return words, nil
}

@(private)
web_gpu_create_bindings :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Bindings_Desc,
) -> (
	id: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	lookup := mln_gfx.Lookup {
		buffer  = web_gpu_buffer_info,
		texture = web_gpu_texture_info,
		sampler = web_gpu_sampler_info,
		data    = self,
	}
	elements := mln_gfx.check_bindings(
		desc,
		shader.reads[:],
		self.caps.buffer_offset_alignment,
		self.caps.binds_vertex_buffers,
		&lookup,
	) or_return
	bindings := Bindings {
		layouts = shader.layouts,
		index = shader.index,
		tags = {shader = desc.shader, elements = elements},
	}
	defer if err != nil {
		web_gpu_release_groups(self, &bindings)
	}
	group_reads: [BIND_GROUPS][]mln_gfx.Shader_Binding
	group_reads[mln_gfx.WEBGPU_BUFFER_GROUP] = shader.reads[:shader.buffer_count]
	group_reads[mln_gfx.WEBGPU_TEXTURE_GROUP] = shader.reads[shader.buffer_count:]
	for reads, slot in group_reads {
		layout := shader.layouts[slot]
		if layout == {} {
			continue
		}
		words := make([dynamic]u32, 0, 1 + 2 * BIND_GROUP_WORDS * len(reads), context.temp_allocator)
		append(&words, u32(layout))
		for read in reads {
			web_gpu_append_binding(self, desc, shader, read, &words) or_return
		}
		bindings.groups[slot] = web_gpu_take_group(self, layout, words[:])
	}
	return mln_gfx.dependents_insert_bindings(&self.dependents, &self.bindings, desc, bindings), nil
}

// Takes a share of the bind group of `key` (`Bind_Group.key`), which live bindings
// share, made on first use. `web_gpu_release_groups` gives it back.
@(private = "file", require_results)
web_gpu_take_group :: proc(self: ^Web_Gpu, layout: Object, key: []u32) -> ^Bind_Group {
	if made, ok := self.bind_groups[words_key(key)]; ok {
		made.users += 1
		return made
	}
	entries := key[1:]
	object := bind_group_create(device_object(&self.device), layout, raw_data(entries), i32(len(entries)))
	group := new_clone(Bind_Group{object = object, key = slice.clone(key, self.allocator), users = 1}, self.allocator)
	self.bind_groups[words_key(group.key)] = group
	return group
}

// Gives back the shares of `bindings`: a group that no live bindings share goes.
@(private = "file")
web_gpu_release_groups :: proc(self: ^Web_Gpu, bindings: ^Bindings) {
	for &group in bindings.groups {
		if group == nil {
			continue
		}
		group.users -= 1
		if group.users == 0 {
			delete_key(&self.bind_groups, words_key(group.key))
			bind_group_free(group, self.allocator)
		}
		group = nil
	}
}

// Appends the words of what `desc` binds for `read`: an entry for a buffer, and
// for a texture one after that of its sampler, where the shader has one.
@(private = "file")
web_gpu_append_binding :: proc(
	self: ^Web_Gpu,
	desc: ^mln_gfx.Bindings_Desc,
	shader: ^Shader,
	read: mln_gfx.Shader_Binding,
	words: ^[dynamic]u32,
) -> mln_gfx.Gpu_Error {
	// `mln_gfx.check_bindings` found an entry for each.
	switch r in read {
	case mln_gfx.Shader_Binding_Buffer:
		range, _ := mln_gfx.bindings_desc_buffer(desc, r.id)
		buffer := mln_gfx.slot_map_require(&self.buffers, range.buffer) or_return
		at := u32(buffer.offset + range.offset)
		append(words, u32(mln_gfx.buffer_binding_index(r.id)), 0, u32(buffer.buffer), at, u32(range.size))
	case mln_gfx.Shader_Binding_Texture:
		texture, sampler, _ := mln_gfx.bindings_desc_texture(desc, r.slot)
		sampler_binding, texture_binding := mln_gfx.webgpu_texture_bindings(r.slot)
		if mln_gfx.program_texture_sampled(&shader.program.textures[r.slot]) {
			entry := mln_gfx.slot_map_require(&self.samplers, sampler) or_return
			append(words, sampler_binding, 1, u32(entry.object), 0, 0)
		}
		entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
		append(words, texture_binding, 1, u32(entry.view), 0, 0)
	}
	return nil
}

@(private)
web_gpu_create_geometry :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Geometry_Desc,
) -> (
	id: mln_gfx.Geometry_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	mln_gfx.slot_map_check(&self.shaders, desc.shader) or_return
	ranges := mln_gfx.check_geometry(desc, web_gpu_buffer_info, rawptr(self)) or_return
	index_buffer := mln_gfx.slot_map_require(&self.buffers, desc.index_buffer) or_return
	geometry := Geometry {
		vertex_buffers = make([dynamic]Vertex_Buffer, 0, len(desc.vertex_buffers), self.allocator),
		index_buffer   = index_buffer.buffer,
		first_index    = u32(index_buffer.offset / 2),
	}
	defer if err != nil {
		geometry_destroy(&geometry)
	}
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, len(desc.vertex_buffers), context.temp_allocator)
	for binding, i in desc.vertex_buffers {
		layouts[i] = binding.layout
		buffer := mln_gfx.slot_map_require(&self.buffers, binding.slice.buffer) or_return
		offset := binding.slice.offset
		append(
			&geometry.vertex_buffers,
			Vertex_Buffer{buffer.buffer, u32(buffer.offset + offset), u32(buffer.size - offset)},
		)
	}
	geometry.tags = {
		layout = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
		ranges = ranges,
	}
	return mln_gfx.dependents_insert_geometry(&self.dependents, &self.geometries, desc, geometry), nil
}

@(private)
web_gpu_destroy_resource :: proc(gpu: ^mln_gfx.Gpu, resource: mln_gfx.Resource_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	web_gpu_flush_pass(self) or_return
	mln_gfx.dependents_remove(&self.dependents, resource) or_return
	mln_gfx.webgpu_bundle_cache_evict_resource(&self.bundles, resource)
	switch id in resource {
	case mln_gfx.Buffer_Id:
		buffer := mln_gfx.slot_map_remove(&self.buffers, id) or_break
		if slot, in_page := buffer.slot.?; in_page {
			mln_gfx.pages_retire(&self.pages[page_kinds[buffer.usage]], slot, 0)
		} else {
			append(&self.deferred, buffer.buffer)
		}
	case mln_gfx.Texture_Id:
		texture := mln_gfx.slot_map_remove(&self.textures, id) or_break
		if texture.made {
			append(&self.deferred, texture.texture)
			texture_destroy_views(&texture)
		} else {
			texture_destroy(&texture)
		}
	case mln_gfx.Sampler_Id:
		sampler := mln_gfx.slot_map_remove(&self.samplers, id) or_break
		web.object_destroy(&sampler.object)
	case mln_gfx.Shader_Id:
		shader := mln_gfx.slot_map_remove(&self.shaders, id) or_break
		shader_destroy(&shader)
	case mln_gfx.Pipeline_Id:
		pipeline := mln_gfx.slot_map_remove(&self.pipelines, id) or_break
		pipeline_destroy(&pipeline)
	case mln_gfx.Bindings_Id:
		bindings := mln_gfx.slot_map_remove(&self.bindings, id) or_break
		web_gpu_forget_groups(self)
		web_gpu_release_groups(self, &bindings)
	case mln_gfx.Geometry_Id:
		geometry := mln_gfx.slot_map_remove(&self.geometries, id) or_break
		geometry_destroy(&geometry)
	case mln_gfx.Readback_Id:
		readback := mln_gfx.slot_map_remove(&self.readbacks, id) or_break
		readback_destroy(&readback)
	}
	return nil
}
