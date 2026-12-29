package mln_examples_desktop

// The window and its event loop on Windows, through user32, and what the
// controls ask of the system: the clipboard, a link to open.
//
// Everything here runs on the main thread, except the procs of
// `Event_Loop_Proxy` and what a backend asks of `window_gfx_window`'s window.
//
// While the user drags or resizes the window, Windows runs an event loop of its
// own inside a message's dispatch. So the proxies' events are messages too, of
// a window that is never shown, and reach the app then.
//
// A trackpad's gestures reach a window as a wheel's scrolling only.

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:time"

import win32 "core:sys/windows"
import mln_gfx "mln:gfx"
import "mln:support"
import raw_window_handle "mln:third_party/raw_window_handle"

foreign import user32 "system:User32.lib"

// A keyboard layout.
@(private = "file")
HKL :: distinct rawptr

@(default_calling_convention = "system", private = "file")
foreign user32 {
	GetKeyboardLayout :: proc(thread: win32.DWORD) -> HKL ---
	ToUnicodeEx :: proc(virtual_key, scancode: win32.UINT, state: [^]win32.BYTE, buffer: [^]u16, length: i32, flags: win32.UINT, layout: HKL) -> i32 ---
}

@(private = "file")
LOG_TARGET :: "mln_desktop::host"

@(private = "file")
WINDOW_CLASS :: "mln-desktop"
// The class of the window that takes the proxies' messages.
@(private = "file")
WAKE_CLASS :: "mln-desktop-wake"

// A proxy sent the event loop an event.
@(private = "file")
WM_USER_EVENT :: win32.WM_APP
// The window's last reference went on another thread, and only this one may
// destroy it.
@(private = "file")
WM_LAST_RELEASE :: win32.WM_APP + 1

// ---- the event loop

// The application's event loop. Made and used on the main thread, which has one
// at a time. It stays in place while it runs.
//
// Free it with `event_loop_destroy`.
@(private)
Event_Loop :: struct {
	// What the proxies send, and `event_loop_run_app` hands the app.
	sender:        support.Sender(User_Event), // Owned.
	receiver:      support.Receiver(User_Event), // Owned.
	// The window that takes the proxies' messages.
	wake:          win32.HWND, // Owned.
	window_target: Active_Event_Loop,
	// The app of the turn at hand.
	app:           ^Host, // Borrowed: valid for the turn.
}

// The event loop whose turn it is, for the windows' procs. Used only on the main
// thread. Borrowed: valid for the turn.
@(private = "file")
running_loop: ^Event_Loop

// The window that owns what the app puts on the clipboard: the event loop's own.
// Used only on the main thread. Borrowed: valid while there is an event loop.
@(private = "file")
clipboard_owner: win32.HWND

// Registers the class `name` of windows whose messages `procedure` handles, once
// for the process.
@(private = "file")
register_class :: proc(name: cstring16, procedure: win32.WNDPROC) {
	class := win32.WNDCLASSEXW {
		cbSize        = size_of(win32.WNDCLASSEXW),
		lpfnWndProc   = procedure,
		hInstance     = win32.HINSTANCE(win32.GetModuleHandleW(nil)),
		lpszClassName = name,
	}
	// It fails for a class that an earlier event loop registered; one that is
	// missing fails the window's making.
	win32.RegisterClassExW(&class)
}

// The system's text for the last error, in temp memory.
@(private = "file", require_results)
last_error_text :: proc() -> string {
	code := win32.GetLastError()
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_os_error(&b, i32(code))
	return strings.to_string(b)
}

// Makes the process's windows ones that know of each display's scale factor. The
// error text lives in temp memory.
@(private, require_results)
event_loop_make :: proc() -> (event_loop: Event_Loop, err: Maybe(string)) {
	// It fails where a manifest or an earlier event loop has set it.
	win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	register_class(WINDOW_CLASS, window_procedure)
	register_class(WAKE_CLASS, wake_procedure)
	wake := win32.CreateWindowExW(
		0,
		WAKE_CLASS,
		"",
		0,
		0,
		0,
		0,
		0,
		win32.HWND_MESSAGE,
		nil,
		win32.HINSTANCE(win32.GetModuleHandleW(nil)),
		nil,
	)
	if wake == nil {
		return {}, strings.concatenate({"the event loop has no window for messages: ", last_error_text()}, context.temp_allocator)
	}
	clipboard_owner = wake
	sender, receiver := support.channel_make(User_Event, user_event_destroy, support.process_allocator())
	return {sender = sender, receiver = receiver, wake = wake}, nil
}

// Closes the channel, after which a proxy's events go nowhere.
@(private)
event_loop_destroy :: proc(self: ^Event_Loop) {
	support.sender_destroy(&self.sender)
	support.receiver_destroy(&self.receiver)
	if self.wake != nil {
		clipboard_owner = nil
		win32.DestroyWindow(self.wake)
	}
	self^ = {}
}

