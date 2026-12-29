#+test
#+private file
package mln_examples_desktop

import "core:fmt"
import "core:sync"
import "core:testing"

import mln_vulkan "mln:backends/vulkan"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "vendor:microui"
import vk "vendor:vulkan"

SIZE :: 64

BACKGROUND :: [4]u8{100, 200, 40, 128}

@(rodata)
headless_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, vk.EXT_HEADLESS_SURFACE_EXTENSION_NAME}

set_up: sync.Once

// The next frame of `target`: `BACKGROUND`, with the overlay over it. In temp
// memory.
frame :: proc(
	t: ^testing.T,
	backend: ^mln_vulkan.Renderer_Backend,
	target: ^mln_vulkan.Surface_Target,
	loc := #caller_location,
) -> (
	pixels: mln_gfx.Frame_Pixels,
) {
	gpu := &backend.gpu.gpu
	mln_vulkan.surface_target_request_readback(target)
	image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
	if !testing.expect(t, begun, "a frame", loc = loc) do return
	clear := mln_gfx.Rgba {
		f32(BACKGROUND[0]) / 255,
		f32(BACKGROUND[1]) / 255,
		f32(BACKGROUND[2]) / 255,
		f32(BACKGROUND[3]) / 255,
	}
	desc := mln_gfx.Pass_Desc {
		label = "background",
		color = mln_gfx.Color_Attachment{texture = image.color, load = clear},
	}
	if depth_stencil, has_depth := image.depth_stencil.?; has_depth {
		desc.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard)
	}
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_begin_pass(gpu, &desc)), nil, loc)
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_end_pass(gpu)), nil, loc)
	_, err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
	testing.expect_value(t, err, nil, loc)
	read: bool
	pixels, read = mln_vulkan.surface_target_take_readback(target, &backend.gpu, context.temp_allocator)
	testing.expect(t, read, "the frame is read back", loc = loc)
	return
}

expect_pixel :: proc(
	t: ^testing.T,
	pixels: mln_gfx.Frame_Pixels,
	x, y: int,
	expected: [4]u8,
	loc := #caller_location,
) {
	at := (y * SIZE + x) * 4
	if !testing.expect(t, at + 4 <= len(pixels.data), "a pixel", loc = loc) do return
	for channel in 0 ..< 4 {
		if abs(int(pixels.data[at + channel]) - int(expected[channel])) > 1 {
			message := fmt.tprintf("pixel (%d, %d) is %v, not %v", x, y, pixels.data[at:][:4], expected)
			testing.expect(t, false, message, loc = loc)
			return
		}
	}
}

