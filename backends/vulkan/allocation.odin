package mln_backends_vulkan

import gpu_allocator "mln:third_party/gpu_allocator"
import vk "vendor:vulkan"

// Buffers and images with memory of a renderer's allocator, which keeps the memory
// that the CPU reaches mapped. Their owner destroys each with the device and the
// allocator that made it, once the commands that use it have finished.

// An allocator of `device`'s memory. Returns memory from `allocator`; free it with
// `gpu_allocator.allocator_destroy`, before the device.
@(private)
@(require_results)
memory_allocator_make :: proc(device: ^Device, allocator := context.allocator) -> gpu_allocator.Allocator {
	MB :: 1024 * 1024
	shared := device.shared
	return gpu_allocator.allocator_make(
		{
			device = shared.device.handle,
			functions = {
				AllocateMemory = shared.device.AllocateMemory,
				FreeMemory = shared.device.FreeMemory,
				MapMemory = shared.device.MapMemory,
				UnmapMemory = shared.device.UnmapMemory,
			},
			memory_properties = device_memory_properties(device),
			buffer_image_granularity = u64(shared.properties.limits.bufferImageGranularity),
			allocation_sizes = gpu_allocator.allocation_sizes_make(16 * MB, 256 * MB, 8 * MB, 64 * MB),
		},
		allocator,
	)
}

// A buffer and its memory, which `buffer_allocation_destroy` frees.
@(private)
Buffer_Allocation :: struct {
	buffer:        vk.Buffer, // Owned.
	allocation:    gpu_allocator.Allocation, // Owned.
	// The buffer's memory, or nil if it is in the GPU's.
	mapped_buffer: [^]u8,
}

// A buffer of `size` bytes in the GPU's memory (`.Gpu_Only`) or in mapped memory
// that the CPU writes (`.Cpu_To_Gpu`) or reads (`.Gpu_To_Cpu`). Not `ok` when the
// device refuses, or doesn't map the CPU's memory.
@(private)
@(require_results)
buffer_allocation_make :: proc(
	device: ^Vulkan_Device,
	allocator: ^gpu_allocator.Allocator,
	size: int,
	usage: vk.BufferUsageFlags,
	location: gpu_allocator.Memory_Location,
	name: string,
) -> (
	made: Buffer_Allocation,
	ok: bool,
) {
	info := vk.BufferCreateInfo {
		sType       = .BUFFER_CREATE_INFO,
		size        = vk.DeviceSize(max(size, 1)),
		usage       = usage,
		sharingMode = .EXCLUSIVE,
	}
	if device.CreateBuffer(device.handle, &info, nil, &made.buffer) != .SUCCESS {
		return {}, false
	}
	defer if !ok {
		buffer_allocation_destroy(&made, device, allocator)
	}
	requirements: vk.MemoryRequirements
	device.GetBufferMemoryRequirements(device.handle, made.buffer, &requirements)
	err: gpu_allocator.Error
	made.allocation, err = gpu_allocator.allocator_allocate(
		allocator,
		{name = name, requirements = requirements, location = location, linear = true},
	)
	if err != .None {
		return made, false
	}
	memory, offset := made.allocation.memory, vk.DeviceSize(made.allocation.offset)
	if device.BindBufferMemory(device.handle, made.buffer, memory, offset) != .SUCCESS {
		return made, false
	}
	made.mapped_buffer = ([^]u8)(made.allocation.mapped_ptr)
	return made, made.mapped_buffer != nil || location == .Gpu_Only
}

// Destroys the buffer and frees its memory, which no command that hasn't finished
// uses.
@(private)
buffer_allocation_destroy :: proc(
	self: ^Buffer_Allocation,
	device: ^Vulkan_Device,
	allocator: ^gpu_allocator.Allocator,
) {
	device.DestroyBuffer(device.handle, self.buffer, nil)
	gpu_allocator.allocator_free(allocator, &self.allocation)
	self^ = {}
}

// An image, its memory and its views, which `image_allocation_destroy` frees.
@(private)
Image_Allocation :: struct {
	image:      vk.Image, // Owned.
	allocation: gpu_allocator.Allocation, // Owned.
	image_view: vk.ImageView, // Owned; null without a view.
	// Of an image with mips, a view of level 0, which framebuffers take. Owned; null
	// without mips.
	level_view: vk.ImageView,
}

