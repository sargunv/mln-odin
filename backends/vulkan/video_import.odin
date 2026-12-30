package mln_backends_vulkan

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"
import vk "vendor:vulkan"

// Video frames in dmabufs as sampled images: each plane becomes a Vulkan image laid out
// by its DRM format modifier, acquired from `VK_QUEUE_FAMILY_FOREIGN_EXT` in `GENERAL`
// layout after waiting on one sync file per distinct backing dmabuf.

// Planes of one frame share the decoder's fences until the first successful submit. Only
// pending frames participate in acquire barriers.
@(private)
Pending_Import :: struct {
	images: [dynamic]vk.Image, // Owned; the images are their textures'.
	waits:  [dynamic]vk.Semaphore, // Owned, with each semaphore.
}

@(private = "file")
pending_import_destroy :: proc(self: ^Pending_Import) {
	delete(self.images)
	delete(self.waits)
	self^ = {}
}

// The planes that the next submit acquires and releases.
@(private)
Video_Sync :: struct {
	pending:  [dynamic]Pending_Import, // Owned.
	releases: [dynamic]vk.Image, // Owned; the images are garbage's.
}

@(private)
@(require_results)
video_sync_make :: proc(allocator := context.allocator) -> Video_Sync {
	return {pending = make([dynamic]Pending_Import, allocator), releases = make([dynamic]vk.Image, allocator)}
}

// Frees the lists, not the semaphores, which are the device's.
@(private)
video_sync_destroy :: proc(self: ^Video_Sync) {
	support.destroy_list(&self.pending, pending_import_destroy)
	delete(self.releases)
	self^ = {}
}

// Has the next submit acquire `planes` once `waits` are signaled. Takes ownership of
// `waits`.
@(private)
video_sync_add :: proc(self: ^Video_Sync, planes: []Plane, waits: [dynamic]vk.Semaphore) {
	images := make([dynamic]vk.Image, 0, len(planes), self.pending.allocator)
	for plane in planes {
		append(&images, plane.image)
	}
	append(&self.pending, Pending_Import{images, waits})
}

// The images that the next submit acquires. Returns memory from `allocator`.
@(private)
@(require_results)
video_sync_acquires :: proc(self: ^Video_Sync, allocator := context.allocator) -> []vk.Image {
	images := make([dynamic]vk.Image, allocator)
	for frame in self.pending {
		append(&images, ..frame.images[:])
	}
	return images[:]
}

// The semaphores that the next submit waits for. Returns memory from `allocator`.
@(private)
@(require_results)
video_sync_waits :: proc(self: ^Video_Sync, allocator := context.allocator) -> []vk.Semaphore {
	semaphores := make([dynamic]vk.Semaphore, allocator)
	for frame in self.pending {
		append(&semaphores, ..frame.waits[:])
	}
	return semaphores[:]
}

// Forgets the plane of `image`; false for one that a submit acquired already. The final
// discarded plane of a frame hands the frame's unsubmitted semaphores to the caller, who
// frees `waits`, and with it owns each semaphore.
@(private)
@(require_results)
video_sync_discard :: proc(self: ^Video_Sync, image: vk.Image) -> (waits: [dynamic]vk.Semaphore, pending: bool) {
	for &frame, i in self.pending {
		index := slice.linear_search(frame.images[:], image) or_continue
		ordered_remove(&frame.images, index)
		if len(frame.images) == 0 {
			waits = frame.waits
			delete(frame.images)
			unordered_remove(&self.pending, i)
		}
		return waits, true
	}
	return {}, false
}

// One imported dmabuf plane, destroyed once the GPU no longer reads it.
@(private)
Plane :: struct {
	image:     vk.Image, // Owned.
	memory:    vk.DeviceMemory, // Owned.
	view:      vk.ImageView, // Owned.
	format:    mln_gfx.Texture_Format,
	vk_format: vk.Format,
	size:      mln_gfx.Size,
}

