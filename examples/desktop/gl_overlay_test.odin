#+build linux
#+test
#+private file
package mln_examples_desktop

import "core:fmt"
import "core:testing"

import mln_gl "mln:backends/gl"
import "mln:support"
import "mln:support/testkit"
import gl "vendor:OpenGL"
import "vendor:microui"

SIZE :: 64

BACKGROUND :: [4]u8{100, 200, 40, 128}

// The next frame that `overlay` draws over: `BACKGROUND`, with the overlay over
// it, from the top row down. In temp memory.
frame :: proc(functions: ^mln_gl.Gl, overlay: mln_gl.Overlay) -> []u8 {
	background := BACKGROUND
	functions.Disable(gl.SCISSOR_TEST)
	functions.ClearColor(
		f32(background[0]) / 255,
		f32(background[1]) / 255,
		f32(background[2]) / 255,
		f32(background[3]) / 255,
	)
	functions.Clear(gl.COLOR_BUFFER_BIT)
	target := mln_gl.Overlay_Target{functions, {SIZE, SIZE}}
	overlay.call(overlay.env, &target)
	bottom_up := make([]u8, SIZE * SIZE * 4, context.temp_allocator)
	functions.ReadPixels(0, 0, SIZE, SIZE, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(bottom_up))
	pixels := make([]u8, len(bottom_up), context.temp_allocator)
	for y in 0 ..< SIZE {
		copy(pixels[y * SIZE * 4:], bottom_up[(SIZE - 1 - y) * SIZE * 4:][:SIZE * 4])
	}
	return pixels
}

expect_pixel :: proc(t: ^testing.T, pixels: []u8, x, y: int, expected: [4]u8, loc := #caller_location) {
	pixel := pixels[(y * SIZE + x) * 4:][:4]
	for channel in 0 ..< 4 {
		if abs(int(pixel[channel]) - int(expected[channel])) > 1 {
			testing.expect(t, false, fmt.tprintf("pixel (%d, %d) is %v, not %v", x, y, pixel, expected), loc = loc)
			return
		}
	}
}

@(test)
port__gl_overlay__the_controls_are_blended_over_the_frame_in_their_clip :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_err := mln_gl.device_make({api = .Gles})
	if !testkit.require_device(t, device_err == nil) do return
	defer mln_gl.device_destroy(&device)
	shared, shared_err := mln_gl.shared_context_make(&device)
	if !testing.expect_value(t, shared_err, nil) do return
	defer mln_gl.shared_context_destroy(&shared)
	functions := mln_gl.shared_context_gl(&shared)

	texture, framebuffer: u32
	functions.GenTextures(1, &texture)
	defer functions.DeleteTextures(1, &texture)
	functions.BindTexture(gl.TEXTURE_2D, texture)
	functions.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, SIZE, SIZE, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
	functions.GenFramebuffers(1, &framebuffer)
	defer functions.DeleteFramebuffers(1, &framebuffer)
	functions.BindFramebuffer(gl.FRAMEBUFFER, framebuffer)
	functions.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0)
	functions.Viewport(0, 0, SIZE, SIZE)

	paint := paint_create()
	defer support.arc_release(paint)
	overlay := gl_overlay(support.arc_clone(paint))
	defer support.closure_destroy(&overlay)

	// Before the controls' first pass, the frame stays as it is.
	untouched := frame(functions, overlay)
	for y in 0 ..< SIZE {
		for x in 0 ..< SIZE {
			expect_pixel(t, untouched, x, y, BACKGROUND)
		}
	}
	testing.expect_value(t, len(paint.textures.set), 0)
	renderer, named := paint.renderer.?
	testing.expect(t, named)
	testing.expect_value(t, renderer, string(functions.GetString(gl.RENDERER)))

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
	pixels := frame(functions, overlay)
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
			expected[3] = u8(int(background[3]) + alpha * (255 - int(background[3])) / 255)
			expect_pixel(t, pixels, 32 + x, y, expected)
		}
	}
	testing.expect(t, inked > 0, "the icon has ink")

	// The overlay forgets a texture that is freed after the frame it is in.
	append(&paint.textures.free, Texture_Id(0))
	freed := frame(functions, overlay)
	expect_pixel(t, freed, 5, 9, blended)
	freed = frame(functions, overlay)
	expect_pixel(t, freed, 5, 9, BACKGROUND)
	paint_resend_textures(paint)
	resent := frame(functions, overlay)
	expect_pixel(t, resent, 5, 9, blended)
}
