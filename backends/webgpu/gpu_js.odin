package mln_backends_webgpu

// The `mln_gfx.Gpu` of WebGPU: what it holds, its submissions and its readbacks.
// Its resources are in gpu_resources_js.odin, its passes in gpu_pass_js.odin.

import "base:runtime"
import "core:fmt"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// The sizes of the pages that small buffers share, those up to a quarter of one.
// Those of uniforms and storage keep a frame's writes side by side, so that they
// merge, and those of geometry hold most tiles' vertices and indices.
@(private, rodata)
page_sizes := [Page_Kind]int {
	.Uniform  = 64 << 10,
	.Storage  = 128 << 10,
	.Geometry = 256 << 10,
}

// The alignment of a small uniform buffer in its page.
@(private)
UNIFORM_ALIGNMENT :: 256

// The storage buffers that a vertex stage reads with
// `mln_gfx.Caps.binds_vertex_buffers`.
@(private = "file")
VERTEX_STAGE_STORAGE_BUFFERS :: 5

// A readback, and the mapping of its buffer.
@(private)
Readback :: struct {
	buffer:        Object, // Owned.
	buffer_size:   int,
	mapping:       Object, // Owned.
	padded_stride: int,
	bytes_per_row: int,
	rows:          int,
}

@(private)
readback_destroy :: proc(self: ^Readback) {
	web.object_destroy(&self.mapping)
	object_destroy_resource(self.buffer)
	self^ = {}
}

@(private = "file")
sampler_destroy :: proc(self: ^Sampler) {
	web.object_destroy(&self.object)
}

// A `mln_gfx.Gpu` on the browser's WebGPU. A `Renderer_Backend` holds it: it must
// not move while its `gpu` is in use. Make one with `web_gpu_make`; free it with
// `web_gpu_destroy`.
Web_Gpu :: struct {
	gpu:               mln_gfx.Gpu,
	device:            Device, // Owned.
	caps:              mln_gfx.Caps,
	// nil on a device that takes the draws' indices as immediate data.
	index_table:       Maybe(Index_Table), // Owned.
	buffers:           mln_gfx.Slot_Map(mln_gfx.Buffer_Id, Buffer), // Owned.
	pages:             [Page_Kind]mln_gfx.Pages(Object), // Owned.
	storage_alignment: int,
	writes:            Writes, // Owned.
	textures:          mln_gfx.Slot_Map(mln_gfx.Texture_Id, Texture), // Owned.
	samplers:          mln_gfx.Slot_Map(mln_gfx.Sampler_Id, Sampler), // Owned.
	shaders:           mln_gfx.Slot_Map(mln_gfx.Shader_Id, Shader), // Owned.
	// The `GPUBindGroupLayout`s, which shaders share, by the bytes of the words that
	// make them.
	group_layouts:     map[string]Object, // Owned, its keys too.
	// The groups of live bindings, by the bytes of their `Bind_Group.key`.
	bind_groups:       map[string]^Bind_Group,
	layout_tags:       mln_gfx.Layout_Tags, // Owned.
	pipelines:         mln_gfx.Slot_Map(mln_gfx.Pipeline_Id, Pipeline), // Owned.
	bindings:          mln_gfx.Slot_Map(mln_gfx.Bindings_Id, Bindings), // Owned.
	geometries:        mln_gfx.Slot_Map(mln_gfx.Geometry_Id, Geometry), // Owned.
	dependents:        mln_gfx.Dependents, // Owned.
	readbacks:         mln_gfx.Slot_Map(mln_gfx.Readback_Id, Readback), // Owned.
	// The pipelines that make mips, by format; the zero object where none was
	// made.
	mip_pipelines:     [mln_gfx.Texture_Format]Object, // Owned.
	// The buffer of the last readback taken, for the next of its size; the zero
	// object for none.
	spare_readback:    Object, // Owned.
	spare_size:        int,
	// The encoder of the work since the last submission; the zero object for none.
	encoder:           Object, // Owned.
	// The images that work since the last submission copies from. Each Strong.
	image_sources:     [dynamic]^mln_gfx.Gpu_Image, // Owned.
	pass:              Maybe(Open_Pass),
	bound:             Bound, // Owned.
	// The last draws of the pass, which share their dynamic state.
	pending_draws:     [dynamic]mln_gfx.Webgpu_Bundle_Draw, // Owned.
	// The pass's commands since the last that reached the browser.
	commands:          [dynamic]u32, // Owned.
	bundles:           mln_gfx.Webgpu_Bundle_Cache(Attachment_Code, ^Bundle), // Owned.
	// The bundles that `commands` name, which the cache may drop before the
	// browser has them. Each Strong.
	recorded:          [dynamic]^Bundle, // Owned.
	// The buffers and textures to destroy after the next submission.
	deferred:          [dynamic]Object, // Owned.
	allocator:         runtime.Allocator,
}