@(test)
port__vulkan_overlay__the_controls_are_blended_over_the_frame_in_their_clip :: proc(t: ^testing.T) {
	testkit.begin(t)
	sync.once_do(&set_up, proc() {
		mln_gfx.set_directory(nil)
		mln_vulkan.testing_collect_validation_messages()
		testkit.vulkan_environment(mln_vulkan.testing_make_instance)
	})
	device, device_err := mln_vulkan.device_make(nil)
	if device_err != nil {
		if !testkit.require_vulkan(t, device_err.kind == .Unsupported, device_err.message) do return
	}
	defer {
		mln_vulkan.device_destroy(&device)
		for message in mln_vulkan.testing_validation_messages() {
			testing.expect(t, false, message)
		}
	}
	if !testkit.require_service(t, mln_vulkan.testing_presents_headless(&device), "VK_EXT_headless_surface") do return
	backend, backend_err := mln_vulkan.renderer_backend_presenting(&device)
	if !testing.expect_value(t, backend_err, nil) do return
	defer mln_vulkan.renderer_backend_destroy(&backend)
	provider := mln_vulkan.TESTING_Surface_Provider {
		instance_extensions = headless_extensions[:],
		create_surface = {
			call = proc(_env: rawptr, device: ^mln_vulkan.Device) -> (surface: vk.SurfaceKHR, err: mln_gfx.Error) {
				return mln_vulkan.testing_headless_surface(device)
			},
		},
	}
	target, target_err := mln_vulkan.testing_surface_target_from_provider(&backend, provider, {SIZE, SIZE}, false)
	if !testing.expect_value(t, target_err, nil) do return
	defer {
		mln_gfx.frame_target_tear_down(&target.frame_target, &backend.gpu.gpu)
		mln_vulkan.surface_target_destroy(&target)
	}

	paint := paint_create()
	defer support.arc_release(paint)
	mln_vulkan.surface_target_set_overlay(&target, &backend.gpu, vulkan_overlay(support.arc_clone(paint)))

	// Before the controls' first pass, the frame stays as it is.
	untouched := frame(t, &backend, &target)
	for y in 0 ..< SIZE {
		for x in 0 ..< SIZE {
			expect_pixel(t, untouched, x, y, BACKGROUND)
		}
	}
	testing.expect_value(t, len(paint.textures.set), 0)

	// The atlas, once sent, is there for later frames.
	paint.pixels_per_point = 2.0
	icon := microui.default_atlas[int(microui.Icon.CHECK)]
	glyphs := make([dynamic]Glyph)
	append(
		&glyphs,
		Glyph {
			// A texel a pixel.
			rect = {{16.0, 0.0}, {16.0 + f32(icon.w) / 2.0, f32(icon.h) / 2.0}},
			src  = icon,
		},
	)
	append(
		&paint.primitives,
		Clipped_Shape {
			clip_rect = {0, 0, 10, 32},
			shape = Shape_Rect{rect = {{2.0, 4.0}, {14.0, 12.0}}, fill = {60, 0, 30, 102}},
		},
		Clipped_Shape{clip_rect = {0, 0, 32, 32}, shape = Shape_Text{glyphs = glyphs, color = {255, 255, 255, 255}}},
	)
	pixels := frame(t, &backend, &target)
	// 0.6 of the background under the color; the target's alpha is what covers
	// it.
	blended := [4]u8{120, 120, 54, 179}
	expect_pixel(t, pixels, 5, 9, blended)
	expect_pixel(t, pixels, 19, 22, blended)
	// Around the rectangle, and right of its clip.
	expect_pixel(t, pixels, 2, 9, BACKGROUND)
	expect_pixel(t, pixels, 5, 6, BACKGROUND)
	expect_pixel(t, pixels, 5, 25, BACKGROUND)
	expect_pixel(t, pixels, 21, 15, BACKGROUND)
	inked := 0
	background := BACKGROUND
	for y in 0 ..< int(icon.h) {
		for x in 0 ..< int(icon.w) {
			texel := (int(icon.y) + y) * microui.DEFAULT_ATLAS_WIDTH + int(icon.x) + x
			alpha := int(microui.default_atlas_alpha[texel])
			inked += alpha
			expected: [4]u8
			for channel in 0 ..< 3 {
				expected[channel] = u8(alpha + int(background[channel]) * (255 - alpha) / 255)
			}
			expected[3] = u8(int(BACKGROUND[3]) + alpha * (255 - int(BACKGROUND[3])) / 255)
			expect_pixel(t, pixels, 32 + x, y, expected)
		}
	}
	testing.expect(t, inked > 0, "the icon has ink")

	// The overlay forgets a texture that is freed after the frame it is in, whose
	// descriptor set a later texture takes.
	append(&paint.textures.free, Texture_Id(0))
	freed := frame(t, &backend, &target)
	expect_pixel(t, freed, 5, 9, blended)
	for _ in 0 ..< 3 {
		freed = frame(t, &backend, &target)
		expect_pixel(t, freed, 5, 9, BACKGROUND)
	}
	paint_resend_textures(paint)
	resent := frame(t, &backend, &target)
	expect_pixel(t, resent, 5, 9, blended)
}
