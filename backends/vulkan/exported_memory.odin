package mln_backends_vulkan

import "core:fmt"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"
import vk "vendor:vulkan"

// Images whose memory the library shares with the host: as dmabufs with a DRM format
// modifier, as opaque file descriptors for another API of the same driver, as Android
// hardware buffers, or as D3D11 textures on Windows.
//
// Each image has memory of its own (a dedicated allocation), which the exported
// file descriptor names, or which is that of a hardware buffer or a D3D11 texture
// (dxgi_windows.odin) that the device imports.

@(private = "file")
DMA_BUF_USAGE :: vk.ImageUsageFlags{.COLOR_ATTACHMENT, .SAMPLED}
@(private = "file")
OPAQUE_FD_USAGE :: vk.ImageUsageFlags{.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}
@(private = "file")
OPAQUE_FD_FORMAT :: vk.Format.R8G8B8A8_UNORM
// The usage and format of a hardware buffer's image: what its
// `AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT` and `_GPU_SAMPLED_IMAGE` allow, and the format
// `AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM`'s.
@(private = "file")
HARDWARE_BUFFER_USAGE :: DMA_BUF_USAGE
@(private = "file")
HARDWARE_BUFFER_FORMAT :: vk.Format.R8G8B8A8_UNORM
// The usage and format of a D3D11 texture's image, the format `DXGI_FORMAT_B8G8R8A8_UNORM`'s.
@(private = "file")
DXGI_USAGE :: DMA_BUF_USAGE
@(private = "file")
DXGI_IMAGE_FORMAT :: vk.Format.B8G8R8A8_UNORM
// The usage of depth images.
@(private = "file")
DEPTH_USAGE :: vk.ImageUsageFlags{.DEPTH_STENCIL_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}

@(private = "file")
dma_buf_vk_format :: proc(fourcc: u32) -> vk.Format {
	return .B8G8R8A8_UNORM if fourcc == mln_gfx.DRM_FORMAT_ARGB8888 else .R8G8B8A8_UNORM
}

// What an exported image is made with.
@(private)
Export_Layout :: union #no_nil {
	Export_Layout_Opaque_Fd,
	Export_Layout_Dma_Buf,
	Export_Layout_Hardware_Buffer,
	Export_Layout_Dxgi,
}
@(private)
Export_Layout_Opaque_Fd :: struct {}
// A dmabuf of `fourcc`, with one of `modifiers`, each of which has the memory
// planes of the same index in `plane_counts`.
@(private)
Export_Layout_Dma_Buf :: struct {
	fourcc:       u32,
	modifiers:    []u64,
	plane_counts: []u32,
}
// The memory of an Android hardware buffer, with the extra `AHARDWAREBUFFER_USAGE_*` bits
// `usage` that the host's reads of it need.
@(private)
Export_Layout_Hardware_Buffer :: struct {
	usage: u64,
}
// The memory of a D3D11 texture.
@(private)
Export_Layout_Dxgi :: struct {}

@(private)
@(require_results)
export_layout_format :: proc(self: Export_Layout) -> vk.Format {
	switch layout in self {
	case Export_Layout_Opaque_Fd:
		return OPAQUE_FD_FORMAT
	case Export_Layout_Dma_Buf:
		return dma_buf_vk_format(layout.fourcc)
	case Export_Layout_Hardware_Buffer:
		return HARDWARE_BUFFER_FORMAT
	case Export_Layout_Dxgi:
		return DXGI_IMAGE_FORMAT
	}
	return .UNDEFINED
}

// How the images of a layout are shared, and the usage that they all have.
@(private = "file")
@(require_results)
export_layout_sharing :: proc(
	self: Export_Layout,
) -> (
	handle_type: vk.ExternalMemoryHandleTypeFlag,
	usage: vk.ImageUsageFlags,
) {
	switch _ in self {
	case Export_Layout_Opaque_Fd:
		return .OPAQUE_FD, OPAQUE_FD_USAGE
	case Export_Layout_Dma_Buf:
		return .DMA_BUF_EXT, DMA_BUF_USAGE
	case Export_Layout_Hardware_Buffer:
		return .ANDROID_HARDWARE_BUFFER_ANDROID, HARDWARE_BUFFER_USAGE
	case Export_Layout_Dxgi:
		return .D3D11_TEXTURE, DXGI_USAGE
	}
	return
}

