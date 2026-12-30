#+build darwin
#+test
#+private file
package mln_backends_metal

// The tests that name mln_builtins (the conformance checks, the shader
// tables of every program, foreign ids, custom layers and imported
// textures) run in tests/unit.

import "base:intrinsics"
import "base:runtime"
import "core:container/queue"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import "core:thread"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/darwin"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"

// The default device. Not `ok` ends the test, which passes only where the
// machine has no Metal device; any other error fails it. Returns memory from
// `allocator`; free with `device_destroy`.
@(require_results)
test_device :: proc(
	t: ^testing.T,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	device: Device,
	ok: bool,
) {
	err: mln_gfx.Error
	device, err = device_make(nil, allocator)
	if !testkit.require_metal(t, err == nil || err.message != "No Metal device", loc = loc) do return {}, false
	if err != nil {
		testing.expectf(t, false, "Metal device: %s", err.message, loc = loc)
		return {}, false
	}
	return device, true
}

// A 4x4 render target.
target_desc :: proc(usage: mln_gfx.Texture_Usage) -> mln_gfx.Texture_Desc {
	return mln_gfx.Texture_Desc {
		label = "target",
		size = mln_gfx.Size{width = 4, height = 4},
		format = .Rgba8_Unorm,
		usage = usage,
		mipmapped = false,
		sample_count = 1,
	}
}

// A pass that clears `target` to opaque black.
clear_pass :: proc(target: mln_gfx.Texture_Id) -> mln_gfx.Pass_Desc {
	return mln_gfx.Pass_Desc {
		label = "clear",
		color = mln_gfx.Color_Attachment{texture = target, load = {0.0, 0.0, 0.0, 1.0}},
		depth_stencil = nil,
	}
}

// In temp memory.
error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	return fmt.tprintf("%v", err)
}

// What a flush uses stays, though destroyed, until its command buffers
// finish.
@(test)
gpu__tests__a_destroyed_buffer_stays_for_the_flushes_before :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	desc := mln_gfx.Buffer_Desc {
		label = "test",
		usage = .Vertex,
		size  = 4,
	}
	buffer, err := mln_gfx.gpu_create_buffer(g, &desc)
	if !testing.expect(t, err == nil) do return
	data := [4]u8{1, 2, 3, 4}
	if !testing.expect(t, mln_gfx.gpu_write_buffer(g, buffer, 0, data[:]) == nil) do return
	target_desc_ := target_desc({render_target = true})
	target: mln_gfx.Texture_Id
	target, err = mln_gfx.gpu_create_texture(g, &target_desc_)
	if !testing.expect(t, err == nil) do return
	pass := clear_pass(target)
	texel := mln_gfx.Texture_Region {
		x = 0,
		y = 0,
		size = mln_gfx.Size{width = 1, height = 1},
	}
	zeros: [4]u8
	_, invalid := mln_gfx.gpu_write_texture(g, target, texel, zeros[:]).(mln_gfx.Gpu_Error_Invalid)
	testing.expect(t, invalid, "the target isn't sampled")
	if !testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_end_pass(g) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_destroy(g, buffer) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_destroy(g, target) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return
	testing.expect(t, queue.len(gpu.in_flight) == 0)
}

// A barrier of the test and the handler that it holds up.
Gate :: struct {
	barrier: sync.Barrier,
}

// A command buffer finishes once its completed handlers run, not once its
// status says so: Metal reports it completed before running them, and its
// API validation counts its references to what it uses until then.
@(test)
gpu__tests__a_flush_finishes_once_its_completed_handlers_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	// Holds up the completed handlers of the next flush's command buffer,
	// after it reports that it completed, with a handler of Metal's own
	// command buffer under API validation's wrappers, which runs before
	// theirs. The handler meets the test at `gate` as it starts, and waits
	// there again until the test has looked.
	gate: Gate
	sync.barrier_init(&gate.barrier, 2)
	gpu.before_commit = Before_Commit {
		call = proc(env: rawptr, command_buffer: ^MTL.CommandBuffer) {
			gate := (^Gate)(env)
			inner := command_buffer
			for (^NS.Object)(inner)->respondsToSelector(intrinsics.objc_find_selector("baseObject")) {
				// API validation's wrappers wrap a command buffer.
				inner = darwin.command_buffer_base_object(inner)
			}
			hold := intrinsics.objc_block(gate, proc "c" (_: ^MTL.CommandBuffer, gate: ^Gate) {
				sync.barrier_wait(&gate.barrier)
				sync.barrier_wait(&gate.barrier)
			})
			// The block is valid, and Metal copies it.
			inner->addCompletedHandler(hold)
		},
		env = &gate,
	}
	desc := mln_gfx.Buffer_Desc {
		label = "test",
		usage = .Vertex,
		size  = 1008,
	}
	buffer, err := mln_gfx.gpu_create_buffer(g, &desc)
	if !testing.expect(t, err == nil) do return
	data: [1008]u8
	slice.fill(data[:], 1)
	if !testing.expect(t, mln_gfx.gpu_write_buffer(g, buffer, 0, data[:]) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil) do return
	gpu.before_commit = {}
	sync.barrier_wait(&gate.barrier)
	metal_gpu_retire(&gpu)
	testing.expect(t, queue.len(gpu.in_flight) != 0, "finished before the completed handlers")
	sync.barrier_wait(&gate.barrier)
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return
	testing.expect(t, queue.len(gpu.in_flight) == 0)
}

// A flush signals an event once its commands are done, and a pass that
// draws into a texture waits for the event's value.
@(test)
gpu__tests__flushes_wait_for_and_signal_events :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	shared := device.device->newSharedEvent()
	if !testing.expect(t, shared != nil, "a shared event") do return
	defer shared->release()
	event := (^MTL.Event)(shared)
	metal_gpu_signal_after_next_submit(&gpu, event, 1)
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return
	testing.expect_value(t, shared->signaledValue(), 1)
	desc := target_desc({render_target = true})
	target, err := mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, err == nil) do return
	pass := clear_pass(target)
	if !testing.expect(t, metal_gpu_wait_before_using(&gpu, target, event, 1) == nil) do return
	metal_gpu_signal_after_next_submit(&gpu, event, 2)
	if !testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_end_pass(g) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return
	testing.expect_value(t, shared->signaledValue(), 2)
}

// A completion that failed with `message`.
faulted :: proc(message: string) -> ^Completion {
	fault := support.arc_create(Completion{}, completion_destroy, support.process_allocator())
	completion_set(fault, message)
	return fault
}

@(test)
gpu__tests__a_faulted_command_buffer_fails_flush_and_readback :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	gpu.submitted += 1
	queue.push_back(&gpu.in_flight, Metal_Gpu_In_Flight{gpu.submitted, faulted("GPU page fault")})
	error := mln_gfx.gpu_flush(g, .No)
	if !testing.expect(t, error != nil, "a faulted command buffer fails flush") do return
	testing.expectf(t, strings.contains(error_text(error), "GPU page fault"), "%s", error_text(error))
	testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil, "drained after reporting once")

	desc := target_desc({render_target = true, copy_src = true})
	target, err := mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, err == nil) do return
	gpu.submitted += 1
	queue.push_back(&gpu.in_flight, Metal_Gpu_In_Flight{gpu.submitted, faulted("readback fault")})
	readback, read_err := mln_gfx.gpu_read_texture(
		g,
		target,
		mln_gfx.texture_region_whole(mln_gfx.Size{width = 4, height = 4}),
	)
	if !testing.expect(t, read_err == nil) do return
	texels, take_err := mln_gfx.gpu_take_readback(g, readback, .Until_Done)
	if read, ok := texels.?; ok {
		delete(read)
	}
	if !testing.expect(t, take_err != nil, "a faulted command buffer fails readback") do return
	testing.expectf(t, strings.contains(error_text(take_err), "readback fault"), "%s", error_text(take_err))
	again, again_err := mln_gfx.gpu_take_readback(g, readback, .No)
	if read, ok := again.?; ok {
		delete(read)
	}
	unknown, ok := again_err.(mln_gfx.Gpu_Error_Unknown_Id)
	testing.expect(t, ok && string(unknown) == "readback")
}

@(test)
gpu__tests__small_buffers_share_pages_and_zero_reused_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu

	shared := make([dynamic]mln_gfx.Buffer_Id, context.temp_allocator)
	for i in 0 ..< 64 {
		usage: mln_gfx.Buffer_Usage = i % 2 == 0 ? .Uniform : .Storage
		desc := mln_gfx.Buffer_Desc {
			label = "shared",
			usage = usage,
			size  = 64,
		}
		id, err := mln_gfx.gpu_create_buffer(g, &desc)
		if !testing.expect(t, err == nil) do return
		entry, require_err := mln_gfx.slot_map_require(&gpu.buffers, id)
		if !testing.expect(t, require_err == nil) do return
		testing.expect_value(t, entry.offset % int(BUFFER_OFFSET_ALIGNMENT), 0)
		append(&shared, id)
	}
	testing.expect_value(t, mln_gfx.pages_page_count(&gpu.shared_pages), 1)

	private := make([dynamic]mln_gfx.Buffer_Id, context.temp_allocator)
	for i in 0 ..< 64 {
		usage: mln_gfx.Buffer_Usage = i % 2 == 0 ? .Vertex : .Index
		desc := mln_gfx.Buffer_Desc {
			label = "private",
			usage = usage,
			size  = 64,
		}
		id, err := mln_gfx.gpu_create_buffer(g, &desc)
		if !testing.expect(t, err == nil) do return
		entry, require_err := mln_gfx.slot_map_require(&gpu.buffers, id)
		if !testing.expect(t, require_err == nil) do return
		if usage == .Vertex {
			testing.expect_value(t, entry.offset % int(BUFFER_OFFSET_ALIGNMENT), 0)
		} else {
			testing.expect_value(t, entry.offset % 4, 0)
		}
		append(&private, id)
	}
	testing.expect_value(t, mln_gfx.pages_page_count(&gpu.private_pages), 1)

	// Keep the first shared slot alive so the page stays live; dirty and free
	// the last slot, flush, and verify its replacement reuses the exact same
	// backing buffer and offset with all windows zeroed.
	last := pop(&shared)
	old_ptr: ^MTL.Buffer
	old_offset, window_bytes: int
	{
		entry, require_err := mln_gfx.slot_map_require(&gpu.buffers, last)
		if !testing.expect(t, require_err == nil) do return
		windows, has_windows := &entry.windows.?
		if !testing.expect(t, has_windows) do return
		stride := int(windows.stride)
		window_bytes = stride * WINDOWS
		// The shared buffer is idle and owns `[entry.offset..entry.offset +
		// window_bytes]`.
		mem.set(rawptr(uintptr(entry.buffer->contents()) + uintptr(entry.offset)), 0xAB, window_bytes)
		old_ptr, old_offset = entry.buffer, entry.offset
	}
	if !testing.expect(t, mln_gfx.gpu_destroy(g, last) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return
	reused_desc := mln_gfx.Buffer_Desc {
		label = "reused",
		usage = .Uniform,
		size  = 64,
	}
	reused, reused_err := mln_gfx.gpu_create_buffer(g, &reused_desc)
	if !testing.expect(t, reused_err == nil) do return
	entry, require_err := mln_gfx.slot_map_require(&gpu.buffers, reused)
	if !testing.expect(t, require_err == nil) do return
	testing.expect_value(t, entry.buffer, old_ptr)
	testing.expect_value(t, entry.offset, old_offset)
	// The shared buffer is idle and owns `[old_offset..old_offset +
	// window_bytes]`.
	bytes := slice.bytes_from_ptr(rawptr(uintptr(entry.buffer->contents()) + uintptr(old_offset)), window_bytes)
	testing.expect(t, slice.all_of(bytes, 0), "reused shared page slot was not zeroed across all windows")

	for id in shared {
		if !testing.expect(t, mln_gfx.gpu_destroy(g, id) == nil) do return
	}
	for id in private {
		if !testing.expect(t, mln_gfx.gpu_destroy(g, id) == nil) do return
	}
	if !testing.expect(t, mln_gfx.gpu_destroy(g, reused) == nil) do return

	// Oversized buffers fail cleanly without wrapping or panicking.
	for usage in ([]mln_gfx.Buffer_Usage{.Uniform, .Storage, .Vertex, .Index}) {
		desc := mln_gfx.Buffer_Desc {
			label = "huge",
			usage = usage,
			size  = max(u64),
		}
		_, err := mln_gfx.gpu_create_buffer(g, &desc)
		_, invalid := err.(mln_gfx.Gpu_Error_Invalid)
		testing.expect(t, invalid)
	}
}

@(test)
gpu__tests__stage_bound_tracks_offset_only_and_global_index_transitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	buf_a := device.device->newBufferWithLength(512, {})
	if !testing.expect(t, buf_a != nil, "buffer A") do return
	defer buf_a->release()
	buf_b := device.device->newBufferWithLength(512, {})
	if !testing.expect(t, buf_b != nil, "buffer B") do return
	defer buf_b->release()
	table: [MAX_BUFFERS]Bound_Buffer
	defer for &entry in table {
		bound_buffer_destroy(&entry)
	}

	testing.expect_value(t, record_buffer(&table, 2, buf_a, 0), Buffer_Bind.Changed)
	testing.expect_value(t, record_buffer(&table, 2, buf_a, 0), Buffer_Bind.Same)
	testing.expect_value(t, record_buffer(&table, 2, buf_a, 256), Buffer_Bind.Offset_Only)
	testing.expect_value(t, record_buffer(&table, 2, buf_a, 256), Buffer_Bind.Same)
	testing.expect_value(t, record_buffer(&table, 2, buf_b, 256), Buffer_Bind.Changed)

	testing.expect(t, record_global_index(&table, 2, 0))
	testing.expect(t, !record_global_index(&table, 2, 0))
	testing.expect(t, record_global_index(&table, 2, 1))
	testing.expect(t, !record_global_index(&table, 2, 1))

	// After set*Bytes overwrote the slot, binding a buffer again must do a full
	// bind rather than an offset-only update.
	testing.expect_value(t, record_buffer(&table, 2, buf_b, 0), Buffer_Bind.Changed)
}

@(test)
gpu__tests__encode_native_and_signal_share_the_frames_command_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	desc := target_desc({render_target = true})
	target, err := mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, err == nil) do return
	shared := device.device->newSharedEvent()
	if !testing.expect(t, shared != nil, "a shared event") do return
	defer shared->release()
	event := (^MTL.Event)(shared)
	committed_before := gpu.submitted

	pass := clear_pass(target)
	if !testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_end_pass(g) == nil) do return
	command_buffer, commands_err := metal_gpu_native_commands(&gpu)
	if !testing.expect(t, commands_err == nil) do return
	command_buffer->release()
	metal_gpu_signal_after_next_submit(&gpu, event, 1)
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return

	testing.expect_value(t, gpu.submitted, committed_before + 1)
	testing.expect_value(t, shared->signaledValue(), 1)
}

@(test)
gpu__tests__dynamic_images_copy_a_subregion_in_row_order_and_release_after_gpu_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	size := mln_gfx.Size{3, 2}
	desc := mln_gfx.Texture_Desc {
		label = "image",
		size = size,
		format = .Rgba8_Unorm,
		usage = {sampled = true, copy_src = true},
		mipmapped = false,
		sample_count = 1,
	}
	src, src_err := mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, src_err == nil) do return
	dst, dst_err := mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, dst_err == nil) do return
	pixels := [24]u8{0, 0, 0, 0, 50, 0, 0, 60, 0, 0, 80, 128, 0, 0, 0, 0, 0, 160, 0, 255, 1, 2, 3, 4}
	if !testing.expect(t, mln_gfx.gpu_write_texture(g, src, mln_gfx.texture_region_whole(size), pixels[:]) == nil) do return
	released := device.device->newSharedEvent()
	if !testing.expect(t, released != nil) do return
	defer released->release()
	src_texture, texture_err := metal_gpu_texture(&gpu, src)
	if !testing.expect(t, texture_err == nil) do return
	image, image_err := metal_image_make(src_texture.texture)
	if !testing.expect(t, image_err == nil) do return
	metal_image_signal_release(&image, released, 7)
	source := mln_gfx.gpu_image_create(image, metal_image_destroy)
	region := mln_gfx.Texture_Region {
		x    = 1,
		y    = 0,
		size = {2, 2},
	}
	copy_ := mln_gfx.Texture_Copy {
		source = region,
		x      = 2,
		y      = 0,
	}
	testing.expect(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, source, {copy_}) != nil)
	copy_.x = 0
	if !testing.expect(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, source, {copy_}) == nil) {
		support.arc_release(source)
		return
	}
	support.arc_release(source)
	testing.expect_value(t, released->signaledValue(), 0)
	read, read_err := mln_gfx.gpu_read_texture(g, dst, mln_gfx.texture_region_whole(region.size))
	if !testing.expect(t, read_err == nil) do return
	texels, take_err := mln_gfx.gpu_take_readback(g, read, .Until_Done)
	if !testing.expect(t, take_err == nil) do return
	result, taken := texels.?
	if !testing.expect(t, taken) do return
	defer delete(result)
	want := slice.concatenate([][]u8{pixels[4:12], pixels[16:24]}, context.temp_allocator)
	testing.expectf(t, slice.equal(result[:], want), "%v != %v", result[:], want)
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return
	testing.expect_value(t, released->signaledValue(), 7)
}

// Sets the flag, the owner that an image holds, when the image lets go of it.
release_flag_destroy :: proc(flag: ^^bool) {
	intrinsics.atomic_store_explicit(flag^, true, .Release)
}

@(test)
gpu__tests__io_surface_image_copies_a_subregion_and_releases_after_gpu_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	size := mln_gfx.Size{3, 2}
	metal_image, surface, allocate_err := metal_image_allocate_iosurface(device.device, size)
	if !testing.expect(t, allocate_err == nil) do return
	defer CF.Release(CF.TypeRef(surface))
	pixels := [24]u8{0, 0, 0, 0, 50, 0, 0, 60, 0, 0, 80, 128, 0, 0, 0, 0, 0, 160, 0, 255, 1, 2, 3, 4}
	// Write known pixels directly into the IOSurface-backed MTLTexture.
	region := MTL.Region {
		origin = MTL.Origin{x = 0, y = 0, z = 0},
		size = MTL.Size{width = NS.UInteger(size.width), height = NS.UInteger(size.height), depth = 1},
	}
	// `pixels` holds `size.width * size.height * 4` bytes matching
	// `bytesPerRow = size.width * 4`.
	metal_image.texture->replaceRegion(region, 0, raw_data(pixels[:]), NS.UInteger(size.width * 4))
	metal_image_destroy(&metal_image)

	released := false
	io_image, io_err := io_surface_image_make(surface)
	if !testing.expect(t, io_err == nil) do return
	flag := support.arc_erased_create(support.erased_make(&released, release_flag_destroy))
	source := mln_gfx.gpu_image_with_owner(mln_gfx.gpu_image_create(io_image, io_surface_image_destroy), flag)

	dst_desc := mln_gfx.Texture_Desc {
		label = "dst",
		size = {2, 2},
		format = .Rgba8_Unorm,
		usage = {sampled = true, copy_src = true},
		mipmapped = false,
		sample_count = 1,
	}
	dst, dst_err := mln_gfx.gpu_create_texture(g, &dst_desc)
	if !testing.expect(t, dst_err == nil) {
		support.arc_release(source)
		return
	}
	copy_ := mln_gfx.Texture_Copy {
		source = mln_gfx.Texture_Region{x = 1, y = 0, size = {2, 2}},
		x = 0,
		y = 0,
	}
	if !testing.expect(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, source, {copy_}) == nil) {
		support.arc_release(source)
		return
	}
	support.arc_release(source)
	testing.expect(t, !intrinsics.atomic_load_explicit(&released, .Acquire))
	read, read_err := mln_gfx.gpu_read_texture(g, dst, mln_gfx.texture_region_whole({2, 2}))
	if !testing.expect(t, read_err == nil) do return
	texels, take_err := mln_gfx.gpu_take_readback(g, read, .Until_Done)
	if !testing.expect(t, take_err == nil) do return
	result, taken := texels.?
	if !testing.expect(t, taken) do return
	defer delete(result)
	want := slice.concatenate([][]u8{pixels[4:12], pixels[16:24]}, context.temp_allocator)
	testing.expectf(t, slice.equal(result[:], want), "%v != %v", result[:], want)
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return
	testing.expect(t, intrinsics.atomic_load_explicit(&released, .Acquire))
}

// A destroyed image signals its armed release
// event once, and one whose release was cancelled doesn't.
@(test)
port__image__a_dropped_image_signals_its_release_unless_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	released := device.device->newSharedEvent()
	if !testing.expect(t, released != nil) do return
	defer released->release()

	cancelled, cancelled_err := metal_image_allocate(device.device, {1, 1})
	if !testing.expect(t, cancelled_err == nil) do return
	metal_image_signal_release(&cancelled, released, 3)
	metal_image_cancel_release(&cancelled)
	metal_image_destroy(&cancelled)
	testing.expect_value(t, released->signaledValue(), 0)

	armed, armed_err := metal_image_allocate(device.device, {1, 1})
	if !testing.expect(t, armed_err == nil) do return
	references := released->retainCount()
	metal_image_signal_release(&armed, released, 4)
	metal_image_signal_release(&armed, released, 5)
	testing.expect_value(t, released->retainCount(), references + 1)
	metal_image_destroy(&armed)
	metal_image_destroy(&armed)
	testing.expect_value(t, released->signaledValue(), 5)
	testing.expect_value(t, released->retainCount(), references)
}

