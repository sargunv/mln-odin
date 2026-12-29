package mln_examples_desktop

// The window and its event loop on Linux, through Xlib (sys/x11), which
// XWayland's server answers on a Wayland desktop, and what the controls ask of
// the system: the clipboard, a link to open.
//
// Everything here runs on the main thread, except the procs of
// `Event_Loop_Proxy` and what a backend asks of `window_gfx_window`'s window.
//
// It composes text with the locale's compose sequences and takes no other input
// method (IME). A trackpad's gestures reach X11 as scrolling only.

import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"

import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/x11"
import raw_window_handle "mln:third_party/raw_window_handle"
import "vendor:x11/xlib"

@(private = "file")
LOG_TARGET :: "mln_desktop::host"

// The window's names for a window manager (`WM_CLASS`).
@(private = "file")
CLASS_NAME :: "mln-desktop"

// ---- the connection to the X server

// The names of the atoms that this file uses. A name is as the server has it.
@(private = "file")
Atom_Name :: enum {
	Wm_Name,
	Net_Wm_Name,
	Wm_Protocols,
	Wm_Delete_Window,
	Net_Wm_Ping,
	Net_Wm_Pid,
	Net_Wm_State,
	Net_Wm_State_Fullscreen,
	Utf8_String,
	Text_Plain_Utf8,
	Clipboard,
	Targets,
	Incr,
	// The window's property that another client writes its clipboard to.
	Mln_Clipboard,
	Resource_Manager,
}

@(private = "file", rodata)
atom_names := [Atom_Name]cstring {
	.Wm_Name                 = "WM_NAME",
	.Net_Wm_Name             = "_NET_WM_NAME",
	.Wm_Protocols            = "WM_PROTOCOLS",
	.Wm_Delete_Window        = "WM_DELETE_WINDOW",
	.Net_Wm_Ping             = "_NET_WM_PING",
	.Net_Wm_Pid              = "_NET_WM_PID",
	.Net_Wm_State            = "_NET_WM_STATE",
	.Net_Wm_State_Fullscreen = "_NET_WM_STATE_FULLSCREEN",
	.Utf8_String             = "UTF8_STRING",
	.Text_Plain_Utf8         = "text/plain;charset=utf-8",
	.Clipboard               = "CLIPBOARD",
	.Targets                 = "TARGETS",
	.Incr                    = "INCR",
	.Mln_Clipboard           = "MLN_CLIPBOARD",
	.Resource_Manager        = "RESOURCE_MANAGER",
}

// A device's axis of scrolling.
@(private = "file")
Scroll_Axis :: struct {
	device:     c.int,
	// The valuator.
	number:     c.int,
	horizontal: bool,
	// How far the valuator moves in a wheel's detent. Negative for one that
	// scrolls the other way.
	increment:  f64,
	// Where the valuator last was.
	position:   f64,
}

// What the main thread keeps of the X server. The event loop and its window
// share it; the last release closes it.
@(private = "file")
Connection :: struct {
	using arc:       support.Arc,
	api:             ^x11.Api, // Borrowed: valid for the process.
	// The events' and the window's.
	display:         ^xlib.Display, // Owned.
	// For the surfaces that a backend makes on another thread, whose reads must
	// not take events that the main thread sleeps for.
	surface_display: ^xlib.Display, // Owned.
	screen:          c.int,
	root:            xlib.Window,
	atoms:           [Atom_Name]xlib.Atom,
	// The major opcode of XInput 2's events.
	xinput:          c.int,
	// The type of XKB's events.
	xkb:             c.int,
	// The type of RandR's first event; nil without RandR.
	xrandr:          Maybe(c.int),
	// Composes text; nil without one, whose keys then type Latin-1 alone.
	input_method:    xlib.XIM, // Owned.
	cursors:         [Cursor_Icon]xlib.Cursor, // Owned; 0 until it is first used.
	monitors:        [dynamic]Monitor, // Owned.
	scroll_axes:     [dynamic]Scroll_Axis, // Owned.
	// The keyboard's modifiers, whichever window has the focus.
	modifiers:       Modifiers_State,
	// What this app put on the clipboard, while it owns that.
	clipboard:       Maybe(string), // Owned.
	// The window, once it is open.
	window:          ^Window, // Borrowed: `window_destroy` clears it.
}

// The clipboard's procs, which take no window, find the connection here. Used
// only on the main thread. Borrowed: valid while the event loop is.
@(private = "file")
main_connection: ^Connection

// A strong reference from `support.process_allocator()`. The error text lives in
// temp memory.
@(private = "file", require_results)
connection_create :: proc() -> (self: ^Connection, err: Maybe(string)) {
	api, problem := x11.load()
	if problem != "" {
		return nil, strings.concatenate({"X11: ", problem}, context.temp_allocator)
	}
	// A backend calls Xlib on another thread.
	if !api.InitThreads() {
		return nil, "X11: Xlib has no threads"
	}
	// The default handler of an error ends the process.
	api.SetErrorHandler(on_error)

	allocator := support.process_allocator()
	self = support.arc_create(Connection{api = api}, connection_destroy, allocator)
	defer if err != nil {
		support.arc_release(self)
		self = nil
	}
	self.monitors.allocator = allocator
	self.scroll_axes.allocator = allocator
	self.display = api.OpenDisplay(nil)
	if self.display == nil {
		return self, "X11: no server: DISPLAY names none, or none that answers"
	}
	self.surface_display = api.OpenDisplay(nil)
	if self.surface_display == nil {
		return self, "X11: the server takes no second connection"
	}
	self.screen = api.DefaultScreen(self.display)
	self.root = api.DefaultRootWindow(self.display)
	names := atom_names
	if !api.InternAtoms(self.display, ([^]cstring)(&names), len(Atom_Name), false, ([^]xlib.Atom)(&self.atoms)) {
		return self, "X11: the server makes no atoms"
	}

	first_event, first_error: c.int
	if !api.QueryExtension(self.display, "XInputExtension", &self.xinput, &first_event, &first_error) {
		return self, "X11: the server has no XInput"
	}
	major, minor: c.int = 2, 2
	if api.xinput.QueryVersion(self.display, &major, &minor) != x11.SUCCESS || major == 2 && minor < 2 {
		return self, "X11: the server has no XInput 2.2"
	}
	opcode, xkb_error: c.int
	major, minor = 1, 0
	if !api.xkb.QueryExtension(self.display, &opcode, &self.xkb, &xkb_error, &major, &minor) {
		return self, "X11: the server has no XKB"
	}
	// A held key repeats as presses alone, without releases between them. Where
	// the server can't, the key goes up and down.
	api.xkb.SetDetectableAutoRepeat(self.display, true, nil)
	api.xkb.SelectEventDetails(
		self.display,
		x11.KEYBOARD_CORE,
		.StateNotify,
		x11.XKB_MODIFIER_STATE,
		x11.XKB_MODIFIER_STATE,
	)

	if xrandr, ok := api.xrandr.?; ok && xrandr.QueryExtension(self.display, &first_event, &first_error) {
		self.xrandr = first_event
		xrandr.SelectInput(self.display, self.root, x11.RANDR_SCREEN_CHANGE)
	}
	// The desktop's settings, the scale factor among them, are the root's
	// property.
	api.SelectInput(self.display, self.root, {.PropertyChange})
	select_events(self, self.root, xlib.XIAllDevices, {.HierarchyChanged})
	connection_find_monitors(self)
	connection_find_scroll_axes(self)
	connection_open_input_method(self)
	return self, nil
}

