package mln_engine// lint: os-token (WebGL2 is a browser's)

@(require) import "base:runtime"
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"
@(require) import web "mln:sys/web"

// WebGL2 backend glue for targets, rings, surfaces, and devices.

when HAS_WEBGL {
	// A ring of the host's WebGL2 textures, on a device that wraps the host's
	// context. Takes ownership of `textures`.
	@(require_results)
	borrowed_ring_gl :: proc(textures: mln_gl.Borrowed_Textures) -> Borrowed_Ring {
		return {kind = textures}
	}

	// Whether this device wraps a host's `WebGL2RenderingContext`.
	@(require_results)
	target_device_is_wrapped_web_gl :: proc(self: ^Target_Device) -> bool {
		device, ok := &self.(Target_Device_Gl)
		return ok && mln_gl.device_is_host(device)
	}

	// A WebGL device for the host's `WebGL2RenderingContext`. Its sessions render
	// into borrowed `WebGLTexture` rings in that context, or present to the
	// context's own canvas (`device_surface_web_canvas`). Borrows `context_` for the
	// call, and holds the context itself.
	//
	// Fails with `mln_style.Error_Kind.Invalid_Argument` when `context_` isn't a
	// `WebGL2RenderingContext`. Free the device with `target_device_destroy`.
	target_device_web_gl :: proc(context_: web.Object) -> (made: Target_Device, err: mln_style.Error) {
		own, own_err := mln_gl.device_from_object(context_)
		if own_err != nil {
			return {}, gfx_error(own_err)
		}
		return own, nil
	}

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
		return web.object_equal(textures.textures[slot], others.textures[other_slot])
	}

	@(private)
	gl_ring_texture :: proc(textures: ^mln_gl.Borrowed_Textures, slot: int) -> Maybe(Frame_Texture) {
		if slot < 0 || slot >= len(textures.textures) {
			return nil
		}
		kind := Frame_Texture_Kind_Web_Gl {
			texture = web.object_clone(textures.textures[slot]),
			target  = 0x0DE1, // GL_TEXTURE_2D
		}
		if slot < len(textures.depth_textures) {
			kind.depth = web.object_clone(textures.depth_textures[slot])
		}
		return Frame_Texture{size = textures.size, kind = kind}
	}

	@(private)
	gl_borrowed_sync_kinds :: proc(device: ^mln_gl.Device) -> (plan: mln_gfx.Sync_Plan, err: mln_style.Error) {
		if !mln_gl.device_is_host(device) {
			return {}, mln_style.error_unsupported("a WebGL ring renders on a device that wraps your WebGL2 context")
		}
		return mln_gl.BORROWED_TEXTURES_SYNC_KINDS, nil
	}

	// Takes ownership of `textures`. The target's memory comes from `allocator`;
	// free it with `mln_gfx.borrowed_target_destroy`.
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
		_, offscreen := init.(mln_gfx.Size)
		if !offscreen && !mln_gl.device_is_host(device) {
			init := init
			frames_init_destroy(&init)
			return nil, mln_style.error_unsupported(
				"WebGL2 renders into a canvas, or into borrowed textures on a wrapped WebGL2 context",
			)
		}
		backend, backend_err := mln_gl.renderer_backend_make(device, allocator)
		if backend_err != nil {
			init := init
			frames_init_destroy(&init)
			return nil, gfx_error(backend_err)
		}
		return gfx(backend, init, allocator)
	}

	// A backend on the WebGL2 context of the canvas of `init.surface`, and a
	// target that presents to it. WebGL draws no overlay. Takes ownership of
	// `init`. Returns memory from `allocator`; free with `gfx_destroy`.
	@(private)
	gl_canvas_gfx_create :: proc(
		device: ^mln_gl.Device,
		init: Frames_Init_Surface,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		surface := init
		defer {
			device_surface_destroy(&surface.surface)
			maybe_overlay_destroy(&surface.overlay)
		}
		backend, target, target_err := mln_gl.canvas_target_make(
			device,
			device_surface_canvas(&surface.surface),
			surface.size,
			allocator,
		)
		if target_err != nil {
			return nil, gfx_error(target_err)
		}
		return presenting(backend, frame_target_create(target, mln_gl.canvas_target_destroy, allocator), allocator),
			nil
	}
}
