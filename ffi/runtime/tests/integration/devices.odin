#+test
package mln_ffi_runtime_tests_integration

// Devices that sessions share, devices that wrap the host's, and the host's own
// targets: rings of its textures, whose frames go back to it, and its surfaces.
// A backend that this build or machine lacks skips its cases.
//
// What devices_metal_darwin.odin, devices_vulkan.odin and devices_d3d12_windows.odin use of
// this file is private to the package, the rest to the file.

import "core:fmt"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(private = "file")
SIZE :: mln_style.Size{64, 64}
// The size of the host's textures, which the backends take as gfx's.
@(private)
TEXTURE_SIZE :: mln_gfx.Size{SIZE.width, SIZE.height}

@(private = "file")
RED :: [4]u8{255, 0, 0, 255}
@(private = "file")
BLUE :: [4]u8{0, 0, 255, 255}

// Free it with `mln_runtime.map_destroy`.
@(private = "file")
map_of :: proc(runtime_: ^mln_runtime.Runtime, color: string, loc := #caller_location) -> mln_runtime.Map {
	return solid_map(runtime_, .Continuous, color, loc)
}

// Takes ownership of `target`. Free the session with `session_destroy`.
@(private)
attach_target :: proc(map_: ^mln_runtime.Map, target: mln_engine.Map_Target, loc := #caller_location) -> Session {
	session, attached, err := session_attach(map_, target, {})
	expect_ok(err, loc)
	_, attached_err := reply_waiter_wait(attached, loc)
	expect_ok(attached_err, loc)
	return session
}

// Renders a forced frame and returns how it finished.
@(private)
render :: proc(session: ^Session, loc := #caller_location) -> mln_engine.Frame_Disposition {
	demand_frame(session, .Force, 1, loc)
	result := session_take_one(session, loc)
	defer mln_engine.frame_result_destroy(&result)
	return result.disposition
}

// Acquires a frame, which must be there. Give it back with `give_back` or
// `mln_runtime.acquired_frame_destroy`.
@(private)
acquire :: proc(session: ^Session, loc := #caller_location) -> mln_runtime.Acquired_Frame {
	frame, ok, err := mln_runtime.map_acquire_frame(session)
	expect_ok(err, loc)
	fmt.assertf(ok, "unwrap: a frame", loc = loc)
	return frame
}

// Gives `frame` back with the host's sync. Takes ownership of `frame`.
@(private)
give_back :: proc(frame: mln_runtime.Acquired_Frame, sync_: mln_gfx.Gpu_Sync, loc := #caller_location) {
	_, _, err := mln_runtime.acquired_frame_release(frame, mln_gfx.Consumer_Sync{sync = sync_})
	expect_ok(err, loc)
}

// Compares field by field, as `mln_gfx.Gpu_Sync` has padding.
@(private)
gpu_sync_expect :: proc(t: ^testing.T, got, want: mln_gfx.Gpu_Sync, loc := #caller_location) {
	testing.expect_value(t, got.kind, want.kind, loc = loc)
	testing.expect_value(t, got.handle, want.handle, loc = loc)
	testing.expect_value(t, got.value, want.value, loc = loc)
}

// Two maps' sessions on `device`, each of which renders its own color,
// turn by turn. Takes ownership of `device`.
@(private = "file")
sessions_of_two_maps_share :: proc(t: ^testing.T, device: mln_engine.Target_Device, what: string) {
	device := device
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	maps := [2]mln_runtime.Map{map_of(&runtime_, "#ff0000"), map_of(&runtime_, "#0000ff")}
	defer for &map_ in maps {
		mln_runtime.map_destroy(&map_)
	}
	sessions: [2]Session
	for &session, i in sessions {
		target := mln_engine.Map_Target_Offscreen {
			size   = SIZE,
			device = mln_engine.target_device_clone(&device),
		}
		session = attach_target(&maps[i], target)
	}
	defer for &session in sessions {
		session_destroy(&session)
	}
	// The device lasts while its sessions use it.
	mln_engine.target_device_destroy(&device)
	for _ in 0 ..< 2 {
		for &session in sessions {
			disposition := render(&session)
			testing.expectf(t, disposition == .Rendered, "%s: %v", what, disposition)
		}
		red, blue := drawn_center(&sessions[0]), drawn_center(&sessions[1])
		testing.expectf(t, red == RED, "%s: %v", what, red)
		testing.expectf(t, blue == BLUE, "%s: %v", what, blue)
	}
}

// The sessions of two maps share a device of each backend, and of each
// kind of OpenGL device: either API, whose sessions have a context each or
// take turns in one.
@(test)
devices__sessions_of_two_maps_share_each_kind_of_device :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	Case :: struct {
		backend: mln_gfx.Type,
		options: mln_engine.Device_Options,
	}
	devices := make([dynamic]Case, context.temp_allocator)
	for backend in ([?]mln_gfx.Type{.Vulkan, .D3_D12, .Web_GPU, .Metal}) {
		append(&devices, Case{backend, mln_engine.DEVICE_OPTIONS_DEFAULT})
	}
	for gl_api in ([?]mln_engine.Gl_Api{.Gles, .Gl}) {
		for gl_single_context in ([?]bool{false, true}) {
			options := mln_engine.DEVICE_OPTIONS_DEFAULT
			options.gl_api = gl_api
			options.gl_single_context = gl_single_context
			append(&devices, Case{.Open_GL, options})
		}
	}
	for case_ in devices {
		device, has_device := device_with(case_.backend, case_.options)
		if !has_device do continue
		sessions_of_two_maps_share(t, device, fmt.tprint(case_))
	}
}

