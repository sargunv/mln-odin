package mln_backends_d3d12

// The `mln_gfx.Gpu` interface on D3D12.

import "base:runtime"
import "core:container/queue"
import "core:fmt"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// The alignment of a binding's offset: what a root CBV needs.
@(private)
BUFFER_ALIGNMENT :: u64(d3d12.CONSTANT_BUFFER_DATA_PLACEMENT_ALIGNMENT)
// The widest and tallest texture of feature level 11.0.
@(private)
MAX_TEXTURE_SIZE :: u32(d3d12.REQ_TEXTURE2D_U_OR_V_DIMENSION)
// The windows of each uniform and storage buffer: the batches in flight.
@(private)
WINDOWS :: 2

// A buffer: a uniform or storage buffer's windows in upload memory, or a vertex or index
// buffer in GPU memory, which copies write.
@(private)
Buffer :: struct {
	memory:  Buffer_Memory, // Owned.
	usage:   mln_gfx.Buffer_Usage,
	size:    u64,
	windows: Maybe(mln_gfx.Buffer_Windows), // Owned.
}

// Of a texture with mips, for a level after the first: the shader resource view of the
// level before and the render target view of the level, which draw it.
@(private)
Mip_Views :: struct {
	srv, rtv: Cpu_Slot,
}

@(private)
Texture :: struct {
	memory:    Texture_Memory, // Owned.
	info:      mln_gfx.Texture_Info,
	format:    dxgi.FORMAT,
	// The state the texture is in between passes and copies, which they return it to.
	rest:      d3d12.RESOURCE_STATES,
	// Its shader resource view, in a CPU-only heap, which bindings copy into their table,
	// and its render target or depth-stencil view.
	srv:       Maybe(Cpu_Slot),
	rtv:       Maybe(Cpu_Slot),
	dsv:       Maybe(Cpu_Slot),
	mipmapped: bool,
	mips:      [dynamic]Mip_Views, // Owned. One for each level after the first.
}

// Whether `info` is of a depth, or a depth and stencil, format.
@(private)
@(require_results)
texture_is_depth :: proc(info: mln_gfx.Texture_Info) -> bool {
	format, known := info.format.?
	return known && mln_gfx.texture_format_is_depth(format)
}

@(private)
@(require_results)
texture_has_stencil :: proc(info: mln_gfx.Texture_Info) -> bool {
	format, known := info.format.?
	return known && mln_gfx.texture_format_has_stencil(format)
}

// A buffer that a shader reads, with its root parameter and view.
@(private)
Shader_Buffer :: struct {
	id:        mln_gfx.Buffer_Binding,
	parameter: u32,
	view:      View,
}

// A compiled program, what it reads from its bindings, and where.
@(private)
Shader :: struct {
	key:      mln_gfx.Shader_Key, // Owned.
	program:  ^Compiled_Program, // Strong.
	reads:    [dynamic]mln_gfx.Shader_Binding, // Owned.
	buffers:  [dynamic]Shader_Buffer, // Owned.
	// The slots of the textures it reads, which are their indices in the table. Owned.
	textures: [dynamic]mln_gfx.Texture_Slot,
}

@(private)
shader_destroy :: proc(self: ^Shader) {
	mln_gfx.shader_key_destroy(&self.key)
	support.arc_release(self.program)
	delete(self.reads)
	delete(self.buffers)
	delete(self.textures)
	self^ = {}
}

@(private)
Pipeline :: struct {
	state:              ^d3d12.IPipelineState, // Borrowed: valid while the device lives.
	topology:           d3d12.PRIMITIVE_TOPOLOGY,
	// Whether its vertex stage reads the base vertex and the first instance in the special
	// constants.
	reads_draw_offsets: bool,
	tags:               mln_gfx.Pipeline_Tags,
}

// A buffer that bindings bind: its root parameter and view, the address of the range in its
// first window, and the bytes to each next window.
@(private)
Bound_Buffer :: struct {
	parameter: u32,
	view:      View,
	address:   u64,
	stride:    u64,
}

