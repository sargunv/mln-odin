package mln_engine

@(require) import "base:runtime"
@(require) import "core:sync" // feature: d3d12
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"

// Direct3D 12 backend glue for targets, rings, surfaces, and devices.

when HAS_D3D12 {
	// A ring of the host's D3D12 textures, of the D3D12 device that renders
	// into them. Takes ownership of `textures`.
	@(require_results)
	borrowed_ring_d3d12 :: proc(textures: mln_d3d12.Borrowed_Textures) -> Borrowed_Ring {
		return {kind = textures}
	}

	// A composition swap chain that a session on D3D12 makes and presents to,
	// which `composition` shows: a DirectComposition visual shows it once the
	// host commits its device after the attach, and a XAML `SwapChainPanel` at
	// once. The composition must outlive the session's use of it, as a window
	// must. The swap chain has the target's size in pixels, with premultiplied
	// alpha; the host scales its visual for the display's scale factor.
	//
	// A `SwapChainPanel` takes its swap chain only on its UI thread: make the
	// surface there, and attach it with a driver on the caller's thread,
	// serviced on that thread. A session that makes its swap chain on another
	// thread fails with `mln_style.Error_Kind.Unsupported`.
	//
	// Takes ownership of `composition`.
	@(require_results)
	device_surface_d3d12_composition :: proc(composition: mln_d3d12.Composition) -> Device_Surface {
		return device_surface_of(
			Surface_Kind_D3d12_Composition{composition = composition, thread = sync.current_thread_id()},
		)
	}

	@(private)
	d3d12_native_texture :: proc(
		texture: mln_gfx.Native_Texture_D3d12,
		device: ^mln_d3d12.Device,
	) -> Frame_Texture_Kind {
		return Frame_Texture_Kind_D3d12 {
			resource = texture.resource,
			device = u64(uintptr(mln_d3d12.device_device(device))),
			format = texture.format,
			state = texture.state,
		}
	}

	@(private)
	d3d12_ring_depth_stencil_format :: proc(
		textures: ^mln_d3d12.Borrowed_Textures,
	) -> (
		format: mln_gfx.Depth_Stencil_Format,
		ok: bool,
	) {
		depth := mln_d3d12.borrowed_textures_depth_format(textures).? or_return
		return mln_d3d12.depth_stencil_format(depth)
	}

	@(private)
	d3d12_ring_same_texture :: proc(
		textures: ^mln_d3d12.Borrowed_Textures,
		slot: int,
		others: ^mln_d3d12.Borrowed_Textures,
		other_slot: int,
	) -> bool {
		if slot < 0 || slot >= len(textures.textures) || other_slot < 0 || other_slot >= len(others.textures) {
			return false
		}
		return textures.textures[slot] == others.textures[other_slot]
	}

	// The texture names its objects by handle and owns nothing.
	@(private)
	d3d12_ring_texture :: proc(
		textures: ^mln_d3d12.Borrowed_Textures,
		slot: int,
		device: ^mln_d3d12.Device,
	) -> Maybe(Frame_Texture) {
		if slot < 0 || slot >= len(textures.textures) {
			return nil
		}
		depth: Maybe(mln_gfx.Frame_Depth)
		if format, has_depth := mln_d3d12.borrowed_textures_depth_format(textures).?;
		   has_depth && slot < len(textures.depth_textures) {
			depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_D3d12 {
					resource = u64(uintptr(textures.depth_textures[slot])),
					format = u32(format),
					state = transmute(u32)textures.depth_state,
				},
			}
		}
		return Frame_Texture {
			size = textures.size,
			kind = Frame_Texture_Kind_D3d12 {
				resource = u64(uintptr(textures.textures[slot])),
				device = u64(uintptr(mln_d3d12.device_device(device))),
				format = u32(mln_d3d12.borrowed_textures_format(textures)),
				state = transmute(u32)textures.state,
			},
			depth = depth,
		}
	}

	@(private)
	d3d12_borrowed_sync_kinds :: proc(
		device: ^mln_d3d12.Device,
		textures: ^mln_d3d12.Borrowed_Textures,
	) -> (
		plan: mln_gfx.Sync_Plan,
		err: mln_style.Error,
	) {
		gfx_error(mln_d3d12.borrowed_textures_check(textures, device)) or_return
		return mln_d3d12.borrowed_textures_sync_kinds(), nil
	}

	@(private)
	d3d12_export_plan :: proc(
		device: ^mln_d3d12.Device,
		ring: ^mln_gfx.Exported_Ring,
	) -> (
		plan: mln_gfx.Export_Plan,
		err: mln_style.Error,
	) {
		kind, plan_err := mln_d3d12.plan(device, ring)
		if plan_err != nil {
			return {}, gfx_error(plan_err)
		}
		return {kind = kind, sync = mln_d3d12.sync_kinds()}, nil
	}

	// The procs that `Local_Backend`'s D3D12 cases call (target_local.odin).

	// Takes ownership of `textures`. The target's memory comes from
	// `allocator`; free it with `mln_gfx.borrowed_target_destroy`.
	@(private)
	d3d12_backend_borrowed :: proc(
		self: ^mln_d3d12.Renderer_Backend,
		textures: mln_d3d12.Borrowed_Textures,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_d3d12.Borrowed_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.borrowed_target_make(
			mln_d3d12.d3d12_ring_type,
			&self.renderer_backend,
			textures,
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
	d3d12_backend_exported :: proc(
		self: ^mln_d3d12.Renderer_Backend,
		ring: ^mln_gfx.Exported_Ring,
		kind: mln_gfx.Export_Kind,
		size: mln_gfx.Size,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_d3d12.Exported_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.exported_target_make(
			mln_d3d12.d3d12_exporter_type,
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
	d3d12_backend_surface :: proc(
		self: ^mln_d3d12.Renderer_Backend,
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
		own :: proc(overlay: Surface_Overlay) -> (value: ^mln_d3d12.Overlay, other: Maybe(Surface_Overlay)) {
			if d3d12, ok := overlay.(Surface_Overlay_D3d12); ok {
				return d3d12, nil
			}
			return nil, overlay
		}
		drawn_over, _ := overlay_of(^mln_d3d12.Overlay, overlay, own) or_return
		made: mln_d3d12.Surface_Target
		made_err: mln_gfx.Error
		#partial switch kind in surface.kind {
		case ^mln_gfx.Window:
			made, made_err = mln_d3d12.surface_target_make(self, mln_gfx.window_retain(kind), size)
		case Surface_Kind_D3d12_Composition:
			if mln_d3d12.composition_is_swap_chain_panel(kind.composition) && kind.thread != sync.current_thread_id() {
				err = mln_style.error_unsupported(
					"a SwapChainPanel takes its swap chain on its UI thread, which made the surface: attach it with a driver on the caller's thread, serviced there",
				)
			} else {
				made, made_err = mln_d3d12.surface_target_for_composition(
					self,
					mln_d3d12.composition_clone(kind.composition),
					size,
				)
			}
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
		mln_d3d12.surface_target_set_overlay(&made, &self.gpu, drawn_over)
		return frame_target_create(made, mln_d3d12.surface_target_destroy, allocator), nil
	}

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
