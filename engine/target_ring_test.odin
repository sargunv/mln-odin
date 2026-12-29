#+test
#+private file
package mln_engine

import "core:os"
import "core:slice"
import "core:strings"
@(require) import "core:sys/posix" // Unix
import "core:testing"
import "core:thread"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

published :: proc(frame_generation: u64) -> Published_Frame {
	return {
		result = Frame_Result {
			disposition = .Rendered,
			origin = u64(0),
			map_update_generation = frame_generation,
			generation = 1,
			frame_generation = frame_generation,
			needs_repaint = false,
			view = nil,
			mode = .Full,
			transform = nil,
		},
		sync = mln_gfx.Producer_Sync_Queue_Order{},
		texture = nil,
	}
}

// The slot that a frame may render into; without one, the test fails.
expect_slot :: proc(t: ^testing.T, ring: ^Ring_State, loc := #caller_location) -> int {
	slot, ok := ring_state_pick_slot(ring, true).(int)
	testing.expect(t, ok, "expected slot", loc = loc)
	return slot
}

// Acquires the newest frame and destroys it; without one, the test fails with
// `message`.
acquire_slot :: proc(t: ^testing.T, ring: ^Ring_State, message: string, loc := #caller_location) -> int {
	slot, frame, ok := ring_state_acquire_newest(ring)
	defer published_frame_destroy(&frame)
	testing.expect(t, ok, message, loc = loc)
	return slot
}

when ODIN_OS == .Windows {
	// Descriptors are only numbers here.
	NUMBER :: platform.FD(7)

	make_fd :: proc(t: ^testing.T, loc := #caller_location) -> ^mln_gfx.Shared_Fd {
		return mln_gfx.shared_fd_create(NUMBER)
	}

	duplicates :: proc(fd: platform.FD) -> bool {
		return fd == NUMBER
	}
} else {
	// A pipe's reading end, whose writing end is closed.
	make_fd :: proc(t: ^testing.T, loc := #caller_location) -> ^mln_gfx.Shared_Fd {
		ends: [2]posix.FD
		testing.expect(t, posix.pipe(&ends) == .OK, "pipe", loc = loc)
		posix.close(ends[1])
		return mln_gfx.shared_fd_create(ends[0])
	}

	// Whether `fd` is still open.
	duplicates :: proc(fd: posix.FD) -> bool {
		duplicate := posix.dup(fd)
		if duplicate == -1 {
			return false
		}
		posix.close(duplicate)
		return true
	}
}

// A frame that owns a descriptor is read and destroyed on another thread.
@(test)
target__ring__tests__acquired_frame_is_send :: proc(t: ^testing.T) {
	testkit.begin(t)
	Moved :: struct {
		frame:     Acquired_Frame, // Owned by the thread once it starts.
		slot:      int,
		fd_opened: bool,
	}
	sync_fd := make_fd(t)
	defer support.arc_release(sync_fd)
	pub_frame := published(1)
	pub_frame.sync = support.arc_clone(sync_fd)
	moved := Moved {
		frame     = acquired_frame_make(1, 2, pub_frame, mln_gfx.Sync_Kinds{.Sync_Fd}),
		slot      = -1,
		fd_opened = false,
	}
	consumer := thread.create_and_start_with_poly_data(&moved, proc(moved: ^Moved) {
			moved.slot = moved.frame.slot
			fd, ok := acquired_frame_producer_sync_fd(&moved.frame)
			moved.fd_opened = ok && duplicates(fd)
			acquired_frame_destroy(&moved.frame)
		}, context)
	thread.join(consumer)
	thread.destroy(consumer)
	testing.expect_value(t, moved.slot, 2)
	testing.expect(t, moved.fd_opened)
	// The frame's drop released its own reference alone.
	testing.expect(t, duplicates(sync_fd.raw))
}

