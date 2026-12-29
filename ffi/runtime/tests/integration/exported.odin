#+test
package mln_ffi_runtime_tests_integration

// Rings of images that a session allocates and shares with the host: which kind
// a ring picks, and its frames as a host reads them. A backend that this build
// or machine lacks, or a device that exports no kind, skips its cases: Mesa's
// software drivers export dmabufs only through the kernel's udmabuf module.
//
// What exported_apple_darwin.odin, exported_linux.odin and exported_windows.odin use of this
// file is private to the package, the rest to the file.

import "core:fmt"
import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(private)
SIZE :: mln_style.Size{64, 48}
@(private)
DEPTH :: 3
// The fourcc `AB24`, in little-endian bytes.
@(private)
ABGR8888 :: u32('A') | u32('B') << 8 | u32('2') << 16 | u32('4') << 24
@(private)
LINEAR :: u64(0)
@(private = "file")
EVERY_KIND :: mln_gfx.EXPORT_KIND_BY_PREFERENCE

// Free it with `mln_runtime.map_destroy`.
@(private)
red_map :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> mln_runtime.Map {
	return solid_map(runtime_, .Continuous, "#ff0000", loc)
}

// An attach takes the ring over; free one that reaches none with
// `mln_gfx.exported_ring_destroy`.
@(private)
ring :: proc(kinds: []mln_gfx.Export_Kind) -> mln_gfx.Exported_Ring {
	set: mln_gfx.Export_Kinds
	for kind in kinds {
		set += {kind}
	}
	formats := make([dynamic]mln_gfx.Dma_Buf_Format, support.process_allocator())
	append(&formats, mln_gfx.Dma_Buf_Format{fourcc = ABGR8888, modifier = LINEAR})
	return {
		depth = DEPTH,
		kinds = set,
		dma_buf_formats = formats,
		android_hardware_buffer_usage = 0,
		keep_depth = false,
	}
}

// Takes ownership of `ring_` and `device`, nil for none. Free the session with
// `session_destroy`.
@(private)
attach :: proc(
	map_: ^mln_runtime.Map,
	ring_: mln_gfx.Exported_Ring,
	device: Maybe(mln_engine.Target_Device),
	producer_sync_kinds: mln_gfx.Sync_Kinds,
	loc := #caller_location,
) -> (
	session: Session,
	err: mln_style.Error,
) {
	target := mln_engine.Map_Target_Exported {
		size                = SIZE,
		ring                = ring_,
		device              = device,
		producer_sync_kinds = producer_sync_kinds,
	}
	attached: Reply_Waiter(struct {})
	session, attached = session_attach(map_, target, {}) or_return
	if _, attached_err := reply_waiter_wait(attached, loc); attached_err != nil {
		session_destroy(&session)
		return {}, attached_err
	}
	return session, nil
}

// `attach`, which must not fail.
@(private)
attach_ok :: proc(
	map_: ^mln_runtime.Map,
	ring_: mln_gfx.Exported_Ring,
	device: Maybe(mln_engine.Target_Device),
	producer_sync_kinds: mln_gfx.Sync_Kinds,
	loc := #caller_location,
) -> Session {
	session, err := attach(map_, ring_, device, producer_sync_kinds, loc)
	expect_ok(err, loc)
	return session
}

// Renders a forced frame and acquires it. Give it back with `give_back` or
// `mln_runtime.acquired_frame_destroy`.
@(private)
render_and_acquire :: proc(session: ^Session, token: u64, loc := #caller_location) -> mln_runtime.Acquired_Frame {
	result := session_frame(session, .Force, token, loc)
	defer mln_engine.frame_result_destroy(&result)
	fmt.assertf(result.disposition == .Rendered, "%v", result, loc = loc)
	return acquire(session, loc)
}

// Detaches `session`, so that its map takes another, and frees it.
@(private)
detach :: proc(session: ^Session, loc := #caller_location) {
	wait(command(&session.map_, mln_runtime.map_detach_target), loc)
	session_destroy(session)
}

// The backends, in the order that `mln_engine.target_device_make` tries them.
@(private = "file")
BACKENDS :: [5]mln_gfx.Type{.Vulkan, .D3_D12, .Open_GL, .Metal, .Web_GPU}

