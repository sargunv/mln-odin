package mln_backends_vulkan

import mln_gfx "mln:gfx"
import vk "vendor:vulkan"

// Frames presented to a window's surface through a swapchain. The window stays with the
// host, which hands over its handles and reports framebuffer resizes through
// `mln_gfx.frame_target_resize`.
//
// - Without `cap_frame_rate`, the target takes the immediate present mode, then mailbox,
//   then FIFO (`present_mode`).
// - A resize rebuilds the swapchain before the next frame: a Wayland surface has the size
//   of its swapchain's images, so a late rebuild shows frames of the old size scaled. An
//   empty framebuffer keeps the swapchain as it is.
// - No target is made on a surface whose extent is empty, as a minimized window's is. Once
//   a target's surface has such an extent, the frame whose acquire or present finds the
//   swapchain out of date has its rebuild fail and presents nothing, and the target takes
//   no frame until the surface has an extent again. On Windows the extent is asked for
//   before each frame too, since a WSI may go on presenting to a minimized window, as
//   Mesa's software one can; elsewhere only when the swapchain is gone, since on X11 the
//   query is a round trip to the server.

// The host's `VkSurfaceKHR`, which stays the host's: a live surface of the instance of the
// device that the targets on it render on, which outlives them.
Host_Surface :: distinct vk.SurfaceKHR

// What an overlay draws with (`Overlay`): a command buffer of its own, inside a render pass
// over the frame's image that keeps what the map drew, submitted after the frame's
// commands. Its pointers are Borrowed: valid until the overlay returns.
Overlay_Target :: struct {
	// The backend's `Gpu`, for the overlay's buffers and textures. What the overlay writes
	// to them now is written before its commands run, and what it destroys goes once they
	// are done (`vulkan_gpu_destroy_later` for its own objects).
	gpu:            ^Vulkan_Gpu,
	device:         ^Vulkan_Device,
	// The overlay's command buffer, which it records its draws into.
	command_buffer: vk.CommandBuffer,
	// The render pass the command buffer is in, for the overlay's pipelines: one color
	// attachment of the surface's format, no depth or stencil. It is the same for every
	// frame of a surface format.
	render_pass:    vk.RenderPass,
	// The size of the frame's image, in physical pixels.
	size:           mln_gfx.Size,
}

// Draws over each frame of a `Surface_Target` (`surface_target_set_overlay`). An
// implementation embeds it and finds itself with `container_of`.
Overlay :: struct {
	vtable: ^Overlay_VTable,
}

Overlay_VTable :: struct {
	// Records the overlay's draws over a frame.
	draw:    proc(self: ^Overlay, target: ^Overlay_Target),
	// Destroys what the overlay made on `gpu`, which no frame it records will use, and
	// frees it: it is replaced, or its target goes. `gpu` is nil where the backend's `Gpu`
	// goes too, which destroys what was made on it, or where the overlay never drew.
	destroy: proc(self: ^Overlay, gpu: ^Vulkan_Gpu),
}

// The mode a surface that has the modes `available` presents in: without tearing when the
// frame rate is capped, and otherwise without waiting for the display, tearing (immediate)
// rather than not (mailbox). Every surface has FIFO.
//
// A capped surface prefers mailbox to FIFO, which blocks acquiring and presenting on
// Wayland while the window isn't visible, which stalls the thread that renders.
@(private)
@(require_results)
present_mode :: proc(cap_frame_rate: bool, available: []vk.PresentModeKHR) -> vk.PresentModeKHR {
	preferred := [2]vk.PresentModeKHR{.IMMEDIATE, .MAILBOX}
	for mode in preferred[1 if cap_frame_rate else 0:] {
		for candidate in available {
			if candidate == mode {
				return mode
			}
		}
	}
	return .FIFO
}

// Frames presented to a window's surface.
//
// It implements `mln_gfx.Frame_Target` through `frame_target`, and is held by value. Make
// it with `surface_target_make`; free it with `surface_target_destroy`.
Surface_Target :: struct {
	frame_target:       mln_gfx.Frame_Target,
	resource:           Surface_Resource, // Owned.
	size:               mln_gfx.Size,
	// Whether the swapchain is rebuilt before the next frame.
	rebuild:            bool,
	// Whether `surface_target_take_readback` has a frame to wait for or to return.
	readback_requested: bool,
}