// An image of `info` in the GPU's memory (`.Gpu_Only`) or in memory the CPU reads
// (`.Gpu_To_Cpu`), without a view. Not `ok` when the device refuses.
@(private)
@(require_results)
image_allocation_make :: proc(
	device: ^Vulkan_Device,
	allocator: ^gpu_allocator.Allocator,
	info: vk.ImageCreateInfo,
	location: gpu_allocator.Memory_Location,
	name: string,
) -> (
	made: Image_Allocation,
	ok: bool,
) {
	info := info
	if device.CreateImage(device.handle, &info, nil, &made.image) != .SUCCESS {
		return {}, false
	}
	defer if !ok {
		image_allocation_destroy(&made, device, allocator)
	}
	requirements: vk.MemoryRequirements
	device.GetImageMemoryRequirements(device.handle, made.image, &requirements)
	err: gpu_allocator.Error
	made.allocation, err = gpu_allocator.allocator_allocate(
		allocator,
		{name = name, requirements = requirements, location = location, linear = info.tiling == .LINEAR},
	)
	if err != .None {
		return made, false
	}
	memory, offset := made.allocation.memory, vk.DeviceSize(made.allocation.offset)
	return made, device.BindImageMemory(device.handle, made.image, memory, offset) == .SUCCESS
}

// Creates the image's view, of its `mip_levels` mip levels of `aspect`, and with
// more than one level, the view of level 0 that framebuffers take.
@(private)
@(require_results)
image_allocation_create_view :: proc(
	self: ^Image_Allocation,
	device: ^Vulkan_Device,
	format: vk.Format,
	aspect: vk.ImageAspectFlags,
	mip_levels: u32,
) -> bool {
	info := vk.ImageViewCreateInfo {
		sType = .IMAGE_VIEW_CREATE_INFO,
		image = self.image,
		viewType = .D2,
		format = format,
		subresourceRange = {aspectMask = aspect, levelCount = mip_levels, layerCount = 1},
	}
	if device.CreateImageView(device.handle, &info, nil, &self.image_view) != .SUCCESS {
		return false
	}
	if mip_levels > 1 {
		info.subresourceRange.levelCount = 1
		return device.CreateImageView(device.handle, &info, nil, &self.level_view) == .SUCCESS
	}
	return true
}

// The view of level 0, which framebuffers take.
@(private)
@(require_results)
image_allocation_level_view :: proc(self: ^Image_Allocation) -> vk.ImageView {
	return self.level_view if self.level_view != 0 else self.image_view
}

// Destroys the views and the image and frees its memory, which no command that
// hasn't finished uses.
@(private)
image_allocation_destroy :: proc(
	self: ^Image_Allocation,
	device: ^Vulkan_Device,
	allocator: ^gpu_allocator.Allocator,
) {
	for view in ([2]vk.ImageView{self.image_view, self.level_view}) {
		if view != 0 {
			device.DestroyImageView(device.handle, view, nil)
		}
	}
	device.DestroyImage(device.handle, self.image, nil)
	gpu_allocator.allocator_free(allocator, &self.allocation)
	self^ = {}
}

// How an image's use changes: from what `src_stage` did to it with `src_access` in
// `old_layout`, to what `dst_stage` does with `dst_access` in `new_layout`.
@(private)
Image_Transition :: struct {
	old_layout: vk.ImageLayout,
	new_layout: vk.ImageLayout,
	src_access: vk.AccessFlags,
	dst_access: vk.AccessFlags,
	src_stage:  vk.PipelineStageFlags,
	dst_stage:  vk.PipelineStageFlags,
}

// Records `transition` of the `range` of `image` into `command_buffer`, which is
// recording outside a render pass.
@(private)
transition_image :: proc(
	device: ^Vulkan_Device,
	command_buffer: vk.CommandBuffer,
	image: vk.Image,
	range: vk.ImageSubresourceRange,
	transition: Image_Transition,
) {
	barrier := vk.ImageMemoryBarrier {
		sType               = .IMAGE_MEMORY_BARRIER,
		image               = image,
		oldLayout           = transition.old_layout,
		newLayout           = transition.new_layout,
		srcAccessMask       = transition.src_access,
		dstAccessMask       = transition.dst_access,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		subresourceRange    = range,
	}
	device.CmdPipelineBarrier(
		command_buffer,
		transition.src_stage,
		transition.dst_stage,
		{},
		0,
		nil,
		0,
		nil,
		1,
		&barrier,
	)
}
