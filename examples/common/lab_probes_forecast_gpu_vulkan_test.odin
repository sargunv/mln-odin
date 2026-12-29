#+build !js
#+test
#+private file
package mln_examples_common

// Tests of lab_probes_forecast_gpu_vulkan.odin, and the Vulkan device of the
// package's tests.

import "core:sync"
import "core:testing"
import mln_vulkan "mln:backends/vulkan"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

set_up: sync.Once

// The default Vulkan device, whose validation layer's messages are collected; `ok` is
// false on a machine without one, where the test ends early. Free it with
// `mln_vulkan.device_destroy`.
@(private = "package", require_results)
vulkan_test_device :: proc(t: ^testing.T, loc := #caller_location) -> (device: mln_vulkan.Device, ok: bool) {
	sync.once_do(&set_up, proc() {
		mln_vulkan.testing_collect_validation_messages()
		testkit.vulkan_environment(mln_vulkan.testing_make_instance)
	})
	made, err := mln_vulkan.device_make(nil)
	if err != nil {
		return {}, testkit.require_vulkan(t, err.kind == .Unsupported, err.message, loc)
	}
	return made, true
}

@(private = "package")
expect_no_validation_messages :: proc(t: ^testing.T, loc := #caller_location) {
	for message in mln_vulkan.testing_validation_messages() {
		testing.expect(t, false, message, loc = loc)
	}
}

// The painter takes another image while a frame of the last one lives, and the
// first again once its frames are gone; it draws nothing while frames use all that
// it may have, and frames outlive it.
@(test)
port__lab__probes__forecast__gpu__vulkan__painter_reuses_the_images_of_dropped_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := vulkan_test_device(t)
	if !has_device do return
	defer {
		mln_vulkan.device_destroy(&device)
		expect_no_validation_messages(t)
	}
	painter, painter_ok := vulkan_painter_make(&device)
	if !testing.expect(t, painter_ok) do return
	testing.expect(t, vulkan_painter_matches(&painter, &device))

	frames := make([dynamic]^mln_gfx.Gpu_Image, context.temp_allocator)
	for i in 0 ..< 8 {
		frame, ok := vulkan_painter_render(&painter, f32(i) * 0.5)
		if !testing.expect(t, ok) do return
		append(&frames, frame)
	}
	testing.expect_value(t, len(painter.slots), 8)
	_, too_many := vulkan_painter_render(&painter, 4.0)
	testing.expect(t, !too_many)

	support.arc_release(frames[0])
	again, again_ok := vulkan_painter_render(&painter, 4.5)
	testing.expect(t, again_ok)
	frames[0] = again
	testing.expect_value(t, len(painter.slots), 8)
	testing.expect(t, mln_gfx.weak_gpu_image_is_live(&painter.slots[0].frame))

	vulkan_painter_destroy(&painter)
	for frame in frames {
		support.arc_release(frame)
	}
}
