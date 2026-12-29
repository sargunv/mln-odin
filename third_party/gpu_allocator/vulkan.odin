package mln_third_party_gpu_allocator

import "base:runtime"
import "mln:support"
import vk "vendor:vulkan"

// The device's functions that an allocator calls.
Vulkan_Functions :: struct {
	AllocateMemory: vk.ProcAllocateMemory,
	FreeMemory:     vk.ProcFreeMemory,
	MapMemory:      vk.ProcMapMemory,
	UnmapMemory:    vk.ProcUnmapMemory,
}

// What an allocator is made with.
Allocator_Create_Desc :: struct {
	device:                   vk.Device,
	functions:                Vulkan_Functions,
	// The GPU's (`vkGetPhysicalDeviceMemoryProperties`).
	memory_properties:        vk.PhysicalDeviceMemoryProperties,
	// The GPU's limit `bufferImageGranularity`.
	buffer_image_granularity: u64,
	allocation_sizes:         Allocation_Sizes,
}

// What memory to allocate.
Allocation_Create_Desc :: struct {
	name:         string, // Borrowed: valid for the call.
	requirements: vk.MemoryRequirements,
	location:     Memory_Location,
	// Whether it is for a buffer or an image with linear tiling.
	linear:       bool,
}

// A part of a block of memory, or all of one. The zero value is no allocation.
// Free it with `allocator_free`.
Allocation :: struct {
	chunk_id:           Chunk_ID,
	// The memory object, which other allocations may share: never free it.
	memory:             vk.DeviceMemory,
	// Where the allocation starts in `memory`.
	offset:             u64,
	size:               u64,
	// The allocation's first byte, or nil where the CPU doesn't reach it.
	mapped_ptr:         rawptr,
	memory_properties:  vk.MemoryPropertyFlags,
	memory_block_index: int,
	memory_type_index:  int,
}

// One of a memory type's blocks.
@(private = "file")
Memory_Block :: struct {
	memory:     vk.DeviceMemory, // Owned.
	size:       u64,
	mapped_ptr: rawptr, // nil where the CPU doesn't reach the memory
	// The block's parts, or nil in a block of one allocation.
	parts:      Maybe(Free_List_Allocator), // Owned.
}

@(private = "file")
Memory_Type :: struct {
	// Memory of zero marks a place that the next block takes.
	blocks:                [dynamic]Memory_Block, // Owned.
	properties:            vk.MemoryPropertyFlags,
	heap_size:             u64,
	// How many blocks hold many allocations.
	active_general_blocks: int,
}

// The blocks of a device's memory, by memory type. Not thread-safe.
Allocator :: struct {
	device:                   vk.Device, // Borrowed: valid until the allocator is destroyed.
	functions:                Vulkan_Functions,
	memory_types:             []Memory_Type, // Owned.
	buffer_image_granularity: u64,
	allocation_sizes:         Allocation_Sizes,
	allocator:                runtime.Allocator,
}

// An allocator without blocks. Returns memory from `allocator`; free it with
// `allocator_destroy`, before the device.
@(require_results)
allocator_make :: proc(desc: Allocator_Create_Desc, allocator := context.allocator) -> Allocator {
	properties := desc.memory_properties
	types := make([]Memory_Type, int(properties.memoryTypeCount), allocator)
	for &type, i in types {
		type = {
			blocks     = make([dynamic]Memory_Block, allocator),
			properties = properties.memoryTypes[i].propertyFlags,
			heap_size  = u64(properties.memoryHeaps[properties.memoryTypes[i].heapIndex].size),
		}
	}
	return {
		device = desc.device,
		functions = desc.functions,
		memory_types = types,
		buffer_image_granularity = max(desc.buffer_image_granularity, 1),
		allocation_sizes = desc.allocation_sizes,
		allocator = allocator,
	}
}