// Every modifier that the device has for images of `format`. Temp-allocated.
@(private)
device_format_modifiers :: proc(device: ^Device, format: vk.Format) -> []vk.DrmFormatModifierPropertiesEXT {
	instance, physical_device := &device.shared.instance, device.shared.physical_device
	list := vk.DrmFormatModifierPropertiesListEXT {
		sType = .DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT,
	}
	properties := vk.FormatProperties2 {
		sType = .FORMAT_PROPERTIES_2,
		pNext = &list,
	}
	instance.GetPhysicalDeviceFormatProperties2(physical_device, format, &properties)
	modifiers := make([]vk.DrmFormatModifierPropertiesEXT, int(list.drmFormatModifierCount), context.temp_allocator)
	list.pDrmFormatModifierProperties = raw_data(modifiers)
	instance.GetPhysicalDeviceFormatProperties2(physical_device, format, &properties)
	return modifiers[:list.drmFormatModifierCount]
}

// The modifiers of `format` that the device renders into and samples, in at most
// as many memory planes as a dmabuf has. Temp-allocated.
@(private = "file")
device_modifiers :: proc(device: ^Device, format: vk.Format) -> []vk.DrmFormatModifierPropertiesEXT {
	modifiers := device_format_modifiers(device, format)
	kept := 0
	for modifier in modifiers {
		planes := modifier.drmFormatModifierPlaneCount
		if planes >= 1 &&
		   planes <= mln_gfx.DMA_BUF_MAX_PLANES &&
		   modifier.drmFormatModifierTilingFeatures >= {.COLOR_ATTACHMENT, .SAMPLED_IMAGE} {
			modifiers[kept] = modifier
			kept += 1
		}
	}
	return modifiers[:kept]
}

// Whether the device exports an image of `format` and `usage` in memory of
// `handle_type`, with `modifier` for a dmabuf, or imports it where `feature` says so.
@(private = "file")
shares :: proc(
	device: ^Device,
	format: vk.Format,
	usage: vk.ImageUsageFlags,
	handle_type: vk.ExternalMemoryHandleTypeFlag,
	modifier: Maybe(u64) = nil,
	feature := vk.ExternalMemoryFeatureFlag.EXPORTABLE,
) -> bool {
	external_info := vk.PhysicalDeviceExternalImageFormatInfo {
		sType      = .PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO,
		handleType = {handle_type},
	}
	info := vk.PhysicalDeviceImageFormatInfo2 {
		sType  = .PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2,
		pNext  = &external_info,
		format = format,
		type   = .D2,
		tiling = .OPTIMAL,
		usage  = usage,
	}
	modifier_info: vk.PhysicalDeviceImageDrmFormatModifierInfoEXT
	if value, with_modifier := modifier.?; with_modifier {
		modifier_info = {
			sType             = .PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT,
			pNext             = &external_info,
			drmFormatModifier = value,
			sharingMode       = .EXCLUSIVE,
		}
		info.pNext = &modifier_info
		info.tiling = .DRM_FORMAT_MODIFIER_EXT
	}
	external := vk.ExternalImageFormatProperties {
		sType = .EXTERNAL_IMAGE_FORMAT_PROPERTIES,
	}
	properties := vk.ImageFormatProperties2 {
		sType = .IMAGE_FORMAT_PROPERTIES_2,
		pNext = &external,
	}
	shared := device.shared
	result := shared.instance.GetPhysicalDeviceImageFormatProperties2(shared.physical_device, &info, &properties)
	return result == .SUCCESS && feature in external.externalMemoryProperties.externalMemoryFeatures
}

// The layout of dmabufs that the device renders and exports, of the first fourcc
// of `formats` that it does, with each of that fourcc's modifiers that it takes.
// Temp-allocated.
@(private)
@(require_results)
dma_buf_layout :: proc(
	device: ^Device,
	formats: []mln_gfx.Dma_Buf_Format,
) -> (
	layout: Export_Layout_Dma_Buf,
	ok: bool,
) {
	if .Dma_Buf not_in device.shared.features {
		return
	}
	supported :: proc(candidate: ^mln_gfx.Dma_Buf_Format, device: ^Device) -> bool {
		format := dma_buf_vk_format(candidate.fourcc)
		for modifier in device_modifiers(device, format) {
			if modifier.drmFormatModifier == candidate.modifier {
				return shares(device, format, DMA_BUF_USAGE, .DMA_BUF_EXT, candidate.modifier)
			}
		}
		return false
	}
	choice := mln_gfx.choose_dma_buf_format(formats, supported, device, context.temp_allocator) or_return
	layout = {
		fourcc       = choice.fourcc,
		modifiers    = choice.modifiers[:],
		plane_counts = make([]u32, len(choice.modifiers), context.temp_allocator),
	}
	properties := device_modifiers(device, dma_buf_vk_format(choice.fourcc))
	for modifier, i in choice.modifiers {
		layout.plane_counts[i] = 1
		for p in properties {
			if p.drmFormatModifier == modifier {
				layout.plane_counts[i] = p.drmFormatModifierPlaneCount
				break
			}
		}
	}
	return layout, true
}

