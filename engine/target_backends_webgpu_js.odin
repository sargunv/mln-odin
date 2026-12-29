package mln_engine// lint: os-token (the WebGPU backend is a browser's)

@(require) import "base:runtime"
@(require) import mln_webgpu "mln:backends/webgpu" // feature: webgpu
@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"
@(require) import "mln:support"
@(require) import web "mln:sys/web"

// WebGPU backend glue for targets, rings, surfaces, and devices.

when HAS_WEBGPU {
	// A ring of the host's WebGPU textures, of the WebGPU device that renders
	// into them. Takes ownership of `textures`.
	@(require_results)
	borrowed_ring_webgpu :: proc(textures: mln_webgpu.Borrowed_Textures) -> Borrowed_Ring {
		return {kind = textures}
	}

	// A canvas that the target presents to: an `OffscreenCanvas`, such as one
	// that the page transferred to the module's Web Worker, or an
	// `HTMLCanvasElement` when the module runs on the page's thread. The target
	// makes the canvas's "webgpu" context, and sizes the canvas to the target's
	// size at the map's scale factor. Takes ownership of `canvas` on every path.
	//
	// Fails with `mln_style.Error_Kind.Invalid_Argument` for anything else.
	//
	// The target configures the canvas with `format`, or else with the one that
	// the browser prefers.
	//
	// When the browser loses the target's device, the session fails with
	// `mln_style.Error_Kind.Target_Lost`, and once it is released, a new session
	// can attach to the canvas. After Chromium's GPU process restarts, though, an
	// `OffscreenCanvas` in a Web Worker shows no new frames, and the worker gets
	// no more animation frames: the page has to load again.
	device_surface_web_canvas :: proc(
		canvas: web.Object,
		format: Maybe(Canvas_Format) = nil,
	) -> (
		surface: Device_Surface,
		err: mln_style.Error,
	) {
		if !mln_webgpu.is_canvas(canvas) {
			canvas := canvas
			web.object_destroy(&canvas)
			return {}, mln_style.error_invalid_argument(
				"a web canvas is an OffscreenCanvas or an HTMLCanvasElement",
			)
		}
		return device_surface_of(Surface_Kind_Web_Canvas{canvas = canvas, format = format}), nil
	}

	// The host's `GPUDevice`, so that sessions and the host's textures share its
	// queue. Borrows `device` for the call, and holds the `GPUDevice` itself.
	//
	// Fails with `mln_style.Error_Kind.Invalid_Argument` for another value.
	// Returns memory from `allocator`; free with `target_device_destroy`.
	target_device_web_gpu :: proc(
		device: web.Object,
		allocator := context.allocator,
	) -> (
		made: Target_Device,
		err: mln_style.Error,
	) {
		own, own_err := mln_webgpu.device_from_object(device, allocator)
		if own_err != nil {
			return {}, gfx_error(own_err)
		}
		return own, nil
	}

	// What `target_device_request_web_gpu` calls once: with a device, which it
	// owns, or with an error, which lives in temp memory.
	Target_Device_Done :: support.Closure(proc(env: rawptr, device: Target_Device, err: mln_style.Error))

	// The library's device on the browser's WebGPU and the adapter that
	// `options.power_preference` prefers, which `done` gets on a later turn of the
	// event loop. A surface target on a canvas without a device asks for one
	// itself, and attaches once it has it (`map_set_target_async`).
	//
	// Fails with `mln_style.Error_Kind.Unsupported` for an `options.adapter`, as
	// the browser picks the adapter, and as `mln_webgpu.device_request` does.
	//
	// Takes ownership of `done`. The device's memory is from `allocator`; free it
	// with `target_device_destroy`.
	target_device_request_web_gpu :: proc(
		options: Device_Options,
		done: Target_Device_Done,
		allocator := context.allocator,
	) {
		if options.adapter != nil {
			done := done
			done.call(done.env, {}, mln_style.error_unsupported("the browser picks the WebGPU adapter"))
			support.closure_destroy(&done)
			return
		}
		mln_webgpu.device_request(
			options.power_preference,
			support.closure_create(done, proc(env: rawptr, device: mln_webgpu.Device, err: mln_gfx.Error) {
					done := (^Target_Device_Done)(env)
					if err != nil {
						done.call(done.env, {}, gfx_error(err))
						return
					}
					done.call(done.env, device, nil)
				}, proc(done: ^Target_Device_Done) {support.closure_destroy(done)}, allocator),
			allocator,
		)
	}

	// Whether a target without a device presents to this surface with WebGPU.
	@(private, require_results)
	device_surface_presents_with_web_gpu :: proc(self: ^Device_Surface) -> bool {
		_, ok := self.kind.(Surface_Kind_Web_Canvas)
		return ok
	}

	@(private)
	webgpu_ring_depth_stencil_format :: proc(
		textures: ^mln_webgpu.Borrowed_Textures,
	) -> (
		format: mln_gfx.Depth_Stencil_Format,
		ok: bool,
	) {
		depth := mln_webgpu.borrowed_textures_depth_format(textures).? or_return
		return mln_webgpu.depth_stencil_format(depth)
	}

	@(private)
	webgpu_ring_same_texture :: proc(
		textures: ^mln_webgpu.Borrowed_Textures,
		slot: int,
		others: ^mln_webgpu.Borrowed_Textures,
		other_slot: int,
	) -> bool {
		if slot < 0 || slot >= len(textures.textures) || other_slot < 0 || other_slot >= len(others.textures) {
			return false
		}
		return mln_webgpu.host_texture_equal(&textures.textures[slot], &others.textures[other_slot])
	}

	@(private)
	webgpu_ring_texture :: proc(textures: ^mln_webgpu.Borrowed_Textures, slot: int) -> Maybe(Frame_Texture) {
		if slot < 0 || slot >= len(textures.textures) {
			return nil
		}
		depth: Maybe(mln_gfx.Frame_Depth)
		if len(textures.depth_textures) != 0 {
			depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_Web_Gpu{},
			}
		}
		return Frame_Texture{size = textures.size, kind = Frame_Texture_Kind_Web_Gpu{}, depth = depth}
	}

	@(private)
	webgpu_borrowed_sync_kinds :: proc(
		textures: ^mln_webgpu.Borrowed_Textures,
	) -> (
		plan: mln_gfx.Sync_Plan,
		err: mln_style.Error,
	) {
		gfx_error(mln_webgpu.borrowed_textures_check(textures)) or_return
		return mln_webgpu.BORROWED_TEXTURES_SYNC_KINDS, nil
	}

	// The procs that `Local_Backend`'s WebGPU cases call (target_local.odin).

	// Takes ownership of `textures`. The target's memory comes from `allocator`;
	// free it with `mln_gfx.borrowed_target_destroy`.
	@(private)
	webgpu_backend_borrowed :: proc(
		self: ^mln_webgpu.Renderer_Backend,
		textures: mln_webgpu.Borrowed_Textures,
		producer: mln_gfx.Sync_Kind,
		allocator: runtime.Allocator,
	) -> (
		target: mln_webgpu.Borrowed_Target,
		err: mln_style.Error,
	) {
		made, made_err := mln_gfx.borrowed_target_make(
			mln_webgpu.web_gpu_ring_type,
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

	@(private = "file", rodata)
	surface_formats := [Canvas_Format]mln_webgpu.Surface_Format {
		.Bgra8_Unorm  = .Bgra8_Unorm,
		.Rgba8_Unorm  = .Rgba8_Unorm,
		.Rgba16_Float = .Rgba16_Float,
	}

	// Takes ownership of `surface` and `overlay`. Returns memory from
	// `allocator`; free with the target's `destroy` slot.
	@(private)
	webgpu_backend_surface :: proc(
		self: ^mln_webgpu.Renderer_Backend,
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
		own :: proc(overlay: Surface_Overlay) -> (value: mln_webgpu.Overlay, other: Maybe(Surface_Overlay)) {
			if webgpu, ok := overlay.(Surface_Overlay_Web_Gpu); ok {
				return webgpu, nil
			}
			return {}, overlay
		}
		drawn_over, has_overlay := overlay_of(mln_webgpu.Overlay, overlay, own) or_return
		canvas, is_canvas := surface.kind.(Surface_Kind_Web_Canvas)
		if !is_canvas {
			support.closure_destroy(&drawn_over)
			return nil, mln_style.error_unsupported("browser WebGPU requires a canvas")
		}
		format: Maybe(mln_webgpu.Surface_Format)
		if asked, ok := canvas.format.?; ok {
			format = surface_formats[asked]
		}
		made, made_err := mln_webgpu.surface_target_make(self, canvas.canvas, size, format, allocator)
		if made_err != nil {
			support.closure_destroy(&drawn_over)
			return nil, gfx_error(made_err)
		}
		mln_webgpu.surface_target_set_overlay(&made, drawn_over if has_overlay else nil)
		return frame_target_create(made, mln_webgpu.surface_target_destroy, allocator), nil
	}

	// Takes ownership of `init`. Returns memory from `allocator`; free with
	// `gfx_destroy`.
	//
	// Fails with `mln_style.Error_Kind.Unsupported` for an offscreen target,
	// whose frames a browser can't read back in one call.
	@(private)
	webgpu_gfx_create :: proc(
		device: ^mln_webgpu.Device,
		init: Frames_Init,
		allocator: runtime.Allocator,
	) -> (
		made: ^Gfx,
		err: mln_style.Error,
	) {
		if _, offscreen := init.(mln_gfx.Size); offscreen {
			return nil, mln_style.error_unsupported("the browser WebGPU build renders into canvases only")
		}
		return gfx(mln_webgpu.renderer_backend_make(device, allocator), init, allocator)
	}
}