// The image is borrowed: valid as long as the frame.
@(private)
exported_image :: proc(
	frame: ^mln_runtime.Acquired_Frame,
	loc := #caller_location,
) -> (
	size: mln_style.Size,
	image: ^mln_gfx.Exported_Image,
) {
	texture := mln_runtime.acquired_frame_texture(frame)
	fmt.assertf(texture != nil, "an exported frame has its image", loc = loc)
	exported, ok := &texture.kind.(mln_gfx.Exported_Image)
	fmt.assertf(ok, "an exported frame has no %v", texture.kind, loc = loc)
	return {texture.size.width, texture.size.height}, exported
}

@(private)
exported_size :: proc(frame: ^mln_runtime.Acquired_Frame, loc := #caller_location) -> mln_style.Size {
	size, _ := exported_image(frame, loc)
	return size
}

// The kind of `kinds` that a ring prefers.
@(private = "file")
first_kind :: proc(kinds: mln_gfx.Export_Kinds) -> (kind: mln_gfx.Export_Kind, ok: bool) {
	for candidate in EVERY_KIND {
		if candidate in kinds {
			return candidate, true
		}
	}
	return
}

// The first of `BACKENDS` with a device that exports a kind, and that kind.
// Free the device with `mln_engine.target_device_destroy`.
@(private = "file")
exporting_device :: proc() -> (device: mln_engine.Target_Device, kind: mln_gfx.Export_Kind, ok: bool) {
	for backend in BACKENDS {
		made, has_device := device_of(backend)
		if !has_device do continue
		if first, exports := first_kind(mln_engine.target_device_export_kinds(&made)); exports {
			return made, first, true
		}
		mln_engine.target_device_destroy(&made)
	}
	return
}

// The kinds of `EVERY_KIND` that `leave_out` lacks, in temp memory.
@(private = "file")
other_kinds :: proc(leave_out: mln_gfx.Export_Kinds) -> []mln_gfx.Export_Kind {
	others := make([dynamic]mln_gfx.Export_Kind, context.temp_allocator)
	for kind in EVERY_KIND {
		if kind not_in leave_out {
			append(&others, kind)
		}
	}
	return others[:]
}

@(private = "file")
expect_export_kind :: proc(
	t: ^testing.T,
	session: ^Session,
	kind: mln_gfx.Export_Kind,
	loc := #caller_location,
) -> mln_runtime.Render_Session_Capabilities {
	capabilities, err := mln_runtime.map_render_capabilities(session)
	expect_ok(err, loc)
	testing.expect_value(t, capabilities.export_kind, kind, loc = loc)
	return capabilities
}

@(test)
exported__a_ring_takes_the_first_kind_that_its_device_exports :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	every_kind := EVERY_KIND
	for backend in BACKENDS {
		device, has_device := device_of(backend)
		if !has_device do continue
		defer mln_engine.target_device_destroy(&device)
		exported := mln_engine.target_device_export_kinds(&device)
		// Only an opaque file descriptor carries a frame's depth across APIs:
		// an IOSurface, a dmabuf or a hardware buffer holds no depth format.
		depth := mln_engine.target_device_depth_export_kinds(&device)
		for kind in depth {
			testing.expectf(t, kind == .Opaque_Fd && kind in exported, "%v", backend)
		}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		best, ok := first_kind(exported)
		if !ok {
			_, err := attach(
				&map_,
				ring(every_kind[:]),
				mln_engine.target_device_clone(&device),
				mln_gfx.SYNC_KINDS_NONE,
			)
			expect_kind(t, err, .Unsupported, fmt.tprint(backend))
			continue
		}
		every: {
			session := attach_ok(
				&map_,
				ring(every_kind[:]),
				mln_engine.target_device_clone(&device),
				mln_gfx.SYNC_KINDS_NONE,
			)
			capabilities := expect_export_kind(t, &session, best)
			testing.expect_value(t, capabilities.texture_ring_depth, DEPTH)
			testing.expect(t, capabilities.frame_acquisition && !capabilities.readback && !capabilities.presentation)
			detach(&session)
		}
		// Each kind alone, and the host's order of them doesn't matter.
		for kind in exported {
			session := attach_ok(&map_, ring({kind}), mln_engine.target_device_clone(&device), mln_gfx.SYNC_KINDS_NONE)
			expect_export_kind(t, &session, kind)
			detach(&session)
		}
		in_reverse: {
			reversed := EVERY_KIND
			slice.reverse(reversed[:])
			session := attach_ok(
				&map_,
				ring(reversed[:]),
				mln_engine.target_device_clone(&device),
				mln_gfx.SYNC_KINDS_NONE,
			)
			expect_export_kind(t, &session, best)
			detach(&session)
		}
		// No kind that the device exports.
		_, err := attach(
			&map_,
			ring(other_kinds(exported)),
			mln_engine.target_device_clone(&device),
			mln_gfx.SYNC_KINDS_NONE,
		)
		expect_kind(t, err, .Unsupported, fmt.tprint(backend))
	}
}