// The kinds that `device` shares its images in, found by sharing an image of each that
// it says it shares.
@(private)
@(require_results)
probe_export_kinds :: proc(device: ^Device) -> (kinds: mln_gfx.Export_Kinds) {
	extent := vk.Extent2D{1, 1}
	if .External_Memory_Fd in device.shared.features && shares(device, OPAQUE_FD_FORMAT, OPAQUE_FD_USAGE, .OPAQUE_FD) {
		memory, err := exported_memory_make(device, extent, Export_Layout_Opaque_Fd{})
		if err == nil {
			exported_memory_destroy(&memory)
			kinds += {.Opaque_Fd}
		} else {
			support.log_event(
				.Info,
				LOG_TARGET_RENDER,
				"The Vulkan device exports no opaque memory",
				{"error", err.message},
			)
		}
	}
	if .Dma_Buf in device.shared.features {
		modifiers := device_modifiers(device, dma_buf_vk_format(mln_gfx.DRM_FORMAT_ABGR8888))
		formats := make([]mln_gfx.Dma_Buf_Format, len(modifiers), context.temp_allocator)
		for modifier, i in modifiers {
			formats[i] = {mln_gfx.DRM_FORMAT_ABGR8888, modifier.drmFormatModifier}
		}
		if layout, ok := dma_buf_layout(device, formats); ok {
			memory, err := exported_memory_make(device, extent, layout)
			if err == nil {
				exported_memory_destroy(&memory)
				kinds += {.Dma_Buf}
			} else {
				support.log_event(
					.Info,
					LOG_TARGET_RENDER,
					"The Vulkan device exports no dmabufs",
					{"error", err.message},
				)
			}
		}
	}
	if .Android_Hardware_Buffer in device.shared.features &&
	   shares(
		   device,
		   HARDWARE_BUFFER_FORMAT,
		   HARDWARE_BUFFER_USAGE,
		   .ANDROID_HARDWARE_BUFFER_ANDROID,
		   feature = .IMPORTABLE,
	   ) {
		memory, err := exported_memory_make(device, extent, Export_Layout_Hardware_Buffer{})
		if err == nil {
			exported_memory_destroy(&memory)
			kinds += {.Android_Hardware_Buffer}
		} else {
			support.log_event(
				.Info,
				LOG_TARGET_RENDER,
				"The Vulkan device exports no hardware buffers",
				{"error", err.message},
			)
		}
	}
	if .External_Memory_Win32 in device.shared.features &&
	   shares(device, DXGI_IMAGE_FORMAT, DXGI_USAGE, .D3D11_TEXTURE, feature = .IMPORTABLE) {
		memory, err := exported_memory_make(device, extent, Export_Layout_Dxgi{})
		if err == nil {
			exported_memory_destroy(&memory)
			kinds += {.Dxgi_Shared_Handle}
		} else {
			support.log_event(
				.Info,
				LOG_TARGET_RENDER,
				"The Vulkan device shares no D3D11 textures",
				{"error", err.message},
			)
		}
	}
	return
}

// The kinds of `device`'s export kinds that share depth images too, found by
// exporting a depth image of each: only opaque file descriptors, since no
// platform's interchange holds depth.
@(private)
@(require_results)
probe_depth_export_kinds :: proc(device: ^Device) -> mln_gfx.Export_Kinds {
	if .Opaque_Fd not_in device_export_kinds(device) {
		return {}
	}
	format, found := depth_format(device, true)
	if !found {
		return {}
	}
	memory, err := depth_memory_make(device, {1, 1}, format, true)
	if err != nil {
		support.log_event(
			.Info,
			LOG_TARGET_RENDER,
			"The Vulkan device exports no opaque depth memory",
			{"error", err.message},
		)
		return {}
	}
	depth_memory_destroy(&memory)
	return {.Opaque_Fd}
}

// The first format that `device` draws depth and stencil into and samples, and
// exports as opaque memory when `exported`.
@(private)
@(require_results)
depth_format :: proc(device: ^Device, exported: bool) -> (format: vk.Format, ok: bool) {
	supported := device_depth_stencil_formats(device)
	for candidate in mln_gfx.DEPTH_STENCIL_FORMAT_BY_PREFERENCE {
		format = depth_vk_format(candidate)
		if candidate in supported &&
		   .SAMPLED_IMAGE in device_optimal_features(device, format) &&
		   (!exported || shares(device, format, DEPTH_USAGE, .OPAQUE_FD)) {
			return format, true
		}
	}
	return .UNDEFINED, false
}

