package mln_backends_vulkan

import "core:slice"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// A device on a host's Vulkan objects.

// A host's Vulkan objects, for `device_from_raw`.
Host_Device :: struct {
	// The host's `vkGetInstanceProcAddr`, or nil for the Vulkan loader's.
	get_instance_proc_addr: vk.ProcGetInstanceProcAddr,
	// The host's `vkGetDeviceProcAddr`, or nil to look it up from the instance.
	// Renderers on the device call the device's functions through it.
	get_device_proc_addr:   vk.ProcGetDeviceProcAddr,
	instance:               vk.Instance,
	physical_device:        vk.PhysicalDevice,
	device:                 vk.Device,
	queue_family_index:     u32,
	queue:                  vk.Queue,
	// The host's lock on `queue`, when the host submits to it too, or nil. The device
	// keeps a reference of its own.
	queue_lock:             ^Queue_Lock,
	// The device extensions that the host enabled on `device`. Vulkan has no way to
	// ask a device for them, so renderers export memory and use sync files only
	// through the ones listed here. Borrowed: valid for the call.
	enabled_extensions:     []string,
	// The device features that the host enabled on `device`. Vulkan has no way to ask
	// a device for them either, so renderers use only the ones set here.
	enabled_features:       Enabled_Features,
}

// The host's instance, device and queue, which renderers on the device render on and
// submit to, under the host's queue lock. A renderer uses the features of
// `enabled_features`: `samplerAnisotropy` for anisotropic filtering, `wideLines` for
// lines wider than a pixel, and `timelineSemaphore` for timeline sync. It uses the
// extensions the host enabled on the device: `VK_KHR_swapchain` to present, and those
// of `enabled_extensions` that it lists: `VK_KHR_external_semaphore_fd` for sync
// files, `VK_KHR_external_memory_fd` for opaque file descriptors, that with
// `VK_EXT_external_memory_dma_buf` and `VK_EXT_image_drm_format_modifier` for
// dmabufs, `VK_KHR_external_memory_win32` for DXGI shared textures,
// `VK_KHR_external_semaphore_win32` for D3D12 fences, and
// `VK_ANDROID_external_memory_android_hardware_buffer` with
// `VK_EXT_queue_family_foreign` for Android hardware buffers.
//
// The handles are live and the host's: `device` is a device of `physical_device` of
// `instance`, which `get_instance_proc_addr` looks up the functions of, and `queue` a
// queue of `device` in the family `queue_family_index`. The instance is of Vulkan 1.1
// or later. They outlive the device and its renderers.
//
// Fails with `Error_Kind.Unsupported` without a Vulkan library to look the functions
// up in, with `Error_Kind.Invalid_Argument` for a queue family that the GPU lacks or
// that has no graphics queue, or for an enabled feature that the GPU lacks, and with
// `Error_Kind.Failed` when the device's core functions can't be looked up.
//
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_from_raw :: proc(host: Host_Device, allocator := context.allocator) -> (device: Device, err: mln_gfx.Error) {
	entry: Vulkan_Entry
	if host.get_instance_proc_addr != nil {
		entry = entry_make(host.get_instance_proc_addr)
	} else {
		entry = entry_load() or_return
	}
	instance := vulkan_instance_make(entry.GetInstanceProcAddr, host.instance)
	if host.get_device_proc_addr != nil {
		instance.GetDeviceProcAddr = host.get_device_proc_addr
	}
	if instance.GetDeviceProcAddr == nil {
		return {}, mln_gfx.error_failed("The Vulkan instance has no vkGetDeviceProcAddr")
	}
	vulkan := vulkan_device_make(instance.GetDeviceProcAddr, host.device)
	if vulkan.QueueSubmit == nil || vulkan.CreateImageView == nil {
		return {}, mln_gfx.error_failed("The Vulkan device's functions can't be looked up")
	}
	families := queue_families(&instance, host.physical_device)
	family := host.queue_family_index
	if int(family) >= len(families) || .GRAPHICS not_in families[family].queueFlags {
		return {}, mln_gfx.error_invalid_argumentf("queue family %d of the Vulkan device has no graphics queue", family)
	}
	host_check_features(&instance, host) or_return

	shared := Device_Shared {
		entry = entry,
		instance = instance,
		device = vulkan,
		physical_device = host.physical_device,
		queue_family_index = family,
		queue = host.queue,
		queue_mutex = queue_mutex(host.queue),
		device_extensions = names_clone(host.enabled_extensions, allocator),
		// Of the features the host enabled, those the library's own devices would use
		// on this platform.
		enabled_features = {
			wideLines = WIDE_LINES && host.enabled_features.features.wideLines,
			samplerAnisotropy = host.enabled_features.features.samplerAnisotropy,
		},
	}
	instance.GetPhysicalDeviceProperties(host.physical_device, &shared.properties)
	surface := instance_functions(entry.GetInstanceProcAddr, host.instance, Surface_Instance)
	if surface.GetPhysicalDeviceSurfaceSupportKHR != nil {
		shared.surface = surface
	}
	swapchain := device_functions(instance.GetDeviceProcAddr, host.device, Swapchain_Device)
	if swapchain.CreateSwapchainKHR != nil {
		shared.swapchain = swapchain
	}
	host_load_sharing(&shared, host.enabled_features.timeline_semaphore)

	driver: Maybe(vk.DriverId)
	if instance.GetPhysicalDeviceProperties2 != nil {
		driver = driver_id(&instance, host.physical_device, &shared.properties, nil)
	}
	shared.pipeline_cache = device_pipeline_cache_make(pipeline_cache_persistence(driver))
	device.shared = support.arc_create(shared, device_shared_destroy, allocator)
	if host.queue_lock != nil {
		device.host_lock = lock_hold_create(queue_lock_retain(host.queue_lock), allocator)
	}
	return device, nil
}

