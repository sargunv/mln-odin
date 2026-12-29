#+build !js
package mln_backends_gl

// The GL context of a window's, of its own display, and the window's surface that it presents
// to: a Wayland surface's, an X11 window's, an Android `ANativeWindow`'s or an OpenHarmony
// window's.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"
import raw_window_handle "mln:third_party/raw_window_handle"

// How the window's windowing system names it, and the native display it is on. The handles
// are Borrowed: valid while the window is.
@(private = "file")
Window_Names :: struct {
	// `EGL_PLATFORM_X11_KHR` or `EGL_PLATFORM_WAYLAND_KHR`; 0 for EGL's default display.
	platform:  u32,
	display:   rawptr,
	// A `wl_surface`, an Xlib window, an `ANativeWindow` or an `OHNativeWindow`.
	window:    rawptr,
	// The format that the window takes the surfaces of, as `EGL_NATIVE_VISUAL_ID` names it; 0
	// for one that takes any or isn't known.
	visual_id: i32,
}

// The error is in temp memory.
@(private = "file")
window_names :: proc(window: ^mln_gfx.Window) -> (names: Window_Names, err: Maybe(string)) {
	handle_error :: proc(what: string, err: raw_window_handle.Handle_Error) -> Maybe(string) {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, what)
		raw_window_handle.handle_error_format(&b, err)
		return strings.to_string(b)
	}
	// The slots take the `^Window` as their interface pointer (see `mln_gfx.Window`).
	display_handle, no_display := window.vtable.display_handle((^raw_window_handle.Has_Display_Handle)(window))
	if no_display != .None {
		return {}, handle_error("The window has no display: ", no_display)
	}
	window_handle, no_window := window.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(window))
	if no_window != .None {
		return {}, handle_error("The window has no handle: ", no_window)
	}
	#partial switch display in display_handle.raw {
	case raw_window_handle.Wayland_Display_Handle:
		if handle, matches := window_handle.raw.(raw_window_handle.Wayland_Window_Handle); matches {
			return {platform = EGL_PLATFORM_WAYLAND_KHR, display = display.display, window = handle.surface}, nil
		}
	case raw_window_handle.Xlib_Display_Handle:
		if handle, matches := window_handle.raw.(raw_window_handle.Xlib_Window_Handle); matches {
			if display.display == nil {
				return {}, "The window's X11 display is the default one, which EGL can't share."
			}
			return {
					platform = EGL_PLATFORM_X11_KHR,
					display = display.display,
					window = rawptr(uintptr(handle.window)),
					visual_id = i32(handle.visual_id) if handle.visual_id <= c.ulong(max(i32)) else 0,
				},
				nil
		}
	case raw_window_handle.Android_Display_Handle:
		if handle, matches := window_handle.raw.(raw_window_handle.Android_Ndk_Window_Handle); matches {
			return {window = handle.a_native_window, visual_id = android_window_format(handle.a_native_window)}, nil
		}
	case raw_window_handle.Ohos_Display_Handle:
		if handle, matches := window_handle.raw.(raw_window_handle.Ohos_Ndk_Window_Handle); matches {
			return {window = handle.native_window}, nil
		}
	}
	return {}, "The window is no Wayland surface, Xlib window, Android window or OpenHarmony window."
}

// The format that the host gave `window`, an `ANativeWindow`, or 0.
@(private = "file")
android_window_format :: proc(window: rawptr) -> i32 {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		// The process has the library loaded: the window is of it.
		if library, _ := platform.library_open("libandroid.so"); library != nil {
			defer platform.library_close(library)
			address, _ := platform.library_symbol(library, "ANativeWindow_getFormat")
			if get_format := (proc "c" (window: rawptr) -> i32)(address); get_format != nil {
				return get_format(window)
			}
		}
	}
	return 0
}

// The functions of libwayland-egl, which makes the `wl_egl_window` that EGL draws a Wayland
// surface through: a field is `wl_egl_window_<field>`.
@(private = "file")
Wayland_Egl :: struct {
	create:  proc "c" (surface: rawptr, width, height: c.int) -> rawptr,
	resize:  proc "c" (window: rawptr, width, height, dx, dy: c.int),
	destroy: proc "c" (window: rawptr),
}

// An EGL display that the library initialized for the windows of a native display, and how
// many windows use it.
@(private = "file")
Shared_Display :: struct {
	native:  rawptr,
	display: Egl_Display,
	users:   int,
}