// An image, its own memory and a view of it, whose handles are null until they
// are made.
@(private)
Dedicated_Image :: struct {
	device: ^Vulkan_Device, // Borrowed: valid until the `Device` is destroyed.
	image:  vk.Image, // Owned.
	view:   vk.ImageView, // Owned.
	memory: vk.DeviceMemory, // Owned.
}

// Frees what was made of it, which no command that hasn't finished uses.
@(private)
dedicated_image_destroy :: proc(self: ^Dedicated_Image) {
	vulkan := self.device
	if self.view != 0 {
		vulkan.DestroyImageView(vulkan.handle, self.view, nil)
	}
	if self.image != 0 {
		vulkan.DestroyImage(vulkan.handle, self.image, nil)
	}
	if self.memory != 0 {
		vulkan.FreeMemory(vulkan.handle, self.memory, nil)
	}
	self^ = {}
}

// Allocates memory of `type_index` and `size` bytes for the image alone, and binds
// it. `handle_type` is how it is exported, if it is. `name` is the image's in the
// errors, such as "depth".
@(private)
@(require_results)
dedicated_image_allocate :: proc(
	self: ^Dedicated_Image,
	size: vk.DeviceSize,
	type_index: u32,
	handle_type: Maybe(vk.ExternalMemoryHandleTypeFlag),
	name: string,
) -> mln_gfx.Error {
	vulkan := self.device
	dedicated := vk.MemoryDedicatedAllocateInfo {
		sType = .MEMORY_DEDICATED_ALLOCATE_INFO,
		image = self.image,
	}
	export := vk.ExportMemoryAllocateInfo {
		sType = .EXPORT_MEMORY_ALLOCATE_INFO,
	}
	if type, exported := handle_type.?; exported {
		export.handleTypes = {type}
		dedicated.pNext = &export
	}
	info := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		pNext           = &dedicated,
		allocationSize  = size,
		memoryTypeIndex = type_index,
	}
	if result := vulkan.AllocateMemory(vulkan.handle, &info, nil, &self.memory); result != .SUCCESS {
		return mln_gfx.error_failedf("Allocating %s memory failed: %s", name, result_string(result))
	}
	if result := vulkan.BindImageMemory(vulkan.handle, self.image, self.memory, 0); result != .SUCCESS {
		return mln_gfx.error_failedf("Binding %s memory failed: %s", name, result_string(result))
	}
	return nil
}

// Makes the view of the image, which is bound to its memory.
@(private)
@(require_results)
dedicated_image_create_view :: proc(
	self: ^Dedicated_Image,
	format: vk.Format,
	aspect: vk.ImageAspectFlags,
	name: string,
) -> mln_gfx.Error {
	info := vk.ImageViewCreateInfo {
		sType = .IMAGE_VIEW_CREATE_INFO,
		image = self.image,
		viewType = .D2,
		format = format,
		subresourceRange = {aspectMask = aspect, levelCount = 1, layerCount = 1},
	}
	if result := self.device.CreateImageView(self.device.handle, &info, nil, &self.view); result != .SUCCESS {
		return mln_gfx.error_failedf("Creating %s view failed: %s", name, result_string(result))
	}
	return nil
}

