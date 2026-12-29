package mln_backends_vulkan

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// The GPU and queue that Vulkan renderers render on: one `VkDevice` and one
// graphics queue, which every renderer on the device shares, whatever thread it
// renders on. Each renderer has its own command pool and allocator.
//
// The library makes its device with the extensions that its renderers can use
// where the GPU has them: the platforms' surfaces and swapchains, timeline
// semaphores, and sync files. A host's device (`device_from_raw`) has the
// extensions the host enabled, which the device finds by looking their functions
// up.

// Whether the system has file descriptors.
@(private)
UNIX :: ODIN_OS != .Windows

// Whether renderers draw wide lines where the device enables `wideLines`.
// Android leaves them off for their limited device support, and macOS because
// Metal has no wide lines.
@(private)
WIDE_LINES :: ODIN_OS != .Darwin && ODIN_PLATFORM_SUBTARGET != .Android

// A GPU's ID, as `VkPhysicalDeviceIDProperties` reports it.
Adapter_Id :: union #no_nil {
	Adapter_Uuid,
	Adapter_Luid,
}
// Its `deviceUUID`.
Adapter_Uuid :: distinct [vk.UUID_SIZE]u8
// Its `deviceLUID`, which on Windows is its DXGI adapter's.
Adapter_Luid :: distinct [vk.LUID_SIZE]u8

// Which GPU the library's device renders on.
@(private)
Selector :: union #no_nil {
	Selector_Index,
	// The first GPU that can render, in the order `rank` gives.
	mln_gfx.Power_Preference,
	Adapter_Id,
}
// The GPU at an index of `vkEnumeratePhysicalDevices`.
@(private)
Selector_Index :: distinct int

// Where a GPU of `type` comes in the order that the library's device tries GPUs
// in, lowest first. Integrated GPUs come first for `.Low_Power`, and discrete ones
// otherwise; GPUs of other types, such as CPU rasterizers, come last.
@(private)
@(require_results)
rank :: proc(type: vk.PhysicalDeviceType, preference: mln_gfx.Power_Preference) -> int {
	first, second := vk.PhysicalDeviceType.DISCRETE_GPU, vk.PhysicalDeviceType.INTEGRATED_GPU
	if preference == .Low_Power {
		first, second = second, first
	}
	if type == first {
		return 0
	}
	return 1 if type == second else 2
}

// The raw handles of a device, for a host to make objects on it with.
Raw_Device :: struct {
	get_instance_proc_addr: vk.ProcGetInstanceProcAddr,
	get_device_proc_addr:   vk.ProcGetDeviceProcAddr,
	instance:               vk.Instance,
	physical_device:        vk.PhysicalDevice,
	device:                 vk.Device,
	queue_family_index:     u32,
	queue:                  vk.Queue,
}

// The device features that a device was created with.
Enabled_Features :: struct {
	// Vulkan 1.0's features. Renderers use `samplerAnisotropy` and `wideLines`.
	features:           vk.PhysicalDeviceFeatures,
	// `timelineSemaphore`, of Vulkan 1.2 or `VK_KHR_timeline_semaphore`, which
	// timeline sync needs.
	timeline_semaphore: bool,
}

// What the device's GPU and enabled extensions let renderers do.
@(private)
Device_Feature :: enum {
	// Timeline semaphores, of Vulkan 1.2 or `VK_KHR_timeline_semaphore`.
	Timeline_Semaphores,
	// Exporting a semaphore's payload as a sync file.
	Export_Sync_Fd,
	// Importing a sync file into a semaphore.
	Import_Sync_Fd,
	// Releasing images to `VK_QUEUE_FAMILY_FOREIGN_EXT`.
	Foreign_Queue_Family,
	// Exporting memory as opaque file descriptors, of `VK_KHR_external_memory_fd`.
	External_Memory_Fd,
	// Exporting images as dmabufs with DRM format modifiers, of
	// `VK_EXT_external_memory_dma_buf` and `VK_EXT_image_drm_format_modifier` with
	// `VK_KHR_external_memory_fd`.
	Dma_Buf,
	// Importing Android hardware buffers into images, of
	// `VK_ANDROID_external_memory_android_hardware_buffer` with
	// `VK_EXT_queue_family_foreign`, which it requires.
	Android_Hardware_Buffer,
	// Importing D3D11 textures through their NT handles, of
	// `VK_KHR_external_memory_win32`.
	External_Memory_Win32,
	// Exporting a timeline semaphore as a D3D12 fence's NT handle, of
	// `VK_KHR_external_semaphore_win32`.
	Export_D3d12_Fence,
	// Importing a D3D12 fence's NT handle into a timeline semaphore.
	Import_D3d12_Fence,
	// Exporting and importing `MTLSharedEvent`s through `VK_EXT_metal_objects`.
	Metal_Shared_Event,
}

@(private)
Device_Features :: bit_set[Device_Feature]

