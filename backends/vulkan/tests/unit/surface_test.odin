#+test
#+private file
// The window backend on a headless surface (VK_EXT_headless_surface): frames through the
// swapchain, resizes, the overlay, readback, two frames in flight.
package mln_backends_vulkan_tests_unit

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:math"
import "core:mem"
import "core:slice"
import "core:testing"

import mln_vulkan "mln:backends/vulkan"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

EXTENT :: 8192

Size :: mln_gfx.Size
Rgba :: mln_gfx.Rgba

// A surface that no window system shows. It counts the surfaces it was asked for, and
// makes none while `fail` is set. The test owns it, and it outlives the targets on it.
Headless_Surface :: struct {
	made: int,
	fail: bool,
}

@(rodata)
headless_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, vk.EXT_HEADLESS_SURFACE_EXTENSION_NAME}

headless_provider :: proc(self: ^Headless_Surface) -> mln_vulkan.TESTING_Surface_Provider {
	return {
		instance_extensions = headless_extensions[:],
		create_surface = {
			env = self,
			call = proc(env: rawptr, device: ^mln_vulkan.Device) -> (surface: vk.SurfaceKHR, err: mln_gfx.Error) {
				self := (^Headless_Surface)(env)
				self.made += 1
				if self.fail {
					return 0, mln_gfx.error_failed("no surface now")
				}
				return mln_vulkan.testing_headless_surface(device)
			},
		},
	}
}

// A backend made for a headless surface, and a target that presents to it. It must not
// move. Free it with `window_destroy`.
Window :: struct {
	device:   mln_vulkan.Device,
	backend:  mln_vulkan.Renderer_Backend,
	target:   mln_vulkan.Surface_Target,
	provider: Headless_Surface,
}

// Not `ok` where there can't be one: without Vulkan, or without headless surfaces, as on
// Windows' lavapipe.
window_make :: proc(t: ^testing.T, self: ^Window, size: Size, cap_frame_rate: bool, loc := #caller_location) -> bool {
	device, has_device := vulkan_device(t, loc)
	if !has_device {
		return false
	}
	self.device = device
	if !mln_vulkan.testing_presents_headless(&self.device) {
		log.info("skipping the swapchain test: Vulkan has no VK_EXT_headless_surface", location = loc)
		mln_vulkan.device_destroy(&self.device)
		return false
	}
	err: mln_gfx.Error
	self.backend, err = mln_vulkan.renderer_backend_presenting(&self.device)
	if !testing.expect_value(t, err, nil, loc) {
		mln_vulkan.device_destroy(&self.device)
		return false
	}
	self.target, err = mln_vulkan.testing_surface_target_from_provider(
		&self.backend,
		headless_provider(&self.provider),
		size,
		cap_frame_rate,
	)
	if !testing.expect_value(t, err, nil, loc) {
		window_destroy(t, self, loc)
		return false
	}
	return true
}

window_destroy :: proc(t: ^testing.T, self: ^Window, loc := #caller_location) {
	if self.target.frame_target.vtable != nil {
		mln_gfx.frame_target_tear_down(&self.target.frame_target, &self.backend.gpu.gpu)
	}
	mln_vulkan.surface_target_destroy(&self.target)
	mln_vulkan.renderer_backend_destroy(&self.backend)
	finish_device(t, &self.device, loc)
}

// Takes the next frame; false when there is none to draw into.
window_begin :: proc(self: ^Window) -> bool {
	_, ok := mln_gfx.frame_target_begin_frame(&self.target.frame_target, &self.backend.gpu.gpu)
	return ok
}

window_resize :: proc(self: ^Window, size: Size) {
	mln_gfx.frame_target_resize(&self.target.frame_target, &self.backend.gpu.gpu, size)
}

window_take_readback :: proc(self: ^Window) -> (pixels: mln_gfx.Frame_Pixels, ok: bool) {
	return mln_vulkan.surface_target_take_readback(&self.target, &self.backend.gpu)
}

window_set_overlay :: proc(self: ^Window, overlay: ^mln_vulkan.Overlay) {
	mln_vulkan.surface_target_set_overlay(&self.target, &self.backend.gpu, overlay)
}

