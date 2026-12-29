#+build windows
#+test
#+private file
package mln_backends_d3d12

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

GENERIC_ALL :: u32(0x1000_0000)

// A video frame of a new shared texture on the device of `gpu`. Release it with
// `support.arc_release`.
shared_frame :: proc(
	t: ^testing.T,
	gpu: ^D3d12_Gpu,
	format: dxgi.FORMAT,
	layout: mln_gfx.Plane_Layout,
	size: mln_gfx.Size,
	array_size: u16 = 1,
	loc := #caller_location,
) -> ^mln_gfx.Gpu_Image {
	device := device_device(&gpu.device)
	heap := d3d12.HEAP_PROPERTIES {
		Type = .DEFAULT,
	}
	desc := d3d12.RESOURCE_DESC {
		Dimension = .TEXTURE2D,
		Width = u64(size.width),
		Height = size.height,
		DepthOrArraySize = array_size,
		MipLevels = 1,
		Format = format,
		SampleDesc = {Count = 1},
	}
	resource: ^d3d12.IResource
	created := device->CreateCommittedResource(
		&heap,
		{.SHARED},
		&desc,
		d3d12.RESOURCE_STATE_COMMON,
		nil,
		d3d12.IResource_UUID,
		(^rawptr)(&resource),
	)
	testing.expect(t, created >= 0, "shared texture", loc = loc)
	defer com_release(&resource)
	handle: d3d12.HANDLE
	shared := device->CreateSharedHandle(resource, nil, GENERIC_ALL, nil, &handle)
	testing.expect(t, shared >= 0, "shared handle", loc = loc)
	frame := mln_gfx.Gpu_Frame(
		mln_gfx.Gpu_Frame_Dxgi_Shared_Handle {
			handle = mln_gfx.Shared_Handle(uintptr(handle)),
			layout = layout,
			color = mln_gfx.YUV_COLOR_DEFAULT,
		},
	)
	return mln_gfx.gpu_image_create(frame, mln_gfx.gpu_frame_destroy)
}

@(test)
gpu__video__tests__a_frame_must_allow_shader_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	desc := d3d12.RESOURCE_DESC {
		Dimension = .TEXTURE2D,
		DepthOrArraySize = 1,
		Format = .B8G8R8A8_UNORM,
		SampleDesc = {Count = 1},
	}
	_, readable := frame_planes(.Rgba, &desc, {8, 8})
	testing.expect(t, readable)
	desc.Flags = {.DENY_SHADER_RESOURCE}
	_, readable = frame_planes(.Rgba, &desc, {8, 8})
	testing.expect(t, !readable)
}

@(test)
gpu__video__tests__rejects_writes_to_imported_video_planes :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu, ok := test_gpu(t)
	if !ok do return
	defer d3d12_gpu_destroy(&gpu)
	frame := shared_frame(t, &gpu, .R8G8B8A8_UNORM, .Rgba, {8, 8})
	defer support.arc_release(frame)
	imported, err := mln_gfx.gpu_import_sampled_planes(&gpu.gpu, frame, context.allocator)
	if !expect_ok(t, err, "imported planes") do return
	defer mln_gfx.imported_planes_destroy(&imported)
	region := mln_gfx.Texture_Region {
		size = {1, 1},
	}
	write := mln_gfx.gpu_write_texture(&gpu.gpu, imported.planes[0], region, {0, 0, 0, 255})
	_, invalid := write.(mln_gfx.Gpu_Error_Invalid)
	testing.expectf(t, invalid, "expected Invalid on write_texture, got %v", write)
	for plane in imported.planes {
		expect_ok(t, mln_gfx.gpu_destroy(&gpu.gpu, plane), "destroy plane")
	}
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "flush")
}

@(test)
gpu__video__tests__imported_planes_hold_owner_until_gpu_finishes :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu, ok := test_gpu(t)
	if !ok do return
	defer d3d12_gpu_destroy(&gpu)
	released := false
	lease := support.arc_erased_create(support.erased_make(&released, proc(released: ^^bool) {released^^ = true}))
	image := mln_gfx.gpu_image_with_owner(shared_frame(t, &gpu, .B8G8R8A8_UNORM, .Rgba, {4, 4}), lease)
	imported, err := mln_gfx.gpu_import_sampled_planes(&gpu.gpu, image, context.allocator)
	support.arc_release(image)
	if !expect_ok(t, err, "imported") do return
	defer mln_gfx.imported_planes_destroy(&imported)
	testing.expect(t, !released, "plane holds the lease")
	for plane in imported.planes {
		expect_ok(t, mln_gfx.gpu_destroy(&gpu.gpu, plane), "destroy plane")
	}
	testing.expect(t, !released, "garbage waits for flush")
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "flush")
	testing.expect(t, released, "GPU finished and released lease")
}

@(test)
gpu__video__tests__unsupported_formats_mismatched_layouts_and_texture_arrays_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu, ok := test_gpu(t)
	if !ok do return
	defer d3d12_gpu_destroy(&gpu)
	Case :: struct {
		format:     dxgi.FORMAT,
		layout:     mln_gfx.Plane_Layout,
		array_size: u16,
	}
	cases := [?]Case{{.R16G16B16A16_FLOAT, .Rgba, 1}, {.B8G8R8A8_UNORM, .Nv12, 1}, {.B8G8R8A8_UNORM, .Rgba, 2}}
	for each in cases {
		frame := shared_frame(t, &gpu, each.format, each.layout, {4, 4}, each.array_size)
		defer support.arc_release(frame)
		_, err := mln_gfx.gpu_import_sampled_planes(&gpu.gpu, frame, context.allocator)
		_, unsupported := err.(mln_gfx.Gpu_Error_Unsupported)
		testing.expectf(t, unsupported, "%v: %v", each, err)
	}
}