@(test)
target__ring__tests__picks_empty_slots_then_overwrites_oldest_and_acquires_newest :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := ring_state_make(3)
	defer ring_state_destroy(&ring)
	testing.expect_value(t, ring_state_depth(&ring), 3)
	testing.expect_value(t, ring_state_acquired_count(&ring), 0)

	// Render into all 3 slots without acquiring.
	for generation in u64(1) ..= 3 {
		slot := expect_slot(t, &ring)
		testing.expect_value(t, slot, int(generation - 1))
		ring_state_finish_slot(&ring, slot, published(generation))
	}

	// 4th render overwrites slot 0 (oldest unacquired frame, gen 1).
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(0))
	ring_state_finish_slot(&ring, 0, published(4))

	// Acquiring returns the newest (slot 0, gen 4) and discards older unacquired frames.
	slot, frame, ok := ring_state_acquire_newest(&ring)
	defer published_frame_destroy(&frame)
	testing.expect(t, ok, "acquire newest")
	testing.expect_value(t, slot, 0)
	testing.expect_value(t, frame.result.frame_generation, 4)
	testing.expect_value(t, ring_state_acquired_count(&ring), 1)
	_, _, more := ring_state_acquire_newest(&ring)
	testing.expect(t, !more)
}

@(test)
target__ring__tests__full_ring_and_quarantine_transitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := ring_state_make(2)
	defer ring_state_destroy(&ring)

	// Acquire both slots.
	for generation in u64(1) ..= 2 {
		slot := expect_slot(t, &ring)
		ring_state_finish_slot(&ring, slot, published(generation))
		acquired_slot := acquire_slot(t, &ring, "acquire")
		testing.expect_value(t, acquired_slot, slot)
	}
	testing.expect_value(t, ring_state_acquired_count(&ring), 2)
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(Ring_Pick_Full{}))

	// Discard slot 0 -> quarantined; release slot 1 cleanly -> reusable.
	ring_state_mark_discarded(&ring, 0)
	ring_state_complete_release(&ring, 1, .Queue_Order, true)
	testing.expect_value(t, ring_state_acquired_count(&ring), 0)
	testing.expect(t, !ring_state_all_quarantined(&ring))
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(1))
	ring_state_finish_slot(&ring, 1, published(3))
	slot := acquire_slot(t, &ring, "acquire slot 1")
	testing.expect_value(t, slot, 1)

	// Failed non-Cpu_Complete release quarantines slot 1 too -> all quarantined.
	ring_state_complete_release(&ring, 1, .Queue_Order, false)
	testing.expect(t, ring_state_all_quarantined(&ring))
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(Ring_Pick_Quarantined{}))

	// Reset clears quarantine.
	ring_state_reset_slots(&ring)
	testing.expect(t, !ring_state_all_quarantined(&ring))
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(0))
}

@(test)
target__ring__tests__exported_resize_retires_held_slots_without_quarantining_on_discard :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := ring_state_make(2)
	defer ring_state_destroy(&ring)
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(0))
	ring_state_finish_slot(&ring, 0, published(1))
	slot := acquire_slot(t, &ring, "acquire 0")
	testing.expect_value(t, slot, 0)

	// Quarantine slot 1 before resize.
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(1))
	ring_state_finish_slot(&ring, 1, published(2))
	_ = acquire_slot(t, &ring, "acquire 1")
	ring_state_mark_discarded(&ring, 1)

	// Exported resize keeps slot 0 held, frees quarantine on unacquired slot 1.
	held := ring_state_held_slots(&ring)
	defer delete(held, context.allocator)
	testing.expect(t, slice.equal(held, []int{0}))
	ring_state_on_exported_resized(&ring)
	testing.expect(t, !ring_state_all_quarantined(&ring))
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(1))
	ring_state_finish_slot(&ring, 1, nil)

	// Discarding retired slot 0 does NOT quarantine the fresh slot 0 image.
	ring_state_mark_discarded(&ring, 0)
	testing.expect_value(t, ring_state_acquired_count(&ring), 0)
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(0))
}