// A `Metal_Gpu` destroyed with a copy
// that no flush committed releases the copy's source.
@(test)
port__gpu__a_dropped_gpu_releases_the_images_of_an_unflushed_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	released := device.device->newSharedEvent()
	if !testing.expect(t, released != nil) do return
	defer released->release()

	size := mln_gfx.Size{1, 1}
	image, image_err := metal_image_allocate(device.device, size)
	if !testing.expect(t, image_err == nil) do return
	metal_image_signal_release(&image, released, 9)
	source := mln_gfx.gpu_image_create(image, metal_image_destroy)
	defer support.arc_release(source)
	desc := mln_gfx.Texture_Desc {
		label = "dst",
		size = size,
		format = .Rgba8_Unorm,
		usage = {sampled = true},
		mipmapped = false,
		sample_count = 1,
	}
	dst, dst_err := mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, dst_err == nil) do return
	copy_ := mln_gfx.Texture_Copy {
		source = mln_gfx.texture_region_whole(size),
		x      = 0,
		y      = 0,
	}
	if !testing.expect(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, source, {copy_}) == nil) do return
	support.arc_release(source)
	source = nil
	testing.expect_value(t, released->signaledValue(), 0)
	metal_gpu_destroy(&gpu)
	testing.expect_value(t, released->signaledValue(), 9)
}

// The MSL of the first-pixel program: a triangle of the vertices' clip
// positions, sampling `u_image` at their texture coordinates.
FIRST_PIXEL_MSL :: `
struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut first_pixel_vertex(VertexStage in [[stage_in]] MLN_VERTEX_BINDINGS) {
    VertexOut out;
    out.position = float4(in.a_pos, 0.0, 1.0);
    out.uv = in.a_uv;
    return out;
}

fragment float4 first_pixel_fragment(VertexOut in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    return u_image.sample(u_image_sampler, in.uv);
}
`

// A cleared offscreen frame,
// then an indexed, textured, premultiplied-blended triangle drawn through
// the `mln_gfx.Gpu` interface, read back and compared with the pixels the
// draw makes, under Metal's API validation.
//
// The 8x8 frame clears to opaque blue. Indices `0, 2, 3` (vertex 1 is a
// decoy, which a draw that ignored the indices would use) make the
// triangle over the frame's top-left half, its texture coordinates across
// a 2x1 texture of half-transparent red and green, which a nearest sampler
// reads: the left half of the triangle takes the red texel, the right the
// green. Each blends over the blue as `One, One_Minus_Src_Alpha`.
@(test)
port__gpu__a_cleared_frame_takes_an_indexed_textured_blended_triangle :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)

	// Metal's API validation wraps each command buffer that the frame
	// commits: the harness turns it on (MTL_DEBUG_LAYER=1) with errors that
	// abort (MTL_DEBUG_LAYER_ERROR_MODE=assert).
	testing.expectf(
		t,
		os.get_env("MTL_DEBUG_LAYER", context.temp_allocator) == "1",
		"Metal API validation is off: run with MTL_DEBUG_LAYER=1",
	)
	Validated :: struct {
		commits:   int,
		validated: int,
	}
	validated: Validated

	attributes := [2]mln_gfx.Attribute{{name = "a_pos", format = .Float2}, {name = "a_uv", format = .Float2}}
	textures := [1]mln_gfx.Program_Texture{{name = "u_image", stages = .Fragment}}
	msl := mln_gfx.Msl_Source {
		vertex_main_function   = "first_pixel_vertex",
		fragment_main_function = "first_pixel_fragment",
		source                 = FIRST_PIXEL_MSL,
		fast_math              = false,
	}
	program := mln_gfx.Program {
		name = "first_pixel",
		projection = .None,
		attributes = attributes[:],
		textures = textures[:],
		sources = mln_gfx.Sources{msl = &msl},
	}

	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	gpu.before_commit = Before_Commit {
		call = proc(env: rawptr, command_buffer: ^MTL.CommandBuffer) {
			validated := (^Validated)(env)
			validated.commits += 1
			if (^NS.Object)(command_buffer)->respondsToSelector(intrinsics.objc_find_selector("baseObject")) {
				validated.validated += 1
			}
		},
		env = &validated,
	}
	g := &gpu.gpu

	SIZE :: 8
	target := mln_gfx.offscreen_target_make({SIZE, SIZE})
	defer mln_gfx.frame_target_tear_down(&target.frame_target, g)
	frame, has_frame := mln_gfx.frame_target_begin_frame(&target.frame_target, g)
	if !testing.expect(t, has_frame, "the offscreen target's frame") do return
	depth_stencil, has_depth_stencil := frame.depth_stencil.?
	if !testing.expect(t, has_depth_stencil) do return

	// The texture: premultiplied half-transparent red, then green.
	texture_desc := mln_gfx.Texture_Desc {
		label = "first pixel",
		size = {2, 1},
		format = .Rgba8_Unorm,
		usage = {sampled = true},
		mipmapped = false,
		sample_count = 1,
	}
	texture, texture_err := mln_gfx.gpu_create_texture(g, &texture_desc)
	if !testing.expect(t, texture_err == nil) do return
	texels := [8]u8{128, 0, 0, 128, 0, 128, 0, 128}
	write_err := mln_gfx.gpu_write_texture(g, texture, mln_gfx.texture_region_whole(texture_desc.size), texels[:])
	if !testing.expect(t, write_err == nil) do return
	sampler_state := mln_gfx.SAMPLER_STATE_DEFAULT
	sampler, sampler_err := mln_gfx.gpu_create_sampler(g, sampler_state)
	if !testing.expect(t, sampler_err == nil) do return

	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)
	shader, shader_err := mln_gfx.gpu_create_shader(g, &key)
	if !testing.expectf(t, shader_err == nil, "%s", error_text(shader_err)) do return

	layout := mln_gfx.Vertex_Buffer_Layout {
		stride     = 16,
		step       = .Vertex,
		attributes = make([dynamic]mln_gfx.Vertex_Attribute, context.temp_allocator),
	}
	append(&layout.attributes, mln_gfx.Vertex_Attribute{location = 0, format = .Float2, offset = 0})
	append(&layout.attributes, mln_gfx.Vertex_Attribute{location = 1, format = .Float2, offset = 8})
	layouts := [1]mln_gfx.Vertex_Buffer_Layout{layout}
	pipeline_desc := mln_gfx.Pipeline_Desc {
		shader = shader,
		vertex_buffers = layouts[:],
		state = mln_gfx.Fixed_State {
			primitive = .Triangles,
			cull = mln_gfx.CULL_FACE_MODE_DISABLED,
			blend = mln_gfx.Blend_Function_Add{src_factor = .One, dst_factor = .One_Minus_Src_Alpha},
			color_mask = mln_gfx.Mask{r = true, g = true, b = true, a = true},
			depth = mln_gfx.Depth_State{compare = .Always, write = false},
			stencil = mln_gfx.Stencil_State {
				test = mln_gfx.Test_Always{},
				write_mask = 0,
				fail = .Keep,
				depth_fail = .Keep,
				pass = .Keep,
			},
		},
		targets = frame.targets,
	}
	pipeline, pipeline_err := mln_gfx.gpu_create_pipeline(g, &pipeline_desc)
	if !testing.expectf(t, pipeline_err == nil, "%s", error_text(pipeline_err)) do return

	// Clip position, then texture coordinate.
	vertices := [4][4]f32 {
		{-1, 1, 0, 0}, // top left
		{1, -1, 1, 1}, // the decoy: bottom right
		{1, 1, 1, 0}, // top right
		{-1, -1, 0, 1}, // bottom left
	}
	// Padded to a write's multiple of 4 bytes; the draw reads the first 3.
	indices := [4]u16{0, 2, 3, 0}
	vertex_desc := mln_gfx.Buffer_Desc {
		label = "first pixel vertices",
		usage = .Vertex,
		size  = size_of(vertices),
	}
	vertex_buffer, vertex_err := mln_gfx.gpu_create_buffer(g, &vertex_desc)
	if !testing.expect(t, vertex_err == nil) do return
	if !testing.expect(t, mln_gfx.gpu_write_buffer(g, vertex_buffer, 0, slice.to_bytes(vertices[:])) == nil) do return
	index_desc := mln_gfx.Buffer_Desc {
		label = "first pixel indices",
		usage = .Index,
		size  = size_of(indices),
	}
	index_buffer, index_err := mln_gfx.gpu_create_buffer(g, &index_desc)
	if !testing.expect(t, index_err == nil) do return
	if !testing.expect(t, mln_gfx.gpu_write_buffer(g, index_buffer, 0, slice.to_bytes(indices[:])) == nil) do return

	entries := [1]mln_gfx.Bind_Group_Entry {
		mln_gfx.Bind_Group_Entry_Texture{slot = 0, texture = texture, sampler = sampler},
	}
	bindings_desc := mln_gfx.Bindings_Desc {
		label   = "first pixel",
		shader  = shader,
		entries = entries[:],
	}
	bindings, bindings_err := mln_gfx.gpu_create_bindings(g, &bindings_desc)
	if !testing.expectf(t, bindings_err == nil, "%s", error_text(bindings_err)) do return
	vertex_buffers := [1]mln_gfx.Vertex_Buffer_Binding {
		{layout = &layouts[0], slice = mln_gfx.Buffer_Slice{buffer = vertex_buffer, offset = 0}},
	}
	geometry_desc := mln_gfx.Geometry_Desc {
		shader         = shader,
		vertex_buffers = vertex_buffers[:],
		index_buffer   = index_buffer,
	}
	geometry, geometry_err := mln_gfx.gpu_create_geometry(g, &geometry_desc)
	if !testing.expectf(t, geometry_err == nil, "%s", error_text(geometry_err)) do return

	pass := mln_gfx.Pass_Desc {
		label = "first pixel",
		color = mln_gfx.Color_Attachment{texture = frame.color, load = {0.0, 0.0, 1.0, 1.0}},
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard),
	}
	if !testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil) do return
	draw := mln_gfx.Draw {
		pipeline = pipeline,
		bindings = bindings,
		geometry = geometry,
		first_index = 0,
		index_count = 3,
		base_vertex = 0,
		first_instance = 0,
		instance_count = 1,
		global_index = 0,
		dynamic_ = mln_gfx.Dynamic_State {
			depth_range = {0, 1},
			scissor = mln_gfx.scissor_whole(frame.size),
			stencil_reference = 0,
			blend_constant = {0, 0, 0, 0},
			line_width = 1,
		},
	}
	draw_err := mln_gfx.gpu_draw(g, &draw)
	testing.expectf(t, draw_err == nil, "%s", error_text(draw_err))
	if !testing.expect(t, mln_gfx.gpu_end_pass(g) == nil) || draw_err != nil do return
	_, end_err := mln_gfx.frame_target_end_frame(&target.frame_target, g)
	if !testing.expect(t, end_err == nil) do return

	pixels, read_err := mln_gfx.offscreen_target_read_image(&target, g)
	if !testing.expect(t, read_err == nil) do return
	defer mln_gfx.frame_pixels_destroy(&pixels)
	testing.expect_value(t, pixels.size, {SIZE, SIZE})
	if !testing.expect_value(t, len(pixels.data), SIZE * SIZE * 4) do return

	// Each blended channel within a step of rounding.
	Expected :: struct {
		x, y:   int,
		rgba:   [4]u8,
		where_: string,
	}
	BLUE :: [4]u8{0, 0, 255, 255}
	RED_OVER_BLUE :: [4]u8{128, 0, 127, 255}
	GREEN_OVER_BLUE :: [4]u8{0, 128, 127, 255}
	expected := [?]Expected {
		{0, 0, RED_OVER_BLUE, "the triangle's top-left corner, of the red texel"},
		{2, 3, RED_OVER_BLUE, "inside the triangle, of the red texel"},
		{5, 0, GREEN_OVER_BLUE, "inside the triangle, of the green texel"},
		{4, 2, GREEN_OVER_BLUE, "inside the triangle, of the green texel"},
		{7, 7, BLUE, "the clear, past the triangle's diagonal"},
		{5, 6, BLUE, "the clear, past the triangle's diagonal"},
		{7, 1, BLUE, "the clear, where the decoy vertex would draw"},
		{1, 7, BLUE, "the clear, past the triangle's diagonal"},
	}
	for e in expected {
		at := (e.y * SIZE + e.x) * 4
		got := [4]u8{pixels.data[at], pixels.data[at + 1], pixels.data[at + 2], pixels.data[at + 3]}
		close := true
		for channel in 0 ..< 4 {
			if abs(int(got[channel]) - int(e.rgba[channel])) > 1 {
				close = false
			}
		}
		testing.expectf(t, close, "pixel (%d, %d), %s: %v, not %v", e.x, e.y, e.where_, got, e.rgba)
	}

	testing.expect(t, validated.commits > 0, "the frame committed no command buffer")
	testing.expectf(
		t,
		validated.validated == validated.commits,
		"%d of %d command buffers ran under Metal API validation",
		validated.validated,
		validated.commits,
	)
	gpu.before_commit = {}

	for resource in ([]mln_gfx.Resource_Id{geometry, bindings, pipeline, shader, vertex_buffer, index_buffer, sampler, texture}) {
		testing.expect(t, mln_gfx.gpu_destroy(g, resource) == nil)
	}
	testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil)
}

// What a `Fake` logs, and what it answers with.
Fake_Log :: struct {
	text:     strings.Builder,
	// The objects that the log names, and their names.
	objects:  []rawptr,
	names:    []string,
	// The command buffer's status and error.
	status:   MTL.CommandBufferStatus,
	error:    ^NS.Error,
	// The completed handler of the command buffer: a copied block.
	handler:  rawptr,
	// Whether the device is of the families of a modern GPU.
	modern:   bool,
	// The object that the device makes, retained for each; nil where it
	// makes none.
	made:     ^NS.Object,
	// The device that makes buffers where `made` is not nil.
	device:   ^MTL.Device,
	// How many times the command queue gives no command buffer yet.
	refusals: int,
	// The name of the one function that the device's library has; "" where the
	// device makes no library.
	function: string,
}

Fake_Ivars :: struct {
	log: ^Fake_Log, // Borrowed: valid while the test runs.
}

// A stand-in for the render encoder, the command buffer, the command queue
// or the device of a `Metal_Gpu`, which logs what the messages the backend
// sends them set, as no Metal object lets a test read it back.
@(objc_class = "MLNOdinMetalTestFake", objc_superclass = NS.Object, objc_implement, objc_ivar = Fake_Ivars, objc_context_provider = fake_context_provider)
Fake :: struct {
	using _: NS.Object,
}

fake_context_provider :: proc "c" (self: ^Fake) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

// +1.
fake_create :: proc(log_: ^Fake_Log) -> ^Fake {
	fake := Fake.alloc()->init()
	intrinsics.objc_ivar_get(fake).log = log_
	return fake
}

// Writes one line.
fake_line :: proc(self: ^Fake, format: string, args: ..any) {
	log_ := intrinsics.objc_ivar_get(self).log
	fmt.sbprintf(&log_.text, format, ..args)
	strings.write_byte(&log_.text, '\n')
}

fake_name :: proc(self: ^Fake, object: rawptr) -> string {
	log_ := intrinsics.objc_ivar_get(self).log
	for known, i in log_.objects {
		if known == object {
			return log_.names[i]
		}
	}
	return "nil" if object == nil else "?"
}

// Expects the lines logged since the last call to be `want`.
expect_log :: proc(t: ^testing.T, log_: ^Fake_Log, want: string, loc := #caller_location) {
	testing.expect_value(t, strings.to_string(log_.text), want, loc = loc)
	strings.builder_reset(&log_.text)
}

@(objc_type = Fake, objc_name = "setLabel", objc_selector = "setLabel:", objc_implement)
Fake_setLabel :: proc(self: ^Fake, label: ^NS.String) {
	fake_line(self, "label %s", label->odinString())
}
@(objc_type = Fake, objc_name = "endEncoding", objc_selector = "endEncoding", objc_implement)
Fake_endEncoding :: proc(self: ^Fake) {
	fake_line(self, "end")
}
@(objc_type = Fake, objc_name = "setRenderPipelineState", objc_selector = "setRenderPipelineState:", objc_implement)
Fake_setRenderPipelineState :: proc(self: ^Fake, state: ^MTL.RenderPipelineState) {
	fake_line(self, "pipeline %s", fake_name(self, state))
}
@(objc_type = Fake, objc_name = "setDepthStencilState", objc_selector = "setDepthStencilState:", objc_implement)
Fake_setDepthStencilState :: proc(self: ^Fake, state: ^MTL.DepthStencilState) {
	fake_line(self, "depth %s", fake_name(self, state))
}
@(objc_type = Fake, objc_name = "setCullMode", objc_selector = "setCullMode:", objc_implement)
Fake_setCullMode :: proc(self: ^Fake, mode: MTL.CullMode) {
	fake_line(self, "cull %v", mode)
}
@(objc_type = Fake, objc_name = "setFrontFacingWinding", objc_selector = "setFrontFacingWinding:", objc_implement)
Fake_setFrontFacingWinding :: proc(self: ^Fake, winding: MTL.Winding) {
	fake_line(self, "winding %v", winding)
}
@(objc_type = Fake, objc_name = "setVertexBuffer", objc_selector = "setVertexBuffer:offset:atIndex:", objc_implement)
Fake_setVertexBuffer :: proc(self: ^Fake, buffer: ^MTL.Buffer, offset, index: NS.UInteger) {
	fake_line(self, "vertex buffer %d: %s at %d", index, fake_name(self, buffer), offset)
}
@(objc_type = Fake, objc_name = "setVertexBufferOffset", objc_selector = "setVertexBufferOffset:atIndex:", objc_implement)
Fake_setVertexBufferOffset :: proc(self: ^Fake, offset, index: NS.UInteger) {
	fake_line(self, "vertex buffer %d: at %d", index, offset)
}
@(objc_type = Fake, objc_name = "setFragmentBuffer", objc_selector = "setFragmentBuffer:offset:atIndex:", objc_implement)
Fake_setFragmentBuffer :: proc(self: ^Fake, buffer: ^MTL.Buffer, offset, index: NS.UInteger) {
	fake_line(self, "fragment buffer %d: %s at %d", index, fake_name(self, buffer), offset)
}
@(objc_type = Fake, objc_name = "setFragmentBufferOffset", objc_selector = "setFragmentBufferOffset:atIndex:", objc_implement)
Fake_setFragmentBufferOffset :: proc(self: ^Fake, offset, index: NS.UInteger) {
	fake_line(self, "fragment buffer %d: at %d", index, offset)
}
@(objc_type = Fake, objc_name = "setVertexTexture", objc_selector = "setVertexTexture:atIndex:", objc_implement)
Fake_setVertexTexture :: proc(self: ^Fake, texture: ^MTL.Texture, index: NS.UInteger) {
	fake_line(self, "vertex texture %d: %s", index, fake_name(self, texture))
}
@(objc_type = Fake, objc_name = "setFragmentTexture", objc_selector = "setFragmentTexture:atIndex:", objc_implement)
Fake_setFragmentTexture :: proc(self: ^Fake, texture: ^MTL.Texture, index: NS.UInteger) {
	fake_line(self, "fragment texture %d: %s", index, fake_name(self, texture))
}
@(objc_type = Fake, objc_name = "setVertexSamplerState", objc_selector = "setVertexSamplerState:atIndex:", objc_implement)
Fake_setVertexSamplerState :: proc(self: ^Fake, sampler: ^MTL.SamplerState, index: NS.UInteger) {
	fake_line(self, "vertex sampler %d: %s", index, fake_name(self, sampler))
}
@(objc_type = Fake, objc_name = "setFragmentSamplerState", objc_selector = "setFragmentSamplerState:atIndex:", objc_implement)
Fake_setFragmentSamplerState :: proc(self: ^Fake, sampler: ^MTL.SamplerState, index: NS.UInteger) {
	fake_line(self, "fragment sampler %d: %s", index, fake_name(self, sampler))
}
@(objc_type = Fake, objc_name = "setVertexBytes", objc_selector = "setVertexBytes:length:atIndex:", objc_implement)
Fake_setVertexBytes :: proc(self: ^Fake, bytes_: rawptr, length, index: NS.UInteger) {
	fake_line(self, "vertex bytes %d: %d of %d bytes", index, (^u32)(bytes_)^, length)
}
@(objc_type = Fake, objc_name = "setFragmentBytes", objc_selector = "setFragmentBytes:length:atIndex:", objc_implement)
Fake_setFragmentBytes :: proc(self: ^Fake, bytes_: rawptr, length, index: NS.UInteger) {
	fake_line(self, "fragment bytes %d: %d of %d bytes", index, (^u32)(bytes_)^, length)
}
@(objc_type = Fake, objc_name = "setViewport", objc_selector = "setViewport:", objc_implement)
Fake_setViewport :: proc(self: ^Fake, v: MTL.Viewport) {
	fake_line(self, "viewport %v,%v %vx%v %v-%v", v.originX, v.originY, v.width, v.height, v.znear, v.zfar)
}
@(objc_type = Fake, objc_name = "setScissorRect", objc_selector = "setScissorRect:", objc_implement)
Fake_setScissorRect :: proc(self: ^Fake, rect: MTL.ScissorRect) {
	fake_line(self, "scissor %d,%d %dx%d", rect.x, rect.y, rect.width, rect.height)
}
@(objc_type = Fake, objc_name = "setStencilReferenceValue", objc_selector = "setStencilReferenceValue:", objc_implement)
Fake_setStencilReferenceValue :: proc(self: ^Fake, value: u32) {
	fake_line(self, "stencil reference %d", value)
}
@(objc_type = Fake, objc_name = "setBlendColor", objc_selector = "setBlendColorRed:green:blue:alpha:", objc_implement)
Fake_setBlendColor :: proc(self: ^Fake, red, green, blue, alpha: f32) {
	fake_line(self, "blend %v %v %v %v", red, green, blue, alpha)
}
@(objc_type = Fake, objc_name = "drawFrom", objc_selector = "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:", objc_implement)
Fake_drawFrom :: proc(
	self: ^Fake,
	primitive: MTL.PrimitiveType,
	indices: NS.UInteger,
	type: MTL.IndexType,
	buffer: ^MTL.Buffer,
	offset, instances: NS.UInteger,
	base_vertex: NS.Integer,
	base_instance: NS.UInteger,
) {
	fake_line(
		self,
		"draw %v: %d %v of %s at %d, %d instances, from vertex %d and instance %d",
		primitive,
		indices,
		type,
		fake_name(self, buffer),
		offset,
		instances,
		base_vertex,
		base_instance,
	)
}
@(objc_type = Fake, objc_name = "draw", objc_selector = "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:", objc_implement)
Fake_draw :: proc(
	self: ^Fake,
	primitive: MTL.PrimitiveType,
	indices: NS.UInteger,
	type: MTL.IndexType,
	buffer: ^MTL.Buffer,
	offset, instances: NS.UInteger,
) {
	fake_line(
		self,
		"draw %v: %d %v of %s at %d, %d instances",
		primitive,
		indices,
		type,
		fake_name(self, buffer),
		offset,
		instances,
	)
}