// Destroys the plane's Vulkan objects, which no pending work uses.
@(private)
plane_destroy :: proc(self: ^Plane, device: ^Vulkan_Device) {
	device.DestroyImageView(device.handle, self.view, nil)
	device.DestroyImage(device.handle, self.image, nil)
	device.FreeMemory(device.handle, self.memory, nil)
	self^ = {}
}

// The error of `what`, which returned `result`, for a frame that `device` may not take;
// nil where it succeeded. Records that the device was lost when it says so. Its text lives in temp memory.
@(private = "file")
@(require_results)
import_error :: proc(device: ^Device, what: string, result: vk.Result) -> mln_gfx.Gpu_Error {
	#partial switch device_note_loss(device, what, result) {
	case .SUCCESS:
		return nil
	case .ERROR_OUT_OF_HOST_MEMORY, .ERROR_OUT_OF_DEVICE_MEMORY:
		return mln_gfx.Gpu_Error_Out_Of_Memory(fmt.tprintf("%s: %s", what, result_string(result)))
	case .ERROR_DEVICE_LOST:
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", what, result_string(result)))
	}
	return mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s: %s", what, result_string(result)))
}

// `DRM_FORMAT_MOD_INVALID`: a layout that only the driver knows.
@(private = "file")
DRM_FORMAT_MOD_INVALID :: u64(0x00ff_ffff_ffff_ffff)

// How the view of a plane of `format` reads its channels.
@(private)
@(require_results)
plane_components :: proc(format: mln_gfx.Dma_Buf_Plane_Format) -> vk.ComponentMapping {
	return {a = .ONE if format.opaque_alpha else .IDENTITY}
}

// Imports dmabufs, with `VK_EXT_external_memory_dma_buf` and
// `VK_EXT_image_drm_format_modifier`, an image for each plane.
@(private)
vulkan_gpu_import_sampled_planes :: proc(
	gpu: ^mln_gfx.Gpu,
	source: ^mln_gfx.Gpu_Image,
	allocator: runtime.Allocator,
) -> (
	planes: mln_gfx.Imported_Planes,
	err: mln_gfx.Gpu_Error,
) {
	when UNIX {
		self := container_of(gpu, Vulkan_Gpu, "gpu")
		if frame, is_frame := mln_gfx.as_gpu_frame(source); is_frame {
			switch &f in frame {
			case mln_gfx.Gpu_Frame_Dma_Buf:
				return vulkan_gpu_import_dma_buf(self, &f, source, allocator)
			case mln_gfx.Gpu_Frame_Cv_Pixel_Buffer, mln_gfx.Gpu_Frame_Dxgi_Shared_Handle:
				kind := mln_gfx.gpu_frame_kind(frame)
				return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("importing %s video frames", kind))
			}
		}
	}
	return {}, mln_gfx.Gpu_Error_Unsupported("importing external planes on Vulkan")
}

// Imports the planes of `frame` as sampled textures that hold `keep_alive`; the next
// successful submit acquires them from `VK_QUEUE_FAMILY_FOREIGN_EXT` after the decoder's
// sync-file fences.
@(private = "file")
vulkan_gpu_import_dma_buf :: proc(
	self: ^Vulkan_Gpu,
	frame: ^mln_gfx.Gpu_Frame_Dma_Buf,
	keep_alive: ^mln_gfx.Gpu_Image,
	allocator: runtime.Allocator,
) -> (
	planes: mln_gfx.Imported_Planes,
	err: mln_gfx.Gpu_Error,
) {
	layout, imported, semaphores := import_dma_buf(self, frame) or_return
	video_sync_add(&self.video, imported[:], semaphores)
	planes = {
		layout = layout,
		planes = make([dynamic]mln_gfx.Texture_Id, 0, len(imported), allocator),
		color  = frame.color,
	}
	for plane in imported {
		texture := Texture {
			image = Image_Video{plane, support.arc_clone(keep_alive)},
			format = plane.format,
			vk_format = plane.vk_format,
			size = plane.size,
			usage = {sampled = true},
			aspect = {.COLOR},
			mip_levels = 1,
			sample_count = 1,
			layout = .SHADER_READ_ONLY_OPTIMAL,
			waits = make([dynamic]Texture_Wait, self.allocator),
		}
		append(&planes.planes, mln_gfx.slot_map_insert(&self.textures, texture))
	}
	return planes, nil
}