@(test)
target__ring__tests__pick_slot_rotates_past_recently_released_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := ring_state_make(4)
	defer ring_state_destroy(&ring)
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(0))
	ring_state_finish_slot(&ring, 0, published(1))
	slot := acquire_slot(t, &ring, "acquire slot 0")
	testing.expect_value(t, slot, 0)
	ring_state_complete_release(&ring, 0, .Sync_Fd, true)

	// Even though slot 0 is free, `ring_state_pick_slot` advances to idle slots
	// 1..3 before wrapping back to slot 0 (whose consumer fence may still be
	// pending).
	for expected in ([?]int{1, 2, 3, 0}) {
		testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(expected))
		ring_state_finish_slot(&ring, expected, published(u64(expected) + 2))
		acquired := acquire_slot(t, &ring, "acquire")
		testing.expect_value(t, acquired, expected)
		ring_state_complete_release(&ring, expected, .Sync_Fd, true)
	}
}

when ODIN_OS != .Windows {
	@(test)
	target__ring__tests__exported_frame_retains_unix_fds_after_owner_drops :: proc(t: ^testing.T) {
		testkit.begin(t)
		plane_fd := make_fd(t)
		sync_fd := make_fd(t)
		depth_fd := make_fd(t)

		depth := mln_gfx.Frame_Depth {
			texture = mln_gfx.Native_Texture_Open_Gl{texture = 1, target = 0x0DE1, internal_format = 0},
			export = mln_gfx.Exported_Image_Opaque_Fd {
				fd = support.arc_clone(depth_fd),
				allocation_size = 64,
				dedicated = true,
				format = 0,
			},
		}
		planes := make([dynamic]mln_gfx.Export_Dma_Buf_Plane)
		append(&planes, mln_gfx.Export_Dma_Buf_Plane{fd = support.arc_clone(plane_fd), offset = 0, stride = 64})
		texture := Frame_Texture {
			size   = {16, 16},
			kind   = mln_gfx.Exported_Image(
				mln_gfx.Exported_Image_Dma_Buf{fourcc = mln_gfx.DRM_FORMAT_ABGR8888, modifier = 0, planes = planes},
			),
			native = nil,
			depth  = depth,
		}
		pub_frame := published(1)
		pub_frame.sync = support.arc_clone(sync_fd)
		pub_frame.texture = texture
		frame := acquired_frame_make(1, 0, pub_frame, mln_gfx.Sync_Kinds{.Sync_Fd})
		defer acquired_frame_destroy(&frame)

		// Dropping the target's own references leaves the frame's borrowed fds open and duplicable.
		support.arc_release(plane_fd)
		support.arc_release(sync_fd)
		support.arc_release(depth_fd)

		plane, has_plane := acquired_frame_dma_buf_plane_fd(&frame, 0)
		testing.expect(t, has_plane, "plane 0")
		testing.expect(t, duplicates(plane))
		producer, has_producer := acquired_frame_producer_sync_fd(&frame)
		testing.expect(t, has_producer, "sync")
		testing.expect(t, duplicates(producer))
		acquired_texture := acquired_frame_texture(&frame)
		if !testing.expect(t, acquired_texture != nil, "expected exported depth") {
			return
		}
		acquired_depth, has_depth := &acquired_texture.depth.?
		if !testing.expect(t, has_depth, "expected exported depth") {
			return
		}
		export, has_export := &acquired_depth.export.?
		if !testing.expect(t, has_export, "expected exported depth") {
			return
		}
		opaque_fd, is_opaque_fd := &export.(mln_gfx.Exported_Image_Opaque_Fd)
		if !testing.expect(t, is_opaque_fd, "expected exported depth") {
			return
		}
		testing.expect(t, duplicates(opaque_fd.fd.raw))
	}
}

// How many references `fd`'s descriptor has.
references :: proc(fd: ^mln_gfx.Shared_Fd) -> int {
	return support.arc_strong_count(fd)
}

// A frame that owns a reference to `fd` as its sync.
published_with_fd :: proc(frame_generation: u64, fd: ^mln_gfx.Shared_Fd) -> Published_Frame {
	frame := published(frame_generation)
	frame.sync = support.arc_clone(fd)
	return frame
}