// The texture table of bindings, and the address of the sampler indices.
@(private)
Bound_Textures :: struct {
	table:   u32,
	indices: u64,
}

// What a draw sets in the root signature.
@(private)
Bindings :: struct {
	buffers:  [dynamic]Bound_Buffer, // Owned.
	textures: Maybe(Bound_Textures),
	tags:     mln_gfx.Bindings_Tags,
}

@(private)
bindings_destroy :: proc(self: ^Bindings) {
	delete(self.buffers)
	self^ = {}
}

@(private)
Geometry :: struct {
	vertex_views: [dynamic]d3d12.VERTEX_BUFFER_VIEW, // Owned.
	index_view:   d3d12.INDEX_BUFFER_VIEW,
	tags:         mln_gfx.Geometry_Tags,
}

@(private)
geometry_destroy :: proc(self: ^Geometry) {
	delete(self.vertex_views)
	self^ = {}
}

// A texture's texels, copied into readback memory, which the CPU reads once the batch
// `serial` has finished.
@(private)
Readback :: struct {
	memory:        Buffer_Memory, // Owned.
	// The bytes in each row of `memory`, which D3D12 pads, and of the texels.
	row_pitch:     int,
	bytes_per_row: int,
	rows:          int,
	serial:        u64,
}

// A command list and its allocator.
@(private)
Recording :: struct {
	allocator: ^d3d12.ICommandAllocator, // Owned: one reference.
	list:      ^d3d12.IGraphicsCommandList, // Owned: one reference.
}

@(private)
recording_destroy :: proc(self: ^Recording) {
	com_release(&self.list)
	com_release(&self.allocator)
}

// An attachment of a pass, which the end of the pass returns to its rest, even if it was
// destroyed while the pass was open.
@(private)
Attachment :: struct {
	resource:     ^d3d12.IResource, // Owned: one reference.
	rest:         d3d12.RESOURCE_STATES,
	view:         d3d12.CPU_DESCRIPTOR_HANDLE,
	format:       dxgi.FORMAT,
	sample_count: u8,
}

// The single-sampled texture that a pass's color attachment resolves into when it ends.
@(private)
Resolve_Target :: struct {
	resource: ^d3d12.IResource, // Owned: one reference.
	rest:     d3d12.RESOURCE_STATES,
}

// The render pass draws record into, and what the draws so far set on it.
@(private)
Open_Pass :: struct {
	list:           ^d3d12.IGraphicsCommandList4, // Owned: one reference.
	state:          mln_gfx.Pass_State(mln_gfx.Geometry_Id),
	// The window of uniform and storage buffers that the batch reads.
	window:         int,
	color:          Maybe(Attachment), // Owned.
	resolve:        Maybe(Resolve_Target), // Owned.
	depth_stencil:  Maybe(Attachment), // Owned.
	// The offsets in the special constants.
	draw_offsets:   Maybe(mln_gfx.Draw_Offsets),
	// The views of the vertex buffers bound, by slot, and of the index buffer: geometries
	// of other indices or attributes often share them. Owned.
	vertex_buffers: [dynamic]d3d12.VERTEX_BUFFER_VIEW,
	index_buffer:   Maybe(d3d12.INDEX_BUFFER_VIEW),
}

@(private)
open_pass_destroy :: proc(self: ^Open_Pass) {
	com_release(&self.list)
	if color, ok := &self.color.?; ok {
		com_release(&color.resource)
	}
	if resolve, ok := &self.resolve.?; ok {
		com_release(&resolve.resource)
	}
	if depth_stencil, ok := &self.depth_stencil.?; ok {
		com_release(&depth_stencil.resource)
	}
	delete(self.vertex_buffers)
	self^ = {}
}

// Forgets what the draws set, as after a custom layer drew.
@(private)
open_pass_forget_state :: proc(self: ^Open_Pass) {
	mln_gfx.pass_state_forget(&self.state)
	self.draw_offsets = nil
	clear(&self.vertex_buffers)
	self.index_buffer = nil
}

