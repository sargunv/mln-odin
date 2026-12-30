package mln_backends_vulkan

import "core:fmt"
import "core:slice"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// What a `Surface_Target` presents to: a swapchain of a platform surface, whose images
// are textures of the backend's `Vulkan_Gpu`, and a depth and stencil texture of the
// `Gpu`'s.
//
// - The swapchain is made with the identity transform, and acquiring an image waits for
//   one.
// - A swapchain's images can be copied from when the surface allows it, so a read needs
//   no new swapchain; when it doesn't, the read is dropped with a warning.
// - No swapchain is made for an empty extent, which a minimized window can have: the
//   resource then has no images until it is made again. `surface_resource_current_extent`
//   says whether the surface has one now.
// - A failed wait for a frame, or a surface that stays out of date, is logged, and the
//   frame is not drawn.
// - The overlay draws over each frame in a render pass of its own, after the frame's
//   passes and before the frame is read back and presented.

@(private = "file")
MAXIMUM_SURFACE_UPDATE_RETRIES :: 3

// How long an acquire waits for a swapchain image, in nanoseconds. Android's loader waits
// for a free buffer of the window's queue only with a finite timeout: with none, a
// consumer that holds on to its buffers, as a `SurfaceTexture`'s can, fails the acquire
// with `VK_ERROR_SURFACE_LOST_KHR`. A frame whose acquire times out isn't ready, and a
// later one tries again.
@(private = "file")
ACQUIRE_TIMEOUT :: u64(16_000_000) when ODIN_PLATFORM_SUBTARGET == .Android else max(u64)

// The format of the depth and stencil attachment.
@(private = "file")
DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth24_Plus_Stencil8

// The extent that `surface`, a surface of `device`'s instance, has now, which is empty
// for a minimized window's. Not `ok` when the swapchain sets the surface's extent, as on
// Wayland, or the surface can't say, such as once it is lost.
@(private)
@(require_results)
surface_extent :: proc(device: ^Device, surface: vk.SurfaceKHR) -> (extent: vk.Extent2D, ok: bool) {
	capabilities := surface_capabilities(device, surface) or_return
	extent = capabilities.currentExtent
	return extent, extent.width != max(u32) || extent.height != max(u32)
}

@(private = "file")
surface_capabilities :: proc(
	device: ^Device,
	surface: vk.SurfaceKHR,
) -> (
	capabilities: vk.SurfaceCapabilitiesKHR,
	ok: bool,
) {
	functions := (&device.shared.surface.?) or_return
	result := functions.GetPhysicalDeviceSurfaceCapabilitiesKHR(device.shared.physical_device, surface, &capabilities)
	return capabilities, result == .SUCCESS
}

// The modes that `surface` presents in. Temp-allocated.
@(private)
surface_present_modes :: proc(
	device: ^Device,
	surface: vk.SurfaceKHR,
) -> (
	modes: []vk.PresentModeKHR,
	result: vk.Result,
) {
	functions, has_surfaces := &device.shared.surface.?
	if !has_surfaces {
		return nil, .ERROR_EXTENSION_NOT_PRESENT
	}
	for {
		count: u32
		gpu := device.shared.physical_device
		result = functions.GetPhysicalDeviceSurfacePresentModesKHR(gpu, surface, &count, nil)
		if result != .SUCCESS {
			return nil, result
		}
		modes = make([]vk.PresentModeKHR, int(count), context.temp_allocator)
		result = functions.GetPhysicalDeviceSurfacePresentModesKHR(gpu, surface, &count, raw_data(modes))
		if result != .INCOMPLETE {
			return modes[:count], result
		}
	}
}

// Temp-allocated.
@(private = "file")
surface_formats :: proc(
	device: ^Device,
	surface: vk.SurfaceKHR,
) -> (
	formats: []vk.SurfaceFormatKHR,
	result: vk.Result,
) {
	functions, has_surfaces := &device.shared.surface.?
	if !has_surfaces {
		return nil, .ERROR_EXTENSION_NOT_PRESENT
	}
	for {
		count: u32
		gpu := device.shared.physical_device
		result = functions.GetPhysicalDeviceSurfaceFormatsKHR(gpu, surface, &count, nil)
		if result != .SUCCESS {
			return nil, result
		}
		formats = make([]vk.SurfaceFormatKHR, int(count), context.temp_allocator)
		result = functions.GetPhysicalDeviceSurfaceFormatsKHR(gpu, surface, &count, raw_data(formats))
		if result != .INCOMPLETE {
			return formats[:count], result
		}
	}
}