// What the clones of a device share. The handles and functions don't change once
// it is made. Crosses threads.
@(private)
Device_Shared :: struct {
	using arc:               support.Arc,
	entry:                   Vulkan_Entry,
	instance:                Vulkan_Instance,
	device:                  Vulkan_Device,
	physical_device:         vk.PhysicalDevice,
	properties:              vk.PhysicalDeviceProperties,
	queue_family_index:      u32,
	queue:                   vk.Queue, // used between `device_begin_queue` and `device_end_queue`
	queue_mutex:             ^Queue_Mutex, // Strong.
	// The Vulkan 1.0 features that renderers use, which the device has enabled.
	enabled_features:        vk.PhysicalDeviceFeatures,
	features:                Device_Features,
	// The functions of the extensions that renderers use on the device; nil
	// without the extension. `debug_utils` is there when the library's instance
	// reports what the validation layer says.
	debug_utils:             Maybe(Debug_Utils_Device),
	surface:                 Maybe(Surface_Instance),
	swapchain:               Maybe(Swapchain_Device),
	semaphore_fd:            Maybe(Semaphore_Fd_Device),
	memory_fd:               Maybe(Memory_Fd_Device),
	drm_format_modifier:     Maybe(Drm_Format_Modifier_Device),
	android_hardware_buffer: Maybe(Android_Hardware_Buffer_Device),
	memory_win32:            Maybe(Memory_Win32_Device),
	semaphore_win32:         Maybe(Semaphore_Win32_Device),
	metal_objects:           Maybe(Metal_Objects_Device),
	// What makes the D3D11 textures of exported rings.
	dxgi:                    Dxgi_Device,
	// The extensions of the library's instance, Borrowed: valid for the life of the
	// process. A host's instance has those whose functions it looks up.
	instance_extensions:     Maybe([]string),
	// The extensions enabled on the device: the library's, or those the host
	// listed. Owned, with each name.
	device_extensions:       []string,
	// The kinds that the device has exported an image of, probed once.
	export_kinds:            mln_gfx.Export_Kinds, // written once, under `export_kinds_once`
	export_kinds_once:       sync.Once,
	// The kinds that the device has exported a depth image of, probed once.
	depth_export_kinds:      mln_gfx.Export_Kinds, // written once, under `depth_export_kinds_once`
	depth_export_kinds_once: sync.Once,
	// Why the device was lost, once a call on it reported `.ERROR_DEVICE_LOST`.
	lost_mutex:              sync.Mutex,
	lost:                    Maybe(string), // Owned; set at most once. guarded by lost_mutex
	// The pipeline cache that every renderer on the device shares.
	pipeline_cache:          Device_Pipeline_Cache,
	// Whether the library made the device, and destroys it. The library's instance
	// outlives every device.
	owned:                   bool,
}

@(private)
device_shared_destroy :: proc(self: ^Device_Shared) {
	// Every renderer held the device, so nothing uses its objects any more, and
	// each drained its work from the queue before it let go.
	device_pipeline_cache_destroy(&self.pipeline_cache, &self.device, &self.properties)
	if self.owned {
		self.device.DestroyDevice(self.device.handle, nil)
	}
	dxgi_device_destroy(&self.dxgi, self.allocator)
	support.arc_release(self.queue_mutex)
	for name in self.device_extensions {
		delete(name, self.allocator)
	}
	delete(self.device_extensions, self.allocator)
	if lost, is_lost := self.lost.?; is_lost {
		delete(lost, self.allocator)
	}
}

// A Vulkan GPU and queue that renderers on any thread share: the library's, or
// the host's. Clones (`device_clone`) name the same one; free each with
// `device_destroy`. Crosses threads.
Device :: struct {
	shared:    ^Device_Shared, // Strong.
	// The hold on the host's lock on the queue, which clones share. Strong; nil
	// without a lock.
	host_lock: ^Lock_Hold,
}

// The library's device: the GPU at `adapter_index` in
// `vkEnumeratePhysicalDevices` order, or the first that can render when nil,
// discrete GPUs first. It logs the GPU it is on.
//
// Fails with `Error_Kind.Unsupported` without a Vulkan library or a GPU that can
// render, or without what `MLN_VULKAN_VALIDATION=abort` needs of the instance,
// with `Error_Kind.Not_Found` when there is no GPU at `adapter_index`, and with
// `Error_Kind.Failed` when a Vulkan call fails.
//
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_make :: proc(
	adapter_index: Maybe(int),
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	if index, given := adapter_index.?; given {
		return device_library(Selector_Index(index), allocator)
	}
	return device_library(mln_gfx.Power_Preference.Default, allocator)
}

// The library's device on the first GPU that can render, integrated GPUs first
// for `.Low_Power` and discrete ones otherwise. Fails as `device_make` does.
//
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_with_power_preference :: proc(
	preference: mln_gfx.Power_Preference,
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	return device_library(preference, allocator)
}

// The library's device on the GPU that `id` names. Fails as `device_make` does,
// and with `Error_Kind.Not_Found` when no GPU has `id`.
//
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_with_adapter_id :: proc(
	id: Adapter_Id,
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	return device_library(id, allocator)
}

@(private = "file")
device_library :: proc(selector: Selector, allocator: runtime.Allocator) -> (device: Device, err: mln_gfx.Error) {
	library := library_instance() or_return
	instance := &library.instance
	physical_device, family := choose_physical_device(instance, selector) or_return
	made := device_create(library, physical_device, family) or_return

	handle, get := made.handle, instance.GetDeviceProcAddr
	shared := Device_Shared {
		entry               = library.entry,
		instance            = instance^,
		device              = vulkan_device_make(get, handle),
		physical_device     = physical_device,
		queue_family_index  = family,
		enabled_features    = made.enabled_features,
		features            = made.features,
		instance_extensions = library.extensions,
		device_extensions   = names_clone(made.extensions, allocator),
		owned               = true,
	}
	shared.device.GetDeviceQueue(handle, family, 0, &shared.queue)
	shared.queue_mutex = queue_mutex(shared.queue)
	instance.GetPhysicalDeviceProperties(physical_device, &shared.properties)
	if library.reports_validation {
		shared.debug_utils = device_functions(get, handle, Debug_Utils_Device)
	}
	if slice.contains(library.extensions, vk.KHR_SURFACE_EXTENSION_NAME) {
		shared.surface = instance_functions(library.entry.GetInstanceProcAddr, instance.handle, Surface_Instance)
	}
	if slice.contains(made.extensions, vk.KHR_SWAPCHAIN_EXTENSION_NAME) {
		shared.swapchain = device_functions(get, handle, Swapchain_Device)
	}
	if slice.contains(made.extensions, vk.KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME) {
		shared.semaphore_fd = device_functions(get, handle, Semaphore_Fd_Device)
	}
	device_shared_load_sharing(&shared, get)
	driver := driver_id(instance, physical_device, &shared.properties, library.api_version)
	shared.pipeline_cache = device_pipeline_cache_make(pipeline_cache_persistence(driver))
	support.log_event(
		.Info,
		LOG_TARGET_RENDER,
		"graphics device uses a Vulkan physical device",
		{"device", fixed_string(&shared.properties.deviceName)},
	)
	return {shared = support.arc_create(shared, device_shared_destroy, allocator)}, nil
}