// A texture table of bindings.
@(private)
Garbage_Table :: distinct u32

// What a resource left behind when it was destroyed, freed once the work recorded until
// then has finished.
@(private)
Garbage :: union {
	Buffer_Memory,
	// A texture's memory and views.
	Texture,
	Garbage_Table,
	// A caller's object, of `d3d12_gpu_destroy_later`.
	support.Erased,
}

// Garbage, with the batch after which it goes.
@(private)
Dated_Garbage :: struct {
	serial:  u64,
	garbage: Garbage, // Owned.
}

// A command list in flight, with its batch.
@(private)
Submission :: struct {
	serial:    u64,
	recording: Recording, // Owned.
}

// A fence and a value that the queue waits for or signals.
@(private)
Fence_Value :: struct {
	fence: ^d3d12.IFence, // Owned: one reference.
	value: u64,
}

when FEATURE_BENCH {
	@(private)
	D3d12_Gpu_Timer :: Maybe(Timer)
} else {
	@(private)
	D3d12_Gpu_Timer :: struct {}
}

// A `mln_gfx.Gpu` on a D3D12 `Device`.
//
// Every pipeline has the device's root signature (root_signature_windows.odin), so a draw
// binds its buffers as root CBVs and SRVs, its textures as a table that its bindings made,
// and its samplers through the indices that its bindings point at.
//
// Memory comes from gpu_allocator, small buffers from slabs (memory_windows.odin). Uniform
// and storage buffers have a window in upload memory for each batch in flight, which the
// CPU writes. Vertex and index buffers live in GPU memory, and their writes, and textures',
// are copies from upload memory in a command list that runs ahead of each flush's. Textures
// rest in one state, which passes and copies return them to.
//
// A process compiles each program once, and a device makes each pipeline state once for the
// backends on it, and keeps it.
//
// Destroying a resource frees it once the work recorded until then has finished, as each
// flush signals a fence.
//
// Make it with `d3d12_gpu_make`, use it through `gpu`, and free it with
// `d3d12_gpu_destroy`. It must not move while `gpu` is in use.
D3d12_Gpu :: struct {
	gpu:             mln_gfx.Gpu,
	device:          Device, // Owned.
	compiler:        Shader_Compiler, // Owned.
	caps:            mln_gfx.Caps,
	fence:           ^d3d12.IFence, // Owned: one reference.
	// The batch that the work being recorded will be.
	serial:          u64,
	// The windows of uniform and storage buffers across batches in flight. Owned.
	windows:         mln_gfx.Window_Ring,
	buffers:         mln_gfx.Slot_Map(mln_gfx.Buffer_Id, Buffer), // Owned.
	// The upload memory that the copies of writes read, by batch. Owned.
	upload:          mln_gfx.Staging_Pages(Buffer_Memory),
	// The resources of the vertex and index buffers that the copies of the batch write,
	// which they transition to and from the copy state. Owned, borrowing each: destroyed
	// buffers keep theirs until the batch has finished.
	copied:          map[^d3d12.IResource]struct{},
	textures:        mln_gfx.Slot_Map(mln_gfx.Texture_Id, Texture), // Owned.
	srv_heap:        Cpu_Descriptors, // Owned.
	rtv_heap:        Cpu_Descriptors, // Owned.
	dsv_heap:        Cpu_Descriptors, // Owned.
	tables:          Table_Heap, // Owned.
	sampler_heap:    Sampler_Heap, // Owned.
	samplers:        mln_gfx.Slot_Map(mln_gfx.Sampler_Id, Sampler), // Owned.
	// The upload memory that holds each set of sampler indices bindings point at, kept as
	// long as the `D3d12_Gpu`, as there are few sets. Owned.
	sampler_indices: map[[TABLE_SIZE]u32]Buffer_Memory,
	shaders:         mln_gfx.Slot_Map(mln_gfx.Shader_Id, Shader), // Owned.
	layout_tags:     mln_gfx.Layout_Tags, // Owned.
	pipelines:       mln_gfx.Slot_Map(mln_gfx.Pipeline_Id, Pipeline), // Owned.
	bindings:        mln_gfx.Slot_Map(mln_gfx.Bindings_Id, Bindings), // Owned.
	geometries:      mln_gfx.Slot_Map(mln_gfx.Geometry_Id, Geometry), // Owned.
	// What the live pipelines, bindings and geometry were made of. Owned.
	dependents:      mln_gfx.Dependents,
	readbacks:       mln_gfx.Slot_Map(mln_gfx.Readback_Id, Readback), // Owned.
	// What draws mips, made for the first texture whose mips are made. Owned.
	mipmapper:       Maybe(Mipmapper),
	// The memory of the last readback taken, which the next readback of its size copies
	// into, as a frame read back each time is. Owned.
	spare_readback:  Maybe(Buffer_Memory),
	// The writes since the last flush, and the commands. Owned.
	copies:          Maybe(Recording),
	frame:           Maybe(Recording),
	pass:            Maybe(Open_Pass), // Owned.
	free_recordings: [dynamic]Recording, // Owned.
	in_flight:       queue.Queue(Submission), // Owned.
	// What destroyed resources left. Owned.
	garbage:         [dynamic]Dated_Garbage,
	// What the queue waits for before the next submit, and signals after it. Owned.
	waits:           [dynamic]Fence_Value,
	signals:         [dynamic]Fence_Value,
	// The timestamps of each pass, where the process measures them (bench).
	timer:           D3d12_Gpu_Timer,
	// What the first pass to draw into a texture has the queue wait for: the host's reads of
	// it. Owned.
	texture_waits:   map[mln_gfx.Texture_Id]Fence_Value,
	// The memory of buffers, textures and readbacks. Owned.
	memory:          Memory,
	allocator:       runtime.Allocator,
}

