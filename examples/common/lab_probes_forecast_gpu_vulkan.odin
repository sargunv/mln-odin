#+build !js
package mln_examples_common

// The Vulkan compute pipeline and dispatch of the forecast's icon sheet.

import mln_vulkan "mln:backends/vulkan"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// naga's translation of the sheet's WGSL shader, from
// examples/common/src/lab/probes/forecast/sheet.wgsl as examples/common/build.rs
// runs it. To make it again:
//     cargo build -p mln-rs-example-common --features vulkan
// and copy the build's out/forecast_sheet.spv.
@(private = "file", rodata)
sheet_spirv := #load("forecast_sheet.spv", []u32)

@(private = "file")
MAX_SLOTS :: 8

@(private = "file")
COLOR_LEVEL :: vk.ImageSubresourceRange {
	aspectMask = {.COLOR},
	levelCount = 1,
	layerCount = 1,
}

// A sheet's image, which each frame of it holds until the last submission that
// copies it has finished.
@(private = "file")
Sheet_Image :: struct {
	device: mln_vulkan.Device, // Owned.
	image:  vk.Image, // Owned.
	memory: vk.DeviceMemory, // Owned.
	view:   vk.ImageView, // Owned.
}

@(private = "file")
sheet_image_destroy :: proc(self: ^Sheet_Image) {
	device := mln_vulkan.device_vulkan(&self.device)
	device.DestroyImageView(device.handle, self.view, nil)
	device.DestroyImage(device.handle, self.image, nil)
	device.FreeMemory(device.handle, self.memory, nil)
	mln_vulkan.device_destroy(&self.device)
	self^ = {}
}

@(private = "file")
Vulkan_Slot :: struct {
	storage:    ^support.Arc_Erased, // Strong. Holds a `Sheet_Image`.
	image:      vk.Image, // Borrowed: valid while `storage` is held.
	descriptor: vk.DescriptorSet, // The painter's pool's.
	frame:      mln_gfx.Weak_Gpu_Image, // Weak.
}

@(private = "file")
vulkan_slot_destroy :: proc(self: ^Vulkan_Slot) {
	support.arc_release(self.storage)
	support.weak_release(&self.frame)
	self^ = {}
}

// The functions that only a compute pipeline needs.
@(private = "file")
Compute_Functions :: struct {
	create_pipelines: vk.ProcCreateComputePipelines,
	dispatch:         vk.ProcCmdDispatch,
}

// Free it with `vulkan_painter_destroy`. Only its owner uses it; the queue that it
// submits to is the renderer's too, which `mln_vulkan.device_begin_queue` guards.
@(private)
Vulkan_Painter :: struct {
	device:          mln_vulkan.Device, // Owned.
	compute:         Compute_Functions,
	set_layout:      vk.DescriptorSetLayout, // Owned, as each handle below is.
	descriptor_pool: vk.DescriptorPool,
	pipeline_layout: vk.PipelineLayout,
	pipeline:        vk.Pipeline,
	command_pool:    vk.CommandPool,
	command_buffer:  vk.CommandBuffer, // The pool's.
	fence:           vk.Fence,
	fence_pending:   bool,
	slots:           [dynamic]Vulkan_Slot, // Owned, as each slot is.
}

// Waits for the last sheet to be drawn.
@(private)
vulkan_painter_destroy :: proc(self: ^Vulkan_Painter) {
	device := mln_vulkan.device_vulkan(&self.device)
	if self.fence_pending {
		device.WaitForFences(device.handle, 1, &self.fence, true, max(u64))
	}
	device.DestroyFence(device.handle, self.fence, nil)
	device.DestroyCommandPool(device.handle, self.command_pool, nil)
	device.DestroyPipeline(device.handle, self.pipeline, nil)
	device.DestroyPipelineLayout(device.handle, self.pipeline_layout, nil)
	device.DestroyDescriptorPool(device.handle, self.descriptor_pool, nil)
	device.DestroyDescriptorSetLayout(device.handle, self.set_layout, nil)
	support.destroy_list(&self.slots, vulkan_slot_destroy)
	mln_vulkan.device_destroy(&self.device)
	self^ = {}
}

