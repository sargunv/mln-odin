#+build linux:android
#+test
#+private file
package mln_ffi_runtime_tests_integration

// The hardware buffers of exported rings as a host on Android reads them: with the CPU, once
// the frame's sync file signals.

import "core:c"
import "core:fmt"
import "core:log"
import "core:sys/android"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

RED :: [4]u8{255, 0, 0, 255}
BLUE :: [4]u8{0, 0, 255, 255}

// The backends whose devices export hardware buffers on Android.
EXPORTING :: [2]mln_gfx.Type{.Vulkan, .Open_GL}

// A session of `map_` on a device of `backend`, whose ring of hardware buffers the CPU
// reads; not `ok` where the device exports none. Free it with `session_destroy`.
session_on :: proc(
	map_: ^mln_runtime.Map,
	backend: mln_gfx.Type,
	producer: mln_gfx.Sync_Kinds,
) -> (
	session: Session,
	ok: bool,
) {
	device, has_device := device_of(backend)
	if !has_device {
		return {}, false
	}
	if .Android_Hardware_Buffer not_in mln_engine.target_device_export_kinds(&device) {
		log.infof("skipped: the %v device exports no hardware buffers", backend)
		mln_engine.target_device_destroy(&device)
		return {}, false
	}
	buffers := ring({.Android_Hardware_Buffer})
	buffers.android_hardware_buffer_usage = transmute(u64)(android.AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN)
	return attach_ok(map_, buffers, device, producer), true
}

// The pixel at `x`, `y` from the first row of a frame's hardware buffer, which the CPU
// locks to read once the frame is done.
pixel_of :: proc(
	t: ^testing.T,
	frame: ^mln_runtime.Acquired_Frame,
	x, y: u32,
	loc := #caller_location,
) -> (
	pixel_: [4]u8,
) {
	wait_for_producer(t, frame, loc)
	size, image := exported_image(frame, loc)
	exported, is_buffer := image.(mln_gfx.Exported_Image_Android_Hardware_Buffer)
	fmt.assertf(is_buffer, "the frame has no hardware buffer", loc = loc)
	buffer := (^android.AHardwareBuffer)(uintptr(exported.buffer))
	desc: android.AHardwareBuffer_Desc
	android.AHardwareBuffer_describe(buffer, &desc)
	testing.expect_value(
		t,
		[3]u32{desc.width, desc.height, desc.layers},
		[3]u32{size.width, size.height, 1},
		loc = loc,
	)
	testing.expect_value(t, desc.format, android.AHardwareBuffer_Format.R8G8B8A8_UNORM, loc = loc)
	testing.expect(t, desc.usage.gpu_framebuffer && desc.usage.gpu_sampled_image, loc = loc)
	testing.expect_value(t, desc.usage.cpu_read, android.AHardwareBuffer_CpuUsage.OFTEN, loc = loc)
	data: rawptr
	locked := android.AHardwareBuffer_lock(buffer, android.AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN, -1, nil, &data)
	fmt.assertf(locked == 0 && data != nil, "the CPU locks the buffer: %v", locked, loc = loc)
	pixel_ = ([^][4]u8)(data)[int(y) * int(desc.stride) + int(x)]
	testing.expect_value(t, android.AHardwareBuffer_unlock(buffer, nil), c.int(0), loc = loc)
	return pixel_
}

// What the host's reads of `frame` end with: a sync file where the session waits for one,
// here a duplicate of the frame's own, which has signaled, and a finished read otherwise.
consumer_of :: proc(
	t: ^testing.T,
	frame: ^mln_runtime.Acquired_Frame,
	consumers: mln_gfx.Sync_Kinds,
) -> mln_gfx.Consumer_Sync {
	sync_ := mln_runtime.acquired_frame_producer_sync(frame)
	if .Sync_Fd not_in consumers || !names_sync_file(sync_) {
		return {sync = {kind = .Cpu_Complete}}
	}
	fd, has_fd := mln_runtime.acquired_frame_producer_sync_fd(frame)
	testing.expect(t, has_fd && u64(fd) == sync_.handle, "producer sync fd")
	file := duplicate(fd)
	return {sync = {kind = .Sync_Fd, handle = u64(file)}, sync_file = file}
}

@(test)
exported__android__a_hardware_buffer_ring_renders_into_buffers_that_the_cpu_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	for backend in EXPORTING {
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		session, exports := session_on(&map_, backend, {.Sync_Fd, .Cpu_Complete})
		if !exports do continue
		defer session_destroy(&session)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
		expect_ok(capabilities_err)
		testing.expect_value(t, capabilities.export_kind, mln_gfx.Export_Kind.Android_Hardware_Buffer)
		log.infof(
			"%v: producer %v, consumers %v",
			backend,
			capabilities.producer_sync_kind,
			capabilities.consumer_sync_kinds,
		)
		for token in 1 ..= u64(2 * DEPTH) {
			frame := render_and_acquire(&session, token)
			sync_ := mln_runtime.acquired_frame_producer_sync(&frame)
			testing.expect_value(t, capabilities.producer_sync_kind, sync_.kind)
			center := pixel_of(t, &frame, SIZE.width / 2, SIZE.height / 2)
			testing.expectf(t, center == RED, "%v: %v", backend, center)
			consumer := consumer_of(t, &frame, capabilities.consumer_sync_kinds)
			_, _, released := mln_runtime.acquired_frame_release(frame, consumer)
			expect_ok(released)
		}
	}
}

// A hardware buffer's readers, such as a texture or a `SurfaceFlinger` layer, take its first
// row as the top of the image: the map's north.
@(test)
exported__android__a_hardware_buffer_starts_at_the_top_of_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	NORTH :: `{"version":8,"transition":{"duration":0,"delay":0},"sources":{"north":{"type":"geojson","data":{"type":"Polygon","coordinates":[[[-180,0],[180,0],[180,85],[-180,85],[-180,0]]]}}},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#ff0000"}},{"id":"north","type":"fill","source":"north","paint":{"fill-color":"#0000ff","fill-antialias":false}}]}`
	context.allocator = support.process_allocator()
	for backend in EXPORTING {
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		options := map_options()
		options.map_.size = SIZE
		options.map_.map_mode = .Continuous
		map_ := map_with(&runtime_, options)
		defer mln_runtime.map_destroy(&map_)
		wait(command(&map_, mln_runtime.map_set_style_json, NORTH))
		session, exports := session_on(&map_, backend, mln_gfx.SYNC_KINDS_NONE)
		if !exports do continue
		defer session_destroy(&session)
		// The fill loads after the first frame.
		frame := render_loaded_and_acquire(t, &session)
		defer mln_runtime.acquired_frame_destroy(&frame)
		north := pixel_of(t, &frame, SIZE.width / 2, SIZE.height / 4)
		testing.expectf(t, north == BLUE, "%v: %v", backend, north)
		south := pixel_of(t, &frame, SIZE.width / 2, SIZE.height * 3 / 4)
		testing.expectf(t, south == RED, "%v: %v", backend, south)
	}
}
