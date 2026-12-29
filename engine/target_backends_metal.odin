package mln_engine

@(require) import "base:runtime"
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"
@(require) import "mln:support"

// Metal backend glue for targets, rings, surfaces, and devices.

when HAS_METAL {
	// A ring of the host's Metal textures. Takes ownership of `textures`.
	@(require_results)
	borrowed_ring_metal :: proc(textures: mln_mtl.Borrowed_Textures) -> Borrowed_Ring {
		return {kind = textures}
	}

	// A `CAMetalLayer`, which a session on Metal presents to. It must
	// outlive the session's use of it, as a window must. Takes ownership of
	// `layer`.
	@(require_results)
	device_surface_metal_layer :: proc(layer: mln_mtl.Layer) -> Device_Surface {
		return device_surface_of(layer)
	}

	@(private)
	native_texture :: proc(texture: u64, pixel_format: u64, device: ^mln_mtl.Device) -> Frame_Texture_Kind {
		return Frame_Texture_Kind_Metal {
			texture = texture,
			device = u64(uintptr(device.device)),
			pixel_format = pixel_format,
		}
	}

	@(private)
	ring_depth_stencil_format :: proc(
		textures: ^mln_mtl.Borrowed_Textures,
	) -> (
		format: mln_gfx.Depth_Stencil_Format,
		ok: bool,
	) {
		if format, found := mln_mtl.borrowed_textures_depth_pixel_format(textures);
		   found && format == .Depth32Float_Stencil8 {
			return .Depth32_Float_Stencil8, true
		}
		return
	}

	@(private)
	ring_same_texture :: proc(
		textures: ^mln_mtl.Borrowed_Textures,
		slot: int,
		others: ^mln_mtl.Borrowed_Textures,
		other_slot: int,
	) -> bool {
		if slot < 0 || slot >= len(textures.textures) || other_slot < 0 || other_slot >= len(others.textures) {
			return false
		}
		return textures.textures[slot] == others.textures[other_slot]
	}

	// The texture names its objects by address and owns nothing.
	@(private)
	ring_texture :: proc(
		textures: ^mln_mtl.Borrowed_Textures,
		slot: int,
		device: ^mln_mtl.Device,
	) -> Maybe(Frame_Texture) {
		if slot < 0 || slot >= len(textures.textures) {
			return nil
		}
		depth: Maybe(mln_gfx.Frame_Depth)
		if slot < len(textures.depth_textures) {
			if pixel_format, ok := mln_mtl.borrowed_textures_depth_pixel_format(textures); ok {
				depth = mln_gfx.Frame_Depth {
					texture = mln_gfx.Native_Texture_Metal {
						texture = u64(uintptr(textures.depth_textures[slot])),
						pixel_format = u64(pixel_format),
					},
				}
			}
		}
		return Frame_Texture {
			size = textures.size,
			kind = Frame_Texture_Kind_Metal {
				texture = u64(uintptr(textures.textures[slot])),
				device = u64(uintptr(device.device)),
				pixel_format = u64(mln_mtl.borrowed_textures_pixel_format(textures)),
			},
			depth = depth,
		}
	}

	// Returns memory from `allocator`; free with `target_device_destroy`.
	@(private)
	create_device :: proc(
		adapter: Maybe(Adapter),
		power_preference: mln_gfx.Power_Preference,
		allocator := context.allocator,
	) -> (
		device: Target_Device,
		err: mln_style.Error,
	) {
		index, ok := adapter_index(.Metal, adapter) or_return
		made: mln_mtl.Device
		made_err: mln_gfx.Error
		if ok {
			made, made_err = mln_mtl.device_make(index, allocator)
		} else {
			made, made_err = mln_mtl.device_with_power_preference(power_preference, allocator)
		}
		if made_err != nil {
			return {}, gfx_error(made_err)
		}
		return made, nil
	}

	@(private)
	borrowed_sync_kinds :: proc(
		device: ^mln_mtl.Device,
		textures: ^mln_mtl.Borrowed_Textures,
	) -> (
		plan: mln_gfx.Sync_Plan,
		err: mln_style.Error,
	) {
		gfx_error(mln_mtl.borrowed_textures_check(textures, device)) or_return
		return mln_mtl.borrowed_textures_sync_kinds(device), nil
	}

	@(private)
	export_plan :: proc(
		device: ^mln_mtl.Device,
		ring: ^mln_gfx.Exported_Ring,
	) -> (
		plan: mln_gfx.Export_Plan,
		err: mln_style.Error,
	) {
		kind, plan_err := mln_mtl.plan(device, ring)
		if plan_err != nil {
			return {}, gfx_error(plan_err)
		}
		return {kind = kind, sync = mln_mtl.sync_kinds(device)}, nil
	}

	// The procs that `Local_Backend`'s Metal cases call (target_local.odin).

	// Takes ownership of `ring`, whose textures move to the result.
	@(private)
	renderer_backend_ring_textures :: proc(ring: Ring_Kind) -> (textures: mln_mtl.Borrowed_Textures, ok: bool) {
		textures, ok = ring.(Ring_Kind_Metal)
		if !ok {
			other := ring
			ring_kind_destroy(&other)
		}
		return textures, ok
	}

	@(private)
	renderer_backend_by_type :: proc(self: ^mln_mtl.Renderer_Backend) -> Backend_Ref {
		return Backend_Ref_Metal(self)
	}

	// Takes ownership of `textures`. The target's memory comes from
	// `allocator`; free it with `mln_gfx.borrowed_target_destroy`.
	@(private)
	renderer_backend_borrowed :: proc(
		self: ^mln_mtl.Renderer_Backend,
		textures: mln_mtl.Borrowed_Textures,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_mtl.Borrowed_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.borrowed_target_make(
			mln_mtl.metal_ring_type,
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
	renderer_backend_exported :: proc(
		self: ^mln_mtl.Renderer_Backend,
		device: ^Target_Device,
		ring: ^mln_gfx.Exported_Ring,
		kind: mln_gfx.Export_Kind,
		size: mln_gfx.Size,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_mtl.Exported_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.exported_target_make(
			mln_mtl.metal_exporter_type,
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
	renderer_backend_surface :: proc(
		self: ^mln_mtl.Renderer_Backend,
		surface: Device_Surface,
		overlay: Maybe(Surface_Overlay),
		size: mln_gfx.Size,
		allocator: runtime.Allocator,
	) -> (
		target: ^mln_gfx.Frame_Target,
		err: mln_style.Error,
	) {
		surface := surface
		overlay := overlay
		cap_frame_rate := surface.cap_frame_rate
		layer: mln_mtl.Layer
		#partial switch kind in surface.kind {
		case Surface_Kind_Metal_Layer:
			// The layer moves out of the surface.
			layer = kind
		case ^mln_gfx.Window:
			layer_err: mln_gfx.Error
			layer, layer_err = mln_mtl.layer_of_window(kind)
			device_surface_destroy(&surface)
			if layer_err != nil {
				maybe_overlay_destroy(&overlay)
				return nil, gfx_error(layer_err)
			}
		case:
			device_surface_destroy(&surface)
			maybe_overlay_destroy(&overlay)
			return nil, no_surface()
		}
		own :: proc(overlay: Surface_Overlay) -> (value: mln_mtl.Overlay, other: Maybe(Surface_Overlay)) {
			if metal, ok := overlay.(Surface_Overlay_Metal); ok {
				return metal, nil
			}
			return {}, overlay
		}
		metal_overlay, has_overlay, overlay_err := overlay_of(mln_mtl.Overlay, overlay, own)
		if overlay_err != nil {
			mln_mtl.layer_destroy(&layer)
			return nil, overlay_err
		}
		made := mln_mtl.surface_target_make(self, layer, size, cap_frame_rate, allocator)
		mln_mtl.surface_target_set_overlay(&made, metal_overlay if has_overlay else nil)
		return frame_target_create(made, mln_mtl.surface_target_destroy, allocator), nil
	}

	// Takes ownership of `init`. Returns memory from `allocator`; free with
	// `gfx_destroy`.
	@(private)
	metal_gfx_create :: proc(
		device: ^mln_mtl.Device,
		init: Frames_Init,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		return gfx(mln_mtl.renderer_backend_make(device, allocator), init, allocator)
	}
}