// A frame is destroyed wherever its slot loses it: its descriptor counts the
// references that are left.
@(test)
port__target__ring__drops_a_frame_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	fd := make_fd(t)
	defer support.arc_release(fd)

	ring := ring_state_make(2)
	defer ring_state_destroy(&ring)
	// A slot that the ring lacks.
	ring_state_finish_slot(&ring, 2, published_with_fd(1, fd))
	ring_state_finish_slot(&ring, -1, published_with_fd(1, fd))
	testing.expect_value(t, references(fd), 1)
	// A frame that replaces another in its slot, then a draw into the slot of
	// the older of two frames.
	ring_state_finish_slot(&ring, 0, published_with_fd(1, fd))
	ring_state_finish_slot(&ring, 0, published_with_fd(2, fd))
	testing.expect_value(t, references(fd), 2)
	ring_state_finish_slot(&ring, 1, published_with_fd(3, fd))
	testing.expect_value(t, references(fd), 3)
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(0))
	testing.expect_value(t, references(fd), 2)
	// Acquiring discards the older frame.
	ring_state_finish_slot(&ring, 0, published_with_fd(4, fd))
	testing.expect_value(t, references(fd), 3)
	plan := Ring_Plan {
		depth       = 2,
		producer    = .Sync_Fd,
		consumer    = mln_gfx.Sync_Kinds{.Queue_Order},
		export_kind = nil,
	}
	frame, ok, err := ring_state_acquire(&ring, 9, plan)
	testing.expect(t, ok && err == nil)
	testing.expect_value(t, frame.ring_id, 9)
	testing.expect_value(t, frame.slot, 0)
	testing.expect_value(t, frame.result.frame_generation, 4)
	testing.expect(t, acquired_frame_accepts(&frame, .Queue_Order))
	testing.expect(t, !acquired_frame_accepts(&frame, .Sync_Fd))
	testing.expect_value(t, references(fd), 2)
	none, more, none_err := ring_state_acquire(&ring, 9, plan)
	testing.expect(t, !more && none_err == nil)
	acquired_frame_destroy(&none)

	// An error that nobody takes the frame out of.
	release_err := Release_Frame_Error(
		new_clone(
			Release_Frame_Error_Data {
				error = mln_style.error_busy("busy"),
				frame = frame,
				consumer = mln_gfx.Consumer_Sync{sync = {kind = .Queue_Order}},
			},
			context.temp_allocator,
		),
	)
	text := strings.builder_make(context.temp_allocator)
	release_frame_error_format(&text, release_err)
	testing.expect_value(t, strings.to_string(text), "busy")
	release_frame_error_destroy(&release_err)
	release_frame_error_destroy(&release_err)
	testing.expect(t, release_err == nil)
	testing.expect_value(t, references(fd), 1)
	discard_err := Discard_Frame_Error(
		new_clone(
			Discard_Frame_Error_Data {
				error = mln_style.error_invalid_argument("another ring's"),
				frame = acquired_frame_make(1, 0, published_with_fd(5, fd), mln_gfx.SYNC_KINDS_NONE),
			},
			context.temp_allocator,
		),
	)
	strings.builder_reset(&text)
	discard_frame_error_format(&text, discard_err)
	testing.expect_value(t, strings.to_string(text), "another ring's")
	testing.expect_value(t, references(fd), 2)
	discard_frame_error_destroy(&discard_err)
	testing.expect(t, discard_err == nil)
	testing.expect_value(t, references(fd), 1)

	// A clone has references of its own; a resize, a reset and the ring's drop
	// let go of the frames.
	ring_state_finish_slot(&ring, 1, published_with_fd(6, fd))
	copied := ring_state_clone(&ring)
	defer ring_state_destroy(&copied)
	testing.expect_value(t, references(fd), 3)
	testing.expect_value(t, ring_state_acquired_count(&copied), 1)
	ring_state_on_exported_resized(&ring)
	testing.expect_value(t, references(fd), 2)
	ring_state_reset_slots(&copied)
	testing.expect_value(t, references(fd), 1)
	ring_state_finish_slot(&copied, 1, published_with_fd(7, fd))
	ring_state_destroy(&copied)
	testing.expect_value(t, references(fd), 1)
	testing.expect(t, ring_state_is_empty(&copied))

	// Only a ring has frames.
	empty := ring_state_make(0)
	defer ring_state_destroy(&empty)
	_, offered, target_err := ring_state_acquire(&empty, 1, Target_Kind_Offscreen{})
	testing.expect(t, !offered)
	testing.expect(t, target_err != nil && target_err.kind == .Unsupported)
	testing.expect_value(t, ring_state_pick_slot(&empty, true), Ring_Pick(Ring_Pick_None{}))
}