// The index of a sampler in the sampler heap, and whether it compares.
@(private)
Sampler :: struct {
	slot:    u32,
	compare: bool,
}

// The `Gpu` vtable of `D3d12_Gpu`.
@(private = "file", rodata)
d3d12_gpu_vtable := mln_gfx.Gpu_VTable {
	caps                   = d3d12_gpu_caps,
	create_buffer          = d3d12_gpu_create_buffer,
	write_buffer           = d3d12_gpu_write_buffer,
	create_texture         = d3d12_gpu_create_texture,
	write_texture          = d3d12_gpu_write_texture,
	write_texture_from_gpu = d3d12_gpu_write_texture_from_gpu,
	generate_mipmaps       = d3d12_gpu_generate_mipmaps,
	create_sampler         = d3d12_gpu_create_sampler,
	create_shader          = d3d12_gpu_create_shader,
	prepare_shader         = d3d12_gpu_prepare_shader,
	prepares_shaders       = d3d12_gpu_prepares_shaders,
	create_pipeline        = d3d12_gpu_create_pipeline,
	prepare_pipeline       = d3d12_gpu_prepare_pipeline,
	prepares_pipelines     = d3d12_gpu_prepares_pipelines,
	create_bindings        = d3d12_gpu_create_bindings,
	create_geometry        = d3d12_gpu_create_geometry,
	import_sampled_planes  = d3d12_gpu_import_sampled_planes,
	destroy                = d3d12_gpu_destroy_resource,
	begin_pass             = d3d12_gpu_begin_pass,
	draw                   = d3d12_gpu_draw,
	clear_stencil          = nil,
	lend                   = d3d12_gpu_lend,
	end_pass               = d3d12_gpu_end_pass,
	flush                  = d3d12_gpu_flush,
	read_texture           = d3d12_gpu_read_texture,
	take_readback          = d3d12_gpu_take_readback,
}