// Another target on the window's backend, in place of the window's, which it tears down;
// an error leaves the window its target.
window_new_target :: proc(self: ^Window, size: Size) -> mln_gfx.Error {
	target := mln_vulkan.testing_surface_target_from_provider(
		&self.backend,
		headless_provider(&self.provider),
		size,
		true,
	) or_return
	mln_gfx.frame_target_tear_down(&self.target.frame_target, &self.backend.gpu.gpu)
	mln_vulkan.surface_target_destroy(&self.target)
	self.target = target
	return nil
}

// Column-major matrix mapping the tile to the left or the right half of the viewport.
half_matrix :: proc(right: bool) -> [16]f32 {
	e := f32(EXTENT)
	x: f32 = 0 if right else -1
	return {1 / e, 0, 0, 0, 0, -2 / e, 0, 0, 0, 0, 1, 0, x, 1, 0, 1}
}

// One opaque tile of the background shader, whose uniform and storage buffers stay from
// frame to frame, as a layer's of the renderer do. Free it with `scene_destroy`; its
// objects are the `Gpu`'s.
Scene :: struct {
	shader:     mln_gfx.Shader_Id,
	layout:     mln_gfx.Vertex_Buffer_Layout, // Owned.
	geometry:   mln_gfx.Geometry_Id,
	// The background's color.
	props:      mln_gfx.Buffer_Id,
	// The matrix of the half the background covers.
	projection: mln_gfx.Buffer_Id,
	bindings:   mln_gfx.Bindings_Id,
}

scene_make :: proc(t: ^testing.T, window: ^Window, loc := #caller_location) -> (scene: Scene) {
	gpu := &window.backend.gpu.gpu
	program := &mln_builtins.programs_background
	key := mln_gfx.program_variant_key(program, {}, .Mercator)
	err: mln_gfx.Gpu_Error
	scene.shader, err = mln_gfx.gpu_create_shader(gpu, &key)
	expect_ok(t, err, "the shader", loc)
	location, has_location := mln_gfx.program_location(program, "pos")
	testing.expect(t, has_location, "the position's location", loc = loc)
	scene.layout = {
		stride = 4,
		step   = .Vertex,
	}
	append(&scene.layout.attributes, mln_gfx.Vertex_Attribute{location = u32(location), format = .Short2})
	vertices := [4][2]i16{{0, 0}, {EXTENT, 0}, {0, EXTENT}, {EXTENT, EXTENT}}
	indices := [6]u16{0, 1, 2, 1, 2, 3}
	paint_ubo: mln_gfx.Global_Paint_Params_UBO
	props_ubo: mln_builtins.Background_Props_UBO
	projection_ubo: mln_gfx.Projection_UBO
	buffer :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, usage: mln_gfx.Buffer_Usage, data: []u8) -> mln_gfx.Buffer_Id {
		id, err := mln_gfx.gpu_create_buffer(gpu, &{label = "scene", usage = usage, size = u64(len(data))})
		expect_ok(t, err, "buffer")
		expect_ok(t, mln_gfx.gpu_write_buffer(gpu, id, 0, data), "buffer write")
		return id
	}
	paint := buffer(t, gpu, .Uniform, mem.ptr_to_bytes(&paint_ubo))
	scene.props = buffer(t, gpu, .Uniform, mem.ptr_to_bytes(&props_ubo))
	scene.projection = buffer(t, gpu, .Storage, mem.ptr_to_bytes(&projection_ubo))
	props_id, has_props := mln_gfx.program_buffer_id(program, "props")
	testing.expect(t, has_props, "the props' id", loc = loc)
	scene.geometry, err = mln_gfx.gpu_create_geometry(
		gpu,
		&{
			shader = scene.shader,
			vertex_buffers = {
				{
					layout = &scene.layout,
					slice = {buffer = buffer(t, gpu, .Vertex, slice.reinterpret([]u8, vertices[:]))},
				},
			},
			index_buffer = buffer(t, gpu, .Index, slice.reinterpret([]u8, indices[:])),
		},
	)
	expect_ok(t, err, "geometry", loc)
	scene.bindings, err = mln_gfx.gpu_create_bindings(
		gpu,
		&{
			label = "background",
			shader = scene.shader,
			entries = {
				mln_gfx.Bind_Group_Entry_Buffer{id = props_id, buffer = scene.props, size = size_of(props_ubo)},
				mln_gfx.Bind_Group_Entry_Buffer {
					id = mln_gfx.PAINT_PARAMS_ID,
					buffer = paint,
					size = size_of(paint_ubo),
				},
				mln_gfx.Bind_Group_Entry_Buffer {
					id = mln_gfx.PROJECTION_ID,
					buffer = scene.projection,
					size = size_of(projection_ubo),
				},
			},
		},
	)
	expect_ok(t, err, "bindings", loc)
	return
}

