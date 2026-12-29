package mln_engine

@(require) import "base:runtime"
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"
@(require) import vk "vendor:vulkan" // feature: vulkan

// Vulkan backend glue for targets, rings, surfaces, and devices.

when HAS_VULKAN {
	// A ring of the host's Vulkan images. Takes ownership of `images`.
	@(require_results)
	borrowed_ring_vulkan :: proc(images: mln_vulkan.Borrowed_Images) -> Borrowed_Ring {
		return {kind = images}
	}

	// The host's `VkSurfaceKHR`, which a session on the Vulkan device whose
	// instance made it presents to. The surface stays the host's.
	@(require_results)
	device_surface_vulkan :: proc(surface: mln_vulkan.Host_Surface) -> Device_Surface {
		return device_surface_of(surface)
	}

	@(private)
	vulkan_native_texture :: proc(
		texture: mln_gfx.Native_Texture_Vulkan,
		device: ^mln_vulkan.Device,
	) -> Frame_Texture_Kind {
		return Frame_Texture_Kind_Vulkan {
			image = texture.image,
			view = texture.view,
			device = u64(uintptr(mln_vulkan.device_raw(device).device)),
			format = texture.format,
			layout = texture.layout,
		}
	}

	@(private)
	vulkan_ring_depth_stencil_format :: proc(
		images: ^mln_vulkan.Borrowed_Images,
	) -> (
		format: mln_gfx.Depth_Stencil_Format,
		ok: bool,
	) {
		depth := (&images.depth.?) or_return
		return mln_vulkan.depth_stencil_format(depth.format)
	}

	@(private)
	vulkan_ring_same_texture :: proc(
		images: ^mln_vulkan.Borrowed_Images,
		slot: int,
		others: ^mln_vulkan.Borrowed_Images,
		other_slot: int,
	) -> bool {
		if slot < 0 || slot >= len(images.images) || other_slot < 0 || other_slot >= len(others.images) {
			return false
		}
		return images.images[slot].image == others.images[other_slot].image
	}

	// The texture names its objects by handle and owns nothing.
	@(private)
	vulkan_ring_texture :: proc(
		images: ^mln_vulkan.Borrowed_Images,
		slot: int,
		device: ^mln_vulkan.Device,
	) -> Maybe(Frame_Texture) {
		if slot < 0 || slot >= len(images.images) {
			return nil
		}
		depth: Maybe(mln_gfx.Frame_Depth)
		if borrowed, ok := &images.depth.?; ok && slot < len(borrowed.images) {
			image := borrowed.images[slot]
			depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_Vulkan {
					image = u64(image.image),
					view = u64(image.view),
					format = i32(borrowed.format),
					layout = i32(borrowed.final_layout),
				},
			}
		}
		image := images.images[slot]
		return Frame_Texture {
			size = images.size,
			kind = Frame_Texture_Kind_Vulkan {
				image = u64(image.image),
				view = u64(image.view),
				device = u64(uintptr(mln_vulkan.device_raw(device).device)),
				format = i32(images.format),
				layout = i32(images.final_layout),
			},
			depth = depth,
		}
	}

	// The Vulkan instance extension that makes the surfaces of `surface`'s type.
	@(private)
	vulkan_surface_extension :: proc(surface: Surface_Type) -> (name: string, ok: bool) {
		switch surface {
		case .Metal_Layer, .D3d12_Composition:
		case .Win32:
			return vk.KHR_WIN32_SURFACE_EXTENSION_NAME, true
		case .Xlib:
			return vk.KHR_XLIB_SURFACE_EXTENSION_NAME, true
		case .Xcb:
			return vk.KHR_XCB_SURFACE_EXTENSION_NAME, true
		case .Wayland:
			return vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME, true
		case .Android_Ndk:
			return vk.KHR_ANDROID_SURFACE_EXTENSION_NAME, true
		case .Ohos_Ndk:
			return mln_vulkan.OHOS_SURFACE_EXTENSION_NAME, true
		}
		return "", false
	}

	// Returns memory from `allocator`; free with `target_device_destroy`.
	@(private)
	vulkan_create_device :: proc(
		adapter: Maybe(Adapter),
		power_preference: mln_gfx.Power_Preference,
		allocator: runtime.Allocator,
	) -> (
		device: Target_Device,
		err: mln_style.Error,
	) {
		made: mln_vulkan.Device
		made_err: mln_gfx.Error
		if named, given := adapter.?; given {
			switch id in named {
			case int:
				made, made_err = mln_vulkan.device_make(id, allocator)
			case [16]u8:
				made, made_err = mln_vulkan.device_with_adapter_id(mln_vulkan.Adapter_Uuid(id), allocator)
			case [8]u8:
				made, made_err = mln_vulkan.device_with_adapter_id(mln_vulkan.Adapter_Luid(id), allocator)
			}
		} else {
			made, made_err = mln_vulkan.device_with_power_preference(power_preference, allocator)
		}
		if made_err != nil {
			return {}, gfx_error(made_err)
		}
		return made, nil
	}

	@(private)
	vulkan_borrowed_sync_kinds :: proc(
		device: ^mln_vulkan.Device,
		images: ^mln_vulkan.Borrowed_Images,
	) -> (
		plan: mln_gfx.Sync_Plan,
		err: mln_style.Error,
	) {
		gfx_error(mln_vulkan.borrowed_images_check(images, device)) or_return
		return mln_vulkan.device_sync_kinds(device), nil
	}

	@(private)
	vulkan_export_plan :: proc(
		device: ^mln_vulkan.Device,
		ring: ^mln_gfx.Exported_Ring,
	) -> (
		plan: mln_gfx.Export_Plan,
		err: mln_style.Error,
	) {
		kind, plan_err := mln_vulkan.plan(device, ring)
		if plan_err != nil {
			return {}, gfx_error(plan_err)
		}
		return {kind = kind, sync = mln_vulkan.sync_kinds(device)}, nil
	}

	// The procs that `Local_Backend`'s Vulkan cases call (target_local.odin).

	// Takes ownership of `images`. The target's memory comes from `allocator`;
	// free it with `mln_gfx.borrowed_target_destroy`.
	@(private)
	vulkan_backend_borrowed :: proc(
		self: ^mln_vulkan.Renderer_Backend,
		images: mln_vulkan.Borrowed_Images,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_vulkan.Borrowed_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.borrowed_target_make(
			mln_vulkan.vulkan_ring_type,
			&self.renderer_backend,
			images,
			producer,
			allocator,
		)
		if made_err != nil {
			return {}, gfx_error(made_err)
		}
		return made, nil
	}

	// The target's memory comes from `allocator`; free it with
	// `mln_gfx.exported_target_destroy`.
	@(private)
	vulkan_backend_exported :: proc(
		self: ^mln_vulkan.Renderer_Backend,
		ring: ^mln_gfx.Exported_Ring,
		kind: mln_gfx.Export_Kind,
		size: mln_gfx.Size,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_vulkan.Exported_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.exported_target_make(
			mln_vulkan.vulkan_exporter_type,
			&self.renderer_backend,
			ring,
			kind,
			size,
			producer,
			allocator,
		)
		if made_err != nil {
			return {}, gfx_error(made_err)
		}
		return made, nil
	}

	// Takes ownership of `surface` and `overlay`. Returns memory from
	// `allocator`; free with the target's `destroy` slot.
	@(private)
	vulkan_backend_surface :: proc(
		self: ^mln_vulkan.Renderer_Backend,
		surface: Device_Surface,
		overlay: Maybe(Surface_Overlay),
		size: mln_gfx.Size,
		allocator: runtime.Allocator,
	) -> (
		target: ^mln_gfx.Frame_Target,
		err: mln_style.Error,
	) {
		surface := surface
		defer device_surface_destroy(&surface)
		own :: proc(overlay: Surface_Overlay) -> (value: ^mln_vulkan.Overlay, other: Maybe(Surface_Overlay)) {
			if vulkan, ok := overlay.(Surface_Overlay_Vulkan); ok {
				return vulkan, nil
			}
			return nil, overlay
		}
		drawn_over, _ := overlay_of(^mln_vulkan.Overlay, overlay, own) or_return
		made: mln_vulkan.Surface_Target
		made_err: mln_gfx.Error
		#partial switch kind in surface.kind {
		case ^mln_gfx.Window:
			made, made_err = mln_vulkan.surface_target_make(
				self,
				mln_gfx.window_retain(kind),
				size,
				surface.cap_frame_rate,
			)
		case Surface_Kind_Vulkan:
			made, made_err = mln_vulkan.surface_target_on_host_surface(self, kind, size, surface.cap_frame_rate)
		case:
			err = no_surface()
		}
		if made_err != nil {
			err = gfx_error(made_err)
		}
		if err != nil {
			if drawn_over != nil {
				drawn_over.vtable.destroy(drawn_over, nil)
			}
			return nil, err
		}
		mln_vulkan.surface_target_set_overlay(&made, &self.gpu, drawn_over)
		return frame_target_create(made, mln_vulkan.surface_target_destroy, allocator), nil
	}

	// Takes ownership of `init`. Returns memory from `allocator`; free with
	// `gfx_destroy`.
	@(private)
	vulkan_gfx_create :: proc(
		device: ^mln_vulkan.Device,
		init: Frames_Init,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		backend, backend_err := mln_vulkan.renderer_backend_make(device, allocator)
		if backend_err != nil {
			init := init
			frames_init_destroy(&init)
			return nil, gfx_error(backend_err)
		}
		return gfx(backend, init, allocator)
	}

	// A backend of a surface's own: `vulkan_gfx_create` on one that presents.
	@(private)
	vulkan_presenting_gfx_create :: proc(
		device: ^mln_vulkan.Device,
		init: Frames_Init,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		backend, backend_err := mln_vulkan.renderer_backend_presenting(device, allocator)
		if backend_err != nil {
			init := init
			frames_init_destroy(&init)
			return nil, gfx_error(backend_err)
		}
		return gfx(backend, init, allocator)
	}
}