// Imports the planes of a dmabuf frame along with one temporary sync-file wait semaphore
// per distinct backing dmabuf. The planes live in temp memory; the caller owns each, and
// the semaphores.
@(private = "file")
import_dma_buf :: proc(
	self: ^Vulkan_Gpu,
	frame: ^mln_gfx.Gpu_Frame_Dma_Buf,
) -> (
	layout: mln_gfx.Plane_Layout,
	imported: [dynamic]Plane,
	semaphores: [dynamic]vk.Semaphore,
	err: mln_gfx.Gpu_Error,
) {
	shared := self.device.shared
	memory_fd, imports_memory := &shared.memory_fd.?
	semaphore_fd, imports_semaphores := &shared.semaphore_fd.?
	if !imports_memory ||
	   !imports_semaphores ||
	   !(shared.features >= {.Dma_Buf, .Foreign_Queue_Family, .Import_Sync_Fd}) {
		err = mln_gfx.Gpu_Error_Unsupported("dmabufs on this Vulkan device")
		return
	}
	if frame.modifier == DRM_FORMAT_MOD_INVALID {
		err = mln_gfx.Gpu_Error_Unsupported("dmabufs of an implicit layout on Vulkan")
		return
	}
	formats: []mln_gfx.Dma_Buf_Plane_Format
	layout, formats = mln_gfx.validate_dma_buf(frame.fourcc, frame.modifier, frame.size, len(frame.planes)) or_return
	fds, shares := distinct_plane_fds(frame.planes[:]) or_return
	if len(formats) > 1 && frame.modifier != mln_gfx.DRM_FORMAT_MOD_LINEAR && shares {
		text := fmt.tprintf("shared-buffer tiled dmabuf with the modifier %#x", frame.modifier)
		err = mln_gfx.Gpu_Error_Unsupported(text)
		return
	}

	imported = make([dynamic]Plane, 0, len(formats), context.temp_allocator)
	defer if err != nil {
		// No submission references these planes.
		for &plane in imported {
			plane_destroy(&plane, &shared.device)
		}
		imported = {}
	}
	for &plane, i in frame.planes {
		size := mln_gfx.dma_buf_plane_format_size(formats[i], frame.size)
		append(&imported, import_plane(self, memory_fd, &plane, formats[i], frame.modifier, size) or_return)
	}
	semaphores = import_sync_semaphores(&self.device, semaphore_fd, fds, self.allocator) or_return
	return layout, imported, semaphores, nil
}

// The descriptors of the distinct dmabufs that back `planes`, and whether any two planes
// share one. Borrowed from `planes`, in temp memory.
@(private = "file")
distinct_plane_fds :: proc(
	planes: []mln_gfx.Video_Dma_Buf_Plane,
) -> (
	fds: []platform.FD,
	shares: bool,
	err: mln_gfx.Gpu_Error,
) {
	seen := make([dynamic]platform.FD_Identity, 0, len(planes), context.temp_allocator)
	distinct_fds := make([dynamic]platform.FD, 0, len(planes), context.temp_allocator)
	for plane in planes {
		identity, failed := platform.fd_identity(plane.fd)
		if failed != platform.NO_ERROR {
			return nil, false, mln_gfx.Gpu_Error_Unsupported("identifying a dmabuf plane")
		}
		if slice.contains(seen[:], identity) {
			shares = true
		} else {
			append(&seen, identity)
			append(&distinct_fds, plane.fd)
		}
	}
	return distinct_fds[:], shares, nil
}