// Frees every block, and logs the allocations left in them, which are invalid
// afterwards.
allocator_destroy :: proc(self: ^Allocator) {
	for &type, type_index in self.memory_types {
		for &block, block_index in type.blocks {
			if block.memory == 0 {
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
			memory_block_destroy(self, &block)
		}
		delete(type.blocks)
	}
	delete(self.memory_types, self.allocator)
	self^ = {}
}

// Allocates memory of `desc.location` that meets `desc.requirements`: a part of a
// block, or a block of its own when it is larger than the type's next block.
// Memory that the CPU writes comes from the GPU's own memory where the CPU
// reaches it and it has room, and from the CPU's otherwise.
//
// Free it with `allocator_free`.
@(require_results)
allocator_allocate :: proc(self: ^Allocator, desc: Allocation_Create_Desc) -> (allocation: Allocation, err: Error) {
	size, alignment := u64(desc.requirements.size), u64(desc.requirements.alignment)
	if size == 0 || alignment == 0 || alignment & (alignment - 1) != 0 {
		return {}, .Invalid_Allocation_Create_Desc
	}

	preferred, required: vk.MemoryPropertyFlags
	switch desc.location {
	case .Unknown:
	case .Gpu_Only:
		preferred, required = {.DEVICE_LOCAL}, {.DEVICE_LOCAL}
	case .Cpu_To_Gpu:
		preferred = {.HOST_VISIBLE, .HOST_COHERENT, .DEVICE_LOCAL}
		required = {.HOST_VISIBLE, .HOST_COHERENT}
	case .Gpu_To_Cpu:
		preferred = {.HOST_VISIBLE, .HOST_COHERENT, .HOST_CACHED}
		required = {.HOST_VISIBLE, .HOST_COHERENT}
	}
	index, found := allocator_find_memory_type(self, desc.requirements, preferred)
	if !found {
		index, found = allocator_find_memory_type(self, desc.requirements, required)
	}
	if !found {
		return {}, .No_Compatible_Memory_Type_Found
	}

	// A block larger than its heap would be a validation warning.
	if size > self.memory_types[index].heap_size {
		err = .Out_Of_Memory
	} else {
		allocation, err = memory_type_allocate(self, index, desc)
	}
	if err != .None && desc.location == .Cpu_To_Gpu {
		index, found = allocator_find_memory_type(self, desc.requirements, required)
		if !found {
			return {}, .No_Compatible_Memory_Type_Found
		}
		return memory_type_allocate(self, index, desc)
	}
	return
}

// Frees `allocation` and leaves the zero value. A block that is empty then goes
// too, but for the last one of its type that holds many allocations. Does nothing
// for the zero value, and fails with `.Internal` for an allocation of another
// allocator.
allocator_free :: proc(self: ^Allocator, allocation: ^Allocation) -> Error {
	freed := allocation^
	allocation^ = {}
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
	if block.memory != freed.memory {
		return .Internal
	}
	if parts, ok := &block.parts.?; ok {
		free_list_allocator_free(parts, freed.chunk_id) or_return
		if parts.allocated != 0 || type.active_general_blocks == 1 {
			return .None
		}
		type.active_general_blocks -= 1
	}
	memory_block_destroy(self, block)
	return .None
}

// The bytes of all blocks, whether allocated or free.
@(require_results)
allocator_capacity :: proc(self: ^Allocator) -> u64 {
	total: u64
	for type in self.memory_types {
		for block in type.blocks {
			total += block.size
		}
	}
	return total
}

// The first memory type that `requirements` allow and that has `flags`.
@(private = "file")
allocator_find_memory_type :: proc(
	self: ^Allocator,
	requirements: vk.MemoryRequirements,
	flags: vk.MemoryPropertyFlags,
) -> (
	index: int,
	ok: bool,
) {
	for type, i in self.memory_types {
		if requirements.memoryTypeBits & (1 << uint(i)) != 0 && flags <= type.properties {
			return i, true
		}
	}
	return 0, false
}

@(private = "file")
memory_type_allocate :: proc(
	self: ^Allocator,
	type_index: int,
	desc: Allocation_Create_Desc,
) -> (
	allocation: Allocation,
	err: Error,
) {
	type := &self.memory_types[type_index]
	size := u64(desc.requirements.size)
	block_size := allocation_sizes_get_memblock_size(
		self.allocation_sizes,
		.HOST_VISIBLE in type.properties,
		type.active_general_blocks,
	)

	if size > block_size {
		block := memory_block_make(self, type_index, size) or_return
		return {
				chunk_id = 1,
				memory = block.memory,
				size = size,
				mapped_ptr = block.mapped_ptr,
				memory_properties = type.properties,
				memory_block_index = memory_type_place(type, block),
				memory_type_index = type_index,
			},
			.None
	}

	#reverse for &block, block_index in type.blocks {
		parts := (&block.parts.?) or_continue
		allocated, part_err := memory_block_allocate(self, parts, desc)
		if part_err == .Out_Of_Memory {
			continue
		}
		return memory_block_part(self, type_index, block_index, allocated), part_err
	}

	block := memory_block_make(self, type_index, block_size) or_return
	block.parts = free_list_allocator_make(block_size, self.allocator)
	block_index := memory_type_place(type, block)
	type.active_general_blocks += 1
	parts, _ := &type.blocks[block_index].parts.?
	allocated, part_err := memory_block_allocate(self, parts, desc)
	if part_err != .None {
		return {}, .Internal // an empty block has room for what isn't larger
	}
	return memory_block_part(self, type_index, block_index, allocated), .None
}

