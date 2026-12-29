#+test
package mln_backends_vulkan

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(test)
port__an_allocated_image_lives_until_its_last_frame_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	image, err := allocated_image_make(&device, {64, 32})
	if !testing.expect_value(t, err, nil) do return
	// The image holds the device.
	device_destroy(&device)
	testing.expect_value(t, image.size, mln_gfx.Size{64, 32})
	testing.expect(t, allocated_image_image(&image) != 0)
	testing.expect(t, allocated_image_view(&image) != 0)
	testing.expect(t, allocated_image_export(&image) == nil)

	clone := allocated_image_clone(&image)
	testing.expect_value(t, allocated_image_image(&clone), allocated_image_image(&image))
	run_commands(
		t,
		allocated_image_device(&image),
		&image,
		proc(vulkan: ^Vulkan_Device, commands: vk.CommandBuffer, image: ^Allocated_Image) {
			transition_image(
				vulkan,
				commands,
				allocated_image_image(image),
				{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
				{
					old_layout = ALLOCATED_IMAGE_INITIAL_LAYOUT,
					new_layout = .GENERAL,
					dst_access = {.TRANSFER_READ},
					src_stage = {.TOP_OF_PIPE},
					dst_stage = {.TRANSFER},
				},
			)
		},
	)
	frame := allocated_image_as_frame(&image, .GENERAL)
	allocated_image_destroy(&image)
	allocated_image_destroy(&clone)
	source := mln_gfx.gpu_image_downcast(frame, Vulkan_Image)
	if testing.expect(t, source != nil) {
		testing.expect_value(t, source.size, mln_gfx.Size{64, 32})
		testing.expect_value(t, source.layout, vk.ImageLayout.GENERAL)
		testing.expect_value(t, source.owner, Image_Owner.Graphics_Queue)
		testing.expect(t, source.ready == nil)
	}
	support.arc_release(frame)
	expect_no_validation_messages(t)
}

@(test)
port__an_allocated_image_the_device_cant_make_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	refused :: proc(
		t: ^testing.T,
		device: ^Device,
		size: mln_gfx.Size,
		export: Maybe(Vulkan_Export),
		kind: mln_gfx.Error_Kind,
		loc := #caller_location,
	) {
		image, err := allocated_image_make(device, size, export)
		if err == nil {
			allocated_image_destroy(&image)
		}
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, err.kind, kind, loc)
		}
	}
	too_wide := device.shared.properties.limits.maxImageDimension2D + 1
	refused(t, &device, {0, 16}, nil, .Invalid_Argument)
	refused(t, &device, {16, 0}, nil, .Invalid_Argument)
	refused(t, &device, {too_wide, 16}, nil, .Invalid_Argument)
	refused(t, &device, {16, too_wide}, nil, .Invalid_Argument)
	kinds := device_export_kinds(&device)
	if .Opaque_Fd not_in kinds {
		refused(t, &device, {16, 16}, Vulkan_Export(Vulkan_Export_Opaque_Fd{}), .Unsupported)
	}
	if .Dma_Buf not_in kinds {
		formats := []mln_gfx.Dma_Buf_Format{{mln_gfx.DRM_FORMAT_ABGR8888, 0}}
		refused(t, &device, {16, 16}, Vulkan_Export(Vulkan_Export_Dma_Buf(formats)), .Unsupported)
	}
}
