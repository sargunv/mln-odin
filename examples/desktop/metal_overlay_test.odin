#+build darwin
#+test
#+private file
package mln_examples_desktop

import "core:slice"
import "core:testing"

import mln_mtl "mln:backends/metal"
import "mln:support"
import "mln:support/testkit"
import MTL "vendor:darwin/Metal"
import "vendor:microui"

SIZE :: 64

BACKGROUND :: [4]u8{100, 200, 40, 128}

// A pass that clears `texture` to `BACKGROUND`.
clear_texture :: proc(command_buffer: ^MTL.CommandBuffer, texture: ^MTL.Texture) {
	descriptor := MTL.RenderPassDescriptor.alloc()->init()
	defer descriptor->release()
	color := descriptor->colorAttachments()->objectAtIndexedSubscript(0)
	color->setTexture(texture)
	color->setLoadAction(.Clear)
	color->setClearColor(
		{
			f64(BACKGROUND[0]) / 255.0,
			f64(BACKGROUND[1]) / 255.0,
			f64(BACKGROUND[2]) / 255.0,
			f64(BACKGROUND[3]) / 255.0,
		},
	)
	color->setStoreAction(.Store)
	command_buffer->renderCommandEncoderWithDescriptor(descriptor)->endEncoding()
}

// What `overlay` paints over a texture of `BACKGROUND`, in temp memory.
paint_over :: proc(
	t: ^testing.T,
	device: ^MTL.Device,
	queue_: ^MTL.CommandQueue,
	overlay: mln_mtl.Overlay,
) -> [][SIZE][4]u8 {
	support.autorelease_scope()
	descriptor := MTL.TextureDescriptor.alloc()->init()
	defer descriptor->release()
	descriptor->setPixelFormat(.RGBA8Unorm)
	descriptor->setWidth(SIZE)
	descriptor->setHeight(SIZE)
	descriptor->setUsage({.RenderTarget})
	descriptor->setStorageMode(.Private)
	texture := device->newTextureWithDescriptor(descriptor)
	defer texture->release()
	buffer := device->newBufferWithLength(SIZE * SIZE * 4, {})
	defer buffer->release()

	command_buffer := queue_->commandBuffer()
	clear_texture(command_buffer, texture)
	target := mln_mtl.Overlay_Target {
		device         = device,
		command_buffer = command_buffer,
		texture        = texture,
		size           = {SIZE, SIZE},
	}
	overlay.call(overlay.env, &target)
	blit := command_buffer->blitCommandEncoder()
	blit->copyFromTexture_sourceSlice_sourceLevel_sourceOrigin_sourceSize_toBuffer_destinationOffset_destinationBytesPerRow_destinationBytesPerImage(
		texture,
		0,
		0,
		{0, 0, 0},
		{SIZE, SIZE, 1},
		buffer,
		0,
		SIZE * 4,
		SIZE * SIZE * 4,
	)
	blit->endEncoding()
	command_buffer->commit()
	command_buffer->waitUntilCompleted()
	testing.expect_value(t, command_buffer->status(), MTL.CommandBufferStatus.Completed)
	return slice.clone(slice.reinterpret([][SIZE][4]u8, buffer->contentsAsSlice([]u8)), context.temp_allocator)
}

expect_pixel :: proc(t: ^testing.T, pixels: [][SIZE][4]u8, x, y: int, expected: [4]u8, loc := #caller_location) {
	pixel := pixels[y][x]
	for channel in 0 ..< 4 {
		if abs(int(pixel[channel]) - int(expected[channel])) > 1 {
			testing.expectf(t, false, "pixel (%d, %d) is %v, not %v", x, y, pixel, expected, loc = loc)
			return
		}
	}
}

@(test)
port__metal_overlay__the_controls_are_blended_over_the_frame_in_their_clip :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device := MTL.CreateSystemDefaultDevice()
	if !testkit.require_metal(t, device != nil) do return
	defer device->release()
	queue := device->newCommandQueue()
	defer queue->release()

	paint := paint_create()
	defer support.arc_release(paint)
	overlay := metal_overlay(support.arc_clone(paint))
	defer support.closure_destroy(&overlay)

	// Before the controls' first pass, the frame stays as it is.
	untouched := paint_over(t, device, queue, overlay)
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
	pixels := paint_over(t, device, queue, overlay)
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

	// The overlay forgets a texture that is freed after the frame it is in.
	append(&paint.textures.free, Texture_Id(0))
	freed := paint_over(t, device, queue, overlay)
	expect_pixel(t, freed, 5, 9, blended)
	freed = paint_over(t, device, queue, overlay)
	expect_pixel(t, freed, 5, 9, BACKGROUND)
	paint_resend_textures(paint)
	resent := paint_over(t, device, queue, overlay)
	expect_pixel(t, resent, 5, 9, blended)
}