// A swapchain image's view, and the texture of the `Gpu` it is.
@(private = "file")
Swapchain_Image :: struct {
	view:              vk.ImageView, // Owned.
	texture:           mln_gfx.Texture_Id, // Owned.
	// Signaled by the frame drawn into the image, and waited for by its presentation.
	present_semaphore: vk.Semaphore, // Owned.
}

// The semaphore that a frame in flight acquires its image with, and the serial of the
// last submit of the frame that last used it, which has waited for it once finished.
@(private = "file")
Acquire_Semaphore :: struct {
	semaphore: vk.Semaphore, // Owned.
	serial:    u64,
}

// A frame whose image is acquired.
@(private = "file")
Acquired :: struct {
	image: u32,
	slot:  int,
}

@(private = "file")
Surface_Readback :: struct {
	id:   mln_gfx.Readback_Id, // Owned.
	size: mln_gfx.Size,
}

// A swapchain of a platform surface, its images and a depth and stencil attachment, all
// textures of the backend's `Gpu`, which each call that reaches them takes. Free it with
// `surface_resource_destroy`.
@(private)
Surface_Resource :: struct {
	device:             Device, // Owned.
	// The backend's frames in flight, each of which acquires an image with a semaphore of
	// its own.
	max_frames:         u32,
	// Makes the surface, which the resource then destroys, again when it is lost. nil for
	// a host's surface. Owned.
	provider:           Maybe(Surface_Provider),
	overlay:            ^Overlay, // Owned; nil for none.
	// Whether the next frame presented is read back.
	read_requested:     bool,
	readback:           Maybe(Surface_Readback), // Of the last frame read.
	// Whether a tear-down destroyed the resource's objects, after the device's work.
	torn_down:          bool,
	surface:            vk.SurfaceKHR, // Owned with a provider, else the host's.
	swapchain:          vk.SwapchainKHR, // Owned.
	present_mode:       vk.PresentModeKHR,
	// The size asked for, which the next swapchain is made with when the surface doesn't
	// give one.
	requested:          vk.Extent2D,
	// The extent of the swapchain last made, which its images have.
	extent:             vk.Extent2D,
	color_format:       vk.Format,
	// Whether the images can be copied from (`TRANSFER_SRC`).
	readable:           bool,
	images:             [dynamic]Swapchain_Image, // Owned.
	depth_stencil:      Maybe(mln_gfx.Texture_Id), // Owned.
	acquire_semaphores: [dynamic]Acquire_Semaphore, // Owned.
	// The frame in flight that acquires next.
	next_slot:          int,
	acquired:           Maybe(Acquired),
	update_requested:   bool,
	update_latency:     int,
	// The platform surface must be made again before the swapchain is.
	lost:               bool,
}

// A resource of `size` on `surface`, whose textures are of `gpu`. `provider` made the
// surface, which the resource then destroys, and makes it again when it is lost; without
// one, the surface is the host's. `present_mode` is used when the surface has it, FIFO
// otherwise. It has no images when no swapchain could be made. Takes ownership of
// `provider`.
//
// Returns memory from the `Gpu`'s allocator; free it with `surface_resource_destroy`.
@(private)
@(require_results)
surface_resource_make :: proc(
	gpu: ^Vulkan_Gpu,
	size: mln_gfx.Size,
	surface: vk.SurfaceKHR,
	provider: Maybe(Surface_Provider),
	present_mode: vk.PresentModeKHR,
) -> Surface_Resource {
	resource := Surface_Resource {
		device             = device_clone(&gpu.device),
		max_frames         = gpu.max_frames,
		provider           = provider,
		surface            = surface,
		present_mode       = present_mode,
		requested          = {size.width, size.height},
		color_format       = .UNDEFINED,
		images             = make([dynamic]Swapchain_Image, gpu.allocator),
		acquire_semaphores = make([dynamic]Acquire_Semaphore, gpu.allocator),
	}
	surface_resource_init(&resource, gpu)
	return resource
}

// Destroys the native objects that a tear-down didn't, after the device's work, and
// leaves their textures to the `Gpu`.
@(private)
surface_resource_destroy :: proc(self: ^Surface_Resource) {
	if self.device.shared == nil {
		return
	}
	if !self.torn_down {
		device_wait_idle(&self.device, "surface deletion")
		if self.overlay != nil {
			self.overlay.vtable.destroy(self.overlay, nil)
		}
		surface_resource_destroy_images(self, nil)
		surface_resource_destroy_surface(self)
	}
	if provider, has_provider := &self.provider.?; has_provider {
		surface_provider_destroy(provider)
	}
	delete(self.images)
	delete(self.acquire_semaphores)
	device_destroy(&self.device)
	self^ = {}
}

