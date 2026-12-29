package mln_backends_vulkan

import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"
import vk "vendor:vulkan"

// Vulkan images that the host or the library allocated, published as the frames of
// dynamic style images and image sources.

// The queue family that owns a host's image between the uses of the library's.
Image_Owner :: enum {
	// The image stays with the device's queue family.
	Graphics_Queue,
	// The library takes the image from `VK_QUEUE_FAMILY_EXTERNAL` and releases it
	// there.
	External,
	// The library takes the image from `VK_QUEUE_FAMILY_FOREIGN_EXT` and releases
	// it there.
	Foreign,
}

// What a copy from a `Vulkan_Image` waits for; nil for nothing.
Vulkan_Ready :: union {
	Vulkan_Ready_Timeline_Semaphore,
	Vulkan_Ready_Sync_Fd,
}
// A Vulkan timeline semaphore that reaches `value`.
Vulkan_Ready_Timeline_Semaphore :: struct {
	// Borrowed: valid until the image's `Gpu_Image` is destroyed.
	semaphore: vk.Semaphore,
	value:     u64,
}
// A sync file, of Linux and Android, which each copy duplicates and imports.
Vulkan_Ready_Sync_Fd :: distinct platform.FD // Owned.

vulkan_ready_destroy :: proc(self: ^Vulkan_Ready) {
	if fd, is_fd := self.(Vulkan_Ready_Sync_Fd); is_fd {
		platform.fd_close(platform.FD(fd))
	}
	self^ = nil
}

// How `allocated_image_make` exports an image's memory to another API.
Vulkan_Export :: union #no_nil {
	Vulkan_Export_Opaque_Fd,
	Vulkan_Export_Dma_Buf,
	Vulkan_Export_Android_Hardware_Buffer,
}
// As an opaque file descriptor (`VK_KHR_external_memory_fd`).
Vulkan_Export_Opaque_Fd :: struct {}
// As a Linux dmabuf of one of these DRM formats and modifiers. Borrowed: valid for
// the call.
Vulkan_Export_Dma_Buf :: distinct []mln_gfx.Dma_Buf_Format
// As an `AHardwareBuffer` with the extra `AHARDWAREBUFFER_USAGE_*` bits `usage`.
Vulkan_Export_Android_Hardware_Buffer :: struct {
	usage: u64,
}

@(private)
@(require_results)
vulkan_export_kind :: proc(self: Vulkan_Export) -> mln_gfx.Export_Kind {
	switch _ in self {
	case Vulkan_Export_Opaque_Fd:
		return .Opaque_Fd
	case Vulkan_Export_Dma_Buf:
		return .Dma_Buf
	case Vulkan_Export_Android_Hardware_Buffer:
		return .Android_Hardware_Buffer
	}
	return .Opaque_Fd
}

// A 2D RGBA8 Vulkan image, of the host's or an `Allocated_Image`'s: the source of
// a `Gpu_Image`, which holds it through the last submission that copies it.
//
// `vulkan_image_make` makes one for a host's image; the host may then set
// `layout`, `owner` and `ready`, and hands it to `vulkan_image_publish`, or frees it
// with `vulkan_image_destroy`.
Vulkan_Image :: struct {
	device:  vk.Device,
	image:   vk.Image, // Borrowed: valid while `storage` is held.
	size:    mln_gfx.Size,
	// The layout that the producer left the image in; a copy changes it to
	// `TRANSFER_SRC_OPTIMAL` and back when it is another.
	layout:  vk.ImageLayout,
	// Who owns the image when a copy begins and after it.
	owner:   Image_Owner,
	// What a copy waits for.
	ready:   Vulkan_Ready, // Owned.
	// What keeps the image and its memory, if anything does.
	storage: ^support.Arc_Erased, // Strong. Nil is allowed.
}

// The top level of a host's image, in `TRANSFER_SRC_OPTIMAL` and of the graphics
// queue.
//
// `image` is a single-sample 2D `R8G8B8A8_UNORM` image of `size` made on `device`
// with `TRANSFER_SRC` usage, and ready for transfer reads. Its memory and contents
// must stay until `storage` is released with the last reference to the
// `Gpu_Image`. Takes ownership of `storage`, which may be nil.
@(require_results)
vulkan_image_make :: proc(
	device: ^Device,
	image: vk.Image,
	size: mln_gfx.Size,
	storage: ^support.Arc_Erased,
) -> Vulkan_Image {
	return {
		device = device.shared.device.handle,
		image = image,
		size = size,
		layout = .TRANSFER_SRC_OPTIMAL,
		storage = storage,
	}
}

vulkan_image_destroy :: proc(self: ^Vulkan_Image) {
	vulkan_ready_destroy(&self.ready)
	support.arc_release(self.storage)
	self^ = {}
}

// The image as a `Gpu_Image`. Takes ownership of `image`. Returns memory from
// `allocator`; free it with `support.arc_release`.
@(require_results)
vulkan_image_publish :: proc(image: Vulkan_Image, allocator := context.allocator) -> ^mln_gfx.Gpu_Image {
	return mln_gfx.gpu_image_create(image, vulkan_image_destroy, allocator)
}

// A writable RGBA8 2D image that the library allocated, exported to other APIs or
// not. Clones (`allocated_image_clone`) share it; free each with
// `allocated_image_destroy`. Crosses threads.
Allocated_Image :: struct {
	size:    mln_gfx.Size,
	storage: ^support.Arc_Erased, // Strong. Holds an `Allocated_Storage`.
	native:  ^Allocated_Storage, // Borrowed: valid while `storage` is held.
}

// The layout of an `Allocated_Image` when it is made.
ALLOCATED_IMAGE_INITIAL_LAYOUT :: vk.ImageLayout.UNDEFINED