@(objc_type = Fake, objc_name = "commandBuffer", objc_selector = "commandBuffer", objc_implement)
Fake_commandBuffer :: proc(self: ^Fake) -> ^MTL.CommandBuffer {
	log_ := intrinsics.objc_ivar_get(self).log
	if log_.refusals > 0 {
		log_.refusals -= 1
		return nil
	}
	return (^MTL.CommandBuffer)(self)
}
@(objc_type = Fake, objc_name = "encodeSignalEvent", objc_selector = "encodeSignalEvent:value:", objc_implement)
Fake_encodeSignalEvent :: proc(self: ^Fake, event: ^MTL.Event, value: u64) {
	fake_line(self, "signal %s with %d", fake_name(self, event), value)
}
@(objc_type = Fake, objc_name = "encodeWaitForEvent", objc_selector = "encodeWaitForEvent:value:", objc_implement)
Fake_encodeWaitForEvent :: proc(self: ^Fake, event: ^MTL.Event, value: u64) {
	fake_line(self, "wait for %s at %d", fake_name(self, event), value)
}
@(objc_type = Fake, objc_name = "presentDrawable", objc_selector = "presentDrawable:", objc_implement)
Fake_presentDrawable :: proc(self: ^Fake, drawable: ^MTL.Drawable) {
	fake_line(self, "present %s", fake_name(self, drawable))
}
@(objc_type = Fake, objc_name = "blitCommandEncoder", objc_selector = "blitCommandEncoder", objc_implement)
Fake_blitCommandEncoder :: proc(self: ^Fake) -> ^MTL.BlitCommandEncoder {
	return nil
}
@(objc_type = Fake, objc_name = "renderCommandEncoder", objc_selector = "renderCommandEncoderWithDescriptor:", objc_implement)
Fake_renderCommandEncoder :: proc(self: ^Fake, pass: ^MTL.RenderPassDescriptor) -> ^MTL.RenderCommandEncoder {
	color := pass->colorAttachments()->objectAtIndexedSubscript(0)
	if color->texture() != nil {
		clear_ := color->clearColor()
		fake_line(
			self,
			"color %s: %v %v %v %v %v %v",
			fake_name(self, color->texture()),
			color->loadAction(),
			clear_.red,
			clear_.green,
			clear_.blue,
			clear_.alpha,
			color->storeAction(),
		)
	}
	if depth := pass->depthAttachment(); depth->texture() != nil {
		fake_line(
			self,
			"depth %s: %v %v %v",
			fake_name(self, depth->texture()),
			depth->loadAction(),
			depth->clearDepth(),
			depth->storeAction(),
		)
	}
	if stencil := pass->stencilAttachment(); stencil->texture() != nil {
		fake_line(
			self,
			"stencil %s: %v %v %v",
			fake_name(self, stencil->texture()),
			stencil->loadAction(),
			stencil->clearStencil(),
			stencil->storeAction(),
		)
	}
	return (^MTL.RenderCommandEncoder)(self)
}
@(objc_type = Fake, objc_name = "addCompletedHandler", objc_selector = "addCompletedHandler:", objc_implement)
Fake_addCompletedHandler :: proc(self: ^Fake, block: rawptr) {
	fake_line(self, "handler")
	intrinsics.objc_ivar_get(self).log.handler = (^NS.Object)(block)->copy()
}
@(objc_type = Fake, objc_name = "commit", objc_selector = "commit", objc_implement)
Fake_commit :: proc(self: ^Fake) {
	fake_line(self, "commit")
}
@(objc_type = Fake, objc_name = "status", objc_selector = "status", objc_implement)
Fake_status :: proc(self: ^Fake) -> MTL.CommandBufferStatus {
	return intrinsics.objc_ivar_get(self).log.status
}
@(objc_type = Fake, objc_name = "error", objc_selector = "error", objc_implement)
Fake_error :: proc(self: ^Fake) -> ^NS.Error {
	return intrinsics.objc_ivar_get(self).log.error
}

// The longest buffer that the fake device makes: a multiple of the windows of
// a uniform buffer.
FAKE_MAX_BUFFER_LENGTH :: WINDOWS * 256 * 1365

// The object that the fake device makes, +1.
fake_made :: proc(self: ^Fake) -> ^NS.Object {
	made := intrinsics.objc_ivar_get(self).log.made
	return nil if made == nil else made->retain()
}
@(objc_type = Fake, objc_name = "supportsFamily", objc_selector = "supportsFamily:", objc_implement)
Fake_supportsFamily :: proc(self: ^Fake, family: MTL.GPUFamily) -> bool {
	return intrinsics.objc_ivar_get(self).log.modern && family == .Apple3
}
@(objc_type = Fake, objc_name = "supportsTextureSampleCount", objc_selector = "supportsTextureSampleCount:", objc_implement)
Fake_supportsTextureSampleCount :: proc(self: ^Fake, count: NS.UInteger) -> bool {
	return count == 1 || count == 4
}
@(objc_type = Fake, objc_name = "newCommandQueue", objc_selector = "newCommandQueue", objc_implement)
Fake_newCommandQueue :: proc(self: ^Fake) -> ^MTL.CommandQueue {
	return nil
}
@(objc_type = Fake, objc_name = "maxBufferLength", objc_selector = "maxBufferLength", objc_implement)
Fake_maxBufferLength :: proc(self: ^Fake) -> NS.UInteger {
	return FAKE_MAX_BUFFER_LENGTH
}
@(objc_type = Fake, objc_name = "newBuffer", objc_selector = "newBufferWithLength:options:", objc_implement)
Fake_newBuffer :: proc(self: ^Fake, length: NS.UInteger, options: MTL.ResourceOptions) -> ^MTL.Buffer {
	fake_line(self, "%s buffer of %d", "private" if .StorageModePrivate in options else "shared", length)
	log_ := intrinsics.objc_ivar_get(self).log
	return nil if log_.made == nil else log_.device->newBufferWithLength(length, options)
}
@(objc_type = Fake, objc_name = "newTexture", objc_selector = "newTextureWithDescriptor:", objc_implement)
Fake_newTexture :: proc(self: ^Fake, d: ^MTL.TextureDescriptor) -> ^MTL.Texture {
	fake_line(
		self,
		"texture %v %dx%d, %d mips, sampled %v, rendered %v, %v",
		d->pixelFormat(),
		d->width(),
		d->height(),
		d->mipmapLevelCount(),
		.ShaderRead in d->usage(),
		.RenderTarget in d->usage(),
		d->storageMode(),
	)
	return (^MTL.Texture)(fake_made(self))
}
@(objc_type = Fake, objc_name = "newSampler", objc_selector = "newSamplerStateWithDescriptor:", objc_implement)
Fake_newSampler :: proc(self: ^Fake, d: ^MTL.SamplerDescriptor) -> ^MTL.SamplerState {
	fake_line(
		self,
		"sampler %v %v %v, %v %v, %dx, %v",
		d->minFilter(),
		d->magFilter(),
		d->mipFilter(),
		d->sAddressMode(),
		d->tAddressMode(),
		d->maxAnisotropy(),
		d->compareFunction(),
	)
	return (^MTL.SamplerState)(fake_made(self))
}
@(objc_type = Fake, objc_name = "newDepthStencil", objc_selector = "newDepthStencilStateWithDescriptor:", objc_implement)
Fake_newDepthStencil :: proc(self: ^Fake, d: ^MTL.DepthStencilDescriptor) -> ^MTL.DepthStencilState {
	fake_line(self, "depth-stencil %v write %v", d->depthCompareFunction(), d->isDepthWriteEnabled())
	for face, i in ([2]^MTL.StencilDescriptor{d->frontFaceStencil(), d->backFaceStencil()}) {
		if face == nil {
			continue
		}
		fake_line(
			self,
			"  %s %v read %x write %x: fail %v, depth fail %v, pass %v",
			"front" if i == 0 else "back",
			face->stencilCompareFunction(),
			face->readMask(),
			face->writeMask(),
			face->stencilFailureOperation(),
			face->depthFailureOperation(),
			face->depthStencilPassOperation(),
		)
	}
	return (^MTL.DepthStencilState)(fake_made(self))
}

@(objc_type = Fake, objc_name = "newPipeline", objc_selector = "newRenderPipelineStateWithDescriptor:error:", objc_implement)
Fake_newPipeline :: proc(self: ^Fake, d: ^MTL.RenderPipelineDescriptor, _: ^^NS.Error) -> ^MTL.RenderPipelineState {
	fake_line(
		self,
		"pipeline %s, fragment %v, into %v %v %v",
		d->label()->odinString(),
		d->fragmentFunction() != nil,
		d->colorAttachments()->objectAtIndexedSubscript(0)->pixelFormat(),
		d->depthAttachmentPixelFormat(),
		d->stencilAttachmentPixelFormat(),
	)
	return (^MTL.RenderPipelineState)(fake_made(self))
}

@(objc_type = Fake, objc_name = "newLibrary", objc_selector = "newLibraryWithSource:options:error:", objc_implement)
Fake_newLibrary :: proc(self: ^Fake, source: ^NS.String, options: ^MTL.CompileOptions, _: ^^NS.Error) -> ^MTL.Library {
	fake_line(
		self,
		"library %v, fast math %v, invariance %v, %d macros",
		options->languageVersion(),
		options->fastMathEnabled(),
		options->preserveInvariance(),
		options->preprocessorMacros()->count(),
	)
	if intrinsics.objc_ivar_get(self).log.function == "" {
		return nil
	}
	return (^MTL.Library)(self->retain())
}
@(objc_type = Fake, objc_name = "newFunction", objc_selector = "newFunctionWithName:", objc_implement)
Fake_newFunction :: proc(self: ^Fake, name: ^NS.String) -> ^MTL.Function {
	if name->odinString() != intrinsics.objc_ivar_get(self).log.function {
		return nil
	}
	return (^MTL.Function)(fake_made(self))
}

// Objects of no kind, for what the fakes only name. +1 each.
dummies :: proc(objects: []rawptr) {
	for &object in objects {
		object = NS.Object.alloc()->init()
	}
}
release_dummies :: proc(objects: []rawptr) {
	for object in objects {
		(^NS.Object)(object)->release()
	}
}
retained :: proc($T: typeid, object: rawptr) -> ^T {
	return (^T)((^NS.Object)(object)->retain())
}

// A draw sets only what differs from what the encoder
// holds, from the window that the flush reads, and everything again after a
// custom layer used the encoder.
@(test)
port__gpu__a_draw_sets_what_the_encoder_does_not_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	gpu.base_vertex_instance = true
	g := &gpu.gpu
	NAMES := [?]string{"state0", "state1", "depth0", "depth1", "b0", "b1", "t0", "t1", "s0", "s1", "vb", "ib"}
	objects: [len(NAMES)]rawptr
	dummies(objects[:])
	defer release_dummies(objects[:])
	state0, state1, depth0, depth1 := objects[0], objects[1], objects[2], objects[3]
	b0, b1, t0, t1, s0, s1 := objects[4], objects[5], objects[6], objects[7], objects[8], objects[9]
	vb, ib := objects[10], objects[11]
	log_ := Fake_Log {
		objects = objects[:],
		names   = NAMES[:],
	}
	defer strings.builder_destroy(&log_.text)
	encoder := fake_create(&log_)
	defer encoder->release()

	// The flush reads the window 2 % 3.
	mln_gfx.window_ring_activate(&gpu.windows, 2, proc(id: mln_gfx.Buffer_Id, sync_: ^mln_gfx.Window_Sync) {})
	targets := mln_gfx.Target_Formats {
		color        = .Rgba8_Unorm,
		sample_count = 1,
	}
	pass := Open_Pass {
		encoder = retained(MTL.RenderCommandEncoder, encoder),
		formats = {color = .RGBA8Unorm, depth = .Depth32Float_Stencil8, stencil = .Depth32Float_Stencil8},
		sample_count = 1,
	}
	pass.state.target = {{64, 32}, targets}
	gpu.pass = pass

	pipeline_tags := mln_gfx.Pipeline_Tags {
		layout  = 3,
		targets = targets,
	}
	pipelines := [3]mln_gfx.Pipeline_Id {
		mln_gfx.slot_map_insert(
			&gpu.pipelines,
			Pipeline {
				state = retained(MTL.RenderPipelineState, state0),
				depth_stencil = retained(MTL.DepthStencilState, depth0),
				primitive = .Triangle,
				cull = .Back,
				winding = .CounterClockwise,
				tags = pipeline_tags,
			},
		),
		mln_gfx.slot_map_insert(
			&gpu.pipelines,
			Pipeline {
				state = retained(MTL.RenderPipelineState, state1),
				depth_stencil = retained(MTL.DepthStencilState, depth0),
				primitive = .TriangleStrip,
				cull = .None,
				winding = .CounterClockwise,
				tags = pipeline_tags,
			},
		),
		mln_gfx.slot_map_insert(
			&gpu.pipelines,
			Pipeline {
				state = retained(MTL.RenderPipelineState, state0),
				depth_stencil = retained(MTL.DepthStencilState, depth1),
				primitive = .Triangle,
				cull = .None,
				winding = .Clockwise,
				tags = pipeline_tags,
			},
		),
	}
	Buffer_Entry :: intrinsics.type_elem_type(type_of(Bindings{}.buffers))
	Texture_Entry :: intrinsics.type_elem_type(type_of(Bindings{}.textures))
	Sampler_Entry :: intrinsics.type_elem_type(type_of(Bindings{}.samplers))
	first := Bindings {
		global_index = Slot{5, true, true},
		tags = {elements = 9},
	}
	append(&first.buffers, Buffer_Entry{Slot{1, true, false}, retained(MTL.Buffer, b0), 256, 16})
	append(&first.buffers, Buffer_Entry{Slot{2, true, true}, retained(MTL.Buffer, b1), 512, 0})
	append(&first.textures, Texture_Entry{Slot{0, false, true}, retained(MTL.Texture, t0)})
	append(&first.textures, Texture_Entry{Slot{3, true, false}, retained(MTL.Texture, t1)})
	append(&first.samplers, Sampler_Entry{Slot{0, false, true}, retained(MTL.SamplerState, s0)})
	append(&first.samplers, Sampler_Entry{Slot{1, true, false}, retained(MTL.SamplerState, s1)})
	second := Bindings {
		global_index = Slot{5, true, false},
		tags = {elements = 9},
	}
	append(&second.buffers, Buffer_Entry{Slot{1, true, true}, retained(MTL.Buffer, b0), 768, 0})
	append(&second.buffers, Buffer_Entry{Slot{2, true, true}, retained(MTL.Buffer, b1), 0, 256})
	append(&second.textures, Texture_Entry{Slot{0, true, true}, retained(MTL.Texture, t1)})
	append(&second.textures, Texture_Entry{Slot{3, true, false}, retained(MTL.Texture, t1)})
	append(&second.samplers, Sampler_Entry{Slot{0, false, true}, retained(MTL.SamplerState, s0)})
	append(&second.samplers, Sampler_Entry{Slot{1, true, false}, retained(MTL.SamplerState, s0)})
	bindings := [2]mln_gfx.Bindings_Id {
		mln_gfx.slot_map_insert(&gpu.bindings, first),
		mln_gfx.slot_map_insert(&gpu.bindings, second),
	}
	geometry :: proc(vb, ib: rawptr, offset: int) -> Geometry {
		made := Geometry {
			index_buffer = retained(MTL.Buffer, ib),
			index_offset = 8,
			tags = {layout = 3, ranges = {indices = 100, instances = max(u32)}},
		}
		append(
			&made.vertex_buffers,
			Vertex_Buffer {
				index = 8,
				buffer = retained(MTL.Buffer, vb),
				base = 64,
				offset = offset,
				stride = 16,
				step = .Vertex,
			},
		)
		return made
	}
	geometries := [2]mln_gfx.Geometry_Id {
		mln_gfx.slot_map_insert(&gpu.geometries, geometry(vb, ib, 32)),
		mln_gfx.slot_map_insert(&gpu.geometries, geometry(vb, ib, 48)),
	}

	draw := mln_gfx.Draw {
		pipeline = pipelines[0],
		bindings = bindings[0],
		geometry = geometries[0],
		first_index = 3,
		index_count = 6,
		base_vertex = 4,
		first_instance = 5,
		instance_count = 2,
		global_index = 1,
		dynamic_ = mln_gfx.Dynamic_State {
			depth_range = {0.25, 0.5},
			scissor = {x = 1, y = 2, width = 3, height = 4},
			stencil_reference = 7,
			blend_constant = {0.25, 0.5, 0.75, 1},
			line_width = 1,
		},
	}
	EVERYTHING :: `pipeline state0
depth depth0
cull Back
winding CounterClockwise
vertex buffer 1: b0 at 288
vertex buffer 2: b1 at 512
fragment buffer 2: b1 at 512
fragment texture 0: t0
vertex texture 3: t1
fragment sampler 0: s0
vertex sampler 1: s1
vertex bytes 5: 1 of 4 bytes
fragment bytes 5: 1 of 4 bytes
vertex buffer 8: vb at 96
viewport 0,0 64x32 0.25-0.5
scissor 1,2 3x4
stencil reference 7
blend 0.25 0.5 0.75 1
`
	DRAW :: "draw Triangle: 6 UInt16 of ib at 14, 2 instances, from vertex 4 and instance 5\n"
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	expect_log(t, &log_, EVERYTHING + DRAW)
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	expect_log(t, &log_, DRAW)

	// Nothing to draw.
	none := draw
	none.pipeline, none.index_count = pipelines[1], 0
	testing.expect(t, mln_gfx.gpu_draw(g, &none) == nil)
	none.index_count, none.instance_count = 6, 0
	testing.expect(t, mln_gfx.gpu_draw(g, &none) == nil)
	expect_log(t, &log_, "")

	draw.pipeline, draw.bindings = pipelines[1], bindings[1]
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	expect_log(
		t,
		&log_,
		`pipeline state1
cull None
vertex buffer 1: at 768
fragment buffer 1: b0 at 768
vertex texture 0: t1
fragment texture 0: t1
vertex sampler 1: s0
draw TriangleStrip: 6 UInt16 of ib at 14, 2 instances, from vertex 4 and instance 5
`,
	)
	draw.pipeline, draw.global_index = pipelines[2], 2
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	expect_log(t, &log_, "pipeline state0\ndepth depth1\nwinding Clockwise\nvertex bytes 5: 2 of 4 bytes\n" + DRAW)
	draw.bindings, draw.geometry = bindings[0], geometries[1]
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	expect_log(
		t,
		&log_,
		"vertex buffer 1: at 288\n" +
		"fragment texture 0: t0\n" +
		"vertex sampler 1: s1\n" +
		"fragment bytes 5: 2 of 4 bytes\n" +
		"vertex buffer 8: at 112\n" +
		DRAW,
	)

	// A custom layer gets the pass, and the next draw sets everything.
	draw.pipeline, draw.geometry, draw.global_index = pipelines[0], geometries[0], 1
	Lent :: struct {
		t:       ^testing.T,
		encoder: ^Fake,
		calls:   int,
	}
	lent := Lent{t, encoder, 0}
	lend_err := mln_gfx.gpu_lend(g, {
			call = proc(env: rawptr, value: any) {
				lent := (^Lent)(env)
				lent.calls += 1
				pass, ok := &value.(Custom_Layer_Pass)
				if !testing.expect(lent.t, ok) do return
				testing.expect(lent.t, rawptr(pass.encoder) == rawptr(lent.encoder))
				testing.expect(lent.t, pass.command_buffer != nil)
				testing.expect_value(lent.t, pass.formats.color, MTL.PixelFormat.RGBA8Unorm)
				testing.expect_value(lent.t, pass.formats.depth, MTL.PixelFormat.Depth32Float_Stencil8)
				testing.expect_value(lent.t, pass.formats.stencil, MTL.PixelFormat.Depth32Float_Stencil8)
				testing.expect_value(lent.t, pass.sample_count, 1)
			},
			env = &lent,
		})
	testing.expect(t, lend_err == nil && lent.calls == 1)
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	expect_log(t, &log_, EVERYTHING + DRAW)

	// A device that doesn't take a base vertex or instance: the vertex
	// buffers start where they'd reach.
	gpu.base_vertex_instance = false
	instanced := geometry(vb, ib, 32)
	append(
		&instanced.vertex_buffers,
		Vertex_Buffer {
			index = 9,
			buffer = retained(MTL.Buffer, b1),
			base = 128,
			offset = 24,
			stride = 8,
			step = .Instance,
		},
	)
	draw.geometry = mln_gfx.slot_map_insert(&gpu.geometries, instanced)
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	SHORT :: "draw Triangle: 6 UInt16 of ib at 14, 2 instances\n"
	expect_log(t, &log_, "vertex buffer 8: at 160\nvertex buffer 9: b1 at 192\n" + SHORT)
	draw.base_vertex = 1
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	expect_log(t, &log_, "vertex buffer 8: at 112\n" + SHORT)
	draw.base_vertex, draw.first_instance = 0, 0
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	expect_log(t, &log_, "vertex buffer 8: at 96\nvertex buffer 9: at 152\n" + SHORT)
	expect_unsupported :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, loc := #caller_location) {
		text, unsupported := err.(mln_gfx.Gpu_Error_Unsupported)
		testing.expect(
			t,
			unsupported && string(text) == "a draw from a base vertex or instance",
			error_text(err),
			loc = loc,
		)
	}
	// No buffer steps by instance, then none by vertex.
	draw.geometry, draw.first_instance = geometries[0], 1
	expect_unsupported(t, mln_gfx.gpu_draw(g, &draw))
	by_instance := geometry(vb, ib, 0)
	by_instance.vertex_buffers[0].step = .Instance
	draw.geometry = mln_gfx.slot_map_insert(&gpu.geometries, by_instance)
	draw.first_instance, draw.base_vertex = 0, 1
	expect_unsupported(t, mln_gfx.gpu_draw(g, &draw))
	// Past what an offset holds.
	for vast in ([3]Vertex_Buffer{{stride = max(int)}, {stride = max(int) / 2, offset = 2}, {stride = max(int) / 2, base = 2}}) {
		far := geometry(vb, ib, vast.offset)
		far.vertex_buffers[0].stride = vast.stride
		far.vertex_buffers[0].base = vast.base
		draw.geometry, draw.base_vertex = mln_gfx.slot_map_insert(&gpu.geometries, far), 2
		expect_unsupported(t, mln_gfx.gpu_draw(g, &draw))
	}
	expect_log(t, &log_, "")
	testing.expect(t, mln_gfx.gpu_end_pass(g) == nil)
	expect_log(t, &log_, "end\n")
	_, invalid := mln_gfx.gpu_draw(g, &draw).(mln_gfx.Gpu_Error_Invalid)
	testing.expect(t, invalid)
}