@(test)
exported__a_ring_without_a_device_renders_on_one_that_exports_its_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	device, kind, exports := exporting_device()
	mln_engine.target_device_destroy(&device)
	if exports {
		session := attach_ok(&map_, ring({kind}), nil, mln_gfx.SYNC_KINDS_NONE)
		defer session_destroy(&session)
		expect_export_kind(t, &session, kind)
		frame := render_and_acquire(&session, 1)
		defer mln_runtime.acquired_frame_destroy(&frame)
		testing.expect_value(t, exported_size(&frame), SIZE)
	} else if _, _, selected := selected_backend(); !selected {
		every_kind := EVERY_KIND
		_, err := attach(&map_, ring(every_kind[:]), nil, mln_gfx.SYNC_KINDS_NONE)
		expect_kind(t, err, .Unsupported)
	}
}

// Expects the session to refuse `ring_` with an error of `kind`. Takes
// ownership of `ring_`.
@(private = "file")
expect_refused :: proc(
	t: ^testing.T,
	session: ^Session,
	ring_: mln_gfx.Exported_Ring,
	kind: mln_style.Error_Kind,
	loc := #caller_location,
) {
	ring_ := ring_
	defer mln_gfx.exported_ring_destroy(&ring_)
	err := mln_runtime.map_set_exported(session, SIZE, &ring_, mln_runtime.reply_ignore(mln_runtime.Applied))
	expect_kind(t, err, kind, loc = loc)
}

@(test)
exported__an_exported_ring_rejects_what_it_cannot_take :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	every_kind := EVERY_KIND
	empty := ring(every_kind[:])
	empty.depth = 0
	_, empty_err := attach(&map_, empty, nil, mln_gfx.SYNC_KINDS_NONE)
	expect_kind(t, empty_err, .Invalid_Argument)
	_, no_kind_err := attach(&map_, ring({}), nil, mln_gfx.SYNC_KINDS_NONE)
	expect_kind(t, no_kind_err, .Invalid_Argument)
	device, kind, ok := exporting_device()
	if !ok {
		fmt.eprintln("skipped: no device exports a ring")
		return
	}
	session := attach_ok(&map_, ring({kind}), device, mln_gfx.SYNC_KINDS_NONE)
	defer session_destroy(&session)
	deeper := ring({kind})
	deeper.depth += 1
	expect_refused(t, &session, deeper, .Invalid_Argument)
	expect_refused(t, &session, ring(other_kinds({kind})), .Invalid_Argument)
	held := render_and_acquire(&session, 1)
	defer mln_runtime.acquired_frame_destroy(&held)
	release_err := mln_runtime.map_release_target(&session, mln_runtime.reply_ignore(Maybe(mln_gfx.Gpu_Sync)))
	expect_kind(t, release_err, .Invalid_State)
	expect_refused(t, &session, ring({kind}), .Invalid_State)
}

// Starts to give the session a ring of `kind`s of `size`.
@(private = "file")
start_set_exported :: proc(
	session: ^Session,
	size: mln_style.Size,
	kind: mln_gfx.Export_Kind,
	loc := #caller_location,
) -> Reply_Waiter(mln_runtime.Applied) {
	ring_ := ring({kind})
	defer mln_gfx.exported_ring_destroy(&ring_)
	return start(command(&session.map_, mln_runtime.map_set_exported, size, &ring_), loc = loc)
}

