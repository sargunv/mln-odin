#+test
#+private file
package mln_engine

// The texture rings of a map's target: which targets have one, and an exported
// ring's frames through acquires, releases, discards, resizes and a restore.

@(require) import "core:testing" // feature: metal
@(require) import mln_gfx "mln:gfx" // feature: metal
import mln_style "mln:style"
@(require) import "mln:support/testkit" // feature: metal

// Free it with `map_destroy`. Outside the file's `when`, inside which it could
// not shadow map_tests_unified.odin's proc of the name.
@(require_results)
portable_map :: proc(size: mln_style.Size) -> Map {
	when HAS_ANY_BACKEND {
		return unified_portable_map(.Continuous, size)
	} else {
		return {}
	}
}

when HAS_ANY_BACKEND {
	expect_acquire_fails :: proc(t: ^testing.T, map_: ^Map, kind: mln_style.Error_Kind, loc := #caller_location) {
		frame, _, err := map_acquire_frame(map_)
		defer acquired_frame_destroy(&frame)
		unified_expect_kind(t, err, kind, loc)
	}

	expect_release_target_fails :: proc(
		t: ^testing.T,
		map_: ^Map,
		kind: mln_style.Error_Kind,
		loc := #caller_location,
	) {
		_, _, err := map_release_target(map_)
		unified_expect_kind(t, err, kind, loc)
	}

	// The caller owns the frame.
	@(require_results)
	acquire :: proc(t: ^testing.T, map_: ^Map, call, frame: string, loc := #caller_location) -> Acquired_Frame {
		acquired, ok, err := map_acquire_frame(map_)
		unified_unwrap(t, err, call, loc)
		if !ok {
			testing.fail_now(t, frame, loc)
		}
		return acquired
	}

	// Takes ownership of `frame`.
	release_read :: proc(t: ^testing.T, map_: ^Map, frame: Acquired_Frame, message: string, loc := #caller_location) {
		consumer := mln_gfx.Consumer_Sync {
			sync = {kind = .Cpu_Complete},
		}
		err := map_release_frame(map_, frame, consumer)
		defer release_frame_error_destroy(&err)
		if err != nil {
			unified_unwrap(t, err.error, message, loc)
		}
	}

	expect_texture_size :: proc(
		t: ^testing.T,
		frame: ^Acquired_Frame,
		size: mln_gfx.Size,
		message: string,
		loc := #caller_location,
	) {
		texture := acquired_frame_texture(frame)
		if testing.expect(t, texture != nil, message, loc = loc) {
			testing.expect_value(t, texture.size, size, loc)
		}
	}

	@(require_results)
	physical :: proc(
		t: ^testing.T,
		extent: ^Logical_Extent,
		message: string,
		loc := #caller_location,
	) -> mln_style.Size {
		size, ok := logical_extent_physical_size(extent)
		if !ok {
			testing.fail_now(t, message, loc)
		}
		return size
	}

	@(test)
	map__tests__rings__non_ring_targets_reject_ring_operations :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, unified_has_device()) do return
		map_ := portable_map({32, 32})
		defer map_destroy(&map_)
		expect_absent(t, map_ring_plan(&map_))
		testing.expect_value(t, map_acquired_frames(&map_), 0)
		expect_acquire_fails(t, &map_, .Invalid_State)
		expect_release_target_fails(t, &map_, .Invalid_State)
		unified_expect_kind(
			t,
			map_restore_exported(&map_, Logical_Extent{size = {32, 32}, scale_factor = 1.0}),
			.Invalid_State,
		)

		unified_unwrap(
			t,
			map_set_target(&map_, Map_Target_Offscreen{size = {32, 32}, device = nil}),
			"attach offscreen",
		)
		expect_absent(t, map_ring_plan(&map_))
		expect_acquire_fails(t, &map_, .Unsupported)
		expect_release_target_fails(t, &map_, .Unsupported)
		unified_expect_kind(
			t,
			map_restore_exported(&map_, Logical_Extent{size = {32, 32}, scale_factor = 1.0}),
			.Unsupported,
		)
	}

	@(test)
	map__tests__rings__exported_ring_renders_resizes_with_held_frames_and_restores :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, unified_has_device()) do return
		kinds: mln_gfx.Export_Kinds
		for kind in mln_gfx.EXPORT_KIND_BY_PREFERENCE {
			kinds += {kind}
		}
		dma_buf_formats := make([dynamic]mln_gfx.Dma_Buf_Format)
		append(
			&dma_buf_formats,
			mln_gfx.Dma_Buf_Format{fourcc = mln_gfx.DRM_FORMAT_ABGR8888, modifier = mln_gfx.DRM_FORMAT_MOD_LINEAR},
		)
		ring := mln_gfx.Exported_Ring {
			depth                         = 2,
			kinds                         = kinds,
			dma_buf_formats               = dma_buf_formats,
			android_hardware_buffer_usage = 0,
			keep_depth                    = false,
		}
		map_ := portable_map({32, 32})
		defer map_destroy(&map_)
		target := Map_Target_Exported {
			size                = {32, 32},
			ring                = ring,
			device              = nil,
			producer_sync_kinds = mln_gfx.SYNC_KINDS_NONE,
		}
		if err := map_set_target(&map_, target); err != nil {
			if err.kind == .Unsupported {
				return
			}
			unified_unwrap(t, err, "attach exported ring")
		}

		plan, has_plan := map_ring_plan(&map_)
		if !has_plan {
			testing.fail_now(t, "exported ring plan")
		}
		testing.expect_value(t, plan.depth, 2)
		testing.expect(t, plan.export_kind != nil)
		testing.expect(t, .Cpu_Complete in plan.consumer)
		{
			frame, ok, err := map_acquire_frame(&map_)
			defer acquired_frame_destroy(&frame)
			unified_unwrap(t, err, "empty acquire")
			testing.expect(t, !ok)
		}

		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil, "load style")
		rendered := unified_render(t, &map_, .If_Changed, .Rendered, "render frame 1")
		held := acquire(t, &map_, "acquire 1", "frame 1")
		testing.expect_value(t, held.slot, 0)
		testing.expect_value(t, map_acquired_frames(&map_), 1)
		testing.expect_value(t, held.result.frame_generation, rendered)
		expect_texture_size(t, &held, {32, 32}, "exported texture")
		if tex := acquired_frame_texture(&held); tex != nil {
			_, exported := tex.kind.(mln_gfx.Exported_Image)
			testing.expect(t, exported)
		}

		// Resizing with a fractional f64 scale preserves f64 precision in the extent and physical allocation.
		unified_unwrap(
			t,
			map_resize(&map_, Logical_Extent{size = {65, 36}, scale_factor = 1.3}),
			"resize exported ring",
		)
		extent := unified_extent(&map_)
		testing.expect_value(t, extent.scale_factor, 1.3)
		expected_physical := physical(t, &extent, "reported physical size")
		testing.expect_value(t, expected_physical, {85, 47})
		testing.expect_value(t, map_acquired_frames(&map_), 1)

		unified_render(t, &map_, .If_Changed, .Rendered, "render resized")
		next := acquire(t, &map_, "acquire resized", "resized frame")
		testing.expect_value(t, next.slot, 1)
		expect_texture_size(t, &next, {expected_physical.width, expected_physical.height}, "resized texture")
		testing.expect_value(t, map_acquired_frames(&map_), 2)

		// All slots held -> render returns Target_Not_Ready.
		unified_render(t, &map_, .Force, .Target_Not_Ready, "render full")

		// Discarding the retired slot 0 does NOT quarantine slot 0's new-size image.
		{
			err := map_discard_frame(&map_, held)
			held = {}
			defer discard_frame_error_destroy(&err)
			if err != nil {
				unified_unwrap(t, err.error, "discard retired frame")
			}
		}
		testing.expect_value(t, map_acquired_frames(&map_), 1)

		unified_render(t, &map_, .Force, .Rendered, "render into slot 0")
		reused_frame := acquire(t, &map_, "acquire reused", "reused frame")
		testing.expect_value(t, reused_frame.slot, 0)
		expect_texture_size(t, &reused_frame, {expected_physical.width, expected_physical.height}, "reused texture")

		// Releasing target while frames are held fails with Invalid_State.
		expect_release_target_fails(t, &map_, .Invalid_State)

		release_read(t, &map_, next, "release slot 1")
		release_read(t, &map_, reused_frame, "release slot 0")
		testing.expect_value(t, map_acquired_frames(&map_), 0)

		// Release exported images -> render returns Target_Not_Ready; map_restore_exported resumes rendering.
		{
			_, ok, err := map_release_target(&map_)
			unified_unwrap(t, err, "release exported target")
			testing.expect(t, !ok)
		}
		unified_render(t, &map_, .Force, .Target_Not_Ready, "render released")

		unified_unwrap(
			t,
			map_restore_exported(&map_, Logical_Extent{size = {65, 24}, scale_factor = 1.3}),
			"restore exported",
		)
		restored_extent := unified_extent(&map_)
		testing.expect_value(t, restored_extent.scale_factor, 1.3)
		restored_expected := physical(t, &restored_extent, "restored physical size")
		testing.expect_value(t, restored_expected, {85, 31})
		unified_render(t, &map_, .If_Changed, .Rendered, "render restored")
		frame := acquire(t, &map_, "acquire restored", "restored frame")
		expect_texture_size(t, &frame, {restored_expected.width, restored_expected.height}, "restored texture")
		release_read(t, &map_, frame, "release restored")
	}
}