// A handle that sends the event loop events from any thread. Free it with
// `event_loop_proxy_destroy`.
@(private, require_results)
event_loop_create_proxy :: proc(self: ^Event_Loop) -> Event_Loop_Proxy {
	return {sender = support.sender_clone(self.sender), wake = self.wake}
}

// Runs the loop over `app`, which it borrows, until `active_event_loop_exit`.
// The error text lives in temp memory.
@(private)
event_loop_run_app :: proc(self: ^Event_Loop, app: ^Host) -> Maybe(string) {
	self.window_target.exit = false
	host_resumed(app, &self.window_target)
	for !self.window_target.exit {
		event_loop_turn(self, app)
	}
	return nil
}

// Sleeps until there are messages, for `timeout` milliseconds or without an end,
// and hands them to `app`.
@(private)
event_loop_turn :: proc(self: ^Event_Loop, app: ^Host, timeout := win32.INFINITE) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	self.app = app
	running_loop = self
	defer {
		running_loop = nil
		self.app = nil
	}
	// Each turn empties the queue, so this ends for the next message.
	win32.MsgWaitForMultipleObjects(0, nil, false, timeout, win32.QS_ALLINPUT)
	message: win32.MSG
	for !self.window_target.exit && win32.PeekMessageW(&message, nil, 0, 0, win32.PM_REMOVE) {
		win32.TranslateMessage(&message)
		win32.DispatchMessageW(&message)
	}
}

// The messages of the window that is never shown.
@(private = "file")
wake_procedure :: proc "system" (
	hwnd: win32.HWND,
	message: win32.UINT,
	wparam: win32.WPARAM,
	lparam: win32.LPARAM,
) -> win32.LRESULT {
	self := running_loop
	if message != WM_USER_EVENT || self == nil {
		return win32.DefWindowProcW(hwnd, message, wparam, lparam)
	}
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	for !self.window_target.exit {
		event, ok, _ := support.receiver_try_recv(self.receiver)
		if !ok {
			break
		}
		host_user_event(self.app, &self.window_target, event)
	}
	return 0
}

// What the app's handler reaches the running event loop through.
@(private)
Active_Event_Loop :: struct {
	exit: bool,
}

// Opens a window. A strong reference from `support.process_allocator()`;
// release it with `support.arc_release`, which closes the window. The error
// text lives in temp memory.
@(private, require_results)
active_event_loop_create_window :: proc(
	self: ^Active_Event_Loop,
	attributes: Window_Attributes,
) -> (
	window: ^Window,
	err: Maybe(string),
) {
	return window_create(attributes)
}

// Ends `event_loop_run_app` once the event at hand is handled.
@(private)
active_event_loop_exit :: proc(self: ^Active_Event_Loop) {
	self.exit = true
}

// Sends events to the event loop from any thread. Crosses threads.
//
// Free it with `event_loop_proxy_destroy`.
@(private)
Event_Loop_Proxy :: struct {
	sender: support.Sender(User_Event), // Owned.
	wake:   win32.HWND, // Borrowed: valid while the channel is open.
}

@(private, require_results)
event_loop_proxy_clone :: proc(self: ^Event_Loop_Proxy) -> Event_Loop_Proxy {
	return {sender = support.sender_clone(self.sender), wake = self.wake}
}

@(private)
event_loop_proxy_destroy :: proc(self: ^Event_Loop_Proxy) {
	support.sender_destroy(&self.sender)
	self^ = {}
}

// Hands `event` to the app on the main thread, after the events sent before
// it. False once the event loop is gone. Takes ownership of `event` on every
// path.
@(private)
event_loop_proxy_send_event :: proc(self: ^Event_Loop_Proxy, event: User_Event) -> (ok: bool) {
	if !support.sender_send(self.sender, event) {
		return false
	}
	win32.PostMessageW(self.wake, WM_USER_EVENT, 0, 0)
	return true
}

// ---- the window

// An open window. Always behind an Arc; the last release closes it. All but the
// handles are the main thread's.
@(private)
Window :: struct {
	using arc:      support.Arc,
	// What the backends take: the window's handle.
	gfx_window:     mln_gfx.Window,
	hwnd:           win32.HWND, // Owned.
	// Its content's size, as Windows last told; empty while it is minimized.
	size:           Physical_Size,
	scale_factor:   f64,
	focused:        bool,
	cursor:         Cursor_Icon,
	// Where the pointer is; nil outside.
	pointer:        Maybe(Physical_Position),
	// The mouse's buttons that went down in the window, which has the mouse until
	// they are up.
	buttons:        bit_set[Mouse_Button],
	// The modifiers that the app knows of.
	modifiers:      Modifiers_State,
	// The keys that are down, by `scancode_index`.
	keys:           [512]bool,
	// The first half of a character that comes as two messages.
	high_surrogate: u16,
}