// A target on `backend`, a presenting backend, that presents to `window` through a
// swapchain of `framebuffer_size` physical pixels. With `cap_frame_rate` off, frames are
// presented without waiting for the display where the surface can (`present_mode`). Takes
// ownership of `window`, a strong reference.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` when the backend can't present to the window,
// or Vulkan has no surface for it, with `mln_gfx.Error_Kind.Invalid_State` when the
// window's surface has an empty extent, as a minimized window's has, and with
// `mln_gfx.Error_Kind.Failed` when the window gets no surface or swapchain.
//
// Returns memory from the backend's allocator; free it with `surface_target_destroy`.
@(require_results)
surface_target_make :: proc(
	backend: ^Renderer_Backend,
	window: ^mln_gfx.Window,
	framebuffer_size: mln_gfx.Size,
	cap_frame_rate: bool,
) -> (
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	provider := window_surface_provider(window, backend.gpu.allocator) or_return
	return surface_target_from_provider(backend, provider, framebuffer_size, cap_frame_rate)
}

// `surface_target_make` for the surfaces `provider` makes. Takes ownership of `provider`.
@(private)
@(require_results)
surface_target_from_provider :: proc(
	backend: ^Renderer_Backend,
	provider: Surface_Provider,
	framebuffer_size: mln_gfx.Size,
	cap_frame_rate: bool,
) -> (
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	provider := provider
	device := renderer_backend_device(backend)
	for name in provider.instance_extensions {
		if !device_has_instance_extension(device, name) {
			surface_provider_destroy(&provider)
			return {}, mln_gfx.error_unsupportedf("The Vulkan instance lacks %s", name)
		}
	}
	surface: vk.SurfaceKHR
	surface, err = provider.create_surface.call(provider.create_surface.env, device)
	if err != nil {
		surface_provider_destroy(&provider)
		return {}, err
	}
	return surface_target_on_surface(backend, surface, provider, framebuffer_size, cap_frame_rate)
}

// A target on `backend`, a presenting backend, that presents to the host's `surface`, which
// stays the host's: the target destroys the swapchain it makes, but not the surface, and
// can't make the surface again when it is lost.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` when the device's queue can't present to the
// surface, with `mln_gfx.Error_Kind.Invalid_State` when the surface has an empty extent,
// and with `mln_gfx.Error_Kind.Failed` when the surface gets no swapchain.
//
// Returns memory from the backend's allocator; free it with `surface_target_destroy`.
@(require_results)
surface_target_on_host_surface :: proc(
	backend: ^Renderer_Backend,
	surface: Host_Surface,
	framebuffer_size: mln_gfx.Size,
	cap_frame_rate: bool,
) -> (
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	return surface_target_on_surface(backend, vk.SurfaceKHR(surface), nil, framebuffer_size, cap_frame_rate)
}

// A target that presents to `surface`, which the target owns when `provider` made it, and
// which `provider` makes again when it is lost. A surface the queue can't present to fails
// with `Unsupported`, and one of an empty extent, such as a minimized window's, with
// `Invalid_State`. Takes ownership of `provider`, and with it of `surface`.
@(private = "file")
surface_target_on_surface :: proc(
	backend: ^Renderer_Backend,
	surface: vk.SurfaceKHR,
	provider: Maybe(Surface_Provider),
	framebuffer_size: mln_gfx.Size,
	cap_frame_rate: bool,
) -> (
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	device := renderer_backend_device(backend)
	if err = surface_check(device, surface); err != nil {
		if made, ours := provider.?; ours {
			surface_destroy(device, surface)
			surface_provider_destroy(&made)
		}
		return {}, err
	}
	modes, modes_result := surface_present_modes(device, surface)
	if modes_result != .SUCCESS {
		modes = nil
	}
	target = {
		frame_target = {vtable = &surface_target_vtable},
		resource = surface_resource_make(
			&backend.gpu,
			framebuffer_size,
			surface,
			provider,
			present_mode(cap_frame_rate, modes),
		),
		size = framebuffer_size,
	}
	// A window without a size yet gets its swapchain with one.
	if len(target.resource.images) == 0 && !mln_gfx.size_is_empty(framebuffer_size) {
		surface_target_destroy(&target)
		return {}, mln_gfx.error_failed("Failed to create a swapchain for the window")
	}
	return target, nil
}

// Whether `device` presents to `surface`, which has an area.
@(private = "file")
surface_check :: proc(device: ^Device, surface: vk.SurfaceKHR) -> mln_gfx.Error {
	shared := device.shared
	functions, has_surfaces := &shared.surface.?
	if !has_surfaces || shared.swapchain == nil {
		return mln_gfx.error_unsupported("The Vulkan device presents to no windows")
	}
	if surface == 0 {
		return mln_gfx.error_failed("The window has no Vulkan surface")
	}
	supported: b32
	result := functions.GetPhysicalDeviceSurfaceSupportKHR(
		shared.physical_device,
		shared.queue_family_index,
		surface,
		&supported,
	)
	if result != .SUCCESS || !supported {
		return mln_gfx.error_unsupported("The Vulkan device's queue can't present to the surface")
	}
	if extent, known := surface_extent(device, surface); known && extent_is_empty(extent) {
		return mln_gfx.error_invalid_state("The window is minimized or has no client area")
	}
	return nil
}

