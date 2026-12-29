package mln_engine

@(require) import "base:runtime"
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"

// Direct3D 12 backend glue for targets, rings, surfaces, and devices.

when HAS_D3D12 {
	// Returns memory from `allocator`; free with `target_device_destroy`.
	@(private)
	d3d12_create_device :: proc(
		adapter: Maybe(Adapter),
		power_preference: mln_gfx.Power_Preference,
		allocator: runtime.Allocator,
	) -> (
		device: Target_Device,
		err: mln_style.Error,
	) {
		made: mln_d3d12.Device
		made_err: mln_gfx.Error
		if named, given := adapter.?; given {
			switch id in named {
			case int:
				made, made_err = mln_d3d12.device_make(id, allocator)
			case [8]u8:
				made, made_err = mln_d3d12.device_with_luid(mln_d3d12.Adapter_Luid(id), allocator)
			case [16]u8:
				made_err = mln_gfx.error_unsupported("D3D12 names no GPU by UUID")
			}
		} else {
			made, made_err = mln_d3d12.device_with_power_preference(power_preference, allocator)
		}
		if made_err != nil {
			return {}, gfx_error(made_err)
		}
		return made, nil
	}

	// Takes ownership of `init`. Returns memory from `allocator`; free with
	// `gfx_destroy`.
	@(private)
	d3d12_gfx_create :: proc(
		device: ^mln_d3d12.Device,
		init: Frames_Init,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		backend, backend_err := mln_d3d12.renderer_backend_make(device, allocator)
		if backend_err != nil {
			init := init
			frames_init_destroy(&init)
			return nil, gfx_error(backend_err)
		}
		return gfx(backend, init, allocator)
	}
}