// The extent of the resource's surface now; not `ok` when it has no surface or its
// surface doesn't say (`surface_extent`).
@(private)
@(require_results)
surface_resource_current_extent :: proc(self: ^Surface_Resource) -> (extent: vk.Extent2D, ok: bool) {
	if self.surface == 0 {
		return {}, false
	}
	return surface_extent(&self.device, self.surface)
}

// Makes the swapchain, and returns its images, temp-allocated. The error lives in temp
// memory.
@(private = "file")
surface_resource_init_swapchain :: proc(self: ^Surface_Resource) -> (images: []vk.Image, err: Maybe(string)) {
	device := &self.device
	swapchains, has_swapchains := &device.shared.swapchain.?
	if !has_swapchains {
		return nil, "The device has no swapchains"
	}
	failed :: proc(self: ^Surface_Resource, operation: string, result: vk.Result) -> Maybe(string) {
		if result == .SUCCESS {
			return nil
		}
		device_note_loss(&self.device, operation, result)
		if result == .ERROR_SURFACE_LOST_KHR {
			self.lost = true
		}
		return fmt.tprintf("%s: %s", operation, result_string(result))
	}
	formats, formats_result := surface_formats(device, self.surface)
	failed(self, "Surface formats", formats_result) or_return
	present_modes, modes_result := surface_present_modes(device, self.surface)
	failed(self, "Surface present modes", modes_result) or_return
	capabilities: vk.SurfaceCapabilitiesKHR
	functions, has_surfaces := &device.shared.surface.?
	if !has_surfaces {
		return nil, "The instance has no surfaces"
	}
	capabilities_result := functions.GetPhysicalDeviceSurfaceCapabilitiesKHR(
		device.shared.physical_device,
		self.surface,
		&capabilities,
	)
	failed(self, "Surface capabilities", capabilities_result) or_return

	format: vk.SurfaceFormatKHR
	found := false
	for candidate in formats {
		if (candidate.format == .B8G8R8A8_UNORM || candidate.format == .R8G8B8A8_UNORM) &&
		   candidate.colorSpace == .SRGB_NONLINEAR {
			format, found = candidate, true
			break
		}
	}
	if !found {
		return nil, "No suitable swapchain format found"
	}

	// Every surface has FIFO.
	if self.present_mode != .FIFO && !slice.contains(present_modes, self.present_mode) {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"Requested present mode is not available",
			{"present_mode", i64(self.present_mode)},
		)
		self.present_mode = .FIFO
	}

	// Readbacks copy from the images where the surface allows it.
	usage := vk.ImageUsageFlags{.COLOR_ATTACHMENT}
	self.readable = .TRANSFER_SRC in capabilities.supportedUsageFlags
	if self.readable {
		usage += {.TRANSFER_SRC}
	}

	// The surface's extent, or the requested size within its limits.
	extent := capabilities.currentExtent
	if extent.width == max(u32) {
		smallest, largest := capabilities.minImageExtent, capabilities.maxImageExtent
		extent = {
			width  = min(max(self.requested.width, smallest.width), largest.width),
			height = min(max(self.requested.height, smallest.height), largest.height),
		}
	}
	if extent.width == 0 || extent.height == 0 {
		return nil, "The surface is empty"
	}

	image_count := capabilities.minImageCount + 1
	// A maximum of 0 is unlimited.
	if capabilities.maxImageCount > 0 {
		image_count = min(image_count, capabilities.maxImageCount)
	}

	// The device is idle when a swapchain is replaced, so the old one's images aren't in
	// use. Passing it retires it even if creation fails.
	old := self.swapchain
	self.swapchain = 0
	info := vk.SwapchainCreateInfoKHR {
		sType            = .SWAPCHAIN_CREATE_INFO_KHR,
		surface          = self.surface,
		minImageCount    = image_count,
		imageFormat      = format.format,
		imageColorSpace  = format.colorSpace,
		imageExtent      = extent,
		imageArrayLayers = 1,
		imageUsage       = usage,
		// The device's one queue renders and presents.
		imageSharingMode = .EXCLUSIVE,
		preTransform     = {.IDENTITY},
		compositeAlpha   = {.INHERIT} if .INHERIT in capabilities.supportedCompositeAlpha else {.OPAQUE},
		presentMode      = self.present_mode,
		clipped          = true,
		oldSwapchain     = old,
	}
	handle := device.shared.device.handle
	swapchain: vk.SwapchainKHR
	created := swapchains.CreateSwapchainKHR(handle, &info, nil, &swapchain)
	if old != 0 {
		swapchains.DestroySwapchainKHR(handle, old, nil)
	}
	failed(self, "Failed to create a swapchain", created) or_return
	self.swapchain = swapchain
	for {
		count: u32
		result := swapchains.GetSwapchainImagesKHR(handle, swapchain, &count, nil)
		failed(self, "Swapchain images", result) or_return
		images = make([]vk.Image, int(count), context.temp_allocator)
		result = swapchains.GetSwapchainImagesKHR(handle, swapchain, &count, raw_data(images))
		if result == .INCOMPLETE {
			continue
		}
		failed(self, "Swapchain images", result) or_return
		images = images[:count]
		break
	}
	self.color_format = format.format
	self.extent = extent
	return images, nil
}