@(private = "file")
extent_is_empty :: proc(extent: vk.Extent2D) -> bool {
	return extent.width == 0 || extent.height == 0
}

// Destroys what `mln_gfx.frame_target_tear_down` didn't, once the device's work is done,
// and leaves its textures to the `Gpu`.
surface_target_destroy :: proc(self: ^Surface_Target) {
	surface_resource_destroy(&self.resource)
	self^ = {}
}

// The format of the swapchain's images.
@(require_results)
surface_target_color_format :: proc(self: ^Surface_Target) -> vk.Format {
	return self.resource.color_format
}

// Copies the frame being drawn, or else the next one, when it is presented (see
// `surface_target_take_readback`).
surface_target_request_readback :: proc(self: ^Surface_Target) {
	self.resource.read_requested = true
	self.readback_requested = true
}

// The frame copied after `surface_target_request_readback`, once presented, with what the
// overlay drew over it. Returns memory from `allocator`; free with
// `mln_gfx.frame_pixels_destroy`.
surface_target_take_readback :: proc(
	self: ^Surface_Target,
	gpu: ^Vulkan_Gpu,
	allocator := context.allocator,
) -> (
	pixels: mln_gfx.Frame_Pixels,
	ok: bool,
) {
	if !self.readback_requested || self.resource.read_requested {
		return {}, false
	}
	self.readback_requested = false
	return surface_resource_read_image(&self.resource, gpu, allocator)
}

// Draws `overlay` over each frame from now on, after the map and before the frame is
// presented (and read back), or stops with nil. The overlay it replaces destroys what it
// made on `gpu`. Takes ownership of `overlay`.
surface_target_set_overlay :: proc(self: ^Surface_Target, gpu: ^Vulkan_Gpu, overlay: ^Overlay) {
	surface_resource_set_overlay(&self.resource, gpu, overlay)
}

// `destroy` is nil: the target is held by value.
@(private = "file", rodata)
surface_target_vtable := mln_gfx.Frame_Target_VTable {
	begin_frame = surface_target_begin_frame,
	end_frame   = surface_target_end_frame,
	resize      = surface_target_resize,
	tear_down   = surface_target_tear_down,
}

// Sets the size of the window's framebuffer, in pixels. The next frame to begin is drawn
// into a swapchain of that size, or of the size the surface has where the window system
// gives it one; a frame already begun keeps the swapchain it began in.
@(private = "file")
surface_target_resize :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu, size: mln_gfx.Size) {
	self := container_of(target, Surface_Target, "frame_target")
	self.size = size
	if mln_gfx.size_is_empty(size) {
		return
	}
	surface_resource_request_extent(&self.resource, size)
	if self.resource.extent != {size.width, size.height} || len(self.resource.images) == 0 {
		self.rebuild = true
	}
}

// Acquires the frame's image. No frame is drawn into an empty framebuffer, nor on Windows
// to a surface of an empty extent, such as a minimized window's. A swapchain that couldn't
// be made, as for such a surface, is made again before the frame, once the surface has an
// extent.
@(private = "file")
surface_target_begin_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	self := container_of(target, Surface_Target, "frame_target")
	if mln_gfx.size_is_empty(self.size) {
		return {}, false
	}
	unbuilt := len(self.resource.images) == 0
	if unbuilt || ODIN_OS == .Windows {
		if extent, known := surface_resource_current_extent(&self.resource); known && extent_is_empty(extent) {
			return {}, false
		}
	}
	if self.rebuild || unbuilt {
		surface_resource_request_update(&self.resource, false)
	}
	self.rebuild = false
	return surface_resource_begin_frame(&self.resource, container_of(gpu, Vulkan_Gpu, "gpu"))
}

// Draws the overlay over the frame, reads it back if asked, and presents it.
@(private = "file")
surface_target_end_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	self := container_of(target, Surface_Target, "frame_target")
	return surface_resource_end_frame(&self.resource, container_of(gpu, Vulkan_Gpu, "gpu"))
}

@(private = "file")
surface_target_tear_down :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) {
	self := container_of(target, Surface_Target, "frame_target")
	surface_resource_tear_down(&self.resource, container_of(gpu, Vulkan_Gpu, "gpu"))
}
