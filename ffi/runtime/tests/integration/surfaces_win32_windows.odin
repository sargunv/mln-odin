#+test
#+private file
package mln_ffi_runtime_tests_integration

// Surface sessions that present to Win32 windows, which take no session and
// no frame while they are minimized. Each window has a thread of its own
// that processes its messages, as a host's window does. A backend without a
// device that presents to Win32 windows is skipped.

import "core:fmt"
import "core:strings"
import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import raw_window_handle "mln:third_party/raw_window_handle"

SIZE :: mln_style.Size{64, 64}

STYLE :: `{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#00ff00"}}]}`

// A shown pop-up window, whose client area is the whole window, on a thread that
// processes its messages until the window closes as its last reference goes.
Win32_Window :: struct {
	using arc: support.Arc,
	window:    mln_gfx.Window,
	hwnd:      win32.HWND,
	thread:    ^thread.Thread, // Owned.
}

@(rodata)
win32_window_vtable := mln_gfx.Window_VTable {
	window_handle  = win32_window_window_handle,
	display_handle = win32_window_display_handle,
}

window_procedure :: proc "system" (
	window: win32.HWND,
	message: win32.UINT,
	wparam: win32.WPARAM,
	lparam: win32.LPARAM,
) -> win32.LRESULT {
	if message == win32.WM_DESTROY {
		win32.PostQuitMessage(0)
		return 0
	}
	return win32.DefWindowProcW(window, message, wparam, lparam)
}

// Makes a window, shows it and sends it to the test, then processes its messages. `data` is
// the `^support.Sender(win32.HWND)`, valid until it sends.
window_thread :: proc(data: rawptr) {
	context = support.thread_context(support.process_allocator())
	defer support.run_thread_destructors()
	created := (^support.Sender(win32.HWND))(data)^
	instance := win32.HINSTANCE(win32.GetModuleHandleW(nil))
	class := win32.WNDCLASSW {
		lpfnWndProc   = window_procedure,
		hInstance     = instance,
		lpszClassName = "MlnRuntimeTestWin32Window",
	}
	// A second registration fails, and keeps the first.
	win32.RegisterClassW(&class)
	window := win32.CreateWindowExW(
		win32.WS_EX_NOACTIVATE | win32.WS_EX_TOOLWINDOW,
		class.lpszClassName,
		class.lpszClassName,
		win32.WS_POPUP,
		0,
		0,
		i32(SIZE.width),
		i32(SIZE.height),
		nil,
		nil,
		instance,
		nil,
	)
	fmt.assertf(window != nil, "a window")
	win32.ShowWindow(window, win32.SW_SHOWNOACTIVATE)
	support.sender_send(created, window)
	message: win32.MSG
	for win32.GetMessageW(&message, nil, 0, 0) > 0 {
		win32.TranslateMessage(&message)
		win32.DispatchMessageW(&message)
	}
}

// A strong reference; let go of it with `support.arc_release`.
win32_window_create :: proc() -> ^Win32_Window {
	created, made := support.channel_make(win32.HWND, nil, support.process_allocator())
	defer support.sender_destroy(&created)
	defer support.receiver_destroy(&made)
	thread_ := thread.create_and_start_with_data(&created, window_thread)
	self := support.arc_create(
		Win32_Window{hwnd = receive(made), thread = thread_},
		win32_window_destroy,
		support.process_allocator(),
	)
	self.window = {
		owner  = &self.arc,
		vtable = &win32_window_vtable,
	}
	return self
}

win32_window_destroy :: proc(self: ^Win32_Window) {
	win32.PostMessageW(self.hwnd, win32.WM_CLOSE, 0, 0)
	thread.join(self.thread)
	thread.destroy(self.thread)
}

win32_window_window_handle :: proc(
	window: ^raw_window_handle.Has_Window_Handle,
) -> (
	handle: raw_window_handle.Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	self := container_of((^mln_gfx.Window)(window), Win32_Window, "window")
	return {raw = raw_window_handle.Win32_Window_Handle{hwnd = int(uintptr(self.hwnd))}}, .None
}

win32_window_display_handle :: proc(
	_: ^raw_window_handle.Has_Display_Handle,
) -> (
	handle: raw_window_handle.Display_Handle,
	err: raw_window_handle.Handle_Error,
) {
	return {raw = raw_window_handle.Windows_Display_Handle{}}, .None
}