// The displays of the windows that present now. The last window of one terminates it: EGL
// hands out the same display for another native display at the same address, which a host's
// new Wayland or X11 connection may have once the old one closed, and that display would
// still hold the old connection's objects.
@(private = "file")
shared_displays: struct {
	mutex:    sync.Mutex,
	displays: [dynamic]Shared_Display, // guarded by mutex; the process's
}

// The initialized EGL display of `native`, on `platform_` unless that is 0. The windows of a
// native display share the display that the library initialized for the first of them; a
// display that someone else initialized stays theirs, and EGL's default one, a nil `native`,
// the process's. `shared` says whether `display_release` ends the use. The error is in temp
// memory.
@(private = "file")
display_acquire :: proc(
	egl: ^Egl,
	platform_: u32,
	native: rawptr,
) -> (
	display: Egl_Display,
	shared: bool,
	err: Maybe(string),
) {
	sync.mutex_guard(&shared_displays.mutex)
	for &entry in shared_displays.displays {
		if entry.native == native {
			entry.users += 1
			return entry.display, true, nil
		}
	}
	if platform_ != 0 && egl.GetPlatformDisplay != nil {
		attributes := [?]int{EGL_NONE}
		display = egl.GetPlatformDisplay(platform_, native, raw_data(attributes[:]))
	}
	if display == nil {
		display = egl.GetDisplay(native)
	}
	if display == nil {
		return nil, false, "Failed to obtain an EGL display for the window."
	}
	// EGL answers a query only on an initialized display.
	initialized := egl.QueryString(display, EGL_VENDOR) != nil
	major, minor: i32
	if !egl.Initialize(display, &major, &minor) {
		return nil, false, egl_error(egl, "eglInitialize() failed")
	}
	if initialized || native == nil {
		return display, false, nil
	}
	if shared_displays.displays == nil {
		shared_displays.displays = make([dynamic]Shared_Display, support.process_allocator())
	}
	append(&shared_displays.displays, Shared_Display{native, display, 1})
	return display, true, nil
}

// Ends a window's use of a shared `display`, which its last window terminates.
@(private = "file")
display_release :: proc(egl: ^Egl, display: Egl_Display) {
	sync.mutex_guard(&shared_displays.mutex)
	for &entry, i in shared_displays.displays {
		if entry.display != display {
			continue
		}
		entry.users -= 1
		if entry.users == 0 {
			unordered_remove(&shared_displays.displays, i)
			if !egl.Terminate(display) {
				log_window_error(egl, "eglTerminate() failed")
			}
		}
		return
	}
}

@(private = "file")
log_window_error :: proc(egl: ^Egl, message: string) {
	support.log_event(.Error, LOG_TARGET_GRAPHICS_BACKEND, message, {"error", egl_error_text(egl.GetError())})
}

// Where a window's context is current.
@(private)
Window_State :: enum {
	// Without a surface, between frames: EGL may pick the surface's next buffer, at the
	// window's size then, as soon as the context is made current on it, so a resize has to
	// reach the window before that.
	Idle,
	// Presenting, but not on the window's surface: EGL can make no surface of the window, or
	// the window went away under it.
	Presenting_Off_Surface,
	// Presenting on the window's surface: from a frame's beginning until it is presented, or
	// always where EGL makes no context current without a surface.
	Presenting_On_Surface,
}

