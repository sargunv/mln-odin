package mln_sys_x11

import "core:c"
import "core:strings"
import "core:sync"

import "mln:support"
import "mln:sys/platform"
import "vendor:x11/xlib"

// ---- X11/extensions/XInput2.h, what `vendor:x11/xlib` lacks of it

// `XIModifierState`.
Modifier_State :: struct {
	base:      c.int,
	latched:   c.int,
	locked:    c.int,
	effective: c.int,
}

// `XIButtonState`.
Button_State :: struct {
	mask_len: c.int,
	mask:     [^]u8,
}

// `XIDeviceEvent`: of a key, a button, a motion or a touch.
Device_Event :: struct {
	type:       xlib.EventType,
	serial:     c.ulong,
	send_event: b32,
	display:    ^xlib.Display,
	extension:  c.int,
	evtype:     c.int,
	time:       xlib.Time,
	deviceid:   c.int,
	sourceid:   c.int,
	detail:     c.int,
	root:       xlib.Window,
	event:      xlib.Window,
	child:      xlib.Window,
	root_x:     f64,
	root_y:     f64,
	event_x:    f64,
	event_y:    f64,
	flags:      c.int, // `FLAG_*`
	buttons:    Button_State,
	valuators:  xlib.XIValuatorState,
	mods:       Modifier_State,
	group:      Modifier_State,
}

// `XIEnterEvent`, which is `XILeaveEvent`, `XIFocusInEvent` and
// `XIFocusOutEvent` too.
Enter_Event :: struct {
	type:        xlib.EventType,
	serial:      c.ulong,
	send_event:  b32,
	display:     ^xlib.Display,
	extension:   c.int,
	evtype:      c.int,
	time:        xlib.Time,
	deviceid:    c.int,
	sourceid:    c.int,
	detail:      c.int,
	root:        xlib.Window,
	event:       xlib.Window,
	child:       xlib.Window,
	root_x:      f64,
	root_y:      f64,
	event_x:     f64,
	event_y:     f64,
	mode:        c.int,
	focus:       b32,
	same_screen: b32,
	buttons:     Button_State,
	mods:        Modifier_State,
	group:       Modifier_State,
}

// `XIPointerEmulated`: the server made the event of a touch or of a scroll.
FLAG_POINTER_EMULATED :: 1 << 16

// `XIDeviceInfo`.
Device_Info :: struct {
	deviceid:    c.int,
	name:        cstring,
	use:         Device_Use,
	attachment:  c.int, // A master's pair, or a slave's master.
	enabled:     b32,
	num_classes: c.int,
	classes:     [^]^Any_Class_Info,
}

// The `use` of a `Device_Info`.
Device_Use :: enum c.int {
	Master_Pointer  = 1,
	Master_Keyboard = 2,
	Slave_Pointer   = 3,
	Slave_Keyboard  = 4,
	Floating_Slave  = 5,
}

// `XIAnyClassInfo`, whose `type` says which of the others it is.
Any_Class_Info :: struct {
	type:     Class_Type,
	sourceid: c.int,
}

// The `type` of a class.
Class_Type :: enum c.int {
	Key      = 0,
	Button   = 1,
	Valuator = 2,
	Scroll   = 3,
	Touch    = 8,
	Gesture  = 9,
}

// `XIValuatorClassInfo`.
Valuator_Class_Info :: struct {
	using class: Any_Class_Info,
	number:      c.int,
	label:       xlib.Atom,
	min:         f64,
	max:         f64,
	value:       f64,
	resolution:  c.int,
	mode:        c.int,
}

// `XIScrollClassInfo`.
Scroll_Class_Info :: struct {
	using class: Any_Class_Info,
	number:      c.int,
	scroll_type: Scroll_Type,
	increment:   f64,
	flags:       c.int,
}

// The `scroll_type` of a `Scroll_Class_Info`.
Scroll_Type :: enum c.int {
	Vertical   = 1,
	Horizontal = 2,
}

// ---- the functions