// Minimizes or restores the window, and waits until it is.
win32_window_set_minimized :: proc(self: ^Win32_Window, minimized: bool) {
	// The window's thread handles the messages.
	win32.ShowWindow(self.hwnd, win32.SW_SHOWMINNOACTIVE if minimized else win32.SW_SHOWNOACTIVATE)
	Env :: struct {
		window:    ^Win32_Window,
		minimized: bool,
	}
	env := Env{self, minimized}
	eventually(proc(env: ^Env) -> bool {return bool(win32.IsIconic(env.window.hwnd)) == env.minimized}, &env)
}

// Another strong reference, as a surface takes one.
win32_window_retain :: proc(self: ^Win32_Window) -> ^mln_gfx.Window {
	return mln_gfx.window_retain(&self.window)
}

surface :: proc(window: ^Win32_Window) -> mln_engine.Device_Surface {
	return mln_engine.device_surface_window(win32_window_retain(window))
}

// Free it with `mln_runtime.map_destroy`.
green_map :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> mln_runtime.Map {
	made := map_(runtime_, loc)
	wait(command(&made, mln_runtime.map_set_style_json, STYLE), loc)
	return made
}

// Demands a forced frame, and takes the disposition of its result, the only one.
frame :: proc(session: ^Session, token: u64, loc := #caller_location) -> mln_engine.Frame_Disposition {
	result := session_frame(session, .Force, token, loc)
	defer mln_engine.frame_result_destroy(&result)
	return result.disposition
}

// A device of `backend` that presents to Win32 windows. Free it with
// `mln_engine.target_device_destroy`.
presenting_device :: proc(backend: mln_gfx.Type) -> (device: mln_engine.Target_Device, ok: bool) {
	if !backend_selected(backend) do return
	made, err := mln_engine.target_device_with_backend(
		backend,
		mln_engine.DEVICE_OPTIONS_DEFAULT,
		support.process_allocator(),
	)
	if err != nil {
		fmt.eprintfln("skipped: no %v device: %s", backend, err.message)
		return
	}
	if !mln_engine.target_device_presents_to(&made, .Win32) {
		fmt.eprintfln("skipped: the %v device presents to no Win32 window", backend)
		mln_engine.target_device_destroy(&made)
		return
	}
	return made, true
}

// Non-interactive Windows sessions (such as CI runners in Session 0) have no
// desktop compositor, so DXGI refuses flip-model HWND swap chains with
// `DXGI_ERROR_NOT_CURRENTLY_AVAILABLE` (`0x887A0022`).
is_headless_session :: proc(message: string) -> bool {
	lower := strings.to_lower(message, context.temp_allocator)
	return strings.contains(lower, "0x887a0022") || strings.contains(lower, "dxgi_error_not_currently_available")
}

foreign import kernel32 "system:kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	ProcessIdToSessionId :: proc(process: win32.DWORD, session: ^win32.DWORD) -> win32.BOOL ---
}

// Whether this process's session shows its windows: it isn't session 0,
// which services run in, and its window station is visible. A session that
// shows none, such as a CI runner's, still has windows and their sizes, but
// nothing presents to them: Mesa's software Win32 WSI, for one, fails to copy
// each frame into the window and drops it.
shows_windows :: proc() -> bool {
	// `WSF_VISIBLE`.
	VISIBLE :: win32.DWORD(1)
	session: win32.DWORD
	if !ProcessIdToSessionId(win32.GetCurrentProcessId(), &session) || session == 0 {
		return false
	}
	station := win32.GetProcessWindowStation()
	if station == nil {
		return false
	}
	flags: win32.USEROBJECTFLAGS
	queried := win32.GetUserObjectInformationW(win32.HANDLE(station), .UOI_FLAGS, &flags, size_of(flags), nil)
	return bool(queried) && flags.dwFlags & VISIBLE != 0
}

