package mln_backends_vulkan

import "base:runtime"
import vk "vendor:vulkan"

// Vulkan's functions, looked up at run time: those of the loader, of an
// instance and of a device, and those of each extension that renderers use.
//
// A process can have the library's instance and hosts' ones, and devices of
// several GPUs, whose functions differ, so each keeps a table of its own rather
// than the one table of vendor:vulkan. A field is the function `vk<field>`; nil
// is one that the implementation lacks. A table of an instance or a device holds
// every core function that this package calls, and only an extension's table says
// whether it may be called.

// The functions that need no instance.
Vulkan_Entry :: struct {
	GetInstanceProcAddr:                  vk.ProcGetInstanceProcAddr,
	CreateInstance:                       vk.ProcCreateInstance,
	EnumerateInstanceExtensionProperties: vk.ProcEnumerateInstanceExtensionProperties,
	EnumerateInstanceLayerProperties:     vk.ProcEnumerateInstanceLayerProperties,
	// nil on a loader of Vulkan 1.0.
	EnumerateInstanceVersion:             vk.ProcEnumerateInstanceVersion,
}

// An instance and its core functions, up to Vulkan 1.1's.
Vulkan_Instance :: struct {
	handle:                                       vk.Instance,
	CreateDevice:                                 vk.ProcCreateDevice,
	DestroyInstance:                              vk.ProcDestroyInstance,
	EnumerateDeviceExtensionProperties:           vk.ProcEnumerateDeviceExtensionProperties,
	EnumeratePhysicalDevices:                     vk.ProcEnumeratePhysicalDevices,
	GetDeviceProcAddr:                            vk.ProcGetDeviceProcAddr,
	GetPhysicalDeviceExternalSemaphoreProperties: vk.ProcGetPhysicalDeviceExternalSemaphoreProperties,
	GetPhysicalDeviceFeatures:                    vk.ProcGetPhysicalDeviceFeatures,
	GetPhysicalDeviceFeatures2:                   vk.ProcGetPhysicalDeviceFeatures2,
	GetPhysicalDeviceFormatProperties:            vk.ProcGetPhysicalDeviceFormatProperties,
	GetPhysicalDeviceFormatProperties2:           vk.ProcGetPhysicalDeviceFormatProperties2,
	GetPhysicalDeviceImageFormatProperties2:      vk.ProcGetPhysicalDeviceImageFormatProperties2,
	GetPhysicalDeviceMemoryProperties:            vk.ProcGetPhysicalDeviceMemoryProperties,
	GetPhysicalDeviceProperties:                  vk.ProcGetPhysicalDeviceProperties,
	GetPhysicalDeviceProperties2:                 vk.ProcGetPhysicalDeviceProperties2,
	GetPhysicalDeviceQueueFamilyProperties:       vk.ProcGetPhysicalDeviceQueueFamilyProperties,
}