// A create info of a 2D image with one level, one layer and one sample.
@(private)
@(require_results)
image_info_2d :: proc(extent: vk.Extent2D, format: vk.Format, usage: vk.ImageUsageFlags) -> vk.ImageCreateInfo {
	return {
		sType = .IMAGE_CREATE_INFO,
		imageType = .D2,
		format = format,
		extent = {extent.width, extent.height, 1},
		mipLevels = 1,
		arrayLayers = 1,
		samples = {._1},
		tiling = .OPTIMAL,
		usage = usage,
		sharingMode = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
}

// The memory types of the device's GPU.
@(private)
@(require_results)
device_memory_properties :: proc(device: ^Device) -> (properties: vk.PhysicalDeviceMemoryProperties) {
	device.shared.instance.GetPhysicalDeviceMemoryProperties(device.shared.physical_device, &properties)
	return
}

// A depth and stencil image with memory of its own, exported as an opaque file
// descriptor or not, and a view of both its aspects. Free it with
// `depth_memory_destroy`.
@(private)
Depth_Memory :: struct {
	using objects: Dedicated_Image,
	format:        vk.Format,
	export:        Maybe(mln_gfx.Exported_Image), // Owned.
}

// `depth_format` gives a `format` that the device takes.
@(private)
@(require_results)
depth_memory_make :: proc(
	device: ^Device,
	extent: vk.Extent2D,
	format: vk.Format,
	exported: bool,
	allocator := context.allocator,
) -> (
	memory: Depth_Memory,
	err: mln_gfx.Error,
) {
	vulkan := &device.shared.device
	memory = {
		objects = {device = vulkan},
		format = format,
	}
	defer if err != nil {
		depth_memory_destroy(&memory)
	}
	external := vk.ExternalMemoryImageCreateInfo {
		sType       = .EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
		handleTypes = {.OPAQUE_FD},
	}
	info := image_info_2d(extent, format, DEPTH_USAGE)
	handle_type: Maybe(vk.ExternalMemoryHandleTypeFlag)
	if exported {
		info.pNext = &external
		handle_type = .OPAQUE_FD
	}
	if result := vulkan.CreateImage(vulkan.handle, &info, nil, &memory.image); result != .SUCCESS {
		return memory, mln_gfx.error_failedf("Creating a depth image failed: %s", result_string(result))
	}
	requirements: vk.MemoryRequirements
	vulkan.GetImageMemoryRequirements(vulkan.handle, memory.image, &requirements)
	type_index, found := memory_type(requirements.memoryTypeBits, device_memory_properties(device), false)
	if !found {
		return memory, mln_gfx.error_failed("No memory type takes the depth image")
	}
	dedicated_image_allocate(&memory.objects, requirements.size, type_index, handle_type, "depth") or_return
	if exported {
		fd := export_fd(device, memory.memory, .OPAQUE_FD, "depth image", allocator) or_return
		memory.export = mln_gfx.Exported_Image_Opaque_Fd {
			fd              = fd,
			allocation_size = u64(requirements.size),
			dedicated       = true,
			format          = u32(format),
		}
	}
	dedicated_image_create_view(&memory.objects, format, {.DEPTH, .STENCIL}, "a depth") or_return
	return memory, nil
}

// Frees the image, which no frame that hasn't finished draws into. The export's
// descriptor stays open for who else holds it.
@(private)
depth_memory_destroy :: proc(self: ^Depth_Memory) {
	if export, exported := &self.export.?; exported {
		mln_gfx.exported_image_destroy(export)
	}
	dedicated_image_destroy(&self.objects)
	self^ = {}
}

// A color image with memory of its own, exported to the host, and a view of it.
// Free it with `exported_memory_destroy`.
@(private)
Exported_Memory :: struct {
	using objects:   Dedicated_Image,
	// The hardware buffer, or the D3D11 texture, whose memory the image has, if it has one's.
	hardware_buffer: mln_gfx.Hardware_Buffer, // Owned.
	texture:         Shared_Texture, // Owned.
	export:          mln_gfx.Exported_Image, // Owned; a buffer or NT handle is one of the above's.
}

// `extra_usage` adds to the usage that images of `layout` have.
@(private)
@(require_results)
exported_memory_make :: proc(
	device: ^Device,
	extent: vk.Extent2D,
	layout: Export_Layout,
	extra_usage := vk.ImageUsageFlags{},
	allocator := context.allocator,
) -> (
	memory: Exported_Memory,
	err: mln_gfx.Error,
) {
	vulkan := &device.shared.device
	memory.device = vulkan
	defer if err != nil {
		exported_memory_destroy(&memory)
	}
	format := export_layout_format(layout)
	dma_buf, is_dma_buf := layout.(Export_Layout_Dma_Buf)
	handle_type, usage := export_layout_sharing(layout)
	external := vk.ExternalMemoryImageCreateInfo {
		sType       = .EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
		handleTypes = {handle_type},
	}
	modifiers := vk.ImageDrmFormatModifierListCreateInfoEXT {
		sType                  = .IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
		drmFormatModifierCount = u32(len(dma_buf.modifiers)),
		pDrmFormatModifiers    = raw_data(dma_buf.modifiers),
	}
	info := image_info_2d(extent, format, usage + extra_usage)
	info.pNext = &external
	if is_dma_buf {
		external.pNext = &modifiers
		info.tiling = .DRM_FORMAT_MODIFIER_EXT
	}
	if result := vulkan.CreateImage(vulkan.handle, &info, nil, &memory.image); result != .SUCCESS {
		return memory, mln_gfx.error_failedf("Creating an exported image failed: %s", result_string(result))
	}

	modifier: u64
	plane_layouts: [mln_gfx.DMA_BUF_MAX_PLANES]vk.SubresourceLayout
	plane_count: int
	if is_dma_buf {
		loader, has_modifiers := &device.shared.drm_format_modifier.?
		if !has_modifiers {
			return memory, mln_gfx.error_unsupported("the Vulkan device has no DRM format modifiers")
		}
		chosen := vk.ImageDrmFormatModifierPropertiesEXT {
			sType = .IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT,
		}
		result := loader.GetImageDrmFormatModifierPropertiesEXT(vulkan.handle, memory.image, &chosen)
		if result != .SUCCESS {
			return memory, mln_gfx.error_failedf("Reading the dmabuf's modifier failed: %s", result_string(result))
		}
		modifier = chosen.drmFormatModifier
		index, found := slice.linear_search(dma_buf.modifiers, modifier)
		if !found {
			return memory, mln_gfx.error_failed("Vulkan chose a modifier that the ring lacks")
		}
		plane_count = int(dma_buf.plane_counts[index])
		ASPECTS := [mln_gfx.DMA_BUF_MAX_PLANES]vk.ImageAspectFlag {
			.MEMORY_PLANE_0_EXT,
			.MEMORY_PLANE_1_EXT,
			.MEMORY_PLANE_2_EXT,
			.MEMORY_PLANE_3_EXT,
		}
		for aspect, i in ASPECTS[:plane_count] {
			plane := vk.ImageSubresource {
				aspectMask = {aspect},
			}
			vulkan.GetImageSubresourceLayout(vulkan.handle, memory.image, &plane, &plane_layouts[i])
		}
	}

	if hardware_buffer, is_hardware_buffer := layout.(Export_Layout_Hardware_Buffer); is_hardware_buffer {
		// Android alone gives the size of a hardware buffer's memory: the image has no
		// requirements before it is bound.
		exported_memory_import_hardware_buffer(&memory, device, extent, hardware_buffer.usage) or_return
		dedicated_image_create_view(&memory.objects, format, {.COLOR}, "a") or_return
		return memory, nil
	}
	requirements: vk.MemoryRequirements
	vulkan.GetImageMemoryRequirements(vulkan.handle, memory.image, &requirements)
	if _, is_dxgi := layout.(Export_Layout_Dxgi); is_dxgi {
		exported_memory_import_dxgi(&memory, device, extent, requirements) or_return
		dedicated_image_create_view(&memory.objects, format, {.COLOR}, "a") or_return
		return memory, nil
	}
	linear := is_dma_buf && modifier == mln_gfx.DRM_FORMAT_MOD_LINEAR
	type_index, type_found := memory_type(requirements.memoryTypeBits, device_memory_properties(device), linear)
	if !type_found {
		return memory, mln_gfx.error_failed("No memory type takes the exported image")
	}
	dedicated_image_allocate(&memory.objects, requirements.size, type_index, handle_type, "exported") or_return
	fd := export_fd(device, memory.memory, handle_type, "image", allocator) or_return
	if is_dma_buf {
		planes := make([dynamic]mln_gfx.Export_Dma_Buf_Plane, 0, plane_count, allocator)
		for plane in plane_layouts[:plane_count] {
			append(
				&planes,
				mln_gfx.Export_Dma_Buf_Plane {
					fd = support.arc_clone(fd),
					offset = u32(plane.offset),
					stride = u32(plane.rowPitch),
				},
			)
		}
		support.arc_release(fd)
		memory.export = mln_gfx.Exported_Image_Dma_Buf {
			fourcc   = dma_buf.fourcc,
			modifier = modifier,
			planes   = planes,
		}
	} else {
		memory.export = mln_gfx.Exported_Image_Opaque_Fd {
			fd              = fd,
			allocation_size = u64(requirements.size),
			dedicated       = true,
			format          = u32(format),
		}
	}
	dedicated_image_create_view(&memory.objects, format, {.COLOR}, "a") or_return
	return memory, nil
}

// Frees the image, which no frame that hasn't finished uses. The export's
// descriptor stays open for who else holds it.
@(private)
exported_memory_destroy :: proc(self: ^Exported_Memory) {
	#partial switch _ in self.export {
	case mln_gfx.Exported_Image_Dma_Buf, mln_gfx.Exported_Image_Opaque_Fd:
		mln_gfx.exported_image_destroy(&self.export)
	}
	dedicated_image_destroy(&self.objects)
	mln_gfx.hardware_buffer_release(self.hardware_buffer)
	shared_texture_destroy(&self.texture)
	self^ = {}
}