@(test)
exported__a_released_exported_ring_renders_nothing_until_it_gets_images_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	larger := mln_style.Size{SIZE.width * 2, SIZE.height}
	for kind in EVERY_KIND {
		sessions := sessions_exporting(&runtime_, kind, mln_gfx.SYNC_KINDS_NONE)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			backend, session := entry.backend, &entry.session
			defer session_destroy(session)
			first := render_and_acquire(session, 1)
			mln_runtime.acquired_frame_destroy(&first)
			released := wait(command(&session.map_, mln_runtime.map_release_target))
			testing.expectf(t, released == nil, "%v %v", backend, kind)
			testing.expectf(t, !render_snapshot(session).has_target, "%v %v", backend, kind)
			result := session_frame(session, .Force, 2)
			defer mln_engine.frame_result_destroy(&result)
			testing.expectf(t, result.disposition == .Target_Not_Ready, "%v %v", backend, kind)
			// A resize while released sizes the map alone.
			resize_(session, larger)
			testing.expectf(t, !render_snapshot(session).has_target, "%v %v", backend, kind)
			_, set_err := reply_waiter_wait(start_set_exported(session, larger, kind))
			expect_ok(set_err)
			testing.expectf(t, render_snapshot(session).has_target, "%v %v", backend, kind)
			for token in u64(3) ..< 3 + DEPTH {
				frame := render_and_acquire(session, token)
				defer mln_runtime.acquired_frame_destroy(&frame)
				testing.expectf(t, exported_size(&frame) == larger, "%v %v", backend, kind)
			}
		}
	}
}

@(private)
Exporting_Session :: struct {
	backend: mln_gfx.Type,
	session: Session, // Owned.
}

// Sessions of red maps whose devices export `kind`, one for each backend
// that does. Free each session with `session_destroy`, and the list, from
// `support.process_allocator()`, with `delete`.
@(private)
sessions_exporting :: proc(
	runtime_: ^mln_runtime.Runtime,
	kind: mln_gfx.Export_Kind,
	producer: mln_gfx.Sync_Kinds,
) -> []Exporting_Session {
	sessions := make([dynamic]Exporting_Session, support.process_allocator())
	for backend in BACKENDS {
		device, has_device := device_of(backend)
		if !has_device do continue
		if kind not_in mln_engine.target_device_export_kinds(&device) {
			fmt.eprintfln("skipped: the %v device exports no %v", backend, kind)
			mln_engine.target_device_destroy(&device)
			continue
		}
		map_ := red_map(runtime_)
		defer mln_runtime.map_destroy(&map_)
		append(&sessions, Exporting_Session{backend, attach_ok(&map_, ring({kind}), device, producer)})
	}
	return sessions[:]
}

// Resizes the session's ring to `size` logical pixels.
@(private = "file")
resize_ :: proc(map_: ^mln_runtime.Map, size: mln_style.Size, loc := #caller_location) {
	scale_factor := render_snapshot(map_, loc).extent.scale_factor
	extent := mln_engine.Logical_Extent{size, scale_factor}
	wait(command(map_, mln_runtime.map_resize, extent), loc)
}

@(test)
exported__a_new_demand_supersedes_one_waiting_for_a_free_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	for kind in EVERY_KIND {
		sessions := sessions_exporting(&runtime_, kind, mln_gfx.SYNC_KINDS_NONE)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			session := &entry.session
			defer session_destroy(session)
			held: [DEPTH]mln_runtime.Acquired_Frame
			defer for &frame in held {
				mln_runtime.acquired_frame_destroy(&frame)
			}
			for &frame, token in held {
				frame = render_and_acquire(session, u64(token))
			}
			wait(command(&session.map_, mln_runtime.map_request_repaint))
			demand_frame(session, .If_Changed, 10)
			demand_frame(session, .If_Changed, 11)
			wait(command(&session.map_, mln_runtime.map_render_barrier))
			results := session_take_results(session, 2)
			defer frame_results_destroy(&results)
			expect_end(t, &results[0], host(10), .Superseded)
			expect_end(t, &results[1], host(11), .No_Update)
		}
	}
}