// A backend on `device`, which it clones. Fails without DXC, or if the device can't make
// the fence, the descriptor heaps or the allocator. Returns memory from `allocator`; free it
// with `d3d12_gpu_destroy`.
@(require_results)
d3d12_gpu_make :: proc(device: ^Device, allocator := context.allocator) -> (self: D3d12_Gpu, err: mln_gfx.Gpu_Error) {
	d3d := device_device(device)
	self = D3d12_Gpu {
		gpu = {vtable = &d3d12_gpu_vtable},
		device = device_clone(device),
		caps = {
			buffer_offset_alignment   = u32(BUFFER_ALIGNMENT),
			max_texture_size          = MAX_TEXTURE_SIZE,
			half_float_render_targets = true,
			clip_depth                = .Zero_To_One,
			framebuffer_origin        = .Top_Left,
			// With the debug layer on (`MLN_D3D12_VALIDATION`), Qualcomm's Adreno driver
			// loses this clear, and `fill-extrusion-multiple/stencil-wrap` fails. It isn't
			// ours to fix: the debug layer reports no error, WARP draws the test right under
			// it, and so does the Adreno without it.
			stencil_clear             = .New_Pass,
			cpu_rasterizer            = device_is_software(device),
			max_line_width            = 1,
			// A vertex buffer is a buffer in GPU memory that shaders may read: a root SRV
			// reads it once the common state it rests in is promoted, as the input assembler
			// does.
			binds_vertex_buffers      = true,
			shader_tile_clip          = false,
			sample_counts             = supported_sample_counts(d3d),
		},
		serial = 1,
		windows = mln_gfx.window_ring_make(WINDOWS, allocator),
		buffers = mln_gfx.slot_map_make(mln_gfx.Buffer_Id, Buffer, nil, allocator),
		upload = mln_gfx.staging_pages_make(Buffer_Memory, allocator),
		copied = make(map[^d3d12.IResource]struct{}, allocator),
		textures = mln_gfx.slot_map_make(mln_gfx.Texture_Id, Texture, nil, allocator),
		srv_heap = cpu_descriptors_make(d3d, .CBV_SRV_UAV, allocator),
		rtv_heap = cpu_descriptors_make(d3d, .RTV, allocator),
		dsv_heap = cpu_descriptors_make(d3d, .DSV, allocator),
		samplers = mln_gfx.slot_map_make(mln_gfx.Sampler_Id, Sampler, nil, allocator),
		sampler_indices = make(map[[TABLE_SIZE]u32]Buffer_Memory, allocator),
		shaders = mln_gfx.slot_map_make(mln_gfx.Shader_Id, Shader, shader_destroy, allocator),
		layout_tags = mln_gfx.layout_tags_make(allocator),
		pipelines = mln_gfx.slot_map_make(mln_gfx.Pipeline_Id, Pipeline, nil, allocator),
		bindings = mln_gfx.slot_map_make(mln_gfx.Bindings_Id, Bindings, bindings_destroy, allocator),
		geometries = mln_gfx.slot_map_make(mln_gfx.Geometry_Id, Geometry, geometry_destroy, allocator),
		dependents = mln_gfx.dependents_make(allocator),
		readbacks = mln_gfx.slot_map_make(mln_gfx.Readback_Id, Readback, nil, allocator),
		free_recordings = make([dynamic]Recording, allocator),
		garbage = make([dynamic]Dated_Garbage, allocator),
		waits = make([dynamic]Fence_Value, allocator),
		signals = make([dynamic]Fence_Value, allocator),
		texture_waits = make(map[mln_gfx.Texture_Id]Fence_Value, allocator),
		allocator = allocator,
	}
	queue.init(&self.in_flight, allocator = allocator)
	// What isn't made goes as the rest does if a step below fails.
	defer if err != nil {
		d3d12_gpu_destroy(&self)
	}
	self.compiler = shader_compiler_make(allocator) or_return
	call_error("CreateFence", d3d->CreateFence(0, {}, d3d12.IFence_UUID, (^rawptr)(&self.fence))) or_return
	self.tables = table_heap_make(d3d, allocator) or_return
	self.sampler_heap = sampler_heap_make(d3d, allocator) or_return
	self.memory = memory_make(d3d, allocator) or_return
	when FEATURE_BENCH {
		self.timer = timer_make(d3d, device_queue(device), allocator)
	}
	return self, nil
}