@(private)
Allocated_Storage :: struct {
	memory:   Exported_Memory, // Owned. Its `export` counts only when `exported`.
	exported: bool,
	device:   Device, // Owned, so that it outlives the image.
}

@(private = "file")
allocated_storage_destroy :: proc(self: ^Allocated_Storage) {
	exported_memory_destroy(&self.memory)
	device_destroy(&self.device)
}

// An `R8G8B8A8_UNORM` 2D image that can be rendered into, sampled and copied, in
// `ALLOCATED_IMAGE_INITIAL_LAYOUT`. Its memory is exported as `export` says, if it
// is not nil.
//
// Fails with `Error_Kind.Invalid_Argument` for a size that the device can't make,
// with `Error_Kind.Unsupported` for an export that it hasn't, and with
// `Error_Kind.Failed` when a Vulkan call fails.
//
// Returns memory from `allocator`; free it with `allocated_image_destroy`.
@(require_results)
allocated_image_make :: proc(
	device: ^Device,
	size: mln_gfx.Size,
	export: Maybe(Vulkan_Export) = nil,
	allocator := context.allocator,
) -> (
	image: Allocated_Image,
	err: mln_gfx.Error,
) {
	if mln_gfx.size_is_empty(size) {
		return {}, mln_gfx.error_invalid_argument("Vulkan image dimensions must be positive")
	}
	max_side := device.shared.properties.limits.maxImageDimension2D
	if size.width > max_side || size.height > max_side {
		return {}, mln_gfx.error_invalid_argument("Vulkan image dimensions exceed device limit")
	}
	storage: Allocated_Storage
	if how, exported := export.?; exported {
		storage.memory = exported_memory_make_rgba8(device, size, how, allocator) or_return
		storage.exported = true
	} else {
		storage.memory.objects = native_image_make(device, size) or_return
	}
	storage.device = device_clone(device)
	image = {
		size    = size,
		storage = support.arc_erased_create(
			support.erased_make(storage, allocated_storage_destroy, allocator),
			allocator,
		),
	}
	image.native, _ = support.arc_erased_get(image.storage, Allocated_Storage)
	return image, nil
}

@(private = "file")
native_image_make :: proc(device: ^Device, size: mln_gfx.Size) -> (image: Dedicated_Image, err: mln_gfx.Error) {
	vulkan := &device.shared.device
	image.device = vulkan
	defer if err != nil {
		dedicated_image_destroy(&image)
	}
	usage := vk.ImageUsageFlags{.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC, .TRANSFER_DST}
	info := image_info_2d({size.width, size.height}, .R8G8B8A8_UNORM, usage)
	if result := vulkan.CreateImage(vulkan.handle, &info, nil, &image.image); result != .SUCCESS {
		return image, mln_gfx.error_failedf("Creating a Vulkan image failed: %s", result_string(result))
	}
	requirements: vk.MemoryRequirements
	vulkan.GetImageMemoryRequirements(vulkan.handle, image.image, &requirements)
	type_index, found := memory_type(requirements.memoryTypeBits, device_memory_properties(device), false)
	if !found {
		return image, mln_gfx.error_failed("No Vulkan memory type supports the allocated image")
	}
	dedicated_image_allocate(&image, requirements.size, type_index, nil, "Vulkan image") or_return
	dedicated_image_create_view(&image, .R8G8B8A8_UNORM, {.COLOR}, "a Vulkan image") or_return
	return image, nil
}

// Another reference to the same image. Free it with `allocated_image_destroy`.
@(require_results)
allocated_image_clone :: proc(self: ^Allocated_Image) -> Allocated_Image {
	clone := self^
	support.arc_retain(self.storage)
	return clone
}

// The image is freed once the `Gpu_Image`s of its frames are gone too.
allocated_image_destroy :: proc(self: ^Allocated_Image) {
	support.arc_release(self.storage)
	self^ = {}
}

// The image as a frame that the producer left in `layout` (`GENERAL` when it is
// exported) and that is ready once `ready` is. Takes ownership of `ready`. Returns
// memory from `allocator`; free it with `support.arc_release`.
@(require_results)
allocated_image_as_frame :: proc(
	self: ^Allocated_Image,
	layout: vk.ImageLayout,
	ready: Vulkan_Ready = nil,
	allocator := context.allocator,
) -> ^mln_gfx.Gpu_Image {
	support.arc_retain(self.storage)
	storage := self.native
	image := vulkan_image_make(&storage.device, storage.memory.image, self.size, self.storage)
	image.layout = layout
	image.ready = ready
	if storage.exported {
		image.owner = .External
		#partial switch _ in storage.memory.export {
		case mln_gfx.Exported_Image_Dma_Buf, mln_gfx.Exported_Image_Android_Hardware_Buffer:
			if .Foreign_Queue_Family in storage.device.shared.features {
				image.owner = .Foreign
			}
		}
	}
	return vulkan_image_publish(image, allocator)
}

// The device it is on. Borrowed: valid while a clone of `self` lives.
@(require_results)
allocated_image_device :: proc(self: ^Allocated_Image) -> ^Device {
	return &self.native.device
}

// Its handle. Borrowed: valid while a clone of `self` lives.
@(require_results)
allocated_image_image :: proc(self: ^Allocated_Image) -> vk.Image {
	return self.native.memory.image
}

// A view of it. Borrowed: valid while a clone of `self` lives.
@(require_results)
allocated_image_view :: proc(self: ^Allocated_Image) -> vk.ImageView {
	return self.native.memory.view
}

// What it exports, or nil when it is not exported. Borrowed: valid while a clone of
// `self` lives.
@(require_results)
allocated_image_export :: proc(self: ^Allocated_Image) -> ^mln_gfx.Exported_Image {
	return &self.native.memory.export if self.native.exported else nil
}