@(private = "file", rodata)
window_vtable := mln_gfx.Window_VTable {
	window_handle  = window_gfx_window_handle,
	display_handle = window_gfx_display_handle,
}

@(private = "file", require_results)
window_create :: proc(attributes: Window_Attributes) -> (window: ^Window, err: Maybe(string)) {
	style := win32.DWORD(win32.WS_CAPTION | win32.WS_SYSMENU | win32.WS_MINIMIZEBOX)
	if attributes.resizable {
		style |= win32.WS_SIZEBOX | win32.WS_MAXIMIZEBOX
	}
	if attributes.fullscreen {
		style = win32.WS_POPUP
	}
	hwnd := win32.CreateWindowExW(
		win32.WS_EX_APPWINDOW,
		WINDOW_CLASS,
		win32.utf8_to_wstring(attributes.title),
		style,
		win32.CW_USEDEFAULT,
		win32.CW_USEDEFAULT,
		win32.CW_USEDEFAULT,
		win32.CW_USEDEFAULT,
		nil,
		nil,
		win32.HINSTANCE(win32.GetModuleHandleW(nil)),
		nil,
	)
	if hwnd == nil {
		return nil, strings.concatenate({"Windows makes no window: ", last_error_text()}, context.temp_allocator)
	}
	window = support.arc_create(
		Window{hwnd = hwnd, scale_factor = dpi_scale_factor(win32.GetDpiForWindow(hwnd))},
		window_destroy,
		support.process_allocator(),
	)
	window.gfx_window = {
		owner  = &window.arc,
		vtable = &window_vtable,
	}
	// Its display, and so its scale factor, is known only now.
	if attributes.fullscreen {
		info := win32.MONITORINFO {
			cbSize = size_of(win32.MONITORINFO),
		}
		if win32.GetMonitorInfoW(win32.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST), &info) {
			monitor := info.rcMonitor
			win32.SetWindowPos(
				hwnd,
				win32.HWND_TOP,
				monitor.left,
				monitor.top,
				monitor.right - monitor.left,
				monitor.bottom - monitor.top,
				win32.SWP_NOACTIVATE,
			)
		}
	} else {
		window_resize(window, logical_size_to_physical(attributes.inner_size, window.scale_factor))
	}
	win32.ShowWindow(hwnd, win32.SW_SHOW)
	client: win32.RECT
	win32.GetClientRect(hwnd, &client)
	window.size = {u32(max(client.right, 0)), u32(max(client.bottom, 0))}
	window.focused = win32.GetFocus() == hwnd
	// From here on `window_procedure` finds the window.
	win32.SetWindowLongPtrW(hwnd, win32.GWLP_USERDATA, win32.LONG_PTR(uintptr(window)))
	return window, nil
}

// Physical pixels per logical pixel at `dpi`.
@(private = "file", require_results)
dpi_scale_factor :: proc(dpi: win32.UINT) -> f64 {
	return f64(dpi) / win32.USER_DEFAULT_SCREEN_DPI if dpi != 0 else 1
}

// Closes the window.
@(private)
window_destroy :: proc(self: ^Window) {
	if self.hwnd == nil {
		return
	}
	win32.SetWindowLongPtrW(self.hwnd, win32.GWLP_USERDATA, 0)
	if win32.GetWindowThreadProcessId(self.hwnd, nil) == win32.GetCurrentThreadId() {
		win32.DestroyWindow(self.hwnd)
	} else {
		win32.PostMessageW(self.hwnd, WM_LAST_RELEASE, 0, 0)
	}
	self.hwnd = nil
}

// The window for a backend's surfaces: a strong reference, which keeps the window
// open and may be let go on any thread, the last one only while no event loop
// takes its turn.
@(private, require_results)
window_gfx_window :: proc(self: ^Window) -> ^mln_gfx.Window {
	return mln_gfx.window_retain(&self.gfx_window)
}

@(private = "file")
window_gfx_window_handle :: proc(
	h: ^raw_window_handle.Has_Window_Handle,
) -> (
	handle: raw_window_handle.Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	// The slot takes the `^Window` as its interface pointer (see
	// `mln_gfx.Window`).
	self := container_of((^mln_gfx.Window)(h), Window, "gfx_window")
	raw := window_window_handle(self) or_return
	return {raw = raw}, .None
}

@(private = "file")
window_gfx_display_handle :: proc(
	h: ^raw_window_handle.Has_Display_Handle,
) -> (
	handle: raw_window_handle.Display_Handle,
	err: raw_window_handle.Handle_Error,
) {
	return {raw = raw_window_handle.Windows_Display_Handle{}}, .None
}