@(private = "file")
connection_destroy :: proc(self: ^Connection) {
	api := self.api
	if self.input_method != nil {
		api.CloseIM(self.input_method)
	}
	if self.surface_display != nil {
		api.CloseDisplay(self.surface_display)
	}
	if self.display != nil {
		for cursor in self.cursors {
			if cursor != 0 {
				api.FreeCursor(self.display, cursor)
			}
		}
		api.CloseDisplay(self.display)
	}
	delete(self.monitors)
	delete(self.scroll_axes)
	if text, ok := self.clipboard.?; ok {
		delete(text, support.process_allocator())
	}
}

// Xlib's handler of a request's failure, such as one about a window that another
// client has closed.
@(private = "file")
on_error :: proc "c" (display: ^xlib.Display, event: ^xlib.XErrorEvent) -> c.int {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	api, problem := x11.load()
	if problem != "" {
		return 0
	}
	text: [256]u8
	api.GetErrorText(display, c.int(event.error_code), &text[0], len(text))
	support.log_event(
		.Warn,
		LOG_TARGET,
		"An X11 request failed",
		{"error", string(cstring(&text[0]))},
		{"request", i64(event.request_code)},
	)
	return 0
}

// Has `window` get the XInput 2 events of `events` from `device`.
@(private = "file")
select_events :: proc(self: ^Connection, window: xlib.Window, device: c.int, events: bit_set[xlib.XIEventType]) {
	mask: [4]u8
	for event in events {
		mask[uint(event) / 8] |= 1 << (uint(event) % 8)
	}
	masks := xlib.XIEventMask {
		deviceid = device,
		mask_len = len(mask),
		mask     = &mask[0],
	}
	self.api.xinput.SelectEvents(self.display, window, &masks, 1)
}

// Opens the input method that is Xlib's own, which composes text with the
// locale's sequences.
@(private = "file")
connection_open_input_method :: proc(self: ^Connection) {
	// Xlib picks the sequences by the C library's locale, which the rest of the
	// app leaves as it starts: "C".
	previous := strings.clone_from_cstring(libc.setlocale(.CTYPE, nil), context.temp_allocator)
	libc.setlocale(.CTYPE, "")
	self.api.SetLocaleModifiers("@im=none")
	self.input_method = self.api.OpenIM(self.display, nil, nil, nil)
	libc.setlocale(.CTYPE, strings.clone_to_cstring(previous, context.temp_allocator))
	if self.input_method == nil {
		support.log_event(.Warn, LOG_TARGET, "X11 composes no text")
	}
}

// The value of a window's property, in temp memory; not ok when it has none of
// `type`. A value of 32-bit items has a `c.ulong` for each. With `remove`, the
// property goes.
@(private = "file", require_results)
connection_property :: proc(
	self: ^Connection,
	window: xlib.Window,
	property, type: xlib.Atom,
	remove := false,
) -> (
	value: []u8,
	actual_type: xlib.Atom,
	ok: bool,
) {
	format: c.int
	// All of it, in units of 4 bytes.
	PROPERTY_LENGTH :: 1 << 28
	count, left: c.ulong
	data: [^]u8
	result := self.api.GetWindowProperty(
		self.display,
		window,
		property,
		0,
		PROPERTY_LENGTH,
		b32(remove),
		type,
		&actual_type,
		&format,
		&count,
		&left,
		&data,
	)
	defer if data != nil {
		self.api.Free(data)
	}
	if result != x11.SUCCESS || actual_type == 0 || format == 0 {
		return nil, 0, false
	}
	item := size_of(c.ulong) if format == 32 else int(format) / 8
	value = make([]u8, int(count) * item, context.temp_allocator)
	copy(value, data[:len(value)])
	return value, actual_type, true
}

// Writes the property `property` of 32-bit items of `type`.
@(private = "file")
connection_set_property_items :: proc(
	self: ^Connection,
	window: xlib.Window,
	property, type: xlib.Atom,
	items: []c.ulong,
) {
	self.api.ChangeProperty(
		self.display,
		window,
		property,
		type,
		32,
		x11.PROPERTY_REPLACE,
		raw_data(items),
		c.int(len(items)),
	)
}

// Writes the property `property` of UTF-8 text.
@(private = "file")
connection_set_property_text :: proc(self: ^Connection, window: xlib.Window, property: xlib.Atom, text: string) {
	self.api.ChangeProperty(
		self.display,
		window,
		property,
		self.atoms[.Utf8_String],
		8,
		x11.PROPERTY_REPLACE,
		raw_data(text),
		c.int(len(text)),
	)
}

// Reads the axes that the pointers scroll on, and where they are.
@(private = "file")
connection_find_scroll_axes :: proc(self: ^Connection) {
	clear(&self.scroll_axes)
	count: c.int
	devices := self.api.xinput.QueryDevice(self.display, xlib.XIAllDevices, &count)
	if devices == nil {
		return
	}
	defer self.api.xinput.FreeDeviceInfo(devices)
	for device in devices[:max(count, 0)] {
		classes := device.classes[:max(device.num_classes, 0)]
		for class in classes {
			if class.type != .Scroll {
				continue
			}
			scroll := (^x11.Scroll_Class_Info)(class)
			axis := Scroll_Axis {
				device     = device.deviceid,
				number     = scroll.number,
				horizontal = scroll.scroll_type == .Horizontal,
				increment  = scroll.increment,
			}
			if axis.increment == 0 {
				continue
			}
			for other in classes {
				if other.type == .Valuator && (^x11.Valuator_Class_Info)(other).number == axis.number {
					axis.position = (^x11.Valuator_Class_Info)(other).value
				}
			}
			append(&self.scroll_axes, axis)
		}
	}
}

