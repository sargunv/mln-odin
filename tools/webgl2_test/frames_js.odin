package mln_tools_webgl2_test// lint: os-token (a module for browsers alone)

import "core:strings"

import mln_gl "mln:backends/gl"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import web "mln:sys/web"

// Maps that draw a still image into a texture of the page's, or on a canvas, and on one
// whose context the browser lost and restored.

foreign import mln_webgl2_test "mln_webgl2_test"

@(private = "file", default_calling_convention = "contextless")
foreign mln_webgl2_test {
	// The page's `WebGL2RenderingContext`, which the rings' textures are of. Owned.
	host_context :: proc() -> web.Object ---
	// A new `WebGLTexture` of it for frames to draw into. Owned.
	texture_create :: proc(width, height: u32) -> web.Object ---
	// Has the page take the texels, and deletes the texture.
	texture_take :: proc(texture: web.Object, width, height: u32) ---
	// A new `OffscreenCanvas` of another size than any frame's. Owned.
	canvas_create :: proc() -> web.Object ---
	// Has the page take what the canvas shows since this turn of the event loop.
	canvas_take :: proc(canvas: web.Object) ---
	// Has the browser lose the canvas's WebGL2 context.
	canvas_lose :: proc(canvas: web.Object) ---
	// Has the browser restore the context on a later turn of the event loop.
	canvas_restore :: proc(canvas: web.Object) ---
	// Has the browser free the canvas's context, for good.
	canvas_close :: proc(canvas: web.Object) ---
}

// What `test_frame` draws into.
@(private = "file")
Target_Kind :: enum i32 {
	// The texture of a ring, in the page's context.
	Ring,
	// A canvas.
	Canvas,
	// A canvas that another target draws on until the browser loses the context.
	Lost_Canvas,
}

// Draws the still image of `style`, `width * height` logical pixels at `scale`, which the
// page takes. Gives `test_ended` why it couldn't, or nothing. The page calls it so that it
// may suspend.
@(export, private = "file")
test_frame :: proc "c" (style: [^]u8, size: i32, width, height: u32, scale: f32, target: Target_Kind) {
	context = support.thread_context(support.process_allocator())
	err := frame(string(style[:size]), {width, height}, f64(scale), target)
	message := err.message if err != nil else ""
	test_ended(raw_data(message), i32(len(message)))
}

// The error lives in temp memory.
@(private = "file")
frame :: proc(style: string, size: mln_style.Size, scale: f64, kind: Target_Kind) -> (err: mln_style.Error) {
	context_options: mln_engine.Context_Options
	context_ := mln_rs.context_(&context_options) or_return
	defer mln_engine.context_destroy(&context_)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	options.size = size
	options.scale_factor = scale
	map_ := mln_engine.context_create_map(&context_, options) or_return
	defer mln_engine.map_destroy(&map_)
	physical := mln_gfx.Size{u32(f64(size.width) * scale), u32(f64(size.height) * scale)}
	if style_err := mln_engine.map_set_style_json(&map_, style); style_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&text, style_err)
		return mln_style.error_failed(strings.to_string(text))
	}

	if kind == .Ring {
		texture := texture_create(physical.width, physical.height)
		defer web.object_destroy(&texture)
		attach_ring(&map_, texture, size, physical) or_return
		draw_still(&map_) or_return
		acquired, is_new := mln_engine.map_acquire_frame(&map_) or_return
		if !is_new {
			return mln_style.error_failed("the ring has no frame")
		}
		texture_take(texture, physical.width, physical.height)
		if release_err := mln_engine.map_release_frame(&map_, acquired, {sync = {kind = .Queue_Order}});
		   release_err != nil {
			return mln_style.error_failed("the ring took its frame's texture not back")
		}
		return nil
	}

	canvas := canvas_create()
	defer {
		canvas_close(canvas)
		web.object_destroy(&canvas)
	}
	attach_canvas(&map_, canvas, size) or_return
	if kind == .Lost_Canvas {
		draw_still(&map_) or_return
		canvas_lose(canvas)
		expect_lost(&map_) or_return
		mln_engine.map_clear_target(&map_)
		canvas_restore(canvas)
		attach_canvas(&map_, canvas, size) or_return
	}
	draw_still(&map_) or_return
	// The canvas shows the frame until this turn of the event loop ends.
	canvas_take(canvas)
	return nil
}

// Draws the map's still image into its target.
@(private = "file")
draw_still :: proc(map_: ^mln_engine.Map) -> mln_style.Error {
	mln_engine.map_request_still_image(map_) or_return
	for {
		mln_engine.map_process_events(map_)
		result := mln_engine.map_render(map_, .If_Changed) or_return
		mln_engine.frame_result_destroy(&result)
		if still_err, ended := mln_engine.map_take_still_image(map_); ended {
			return still_err
		}
		turn_wait()
	}
}

// Fails unless the map's next frame does because the context is lost.
@(private = "file")
expect_lost :: proc(map_: ^mln_engine.Map) -> mln_style.Error {
	result, err := mln_engine.map_render(map_, .Force)
	mln_engine.frame_result_destroy(&result)
	if err == nil {
		return mln_style.error_failed("a map draws with a context that is lost")
	}
	if err.kind != .Target_Lost {
		return mln_style.error_failedf("a map without its context fails otherwise: %s", err.message)
	}
	return nil
}

@(private = "file")
attach_ring :: proc(
	map_: ^mln_engine.Map,
	texture: web.Object,
	size: mln_style.Size,
	physical: mln_gfx.Size,
) -> mln_style.Error {
	host := host_context()
	defer web.object_destroy(&host)
	device := mln_engine.target_device_web_gl(host) or_return
	textures := mln_gl.Borrowed_Textures {
		textures = make([dynamic]web.Object),
		size     = physical,
	}
	append(&textures.textures, web.object_clone(texture))
	return mln_engine.map_set_target(
		map_,
		mln_engine.Map_Target_Borrowed {
			size = size,
			ring = mln_engine.borrowed_ring_gl(textures),
			device = device,
			producer_sync_kinds = {.Queue_Order},
		},
	)
}

@(private = "file")
attach_canvas :: proc(map_: ^mln_engine.Map, canvas: web.Object, size: mln_style.Size) -> mln_style.Error {
	surface := mln_engine.device_surface_web_canvas(web.object_clone(canvas)) or_return
	Attached :: struct {
		done: bool,
		err:  mln_style.Error, // Owned.
	}
	attached: Attached
	mln_engine.map_set_target_async(map_, mln_engine.Map_Target_Surface{size = size, surface = surface}, {
		call = proc(env: rawptr, err: mln_style.Error) {
			attached := (^Attached)(env)
			attached.done = true
			attached.err = mln_style.error_clone(err)
		},
		env = &attached,
	})
	for !attached.done {
		turn_wait()
	}
	return attached.err
}