// One temporary `SYNC_FD` wait semaphore for each of `fds`, distinct dmabufs. The caller
// owns the list, of memory from `allocator`, and each semaphore.
@(private = "file")
import_sync_semaphores :: proc(
	device: ^Device,
	semaphore_fd: ^Semaphore_Fd_Device,
	fds: []platform.FD,
	allocator: runtime.Allocator,
) -> (
	semaphores: [dynamic]vk.Semaphore,
	err: mln_gfx.Gpu_Error,
) {
	vulkan := &device.shared.device
	semaphores = make([dynamic]vk.Semaphore, 0, len(fds), allocator)
	defer if err != nil {
		// None of these semaphores were submitted.
		for semaphore in semaphores {
			vulkan.DestroySemaphore(vulkan.handle, semaphore, nil)
		}
		delete(semaphores)
		semaphores = {}
	}
	for fd in fds {
		sync_file, failed := platform.dma_buf_export_sync_file(fd)
		if failed != platform.NO_ERROR {
			reason := os_error_text(failed)
			text := fmt.tprintf("exporting a dmabuf sync file: %s", reason)
			return semaphores, mln_gfx.Gpu_Error_Unsupported(text)
		}
		info := vk.SemaphoreCreateInfo {
			sType = .SEMAPHORE_CREATE_INFO,
		}
		semaphore: vk.Semaphore
		result := vulkan.CreateSemaphore(vulkan.handle, &info, nil, &semaphore)
		if device_note_loss(device, "creating a video frame's semaphore", result) != .SUCCESS {
			platform.fd_close(sync_file)
			return semaphores, vk_error("the video frame's semaphore", result)
		}
		append(&semaphores, semaphore)
		result = import_sync_file(vulkan, semaphore_fd, semaphore, sync_file)
		if result != .SUCCESS {
			platform.fd_close(sync_file)
			return semaphores, import_error(device, "importing a dmabuf sync file", result)
		}
	}
	return semaphores, nil
}

// The properties of `modifier` for images of `format`, if the device supports it.
@(private = "file")
drm_format_modifier_properties :: proc(
	device: ^Device,
	format: vk.Format,
	modifier: u64,
) -> (
	found: vk.DrmFormatModifierPropertiesEXT,
	ok: bool,
) {
	for properties in device_format_modifiers(device, format) {
		if properties.drmFormatModifier == modifier {
			return properties, true
		}
	}
	return {}, false
}

