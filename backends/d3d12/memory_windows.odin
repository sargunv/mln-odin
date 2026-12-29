package mln_backends_d3d12

// The GPU memory of a `D3d12_Gpu`: gpu_allocator's heaps, which textures and large
// buffers are placed in, and slabs of small buffers in placed buffers of their own, as
// a placed buffer takes 64 KiB at least.
//
// Upload memory is committed in D3D12's upload heap instead, whose CPU page property
// the adapter picks. gpu_allocator's upload heaps are write-combined on every adapter,
// but on a cache-coherent UMA adapter, WARP above all, shaders read uniform and storage
// buffers through the CPU, and write-combined memory makes each of those reads miss its
// caches.
//
// The `Gpu` gives memory back through `memory_free_buffer` and `memory_free_texture`
// once the GPU's work with it has finished.

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import mln_gfx "mln:gfx"
import "mln:support"
import gpu_allocator "mln:third_party/gpu_allocator"
import "vendor:directx/d3d12"

// The slab sizes: 256 bytes, the alignment of a constant buffer, doubling up to 32 KiB.
// A larger buffer is placed on its own.
@(private = "file")
SLAB_SIZES :: 8
@(private = "file")
MIN_SLAB :: u64(256)
@(private = "file")
MIN_SLAB_BITS :: 8
#assert(MIN_SLAB == 1 << MIN_SLAB_BITS)
// The size of the placed buffer that a size's slabs share.
@(private = "file")
SLAB_PAGE :: u64(64 << 10)

@(private = "file")
allocation_error :: proc(what: string, code: d3d12.HRESULT, err: gpu_allocator.Error) -> mln_gfx.Gpu_Error {
	if err == .None {
		return nil
	}
	text := gpu_allocator.error_string(err)
	if code < 0 {
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("allocating %s: %s: %s", what, text, hresult_text(code)))
	}
	return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("allocating %s: %s", what, text))
}

// The description of a buffer of `size` bytes.
@(private)
@(require_results)
buffer_desc :: proc(size: u64) -> d3d12.RESOURCE_DESC {
	return {
		Dimension = .BUFFER,
		Width = size,
		Height = 1,
		DepthOrArraySize = 1,
		MipLevels = 1,
		SampleDesc = {Count = 1},
		Layout = .ROW_MAJOR,
	}
}

// A slab of the slabs of a location and size, at an offset of a page.
@(private = "file")
Slab :: struct {
	location: gpu_allocator.Memory_Location,
	size:     int,
	page:     int,
	offset:   u64,
}

// What memory came from; nil for the host's.
@(private = "file")
Memory_Owner :: union {
	Slab,
	// A resource of gpu_allocator's. Owned.
	gpu_allocator.D3d12_Resource,
}

// A buffer's memory: a range of a resource, mapped where the CPU writes it, which
// `memory_free_buffer` gives back.
@(private)
Buffer_Memory :: struct {
	resource: ^d3d12.IResource, // Borrowed: valid until the memory is freed.
	offset:   u64,
	size:     u64,
	// The CPU's address of `offset` in upload memory, nil elsewhere.
	mapped:   [^]u8,
	owner:    Memory_Owner,
}

// The GPU address of the start of the range.
@(private)
@(require_results)
buffer_memory_address :: proc(self: ^Buffer_Memory) -> u64 {
	return self.resource->GetGPUVirtualAddress() + self.offset
}

// The bytes of the range, in upload memory. No GPU work that runs while they are written
// may read them. Borrowed: valid until the memory is freed.
@(private)
@(require_results)
buffer_memory_bytes :: proc(self: ^Buffer_Memory) -> []u8 {
	return self.mapped[:self.size] if self.mapped != nil else nil
}

// Zeroes the first `len` bytes of the range in place, in upload memory. No GPU work that
// runs during the call may read those bytes.
@(private)
buffer_memory_zero :: proc(self: ^Buffer_Memory, len: int) {
	if self.mapped == nil || u64(len) > self.size {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"upload memory zero out of bounds",
			{"len", i64(len)},
			{"size", self.size},
		)
		return
	}
	mem.zero(self.mapped, len)
}

// Copies `data` to `at` bytes into the range, in upload memory. No GPU work that runs
// during the call may read those bytes.
@(private)
buffer_memory_write :: proc(self: ^Buffer_Memory, at: int, data: []u8) {
	if self.mapped == nil || u64(at) + u64(len(data)) > self.size {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"upload memory write out of bounds",
			{"at", i64(at)},
			{"len", i64(len(data))},
			{"size", self.size},
		)
		return
	}
	copy(self.mapped[at:][:len(data)], data)
}

// A texture's resource: placed in gpu_allocator's heaps, which `memory_free_texture`
// gives back, or the host's.
@(private)
Texture_Memory :: struct {
	resource:   ^d3d12.IResource, // Owned: one reference.
	// gpu_allocator's resource; nil for the host's.
	owner:      Memory_Owner,
	// What the resource's producer lent with it, such as the video frame it holds, which
	// is released with the memory.
	keep_alive: ^mln_gfx.Gpu_Image, // Strong. Nil is allowed.
}