// `record_*`: a table has no entry past its end, so what is set there
// is set each time; and a table keeps one reference to what it holds.
@(test)
port__gpu__an_index_past_a_table_is_set_every_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	objects: [2]rawptr
	dummies(objects[:])
	defer release_dummies(objects[:])
	a, b := (^NS.Object)(objects[0]), (^NS.Object)(objects[1])
	bound: Stage_Bound
	for _ in 0 ..< 2 {
		testing.expect_value(t, record_buffer(&bound.buffers, MAX_BUFFERS, (^MTL.Buffer)(a), 0), Buffer_Bind.Changed)
		testing.expect(t, record_global_index(&bound.buffers, MAX_BUFFERS, 1))
		testing.expect(t, record_object(bound.textures[:], len(bound.textures), (^MTL.Texture)(a)))
	}
	testing.expect_value(t, a->retainCount(), 1)
	testing.expect(t, record_object(bound.textures[:], 30, (^MTL.Texture)(a)))
	testing.expect(t, !record_object(bound.textures[:], 30, (^MTL.Texture)(a)))
	testing.expect_value(t, a->retainCount(), 2)
	testing.expect(t, record_object(bound.textures[:], 30, (^MTL.Texture)(b)))
	testing.expect(t, record_object(bound.samplers[:], 15, (^MTL.SamplerState)(b)))
	testing.expect_value(t, record_buffer(&bound.buffers, 30, (^MTL.Buffer)(a), 4), Buffer_Bind.Changed)
	testing.expect_value(t, a->retainCount(), 2)
	testing.expect_value(t, b->retainCount(), 3)
	testing.expect(t, record_global_index(&bound.buffers, 30, 4))
	testing.expect_value(t, a->retainCount(), 1)
	stage_bound_destroy(&bound)
	testing.expect_value(t, b->retainCount(), 1)
}

// Runs the completed handler of the command buffer that `log_`'s fake is, as
// Metal does, and releases it.
complete :: proc(log_: ^Fake_Log, command_buffer: ^Fake) {
	Block :: struct {
		isa:      rawptr,
		flags:    i32,
		reserved: i32,
		invoke:   proc "c" (block: rawptr, command_buffer: ^Fake),
	}
	(^Block)(log_.handler).invoke(log_.handler, command_buffer)
	(^NS.Object)(log_.handler)->release()
	log_.handler = nil
}

// `complete` on a thread of its own, as Metal's are, which must leave no memory
// of the handler's behind: nothing frees a system thread's temp allocator.
complete_on_a_thread :: proc(t: ^testing.T, log_: ^Fake_Log, command_buffer: ^Fake, loc := #caller_location) {
	Completed :: struct {
		log:            ^Fake_Log,
		command_buffer: ^Fake,
		kept:           bool,
	}
	completed := Completed {
		log            = log_,
		command_buffer = command_buffer,
	}
	metal := thread.create_and_start_with_poly_data(&completed, proc(completed: ^Completed) {
		complete(completed.log, completed.command_buffer)
		completed.kept = runtime.global_default_temp_allocator_data.arena.curr_block != nil
	})
	thread.destroy(metal)
	testing.expect(t, !completed.kept, "the handler left temp memory on Metal's thread", loc = loc)
}

// `metal_gpu_commit_frame` and the completed handler of `metal_gpu_commit`: what
// the frame's command buffer signals and presents before it's committed, and
// what comes of one that fails.
@(test)
port__gpu__a_committed_frame_signals_presents_and_reports_its_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	NAMES := [?]string{"e0", "e1", "d0"}
	objects: [len(NAMES)]rawptr
	dummies(objects[:])
	defer release_dummies(objects[:])
	e0, e1, d0 := (^MTL.Event)(objects[0]), (^MTL.Event)(objects[1]), (^MTL.Drawable)(objects[2])
	log_ := Fake_Log {
		objects = objects[:],
		names   = NAMES[:],
		status  = .Completed,
	}
	defer strings.builder_destroy(&log_.text)
	command_buffer := fake_create(&log_)
	defer command_buffer->release()
	released := device.device->newSharedEvent()
	defer released->release()

	// A flush without work commits nothing.
	testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil)
	testing.expect_value(t, gpu.submitted, 0)

	image, image_err := metal_image_allocate(device.device, {1, 1})
	if !testing.expect(t, image_err == nil) do return
	metal_image_signal_release(&image, released, 1)
	append(&gpu.frame_leases, mln_gfx.gpu_image_create(image, metal_image_destroy))
	gpu.frame = retained(MTL.CommandBuffer, command_buffer)
	metal_gpu_present_after_next_submit(&gpu, d0)
	metal_gpu_signal_after_next_submit(&gpu, e0, 3)
	metal_gpu_signal_after_next_submit(&gpu, e1, 4)
	testing.expect_value(t, e0->retainCount(), 2)
	testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil)
	expect_log(t, &log_, "signal e0 with 3\nsignal e1 with 4\npresent d0\nhandler\ncommit\n")
	testing.expect(t, gpu.frame == nil)
	testing.expect_value(t, gpu.submitted, 1)
	testing.expect_value(t, queue.len(gpu.in_flight), 1)
	for object in objects {
		testing.expect_value(t, (^NS.Object)(object)->retainCount(), 1)
	}
	testing.expect_value(t, released->signaledValue(), 0)
	complete(&log_, command_buffer)
	testing.expect_value(t, released->signaledValue(), 1)
	testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil)
	testing.expect_value(t, queue.len(gpu.in_flight), 0)

	// Presenting or waiting alone is work too.
	log_.refusals = 1
	fake_queue := fake_create(&log_)
	defer fake_queue->release()
	own_queue := gpu.device.queue
	gpu.device.queue = (^MTL.CommandQueue)(fake_queue)
	metal_gpu_present_after_next_submit(&gpu, d0)
	no_frame := "the command queue gave no command buffer"
	failed, invalid := mln_gfx.gpu_flush(g, .No).(mln_gfx.Gpu_Error_Invalid)
	testing.expect_value(t, string(failed) if invalid else "", no_frame)
	testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil)
	expect_log(t, &log_, "label frame\npresent d0\nhandler\ncommit\n")
	complete(&log_, fake_queue)
	append(&gpu.waits, intrinsics.type_elem_type(type_of(gpu.waits)){retained(MTL.Event, e0), 6})
	testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil)
	expect_log(t, &log_, "label frame\nwait for e0 at 6\nhandler\ncommit\n")
	testing.expect_value(t, e0->retainCount(), 1)
	complete(&log_, fake_queue)
	gpu.device.queue = own_queue

	// The first of two failures is reported once, and only a fatal one loses
	// the device.
	fail :: proc(
		t: ^testing.T,
		gpu: ^Metal_Gpu,
		log_: ^Fake_Log,
		fake: ^Fake,
		domain: ^NS.String,
		code: int,
		text: string,
	) {
		if domain != nil {
			description := NS.to_ns_string(text)
			defer description->release()
			info := NS.Dictionary.dictionaryWithObject(description, (^NS.Copying)(NS.LocalizedDescriptionKey))
			log_.error = NS.Error.alloc()->initWithDomain(domain, NS.Integer(code), info)
		}
		gpu.frame = retained(MTL.CommandBuffer, fake)
		testing.expect(t, mln_gfx.gpu_flush(&gpu.gpu, .No) == nil)
		complete_on_a_thread(t, log_, fake)
		if log_.error != nil {
			log_.error->release()
			log_.error = nil
		}
	}
	log_.status = .Error
	fail(t, &gpu, &log_, command_buffer, MTL.CommandBufferErrorDomain, 1, "a fault")
	metal_gpu_retire(&gpu)
	fail_twice := gpu.pending_error.? or_else ""
	testing.expect_value(t, fail_twice, "a fault")
	gpu.submitted += 1
	queue.push_back(&gpu.in_flight, Metal_Gpu_In_Flight{gpu.submitted, faulted("a later fault")})
	failed, invalid = mln_gfx.gpu_flush(g, .No).(mln_gfx.Gpu_Error_Invalid)
	testing.expect_value(t, string(failed) if invalid else "", "a fault")
	testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil)
	fail(t, &gpu, &log_, command_buffer, nil, 0, "")
	failed, invalid = mln_gfx.gpu_flush(g, .No).(mln_gfx.Gpu_Error_Invalid)
	testing.expect_value(t, string(failed) if invalid else "", "Metal command buffer failed")
	fail(t, &gpu, &log_, command_buffer, NS.CocoaErrorDomain, 7, "of another domain")
	testing.expect(t, mln_gfx.gpu_flush(g, .No) != nil)
	testing.expect(t, device_lost(&device) == nil)
	for text in ([2]string{"not permitted", "again"}) {
		fail(t, &gpu, &log_, command_buffer, MTL.CommandBufferErrorDomain, 7, text)
		testing.expect(t, mln_gfx.gpu_flush(g, .No) != nil)
	}
	testing.expect_value(t, device_lost(&device).? or_else "", "Metal command buffer device loss: not permitted")
}

@(test)
gpu__tests__transient_msaa_uses_memoryless_storage :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	sample_count := mln_gfx.sample_counts_resolve(mln_gfx.gpu_caps(g).sample_counts, 4)
	testing.expectf(t, sample_count >= 2, "a Metal device multisamples: %v", mln_gfx.gpu_caps(g).sample_counts)

	storage_mode :: proc(t: ^testing.T, gpu: ^Metal_Gpu, sample_count: u8, transient: bool) -> MTL.StorageMode {
		desc := target_desc({render_target = true, transient = transient})
		desc.sample_count = sample_count
		id, err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
		testing.expect(t, err == nil, error_text(err))
		return mln_gfx.slot_map_get(&gpu.textures, id).texture->storageMode()
	}
	tile_based := device.device->supportsFamily(.Apple1)
	testing.expect_value(
		t,
		storage_mode(t, &gpu, sample_count, true),
		MTL.StorageMode.Memoryless if tile_based else .Private,
	)
	testing.expect_value(t, storage_mode(t, &gpu, sample_count, false), MTL.StorageMode.Private)
}

@(test)
gpu__tests__fatal_command_buffer_errors_are_classified_as_device_loss :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	lost :: proc(domain: ^NS.String, code: MTL.CommandBufferError) -> bool {
		return is_device_loss(NS.Error.errorWithDomain(domain, NS.Integer(code), nil))
	}
	for code in ([?]MTL.CommandBufferError{.NotPermitted, .PageFault, .AccessRevoked, .DeviceRemoved}) {
		testing.expectf(t, lost(MTL.CommandBufferErrorDomain, code), "expected %v to be device loss", code)
	}
	for code in ([?]MTL.CommandBufferError{.None, .Internal, .Timeout, .OutOfMemory, .InvalidResource}) {
		testing.expectf(t, !lost(MTL.CommandBufferErrorDomain, code), "expected %v not to be device loss", code)
	}
	testing.expect(t, !lost(NS.AT("org.maplibre.test"), .DeviceRemoved))
}

// The descriptors that the backend makes Metal's objects of, and its errors
// where the device makes none.
@(test)
port__gpu__a_device_gets_the_descriptors_of_what_it_makes :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	real, real_ok := test_device(t)
	if !real_ok do return
	defer device_destroy(&real)
	made := NS.Object.alloc()->init()
	defer made->release()
	log_ := Fake_Log {
		modern = true,
		made   = made,
		device = real.device,
	}
	defer strings.builder_destroy(&log_.text)
	fake := fake_create(&log_)
	defer fake->release()
	device, from_err := device_from_raw(fake, real.queue)
	if !testing.expect(t, from_err == nil) do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	testing.expect_value(t, mln_gfx.gpu_caps(g).max_texture_size, 16384)
	testing.expect(t, mln_gfx.gpu_caps(g).binds_vertex_buffers && gpu.base_vertex_instance)

	state := mln_gfx.SAMPLER_STATE_DEFAULT
	state.filter, state.wrap_u, state.wrap_v, state.mipmapped = .Linear, .Repeat, .Clamp, true
	state.max_anisotropy = 8
	_, err := mln_gfx.gpu_create_sampler(g, state)
	testing.expect(t, err == nil)
	expect_log(t, &log_, "sampler Linear Linear Linear, Repeat ClampToEdge, 8x, Never\n")
	state.max_anisotropy = 64
	_, err = mln_gfx.gpu_create_sampler(g, state)
	expect_log(t, &log_, "sampler Linear Linear Linear, Repeat ClampToEdge, 16x, Never\n")
	state.filter, state.wrap_u, state.wrap_v, state.mipmapped = .Nearest, .Clamp, .Repeat, false
	state.compare = .Less_Equal
	compares, compares_err := mln_gfx.gpu_create_sampler(g, state)
	testing.expect(t, compares_err == nil)
	expect_log(t, &log_, "sampler Nearest Nearest NotMipmapped, ClampToEdge Repeat, 1x, LessEqual\n")
	sampler := mln_gfx.slot_map_get(&gpu.samplers, compares)
	testing.expect(t, sampler != nil && sampler.compares)

	desc := mln_gfx.Texture_Desc {
		label = "made",
		size = {16384, 5},
		format = .Rgba8_Unorm,
		usage = {sampled = true, render_target = true},
		mipmapped = true,
		sample_count = 1,
	}
	// The object made takes no `setLabel:`, so only the errors come of it.
	log_.made = nil
	texture_err: mln_gfx.Gpu_Error
	_, texture_err = mln_gfx.gpu_create_texture(g, &desc)
	expect_text(t, texture_err, "made: Metal made no texture")
	expect_log(t, &log_, "texture RGBA8Unorm 16384x5, 15 mips, sampled true, rendered true, Private\n")
	desc.size, desc.mipmapped, desc.usage = {2, 3}, false, {
			sampled = true,
		}
	_, texture_err = mln_gfx.gpu_create_texture(g, &desc)
	expect_log(t, &log_, "texture RGBA8Unorm 2x3, 1 mips, sampled true, rendered false, Private\n")
	for size in ([4]mln_gfx.Size{{16385, 1}, {1, 16385}, {0, 1}, {1, 0}}) {
		desc.size = size
		_, texture_err = mln_gfx.gpu_create_texture(g, &desc)
		expect_text(t, texture_err, fmt.tprintf("made: a %dx%d texture", size.width, size.height))
	}
	_, err = mln_gfx.gpu_create_sampler(g, state)
	expect_text(t, err, "Metal made no sampler")
	strings.builder_reset(&log_.text)

	// Buffers: the small ones in pages, of `WINDOWS` windows for uniforms.
	Case :: struct {
		usage:     mln_gfx.Buffer_Usage,
		size:      u64,
		log:       string,
		no_buffer: string,
	}
	cases := [?]Case {
		{.Uniform, 1, "shared buffer of 262144\n", "Metal made no shared buffer page of 262144 bytes"},
		{.Vertex, 1, "private buffer of 1048576\n", "Metal made no private buffer page of 1048576 bytes"},
		{.Storage, 21760, "shared buffer of 65280\n", "Metal made no shared buffer page of 262144 bytes"},
		{.Storage, 21761, "shared buffer of 66048\n", "made: Metal made no buffer of 66048 bytes"},
		{.Index, 262144, "", "Metal made no private buffer page of 1048576 bytes"},
		{.Index, 262145, "private buffer of 262148\n", "made: Metal made no buffer of 262148 bytes"},
		{
			.Uniform,
			FAKE_MAX_BUFFER_LENGTH / 3,
			"shared buffer of 1048320\n",
			"made: Metal made no buffer of 1048320 bytes",
		},
		{
			.Vertex,
			FAKE_MAX_BUFFER_LENGTH,
			"private buffer of 1048320\n",
			"made: Metal made no buffer of 1048320 bytes",
		},
	}
	for c, i in cases {
		buffer_desc := mln_gfx.Buffer_Desc {
			label = "made",
			usage = c.usage,
			size  = c.size,
		}
		_, buffer_err := mln_gfx.gpu_create_buffer(g, &buffer_desc)
		expect_text(t, buffer_err, c.no_buffer)
		strings.builder_reset(&log_.text)
		if i != 2 && i != 4 {
			log_.made = made
			id: mln_gfx.Buffer_Id
			id, buffer_err = mln_gfx.gpu_create_buffer(g, &buffer_desc)
			testing.expect(t, buffer_err == nil)
			expect_log(t, &log_, c.log)
			buffer := mln_gfx.slot_map_get(&gpu.buffers, id)
			testing.expect_value(t, buffer.size, (c.size + 3) / 4 * 4)
			testing.expect_value(t, buffer.windows != nil, c.usage == .Uniform || c.usage == .Storage)
			testing.expect_value(t, buffer.slot != nil, i < 2)
			testing.expect(t, mln_gfx.gpu_destroy(g, id) == nil)
			metal_gpu_retire(&gpu)
			metal_gpu_retire(&gpu)
			log_.made = nil
		}
	}
	// Past the device's longest buffer, over the windows for uniforms.
	for c in ([4]Case{{usage = .Index, size = FAKE_MAX_BUFFER_LENGTH + 1}, {usage = .Vertex, size = max(u64) - 2}, {usage = .Uniform, size = FAKE_MAX_BUFFER_LENGTH / 3 + 1}, {usage = .Storage, size = max(u64) - 100}}) {
		buffer_desc := mln_gfx.Buffer_Desc {
			label = "made",
			usage = c.usage,
			size  = c.size,
		}
		_, buffer_err := mln_gfx.gpu_create_buffer(g, &buffer_desc)
		expect_text(t, buffer_err, fmt.tprintf("made: buffer of %d bytes is too large", c.size))
	}
	expect_log(t, &log_, "")

	// An empty buffer holds 4 bytes, and a write needs staging memory of the
	// device.
	log_.made = made
	buffer_desc := mln_gfx.Buffer_Desc {
		label = "made",
		usage = .Index,
		size  = 0,
	}
	index, index_err := mln_gfx.gpu_create_buffer(g, &buffer_desc)
	testing.expect(t, index_err == nil)
	testing.expect_value(t, mln_gfx.slot_map_get(&gpu.buffers, index).size, 4)
	log_.made = nil
	expect_text(t, mln_gfx.gpu_write_buffer(g, index, 0, {1, 2, 3, 4}), "Metal made no staging buffer")
	testing.expect_value(t, len(gpu.uploads), 0)

	// An older GPU.
	log_.modern = false
	old := metal_gpu_make(&device)
	defer metal_gpu_destroy(&old)
	testing.expect_value(t, mln_gfx.gpu_caps(&old.gpu).max_texture_size, 8192)
	testing.expect(t, !mln_gfx.gpu_caps(&old.gpu).binds_vertex_buffers && !old.base_vertex_instance)
}