// The host could only have enabled the features its GPU has, so a report of others is
// wrong, and so may be the rest of it.
@(private = "file")
host_check_features :: proc(instance: ^Vulkan_Instance, host: Host_Device) -> mln_gfx.Error {
	supported: vk.PhysicalDeviceFeatures
	instance.GetPhysicalDeviceFeatures(host.physical_device, &supported)
	timeline := vk.PhysicalDeviceTimelineSemaphoreFeatures {
		sType = .PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES,
	}
	enabled := host.enabled_features
	if enabled.timeline_semaphore && instance.GetPhysicalDeviceFeatures2 != nil {
		query_features(instance, host.physical_device, &timeline)
	}
	lacking: string
	switch {
	case bool(enabled.features.samplerAnisotropy && !supported.samplerAnisotropy):
		lacking = "samplerAnisotropy"
	case bool(enabled.features.wideLines && !supported.wideLines):
		lacking = "wideLines"
	case enabled.timeline_semaphore && !bool(timeline.timelineSemaphore):
		lacking = "timelineSemaphore"
	case:
		return nil
	}
	return mln_gfx.error_invalid_argumentf(
		"the host reports enabling %s, which the Vulkan device's GPU lacks",
		lacking,
	)
}

// Fills in the features that share memory and sync, of the extensions that the host
// listed, and their functions. A device's functions may look up whether or not the
// host enabled their extensions, so its list says which ones a renderer uses.
@(private = "file")
host_load_sharing :: proc(self: ^Device_Shared, host_timeline: bool) {
	enabled :: proc(self: ^Device_Shared, name: string) -> bool {
		return slice.contains(self.device_extensions, name)
	}
	has :: proc(self: ^Device_Shared, name: cstring) -> bool {
		return self.instance.GetDeviceProcAddr(self.device.handle, name) != nil
	}
	instance, physical_device := &self.instance, self.physical_device
	queries_semaphores := instance.GetPhysicalDeviceExternalSemaphoreProperties != nil

	if enabled(self, vk.KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME) {
		semaphore_fd := device_functions(instance.GetDeviceProcAddr, self.device.handle, Semaphore_Fd_Device)
		exports_fd, imports_fd := semaphore_fd.GetSemaphoreFdKHR != nil, semaphore_fd.ImportSemaphoreFdKHR != nil
		if exports_fd || imports_fd {
			self.semaphore_fd = semaphore_fd
		}
		if queries_semaphores {
			support_ := sync_fd_support(instance, physical_device)
			if !exports_fd {
				support_ -= {.Export_Sync_Fd}
			}
			if !imports_fd {
				support_ -= {.Import_Sync_Fd}
			}
			self.features += support_
		}
	}
	if enabled(self, vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME) {
		self.features += {.Foreign_Queue_Family}
	}
	if enabled(self, vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME) && has(self, "vkGetMemoryFdKHR") {
		self.features += {.External_Memory_Fd}
	}
	// DRM format modifiers need `VK_KHR_image_format_list` before Vulkan 1.2.
	if .External_Memory_Fd in self.features &&
	   enabled(self, vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME) &&
	   enabled(self, vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME) &&
	   (self.properties.apiVersion >= vk.API_VERSION_1_2 || enabled(self, vk.KHR_IMAGE_FORMAT_LIST_EXTENSION_NAME)) &&
	   has(self, "vkGetImageDrmFormatModifierPropertiesEXT") {
		self.features += {.Dma_Buf}
	}
	if enabled(self, ANDROID_HARDWARE_BUFFER_EXTENSION_NAME) &&
	   .Foreign_Queue_Family in self.features &&
	   has(self, "vkGetAndroidHardwareBufferPropertiesANDROID") {
		self.features += {.Android_Hardware_Buffer}
	}
	if enabled(self, vk.KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME) &&
	   has(self, "vkGetMemoryWin32HandlePropertiesKHR") &&
	   instance.GetPhysicalDeviceImageFormatProperties2 != nil {
		self.features += {.External_Memory_Win32}
	}
	// Vulkan 1.2's, or `VK_KHR_timeline_semaphore`'s: renderers only create timelines
	// and submit with them, which both share.
	if host_timeline && (has(self, "vkGetSemaphoreCounterValue") || has(self, "vkGetSemaphoreCounterValueKHR")) {
		self.features += {.Timeline_Semaphores}
		// A D3D12 fence is a timeline.
		if enabled(self, vk.KHR_EXTERNAL_SEMAPHORE_WIN32_EXTENSION_NAME) && queries_semaphores {
			support_ := d3d12_fence_support(instance, physical_device)
			if !has(self, "vkGetSemaphoreWin32HandleKHR") {
				support_ -= {.Export_D3d12_Fence}
			}
			if !has(self, "vkImportSemaphoreWin32HandleKHR") {
				support_ -= {.Import_D3d12_Fence}
			}
			self.features += support_
		}
		if enabled(self, vk.EXT_METAL_OBJECTS_EXTENSION_NAME) && has(self, "vkExportMetalObjectsEXT") {
			self.features += {.Metal_Shared_Event}
		}
	}
	device_shared_load_sharing(self, instance.GetDeviceProcAddr)
}