scene_destroy :: proc(self: ^Scene) {
	mln_gfx.vertex_buffer_layout_destroy(&self.layout)
}

// The draw of the tile into attachments of `size` and `targets`.
scene_draw :: proc(
	t: ^testing.T,
	self: ^Scene,
	gpu: ^mln_gfx.Gpu,
	size: Size,
	targets: mln_gfx.Target_Formats,
) -> mln_gfx.Draw {
	stencil := mln_gfx.STENCIL_MODE_DISABLED
	pipeline, err := mln_gfx.gpu_create_pipeline(
		gpu,
		&{
			shader = self.shader,
			vertex_buffers = {self.layout},
			state = {
				primitive = .Triangles,
				cull = mln_gfx.CULL_FACE_MODE_DISABLED,
				blend = mln_gfx.COLOR_MODE_UNBLENDED.blend_function,
				color_mask = mln_gfx.COLOR_MODE_UNBLENDED.mask,
				depth = {compare = .Less_Equal, write = true},
				stencil = mln_gfx.stencil_state_from_stencil_mode(&stencil),
			},
			targets = targets,
		},
	)
	expect_ok(t, err, "pipeline")
	return {
		pipeline = pipeline,
		bindings = self.bindings,
		geometry = self.geometry,
		index_count = 6,
		instance_count = 1,
		dynamic_ = {
			depth_range = {0.5, 0.5},
			scissor = {width = size.width, height = size.height},
			blend_constant = {0, 0, 0, 1},
			line_width = 1,
		},
	}
}

// What a frame changes before it draws. nil leaves the uniform buffers as the frame before
// had them.
Change :: struct {
	color: Maybe(Rgba),
	right: Maybe(bool),
}

// One frame as an app runs it: the frame begins (which acquires the swapchain's image),
// uploads, draws the scene over `clear` and presents. With `read`, the presented frame is
// read back, in temp memory.
render_frame :: proc(
	t: ^testing.T,
	window: ^Window,
	scene: ^Scene,
	change: Change,
	clear: Rgba,
	read: bool,
	loc := #caller_location,
) -> (
	pixels: mln_gfx.Frame_Pixels,
) {
	gpu := &window.backend.gpu.gpu
	target := &window.target.frame_target
	if !testing.expect(t, window_begin(window), "a frame", loc = loc) do return
	if read {
		mln_vulkan.surface_target_request_readback(&window.target)
		_, early := window_take_readback(window)
		testing.expect(t, !early, "nothing is read before the frame is presented", loc = loc)
	}
	image, begun := mln_gfx.frame_target_begin_frame(target, gpu)
	if !testing.expect(t, begun, "a frame", loc = loc) do return

	draw: mln_gfx.Draw
	if scene != nil {
		if color, changes := change.color.?; changes {
			props := mln_builtins.Background_Props_UBO {
				color   = {color.r, color.g, color.b, color.a},
				opacity = 1,
			}
			expect_ok(t, mln_gfx.gpu_write_buffer(gpu, scene.props, 0, mem.ptr_to_bytes(&props)), "write", loc)
		}
		if right, changes := change.right.?; changes {
			projection := mln_gfx.Projection_UBO {
				matrix_         = half_matrix(right),
				fallback_matrix = half_matrix(right),
			}
			written := mln_gfx.gpu_write_buffer(gpu, scene.projection, 0, mem.ptr_to_bytes(&projection))
			expect_ok(t, written, "write", loc)
		}
		draw = scene_draw(t, scene, gpu, image.size, image.targets)
	}
	serial := mln_vulkan.testing_vulkan_gpu_last_serial(&window.backend.gpu)
	desc := mln_gfx.Pass_Desc {
		label = "main buffer",
		color = mln_gfx.Color_Attachment{texture = image.color, load = clear},
	}
	if depth_stencil, has_depth := image.depth_stencil.?; has_depth {
		desc.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard)
	}
	expect_ok(t, mln_gfx.gpu_begin_pass(gpu, &desc), "the pass", loc)
	if scene != nil {
		expect_ok(t, mln_gfx.gpu_draw(gpu, &draw), "the draw", loc)
	}
	expect_ok(t, mln_gfx.gpu_end_pass(gpu), "the pass's end", loc)
	handoff, err := mln_gfx.frame_target_end_frame(target, gpu)
	testing.expect_value(t, err, nil, loc)
	_, presented := handoff.(mln_gfx.Handoff_Presented)
	testing.expect(t, presented, "the frame is presented", loc = loc)
	if !read {
		submits := mln_vulkan.testing_vulkan_gpu_last_serial(&window.backend.gpu) - serial
		testing.expect_value(t, submits, 1, loc)
	}

	has_pixels: bool
	pixels, has_pixels = mln_vulkan.surface_target_take_readback(
		&window.target,
		&window.backend.gpu,
		context.temp_allocator,
	)
	testing.expect_value(t, has_pixels, read, loc)
	_, again := window_take_readback(window)
	testing.expect(t, !again, "a frame is read back once", loc = loc)
	return pixels
}