@(test)
exported__a_frame_waiting_for_a_free_slot_draws_into_the_replacement_ring :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	larger := mln_style.Size{SIZE.width * 2, SIZE.height}
	for kind in EVERY_KIND {
		sessions := sessions_exporting(&runtime_, kind, mln_gfx.SYNC_KINDS_NONE)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			backend, session := entry.backend, &entry.session
			defer session_destroy(session)
			held: [DEPTH]mln_runtime.Acquired_Frame
			for &frame, token in held {
				frame = render_and_acquire(session, u64(token))
			}
			demand_frame(session, .Force, DEPTH)

			// Queue the replacement before the worker can reuse a returned slot.
			open, gate := support.channel_make(struct {})
			defer support.sender_destroy(&open)
			callback := support.task_make(
				gate,
				proc(gate: ^support.Receiver(struct {}), _: mln_runtime.Reply_Result(mln_runtime.Camera_Query)) {
					support.receiver_recv(gate^)
				},
				proc(gate: ^support.Receiver(struct {})) {support.receiver_destroy(gate)},
			)
			expect_ok(mln_runtime.map_camera(session, mln_runtime.reply_callback(callback)))
			support.destroy_all(held[:], mln_runtime.acquired_frame_destroy)
			replaced := start_set_exported(session, larger, kind)
			testing.expect(t, support.sender_send(open))
			_, replaced_err := reply_waiter_wait(replaced)
			expect_ok(replaced_err)

			result := session_take_one(session)
			defer mln_engine.frame_result_destroy(&result)
			testing.expectf(t, result.disposition == .Rendered, "%v %v", backend, kind)
			testing.expect_value(t, result.generation, render_snapshot(session).generation)
			frame := acquire(session)
			defer mln_runtime.acquired_frame_destroy(&frame)
			testing.expect_value(t, exported_size(&frame), larger)
		}
	}
}

@(test)
exported__a_held_frame_keeps_its_image_across_a_resize :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	swapped := mln_style.Size{SIZE.height, SIZE.width}
	for kind in EVERY_KIND {
		sessions := sessions_exporting(&runtime_, kind, mln_gfx.SYNC_KINDS_NONE)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			backend, session := entry.backend, &entry.session
			defer session_destroy(session)
			resize_(session, SIZE)
			held := render_and_acquire(session, 1)
			defer mln_runtime.acquired_frame_destroy(&held)
			size, borrowed := exported_image(&held)
			image := mln_gfx.exported_image_clone(borrowed)
			defer mln_gfx.exported_image_destroy(&image)
			testing.expectf(t, size == SIZE, "%v %v", backend, kind)
			resize_(session, swapped)
			// The other slots render at the new size while the host holds
			// the first.
			for token in u64(2) ..< 2 + DEPTH {
				next := render_and_acquire(session, token)
				defer mln_runtime.acquired_frame_destroy(&next)
				testing.expect(t, held.frame.slot != next.frame.slot)
				testing.expectf(t, exported_size(&next) == swapped, "%v %v", backend, kind)
			}
			held_size, held_image := exported_image(&held)
			testing.expectf(
				t,
				held_size == SIZE && mln_gfx.exported_image_equal(held_image, &image),
				"%v %v",
				backend,
				kind,
			)

			// Dropping the frame gives it back: its slot renders at the new
			// size.
			slot := held.frame.slot
			mln_runtime.acquired_frame_destroy(&held)
			reached := false
			for token in u64(10) ..< 10 + 2 * DEPTH {
				next := render_and_acquire(session, token)
				defer mln_runtime.acquired_frame_destroy(&next)
				testing.expect_value(t, exported_size(&next), swapped)
				reached |= next.frame.slot == slot
			}
			testing.expectf(t, reached, "%v %v: the given back slot renders again", backend, kind)
		}
	}
}

@(test)
exported__dropped_and_released_frames_free_their_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	complete := mln_gfx.Gpu_Sync {
		kind = .Cpu_Complete,
	}
	for kind in EVERY_KIND {
		sessions := sessions_exporting(&runtime_, kind, mln_gfx.SYNC_KINDS_NONE)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			backend, session := entry.backend, &entry.session
			defer session_destroy(session)
			capabilities, capabilities_err := mln_runtime.map_render_capabilities(session)
			expect_ok(capabilities_err)
			testing.expectf(t, capabilities.producer_sync_kind == .Cpu_Complete, "%v %v", backend, kind)
			testing.expect(t, .Cpu_Complete in capabilities.consumer_sync_kinds)
			for token in u64(1) ..= 3 * DEPTH {
				frame := render_and_acquire(session, token)
				gpu_sync_expect(t, mln_runtime.acquired_frame_producer_sync(&frame), complete)
				if token % 2 == 0 {
					mln_runtime.acquired_frame_destroy(&frame)
				} else {
					give_back(frame, complete)
				}
			}
		}
	}
}