// A `Gpu` on `device`, which it clones. Returns memory from `allocator`; free it
// with `web_gpu_destroy`.
@(require_results)
web_gpu_make :: proc(device: ^Device, allocator := context.allocator) -> Web_Gpu {
	info := &device.shared.info
	index_table: Maybe(Index_Table)
	if !info.immediates {
		index_table = index_table_make(device)
	}
	pages: [Page_Kind]mln_gfx.Pages(Object)
	for &pages_, kind in pages {
		pages_ = mln_gfx.pages_make(
			Object,
			page_sizes[kind],
			// Only a page whose last reads were submitted goes.
			proc(buffer: ^Object) {object_destroy_resource(buffer^)},
			allocator,
		)
	}
	return {
		gpu = {vtable = &web_gpu_vtable},
		device = device_clone(device),
		caps = {
			buffer_offset_alignment   = max(
				info.min_uniform_buffer_offset_alignment,
				info.min_storage_buffer_offset_alignment,
			),
			max_texture_size          = info.max_texture_dimension_2d,
			half_float_render_targets = true,
			clip_depth                = .Zero_To_One,
			framebuffer_origin        = .Top_Left,
			stencil_clear             = .Draw,
			cpu_rasterizer            = bool(info.is_fallback_adapter),
			max_line_width            = 1,
			binds_vertex_buffers      = info.max_storage_buffers_per_shader_stage >= VERTEX_STAGE_STORAGE_BUFFERS,
			shader_tile_clip          = true,
			// What WebGPU guarantees for every format that passes draw into, and all it has.
			sample_counts             = {.One, .Four},
		},
		index_table = index_table,
		buffers = mln_gfx.slot_map_make(mln_gfx.Buffer_Id, Buffer, buffer_destroy, allocator),
		pages = pages,
		storage_alignment = max(int(info.min_storage_buffer_offset_alignment), COPY_BUFFER_ALIGNMENT),
		writes = writes_make(allocator),
		textures = mln_gfx.slot_map_make(mln_gfx.Texture_Id, Texture, texture_destroy, allocator),
		samplers = mln_gfx.slot_map_make(mln_gfx.Sampler_Id, Sampler, sampler_destroy, allocator),
		shaders = mln_gfx.slot_map_make(mln_gfx.Shader_Id, Shader, shader_destroy, allocator),
		group_layouts = make(map[string]Object, allocator),
		bind_groups = make(map[string]^Bind_Group, allocator),
		layout_tags = mln_gfx.layout_tags_make(allocator),
		pipelines = mln_gfx.slot_map_make(mln_gfx.Pipeline_Id, Pipeline, pipeline_destroy, allocator),
		bindings = mln_gfx.slot_map_make(mln_gfx.Bindings_Id, Bindings, nil, allocator),
		geometries = mln_gfx.slot_map_make(mln_gfx.Geometry_Id, Geometry, geometry_destroy, allocator),
		dependents = mln_gfx.dependents_make(allocator),
		readbacks = mln_gfx.slot_map_make(mln_gfx.Readback_Id, Readback, readback_destroy, allocator),
		image_sources = make([dynamic]^mln_gfx.Gpu_Image, allocator),
		bound = bound_make(allocator),
		pending_draws = make([dynamic]mln_gfx.Webgpu_Bundle_Draw, allocator),
		commands = make([dynamic]u32, allocator),
		bundles = mln_gfx.webgpu_bundle_cache_make(
			Attachment_Code,
			^Bundle,
			proc(bundle: ^^Bundle) {support.arc_release(bundle^)},
			allocator,
		),
		recorded = make([dynamic]^Bundle, allocator),
		deferred = make([dynamic]Object, allocator),
		allocator = allocator,
	}
}