// A device and its core functions, up to Vulkan 1.2's.
Vulkan_Device :: struct {
	handle:                       vk.Device,
	AllocateCommandBuffers:       vk.ProcAllocateCommandBuffers,
	AllocateDescriptorSets:       vk.ProcAllocateDescriptorSets,
	AllocateMemory:               vk.ProcAllocateMemory,
	BeginCommandBuffer:           vk.ProcBeginCommandBuffer,
	BindBufferMemory:             vk.ProcBindBufferMemory,
	BindImageMemory:              vk.ProcBindImageMemory,
	CmdBeginRenderPass:           vk.ProcCmdBeginRenderPass,
	CmdBindDescriptorSets:        vk.ProcCmdBindDescriptorSets,
	CmdBindIndexBuffer:           vk.ProcCmdBindIndexBuffer,
	CmdBindPipeline:              vk.ProcCmdBindPipeline,
	CmdBindVertexBuffers:         vk.ProcCmdBindVertexBuffers,
	CmdBlitImage:                 vk.ProcCmdBlitImage,
	CmdClearAttachments:          vk.ProcCmdClearAttachments,
	CmdCopyBuffer:                vk.ProcCmdCopyBuffer,
	CmdCopyBufferToImage:         vk.ProcCmdCopyBufferToImage,
	CmdCopyImage:                 vk.ProcCmdCopyImage,
	CmdCopyImageToBuffer:         vk.ProcCmdCopyImageToBuffer,
	CmdDraw:                      vk.ProcCmdDraw,
	CmdDrawIndexed:               vk.ProcCmdDrawIndexed,
	CmdEndRenderPass:             vk.ProcCmdEndRenderPass,
	CmdPipelineBarrier:           vk.ProcCmdPipelineBarrier,
	CmdPushConstants:             vk.ProcCmdPushConstants,
	CmdResetQueryPool:            vk.ProcCmdResetQueryPool,
	CmdSetBlendConstants:         vk.ProcCmdSetBlendConstants,
	CmdSetLineWidth:              vk.ProcCmdSetLineWidth,
	CmdSetScissor:                vk.ProcCmdSetScissor,
	CmdSetStencilReference:       vk.ProcCmdSetStencilReference,
	CmdSetViewport:               vk.ProcCmdSetViewport,
	CmdUpdateBuffer:              vk.ProcCmdUpdateBuffer,
	CmdWriteTimestamp:            vk.ProcCmdWriteTimestamp,
	CreateBuffer:                 vk.ProcCreateBuffer,
	CreateCommandPool:            vk.ProcCreateCommandPool,
	CreateDescriptorPool:         vk.ProcCreateDescriptorPool,
	CreateDescriptorSetLayout:    vk.ProcCreateDescriptorSetLayout,
	CreateFence:                  vk.ProcCreateFence,
	CreateFramebuffer:            vk.ProcCreateFramebuffer,
	CreateGraphicsPipelines:      vk.ProcCreateGraphicsPipelines,
	CreateImage:                  vk.ProcCreateImage,
	CreateImageView:              vk.ProcCreateImageView,
	CreatePipelineCache:          vk.ProcCreatePipelineCache,
	CreatePipelineLayout:         vk.ProcCreatePipelineLayout,
	CreateQueryPool:              vk.ProcCreateQueryPool,
	CreateRenderPass:             vk.ProcCreateRenderPass,
	CreateSampler:                vk.ProcCreateSampler,
	CreateSemaphore:              vk.ProcCreateSemaphore,
	CreateShaderModule:           vk.ProcCreateShaderModule,
	DestroyBuffer:                vk.ProcDestroyBuffer,
	DestroyCommandPool:           vk.ProcDestroyCommandPool,
	DestroyDescriptorPool:        vk.ProcDestroyDescriptorPool,
	DestroyDescriptorSetLayout:   vk.ProcDestroyDescriptorSetLayout,
	DestroyDevice:                vk.ProcDestroyDevice,
	DestroyFence:                 vk.ProcDestroyFence,
	DestroyFramebuffer:           vk.ProcDestroyFramebuffer,
	DestroyImage:                 vk.ProcDestroyImage,
	DestroyImageView:             vk.ProcDestroyImageView,
	DestroyPipeline:              vk.ProcDestroyPipeline,
	DestroyPipelineCache:         vk.ProcDestroyPipelineCache,
	DestroyPipelineLayout:        vk.ProcDestroyPipelineLayout,
	DestroyQueryPool:             vk.ProcDestroyQueryPool,
	DestroyRenderPass:            vk.ProcDestroyRenderPass,
	DestroySampler:               vk.ProcDestroySampler,
	DestroySemaphore:             vk.ProcDestroySemaphore,
	DestroyShaderModule:          vk.ProcDestroyShaderModule,
	DeviceWaitIdle:               vk.ProcDeviceWaitIdle,
	EndCommandBuffer:             vk.ProcEndCommandBuffer,
	FlushMappedMemoryRanges:      vk.ProcFlushMappedMemoryRanges,
	FreeCommandBuffers:           vk.ProcFreeCommandBuffers,
	FreeDescriptorSets:           vk.ProcFreeDescriptorSets,
	FreeMemory:                   vk.ProcFreeMemory,
	GetBufferMemoryRequirements:  vk.ProcGetBufferMemoryRequirements,
	GetDeviceQueue:               vk.ProcGetDeviceQueue,
	GetFenceStatus:               vk.ProcGetFenceStatus,
	GetImageMemoryRequirements:   vk.ProcGetImageMemoryRequirements,
	GetImageMemoryRequirements2:  vk.ProcGetImageMemoryRequirements2,
	GetImageSubresourceLayout:    vk.ProcGetImageSubresourceLayout,
	GetPipelineCacheData:         vk.ProcGetPipelineCacheData,
	GetQueryPoolResults:          vk.ProcGetQueryPoolResults,
	GetSemaphoreCounterValue:     vk.ProcGetSemaphoreCounterValue,
	InvalidateMappedMemoryRanges: vk.ProcInvalidateMappedMemoryRanges,
	MapMemory:                    vk.ProcMapMemory,
	QueueSubmit:                  vk.ProcQueueSubmit,
	QueueWaitIdle:                vk.ProcQueueWaitIdle,
	ResetCommandBuffer:           vk.ProcResetCommandBuffer,
	ResetCommandPool:             vk.ProcResetCommandPool,
	ResetDescriptorPool:          vk.ProcResetDescriptorPool,
	ResetFences:                  vk.ProcResetFences,
	SignalSemaphore:              vk.ProcSignalSemaphore,
	UnmapMemory:                  vk.ProcUnmapMemory,
	UpdateDescriptorSets:         vk.ProcUpdateDescriptorSets,
	WaitForFences:                vk.ProcWaitForFences,
	WaitSemaphores:               vk.ProcWaitSemaphores,
}

