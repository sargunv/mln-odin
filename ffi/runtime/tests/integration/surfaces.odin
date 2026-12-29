#+test
#+private file
package mln_ffi_runtime_tests_integration

// Surface sessions without a display: what a session does when its window has
// no surface to give, and what an offscreen session refuses. A window that
// presents frames needs a display.

import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import raw_window_handle "mln:third_party/raw_window_handle"

SIZE :: mln_style.Size{64, 64}

// A window whose handles are gone, as after the platform destroyed it.
Gone_Window :: struct {
	using arc: support.Arc,
	window:    mln_gfx.Window,
}

@(rodata)
gone_window_vtable := mln_gfx.Window_VTable {
	window_handle  = gone_window_window_handle,
	display_handle = gone_window_display_handle,
}

gone_window_window_handle :: proc(
	_: ^raw_window_handle.Has_Window_Handle,
) -> (
	handle: raw_window_handle.Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	return {}, .Unavailable
}

gone_window_display_handle :: proc(
	_: ^raw_window_handle.Has_Display_Handle,
) -> (
	handle: raw_window_handle.Display_Handle,
	err: raw_window_handle.Handle_Error,
) {
	return {}, .Unavailable
}

// A surface of a window that has none to give.
gone_surface :: proc() -> mln_engine.Device_Surface {
	window := support.arc_create(Gone_Window{}, support.process_allocator())
	window.window = {
		owner  = &window.arc,
		vtable = &gone_window_vtable,
	}
	return mln_engine.device_surface_window(&window.window)
}

gone_window :: proc() -> mln_engine.Map_Target {
	return mln_engine.Map_Target_Surface{size = SIZE, surface = gone_surface()}
}

// A reply that nobody reads.
ignored :: proc() -> mln_runtime.Reply(struct {}) {
	return mln_runtime.reply_ignore(struct {})
}

@(test)
surfaces__a_surface_session_without_a_surface_fails_and_frees_its_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	attached := start(command(&map_, mln_runtime.map_attach_target, gone_window(), mln_runtime.Attach_Options{}))
	capabilities, capabilities_err := mln_runtime.map_render_capabilities(&map_)
	expect_ok(capabilities_err)
	testing.expect(t, capabilities.presentation)
	testing.expect(t, !capabilities.readback)
	_, err := reply_waiter_wait(attached)
	// Without a GPU the session can't get as far as the window.
	if testing.expect(t, err != nil) {
		testing.expectf(t, err.kind == .Failed || err.kind == .Unsupported, "%v: %s", err.kind, err.message)
	}
	shown := render_snapshot(&map_)
	testing.expect_value(t, shown.state, mln_runtime.Render_Session_State.Failed)
	testing.expect(t, mln_style.error_equal(shown.failure, err))
	testing.expect(t, !shown.has_target)
	release_err := mln_runtime.map_release_target(&map_, mln_runtime.reply_ignore(Maybe(mln_gfx.Gpu_Sync)))
	testing.expect(t, mln_style.error_equal(release_err, err))

	wait(command(&map_, mln_runtime.map_detach_target))
	again := start(command(&map_, mln_runtime.map_attach_target, gone_window(), mln_runtime.Attach_Options{}))
	_, again_err := reply_waiter_wait(again)
	testing.expect(t, again_err != nil)
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
surfaces__a_caller_driven_surface_session_fails_in_its_first_service :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	options := mln_runtime.Attach_Options {
		driver = .Caller_Thread,
	}
	attached := start(command(&map_, mln_runtime.map_attach_target, gone_window(), options))
	driver, driver_err := mln_runtime.map_take_driver_work(&map_)
	expect_ok(driver_err)
	defer mln_runtime.driver_work_destroy(&driver)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Attaching)
	_, service_err := mln_runtime.driver_work_service(&driver)
	expect_ok(service_err)
	_, attached_err := reply_waiter_wait(attached)
	testing.expect(t, attached_err != nil)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Failed)
	// A failed caller-driven target is abandoned when the map is released.
	wait(command(&map_, mln_runtime.map_release))
	outcome, ended_err := mln_runtime.driver_work_service(&driver)
	expect_ok(ended_err)
	testing.expect_value(t, outcome, mln_runtime.Service_Outcome.Ended)
}

@(test)
surfaces__an_offscreen_session_keeps_its_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_attach_target, offscreen(SIZE), mln_runtime.Attach_Options{}))
	capabilities, capabilities_err := mln_runtime.map_render_capabilities(&map_)
	expect_ok(capabilities_err)
	testing.expect(t, !capabilities.presentation)
	release_err := mln_runtime.map_release_target(&map_, mln_runtime.reply_ignore(Maybe(mln_gfx.Gpu_Sync)))
	expect_kind(t, release_err, .Unsupported)
	replaced := mln_runtime.map_set_surface(&map_, SIZE, gone_surface(), mln_runtime.reply_ignore(mln_runtime.Applied))
	expect_kind(t, replaced, .Unsupported)
	testing.expect(t, render_snapshot(&map_).has_target)
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
surfaces__attach_rejects_an_empty_surface :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	target := mln_engine.Map_Target_Surface {
		size    = {0, 64},
		surface = gone_surface(),
	}
	expect_kind(t, mln_runtime.map_attach_target(&map_, target, {}, ignored()), .Invalid_Argument)
}

@(test)
surfaces__an_oversized_attachment_leaves_the_map_free :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_resize, mln_engine.Logical_Extent{size = SIZE, scale_factor = 2.0}))
	target := offscreen({max(u32), 64})
	expect_kind(t, mln_runtime.map_attach_target(&map_, target, {}, ignored()), .Invalid_Argument)
	_, ok, snapshot_err := mln_runtime.map_render_snapshot(&map_)
	expect_ok(snapshot_err)
	testing.expect(t, !ok)
}