// A release that failed returns its error, and quarantines nothing by itself.
@(test)
port__target__ring__finish_release_returns_the_failure :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := ring_state_make(1)
	defer ring_state_destroy(&ring)
	failure := mln_style.error_failed("no wait")
	testing.expect(
		t,
		ring_state_finish_release(&ring, 0, .Cpu_Complete, Slot_Release_Outcome_Failed(failure)) == failure,
	)
	testing.expect(t, !ring_state_all_quarantined(&ring))
	testing.expect(t, ring_state_finish_release(&ring, 0, .Sync_Fd, Slot_Release_Outcome_Released{}) == nil)
	testing.expect(t, !ring_state_all_quarantined(&ring))
	testing.expect(t, ring_state_finish_release(&ring, 0, .Sync_Fd, Slot_Release_Outcome_Already_Released{}) == nil)
	testing.expect(t, ring_state_all_quarantined(&ring))
	ring_state_complete_release(&ring, 5, nil, false)
	ring_state_mark_discarded(&ring, 5)
}

// Of equal frames, a pick takes the first, from the slot that is next, and an
// acquire the last; a reset starts at the first slot again.
@(test)
port__target__ring__equal_frames_go_by_their_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := ring_state_make(3)
	defer ring_state_destroy(&ring)
	for expected in ([?]int{0, 1, 2, 0, 1}) {
		testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(expected))
		ring_state_finish_slot(&ring, expected, published(5))
	}
	testing.expect_value(t, acquire_slot(t, &ring, "acquire"), 2)
	ring_state_complete_release(&ring, 2, .Queue_Order, true)
	ring_state_reset_slots(&ring)
	testing.expect_value(t, ring_state_pick_slot(&ring, true), Ring_Pick(0))
}

// A slot is retired until its frame comes back, once; without a sync, the
// frame may still be read.
@(test)
port__target__ring__a_retired_slot_comes_back_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := ring_state_make(1)
	defer ring_state_destroy(&ring)
	hold :: proc(t: ^testing.T, ring: ^Ring_State, retire: bool, loc := #caller_location) {
		slot := expect_slot(t, ring, loc)
		ring_state_finish_slot(ring, slot, published(1))
		_ = acquire_slot(t, ring, "acquire", loc)
		if retire {
			ring_state_on_exported_resized(ring)
		}
	}
	hold(t, &ring, true)
	ring_state_complete_release(&ring, 0, .Queue_Order, false)
	testing.expect(t, !ring_state_all_quarantined(&ring))
	hold(t, &ring, false)
	ring_state_complete_release(&ring, 0, .Queue_Order, false)
	testing.expect(t, ring_state_all_quarantined(&ring))
	ring_state_reset_slots(&ring)

	hold(t, &ring, true)
	ring_state_mark_discarded(&ring, 0)
	testing.expect(t, !ring_state_all_quarantined(&ring))
	hold(t, &ring, false)
	ring_state_mark_discarded(&ring, 0)
	testing.expect(t, ring_state_all_quarantined(&ring))
	ring_state_reset_slots(&ring)

	hold(t, &ring, false)
	ring_state_complete_release(&ring, 0, nil, false)
	testing.expect(t, ring_state_all_quarantined(&ring))
	testing.expect_value(t, ring_state_pick_slot(&ring, false), Ring_Pick(Ring_Pick_Quarantined{}))
}