// The numbers of samples that render targets of the frame's formats have on `device`.
@(private = "file")
supported_sample_counts :: proc(device: ^d3d12.IDevice) -> mln_gfx.Sample_Counts {
	supported := mln_gfx.Sample_Counts{.One}
	counts: for count in ([3]mln_gfx.Sample_Count{.Two, .Four, .Eight}) {
		for format in ([3]dxgi.FORMAT{.R8G8B8A8_UNORM, .B8G8R8A8_UNORM, .D24_UNORM_S8_UINT}) {
			levels := d3d12.FEATURE_DATA_MULTISAMPLE_QUALITY_LEVELS {
				Format      = format,
				SampleCount = 1 << u32(count),
			}
			code := device->CheckFeatureSupport(.MULTISAMPLE_QUALITY_LEVELS, &levels, size_of(levels))
			if code < 0 || levels.NumQualityLevels == 0 {
				continue counts
			}
		}
		supported += {count}
	}
	return supported
}

// Waits for the work submitted so far, which reads what the backend frees, then gives its
// memory back.
d3d12_gpu_destroy :: proc(self: ^D3d12_Gpu) {
	if self.gpu.vtable == nil {
		return
	}
	if self.fence != nil {
		_ = d3d12_gpu_wait_for(self, self.serial - 1)
	}
	if pass, open := &self.pass.?; open {
		open_pass_destroy(pass)
	}
	for &dated in self.garbage {
		d3d12_gpu_free(self, &dated.garbage)
	}
	delete(self.garbage)
	memory := &self.memory
	buffers := mln_gfx.slot_map_drain(&self.buffers)
	for _, buffer in mln_gfx.slot_map_drain_next(&buffers) {
		buffer := buffer
		if windows, windowed := &buffer.windows.?; windowed {
			mln_gfx.buffer_windows_destroy(windows)
		}
		memory_free_buffer(memory, buffer.memory)
	}
	mln_gfx.slot_map_destroy(&self.buffers)
	textures := mln_gfx.slot_map_drain(&self.textures)
	for _, texture in mln_gfx.slot_map_drain_next(&textures) {
		garbage := Garbage(texture)
		d3d12_gpu_free(self, &garbage)
	}
	mln_gfx.slot_map_destroy(&self.textures)
	readbacks := mln_gfx.slot_map_drain(&self.readbacks)
	for _, readback in mln_gfx.slot_map_drain_next(&readbacks) {
		memory_free_buffer(memory, readback.memory)
	}
	mln_gfx.slot_map_destroy(&self.readbacks)
	for _, indices in self.sampler_indices {
		memory_free_buffer(memory, indices)
	}
	delete(self.sampler_indices)
	if spare, kept := self.spare_readback.?; kept {
		memory_free_buffer(memory, spare)
	}
	mln_gfx.staging_pages_free(&self.upload, d3d12_gpu_free_upload, self)
	mln_gfx.staging_pages_destroy(&self.upload)

	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_destroy(timer)
		}
	}
	if copies, open := &self.copies.?; open {
		recording_destroy(copies)
	}
	if frame, open := &self.frame.?; open {
		recording_destroy(frame)
	}
	for &recording in self.free_recordings {
		recording_destroy(&recording)
	}
	delete(self.free_recordings)
	for queue.len(self.in_flight) > 0 {
		submission := queue.pop_front(&self.in_flight)
		recording_destroy(&submission.recording)
	}
	queue.destroy(&self.in_flight)
	fence_values_destroy(&self.waits)
	fence_values_destroy(&self.signals)
	for _, &wait in self.texture_waits {
		com_release(&wait.fence)
	}
	delete(self.texture_waits)
	if mipmapper, made := &self.mipmapper.?; made {
		mipmapper_destroy(mipmapper)
	}
	mln_gfx.slot_map_destroy(&self.samplers)
	mln_gfx.slot_map_destroy(&self.shaders)
	mln_gfx.slot_map_destroy(&self.pipelines)
	mln_gfx.slot_map_destroy(&self.bindings)
	mln_gfx.slot_map_destroy(&self.geometries)
	mln_gfx.dependents_destroy(&self.dependents)
	mln_gfx.layout_tags_destroy(&self.layout_tags)
	mln_gfx.window_ring_destroy(&self.windows)
	delete(self.copied)
	cpu_descriptors_destroy(&self.srv_heap)
	cpu_descriptors_destroy(&self.rtv_heap)
	cpu_descriptors_destroy(&self.dsv_heap)
	table_heap_destroy(&self.tables)
	sampler_heap_destroy(&self.sampler_heap)
	memory_destroy(memory)
	com_release(&self.fence)
	shader_compiler_destroy(&self.compiler)
	device_destroy(&self.device)
	self^ = {}
}