// The image of the plane `dmabuf` of `size`, which the caller owns.
@(private = "file")
import_plane :: proc(
	self: ^Vulkan_Gpu,
	memory_fd: ^Memory_Fd_Device,
	dmabuf: ^mln_gfx.Video_Dma_Buf_Plane,
	plane_format: mln_gfx.Dma_Buf_Plane_Format,
	modifier: u64,
	size: mln_gfx.Size,
) -> (
	plane: Plane,
	err: mln_gfx.Gpu_Error,
) {
	shared := self.device.shared
	vulkan := &shared.device
	format := vulkan_gpu_vk_format(self, plane_format.format)
	plane = {
		format    = plane_format.format,
		vk_format = format,
		size      = size,
	}
	defer if err != nil {
		plane_destroy(&plane, vulkan)
	}
	unsupported :: proc(format: vk.Format, modifier: u64, what: string) -> mln_gfx.Gpu_Error {
		text := fmt.tprintf("a %v dmabuf plane with the modifier %#x: %s", format, modifier, what)
		return mln_gfx.Gpu_Error_Unsupported(text)
	}
	properties, supported := drm_format_modifier_properties(&self.device, format, modifier)
	if !supported {
		return plane, unsupported(format, modifier, "the device doesn't support this modifier")
	}
	if properties.drmFormatModifierPlaneCount != 1 {
		return plane, unsupported(format, modifier, "the modifier requires multiple memory planes")
	}
	if !(properties.drmFormatModifierTilingFeatures >= {.SAMPLED_IMAGE, .SAMPLED_IMAGE_FILTER_LINEAR}) {
		return plane, unsupported(format, modifier, "the device doesn't linearly sample it")
	}
	modifier_info := vk.PhysicalDeviceImageDrmFormatModifierInfoEXT {
		sType             = .PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT,
		drmFormatModifier = modifier,
		sharingMode       = .EXCLUSIVE,
	}
	external_info := vk.PhysicalDeviceExternalImageFormatInfo {
		sType      = .PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO,
		pNext      = &modifier_info,
		handleType = {.DMA_BUF_EXT},
	}
	format_info := vk.PhysicalDeviceImageFormatInfo2 {
		sType  = .PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2,
		pNext  = &external_info,
		format = format,
		type   = .D2,
		tiling = .DRM_FORMAT_MODIFIER_EXT,
		usage  = {.SAMPLED},
	}
	external := vk.ExternalImageFormatProperties {
		sType = .EXTERNAL_IMAGE_FORMAT_PROPERTIES,
	}
	image_properties := vk.ImageFormatProperties2 {
		sType = .IMAGE_FORMAT_PROPERTIES_2,
		pNext = &external,
	}
	import_error(
		&self.device,
		"querying the dmabuf format",
		shared.instance.GetPhysicalDeviceImageFormatProperties2(
			shared.physical_device,
			&format_info,
			&image_properties,
		),
	) or_return
	if .IMPORTABLE not_in external.externalMemoryProperties.externalMemoryFeatures {
		return plane, unsupported(format, modifier, "the device doesn't import it")
	}

	layout := vk.SubresourceLayout {
		offset   = vk.DeviceSize(dmabuf.offset),
		rowPitch = vk.DeviceSize(dmabuf.stride),
	}
	explicit := vk.ImageDrmFormatModifierExplicitCreateInfoEXT {
		sType                       = .IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT,
		drmFormatModifier           = modifier,
		drmFormatModifierPlaneCount = 1,
		pPlaneLayouts               = &layout,
	}
	external_create := vk.ExternalMemoryImageCreateInfo {
		sType       = .EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
		pNext       = &explicit,
		handleTypes = {.DMA_BUF_EXT},
	}
	image_info := image_info_2d({size.width, size.height}, format, {.SAMPLED})
	image_info.pNext = &external_create
	image_info.tiling = .DRM_FORMAT_MODIFIER_EXT
	import_error(
		&self.device,
		"creating a dmabuf image",
		vulkan.CreateImage(vulkan.handle, &image_info, nil, &plane.image),
	) or_return

	fd, dup_err := platform.fd_clone(dmabuf.fd)
	if dup_err != platform.NO_ERROR {
		reason := os_error_text(dup_err)
		return plane, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("importing a dmabuf plane's memory: %s", reason))
	}
	defer if fd >= 0 {
		platform.fd_close(fd)
	}
	fd_properties := vk.MemoryFdPropertiesKHR {
		sType = .MEMORY_FD_PROPERTIES_KHR,
	}
	import_error(
		&self.device,
		"querying dmabuf memory types",
		memory_fd.GetMemoryFdPropertiesKHR(vulkan.handle, {.DMA_BUF_EXT}, i32(fd), &fd_properties),
	) or_return
	requirements: vk.MemoryRequirements
	vulkan.GetImageMemoryRequirements(vulkan.handle, plane.image, &requirements)
	types := requirements.memoryTypeBits & fd_properties.memoryTypeBits
	if types == 0 {
		return plane, mln_gfx.Gpu_Error_Unsupported("importing a dmabuf plane's memory: no memory type")
	}
	dedicated := vk.MemoryDedicatedAllocateInfo {
		sType = .MEMORY_DEDICATED_ALLOCATE_INFO,
		image = plane.image,
	}
	import_info := vk.ImportMemoryFdInfoKHR {
		sType      = .IMPORT_MEMORY_FD_INFO_KHR,
		pNext      = &dedicated,
		handleType = {.DMA_BUF_EXT},
		fd         = i32(fd),
	}
	allocate_info := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		pNext           = &import_info,
		allocationSize  = requirements.size,
		memoryTypeIndex = intrinsics.count_trailing_zeros(types),
	}
	import_error(
		&self.device,
		"allocating dmabuf memory",
		vulkan.AllocateMemory(vulkan.handle, &allocate_info, nil, &plane.memory),
	) or_return
	// Vulkan took it with the memory.
	fd = -1
	import_error(
		&self.device,
		"binding dmabuf memory",
		vulkan.BindImageMemory(vulkan.handle, plane.image, plane.memory, 0),
	) or_return

	view_info := vk.ImageViewCreateInfo {
		sType            = .IMAGE_VIEW_CREATE_INFO,
		image            = plane.image,
		viewType         = .D2,
		format           = format,
		components       = plane_components(plane_format),
		subresourceRange = mip_levels_range({.COLOR}, 0, 1),
	}
	import_error(
		&self.device,
		"creating a dmabuf image view",
		vulkan.CreateImageView(vulkan.handle, &view_info, nil, &plane.view),
	) or_return
	return plane, nil
}