// The view that the oracle prints.
oracle_view :: proc(projection: Camera_Projection) -> Map_View {
	center, err := mln_style.lat_lng_make(1.5, -2.0)
	assert(err == nil)
	return {
		camera = Camera {
			center          = center,
			center_altitude = 0.0,
			focus           = Focus{0.5, 0.25},
			zoom            = 4.0,
			bearing         = 1e-7,
			pitch           = 60.0,
			roll            = transmute(f64)(u64(1) << 63), // -0.0.
			fov             = 36.86989764584402,
		},
		extent = Logical_Extent{size = mln_style.Size{64, 32}, scale_factor = 2.0},
		viewport = Viewport {
			padding = Edge_Insets{top = 1.0, left = 2.0, bottom = 3.0, right = 4.5},
			north_orientation = .Rightwards,
			frustum_offset = {},
			center_clamped_to_ground = true,
			camera_projection = projection,
		},
		projection = view_projection_mercator(),
	}
}

oracle_result :: proc(
	view: Maybe(Map_View),
	transform: Maybe(Frame_Transform),
	origin: Demand_Origin,
) -> Frame_Result {
	return {
		disposition = .Rendered,
		origin = origin,
		map_update_generation = 3,
		generation = 2,
		frame_generation = 9,
		needs_repaint = true,
		view = view,
		mode = .Full,
		transform = transform,
	}
}

oracle_transform :: proc() -> Frame_Transform {
	m: matrix[4, 4]f64
	for column in 0 ..< 4 {
		for row in 0 ..< 4 {
			m[row, column] = f64(4 * column + row)
		}
	}
	return {
		matrix_ = m,
		clip_depth_range = .Zero_To_One,
		near_distance = 0.1,
		far_distance = 1e20,
		far_depth = 0.75,
		globe = false,
	}
}

@(test)
port__target__frame__result_clone_and_equal :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := oracle_view(Camera_Projection_Perspective{})
	view.projection = view_projection_vertical_perspective()
	result := oracle_result(view, oracle_transform(), Demand_Origin_Paced{})
	defer frame_result_destroy(&result)
	copied := frame_result_clone(&result)
	defer frame_result_destroy(&copied)
	testing.expect(t, frame_result_equal(&result, &copied))

	// The matrix compares by value: -0 is 0, and a NaN is not itself.
	transform := oracle_transform()
	transform.matrix_[0, 0] = transmute(f64)(u64(1) << 63)
	copied.transform = transform
	testing.expect(t, frame_result_equal(&result, &copied))
	transform.matrix_[0, 0] = transmute(f64)(u64(0x7ff8_0000_0000_0000))
	copied.transform = transform
	testing.expect(t, !frame_result_equal(&copied, &copied))
	copied.transform = nil
	testing.expect(t, !frame_result_equal(&result, &copied))
	copied.transform = result.transform
	copied_view, has_view := &copied.view.?
	testing.expect(t, has_view)
	copied_view.camera.zoom += 1
	testing.expect(t, !frame_result_equal(&result, &copied))
	copied_view.camera.zoom -= 1
	copied.origin = u64(0)
	testing.expect(t, !frame_result_equal(&result, &copied))
}

