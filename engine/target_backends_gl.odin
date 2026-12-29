package mln_engine

@(require) import "base:runtime"
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"
@(require) import "mln:support" // feature: gl

// OpenGL backend glue for targets, rings, surfaces, and devices.

when HAS_NATIVE_GL {
	// A ring of the host's OpenGL textures, on a device that wraps the host's context. Takes
	// ownership of `textures`.
	@(require_results)
	borrowed_ring_gl :: proc(textures: mln_gl.Borrowed_Textures) -> Borrowed_Ring {
		return {kind = textures}
	}

	// The host's `EGLSurface`, which a session on the OpenGL device that wraps the host's
	// context presents to. The surface stays the host's.
	@(require_results)
	device_surface_gl :: proc(surface: mln_gl.Host_Surface) -> Device_Surface {
		return device_surface_of(surface)
	}

	@(private = "file")
	GL_TEXTURE_2D :: 0x0DE1

	@(private)
	gl_ring_same_texture :: proc(
		textures: ^mln_gl.Borrowed_Textures,
		slot: int,
		others: ^mln_gl.Borrowed_Textures,
		other_slot: int,
	) -> bool {
		if slot < 0 || slot >= len(textures.textures) || other_slot < 0 || other_slot >= len(others.textures) {
			return false
		}
		return textures.textures[slot] == others.textures[other_slot]
	}

	// The texture names its objects by handle and owns nothing.
	@(private)
	gl_ring_texture :: proc(textures: ^mln_gl.Borrowed_Textures, slot: int) -> Maybe(Frame_Texture) {
		if slot < 0 || slot >= len(textures.textures) {
			return nil
		}
		frame := Frame_Texture {
			size = textures.size,
			kind = Frame_Texture_Kind_Open_Gl{texture = textures.textures[slot], target = GL_TEXTURE_2D},
		}
		if slot < len(textures.depth_textures) {
			frame.depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_Open_Gl {
					texture = textures.depth_textures[slot],
					target = GL_TEXTURE_2D,
				},
			}
		}
		return frame
	}

	@(private)
	gl_borrowed_sync_kinds :: proc(device: ^mln_gl.Device) -> (plan: mln_gfx.Sync_Plan, err: mln_style.Error) {
		if !mln_gl.device_is_host(device) {
			return {}, mln_style.error_unsupported("an OpenGL ring renders on a device in the share group of the host's context")
		}
		return mln_gl.BORROWED_TEXTURES_SYNC_KINDS, nil
	}

	@(private)
	gl_export_plan :: proc(
		device: ^mln_gl.Device,
		ring: ^mln_gfx.Exported_Ring,
	) -> (
		plan: mln_gfx.Export_Plan,
		err: mln_style.Error,
	) {
		kind, plan_err := mln_gl.plan(device, ring)
		if plan_err != nil {
			return {}, gfx_error(plan_err)
		}
		return {kind = kind, sync = mln_gl.sync_kinds(device)}, nil
	}

	// The procs that `Local_Backend`'s OpenGL cases call (target_local.odin).

	// Takes ownership of `textures`. The target's memory comes from `allocator`; free it with
	// `mln_gfx.borrowed_target_destroy`.
	@(private)
	gl_backend_borrowed :: proc(
		self: ^mln_gl.Renderer_Backend,
		textures: mln_gl.Borrowed_Textures,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_gl.Borrowed_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.borrowed_target_make(
			mln_gl.gl_ring_type,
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
	gl_backend_exported :: proc(
		self: ^mln_gl.Renderer_Backend,
		ring: ^mln_gfx.Exported_Ring,
		kind: mln_gfx.Export_Kind,
		size: mln_gfx.Size,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_gl.Exported_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.exported_target_make(
			mln_gl.gl_exporter_type,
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

	// A backend of a context that is current on the host's EGL surface, `init.surface`, and
	// the target that presents to it. It draws no overlay. Takes ownership of `init`. Returns
	// memory from `allocator`; free with `gfx_destroy`.
	@(private)
	gl_host_surface_gfx_create :: proc(
		device: ^mln_gl.Device,
		init: Frames_Init_Surface,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		init := init
		defer {
			device_surface_destroy(&init.surface)
			maybe_overlay_destroy(&init.overlay)
		}
		surface, is_host := init.surface.kind.(Surface_Kind_Gl)
		if !is_host {
			return nil, mln_style.error_unsupported("the surface is no EGL surface of the host's")
		}
		if init.overlay != nil {
			return nil, mln_style.error_unsupported("a host's EGL surface takes no overlay")
		}
		backend, target, made_err := mln_gl.host_surface_target_make(device, surface, init.size, allocator)
		if made_err != nil {
			return nil, gfx_error(made_err)
		}
		return presenting(backend, frame_target_create(target, nil, allocator), allocator), nil
	}
}

when HAS_GL_WINDOW {
	// A backend of a context of the display of the window of `init.surface`, and the target
	// that presents to the window. Takes ownership of `init`. Returns memory from
	// `allocator`; free with `gfx_destroy`.
	@(private)
	gl_window_gfx_create :: proc(
		init: Frames_Init_Surface,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		own :: proc(overlay: Surface_Overlay) -> (value: mln_gl.Overlay, other: Maybe(Surface_Overlay)) {
			if gl, ok := overlay.(Surface_Overlay_Gl); ok {
				return gl, nil
			}
			return {}, overlay
		}
		drawn_over, has_overlay, overlay_err := overlay_of(mln_gl.Overlay, init.overlay, own)
		surface := init.surface
		window, is_window := surface.kind.(^mln_gfx.Window)
		if overlay_err != nil || !is_window {
			device_surface_destroy(&surface)
			support.closure_destroy(&drawn_over)
			if overlay_err != nil {
				return nil, overlay_err
			}
			return nil, mln_style.error_unsupported("the surface is no window")
		}
		backend, target, made_err := mln_gl.surface_target_make(window, init.size, surface.cap_frame_rate, allocator)
		if made_err != nil {
			support.closure_destroy(&drawn_over)
			return nil, gfx_error(made_err)
		}
		if has_overlay {
			mln_gl.surface_target_set_overlay(&target, &backend.gpu, drawn_over)
		}
		boxed := frame_target_create(target, mln_gl.surface_target_destroy, allocator)
		return presenting(backend, boxed, allocator), nil
	}
}

when HAS_GL_DEVICE {
	// Returns memory from `allocator`; free with `target_device_destroy`.
	@(private)
	gl_create_device :: proc(
		options: Device_Options,
		allocator: runtime.Allocator,
	) -> (
		device: Target_Device,
		err: mln_style.Error,
	) {
		// An OpenGL device renders on the one GPU of its display, so its list of
		// GPUs holds that one.
		index, named := adapter_index(.Open_GL, options.adapter) or_return
		if named && index != 0 {
			return {}, mln_style.error_not_foundf("adapter_index %d is past OpenGL's one GPU", index)
		}
		made, made_err := mln_gl.device_make(
			{api = .Gl if options.gl_api == .Gl else .Gles, single_context = options.gl_single_context},
			allocator,
		)
		if made_err != nil {
			return {}, gfx_error(made_err)
		}
		return made, nil
	}
}

when HAS_NATIVE_GL {
	// Takes ownership of `init`. Returns memory from `allocator`; free with
	// `gfx_destroy`.
	@(private)
	gl_gfx_create :: proc(
		device: ^mln_gl.Device,
		init: Frames_Init,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		backend, backend_err := mln_gl.renderer_backend_make(device, allocator)
		if backend_err != nil {
			init := init
			frames_init_destroy(&init)
			return nil, gfx_error(backend_err)
		}
		return gfx(backend, init, allocator)
	}
}
