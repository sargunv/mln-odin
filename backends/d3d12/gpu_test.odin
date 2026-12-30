#+build windows
#+test
package mln_backends_d3d12

import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import "vendor:directx/d3d12"

// Fails the test, saying `what`, when `err` isn't nil.
@(private)
expect_ok :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, what: string, loc := #caller_location) -> bool {
	if err == nil do return true
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_debug_format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// A backend on the machine's first D3D12 device. Destroy it with `d3d12_gpu_destroy`.
@(private, require_results)
test_gpu :: proc(t: ^testing.T, loc := #caller_location) -> (gpu: D3d12_Gpu, ok: bool) {
	device, err := device_make(nil)
	if !testing.expectf(t, err == nil, "a D3D12 device: %s", err.message, loc = loc) do return {}, false
	defer device_destroy(&device)
	gpu_err: mln_gfx.Gpu_Error
	gpu, gpu_err = d3d12_gpu_make(&device)
	return gpu, expect_ok(t, gpu_err, "the Gpu", loc)
}

// The bytes of each window of a uniform or storage buffer, in upload memory.
@(private = "file")
buffer_windows :: proc(gpu: ^D3d12_Gpu, buffer: mln_gfx.Buffer_Id) -> [WINDOWS][]u8 {
	entry := mln_gfx.slot_map_get(&gpu.buffers, buffer)
	windows, _ := &entry.windows.?
	bytes := buffer_memory_bytes(&entry.memory)
	found: [WINDOWS][]u8
	for &window, i in found {
		window = bytes[i * int(windows.stride):][:entry.size]
	}
	return found
}

// The memory of destroyed buffers goes back once the work before it has finished, and new
// buffers take it again.
@(test)
tests__gpu_test__destroyed_buffers_memory_is_reused :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu, ok := test_gpu(t)
	if !ok do return
	defer d3d12_gpu_destroy(&gpu)
	round :: proc(t: ^testing.T, gpu: ^D3d12_Gpu) -> int {
		buffers := make([dynamic]mln_gfx.Buffer_Id, context.temp_allocator)
		for usage in ([2]mln_gfx.Buffer_Usage{.Vertex, .Uniform}) {
			desc := mln_gfx.Buffer_Desc {
				label = "small",
				usage = usage,
				size  = 300,
			}
			for _ in 0 ..< 500 {
				buffer, err := mln_gfx.gpu_create_buffer(&gpu.gpu, &desc)
				if !expect_ok(t, err, "a buffer") do return 0
				append(&buffers, buffer)
			}
		}
		for buffer in buffers {
			expect_ok(t, mln_gfx.gpu_destroy(&gpu.gpu, buffer), "the destroy")
		}
		expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the flush")
		return memory_slab_pages(&gpu.memory)
	}
	first := round(t, &gpu)
	testing.expect(t, first > 0)
	testing.expect(t, round(t, &gpu) == first, "the second round takes the first's slabs")
}

@(private = "file")
render_target :: proc(
	t: ^testing.T,
	gpu: ^D3d12_Gpu,
	loc := #caller_location,
) -> (
	texture: mln_gfx.Texture_Id,
	ok: bool,
) {
	desc := mln_gfx.Texture_Desc {
		label = "target",
		size = {4, 4},
		format = .Rgba8_Unorm,
		usage = {render_target = true},
		sample_count = 1,
	}
	err: mln_gfx.Gpu_Error
	texture, err = mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	return texture, expect_ok(t, err, "a texture", loc)
}

// A uniform buffer in reused memory holds zeros in every window, so a write of zeros,
// which matches its contents, leaves zeros there.
@(test)
tests__gpu_test__a_uniform_buffer_in_reused_memory_starts_zeroed :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu, ok := test_gpu(t)
	if !ok do return
	defer d3d12_gpu_destroy(&gpu)
	desc := mln_gfx.Buffer_Desc {
		label = "uniform",
		usage = .Uniform,
		size  = 256,
	}
	first, first_err := mln_gfx.gpu_create_buffer(&gpu.gpu, &desc)
	if !expect_ok(t, first_err, "a buffer") do return
	bytes: [256]u8
	slice.fill(bytes[:], 0xAB)
	expect_ok(t, mln_gfx.gpu_write_buffer(&gpu.gpu, first, 0, bytes[:]), "the write")
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the flush")
	// A pass in the next batch brings its other window up to date.
	target := render_target(t, &gpu) or_else {}
	pass := mln_gfx.Pass_Desc {
		label = "pass",
		color = mln_gfx.Color_Attachment{texture = target, load = mln_gfx.Load_Op_Load{}},
	}
	expect_ok(t, mln_gfx.gpu_begin_pass(&gpu.gpu, &pass), "the pass")
	expect_ok(t, mln_gfx.gpu_end_pass(&gpu.gpu), "the pass's end")
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the flush")
	for window in buffer_windows(&gpu, first) {
		testing.expect(t, slice.equal(window, bytes[:]))
	}
	expect_ok(t, mln_gfx.gpu_destroy(&gpu.gpu, first), "the destroy")
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the flush")
	pages := memory_slab_pages(&gpu.memory)
	second, second_err := mln_gfx.gpu_create_buffer(&gpu.gpu, &desc)
	if !expect_ok(t, second_err, "a buffer") do return
	testing.expect(t, memory_slab_pages(&gpu.memory) == pages, "the second buffer takes the first's memory")
	bytes = {}
	expect_ok(t, mln_gfx.gpu_write_buffer(&gpu.gpu, second, 0, bytes[:]), "the write")
	for window in buffer_windows(&gpu, second) {
		testing.expect(t, slice.equal(window, bytes[:]))
	}
}