// Records the barriers that acquire `images` from `VK_QUEUE_FAMILY_FOREIGN_EXT`, or
// release them to it, into `command_buffer`, which is recording outside a render pass.
@(private)
vulkan_gpu_record_video_barriers :: proc(
	self: ^Vulkan_Gpu,
	command_buffer: vk.CommandBuffer,
	images: []vk.Image,
	acquire: bool,
) {
	if len(images) == 0 {
		return
	}
	queue_family := self.device.shared.queue_family_index
	barriers := make([]vk.ImageMemoryBarrier, len(images), context.temp_allocator)
	for image, i in images {
		barriers[i] = {
			sType            = .IMAGE_MEMORY_BARRIER,
			image            = image,
			subresourceRange = mip_levels_range({.COLOR}, 0, 1),
		}
		if acquire {
			barriers[i].oldLayout, barriers[i].newLayout = .GENERAL, .SHADER_READ_ONLY_OPTIMAL
			barriers[i].srcQueueFamilyIndex = QUEUE_FAMILY_FOREIGN
			barriers[i].dstQueueFamilyIndex = queue_family
			barriers[i].dstAccessMask = {.SHADER_READ}
		} else {
			barriers[i].oldLayout, barriers[i].newLayout = .SHADER_READ_ONLY_OPTIMAL, .GENERAL
			barriers[i].srcQueueFamilyIndex = queue_family
			barriers[i].dstQueueFamilyIndex = QUEUE_FAMILY_FOREIGN
		}
	}
	vulkan := &self.device.shared.device
	if acquire {
		image_barriers(vulkan, command_buffer, {.TOP_OF_PIPE}, {.FRAGMENT_SHADER}, barriers)
	} else {
		image_barriers(vulkan, command_buffer, {.FRAGMENT_SHADER}, {.BOTTOM_OF_PIPE}, barriers)
	}
}

// Has the submit that was just made destroy the semaphores it waited for once it is done,
// and forgets the planes that it acquired and released.
@(private)
vulkan_gpu_video_submitted :: proc(self: ^Vulkan_Gpu) {
	clear(&self.video.releases)
	if len(self.video.pending) == 0 {
		return
	}
	destroy_semaphores :: proc(pending: ^[dynamic]Pending_Import, device: ^Vulkan_Device) {
		for frame in pending {
			for semaphore in frame.waits {
				device.DestroySemaphore(device.handle, semaphore, nil)
			}
		}
	}
	free_pending :: proc(pending: ^[dynamic]Pending_Import) {
		support.destroy_list(pending, pending_import_destroy)
	}
	pending := self.video.pending
	self.video.pending = make([dynamic]Pending_Import, self.allocator)
	vulkan_gpu_destroy_later(self, support.task_make(pending, destroy_semaphores, free_pending, self.allocator))
}

