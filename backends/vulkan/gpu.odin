package mln_backends_vulkan

import "base:runtime"
import "core:container/queue"
import "core:fmt"
import "core:mem"
import mln_gfx "mln:gfx"
import "mln:support"
import gpu_allocator "mln:third_party/gpu_allocator"
import vk "vendor:vulkan"

// The `mln_gfx.Gpu` interface on Vulkan.

// The sets each descriptor pool starts with room for.
@(private = "file")
DESCRIPTOR_POOL_SIZE :: u32(256)

@(private)
Buffer :: struct {
	allocation: Buffer_Allocation, // Owned.
	size:       u64,
	usage:      mln_gfx.Buffer_Usage,
	// The `uploads_epoch` of the last write to it, for a buffer that writes reach
	// through `uploads`.
	written:    u64,
	// The windows of a uniform or storage buffer. Owned.
	windows:    Maybe(mln_gfx.Buffer_Windows),
}

// Copies `bytes_` into `allocation` at `offset` in memory that the CPU sees, which
// no batch in flight reads (`vulkan_gpu_open_window`, `vulkan_gpu_stage`).
@(private)
copy_mapped :: proc(allocation: ^Buffer_Allocation, offset: int, bytes_: []u8) {
	assert(allocation.mapped_buffer != nil)
	mem.copy_non_overlapping(&allocation.mapped_buffer[offset], raw_data(bytes_), len(bytes_))
}

// A texture's image.
@(private)
Image :: union #no_nil {
	// One that this backend made.
	Image_Allocation,
	// One that it imported, which stays the caller's.
	Image_Imported,
	// A plane of a video frame that it imported.
	Image_Video,
}
@(private)
Image_Imported :: struct {
	image: vk.Image, // Borrowed: valid until the texture and its submits are gone.
	view:  vk.ImageView, // Borrowed: as `image`.
}
@(private)
Image_Video :: struct {
	plane:      Plane, // Owned.
	keep_alive: ^mln_gfx.Gpu_Image, // Strong. What holds the frame.
}

@(private)
@(require_results)
image_handle :: proc(self: ^Image) -> vk.Image {
	switch &image in self {
	case Image_Allocation:
		return image.image
	case Image_Imported:
		return image.image
	case Image_Video:
		return image.plane.image
	}
	return 0
}

@(private)
@(require_results)
image_view :: proc(self: ^Image) -> vk.ImageView {
	switch &image in self {
	case Image_Allocation:
		return image.image_view
	case Image_Imported:
		return image.view
	case Image_Video:
		return image.plane.view
	}
	return 0
}

// The view of level 0, which framebuffers take.
@(private)
@(require_results)
image_level_view :: proc(self: ^Image) -> vk.ImageView {
	if image, ok := &self.(Image_Allocation); ok {
		return image_allocation_level_view(image)
	}
	return image_view(self)
}

@(private)
Texture :: struct {
	image:        Image, // Owned.
	format:       mln_gfx.Texture_Format,
	vk_format:    vk.Format,
	size:         mln_gfx.Size,
	usage:        mln_gfx.Texture_Usage,
	aspect:       vk.ImageAspectFlags,
	mipmapped:    bool,
	mip_levels:   u32,
	sample_count: u8,
	// The layout the image is in between commands, at every level.
	layout:       vk.ImageLayout,
	// The queue family that each flush whose passes draw into the image releases it
	// to.
	release_to:   Maybe(u32),
	// Whether it is in `release_to`'s hands.
	released:     bool,
	// The semaphores that the next flush whose passes draw into it, or that reads
	// it back, waits for: of `vulkan_gpu_wait_before_using`. Owned.
	waits:        [dynamic]Texture_Wait,
}

// A semaphore, the value that a timeline reaches, nil for a binary one, and the
// stages that wait.
@(private)
Texture_Wait :: struct {
	semaphore: vk.Semaphore, // Borrowed: valid until the submit that waits for it is done.
	value:     Maybe(u64),
	stages:    vk.PipelineStageFlags,
}

// An image made elsewhere, such as a swapchain's or a host's, for
// `vulkan_gpu_import_image`.
Imported_Image :: struct {
	image:      vk.Image,
	// A 2D view of its one mip level and layer, of each of its aspects.
	view:       vk.ImageView,
	format:     vk.Format,
	size:       mln_gfx.Size,
	// What its `VkImageUsageFlags` allow: `sampled` with `SAMPLED`, `render_target`
	// with a color or depth-stencil attachment's, `copy_src` with `TRANSFER_SRC`.
	usage:      mln_gfx.Texture_Usage,
	// The layout it is in when imported, which commands that use it leave it in
	// again. A pass that clears it reads nothing of it, so its first pass may also
	// find it `UNDEFINED`, such as a swapchain image's.
	layout:     vk.ImageLayout,
	// The queue family that holds it, such as `VK_QUEUE_FAMILY_EXTERNAL`, and that
	// each submit that draws into it releases it to again; nil for one that stays
	// with the device's queue. A pass or readback that reads it acquires it first;
	// one that clears it doesn't need to. Such an image isn't sampled.
	release_to: Maybe(u32),
}

// A compiled program.
@(private)
Shader :: struct {
	program:              ^mln_gfx.Program, // Borrowed: static.
	vertex:               vk.ShaderModule, // Owned; `vulkan_gpu_destroy_shader` destroys it.
	fragment:             vk.ShaderModule, // Owned; as `vertex`.
	// The bindings its stages use, by descriptor set, ordered by binding. Each
	// Owned.
	bindings:             [mln_gfx.Descriptor_Set_Type][dynamic]Shader_Binding_Resource,
	// What its stages read from its bindings. Owned.
	reads:                [dynamic]mln_gfx.Shader_Binding,
	// The texture slots that its vertex stage reads.
	vertex_texture_slots: bit_set[0 ..< mln_gfx.MAX_TEXTURES],
	// Bit i selects the uniform for property i in the offline stages.
	uniforms:             Maybe(u32),
	// Inputs present in SPIR-V but unused by this specialization. Owned.
	unused:               [dynamic]Shader_Unused_Input,
}