// A minimized window takes no session and no replacement, and a session's
// window takes no frame while it is minimized, and the next one once it is
// restored. In a session that shows no windows, which presents no frame to
// them, only the refusals are checked.
@(test)
surfaces_win32__a_minimized_window_takes_no_session_and_no_frames_on_each_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := green_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	shows_windows := shows_windows()
	for backend in ([?]mln_gfx.Type{.Vulkan, .D3_D12, .Web_GPU}) {
		device, has_device := presenting_device(backend)
		if !has_device do continue
		minimized, shown := win32_window_create(), win32_window_create()
		defer support.arc_release(minimized)
		defer support.arc_release(shown)
		win32_window_set_minimized(minimized, true)
		target := mln_engine.Map_Target_Surface {
			size    = SIZE,
			surface = surface(minimized),
			device  = mln_engine.target_device_clone(&device),
		}
		refused := mln_runtime.map_attach_target(&map_, target, {}, mln_runtime.reply_ignore(struct {}))
		expect_kind(t, refused, .Invalid_State, fmt.tprint(backend))

		target = {
			size    = SIZE,
			surface = surface(shown),
			device  = device,
		}
		session, attached, attach_err := session_attach(&map_, target, {})
		expect_ok(attach_err)
		defer session_destroy(&session)
		if _, err := reply_waiter_wait(attached); err != nil {
			if err.kind == .Unsupported || is_headless_session(err.message) {
				fmt.eprintfln("skipped: %v cannot present to a Win32 HWND in this session: %s", backend, err.message)
				wait(command(&map_, mln_runtime.map_detach_target))
				continue
			}
			testing.expectf(t, false, "%v: attach failed: %s", backend, err.message)
			return
		}
		if shows_windows {
			disposition := frame(&session, 1)
			testing.expectf(t, disposition == .Rendered, "%v: %v", backend, disposition)
		}
		refused = mln_runtime.map_set_surface(
			&session.map_,
			SIZE,
			surface(minimized),
			mln_runtime.reply_ignore(mln_runtime.Applied),
		)
		expect_kind(t, refused, .Invalid_State, fmt.tprint(backend))

		if shows_windows {
			win32_window_set_minimized(shown, true)
			for token in ([?]u64{2, 3}) {
				disposition := frame(&session, token)
				testing.expectf(t, disposition == .Target_Not_Ready, "%v: %v", backend, disposition)
			}
			win32_window_set_minimized(shown, false)
			disposition := frame(&session, 4)
			testing.expectf(t, disposition == .Rendered, "%v: %v", backend, disposition)
		} else {
			fmt.eprintfln("skipped: %v's frames, which this session shows in no window", backend)
		}
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}
}

// What a target did with a frame.
Clear_Frame :: enum {
	// It took no frame.
	None,
	Presented,
	Dropped,
	Other,
}

// Draws a frame that clears `target`, a target on `backend`, as a renderer
// would: where it went.
clear_frame :: proc(backend: ^mln_gfx.Renderer_Backend, target: ^mln_gfx.Frame_Target) -> Clear_Frame {
	gpu := backend.vtable.gpu(backend)
	image, taken := mln_gfx.frame_target_begin_frame(target, gpu)
	if !taken do return .None
	pass := mln_gfx.Pass_Desc {
		label = "frame",
		color = mln_gfx.Color_Attachment{texture = image.color, load = mln_gfx.Rgba{1, 0, 0, 1}},
	}
	if depth_stencil, has := image.depth_stencil.?; has {
		pass.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard)
	}
	if mln_gfx.gpu_begin_pass(gpu, &pass) != nil do return .None
	if mln_gfx.gpu_end_pass(gpu) != nil do return .None
	if mln_gfx.gpu_flush(gpu, .No) != nil do return .None
	handoff, err := mln_gfx.frame_target_end_frame(target, gpu)
	if err != nil do return .None
	#partial switch _ in handoff {
	case mln_gfx.Handoff_Presented:
		return .Presented
	case mln_gfx.Handoff_Dropped:
		return .Dropped
	}
	return .Other
}