// Expects the message that `err` carries to be `want`.
expect_text :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, want: string, loc := #caller_location) {
	text: string
	switch e in err {
	case mln_gfx.Gpu_Error_Invalid:
		text = string(e)
	case mln_gfx.Gpu_Error_Unsupported:
		text = string(e)
	case mln_gfx.Gpu_Error_Unknown_Id:
		text = string(e)
	case mln_gfx.Gpu_Error_In_Use:
		text = string(e)
	case mln_gfx.Gpu_Error_Out_Of_Memory:
		text = string(e)
	}
	testing.expect_value(t, text, want, loc = loc)
}

// A program without attributes, whose vertices its vertex stage makes.
VERTICES_MSL :: `
struct VertexOut {
    float4 position [[position]];
};

vertex VertexOut vertices_vertex(uint vertex_id [[vertex_id]] MLN_VERTEX_BINDINGS) {
    VertexOut out;
    // A triangle over the whole target.
    out.position = float4(vertex_id == 1 ? 3.0 : -1.0, vertex_id == 2 ? 3.0 : -1.0, 0.0, 1.0);
    return out;
}

fragment float4 vertices_fragment(VertexOut in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    return VERTICES_COLOR;
}
`

vertices_msl :: proc(color: string) -> mln_gfx.Msl_Source {
	source, _ := strings.replace(VERTICES_MSL, "VERTICES_COLOR", color, 1, context.temp_allocator)
	return {
		vertex_main_function = "vertices_vertex",
		fragment_main_function = "vertices_fragment",
		source = source,
		fast_math = true,
	}
}

fixed_state :: proc() -> mln_gfx.Fixed_State {
	return {
		primitive = .Triangles,
		cull = mln_gfx.CULL_FACE_MODE_DISABLED,
		blend = mln_gfx.Blend_Function_Replace{},
		color_mask = mln_gfx.Mask{r = true, g = true, b = true, a = true},
		depth = {compare = .Always, write = false},
		stencil = {test = mln_gfx.Test_Always{}, fail = .Keep, depth_fail = .Keep, pass = .Keep},
	}
}

// `metal_gpu_make_pipeline`: the states a pipeline is
// made of, each depth-stencil state once.
@(test)
port__gpu__a_pipeline_has_the_state_and_formats_of_its_descriptor :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	real, real_ok := test_device(t)
	if !real_ok do return
	defer device_destroy(&real)
	made := NS.Object.alloc()->init()
	defer made->release()
	log_ := Fake_Log {
		modern = true,
		made   = made,
		device = real.device,
	}
	defer strings.builder_destroy(&log_.text)
	fake := fake_create(&log_)
	defer fake->release()
	gpu := metal_gpu_make(&real)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	msl := vertices_msl("float4(1.0)")
	program := mln_gfx.Program {
		name = "vertices",
		projection = .None,
		sources = {msl = &msl},
	}
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)
	shader, shader_err := mln_gfx.gpu_create_shader(g, &key)
	if !testing.expect(t, shader_err == nil, error_text(shader_err)) do return
	own_device := gpu.device.device
	gpu.device.device = (^MTL.Device)(fake)

	desc := mln_gfx.Pipeline_Desc {
		shader = shader,
		state = fixed_state(),
		targets = {color = .Bgra8_Unorm, depth_stencil = .Depth32_Float_Stencil8, sample_count = 1},
	}
	desc.state.depth = {
		compare = .Less_Equal,
		write   = true,
	}
	desc.state.stencil = {
		test = mln_gfx.Test_Equal{mask = 0xF0},
		write_mask = 0x0F,
		fail = .Invert,
		depth_fail = .Increment,
		pass = .Replace,
	}
	desc.state.cull = {
		enabled = true,
		side    = .Front,
		winding = .Clockwise,
	}
	id, err := mln_gfx.gpu_create_pipeline(g, &desc)
	testing.expect(t, err == nil, error_text(err))
	expect_log(
		t,
		&log_,
		`depth-stencil LessEqual write true
  front Equal read f0 write f: fail Invert, depth fail IncrementClamp, pass Replace
  back Equal read f0 write f: fail Invert, depth fail IncrementClamp, pass Replace
pipeline vertices, fragment true, into BGRA8Unorm Depth32Float_Stencil8 Depth32Float_Stencil8
`,
	)
	pipeline := mln_gfx.slot_map_get(&gpu.pipelines, id)
	testing.expect_value(t, pipeline.cull, MTL.CullMode.Front)
	testing.expect_value(t, pipeline.winding, MTL.Winding.Clockwise)
	testing.expect_value(t, pipeline.primitive, MTL.PrimitiveType.Triangle)
	testing.expect(t, pipeline.tags.shader == shader)
	testing.expect(t, pipeline.tags.targets == desc.targets)

	// The same depth-stencil state again, and another for each difference.
	desc.state.cull.enabled, desc.state.cull.winding = false, .Counter_Clockwise
	id, err = mln_gfx.gpu_create_pipeline(g, &desc)
	pipeline = mln_gfx.slot_map_get(&gpu.pipelines, id)
	testing.expect_value(t, pipeline.cull, MTL.CullMode.None)
	testing.expect_value(t, pipeline.winding, MTL.Winding.CounterClockwise)
	BOTH :: "pipeline vertices, fragment true, into BGRA8Unorm Depth32Float_Stencil8 Depth32Float_Stencil8\n"
	expect_log(t, &log_, BOTH)
	desc.state.depth.write = false
	_, err = mln_gfx.gpu_create_pipeline(g, &desc)
	testing.expect_value(t, len(gpu.depth_stencil_states), 2)
	desc.state.stencil.test = mln_gfx.Test_Always{}
	strings.builder_reset(&log_.text)
	_, err = mln_gfx.gpu_create_pipeline(g, &desc)
	testing.expect_value(t, len(gpu.depth_stencil_states), 3)
	expect_log(
		t,
		&log_,
		`depth-stencil LessEqual write false
  front Always read ffffffff write f: fail Invert, depth fail IncrementClamp, pass Replace
  back Always read ffffffff write f: fail Invert, depth fail IncrementClamp, pass Replace
` +
		BOTH,
	)

	// Without stencil, then without depth either: the faces stay Metal's own
	// defaults.
	FACES :: `  front Always read ffffffff write ffffffff: fail Keep, depth fail Keep, pass Keep
  back Always read ffffffff write ffffffff: fail Keep, depth fail Keep, pass Keep
`
	desc.targets.depth_stencil = .Depth32_Float
	_, err = mln_gfx.gpu_create_pipeline(g, &desc)
	expect_log(
		t,
		&log_,
		"depth-stencil LessEqual write false\n" +
		FACES +
		"pipeline vertices, fragment true, into BGRA8Unorm Depth32Float Invalid\n",
	)
	desc.targets.depth_stencil = nil
	_, err = mln_gfx.gpu_create_pipeline(g, &desc)
	expect_log(
		t,
		&log_,
		"depth-stencil Always write false\n" +
		FACES +
		"pipeline vertices, fragment true, into BGRA8Unorm Invalid Invalid\n",
	)
	desc.targets = {
		depth_stencil = .Depth32_Float,
		sample_count  = 1,
	}
	_, err = mln_gfx.gpu_create_pipeline(g, &desc)
	expect_log(t, &log_, "pipeline vertices, fragment true, into Invalid Depth32Float Invalid\n")

	log_.made = nil
	_, err = mln_gfx.gpu_create_pipeline(g, &desc)
	expect_text(t, err, "vertices: ")
	desc.state.depth.compare = .Greater
	_, err = mln_gfx.gpu_create_pipeline(g, &desc)
	expect_text(t, err, "Metal made no depth-stencil state")
	desc.state.primitive = .Triangle_Fan
	_, err = mln_gfx.gpu_create_pipeline(g, &desc)
	expect_text(t, err, "TriangleFan primitives")
	testing.expect_value(t, len(gpu.depth_stencil_states), 5)
	testing.expect(t, made->retainCount() > 1)
	gpu.device.device = own_device
	metal_gpu_destroy(&gpu)
	testing.expect_value(t, made->retainCount(), 1)
}

// `metal_gpu_begin_render_pass`: how a pass loads and stores its attachments.
@(test)
port__gpu__a_pass_loads_and_stores_as_its_descriptor_says :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	NAMES := [?]string{"color", "depth", "both", "waited"}
	objects: [len(NAMES)]rawptr
	dummies(objects[3:])
	defer release_dummies(objects[3:])
	log_ := Fake_Log {
		objects = objects[:],
		names   = NAMES[:],
	}
	defer strings.builder_destroy(&log_.text)
	fake := fake_create(&log_)
	defer fake->release()
	ids: [3]mln_gfx.Texture_Id
	for format, i in ([3]mln_gfx.Texture_Format{.Rgba8_Unorm, .Depth32_Float, .Depth32_Float_Stencil8}) {
		desc := target_desc({render_target = true})
		desc.format = format
		id, err := mln_gfx.gpu_create_texture(g, &desc)
		if !testing.expect(t, err == nil) do return
		ids[i] = id
		objects[i] = mln_gfx.slot_map_get(&gpu.textures, id).texture
	}
	gpu.frame = retained(MTL.CommandBuffer, fake)

	pass := mln_gfx.Pass_Desc {
		label = "all",
		color = mln_gfx.Color_Attachment{texture = ids[0], load = {0.25, 0.5, 0.75, 1}},
		depth_stencil = mln_gfx.Depth_Stencil_Attachment{ids[2], f32(0.5), u32(7), .Store, .Discard},
	}
	waited := (^MTL.Event)(objects[3])
	testing.expect(t, metal_gpu_wait_before_using(&gpu, ids[2], waited, 9) == nil)
	testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil)
	expect_log(
		t,
		&log_,
		`wait for waited at 9
color color: Clear 0.25 0.5 0.75 1 Store
depth both: Clear 0.5 Store
stencil both: Clear 7 DontCare
label all
`,
	)
	testing.expect_value(t, waited->retainCount(), 1)
	open := &gpu.pass.?
	testing.expect_value(t, open.state.target.size, {4, 4})
	testing.expect(t, open.formats == {.RGBA8Unorm, .Depth32Float_Stencil8, .Depth32Float_Stencil8})
	// What a pass open refuses.
	expect_text(t, mln_gfx.gpu_begin_pass(g, &pass), "a pass while a pass is open")
	expect_text(t, mln_gfx.gpu_flush(g, .No), "a flush while a pass is open")
	expect_text(t, mln_gfx.gpu_generate_mipmaps(g, ids[0]), "generating mips while a pass is open")
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, ids[0], nil, nil), "copying an image while a pass is open")
	_, read_err := mln_gfx.gpu_read_texture(g, ids[0], mln_gfx.texture_region_whole({4, 4}))
	expect_text(t, read_err, "a readback while a pass is open")
	_, commands_err := metal_gpu_native_commands(&gpu)
	expect_text(t, commands_err, "a flush while a pass is open")
	testing.expect(t, mln_gfx.gpu_end_pass(g) == nil)
	expect_text(t, mln_gfx.gpu_end_pass(g), "the end of a pass outside a pass")
	strings.builder_reset(&log_.text)

	pass = {
		label         = "loads",
		depth_stencil = mln_gfx.Depth_Stencil_Attachment {
			ids[2],
			mln_gfx.Load_Op_Load{},
			mln_gfx.Load_Op_Load{},
			.Discard,
			.Store,
		},
	}
	testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil)
	expect_log(t, &log_, "depth both: Load 1 DontCare\nstencil both: Load 0 Store\nlabel loads\n")
	testing.expect(t, (&gpu.pass.?).formats == {.Invalid, .Depth32Float_Stencil8, .Depth32Float_Stencil8})
	testing.expect(t, mln_gfx.gpu_end_pass(g) == nil)
	strings.builder_reset(&log_.text)

	pass = {
		label = "depth",
		color = mln_gfx.Color_Attachment{texture = ids[0], load = mln_gfx.Load_Op_Load{}},
		depth_stencil = mln_gfx.Depth_Stencil_Attachment{ids[1], f32(1), u32(7), .Store, .Store},
	}
	testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil)
	expect_log(t, &log_, "color color: Load 0 0 0 1 Store\ndepth depth: Clear 1 Store\nlabel depth\n")
	testing.expect(t, (&gpu.pass.?).formats == {.RGBA8Unorm, .Depth32Float, nil})

	// A pass left open ends with the `Gpu`.
	metal_gpu_destroy(&gpu)
	expect_log(t, &log_, "end\n")
	testing.expect_value(t, fake->retainCount(), 1)
}

// A shared texture of `width` by `height` texels of `format`, which the CPU
// writes. +1.
shared_texture :: proc(device: ^Device, format: MTL.PixelFormat, width, height: u32) -> ^MTL.Texture {
	descriptor := texture_descriptor(format, {width, height})
	defer descriptor->release()
	descriptor->setStorageMode(.Shared)
	descriptor->setUsage({.ShaderRead, .RenderTarget})
	return device.device->newTextureWithDescriptor(descriptor)
}

// Fills the first texel of a shared texture from the CPU.
write_texel :: proc(texture: ^MTL.Texture, texel: [4]u8) {
	texel := texel
	region := MTL.Region {
		size = MTL.Size{width = 1, height = 1, depth = 1},
	}
	texture->replaceRegion(region, 0, &texel, 4)
}

// The texels of `region` of `texture`, in temp memory, once the GPU copied
// them.
read_back :: proc(
	t: ^testing.T,
	g: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
	loc := #caller_location,
) -> []u8 {
	id, err := mln_gfx.gpu_read_texture(g, texture, region)
	if !testing.expect(t, err == nil, error_text(err), loc = loc) do return nil
	return take_texels(t, g, id, loc)
}

take_texels :: proc(t: ^testing.T, g: ^mln_gfx.Gpu, id: mln_gfx.Readback_Id, loc := #caller_location) -> []u8 {
	texels, err := mln_gfx.gpu_take_readback(g, id, .Until_Done, context.temp_allocator)
	testing.expect(t, err == nil, error_text(err), loc = loc)
	taken := texels.? or_else nil
	return taken[:]
}

expect_texels :: proc(t: ^testing.T, got: []u8, want: []u8, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%v != %v", got, want, loc = loc)
}

// `metal_gpu_wait_before_using`: what the GPU reads after a wait
// is what was written before the event's value.
@(test)
port__gpu__commands_run_once_the_events_waited_for_are_signaled :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	native := shared_texture(&device, .RGBA8Unorm, 1, 1)
	defer native->release()
	texel := mln_gfx.texture_region_whole({1, 1})
	event := device.device->newSharedEvent()
	defer event->release()
	events := event->retainCount()
	_, wrong := metal_gpu_import_texture(&gpu, native, .Bgra8_Unorm)
	expect_text(t, wrong, "a texture of MTLPixelFormat(70) imported as Bgra8Unorm")
	texture, err := metal_gpu_import_texture(&gpu, native, .Rgba8_Unorm)
	if !testing.expect(t, err == nil) do return
	expect_text(t, metal_gpu_wait_before_using(&gpu, {}, event, 1), "texture")

	// A readback, of a frame that its copies begin.
	write_texel(native, {1, 1, 1, 1})
	testing.expect(t, metal_gpu_wait_before_using(&gpu, texture, event, 1) == nil)
	testing.expect_value(t, event->retainCount(), events + 1)
	read, read_err := mln_gfx.gpu_read_texture(g, texture, texel)
	testing.expect(t, read_err == nil)
	pending, pending_err := mln_gfx.gpu_take_readback(g, read, .No)
	testing.expect(t, pending == nil && pending_err == nil, "the readback waits")
	write_texel(native, {2, 2, 2, 2})
	event->setSignaledValue(1)
	expect_texels(t, take_texels(t, g, read), {2, 2, 2, 2})

	// The next flush, without a frame yet.
	testing.expect(t, metal_gpu_wait_before_using(&gpu, texture, event, 2) == nil)
	metal_gpu_take_waits_into_next_submit(&gpu, texture)
	testing.expect_value(t, len(gpu.waits), 1)
	testing.expect_value(t, len(mln_gfx.slot_map_get(&gpu.textures, texture).waits), 0)
	read, read_err = mln_gfx.gpu_read_texture(g, texture, texel)
	testing.expect(t, read_err == nil)
	testing.expect_value(t, len(gpu.waits), 0)
	write_texel(native, {3, 3, 3, 3})
	event->setSignaledValue(2)
	expect_texels(t, take_texels(t, g, read), {3, 3, 3, 3})

	// Forgotten, nothing waits for a value that never comes.
	testing.expect(t, metal_gpu_wait_before_using(&gpu, texture, event, 9) == nil)
	testing.expect(t, metal_gpu_forget_waits(&gpu, texture))
	testing.expect_value(t, len(mln_gfx.slot_map_get(&gpu.textures, texture).waits), 0)
	testing.expect(t, !metal_gpu_forget_waits(&gpu, texture))
	testing.expect(t, !metal_gpu_forget_waits(&gpu, {}))
	expect_texels(t, read_back(t, g, texture, texel), {3, 3, 3, 3})

	// An image's producer signals that its frame is done.
	image, image_err := metal_image_make(native)
	if !testing.expect(t, image_err == nil) do return
	metal_image_wait_for(&image, event, 1)
	metal_image_wait_for(&image, event, 3)
	source := mln_gfx.gpu_image_create(image, metal_image_destroy)
	defer support.arc_release(source)
	dst_desc := mln_gfx.Texture_Desc {
		label = "dst",
		size = {1, 1},
		format = .Rgba8_Unorm,
		usage = {sampled = true, copy_src = true},
		sample_count = 1,
	}
	dst, dst_err := mln_gfx.gpu_create_texture(g, &dst_desc)
	testing.expect(t, dst_err == nil)
	copies := [1]mln_gfx.Texture_Copy{{source = texel}}
	testing.expect(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, source, copies[:]) == nil)
	read, read_err = mln_gfx.gpu_read_texture(g, dst, texel)
	testing.expect(t, read_err == nil)
	write_texel(native, {4, 4, 4, 4})
	event->setSignaledValue(3)
	expect_texels(t, take_texels(t, g, read), {4, 4, 4, 4})

	// The same of an IOSurface.
	allocated, surface, allocate_err := metal_image_allocate_iosurface(device.device, {1, 1})
	if !testing.expect(t, allocate_err == nil) do return
	defer CF.Release(CF.TypeRef(surface))
	defer metal_image_destroy(&allocated)
	io, io_err := io_surface_image_make(surface)
	if !testing.expect(t, io_err == nil) do return
	testing.expect_value(t, io.size, {1, 1})
	io_surface_image_wait_for(&io, event, 1)
	io_surface_image_wait_for(&io, event, 4)
	io_source := mln_gfx.gpu_image_create(io, io_surface_image_destroy)
	defer support.arc_release(io_source)
	testing.expect(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, io_source, copies[:]) == nil)
	read, read_err = mln_gfx.gpu_read_texture(g, dst, texel)
	testing.expect(t, read_err == nil)
	write_texel(allocated.texture, {5, 5, 5, 5})
	event->setSignaledValue(4)
	expect_texels(t, take_texels(t, g, read), {5, 5, 5, 5})

	// Every reference to the event goes with what held it.
	testing.expect(t, metal_gpu_wait_before_using(&gpu, texture, event, 9) == nil)
	testing.expect(t, metal_gpu_wait_before_using(&gpu, dst, event, 9) == nil)
	metal_gpu_take_waits_into_next_submit(&gpu, dst)
	metal_gpu_signal_after_next_submit(&gpu, event, 9)
	support.arc_release(source)
	support.arc_release(io_source)
	source, io_source = nil, nil
	metal_gpu_destroy(&gpu)
	testing.expect_value(t, event->retainCount(), events)
}