@(private)
Shader_Binding_Resource :: struct {
	binding:  u32,
	resource: mln_gfx.Resource,
}

@(private)
Shader_Unused_Input :: struct {
	location: u32,
	format:   vk.Format,
}

// Frees its lists, not its modules, which are the device's.
@(private)
shader_destroy :: proc(self: ^Shader) {
	for bindings in self.bindings {
		delete(bindings)
	}
	delete(self.reads)
	delete(self.unused)
	self^ = {}
}

@(private)
Pipeline :: struct {
	pipeline:    vk.Pipeline, // Owned.
	tags:        mln_gfx.Pipeline_Tags,
	// Whether it reads a vertex buffer past the geometry's, which its shader's unused
	// inputs take.
	placeholder: bool,
}

// What a binding of a descriptor set binds: with `binding`, an element of the key
// that finds sets of equal resources. It has no padding, so that its bytes compare
// and hash as its value does.
@(private)
Set_Resource :: struct {
	binding: u32,
	kind:    Set_Resource_Kind,
	id:      mln_gfx.Id_Data,
	_:       u32,
	// The range of a buffer, 0 otherwise.
	offset:  u64,
	size:    u64,
}
#assert(size_of(Set_Resource) == 40)

@(private)
Set_Resource_Kind :: enum u32 {
	Buffer,
	Texture,
	Sampler,
}

// A descriptor set that bindings of the same resources share, which goes back to
// its pool once the last of them is destroyed and the submits that may use it have
// finished. A set that binds a uniform or storage buffer has one for each of their
// windows; another has one.
@(private)
Descriptor_Set :: struct {
	kind:      mln_gfx.Descriptor_Set_Type,
	// What it is made from. The bindings its shader doesn't use bind placeholders.
	// Owned: the bytes are the key of its entry in `Vulkan_Gpu.descriptor_sets`.
	resources: []Set_Resource,
	// The set of each window, with the pool it came from. Owned.
	sets:      [dynamic]Pooled_Set,
	// The live bindings that share it.
	users:     u32,
}

// A set, and the index of the pool it came from.
@(private)
Pooled_Set :: struct {
	set:  vk.DescriptorSet,
	pool: int,
}

// A descriptor set for each set of the shared pipeline layout; null for one that the
// shader doesn't read.
@(private)
Set_Handles :: [mln_gfx.Descriptor_Set_Type]vk.DescriptorSet

// A shader's descriptor sets, by set index.
@(private)
Bindings :: struct {
	// A share of each set that the shader reads, nil for another;
	// `vulkan_gpu_release_sets` gives them back.
	sets:                  [mln_gfx.Descriptor_Set_Type]^Descriptor_Set,
	// The sets to bind in each window. Owned.
	handles:               [dynamic]Set_Handles,
	// The render targets among the textures that the vertex stage reads.
	vertex_render_targets: [dynamic; mln_gfx.MAX_TEXTURES]mln_gfx.Texture_Id,
	tags:                  mln_gfx.Bindings_Tags,
}

@(private)
bindings_destroy :: proc(self: ^Bindings) {
	delete(self.handles)
	self^ = {}
}

// The vertex buffers and offsets, and the index buffer, of draws.
@(private)
Geometry :: struct {
	buffers:      [dynamic]vk.Buffer, // Owned; the buffers are the backend's.
	offsets:      [dynamic]vk.DeviceSize, // Owned.
	index_buffer: vk.Buffer,
	tags:         mln_gfx.Geometry_Tags,
}

@(private)
geometry_destroy :: proc(self: ^Geometry) {
	delete(self.buffers)
	delete(self.offsets)
	self^ = {}
}

@(private)
Sampler :: struct {
	sampler:  vk.Sampler, // Owned.
	compares: bool,
}

// An attachment of a render pass.
@(private)
Attachment_Key :: struct {
	format:        vk.Format,
	// The layout the image is in before and after the pass.
	layout:        vk.ImageLayout,
	// Whether the pass keeps the color or depth, rather than clearing it.
	load:          bool,
	// Whether the pass keeps the stencil, for a format with one.
	stencil_load:  bool,
	// Whether the pass stores the color or depth when it ends, rather than leaving
	// it undefined.
	store:         bool,
	// Whether the pass stores the stencil when it ends, for a format with one.
	stencil_store: bool,
}

// The single-sampled color attachment that a multisampled render pass resolves into.
@(private)
Resolve_Key :: struct {
	format: vk.Format,
	// The layout the image is in after the pass.
	layout: vk.ImageLayout,
}

// An attachment of `format` `.UNDEFINED` is none.
@(private)
Render_Pass_Key :: struct {
	// Of the color and depth attachments.
	sample_count:  u8,
	color:         Attachment_Key,
	resolve:       Resolve_Key,
	depth_stencil: Attachment_Key,
}

// The zero id is no attachment.
@(private)
Framebuffer_Key :: struct {
	render_pass:   vk.RenderPass,
	color:         mln_gfx.Texture_Id,
	resolve:       mln_gfx.Texture_Id,
	depth_stencil: mln_gfx.Texture_Id,
}

// A texture's texels, copied into a buffer the CPU reads.
@(private)
Readback :: struct {
	staging: Buffer_Allocation, // Owned.
	// The bytes of the texels, at the start of `staging`.
	len:     int,
	// The serial of the submit that copies them.
	serial:  u64,
}