// Binds the image of `self` to the memory of a hardware buffer of `extent` with the extra
// `usage` bits, which it keeps, and names the buffer in `export`.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` where the device imports no hardware buffers,
// and with `mln_gfx.Error_Kind.Failed` when the buffer can't be made or imported.
@(private = "file")
@(require_results)
exported_memory_import_hardware_buffer :: proc(
	self: ^Exported_Memory,
	device: ^Device,
	extent: vk.Extent2D,
	usage: u64,
) -> mln_gfx.Error {
	self.hardware_buffer = mln_gfx.hardware_buffer_allocate({extent.width, extent.height}, usage) or_return
	dedicated_image_import_hardware_buffer(&self.objects, device, self.hardware_buffer) or_return
	self.export = mln_gfx.Exported_Image_Android_Hardware_Buffer {
		buffer = u64(uintptr(self.hardware_buffer)),
	}
	return nil
}

// An image over `source`'s memory for one copy from it, without a view. Free it with
// `dedicated_image_destroy` once the copy is done; the memory keeps the buffer.
//
// Fails as `dedicated_image_import_hardware_buffer` does.
@(private)
@(require_results)
hardware_buffer_copy_source :: proc(
	device: ^Device,
	source: ^mln_gfx.Hardware_Buffer_Image,
) -> (
	image: Dedicated_Image,
	err: mln_gfx.Error,
) {
	vulkan := &device.shared.device
	image.device = vulkan
	external := vk.ExternalMemoryImageCreateInfo {
		sType       = .EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
		handleTypes = {.ANDROID_HARDWARE_BUFFER_ANDROID},
	}
	info := image_info_2d({source.size.width, source.size.height}, HARDWARE_BUFFER_FORMAT, {.TRANSFER_SRC, .SAMPLED})
	info.pNext = &external
	result := vulkan.CreateImage(vulkan.handle, &info, nil, &image.image)
	if device_note_loss(device, "creating a hardware buffer's image", result) != .SUCCESS {
		return {}, mln_gfx.error_failedf("Creating a hardware buffer's image failed: %s", result_string(result))
	}
	if err = dedicated_image_import_hardware_buffer(&image, device, source.buffer); err != nil {
		dedicated_image_destroy(&image)
	}
	return image, err
}