expect_pixel :: proc(
	t: ^testing.T,
	image: ^mln_gfx.Frame_Pixels,
	x, y: u32,
	expected: Rgba,
	what: string,
	loc := #caller_location,
) {
	at := int(y * image.size.width + x) * 4
	if !testing.expectf(t, at + 4 <= len(image.data), "%s: no pixel (%d, %d)", what, x, y, loc = loc) do return
	actual := ([4]u8){image.data[at], image.data[at + 1], image.data[at + 2], image.data[at + 3]}
	for component, c in ([4]f32{expected.r, expected.g, expected.b, expected.a}) {
		difference := int(actual[c]) - support.saturating_cast(int, math.round(component * 255))
		if abs(difference) > 1 {
			testing.expectf(t, false, "%s at (%d, %d): got %v, expected %v", what, x, y, actual, expected, loc = loc)
			return
		}
	}
}

// Checks the image's size, and `left` and `right` in its halves.
check_halves :: proc(
	t: ^testing.T,
	image: mln_gfx.Frame_Pixels,
	size: Size,
	left, right: Rgba,
	what: string,
	loc := #caller_location,
) {
	image := image
	if !testing.expect_value(t, image.size, size, loc) do return
	w, h := size.width, size.height
	for y in ([3]u32{0, h / 2, h - 1}) {
		for x in ([3]u32{0, w / 4, w / 2 - 1}) {
			expect_pixel(t, &image, x, y, left, what, loc)
		}
		for x in ([3]u32{w / 2, 3 * w / 4, w - 1}) {
			expect_pixel(t, &image, x, y, right, what, loc)
		}
	}
}

// A color no other frame of a test has.
frame_color :: proc(frame: int, offset: int) -> Rgba {
	step :: proc(n: int) -> f32 {
		return f32(n % 6) * 0.2
	}
	return {step(frame + offset), step(frame * 2 + offset + 1), step(frame * 3 + offset + 2), 1}
}

RED :: Rgba{1, 0, 0, 1}
GREEN :: Rgba{0, 1, 0, 1}
BLUE :: Rgba{0, 0, 1, 1}
CLEAR :: Rgba{0.2, 0.4, 0.6, 1}

// Each frame has its own clear color and background color, and moves the background to the
// other half: an image or a uniform of another frame shows. With and without the frame rate
// cap, which present in different modes.
@(test)
tests__surface_test__frames_present_what_they_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	for cap_frame_rate in ([2]bool{true, false}) {
		size := Size{64, 32}
		window: Window
		if !window_make(t, &window, size, cap_frame_rate) do return
		defer window_destroy(t, &window)
		testing.expect_value(t, window.target.size, size)
		testing.expect(t, mln_vulkan.surface_target_color_format(&window.target) != .UNDEFINED)
		scene := scene_make(t, &window)
		defer scene_destroy(&scene)
		// More frames than the swapchain has images.
		for frame in 0 ..< 12 {
			clear, background := frame_color(frame, 0), frame_color(frame, 3)
			right := frame % 2 == 1
			image := render_frame(t, &window, &scene, {background, right}, clear, true)
			left_color, right_color := background, clear
			if right {
				left_color, right_color = clear, background
			}
			check_halves(t, image, size, left_color, right_color, fmt.tprintf("frame %d", frame))
		}
	}
}