web_gpu_destroy :: proc(self: ^Web_Gpu) {
	if open, has_pass := self.pass.?; has_pass {
		pass_end(open.pass)
	}
	web.object_destroy(&self.encoder)
	mln_gfx.webgpu_bundle_cache_destroy(&self.bundles)
	support.destroy_list(&self.recorded, bundle_release)
	mln_gfx.slot_map_destroy(&self.geometries)
	mln_gfx.slot_map_destroy(&self.bindings)
	for _, group in self.bind_groups {
		bind_group_free(group, self.allocator)
	}
	delete(self.bind_groups)
	mln_gfx.slot_map_destroy(&self.pipelines)
	mln_gfx.slot_map_destroy(&self.shaders)
	for words, &layout in self.group_layouts {
		web.object_destroy(&layout)
		delete(words, self.allocator)
	}
	delete(self.group_layouts)
	mln_gfx.slot_map_destroy(&self.samplers)
	mln_gfx.slot_map_destroy(&self.textures)
	mln_gfx.slot_map_destroy(&self.buffers)
	mln_gfx.slot_map_destroy(&self.readbacks)
	for &kind in self.pages {
		mln_gfx.pages_destroy(&kind)
	}
	for &pipeline in self.mip_pipelines {
		web.object_destroy(&pipeline)
	}
	object_destroy_resource(self.spare_readback)
	writes_destroy(&self.writes)
	if table, ok := &self.index_table.?; ok {
		index_table_destroy(table)
	}
	web_gpu_forget_image_sources(self)
	delete(self.image_sources)
	bound_destroy(&self.bound)
	delete(self.pending_draws)
	delete(self.commands)
	destroy_all(raw_data(self.deferred), i32(len(self.deferred)))
	delete(self.deferred)
	mln_gfx.layout_tags_destroy(&self.layout_tags)
	mln_gfx.dependents_destroy(&self.dependents)
	device_destroy(&self.device)
	self^ = {}
}

@(private = "file")
web_gpu_forget_image_sources :: proc(self: ^Web_Gpu) {
	for source in self.image_sources {
		support.arc_release(source)
	}
	clear(&self.image_sources)
}

// The encoder of the work since the last submission, made for the first of it.
// Borrowed: valid until the next submission.
@(private)
web_gpu_encoder :: proc(self: ^Web_Gpu) -> Object {
	if self.encoder == {} {
		self.encoder = encoder_create(device_object(&self.device))
	}
	return self.encoder
}

// Destroys what no work names any more.
@(private = "file")
web_gpu_release :: proc(self: ^Web_Gpu) {
	for &kind in self.pages {
		mln_gfx.pages_release(&kind, 0, true)
	}
	if len(self.deferred) > 0 {
		destroy_all(raw_data(self.deferred), i32(len(self.deferred)))
		clear(&self.deferred)
	}
}

@(private = "file")
web_gpu_take_error :: proc(self: ^Web_Gpu) -> mln_gfx.Gpu_Error {
	if error, failed := device_take_error(&self.device); failed {
		return mln_gfx.Gpu_Error_Invalid(error)
	}
	return nil
}

@(private = "file")
web_gpu_submit :: proc(self: ^Web_Gpu) {
	writes_flush(&self.writes, &self.device)
	if self.encoder != {} {
		submit(device_queue(&self.device), self.encoder)
		self.encoder = {}
	}
	self.writes.queue_writes = false
	// What writes to these images from now on is on the queue after every copy.
	web_gpu_forget_image_sources(self)
	web_gpu_release(self)
}

@(private = "file")
web_gpu_caps :: proc(gpu: ^mln_gfx.Gpu) -> ^mln_gfx.Caps {
	return &container_of(gpu, Web_Gpu, "gpu").caps
}

// A browser can't block, so `Wait.Until_Done` submits as `Wait.No` does, and
// also where there is nothing to submit.
@(private = "file")
web_gpu_flush :: proc(gpu: ^mln_gfx.Gpu, wait: mln_gfx.Wait) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("a flush")
	}
	if reason, lost := device_lost(&self.device); lost {
		return mln_gfx.Gpu_Error_Invalid(reason)
	}
	if wait == .No && self.encoder == {} && writes_is_empty(&self.writes) {
		web_gpu_release(self)
	} else {
		web_gpu_submit(self)
	}
	return web_gpu_take_error(self)
}

