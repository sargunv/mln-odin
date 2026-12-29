#+test
#+private file
package mln_examples_desktop

import "core:sync"
import "core:testing"

import mln_vulkan "mln:backends/vulkan"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(rodata)
headless_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, vk.EXT_HEADLESS_SURFACE_EXTENSION_NAME}

set_up: sync.Once

// What `frame` draws. Borrowed: valid for the test.
Drawn :: struct {
	backend: ^mln_vulkan.Renderer_Backend,
	target:  ^mln_vulkan.Surface_Target,
}

// The next frame of `target`: `OVERLAY_BACKGROUND`, with the overlay over it. In temp
// memory.
frame :: proc(
	t: ^testing.T,
	backend: ^mln_vulkan.Renderer_Backend,
	target: ^mln_vulkan.Surface_Target,
	loc := #caller_location,
) -> (
	pixels: mln_gfx.Frame_Pixels,
) {
	gpu := &backend.gpu.gpu
	mln_vulkan.surface_target_request_readback(target)
	image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
	if !testing.expect(t, begun, "a frame", loc = loc) do return
	desc := mln_gfx.Pass_Desc {
		label = "background",
		color = mln_gfx.Color_Attachment{texture = image.color, load = OVERLAY_CLEAR},
	}
	if depth_stencil, has_depth := image.depth_stencil.?; has_depth {
		desc.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard)
	}
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_begin_pass(gpu, &desc)), nil, loc)
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_end_pass(gpu)), nil, loc)
	_, err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
	testing.expect_value(t, err, nil, loc)
	read: bool
	pixels, read = mln_vulkan.surface_target_take_readback(target, &backend.gpu, context.temp_allocator)
	testing.expect(t, read, "the frame is read back", loc = loc)
	return
}

@(test)
port__vulkan_overlay__the_controls_are_blended_over_the_frame_in_their_clip :: proc(t: ^testing.T) {
	testkit.begin(t)
	sync.once_do(&set_up, proc() {
		mln_gfx.set_directory(nil)
		mln_vulkan.testing_collect_validation_messages()
		testkit.vulkan_environment(mln_vulkan.testing_make_instance)
	})
	device, device_err := mln_vulkan.device_make(nil)
	if device_err != nil {
		if !testkit.require_vulkan(t, device_err.kind == .Unsupported, device_err.message) do return
	}
	defer {
		mln_vulkan.device_destroy(&device)
		for message in mln_vulkan.testing_validation_messages() {
			testing.expect(t, false, message)
		}
	}
	if !testkit.require_service(t, mln_vulkan.testing_presents_headless(&device), "VK_EXT_headless_surface") do return
	backend, backend_err := mln_vulkan.renderer_backend_presenting(&device)
	if !testing.expect_value(t, backend_err, nil) do return
	defer mln_vulkan.renderer_backend_destroy(&backend)
	provider := mln_vulkan.TESTING_Surface_Provider {
		instance_extensions = headless_extensions[:],
		create_surface = {
			call = proc(_env: rawptr, device: ^mln_vulkan.Device) -> (surface: vk.SurfaceKHR, err: mln_gfx.Error) {
				return mln_vulkan.testing_headless_surface(device)
			},
		},
	}
	target, target_err := mln_vulkan.testing_surface_target_from_provider(
		&backend,
		provider,
		{OVERLAY_SIZE, OVERLAY_SIZE},
		false,
	)
	if !testing.expect_value(t, target_err, nil) do return
	defer {
		mln_gfx.frame_target_tear_down(&target.frame_target, &backend.gpu.gpu)
		mln_vulkan.surface_target_destroy(&target)
	}

	paint := paint_create()
	defer support.arc_release(paint)
	mln_vulkan.surface_target_set_overlay(&target, &backend.gpu, vulkan_overlay(support.arc_clone(paint)))

	drawn := Drawn{&backend, &target}
	overlay_expect_frames(t, paint, {
		call = proc(env: rawptr, t: ^testing.T, loc := #caller_location) -> mln_gfx.Frame_Pixels {
			drawn := (^Drawn)(env)
			return frame(t, drawn.backend, drawn.target, loc)
		},
		env = &drawn,
	})
}