@(private = "file")
fence_values_destroy :: proc(self: ^[dynamic]Fence_Value) {
	for &each in self {
		com_release(&each.fence)
	}
	delete(self^)
}

@(private)
d3d12_gpu_caps :: proc(gpu: ^mln_gfx.Gpu) -> ^mln_gfx.Caps {
	return &container_of(gpu, D3d12_Gpu, "gpu").caps
}

// Takes `resource`, a texture made elsewhere that is in `state`, as a texture of this
// backend, which leaves it in `state` after each pass and copy. The texture has a reference
// of its own, which destroying it releases.
d3d12_gpu_import_texture :: proc(
	self: ^D3d12_Gpu,
	resource: ^d3d12.IResource,
	state: d3d12.RESOURCE_STATES,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	desc: d3d12.RESOURCE_DESC
	resource->GetDesc(&desc)
	if desc.Dimension != .TEXTURE2D || desc.SampleDesc.Count != 1 {
		return {}, mln_gfx.Gpu_Error_Unsupported("a texture that isn't 2D and single-sampled")
	}
	info := mln_gfx.Texture_Info {
		format       = from_texture_format(desc.Format),
		size         = {u32(desc.Width), desc.Height},
		sample_count = 1,
	}
	// Typed depth resources can't back an SRV in D3D12 (sampling depth requires a typeless
	// resource format), and hosts routinely leave out `DENY_SHADER_RESOURCE` on borrowed
	// depth-stencil targets.
	info.usage = {
		sampled       = !texture_is_depth(info) && .DENY_SHADER_RESOURCE not_in desc.Flags,
		render_target = desc.Flags & {.ALLOW_RENDER_TARGET, .ALLOW_DEPTH_STENCIL} != {},
		copy_src      = true,
	}
	return d3d12_gpu_insert_texture(self, texture_memory_imported(resource), desc.Format, info, state, false)
}

// The D3D12 resource of `texture`, and the state it is in between passes and copies.
// Borrowed: valid while the texture lives.
@(require_results)
d3d12_gpu_native_texture :: proc(
	self: ^D3d12_Gpu,
	texture: mln_gfx.Texture_Id,
) -> (
	resource: ^d3d12.IResource,
	rest: d3d12.RESOURCE_STATES,
	ok: bool,
) {
	entry := mln_gfx.slot_map_get(&self.textures, texture)
	if entry == nil {
		return nil, {}, false
	}
	return entry.memory.resource, entry.rest, true
}

// The GPU address of `buffer`'s memory, for a host that binds the buffer itself, such as an
// overlay's vertex and index buffers.
@(require_results)
d3d12_gpu_buffer_address :: proc(self: ^D3d12_Gpu, buffer: mln_gfx.Buffer_Id) -> (address: u64, ok: bool) {
	entry := mln_gfx.slot_map_get(&self.buffers, buffer)
	if entry == nil {
		return 0, false
	}
	return buffer_memory_address(&entry.memory), true
}

