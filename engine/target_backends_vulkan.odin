package mln_engine

@(require) import "base:runtime"
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"

// Vulkan backend glue for targets and devices.

when HAS_VULKAN {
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
}
