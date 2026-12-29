#+test
package mln_backends_vulkan

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(test)
port__a_device_exports_in_the_kinds_that_it_says :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	kinds := device_export_kinds(&device)
	features := device.shared.features
	testing.expect(t, .External_Memory_Fd in features || .Opaque_Fd not_in kinds)
	testing.expect(t, .External_Memory_Win32 in features || .Dxgi_Shared_Handle not_in kinds)
	testing.expect(t, .Dma_Buf in features || .Dma_Buf not_in kinds)
	testing.expect(t, device_depth_export_kinds(&device) <= kinds)
}

@(test)
port__an_opaque_image_is_exported_with_its_memorys_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	if .Opaque_Fd in device_export_kinds(&device) {
		image, err := allocated_image_make(&device, {64, 32}, Vulkan_Export(Vulkan_Export_Opaque_Fd{}))
		if !testing.expect_value(t, err, nil) do return
		defer allocated_image_destroy(&image)
		opaque, is_opaque := allocated_image_export(&image).(mln_gfx.Exported_Image_Opaque_Fd)
		if testing.expect(t, is_opaque) {
			testing.expect(t, opaque.fd != nil)
			testing.expect(t, opaque.allocation_size >= 64 * 32 * 4)
			testing.expect_value(t, opaque.format, u32(vk.Format.R8G8B8A8_UNORM))
		}
		frame := allocated_image_as_frame(&image, .GENERAL)
		defer support.arc_release(frame)
		testing.expect_value(t, mln_gfx.gpu_image_downcast(frame, Vulkan_Image).owner, Image_Owner.External)
	}
	if .Opaque_Fd in device_depth_export_kinds(&device) {
		format, found := depth_format(&device, true)
		testing.expect(t, found)
		memory, err := depth_memory_make(&device, {64, 32}, format, true)
		if !testing.expect_value(t, err, nil) do return
		defer depth_memory_destroy(&memory)
		export, exported := memory.export.?
		testing.expect(t, exported)
		_, is_opaque := export.(mln_gfx.Exported_Image_Opaque_Fd)
		testing.expect(t, is_opaque)
	}
}

@(test)
port__a_dma_buf_has_one_of_the_formats_asked_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	if .Dma_Buf not_in device_export_kinds(&device) do return
	linear := mln_gfx.Dma_Buf_Format{mln_gfx.DRM_FORMAT_ABGR8888, mln_gfx.DRM_FORMAT_MOD_LINEAR}
	export := Vulkan_Export(Vulkan_Export_Dma_Buf([]mln_gfx.Dma_Buf_Format{linear}))
	image, err := allocated_image_make(&device, {64, 32}, export)
	if !testing.expect_value(t, err, nil) do return
	defer allocated_image_destroy(&image)
	dma_buf, is_dma_buf := allocated_image_export(&image).(mln_gfx.Exported_Image_Dma_Buf)
	if testing.expect(t, is_dma_buf) {
		testing.expect_value(t, dma_buf.fourcc, linear.fourcc)
		testing.expect_value(t, dma_buf.modifier, linear.modifier)
		if testing.expect_value(t, len(dma_buf.planes), 1) {
			testing.expect(t, dma_buf.planes[0].stride >= 64 * 4)
		}
	}
	frame := allocated_image_as_frame(&image, .GENERAL)
	defer support.arc_release(frame)
	releases := .Foreign_Queue_Family in device.shared.features
	owner := mln_gfx.gpu_image_downcast(frame, Vulkan_Image).owner
	testing.expect_value(t, owner, Image_Owner.Foreign if releases else Image_Owner.External)

	// An allocated image is RGBA.
	other := []mln_gfx.Dma_Buf_Format{{mln_gfx.DRM_FORMAT_ARGB8888, mln_gfx.DRM_FORMAT_MOD_LINEAR}}
	_, other_err := allocated_image_make(&device, {64, 32}, Vulkan_Export(Vulkan_Export_Dma_Buf(other)))
	if testing.expect(t, other_err != nil) {
		testing.expect_value(t, other_err.kind, mln_gfx.Error_Kind.Unsupported)
	}
}

@(test)
port__a_depth_image_is_sampled_where_the_gpu_can :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	format, found := depth_format(&device, false)
	if !found do return
	memory, err := depth_memory_make(&device, {64, 32}, format, false)
	if !testing.expect_value(t, err, nil) do return
	defer depth_memory_destroy(&memory)
	testing.expect(t, memory.image != 0 && memory.view != 0 && memory.memory != 0)
	testing.expect(t, memory.export == nil)
}

@(test)
port__an_image_goes_to_the_gpus_memory_and_a_linear_one_to_mappable_memory :: proc(t: ^testing.T) {
	testkit.begin(t)
	types: vk.PhysicalDeviceMemoryProperties
	types.memoryTypeCount = 3
	types.memoryTypes[0].propertyFlags = {.HOST_VISIBLE, .HOST_COHERENT}
	types.memoryTypes[1].propertyFlags = {.DEVICE_LOCAL, .HOST_VISIBLE, .HOST_COHERENT}
	types.memoryTypes[2].propertyFlags = {.DEVICE_LOCAL}
	Case :: struct {
		bits:   u32,
		linear: bool,
		index:  u32,
		ok:     bool,
	}
	cases := [?]Case {
		{0b111, false, 1, true},
		{0b101, false, 2, true},
		{0b001, false, 0, true},
		{0b111, true, 1, true},
		{0b101, true, 0, true},
		{0b100, true, 2, true},
		{0b000, false, 0, false},
		{0b000, true, 0, false},
	}
	for c in cases {
		index, ok := memory_type(c.bits, types, c.linear)
		testing.expect_value(t, ok, c.ok)
		testing.expect_value(t, index, c.index)
	}
}