// Loads the functions of the extensions behind the features that share memory and
// sync, whose functions `get` looks up.
@(private)
device_shared_load_sharing :: proc(self: ^Device_Shared, get: vk.ProcGetDeviceProcAddr) {
	handle := self.device.handle
	if .External_Memory_Fd in self.features {
		self.memory_fd = device_functions(get, handle, Memory_Fd_Device)
	}
	if .Dma_Buf in self.features {
		self.drm_format_modifier = device_functions(get, handle, Drm_Format_Modifier_Device)
	}
	if .Android_Hardware_Buffer in self.features {
		self.android_hardware_buffer = device_functions(get, handle, Android_Hardware_Buffer_Device)
	}
	if .External_Memory_Win32 in self.features {
		self.memory_win32 = device_functions(get, handle, Memory_Win32_Device)
	}
	if self.features & {.Export_D3d12_Fence, .Import_D3d12_Fence} != {} {
		self.semaphore_win32 = device_functions(get, handle, Semaphore_Win32_Device)
	}
	if .Metal_Shared_Event in self.features {
		self.metal_objects = device_functions(get, handle, Metal_Objects_Device)
	}
}

@(private)
@(require_results)
names_clone :: proc(names: []string, allocator: runtime.Allocator) -> []string {
	clones := make([]string, len(names), allocator)
	for name, i in names {
		clones[i] = strings.clone(name, allocator)
	}
	return clones
}

when ODIN_PLATFORM_SUBTARGET == .Android {
	// Whether Android should try OpenGL ES before creating a Vulkan device.
	//
	// Not part of the documented API.
	@(require_results)
	prefers_gles :: proc(preference: mln_gfx.Power_Preference) -> bool {
		library, library_err := library_instance()
		if library_err != nil {
			return false
		}
		gpu, _, gpu_err := choose_physical_device(&library.instance, preference)
		if gpu_err != nil {
			return false
		}
		properties: vk.PhysicalDeviceProperties
		library.instance.GetPhysicalDeviceProperties(gpu, &properties)
		return prefers_gles_on_android(fixed_string(&properties.deviceName))
	}
}

// Whether the GPU named `name` can repeatedly lose the Vulkan device during
// presentation, as Mali-G72 does. The model comes before the core count: Mali-G720 is
// another.
@(private)
@(require_results)
prefers_gles_on_android :: proc(name: string) -> bool {
	model :: "Mali-G72"
	if !strings.has_prefix(name, model) {
		return false
	}
	rest := name[len(model):]
	return rest == "" || rest[0] == ' ' || rest[0] == '-'
}

// The GPU that `selector` names and its graphics queue family.
@(private = "file")
choose_physical_device :: proc(
	instance: ^Vulkan_Instance,
	selector: Selector,
) -> (
	physical_device: vk.PhysicalDevice,
	queue_family_index: u32,
	err: mln_gfx.Error,
) {
	gpus, result := enumerate_physical_devices(instance)
	if result != .SUCCESS {
		return nil, 0, loader_error("Vulkan physical devices", result)
	}
	if len(gpus) == 0 {
		return nil, 0, mln_gfx.error_unsupported("No Vulkan compatible GPU found")
	}
	candidates: []vk.PhysicalDevice
	switch s in selector {
	case Selector_Index:
		index := int(s)
		if index < 0 || index >= len(gpus) {
			return nil, 0, mln_gfx.error_not_foundf("adapter_index %d is past the %d GPUs", index, len(gpus))
		}
		candidates = gpus[index:][:1]
	case mln_gfx.Power_Preference:
		Ranked :: struct {
			gpu:  vk.PhysicalDevice,
			rank: int,
		}
		ranked := make([]Ranked, len(gpus), context.temp_allocator)
		for gpu, i in gpus {
			properties: vk.PhysicalDeviceProperties
			instance.GetPhysicalDeviceProperties(gpu, &properties)
			ranked[i] = {gpu, rank(properties.deviceType, s)}
		}
		slice.stable_sort_by(ranked, proc(a, b: Ranked) -> bool {return a.rank < b.rank})
		for r, i in ranked {
			gpus[i] = r.gpu
		}
		candidates = gpus
	case Adapter_Id:
		for gpu, i in gpus {
			if physical_device_has_id(instance, gpu, s) {
				candidates = gpus[i:][:1]
				break
			}
		}
		if len(candidates) == 0 {
			return nil, 0, mln_gfx.error_not_foundf("no Vulkan GPU has the %s", adapter_id_string(s))
		}
	}
	for gpu in candidates {
		for family, i in queue_families(instance, gpu) {
			if family.queueCount > 0 && .GRAPHICS in family.queueFlags {
				return gpu, u32(i), nil
			}
		}
	}
	return nil, 0, mln_gfx.error_unsupported("No suitable GPU found")
}

