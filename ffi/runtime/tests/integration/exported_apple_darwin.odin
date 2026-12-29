#+build darwin
#+test
#+private file
package mln_ffi_runtime_tests_integration

// Exported rings of IOSurfaces, as a host reads them on the CPU and on its own
// Metal queue.

import "core:c"
import "core:fmt"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import mln_mtl "mln:backends/metal"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/darwin"
import MTL "vendor:darwin/Metal"

when mln_runtime.HAS_METAL {
	foreign import iosurface "system:IOSurface.framework"

	@(default_calling_convention = "c")
	foreign iosurface {
		IOSurfaceLock :: proc(buffer: darwin.IOSurfaceRef, options: darwin.IOSurfaceLockOptions, seed: ^u32) -> darwin.kern_return_t ---
		IOSurfaceUnlock :: proc(buffer: darwin.IOSurfaceRef, options: darwin.IOSurfaceLockOptions, seed: ^u32) -> darwin.kern_return_t ---
		IOSurfaceGetBaseAddress :: proc(buffer: darwin.IOSurfaceRef) -> rawptr ---
		IOSurfaceGetBytesPerRow :: proc(buffer: darwin.IOSurfaceRef) -> c.size_t ---
		IOSurfaceGetWidth :: proc(buffer: darwin.IOSurfaceRef) -> c.size_t ---
		IOSurfaceGetHeight :: proc(buffer: darwin.IOSurfaceRef) -> c.size_t ---
		IOSurfaceGetPixelFormat :: proc(buffer: darwin.IOSurfaceRef) -> u32 ---
	}

	READ_ONLY :: darwin.IOSurfaceLockOptions{.ReadOnly}

	// A pixel of a frame's IOSurface, as BGRA, which it locks to read on the
	// CPU.
	surface_pixel :: proc(t: ^testing.T, frame: ^mln_runtime.Acquired_Frame, x, y: int) -> [4]u8 {
		size, image := exported_image(frame)
		exported, ok := image.(mln_gfx.Exported_Image_Io_Surface)
		fmt.assertf(ok, "the frame has no IOSurface")
		// The frame's live surface, locked around the read.
		surface := darwin.IOSurfaceRef(uintptr(exported.surface))
		testing.expect_value(t, IOSurfaceGetWidth(surface), c.size_t(size.width))
		testing.expect_value(t, IOSurfaceGetHeight(surface), c.size_t(size.height))
		testing.expect_value(t, IOSurfaceGetPixelFormat(surface), u32(darwin.kCVPixelFormatType_32BGRA))
		testing.expect_value(t, IOSurfaceLock(surface, READ_ONLY, nil), 0)
		row := int(IOSurfaceGetBytesPerRow(surface))
		data := ([^]u8)(IOSurfaceGetBaseAddress(surface))
		pixel_: [4]u8
		copy(pixel_[:], data[y * row + x * 4:][:4])
		testing.expect_value(t, IOSurfaceUnlock(surface, READ_ONLY, nil), 0)
		return pixel_
	}

	@(test)
	exported__apple__an_io_surface_ring_renders_into_surfaces_that_the_host_reads :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		sessions := sessions_exporting(&runtime_, .Io_Surface, mln_gfx.SYNC_KINDS_NONE)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			backend, session := entry.backend, &entry.session
			defer session_destroy(session)
			capabilities, capabilities_err := mln_runtime.map_render_capabilities(session)
			expect_ok(capabilities_err)
			testing.expect_value(t, capabilities.export_kind, mln_gfx.Export_Kind.Io_Surface)
			for token in u64(1) ..= DEPTH + 1 {
				frame := render_and_acquire(session, token)
				center := surface_pixel(t, &frame, int(SIZE.width) / 2, int(SIZE.height) / 2)
				testing.expectf(t, center == {0, 0, 255, 255}, "%v: %v", backend, center)
				give_back(frame, mln_gfx.Gpu_Sync{kind = .Cpu_Complete})
			}
		}
	}

	// A read of a frame's texture that the host's queue runs.
	Pending_Read :: struct {
		buffer:        ^MTL.Buffer, // Strong (+1).
		command:       ^MTL.CommandBuffer, // Strong (+1).
		width:         int,
		height:        int,
		bytes_per_row: int,
	}

	// Waits for the read, and returns the center pixel. Takes ownership of
	// `self`.
	pending_read_finish :: proc(self: Pending_Read) -> [4]u8 {
		support.autorelease_scope()
		self.command->waitUntilCompleted()
		offset := (self.height / 2) * self.bytes_per_row + (self.width / 2) * 4
		pixel_: [4]u8
		// The shared buffer is readable once the command completed.
		copy(pixel_[:], ([^]u8)(self.buffer->contents())[offset:][:4])
		self.buffer->release()
		self.command->release()
		return pixel_
	}

	submit_read :: proc(
		device: ^MTL.Device,
		queue_: ^MTL.CommandQueue,
		frame: ^mln_runtime.Acquired_Frame,
	) -> Pending_Read {
		support.autorelease_scope()
		texture := mln_runtime.acquired_frame_texture(frame)
		fmt.assertf(texture != nil, "a texture")
		native := mln_engine.frame_texture_native_kind(texture)
		fmt.assertf(native != nil, "the frame names no Metal texture: %v", texture)
		metal, ok := native.(mln_engine.Frame_Texture_Kind_Metal)
		fmt.assertf(ok, "the frame names no Metal texture: %v", texture)
		width, height := NS.UInteger(texture.size.width), NS.UInteger(texture.size.height)
		bytes_per_row := width * 4
		buffer := device->newBufferWithLength(bytes_per_row * height, {})
		fmt.assertf(buffer != nil, "readback buffer")
		command_buffer := queue_->commandBuffer()
		fmt.assertf(command_buffer != nil, "command buffer")
		blit := command_buffer->blitCommandEncoder()
		fmt.assertf(blit != nil, "blit encoder")
		// The frame's live texture on the same device and queue, whose size the
		// coordinates and the buffer's length match.
		blit->copyFromTexture(
			(^MTL.Texture)(uintptr(metal.texture)),
			0,
			0,
			MTL.Origin{x = 0, y = 0, z = 0},
			MTL.Size{width = width, height = height, depth = 1},
			buffer,
			0,
			bytes_per_row,
			bytes_per_row * height,
		)
		blit->endEncoding()
		command_buffer->commit()
		return {
			buffer = buffer,
			command = command_buffer->retain(),
			width = int(width),
			height = int(height),
			bytes_per_row = int(bytes_per_row),
		}
	}

	@(test)
	exported__apple__a_wrapped_metal_queue_hands_exported_frames_over_in_queue_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !backend_selected(.Metal) {
			return
		}
		mtl_device := MTL.CreateSystemDefaultDevice()
		if !testkit.require_metal(t, mtl_device != nil) do return
		defer mtl_device->release()
		mtl_queue := mtl_device->newCommandQueue()
		if mtl_queue == nil {
			fmt.eprintln("skipped: Metal device made no command queue")
			return
		}
		defer mtl_queue->release()

		// A library device owns its own command queue, so it offers no queue
		// order for exported rings.
		library_device, library_err := mln_mtl.device_make(nil)
		testing.expectf(t, library_err == nil, "%v", library_err)
		library := mln_engine.Target_Device(library_device)
		library_sync := mln_engine.target_device_export_sync_kinds(&library)
		testing.expect(t, .Queue_Order not_in library_sync.producer)
		testing.expect(t, .Queue_Order not_in library_sync.consumer)

		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		queue_order := mln_gfx.Sync_Kinds{.Queue_Order}
		_, refused := attach(&map_, ring({.Io_Surface}), library, queue_order)
		expect_kind(t, refused, .Unsupported)

		// Wrapping the host's command queue lets an exported ring synchronize
		// by queue order alone.
		wrapped_device, wrapped_err := mln_mtl.device_from_raw(mtl_device, mtl_queue)
		testing.expectf(t, wrapped_err == nil, "%v", wrapped_err)
		wrapped := mln_engine.Target_Device(wrapped_device)
		sync_ := mln_engine.target_device_export_sync_kinds(&wrapped)
		testing.expect(t, .Queue_Order in sync_.producer)
		testing.expect(t, .Queue_Order in sync_.consumer)

		session := attach_ok(&map_, ring({.Io_Surface}), wrapped, queue_order)
		defer session_destroy(&session)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
		expect_ok(capabilities_err)
		testing.expect_value(t, capabilities.producer_sync_kind, mln_gfx.Sync_Kind.Queue_Order)
		testing.expect(t, .Queue_Order in capabilities.consumer_sync_kinds)
		in_order := mln_gfx.Gpu_Sync {
			kind = .Queue_Order,
		}
		red := [4]u8{0, 0, 255, 255}
		for token in u64(1) ..= DEPTH + 1 {
			frame := render_and_acquire(&session, token)
			gpu_sync_expect(t, mln_runtime.acquired_frame_producer_sync(&frame), in_order)
			pending := submit_read(mtl_device, mtl_queue, &frame)
			give_back(frame, in_order)
			testing.expect_value(t, pending_read_finish(pending), red)
		}
		// Hold a frame across a resize, submit a read on the shared queue, and
		// release it in queue order while the read is still in flight.
		held := render_and_acquire(&session, 10)
		wait(
			command(
				&session.map_,
				mln_runtime.map_resize,
				mln_engine.Logical_Extent{size = {32, 24}, scale_factor = 1.0},
			),
		)
		pending_held := submit_read(mtl_device, mtl_queue, &held)
		give_back(held, in_order)
		resized := render_and_acquire(&session, 11)
		testing.expect_value(t, exported_size(&resized), mln_style.Size{32, 24})
		pending_resized := submit_read(mtl_device, mtl_queue, &resized)
		give_back(resized, in_order)
		testing.expect_value(t, pending_read_finish(pending_held), red)
		testing.expect_value(t, pending_read_finish(pending_resized), red)
		detach(&session)
	}
}