// Makes the swapchain, its images and their textures in `gpu`, the depth and stencil
// attachment, and the semaphores. Returns whether it did.
@(private = "file")
surface_resource_init :: proc(self: ^Surface_Resource, gpu: ^Vulkan_Gpu) -> bool {
	images, err := surface_resource_init_swapchain(self)
	if err == nil {
		err = surface_resource_init_images(self, gpu, images)
	}
	if text, has_err := err.?; has_err {
		support.log_event(.Error, LOG_TARGET_RENDER, "Setting up the swapchain failed", {"error", text})
		surface_resource_destroy_images(self, gpu)
		return false
	}
	return true
}

// The error lives in temp memory.
@(private = "file")
surface_resource_init_images :: proc(
	self: ^Surface_Resource,
	gpu: ^Vulkan_Gpu,
	images: []vk.Image,
) -> (
	err: Maybe(string),
) {
	device := &self.device
	vulkan := device_vulkan(device)
	semaphore :: proc(device: ^Device, name: string) -> (made: vk.Semaphore, err: Maybe(string)) {
		semaphore, semaphore_err := semaphore_make(device, "a semaphore")
		if semaphore_err != nil {
			return 0, semaphore_err.message
		}
		device_set_debug_name(device, .SEMAPHORE, u64(semaphore), name)
		return semaphore, nil
	}
	size := mln_gfx.Size{self.extent.width, self.extent.height}
	for image, index in images {
		info := vk.ImageViewCreateInfo {
			sType = .IMAGE_VIEW_CREATE_INFO,
			image = image,
			viewType = .D2,
			format = self.color_format,
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		view: vk.ImageView
		if result := vulkan.CreateImageView(vulkan.handle, &info, nil, &view); result != .SUCCESS {
			return fmt.tprintf("Vulkan color view creation failed: %s", result_string(result))
		}
		device_set_debug_name(device, .IMAGE, u64(image), fmt.tprintf("SwapchainImage_%d", index))
		device_set_debug_name(device, .IMAGE_VIEW, u64(view), fmt.tprintf("SwapchainImageView_%d", index))
		texture, import_err := vulkan_gpu_import_image(
			gpu,
			{
				image = image,
				view = view,
				format = self.color_format,
				size = size,
				usage = {render_target = true, copy_src = self.readable},
				layout = .PRESENT_SRC_KHR,
			},
		)
		if import_err != nil {
			vulkan.DestroyImageView(vulkan.handle, view, nil)
			return fmt.tprintf("Importing a swapchain image failed: %s", gpu_error_text(import_err))
		}
		append(&self.images, Swapchain_Image{view = view, texture = texture})
		self.images[index].present_semaphore = semaphore(device, fmt.tprintf("PresentSemaphore_%d", index)) or_return
	}
	for index in 0 ..< self.max_frames {
		made := semaphore(device, fmt.tprintf("AcquireSemaphore_%d", index)) or_return
		append(&self.acquire_semaphores, Acquire_Semaphore{semaphore = made})
	}
	desc := mln_gfx.Texture_Desc {
		label = "SwapchainDepthImage",
		size = size,
		format = DEPTH_STENCIL,
		usage = {render_target = true},
		sample_count = 1,
	}
	depth_stencil, depth_err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	if depth_err != nil {
		return fmt.tprintf("Vulkan depth texture allocation failed: %s", gpu_error_text(depth_err))
	}
	self.depth_stencil = depth_stencil
	return nil
}

// Destroys what `surface_resource_init` made, but the swapchain and the surface: the
// textures in `gpu`, or, when it is nil, only the native objects, which leaves the
// textures to the `Gpu`. The device is idle.
@(private = "file")
surface_resource_destroy_images :: proc(self: ^Surface_Resource, gpu: ^Vulkan_Gpu) {
	destroy :: proc(gpu: ^Vulkan_Gpu, resource: mln_gfx.Resource_Id) {
		if gpu != nil {
			mln_gfx.destroy_unused(&gpu.gpu, {resource})
		}
	}
	vulkan := device_vulkan(&self.device)
	if readback, has_readback := self.readback.?; has_readback {
		destroy(gpu, readback.id)
	}
	self.readback = nil
	for image in self.images {
		destroy(gpu, image.texture)
		vulkan.DestroyImageView(vulkan.handle, image.view, nil)
		vulkan.DestroySemaphore(vulkan.handle, image.present_semaphore, nil)
	}
	clear(&self.images)
	for entry in self.acquire_semaphores {
		vulkan.DestroySemaphore(vulkan.handle, entry.semaphore, nil)
	}
	clear(&self.acquire_semaphores)
	if depth_stencil, has_depth := self.depth_stencil.?; has_depth {
		destroy(gpu, depth_stencil)
	}
	self.depth_stencil = nil
	self.next_slot = 0
	self.acquired = nil
}

// Destroys the swapchain and the surface, whose images are gone
// (`surface_resource_destroy_images`). The device is idle.
@(private = "file")
surface_resource_destroy_surface :: proc(self: ^Surface_Resource) {
	shared := self.device.shared
	if swapchains, has := &shared.swapchain.?; has && self.swapchain != 0 {
		swapchains.DestroySwapchainKHR(shared.device.handle, self.swapchain, nil)
	}
	if self.provider != nil {
		surface_destroy(&self.device, self.surface)
	}
	self.swapchain, self.surface = 0, 0
}

// Destroys `surface`, a surface of `device`'s instance that no swapchain is of. A null
// one is a no-op.
@(private)
surface_destroy :: proc(device: ^Device, surface: vk.SurfaceKHR) {
	if surfaces, has := &device.shared.surface.?; has && surface != 0 {
		surfaces.DestroySurfaceKHR(device.shared.instance.handle, surface, nil)
	}
}

// Makes the swapchain, and the surface if it was lost, again. Returns whether it did.
@(private = "file")
surface_resource_recreate_swapchain :: proc(
	self: ^Surface_Resource,
	gpu: ^Vulkan_Gpu,
	recreate_surface: bool,
) -> bool {
	// Without a surface there is no swapchain, unless the surface is made again.
	if self.surface == 0 && !recreate_surface {
		return true
	}
	device_wait_idle(&self.device, "swapchain recreation")
	surface_resource_destroy_images(self, gpu)
	if recreate_surface {
		surface_resource_destroy_surface(self)
		provider, has_provider := &self.provider.?
		if !has_provider {
			return false
		}
		surface, err := provider.create_surface.call(provider.create_surface.env, &self.device)
		if err != nil {
			support.log_event(.Error, LOG_TARGET_RENDER, "Making the window surface failed", {"error", err.message})
			return false
		}
		self.surface = surface
	}
	return surface_resource_init(self, gpu)
}

// Sets the size the next swapchain is made with when the surface doesn't give one. The
// swapchain there is, and a frame begun in it, keep their extent.
@(private)
surface_resource_request_extent :: proc(self: ^Surface_Resource, size: mln_gfx.Size) {
	self.requested = {size.width, size.height}
}

// Has the swapchain rebuilt, a few frames from now or, without `use_delay`, before the
// next one.
@(private)
surface_resource_request_update :: proc(self: ^Surface_Resource, use_delay: bool) {
	if self.update_requested {
		if !use_delay {
			self.update_latency = 0
		}
		return
	}
	self.update_requested = true
	self.update_latency = int(self.max_frames) * 3 if use_delay else 0
}

// Has the swapchain, which an acquire or present found suboptimal, rebuilt a few frames
// from now, unless the rebuild would make the same swapchain. Swapchains are made with the
// identity transform, so one on a surface turned away from its natural orientation, such
// as an Android phone's held sideways, stays suboptimal until the surface's extent changes.
@(private = "file")
surface_resource_suboptimal :: proc(self: ^Surface_Resource) {
	capabilities, known := surface_capabilities(&self.device, self.surface)
	only_turned := known && capabilities.currentTransform != {.IDENTITY} && capabilities.currentExtent == self.extent
	if !only_turned {
		surface_resource_request_update(self, true)
	}
}

@(private = "file")
surface_resource_update_surface :: proc(self: ^Surface_Resource, gpu: ^Vulkan_Gpu) {
	// The request stays pending if this fails, so the next frame tries again.
	if !surface_resource_recreate_swapchain(self, gpu, self.lost) {
		return
	}
	self.lost = false
	self.update_requested = false
}

// Draws `overlay` over each frame from now on, or stops with nil. The overlay it replaces
// destroys what it made on `gpu`. Takes ownership of `overlay`.
@(private)
surface_resource_set_overlay :: proc(self: ^Surface_Resource, gpu: ^Vulkan_Gpu, overlay: ^Overlay) {
	old := self.overlay
	self.overlay = overlay
	if old != nil {
		old.vtable.destroy(old, gpu)
	}
}

// Acquires the next image, after the frame that last used its frame in flight's
// semaphore, and makes the swapchain again first where a frame asked for it. Not `ok`
// where no image could be acquired. Until `surface_resource_end_frame`, returns the image
// acquired.
@(private)
surface_resource_begin_frame :: proc(
	self: ^Surface_Resource,
	gpu: ^Vulkan_Gpu,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	if acquired, has_frame := self.acquired.?; has_frame {
		return surface_resource_frame_image(self, gpu, acquired)
	}
	// A lost surface may have been destroyed by a failed recreation.
	if (self.surface != 0 || self.lost) && self.update_requested {
		self.update_latency -= 1
		if self.update_latency <= 0 {
			surface_resource_update_surface(self, gpu)
		}
	}
	acquired, acquire_err := surface_resource_acquire(self, gpu)
	if text, failed := acquire_err.?; failed {
		support.log_event(.Error, LOG_TARGET_RENDER, "Acquiring a swapchain image failed", {"error", text})
		return {}, false
	}
	frame, has_frame := acquired.?
	if !has_frame {
		support.log_event(.Debug, LOG_TARGET_RENDER, "No swapchain image was free in time")
		return {}, false
	}
	self.acquired = frame
	image = surface_resource_frame_image(self, gpu, frame) or_return
	semaphore := self.acquire_semaphores[frame.slot].semaphore
	if err := vulkan_gpu_wait_before_using(gpu, image.color, semaphore, nil, {.COLOR_ATTACHMENT_OUTPUT}); err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"Waiting for the acquired image failed",
			{"error", gpu_error_text(err)},
		)
	}
	return image, true
}

