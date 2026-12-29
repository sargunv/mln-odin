#+build linux:android
#+test
#+private file
package mln_backends_gl

import "core:log"
import "core:sys/posix"
import "core:testing"

import mln_gfx "mln:gfx"
import "mln:support/testkit"

Fence_Op :: enum {
	Create,
	Wait,
	Destroy,
}

// The calls of the fake fences, and whether their waits fail: the one test's.
fence_ops: [dynamic; 8]Fence_Op
fail_wait: bool
fake_sync: u8

// Fences that record their calls, over no driver.
FAKE_FENCES :: Native_Fence_Functions {
	CreateSyncKHR = proc "c" (display: Egl_Display, type: u32, attributes: [^]i32) -> Egl_Sync {
		// It closes the sync file that `eglCreateSyncKHR` takes ownership of.
		posix.close(posix.FD(attributes[1]))
		append(&fence_ops, Fence_Op.Create)
		return Egl_Sync(&fake_sync)
	},
	DestroySyncKHR = proc "c" (display: Egl_Display, sync_: Egl_Sync) -> b32 {
		append(&fence_ops, Fence_Op.Destroy)
		return true
	},
	WaitSyncKHR = proc "c" (display: Egl_Display, sync_: Egl_Sync, flags: i32) -> i32 {
		append(&fence_ops, Fence_Op.Wait)
		return 0 if fail_wait else 1
	},
	DupNativeFenceFDANDROID = proc "c" (display: Egl_Display, sync_: Egl_Sync) -> i32 {
		return -1
	},
}

clear_framebuffer :: proc(gpu: ^Gl_Gpu, framebuffer: u32, color: [4]f32) {
	gl_gpu_enter(gpu)
	gl, state := &gpu.gl_context.gl, &gpu.gl_context.state
	state_bind_framebuffer(state, gl, framebuffer)
	state_set_scissor(state, gl, nil)
	gl.ClearColor(color.r, color.g, color.b, color.a)
	gl.Clear(GL_COLOR_BUFFER_BIT)
	state_bind_framebuffer(state, gl, 0)
}

read_pixel :: proc(gpu: ^Gl_Gpu, framebuffer: u32) -> (pixel: [4]u8) {
	gl_gpu_enter(gpu)
	gl, state := &gpu.gl_context.gl, &gpu.gl_context.state
	state_bind_framebuffer(state, gl, framebuffer)
	gl.ReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, &pixel)
	state_bind_framebuffer(state, gl, 0)
	return pixel
}

expect_ops :: proc(t: ^testing.T, expected: []Fence_Op, loc := #caller_location) {
	same := len(fence_ops) == len(expected)
	for op, i in expected {
		same &&= i < len(fence_ops) && fence_ops[i] == op
	}
	testing.expectf(t, same, "the fences' calls: %v, not %v", fence_ops[:], expected, loc = loc)
}

// Releasing slot 0 with a pending sync file imports it without a wait. Slot 1 blits and
// submits while slot 0's fence is pending. The wait runs before the blit into slot 0: a
// failing one keeps the blit from overwriting it.
@(test)
exported_target__android_tests__exported_gl_ring_defers_consumer_sync_fd_wait_until_slot_reuse :: proc(t: ^testing.T) {
	testkit.begin(t)
	RED :: [4]u8{255, 0, 0, 255}
	GREEN :: [4]u8{0, 255, 0, 255}
	device, device_err := device_make({})
	if !testing.expectf(t, device_err == nil, "%v", device_err) do return
	defer device_destroy(&device)
	backend, backend_err := renderer_backend_make(&device)
	if !testing.expectf(t, backend_err == nil, "%v", backend_err) do return
	defer renderer_backend_destroy(&backend)
	if device_exporter(&device) == nil {
		log.info("skipped: the OpenGL device exports no hardware buffers")
		return
	}
	table := gl_exporter_type.vtable
	description := mln_gfx.Exported_Ring {
		kinds = {.Android_Hardware_Buffer},
		depth = 2,
	}
	exporter, exporter_err := table.make(
		&backend.renderer_backend,
		&description,
		.Android_Hardware_Buffer,
		.Cpu_Complete,
	)
	if !testing.expectf(t, exporter_err == nil, "%v", exporter_err) do return
	defer table.destroy(&exporter)
	objects, textures, allocate_err := table.allocate(&exporter, &backend.renderer_backend, {8, 8}, context.allocator)
	if !testing.expectf(t, allocate_err == nil, "%v", allocate_err) do return
	defer table.ring.textures.destroy(&textures)
	gpu := mln_gfx.renderer_backend_gpu(&backend.renderer_backend)
	defer table.release_images(gpu, objects)
	gl_gpu := container_of(gpu, Gl_Gpu, "gpu")
	ring := Exported_Gl_Ring {
		fences = Native_Fences{functions = FAKE_FENCES},
		producer = .Cpu_Complete,
		consumers = {.Cpu_Complete, .Sync_Fd},
	}

	// Slot 0 is red, and the canvas that the slots share is green.
	clear_framebuffer(gl_gpu, textures.read, {1, 0, 0, 1})
	testing.expect(t, table.ring.prepare_submit(&ring, gpu, &textures, 0, nil))
	testing.expect_value(t, read_pixel(gl_gpu, textures.slots[0].framebuffer), RED)
	clear_framebuffer(gl_gpu, textures.read, {0, 1, 0, 1})

	pipe: [2]posix.FD
	if !testing.expect(t, posix.pipe(&pipe) == .OK, "pipe") do return
	defer posix.close(pipe[1])
	consumer := mln_gfx.Consumer_Sync {
		sync = {kind = .Sync_Fd, handle = u64(pipe[0])},
		sync_file = pipe[0],
	}
	released, wait_err := table.ring.wait_for(&ring, gpu, consumer)
	if !testing.expectf(t, wait_err == nil, "%v", wait_err) do return
	wait, deferred := &released.?
	if !testing.expect(t, deferred, "a deferred wait") do return
	expect_ops(t, {.Create})

	testing.expect(t, table.ring.prepare_submit(&ring, gpu, &textures, 1, nil))
	expect_ops(t, {.Create})
	testing.expect_value(t, read_pixel(gl_gpu, textures.slots[1].framebuffer), GREEN)

	fail_wait = true
	testing.expect(t, !table.ring.prepare_submit(&ring, gpu, &textures, 0, wait))
	expect_ops(t, {.Create, .Wait})
	testing.expect_value(t, read_pixel(gl_gpu, textures.slots[0].framebuffer), RED)

	fail_wait = false
	testing.expect(t, table.ring.prepare_submit(&ring, gpu, &textures, 0, wait))
	expect_ops(t, {.Create, .Wait, .Wait})
	testing.expect_value(t, read_pixel(gl_gpu, textures.slots[0].framebuffer), GREEN)

	table.ring.destroy_wait(wait)
	expect_ops(t, {.Create, .Wait, .Wait, .Destroy})
}