@(private, require_results)
window_window_handle :: proc(
	self: ^Window,
) -> (
	handle: raw_window_handle.Raw_Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	if self.hwnd == nil {
		return {}, .Unavailable
	}
	return raw_window_handle.Win32_Window_Handle {
			hwnd = int(uintptr(self.hwnd)),
			hinstance = int(uintptr(win32.GetModuleHandleW(nil))),
		},
		.None
}

// Physical pixels per logical pixel.
@(private, require_results)
window_scale_factor :: proc(self: ^Window) -> f64 {
	return self.scale_factor
}

// The content's size, empty while the window is minimized.
@(private, require_results)
window_inner_size :: proc(self: ^Window) -> Physical_Size {
	return self.size
}

// Resizes the content. The new size comes as an event, so it is never ok.
@(private)
window_request_inner_size :: proc(self: ^Window, size: Logical_Size(f64)) -> (applied: Physical_Size, ok: bool) {
	window_resize(self, logical_size_to_physical(size, self.scale_factor))
	return {}, false
}

@(private = "file")
window_resize :: proc(self: ^Window, size: Physical_Size) {
	if self.hwnd == nil {
		return
	}
	rect := win32.RECT {
		right  = i32(clamp(size.width, 1, u32(max(u16)))),
		bottom = i32(clamp(size.height, 1, u32(max(u16)))),
	}
	win32.AdjustWindowRectExForDpi(
		&rect,
		win32.DWORD(win32.GetWindowLongPtrW(self.hwnd, win32.GWL_STYLE)),
		false,
		win32.DWORD(win32.GetWindowLongPtrW(self.hwnd, win32.GWL_EXSTYLE)),
		win32.GetDpiForWindow(self.hwnd),
	)
	win32.SetWindowPos(
		self.hwnd,
		nil,
		0,
		0,
		rect.right - rect.left,
		rect.bottom - rect.top,
		win32.SWP_NOMOVE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE,
	)
}

@(private)
window_set_title :: proc(self: ^Window, title: string) {
	win32.SetWindowTextW(self.hwnd, win32.utf8_to_wstring(title))
}

// Whether the window's are the keys.
@(private, require_results)
window_has_focus :: proc(self: ^Window) -> bool {
	return self.focused
}

// The cursor over the window's content.
@(private)
window_set_cursor :: proc(self: ^Window, icon: Cursor_Icon) {
	if self.cursor == icon {
		return
	}
	self.cursor = icon
	// Elsewhere the cursor is another window's.
	if self.pointer != nil {
		win32.SetCursor(cursor_handle(icon))
	}
}

// The system's cursor, which it keeps.
@(private = "file", require_results)
cursor_handle :: proc(icon: Cursor_Icon) -> win32.HCURSOR {
	name: rawptr
	switch icon {
	case .Default:
		name = win32._IDC_ARROW
	case .Pointing_Hand:
		name = win32._IDC_HAND
	case .Text:
		name = win32._IDC_IBEAM
	}
	return win32.LoadCursorW(nil, cstring16(name))
}

// The refresh rate of the window's display.
@(private, require_results)
window_refresh_rate_millihertz :: proc(self: ^Window) -> (rate: u32, ok: bool) {
	info := win32.MONITORINFOEXW {
		cbSize = size_of(win32.MONITORINFOEXW),
	}
	monitor := win32.MonitorFromWindow(self.hwnd, .MONITOR_DEFAULTTONEAREST)
	if !win32.GetMonitorInfoW(monitor, &info) {
		return 0, false
	}
	mode := win32.DEVMODEW {
		dmSize = size_of(win32.DEVMODEW),
	}
	if !win32.EnumDisplaySettingsW(cstring16(&info.szDevice[0]), win32.ENUM_CURRENT_SETTINGS, &mode) {
		return 0, false
	}
	// 0 and 1 stand for the hardware's default.
	return mode.dmDisplayFrequency * 1000, mode.dmDisplayFrequency > 1
}

// ---- the window's messages

@(private = "file")
window_procedure :: proc "system" (
	hwnd: win32.HWND,
	message: win32.UINT,
	wparam: win32.WPARAM,
	lparam: win32.LPARAM,
) -> win32.LRESULT {
	if message == WM_LAST_RELEASE {
		win32.DestroyWindow(hwnd)
		return 0
	}
	self := (^Window)(uintptr(win32.GetWindowLongPtrW(hwnd, win32.GWLP_USERDATA)))
	loop := running_loop
	if self == nil || loop == nil {
		return win32.DefWindowProcW(hwnd, message, wparam, lparam)
	}
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if result, handled := window_message(self, loop.app, message, wparam, lparam); handled {
		return result
	}
	return win32.DefWindowProcW(hwnd, message, wparam, lparam)
}