// A device names its GPU by index, and an index past the GPUs is not
// found. OpenGL lists one GPU, the one its display renders on.
@(test)
devices__a_device_names_its_gpu_by_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_METAL, "the Metal backend") {
		return
	}
	context.allocator = support.process_allocator()
	past :: proc(index: int) -> mln_engine.Device_Options {
		options := mln_engine.DEVICE_OPTIONS_DEFAULT
		options.adapter = mln_engine.Adapter(index)
		return options
	}
	_, past_err := mln_engine.target_device_make(past(max(int)))
	expect_kind(t, past_err, .Not_Found)
	device, has_device := device_with(.Open_GL, past(0))
	if !has_device do return
	sessions_of_two_maps_share(t, device, "the first OpenGL GPU")
	_, second_err := mln_engine.target_device_with_backend(.Open_GL, past(1))
	expect_kind(t, second_err, .Not_Found)
}

// A host of a ring of its own textures, which hands frames back with a sync
// object of its own, of `kind`, and takes the session's of the same kind.
//
// A texture is a native one, as a `rawptr` that `release_texture` lets go of.
@(private)
Syncing_Host :: struct {
	using vtable: ^Syncing_Host_VTable,
	kind:         mln_gfx.Sync_Kind,
}

@(private)
Syncing_Host_VTable :: struct {
	texture:         proc(self: ^Syncing_Host) -> rawptr,
	release_texture: proc(self: ^Syncing_Host, texture: rawptr),
	ring:            proc(self: ^Syncing_Host, textures: []rawptr) -> mln_engine.Borrowed_Ring,
	sync:            proc(self: ^Syncing_Host, value: u64) -> mln_gfx.Gpu_Sync,
	signal:          proc(self: ^Syncing_Host, value: u64),
	reached:         proc(self: ^Syncing_Host, sync_: mln_gfx.Gpu_Sync) -> bool,
}

// A replacement or a release completes without waiting for the frames
// drawn into the textures that it lets go of: it hands over the session's
// sync at the value that their work signals. Each time, a frame drawn into
// a texture that the host gave back waits for the host's sync, which the
// host signals only after the completion. Without textures, a release or a
// new ring lets go of none.
//
// The caller holds `device` past the end, so that it destroys `host`'s
// objects before the device goes. Borrows both.
@(private)
a_new_ring_or_a_release_hands_over_the_sync_after_its_frames :: proc(
	t: ^testing.T,
	device: ^mln_engine.Target_Device,
	host_: ^Syncing_Host,
) {
	old := [1]rawptr{host_->texture()}
	defer host_.vtable.release_texture(host_, old[0])
	new_ := [1]rawptr{host_->texture()}
	defer host_.vtable.release_texture(host_, new_[0])
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	target := mln_engine.Map_Target_Borrowed {
		size                = SIZE,
		ring                = host_->ring(old[:]),
		device              = mln_engine.target_device_clone(device),
		producer_sync_kinds = {host_.kind},
	}
	session := attach_target(&map_, target)
	defer session_destroy(&session)
	wait_reached :: proc(host_: ^Syncing_Host, sync_: mln_gfx.Gpu_Sync) {
		Env :: struct {
			host: ^Syncing_Host,
			sync: mln_gfx.Gpu_Sync,
		}
		env := Env{host_, sync_}
		eventually(proc(c_: ^Env) -> bool {
				return c_.host.vtable.reached(c_.host, c_.sync)
			}, &env)
	}
	// Gives the session a new ring, and returns the sync that hands the old one
	// over.
	set_ring :: proc(session: ^Session, ring_: mln_engine.Borrowed_Ring) -> mln_gfx.Gpu_Sync {
		return wait(command(&session.map_, mln_runtime.map_set_ring, SIZE, ring_)).release_sync
	}
	for value in ([?]u64{1, 2}) {
		testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
		frame := acquire(&session)
		produced := mln_runtime.acquired_frame_producer_sync(&frame)
		testing.expect_value(t, produced.kind, host_.kind)
		wait_reached(host_, produced)
		give_back(frame, host_->sync(value))
		// The next frame waits for the host's sync on the GPU.
		testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
		ended: mln_gfx.Gpu_Sync
		if value == 1 {
			ended = set_ring(&session, host_->ring(new_[:]))
		} else {
			released, ok := wait(command(&session.map_, mln_runtime.map_release_target)).?
			testing.expect(t, ok, "a ring's sync")
			ended = released
		}
		testing.expect_value(t, ended.kind, host_.kind)
		testing.expect(t, !host_->reached(ended), "the frame ran before the host's sync")
		host_->signal(value)
		wait_reached(host_, ended)
	}
	complete := mln_gfx.Gpu_Sync {
		kind = .Cpu_Complete,
	}
	released, ok := wait(command(&session.map_, mln_runtime.map_release_target)).?
	testing.expect(t, ok, "a ring's sync")
	gpu_sync_expect(t, released, complete)
	gpu_sync_expect(t, set_ring(&session, host_->ring(old[:])), complete)
	testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
	wait(command(&session.map_, mln_runtime.map_detach_target))
}