// Forgets the plane of `image` if no submit acquired it yet, and returns whether so.
@(private)
@(require_results)
vulkan_gpu_discard_pending_video :: proc(self: ^Vulkan_Gpu, image: vk.Image) -> bool {
	waits, pending := video_sync_discard(&self.video, image)
	if !pending {
		return false
	}
	vulkan := &self.device.shared.device
	for semaphore in waits {
		// The entire import was discarded before submission.
		vulkan.DestroySemaphore(vulkan.handle, semaphore, nil)
	}
	delete(waits)
	return true
}

// Destroys the plane of `video` and lets go of its frame: at once where no submit
// acquired it and no open frame references it, and otherwise after the next submit, which
// releases it.
@(private)
vulkan_gpu_forget_video_plane :: proc(self: ^Vulkan_Gpu, video: Image_Video) {
	video := video
	if self.frame == nil && vulkan_gpu_discard_pending_video(self, video.plane.image) {
		plane_destroy(&video.plane, &self.device.shared.device)
		support.arc_release(video.keep_alive)
		return
	}
	append(&self.video.releases, video.plane.image)
	destroy_plane :: proc(video: ^Image_Video, device: ^Vulkan_Device) {
		plane_destroy(&video.plane, device)
	}
	release_frame :: proc(video: ^Image_Video) {
		support.arc_release(video.keep_alive)
	}
	vulkan_gpu_destroy_later(self, support.task_make(video, destroy_plane, release_frame, self.allocator))
}

// Submits the barriers that release all acquired video planes to the foreign queue
// family, and waits for that submission, before teardown destroys the images and lets go
// of what holds their frames.
@(private)
vulkan_gpu_release_video_planes :: proc(self: ^Vulkan_Gpu) {
	vulkan := &self.device.shared.device
	acquires := video_sync_acquires(&self.video, context.temp_allocator)
	images := make([dynamic]vk.Image, context.temp_allocator)
	for image in self.video.releases {
		if !slice.contains(acquires, image) {
			append(&images, image)
		}
	}
	textures := mln_gfx.slot_map_values(&self.textures)
	for texture in mln_gfx.slot_map_values_next(&textures) {
		if video, is_video := &texture.image.(Image_Video); is_video {
			if !slice.contains(acquires, video.plane.image) {
				append(&images, video.plane.image)
			}
		}
	}
	for semaphore in video_sync_waits(&self.video, context.temp_allocator) {
		// Never submitted.
		vulkan.DestroySemaphore(vulkan.handle, semaphore, nil)
	}
	if device_lost(&self.device) != nil || len(images) == 0 {
		return
	}
	command_buffer, err := vulkan_gpu_begin_recording(self)
	if err != nil {
		return
	}
	vulkan_gpu_record_video_barriers(self, command_buffer, images[:], false)
	ended := vulkan.EndCommandBuffer(command_buffer)
	if device_note_loss(&self.device, "releasing video planes on destruction", ended) != .SUCCESS {
		return
	}
	info := vk.FenceCreateInfo {
		sType = .FENCE_CREATE_INFO,
	}
	fence: vk.Fence
	if vulkan.CreateFence(vulkan.handle, &info, nil, &fence) != .SUCCESS {
		return
	}
	defer vulkan.DestroyFence(vulkan.handle, fence, nil)
	submit := vk.SubmitInfo {
		sType              = .SUBMIT_INFO,
		commandBufferCount = 1,
		pCommandBuffers    = &command_buffer,
	}
	queue, result := device_begin_queue(&self.device)
	if result == .SUCCESS {
		result = device_end_queue(&self.device, vulkan.QueueSubmit(queue, 1, &submit, fence))
	}
	if result == .SUCCESS {
		waited := vulkan.WaitForFences(vulkan.handle, 1, &fence, true, max(u64))
		device_note_loss(&self.device, "waiting for the release of video planes on destruction", waited)
	}
}