// `VK_EXT_debug_utils`: the instance's functions.
@(private)
Debug_Utils_Instance :: struct {
	CreateDebugUtilsMessengerEXT:  vk.ProcCreateDebugUtilsMessengerEXT,
	DestroyDebugUtilsMessengerEXT: vk.ProcDestroyDebugUtilsMessengerEXT,
}

// `VK_EXT_debug_utils`: the device's functions.
@(private)
Debug_Utils_Device :: struct {
	CmdBeginDebugUtilsLabelEXT: vk.ProcCmdBeginDebugUtilsLabelEXT,
	CmdEndDebugUtilsLabelEXT:   vk.ProcCmdEndDebugUtilsLabelEXT,
	SetDebugUtilsObjectNameEXT: vk.ProcSetDebugUtilsObjectNameEXT,
}

// `VK_KHR_surface`.
@(private)
Surface_Instance :: struct {
	DestroySurfaceKHR:                       vk.ProcDestroySurfaceKHR,
	GetPhysicalDeviceSurfaceCapabilitiesKHR: vk.ProcGetPhysicalDeviceSurfaceCapabilitiesKHR,
	GetPhysicalDeviceSurfaceFormatsKHR:      vk.ProcGetPhysicalDeviceSurfaceFormatsKHR,
	GetPhysicalDeviceSurfacePresentModesKHR: vk.ProcGetPhysicalDeviceSurfacePresentModesKHR,
	GetPhysicalDeviceSurfaceSupportKHR:      vk.ProcGetPhysicalDeviceSurfaceSupportKHR,
}

// `VK_KHR_swapchain`.
@(private)
Swapchain_Device :: struct {
	AcquireNextImageKHR:   vk.ProcAcquireNextImageKHR,
	CreateSwapchainKHR:    vk.ProcCreateSwapchainKHR,
	DestroySwapchainKHR:   vk.ProcDestroySwapchainKHR,
	GetSwapchainImagesKHR: vk.ProcGetSwapchainImagesKHR,
	QueuePresentKHR:       vk.ProcQueuePresentKHR,
}

// `VK_KHR_external_semaphore_fd`.
@(private)
Semaphore_Fd_Device :: struct {
	GetSemaphoreFdKHR:    vk.ProcGetSemaphoreFdKHR,
	ImportSemaphoreFdKHR: vk.ProcImportSemaphoreFdKHR,
}

// `VK_KHR_external_memory_fd`.
@(private)
Memory_Fd_Device :: struct {
	GetMemoryFdKHR:           vk.ProcGetMemoryFdKHR,
	GetMemoryFdPropertiesKHR: vk.ProcGetMemoryFdPropertiesKHR,
}

// `VK_EXT_image_drm_format_modifier`.
@(private)
Drm_Format_Modifier_Device :: struct {
	GetImageDrmFormatModifierPropertiesEXT: vk.ProcGetImageDrmFormatModifierPropertiesEXT,
}

