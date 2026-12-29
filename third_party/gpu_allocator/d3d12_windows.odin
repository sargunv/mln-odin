package mln_third_party_gpu_allocator

import "base:runtime"
import "mln:support"
import "vendor:directx/d3d12"

// What kind of resource memory is for. A device of heap tier 1 keeps each kind in
// heaps of its own.
D3d12_Resource_Category :: enum {
	Buffer,
	// A texture that is a render target or a depth stencil buffer.
	Rtv_Dsv_Texture,
	Other_Texture,
}

// The category of a resource of `desc`.
@(require_results)
d3d12_resource_category :: proc(desc: ^d3d12.RESOURCE_DESC) -> D3d12_Resource_Category {
	if desc.Dimension == .BUFFER {
		return .Buffer
	}
	if desc.Flags & {.ALLOW_RENDER_TARGET, .ALLOW_DEPTH_STENCIL} != {} {
		return .Rtv_Dsv_Texture
	}
	return .Other_Texture
}

// A resource whose memory is its own, in a heap that D3D12 makes with it.
D3d12_Committed :: struct {
	heap_properties: d3d12.HEAP_PROPERTIES,
	heap_flags:      d3d12.HEAP_FLAGS,
}

// What resource to make.
D3d12_Resource_Create_Desc :: struct {
	name:          string, // Borrowed: valid for the call.
	location:      Memory_Location,
	desc:          ^d3d12.RESOURCE_DESC, // Borrowed: valid for the call.
	initial_state: d3d12.RESOURCE_STATES,
	// nil for a resource placed in one of the allocator's heaps.
	committed:     Maybe(D3d12_Committed),
}

// A resource and its memory. The zero value is no resource. Free it with
// `d3d12_allocator_free_resource`.
D3d12_Resource :: struct {
	resource:           ^d3d12.IResource, // Owned: one reference.
	// 0 for a committed resource.
	chunk_id:           Chunk_ID,
	// Where the memory starts in its heap, and how much it is.
	offset:             u64,
	size:               u64,
	memory_block_index: int,
	memory_type_index:  int,
}

// The heaps that a kind of memory is in.
@(private = "file")
Heap_Category :: enum {
	// Every resource: a device of heap tier 2.
	All,
	Buffer,
	Rtv_Dsv_Texture,
	Other_Texture,
}

@(private = "file", rodata)
CATEGORY_HEAPS := [D3d12_Resource_Category]Heap_Category {
	.Buffer          = .Buffer,
	.Rtv_Dsv_Texture = .Rtv_Dsv_Texture,
	.Other_Texture   = .Other_Texture,
}

@(private = "file", rodata)
HEAP_CATEGORY_FLAGS := [Heap_Category]d3d12.HEAP_FLAGS {
	.All             = {},
	.Buffer          = {.DENY_RT_DS_TEXTURES, .DENY_NON_RT_DS_TEXTURES},
	.Rtv_Dsv_Texture = {.DENY_BUFFERS, .DENY_NON_RT_DS_TEXTURES},
	.Other_Texture   = {.DENY_BUFFERS, .DENY_RT_DS_TEXTURES},
}

// One of a memory type's blocks.
@(private = "file")
Heap_Block :: struct {
	heap:  ^d3d12.IHeap, // Owned: one reference.
	size:  u64,
	// The block's parts, or nil in a block of one allocation.
	parts: Maybe(Free_List_Allocator), // Owned.
}

@(private = "file")
Heap_Type :: struct {
	// A nil heap marks a place that the next block takes.
	blocks:                [dynamic]Heap_Block, // Owned.
	location:              Memory_Location,
	category:              Heap_Category,
	properties:            d3d12.HEAP_PROPERTIES,
	// How many blocks hold many allocations.
	active_general_blocks: int,
}

// The heaps of a D3D12 device, by memory type. Not thread-safe.
D3d12_Allocator :: struct {
	device:           ^d3d12.IDevice, // Owned: one reference.
	memory_types:     []Heap_Type, // Owned.
	allocation_sizes: Allocation_Sizes,
	allocator:        runtime.Allocator,
}