// The textures that the frame of `acquired` draws into.
@(private = "file")
surface_resource_frame_image :: proc(
	self: ^Surface_Resource,
	gpu: ^Vulkan_Gpu,
	acquired: Acquired,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	if int(acquired.image) >= len(self.images) {
		return {}, false
	}
	image = {
		size = {self.extent.width, self.extent.height},
		color = self.images[acquired.image].texture,
		depth_stencil = self.depth_stencil,
		depth_attachable_to_any_color = true,
		targets = {depth_stencil = DEPTH_STENCIL, sample_count = 1},
	}
	if color, known := vulkan_gpu_texture_format(gpu, self.color_format); known {
		image.targets.color = color
	}
	return image, true
}

// Acquires an image with the next frame in flight's semaphore, making the swapchain again
// where it is out of date. nil when no image was free within `ACQUIRE_TIMEOUT`. The error
// lives in temp memory.
@(private = "file")
surface_resource_acquire :: proc(
	self: ^Surface_Resource,
	gpu: ^Vulkan_Gpu,
) -> (
	acquired: Maybe(Acquired),
	err: Maybe(string),
) {
	swapchains, has_swapchains := &self.device.shared.swapchain.?
	if !has_swapchains {
		return nil, "the device has no swapchains"
	}
	for _ in 0 ..< MAXIMUM_SURFACE_UPDATE_RETRIES {
		// A swapchain that couldn't be rebuilt has no images, and a lost surface that
		// couldn't be made again none either.
		if self.surface == 0 || len(self.images) == 0 {
			return nil, "the surface has no swapchain"
		}
		slot := self.next_slot
		self.next_slot = (slot + 1) % len(self.acquire_semaphores)
		entry := self.acquire_semaphores[slot]
		// The frame that last acquired with the semaphore has waited for it.
		if waited := vulkan_gpu_wait_for(gpu, entry.serial); waited != nil {
			return nil, fmt.tprintf("waiting for a frame: %s", gpu_error_text(waited))
		}
		image: u32
		result := swapchains.AcquireNextImageKHR(
			self.device.shared.device.handle,
			self.swapchain,
			ACQUIRE_TIMEOUT,
			entry.semaphore,
			0,
			&image,
		)
		#partial switch device_note_loss(&self.device, "acquiring a swapchain image", result) {
		case .SUBOPTIMAL_KHR:
			surface_resource_suboptimal(self)
			return Acquired{image, slot}, nil
		case .SUCCESS:
			return Acquired{image, slot}, nil
		case .TIMEOUT, .NOT_READY:
			// The acquire left the semaphore unsignaled, so the slot can take it again.
			return nil, nil
		case .ERROR_OUT_OF_DATE_KHR, .ERROR_MEMORY_MAP_FAILED:
			// Mesa's software Win32 WSI (llvmpipe) marks a swapchain with
			// VK_ERROR_MEMORY_MAP_FAILED once its blit to the window fails, as it can while
			// the window is minimized, and keeps returning it until the swapchain is
			// rebuilt.
			surface_resource_request_update(self, false)
			surface_resource_update_surface(self, gpu)
		case .ERROR_SURFACE_LOST_KHR:
			self.lost = true
			surface_resource_request_update(self, false)
			surface_resource_update_surface(self, gpu)
		case:
			return nil, result_string(result)
		}
	}
	return nil, "the swapchain stays out of date"
}