// ---- the displays

// A display, in the pixels of the desktop.
@(private = "file")
Monitor :: struct {
	x, y:            int,
	width, height:   int,
	scale_factor:    f64,
	// 0 when the server doesn't say.
	rate_millihertz: u32,
}

// Reads the displays. None without RandR.
@(private = "file")
connection_find_monitors :: proc(self: ^Connection) {
	clear(&self.monitors)
	xrandr, ok := self.api.xrandr.?
	if !ok || self.xrandr == nil {
		return
	}
	resources := xrandr.GetScreenResourcesCurrent(self.display, self.root)
	if resources == nil {
		return
	}
	defer xrandr.FreeScreenResources(resources)
	for id in resources.crtcs[:max(resources.ncrtc, 0)] {
		crtc := xrandr.GetCrtcInfo(self.display, resources, id)
		if crtc == nil {
			continue
		}
		defer xrandr.FreeCrtcInfo(crtc)
		if crtc.width == 0 || crtc.height == 0 || crtc.noutput <= 0 {
			continue
		}
		monitor := Monitor {
			x            = int(crtc.x),
			y            = int(crtc.y),
			width        = int(crtc.width),
			height       = int(crtc.height),
			scale_factor = 1,
		}
		if output := xrandr.GetOutputInfo(self.display, resources, crtc.outputs[0]); output != nil {
			monitor.scale_factor = monitor_scale_factor(
				{f64(crtc.width), f64(crtc.height)},
				{f64(output.mm_width), f64(output.mm_height)},
			)
			xrandr.FreeOutputInfo(output)
		}
		for mode in resources.modes[:max(resources.nmode, 0)] {
			if mode.id == crtc.mode && mode.hTotal != 0 && mode.vTotal != 0 {
				rate := u64(mode.dotClock) * 1000 / (u64(mode.hTotal) * u64(mode.vTotal))
				monitor.rate_millihertz = u32(min(rate, u64(max(u32))))
			}
		}
		append(&self.monitors, monitor)
	}
}

// The scale factor for a display of `size` pixels and `millimeters`: its density
// over 96 pixels an inch, in twelfths, and 1 where the display's size is unknown
// or absurd.
@(private, require_results)
monitor_scale_factor :: proc(size, millimeters: [2]f64) -> f64 {
	if millimeters.x <= 0 || millimeters.y <= 0 {
		return 1
	}
	per_millimeter := math.sqrt((size.x * size.y) / (millimeters.x * millimeters.y))
	scale := max(math.round(per_millimeter * (12 * 25.4 / 96)) / 12, 1)
	return scale if scale <= 20 else 1
}

// The scale factor that the desktop's settings ask for: `Xft.dpi` over 96, of
// `resources`, the lines of the root's `RESOURCE_MANAGER`. Not ok when they have
// none.
@(private, require_results)
settings_scale_factor :: proc(resources: string) -> (scale: f64, ok: bool) {
	lines := resources
	for line in strings.split_lines_iterator(&lines) {
		value := strings.trim_prefix(line, "Xft.dpi:")
		if len(value) == len(line) {
			continue
		}
		dpi := strconv.parse_f64(strings.trim_space(value)) or_return
		return dpi / 96, dpi > 0 && dpi < 96 * 20
	}
	return 0, false
}

// The display that shows most of the rectangle, or the first; not ok when the
// server tells of none.
@(private = "file", require_results)
connection_monitor :: proc(self: ^Connection, position: [2]int, size: Physical_Size) -> (monitor: Monitor, ok: bool) {
	most := -1
	for candidate in self.monitors {
		width := min(position.x + int(size.width), candidate.x + candidate.width) - max(position.x, candidate.x)
		height := min(position.y + int(size.height), candidate.y + candidate.height) - max(position.y, candidate.y)
		if area := max(width, 0) * max(height, 0); area > most {
			monitor, most = candidate, area
		}
	}
	return monitor, most >= 0
}

// The scale factor of a window there: the desktop's setting, or else the
// display's.
@(private = "file", require_results)
connection_scale_factor :: proc(self: ^Connection, position: [2]int, size: Physical_Size) -> f64 {
	resources, _, has_resources := connection_property(self, self.root, self.atoms[.Resource_Manager], x11.ATOM_STRING)
	if has_resources {
		if scale, ok := settings_scale_factor(string(resources)); ok {
			return scale
		}
	}
	monitor, ok := connection_monitor(self, position, size)
	return monitor.scale_factor if ok else 1
}

// ---- the event loop

// The application's event loop. Made and used on the main thread.
//
// Free it with `event_loop_destroy`.
@(private)
Event_Loop :: struct {
	connection:    ^Connection, // Strong.
	// What the proxies send, and `event_loop_run_app` hands the app.
	sender:        support.Sender(User_Event), // Owned.
	receiver:      support.Receiver(User_Event), // Owned.
	wake:          ^Wake, // Strong.
	window_target: Active_Event_Loop,
}

// A pipe that ends the loop's sleep. Crosses threads.
@(private)
Wake :: struct {
	using arc: support.Arc,
	read:      posix.FD, // Owned.
	write:     posix.FD, // Owned.
}

@(private = "file", require_results)
wake_create :: proc() -> (wake: ^Wake, err: Maybe(string)) {
	ends: [2]posix.FD
	if posix.pipe(&ends) != .OK {
		return nil, "the event loop has no pipe"
	}
	for end in ends {
		posix.fcntl(end, .SETFD, i32(posix.FD_CLOEXEC))
		posix.fcntl(end, .SETFL, posix.O_Flags{.NONBLOCK})
	}
	return support.arc_create(Wake{read = ends[0], write = ends[1]}, proc(self: ^Wake) {
				posix.close(self.read)
				posix.close(self.write)
			}, support.process_allocator()), nil
}

// Connects to the X server. The error text lives in temp memory.
@(private, require_results)
event_loop_make :: proc() -> (event_loop: Event_Loop, err: Maybe(string)) {
	connection := connection_create() or_return
	wake, wake_err := wake_create()
	if wake_err != nil {
		support.arc_release(connection)
		return {}, wake_err
	}
	main_connection = connection
	sender, receiver := support.channel_make(User_Event, user_event_destroy, support.process_allocator())
	return {
			connection = connection,
			sender = sender,
			receiver = receiver,
			wake = wake,
			window_target = {connection = connection},
		},
		nil
}

