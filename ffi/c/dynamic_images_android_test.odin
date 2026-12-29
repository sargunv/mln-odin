#+test
#+private file
#+build linux:android
package mln_ffi_c

// Tests of dynamic images from Android hardware buffers.

import "core:fmt"
import "core:sys/android"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

// A buffer of `SIDE` by `SIDE` pixels that the CPU wrote, whose upper half is of `top` and
// lower half of `bottom`. Free it with `mln_gfx.hardware_buffer_release`.
SIDE :: 4
filled_buffer :: proc(top, bottom: [4]u8, loc := #caller_location) -> mln_gfx.Hardware_Buffer {
	WRITTEN :: android.AHardwareBuffer_UsageFlags {
		cpu_write = .OFTEN,
	}
	buffer, err := mln_gfx.hardware_buffer_allocate({SIDE, SIDE}, transmute(u64)(WRITTEN))
	fmt.assertf(err == nil, "%v", err, loc = loc)
	desc: android.AHardwareBuffer_Desc
	android.AHardwareBuffer_describe(buffer, &desc)
	data: rawptr
	locked := android.AHardwareBuffer_lock(buffer, WRITTEN, -1, nil, &data)
	fmt.assertf(locked == 0 && data != nil, "the CPU locks the buffer: %v", locked, loc = loc)
	pixels := ([^][4]u8)(data)
	for y in 0 ..< SIDE {
		for x in 0 ..< SIDE {
			pixels[y * int(desc.stride) + x] = top if y < SIDE / 2 else bottom
		}
	}
	unlocked := android.AHardwareBuffer_unlock(buffer, nil)
	fmt.assertf(unlocked == 0, "the CPU unlocks the buffer: %v", unlocked, loc = loc)
	return buffer
}

buffer_frame :: proc(buffer: mln_gfx.Hardware_Buffer, on_release: mln_gpu_image_release) -> mln_gpu_image_frame {
	frame := sized(mln_gpu_image_frame)
	frame.kind = .ANDROID_HARDWARE_BUFFER
	frame.data.android_hardware_buffer.buffer = buffer
	frame.ready_sync = NO_SYNC
	frame.on_release = on_release
	return frame
}

// Publishes the half of `frame` that starts at the row `y` as the map's image source and
// draws it, in the color `expected`.
expect_drawn :: proc(
	t: ^testing.T,
	map_: mln_map,
	frame: ^mln_gpu_image_frame,
	token: u64,
	y: u32,
	expected: [4]u8,
	loc := #caller_location,
) {
	half := region(.IMAGE_SOURCE, "overlay", 0, SIDE, SIDE / 2)
	half.y = y
	fmt.assertf(publish_frame(map_, frame, {half}) == .OK, "mln_map_update_dynamic_images()", loc = loc)
	fmt.assertf(demand(map_, {.FORCE}, token) == .OK, "mln_map_demand_frame()", loc = loc)
	testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED, loc = loc)
	pixel := read_pixel(map_)
	testing.expect_value(t, pixel.status, mln_status.OK, loc = loc)
	testing.expect_value(t, pixel.readback, Maybe(Readback_Pixel)(Readback_Pixel{32, 32, expected}), loc = loc)
}

// A map on a device of `backend` draws a host's buffer, whose first row is the top of the
// image, and keeps it until a newer frame takes its place.
draws_hardware_buffers :: proc(t: ^testing.T, backend: mln_render_backend) {
	GREEN :: [4]u8{0, 255, 0, 255}
	BLUE :: [4]u8{0, 0, 255, 255}
	context.allocator = support.process_allocator()
	device, has_device := create_device(backend)
	if !testkit.require_device(t, has_device) do return
	runtime_ := create()
	map_ := map_with_images_and_source(runtime_, 2)
	map_attach_offscreen(map_, device, 32, 32)
	tracker := release_tracker_create()
	defer support.arc_release(tracker)
	first := filled_buffer(GREEN, BLUE)
	frame := buffer_frame(first, release_tracker_registration(tracker, 'f'))
	expect_drawn(t, map_, &frame, 1, 0, GREEN)
	// The library holds a reference of its own.
	mln_gfx.hardware_buffer_release(first)
	second := filled_buffer(GREEN, BLUE)
	frame = buffer_frame(second, NO_RELEASE)
	expect_drawn(t, map_, &frame, 2, SIDE / 2, BLUE)
	mln_gfx.hardware_buffer_release(second)
	release_tracker_wait_for(tracker, "fcfr")

	detach_target(map_)
	release_map(map_)
	tests_dispose(device)
	release(runtime_)
}

when BACKEND_VULKAN && FEATURE_LAYER_RASTER {
	@(test)
	port__dynamic_images__a_hardware_buffer_draws_with_vulkan :: proc(t: ^testing.T) {
		testkit.begin(t)
		draws_hardware_buffers(t, .VULKAN)
	}
}

when BACKEND_GL && FEATURE_LAYER_RASTER {
	@(test)
	port__dynamic_images__a_hardware_buffer_draws_with_opengl :: proc(t: ^testing.T) {
		testkit.begin(t)
		draws_hardware_buffers(t, .OPEN_GL)
	}
}

@(test)
port__dynamic_images__a_hardware_buffer_frame_needs_a_buffer_and_takes_a_sync_file_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame := buffer_frame(nil, NO_RELEASE)
	_, _, err := build_gpu_image(&frame, nil)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, err.message, "missing AHardwareBuffer")
	}
	_, _, err = build_gpu_image(&frame, mln_gpu_sync{kind = .QUEUE_ORDER})
	if testing.expect(t, err != nil) {
		testing.expect_value(t, error_status(err), error_status(unsupported_sync()))
	}
}