@(test)
tests__surface_test__uniforms_follow_each_frame_in_flight :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size{32, 16}
	window: Window
	if !window_make(t, &window, size, false) do return
	defer window_destroy(t, &window)
	scene := scene_make(t, &window)
	defer scene_destroy(&scene)
	clear := Rgba{0, 0, 0, 1}

	// What the frame changes, whether it is read back, and the background's color and half
	// it must show. The frames that aren't read back are still in flight when the next one
	// is recorded.
	Frame :: struct {
		change:     Change,
		read:       bool,
		background: Rgba,
		right:      bool,
	}
	KEEP :: Change{}
	frames := [?]Frame {
		{{RED, false}, false, RED, false},
		// Nothing written: the other frame's copies of the buffers are brought up to date.
		{KEEP, true, RED, false},
		{KEEP, true, RED, false},
		// Two writes in a row, one in each frame's copies, then none.
		{{GREEN, true}, false, GREEN, true},
		{{BLUE, false}, false, BLUE, false},
		{KEEP, true, BLUE, false},
		{KEEP, true, BLUE, false},
		// One buffer written, the others kept.
		{{color = GREEN}, true, GREEN, false},
		{{right = true}, false, GREEN, true},
		{KEEP, true, GREEN, true},
		// The same contents written again.
		{{GREEN, true}, true, GREEN, true},
		{{RED, true}, true, RED, true},
		{{RED, false}, false, RED, false},
		{{BLUE, false}, true, BLUE, false},
	}
	for frame, index in frames {
		image := render_frame(t, &window, &scene, frame.change, clear, frame.read)
		if frame.read {
			left, right := frame.background, clear
			if frame.right {
				left, right = clear, frame.background
			}
			check_halves(t, image, size, left, right, fmt.tprintf("frame %d", index))
		}
	}
}

@(test)
tests__surface_test__resize_rebuilds_the_swapchain :: proc(t: ^testing.T) {
	testkit.begin(t)
	window: Window
	if !window_make(t, &window, {64, 32}, true) do return
	defer window_destroy(t, &window)
	scene := scene_make(t, &window)
	defer scene_destroy(&scene)
	frame := 0
	draw :: proc(t: ^testing.T, window: ^Window, scene: ^Scene, frame: ^int, size: Size, read: bool) {
		frame^ += 1
		clear, background := frame_color(frame^, 1), frame_color(frame^, 4)
		image := render_frame(t, window, scene, {background, false}, clear, read)
		if read {
			check_halves(t, image, size, background, clear, fmt.tprintf("frame %d at %v", frame^, size))
		}
	}

	size := Size{64, 32}
	draw(t, &window, &scene, &frame, size, true)
	// Growing, shrinking, and a size the swapchain already has, each with frames in flight
	// from before, and frames after.
	for next in ([5]Size{{96, 48}, {24, 40}, {24, 40}, {128, 64}, {64, 32}}) {
		draw(t, &window, &scene, &frame, size, false)
		window_resize(&window, next)
		size = next
		testing.expect_value(t, window.target.size, size)
		draw(t, &window, &scene, &frame, size, true)
		draw(t, &window, &scene, &frame, size, false)
		draw(t, &window, &scene, &frame, size, true)
	}
	// Several sizes between two frames: the last one counts.
	window_resize(&window, {10, 10})
	window_resize(&window, {80, 20})
	draw(t, &window, &scene, &frame, {80, 20}, true)
}

// A frame whose render returned before it drew stays begun, and the next render draws into
// its image: one of the swapchain made before a resize that came between them.
@(test)
tests__surface_test__a_frame_begun_before_a_resize_is_of_its_swapchains_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	old, new := Size{64, 32}, Size{96, 48}
	window: Window
	if !window_make(t, &window, old, true) do return
	defer window_destroy(t, &window)
	scene := scene_make(t, &window)
	defer scene_destroy(&scene)

	testing.expect(t, window_begin(&window))
	window_resize(&window, new)
	image := render_frame(t, &window, &scene, {RED, true}, CLEAR, true)
	check_halves(t, image, old, CLEAR, RED, "the frame begun before the resize")
	image = render_frame(t, &window, &scene, {GREEN, true}, CLEAR, true)
	check_halves(t, image, new, CLEAR, GREEN, "the frame after it")
}