// A resize to the size the ring has keeps its images, so a slot whose
// frame the host discarded stays out of use: the host may still read it.
@(test)
exported__a_resize_to_the_same_size_keeps_a_discarded_slot_out_of_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	for kind in EVERY_KIND {
		sessions := sessions_exporting(&runtime_, kind, mln_gfx.SYNC_KINDS_NONE)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			backend, session := entry.backend, &entry.session
			defer session_destroy(session)
			discarded := render_and_acquire(session, 1)
			slot := discarded.frame.slot
			mln_runtime.acquired_frame_discard(discarded)
			resize_(session, SIZE)
			for token in u64(2) ..< 2 + 2 * DEPTH {
				frame := render_and_acquire(session, token)
				defer mln_runtime.acquired_frame_destroy(&frame)
				testing.expectf(t, frame.frame.slot != slot, "%v %v: the discarded slot renders again", backend, kind)
			}
		}
	}
}

// Frames that the host held across a resize are of the old images: giving
// them up quarantines none of the new ones.
@(test)
exported__discarding_frames_held_across_a_resize_frees_their_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	swapped := mln_style.Size{SIZE.height, SIZE.width}
	for kind in EVERY_KIND {
		sessions := sessions_exporting(&runtime_, kind, mln_gfx.SYNC_KINDS_NONE)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			backend, session := entry.backend, &entry.session
			defer session_destroy(session)
			held: [DEPTH]mln_runtime.Acquired_Frame
			for &frame, i in held {
				frame = render_and_acquire(session, u64(i + 1))
			}
			resize_(session, swapped)
			for frame in held {
				mln_runtime.acquired_frame_discard(frame)
			}
			// The host keeps each new frame, so each renders into another
			// slot.
			kept: [DEPTH]mln_runtime.Acquired_Frame
			defer for &frame in kept {
				mln_runtime.acquired_frame_destroy(&frame)
			}
			slots: [DEPTH]int
			for &frame, i in kept {
				frame = render_and_acquire(session, u64(10 + i))
				slots[i] = frame.frame.slot
			}
			for &frame in kept {
				testing.expectf(t, exported_size(&frame) == swapped, "%v %v", backend, kind)
			}
			slice.sort(slots[:])
			for slot, i in slots {
				testing.expectf(t, slot == i, "%v %v: every slot renders again: %v", backend, kind, slots)
			}
		}
	}
}

// A ring that can't make images of a new size fails its session, rather
// than drawing the resized map into the images of the old size. Mesa's
// software drivers share dmabufs through udmabuf, which takes 64 MiB at
// most by default, so a large resize fails there; elsewhere it may not.
@(test)
exported__a_resize_that_makes_no_images_fails_the_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	huge := mln_style.Size{6000, 6000}
	sessions := sessions_exporting(&runtime_, .Dma_Buf, mln_gfx.SYNC_KINDS_NONE)
	defer delete(sessions, support.process_allocator())
	for &entry in sessions {
		backend, session := entry.backend, &entry.session
		defer session_destroy(session)
		if backend != .Open_GL {
			continue
		}
		scale_factor := render_snapshot(session).extent.scale_factor
		extent := mln_engine.Logical_Extent{huge, scale_factor}
		resized := start(command(&session.map_, mln_runtime.map_resize, extent))
		_, err := reply_waiter_wait(resized)
		if err == nil {
			fmt.eprintfln("skipped: the %v ring makes buffers of %v", backend, huge)
			continue
		}
		fmt.eprintfln("the resize failed: %s", err.message)
		shown := render_snapshot(session)
		testing.expectf(t, shown.state == .Failed, "%v", backend)
		testing.expect(t, shown.failure != nil)
	}
}