// The most command buffers of a batch: its writes', its passes', and one of
// `vulkan_gpu_begin_recording`.
@(private)
Batch_Command_Buffers :: [dynamic; 3]vk.CommandBuffer

// A submit the GPU may still be running.
@(private)
Submission :: struct {
	serial:          u64,
	fence:           vk.Fence, // Owned.
	command_buffers: Batch_Command_Buffers,
}

// Something to destroy once the submits that may use it are done.
@(private)
Garbage :: union #no_nil {
	Buffer_Allocation,
	Image_Allocation,
	vk.Sampler,
	vk.Pipeline,
	vk.Framebuffer,
	Garbage_Descriptor_Set,
	// A caller's objects, which `vulkan_gpu_destroy_later` destroys.
	Destroy_Task,
}
@(private)
Garbage_Descriptor_Set :: struct {
	kind: mln_gfx.Descriptor_Set_Type,
	set:  Pooled_Set,
}

// Work that destroys a caller's objects of the device it gets.
Destroy_Task :: support.Task(^Vulkan_Device)

// Garbage, and the serial of the submit after which it goes.
@(private)
Dated_Garbage :: struct {
	serial:  u64,
	garbage: Garbage, // Owned.
}

// The open render pass, and what the draws in it set so far: a null set or slot
// where a draw sets it again.
@(private)
Open_Pass :: struct {
	state:                mln_gfx.Pass_State(mln_gfx.Geometry_Id),
	render_pass:          vk.RenderPass,
	extent:               vk.Extent2D,
	sample_count:         u8,
	color_format:         vk.Format,
	depth_stencil_format: vk.Format,
	// Whether the depth attachment has a stencil, which `gpu_clear_stencil` clears.
	has_stencil:          bool,
	sets:                 Set_Handles,
	placeholder_slot:     Maybe(u32),
}

// Forgets what the draws set, as after a custom layer drew.
@(private)
open_pass_forget_state :: proc(self: ^Open_Pass) {
	mln_gfx.pass_state_forget(&self.state)
	self.sets = {}
	self.placeholder_slot = nil
}

// A pipeline that a job builds ahead of its first draw, and how it went.
@(private)
Pipeline_Result :: struct {
	pipeline:  vk.Pipeline, // Owned; who takes the result destroys it.
	err:       mln_gfx.Gpu_Error, // Owned.
	allocator: runtime.Allocator,
}

@(private)
pipeline_result_destroy :: proc(self: ^Pipeline_Result) {
	mln_gfx.gpu_error_destroy(&self.err, self.allocator)
	self^ = {}
}

@(private)
Prepared_Pipeline :: struct {
	key:      mln_gfx.Pipeline_Key, // Owned.
	prepared: mln_gfx.Prepared(Pipeline_Result), // Owned.
}

// A semaphore of the next submit, the value that a timeline reaches or is signaled
// with (0 for a binary one), and the stages that wait for it.
@(private)
Submit_Semaphore :: struct {
	semaphore: vk.Semaphore, // Borrowed: valid until the submit is done.
	value:     u64,
	stages:    vk.PipelineStageFlags, // Of a wait.
}

when FEATURE_BENCH {
	@(private)
	Vulkan_Gpu_Timer :: Maybe(Timer)
} else {
	@(private)
	Vulkan_Gpu_Timer :: struct {}
}

// The widths that lines may be drawn at.
@(private)
Line_Widths :: struct {
	min, max: f32,
}