// An allocator without heaps, which holds `device`. Returns memory from
// `allocator`; free it with `d3d12_allocator_destroy`. `code` is the driver's
// failure where `err` is `.Internal`.
@(require_results)
d3d12_allocator_make :: proc(
	device: ^d3d12.IDevice,
	allocation_sizes: Allocation_Sizes,
	allocator := context.allocator,
) -> (
	self: D3d12_Allocator,
	code: d3d12.HRESULT,
	err: Error,
) {
	options: d3d12.FEATURE_DATA_OPTIONS
	code = device->CheckFeatureSupport(.OPTIONS, &options, size_of(options))
	if code < 0 {
		return {}, code, .Internal
	}
	locations := [3]Memory_Location{.Gpu_Only, .Cpu_To_Gpu, .Gpu_To_Cpu}
	properties := [3]d3d12.HEAP_PROPERTIES {
		{Type = .DEFAULT},
		{Type = .CUSTOM, CPUPageProperty = .WRITE_COMBINE, MemoryPoolPreference = .L0},
		{Type = .CUSTOM, CPUPageProperty = .WRITE_BACK, MemoryPoolPreference = .L0},
	}
	tier_1 := [3]Heap_Category{.Buffer, .Rtv_Dsv_Texture, .Other_Texture}
	tier_2 := [1]Heap_Category{.All}
	categories := tier_1[:] if options.ResourceHeapTier == ._1 else tier_2[:]

	device->AddRef()
	self = {
		device           = device,
		memory_types     = make([]Heap_Type, len(locations) * len(categories), allocator),
		allocation_sizes = allocation_sizes,
		allocator        = allocator,
	}
	for location, i in locations {
		for category, j in categories {
			self.memory_types[i * len(categories) + j] = {
				blocks     = make([dynamic]Heap_Block, allocator),
				location   = location,
				category   = category,
				properties = properties[i],
			}
		}
	}
	return self, 0, .None
}

// Frees every heap, and logs the allocations left in them, whose resources are
// invalid afterwards.
d3d12_allocator_destroy :: proc(self: ^D3d12_Allocator) {
	for &type, type_index in self.memory_types {
		for &block, block_index in type.blocks {
			if block.heap == nil {
				continue
			}
			if parts, ok := &block.parts.?; ok {
				free_list_allocator_report_memory_leaks(parts, type_index, block_index)
			} else {
				support.log_event(
					.Warn,
					LOG_TARGET,
					"leak detected",
					{"memory_type", i64(type_index)},
					{"memory_block", i64(block_index)},
					{"size", block.size},
				)
			}
			heap_block_destroy(&block)
		}
		delete(type.blocks)
	}
	delete(self.memory_types, self.allocator)
	if self.device != nil {
		self.device->Release()
	}
	self^ = {}
}

// Makes the resource of `desc`: placed in one of the allocator's heaps, or
// committed. Free it with `d3d12_allocator_free_resource`. `code` is the driver's
// failure where there is one.
@(require_results)
d3d12_allocator_create_resource :: proc(
	self: ^D3d12_Allocator,
	desc: D3d12_Resource_Create_Desc,
) -> (
	resource: D3d12_Resource,
	code: d3d12.HRESULT,
	err: Error,
) {
	if committed, is_committed := desc.committed.?; is_committed {
		code = self.device->CreateCommittedResource(
			&committed.heap_properties,
			committed.heap_flags,
			desc.desc,
			desc.initial_state,
			nil,
			d3d12.IResource_UUID,
			(^rawptr)(&resource.resource),
		)
		if code < 0 {
			return {}, code, .Internal
		}
		return resource, 0, .None
	}

	info: d3d12.RESOURCE_ALLOCATION_INFO
	self.device->GetResourceAllocationInfo(&info, 0, 1, desc.desc)
	resource, code, err = d3d12_allocator_allocate(self, desc, info)
	if err != .None {
		return {}, code, err
	}
	block := &self.memory_types[resource.memory_type_index].blocks[resource.memory_block_index]
	code = self.device->CreatePlacedResource(
		block.heap,
		resource.offset,
		desc.desc,
		desc.initial_state,
		nil,
		d3d12.IResource_UUID,
		(^rawptr)(&resource.resource),
	)
	if code < 0 {
		resource.resource = nil
		_ = d3d12_allocator_free_resource(self, &resource)
		return {}, code, .Internal
	}
	return resource, 0, .None
}

// Releases the resource, then frees its memory, and leaves the zero value. A heap
// that is empty then goes too, but for the last one of its type that holds many
// allocations. Does nothing for the zero value, and fails with `.Internal` for a
// resource of another allocator.
d3d12_allocator_free_resource :: proc(self: ^D3d12_Allocator, resource: ^D3d12_Resource) -> Error {
	freed := resource^
	resource^ = {}
	if freed.resource != nil {
		freed.resource->Release()
	}
	if freed.chunk_id == 0 {
		return .None
	}
	if freed.memory_type_index >= len(self.memory_types) {
		return .Internal
	}
	type := &self.memory_types[freed.memory_type_index]
	if freed.memory_block_index >= len(type.blocks) {
		return .Internal
	}
	block := &type.blocks[freed.memory_block_index]
	if block.heap == nil {
		return .Internal
	}
	if parts, ok := &block.parts.?; ok {
		free_list_allocator_free(parts, freed.chunk_id) or_return
		if parts.allocated != 0 || type.active_general_blocks == 1 {
			return .None
		}
		type.active_general_blocks -= 1
	}
	heap_block_destroy(block)
	return .None
}