@(test)
tests__surface_test__empty_framebuffer_draws_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size{64, 32}
	window: Window
	if !window_make(t, &window, size, true) do return
	defer window_destroy(t, &window)
	scene := scene_make(t, &window)
	defer scene_destroy(&scene)
	image := render_frame(t, &window, &scene, {RED, true}, CLEAR, true)
	check_halves(t, image, size, CLEAR, RED, "before")

	// A minimized window: no frame can be drawn, and the app draws none.
	for empty in ([3]Size{{0, 0}, {0, 32}, {64, 0}}) {
		window_resize(&window, empty)
		testing.expect_value(t, window.target.size, empty)
		testing.expect(t, !window_begin(&window))
	}
	// A readback asked for meanwhile is of the next frame drawn.
	mln_vulkan.surface_target_request_readback(&window.target)
	_, early := window_take_readback(&window)
	testing.expect(t, !early)

	// Back at the size it had, and then at another.
	window_resize(&window, size)
	image = render_frame(t, &window, &scene, {GREEN, true}, CLEAR, true)
	check_halves(t, image, size, CLEAR, GREEN, "after, at the same size")
	window_resize(&window, {0, 0})
	testing.expect(t, !window_begin(&window))
	size = {40, 24}
	window_resize(&window, size)
	image = render_frame(t, &window, &scene, {RED, true}, CLEAR, true)
	check_halves(t, image, size, CLEAR, RED, "after, at another size")
}

// What the test's overlay draws: `OVERLAY_COLOR` over the top left quarter.
OVERLAY_COLOR :: Rgba{1, 1, 0, 1}

// What a `Quarter_Overlay` did. The test owns it, and it outlives the overlay.
Overlay_Record :: struct {
	// The size of each frame it drew over.
	sizes:     [dynamic]Size,
	destroyed: int,
}

// An overlay that fills the top left quarter of the frame, and makes a texture and a
// buffer on the frame's `Gpu` as an app's overlay does.
Quarter_Overlay :: struct {
	overlay:   mln_vulkan.Overlay,
	t:         ^testing.T,
	record:    ^Overlay_Record,
	texture:   Maybe(mln_gfx.Texture_Id),
	allocator: runtime.Allocator,
}

@(rodata)
quarter_overlay_vtable := mln_vulkan.Overlay_VTable {
	draw    = quarter_overlay_draw,
	destroy = quarter_overlay_destroy,
}

quarter_overlay :: proc(t: ^testing.T, record: ^Overlay_Record) -> ^mln_vulkan.Overlay {
	self := new(Quarter_Overlay)
	self^ = {
		overlay   = {&quarter_overlay_vtable},
		t         = t,
		record    = record,
		allocator = context.allocator,
	}
	return &self.overlay
}

quarter_overlay_draw :: proc(overlay: ^mln_vulkan.Overlay, target: ^mln_vulkan.Overlay_Target) {
	self := container_of(overlay, Quarter_Overlay, "overlay")
	t, gpu := self.t, &target.gpu.gpu
	append(&self.record.sizes, target.size)
	testing.expect(t, target.render_pass != 0)

	// A texture written inside the overlay's pass, kept for the next frames, and a buffer
	// destroyed while the frame still uses it.
	size := Size{2, 2}
	err: mln_gfx.Gpu_Error
	texture, made := self.texture.?
	if !made {
		texture, err = mln_gfx.gpu_create_texture(
			gpu,
			&{label = "overlay", size = size, format = .Rgba8_Unorm, usage = {sampled = true}, sample_count = 1},
		)
		expect_ok(t, err, "a texture")
		self.texture = texture
	}
	texels: [16]u8 = 0xFF
	err = mln_gfx.gpu_write_texture(gpu, texture, mln_gfx.texture_region_whole(size), texels[:])
	expect_ok(t, err, "the texture's texels")
	view, _, has_view := mln_vulkan.vulkan_gpu_raw_texture(target.gpu, texture)
	testing.expect(t, has_view && view != 0, "the texture's view")
	buffer, buffer_err := mln_gfx.gpu_create_buffer(gpu, &{label = "overlay", usage = .Vertex, size = 64})
	expect_ok(t, buffer_err, "a buffer")
	zeros: [64]u8
	expect_ok(t, mln_gfx.gpu_write_buffer(gpu, buffer, 0, zeros[:]), "the buffer's contents")
	raw_buffer, has_buffer := mln_vulkan.vulkan_gpu_raw_buffer(target.gpu, buffer)
	testing.expect(t, has_buffer, "the buffer")

	color := OVERLAY_COLOR
	attachment := vk.ClearAttachment {
		aspectMask = {.COLOR},
		clearValue = {color = {float32 = {color.r, color.g, color.b, color.a}}},
	}
	rect := vk.ClearRect {
		rect = {extent = {target.size.width / 2, target.size.height / 2}},
		layerCount = 1,
	}
	offset: vk.DeviceSize
	target.device.CmdBindVertexBuffers(target.command_buffer, 0, 1, &raw_buffer, &offset)
	target.device.CmdClearAttachments(target.command_buffer, 1, &attachment, 1, &rect)
	expect_ok(t, mln_gfx.gpu_destroy(gpu, buffer), "the destroy")
}

