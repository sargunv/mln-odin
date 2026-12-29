#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"

import mln_gfx "mln:gfx"
import "mln:support/testkit"

@(test)
draw__uniform_buffer__tests__unchanged_uniform_writes_are_skipped_until_data_or_failure_changes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			array := uniform_buffer_array_make()
			defer uniform_buffer_array_destroy(&array)
			data := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}
			changed := [8]u8{9, 2, 3, 4, 5, 6, 7, 8}
			device := &context_.device

			_ = uniform_buffer_array_write_uniform(&array, gpu, mln_gfx.PAINT_PARAMS_ID, data[:], device)
			testing.expect_value(t, device.stats.num_uniform_updates, 1)

			// Identical write is skipped.
			_ = uniform_buffer_array_write_uniform(&array, gpu, mln_gfx.PAINT_PARAMS_ID, data[:], device)
			testing.expect_value(t, device.stats.num_uniform_updates, 1)

			// Different bytes write again.
			_ = uniform_buffer_array_write_uniform(&array, gpu, mln_gfx.PAINT_PARAMS_ID, changed[:], device)
			testing.expect_value(t, device.stats.num_uniform_updates, 2)

			// Invalidating after a failed submission forces a rewrite of the same bytes.
			draw_context_write_dynamic_vertices_again(context_)
			_ = uniform_buffer_array_write_uniform(&array, gpu, mln_gfx.PAINT_PARAMS_ID, changed[:], device)
			testing.expect_value(t, device.stats.num_uniform_updates, 3)

			// Storage buffers are not deduplicated here.
			uniform_buffer_array_write_storage(&array, gpu, mln_gfx.PAINT_PARAMS_ID, changed[:], device)
			after_first_storage := device.stats.num_uniform_updates
			uniform_buffer_array_write_storage(&array, gpu, mln_gfx.PAINT_PARAMS_ID, changed[:], device)
			testing.expect_value(t, device.stats.num_uniform_updates, after_first_storage + 1)
		},
	)
}

// A write is skipped only where its own slot holds its bytes, and leaves the
// bytes that the next one is compared with.
@(test)
port__draw__uniform_buffer__each_slot_remembers_its_own_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			FIRST :: mln_gfx.PAINT_PARAMS_ID
			SECOND :: mln_gfx.PROJECTION_ID
			array := uniform_buffer_array_make()
			defer uniform_buffer_array_destroy(&array)
			device := &context_.device
			a := [2]u32{1, 2}
			b := [2]u32{3, 4}
			bytes_a, bytes_b := slice.reinterpret([]u8, a[:]), slice.reinterpret([]u8, b[:])
			bytes_of :: proc(gpu: ^mln_gfx.Gpu, buffer: ^Buffer) -> []u8 {
				return fake_gpu_buffer_bytes(container_of(gpu, Fake_Gpu, "gpu"), buffer.id)[:8]
			}

			testing.expect(t, uniform_buffer_array_get(&array, FIRST) == nil)
			_ = uniform_buffer_array_write_pod(&array, gpu, FIRST, &a, device)
			_ = uniform_buffer_array_write_pod(&array, gpu, SECOND, &b, device)
			testing.expect_value(t, device.stats.num_uniform_updates, 2)
			// The bytes that the other slot holds.
			_ = uniform_buffer_array_write_pod(&array, gpu, SECOND, &a, device)
			testing.expect_value(t, device.stats.num_uniform_updates, 3)
			testing.expect(t, slice.equal(bytes_of(gpu, uniform_buffer_array_get(&array, SECOND)), bytes_a))
			_ = uniform_buffer_array_write_pod(&array, gpu, SECOND, &a, device)
			testing.expect_value(t, device.stats.num_uniform_updates, 3)
			testing.expect(t, slice.equal(bytes_of(gpu, uniform_buffer_array_get(&array, FIRST)), bytes_a))

			// A storage buffer in the slot takes its bytes with it.
			uniform_buffer_array_write_storage(&array, gpu, SECOND, bytes_b, device)
			testing.expect_value(t, len(array.uniform_bytes), 1)
			testing.expect_value(t, uniform_buffer_array_get(&array, SECOND).usage, mln_gfx.Buffer_Usage.Storage)
			_ = uniform_buffer_array_write_uniform(&array, gpu, SECOND, bytes_b, device)
			testing.expect_value(t, uniform_buffer_array_get(&array, SECOND).usage, mln_gfx.Buffer_Usage.Uniform)

			// After a failure, whether a write reached its buffer isn't known.
			resources_device_fail(device, "a test's failure")
			_ = uniform_buffer_array_write_pod(&array, gpu, FIRST, &b, device)
			before := device.stats.num_uniform_updates
			_ = uniform_buffer_array_write_pod(&array, gpu, FIRST, &b, device)
			testing.expect_value(t, device.stats.num_uniform_updates, before + 1)
		},
	)
}

// The array's epoch changes when it makes or replaces a buffer, which it says,
// and not when it writes over one.
@(test)
port__draw__uniform_buffer__the_epoch_changes_with_the_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			array := uniform_buffer_array_make()
			defer uniform_buffer_array_destroy(&array)
			device := &context_.device
			small: [8]u8
			large: [16]u8
			testing.expect_value(t, array.epoch, 0)
			testing.expect(t, !uniform_buffer_array_write_uniform(&array, gpu, 0, small[:], device))
			made := array.epoch
			testing.expect(t, made != 0)
			small[0] = 1
			testing.expect(t, !uniform_buffer_array_write_uniform(&array, gpu, 0, small[:], device))
			testing.expect_value(t, array.epoch, made)
			testing.expect(t, uniform_buffer_array_write_uniform(&array, gpu, 0, large[:], device))
			replaced := array.epoch
			testing.expect(t, replaced != made)
			testing.expect_value(t, uniform_buffer_array_get(&array, 0).size, 16)
			// A smaller write fits.
			testing.expect(t, !uniform_buffer_array_write_uniform(&array, gpu, 0, small[:], device))
			testing.expect_value(t, array.epoch, replaced)
		},
	)
}