@(private = "file")
physical_device_has_id :: proc(instance: ^Vulkan_Instance, gpu: vk.PhysicalDevice, id: Adapter_Id) -> bool {
	ids := vk.PhysicalDeviceIDProperties {
		sType = .PHYSICAL_DEVICE_ID_PROPERTIES,
	}
	properties := vk.PhysicalDeviceProperties2 {
		sType = .PHYSICAL_DEVICE_PROPERTIES_2,
		pNext = &ids,
	}
	instance.GetPhysicalDeviceProperties2(gpu, &properties)
	switch i in id {
	case Adapter_Uuid:
		return Adapter_Uuid(ids.deviceUUID) == i
	case Adapter_Luid:
		return bool(ids.deviceLUIDValid) && Adapter_Luid(ids.deviceLUID) == i
	}
	return false
}

// Temp-allocated.
@(private = "file")
adapter_id_string :: proc(id: Adapter_Id) -> string {
	id := id
	switch &i in id {
	case Adapter_Uuid:
		return fmt.tprintf("UUID %x", i[:])
	case Adapter_Luid:
		return fmt.tprintf("LUID %x", i[:])
	}
	return ""
}

// A new `VkDevice` of the library's, and what it was made with.
@(private = "file")
Created_Device :: struct {
	handle:           vk.Device,
	enabled_features: vk.PhysicalDeviceFeatures,
	features:         Device_Features,
	extensions:       []string, // Temp-allocated. Each is Borrowed: static.
}

// The library's `VkDevice` on `physical_device`, with the extensions and features
// that renderers use where the GPU has them.
@(private = "file")
device_create :: proc(
	library: ^Library_Instance,
	physical_device: vk.PhysicalDevice,
	queue_family_index: u32,
) -> (
	made: Created_Device,
	err: mln_gfx.Error,
) {
	instance := &library.instance
	available, extensions_result := enumerate_device_extensions(instance, physical_device)
	if extensions_result != .SUCCESS {
		return {}, mln_gfx.error_failedf("Vulkan device extensions: %s", result_string(extensions_result))
	}
	properties: vk.PhysicalDeviceProperties
	instance.GetPhysicalDeviceProperties(physical_device, &properties)
	supported: vk.PhysicalDeviceFeatures
	instance.GetPhysicalDeviceFeatures(physical_device, &supported)
	// The version whose core functions and features the device has.
	version := min(library.api_version, properties.apiVersion)

	extensions := make([dynamic]string, context.temp_allocator)
	// Windows' drivers have the win32 extensions: D3D11 textures for exported
	// rings, and D3D12 fences. MoltenVK advertises Metal objects for shared events.
	OPTIONAL :: [?]string {
		vk.KHR_SWAPCHAIN_EXTENSION_NAME,
		vk.KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME,
		vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME,
		vk.KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME,
		vk.KHR_EXTERNAL_SEMAPHORE_WIN32_EXTENSION_NAME,
		vk.EXT_METAL_OBJECTS_EXTENSION_NAME,
	}
	for name in OPTIONAL {
		if has_extension(available, name) {
			append(&extensions, name)
		}
	}
	// Exported rings: opaque file descriptors, and dmabufs, whose modifiers need
	// `VK_KHR_image_format_list` before Vulkan 1.2.
	if has_extension(available, vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME) {
		made.features += {.External_Memory_Fd}
		append(&extensions, vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME)
	}
	core_format_list := version >= vk.API_VERSION_1_2
	if .External_Memory_Fd in made.features &&
	   has_extension(available, vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME) &&
	   has_extension(available, vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME) &&
	   (core_format_list || has_extension(available, vk.KHR_IMAGE_FORMAT_LIST_EXTENSION_NAME)) {
		made.features += {.Dma_Buf}
		append(
			&extensions,
			vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
			vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME,
		)
		if !core_format_list {
			append(&extensions, vk.KHR_IMAGE_FORMAT_LIST_EXTENSION_NAME)
		}
	}
	// Android hardware buffers, whose other required extensions are in Vulkan 1.1.
	if has_extension(available, ANDROID_HARDWARE_BUFFER_EXTENSION_NAME) &&
	   has_extension(available, vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME) &&
	   version >= vk.API_VERSION_1_1 {
		made.features += {.Android_Hardware_Buffer}
		append(&extensions, ANDROID_HARDWARE_BUFFER_EXTENSION_NAME)
	}

	timeline := vk.PhysicalDeviceTimelineSemaphoreFeatures {
		sType = .PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES,
	}
	if version >= vk.API_VERSION_1_2 {
		query_features(instance, physical_device, &timeline)
	}
	// Vulkan 1.4.370 removed the provisional portability subset. Its validation
	// layer rejects the feature struct. Older layers require the extension when
	// advertised and check features such as triangle fans.
	layer_version, layer_on := library.validation_spec_version.?
	portability := vk.PhysicalDevicePortabilitySubsetFeaturesKHR {
		sType = .PHYSICAL_DEVICE_PORTABILITY_SUBSET_FEATURES_KHR,
	}
	portability_subset :=
		has_extension(available, vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME) &&
		(!layer_on || layer_version < vk.MAKE_API_VERSION(0, 1, 4, 370))
	if portability_subset {
		append(&extensions, vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME)
		if version >= vk.API_VERSION_1_1 {
			query_features(instance, physical_device, &portability)
		}
	}

	if WIDE_LINES {
		made.enabled_features.wideLines = supported.wideLines
		if !supported.wideLines {
			support.log_event(.Error, LOG_TARGET_RENDER, "Feature not available: wideLines")
		}
	}
	made.enabled_features.samplerAnisotropy = supported.samplerAnisotropy
	if !supported.samplerAnisotropy {
		support.log_event(.Error, LOG_TARGET_RENDER, "Feature not available: samplerAnisotropy")
	}

	priority: f32 = 1
	queue_info := vk.DeviceQueueCreateInfo {
		sType            = .DEVICE_QUEUE_CREATE_INFO,
		queueFamilyIndex = queue_family_index,
		queueCount       = 1,
		pQueuePriorities = &priority,
	}
	names := names_to_cstrings(extensions[:])
	info := vk.DeviceCreateInfo {
		sType                   = .DEVICE_CREATE_INFO,
		queueCreateInfoCount    = 1,
		pQueueCreateInfos       = &queue_info,
		enabledExtensionCount   = u32(len(names)),
		ppEnabledExtensionNames = raw_data(names),
		pEnabledFeatures        = &made.enabled_features,
	}
	timeline.pNext, portability.pNext = nil, nil
	if portability_subset {
		info.pNext = &portability
	}
	if timeline.timelineSemaphore {
		made.features += {.Timeline_Semaphores}
		timeline.pNext = auto_cast info.pNext
		info.pNext = &timeline
	}
	if result := instance.CreateDevice(physical_device, &info, nil, &made.handle); result != .SUCCESS {
		return {}, mln_gfx.error_failedf("Failed to create a Vulkan device: %s", result_string(result))
	}
	made.extensions = extensions[:]

	enabled :: proc(extensions: []string, name: string) -> bool {
		return slice.contains(extensions, name)
	}
	if enabled(made.extensions, vk.KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME) {
		made.features += sync_fd_support(instance, physical_device)
	}
	if .Timeline_Semaphores in made.features {
		if enabled(made.extensions, vk.KHR_EXTERNAL_SEMAPHORE_WIN32_EXTENSION_NAME) {
			made.features += d3d12_fence_support(instance, physical_device)
		}
		if enabled(made.extensions, vk.EXT_METAL_OBJECTS_EXTENSION_NAME) {
			made.features += {.Metal_Shared_Event}
		}
	}
	if enabled(made.extensions, vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME) {
		made.features += {.Foreign_Queue_Family}
	}
	if enabled(made.extensions, vk.KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME) {
		made.features += {.External_Memory_Win32}
	}
	return made, nil
}