// The context, and the window surface that it is current on: a backend's `Platform_Context`,
// which owns it.
@(private)
Egl_Window :: struct {
	platform_context: Platform_Context,
	egl:              ^Egl, // Borrowed: valid for the life of the process.
	display:          Egl_Display, // Owned, as a use of it, when `shared_display`.
	shared_display:   bool,
	config:           Egl_Config,
	handle:           Egl_Handle, // Owned.
	names:            Window_Names,
	// nil but for a Wayland surface.
	wayland_library:  platform.Library, // Owned.
	wayland:          Wayland_Egl,
	// The size of the window's surface.
	size:             mln_gfx.Size,
	swap_interval:    i32,
	// Whether EGL makes the context current without a surface
	// (`EGL_KHR_surfaceless_context`).
	surfaceless:      bool,
	// Made when the context is first made current to present; nil before.
	surface:          Egl_Surface, // Owned.
	state:            Window_State,
	// The `wl_egl_window` of a Wayland surface, made with the window surface and destroyed
	// after it; nil without one.
	wl_egl_window:    rawptr, // Owned.
	// What `names` is of, which stays open until the context and the display are gone.
	window:           ^mln_gfx.Window, // Strong.
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
egl_window_vtable := Platform_Context_VTable {
	make_current = proc(platform_: ^Platform_Context) {
		self := container_of(platform_, Egl_Window, "platform_context")
		if !egl_window_make_current(self) {
			log_window_error(self.egl, "Switching OpenGL context failed")
		}
	},
	done_current = proc(platform_: ^Platform_Context) {
		self := container_of(platform_, Egl_Window, "platform_context")
		if !egl_window_clear_current(self) {
			log_window_error(self.egl, "Removing OpenGL context failed")
		}
	},
	destroy = proc(platform_: ^Platform_Context) {
		egl_window_free(container_of(platform_, Egl_Window, "platform_context"))
	},
}

// The context of `window`'s display, which takes no surface of the window yet. Takes
// ownership of `window`, a strong reference. The error is in temp memory. Returns memory from
// `allocator`; free it with `platform_context_destroy`.
@(private)
@(require_results)
egl_window_create :: proc(
	window: ^mln_gfx.Window,
	size: mln_gfx.Size,
	cap_frame_rate: bool,
	allocator: runtime.Allocator,
) -> (
	created: ^Egl_Window,
	err: Maybe(string),
) {
	self := new(Egl_Window, allocator)
	self^ = {
		platform_context = {vtable = &egl_window_vtable},
		size = size,
		surfaceless = true,
		window = window,
		allocator = allocator,
	}
	defer if err != nil {
		egl_window_free(self)
	}
	self.names = window_names(window) or_return
	self.egl = egl_library() or_return
	egl := self.egl
	self.display, self.shared_display = display_acquire(egl, self.names.platform, self.names.display) or_return
	if !egl.BindAPI(EGL_OPENGL_ES_API) {
		return nil, egl_error(egl, "Error setting the EGL rendering API")
	}
	self.config = window_config(egl, self.display, self.names.visual_id) or_return
	attributes := [?]i32{EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE}
	self.handle = egl.CreateContext(self.display, self.config, nil, raw_data(attributes[:]))
	if self.handle == nil {
		return nil, egl_error(egl, "Error creating the EGL context object")
	}
	if self.names.platform == EGL_PLATFORM_WAYLAND_KHR {
		problem: string
		self.wayland_library, problem = platform.library_open("libwayland-egl.so.1")
		if self.wayland_library != nil {
			problem = platform.library_table(self.wayland_library, &self.wayland, "wl_egl_window_")
		}
		if problem != "" {
			return nil, fmt.tprintf("Failed to load libwayland-egl: %s", problem)
		}
	}
	// A Wayland compositor shows whole frames whenever they come, and a swap that waits for it
	// would wait forever on a hidden window. The host of an Android or OpenHarmony window
	// paces its frames to the display.
	self.swap_interval = 1 if cap_frame_rate && self.names.platform == EGL_PLATFORM_X11_KHR else 0
	return self, nil
}

// The config of `display` that a window with a depth and a stencil buffer is drawn in. An X11
// window takes the surfaces of its visual only, and an Android window keeps the format that
// its host gave it, which is its config's native visual, `visual_id`. Elsewhere, a config
// without alpha: the window is opaque, as the map's frames are, and a compositor would blend
// what alpha they have left. The error is in temp memory.
@(private = "file")
window_config :: proc(egl: ^Egl, display: Egl_Display, visual_id: i32) -> (config: Egl_Config, err: Maybe(string)) {
	attributes := [?]i32 {
		EGL_RENDERABLE_TYPE,
		EGL_OPENGL_ES3_BIT,
		EGL_SURFACE_TYPE,
		EGL_WINDOW_BIT,
		EGL_RED_SIZE,
		8,
		EGL_GREEN_SIZE,
		8,
		EGL_BLUE_SIZE,
		8,
		EGL_DEPTH_SIZE,
		24,
		EGL_STENCIL_SIZE,
		8,
		EGL_NONE,
	}
	count: i32
	if !egl.ChooseConfig(display, raw_data(attributes[:]), nil, 0, &count) {
		return nil, egl_error(egl, "Failed to choose an EGL config")
	}
	configs := make([]Egl_Config, int(max(count, 0)), context.temp_allocator)
	if len(configs) > 0 && !egl.ChooseConfig(display, raw_data(attributes[:]), raw_data(configs), count, &count) {
		return nil, egl_error(egl, "Failed to choose an EGL config")
	}
	configs = configs[:clamp(int(count), 0, len(configs))]
	if len(configs) == 0 {
		return nil, "No EGL config for a window with a depth and a stencil buffer."
	}
	with :: proc(egl: ^Egl, display: Egl_Display, configs: []Egl_Config, attribute, wanted: i32) -> Egl_Config {
		for config in configs {
			value: i32
			if egl.GetConfigAttrib(display, config, attribute, &value) && value == wanted {
				return config
			}
		}
		return nil
	}
	if visual_id > 0 {
		config = with(egl, display, configs, EGL_NATIVE_VISUAL_ID, visual_id)
	}
	if config == nil {
		config = with(egl, display, configs, EGL_ALPHA_SIZE, 0)
	}
	return config if config != nil else configs[0], nil
}

// Destroys what `egl_window_create` made so far.
@(private = "file")
egl_window_free :: proc(self: ^Egl_Window) {
	if self.handle != nil {
		egl_window_release_surface(self, false)
		if !self.egl.DestroyContext(self.display, self.handle) {
			log_window_error(self.egl, "Failed to destroy EGL context")
		}
	}
	if self.shared_display {
		display_release(self.egl, self.display)
	}
	if self.wayland_library != nil {
		platform.library_close(self.wayland_library)
	}
	mln_gfx.window_release(self.window)
	free(self, self.allocator)
}

// A side of the window for the windowing systems, which take none of 0.
@(private = "file")
pixels :: proc(side: u32) -> c.int {
	return c.int(clamp(side, 1, u32(max(c.int))))
}

// The window surface, made on first use; nil when EGL makes none.
@(private = "file")
egl_window_surface :: proc(self: ^Egl_Window) -> Egl_Surface {
	if self.surface != nil {
		return self.surface
	}
	native := self.names.window
	if self.names.platform == EGL_PLATFORM_WAYLAND_KHR {
		// One that is there already is of an earlier call whose window surface EGL refused:
		// `egl_window_resize` has kept it at the window's size since.
		if self.wl_egl_window == nil {
			self.wl_egl_window = self.wayland.create(native, pixels(self.size.width), pixels(self.size.height))
		}
		native = self.wl_egl_window
	}
	self.surface = self.egl.CreateWindowSurface(self.display, self.config, native, nil)
	if self.surface == nil {
		log_window_error(self.egl, "Could not create a window surface")
	}
	return self.surface
}

// Makes the context current: on the window's surface while the window is the context's to
// present to, and without a surface while it isn't (which needs
// `EGL_KHR_surfaceless_context`). False with an error of EGL's.
@(private)
egl_window_make_current :: proc(self: ^Egl_Window) -> bool {
	if self.state == .Idle {
		return bool(self.egl.MakeCurrent(self.display, nil, nil, self.handle))
	}
	self.state = .Presenting_Off_Surface
	first := self.surface == nil
	surface := egl_window_surface(self)
	if !self.egl.MakeCurrent(self.display, surface, surface, self.handle) {
		return false
	}
	if surface != nil {
		self.state = .Presenting_On_Surface
		if first {
			self.egl.SwapInterval(self.display, self.swap_interval)
		}
	}
	return true
}

// Makes no context current on this thread. False with an error of EGL's.
@(private)
egl_window_clear_current :: proc(self: ^Egl_Window) -> bool {
	// A presenting context stays presenting, so it is made current on the window's surface
	// again, which is the only way where EGL makes no context current without a surface.
	if self.state == .Presenting_On_Surface {
		self.state = .Presenting_Off_Surface
	}
	return bool(self.egl.MakeCurrent(self.display, nil, nil, nil))
}

@(private)
egl_window_resize :: proc(self: ^Egl_Window, size: mln_gfx.Size) {
	self.size = size
	if self.wl_egl_window != nil {
		self.wayland.resize(self.wl_egl_window, pixels(size.width), pixels(size.height), 0, 0)
	}
}

// Stops presenting to the window: destroys the surface, which the context leaves first,
// staying current without a surface where it is `current`.
@(private)
egl_window_release_surface :: proc(self: ^Egl_Window, current: bool) {
	self.state = .Idle
	if left := egl_window_make_current(self) if current else egl_window_clear_current(self); !left {
		log_window_error(self.egl, "Leaving the window's surface failed")
	}
	if self.surface != nil {
		self.egl.DestroySurface(self.display, self.surface)
		self.surface = nil
	}
	if self.wl_egl_window != nil {
		self.wayland.destroy(self.wl_egl_window)
		self.wl_egl_window = nil
	}
}