// Keeps `object` until the work recorded so far has finished, as a destroyed resource is
// kept: an overlay's own pipeline state, root signature or descriptor heap that its last
// frames still use. Takes ownership of `object`.
d3d12_gpu_destroy_later :: proc(self: ^D3d12_Gpu, object: support.Erased) {
	d3d12_gpu_discard(self, object)
}

// Has the queue wait for `fence` to reach `value` before the submit of the next pass that
// draws into `texture`: the host's reads of it. It replaces what the texture waited for.
d3d12_gpu_wait_before_using :: proc(self: ^D3d12_Gpu, texture: mln_gfx.Texture_Id, fence: ^d3d12.IFence, value: u64) {
	_ = d3d12_gpu_forget_waits(self, texture)
	self.texture_waits[texture] = {com_clone(fence), value}
}

// Has the next submit wait for what `texture` waits for, though no pass drew into it.
d3d12_gpu_take_waits_into_next_submit :: proc(self: ^D3d12_Gpu, texture: mln_gfx.Texture_Id) {
	if wait, ok := self.texture_waits[texture]; ok {
		delete_key(&self.texture_waits, texture)
		append(&self.waits, wait)
	}
}

// Drops what `texture` waits for, which no submit takes. Returns whether it waited for
// something, which no pass took.
d3d12_gpu_forget_waits :: proc(self: ^D3d12_Gpu, texture: mln_gfx.Texture_Id) -> bool {
	wait := self.texture_waits[texture] or_return
	delete_key(&self.texture_waits, texture)
	com_release(&wait.fence)
	return true
}

// The fence that the backend's submits signal, and the value of the last one's: once the
// fence reaches it, the work submitted so far has finished. Borrowed: valid while `self`
// lives.
@(require_results)
d3d12_gpu_last_submit :: proc(self: ^D3d12_Gpu) -> (fence: ^d3d12.IFence, value: u64) {
	return self.fence, self.serial - 1
}

// Has the queue signal `fence` with `value` once the next flush's work has finished, for a
// host that waits for a frame.
d3d12_gpu_signal_after_next_submit :: proc(self: ^D3d12_Gpu, fence: ^d3d12.IFence, value: u64) {
	append(&self.signals, Fence_Value{com_clone(fence), value})
}

// What the checks read of a buffer, a texture or a sampler.
@(private)
d3d12_gpu_buffer_info :: proc(id: mln_gfx.Buffer_Id, data: rawptr) -> (info: mln_gfx.Buffer_Info, ok: bool) {
	entry := mln_gfx.slot_map_get(&(^D3d12_Gpu)(data).buffers, id)
	if entry == nil {
		return {}, false
	}
	return {usage = entry.usage, size = entry.size}, true
}
@(private)
d3d12_gpu_texture_info :: proc(id: mln_gfx.Texture_Id, data: rawptr) -> (info: mln_gfx.Texture_Info, ok: bool) {
	entry := mln_gfx.slot_map_get(&(^D3d12_Gpu)(data).textures, id)
	if entry == nil {
		return {}, false
	}
	return entry.info, true
}
@(private)
d3d12_gpu_sampler_info :: proc(id: mln_gfx.Sampler_Id, data: rawptr) -> (info: mln_gfx.Sampler_Info, ok: bool) {
	entry := mln_gfx.slot_map_get(&(^D3d12_Gpu)(data).samplers, id)
	if entry == nil {
		return {}, false
	}
	return {compare = entry.compare}, true
}

// The error of a failed D3D12 call, nil where it succeeded, with why the device was removed
// if it was.
@(private)
@(require_results)
d3d12_gpu_call_error :: proc(self: ^D3d12_Gpu, what: string, code: d3d12.HRESULT) -> mln_gfx.Gpu_Error {
	if code >= 0 {
		return nil
	}
	if reason, removed := device_removed_reason(&self.device).?; removed {
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", what, reason))
	}
	return call_error(what, code)
}