// A painter on `device`, which it takes a handle of; `ok` is false when Vulkan
// refuses to make its objects. Returns memory from `allocator`, which must be
// thread-safe, as the renderer lets go of the painter's images on its own
// thread; free it with `vulkan_painter_destroy`.
@(private, require_results)
vulkan_painter_make :: proc(
	device: ^mln_vulkan.Device,
	allocator := context.allocator,
) -> (
	painter: Vulkan_Painter,
	ok: bool,
) {
	raw := mln_vulkan.device_raw(device)
	painter.device = mln_vulkan.device_clone(device)
	painter.slots = make([dynamic]Vulkan_Slot, allocator)
	defer if !ok {
		vulkan_painter_destroy(&painter)
	}
	painter.compute = {
		create_pipelines = vk.ProcCreateComputePipelines(
			raw.get_device_proc_addr(raw.device, "vkCreateComputePipelines"),
		),
		dispatch         = vk.ProcCmdDispatch(raw.get_device_proc_addr(raw.device, "vkCmdDispatch")),
	}
	if painter.compute.create_pipelines == nil || painter.compute.dispatch == nil {
		return painter, false
	}
	vulkan := mln_vulkan.device_vulkan(device)

	binding := vk.DescriptorSetLayoutBinding {
		binding         = 0,
		descriptorType  = .STORAGE_IMAGE,
		descriptorCount = 1,
		stageFlags      = {.COMPUTE},
	}
	set_layout_info := vk.DescriptorSetLayoutCreateInfo {
		sType        = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = 1,
		pBindings    = &binding,
	}
	if vulkan.CreateDescriptorSetLayout(vulkan.handle, &set_layout_info, nil, &painter.set_layout) != .SUCCESS {
		return painter, false
	}
	pool_size := vk.DescriptorPoolSize {
		type            = .STORAGE_IMAGE,
		descriptorCount = MAX_SLOTS,
	}
	descriptor_pool_info := vk.DescriptorPoolCreateInfo {
		sType         = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets       = MAX_SLOTS,
		poolSizeCount = 1,
		pPoolSizes    = &pool_size,
	}
	if vulkan.CreateDescriptorPool(vulkan.handle, &descriptor_pool_info, nil, &painter.descriptor_pool) != .SUCCESS {
		return painter, false
	}
	push := vk.PushConstantRange {
		stageFlags = {.COMPUTE},
		size       = size_of(f32),
	}
	layout_info := vk.PipelineLayoutCreateInfo {
		sType                  = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount         = 1,
		pSetLayouts            = &painter.set_layout,
		pushConstantRangeCount = 1,
		pPushConstantRanges    = &push,
	}
	if vulkan.CreatePipelineLayout(vulkan.handle, &layout_info, nil, &painter.pipeline_layout) != .SUCCESS {
		return painter, false
	}

	module_info := vk.ShaderModuleCreateInfo {
		sType    = .SHADER_MODULE_CREATE_INFO,
		codeSize = len(sheet_spirv) * size_of(u32),
		pCode    = raw_data(sheet_spirv),
	}
	module: vk.ShaderModule
	if vulkan.CreateShaderModule(vulkan.handle, &module_info, nil, &module) != .SUCCESS {
		return painter, false
	}
	// A pipeline keeps nothing of the module that it was made from.
	defer vulkan.DestroyShaderModule(vulkan.handle, module, nil)
	pipeline_info := vk.ComputePipelineCreateInfo {
		sType = .COMPUTE_PIPELINE_CREATE_INFO,
		stage = {sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.COMPUTE}, module = module, pName = "cs_main"},
		layout = painter.pipeline_layout,
	}
	if painter.compute.create_pipelines(vulkan.handle, 0, 1, &pipeline_info, nil, &painter.pipeline) != .SUCCESS {
		return painter, false
	}

	command_pool_info := vk.CommandPoolCreateInfo {
		sType            = .COMMAND_POOL_CREATE_INFO,
		flags            = {.RESET_COMMAND_BUFFER},
		queueFamilyIndex = raw.queue_family_index,
	}
	if vulkan.CreateCommandPool(vulkan.handle, &command_pool_info, nil, &painter.command_pool) != .SUCCESS {
		return painter, false
	}
	command_buffer_info := vk.CommandBufferAllocateInfo {
		sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool        = painter.command_pool,
		level              = .PRIMARY,
		commandBufferCount = 1,
	}
	if vulkan.AllocateCommandBuffers(vulkan.handle, &command_buffer_info, &painter.command_buffer) != .SUCCESS {
		return painter, false
	}
	fence_info := vk.FenceCreateInfo {
		sType = .FENCE_CREATE_INFO,
	}
	if vulkan.CreateFence(vulkan.handle, &fence_info, nil, &painter.fence) != .SUCCESS {
		return painter, false
	}
	return painter, true
}