// Binds the image of `self`, which is made for hardware buffers, to the memory of `buffer`,
// a live one that the memory then keeps.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` where the device imports no hardware buffers,
// and with `mln_gfx.Error_Kind.Failed` when Vulkan can't import this one.
@(private = "file")
@(require_results)
dedicated_image_import_hardware_buffer :: proc(
	self: ^Dedicated_Image,
	device: ^Device,
	buffer: mln_gfx.Hardware_Buffer,
) -> mln_gfx.Error {
	loader, imports := &device.shared.android_hardware_buffer.?
	if !imports {
		return mln_gfx.error_unsupported("the Vulkan device imports no hardware buffers")
	}
	buffer := (^vk.AHardwareBuffer)(buffer)
	vulkan := self.device
	properties := vk.AndroidHardwareBufferPropertiesANDROID {
		sType = .ANDROID_HARDWARE_BUFFER_PROPERTIES_ANDROID,
	}
	result := loader.GetAndroidHardwareBufferPropertiesANDROID(vulkan.handle, buffer, &properties)
	if device_note_loss(device, "reading a hardware buffer's properties", result) != .SUCCESS {
		return mln_gfx.error_failedf("Reading the hardware buffer's properties failed: %s", result_string(result))
	}
	type_index, found := memory_type(properties.memoryTypeBits, device_memory_properties(device), false)
	if !found {
		return mln_gfx.error_failed("No memory type takes the hardware buffer")
	}
	// A hardware buffer's image must have the buffer as its own memory.
	dedicated := vk.MemoryDedicatedAllocateInfo {
		sType = .MEMORY_DEDICATED_ALLOCATE_INFO,
		image = self.image,
	}
	import_ := vk.ImportAndroidHardwareBufferInfoANDROID {
		sType  = .IMPORT_ANDROID_HARDWARE_BUFFER_INFO_ANDROID,
		pNext  = &dedicated,
		buffer = buffer,
	}
	info := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		pNext           = &import_,
		allocationSize  = properties.allocationSize,
		memoryTypeIndex = type_index,
	}
	result = vulkan.AllocateMemory(vulkan.handle, &info, nil, &self.memory)
	if device_note_loss(device, "importing a hardware buffer", result) != .SUCCESS {
		return mln_gfx.error_failedf("Importing the hardware buffer failed: %s", result_string(result))
	}
	result = vulkan.BindImageMemory(vulkan.handle, self.image, self.memory, 0)
	if device_note_loss(device, "binding a hardware buffer", result) != .SUCCESS {
		return mln_gfx.error_failedf("Binding the hardware buffer failed: %s", result_string(result))
	}
	return nil
}

