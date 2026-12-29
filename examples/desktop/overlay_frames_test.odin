#+test
package mln_examples_desktop

// What the frames of a backend's overlay look like, for its test.

import "core:fmt"
import "core:testing"

import mln_gfx "mln:gfx"
import "vendor:microui"

// The frames' size, and what is under the overlay.
@(private)
OVERLAY_SIZE :: 64

@(private)
OVERLAY_BACKGROUND :: [4]u8{100, 200, 40, 128}

@(private)
OVERLAY_CLEAR :: mln_gfx.Rgba{100.0 / 255.0, 200.0 / 255.0, 40.0 / 255.0, 128.0 / 255.0}

// Draws the next frame: `OVERLAY_BACKGROUND`, with the overlay over it. In temp
// memory.
@(private)
Overlay_Frame_Proc :: struct {
	call: proc(env: rawptr, t: ^testing.T, loc := #caller_location) -> mln_gfx.Frame_Pixels,
	env:  rawptr,
}

@(private = "file")
expect_pixel :: proc(
	t: ^testing.T,
	pixels: mln_gfx.Frame_Pixels,
	x, y: int,
	expected: [4]u8,
	loc := #caller_location,
) {
	at := (y * OVERLAY_SIZE + x) * 4
	if !testing.expect(t, at + 4 <= len(pixels.data), "a pixel", loc = loc) do return
	for channel in 0 ..< 4 {
		if abs(int(pixels.data[at + channel]) - int(expected[channel])) > 1 {
			message := fmt.tprintf("pixel (%d, %d) is %v, not %v", x, y, pixels.data[at:][:4], expected)
			testing.expect(t, false, message, loc = loc)
			return
		}
	}
}

// The controls are blended over the frame in their clips. Each frame is `next`'s,
// whose overlay draws `paint`.
@(private)
overlay_expect_frames :: proc(t: ^testing.T, paint: Shared_Paint, next: Overlay_Frame_Proc) {
	// Before the controls' first pass, the frame stays as it is.
	untouched := next.call(next.env, t)
	for y in 0 ..< OVERLAY_SIZE {
		for x in 0 ..< OVERLAY_SIZE {
			expect_pixel(t, untouched, x, y, OVERLAY_BACKGROUND)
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
	pixels := next.call(next.env, t)
	// 0.6 of the background under the color; the target's alpha is what covers
	// it.
	blended := [4]u8{120, 120, 54, 179}
	expect_pixel(t, pixels, 5, 9, blended)
	expect_pixel(t, pixels, 19, 22, blended)
	// Around the rectangle, and right of its clip.
	expect_pixel(t, pixels, 2, 9, OVERLAY_BACKGROUND)
	expect_pixel(t, pixels, 5, 6, OVERLAY_BACKGROUND)
	expect_pixel(t, pixels, 5, 25, OVERLAY_BACKGROUND)
	expect_pixel(t, pixels, 21, 15, OVERLAY_BACKGROUND)
	inked := 0
	background := OVERLAY_BACKGROUND
	for y in 0 ..< int(icon.h) {
		for x in 0 ..< int(icon.w) {
			texel := (int(icon.y) + y) * microui.DEFAULT_ATLAS_WIDTH + int(icon.x) + x
			alpha := int(microui.default_atlas_alpha[texel])
			inked += alpha
			expected: [4]u8
			for channel in 0 ..< 3 {
				expected[channel] = u8(alpha + int(background[channel]) * (255 - alpha) / 255)
			}
			expected[3] = u8(int(OVERLAY_BACKGROUND[3]) + alpha * (255 - int(OVERLAY_BACKGROUND[3])) / 255)
			expect_pixel(t, pixels, 32 + x, y, expected)
		}
	}
	testing.expect(t, inked > 0, "the icon has ink")

	// The overlay forgets a texture that is freed after the frame it is in, whose
	// descriptor a later texture takes.
	append(&paint.textures.free, Texture_Id(0))
	freed := next.call(next.env, t)
	expect_pixel(t, freed, 5, 9, blended)
	for _ in 0 ..< 3 {
		freed = next.call(next.env, t)
		expect_pixel(t, freed, 5, 9, OVERLAY_BACKGROUND)
	}
	paint_resend_textures(paint)
	resent := next.call(next.env, t)
	expect_pixel(t, resent, 5, 9, blended)
}
