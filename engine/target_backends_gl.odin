package mln_engine

@(require) import "base:runtime"
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"

// OpenGL backend glue for targets, rings, surfaces, and devices.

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