// A `mln_gfx.Gpu` on a Vulkan `Device`.
//
// Each flush is one batch on the device's queue, made holding the host's lock on
// it where the host submits to it too (`device_set_queue_lock`): the commands of the
// writes and new textures since the last flush, then those of its passes, which
// draws record into at once. A destroyed resource waits in one list, keyed by the
// serial of the next submit, and goes once the submits up to it have finished.
//
// Bindings are a descriptor set for each set of the shared pipeline layout that
// their shader uses (gfx's `Descriptor_Set_Type`), shared by bindings of the same
// resources. `globalIndex` is a push constant.
//
// Make it with `vulkan_gpu_make`, use it through `gpu`, and free it with
// `vulkan_gpu_destroy`. It must not move while `gpu` is in use.
Vulkan_Gpu :: struct {
	gpu:                      mln_gfx.Gpu,
	device:                   Device, // Owned.
	// Freed before `device`, whose memory it is.
	memory:                   gpu_allocator.Allocator,
	// The pool of the command buffers, which only this `Gpu` uses. Owned.
	command_pool:             vk.CommandPool,
	// The frames that may be in flight.
	max_frames:               u32,
	caps:                     mln_gfx.Caps,
	set_layouts:              [mln_gfx.Descriptor_Set_Type]vk.DescriptorSetLayout, // Each Owned.
	pipeline_layout:          vk.PipelineLayout, // Owned.
	// The device's shared pipeline cache (`device_pipeline_cache`), seeded once per
	// device from the process or disk cache. Borrowed: valid while `device` lives.
	pipeline_cache:           vk.PipelineCache,
	// The pipeline of each key that `prepare_pipeline`'s job builds, until
	// `create_pipeline` takes it or its shader goes, one for each key. Owned.
	prepared_pipelines:       [dynamic]Prepared_Pipeline,
	descriptor_pools:         [mln_gfx.Descriptor_Set_Type]Descriptor_Pool_Growable, // Each Owned.
	// The format of `Depth24_Plus_Stencil8` textures.
	depth24_stencil8:         vk.Format,
	// Whether `VK_FORMAT_D16_UNORM` supports `SAMPLED_IMAGE_FILTER_LINEAR_BIT` in
	// optimal tiling (optional in Vulkan 1.0-1.3).
	depth16_linear_filtering: bool,
	// The memory types of the device's GPU, and whether one is lazily allocated, for
	// transient attachments.
	memory_properties:        vk.PhysicalDeviceMemoryProperties,
	lazily_allocated_memory:  bool,
	// Where the device draws wide lines.
	line_widths:              Maybe(Line_Widths),
	// Bound where a descriptor set has a binding its shader doesn't use. Owned.
	placeholder_buffer:       Buffer_Allocation,
	placeholder_image:        Image_Allocation, // Owned.
	placeholder_sampler:      vk.Sampler, // Owned.

	// The serial of the next submit.
	next_serial:              u64,
	// What was destroyed, or used once, in the order of its serials. Owned.
	garbage:                  [dynamic]Dated_Garbage,
	// The memory that the copies of writes read, by the serial of the submit that
	// copies. Owned.
	staging:                  mln_gfx.Staging_Pages(Buffer_Allocation),
	buffers:                  mln_gfx.Slot_Map(mln_gfx.Buffer_Id, Buffer), // Owned.
	textures:                 mln_gfx.Slot_Map(mln_gfx.Texture_Id, Texture), // Owned.
	samplers:                 mln_gfx.Slot_Map(mln_gfx.Sampler_Id, Sampler), // Owned.
	shaders:                  mln_gfx.Slot_Map(mln_gfx.Shader_Id, Shader), // Owned.
	layout_tags:              mln_gfx.Layout_Tags, // Owned.
	pipelines:                mln_gfx.Slot_Map(mln_gfx.Pipeline_Id, Pipeline), // Owned.
	bindings:                 mln_gfx.Slot_Map(mln_gfx.Bindings_Id, Bindings), // Owned.
	geometries:               mln_gfx.Slot_Map(mln_gfx.Geometry_Id, Geometry), // Owned.
	// What the live pipelines, bindings and geometry were made of. Owned.
	dependents:               mln_gfx.Dependents,
	// The descriptor sets of the live bindings, by the bytes of what they bind, which
	// bindings of equal resources share. Each map and set Owned.
	descriptor_sets:          [mln_gfx.Descriptor_Set_Type]map[string]^Descriptor_Set,
	render_passes:            map[Render_Pass_Key]vk.RenderPass, // Owned, with each value.
	framebuffers:             map[Framebuffer_Key]vk.Framebuffer, // Owned, with each value.

	// The windows of uniform and storage buffers across batches in flight. Owned.
	windows:                  mln_gfx.Window_Ring,
	// The commands of the writes since the last flush; nil for none.
	uploads:                  vk.CommandBuffer,
	// A number that changes at each barrier between writes in `uploads`, so that a
	// write to a buffer written since the last one barriers.
	uploads_epoch:            u64,
	// The commands of the passes since the last flush; nil for none.
	frame:                    vk.CommandBuffer,
	// The textures that passes since the last flush drew into, which go to another
	// queue family after them. Owned.
	drawn:                    [dynamic]mln_gfx.Texture_Id,
	// The sampled render targets that passes wrote since the last barrier from the
	// attachment stages to the vertex stage. Owned.
	pending_vertex_sync:      [dynamic]mln_gfx.Texture_Id,
	// The render targets that vertex stages read since the last barrier from the vertex
	// stage to the attachment stages. Owned.
	vertex_read_textures:     [dynamic]mln_gfx.Texture_Id,
	video:                    Video_Sync, // Owned.
	pass:                     Maybe(Open_Pass),
	// The serial of the last submit known to have finished.
	finished_serial:          u64,
	in_flight:                queue.Queue(Submission), // Owned.
	free_command_buffers:     [dynamic]vk.CommandBuffer, // Owned.
	free_fences:              [dynamic]vk.Fence, // Owned.
	readbacks:                mln_gfx.Slot_Map(mln_gfx.Readback_Id, Readback), // Owned.
	// What the batch being built waits for. Owned.
	waits:                    [dynamic]Submit_Semaphore,
	// What the next submit signals. Owned.
	signals:                  [dynamic]Submit_Semaphore,
	// Whether a wait or signal of the next submit is of a timeline.
	timeline:                 bool,
	// The timestamps of each pass, where the device writes them (bench).
	timer:                    Vulkan_Gpu_Timer,
	allocator:                runtime.Allocator,
}

// The `Gpu` vtable of `Vulkan_Gpu`.
@(private = "file", rodata)
vulkan_gpu_vtable := mln_gfx.Gpu_VTable {
	caps                   = vulkan_gpu_caps,
	create_buffer          = vulkan_gpu_create_buffer,
	write_buffer           = vulkan_gpu_write_buffer,
	create_texture         = vulkan_gpu_create_texture,
	write_texture          = vulkan_gpu_write_texture,
	write_texture_from_gpu = vulkan_gpu_write_texture_from_gpu,
	generate_mipmaps       = vulkan_gpu_generate_mipmaps,
	create_sampler         = vulkan_gpu_create_sampler,
	create_shader          = vulkan_gpu_create_shader,
	prepare_shader         = vulkan_gpu_prepare_shader,
	prepares_shaders       = vulkan_gpu_prepares_shaders,
	create_pipeline        = vulkan_gpu_create_pipeline,
	prepare_pipeline       = vulkan_gpu_prepare_pipeline,
	prepares_pipelines     = vulkan_gpu_prepares_pipelines,
	create_bindings        = vulkan_gpu_create_bindings,
	create_geometry        = vulkan_gpu_create_geometry,
	import_sampled_planes  = vulkan_gpu_import_sampled_planes,
	destroy                = vulkan_gpu_destroy_resource,
	begin_pass             = vulkan_gpu_begin_pass,
	draw                   = vulkan_gpu_draw,
	clear_stencil          = vulkan_gpu_clear_stencil,
	lend                   = vulkan_gpu_lend,
	end_pass               = vulkan_gpu_end_pass,
	flush                  = vulkan_gpu_flush,
	read_texture           = vulkan_gpu_read_texture,
	take_readback          = vulkan_gpu_take_readback,
}

