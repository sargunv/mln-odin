#+build darwin
#+test
#+private file
package mln_examples_common

// Tests of lab_probes_forecast_gpu.odin and
// lab_probes_forecast_gpu_metal_darwin.odin.

@(require) import NS "core:sys/darwin/Foundation"
import "core:testing"
@(require) import mln_mtl "mln:backends/metal"
@(require) import mln_engine "mln:engine"
@(require) import mln_gfx "mln:gfx"
@(require) import "mln:support"
import "mln:support/testkit"
@(require) import MTL "vendor:darwin/Metal"

when HAS_METAL {
	// The expected texts are those that the oracle prints, without their `userInfo`.
	@(test)
	port__lab__probes__forecast__gpu__metal__an_error_reads_as_rusts :: proc(t: ^testing.T) {
		testkit.begin(t)
		support.autorelease_scope()
		text_of :: proc(domain, description: string, code: NS.Integer) -> string {
			key := NS.to_ns_string("NSLocalizedDescription")
			defer key->release()
			value := NS.to_ns_string(description)
			defer value->release()
			domain_ := NS.to_ns_string(domain)
			defer domain_->release()
			info := NS.Dictionary.dictionaryWithObject(value, (^NS.Copying)(key))
			return metal_error_text((^NS.Error)(NS.Error.errorWithDomain(domain_, code, (^NS.Dictionary)(info))))
		}
		testing.expect_value(
			t,
			text_of(
				"MTLLibraryErrorDomain",
				"program_source:1:1: error: unknown type name 'x'\n\"é\"\\\t\u001b\u200b\n",
				3,
			),
			`NSError { code: 3, localizedDescription: ` +
			`"program_source:1:1: error: unknown type name 'x'\n\"é\"\\\t\u{1b}\u{200b}\n", ` +
			`domain: "MTLLibraryErrorDomain", .. }`,
		)
		testing.expect_value(
			t,
			text_of("d\"\n", "", -1),
			`NSError { code: -1, localizedDescription: "", domain: "d\"\n", .. }`,
		)
	}

	// The painter draws every cell, takes another texture while a frame of the
	// last one lives, and takes the first again once its frames are gone.
	@(test)
	port__lab__probes__forecast__gpu__metal__painter_reuses_the_textures_of_dropped_frames :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, device_err := mln_mtl.device_make(nil)
		has_device := device_err == nil || device_err.message != "No Metal device"
		if !testkit.require_metal(t, has_device) do return
		if device_err != nil {
			testing.fail_now(t, "expected a Metal device")
		}
		defer mln_mtl.device_destroy(&device)
		support.autorelease_scope()

		painter, painter_ok := metal_painter_make(&device)
		defer metal_painter_destroy(&painter)
		if !testing.expect(t, painter_ok) do return
		testing.expect(t, metal_painter_matches(&painter, &device))

		first, first_ok := metal_painter_render(&painter, 0.0)
		testing.expect(t, first_ok)
		second, second_ok := metal_painter_render(&painter, 0.5)
		testing.expect(t, second_ok)
		testing.expect_value(t, len(painter.slots), 2)

		at_0 := sheet_pixels(&painter, painter.slots[0].texture)
		at_half := sheet_pixels(&painter, painter.slots[1].texture)
		for cell in 0 ..= PATTERN_CELL {
			testing.expectf(t, cell_opaque_pixels(at_0, cell) > 0, "cell %d is empty", cell)
		}
		side := int(GPU_SIDE)
		testing.expect_value(t, cell_opaque_pixels(at_0, PATTERN_CELL), side * side)
		testing.expect_value(t, cell_opaque_pixels(at_0, PATTERN_CELL + 1), 0)
		testing.expect(t, string(at_0) != string(at_half))

		support.arc_release(first)
		third, third_ok := metal_painter_render(&painter, 1.0)
		testing.expect(t, third_ok)
		testing.expect_value(t, len(painter.slots), 2)
		testing.expect(t, mln_gfx.weak_gpu_image_is_live(&painter.slots[0].frame))
		support.arc_release(second)
		support.arc_release(third)
	}

	// A frame is its cell of the sheet, five cells to a row and the pattern after
	// the icons, and waits for the GPU to draw the sheet.
	@(test)
	port__lab__probes__forecast__gpu__frames_are_the_cells_of_one_sheet :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, device_err := mln_mtl.device_make(nil)
		has_device := device_err == nil || device_err.message != "No Metal device"
		if !testkit.require_metal(t, has_device) do return
		if device_err != nil {
			testing.fail_now(t, "expected a Metal device")
		}
		context_options: mln_engine.Context_Options
		context_, context_err := mln_engine.context_with_registry(&context_options, registry())
		defer mln_engine.context_destroy(&context_)
		testing.expect(t, context_err == nil)
		map_, map_err := mln_engine.context_create_map(&context_, mln_engine.MAP_OPTIONS_DEFAULT)
		defer mln_engine.map_destroy(&map_)
		testing.expect(t, map_err == nil)

		_, headless := gpu_painter_make(&map_)
		testing.expect(t, !headless)
		target := mln_engine.Map_Target_Offscreen {
			size   = {64, 64},
			device = mln_engine.Target_Device(device),
		}
		testing.expect(t, mln_engine.map_set_target(&map_, target) == nil)
		painter, painter_ok := gpu_painter_make(&map_)
		defer gpu_painter_destroy(&painter)
		if !testing.expect(t, painter_ok) do return
		testing.expect(t, gpu_painter_matches(&painter, &map_))

		ids := []string{"0", "1", "2", "3", "4", "5", "6"}
		for signal in 1 ..= 2 {
			frames, ok := gpu_painter_render_frames(&painter, &map_, ids, "pattern", 0.0, context.temp_allocator)
			if !testing.expect(t, ok) do return
			testing.expect_value(t, len(frames), len(ids) + 1)
			head, _ := &frames[0].frame.(mln_engine.Image_Frame_Texture)
			for &frame, i in frames {
				texture, is_texture := &frame.frame.(mln_engine.Image_Frame_Texture)
				if !testing.expect(t, is_texture) do return
				testing.expect(t, texture.source == head.source)
				cell := [2]u32{128 * (u32(i) % 5), 128 * (u32(i) / 5)}
				id := "pattern"
				if i < len(ids) {
					id = ids[i]
				} else {
					cell = {384, 384}
				}
				testing.expect_value(t, frame.id, id)
				region := mln_gfx.Texture_Region {
					x    = cell.x,
					y    = cell.y,
					size = {128, 128},
				}
				testing.expect_value(t, texture.region, region)
			}
			image, _ := mln_mtl.as_metal_image(head.source)
			ready, waits := image.ready.?
			testing.expect(t, waits && ready.value == u64(signal))
			for &frame in frames {
				mln_engine.image_frame_destroy(&frame.frame)
			}
		}
	}

	// The RGBA8 bytes of the sheet, in temp memory, once the GPU has drawn it.
	sheet_pixels :: proc(painter: ^Metal_Painter, texture: ^MTL.Texture) -> []u8 {
		row := int(SHEET_WIDTH) * 4
		buffer := painter.device.device->newBufferWithLength(NS.UInteger(row * int(SHEET_HEIGHT)), {})
		defer buffer->release()
		cmd := painter.queue->commandBuffer()
		blit := cmd->blitCommandEncoder()
		blit->copyFromTexture(
			texture,
			0,
			0,
			MTL.Origin{0, 0, 0},
			MTL.Size{NS.UInteger(SHEET_WIDTH), NS.UInteger(SHEET_HEIGHT), 1},
			buffer,
			0,
			NS.UInteger(row),
			NS.UInteger(row * int(SHEET_HEIGHT)),
		)
		blit->endEncoding()
		cmd->commit()
		cmd->waitUntilCompleted()
		pixels := make([]u8, row * int(SHEET_HEIGHT), context.temp_allocator)
		copy(pixels, ([^]u8)(buffer->contents())[:len(pixels)])
		return pixels
	}

	// How many pixels of a cell of the sheet are opaque.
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
}