// Lets go of the connection and closes the channel, after which a proxy's events
// go nowhere.
@(private)
event_loop_destroy :: proc(self: ^Event_Loop) {
	main_connection = nil
	support.sender_destroy(&self.sender)
	support.receiver_destroy(&self.receiver)
	if self.wake != nil {
		support.arc_release(self.wake)
	}
	if self.connection != nil {
		support.arc_release(self.connection)
	}
	self^ = {}
}

// A handle that sends the event loop events from any thread. Free it with
// `event_loop_proxy_destroy`.
@(private, require_results)
event_loop_create_proxy :: proc(self: ^Event_Loop) -> Event_Loop_Proxy {
	return {sender = support.sender_clone(self.sender), wake = support.arc_clone(self.wake)}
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

// Sleeps until there are events, for `timeout` milliseconds or without an end,
// and hands them to `app`.
@(private)
event_loop_turn :: proc(self: ^Event_Loop, app: ^Host, timeout: c.int = -1) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	event_loop_wait(self, timeout)
	dispatch_window_events(self.connection, app)
	for !self.window_target.exit {
		event, ok, _ := support.receiver_try_recv(self.receiver)
		if !ok {
			break
		}
		host_user_event(app, &self.window_target, event)
	}
}

// Sleeps until the server or a proxy has an event, for `timeout` milliseconds or
// without an end.
@(private = "file")
event_loop_wait :: proc(self: ^Event_Loop, timeout: c.int) {
	connection := self.connection
	// This sends what is asked of the server too.
	if connection.api.Pending(connection.display) == 0 {
		fds := [2]posix.pollfd {
			{fd = posix.FD(connection.api.ConnectionNumber(connection.display)), events = {.IN}},
			{fd = self.wake.read, events = {.IN}},
		}
		posix.poll(&fds[0], len(fds), timeout)
	}
	// The events that the proxies sent are in the channel by now.
	bytes: [64]u8
	for posix.read(self.wake.read, &bytes[0], len(bytes)) > 0 {}
}

// What the app's handler reaches the running event loop through.
@(private)
Active_Event_Loop :: struct {
	connection: ^Connection, // Borrowed: valid while the event loop is.
	exit:       bool,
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
	return window_create(self.connection, attributes)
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
	wake:   ^Wake, // Strong.
}

@(private, require_results)
event_loop_proxy_clone :: proc(self: ^Event_Loop_Proxy) -> Event_Loop_Proxy {
	return {
		sender = support.sender_clone(self.sender),
		wake = support.arc_clone(self.wake) if self.wake != nil else nil,
	}
}

@(private)
event_loop_proxy_destroy :: proc(self: ^Event_Loop_Proxy) {
	support.sender_destroy(&self.sender)
	if self.wake != nil {
		support.arc_release(self.wake)
	}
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
	// A full pipe wakes the loop as well.
	byte_: u8
	posix.write(self.wake.write, &byte_, 1)
	return true
}

// ---- the window

// An open window. Always behind an Arc; the last release closes it. All but the
// handles are the main thread's.
@(private)
Window :: struct {
	using arc:     support.Arc,
	// What the backends take: the window's handle and a display's.
	gfx_window:    mln_gfx.Window,
	connection:    ^Connection, // Strong.
	window:        xlib.Window, // Owned.
	visual:        xlib.VisualID,
	input_context: xlib.XIC, // Owned; nil without an input method.
	// Its content's size and place on the desktop, as the server last told.
	size:          Physical_Size,
	position:      [2]int,
	scale_factor:  f64,
	resizable:     bool,
	focused:       bool,
	cursor:        Cursor_Icon,
	// Where the pointer is; nil outside.
	pointer:       Maybe(Physical_Position),
	// The first of the touches that are down, which moves the pointer too.
	first_touch:   Maybe(u64),
	// The modifiers that the app knows of.
	modifiers:     Modifiers_State,
	// The keys that are down, by X11's codes.
	keys:          [256]bool,
}

@(private = "file", rodata)
window_vtable := mln_gfx.Window_VTable {
	window_handle  = window_gfx_window_handle,
	display_handle = window_gfx_display_handle,
}

@(private = "file")
window_create :: proc(
	connection: ^Connection,
	attributes: Window_Attributes,
) -> (
	window: ^Window,
	err: Maybe(string),
) {
	api, display := connection.api, connection.display
	// The window manager places the window, whose events then tell where.
	scale_factor := connection_scale_factor(connection, {}, {1, 1})
	size := logical_size_to_physical(attributes.inner_size, scale_factor)
	size = {clamp(size.width, 1, u32(max(u16))), clamp(size.height, 1, u32(max(u16)))}
	// Without a background, an exposed window keeps its pixels until a frame
	// comes.
	window_attributes := xlib.XSetWindowAttributes {
		event_mask = {.KeyPress, .KeyRelease, .Exposure, .StructureNotify, .FocusChange},
	}
	handle := api.CreateWindow(
		display,
		connection.root,
		0,
		0,
		size.width,
		size.height,
		0,
		0, // the parent's depth
		.InputOutput,
		nil, // the parent's visual
		{.CWEventMask},
		&window_attributes,
	)
	if handle == 0 {
		return nil, "X11: the server makes no window"
	}
	window = support.arc_create(
		Window {
			connection = support.arc_clone(connection),
			window = handle,
			visual = api.VisualIDFromVisual(api.DefaultVisual(display, connection.screen)),
			size = size,
			scale_factor = scale_factor,
			resizable = attributes.resizable,
		},
		window_destroy,
		support.process_allocator(),
	)
	window.gfx_window = {
		owner  = &window.arc,
		vtable = &window_vtable,
	}
	connection.window = window

	class := xlib.XClassHint {
		res_name  = CLASS_NAME,
		res_class = CLASS_NAME,
	}
	api.SetClassHint(display, handle, &class)
	window_set_title(window, attributes.title)
	window_set_size_hints(window)
	atoms := &connection.atoms
	protocols := [2]xlib.Atom{atoms[.Wm_Delete_Window], atoms[.Net_Wm_Ping]}
	api.SetWMProtocols(display, handle, &protocols[0], len(protocols))
	connection_set_property_items(connection, handle, atoms[.Net_Wm_Pid], xlib.XA_CARDINAL, {c.ulong(posix.getpid())})
	if attributes.fullscreen {
		connection_set_property_items(
			connection,
			handle,
			atoms[.Net_Wm_State],
			xlib.XA_ATOM,
			{c.ulong(atoms[.Net_Wm_State_Fullscreen])},
		)
	}
	select_events(
		connection,
		handle,
		xlib.XIAllMasterDevices,
		{.ButtonPress, .ButtonRelease, .Motion, .Enter, .Leave, .TouchBegin, .TouchUpdate, .TouchEnd},
	)
	if connection.input_method != nil {
		PREEDIT_NOTHING :: 0x0008
		STATUS_NOTHING :: 0x0400
		window.input_context = api.CreateIC(
			connection.input_method,
			cstring("inputStyle"),
			c.ulong(PREEDIT_NOTHING | STATUS_NOTHING),
			cstring("clientWindow"),
			handle,
			cstring("focusWindow"),
			handle,
			rawptr(nil),
		)
		if window.input_context != nil {
			api.SetICFocus(window.input_context)
		}
	}
	api.MapRaised(display, handle)
	// The surfaces' connection must find the window.
	api.Sync(display, false)
	return window, nil
}