// Readbacks waiting at once each copy into memory that a texture copy can write to, from
// an offset of 512 bytes.
@(test)
tests__gpu_test__small_readbacks_waiting_at_once_read_their_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu, ok := test_gpu(t)
	if !ok do return
	defer d3d12_gpu_destroy(&gpu)
	desc := mln_gfx.Texture_Desc {
		label = "rows",
		size = {4, 4},
		format = .Rgba8_Unorm,
		usage = {sampled = true, copy_src = true},
		sample_count = 1,
	}
	texture, err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	if !expect_ok(t, err, "a texture") do return
	texels: [64]u8
	for &texel, i in texels {
		texel = u8(i)
	}
	write_err := mln_gfx.gpu_write_texture(&gpu.gpu, texture, mln_gfx.texture_region_whole(desc.size), texels[:])
	if !expect_ok(t, write_err, "the write") do return
	readbacks: [4]mln_gfx.Readback_Id
	for &readback, y in readbacks {
		row := mln_gfx.Texture_Region {
			y    = u32(y),
			size = {4, 1},
		}
		readback, err = mln_gfx.gpu_read_texture(&gpu.gpu, texture, row)
		if !expect_ok(t, err, "a readback") do return
	}
	for readback, y in readbacks {
		read, read_err := mln_gfx.gpu_take_readback(&gpu.gpu, readback, .Until_Done, context.temp_allocator)
		expect_ok(t, read_err, "the texels")
		row, waited := read.?
		testing.expect(t, waited, "waited for")
		testing.expectf(t, slice.equal(row[:], texels[y * 16:][:16]), "row %d", y)
	}
}

// A texture's wait holds back only the submit of a pass that draws into it: a pass into
// another texture runs at once, and the wait, once forgotten, holds back nothing.
@(test)
tests__gpu_test__a_textures_wait_holds_back_only_its_passes :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu, ok := test_gpu(t)
	if !ok do return
	defer d3d12_gpu_destroy(&gpu)
	held := render_target(t, &gpu) or_else {}
	free_ := render_target(t, &gpu) or_else {}
	host: ^d3d12.IFence
	code := device_device(&gpu.device)->CreateFence(0, {}, d3d12.IFence_UUID, (^rawptr)(&host))
	if !testing.expect(t, code >= 0, "a fence") do return
	defer com_release(&host)
	d3d12_gpu_wait_before_using(&gpu, held, host, 1)
	clear_target :: proc(t: ^testing.T, gpu: ^D3d12_Gpu, texture: mln_gfx.Texture_Id) {
		pass := mln_gfx.Pass_Desc {
			label = "clear",
			color = mln_gfx.Color_Attachment{texture = texture, load = mln_gfx.Rgba{1, 0, 0, 1}},
		}
		expect_ok(t, mln_gfx.gpu_begin_pass(&gpu.gpu, &pass), "the pass")
		expect_ok(t, mln_gfx.gpu_end_pass(&gpu.gpu), "the pass's end")
		expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .No), "the flush")
	}
	// Waits until the work submitted so far finishes: a pass held back for the host never
	// does.
	finish :: proc(t: ^testing.T, gpu: ^D3d12_Gpu) {
		fence, value := d3d12_gpu_last_submit(gpu)
		testing.expect(t, fence->SetEventOnCompletion(value, nil) >= 0)
	}
	// A pass into another texture, and one after the wait is forgotten, don't wait for the
	// host.
	clear_target(t, &gpu, free_)
	finish(t, &gpu)
	testing.expect(t, d3d12_gpu_forget_waits(&gpu, held))
	clear_target(t, &gpu, held)
	finish(t, &gpu)
	d3d12_gpu_wait_before_using(&gpu, held, host, 1)
	clear_target(t, &gpu, held)
	// The host never signals before this, so a pass held back for it is unfinished, however
	// fast the GPU runs; one that didn't wait shows once the GPU got to it.
	fence, value := d3d12_gpu_last_submit(&gpu)
	testing.expect(t, fence->GetCompletedValue() < value, "the pass didn't wait for the host")
	testing.expect(t, host->Signal(1) >= 0)
	finish(t, &gpu)
}

@(test)
tests__gpu_test__importing_a_depth_stencil_texture_without_deny_shader_resource_succeeds :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu, ok := test_gpu(t)
	if !ok do return
	defer d3d12_gpu_destroy(&gpu)
	desc := d3d12.RESOURCE_DESC {
		Dimension = .TEXTURE2D,
		Width = 8,
		Height = 8,
		DepthOrArraySize = 1,
		MipLevels = 1,
		Format = .D32_FLOAT_S8X24_UINT,
		SampleDesc = {Count = 1},
		Layout = .UNKNOWN,
		Flags = {.ALLOW_DEPTH_STENCIL},
	}
	heap := d3d12.HEAP_PROPERTIES {
		Type = .DEFAULT,
	}
	clear_value: d3d12.CLEAR_VALUE
	clear_value.Format = .D32_FLOAT_S8X24_UINT
	clear_value.DepthStencil.Depth = 1
	resource: ^d3d12.IResource
	code := device_device(&gpu.device)->CreateCommittedResource(
		&heap,
		{},
		&desc,
		{.DEPTH_WRITE},
		&clear_value,
		d3d12.IResource_UUID,
		(^rawptr)(&resource),
	)
	if !testing.expect(t, code >= 0, "create depth-stencil texture") do return
	defer com_release(&resource)
	id, err := d3d12_gpu_import_texture(&gpu, resource, {.DEPTH_WRITE})
	if !expect_ok(t, err, "import typed depth-stencil texture without DENY_SHADER_RESOURCE") do return
	expect_ok(t, mln_gfx.gpu_destroy(&gpu.gpu, id), "destroy imported texture")
}