// `VK_ANDROID_external_memory_android_hardware_buffer`.
@(private)
ANDROID_HARDWARE_BUFFER_EXTENSION_NAME :: "VK_ANDROID_external_memory_android_hardware_buffer"

// Fills `features`, a struct that extends `VkPhysicalDeviceFeatures2`, with what
// the GPU supports.
@(private)
query_features :: proc(instance: ^Vulkan_Instance, physical_device: vk.PhysicalDevice, features: rawptr) {
	info := vk.PhysicalDeviceFeatures2 {
		sType = .PHYSICAL_DEVICE_FEATURES_2,
		pNext = features,
	}
	instance.GetPhysicalDeviceFeatures2(physical_device, &info)
}

// Which of `.Export_Sync_Fd` and `.Import_Sync_Fd` the GPU has.
@(private)
@(require_results)
sync_fd_support :: proc(
	instance: ^Vulkan_Instance,
	physical_device: vk.PhysicalDevice,
) -> (
	features: Device_Features,
) {
	semaphore := external_semaphore_features(instance, physical_device, .SYNC_FD, nil)
	if .EXPORTABLE in semaphore {
		features += {.Export_Sync_Fd}
	}
	if .IMPORTABLE in semaphore {
		features += {.Import_Sync_Fd}
	}
	return
}

// Which of `.Export_D3d12_Fence` and `.Import_D3d12_Fence` the GPU has, for
// timeline semaphores.
@(private)
@(require_results)
d3d12_fence_support :: proc(
	instance: ^Vulkan_Instance,
	physical_device: vk.PhysicalDevice,
) -> (
	features: Device_Features,
) {
	timeline := vk.SemaphoreTypeCreateInfo {
		sType         = .SEMAPHORE_TYPE_CREATE_INFO,
		semaphoreType = .TIMELINE,
	}
	semaphore := external_semaphore_features(instance, physical_device, .D3D12_FENCE, &timeline)
	if .EXPORTABLE in semaphore {
		features += {.Export_D3d12_Fence}
	}
	if .IMPORTABLE in semaphore {
		features += {.Import_D3d12_Fence}
	}
	return
}

@(private = "file")
external_semaphore_features :: proc(
	instance: ^Vulkan_Instance,
	physical_device: vk.PhysicalDevice,
	type: vk.ExternalSemaphoreHandleTypeFlag,
	next: rawptr,
) -> vk.ExternalSemaphoreFeatureFlags {
	info := vk.PhysicalDeviceExternalSemaphoreInfo {
		sType      = .PHYSICAL_DEVICE_EXTERNAL_SEMAPHORE_INFO,
		pNext      = next,
		handleType = {type},
	}
	properties := vk.ExternalSemaphoreProperties {
		sType = .EXTERNAL_SEMAPHORE_PROPERTIES,
	}
	instance.GetPhysicalDeviceExternalSemaphoreProperties(physical_device, &info, &properties)
	return properties.externalSemaphoreFeatures
}