// Closes the window.
@(private)
window_destroy :: proc(self: ^Window) {
	connection := self.connection
	if connection == nil {
		return
	}
	if self.input_context != nil {
		connection.api.DestroyIC(self.input_context)
	}
	connection.api.DestroyWindow(connection.display, self.window)
	connection.api.Flush(connection.display)
	connection.window = nil
	support.arc_release(connection)
}

// The window for a backend's surfaces: a strong reference, which keeps the window
// open and may be let go on any thread before the event loop goes.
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
	// As `window_gfx_window_handle`.
	self := container_of((^mln_gfx.Window)(h), Window, "gfx_window")
	return {
			raw = raw_window_handle.Xlib_Display_Handle {
				display = self.connection.surface_display,
				screen = self.connection.screen,
			},
		},
		.None
}

@(private, require_results)
window_window_handle :: proc(
	self: ^Window,
) -> (
	handle: raw_window_handle.Raw_Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	if self.connection == nil {
		return {}, .Unavailable
	}
	return raw_window_handle.Xlib_Window_Handle{window = c.ulong(self.window), visual_id = c.ulong(self.visual)}, .None
}

// Physical pixels per logical pixel.
@(private, require_results)
window_scale_factor :: proc(self: ^Window) -> f64 {
	return self.scale_factor
}

// The content's size.
@(private, require_results)
window_inner_size :: proc(self: ^Window) -> Physical_Size {
	return self.size
}

// Resizes the content. The server reports the new size as an event, so it is
// never ok.
@(private)
window_request_inner_size :: proc(self: ^Window, size: Logical_Size(f64)) -> (applied: Physical_Size, ok: bool) {
	window_resize(self, logical_size_to_physical(size, self.scale_factor))
	return {}, false
}

@(private = "file")
window_resize :: proc(self: ^Window, size: Physical_Size) {
	connection := self.connection
	if connection == nil {
		return
	}
	width, height := clamp(size.width, 1, u32(max(u16))), clamp(size.height, 1, u32(max(u16)))
	if !self.resizable {
		// The window manager takes no other size.
		window_set_size_hints(self, Physical_Size{width, height})
	}
	connection.api.ResizeWindow(connection.display, self.window, width, height)
}

// Tells the window manager the window's size, and whether it may change it.
@(private = "file")
window_set_size_hints :: proc(self: ^Window, size: Maybe(Physical_Size) = nil) {
	size := size.? or_else self.size
	width, height := c.int(size.width), c.int(size.height)
	hints := xlib.XSizeHints {
		flags  = {.PSize},
		width  = width,
		height = height,
	}
	if !self.resizable {
		hints.flags += {.PMinSize, .PMaxSize}
		hints.min_width, hints.min_height = width, height
		hints.max_width, hints.max_height = width, height
	}
	self.connection.api.SetWMNormalHints(self.connection.display, self.window, &hints)
}

@(private)
window_set_title :: proc(self: ^Window, title: string) {
	connection := self.connection
	connection_set_property_text(connection, self.window, connection.atoms[.Wm_Name], title)
	connection_set_property_text(connection, self.window, connection.atoms[.Net_Wm_Name], title)
}

// Whether the window's are the keys.
@(private, require_results)
window_has_focus :: proc(self: ^Window) -> bool {
	return self.focused
}

// The cursor over the window's content.
@(private)
window_set_cursor :: proc(self: ^Window, icon: Cursor_Icon) {
	connection := self.connection
	if connection == nil || self.cursor == icon {
		return
	}
	self.cursor = icon
	cursor := &connection.cursors[icon]
	if cursor^ == 0 {
		shape: xlib.CursorShape
		switch icon {
		case .Default:
			shape = .XC_left_ptr
		case .Pointing_Hand:
			shape = .XC_hand2
		case .Text:
			shape = .XC_xterm
		}
		cursor^ = connection.api.CreateFontCursor(connection.display, shape)
	}
	connection.api.DefineCursor(connection.display, self.window, cursor^)
}

// The refresh rate of the window's display.
@(private, require_results)
window_refresh_rate_millihertz :: proc(self: ^Window) -> (rate: u32, ok: bool) {
	monitor := connection_monitor(self.connection, self.position, self.size) or_return
	return monitor.rate_millihertz, monitor.rate_millihertz != 0
}

// ---- the server's events

// Hands `app` what the events that have come mean.
@(private = "file")
dispatch_window_events :: proc(self: ^Connection, app: ^Host) {
	api := self.api
	// The whole queue, and not what comes while it is handled.
	for _ in 0 ..< api.Pending(self.display) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		event: xlib.XEvent
		api.NextEvent(self.display, &event)
		dispatch_event(self, app, &event)
	}
}