// The resource of a texture the host made, which stays the host's: the memory has a
// reference of its own.
@(private)
@(require_results)
texture_memory_imported :: proc(resource: ^d3d12.IResource) -> Texture_Memory {
	return {resource = com_clone(resource)}
}

// The resource of a video frame, with a reference of its own to it and to `keep_alive`
// until the memory is freed.
@(private)
@(require_results)
texture_memory_of_frame :: proc(resource: ^d3d12.IResource, keep_alive: ^mln_gfx.Gpu_Image) -> Texture_Memory {
	return {resource = com_clone(resource), keep_alive = support.arc_clone(keep_alive)}
}

// Whether this memory belongs to a plane of an imported video frame.
@(private)
@(require_results)
texture_memory_is_video_plane :: proc(self: ^Texture_Memory) -> bool {
	return self.keep_alive != nil
}

// A placed buffer that a size's slabs share.
@(private = "file")
Page :: struct {
	resource: gpu_allocator.D3d12_Resource, // Owned.
	mapped:   [^]u8,
}

@(private = "file")
Free_Slab :: struct {
	page:   int,
	offset: u64,
}

// The slabs of one location: pages for each size, and the free slabs of each size.
@(private = "file")
Slabs :: struct {
	pages: [dynamic]Page, // Owned.
	free:  [SLAB_SIZES][dynamic]Free_Slab, // Each Owned.
}

// A `D3d12_Gpu`'s allocator and slabs.
@(private)
Memory :: struct {
	allocator: gpu_allocator.D3d12_Allocator, // Owned.
	slabs:     [gpu_allocator.Memory_Location]Slabs, // Owned.
}

// Returns memory from `allocator`; free it with `memory_destroy`.
@(private)
memory_make :: proc(device: ^d3d12.IDevice, allocator := context.allocator) -> (self: Memory, err: mln_gfx.Gpu_Error) {
	MB :: u64(1024 * 1024)
	sizes := gpu_allocator.allocation_sizes_make(16 * MB, 256 * MB, 8 * MB, 64 * MB)
	heaps, code, made := gpu_allocator.d3d12_allocator_make(device, sizes, allocator)
	allocation_error("the allocator", code, made) or_return
	self.allocator = heaps
	for &slabs in self.slabs {
		slabs.pages = make([dynamic]Page, allocator)
		for &free in slabs.free {
			free = make([dynamic]Free_Slab, allocator)
		}
	}
	return self, nil
}

// Frees the slabs' pages before the allocator. The `Gpu` has freed everything else of
// its memory.
@(private)
memory_destroy :: proc(self: ^Memory) {
	if self.allocator.device == nil {
		return
	}
	for &slabs in self.slabs {
		for &page in slabs.pages {
			_ = gpu_allocator.d3d12_allocator_free_resource(&self.allocator, &page.resource)
		}
		delete(slabs.pages)
		for free in slabs.free {
			delete(free)
		}
	}
	gpu_allocator.d3d12_allocator_destroy(&self.allocator)
	self^ = {}
}

// A resource of `desc` in `state`, placed in a heap of `location`, or committed in
// D3D12's upload heap for upload memory.
@(private = "file")
memory_place :: proc(
	self: ^Memory,
	name: string,
	location: gpu_allocator.Memory_Location,
	desc: ^d3d12.RESOURCE_DESC,
	state: d3d12.RESOURCE_STATES,
) -> (
	resource: gpu_allocator.D3d12_Resource,
	err: mln_gfx.Gpu_Error,
) {
	create := gpu_allocator.D3d12_Resource_Create_Desc {
		name          = name,
		location      = location,
		desc          = desc,
		initial_state = state,
	}
	if location == .Cpu_To_Gpu {
		create.committed = gpu_allocator.D3d12_Committed {
			heap_properties = {Type = .UPLOAD},
		}
	}
	placed, code, failed := gpu_allocator.d3d12_allocator_create_resource(&self.allocator, create)
	allocation_error(name, code, failed) or_return
	return placed, nil
}

// A buffer of `size` bytes placed in `location`. In upload memory it is mapped, and
// stays so as long as it lives; `mapped` is nil elsewhere: readback memory is mapped for
// each read, with the range the CPU reads.
@(private = "file")
memory_place_mapped :: proc(
	self: ^Memory,
	name: string,
	location: gpu_allocator.Memory_Location,
	size: u64,
	state: d3d12.RESOURCE_STATES,
) -> (
	resource: gpu_allocator.D3d12_Resource,
	mapped: [^]u8,
	err: mln_gfx.Gpu_Error,
) {
	desc := buffer_desc(size)
	resource = memory_place(self, name, location, &desc, state) or_return
	if location != .Cpu_To_Gpu {
		return resource, nil, nil
	}
	// The CPU only writes upload memory.
	no_range: d3d12.RANGE
	data: rawptr
	if failed := call_error("mapping a buffer", resource.resource->Map(0, &no_range, &data)); failed != nil {
		memory_free_resource(self, &resource)
		return {}, nil, failed
	}
	return resource, ([^]u8)(data), nil
}