quarter_overlay_destroy :: proc(overlay: ^mln_vulkan.Overlay, gpu: ^mln_vulkan.Vulkan_Gpu) {
	self := container_of(overlay, Quarter_Overlay, "overlay")
	if texture, made := self.texture.?; made && gpu != nil {
		expect_ok(self.t, mln_gfx.gpu_destroy(&gpu.gpu, texture), "the destroy")
	}
	self.record.destroyed += 1
	free(self, self.allocator)
}

// Checks a frame the quarter overlay drew over: the overlay's color in the top left
// quarter, and the frame's own colors in the rest of its halves.
check_overlaid :: proc(
	t: ^testing.T,
	image: mln_gfx.Frame_Pixels,
	size: Size,
	left, right: Rgba,
	what: string,
	loc := #caller_location,
) {
	image := image
	if !testing.expect_value(t, image.size, size, loc) do return
	w, h := size.width, size.height
	for at in ([3][2]u32{{0, 0}, {w / 4, h / 4}, {w / 2 - 1, h / 2 - 1}}) {
		expect_pixel(t, &image, at.x, at.y, OVERLAY_COLOR, what, loc)
	}
	for at in ([3][2]u32{{0, h / 2}, {w / 4, h - 1}, {w / 2 - 1, h / 2}}) {
		expect_pixel(t, &image, at.x, at.y, left, what, loc)
	}
	for at in ([3][2]u32{{w / 2, 0}, {3 * w / 4, h / 2}, {w - 1, h - 1}}) {
		expect_pixel(t, &image, at.x, at.y, right, what, loc)
	}
}

@(test)
tests__surface_test__overlay_draws_over_the_frame_and_is_read_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size{64, 32}
	record, other: Overlay_Record
	defer delete(record.sizes)
	defer delete(other.sizes)
	window: Window
	if !window_make(t, &window, size, true) do return
	defer window_destroy(t, &window)
	scene := scene_make(t, &window)
	defer scene_destroy(&scene)
	clear := Rgba{0.2, 0.2, 0.2, 1}

	// Without an overlay, the frame is the scene's.
	image := render_frame(t, &window, &scene, {BLUE, false}, clear, true)
	check_halves(t, image, size, BLUE, clear, "no overlay")

	// With one, every frame has it over the scene, read back or not, and after a resize too.
	window_set_overlay(&window, quarter_overlay(t, &record))
	image = render_frame(t, &window, &scene, {GREEN, false}, clear, true)
	check_overlaid(t, image, size, GREEN, clear, "overlay")
	render_frame(t, &window, &scene, {BLUE, false}, clear, false)
	image = render_frame(t, &window, &scene, {BLUE, false}, clear, true)
	check_overlaid(t, image, size, BLUE, clear, "overlay, third frame")
	testing.expect_value(t, len(record.sizes), 3)

	size = {40, 48}
	window_resize(&window, size)
	image = render_frame(t, &window, &scene, {GREEN, false}, clear, true)
	check_overlaid(t, image, size, GREEN, clear, "overlay, resized")
	testing.expect(t, slice.equal(record.sizes[:], []Size{{64, 32}, {64, 32}, {64, 32}, size}))

	// An overlay over a frame with nothing else in it.
	image = render_frame(t, &window, nil, {}, clear, true)
	check_overlaid(t, image, size, clear, clear, "overlay over the clear color")

	// Another overlay replaces it, and none stops it. Each destroys what it made once, when
	// it goes.
	window_set_overlay(&window, quarter_overlay(t, &other))
	testing.expect_value(t, record.destroyed, 1)
	image = render_frame(t, &window, &scene, {BLUE, false}, clear, true)
	check_overlaid(t, image, size, BLUE, clear, "second overlay")
	testing.expect_value(t, len(record.sizes), 5)
	testing.expect_value(t, len(other.sizes), 1)
	window_set_overlay(&window, nil)
	testing.expect_value(t, record.destroyed, 1)
	testing.expect_value(t, other.destroyed, 1)
	image = render_frame(t, &window, &scene, {GREEN, false}, clear, true)
	check_halves(t, image, size, GREEN, clear, "overlay removed")
	testing.expect_value(t, len(record.sizes), 5)
	testing.expect_value(t, len(other.sizes), 1)
}