// Records the overlay over the acquired image into a command buffer for
// `surface_resource_end_frame` to submit after the frame's commands; nil without an
// overlay.
@(private = "file")
surface_resource_record_overlay :: proc(
	self: ^Surface_Resource,
	gpu: ^Vulkan_Gpu,
	texture: mln_gfx.Texture_Id,
) -> (
	command_buffer: vk.CommandBuffer,
	err: mln_gfx.Error,
) {
	overlay := self.overlay
	if overlay == nil {
		return nil, nil
	}
	render_pass, framebuffer, extent, failed := vulkan_gpu_load_pass(gpu, texture)
	if failed == nil {
		command_buffer, failed = vulkan_gpu_begin_recording(gpu)
	}
	if failed != nil {
		text := gpu_error_text(failed)
		support.log_event(.Error, LOG_TARGET_RENDER, "Beginning the overlay failed", {"error", text})
		return nil, mln_gfx.error_failedf("Beginning the overlay failed: %s", text)
	}
	vulkan := device_vulkan(&self.device)
	info := vk.RenderPassBeginInfo {
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = render_pass,
		framebuffer = framebuffer,
		renderArea = {extent = extent},
	}
	device_begin_debug_label(&self.device, command_buffer, "overlay", {})
	vulkan.CmdBeginRenderPass(command_buffer, &info, .INLINE)
	target := Overlay_Target {
		gpu            = gpu,
		device         = vulkan,
		command_buffer = command_buffer,
		render_pass    = render_pass,
		size           = {extent.width, extent.height},
	}
	overlay.vtable.draw(overlay, &target)
	vulkan.CmdEndRenderPass(command_buffer)
	device_end_debug_label(&self.device, command_buffer)
	return command_buffer, nil
}