// What `write_texture`, `write_texture_from_gpu` and `read_texture` refuse.
@(test)
port__gpu__copies_refuse_textures_they_cannot_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	size := mln_gfx.Size{1, 1}
	whole := mln_gfx.texture_region_whole(size)
	copies := [1]mln_gfx.Texture_Copy{{source = whole}}
	texture :: proc(
		t: ^testing.T,
		g: ^mln_gfx.Gpu,
		format: mln_gfx.Texture_Format,
		usage: mln_gfx.Texture_Usage,
	) -> mln_gfx.Texture_Id {
		desc := mln_gfx.Texture_Desc {
			label        = "texture",
			size         = {1, 1},
			format       = format,
			usage        = usage,
			sample_count = 1,
		}
		id, err := mln_gfx.gpu_create_texture(g, &desc)
		testing.expect(t, err == nil, error_text(err))
		return id
	}
	dst := texture(t, g, .Rgba8_Unorm, {sampled = true, copy_src = true})
	bgra := texture(t, g, .Bgra8_Unorm, {sampled = true})
	target := texture(t, g, .Rgba8_Unorm, {render_target = true})
	image, image_err := metal_image_allocate(device.device, size)
	if !testing.expect(t, image_err == nil) do return
	own := image.texture
	source := mln_gfx.gpu_image_create(image, metal_image_destroy)
	defer support.arc_release(source)
	INCOMPATIBLE :: "incompatible Metal image or destination"
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, bgra, source, copies[:]), INCOMPATIBLE)
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, target, source, copies[:]), INCOMPATIBLE)
	imported, import_err := metal_gpu_import_texture(&gpu, own, .Rgba8_Unorm)
	testing.expect(t, import_err == nil)
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, imported, source, copies[:]), INCOMPATIBLE)
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, {}, source, copies[:]), "texture")
	// An image of another device than the backend's.
	log_: Fake_Log
	defer strings.builder_destroy(&log_.text)
	fake := fake_create(&log_)
	defer fake->release()
	own_device := gpu.device.device
	gpu.device.device = (^MTL.Device)(fake)
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, source, copies[:]), INCOMPATIBLE)
	gpu.device.device = own_device
	// The copy waits for the image's event, and needs an encoder.
	ready := NS.Object.alloc()->init()
	defer ready->release()
	log_.objects, log_.names = {ready}, {"ready"}
	waits, _ := metal_image_make(own)
	metal_image_wait_for(&waits, (^MTL.Event)(ready), 6)
	waiting := mln_gfx.gpu_image_create(waits, metal_image_destroy)
	defer support.arc_release(waiting)
	gpu.frame = retained(MTL.CommandBuffer, fake)
	NO_BLIT :: "Metal gave no image blit encoder"
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, waiting, copies[:]), NO_BLIT)
	expect_log(t, &log_, "wait for ready at 6\n")
	testing.expect_value(t, len(gpu.frame_leases), 0)
	testing.expect_value(t, ready->retainCount(), 2)
	_, no_read := mln_gfx.gpu_read_texture(g, dst, whole)
	expect_text(t, no_read, "the command buffer gave no blit encoder")
	gpu.frame->release()
	gpu.frame = nil
	testing.expect_value(t, fake->retainCount(), 1)
	other := mln_gfx.gpu_image_create(u32(1), nil)
	defer support.arc_release(other)
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, other, copies[:]), "expected a Metal image or IOSurface")
	// No region is no work.
	testing.expect(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, source, nil) == nil)
	testing.expect(t, gpu.frame == nil && len(gpu.frame_leases) == 0)

	// Each copy has its own origins.
	pair := shared_texture(&device, .RGBA8Unorm, 2, 1)
	defer pair->release()
	pair_texels := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}
	pair->replaceRegion(MTL.Region{size = {2, 1, 1}}, 0, &pair_texels, 8)
	pair_image, _ := metal_image_make(pair)
	pair_source := mln_gfx.gpu_image_create(pair_image, metal_image_destroy)
	defer support.arc_release(pair_source)
	square_desc := mln_gfx.Texture_Desc {
		label = "square",
		size = {2, 2},
		format = .Rgba8_Unorm,
		usage = {sampled = true, copy_src = true},
		sample_count = 1,
	}
	square, _ := mln_gfx.gpu_create_texture(g, &square_desc)
	placed := [4]mln_gfx.Texture_Copy {
		{source = {x = 0, size = size}, x = 0, y = 0},
		{source = {x = 1, size = size}, x = 0, y = 1},
		{source = {x = 0, size = size}, x = 1, y = 0},
		{source = {x = 0, size = size}, x = 1, y = 1},
	}
	testing.expect(t, mln_gfx.gpu_write_texture_from_gpu(g, square, pair_source, placed[:]) == nil)
	expect_texels(
		t,
		read_back(t, g, square, mln_gfx.texture_region_whole(square_desc.size)),
		{1, 2, 3, 4, 1, 2, 3, 4, 5, 6, 7, 8, 1, 2, 3, 4},
	)

	// A video frame's plane, and what isn't a video frame.
	plane := mln_gfx.slot_map_get(&gpu.textures, dst)
	plane.keep_alive = support.arc_clone(source)
	WRITE_PLANE :: "a write to a video frame's plane"
	expect_text(t, mln_gfx.gpu_write_texture_from_gpu(g, dst, source, copies[:]), WRITE_PLANE)
	expect_text(t, mln_gfx.gpu_write_texture(g, dst, whole, {1, 2, 3, 4}), WRITE_PLANE)
	expect_text(t, mln_gfx.gpu_write_texture(g, {}, whole, {1, 2, 3, 4}), "texture")
	expect_text(
		t,
		mln_gfx.gpu_write_texture(g, target, whole, {1, 2, 3, 4}),
		"a write to a texture that isn't sampled",
	)
	planes, planes_err := mln_gfx.gpu_import_sampled_planes(g, source)
	expect_text(t, planes_err, "importing external planes on Metal")
	testing.expect_value(t, len(planes.planes), 0)
	dma_buf := mln_gfx.gpu_image_create(mln_gfx.Gpu_Frame(mln_gfx.Gpu_Frame_Dma_Buf{}), mln_gfx.gpu_frame_destroy)
	defer support.arc_release(dma_buf)
	_, planes_err = mln_gfx.gpu_import_sampled_planes(g, dma_buf)
	expect_text(t, planes_err, "importing dmabuf video frames")

	expect_text(t, mln_gfx.gpu_generate_mipmaps(g, dst), "generating the mips of a texture without them")
	expect_text(t, mln_gfx.gpu_generate_mipmaps(g, {}), "texture")
	_, read_err := mln_gfx.gpu_read_texture(g, target, whole)
	testing.expect(t, read_err != nil, "a texture that isn't copy_src")
	_, read_err = mln_gfx.gpu_read_texture(g, {}, whole)
	testing.expect(t, read_err != nil)
	testing.expect(t, gpu.frame == nil && len(gpu.uploads) == 0)
}

// Writes and reads of regions, whose rows and offsets differ, and the mips
// made of what was written.
@(test)
port__gpu__writes_and_readbacks_keep_to_their_regions :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	desc := mln_gfx.Texture_Desc {
		label = "regions",
		size = {3, 4},
		format = .R8_Unorm,
		usage = {sampled = true, copy_src = true, render_target = true},
		mipmapped = true,
		sample_count = 1,
	}
	texture, err := mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, err == nil, error_text(err)) do return
	texels := [12]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
	whole := mln_gfx.texture_region_whole(desc.size)
	testing.expect(t, mln_gfx.gpu_write_texture(g, texture, whole, texels[:]) == nil)
	region := mln_gfx.Texture_Region {
		x    = 1,
		y    = 2,
		size = {2, 1},
	}
	testing.expect(t, mln_gfx.gpu_write_texture(g, texture, region, {80, 90}) == nil)
	testing.expect_value(t, len(gpu.uploads), 2)
	expect_texels(t, read_back(t, g, texture, whole), {1, 2, 3, 4, 5, 6, 7, 80, 90, 10, 11, 12})
	testing.expect_value(t, len(gpu.uploads), 0)
	region.y, region.size.height = 1, 3
	expect_texels(t, read_back(t, g, texture, region), {5, 6, 80, 90, 11, 12})

	// A write while a pass is open is copied after it, also where a custom
	// layer borrows the pass.
	pass := clear_pass(texture)
	testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil)
	testing.expect(t, mln_gfx.gpu_write_texture(g, texture, whole, texels[:]) == nil)
	lend_err := mln_gfx.gpu_lend(g, {
		call = proc(env: rawptr, value: any) {},
	})
	testing.expect(t, lend_err == nil)
	testing.expect_value(t, len(gpu.uploads), 1)
	testing.expect(t, mln_gfx.gpu_end_pass(g) == nil)
	Lent :: struct {
		t:     ^testing.T,
		calls: int,
	}
	lent := Lent{t, 0}
	lend_err = mln_gfx.gpu_lend(g, {
		call = proc(env: rawptr, value: any) {
			lent := (^Lent)(env)
			lent.calls += 1
			encoder, ok := &value.(Custom_Layer_Encoder)
			testing.expect(lent.t, ok && encoder.command_buffer != nil)
		},
		env = &lent,
	})
	testing.expect(t, lend_err == nil && lent.calls == 1)
	testing.expect_value(t, len(gpu.uploads), 0)
	expect_texels(t, read_back(t, g, texture, whole), texels[:])

	// The mips: level 2 of a 4x4 texture is the average of its texels.
	desc.size = {4, 4}
	mipmapped: mln_gfx.Texture_Id
	mipmapped, err = mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, err == nil) do return
	halves: [16]u8
	for &texel, i in halves {
		texel = 200 if i % 4 < 2 else 100
	}
	testing.expect(
		t,
		mln_gfx.gpu_write_texture(g, mipmapped, mln_gfx.texture_region_whole(desc.size), halves[:]) == nil,
	)
	testing.expect(t, mln_gfx.gpu_generate_mipmaps(g, mipmapped) == nil)
	level := device.device->newBufferWithLength(256, {})
	defer level->release()
	command_buffer, commands_err := metal_gpu_native_commands(&gpu)
	if testing.expect(t, commands_err == nil) {
		support.autorelease_scope()
		defer command_buffer->release()
		blit := command_buffer->blitCommandEncoder()
		one := MTL.Size{1, 1, 1}
		blit->copyFromTexture(
			mln_gfx.slot_map_get(&gpu.textures, mipmapped).texture,
			0,
			2,
			{},
			one,
			level,
			0,
			256,
			256,
		)
		blit->endEncoding()
	}
	testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil)
	testing.expect_value(t, buffer_bytes(level, 1)[0], 150)
	// A texture of one texel is its only level.
	desc.size = {1, 1}
	single: mln_gfx.Texture_Id
	single, err = mln_gfx.gpu_create_texture(g, &desc)
	testing.expect(t, err == nil && mln_gfx.gpu_generate_mipmaps(g, single) == nil)
	testing.expect(t, gpu.frame == nil)
}

// A flush that the test holds up: its command buffer waits for an event that
// the test signals.
Hold :: struct {
	event: ^MTL.SharedEvent, // Strong (+1).
	value: u64,
}

// Flushes a frame of `gpu` that runs once `release_hold` is called.
hold_flush :: proc(t: ^testing.T, gpu: ^Metal_Gpu, hold: ^Hold, loc := #caller_location) {
	if hold.event == nil {
		hold.event = gpu.device.device->newSharedEvent()
	}
	hold.value += 1
	append(&gpu.waits, intrinsics.type_elem_type(type_of(gpu.waits)){(^MTL.Event)(hold.event)->retain(), hold.value})
	testing.expect(t, mln_gfx.gpu_flush(&gpu.gpu, .No) == nil, loc = loc)
}

release_hold :: proc(hold: ^Hold) {
	hold.event->setSignaledValue(hold.value)
}

// `metal_gpu_retire`: what a command buffer in flight uses stays until
// it finishes, and goes then.
@(test)
port__gpu__memory_and_frames_stay_for_the_command_buffers_in_flight :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	hold: Hold
	defer hold.event->release()

	// The slots of destroyed buffers.
	Placed :: struct {
		buffer: ^MTL.Buffer,
		offset: int,
	}
	create :: proc(
		t: ^testing.T,
		gpu: ^Metal_Gpu,
		usage: mln_gfx.Buffer_Usage,
		loc := #caller_location,
	) -> (
		mln_gfx.Buffer_Id,
		Placed,
	) {
		desc := mln_gfx.Buffer_Desc {
			label = "held",
			usage = usage,
			size  = 256,
		}
		id, err := mln_gfx.gpu_create_buffer(&gpu.gpu, &desc)
		testing.expect(t, err == nil, loc = loc)
		buffer := mln_gfx.slot_map_get(&gpu.buffers, id)
		return id, {buffer.buffer, buffer.offset}
	}
	for usage in ([2]mln_gfx.Buffer_Usage{.Uniform, .Vertex}) {
		_, _ = create(t, &gpu, usage) // keeps the page
		hold_flush(t, &gpu, &hold)
		id, first := create(t, &gpu, usage)
		testing.expect(t, first.offset != 0)
		testing.expect(t, mln_gfx.gpu_destroy(g, id) == nil)
		after, second := create(t, &gpu, usage)
		testing.expect(t, second != first, "the slot is still in flight")
		testing.expect(t, mln_gfx.gpu_destroy(g, after) == nil)
		release_hold(&hold)
		testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil)
		_, third := create(t, &gpu, usage)
		testing.expect(t, third == first, "the slot is free again")
		// A frame not committed yet uses it as well.
		recorded: mln_gfx.Buffer_Id
		recorded, first = create(t, &gpu, usage)
		command_buffer, commands_err := metal_gpu_native_commands(&gpu)
		testing.expect(t, commands_err == nil)
		command_buffer->release()
		testing.expect(t, mln_gfx.gpu_destroy(g, recorded) == nil)
		_, second = create(t, &gpu, usage)
		testing.expect(t, second != first, "the frame's slot is still used")
		testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil)
	}
	// And so does a write that no frame copies yet.
	index, first := create(t, &gpu, .Index)
	testing.expect(t, mln_gfx.gpu_write_buffer(g, index, 0, {1, 2, 3, 4}) == nil)
	testing.expect(t, mln_gfx.gpu_destroy(g, index) == nil)
	_, second := create(t, &gpu, .Index)
	testing.expect(t, second != first, "the write's slot is still used")
	testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil)

	// Pages that stay empty go, but not for making another buffer.
	empty := metal_gpu_make(&device)
	defer metal_gpu_destroy(&empty)
	count :: proc(gpu: ^Metal_Gpu, usage: mln_gfx.Buffer_Usage) -> int {
		if usage == .Uniform {
			return mln_gfx.pages_page_count(&gpu.shared_pages)
		}
		return mln_gfx.pages_page_count(&gpu.private_pages)
	}
	for usage in ([2]mln_gfx.Buffer_Usage{.Uniform, .Vertex}) {
		id: mln_gfx.Buffer_Id
		for _ in 0 ..< 3 {
			id, _ = create(t, &empty, usage)
			testing.expect(t, mln_gfx.gpu_destroy(&empty.gpu, id) == nil)
			testing.expect_value(t, count(&empty, usage), 1)
		}
		metal_gpu_retire(&empty)
		testing.expect_value(t, count(&empty, usage), 1)
		metal_gpu_retire(&empty)
		testing.expect_value(t, count(&empty, usage), 0)
	}

	for usage in ([2]mln_gfx.Buffer_Usage{.Uniform, .Vertex}) {
		// Four of these fill a page.
		big_desc := mln_gfx.Buffer_Desc {
			label = "quarter",
			usage = usage,
			size  = 21760 if usage == .Uniform else 262144,
		}
		quarters: [5]mln_gfx.Buffer_Id
		for &quarter in quarters {
			quarter_err: mln_gfx.Gpu_Error
			quarter, quarter_err = mln_gfx.gpu_create_buffer(&empty.gpu, &big_desc)
			testing.expect(t, quarter_err == nil)
		}
		for quarter in quarters[:4] {
			testing.expect(t, mln_gfx.gpu_destroy(&empty.gpu, quarter) == nil)
		}
		metal_gpu_retire(&empty)
		testing.expect_value(t, count(&empty, usage), 2)
		testing.expect(t, mln_gfx.gpu_destroy(&empty.gpu, quarters[4]) == nil)
		_, _ = create(t, &empty, usage)
		testing.expect_value(t, count(&empty, usage), 2)

		// Making a buffer takes back the slots of what finished since.
		id, placed := create(t, &empty, usage)
		hold_flush(t, &empty, &hold)
		testing.expect(t, mln_gfx.gpu_destroy(&empty.gpu, id) == nil)
		release_hold(&hold)
		completion_wait(queue.front(&empty.in_flight).completion)
		_, again := create(t, &empty, usage)
		testing.expect(t, again == placed, "the finished slot is free")
	}

	// Staging pages go once finished, but for two.
	Vast :: [3 << 20]u8
	vast := new(Vast)
	defer free(vast)
	big_desc := mln_gfx.Buffer_Desc {
		label = "big",
		usage = .Vertex,
		size  = size_of(Vast),
	}
	big, big_err := mln_gfx.gpu_create_buffer(g, &big_desc)
	testing.expect(t, big_err == nil)
	testing.expect(t, mln_gfx.gpu_write_buffer(g, big, 0, vast[:]) == nil)
	pages := len(gpu.staging.pages)
	hold_flush(t, &gpu, &hold)
	metal_gpu_retire(&gpu)
	testing.expect_value(t, len(gpu.staging.pages), pages)
	release_hold(&hold)
	testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil)
	testing.expect_value(t, len(gpu.staging.pages), pages - 1)

	// What destroyed planes keep: until the command buffers submitted
	// before finish, or at once without any.
	plane :: proc(
		t: ^testing.T,
		gpu: ^Metal_Gpu,
		released: ^MTL.SharedEvent,
		value: u64,
		loc := #caller_location,
	) -> mln_gfx.Texture_Id {
		image, image_err := metal_image_allocate(gpu.device.device, {1, 1})
		testing.expect(t, image_err == nil, loc = loc)
		metal_image_signal_release(&image, released, value)
		desc := target_desc({sampled = true})
		id, err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
		testing.expect(t, err == nil, loc = loc)
		mln_gfx.slot_map_get(&gpu.textures, id).keep_alive = mln_gfx.gpu_image_create(image, metal_image_destroy)
		return id
	}
	released := device.device->newSharedEvent()
	defer released->release()
	testing.expect(t, mln_gfx.gpu_destroy(g, plane(t, &gpu, released, 1)) == nil)
	testing.expect_value(t, released->signaledValue(), 1)
	hold_flush(t, &gpu, &hold)
	testing.expect(t, mln_gfx.gpu_destroy(g, plane(t, &gpu, released, 2)) == nil)
	metal_gpu_retire(&gpu)
	testing.expect_value(t, len(gpu.keep_alives), 1)
	testing.expect_value(t, released->signaledValue(), 1)
	release_hold(&hold)
	metal_gpu_flush_until(t, &gpu)
	testing.expect_value(t, len(gpu.keep_alives), 0)
	testing.expect_value(t, released->signaledValue(), 2)
	hold_flush(t, &gpu, &hold)
	testing.expect(t, mln_gfx.gpu_destroy(g, plane(t, &gpu, released, 3)) == nil)
	testing.expect_value(t, released->signaledValue(), 2)
	// Dropping the `Gpu` waits for what it submitted.
	completion := support.arc_clone(queue.front(&gpu.in_flight).completion)
	defer support.arc_release(completion)
	releaser := thread.create_and_start_with_poly_data(
	&hold,
	proc(hold: ^Hold) {
		// Gives the drop the time to end too early, if it doesn't wait.
		for _ in 0 ..< 10_000 {
			thread.yield()
		}
		release_hold(hold)
	},
	)
	metal_gpu_destroy(&gpu)
	testing.expect(t, completion_is_done(completion), "the last flush is done")
	thread.join(releaser)
	thread.destroy(releaser)
	testing.expect_value(t, released->signaledValue(), 3)
}

metal_gpu_flush_until :: proc(t: ^testing.T, gpu: ^Metal_Gpu, loc := #caller_location) {
	testing.expect(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done) == nil, loc = loc)
}

// The uniform and storage blocks of the windows test.
color_block := mln_gfx.Block {
	name    = "TestColor",
	size    = 16,
	members = {{name = "color", ty = mln_gfx.Member_Type_Vec4{}, offset = 0}},
}