// `VK_ANDROID_external_memory_android_hardware_buffer`.
@(private)
Android_Hardware_Buffer_Device :: struct {
	GetAndroidHardwareBufferPropertiesANDROID: vk.ProcGetAndroidHardwareBufferPropertiesANDROID,
}

// `VK_KHR_external_memory_win32`.
@(private)
Memory_Win32_Device :: struct {
	GetMemoryWin32HandlePropertiesKHR: vk.ProcGetMemoryWin32HandlePropertiesKHR,
}

// `VK_KHR_external_semaphore_win32`.
@(private)
Semaphore_Win32_Device :: struct {
	GetSemaphoreWin32HandleKHR:    vk.ProcGetSemaphoreWin32HandleKHR,
	ImportSemaphoreWin32HandleKHR: vk.ProcImportSemaphoreWin32HandleKHR,
}

// `VK_EXT_metal_objects`.
@(private)
Metal_Objects_Device :: struct {
	ExportMetalObjectsEXT: vk.ProcExportMetalObjectsEXT,
}

// Looks up the functions of `T` for `instance`, or those that need none for a
// null one. `T` is one of the tables above.
@(private)
instance_functions :: proc(
	get_instance_proc_addr: vk.ProcGetInstanceProcAddr,
	instance: vk.Instance,
	$T: typeid,
) -> (
	table: T,
) {
	Source :: struct {
		get:      vk.ProcGetInstanceProcAddr,
		instance: vk.Instance,
	}
	source := Source{get_instance_proc_addr, instance}
	functions_fill(&table, type_info_of(T), &source, proc(source: rawptr, name: cstring) -> vk.ProcVoidFunction {
		source := (^Source)(source)
		return source.get(source.instance, name)
	})
	return
}

// Looks up the functions of `T` for `device`. `T` is one of the tables above.
@(private)
device_functions :: proc(get_device_proc_addr: vk.ProcGetDeviceProcAddr, device: vk.Device, $T: typeid) -> (table: T) {
	Source :: struct {
		get:    vk.ProcGetDeviceProcAddr,
		device: vk.Device,
	}
	source := Source{get_device_proc_addr, device}
	functions_fill(&table, type_info_of(T), &source, proc(source: rawptr, name: cstring) -> vk.ProcVoidFunction {
		source := (^Source)(source)
		return source.get(source.device, name)
	})
	return
}

// The instance `handle` and its functions, whose handle is set too.
@(private)
@(require_results)
vulkan_instance_make :: proc(
	get_instance_proc_addr: vk.ProcGetInstanceProcAddr,
	handle: vk.Instance,
) -> Vulkan_Instance {
	instance := instance_functions(get_instance_proc_addr, handle, Vulkan_Instance)
	instance.handle = handle
	return instance
}

// The device `handle` and its functions, whose handle is set too.
@(private)
@(require_results)
vulkan_device_make :: proc(get_device_proc_addr: vk.ProcGetDeviceProcAddr, handle: vk.Device) -> Vulkan_Device {
	device := device_functions(get_device_proc_addr, handle, Vulkan_Device)
	device.handle = handle
	return device
}

// Sets each field of `table` that is a procedure to what `lookup` finds under
// the field's name.
@(private = "file")
functions_fill :: proc(
	table: rawptr,
	type: ^runtime.Type_Info,
	source: rawptr,
	lookup: proc(source: rawptr, name: cstring) -> vk.ProcVoidFunction,
) {
	fields, is_struct := runtime.type_info_base(type).variant.(^runtime.Type_Info_Struct)
	if !is_struct {
		return
	}
	for i in 0 ..< int(fields.field_count) {
		_ = runtime.type_info_base(fields.types[i]).variant.(^runtime.Type_Info_Procedure) or_continue
		// Longer than any function's name: the longest here has 46 bytes.
		name: [64]u8
		copy(name[:], "vk")
		copy(name[2:len(name) - 1], fields.names[i])
		field := (^vk.ProcVoidFunction)(uintptr(table) + fields.offsets[i])
		field^ = lookup(source, cstring(&name[0]))
	}
}