@(private, require_results)
vulkan_painter_matches :: proc(self: ^Vulkan_Painter, device: ^mln_vulkan.Device) -> bool {
	return mln_vulkan.device_raw(&self.device).device == mln_vulkan.device_raw(device).device
}

// The sheet drawn for `seconds` into an image that no frame uses any more: a new
// strong reference, from the painter's allocator, freed with
// `mln_gfx.gpu_image_destroy`. `ok` is false while frames use every image, and when
// Vulkan fails.
@(private, require_results)
vulkan_painter_render :: proc(self: ^Vulkan_Painter, seconds: f32) -> (image: ^mln_gfx.Gpu_Image, ok: bool) {
	slot := vulkan_painter_free_slot(self) or_return
	vulkan := mln_vulkan.device_vulkan(&self.device)

	if self.fence_pending {
		if vulkan.WaitForFences(vulkan.handle, 1, &self.fence, true, max(u64)) != .SUCCESS {
			return nil, false
		}
		if vulkan.ResetFences(vulkan.handle, 1, &self.fence) != .SUCCESS {
			return nil, false
		}
		self.fence_pending = false
	}
	commands := self.command_buffer
	if vulkan.ResetCommandBuffer(commands, {}) != .SUCCESS {
		return nil, false
	}
	begin_info := vk.CommandBufferBeginInfo {
		sType = .COMMAND_BUFFER_BEGIN_INFO,
		flags = {.ONE_TIME_SUBMIT},
	}
	if vulkan.BeginCommandBuffer(commands, &begin_info) != .SUCCESS {
		return nil, false
	}
	to_general := vk.ImageMemoryBarrier {
		sType               = .IMAGE_MEMORY_BARRIER,
		oldLayout           = .UNDEFINED,
		newLayout           = .GENERAL,
		dstAccessMask       = {.SHADER_WRITE},
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image               = slot.image,
		subresourceRange    = COLOR_LEVEL,
	}
	vulkan.CmdPipelineBarrier(commands, {.TOP_OF_PIPE}, {.COMPUTE_SHADER}, {}, 0, nil, 0, nil, 1, &to_general)
	vulkan.CmdBindPipeline(commands, .COMPUTE, self.pipeline)
	vulkan.CmdBindDescriptorSets(commands, .COMPUTE, self.pipeline_layout, 0, 1, &slot.descriptor, 0, nil)
	seconds := seconds
	vulkan.CmdPushConstants(commands, self.pipeline_layout, {.COMPUTE}, 0, size_of(seconds), &seconds)
	self.compute.dispatch(commands, SHEET_WIDTH / 8, SHEET_HEIGHT / 8, 1)
	to_source := vk.ImageMemoryBarrier {
		sType               = .IMAGE_MEMORY_BARRIER,
		oldLayout           = .GENERAL,
		newLayout           = .TRANSFER_SRC_OPTIMAL,
		srcAccessMask       = {.SHADER_WRITE},
		dstAccessMask       = {.TRANSFER_READ},
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image               = slot.image,
		subresourceRange    = COLOR_LEVEL,
	}
	vulkan.CmdPipelineBarrier(commands, {.COMPUTE_SHADER}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &to_source)
	if vulkan.EndCommandBuffer(commands) != .SUCCESS {
		return nil, false
	}

	submit := vk.SubmitInfo {
		sType              = .SUBMIT_INFO,
		commandBufferCount = 1,
		pCommandBuffers    = &self.command_buffer,
	}
	queue, result := mln_vulkan.device_begin_queue(&self.device)
	if result == .SUCCESS {
		result = mln_vulkan.device_end_queue(&self.device, vulkan.QueueSubmit(queue, 1, &submit, self.fence))
	}
	if result != .SUCCESS {
		return nil, false
	}
	self.fence_pending = true

	support.arc_retain(slot.storage)
	frame := mln_vulkan.vulkan_image_make(&self.device, slot.image, {SHEET_WIDTH, SHEET_HEIGHT}, slot.storage)
	image = mln_vulkan.vulkan_image_publish(frame, self.slots.allocator)
	support.weak_release(&slot.frame)
	slot.frame = support.arc_downgrade(image)
	return image, true
}