// `metal_gpu_open_window`: each flush reads its own window of the uniform and
// storage buffers, which a write brings up to date once the flush that read
// it before is done.
@(test)
port__gpu__each_flush_reads_what_was_written_before_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	msl := vertices_msl("tint.color + colors[uboIndex].color")
	buffers := [2]mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&color_block, "tint", 1, .Fragment),
		mln_gfx.program_buffer_storage(&color_block, "colors", .Fragment),
	}
	program := mln_gfx.Program {
		name = "vertices",
		projection = .None,
		buffers = buffers[:],
		sources = {msl = &msl},
	}
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)
	shader, shader_err := mln_gfx.gpu_create_shader(g, &key)
	if !testing.expect(t, shader_err == nil, error_text(shader_err)) do return
	pipeline_desc := mln_gfx.Pipeline_Desc {
		shader = shader,
		state = fixed_state(),
		targets = {color = .Rgba8_Unorm, sample_count = 1},
	}
	pipeline, pipeline_err := mln_gfx.gpu_create_pipeline(g, &pipeline_desc)
	if !testing.expect(t, pipeline_err == nil, error_text(pipeline_err)) do return

	buffer :: proc(t: ^testing.T, g: ^mln_gfx.Gpu, usage: mln_gfx.Buffer_Usage, size: u64) -> mln_gfx.Buffer_Id {
		desc := mln_gfx.Buffer_Desc {
			label = "windows",
			usage = usage,
			size  = size,
		}
		id, err := mln_gfx.gpu_create_buffer(g, &desc)
		testing.expect(t, err == nil, error_text(err))
		return id
	}
	_ = buffer(t, g, .Uniform, 16) // so that the next ones don't start their page
	tint, colors := buffer(t, g, .Uniform, 16), buffer(t, g, .Storage, 512)
	indices := buffer(t, g, .Index, 12)
	index_values := [6]u16{9, 9, 0, 1, 2, 9}
	index_bytes := slice.to_bytes(index_values[:])
	testing.expect(t, mln_gfx.gpu_write_buffer(g, indices, 0, index_bytes[:4]) == nil)
	testing.expect(t, mln_gfx.gpu_write_buffer(g, indices, 4, index_bytes[4:]) == nil)
	geometry_desc := mln_gfx.Geometry_Desc {
		shader       = shader,
		index_buffer = indices,
	}
	geometry, geometry_err := mln_gfx.gpu_create_geometry(g, &geometry_desc)
	if !testing.expect(t, geometry_err == nil, error_text(geometry_err)) do return
	// The storage buffer's elements from the byte 256 on.
	entries := [2]mln_gfx.Bind_Group_Entry {
		mln_gfx.Bind_Group_Entry_Buffer{id = buffers[0].id, buffer = tint, offset = 0, size = 16},
		mln_gfx.Bind_Group_Entry_Buffer{id = buffers[1].id, buffer = colors, offset = 256, size = 48},
	}
	bindings_desc := mln_gfx.Bindings_Desc {
		label   = "windows",
		shader  = shader,
		entries = entries[:],
	}
	bindings, bindings_err := mln_gfx.gpu_create_bindings(g, &bindings_desc)
	if !testing.expect(t, bindings_err == nil, error_text(bindings_err)) do return
	testing.expect_value(t, mln_gfx.slot_map_get(&gpu.bindings, bindings).tags.elements, 3)

	// The checks see what the textures are for.
	state := mln_gfx.SAMPLER_STATE_DEFAULT
	sampler, _ := mln_gfx.gpu_create_sampler(g, state)
	usage_desc := target_desc({render_target = true})
	rendered, _ := mln_gfx.gpu_create_texture(g, &usage_desc)
	usage_desc = target_desc({sampled = true})
	sampled, _ := mln_gfx.gpu_create_texture(g, &usage_desc)
	with_texture := [3]mln_gfx.Bind_Group_Entry {
		entries[0],
		entries[1],
		mln_gfx.Bind_Group_Entry_Texture{slot = 0, texture = rendered, sampler = sampler},
	}
	bindings_desc.entries = with_texture[:]
	_, texture_err := mln_gfx.gpu_create_bindings(g, &bindings_desc)
	expect_text(t, texture_err, "windows: texture slot 0: a texture that isn't sampled")
	with_texture[2] = mln_gfx.Bind_Group_Entry_Texture {
		slot    = 0,
		texture = sampled,
		sampler = sampler,
	}
	_, texture_err = mln_gfx.gpu_create_bindings(g, &bindings_desc)
	testing.expect(t, texture_err == nil, error_text(texture_err))
	unrendered := clear_pass(sampled)
	_, unrendered_invalid := mln_gfx.gpu_begin_pass(g, &unrendered).(mln_gfx.Gpu_Error_Invalid)
	testing.expect(t, unrendered_invalid)

	color :: proc(red, green, blue: u8) -> [4]f32 {
		return {f32(red) / 255, f32(green) / 255, f32(blue) / 255, 0.5}
	}
	write :: proc(
		t: ^testing.T,
		g: ^mln_gfx.Gpu,
		buffer: mln_gfx.Buffer_Id,
		offset: u64,
		value: [4]f32,
		loc := #caller_location,
	) {
		value := value
		testing.expect(t, mln_gfx.gpu_write_buffer(g, buffer, offset, mem.ptr_to_bytes(&value)) == nil, loc = loc)
	}
	FRAMES :: 8
	targets: [FRAMES]mln_gfx.Texture_Id
	for &target in targets {
		desc := target_desc({render_target = true, copy_src = true})
		target_err: mln_gfx.Gpu_Error
		target, target_err = mln_gfx.gpu_create_texture(g, &desc)
		if !testing.expect(t, target_err == nil) do return
	}
	frame :: proc(
		t: ^testing.T,
		g: ^mln_gfx.Gpu,
		target: mln_gfx.Texture_Id,
		draw: ^mln_gfx.Draw,
		loc := #caller_location,
	) {
		pass := clear_pass(target)
		testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil, loc = loc)
		gpu := container_of(g, Metal_Gpu, "gpu")
		_, opened := mln_gfx.window_ring_opened(&gpu.windows, gpu.submitted + 1)
		testing.expect(t, opened, "a pass opens the flush's window", loc = loc)
		err := mln_gfx.gpu_draw(g, draw)
		testing.expect(t, err == nil, error_text(err), loc = loc)
		testing.expect(t, mln_gfx.gpu_end_pass(g) == nil, loc = loc)
		testing.expect(t, mln_gfx.gpu_flush(g, .No) == nil, loc = loc)
	}
	draw := mln_gfx.Draw {
		pipeline = pipeline,
		bindings = bindings,
		geometry = geometry,
		first_index = 2,
		index_count = 3,
		instance_count = 1,
		global_index = 1,
		dynamic_ = {depth_range = {0, 1}, scissor = {width = 4, height = 4}, line_width = 1},
	}

	// The first frame waits for `hold`, and the ones after for it.
	hold := Hold {
		event = device.device->newSharedEvent(),
		value = 1,
	}
	defer hold.event->release()
	testing.expect(t, metal_gpu_wait_before_using(&gpu, targets[0], hold.event, 1) == nil)
	write(t, g, tint, 0, color(10, 0, 0))
	write(t, g, colors, 256 + 16, color(0, 10, 0))
	write(t, g, colors, 256 + 32, color(0, 0, 100))
	frame(t, g, targets[0], &draw)
	// The same bytes again are no write, which would open the window.
	write(t, g, tint, 0, color(10, 0, 0))
	_, opened := mln_gfx.window_ring_opened(&gpu.windows, gpu.submitted + 1)
	testing.expect(t, !opened)
	write(t, g, tint, 0, color(20, 0, 0))
	frame(t, g, targets[1], &draw)
	draw.global_index = 2
	frame(t, g, targets[2], &draw)
	testing.expect_value(t, queue.len(gpu.in_flight), 3)

	// The fourth reads the window of the first, which it waits for.
	Releaser :: struct {
		hold:  ^Hold,
		write: sync.Sema,
	}
	releaser := Releaser {
		hold = &hold,
	}
	helper := thread.create_and_start_with_poly_data(&releaser, proc(releaser: ^Releaser) {
		sync.sema_wait(&releaser.write)
		release_hold(releaser.hold)
	})
	sync.sema_post(&releaser.write)
	write(t, g, tint, 0, color(40, 0, 0))
	testing.expect(t, completion_is_done(queue.front(&gpu.in_flight).completion), "the window's last flush is done")
	thread.join(helper)
	thread.destroy(helper)
	draw.global_index = 1
	frame(t, g, targets[3], &draw)
	// Frames without a write read the last one, in each window.
	for target in targets[4:7] {
		frame(t, g, target, &draw)
	}
	write(t, g, colors, 256 + 16, color(0, 80, 0))
	frame(t, g, targets[7], &draw)

	want := [FRAMES][4]u8 {
		{10, 10, 0, 255},
		{20, 10, 0, 255},
		{20, 0, 100, 255},
		{40, 10, 0, 255},
		{40, 10, 0, 255},
		{40, 10, 0, 255},
		{40, 10, 0, 255},
		{40, 80, 0, 255},
	}
	for target, i in targets {
		got := read_back(t, g, target, {x = 3, y = 3, size = {1, 1}})
		expect_texels(t, got, want[i][:])
	}
}

// The MSL of a fragment that reads a define and a texture.
shader_test_program :: proc(msl: ^mln_gfx.Msl_Source) -> mln_gfx.Program {
	return {name = "vertices", projection = .None, sources = {msl = msl}}
}

// `compile_shader`, and the functions of `metal_gpu_prepare_shader` that
// `metal_gpu_create_shader` takes.
@(test)
port__gpu__a_shader_takes_the_functions_prepared_for_its_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	testing.expect(t, mln_gfx.gpu_prepares_shaders(g))
	good := vertices_msl("float4(1.0)")
	bad := vertices_msl("no_such_color")
	msl := good
	program := shader_test_program(&msl)
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)

	// The program no longer compiles: only a prepared shader is made.
	job := mln_gfx.gpu_prepare_shader(g, &key)
	support.job_run(&job)
	testing.expect_value(t, len(gpu.prepared), 1)
	msl = bad
	shader, err := mln_gfx.gpu_create_shader(g, &key)
	testing.expect(t, err == nil, error_text(err))
	testing.expect_value(t, len(gpu.prepared), 0)
	made := mln_gfx.slot_map_get(&gpu.shaders, shader)
	testing.expect(t, made.vertex != nil && made.fragment != nil && made.program == &program)
	testing.expect_value(t, made.vertex->name()->odinString(), "vertices_vertex")
	testing.expect_value(t, made.fragment->name()->odinString(), "vertices_fragment")
	_, err = mln_gfx.gpu_create_shader(g, &key)
	testing.expect(t, strings.has_prefix(error_text(err), "vertices: "), error_text(err))
	testing.expect(t, strings.contains(error_text(err), "no_such_color"), error_text(err))

	// A prepared failure is the shader's.
	job = mln_gfx.gpu_prepare_shader(g, &key)
	support.job_run(&job)
	msl = good
	_, err = mln_gfx.gpu_create_shader(g, &key)
	testing.expect(t, strings.contains(error_text(err), "no_such_color"), error_text(err))
	// One prepared later replaces it, and a job that never ran leaves the
	// compile to `create_shader`.
	msl = bad
	job = mln_gfx.gpu_prepare_shader(g, &key)
	support.job_run(&job)
	job = mln_gfx.gpu_prepare_shader(g, &key)
	testing.expect_value(t, len(gpu.prepared), 1)
	msl = good
	_, err = mln_gfx.gpu_create_shader(g, &key)
	testing.expect(t, err == nil, error_text(err))
	support.job_discard(&job)
	// One of another key stays.
	other_program := shader_test_program(&good)
	other := mln_gfx.Shader_Key {
		program = &other_program,
	}
	defer mln_gfx.shader_key_destroy(&other)
	job = mln_gfx.gpu_prepare_shader(g, &other)
	support.job_run(&job)
	_, err = mln_gfx.gpu_create_shader(g, &key)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(gpu.prepared), 1)

	// How a source compiles.
	log_: Fake_Log
	defer strings.builder_destroy(&log_.text)
	fake := fake_create(&log_)
	defer fake->release()
	for fast in ([2]bool{true, false}) {
		msl.fast_math = fast
		_, err = compile_shader((^MTL.Device)(fake), &key)
		expect_text(t, err, "vertices: ")
	}
	expect_log(
		t,
		&log_,
		"library _2_4, fast math true, invariance true, 0 macros\n" +
		"library _2_4, fast math false, invariance true, 0 macros\n",
	)

	// A shader without one of its functions keeps none of them.
	function := NS.Object.alloc()->init()
	defer function->release()
	log_.made = function
	for name in ([2]string{"vertices_vertex", "vertices_fragment"}) {
		log_.function = name
		_, err = compile_shader((^MTL.Device)(fake), &key)
		missing := "vertices_fragment" if name == "vertices_vertex" else "vertices_vertex"
		expect_text(t, err, fmt.tprintf("vertices has no function %s", missing))
		testing.expect_value(t, function->retainCount(), 1)
		testing.expect_value(t, fake->retainCount(), 1)
	}

	// What a program must have.
	msl.vertex_main_function = "missing"
	_, err = mln_gfx.gpu_create_shader(g, &key)
	expect_text(t, err, "vertices has no function missing")
	msl = good
	msl.fragment_main_function = "missing"
	_, err = mln_gfx.gpu_create_shader(g, &key)
	expect_text(t, err, "vertices has no function missing")
	program.sources.msl = nil
	_, err = mln_gfx.gpu_create_shader(g, &key)
	expect_text(t, err, "vertices has no MSL")

	// A define of the key reaches the source, and a program may have no
	// fragment function.
	depth_only := mln_gfx.Msl_Source {
		vertex_main_function = "vertices_vertex",
		source               = "#ifndef TEST_DEFINE\n#error undefined\n#endif\nvertex float4 vertices_vertex(uint id [[vertex_id]] MLN_VERTEX_BINDINGS) { return float4(TEST_DEFINE 0.0); }",
	}
	defines := [1]string{"TEST_DEFINE"}
	program.sources.msl, program.defines = &depth_only, defines[:]
	_, err = mln_gfx.gpu_create_shader(g, &key)
	testing.expect(t, strings.contains(error_text(err), "undefined"), error_text(err))
	define, declared := mln_gfx.program_define(&program, "TEST_DEFINE")
	testing.expect(t, declared)
	defined := mln_gfx.shader_key_with_define(mln_gfx.shader_key_clone(&key), define)
	defer mln_gfx.shader_key_destroy(&defined)
	depth_only.source, _ = strings.replace(depth_only.source, "TEST_DEFINE 0.0", "0.0", 1, context.temp_allocator)
	shader, err = mln_gfx.gpu_create_shader(g, &defined)
	testing.expect(t, err == nil, error_text(err))
	testing.expect(t, mln_gfx.slot_map_get(&gpu.shaders, shader).fragment == nil)
}

// `shader_table`, `active_attributes` and `vertex_descriptor`: the
// indexes that a program's functions read their buffers, textures and
// attributes at.
@(test)
port__gpu__shader__tables_and_vertex_slots_follow_the_program :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	buffers := [3]mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&color_block, "shared", 1, .Both),
		mln_gfx.program_buffer_storage(&color_block, "drawn", .Vertex),
		mln_gfx.program_buffer_storage(&color_block, "painted", .Fragment),
	}
	textures := [4]mln_gfx.Program_Texture {
		{name = "sampled", stages = .Fragment},
		{name = "texels", read = .Texels, stages = .Vertex},
		{name = "compared", read = .Depth_Compare, stages = .Both},
		{name = "standing", stages = .Both, variants = mln_gfx.Variants_Standing{}},
	}
	attributes := [3]mln_gfx.Attribute {
		{name = "a_pos", format = .Float2},
		{name = "a_unread", format = .Float4},
		{name = "a_extra", format = .U_Byte4},
	}
	instanced := [1]mln_gfx.Attribute{{name = "a_instance", format = .Float}}
	program := mln_gfx.Program {
		name                = "tables",
		projection          = .None,
		buffers             = buffers[:],
		textures            = textures[:],
		attributes          = attributes[:],
		instance_attributes = instanced[:],
	}
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)
	index :: proc(buffer: mln_gfx.Program_Buffer) -> int {
		return mln_gfx.buffer_binding_index(buffer.id)
	}
	GLOBAL := int(mln_gfx.GLOBAL_INDEX_ID)
	for has_fragment in ([2]bool{true, false}) {
		table := shader_table(&key, has_fragment)
		defer shader_table_destroy(&table)
		want := make([dynamic]Shader_Table_Binding, context.temp_allocator)
		reads := make([dynamic]mln_gfx.Shader_Binding, context.temp_allocator)
		f := has_fragment
		append(&want, Shader_Table_Binding{Resource_Buffer(buffers[0].id), {index(buffers[0]), true, f}})
		append(&want, Shader_Table_Binding{Resource_Buffer(buffers[1].id), {index(buffers[1]), true, false}})
		append(&reads, mln_gfx.Shader_Binding_Buffer{buffers[0].id, 16})
		append(&reads, mln_gfx.Shader_Binding_Buffer{buffers[1].id, 16})
		if f {
			append(&want, Shader_Table_Binding{Resource_Buffer(buffers[2].id), {index(buffers[2]), false, true}})
			append(&reads, mln_gfx.Shader_Binding_Buffer{buffers[2].id, 16})
		}
		append(&want, Shader_Table_Binding{Resource_Global_Index{}, {GLOBAL, true, f}})
		if f {
			append(&want, Shader_Table_Binding{Resource_Texture(0), {0, false, true}})
			append(&want, Shader_Table_Binding{Resource_Sampler(0), {0, false, true}})
			append(&reads, mln_gfx.Shader_Binding_Texture{0, false})
		}
		append(&want, Shader_Table_Binding{Resource_Texture(1), {1, true, false}})
		append(&want, Shader_Table_Binding{Resource_Texture(2), {2, true, f}})
		append(&want, Shader_Table_Binding{Resource_Sampler(2), {2, true, f}})
		append(&reads, mln_gfx.Shader_Binding_Texture{1, false})
		append(&reads, mln_gfx.Shader_Binding_Texture{2, true})
		testing.expectf(t, slice.equal(table.bindings[:], want[:]), "%v != %v", table.bindings, want)
		testing.expectf(t, slice.equal(table.reads[:], reads[:]), "%v != %v", table.reads, reads)
	}

	layout :: proc(
		step: mln_gfx.Vertex_Step,
		stride: u32,
		attributes: ..mln_gfx.Vertex_Attribute,
	) -> mln_gfx.Vertex_Buffer_Layout {
		made := mln_gfx.Vertex_Buffer_Layout {
			stride     = stride,
			step       = step,
			attributes = make([dynamic]mln_gfx.Vertex_Attribute, context.temp_allocator),
		}
		append(&made.attributes, ..attributes)
		return made
	}
	layouts := [3]mln_gfx.Vertex_Buffer_Layout {
		layout(.Vertex, 16, {location = 1, format = .Float4, offset = 0}),
		layout(
			.Vertex,
			20,
			{location = 0, format = .Float2, offset = 4},
			{location = 2, format = .U_Byte4, offset = 12},
		),
		layout(.Instance, 8, {location = 3, format = .Float, offset = 4}),
	}
	refs := [3]^mln_gfx.Vertex_Buffer_Layout{&layouts[0], &layouts[1], &layouts[2]}
	first, has_first := first_vertex_buffer(&program)
	testing.expect(t, has_first)
	descriptor, indices, err := vertex_descriptor(&program, 0b1101, refs[:])
	if !testing.expect(t, err == nil, error_text(err)) do return
	defer descriptor->release()
	defer delete(indices, context.allocator)
	testing.expectf(t, slice.equal(indices, []Maybe(int){nil, first + 1, first + 2}), "%v past %d", indices, first)
	expect_attribute :: proc(
		t: ^testing.T,
		descriptor: ^MTL.VertexDescriptor,
		location: int,
		format: MTL.VertexFormat,
		offset, buffer: int,
		loc := #caller_location,
	) {
		attribute := descriptor->attributes()->objectAtIndexedSubscript(NS.UInteger(location))
		testing.expect_value(t, attribute->format(), format, loc = loc)
		testing.expect_value(t, attribute->offset(), NS.UInteger(offset), loc = loc)
		testing.expect_value(t, attribute->bufferIndex(), NS.UInteger(buffer), loc = loc)
	}
	expect_attribute(t, descriptor, 0, .Float2, 4, first + 1)
	expect_attribute(t, descriptor, 1, .Invalid, 0, 0)
	expect_attribute(t, descriptor, 2, .UChar4, 12, first + 1)
	expect_attribute(t, descriptor, 3, .Float, 4, first + 2)
	by_vertex := descriptor->layouts()->objectAtIndexedSubscript(NS.UInteger(first + 1))
	testing.expect_value(t, by_vertex->stride(), 20)
	testing.expect_value(t, by_vertex->stepFunction(), MTL.VertexStepFunction.PerVertex)
	testing.expect_value(t, by_vertex->stepRate(), 1)
	by_instance := descriptor->layouts()->objectAtIndexedSubscript(NS.UInteger(first + 2))
	testing.expect_value(t, by_instance->stride(), 8)
	testing.expect_value(t, by_instance->stepFunction(), MTL.VertexStepFunction.PerInstance)

	expect_error :: proc(
		t: ^testing.T,
		program: ^mln_gfx.Program,
		layouts: []^mln_gfx.Vertex_Buffer_Layout,
		want: string,
		loc := #caller_location,
	) {
		descriptor, indices, err := vertex_descriptor(program, max(u32), layouts)
		testing.expect(t, descriptor == nil && indices == nil, loc = loc)
		expect_text(t, err, want, loc)
	}
	past := layout(.Vertex, 4, {location = 4, format = .Float, offset = 0})
	expect_error(t, &program, {&past}, "tables has no Vertex attribute at 4")
	stepped := layout(.Instance, 4, {location = 0, format = .Float2, offset = 0})
	expect_error(t, &program, {&layouts[0], &stepped}, "tables has no Instance attribute at 0")
	many := make([]^mln_gfx.Vertex_Buffer_Layout, MAX_BUFFERS - first + 1, context.temp_allocator)
	slice.fill(many, &layouts[1])
	expect_error(
		t,
		&program,
		many,
		fmt.tprintf("tables: vertex buffer slot %d past Metal's buffer indexes", MAX_BUFFERS - first),
	)
	most, most_indices, most_err := vertex_descriptor(&program, max(u32), many[:len(many) - 1])
	testing.expect(t, most_err == nil)
	testing.expect_value(t, most_indices[len(most_indices) - 1], MAX_BUFFERS - 1)
	most->release()
	delete(most_indices, context.allocator)

	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	msl := mln_gfx.Msl_Source {
		vertex_main_function = "reads",
		source               = "vertex float4 reads(VertexStage in [[stage_in]] MLN_VERTEX_BINDINGS) { return float4(in.a_pos, float(in.a_extra.x), in.a_instance); }",
	}
	reading := program
	reading.buffers, reading.textures, reading.sources = nil, nil, {
			msl = &msl,
		}
	reading_key := mln_gfx.Shader_Key {
		program = &reading,
	}
	defer mln_gfx.shader_key_destroy(&reading_key)
	functions, functions_err := compile_shader(device.device, &reading_key)
	if !testing.expect(t, functions_err == nil, error_text(functions_err)) do return
	defer functions.vertex->release()
	testing.expect_value(t, active_attributes(functions.vertex), 0b1101)

	// Geometry binds the slots that the shader reads.
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	shader, shader_err := mln_gfx.gpu_create_shader(g, &reading_key)
	if !testing.expect(t, shader_err == nil, error_text(shader_err)) do return
	ids: [4]mln_gfx.Buffer_Id
	for &id, i in ids {
		buffer_desc := mln_gfx.Buffer_Desc {
			label = "geometry",
			usage = .Index if i == 3 else .Vertex,
			size  = 64,
		}
		buffer_err: mln_gfx.Gpu_Error
		id, buffer_err = mln_gfx.gpu_create_buffer(g, &buffer_desc)
		testing.expect(t, buffer_err == nil)
	}
	vertex_buffers := [3]mln_gfx.Vertex_Buffer_Binding {
		{layout = refs[0], slice = {buffer = ids[0], offset = 4}},
		{layout = refs[1], slice = {buffer = ids[1], offset = 8}},
		{layout = refs[2], slice = {buffer = ids[2], offset = 12}},
	}
	geometry_desc := mln_gfx.Geometry_Desc {
		shader         = shader,
		vertex_buffers = vertex_buffers[:],
		index_buffer   = ids[3],
	}
	made, made_err := mln_gfx.gpu_create_geometry(g, &geometry_desc)
	if !testing.expect(t, made_err == nil, error_text(made_err)) do return
	geometry := mln_gfx.slot_map_get(&gpu.geometries, made)
	testing.expect_value(t, len(geometry.vertex_buffers), 2)
	first = first_vertex_buffer(&reading) or_else -1
	for vb, i in geometry.vertex_buffers {
		bound := mln_gfx.slot_map_get(&gpu.buffers, ids[i + 1])
		testing.expect(t, bound.offset != 0 && vb.buffer == bound.buffer)
		testing.expect_value(t, vb.base, bound.offset)
		testing.expect_value(t, vb.index, first + 1 + i)
		testing.expect_value(t, vb.offset, 8 + 4 * i)
		testing.expect_value(t, vb.stride, 20 if i == 0 else 8)
		testing.expect_value(t, vb.step, mln_gfx.Vertex_Step.Vertex if i == 0 else .Instance)
	}
	ib := mln_gfx.slot_map_get(&gpu.buffers, ids[3])
	testing.expect(t, geometry.index_buffer == ib.buffer && ib.offset != 0)
	testing.expect_value(t, geometry.index_offset, ib.offset)
	testing.expect_value(t, geometry.tags.ranges.indices, 32)
	testing.expect_value(t, geometry.tags.ranges.instances, 6)
	// A pipeline and geometry of the same layouts have the same tag, and those
	// of other layouts another.
	pipeline_desc := mln_gfx.Pipeline_Desc {
		shader = shader,
		vertex_buffers = layouts[1:],
		state = fixed_state(),
		targets = {depth_stencil = .Depth32_Float, sample_count = 1},
	}
	fewer, fewer_err := mln_gfx.gpu_create_pipeline(g, &pipeline_desc)
	if !testing.expect(t, fewer_err == nil, error_text(fewer_err)) do return
	testing.expect(t, mln_gfx.slot_map_get(&gpu.pipelines, fewer).tags.layout != geometry.tags.layout)
	pipeline_desc.vertex_buffers = layouts[:]
	same, same_err := mln_gfx.gpu_create_pipeline(g, &pipeline_desc)
	if !testing.expect(t, same_err == nil, error_text(same_err)) do return
	testing.expect_value(t, mln_gfx.slot_map_get(&gpu.pipelines, same).tags.layout, geometry.tags.layout)
	geometry_desc.vertex_buffers = vertex_buffers[1:]
	made, made_err = mln_gfx.gpu_create_geometry(g, &geometry_desc)
	testing.expect(t, made_err == nil, error_text(made_err))
	testing.expect_value(
		t,
		mln_gfx.slot_map_get(&gpu.geometries, made).tags.layout,
		mln_gfx.slot_map_get(&gpu.pipelines, fewer).tags.layout,
	)
	missing := geometry_desc
	missing.index_buffer = {}
	_, made_err = mln_gfx.gpu_create_geometry(g, &missing)
	expect_text(t, made_err, "buffer")
}