@(private = "file")
dispatch_event :: proc(self: ^Connection, app: ^Host, event: ^xlib.XEvent) {
	api, window := self.api, self.window
	// The input method takes the keys that it composes text of. They are keys all
	// the same, which type nothing.
	composing := bool(api.FilterEvent(event, 0))
	if xrandr, ok := api.xrandr.?; ok && self.xrandr != nil && i32(event.type) == self.xrandr {
		xrandr.UpdateConfiguration(event)
		connection_find_monitors(self)
		if window != nil {
			window_update_scale_factor(window, app)
		}
		return
	}
	if i32(event.type) == self.xkb {
		state := (^xlib.XkbStateNotifyEvent)(event)
		if state.xkb_type == .StateNotify {
			self.modifiers = modifiers_state(state.mods)
			if window != nil && window.focused {
				window_set_modifiers(window, app, self.modifiers)
			}
		}
		return
	}
	#partial switch event.type {
	case .MappingNotify:
		api.RefreshKeyboardMapping(&event.xmapping)
		return
	case .PropertyNotify:
		if event.xproperty.atom == self.atoms[.Resource_Manager] && window != nil {
			window_update_scale_factor(window, app)
		}
		return
	case .SelectionRequest:
		connection_answer_selection(self, &event.xselectionrequest)
		return
	case .SelectionClear:
		if text, ok := self.clipboard.?; ok {
			delete(text, support.process_allocator())
			self.clipboard = nil
		}
		return
	case .GenericEvent:
		cookie := &event.xcookie
		if cookie.extension == self.xinput && api.GetEventData(self.display, cookie) {
			dispatch_input_event(self, app, xlib.XIEventType(cookie.evtype), cookie.data)
			api.FreeEventData(self.display, cookie)
		}
		return
	}
	if window == nil || event.xany.window != window.window {
		return
	}
	#partial switch event.type {
	case .ClientMessage:
		message := &event.xclient
		if message.message_type != self.atoms[.Wm_Protocols] || message.format != 32 {
			break
		}
		switch xlib.Atom(message.data.l[0]) {
		case self.atoms[.Wm_Delete_Window]:
			host_window_event(app, Window_Event_Close_Requested{})
		case self.atoms[.Net_Wm_Ping]:
			message.window = self.root
			api.SendEvent(self.display, self.root, false, {.SubstructureNotify, .SubstructureRedirect}, event)
		}
	case .ConfigureNotify:
		window_configured(window, app, &event.xconfigure)
	case .Expose:
		if event.xexpose.count == 0 {
			host_window_event(app, Window_Event_Redraw_Requested{})
		}
	case .FocusIn:
		if window.input_context != nil {
			api.SetICFocus(window.input_context)
		}
		window_set_focus(window, app, true)
	case .FocusOut:
		if window.input_context != nil {
			api.UnsetICFocus(window.input_context)
		}
		window_set_focus(window, app, false)
	case .KeyPress, .KeyRelease:
		window_key(window, app, &event.xkey, composing)
	}
}

// The window moved or has another size.
@(private = "file")
window_configured :: proc(self: ^Window, app: ^Host, event: ^xlib.XConfigureEvent) {
	connection := self.connection
	x, y: c.int
	child: xlib.Window
	if connection.api.TranslateCoordinates(connection.display, self.window, connection.root, 0, 0, &x, &y, &child) {
		self.position = {int(x), int(y)}
	}
	size := Physical_Size{u32(max(event.width, 0)), u32(max(event.height, 0))}
	if size != self.size {
		self.size = size
		host_window_event(app, Window_Event_Resized(size))
	}
	window_update_scale_factor(self, app)
}

// Tells the app the scale factor where the window is, if it is another, and
// resizes the window to keep its size in logical pixels.
@(private = "file")
window_update_scale_factor :: proc(self: ^Window, app: ^Host) {
	scale_factor := connection_scale_factor(self.connection, self.position, self.size)
	if scale_factor == self.scale_factor {
		return
	}
	ratio := scale_factor / self.scale_factor
	self.scale_factor = scale_factor
	host_window_event(app, Window_Event_Scale_Factor_Changed{scale_factor = scale_factor})
	window_resize(self, logical_size_to_physical({f64(self.size.width), f64(self.size.height)}, ratio))
}