// Hands `app` what the message means. Not handled where Windows is to act on it
// too.
@(private = "file", require_results)
window_message :: proc(
	self: ^Window,
	app: ^Host,
	message: win32.UINT,
	wparam: win32.WPARAM,
	lparam: win32.LPARAM,
) -> (
	result: win32.LRESULT,
	handled: bool,
) {
	switch message {
	case win32.WM_CLOSE:
		host_window_event(app, Window_Event_Close_Requested{})
		return 0, true
	case win32.WM_PAINT:
		// The window's proc of the system validates what is to be painted.
		host_window_event(app, Window_Event_Redraw_Requested{})
	case win32.WM_ERASEBKGND:
		// The last frame stays until the next.
		return 1, true
	case win32.WM_SIZE:
		size := Physical_Size{u32(win32.LOWORD(lparam)), u32(win32.HIWORD(lparam))}
		if wparam == win32.SIZE_MINIMIZED {
			size = {}
		}
		if size != self.size {
			self.size = size
			host_window_event(app, Window_Event_Resized(size))
		}
		return 0, true
	case win32.WM_DPICHANGED:
		self.scale_factor = dpi_scale_factor(win32.UINT(win32.LOWORD(wparam)))
		host_window_event(app, Window_Event_Scale_Factor_Changed{scale_factor = self.scale_factor})
		// Where the window keeps its size in logical pixels.
		rect := (^win32.RECT)(uintptr(lparam))
		win32.SetWindowPos(
			self.hwnd,
			nil,
			rect.left,
			rect.top,
			rect.right - rect.left,
			rect.bottom - rect.top,
			win32.SWP_NOZORDER | win32.SWP_NOACTIVATE,
		)
		return 0, true
	case win32.WM_SETFOCUS:
		window_set_focus(self, app, true)
		return 0, true
	case win32.WM_KILLFOCUS:
		window_set_focus(self, app, false)
		return 0, true
	case win32.WM_SETCURSOR:
		if win32.LOWORD(lparam) == win32.HTCLIENT {
			win32.SetCursor(cursor_handle(self.cursor))
			return 1, true
		}
	case win32.WM_KEYDOWN, win32.WM_KEYUP:
		window_key(self, app, message, wparam, lparam)
		return 0, true
	case win32.WM_SYSKEYDOWN:
		window_key(self, app, message, wparam, lparam)
	case win32.WM_SYSKEYUP:
		window_key(self, app, message, wparam, lparam)
		// The Alt key alone would open the window's menu.
		return 0, true
	case win32.WM_MENUCHAR:
		// Without it, a key with Alt beeps.
		MNC_CLOSE :: 1
		return MNC_CLOSE << 16, true
	case win32.WM_CHAR:
		window_character(self, app, u16(wparam))
		return 0, true
	case win32.WM_MOUSEMOVE:
		window_pointer_moved(self, app, client_position(lparam))
		return 0, true
	case win32.WM_MOUSELEAVE:
		self.pointer = nil
		host_window_event(app, Window_Event_Cursor_Left{})
		return 0, true
	case win32.WM_LBUTTONDOWN, win32.WM_LBUTTONUP:
		window_button(self, app, .Left, message == win32.WM_LBUTTONDOWN, lparam)
		return 0, true
	case win32.WM_RBUTTONDOWN, win32.WM_RBUTTONUP:
		window_button(self, app, .Right, message == win32.WM_RBUTTONDOWN, lparam)
		return 0, true
	case win32.WM_MBUTTONDOWN, win32.WM_MBUTTONUP:
		window_button(self, app, .Middle, message == win32.WM_MBUTTONDOWN, lparam)
		return 0, true
	case win32.WM_XBUTTONDOWN, win32.WM_XBUTTONUP:
		button := Mouse_Button.Back if win32.HIWORD(wparam) == win32.XBUTTON1 else .Forward
		window_button(self, app, button, message == win32.WM_XBUTTONDOWN, lparam)
		return 1, true
	case win32.WM_MOUSEWHEEL, win32.WM_MOUSEHWHEEL:
		window_set_modifiers(self, app, keyboard_modifiers())
		lines := f32(i16(win32.HIWORD(wparam))) / win32.WHEEL_DELTA
		// The horizontal wheel turns right for a positive value.
		delta := Mouse_Scroll_Delta_Line_Delta{0, lines} if message == win32.WM_MOUSEWHEEL else {-lines, 0}
		host_window_event(app, Window_Event_Mouse_Wheel{delta = delta, phase = .Moved})
		return 0, true
	case win32.WM_POINTERDOWN, win32.WM_POINTERUPDATE, win32.WM_POINTERUP, win32.WM_POINTERCAPTURECHANGED:
		// A touch that is handled here moves no mouse. A pen is left to be one.
		return 0, window_touch(self, app, message, u32(win32.LOWORD(wparam)))
	}
	return 0, false
}