// The GPU's Vulkan driver, when it tells: with Vulkan 1.2, or with
// `VK_KHR_driver_properties` on 1.1.
//
// `instance_api_version` is the version that the instance was made for, or nil
// for a host's instance, whose version nobody knows but that it is 1.1 or later:
// there only the extension counts.
@(private)
@(require_results)
driver_id :: proc(
	instance: ^Vulkan_Instance,
	physical_device: vk.PhysicalDevice,
	properties: ^vk.PhysicalDeviceProperties,
	instance_api_version: Maybe(u32),
) -> Maybe(vk.DriverId) {
	version, known := instance_api_version.?
	if properties.apiVersion < vk.API_VERSION_1_1 || known && version < vk.API_VERSION_1_1 {
		return nil
	}
	if !known || min(version, properties.apiVersion) < vk.API_VERSION_1_2 {
		extensions, result := enumerate_device_extensions(instance, physical_device)
		if result != .SUCCESS || !has_extension(extensions, vk.KHR_DRIVER_PROPERTIES_EXTENSION_NAME) {
			return nil
		}
	}
	driver := vk.PhysicalDeviceDriverProperties {
		sType = .PHYSICAL_DEVICE_DRIVER_PROPERTIES,
	}
	properties2 := vk.PhysicalDeviceProperties2 {
		sType = .PHYSICAL_DEVICE_PROPERTIES_2,
		pNext = &driver,
	}
	instance.GetPhysicalDeviceProperties2(physical_device, &properties2)
	if i32(driver.driverID) == 0 {
		return nil
	}
	return driver.driverID
}

// Whether the pipeline cache of a device of `driver` persists across devices.
@(private)
@(require_results)
pipeline_cache_persistence :: proc(driver: Maybe(vk.DriverId)) -> Persistence {
	return .Device_Only if driver == .MOLTENVK else .Shared
}

// Gives the library's device `self`, which nothing else holds yet, the host's
// lock on its queue, for a host that submits to the queue too. The device keeps a
// reference of its own to `lock`.
//
// Fails with `Error_Kind.Invalid_State` for a device that renderers or clones hold
// already.
@(require_results)
device_set_queue_lock :: proc(self: ^Device, lock: ^Queue_Lock) -> mln_gfx.Error {
	if !support.arc_is_unique(self.shared) {
		return mln_gfx.error_invalid_state("the Vulkan device is shared already")
	}
	support.arc_release(self.host_lock)
	self.host_lock = lock_hold_create(queue_lock_retain(lock), self.shared.allocator)
	return nil
}

// Another reference to the same device, with the same hold on the host's lock.
// Free it with `device_destroy`.
@(require_results)
device_clone :: proc(self: ^Device) -> Device {
	return {shared = support.arc_clone(self.shared), host_lock = support.arc_clone(self.host_lock)}
}

device_destroy :: proc(self: ^Device) {
	support.arc_release(self.host_lock)
	support.arc_release(self.shared)
	self^ = {}
}

// A clone of the device for one user, such as a render session, with a hold of its
// own on the host's queue lock, which the returned lease revokes. The device's
// other clones keep theirs. Free both.
@(require_results)
device_lease :: proc(self: ^Device) -> (device: Device, lease: Queue_Lease) {
	device.shared = support.arc_clone(self.shared)
	if hold := self.host_lock; hold != nil {
		sync.mutex_lock(&hold.mutex)
		// A revoked hold leases revoked ones, never ones without a lock.
		lock := queue_lock_retain(hold.lock)
		sync.mutex_unlock(&hold.mutex)
		device.host_lock = lock_hold_create(lock, self.shared.allocator)
	}
	return device, {hold = support.arc_clone(device.host_lock)}
}

// Takes the queue to submit or present to, holding the queue's mutex and the
// host's lock until `device_end_queue`, which every success needs:
//
//	queue, result := device_begin_queue(&device)
//	if result == .SUCCESS {
//		result = device_end_queue(&device, vulkan.QueueSubmit(queue, 1, &submit, fence))
//	}
//
// Fails with `.ERROR_DEVICE_LOST` when the host's lock refuses, or the device's
// hold on it was revoked. That doesn't lose the device.
@(require_results)
device_begin_queue :: proc(self: ^Device) -> (queue_: vk.Queue, result: vk.Result) {
	shared := self.shared
	sync.mutex_lock(&shared.queue_mutex.mutex)
	if hold := self.host_lock; hold != nil {
		// Held until the end, so a revoke waits for it.
		sync.mutex_lock(&hold.mutex)
		if hold.lock == nil || !hold.lock.vtable.lock(hold.lock) {
			sync.mutex_unlock(&hold.mutex)
			sync.mutex_unlock(&shared.queue_mutex.mutex)
			return nil, .ERROR_DEVICE_LOST
		}
	}
	return shared.queue, .SUCCESS
}

// Gives back the queue of `device_begin_queue`. Returns `result`, what the call on
// the queue returned, which may say that the device was lost.
@(require_results)
device_end_queue :: proc(self: ^Device, result: vk.Result) -> vk.Result {
	if hold := self.host_lock; hold != nil {
		hold.lock.vtable.unlock(hold.lock)
		sync.mutex_unlock(&hold.mutex)
	}
	sync.mutex_unlock(&self.shared.queue_mutex.mutex)
	return device_note_loss(self, "using its queue", result)
}

// The name of the GPU. Borrowed: valid while a clone of `self` lives.
@(require_results)
device_name :: proc(self: ^Device) -> string {
	return fixed_string(&self.shared.properties.deviceName)
}

