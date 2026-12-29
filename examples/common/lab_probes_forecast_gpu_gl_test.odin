#+build linux
#+test
#+private file
package mln_examples_common

// Tests of lab_probes_forecast_gpu_gl.odin.

import "core:testing"
import mln_gl "mln:backends/gl"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import gl "vendor:OpenGL"

// The sheet of `image`, row by row, in temp memory.
sheet_pixels :: proc(painter: ^Gl_Painter, image: ^mln_gfx.Gpu_Image) -> []u8 {
	pixels := make([]u8, int(SHEET_WIDTH * SHEET_HEIGHT * 4), context.temp_allocator)
	source := mln_gfx.gpu_image_downcast(image, mln_gl.Gl_Image)
	if source == nil {
		return pixels
	}
	functions := mln_gl.shared_context_gl(&painter.shared)
	functions.BindFramebuffer(gl.FRAMEBUFFER, painter.framebuffer)
	functions.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, source.texture, 0)
	functions.ReadPixels(0, 0, i32(SHEET_WIDTH), i32(SHEET_HEIGHT), gl.RGBA, gl.UNSIGNED_BYTE, raw_data(pixels))
	functions.BindFramebuffer(gl.FRAMEBUFFER, 0)
	return pixels
}

// How many pixels of `cell` nothing shines through.
cell_opaque_pixels :: proc(pixels: []u8, cell: int) -> int {
	side := int(GPU_SIDE)
	x0, y0 := cell % int(COLS) * side, cell / int(COLS) * side
	count := 0
	for y in y0 ..< y0 + side {
		for x in x0 ..< x0 + side {
			if pixels[(y * int(SHEET_WIDTH) + x) * 4 + 3] == 255 {
				count += 1
			}
		}
	}
	return count
}

// The painter draws every cell, each sheet into a texture of its own, and the sheets
// outlive it.
@(test)
port__lab__probes__forecast__gpu__gl__painter_draws_each_sheet_into_a_texture_of_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_err := mln_gl.device_make({})
	if !testkit.require_device(t, device_err == nil) do return
	defer mln_gl.device_destroy(&device)
	painter, painter_ok := gl_painter_make(&device)
	if !testing.expect(t, painter_ok) do return
	testing.expect(t, gl_painter_matches(&painter, &device))

	first, first_ok := gl_painter_render(&painter, 0.0)
	testing.expect(t, first_ok)
	defer support.arc_release(first)
	second, second_ok := gl_painter_render(&painter, 0.5)
	testing.expect(t, second_ok)
	defer support.arc_release(second)

	at_0 := sheet_pixels(&painter, first)
	at_half := sheet_pixels(&painter, second)
	for cell in 0 ..= PATTERN_CELL {
		testing.expectf(t, cell_opaque_pixels(at_0, cell) > 0, "cell %d is empty", cell)
	}
	side := int(GPU_SIDE)
	testing.expect_value(t, cell_opaque_pixels(at_0, PATTERN_CELL), side * side)
	testing.expect_value(t, cell_opaque_pixels(at_0, PATTERN_CELL + 1), 0)
	testing.expect(t, string(at_0) != string(at_half))
	gl_painter_destroy(&painter)
}