// A backend on `device`, which it clones, with one frame in flight. Fails if the
// device can't make its pipeline layout or the placeholders it binds. Returns
// memory from `allocator`; free it with `vulkan_gpu_destroy`.
@(require_results)
vulkan_gpu_make :: proc(
	device: ^Device,
	allocator := context.allocator,
) -> (
	self: Vulkan_Gpu,
	err: mln_gfx.Gpu_Error,
) {
	return vulkan_gpu_with_frames(device, 1, allocator)
}

// A backend on `device` as `vulkan_gpu_make` makes it, with `max_frames` frames in
// flight.
@(private)
@(require_results)
vulkan_gpu_with_frames :: proc(
	device: ^Device,
	max_frames: u32,
	allocator := context.allocator,
) -> (
	self: Vulkan_Gpu,
	err: mln_gfx.Gpu_Error,
) {
	shared := device.shared
	vulkan := &shared.device
	limits := &shared.properties.limits
	self = Vulkan_Gpu {
		gpu = {vtable = &vulkan_gpu_vtable},
		device = device_clone(device),
		memory = memory_allocator_make(device, allocator),
		max_frames = max_frames,
		prepared_pipelines = make([dynamic]Prepared_Pipeline, allocator),
		depth24_stencil8 = .D32_SFLOAT_S8_UINT,
		depth16_linear_filtering = .SAMPLED_IMAGE_FILTER_LINEAR in device_optimal_features(device, .D16_UNORM),
		memory_properties = device_memory_properties(device),
		next_serial = 1,
		garbage = make([dynamic]Dated_Garbage, allocator),
		staging = mln_gfx.staging_pages_make(Buffer_Allocation, allocator),
		buffers = mln_gfx.slot_map_make(mln_gfx.Buffer_Id, Buffer, nil, allocator),
		textures = mln_gfx.slot_map_make(mln_gfx.Texture_Id, Texture, nil, allocator),
		samplers = mln_gfx.slot_map_make(mln_gfx.Sampler_Id, Sampler, nil, allocator),
		shaders = mln_gfx.slot_map_make(mln_gfx.Shader_Id, Shader, shader_destroy, allocator),
		layout_tags = mln_gfx.layout_tags_make(allocator),
		pipelines = mln_gfx.slot_map_make(mln_gfx.Pipeline_Id, Pipeline, nil, allocator),
		bindings = mln_gfx.slot_map_make(mln_gfx.Bindings_Id, Bindings, bindings_destroy, allocator),
		geometries = mln_gfx.slot_map_make(mln_gfx.Geometry_Id, Geometry, geometry_destroy, allocator),
		dependents = mln_gfx.dependents_make(allocator),
		render_passes = make(map[Render_Pass_Key]vk.RenderPass, allocator),
		framebuffers = make(map[Framebuffer_Key]vk.Framebuffer, allocator),
		// At least two, so that the CPU writes the next batch's while the GPU runs the
		// last.
		windows = mln_gfx.window_ring_make(int(max(max_frames, 2)), allocator),
		drawn = make([dynamic]mln_gfx.Texture_Id, allocator),
		pending_vertex_sync = make([dynamic]mln_gfx.Texture_Id, allocator),
		vertex_read_textures = make([dynamic]mln_gfx.Texture_Id, allocator),
		video = video_sync_make(allocator),
		free_command_buffers = make([dynamic]vk.CommandBuffer, allocator),
		free_fences = make([dynamic]vk.Fence, allocator),
		readbacks = mln_gfx.slot_map_make(mln_gfx.Readback_Id, Readback, nil, allocator),
		waits = make([dynamic]Submit_Semaphore, allocator),
		signals = make([dynamic]Submit_Semaphore, allocator),
		allocator = allocator,
	}
	queue.init(&self.in_flight, allocator = allocator)
	for &sets in self.descriptor_sets {
		sets = make(map[string]^Descriptor_Set, allocator)
	}
	// The null handles go as the others do if a step below fails.
	defer if err != nil {
		vulkan_gpu_destroy(&self)
	}

	if .DEPTH_STENCIL_ATTACHMENT in device_optimal_features(device, .D24_UNORM_S8_UINT) {
		self.depth24_stencil8 = .D24_UNORM_S8_UINT
	}
	_, self.lazily_allocated_memory = lazily_allocated_type(&self.memory_properties, max(u32), {})
	sample_counts := mln_gfx.Sample_Counts{.One}
	attachment_counts :=
		limits.framebufferColorSampleCounts &
		limits.framebufferDepthSampleCounts &
		limits.framebufferStencilSampleCounts
	if ._2 in attachment_counts {
		sample_counts += {.Two}
	}
	if ._4 in attachment_counts {
		sample_counts += {.Four}
	}
	if ._8 in attachment_counts {
		sample_counts += {.Eight}
	}
	max_line_width := f32(1)
	if shared.enabled_features.wideLines {
		self.line_widths = Line_Widths{limits.lineWidthRange[0], limits.lineWidthRange[1]}
		max_line_width = limits.lineWidthRange[1]
	}
	self.caps = {
		buffer_offset_alignment   = u32(
			max(limits.minUniformBufferOffsetAlignment, limits.minStorageBufferOffsetAlignment),
		),
		max_texture_size          = limits.maxImageDimension2D,
		half_float_render_targets = true,
		clip_depth                = .Zero_To_One,
		framebuffer_origin        = .Top_Left,
		stencil_clear             = .Command,
		cpu_rasterizer            = shared.properties.deviceType == .CPU,
		max_line_width            = max_line_width,
		binds_vertex_buffers      = limits.maxPerStageDescriptorStorageBuffers >= u32(VERTEX_STAGE_STORAGE_BUFFERS),
		shader_tile_clip          = false,
		sample_counts             = sample_counts,
	}
	for &pool, kind in self.descriptor_pools {
		shape := buffer_shape(kind, self.caps.binds_vertex_buffers)
		textures := u32(mln_gfx.IMAGE_TEXTURE_COUNT) if kind == .Drawable_Image else 0
		pool = descriptor_pool_growable_make(
			DESCRIPTOR_POOL_SIZE,
			u32(shape.storage + shape.vertex),
			u32(shape.uniform),
			textures,
			allocator,
		)
	}

	ok: bool
	self.placeholder_buffer, ok = buffer_allocation_make(
		vulkan,
		&self.memory,
		256,
		{.UNIFORM_BUFFER, .STORAGE_BUFFER, .VERTEX_BUFFER},
		.Gpu_Only,
		"Gpu_PlaceholderBuffer",
	)
	if !ok {
		self.placeholder_buffer = {}
		return self, mln_gfx.Gpu_Error_Invalid("Vulkan couldn't make the placeholder buffer")
	}
	self.placeholder_image, ok = image_allocation_make(
		vulkan,
		&self.memory,
		image_info_2d({1, 1}, .R8G8B8A8_UNORM, {.SAMPLED}),
		.Gpu_Only,
		"Gpu_PlaceholderImage",
	)
	if !ok {
		self.placeholder_image = {}
		return self, mln_gfx.Gpu_Error_Invalid("Vulkan couldn't make the placeholder image")
	}
	if !image_allocation_create_view(&self.placeholder_image, vulkan, .R8G8B8A8_UNORM, {.COLOR}, 1) {
		return self, mln_gfx.Gpu_Error_Invalid("Vulkan couldn't make the placeholder image's view")
	}

	when FEATURE_BENCH {
		self.timer = timer_make(device, allocator)
	}
	pool_info := vk.CommandPoolCreateInfo {
		sType            = .COMMAND_POOL_CREATE_INFO,
		flags            = {.RESET_COMMAND_BUFFER},
		queueFamilyIndex = shared.queue_family_index,
	}
	vk_error(
		"the command pool",
		vulkan.CreateCommandPool(vulkan.handle, &pool_info, nil, &self.command_pool),
	) or_return
	problem: Maybe(string)
	for &layout, kind in self.set_layouts {
		layout, problem = descriptor_set_layout_create(device, kind, self.caps.binds_vertex_buffers)
		if text, failed := problem.?; failed {
			return self, mln_gfx.Gpu_Error_Invalid(text)
		}
	}
	layouts: [len(mln_gfx.Descriptor_Set_Type)]vk.DescriptorSetLayout
	for layout, kind in self.set_layouts {
		layouts[kind] = layout
	}
	self.pipeline_layout, problem = pipeline_layout_create(
		device,
		layouts[:],
		mln_gfx.UBO_INDEX_PUSH_CONSTANT_SIZE,
		"Gpu_PipelineLayout",
	)
	if text, failed := problem.?; failed {
		return self, mln_gfx.Gpu_Error_Invalid(text)
	}
	result: vk.Result
	self.pipeline_cache, result = device_pipeline_cache(device)
	vk_error("the pipeline cache", result) or_return
	sampler_info := vk.SamplerCreateInfo {
		sType = .SAMPLER_CREATE_INFO,
	}
	vk_error(
		"the placeholder sampler",
		vulkan.CreateSampler(vulkan.handle, &sampler_info, nil, &self.placeholder_sampler),
	) or_return
	uploads := vulkan_gpu_uploads(&self) or_return
	transition_image(
		vulkan,
		uploads,
		self.placeholder_image.image,
		mip_levels_range({.COLOR}, 0, 1),
		{
			old_layout = .UNDEFINED,
			new_layout = .SHADER_READ_ONLY_OPTIMAL,
			dst_access = {.SHADER_READ},
			src_stage = {.TOP_OF_PIPE},
			dst_stage = {.VERTEX_SHADER, .FRAGMENT_SHADER},
		},
	)
	return self, nil
}