@(private = "file")
window_set_focus :: proc(self: ^Window, app: ^Host, focused: bool) {
	if self.focused == focused {
		return
	}
	self.focused = focused
	if focused {
		host_window_event(app, Window_Event_Focused(true))
		window_set_modifiers(self, app, keyboard_modifiers())
		return
	}
	window_set_modifiers(self, app, {})
	// Another window gets the releases of the keys that are down.
	for down, index in self.keys {
		if !down {
			continue
		}
		released := Key_Event {
			physical_key = key_code_from_windows_scancode(u8(index), index > 0xff),
			state        = .Released,
		}
		host_window_event(app, Window_Event_Keyboard_Input{event = released, is_synthetic = true})
	}
	self.keys = {}
	host_window_event(app, Window_Event_Focused(false))
}

// Tells the app the modifiers, if they are others than it knows.
@(private = "file")
window_set_modifiers :: proc(self: ^Window, app: ^Host, modifiers: Modifiers_State) {
	if self.modifiers == modifiers {
		return
	}
	self.modifiers = modifiers
	host_window_event(app, Window_Event_Modifiers_Changed(modifiers))
}

@(private = "file", require_results)
key_is_down :: proc(virtual_key: i32) -> bool {
	return win32.GetKeyState(virtual_key) < 0
}

// Whether AltGr is held, for which Windows also has a left Control go down.
@(private = "file", require_results)
alt_gr_is_down :: proc() -> bool {
	return key_is_down(win32.VK_RMENU) && key_is_down(win32.VK_LCONTROL)
}

// The modifiers as of the message at hand. AltGr is none: it types characters.
@(private = "file", require_results)
keyboard_modifiers :: proc() -> (state: Modifiers_State) {
	if key_is_down(win32.VK_SHIFT) do state += {.Shift}
	if key_is_down(win32.VK_CONTROL) do state += {.Control}
	if key_is_down(win32.VK_MENU) do state += {.Alt}
	if key_is_down(win32.VK_LWIN) || key_is_down(win32.VK_RWIN) do state += {.Super}
	if alt_gr_is_down() do state -= {.Control, .Alt}
	return
}

// A key went down, repeats or went up.
@(private = "file")
window_key :: proc(self: ^Window, app: ^Host, message: win32.UINT, wparam: win32.WPARAM, lparam: win32.LPARAM) {
	pressed := message == win32.WM_KEYDOWN || message == win32.WM_SYSKEYDOWN
	flags := win32.HIWORD(lparam)
	scancode, extended := u8(flags), flags & win32.KF_EXTENDED != 0
	if scancode == 0 {
		// A program that types may name the key's meaning alone.
		code := win32.MapVirtualKeyW(win32.UINT(wparam), win32.MAPVK_VK_TO_VSC_EX)
		scancode, extended = u8(code), code & 0xff00 == 0xe000
	}
	window_set_modifiers(self, app, keyboard_modifiers())
	text: string
	if message == win32.WM_KEYDOWN {
		// What the key types is in the queue already.
		typed := make([dynamic]u16, context.temp_allocator)
		char: win32.MSG
		for win32.PeekMessageW(&char, self.hwnd, win32.WM_CHAR, win32.WM_DEADCHAR, win32.PM_REMOVE) {
			if char.message == win32.WM_CHAR {
				append(&typed, u16(char.wParam))
			}
		}
		text, _ = win32.utf16_to_utf8(typed[:], context.temp_allocator)
	}
	down := &self.keys[scancode_index(scancode, extended)]
	event := Key_Event {
		physical_key = key_code_from_windows_scancode(scancode, extended),
		logical_key  = key_logical_text(win32.UINT(wparam), win32.UINT(scancode), support.process_allocator()),
		text         = strings.clone(text, support.process_allocator()),
		state        = .Pressed if pressed else .Released,
		repeat       = pressed && down^,
	}
	down^ = pressed
	host_window_event(app, Window_Event_Keyboard_Input{event = event})
}

// Text without a key, as an input method composes it, in units of UTF-16.
@(private = "file")
window_character :: proc(self: ^Window, app: ^Host, unit: u16) {
	units := [2]u16{self.high_surrogate, unit}
	self.high_surrogate = 0
	switch unit {
	case 0xd800 ..= 0xdbff:
		self.high_surrogate = unit
		return
	case 0xdc00 ..= 0xdfff:
		if units[0] == 0 {
			return
		}
	case:
		units[0] = 0
	}
	text, _ := win32.utf16_to_utf8(units[1 if units[0] == 0 else 0:], support.process_allocator())
	composed := Key_Event {
		text  = text,
		state = .Pressed,
	}
	host_window_event(app, Window_Event_Keyboard_Input{event = composed})
}