// Copies into a buffer, after the passes so far, flushes, and starts mapping the
// buffer.
@(private = "file")
web_gpu_read_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
) -> (
	id: mln_gfx.Readback_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	if self.pass != nil {
		return {}, mln_gfx.open_pass("a readback")
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	readback := mln_gfx.check_readback(texture_checked_info(entry), region) or_return
	stride := support.next_multiple_of(readback.bytes_per_row, COPY_BYTES_PER_ROW_ALIGNMENT)
	rows := int(region.size.height)
	size := stride * rows
	if size > int(self.device.shared.info.max_buffer_size) {
		return {}, mln_gfx.Gpu_Error_Invalid("readback exceeds the device buffer limit")
	}
	buffer := self.spare_readback
	self.spare_readback = {}
	if buffer == {} || self.spare_size != size {
		if buffer != {} {
			append(&self.deferred, buffer)
		}
		buffer = buffer_create(device_object(&self.device), f64(size), {.Copy_Dst, .Map_Read})
	}
	readback_copy(
		web_gpu_encoder(self),
		entry.texture,
		region.x,
		region.y,
		region.size.width,
		region.size.height,
		buffer,
		u32(stride),
	)
	web_gpu_submit(self)
	return mln_gfx.slot_map_insert(
			&self.readbacks,
			Readback {
				buffer = buffer,
				buffer_size = size,
				mapping = readback_start(buffer),
				padded_stride = stride,
				bytes_per_row = readback.bytes_per_row,
				rows = rows,
			},
		),
		nil
}

// `wait` changes nothing: the browser maps the buffer on a later turn of the
// event loop.
@(private = "file")
web_gpu_take_readback :: proc(
	gpu: ^mln_gfx.Gpu,
	readback: mln_gfx.Readback_Id,
	wait: mln_gfx.Wait,
	allocator: runtime.Allocator,
) -> (
	texels: Maybe([dynamic]u8),
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Web_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.readbacks, readback) or_return
	status := readback_status(entry.mapping)
	if status == .Pending {
		return nil, nil
	}
	taken := mln_gfx.slot_map_take(&self.readbacks, readback) or_return
	defer readback_destroy(&taken)
	if status == .Failed {
		return nil, mln_gfx.Gpu_Error_Invalid("mapping a readback failed")
	}
	bytes := make([dynamic]u8, taken.bytes_per_row * taken.rows, allocator)
	error := readback_finish(
		taken.buffer,
		u32(taken.padded_stride),
		u32(taken.bytes_per_row),
		u32(taken.rows),
		raw_data(bytes),
	)
	if error != 0 {
		delete(bytes)
		return nil, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("reading mapped bytes: %s", take_text(error)))
	}
	object_destroy_resource(self.spare_readback)
	self.spare_readback, self.spare_size = taken.buffer, taken.buffer_size
	taken.buffer = {}
	return bytes, nil
}

// Optional slots it leaves out: `preserves_alpha`, the compiles ahead of time,
// which the browser makes on threads of its own, `import_sampled_planes` and
// `clear_stencil`.
@(private = "file", rodata)
web_gpu_vtable := mln_gfx.Gpu_VTable {
	caps                      = web_gpu_caps,
	create_buffer             = web_gpu_create_buffer,
	write_buffer              = web_gpu_write_buffer,
	write_buffer_from_host    = web_gpu_write_buffer_from_host,
	create_texture            = web_gpu_create_texture,
	write_texture             = web_gpu_write_texture,
	write_texture_from_gpu    = web_gpu_write_texture_from_gpu,
	write_texture_from_bitmap = web_gpu_write_texture_from_bitmap,
	generate_mipmaps          = web_gpu_generate_mipmaps,
	create_sampler            = web_gpu_create_sampler,
	create_shader             = web_gpu_create_shader,
	create_pipeline           = web_gpu_create_pipeline,
	create_bindings           = web_gpu_create_bindings,
	create_geometry           = web_gpu_create_geometry,
	destroy                   = web_gpu_destroy_resource,
	begin_pass                = web_gpu_begin_pass,
	draw                      = web_gpu_draw,
	lend                      = web_gpu_lend,
	end_pass                  = web_gpu_end_pass,
	flush                     = web_gpu_flush,
	read_texture              = web_gpu_read_texture,
	take_readback             = web_gpu_take_readback,
}