// Draws the overlay over the acquired image, reads it back if asked, and presents it.
@(private)
surface_resource_end_frame :: proc(
	self: ^Surface_Resource,
	gpu: ^Vulkan_Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	acquired, has_frame := self.acquired.?
	self.acquired = nil
	if !has_frame || int(acquired.image) >= len(self.images) {
		return mln_gfx.Handoff_Dropped{}, nil
	}
	texture, present_semaphore := self.images[acquired.image].texture, self.images[acquired.image].present_semaphore
	overlay, overlay_err := surface_resource_record_overlay(self, gpu, texture)
	if self.read_requested {
		self.read_requested = false
		if self.readable {
			if overlay != nil {
				vulkan_gpu_take_waits_into_next_submit(gpu, texture)
				if failed := vulkan_gpu_submit_recording(gpu, overlay); failed != nil {
					text := gpu_error_text(failed)
					support.log_event(.Error, LOG_TARGET_RENDER, "Submitting the overlay failed", {"error", text})
					overlay_err = mln_gfx.error_failedf("Submitting the overlay failed: %s", text)
				}
				overlay = nil
			}
			surface_resource_read_back(self, gpu, texture)
		} else {
			support.log_event(.Warn, LOG_TARGET_RENDER, "The surface's images can't be read")
		}
	}
	vulkan_gpu_take_waits_into_next_submit(gpu, texture)
	vulkan_gpu_signal_after_next_submit(gpu, present_semaphore, nil)
	submitted: mln_gfx.Gpu_Error
	if overlay != nil {
		submitted = vulkan_gpu_submit_recording(gpu, overlay)
	} else {
		submitted = mln_gfx.gpu_flush(&gpu.gpu, .No)
	}
	self.acquire_semaphores[acquired.slot].serial = vulkan_gpu_last_serial(gpu)
	if submitted != nil {
		// The image can't be presented without the semaphore: a new swapchain takes it
		// back.
		text := gpu_error_text(submitted)
		support.log_event(.Error, LOG_TARGET_RENDER, "Submitting the frame failed", {"error", text})
		surface_resource_request_update(self, false)
		if overlay_err != nil {
			return {}, overlay_err
		}
		return {}, mln_gfx.error_failedf("Submitting the frame failed: %s", text)
	}

	info := vk.PresentInfoKHR {
		sType              = .PRESENT_INFO_KHR,
		waitSemaphoreCount = 1,
		pWaitSemaphores    = &present_semaphore,
		swapchainCount     = 1,
		pSwapchains        = &self.swapchain,
		pImageIndices      = &acquired.image,
	}
	handoff = mln_gfx.Handoff_Presented{}
	#partial switch result := device_present(&self.device, &info); result {
	case .SUCCESS:
	case .SUBOPTIMAL_KHR:
		surface_resource_suboptimal(self)
	case .ERROR_OUT_OF_DATE_KHR, .ERROR_MEMORY_MAP_FAILED:
		surface_resource_request_update(self, false)
		handoff = mln_gfx.Handoff_Dropped{}
	case .ERROR_SURFACE_LOST_KHR:
		// The frame was submitted: the surface is made again before the next one.
		self.lost = true
		surface_resource_request_update(self, false)
		handoff = mln_gfx.Handoff_Dropped{}
	case:
		text := result_string(result)
		support.log_event(.Error, LOG_TARGET_RENDER, "Presenting the frame failed", {"error", text})
		err = mln_gfx.error_failedf("Presenting the frame failed: %s", text)
	}
	if overlay_err != nil {
		err = overlay_err
	}
	if err != nil {
		return {}, err
	}
	return handoff, nil
}

