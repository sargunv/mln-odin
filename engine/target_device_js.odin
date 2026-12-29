package mln_engine// lint: os-token (only a browser has canvases)

@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_webgpu "mln:backends/webgpu" // feature: webgpu
@(require) import mln_style "mln:style"
@(require) import web "mln:sys/web"

// Surfaces of a browser's canvases.

when HAS_WEBGPU || HAS_WEBGL {
	// A canvas that the target presents to: an `OffscreenCanvas`, such as one
	// that the page transferred to the module's Web Worker, or an
	// `HTMLCanvasElement` when the module runs on the page's thread. The target
	// makes the canvas's "webgpu" or "webgl2" context, and sizes the canvas to the
	// target's size at the map's scale factor. Without a device, it renders with the
	// browser's WebGPU where the build has it, and with WebGL2 otherwise. Takes
	// ownership of `canvas` on every path.
	//
	// Fails with `mln_style.Error_Kind.Invalid_Argument` for anything else.
	//
	// A WebGPU target configures the canvas with `format`, or else with the one that
	// the browser prefers. WebGL2 ignores it.
	//
	// When the browser loses a target's WebGPU device or WebGL2 context, the
	// session fails with `mln_style.Error_Kind.Target_Lost`, and once it is
	// released, a new session can attach to the canvas. A new session on a canvas
	// whose WebGL2 context is still lost attaches once the browser restores the
	// context (`map_set_target_async`). A device that wraps the host's WebGL2
	// context leaves restoring it to the host. After Chromium's GPU process
	// restarts, though, an `OffscreenCanvas` in a Web Worker shows no new frames,
	// and the worker gets no more animation frames: the page has to load again.
	device_surface_web_canvas :: proc(
		canvas: web.Object,
		format: Maybe(Canvas_Format) = nil,
	) -> (
		surface: Device_Surface,
		err: mln_style.Error,
	) {
		when HAS_WEBGPU {
			is_canvas :: mln_webgpu.is_canvas
		} else {
			is_canvas :: mln_gl.is_canvas
		}
		if !is_canvas(canvas) {
			canvas := canvas
			web.object_destroy(&canvas)
			return {}, mln_style.error_invalid_argument("a web canvas is an OffscreenCanvas or an HTMLCanvasElement")
		}
		return device_surface_of(Surface_Kind_Web_Canvas{canvas = canvas, format = format}), nil
	}

	// The canvas of a canvas surface, or none. Borrowed: valid while `self` lives.
	@(private, require_results)
	device_surface_canvas :: proc(self: ^Device_Surface) -> web.Object {
		surface, _ := self.kind.(Surface_Kind_Web_Canvas)
		return surface.canvas
	}
}

when HAS_WEBGPU {
	// Whether a target without a device presents to this surface with WebGPU.
	@(private, require_results)
	device_surface_presents_with_web_gpu :: proc(self: ^Device_Surface) -> bool {
		_, ok := self.kind.(Surface_Kind_Web_Canvas)
		return ok
	}
}