// Why the device was lost, once a call on it reported `.ERROR_DEVICE_LOST`:
// nothing renders on it again. Borrowed: valid while a clone of `self` lives.
@(require_results)
device_lost :: proc(self: ^Device) -> Maybe(string) {
	sync.mutex_guard(&self.shared.lost_mutex)
	return self.shared.lost
}

// Returns `result`, the result of `what`, recording that the device was lost when
// it says so.
@(private)
device_note_loss :: proc(self: ^Device, what: string, result: vk.Result) -> vk.Result {
	if result == .ERROR_DEVICE_LOST {
		shared := self.shared
		sync.mutex_guard(&shared.lost_mutex)
		if shared.lost == nil {
			shared.lost = strings.concatenate({"the Vulkan device was lost while ", what}, shared.allocator)
		}
	}
	return result
}

// Waits for the work submitted to the device's queue, by submitting an empty batch
// with a fence, which signals once everything submitted to the queue before it has
// finished. It never waits on the whole device, which would need every queue of it,
// nor holds the queue while it waits. Logs `what` was going on when the wait fails.
@(private)
device_wait_idle :: proc(self: ^Device, what: string) {
	vulkan := &self.shared.device
	info := vk.FenceCreateInfo {
		sType = .FENCE_CREATE_INFO,
	}
	fence: vk.Fence
	result := vulkan.CreateFence(vulkan.handle, &info, nil, &fence)
	if result == .SUCCESS {
		defer vulkan.DestroyFence(vulkan.handle, fence, nil)
		queue: vk.Queue
		queue, result = device_begin_queue(self)
		if result == .SUCCESS {
			result = device_end_queue(self, vulkan.QueueSubmit(queue, 0, nil, fence))
		}
		if result == .SUCCESS {
			waited := vulkan.WaitForFences(vulkan.handle, 1, &fence, true, max(u64))
			result = device_note_loss(self, "waiting for its queue", waited)
		}
	}
	if result != .SUCCESS {
		support.log_event(.Error, LOG_TARGET_RENDER, "Vulkan device lost", {"action", what})
	}
}

// Presents to the device's queue, which presents to the swapchains that `info`
// names. `.SUBOPTIMAL_KHR` is a success too.
@(private)
@(require_results)
device_present :: proc(self: ^Device, info: ^vk.PresentInfoKHR) -> vk.Result {
	swapchain, presents := &self.shared.swapchain.?
	if !presents {
		return .ERROR_EXTENSION_NOT_PRESENT
	}
	queue, result := device_begin_queue(self)
	if result != .SUCCESS {
		return result
	}
	return device_end_queue(self, swapchain.QueuePresentKHR(queue, info))
}

// Names an object of the device for the validation layer's messages and for
// debuggers.
@(private)
device_set_debug_name :: proc(self: ^Device, type: vk.ObjectType, object: u64, name: string) {
	debug_utils, on := &self.shared.debug_utils.?
	if !on {
		return
	}
	info := vk.DebugUtilsObjectNameInfoEXT {
		sType        = .DEBUG_UTILS_OBJECT_NAME_INFO_EXT,
		objectType   = type,
		objectHandle = object,
		pObjectName  = strings.clone_to_cstring(name, context.temp_allocator),
	}
	debug_utils.SetDebugUtilsObjectNameEXT(self.shared.device.handle, &info)
}

// Opens a label around the commands that `buffer`, which is recording, gets until
// `device_end_debug_label`.
@(private)
device_begin_debug_label :: proc(self: ^Device, buffer: vk.CommandBuffer, name: string, color: [4]f32) {
	debug_utils, on := &self.shared.debug_utils.?
	if !on {
		return
	}
	label := vk.DebugUtilsLabelEXT {
		sType      = .DEBUG_UTILS_LABEL_EXT,
		pLabelName = strings.clone_to_cstring(name, context.temp_allocator),
		color      = color,
	}
	debug_utils.CmdBeginDebugUtilsLabelEXT(buffer, &label)
}

@(private)
device_end_debug_label :: proc(self: ^Device, buffer: vk.CommandBuffer) {
	if debug_utils, on := &self.shared.debug_utils.?; on {
		debug_utils.CmdEndDebugUtilsLabelEXT(buffer)
	}
}

// The device's raw handles.
@(require_results)
device_raw :: proc(self: ^Device) -> Raw_Device {
	shared := self.shared
	return {
		get_instance_proc_addr = shared.entry.GetInstanceProcAddr,
		get_device_proc_addr = shared.instance.GetDeviceProcAddr,
		instance = shared.instance.handle,
		physical_device = shared.physical_device,
		device = shared.device.handle,
		queue_family_index = shared.queue_family_index,
		queue = shared.queue,
	}
}

// The instance and its functions. Borrowed: valid while a clone of `self` lives.
@(require_results)
device_vulkan_instance :: proc(self: ^Device) -> ^Vulkan_Instance {
	return &self.shared.instance
}

// The device and its functions. Borrowed: valid while a clone of `self` lives.
@(require_results)
device_vulkan :: proc(self: ^Device) -> ^Vulkan_Device {
	return &self.shared.device
}

// Whether renderers on the device can present: its instance has `VK_KHR_surface`
// and its device `VK_KHR_swapchain`.
@(require_results)
device_presents :: proc(self: ^Device) -> bool {
	return self.shared.surface != nil && self.shared.swapchain != nil
}

// Whether renderers on the device present to the windows whose surfaces the
// instance extension `name` makes, such as `VK_KHR_wayland_surface` or
// `OHOS_SURFACE_EXTENSION_NAME`: the device presents, and its instance has the
// extension.
@(require_results)
device_presents_through :: proc(self: ^Device, name: string) -> bool {
	return device_presents(self) && device_has_instance_extension(self, name)
}