// What the layout types with the key, whether or not Control or Alt is held;
// empty for one that types nothing printable. Returns memory from `allocator`.
@(private = "file", require_results)
key_logical_text :: proc(virtual_key, scancode: win32.UINT, allocator: runtime.Allocator) -> string {
	state: [256]win32.BYTE
	win32.GetKeyboardState(&state[0])
	if !alt_gr_is_down() {
		controls := [?]int {
			win32.VK_CONTROL,
			win32.VK_LCONTROL,
			win32.VK_RCONTROL,
			win32.VK_MENU,
			win32.VK_LMENU,
			win32.VK_RMENU,
		}
		for key in controls {
			state[key] = 0
		}
	}
	// A dead key that waits for its letter goes on to.
	KEEP_STATE :: 1 << 2
	buffer: [8]u16
	length := ToUnicodeEx(virtual_key, scancode, &state[0], &buffer[0], len(buffer), KEEP_STATE, GetKeyboardLayout(0))
	// Negative for a dead key.
	typed := buffer[:clamp(int(length), 0, len(buffer))]
	for unit in typed {
		if unit <= 0x1f || unit >= 0x7f && unit <= 0x9f {
			return ""
		}
	}
	text, _ := win32.utf16_to_utf8(typed, allocator)
	return text
}

// The keyboard's code of a key and whether it has the prefix 0xe0, as one index.
@(private = "file", require_results)
scancode_index :: proc(scancode: u8, extended: bool) -> int {
	return int(scancode) + (0x100 if extended else 0)
}

// The key of a scancode of Windows', `extended` with the prefix 0xe0.
@(private, require_results)
key_code_from_windows_scancode :: proc(scancode: u8, extended: bool) -> Maybe(Key_Code) {
	if !extended {
		switch scancode {
		// The Pause key's, and those that keyboards of PCs lack.
		case 0x45, 0x54, 0x55:
			return nil
		case 0x59:
			return .Numpad_Equal
		case 0x64 ..= 0x6e:
			return Key_Code(u32(Key_Code.F13) + u32(scancode) - 0x64)
		case 0x76:
			return .F24
		case 0x7d:
			return .Intl_Yen
		}
		// Linux took its codes of these from the same keyboards.
		return key_code_from_scancode(u32(scancode)) if scancode <= 0x58 else nil
	}
	switch scancode {
	case 0x1c:
		return .Numpad_Enter
	case 0x1d:
		return .Control_Right
	case 0x2e:
		return .Audio_Volume_Down
	case 0x30:
		return .Audio_Volume_Up
	case 0x35:
		return .Numpad_Divide
	case 0x38:
		return .Alt_Right
	case 0x45:
		return .Num_Lock
	case 0x47:
		return .Home
	case 0x48:
		return .Arrow_Up
	case 0x49:
		return .Page_Up
	case 0x4b:
		return .Arrow_Left
	case 0x4d:
		return .Arrow_Right
	case 0x4f:
		return .End
	case 0x50:
		return .Arrow_Down
	case 0x51:
		return .Page_Down
	case 0x52:
		return .Insert
	case 0x53:
		return .Delete
	case 0x5b:
		return .Super_Left
	case 0x5c:
		return .Super_Right
	}
	return nil
}

// ---- the pointer and touches

// The position of a mouse's message in the window's content.
@(private = "file", require_results)
client_position :: proc(lparam: win32.LPARAM) -> Physical_Position {
	return {f64(win32.GET_X_LPARAM(lparam)), f64(win32.GET_Y_LPARAM(lparam))}
}

@(private = "file")
window_pointer_moved :: proc(self: ^Window, app: ^Host, position: Physical_Position) {
	if self.pointer == nil {
		// Has Windows tell when the pointer leaves, once.
		track := win32.TRACKMOUSEEVENT {
			cbSize    = size_of(win32.TRACKMOUSEEVENT),
			dwFlags   = win32.TME_LEAVE,
			hwndTrack = self.hwnd,
		}
		win32.TrackMouseEvent(&track)
	}
	// Windows also sends a move where the pointer rests.
	if self.pointer == position {
		return
	}
	self.pointer = position
	window_set_modifiers(self, app, keyboard_modifiers())
	host_window_event(app, Window_Event_Cursor_Moved{position = position})
}

