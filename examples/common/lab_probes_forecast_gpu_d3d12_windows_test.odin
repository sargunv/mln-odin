#+build windows
#+test
#+private file
package mln_examples_common

// Tests of lab_probes_forecast_gpu_d3d12_windows.odin.

import "core:slice"
import "core:testing"
import mln_d3d12 "mln:backends/d3d12"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "vendor:directx/d3d12"

// The painter draws every cell, takes another texture while a frame of the last
// one lives, and the first again once its frames are gone; it draws nothing while
// frames use all that it may have, and frames outlive it.
@(test)
port__lab__probes__forecast__gpu__d3d12__painter_reuses_the_textures_of_dropped_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_err := mln_d3d12.device_make(nil)
	if !testing.expectf(t, device_err == nil, "a D3D12 device: %s", device_err.message) do return
	defer mln_d3d12.device_destroy(&device)
	painter, painter_ok := d3d12_painter_make(&device)
	if !testing.expect(t, painter_ok) do return
	testing.expect(t, d3d12_painter_matches(&painter, &device))

	frames := make([dynamic]^mln_gfx.Gpu_Image, context.temp_allocator)
	for i in 0 ..< 8 {
		frame, ok := d3d12_painter_render(&painter, f32(i) * 0.5)
		if !testing.expect(t, ok) do return
		append(&frames, frame)
	}
	testing.expect_value(t, len(painter.slots), 8)
	_, too_many := d3d12_painter_render(&painter, 4.0)
	testing.expect(t, !too_many)

	at_0 := sheet_pixels(t, &device, painter.slots[0].resource)
	at_half := sheet_pixels(t, &device, painter.slots[1].resource)
	for cell in 0 ..= PATTERN_CELL {
		testing.expectf(t, cell_opaque_pixels(at_0, cell) > 0, "cell %d is empty", cell)
	}
	testing.expect_value(t, cell_opaque_pixels(at_0, PATTERN_CELL), int(GPU_SIDE * GPU_SIDE))
	testing.expect_value(t, cell_opaque_pixels(at_0, PATTERN_CELL + 1), 0)
	testing.expect(t, !slice.equal(at_0, at_half))

	support.arc_release(frames[0])
	again, again_ok := d3d12_painter_render(&painter, 4.5)
	testing.expect(t, again_ok)
	frames[0] = again
	testing.expect_value(t, len(painter.slots), 8)
	testing.expect(t, mln_gfx.weak_gpu_image_is_live(&painter.slots[0].frame))

	d3d12_painter_destroy(&painter)
	for frame in frames {
		support.arc_release(frame)
	}
}

// The RGBA8 bytes of a sheet in `COPY_SOURCE`, in temp memory, once the GPU has
// drawn it. Its rows of 2560 bytes have the pitch that Direct3D asks for.
sheet_pixels :: proc(
	t: ^testing.T,
	device: ^mln_d3d12.Device,
	texture: ^d3d12.IResource,
	loc := #caller_location,
) -> []u8 {
	ROW :: int(SHEET_WIDTH) * 4
	SIZE :: ROW * int(SHEET_HEIGHT)
	#assert(ROW % d3d12.TEXTURE_DATA_PITCH_ALIGNMENT == 0)
	raw, queue := mln_d3d12.device_device(device), mln_d3d12.device_queue(device)
	expect :: proc(t: ^testing.T, code: d3d12.HRESULT, what: string, loc := #caller_location) {
		if code < 0 do testing.fail_now(t, what, loc)
	}

	heap := d3d12.HEAP_PROPERTIES {
		Type = .READBACK,
	}
	desc := d3d12.RESOURCE_DESC {
		Dimension = .BUFFER,
		Width = u64(SIZE),
		Height = 1,
		DepthOrArraySize = 1,
		MipLevels = 1,
		SampleDesc = {Count = 1},
		Layout = .ROW_MAJOR,
	}
	buffer: ^d3d12.IResource
	expect(
		t,
		raw->CreateCommittedResource(&heap, {}, &desc, {.COPY_DEST}, nil, d3d12.IResource_UUID, (^rawptr)(&buffer)),
		"a readback buffer",
		loc,
	)
	defer buffer->Release()
	allocator: ^d3d12.ICommandAllocator
	expect(
		t,
		raw->CreateCommandAllocator(.DIRECT, d3d12.ICommandAllocator_UUID, (^rawptr)(&allocator)),
		"a command allocator",
		loc,
	)
	defer allocator->Release()
	list: ^d3d12.IGraphicsCommandList
	expect(
		t,
		raw->CreateCommandList(0, .DIRECT, allocator, nil, d3d12.IGraphicsCommandList_UUID, (^rawptr)(&list)),
		"a command list",
		loc,
	)
	defer list->Release()
	from := d3d12.TEXTURE_COPY_LOCATION {
		pResource = texture,
		Type      = .SUBRESOURCE_INDEX,
	}
	to := d3d12.TEXTURE_COPY_LOCATION {
		pResource = buffer,
		Type      = .PLACED_FOOTPRINT,
	}
	to.PlacedFootprint.Footprint = {.R8G8B8A8_UNORM, SHEET_WIDTH, SHEET_HEIGHT, 1, u32(ROW)}
	list->CopyTextureRegion(&to, 0, 0, 0, &from, nil)
	expect(t, list->Close(), "the copy", loc)
	lists := [1]^d3d12.ICommandList{list}
	queue->ExecuteCommandLists(1, &lists[0])

	fence: ^d3d12.IFence
	expect(t, raw->CreateFence(0, {}, d3d12.IFence_UUID, (^rawptr)(&fence)), "a fence", loc)
	defer fence->Release()
	expect(t, queue->Signal(fence, 1), "a signal", loc)
	expect(t, fence->SetEventOnCompletion(1, nil), "the wait", loc)

	mapped: rawptr
	expect(t, buffer->Map(0, nil, &mapped), "the buffer's memory", loc)
	pixels := slice.clone(([^]u8)(mapped)[:SIZE], context.temp_allocator)
	buffer->Unmap(0, nil)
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