// Whether the instance has the surface extension `name`. A host's instance has it
// when it looks the extension's function up.
@(private)
@(require_results)
device_has_instance_extension :: proc(self: ^Device, name: string) -> bool {
	shared := self.shared
	if extensions, ours := shared.instance_extensions.?; ours {
		return slice.contains(extensions, name)
	}
	if name == vk.KHR_SURFACE_EXTENSION_NAME {
		return shared.surface != nil
	}
	for surface in SURFACE_EXTENSIONS {
		if surface.name == name {
			return shared.entry.GetInstanceProcAddr(shared.instance.handle, surface.function) != nil
		}
	}
	return false
}

// The kinds of sync with which a host can wait for a borrowed image's frame, and
// with which a renderer can wait for the host's reads. Both sides share the queue,
// so queue order needs no sync object: the host orders its reads after a frame with
// a barrier, and the next frame begins with one after the host's reads.
@(require_results)
device_sync_kinds :: proc(self: ^Device) -> mln_gfx.Sync_Plan {
	features := self.shared.features
	producer := mln_gfx.Sync_Kinds{.Cpu_Complete, .Queue_Order}
	consumer := producer
	if .Timeline_Semaphores in features {
		producer += {.Vulkan_Timeline_Semaphore}
		consumer += {.Vulkan_Timeline_Semaphore}
	}
	when UNIX {
		if .Export_Sync_Fd in features {
			producer += {.Sync_Fd}
		}
		if .Import_Sync_Fd in features {
			consumer += {.Sync_Fd}
		}
	}
	when ODIN_OS == .Windows {
		if .Export_D3d12_Fence in features {
			producer += {.D3d12_Fence}
		}
		if .Import_D3d12_Fence in features {
			consumer += {.D3d12_Fence}
		}
	}
	when ODIN_OS == .Darwin {
		if .Metal_Shared_Event in features {
			producer += {.Metal_Shared_Event}
			consumer += {.Metal_Shared_Event}
		}
	}
	return {producer = producer, consumer = consumer}
}

// The device extensions enabled on the device: the library's, or the ones the host
// listed. Borrowed: valid while a clone of `self` lives.
@(require_results)
device_enabled_extensions :: proc(self: ^Device) -> []string {
	return self.shared.device_extensions
}

// The device features that renderers on the device use, which the device has
// enabled.
@(require_results)
device_enabled_features :: proc(self: ^Device) -> Enabled_Features {
	return {features = self.shared.enabled_features, timeline_semaphore = .Timeline_Semaphores in self.shared.features}
}

// The kinds of exported ring that the device shares its images in: those it
// exported an image of, once, when first asked.
@(require_results)
device_export_kinds :: proc(self: ^Device) -> mln_gfx.Export_Kinds {
	sync.once_do_with_data(&self.shared.export_kinds_once, proc(data: rawptr) {
			self := (^Device)(data)
			self.shared.export_kinds = probe_export_kinds(self)
		}, self)
	return self.shared.export_kinds
}

// The kinds of `device_export_kinds` whose rings share each frame's depth image
// too: those it exported a depth image of, once, when first asked.
@(require_results)
device_depth_export_kinds :: proc(self: ^Device) -> mln_gfx.Export_Kinds {
	sync.once_do_with_data(&self.shared.depth_export_kinds_once, proc(data: rawptr) {
			self := (^Device)(data)
			self.shared.depth_export_kinds = probe_depth_export_kinds(self)
		}, self)
	return self.shared.depth_export_kinds
}

// The formats of the depth and stencil images that frames draw into.
@(require_results)
device_depth_stencil_formats :: proc(self: ^Device) -> (formats: mln_gfx.Depth_Stencil_Formats) {
	for format in mln_gfx.DEPTH_STENCIL_FORMAT_BY_PREFERENCE {
		if .DEPTH_STENCIL_ATTACHMENT in device_optimal_features(self, depth_vk_format(format)) {
			formats += {format}
		}
	}
	return
}

// What images of `format` with optimal tiling can be used for.
@(private)
@(require_results)
device_optimal_features :: proc(self: ^Device, format: vk.Format) -> vk.FormatFeatureFlags {
	properties: vk.FormatProperties
	self.shared.instance.GetPhysicalDeviceFormatProperties(self.shared.physical_device, format, &properties)
	return properties.optimalTilingFeatures
}

// The `VkFormat` of `format`.
@(private)
@(require_results)
depth_vk_format :: proc(format: mln_gfx.Depth_Stencil_Format) -> vk.Format {
	switch format {
	case .Depth24_Stencil8:
		return .D24_UNORM_S8_UINT
	case .Depth32_Float_Stencil8:
		return .D32_SFLOAT_S8_UINT
	}
	return .UNDEFINED
}

// The depth and stencil format that `format` is, if it is one.
@(require_results)
depth_stencil_format :: proc(format: vk.Format) -> (found: mln_gfx.Depth_Stencil_Format, ok: bool) {
	for candidate in mln_gfx.DEPTH_STENCIL_FORMAT_BY_PREFERENCE {
		if depth_vk_format(candidate) == format {
			return candidate, true
		}
	}
	return {}, false
}

// The device's shared pipeline cache, created on first use from the process's or
// the disk cache's seed. Borrowed: valid while a clone of `self` lives.
@(private)
@(require_results)
device_pipeline_cache :: proc(self: ^Device) -> (cache: vk.PipelineCache, result: vk.Result) {
	shared := self.shared
	return device_pipeline_cache_get(&shared.pipeline_cache, &shared.device, &shared.properties)
}