// Puts `block` where a block was freed, or at the end, and returns its index.
@(private = "file")
memory_type_place :: proc(type: ^Memory_Type, block: Memory_Block) -> (index: int) {
	for &place, i in type.blocks {
		if place.memory == 0 {
			place = block
			return i
		}
	}
	append(&type.blocks, block)
	return len(type.blocks) - 1
}

// A part of a block, before its allocation is made of it.
@(private = "file")
Memory_Part :: struct {
	chunk_id: Chunk_ID,
	offset:   u64,
	size:     u64,
}

@(private = "file")
memory_block_allocate :: proc(
	self: ^Allocator,
	parts: ^Free_List_Allocator,
	desc: Allocation_Create_Desc,
) -> (
	part: Memory_Part,
	err: Error,
) {
	size := u64(desc.requirements.size)
	offset, chunk_id := free_list_allocator_allocate(
		parts,
		size,
		u64(desc.requirements.alignment),
		.Linear if desc.linear else .Non_Linear,
		self.buffer_image_granularity,
		desc.name,
	) or_return
	return {chunk_id = chunk_id, offset = offset, size = size}, .None
}

// The allocation of `part` of a block.
@(private = "file")
memory_block_part :: proc(self: ^Allocator, type_index, block_index: int, part: Memory_Part) -> Allocation {
	if part.chunk_id == 0 {
		return {}
	}
	type := &self.memory_types[type_index]
	block := &type.blocks[block_index]
	allocation := Allocation {
		chunk_id           = part.chunk_id,
		memory             = block.memory,
		offset             = part.offset,
		size               = part.size,
		memory_properties  = type.properties,
		memory_block_index = block_index,
		memory_type_index  = type_index,
	}
	if block.mapped_ptr != nil {
		allocation.mapped_ptr = ([^]u8)(block.mapped_ptr)[part.offset:]
	}
	return allocation
}

// A block of `size` bytes without parts, mapped where the CPU reaches the memory.
// Free it with `memory_block_destroy`.
@(private = "file")
memory_block_make :: proc(self: ^Allocator, type_index: int, size: u64) -> (block: Memory_Block, err: Error) {
	info := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		allocationSize  = vk.DeviceSize(size),
		memoryTypeIndex = u32(type_index),
	}
	block.size = size
	#partial switch self.functions.AllocateMemory(self.device, &info, nil, &block.memory) {
	case .SUCCESS:
	case .ERROR_OUT_OF_DEVICE_MEMORY:
		return {}, .Out_Of_Memory
	case:
		return {}, .Internal
	}
	if .HOST_VISIBLE in self.memory_types[type_index].properties {
		mapped := self.functions.MapMemory(
			self.device,
			block.memory,
			0,
			vk.DeviceSize(vk.WHOLE_SIZE),
			{},
			&block.mapped_ptr,
		)
		if mapped != .SUCCESS || block.mapped_ptr == nil {
			self.functions.FreeMemory(self.device, block.memory, nil)
			return {}, .Failed_To_Map
		}
	}
	return block, .None
}

// Frees the memory and leaves the zero value.
@(private = "file")
memory_block_destroy :: proc(self: ^Allocator, block: ^Memory_Block) {
	if parts, ok := &block.parts.?; ok {
		free_list_allocator_destroy(parts)
	}
	if block.mapped_ptr != nil {
		self.functions.UnmapMemory(self.device, block.memory)
	}
	self.functions.FreeMemory(self.device, block.memory, nil)
	block^ = {}
}