// A button went down or up. The window has the mouse, wherever it is, until each
// button that went down is up.
@(private = "file")
window_button :: proc(self: ^Window, app: ^Host, button: Mouse_Button, pressed: bool, lparam: win32.LPARAM) {
	if pressed {
		if self.buttons == {} {
			win32.SetCapture(self.hwnd)
		}
		self.buttons += {button}
	} else {
		self.buttons -= {button}
		if self.buttons == {} {
			win32.ReleaseCapture()
		}
	}
	window_pointer_moved(self, app, client_position(lparam))
	host_window_event(app, Window_Event_Mouse_Input{state = .Pressed if pressed else .Released, button = button})
}

// Hands `app` the touch `id`, or returns false for a pointer of another kind.
@(private = "file", require_results)
window_touch :: proc(self: ^Window, app: ^Host, message: win32.UINT, id: u32) -> bool {
	info: win32.POINTER_INFO
	if !win32.GetPointerInfo(id, &info) || info.pointerType != .PT_TOUCH {
		return false
	}
	phase: Touch_Phase
	switch {
	case message == win32.WM_POINTERCAPTURECHANGED || .canceled in info.pointerFlags:
		phase = .Cancelled
	case message == win32.WM_POINTERDOWN:
		phase = .Started
	case message == win32.WM_POINTERUP:
		phase = .Ended
	case .in_contact not_in info.pointerFlags:
		return true // It hovers.
	case:
		phase = .Moved
	}
	position := info.ptPixelLocation
	win32.ScreenToClient(self.hwnd, &position)
	touch := Touch {
		phase    = phase,
		location = {f64(position.x), f64(position.y)},
		id       = u64(id),
	}
	host_window_event(app, touch)
	return true
}

// ---- what the controls ask of the system

// Nothing to play: Windows has no ticks of a trackpad.
@(private)
perform_notch :: proc() {}

// How long another app may keep the clipboard open.
@(private = "file")
CLIPBOARD_TIMEOUT :: 250 * time.Millisecond

// Opens the clipboard for `hwnd`, or the process with nil. The caller closes it.
@(private = "file", require_results)
clipboard_open :: proc(hwnd: win32.HWND) -> bool {
	start := time.tick_now()
	for !win32.OpenClipboard(hwnd) {
		if time.tick_since(start) > CLIPBOARD_TIMEOUT {
			support.log_event(.Warn, LOG_TARGET, "Another app keeps the clipboard open")
			return false
		}
		time.sleep(5 * time.Millisecond)
	}
	return true
}

// The clipboard's text, from `allocator`; not ok when it holds none.
@(private, require_results)
clipboard_text :: proc(allocator: runtime.Allocator) -> (contents: string, ok: bool) {
	if !win32.IsClipboardFormatAvailable(win32.CF_UNICODETEXT) || !clipboard_open(nil) {
		return "", false
	}
	defer win32.CloseClipboard()
	handle := win32.HGLOBAL(win32.GetClipboardData(win32.CF_UNICODETEXT))
	if handle == nil {
		return "", false
	}
	units := ([^]u16)(win32.GlobalLock(handle))
	if units == nil {
		return "", false
	}
	defer win32.GlobalUnlock(handle)
	// The memory may be longer than its text, and may lack the null at its end.
	text := units[:win32.GlobalSize(handle) / size_of(u16)]
	if end, found := slice.linear_search(text, 0); found {
		text = text[:end]
	}
	converted, err := win32.utf16_to_utf8(text, allocator)
	return converted, err == nil
}

// Puts `text` on the clipboard.
@(private)
clipboard_set_text :: proc(text: string) {
	units := win32.utf8_to_utf16(text, context.temp_allocator)
	if clipboard_owner == nil || !clipboard_open(clipboard_owner) {
		return
	}
	defer win32.CloseClipboard()
	win32.EmptyClipboard()
	// The system's once the clipboard has it.
	memory := win32.HGLOBAL(win32.GlobalAlloc(win32.GMEM_MOVEABLE, win32.SIZE_T((len(units) + 1) * size_of(u16))))
	if memory == nil {
		support.log_event(.Error, LOG_TARGET, "The clipboard has no memory for the text")
		return
	}
	target := ([^]u16)(win32.GlobalLock(memory))
	copy(target[:len(units)], units)
	target[len(units)] = 0
	win32.GlobalUnlock(memory)
	if win32.SetClipboardData(win32.CF_UNICODETEXT, win32.HANDLE(memory)) == nil {
		win32.GlobalFree(memory)
		support.log_event(.Error, LOG_TARGET, "The clipboard can't be taken", {"error", last_error_text()})
	}
}

// Opens `url` in the default browser.
@(private)
open_url_in_browser :: proc(url: string) {
	result := win32.ShellExecuteW(nil, "open", win32.utf8_to_wstring(url), nil, nil, win32.SW_SHOWNORMAL)
	// More than 32 says that it worked.
	if uintptr(result) <= 32 {
		support.log_event(.Warn, LOG_TARGET, "Failed to open url", {"error", last_error_text()})
	}
}