when mln_runtime.HAS_VULKAN {
	// A Vulkan target finds a minimized window out through its surface alone,
	// without the window's state: no target is made on a surface of an empty
	// extent, and a target whose window is minimized takes no frame until the
	// window is restored, whether or not the WSI finds its swapchain out of date
	// (Mesa's software one may go on presenting to it). The driver may first
	// report the swapchain as suboptimal, as Wine does, which has the target
	// rebuild it a few frames later, so some frames may present before the
	// target finds out. In a session that shows no windows, a frame the target
	// takes may be dropped rather than presented.
	@(test)
	surfaces_win32__a_vulkan_target_takes_no_frame_once_its_window_is_minimized :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := presenting_device(.Vulkan)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		shows_windows := shows_windows()
		expect_taken :: proc(t: ^testing.T, frame: Clear_Frame, shows_windows: bool, loc := #caller_location) {
			if shows_windows {
				testing.expect_value(t, frame, Clear_Frame.Presented, loc = loc)
			} else {
				testing.expect(t, frame != .None, "the target took no frame", loc = loc)
			}
		}
		window := win32_window_create()
		defer support.arc_release(window)
		backend, backend_err := mln_vulkan.renderer_backend_presenting(&device.(mln_engine.Target_Device_Vulkan))
		if !testing.expectf(t, backend_err == nil, "%v", backend_err) do return
		defer mln_vulkan.renderer_backend_destroy(&backend)
		size := mln_gfx.Size{SIZE.width, SIZE.height}
		target, err := mln_vulkan.surface_target_make(&backend, win32_window_retain(window), size, true)
		if !testing.expectf(t, err == nil, "%v", err) do return
		defer mln_vulkan.surface_target_destroy(&target)
		defer mln_gfx.frame_target_tear_down(&target.frame_target, &backend.gpu.gpu)
		expect_taken(t, clear_frame(&backend.renderer_backend, &target.frame_target), shows_windows)
		win32_window_set_minimized(window, true)
		_, refused := mln_vulkan.surface_target_make(&backend, win32_window_retain(window), size, true)
		expect_kind(t, mln_style.Error(refused), .Invalid_State)
		frames: [12]Clear_Frame
		for &taken in frames {
			taken = clear_frame(&backend.renderer_backend, &target.frame_target)
		}
		rest := frames[:]
		for len(rest) > 0 && rest[0] == .Presented {
			rest = rest[1:]
		}
		found_out := len(rest) > 0
		for len(rest) > 0 && rest[0] == .Dropped {
			rest = rest[1:]
		}
		for taken in rest {
			found_out &&= taken == .None
		}
		testing.expectf(t, found_out, "the frames to the minimized window: %v", frames)
		testing.expectf(t, frames[11] == .None, "the frames to the minimized window: %v", frames)
		win32_window_set_minimized(window, false)
		expect_taken(t, clear_frame(&backend.renderer_backend, &target.frame_target), shows_windows)
	}
}