// A slot that no frame uses, a new one if there is none. Borrowed: valid until the
// next call.
@(private = "file", require_results)
vulkan_painter_free_slot :: proc(self: ^Vulkan_Painter) -> (slot: ^Vulkan_Slot, ok: bool) {
	for &used in self.slots {
		if !mln_gfx.weak_gpu_image_is_live(&used.frame) {
			return &used, true
		}
	}
	if len(self.slots) == MAX_SLOTS {
		return nil, false
	}
	vulkan := mln_vulkan.device_vulkan(&self.device)
	sheet := sheet_image_make(&self.device) or_return
	allocate_info := vk.DescriptorSetAllocateInfo {
		sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool     = self.descriptor_pool,
		descriptorSetCount = 1,
		pSetLayouts        = &self.set_layout,
	}
	descriptor: vk.DescriptorSet
	if vulkan.AllocateDescriptorSets(vulkan.handle, &allocate_info, &descriptor) != .SUCCESS {
		sheet_image_destroy(&sheet)
		return nil, false
	}
	image_info := vk.DescriptorImageInfo {
		imageView   = sheet.view,
		imageLayout = .GENERAL,
	}
	write := vk.WriteDescriptorSet {
		sType           = .WRITE_DESCRIPTOR_SET,
		dstSet          = descriptor,
		dstBinding      = 0,
		descriptorCount = 1,
		descriptorType  = .STORAGE_IMAGE,
		pImageInfo      = &image_info,
	}
	vulkan.UpdateDescriptorSets(vulkan.handle, 1, &write, 0, nil)
	allocator := self.slots.allocator
	image := sheet.image
	storage := support.arc_erased_create(support.erased_make(sheet, sheet_image_destroy, allocator), allocator)
	append(&self.slots, Vulkan_Slot{storage = storage, image = image, descriptor = descriptor})
	return &self.slots[len(self.slots) - 1], true
}

// An image to draw the sheet into. Free it with `sheet_image_destroy`.
@(private = "file", require_results)
sheet_image_make :: proc(device: ^mln_vulkan.Device) -> (sheet: Sheet_Image, ok: bool) {
	vulkan := mln_vulkan.device_vulkan(device)
	instance := mln_vulkan.device_vulkan_instance(device)
	sheet.device = mln_vulkan.device_clone(device)
	defer if !ok {
		sheet_image_destroy(&sheet)
	}
	image_info := vk.ImageCreateInfo {
		sType         = .IMAGE_CREATE_INFO,
		imageType     = .D2,
		format        = .R8G8B8A8_UNORM,
		extent        = {SHEET_WIDTH, SHEET_HEIGHT, 1},
		mipLevels     = 1,
		arrayLayers   = 1,
		samples       = {._1},
		tiling        = .OPTIMAL,
		usage         = {.STORAGE, .TRANSFER_SRC},
		sharingMode   = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	if vulkan.CreateImage(vulkan.handle, &image_info, nil, &sheet.image) != .SUCCESS {
		return sheet, false
	}
	requirements: vk.MemoryRequirements
	vulkan.GetImageMemoryRequirements(vulkan.handle, sheet.image, &requirements)
	properties: vk.PhysicalDeviceMemoryProperties
	instance.GetPhysicalDeviceMemoryProperties(mln_vulkan.device_raw(device).physical_device, &properties)
	memory_type := -1
	for i in 0 ..< int(properties.memoryTypeCount) {
		if requirements.memoryTypeBits & (1 << uint(i)) != 0 &&
		   .DEVICE_LOCAL in properties.memoryTypes[i].propertyFlags {
			memory_type = i
			break
		}
	}
	if memory_type < 0 {
		return sheet, false
	}
	allocate_info := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		allocationSize  = requirements.size,
		memoryTypeIndex = u32(memory_type),
	}
	if vulkan.AllocateMemory(vulkan.handle, &allocate_info, nil, &sheet.memory) != .SUCCESS {
		return sheet, false
	}
	if vulkan.BindImageMemory(vulkan.handle, sheet.image, sheet.memory, 0) != .SUCCESS {
		return sheet, false
	}
	view_info := vk.ImageViewCreateInfo {
		sType            = .IMAGE_VIEW_CREATE_INFO,
		image            = sheet.image,
		viewType         = .D2,
		format           = .R8G8B8A8_UNORM,
		subresourceRange = COLOR_LEVEL,
	}
	if vulkan.CreateImageView(vulkan.handle, &view_info, nil, &sheet.view) != .SUCCESS {
		return sheet, false
	}
	return sheet, true
}