// Waits for the submits so far, then destroys what they and this backend use.
vulkan_gpu_destroy :: proc(self: ^Vulkan_Gpu) {
	if self.gpu.vtable == nil {
		return
	}
	vulkan := &self.device.shared.device
	vulkan_gpu_release_video_planes(self)
	device_wait_idle(&self.device, "destroying a Vulkan_Gpu")
	for &entry in self.prepared_pipelines {
		mln_gfx.pipeline_key_destroy(&entry.key)
		vulkan_gpu_discard_prepared(self, &entry.prepared)
	}
	delete(self.prepared_pipelines)
	vulkan_gpu_collect_garbage(self)

	buffers := mln_gfx.slot_map_drain(&self.buffers)
	for _, buffer in mln_gfx.slot_map_drain_next(&buffers) {
		buffer := buffer
		buffer_allocation_destroy(&buffer.allocation, vulkan, &self.memory)
		if windows, windowed := &buffer.windows.?; windowed {
			mln_gfx.buffer_windows_destroy(windows)
		}
	}
	mln_gfx.slot_map_destroy(&self.buffers)
	textures := mln_gfx.slot_map_drain(&self.textures)
	for _, texture in mln_gfx.slot_map_drain_next(&textures) {
		texture := texture
		delete(texture.waits)
		switch &image in texture.image {
		case Image_Allocation:
			image_allocation_destroy(&image, vulkan, &self.memory)
		case Image_Imported:
		case Image_Video:
			plane_destroy(&image.plane, vulkan)
			support.arc_release(image.keep_alive)
		}
	}
	mln_gfx.slot_map_destroy(&self.textures)
	readbacks := mln_gfx.slot_map_drain(&self.readbacks)
	for _, readback in mln_gfx.slot_map_drain_next(&readbacks) {
		readback := readback
		buffer_allocation_destroy(&readback.staging, vulkan, &self.memory)
	}
	mln_gfx.slot_map_destroy(&self.readbacks)
	mln_gfx.staging_pages_free(&self.staging, vulkan_gpu_free_staging, self)
	mln_gfx.staging_pages_destroy(&self.staging)
	buffer_allocation_destroy(&self.placeholder_buffer, vulkan, &self.memory)
	image_allocation_destroy(&self.placeholder_image, vulkan, &self.memory)
	// A task may give more to destroy later.
	for i := 0; i < len(self.garbage); i += 1 {
		garbage := self.garbage[i].garbage
		vulkan_gpu_destroy_now(self, &garbage)
	}
	delete(self.garbage)
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_destroy(timer, vulkan)
		}
	}

	// The device has finished this backend's work, so nothing uses what is destroyed
	// here; the command buffers go with their pool, and the descriptor sets with
	// theirs.
	vulkan.DestroyCommandPool(vulkan.handle, self.command_pool, nil)
	delete(self.free_command_buffers)
	for queue.len(self.in_flight) > 0 {
		vulkan.DestroyFence(vulkan.handle, queue.pop_front(&self.in_flight).fence, nil)
	}
	queue.destroy(&self.in_flight)
	for fence in self.free_fences {
		vulkan.DestroyFence(vulkan.handle, fence, nil)
	}
	delete(self.free_fences)
	// Saves the cache later if pipelines were created without a following submit; the
	// shared cache itself stays alive on the device, whose destruction saves it.
	vulkan_gpu_schedule_pipeline_cache_save(self)
	pipelines := mln_gfx.slot_map_drain(&self.pipelines)
	for _, pipeline in mln_gfx.slot_map_drain_next(&pipelines) {
		vulkan.DestroyPipeline(vulkan.handle, pipeline.pipeline, nil)
	}
	mln_gfx.slot_map_destroy(&self.pipelines)
	shaders := mln_gfx.slot_map_drain(&self.shaders)
	for _, shader in mln_gfx.slot_map_drain_next(&shaders) {
		shader := shader
		vulkan_gpu_destroy_shader(self, &shader)
	}
	mln_gfx.slot_map_destroy(&self.shaders)
	samplers := mln_gfx.slot_map_drain(&self.samplers)
	for _, sampler in mln_gfx.slot_map_drain_next(&samplers) {
		vulkan.DestroySampler(vulkan.handle, sampler.sampler, nil)
	}
	mln_gfx.slot_map_destroy(&self.samplers)
	vulkan.DestroySampler(vulkan.handle, self.placeholder_sampler, nil)
	mln_gfx.slot_map_destroy(&self.bindings)
	for sets in self.descriptor_sets {
		for _, set in sets {
			descriptor_set_free(set, self.allocator)
		}
		delete(sets)
	}
	for &pool in self.descriptor_pools {
		descriptor_pool_growable_destroy(&pool, vulkan)
	}
	mln_gfx.slot_map_destroy(&self.geometries)
	mln_gfx.dependents_destroy(&self.dependents)
	mln_gfx.layout_tags_destroy(&self.layout_tags)
	for _, framebuffer in self.framebuffers {
		vulkan.DestroyFramebuffer(vulkan.handle, framebuffer, nil)
	}
	delete(self.framebuffers)
	for _, render_pass in self.render_passes {
		vulkan.DestroyRenderPass(vulkan.handle, render_pass, nil)
	}
	delete(self.render_passes)
	vulkan.DestroyPipelineLayout(vulkan.handle, self.pipeline_layout, nil)
	for layout in self.set_layouts {
		vulkan.DestroyDescriptorSetLayout(vulkan.handle, layout, nil)
	}
	mln_gfx.window_ring_destroy(&self.windows)
	delete(self.drawn)
	delete(self.pending_vertex_sync)
	delete(self.vertex_read_textures)
	video_sync_destroy(&self.video)
	delete(self.waits)
	delete(self.signals)
	gpu_allocator.allocator_destroy(&self.memory)
	device_destroy(&self.device)
	self^ = {}
}