when mln_runtime.HAS_D3D12 {
	// A D3D12 target takes no frame while its window is minimized, and no target
	// is made on a minimized window: DXGI's flip-model swap chains present
	// nothing to one.
	@(test)
	surfaces_win32__a_d3d12_target_takes_no_frame_while_its_window_is_minimized :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := presenting_device(.D3_D12)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		backend, backend_err := mln_d3d12.renderer_backend_make(&device.(mln_engine.Target_Device_D3d12))
		if !testing.expectf(t, backend_err == nil, "%v", backend_err) do return
		defer mln_d3d12.renderer_backend_destroy(&backend)
		window := win32_window_create()
		defer support.arc_release(window)
		size := mln_gfx.Size{SIZE.width, SIZE.height}
		target, err := mln_d3d12.surface_target_make(&backend, win32_window_retain(window), size)
		if err != nil {
			if is_headless_session(err.message) {
				fmt.eprintfln("skipped: no interactive Windows desktop for D3D12 HWND swap chains: %s", err.message)
				return
			}
			testing.expectf(t, false, "D3D12 surface_target_make failed: %s", err.message)
			return
		}
		defer mln_d3d12.surface_target_destroy(&target)
		gpu := backend.renderer_backend.vtable.gpu(&backend.renderer_backend)
		defer mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
		testing.expect_value(t, clear_frame(&backend.renderer_backend, &target.frame_target), Clear_Frame.Presented)
		// A resize takes buffers of the new size before the next frame.
		mln_gfx.frame_target_resize(&target.frame_target, gpu, {32, 48})
		testing.expect_value(t, clear_frame(&backend.renderer_backend, &target.frame_target), Clear_Frame.Presented)
		mln_gfx.frame_target_resize(&target.frame_target, gpu, size)
		win32_window_set_minimized(window, true)
		_, refused := mln_d3d12.surface_target_make(&backend, win32_window_retain(window), size)
		expect_kind(t, mln_style.Error(refused), .Invalid_State)
		testing.expect_value(t, clear_frame(&backend.renderer_backend, &target.frame_target), Clear_Frame.None)
		win32_window_set_minimized(window, false)
		testing.expect_value(t, clear_frame(&backend.renderer_backend, &target.frame_target), Clear_Frame.Presented)
	}

	foreign import dcomp "system:dcomp.lib"

	@(default_calling_convention = "system")
	foreign dcomp {
		DCompositionCreateDevice2 :: proc(rendering_device: ^win32.IUnknown, riid: ^win32.IID, device: ^rawptr) -> win32.HRESULT ---
	}

	// `IDCompositionDesktopDevice`, as far as its `CreateTargetForHwnd`.
	Desktop_Device :: struct #raw_union {
		#subtype unknown: win32.IUnknown,
		using vtable:     ^Desktop_Device_VTable,
	}

	Desktop_Device_VTable :: struct {
		using unknown_vtable: win32.IUnknown_VTable,
		Commit:               proc "system" (this: ^Desktop_Device) -> win32.HRESULT,
		_:                    [2]rawptr,
		CreateVisual:         proc "system" (this: ^Desktop_Device, visual: ^^win32.IUnknown) -> win32.HRESULT,
		// The surfaces, transforms, clip and animation.
		_:                    [17]rawptr,
		CreateTargetForHwnd:  proc "system" (
			this: ^Desktop_Device,
			hwnd: win32.HWND,
			topmost: win32.BOOL,
			target: ^^Composition_Target,
		) -> win32.HRESULT,
	}

	// `IDCompositionTarget`.
	Composition_Target :: struct #raw_union {
		#subtype unknown: win32.IUnknown,
		using vtable:     ^Composition_Target_VTable,
	}

	Composition_Target_VTable :: struct {
		using unknown_vtable: win32.IUnknown_VTable,
		SetRoot:              proc "system" (this: ^Composition_Target, visual: ^win32.IUnknown) -> win32.HRESULT,
	}

	@(rodata)
	desktop_device_uuid := win32.IID{0x5f4633fe, 0x1e08, 0x4cb8, {0x8c, 0x75, 0xce, 0x24, 0x33, 0x3f, 0x56, 0x02}}

	composition_surface :: proc(visual: ^win32.IUnknown, loc := #caller_location) -> mln_engine.Device_Surface {
		composition, err := mln_d3d12.composition_from_visual(visual)
		expect_ok(mln_style.Error(err), loc)
		return mln_engine.device_surface_d3d12_composition(composition)
	}

	// A session on D3D12 presents to a DirectComposition visual through a
	// composition swap chain, which the visual shows once its device commits.
	@(test)
	surfaces_win32__a_d3d12_session_presents_to_a_direct_composition_visual :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := presenting_device(.D3_D12)
		if !has_device do return
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := green_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		window := win32_window_create()
		defer support.arc_release(window)
		// A non-interactive Windows session has no desktop compositor and denies
		// DirectComposition device creation.
		composition: ^Desktop_Device
		code := DCompositionCreateDevice2(nil, &desktop_device_uuid, (^rawptr)(&composition))
		if u32(code) == win32.E_ACCESSDENIED {
			fmt.eprintln("skipped: the session denies DirectComposition")
			mln_engine.target_device_destroy(&device)
			return
		}
		expect_call(code)
		defer com_release(&composition)
		target_: ^Composition_Target
		expect_call(composition->CreateTargetForHwnd(window.hwnd, true, &target_))
		defer com_release(&target_)
		visual: ^win32.IUnknown
		expect_call(composition->CreateVisual(&visual))
		defer com_release(&visual)
		expect_call(target_->SetRoot(visual))
		on_device: {
			target := mln_engine.Map_Target_Surface {
				size    = SIZE,
				surface = composition_surface(visual),
				device  = device,
			}
			session := attach_target(&map_, target)
			defer session_destroy(&session)
			expect_call(composition->Commit())
			testing.expect_value(t, frame(&session, 1), mln_engine.Frame_Disposition.Rendered)
			testing.expect_value(t, frame(&session, 2), mln_engine.Frame_Disposition.Rendered)
			wait(command(&session.map_, mln_runtime.map_detach_target))
		}
		// Without a device, the session makes a D3D12 one.
		without_device: {
			target := mln_engine.Map_Target_Surface {
				size    = SIZE,
				surface = composition_surface(visual),
			}
			session := attach_target(&map_, target)
			defer session_destroy(&session)
			testing.expect_value(t, frame(&session, 3), mln_engine.Frame_Disposition.Rendered)
			wait(command(&session.map_, mln_runtime.map_detach_target))
		}
	}
}
