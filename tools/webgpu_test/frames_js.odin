package mln_tools_webgpu_test// lint: os-token (a module for browsers alone)

import "core:strings"

import mln_webgpu "mln:backends/webgpu"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import web "mln:sys/web"

// Maps that draw a still image into a texture of the page's, or on a canvas, and
// the targets that they draw into on their own.

foreign import mln_webgpu_test "mln_webgpu_test"

@(private = "file", default_calling_convention = "contextless")
foreign mln_webgpu_test {
	// A new `GPUTexture` that frames draw into and that can be copied from. Owned.
	texture_create :: proc(device: web.Object, width, height: u32) -> web.Object ---
	// Has the page take the texels, and suspends the module until it has them.
	texture_take :: proc(device, texture: web.Object) ---
	// A new `OffscreenCanvas` of another size than any frame's. Owned.
	canvas_create :: proc() -> web.Object ---
	// Has the page take what the canvas shows since this turn of the event loop.
	canvas_take :: proc(canvas: web.Object) ---
}

// What `test_frame` draws into.
@(private = "file")
Target_Kind :: enum i32 {
	// The texture of a ring, on the module's device.
	Ring,
	// A canvas, on a device that the map asks for itself.
	Canvas,
}

// Draws the still image of `style`, `width * height` logical pixels at `scale`,
// which the page takes. Gives `test_ended` why it couldn't, or nothing. The page
// calls it so that it may suspend.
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
	width, height := u32(f64(size.width) * scale), u32(f64(size.height) * scale)

	shown: web.Object
	defer web.object_destroy(&shown)
	switch kind {
	case .Ring:
		shown = texture_create(mln_webgpu.device_object(&device), width, height)
		attach_ring(&map_, shown, size, {width, height}) or_return
	case .Canvas:
		shown = canvas_create()
		attach_canvas(&map_, shown, size) or_return
	}

	if style_err := mln_engine.map_set_style_json(&map_, style); style_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&text, style_err)
		return mln_style.error_failed(strings.to_string(text))
	}
	mln_engine.map_request_still_image(&map_) or_return
	for {
		mln_engine.map_process_events(&map_)
		result := mln_engine.map_render(&map_, .If_Changed) or_return
		mln_engine.frame_result_destroy(&result)
		if still_err, ended := mln_engine.map_take_still_image(&map_); ended {
			if still_err != nil {
				return still_err
			}
			break
		}
		turn_wait()
	}
	switch kind {
	case .Ring:
		acquired, is_new := mln_engine.map_acquire_frame(&map_) or_return
		if !is_new {
			return mln_style.error_failed("the ring has no frame")
		}
		texture_take(mln_webgpu.device_object(&device), shown)
		if release_err := mln_engine.map_release_frame(&map_, acquired, {sync = {kind = .Queue_Order}});
		   release_err != nil {
			return mln_style.error_failed("the ring took its frame's texture not back")
		}
	case .Canvas:
		// The canvas shows the frame until this turn of the event loop ends.
		canvas_take(shown)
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
	host, host_err := mln_webgpu.host_texture_make(texture)
	if host_err != nil {
		return mln_style.error_failed(host_err.message)
	}
	textures := mln_webgpu.Borrowed_Textures {
		textures = make([dynamic]mln_webgpu.Host_Texture),
		size     = physical,
	}
	append(&textures.textures, host)
	// The page's device, named again by its `GPUDevice`.
	device := mln_engine.target_device_web_gpu(mln_webgpu.device_object(&device)) or_return
	return mln_engine.map_set_target(
		map_,
		mln_engine.Map_Target_Borrowed {
			size = size,
			ring = mln_engine.borrowed_ring_webgpu(textures),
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
	mln_engine.map_set_target_async(
		map_,
		mln_engine.Map_Target_Surface{size = size, surface = surface},
		{call = proc(env: rawptr, err: mln_style.Error) {
				attached := (^Attached)(env)
				attached.done = true
				attached.err = mln_style.error_clone(err)
			}, env = &attached},
	)
	for !attached.done {
		turn_wait()
	}
	return attached.err
}

// A surface target without a map: a frame that a pass clears, with an overlay
// called over it, read back as the host of a canvas would.
@(private)
canvas_frames :: proc(_: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
	SIZE :: mln_gfx.Size{8, 4}
	invalid :: proc(message: string) -> mln_gfx.Gpu_Error {
		return mln_gfx.Gpu_Error_Invalid(message)
	}
	backend := mln_webgpu.renderer_backend_make(&device)
	defer mln_webgpu.renderer_backend_destroy(&backend)
	gpu := mln_gfx.renderer_backend_gpu(&backend.renderer_backend)
	canvas := canvas_create()
	defer web.object_destroy(&canvas)
	if !mln_webgpu.is_canvas(canvas) || mln_webgpu.is_canvas(mln_webgpu.device_object(&device)) {
		return invalid("`is_canvas` tells a canvas from another value")
	}
	target, made_err := mln_webgpu.surface_target_make(&backend, canvas, SIZE, .Rgba8_Unorm)
	if made_err != nil {
		return invalid(made_err.message)
	}
	defer mln_webgpu.surface_target_destroy(&target)
	defer mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
	overlaid: mln_webgpu.Overlay_Target
	mln_webgpu.surface_target_set_overlay(&target, mln_webgpu.Overlay {
		call = proc(env: rawptr, target: ^mln_webgpu.Overlay_Target) {
			(^mln_webgpu.Overlay_Target)(env)^ = target^
		},
		env = &overlaid,
	})
	mln_webgpu.surface_target_request_readback(&target)
	image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
	if !begun || image.size != SIZE {
		return invalid("a frame of the target's size begins")
	}
	mln_gfx.gpu_begin_pass(
		gpu,
		&{label = "clear", color = mln_gfx.Color_Attachment{texture = image.color, load = mln_gfx.Rgba{0, 1, 0, 1}}},
	) or_return
	mln_gfx.gpu_end_pass(gpu) or_return
	handoff, ended := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
	mln_gfx.handoff_destroy(&handoff)
	if ended != nil {
		return invalid(ended.message)
	}
	if overlaid.size != SIZE || overlaid.format != .Rgba8_Unorm || overlaid.view == {} {
		return invalid("the overlay gets the canvas's texture")
	}
	for _ in 0 ..< 1000 {
		pixels, ok := mln_webgpu.surface_target_take_readback(&target, &backend.gpu)
		if !ok {
			turn_wait()
			continue
		}
		defer mln_gfx.frame_pixels_destroy(&pixels)
		if pixels.size != SIZE || len(pixels.data) != 8 * 4 * 4 {
			return invalid("the frame read back has the target's size")
		}
		for i := 0; i < len(pixels.data); i += 4 {
			if pixels.data[i] != 0 || pixels.data[i + 1] != 255 || pixels.data[i + 3] != 255 {
				return invalid("the frame read back is the clear's green")
			}
		}
		return nil
	}
	return invalid("the frame's readback never came")
}