// The file descriptor that names `memory`, which was allocated for export as
// `handle_type`. `name` is what it is the memory of, in the error.
@(private = "file")
export_fd :: proc(
	device: ^Device,
	memory: vk.DeviceMemory,
	handle_type: vk.ExternalMemoryHandleTypeFlag,
	name: string,
	allocator := context.allocator,
) -> (
	fd: ^mln_gfx.Shared_Fd,
	err: mln_gfx.Error,
) {
	loader, exports_memory := &device.shared.memory_fd.?
	if !exports_memory {
		return nil, mln_gfx.error_unsupported("the Vulkan device exports no memory")
	}
	info := vk.MemoryGetFdInfoKHR {
		sType      = .MEMORY_GET_FD_INFO_KHR,
		memory     = memory,
		handleType = {handle_type},
	}
	raw: i32
	if result := loader.GetMemoryFdKHR(device.shared.device.handle, &info, &raw); result != .SUCCESS {
		return nil, mln_gfx.error_failedf("Exporting the %s's memory failed: %s", name, result_string(result))
	}
	return mln_gfx.shared_fd_create(platform.FD(raw), allocator), nil
}

// The memory type that `allowed` allows for an image: local to the device, and when
// `linear`, for a dmabuf that a reader can map, one that the CPU maps too.
@(private)
@(require_results)
memory_type :: proc(allowed: u32, types: vk.PhysicalDeviceMemoryProperties, linear: bool) -> (index: u32, ok: bool) {
	types := types
	find :: proc(
		allowed: u32,
		types: ^vk.PhysicalDeviceMemoryProperties,
		flags: vk.MemoryPropertyFlags,
	) -> (
		index: u32,
		ok: bool,
	) {
		for i in 0 ..< types.memoryTypeCount {
			if allowed & (1 << i) != 0 && types.memoryTypes[i].propertyFlags >= flags {
				return i, true
			}
		}
		return 0, false
	}
	if linear {
		for flags in ([2]vk.MemoryPropertyFlags{{.DEVICE_LOCAL, .HOST_VISIBLE}, {.HOST_VISIBLE}}) {
			if index, ok = find(allowed, &types, flags); ok {
				return
			}
		}
	}
	if index, ok = find(allowed, &types, {.DEVICE_LOCAL}); ok {
		return
	}
	return find(allowed, &types, {})
}

// An `R8G8B8A8_UNORM` image that copies can read too, whose memory is exported as
// `export` says.
//
// Fails with `Error_Kind.Unsupported` for a kind or format that the device doesn't
// export. Returns memory from `allocator`; free it with `exported_memory_destroy`.
@(private)
@(require_results)
exported_memory_make_rgba8 :: proc(
	device: ^Device,
	size: mln_gfx.Size,
	export: Vulkan_Export,
	allocator := context.allocator,
) -> (
	memory: Exported_Memory,
	err: mln_gfx.Error,
) {
	kind := vulkan_export_kind(export)
	if kind not_in device_export_kinds(device) {
		name, _ := strings.remove_all(fmt.tprint(kind), "_", context.temp_allocator)
		return {}, mln_gfx.error_unsupportedf("the Vulkan device exports no %s", name)
	}
	layout: Export_Layout
	switch e in export {
	case Vulkan_Export_Opaque_Fd:
		layout = Export_Layout_Opaque_Fd{}
	case Vulkan_Export_Dma_Buf:
		formats := make([dynamic]mln_gfx.Dma_Buf_Format, context.temp_allocator)
		for format in e {
			if format.fourcc == mln_gfx.DRM_FORMAT_ABGR8888 {
				append(&formats, format)
			}
		}
		if len(e) == 0 {
			append(&formats, mln_gfx.Dma_Buf_Format{mln_gfx.DRM_FORMAT_ABGR8888, mln_gfx.DRM_FORMAT_MOD_LINEAR})
		}
		dma_buf, ok := dma_buf_layout(device, formats[:])
		if !ok {
			return {}, mln_gfx.error_unsupported("no RGBA8 (ABGR8888) dmabuf format is supported")
		}
		layout = dma_buf
	case Vulkan_Export_Android_Hardware_Buffer:
		layout = Export_Layout_Hardware_Buffer{e.usage}
	}
	return exported_memory_make(device, {size.width, size.height}, layout, {.TRANSFER_SRC}, allocator)
}