// A `Metal_Gpu` keeps memory of the allocator it was made with only, whatever
// the caller's `context.allocator` is: a frame made from an arena's scope
// must not outlive it.
@(test)
port__gpu__what_a_gpu_keeps_is_from_its_own_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	own := context.allocator
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device, own)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	msl := vertices_msl("tint.color")
	buffers := [1]mln_gfx.Program_Buffer{mln_gfx.program_buffer_uniform(&color_block, "tint", 1, .Fragment)}
	program := shader_test_program(&msl)
	program.buffers = buffers[:]
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)

	context.allocator = runtime.panic_allocator()
	job := mln_gfx.gpu_prepare_shader(g, &key)
	support.job_run(&job)
	shader, shader_err := mln_gfx.gpu_create_shader(g, &key)
	if !testing.expect(t, shader_err == nil, error_text(shader_err)) do return
	pipeline_desc := mln_gfx.Pipeline_Desc {
		shader = shader,
		state = fixed_state(),
		targets = {color = .Rgba8_Unorm, sample_count = 1},
	}
	pipeline, pipeline_err := mln_gfx.gpu_create_pipeline(g, &pipeline_desc)
	testing.expect(t, pipeline_err == nil, error_text(pipeline_err))
	tint_desc := mln_gfx.Buffer_Desc {
		label = "tint",
		usage = .Uniform,
		size  = 16,
	}
	tint, _ := mln_gfx.gpu_create_buffer(g, &tint_desc)
	index_desc := mln_gfx.Buffer_Desc {
		label = "indices",
		usage = .Index,
		size  = 8,
	}
	indices, _ := mln_gfx.gpu_create_buffer(g, &index_desc)
	entries := [1]mln_gfx.Bind_Group_Entry {
		mln_gfx.Bind_Group_Entry_Buffer{id = buffers[0].id, buffer = tint, offset = 0, size = 16},
	}
	bindings_desc := mln_gfx.Bindings_Desc {
		label   = "kept",
		shader  = shader,
		entries = entries[:],
	}
	bindings, bindings_err := mln_gfx.gpu_create_bindings(g, &bindings_desc)
	testing.expect(t, bindings_err == nil, error_text(bindings_err))
	geometry_desc := mln_gfx.Geometry_Desc {
		shader       = shader,
		index_buffer = indices,
	}
	geometry, geometry_err := mln_gfx.gpu_create_geometry(g, &geometry_desc)
	testing.expect(t, geometry_err == nil, error_text(geometry_err))
	target_desc_ := target_desc({render_target = true, copy_src = true})
	target, _ := mln_gfx.gpu_create_texture(g, &target_desc_)
	values := [4]f32{0, 1, 0, 1}
	index_values := [4]u16{0, 1, 2, 0}
	testing.expect(t, mln_gfx.gpu_write_buffer(g, tint, 0, mem.ptr_to_bytes(&values)) == nil)
	testing.expect(t, mln_gfx.gpu_write_buffer(g, indices, 0, slice.to_bytes(index_values[:])) == nil)
	pass := clear_pass(target)
	testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil)
	draw := mln_gfx.Draw {
		pipeline = pipeline,
		bindings = bindings,
		geometry = geometry,
		index_count = 3,
		instance_count = 1,
		dynamic_ = {depth_range = {0, 1}, scissor = {width = 4, height = 4}, line_width = 1},
	}
	testing.expect(t, mln_gfx.gpu_draw(g, &draw) == nil)
	testing.expect(t, mln_gfx.gpu_end_pass(g) == nil)
	got := read_back(t, g, target, {size = {1, 1}})
	expect_texels(t, got, {0, 255, 0, 255})
	_, in_use := mln_gfx.gpu_destroy(g, tint).(mln_gfx.Gpu_Error_In_Use)
	testing.expect(t, in_use)
	for resource in ([]mln_gfx.Resource_Id{geometry, bindings, pipeline, shader, tint, indices, target}) {
		testing.expect(t, mln_gfx.gpu_destroy(g, resource) == nil)
	}
}

// `device_make`, `device_from_raw`, and what a device's clones share.
@(test)
port__device__a_device_is_picked_wrapped_and_shared :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	all := MTL.CopyAllDevices()
	defer all->release()
	count := int(all->count())
	if !testkit.require_metal(t, count > 0) do return
	for index in ([2]int{count, -1}) {
		_, past := device_make(index)
		if !testing.expect(t, past != nil) do return
		testing.expect_value(t, past.kind, mln_gfx.Error_Kind.Not_Found)
		testing.expect_value(t, past.message, fmt.tprintf("adapter_index %d is past the %d GPUs", index, count))
	}
	last := (^MTL.Device)(all->objectAtIndex(NS.UInteger(count - 1)))
	device, err := device_make(count - 1)
	if !testing.expect(t, err == nil) do return
	defer device_destroy(&device)
	testing.expect(t, device.device == last)
	testing.expect(t, !device.host_queue)
	name := device_name(&device)
	defer delete(name)
	testing.expect_value(t, name, last->name()->odinString())

	_, no_device := device_from_raw(nil, device.queue)
	if !testing.expect(t, no_device != nil) do return
	testing.expect_value(t, no_device.kind, mln_gfx.Error_Kind.Invalid_Argument)
	testing.expect_value(t, no_device.message, "the Metal device must not be null")
	queues := device.queue->retainCount()
	hosts, hosts_err := device_from_raw(last, device.queue)
	if !testing.expect(t, hosts_err == nil) do return
	testing.expect(t, hosts.host_queue && hosts.queue == device.queue)
	testing.expect_value(t, device.queue->retainCount(), queues + 1)
	clone := device_clone(&hosts)
	testing.expect(t, clone.host_queue)
	testing.expect_value(t, device.queue->retainCount(), queues + 2)
	own, own_err := device_from_raw(last, nil)
	testing.expect(t, own_err == nil && !own.host_queue)
	testing.expect(t, own.queue != device.queue)
	device_destroy(&own)

	// The first reason the device was lost, which every clone sees.
	testing.expect(t, device_lost(&hosts) == nil)
	loss := device_loss(&clone)
	testing.expect(t, device_lost_set(loss, "first"))
	testing.expect(t, !device_lost_set(loss, "second"))
	support.arc_release(loss)
	device_destroy(&clone)
	device_destroy(&clone)
	testing.expect_value(t, device_lost(&hosts).? or_else "", "first")
	testing.expect(t, device_lost(&device) == nil)
	device_destroy(&hosts)
	testing.expect_value(t, device.queue->retainCount(), queues)

	// A device that makes no queue.
	log_: Fake_Log
	fake := fake_create(&log_)
	defer fake->release()
	_, no_queue := device_from_raw(fake, nil)
	if !testing.expect(t, no_queue != nil) do return
	testing.expect_value(t, no_queue.kind, mln_gfx.Error_Kind.Failed)
	testing.expect_value(t, no_queue.message, "Failed to create a Metal command queue")
	testing.expect_value(t, fake->retainCount(), 1)
}

// What images refuse.
@(test)
port__image__images_are_copyable_rgba8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	expect :: proc(t: ^testing.T, err: mln_gfx.Error, want: string, loc := #caller_location) {
		if !testing.expect(t, err != nil, loc = loc) do return
		testing.expect_value(t, err.message, want, loc = loc)
		testing.expect_value(t, err.kind, mln_gfx.Error_Kind.Invalid_Argument, loc = loc)
	}
	native := device.device
	modern := native->supportsFamily(.Apple3) || native->supportsFamily(.Mac2)
	side: u32 = 16384 if modern else 8192
	for size in ([4]mln_gfx.Size{{0, 1}, {1, 0}, {side + 1, 1}, {1, side + 1}}) {
		_, err := metal_image_allocate(native, size)
		expect(t, err, "invalid Metal image dimensions")
		_, _, err = metal_image_allocate_iosurface(native, size)
		expect(t, err, "invalid Metal image dimensions")
	}
	widest, widest_err := metal_image_allocate(native, {side, 1})
	testing.expect(t, widest_err == nil)
	testing.expect_value(t, widest.texture->width(), NS.UInteger(side))
	testing.expect_value(t, widest.texture->storageMode(), MTL.StorageMode.Private)
	testing.expect(t, widest.texture->usage() == {.RenderTarget, .ShaderRead, .ShaderWrite})
	metal_image_destroy(&widest)

	// Textures that aren't copyable 2D RGBA8.
	size := mln_gfx.Size{2, 2}
	for i in 0 ..< 5 {
		descriptor := texture_descriptor(.BGRA8Unorm if i == 0 else .RGBA8Unorm, size)
		defer descriptor->release()
		descriptor->setUsage({.RenderTarget})
		descriptor->setStorageMode(.Private)
		switch i {
		case 1:
			descriptor->setTextureType(._2DArray)
		case 2:
			descriptor->setTextureType(._2DMultisample)
			descriptor->setSampleCount(4)
		case 3:
			if !native->supportsFamily(.Apple1) {
				continue
			}
			descriptor->setStorageMode(.Memoryless)
		}
		texture := native->newTextureWithDescriptor(descriptor)
		if !testing.expect(t, texture != nil) do return
		defer texture->release()
		references := texture->retainCount()
		image, err := metal_image_make(texture)
		if i < 4 {
			expect(t, err, "expected a copyable 2D RGBA8Unorm Metal texture")
			testing.expect_value(t, texture->retainCount(), references)
			continue
		}
		testing.expect(t, err == nil)
		testing.expect_value(t, texture->retainCount(), references + 1)
		metal_image_destroy(&image)
		testing.expect_value(t, texture->retainCount(), references)
	}

	allocated, surface, err := metal_image_allocate_iosurface(native, size)
	if !testing.expect(t, err == nil) do return
	defer CF.Release(CF.TypeRef(surface))
	testing.expect_value(t, darwin.IOSurfaceGetWidth(surface), 2)
	testing.expect_value(t, darwin.IOSurfaceGetPixelFormat(surface), 0x5247_4241)
	testing.expect(t, allocated.texture->usage() == {.RenderTarget, .ShaderRead})
	metal_image_destroy(&allocated)
	surfaces := CF.GetRetainCount(CF.TypeRef(surface))
	io, io_err := io_surface_image_make(surface)
	testing.expect(t, io_err == nil)
	testing.expect_value(t, CF.GetRetainCount(CF.TypeRef(surface)), surfaces + 1)
	io_surface_image_destroy(&io)
	io_surface_image_destroy(&io)
	testing.expect_value(t, CF.GetRetainCount(CF.TypeRef(surface)), surfaces)
}

// `surface_target_present`: the drawable waits, is drawn over, read
// back and presented in this order, and an overlay's failure comes first.
@(test)
port__surface_target__a_frame_is_presented_after_its_overlay_or_reports_why_not :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	backend := renderer_backend_make(&device)
	defer renderer_backend_destroy(&backend)
	gpu := &backend.gpu
	g := &gpu.gpu
	NAMES := [?]string{"event", "drawable"}
	objects: [len(NAMES)]rawptr
	dummies(objects[:1])
	defer release_dummies(objects[:1])
	log_ := Fake_Log {
		objects = objects[:],
		names   = NAMES[:],
		status  = .Completed,
	}
	defer strings.builder_destroy(&log_.text)
	fake := fake_create(&log_)
	defer fake->release()
	layer := CA.MetalLayer.alloc()->init()
	defer layer->release()
	target := surface_target_make(&backend, layer_from_raw(layer), {4, 4}, true)
	defer surface_target_destroy(&target)
	overlay :: proc(fake: ^Fake) -> Overlay {
		return support.closure_create(fake, proc(env: rawptr, target: ^Overlay_Target) {
			fake := (^^Fake)(env)^
			same := rawptr(target.command_buffer) == rawptr(fake)
			size := NS.UInteger(target.size.width)
			fake_line(fake, "overlay %v %v", same, target.texture->width() == size && target.device != nil)
		})
	}
	for with_overlay in ([2]bool{false, true}) {
		if with_overlay {
			surface_target_set_overlay(&target, overlay(fake))
		}
		image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, g)
		if !testing.expect(t, begun) do return
		frame := &target.frame.?
		objects[1] = frame.drawable
		testing.expect(t, metal_gpu_wait_before_using(gpu, image.color, (^MTL.Event)(objects[0]), 5) == nil)
		gpu.frame = retained(MTL.CommandBuffer, fake)
		_, err := mln_gfx.frame_target_end_frame(&target.frame_target, g)
		testing.expect(t, err == nil)
		expect_log(
			t,
			&log_,
			"wait for event at 5\noverlay true true\npresent drawable\nhandler\ncommit\n" if with_overlay else "wait for event at 5\npresent drawable\nhandler\ncommit\n",
		)
		complete(&log_, fake)
		testing.expect(t, mln_gfx.slot_map_get(&gpu.textures, image.color) == nil)
	}

	// An overlay that has no command buffer fails a frame that is presented.
	own_queue := gpu.device.queue
	gpu.device.queue = (^MTL.CommandQueue)(fake)
	log_.refusals = 1
	{
		_, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, g)
		if !testing.expect(t, begun) do return
		objects[1] = (&target.frame.?).drawable
		_, err := mln_gfx.frame_target_end_frame(&target.frame_target, g)
		testing.expect_value(
			t,
			err.message if err != nil else "",
			"Encoding the overlay failed: the command queue gave no command buffer",
		)
		expect_log(t, &log_, "label frame\npresent drawable\nhandler\ncommit\n")
		complete(&log_, fake)
	}
	gpu.device.queue = own_queue

	// Frames that fail: with an overlay, then without.
	end :: proc(t: ^testing.T, target: ^Surface_Target, g: ^mln_gfx.Gpu, want: string, loc := #caller_location) {
		_, err := mln_gfx.frame_target_end_frame(&target.frame_target, g)
		if !testing.expect(t, err != nil, loc = loc) do return
		testing.expect_value(t, err.message, want, loc = loc)
		testing.expect_value(t, err.kind, mln_gfx.Error_Kind.Failed, loc = loc)
	}
	for with_overlay in ([2]bool{true, false}) {
		if !with_overlay {
			surface_target_set_overlay(&target, nil)
		}
		surface_target_request_readback(&target, gpu)
		image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, g)
		if !testing.expect(t, begun) do return
		pass := clear_pass(image.color)
		testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil)
		destroy_presents :: proc(gpu: ^Metal_Gpu) {
			for drawable in gpu.presents {
				drawable->release()
			}
			clear(&gpu.presents)
		}
		OPEN :: "a flush while a pass is open"
		end(
			t,
			&target,
			g,
			"Encoding the overlay failed: " + OPEN if with_overlay else "Presenting the frame failed: " + OPEN,
		)
		testing.expect(t, mln_gfx.gpu_end_pass(g) == nil)
		destroy_presents(gpu)
	}

	// A frame read back whose flush reports an earlier fault lets go of the
	// readback.
	surface_target_request_readback(&target, gpu)
	image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, g)
	if !testing.expect(t, begun) do return
	clear_ := clear_pass(image.color)
	testing.expect(t, mln_gfx.gpu_begin_pass(g, &clear_) == nil && mln_gfx.gpu_end_pass(g) == nil)
	metal_gpu_flush_until(t, gpu)
	gpu.submitted += 1
	queue.push_back(&gpu.in_flight, Metal_Gpu_In_Flight{gpu.submitted, faulted("earlier")})
	end(t, &target, g, "Presenting the frame failed: earlier")
	readbacks := 0
	it := mln_gfx.slot_map_values(&gpu.readbacks)
	for _ in mln_gfx.slot_map_values_next(&it) {
		readbacks += 1
	}
	testing.expect_value(t, readbacks, 0)
	_, has_pixels := surface_target_take_readback(&target)
	testing.expect(t, !has_pixels)

	// One whose own commands fail reports that.
	surface_target_request_readback(&target, gpu)
	image, begun = mln_gfx.frame_target_begin_frame(&target.frame_target, g)
	if !testing.expect(t, begun) do return
	clear_ = clear_pass(image.color)
	testing.expect(t, mln_gfx.gpu_begin_pass(g, &clear_) == nil && mln_gfx.gpu_end_pass(g) == nil)
	Late :: struct {
		gpu:     ^Metal_Gpu,
		commits: int,
		// Fails before the readback's own command buffer. Borrowed: valid
		// while it's in flight.
		fault:   ^Completion,
	}
	late := Late {
		gpu   = gpu,
		fault = support.arc_create(Completion{}, completion_destroy, support.process_allocator()),
	}
	gpu.before_commit = Before_Commit {
		call = proc(env: rawptr, command_buffer: ^MTL.CommandBuffer) {
			late := (^Late)(env)
			late.commits += 1
			if late.commits == 1 {
				late.gpu.submitted += 1
				queue.push_back(&late.gpu.in_flight, Metal_Gpu_In_Flight{late.gpu.submitted, late.fault})
			} else {
				completion_set(late.fault, "late")
			}
		},
		env = &late,
	}
	end(t, &target, g, "Reading the frame back failed: late")
	gpu.before_commit = {}
	testing.expect_value(t, late.commits, 2)
	mln_gfx.frame_target_tear_down(&target.frame_target, g)
	metal_gpu_flush_until(t, gpu)
}