// The debug text of frames is the oracle's
// (testdata/engine-target-02/debug.txt).
@(test)
port__target__ring__debug_format :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/engine-target-02/debug.txt")
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, read_err == nil, "%s: %v", path, read_err)
	lines := strings.split_lines(strings.trim_suffix(string(data), "\n"), context.temp_allocator)
	if !testing.expect_value(t, len(lines), 16) {
		return
	}

	expect_debug :: proc(
		t: ^testing.T,
		lines: []string,
		result: Frame_Result,
		texture: Maybe(Frame_Texture),
		result_line, texture_line: string,
		loc := #caller_location,
	) {
		frame := acquired_frame_make(
			1,
			2,
			Published_Frame{result = result, sync = mln_gfx.Producer_Sync_Queue_Order{}, texture = texture},
			mln_gfx.Sync_Kinds{.Sync_Fd, .Cpu_Complete},
		)
		text := strings.builder_make(context.temp_allocator)
		acquired_frame_debug_format(&text, &frame)
		expected := strings.concatenate(
			{
				"AcquiredFrame { slot: 2, result: ",
				result_line,
				", producer_sync: ",
				lines[14],
				", texture: ",
				texture_line,
				", consumer_sync_kinds: ",
				lines[15],
				", .. }",
			},
			context.temp_allocator,
		)
		testing.expect_value(t, strings.to_string(text), expected, loc = loc)
	}

	results := [?]Frame_Result {
		oracle_result(nil, nil, u64(7)),
		frame_result_unrendered(Demand_Origin_Paced{}, .Failed, 1),
		frame_result_unrendered(Demand_Origin_Still_Image{}, .No_Update, 0),
		oracle_result(oracle_view(Camera_Projection_Perspective{}), oracle_transform(), u64(7)),
		oracle_result(oracle_view(camera_projection_oblique(0.0, -1.0)), nil, Demand_Origin_Paced{}),
	}
	for result, i in results {
		expect_debug(t, lines, result, nil, lines[i], "None")
	}

	// Numbers that no open descriptor has.
	fds := [3]^mln_gfx.Shared_Fd {
		mln_gfx.shared_fd_create(platform.FD(2_000_000_900)),
		mln_gfx.shared_fd_create(platform.FD(2_000_000_901)),
		mln_gfx.shared_fd_create(platform.FD(2_000_000_902)),
	}
	defer for fd in fds {
		support.arc_release(fd)
	}
	planes := make([dynamic]mln_gfx.Export_Dma_Buf_Plane)
	defer delete(planes)
	append(&planes, mln_gfx.Export_Dma_Buf_Plane{fd = fds[0], offset = 0, stride = 64})
	append(&planes, mln_gfx.Export_Dma_Buf_Plane{fd = fds[1], offset = 8, stride = 32})
	kinds := [?]Frame_Texture_Kind {
		Frame_Texture_Kind_Vulkan{image = 1, view = 2, device = 3, format = -4, layout = 5},
		Frame_Texture_Kind_Metal{texture = 1, device = 2, pixel_format = 80},
		Frame_Texture_Kind_Open_Gl{texture = 1, target = 2},
		Frame_Texture_Kind_Web_Gpu{},
		Frame_Texture_Kind_D3d12{resource = 1, device = 2, format = 3, state = 4},
		mln_gfx.Exported_Image(mln_gfx.Exported_Image_Io_Surface{surface = 11}),
		mln_gfx.Exported_Image(mln_gfx.Exported_Image_Dma_Buf{fourcc = 1, modifier = 2, planes = planes}),
		mln_gfx.Exported_Image(mln_gfx.Exported_Image_Android_Hardware_Buffer{buffer = 12}),
		mln_gfx.Exported_Image(
			mln_gfx.Exported_Image_Opaque_Fd{fd = fds[2], allocation_size = 64, dedicated = true, format = 0},
		),
	}
	depths := [?]Maybe(mln_gfx.Frame_Depth) {
		nil,
		mln_gfx.Frame_Depth {
			texture = mln_gfx.Native_Texture_Vulkan{image = 1, view = 2, format = 3, layout = 4},
			export = nil,
		},
		mln_gfx.Frame_Depth {
			texture = mln_gfx.Native_Texture_Metal{texture = 1, pixel_format = 260},
			export = mln_gfx.Exported_Image_Io_Surface{surface = 5},
		},
		mln_gfx.Frame_Depth {
			texture = mln_gfx.Native_Texture_Open_Gl{texture = 1, target = 0x0DE1, internal_format = 0},
			export = nil,
		},
		mln_gfx.Frame_Depth{texture = mln_gfx.Native_Texture_Web_Gpu{}, export = nil},
		mln_gfx.Frame_Depth{texture = mln_gfx.Native_Texture_D3d12{resource = 1, format = 2, state = 3}, export = nil},
	}
	for kind, i in kinds {
		texture := Frame_Texture {
			size   = {16, 8},
			kind   = kind,
			native = nil,
			depth  = depths[i % len(depths)],
		}
		if i == 5 {
			texture.native = Frame_Texture_Kind(Frame_Texture_Kind_Web_Gpu{})
		}
		line := strings.concatenate({"Some(", lines[5 + i], ")"}, context.temp_allocator)
		expect_debug(t, lines, results[0], texture, lines[0], line)
	}
}