// Xlib's, by their names there after `X`.
Xlib_Api :: struct {
	InitThreads:            proc "c" () -> b32,
	OpenDisplay:            proc "c" (name: cstring) -> ^xlib.Display,
	CloseDisplay:           proc "c" (display: ^xlib.Display) -> c.int,
	SetErrorHandler:        proc "c" (handler: Error_Handler) -> Error_Handler,
	GetErrorText:           proc "c" (display: ^xlib.Display, code: c.int, buffer: [^]u8, size: c.int) -> c.int,
	ConnectionNumber:       proc "c" (display: ^xlib.Display) -> c.int,
	DefaultScreen:          proc "c" (display: ^xlib.Display) -> c.int,
	DefaultRootWindow:      proc "c" (display: ^xlib.Display) -> xlib.Window,
	DefaultVisual:          proc "c" (display: ^xlib.Display, screen: c.int) -> ^xlib.Visual,
	VisualIDFromVisual:     proc "c" (visual: ^xlib.Visual) -> xlib.VisualID,
	QueryExtension:         proc "c" (
		display: ^xlib.Display,
		name: cstring,
		major_opcode: ^c.int,
		first_event: ^c.int,
		first_error: ^c.int,
	) -> b32,
	Free:                   proc "c" (data: rawptr) -> c.int,
	Flush:                  proc "c" (display: ^xlib.Display) -> c.int,
	Sync:                   proc "c" (display: ^xlib.Display, discard: b32) -> c.int,
	Pending:                proc "c" (display: ^xlib.Display) -> c.int,
	NextEvent:              proc "c" (display: ^xlib.Display, event: ^xlib.XEvent) -> c.int,
	CheckTypedEvent:        proc "c" (display: ^xlib.Display, type: xlib.EventType, event: ^xlib.XEvent) -> b32,
	FilterEvent:            proc "c" (event: ^xlib.XEvent, window: xlib.Window) -> b32,
	SendEvent:              proc "c" (
		display: ^xlib.Display,
		window: xlib.Window,
		propagate: b32,
		mask: xlib.EventMask,
		event: ^xlib.XEvent,
	) -> b32,
	GetEventData:           proc "c" (display: ^xlib.Display, cookie: ^xlib.XGenericEventCookie) -> b32,
	FreeEventData:          proc "c" (display: ^xlib.Display, cookie: ^xlib.XGenericEventCookie),
	SelectInput:            proc "c" (display: ^xlib.Display, window: xlib.Window, mask: xlib.EventMask) -> c.int,
	InternAtoms:            proc "c" (
		display: ^xlib.Display,
		names: [^]cstring,
		count: c.int,
		only_if_exists: b32,
		atoms: [^]xlib.Atom,
	) -> b32,
	CreateWindow:           proc "c" (
		display: ^xlib.Display,
		parent: xlib.Window,
		x, y: c.int,
		width, height, border_width: c.uint,
		depth: c.int,
		class: xlib.WindowClass,
		visual: ^xlib.Visual,
		mask: xlib.WindowAttributeMask,
		attributes: ^xlib.XSetWindowAttributes,
	) -> xlib.Window,
	DestroyWindow:          proc "c" (display: ^xlib.Display, window: xlib.Window) -> c.int,
	MapRaised:              proc "c" (display: ^xlib.Display, window: xlib.Window) -> c.int,
	ResizeWindow:           proc "c" (display: ^xlib.Display, window: xlib.Window, width, height: c.uint) -> c.int,
	TranslateCoordinates:   proc "c" (
		display: ^xlib.Display,
		source, destination: xlib.Window,
		source_x, source_y: c.int,
		destination_x, destination_y: ^c.int,
		child: ^xlib.Window,
	) -> b32,
	ChangeProperty:         proc "c" (
		display: ^xlib.Display,
		window: xlib.Window,
		property, type: xlib.Atom,
		format: c.int,
		mode: c.int,
		data: rawptr,
		count: c.int,
	) -> c.int,
	GetWindowProperty:      proc "c" (
		display: ^xlib.Display,
		window: xlib.Window,
		property: xlib.Atom,
		offset, length: c.long, // in 4 bytes
		delete: b32,
		type: xlib.Atom,
		actual_type: ^xlib.Atom,
		actual_format: ^c.int,
		count, bytes_after: ^c.ulong,
		data: ^[^]u8, // for `Free`
	) -> c.int,
	SetWMNormalHints:       proc "c" (display: ^xlib.Display, window: xlib.Window, hints: ^xlib.XSizeHints),
	SetClassHint:           proc "c" (display: ^xlib.Display, window: xlib.Window, hint: ^xlib.XClassHint) -> c.int,
	SetWMProtocols:         proc "c" (
		display: ^xlib.Display,
		window: xlib.Window,
		protocols: [^]xlib.Atom,
		count: c.int,
	) -> c.int,
	CreateFontCursor:       proc "c" (display: ^xlib.Display, shape: xlib.CursorShape) -> xlib.Cursor,
	DefineCursor:           proc "c" (display: ^xlib.Display, window: xlib.Window, cursor: xlib.Cursor) -> c.int,
	FreeCursor:             proc "c" (display: ^xlib.Display, cursor: xlib.Cursor) -> c.int,
	GetSelectionOwner:      proc "c" (display: ^xlib.Display, selection: xlib.Atom) -> xlib.Window,
	SetSelectionOwner:      proc "c" (
		display: ^xlib.Display,
		selection: xlib.Atom,
		owner: xlib.Window,
		time: xlib.Time,
	) -> c.int,
	ConvertSelection:       proc "c" (
		display: ^xlib.Display,
		selection, target, property: xlib.Atom,
		requestor: xlib.Window,
		time: xlib.Time,
	) -> c.int,
	RefreshKeyboardMapping: proc "c" (event: ^xlib.XMappingEvent) -> c.int,
	LookupString:           proc "c" (
		event: ^xlib.XKeyEvent,
		buffer: [^]u8,
		size: c.int,
		keysym: ^xlib.KeySym,
		status: rawptr,
	) -> c.int,
	SetLocaleModifiers:     proc "c" (modifiers: cstring) -> cstring,
	OpenIM:                 proc "c" (display: ^xlib.Display, database: rawptr, name, class: cstring) -> xlib.XIM,
	CloseIM:                proc "c" (method: xlib.XIM) -> c.int,
	CreateIC:               proc "c" (method: xlib.XIM, #c_vararg _: ..any) -> xlib.XIC,
	DestroyIC:              proc "c" (input: xlib.XIC),
	SetICFocus:             proc "c" (input: xlib.XIC),
	UnsetICFocus:           proc "c" (input: xlib.XIC),
	utf8LookupString:       proc "c" (
		input: xlib.XIC,
		event: ^xlib.XKeyEvent,
		buffer: [^]u8,
		size: c.int,
		keysym: ^xlib.KeySym,
		status: ^c.int, // `LOOKUP_*`
	) -> c.int,
}

// Returns a number that nobody reads.
Error_Handler :: #type proc "c" (display: ^xlib.Display, event: ^xlib.XErrorEvent) -> c.int

// `Success`, what `GetWindowProperty` returns.
SUCCESS :: 0
// `XA_STRING`, the type of Latin-1 text.
ATOM_STRING :: xlib.Atom(31)
// `PropModeReplace`.
PROPERTY_REPLACE :: 0
// `XBufferOverflow`: the text of a key is longer than the buffer.
LOOKUP_BUFFER_OVERFLOW :: -1

// XKB's of Xlib, by their names there after `Xkb`.
Xkb_Api :: struct {
	QueryExtension:          proc "c" (display: ^xlib.Display, opcode, event, error, major, minor: ^c.int) -> b32,
	SetDetectableAutoRepeat: proc "c" (display: ^xlib.Display, detectable: b32, supported: ^b32) -> b32,
	SelectEventDetails:      proc "c" (
		display: ^xlib.Display,
		device: c.uint,
		event: xlib.XkbEventType,
		affect, details: c.ulong,
	) -> b32,
}

// `XkbUseCoreKbd`.
KEYBOARD_CORE :: 0x100
// `XkbModifierStateMask`: a change of the modifiers that a `StateNotify` tells.
XKB_MODIFIER_STATE :: 1

// XInput 2's, by their names there after `XI`.
Xinput_Api :: struct {
	QueryVersion:   proc "c" (display: ^xlib.Display, major, minor: ^c.int) -> c.int,
	SelectEvents:   proc "c" (
		display: ^xlib.Display,
		window: xlib.Window,
		masks: [^]xlib.XIEventMask,
		count: c.int,
	) -> c.int,
	QueryDevice:    proc "c" (display: ^xlib.Display, device: c.int, count: ^c.int) -> [^]Device_Info,
	FreeDeviceInfo: proc "c" (info: [^]Device_Info),
}

// RandR's, by their names there after `XRR`.
Xrandr_Api :: struct {
	QueryExtension:            proc "c" (display: ^xlib.Display, first_event, first_error: ^c.int) -> b32,
	SelectInput:               proc "c" (display: ^xlib.Display, window: xlib.Window, mask: c.int),
	UpdateConfiguration:       proc "c" (event: ^xlib.XEvent) -> c.int,
	GetScreenResourcesCurrent: proc "c" (display: ^xlib.Display, window: xlib.Window) -> ^xlib.XRRScreenResources,
	FreeScreenResources:       proc "c" (resources: ^xlib.XRRScreenResources),
	GetOutputInfo:             proc "c" (
		display: ^xlib.Display,
		resources: ^xlib.XRRScreenResources,
		output: xlib.RROutput,
	) -> ^xlib.XRROutputInfo,
	FreeOutputInfo:            proc "c" (info: ^xlib.XRROutputInfo),
	GetCrtcInfo:               proc "c" (
		display: ^xlib.Display,
		resources: ^xlib.XRRScreenResources,
		crtc: xlib.RRCrtc,
	) -> ^xlib.XRRCrtcInfo,
	FreeCrtcInfo:              proc "c" (info: ^xlib.XRRCrtcInfo),
}

// `RRScreenChangeNotifyMask`.
RANDR_SCREEN_CHANGE :: 1

Api :: struct {
	using xlib: Xlib_Api,
	xkb:        Xkb_Api,
	xinput:     Xinput_Api,
	// Nil procedures where the system has no libXrandr.
	xrandr:     Maybe(Xrandr_Api),
}

@(private = "file")
loaded: struct {
	once:    sync.Once,
	// These are written under `once`: the functions, or none and `problem` says
	// why, in memory of the process.
	api:     Api,
	problem: string,
}

// The libraries, or why the system lacks one of them. The first call looks for
// them, and they then stay loaded.
@(require_results)
load :: proc() -> (api: ^Api, problem: string) {
	sync.once_do(&loaded.once, proc() {
		loaded.api, loaded.problem = find()
	})
	if loaded.problem != "" {
		return nil, loaded.problem
	}
	return &loaded.api, ""
}

@(private = "file")
find :: proc() -> (api: Api, problem: string) {
	x11, xinput, xrandr: platform.Library
	x11, problem = platform.library_open("libX11.so.6")
	if x11 != nil {
		problem = platform.library_table(x11, &api.xlib, "X")
	}
	if problem == "" {
		problem = platform.library_table(x11, &api.xkb, "Xkb")
	}
	if problem == "" {
		xinput, problem = platform.library_open("libXi.so.6")
	}
	if problem == "" {
		problem = platform.library_table(xinput, &api.xinput, "XI")
	}
	if problem != "" {
		return {}, strings.clone(problem, support.process_allocator())
	}
	if xrandr, problem = platform.library_open("libXrandr.so.2"); xrandr != nil {
		table: Xrandr_Api
		if platform.library_table(xrandr, &table, "XRR") == "" {
			api.xrandr = table
		}
	}
	return api, ""
}