// `size` bytes of a buffer in `location`, mapped in upload memory: a slab, or above the
// largest slab a buffer of its own.
@(private)
memory_buffer :: proc(
	self: ^Memory,
	location: gpu_allocator.Memory_Location,
	needed: u64,
) -> (
	memory: Buffer_Memory,
	err: mln_gfx.Gpu_Error,
) {
	size := max(needed, MIN_SLAB)
	// The size is over 1, and its next power of two is the slab's.
	slab := 64 - int(intrinsics.count_leading_zeros(size - 1)) - MIN_SLAB_BITS
	// Upload memory starts in the state that reads it, readback memory in the state that
	// copies to it.
	state: d3d12.RESOURCE_STATES
	#partial switch location {
	case .Cpu_To_Gpu:
		state = d3d12.RESOURCE_STATE_GENERIC_READ
	case .Gpu_To_Cpu:
		state = {.COPY_DEST}
	}
	if slab >= SLAB_SIZES {
		resource, mapped := memory_place_mapped(self, "buffer", location, size, state) or_return
		return {resource = resource.resource, size = size, mapped = mapped, owner = resource}, nil
	}
	slabs := &self.slabs[location]
	slab_size := MIN_SLAB << uint(slab)
	if len(slabs.free[slab]) == 0 {
		resource, mapped := memory_place_mapped(self, "slabs", location, SLAB_PAGE, state) or_return
		page := len(slabs.pages)
		append(&slabs.pages, Page{resource, mapped})
		for n := SLAB_PAGE / slab_size; n > 0; n -= 1 {
			append(&slabs.free[slab], Free_Slab{page, (n - 1) * slab_size})
		}
	}
	free := pop(&slabs.free[slab])
	page := slabs.pages[free.page]
	return {
			resource = page.resource.resource,
			offset = free.offset,
			size = slab_size,
			mapped = page.mapped[free.offset:] if page.mapped != nil else nil,
			owner = Slab{location, slab, free.page, free.offset},
		},
		nil
}

// A texture of `desc`, in `state`: with the 4 KiB alignment of a small texture where it
// can have it, a texture of `bytes` up to 64 KiB that isn't a render target.
@(private)
memory_texture :: proc(
	self: ^Memory,
	device: ^d3d12.IDevice,
	desc: d3d12.RESOURCE_DESC,
	bytes_: u64,
	state: d3d12.RESOURCE_STATES,
) -> (
	memory: Texture_Memory,
	err: mln_gfx.Gpu_Error,
) {
	desc := desc
	if desc.Flags & {.ALLOW_RENDER_TARGET, .ALLOW_DEPTH_STENCIL} == {} &&
	   bytes_ <= d3d12.DEFAULT_RESOURCE_PLACEMENT_ALIGNMENT {
		desc.Alignment = d3d12.SMALL_RESOURCE_PLACEMENT_ALIGNMENT
		info: d3d12.RESOURCE_ALLOCATION_INFO
		device->GetResourceAllocationInfo(&info, 0, 1, &desc)
		if info.Alignment != desc.Alignment {
			desc.Alignment = 0
		}
	}
	resource := memory_place(self, "texture", .Gpu_Only, &desc, state) or_return
	return {resource = com_clone(resource.resource), owner = resource}, nil
}

// How many pages the slabs of every location and size have.
@(private)
@(require_results)
memory_slab_pages :: proc(self: ^Memory) -> (pages: int) {
	for slabs in self.slabs {
		pages += len(slabs.pages)
	}
	return pages
}

// Takes back `memory`, which no work that hasn't finished uses.
@(private)
memory_free_buffer :: proc(self: ^Memory, memory: Buffer_Memory) {
	memory_free(self, memory.owner)
}

// Takes back `memory`, which no work that hasn't finished uses, unless it is the
// host's, whose reference it releases.
@(private)
memory_free_texture :: proc(self: ^Memory, memory: Texture_Memory) {
	memory := memory
	com_release(&memory.resource)
	memory_free(self, memory.owner)
	support.arc_release(memory.keep_alive)
}

@(private = "file")
memory_free :: proc(self: ^Memory, owner: Memory_Owner) {
	switch owned in owner {
	case Slab:
		append(&self.slabs[owned.location].free[owned.size], Free_Slab{owned.page, owned.offset})
	case gpu_allocator.D3d12_Resource:
		resource := owned
		memory_free_resource(self, &resource)
	}
}

@(private = "file")
memory_free_resource :: proc(self: ^Memory, resource: ^gpu_allocator.D3d12_Resource) {
	if err := gpu_allocator.d3d12_allocator_free_resource(&self.allocator, resource); err != .None {
		text := gpu_allocator.error_string(err)
		support.log_event(.Error, LOG_TARGET_RENDER, "freeing GPU memory failed", {"error", text})
	}
}