// Copies the frame in `texture`, in place of an earlier copy that nobody took.
@(private = "file")
surface_resource_read_back :: proc(self: ^Surface_Resource, gpu: ^Vulkan_Gpu, texture: mln_gfx.Texture_Id) {
	size := mln_gfx.Size{self.extent.width, self.extent.height}
	id, err := mln_gfx.gpu_read_texture(&gpu.gpu, texture, mln_gfx.texture_region_whole(size))
	if err != nil {
		support.log_event(.Error, LOG_TARGET_RENDER, "Reading the frame back failed", {"error", gpu_error_text(err)})
		return
	}
	if previous, has_previous := self.readback.?; has_previous {
		mln_gfx.destroy_unused(&gpu.gpu, {previous.id})
	}
	self.readback = Surface_Readback{id, size}
}

// The last frame read back, once its readback has finished, if any. Returns memory from
// `allocator`; free with `mln_gfx.frame_pixels_destroy`.
@(private)
surface_resource_read_image :: proc(
	self: ^Surface_Resource,
	gpu: ^Vulkan_Gpu,
	allocator := context.allocator,
) -> (
	pixels: mln_gfx.Frame_Pixels,
	ok: bool,
) {
	readback := self.readback.? or_return
	self.readback = nil
	texels, err := mln_gfx.gpu_take_readback(&gpu.gpu, readback.id, .Until_Done, allocator)
	if err != nil {
		support.log_event(.Error, LOG_TARGET_RENDER, "Reading the frame back failed", {"error", gpu_error_text(err)})
		return {}, false
	}
	data := texels.? or_return
	// Swizzled to RGBA.
	if self.color_format == .B8G8R8A8_UNORM {
		for pixel := 0; pixel + 4 <= len(data); pixel += 4 {
			data[pixel], data[pixel + 2] = data[pixel + 2], data[pixel]
		}
	}
	return {size = readback.size, data = data}, true
}

// Destroys the overlay's objects and the resource's textures in `gpu`, and the swapchain
// and the surface, after the device's work.
@(private)
surface_resource_tear_down :: proc(self: ^Surface_Resource, gpu: ^Vulkan_Gpu) {
	device_wait_idle(&self.device, "surface deletion")
	surface_resource_set_overlay(self, gpu, nil)
	surface_resource_destroy_images(self, gpu)
	surface_resource_destroy_surface(self)
	self.torn_down = true
}