// The bytes of all heaps, whether allocated or free.
@(require_results)
d3d12_allocator_capacity :: proc(self: ^D3d12_Allocator) -> u64 {
	total: u64
	for type in self.memory_types {
		for block in type.blocks {
			total += block.size
		}
	}
	return total
}

// Memory for the resource of `desc`, which isn't made yet: a part of a heap, or a
// heap of its own when it is larger than the type's next one.
@(private = "file")
d3d12_allocator_allocate :: proc(
	self: ^D3d12_Allocator,
	desc: D3d12_Resource_Create_Desc,
	info: d3d12.RESOURCE_ALLOCATION_INFO,
) -> (
	allocation: D3d12_Resource,
	code: d3d12.HRESULT,
	err: Error,
) {
	size, alignment := info.SizeInBytes, info.Alignment
	if size == 0 || alignment == 0 || alignment & (alignment - 1) != 0 {
		return {}, 0, .Invalid_Allocation_Create_Desc
	}
	category := CATEGORY_HEAPS[d3d12_resource_category(desc.desc)]
	type_index := -1
	for type, i in self.memory_types {
		if (desc.location == .Unknown || desc.location == type.location) &&
		   (type.category == .All || type.category == category) {
			type_index = i
			break
		}
	}
	if type_index < 0 {
		return {}, 0, .No_Compatible_Memory_Type_Found
	}
	type := &self.memory_types[type_index]
	allocation = {
		size              = size,
		memory_type_index = type_index,
	}

	block_size := allocation_sizes_get_memblock_size(
		self.allocation_sizes,
		type.properties.Type != .DEFAULT,
		type.active_general_blocks,
	)
	if size > block_size {
		block: Heap_Block
		block, code = heap_block_make(self, type, size) or_return
		allocation.chunk_id = 1
		allocation.memory_block_index = heap_type_place(type, block)
		return allocation, 0, .None
	}

	allocate_part :: proc(
		parts: ^Free_List_Allocator,
		size, alignment: u64,
		name: string,
	) -> (
		offset: u64,
		chunk_id: Chunk_ID,
		err: Error,
	) {
		return free_list_allocator_allocate(parts, size, alignment, .Linear, 1, name)
	}
	#reverse for &block, block_index in type.blocks {
		parts := (&block.parts.?) or_continue
		offset, chunk_id, part_err := allocate_part(parts, size, alignment, desc.name)
		if part_err == .Out_Of_Memory {
			continue
		}
		allocation.offset, allocation.chunk_id = offset, chunk_id
		allocation.memory_block_index = block_index
		return allocation, 0, part_err
	}

	block: Heap_Block
	block, code = heap_block_make(self, type, block_size) or_return
	block.parts = free_list_allocator_make(block_size, self.allocator)
	block_index := heap_type_place(type, block)
	type.active_general_blocks += 1
	parts, _ := &type.blocks[block_index].parts.?
	offset, chunk_id, part_err := allocate_part(parts, size, alignment, desc.name)
	if part_err != .None {
		return {}, 0, .Internal // an empty heap has room for what isn't larger
	}
	allocation.offset, allocation.chunk_id = offset, chunk_id
	allocation.memory_block_index = block_index
	return allocation, 0, .None
}

// Puts `block` where a block was freed, or at the end, and returns its index.
@(private = "file")
heap_type_place :: proc(type: ^Heap_Type, block: Heap_Block) -> (index: int) {
	for &place, i in type.blocks {
		if place.heap == nil {
			place = block
			return i
		}
	}
	append(&type.blocks, block)
	return len(type.blocks) - 1
}

// A heap of `size` bytes without parts. Free it with `heap_block_destroy`.
@(private = "file")
heap_block_make :: proc(
	self: ^D3d12_Allocator,
	type: ^Heap_Type,
	size: u64,
) -> (
	block: Heap_Block,
	code: d3d12.HRESULT,
	err: Error,
) {
	E_OUTOFMEMORY :: d3d12.HRESULT(-0x7FF8FFF2) // 0x8007000E
	desc := d3d12.HEAP_DESC {
		SizeInBytes = size,
		Properties  = type.properties,
		// The most that any resource needs, a multisampled texture's.
		Alignment   = d3d12.DEFAULT_MSAA_RESOURCE_PLACEMENT_ALIGNMENT,
		Flags       = HEAP_CATEGORY_FLAGS[type.category],
	}
	block.size = size
	code = self.device->CreateHeap(&desc, d3d12.IHeap_UUID, (^rawptr)(&block.heap))
	switch {
	case code == E_OUTOFMEMORY:
		return {}, code, .Out_Of_Memory
	case code < 0:
		return {}, code, .Internal
	}
	return block, 0, .None
}

// Frees the heap and leaves the zero value.
@(private = "file")
heap_block_destroy :: proc(block: ^Heap_Block) {
	if parts, ok := &block.parts.?; ok {
		free_list_allocator_destroy(parts)
	}
	block.heap->Release()
	block^ = {}
}
