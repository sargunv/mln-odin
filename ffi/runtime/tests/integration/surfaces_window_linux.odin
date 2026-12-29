#+test
#+private file
package mln_ffi_runtime_tests_integration

// Surface sessions that present to X11 windows: the frames they render, releasing
// the surface, and moving to another window. It needs an X server that the GPU can
// present to, so it is ignored by default: run it with `--run-ignored` in a desktop
// session, or in a headless one, such as Xvfb's with Mesa's software drivers. Xvfb has
// no DRI3, which Mesa's hardware drivers need to present.

import "core:c"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/x11"
import raw_window_handle "mln:third_party/raw_window_handle"
import "vendor:x11/xlib"

STYLE :: `{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#00ff00"}}]}`

// A mapped window, which closes with its connection as its last reference goes.
X11_Window :: struct {
	using arc: support.Arc,
	window:    mln_gfx.Window,
	api:       ^x11.Api,
	display:   ^xlib.Display,
	handle:    xlib.Window,
}

@(rodata)
x11_window_vtable := mln_gfx.Window_VTable {
	window_handle  = x11_window_window_handle,
	display_handle = x11_window_display_handle,
}

// A strong reference; let go of it with `support.arc_release`.
x11_window_create :: proc(t: ^testing.T, api: ^x11.Api, size: mln_style.Size, loc := #caller_location) -> ^X11_Window {
	display := api.OpenDisplay(nil)
	if display == nil {
		testing.fail_now(t, "no X server answers", loc)
	}
	attributes: xlib.XSetWindowAttributes
	handle := api.CreateWindow(
		display,
		api.DefaultRootWindow(display),
		0,
		0,
		size.width,
		size.height,
		0,
		0, // the parent's depth
		.InputOutput,
		nil, // the parent's visual
		{},
		&attributes,
	)
	api.MapRaised(display, handle)
	api.Sync(display, false)
	self := support.arc_create(
		X11_Window{api = api, display = display, handle = handle},
		x11_window_destroy,
		support.process_allocator(),
	)
	self.window = {
		owner  = &self.arc,
		vtable = &x11_window_vtable,
	}
	return self
}

x11_window_destroy :: proc(self: ^X11_Window) {
	self.api.DestroyWindow(self.display, self.handle)
	self.api.CloseDisplay(self.display)
}

x11_window_window_handle :: proc(
	window: ^raw_window_handle.Has_Window_Handle,
) -> (
	handle: raw_window_handle.Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	self := container_of((^mln_gfx.Window)(window), X11_Window, "window")
	return {raw = raw_window_handle.Xlib_Window_Handle{window = c.ulong(self.handle)}}, .None
}

x11_window_display_handle :: proc(
	window: ^raw_window_handle.Has_Display_Handle,
) -> (
	handle: raw_window_handle.Display_Handle,
	err: raw_window_handle.Handle_Error,
) {
	self := container_of((^mln_gfx.Window)(window), X11_Window, "window")
	screen := self.api.DefaultScreen(self.display)
	return {raw = raw_window_handle.Xlib_Display_Handle{display = self.display, screen = screen}}, .None
}

surface :: proc(window: ^X11_Window) -> mln_engine.Device_Surface {
	return mln_engine.device_surface_window(mln_gfx.window_retain(&window.window))
}

// A session, its driver work when the host drives it, and a count of its frame and
// driver work wakes and of the completions that the test waits for, which the test
// waits on. Free it with `presenting_destroy`.
Presenting :: struct {
	map_:   ^mln_runtime.Map, // Borrowed.
	driver: Maybe(mln_runtime.Driver_Work), // Owned.
	wakes:  Count, // Owned.
}

presenting_destroy :: proc(self: ^Presenting) {
	if driver, driven := &self.driver.?; driven {
		mln_runtime.driver_work_destroy(driver)
	}
	count_destroy(&self.wakes)
}

// Waits until `done`, which gets `data`, holds, servicing the session meanwhile when
// the host drives it.
presenting_until :: proc(self: ^Presenting, done: proc(data: ^$D) -> bool, data: ^D, loc := #caller_location) {
	for {
		seen := count_get(&self.wakes)
		if driver, driven := &self.driver.?; driven {
			_, err := mln_runtime.driver_work_service(driver)
			expect_ok(err, loc)
		}
		if done(data) {
			return
		}
		count_wait_for(&self.wakes, seen + 1)
	}
}

// Demands a forced frame, and takes its result, the only one. Free it with
// `mln_engine.frame_result_destroy`.
presenting_frame :: proc(
	self: ^Presenting,
	t: ^testing.T,
	token: u64,
	loc := #caller_location,
) -> (
	result: mln_engine.Frame_Result,
) {
	Env :: struct {
		map_:    ^mln_runtime.Map,
		results: [dynamic]mln_engine.Frame_Result,
	}
	demand_frame(self.map_, .Force, token, loc)
	env := Env{self.map_, make([dynamic]mln_engine.Frame_Result, support.process_allocator())}
	defer frame_results_destroy(&env.results)
	presenting_until(self, proc(env: ^Env) -> bool {
			extend_with_frame_results(&env.results, env.map_)
			return len(env.results) > 0
		}, &env, loc)
	testing.expect_value(t, len(env.results), 1, loc)
	testing.expect_value(t, env.results[0].origin, host(token), loc)
	result, env.results[0] = env.results[0], {}
	return result
}