@(private)
vulkan_gpu_caps :: proc(gpu: ^mln_gfx.Gpu) -> ^mln_gfx.Caps {
	return &container_of(gpu, Vulkan_Gpu, "gpu").caps
}

// Takes an image made elsewhere, such as a swapchain's or a host's, as a texture of
// this backend. Its format is one that a `Texture_Format` names, as this backend
// makes it. Destroying the texture forgets the image, which stays the caller's: the
// caller keeps it alive until the submits that use it have finished (`gpu_flush`
// that waits, or a semaphore of `vulkan_gpu_signal_after_next_submit`).
//
// Fails with `Gpu_Error_Unsupported` for a format that no `Texture_Format` names,
// and with `Gpu_Error_Invalid` for a sampled image of another queue family.
vulkan_gpu_import_image :: proc(
	self: ^Vulkan_Gpu,
	imported: Imported_Image,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	if imported.usage.sampled && imported.release_to != nil {
		return {}, mln_gfx.Gpu_Error_Invalid("a sampled image of another queue family")
	}
	format, known := vulkan_gpu_texture_format(self, imported.format)
	if !known {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("importing an image of %v", imported.format))
	}
	return mln_gfx.slot_map_insert(
			&self.textures,
			Texture {
				image = Image_Imported{imported.image, imported.view},
				format = format,
				vk_format = imported.format,
				size = imported.size,
				usage = imported.usage,
				aspect = format_aspect(format),
				mip_levels = 1,
				sample_count = 1,
				layout = imported.layout,
				release_to = imported.release_to,
				released = imported.release_to != nil,
				waits = make([dynamic]Texture_Wait, self.allocator),
			},
		),
		nil
}