@(private = "file")
window_set_focus :: proc(self: ^Window, app: ^Host, focused: bool) {
	if self.focused == focused {
		return
	}
	self.focused = focused
	if focused {
		host_window_event(app, Window_Event_Focused(true))
		window_set_modifiers(self, app, self.connection.modifiers)
		return
	}
	window_set_modifiers(self, app, {})
	// Another window gets the releases of the keys that are down.
	for down, key in self.keys {
		if !down {
			continue
		}
		released := Key_Event {
			physical_key = key_code_from_scancode(u32(key) - KEYCODE_OFFSET),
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

// The modifiers of a mask of X11's, as keyboard layouts have them: the first of
// the five that a layout names is Alt, and the fourth Super.
@(private = "file", require_results)
modifiers_state :: proc(mask: u32) -> (state: Modifiers_State) {
	mask := transmute(xlib.InputMask)mask
	if .ShiftMask in mask do state += {.Shift}
	if .ControlMask in mask do state += {.Control}
	if .Mod1Mask in mask do state += {.Alt}
	if .Mod4Mask in mask do state += {.Super}
	return
}

// How far X11's codes of the keys are from the kernel's.
@(private = "file")
KEYCODE_OFFSET :: 8

// A key went down, repeats or went up. `composing` says that the input method
// took it.
@(private = "file")
window_key :: proc(self: ^Window, app: ^Host, event: ^xlib.XKeyEvent, composing: bool) {
	pressed := event.type == .KeyPress
	text := "" if composing || !pressed else window_key_text(self, event)
	if event.keycode < KEYCODE_OFFSET || event.keycode > 255 {
		// What the input method composed, which it sends as a press of no key.
		if text != "" {
			composed := Key_Event {
				text  = strings.clone(text, support.process_allocator()),
				state = .Pressed,
			}
			host_window_event(app, Window_Event_Keyboard_Input{event = composed})
		}
		return
	}
	// The modifiers were these before the key. Without a window manager, a window
	// gets keys that never got the focus.
	window_set_modifiers(self, app, modifiers_state(transmute(u32)event.state))
	key_event := Key_Event {
		physical_key = key_code_from_scancode(event.keycode - KEYCODE_OFFSET),
		logical_key  = strings.clone(key_logical_text(self.connection, event), support.process_allocator()),
		text         = strings.clone(text, support.process_allocator()),
		state        = .Pressed if pressed else .Released,
		repeat       = pressed && self.keys[event.keycode],
	}
	self.keys[event.keycode] = pressed
	host_window_event(app, Window_Event_Keyboard_Input{event = key_event})
}

// What the press types, in temp memory.
@(private = "file", require_results)
window_key_text :: proc(self: ^Window, event: ^xlib.XKeyEvent) -> string {
	if self.input_context == nil {
		return key_latin_text(self.connection, event)
	}
	api := self.connection.api
	buffer := make([]u8, 32, context.temp_allocator)
	keysym: xlib.KeySym
	status: c.int
	length := api.utf8LookupString(self.input_context, event, raw_data(buffer), c.int(len(buffer)), &keysym, &status)
	if status == x11.LOOKUP_BUFFER_OVERFLOW {
		buffer = make([]u8, length, context.temp_allocator)
		length = api.utf8LookupString(self.input_context, event, raw_data(buffer), length, &keysym, &status)
	}
	return string(buffer[:clamp(int(length), 0, len(buffer))])
}

// What the layout types with the key, whether or not Control is held; empty for
// one that types nothing printable, or nothing of Latin-1. In temp memory.
@(private = "file", require_results)
key_logical_text :: proc(connection: ^Connection, event: ^xlib.XKeyEvent) -> string {
	event := event^
	event.state -= {.ControlMask}
	text := key_latin_text(connection, &event)
	for chr in text {
		if chr <= 0x1f || chr >= 0x7f && chr <= 0x9f {
			return ""
		}
	}
	return text
}

// What the key types in Latin-1, in temp memory.
@(private = "file", require_results)
key_latin_text :: proc(connection: ^Connection, event: ^xlib.XKeyEvent) -> string {
	latin: [32]u8
	keysym: xlib.KeySym
	length := connection.api.LookupString(event, &latin[0], len(latin), &keysym, nil)
	b := strings.builder_make(context.temp_allocator)
	for chr in latin[:clamp(int(length), 0, len(latin))] {
		strings.write_rune(&b, rune(chr))
	}
	return strings.to_string(b)
}

// ---- the pointer and touches

// An event of XInput 2, whose `data` is as its type says.
@(private = "file")
dispatch_input_event :: proc(self: ^Connection, app: ^Host, type: xlib.XIEventType, data: rawptr) {
	if type == .HierarchyChanged {
		connection_find_scroll_axes(self)
		return
	}
	window := self.window
	if window == nil {
		return
	}
	#partial switch type {
	case .Enter:
		event := (^x11.Enter_Event)(data)
		// The axes moved while the pointer was elsewhere.
		connection_find_scroll_axes(self)
		window_pointer_moved(window, app, {event.event_x, event.event_y})
	case .Leave:
		window.pointer = nil
		host_window_event(app, Window_Event_Cursor_Left{})
	case .Motion:
		event := (^x11.Device_Event)(data)
		window_pointer_moved(window, app, {event.event_x, event.event_y})
		window_scrolled(window, app, event)
	case .ButtonPress, .ButtonRelease:
		window_button(window, app, (^x11.Device_Event)(data), type == .ButtonPress)
	case .TouchBegin:
		window_touch(window, app, (^x11.Device_Event)(data), .Started)
	case .TouchUpdate:
		window_touch(window, app, (^x11.Device_Event)(data), .Moved)
	case .TouchEnd:
		window_touch(window, app, (^x11.Device_Event)(data), .Ended)
	}
}

@(private = "file")
window_pointer_moved :: proc(self: ^Window, app: ^Host, position: Physical_Position) {
	if self.pointer == position {
		return
	}
	self.pointer = position
	host_window_event(app, Window_Event_Cursor_Moved{position = position})
}

// A button went down or up. The buttons 4 to 7 are a wheel's detents, of a
// device without axes to scroll on.
@(private = "file")
window_button :: proc(self: ^Window, app: ^Host, event: ^x11.Device_Event, pressed: bool) {
	if event.flags & x11.FLAG_POINTER_EMULATED != 0 {
		return // The touch's or the axis' own events come too.
	}
	window_pointer_moved(self, app, {event.event_x, event.event_y})
	button: Mouse_Button
	switch event.detail {
	case 1:
		button = .Left
	case 2:
		button = .Middle
	case 3:
		button = .Right
	case 4 ..= 7:
		if pressed {
			lines := [4]Mouse_Scroll_Delta_Line_Delta{{0, 1}, {0, -1}, {1, 0}, {-1, 0}}
			delta := lines[event.detail - 4]
			host_window_event(app, Window_Event_Mouse_Wheel{delta = delta, phase = .Moved})
		}
		return
	case 8:
		button = .Back
	case 9:
		button = .Forward
	case:
		button = .Other
	}
	host_window_event(app, Window_Event_Mouse_Input{state = .Pressed if pressed else .Released, button = button})
}

// The scrolling of a motion: how far the axes of its device moved.
@(private = "file")
window_scrolled :: proc(self: ^Window, app: ^Host, event: ^x11.Device_Event) {
	valuators := &event.valuators
	next := 0
	for number in 0 ..< int(valuators.mask_len) * 8 {
		if valuators.mask[number / 8] & (1 << uint(number % 8)) == 0 {
			continue
		}
		value := valuators.values[next]
		next += 1
		for &axis in self.connection.scroll_axes {
			if axis.device != event.sourceid || int(axis.number) != number {
				continue
			}
			lines := f32((value - axis.position) / axis.increment)
			axis.position = value
			delta := Mouse_Scroll_Delta_Line_Delta{-lines, 0} if axis.horizontal else {0, -lines}
			if lines != 0 {
				host_window_event(app, Window_Event_Mouse_Wheel{delta = delta, phase = .Moved})
			}
		}
	}
}

@(private = "file")
window_touch :: proc(self: ^Window, app: ^Host, event: ^x11.Device_Event, phase: Touch_Phase) {
	id := u64(event.detail)
	position := Physical_Position{event.event_x, event.event_y}
	if phase == .Started && self.first_touch == nil {
		self.first_touch = id
	}
	if self.first_touch == id {
		window_pointer_moved(self, app, position)
		if phase == .Ended {
			self.first_touch = nil
		}
	}
	host_window_event(app, Touch{phase = phase, location = position, id = id})
}

// The key of the code that Linux's drivers give it (`KEY_*` of
// linux/input-event-codes.h).
@(private, require_results)
key_code_from_scancode :: proc(scancode: u32) -> Maybe(Key_Code) {
	switch scancode {
	case 1:
		return .Escape
	case 2 ..= 10:
		return Key_Code(u32(Key_Code.Digit1) + scancode - 2)
	case 11:
		return .Digit0
	case 12:
		return .Minus
	case 13:
		return .Equal
	case 14:
		return .Backspace
	case 15:
		return .Tab
	case 16 ..= 25:
		row := [?]Key_Code{.Key_Q, .Key_W, .Key_E, .Key_R, .Key_T, .Key_Y, .Key_U, .Key_I, .Key_O, .Key_P}
		return row[scancode - 16]
	case 26:
		return .Bracket_Left
	case 27:
		return .Bracket_Right
	case 28:
		return .Enter
	case 29:
		return .Control_Left
	case 30 ..= 38:
		row := [?]Key_Code{.Key_A, .Key_S, .Key_D, .Key_F, .Key_G, .Key_H, .Key_J, .Key_K, .Key_L}
		return row[scancode - 30]
	case 39:
		return .Semicolon
	case 40:
		return .Quote
	case 41:
		return .Backquote
	case 42:
		return .Shift_Left
	case 43:
		return .Backslash
	case 44 ..= 50:
		row := [?]Key_Code{.Key_Z, .Key_X, .Key_C, .Key_V, .Key_B, .Key_N, .Key_M}
		return row[scancode - 44]
	case 51:
		return .Comma
	case 52:
		return .Period
	case 53:
		return .Slash
	case 54:
		return .Shift_Right
	case 55:
		return .Numpad_Multiply
	case 56:
		return .Alt_Left
	case 57:
		return .Space
	case 58:
		return .Caps_Lock
	case 59 ..= 68:
		return Key_Code(u32(Key_Code.F1) + scancode - 59)
	case 69:
		return .Num_Lock
	case 71 ..= 73:
		return Key_Code(u32(Key_Code.Numpad7) + scancode - 71)
	case 74:
		return .Numpad_Subtract
	case 75 ..= 77:
		return Key_Code(u32(Key_Code.Numpad4) + scancode - 75)
	case 78:
		return .Numpad_Add
	case 79 ..= 81:
		return Key_Code(u32(Key_Code.Numpad1) + scancode - 79)
	case 82:
		return .Numpad0
	case 83:
		return .Numpad_Decimal
	case 87:
		return .F11
	case 88:
		return .F12
	case 96:
		return .Numpad_Enter
	case 97:
		return .Control_Right
	case 98:
		return .Numpad_Divide
	case 100:
		return .Alt_Right
	case 102:
		return .Home
	case 103:
		return .Arrow_Up
	case 104:
		return .Page_Up
	case 105:
		return .Arrow_Left
	case 106:
		return .Arrow_Right
	case 107:
		return .End
	case 108:
		return .Arrow_Down
	case 109:
		return .Page_Down
	case 110:
		return .Insert
	case 111:
		return .Delete
	case 114:
		return .Audio_Volume_Down
	case 115:
		return .Audio_Volume_Up
	case 117:
		return .Numpad_Equal
	case 124:
		return .Intl_Yen
	case 125:
		return .Super_Left
	case 126:
		return .Super_Right
	case 183 ..= 194:
		return Key_Code(u32(Key_Code.F13) + scancode - 183)
	}
	return nil
}

// ---- what the controls ask of the system

// Nothing to play: no trackpad of X11's ticks.
@(private)
perform_notch :: proc() {}

// How long another client may take to hand over the clipboard.
@(private = "file")
CLIPBOARD_TIMEOUT :: time.Second

// The clipboard's text, from `allocator`; not ok when it holds none, or a text so
// long that its owner sends it in parts.
@(private, require_results)
clipboard_text :: proc(allocator: runtime.Allocator) -> (contents: string, ok: bool) {
	self := main_connection
	if self == nil || self.window == nil {
		return "", false
	}
	if own, owns := self.clipboard.?; owns {
		return strings.clone(own, allocator), true
	}
	api, atoms := self.api, &self.atoms
	if api.GetSelectionOwner(self.display, atoms[.Clipboard]) == 0 {
		return "", false
	}
	CURRENT_TIME :: 0
	window := self.window.window
	api.ConvertSelection(
		self.display,
		atoms[.Clipboard],
		atoms[.Utf8_String],
		atoms[.Mln_Clipboard],
		window,
		CURRENT_TIME,
	)
	event: xlib.XEvent
	deadline := time.tick_add(time.tick_now(), CLIPBOARD_TIMEOUT)
	// The other events stay in the queue.
	for !api.CheckTypedEvent(self.display, .SelectionNotify, &event) {
		left := time.tick_diff(time.tick_now(), deadline)
		if left <= 0 {
			support.log_event(.Warn, LOG_TARGET, "The clipboard's owner doesn't answer")
			return "", false
		}
		fd := posix.pollfd {
			fd     = posix.FD(api.ConnectionNumber(self.display)),
			events = {.IN},
		}
		posix.poll(&fd, 1, c.int(max(left / time.Millisecond, 1)))
	}
	if event.xselection.property == 0 {
		return "", false // It isn't text.
	}
	value, type, has_value := connection_property(self, window, atoms[.Mln_Clipboard], 0, remove = true)
	if !has_value || type == atoms[.Incr] {
		return "", false
	}
	return strings.clone(string(value), allocator), true
}

// Puts `text` on the clipboard, where it stays until another client puts
// something there or the window closes.
@(private)
clipboard_set_text :: proc(text: string) {
	self := main_connection
	if self == nil || self.window == nil {
		return
	}
	CURRENT_TIME :: 0
	api, clipboard, window := self.api, self.atoms[.Clipboard], self.window.window
	api.SetSelectionOwner(self.display, clipboard, window, CURRENT_TIME)
	if api.GetSelectionOwner(self.display, clipboard) != window {
		support.log_event(.Error, LOG_TARGET, "The clipboard can't be taken")
		return
	}
	if old, ok := self.clipboard.?; ok {
		delete(old, support.process_allocator())
	}
	self.clipboard = strings.clone(text, support.process_allocator())
}

// Hands another client what this app put on the clipboard.
@(private = "file")
connection_answer_selection :: proc(self: ^Connection, request: ^xlib.XSelectionRequestEvent) {
	atoms := &self.atoms
	// A client from before X11R5 names no property and reads the target's.
	property := request.property if request.property != 0 else request.target
	text, owns := self.clipboard.?
	answered := owns && request.selection == atoms[.Clipboard]
	if answered {
		switch request.target {
		case atoms[.Targets]:
			targets := [?]c.ulong {
				c.ulong(atoms[.Targets]),
				c.ulong(atoms[.Utf8_String]),
				c.ulong(atoms[.Text_Plain_Utf8]),
			}
			connection_set_property_items(self, request.requestor, property, xlib.XA_ATOM, targets[:])
		case atoms[.Utf8_String], atoms[.Text_Plain_Utf8]:
			self.api.ChangeProperty(
				self.display,
				request.requestor,
				property,
				request.target,
				8,
				x11.PROPERTY_REPLACE,
				raw_data(text),
				c.int(len(text)),
			)
		case:
			answered = false
		}
	}
	reply: xlib.XEvent
	reply.xselection = {
		type      = .SelectionNotify,
		requestor = request.requestor,
		selection = request.selection,
		target    = request.target,
		property  = property if answered else 0,
		time      = request.time,
	}
	self.api.SendEvent(self.display, request.requestor, false, {}, &reply)
}

// Opens `url` in the default browser.
@(private)
open_url_in_browser :: proc(url: string) {
	// The shell ends at once and leaves the command to the system, so nothing of
	// it stays the app's.
	process, err := os.process_start({command = {"/bin/sh", "-c", `xdg-open "$1" >/dev/null 2>&1 &`, "sh", url}})
	if err == nil {
		_, err = os.process_wait(process)
	}
	if err != nil {
		support.log_event(.Warn, LOG_TARGET, "Failed to open url", {"error", os.error_string(err)})
	}
}