// Sends a command and waits for its reply, servicing the session meanwhile.
presenting_done :: proc(
	self: ^Presenting,
	command: support.Closure(proc(env: rawptr, reply: mln_runtime.Reply($T)) -> mln_style.Error),
	loc := #caller_location,
) -> T {
	reply, receiver := waking_reply(T, &self.wakes)
	expect_ok(command.call(command.env, reply), loc)
	return presenting_wait_reply(self, receiver, loc)
}

// Waits for a reply made with `waking_reply` on `self.wakes`. Takes ownership of
// `receiver`.
presenting_wait_reply :: proc(
	self: ^Presenting,
	receiver: support.Receiver(mln_runtime.Reply_Result($T)),
	loc := #caller_location,
) -> T {
	Env :: struct {
		receiver: support.Receiver(mln_runtime.Reply_Result(T)),
		result:   mln_runtime.Reply_Result(T),
	}
	env := Env {
		receiver = receiver,
	}
	defer support.receiver_destroy(&env.receiver)
	presenting_until(self, proc(env: ^Env) -> bool {
			came: bool
			env.result, came, _ = support.receiver_try_recv(env.receiver)
			return came
		}, &env, loc)
	value, err := result_take(env.result)
	expect_ok(err, loc)
	return value
}

// Renders to `first`, releases the surface, then moves to `second`.
present :: proc(t: ^testing.T, map_: ^mln_runtime.Map, driver: mln_runtime.Driver, first, second: ^X11_Window) {
	host := Presenting {
		map_  = map_,
		wakes = count_make(),
	}
	defer presenting_destroy(&host)
	target := mln_engine.Map_Target_Surface {
		size    = {64, 48},
		surface = surface(first),
		device  = test_device(),
	}
	options := mln_runtime.Attach_Options {
		driver           = driver,
		frame_wake       = count_wake_after(&host.wakes, nil),
		driver_work_wake = count_wake_after(&host.wakes, nil),
	}
	reply, attached := waking_reply(struct {}, &host.wakes)
	expect_ok(mln_runtime.map_attach_target(map_, target, options, reply))
	if driver == .Caller_Thread {
		work, work_err := mln_runtime.map_take_driver_work(map_)
		expect_ok(work_err)
		host.driver = work
	}
	presenting_wait_reply(&host, attached)
	capabilities, capabilities_err := mln_runtime.map_render_capabilities(map_)
	expect_ok(capabilities_err)
	testing.expect(t, capabilities.presentation)
	testing.expect(t, render_snapshot(map_).has_target)

	shown := presenting_frame(&host, t, 1)
	defer mln_engine.frame_result_destroy(&shown)
	testing.expect_value(t, shown.disposition, mln_engine.Frame_Disposition.Rendered)
	testing.expect_value(t, frame_view(&shown).extent.size, mln_style.Size{64, 48})

	presenting_done(&host, command(map_, mln_runtime.map_release_target))
	testing.expect(t, !render_snapshot(map_).has_target)
	released := presenting_frame(&host, t, 2)
	defer mln_engine.frame_result_destroy(&released)
	testing.expect_value(t, released.disposition, mln_engine.Frame_Disposition.Target_Not_Ready)

	presenting_done(&host, command(map_, mln_runtime.map_set_surface, mln_style.Size{80, 40}, surface(second)))
	snapshot := render_snapshot(map_)
	testing.expect(t, snapshot.has_target)
	testing.expect_value(t, snapshot.extent.size, mln_style.Size{80, 40})
	moved := presenting_frame(&host, t, 3)
	defer mln_engine.frame_result_destroy(&moved)
	testing.expect_value(t, moved.disposition, mln_engine.Frame_Disposition.Rendered)
	testing.expect_value(t, frame_view(&moved).extent.size, mln_style.Size{80, 40})

	presenting_done(&host, command(map_, mln_runtime.map_detach_target))
}

@(test)
surfaces_window__surface_sessions_present_release_and_move_between_windows :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs an X server") do return
	context.allocator = support.process_allocator()
	api, problem := x11.load()
	if !testing.expect_value(t, problem, "") do return
	api.InitThreads()
	first := x11_window_create(t, api, {64, 48})
	defer support.arc_release(first)
	second := x11_window_create(t, api, {80, 40})
	defer support.arc_release(second)
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_set_style_json, STYLE))
	present(t, &map_, .Core_Worker, first, second)
	present(t, &map_, .Caller_Thread, first, second)
}