// `texture`, as an import of its image would describe it.
@(private)
@(require_results)
vulkan_gpu_as_imported :: proc(
	self: ^Vulkan_Gpu,
	texture: mln_gfx.Texture_Id,
) -> (
	imported: Imported_Image,
	ok: bool,
) {
	entry := mln_gfx.slot_map_get(&self.textures, texture)
	if entry == nil {
		return {}, false
	}
	return {
			image = image_handle(&entry.image),
			view = image_view(&entry.image),
			format = entry.vk_format,
			size = entry.size,
			usage = entry.usage,
			layout = entry.layout,
			release_to = entry.release_to,
		},
		true
}

// The `VkBuffer` of `buffer`, for commands of the caller's, such as an overlay's.
@(require_results)
vulkan_gpu_raw_buffer :: proc(self: ^Vulkan_Gpu, buffer: mln_gfx.Buffer_Id) -> (raw: vk.Buffer, ok: bool) {
	entry := mln_gfx.slot_map_get(&self.buffers, buffer)
	if entry == nil {
		return 0, false
	}
	return entry.allocation.buffer, true
}

// The view of `texture`, and the layout it is in between commands, for commands of
// the caller's, such as an overlay's.
@(require_results)
vulkan_gpu_raw_texture :: proc(
	self: ^Vulkan_Gpu,
	texture: mln_gfx.Texture_Id,
) -> (
	view: vk.ImageView,
	layout: vk.ImageLayout,
	ok: bool,
) {
	entry := mln_gfx.slot_map_get(&self.textures, texture)
	if entry == nil {
		return 0, .UNDEFINED, false
	}
	return image_view(&entry.image), entry.layout, true
}

// The `VkSampler` of `sampler`, for commands of the caller's, such as an overlay's.
@(require_results)
vulkan_gpu_raw_sampler :: proc(self: ^Vulkan_Gpu, sampler: mln_gfx.Sampler_Id) -> (raw: vk.Sampler, ok: bool) {
	entry := mln_gfx.slot_map_get(&self.samplers, sampler)
	if entry == nil {
		return 0, false
	}
	return entry.sampler, true
}

@(private)
@(require_results)
vulkan_gpu_vk_format :: proc(self: ^Vulkan_Gpu, format: mln_gfx.Texture_Format) -> vk.Format {
	switch format {
	case .R8_Unorm:
		return .R8_UNORM
	case .Rg8_Unorm:
		return .R8G8_UNORM
	case .R16_Float:
		return .R16_SFLOAT
	case .R32_Float:
		return .R32_SFLOAT
	case .Rgba8_Unorm:
		return .R8G8B8A8_UNORM
	case .Rgba8_Unorm_Srgb:
		return .R8G8B8A8_SRGB
	case .Bgra8_Unorm:
		return .B8G8R8A8_UNORM
	case .Bgra8_Unorm_Srgb:
		return .B8G8R8A8_SRGB
	case .Rgb10a2_Unorm:
		return .A2B10G10R10_UNORM_PACK32
	case .Rgba16_Float:
		return .R16G16B16A16_SFLOAT
	case .Rgba32_Float:
		return .R32G32B32A32_SFLOAT
	case .Depth16_Unorm:
		return .D16_UNORM
	case .Depth32_Float:
		return .D32_SFLOAT
	case .Depth24_Plus_Stencil8:
		return self.depth24_stencil8
	case .Depth32_Float_Stencil8:
		return .D32_SFLOAT_S8_UINT
	}
	return .UNDEFINED
}

// The format a texture of `format` has; not `ok` for a format no texture has.
@(private)
@(require_results)
vulkan_gpu_texture_format :: proc(self: ^Vulkan_Gpu, format: vk.Format) -> (found: mln_gfx.Texture_Format, ok: bool) {
	for candidate in mln_gfx.TEXTURE_FORMAT_ALL {
		if vulkan_gpu_vk_format(self, candidate) == format {
			return candidate, true
		}
	}
	return {}, false
}

// What the checks read of the resource of `id`, of the `Vulkan_Gpu` that `data`
// points to; not `ok` for an id of none.
@(private)
vulkan_gpu_buffer_info :: proc(id: mln_gfx.Buffer_Id, data: rawptr) -> (info: mln_gfx.Buffer_Info, ok: bool) {
	entry := mln_gfx.slot_map_get(&(^Vulkan_Gpu)(data).buffers, id)
	if entry == nil {
		return {}, false
	}
	return {usage = entry.usage, size = entry.size}, true
}

@(private)
vulkan_gpu_texture_info :: proc(id: mln_gfx.Texture_Id, data: rawptr) -> (info: mln_gfx.Texture_Info, ok: bool) {
	entry := mln_gfx.slot_map_get(&(^Vulkan_Gpu)(data).textures, id)
	if entry == nil {
		return {}, false
	}
	return texture_info(entry), true
}

@(private)
vulkan_gpu_sampler_info :: proc(id: mln_gfx.Sampler_Id, data: rawptr) -> (info: mln_gfx.Sampler_Info, ok: bool) {
	entry := mln_gfx.slot_map_get(&(^Vulkan_Gpu)(data).samplers, id)
	if entry == nil {
		return {}, false
	}
	return {compare = entry.compares}, true
}