@(test)
tests__surface_test__dropped_with_frames_in_flight_then_made_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size{48, 24}
	clear := Rgba{0, 0, 0.4, 1}
	record: Overlay_Record
	defer delete(record.sizes)
	{
		window: Window
		if !window_make(t, &window, size, false) do return
		defer window_destroy(t, &window)
		scene := scene_make(t, &window)
		defer scene_destroy(&scene)
		window_set_overlay(&window, quarter_overlay(t, &record))
		// Nothing waits for these frames, a resize among them; the overlay, its texture and
		// the scene go with the backend.
		for frame in 0 ..< 5 {
			if frame == 3 {
				window_resize(&window, {64, 64})
			}
			render_frame(t, &window, &scene, {frame_color(frame, 0), false}, clear, false)
		}
		// A readback that no frame came to.
		mln_vulkan.surface_target_request_readback(&window.target)
	}
	testing.expect_value(t, record.destroyed, 1)

	// A backend dropped before it drew anything.
	{
		window: Window
		if !window_make(t, &window, size, true) do return
		window_destroy(t, &window)
	}

	// Another one in the same process draws as the first.
	window: Window
	if !window_make(t, &window, size, true) do return
	defer window_destroy(t, &window)
	scene := scene_make(t, &window)
	defer scene_destroy(&scene)
	image := render_frame(t, &window, &scene, {RED, false}, clear, true)
	check_halves(t, image, size, RED, clear, "second backend")
	image = render_frame(t, &window, &scene, {GREEN, false}, clear, true)
	check_halves(t, image, size, GREEN, clear, "second backend, second frame")
}

// What a session does with a surface the host gives it in place of another: the old
// target's swapchain and surface go, the backend and what the renderer made on it stay, and
// the new target presents.
@(test)
tests__surface_test__a_new_target_on_the_backend_presents :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size{48, 32}
	window: Window
	if !window_make(t, &window, size, true) do return
	defer window_destroy(t, &window)
	scene := scene_make(t, &window)
	defer scene_destroy(&scene)
	clear := Rgba{0.4, 0.4, 0.4, 1}
	testing.expect_value(t, window.provider.made, 1)

	// Replaced with a frame in flight: the scene and its uniforms are as they were.
	render_frame(t, &window, &scene, {RED, true}, clear, false)
	testing.expect_value(t, window_new_target(&window, size), nil)
	testing.expect_value(t, window.provider.made, 2)
	image := render_frame(t, &window, &scene, {}, clear, true)
	check_halves(t, image, size, clear, RED, "new target")

	// At another size.
	size = {80, 24}
	testing.expect_value(t, window_new_target(&window, size), nil)
	image = render_frame(t, &window, &scene, {GREEN, true}, clear, true)
	check_halves(t, image, size, clear, GREEN, "new target at another size")

	// A surface that can't be made leaves the target the window has.
	window.provider.fail = true
	testing.expect(t, window_new_target(&window, size) != nil)
	window.provider.fail = false
	image = render_frame(t, &window, &scene, {RED, true}, clear, true)
	check_halves(t, image, size, clear, RED, "after a failed target")
}

@(test)
tests__surface_test__readback_is_of_the_frame_asked_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size{16, 16}
	window: Window
	if !window_make(t, &window, size, true) do return
	defer window_destroy(t, &window)
	// No frame is read without a request.
	_, unasked := window_take_readback(&window)
	testing.expect(t, !unasked)
	render_frame(t, &window, nil, {}, RED, false)
	// The frame after the request is the one read, not one before or after.
	image := render_frame(t, &window, nil, {}, GREEN, true)
	check_halves(t, image, size, GREEN, GREEN, "the frame asked for")
	render_frame(t, &window, nil, {}, BLUE, false)
	image = render_frame(t, &window, nil, {}, BLUE, true)
	check_halves(t, image, size, BLUE, BLUE, "the next frame asked for")
}
