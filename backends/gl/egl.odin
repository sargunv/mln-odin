#+build !js
package mln_backends_gl

// The EGL library, which the share groups (device.odin) make their contexts with. It
// is loaded at run time, so a system without it only fails to make a device, and once
// for each library that loads: after a failure, a host can load one of its own.
//
// `vendor:egl` links the library, and only builds for Linux.

import "core:fmt"
import "core:strings"
import "core:sync"
import "mln:support"
import "mln:sys/platform"

// EGL's handles; nil is none.
Egl_Display :: distinct rawptr
Egl_Config :: distinct rawptr
Egl_Handle :: distinct rawptr
Egl_Surface :: distinct rawptr

// The functions of EGL 1.4 that the backend calls: a field is `egl<field>`.
@(private)
Egl_Functions :: struct {
	BindAPI:              proc "c" (api: u32) -> b32,
	ChooseConfig:         proc "c" (
		display: Egl_Display,
		attributes: [^]i32,
		configs: [^]Egl_Config,
		size: i32,
		count: ^i32,
	) -> b32,
	CreateContext:        proc "c" (
		display: Egl_Display,
		config: Egl_Config,
		share: Egl_Handle,
		attributes: [^]i32,
	) -> Egl_Handle,
	CreatePbufferSurface: proc "c" (display: Egl_Display, config: Egl_Config, attributes: [^]i32) -> Egl_Surface,
	CreateWindowSurface:  proc "c" (
		display: Egl_Display,
		config: Egl_Config,
		window: rawptr,
		attributes: [^]i32,
	) -> Egl_Surface,
	DestroyContext:       proc "c" (display: Egl_Display, handle: Egl_Handle) -> b32,
	DestroySurface:       proc "c" (display: Egl_Display, surface: Egl_Surface) -> b32,
	GetConfigAttrib:      proc "c" (display: Egl_Display, config: Egl_Config, attribute: i32, value: ^i32) -> b32,
	GetCurrentContext:    proc "c" () -> Egl_Handle,
	GetCurrentDisplay:    proc "c" () -> Egl_Display,
	GetCurrentSurface:    proc "c" (which: i32) -> Egl_Surface,
	GetDisplay:           proc "c" (native: rawptr) -> Egl_Display,
	GetError:             proc "c" () -> i32,
	GetProcAddress:       proc "c" (name: cstring) -> rawptr,
	Initialize:           proc "c" (display: Egl_Display, major, minor: ^i32) -> b32,
	MakeCurrent:          proc "c" (display: Egl_Display, draw, read: Egl_Surface, handle: Egl_Handle) -> b32,
	QueryAPI:             proc "c" () -> u32,
	QueryContext:         proc "c" (display: Egl_Display, handle: Egl_Handle, attribute: i32, value: ^i32) -> b32,
	QueryString:          proc "c" (display: Egl_Display, name: i32) -> cstring,
	SwapBuffers:          proc "c" (display: Egl_Display, surface: Egl_Surface) -> b32,
	SwapInterval:         proc "c" (display: Egl_Display, interval: i32) -> b32,
	Terminate:            proc "c" (display: Egl_Display) -> b32,
}

// An EGL library, which stays loaded for the life of the process, and may be called
// from any thread: it keeps what is current for each.
@(private)
Egl :: struct {
	using functions:    Egl_Functions,
	// nil in a library older than EGL 1.5.
	GetPlatformDisplay: proc "c" (platform: u32, native: rawptr, attributes: [^]int) -> Egl_Display,
}

@(private)
EGL_OPENGL_ES_API :: 0x30A0
@(private)
EGL_OPENGL_API :: 0x30A2
@(private)
EGL_NONE :: 0x3038
@(private)
EGL_BAD_ALLOC :: 0x3003
@(private)
EGL_RED_SIZE :: 0x3024
@(private)
EGL_GREEN_SIZE :: 0x3023
@(private)
EGL_BLUE_SIZE :: 0x3022
@(private)
EGL_ALPHA_SIZE :: 0x3021
@(private)
EGL_DEPTH_SIZE :: 0x3025
@(private)
EGL_STENCIL_SIZE :: 0x3026
@(private)
EGL_NATIVE_VISUAL_ID :: 0x302E
@(private)
EGL_SURFACE_TYPE :: 0x3033
@(private)
EGL_PBUFFER_BIT :: 0x0001
@(private)
EGL_WINDOW_BIT :: 0x0004
@(private)
EGL_RENDERABLE_TYPE :: 0x3040
@(private)
EGL_OPENGL_ES3_BIT :: 0x0040
@(private)
EGL_OPENGL_BIT :: 0x0008
@(private)
EGL_VENDOR :: 0x3053
@(private)
EGL_EXTENSIONS :: 0x3055
@(private)
EGL_CLIENT_APIS :: 0x308D
@(private)
EGL_HEIGHT :: 0x3056
@(private)
EGL_WIDTH :: 0x3057
@(private)
EGL_DRAW :: 0x3059
@(private)
EGL_READ :: 0x305A
@(private)
EGL_CONTEXT_CLIENT_TYPE :: 0x3097
@(private)
EGL_CONTEXT_CLIENT_VERSION :: 0x3098
@(private)
EGL_CONTEXT_MAJOR_VERSION :: 0x3098
@(private)
EGL_CONTEXT_MINOR_VERSION :: 0x30FB
@(private)
EGL_CONTEXT_OPENGL_PROFILE_MASK :: 0x30FD
@(private)
EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT :: 0x0001
// `EGL_MESA_platform_surfaceless`.
@(private)
EGL_PLATFORM_SURFACELESS_MESA :: 0x31DD
@(private)
EGL_PLATFORM_X11_KHR :: 0x31D5
@(private)
EGL_PLATFORM_WAYLAND_KHR :: 0x31D8

// The libraries that loaded, by the path each was loaded from.
@(private = "file")
libraries: struct {
	mutex:   sync.Mutex,
	by_path: map[string]^Egl, // guarded by mutex; the process's
}

when ODIN_OS == .Darwin {
	@(private = "file")
	LIBRARY :: "libEGL.dylib"
} else when ODIN_OS == .Windows {
	@(private = "file")
	LIBRARY :: "libEGL.dll"
} else when ODIN_PLATFORM_SUBTARGET == .Android {
	@(private = "file")
	LIBRARY :: "libEGL.so"
} else {
	@(private = "file")
	LIBRARY :: "libEGL.so.1"
}

// The system's EGL library, or why it doesn't load, in temp memory. Borrowed: valid
// for the life of the process.
@(private)
egl_library :: proc() -> (egl: ^Egl, err: Maybe(string)) {
	return egl_load(LIBRARY)
}

// The EGL library that has the host's `get_proc_address` (`eglGetProcAddress`), or the
// system's where that is nil or of no library that loads.
@(private)
egl_from_proc_address :: proc(get_proc_address: rawptr) -> (egl: ^Egl, err: Maybe(string)) {
	if get_proc_address != nil {
		if path, found := platform.library_path_of(get_proc_address); found {
			if egl, err = egl_load(path); err == nil {
				return egl, nil
			}
		}
	}
	return egl_library()
}

@(private = "file")
egl_load :: proc(path: string) -> (egl: ^Egl, err: Maybe(string)) {
	sync.mutex_guard(&libraries.mutex)
	if loaded, found := libraries.by_path[path]; found {
		return loaded, nil
	}
	library, problem := platform.library_open(path)
	if library == nil {
		return nil, fmt.tprintf("Failed to load EGL: %s", problem)
	}
	symbol :: proc(source: rawptr, name: cstring) -> rawptr {
		address, _ := platform.library_symbol((^platform.Library)(source)^, string(name))
		return address
	}
	made: Egl
	if missing := functions_fill(&made.functions, type_info_of(Egl_Functions), "egl", &library, symbol);
	   missing != "" {
		platform.library_close(library)
		return nil, fmt.tprintf("Failed to load EGL: %s has no %s", path, missing)
	}
	made.GetPlatformDisplay = auto_cast symbol(&library, "eglGetPlatformDisplay")
	allocator := support.process_allocator()
	egl = new_clone(made, allocator)
	if libraries.by_path == nil {
		libraries.by_path = make(map[string]^Egl, allocator)
	}
	libraries.by_path[strings.clone(path, allocator)] = egl
	return egl, nil
}

// `what` and the error of the thread's last call, in temp memory.
@(private)
egl_error :: proc(egl: ^Egl, what: string) -> string {
	return fmt.tprintf("%s: %s", what, egl_error_text(egl.GetError()))
}

// What EGL's error `code` says, in temp memory.
@(private)
@(require_results)
egl_error_text :: proc(code: i32) -> string {
	switch code {
	case 0x3000:
		return "The last function succeeded without error."
	case 0x3001:
		return "EGL is not initialized, or could not be initialized, for the specified EGL display connection."
	case 0x3002:
		return "EGL cannot access a requested resource (for example a context is bound in another thread)."
	case EGL_BAD_ALLOC:
		return "EGL failed to allocate resources for the requested operation."
	case 0x3004:
		return "An unrecognized attribute or attribute value was passed in the attribute list."
	case 0x3005:
		return "An EGLConfig argument does not name a valid EGL frame buffer configuration."
	case 0x3006:
		return "An EGLContext argument does not name a valid EGL rendering context."
	case 0x3007:
		return "The current surface of the calling thread is a window, pixel buffer or pixmap that is no longer valid."
	case 0x3008:
		return "An EGLDisplay argument does not name a valid EGL display connection."
	case 0x3009:
		return(
			"Arguments are inconsistent (for example, a valid context requires buffers not supplied by a valid surface)." \
		)
	case 0x300A:
		return "A NativePixmapType argument does not refer to a valid native pixmap."
	case 0x300B:
		return "A NativeWindowType argument does not refer to a valid native window."
	case 0x300C:
		return "One or more argument values are invalid."
	case 0x300D:
		return(
			"An EGLSurface argument does not name a valid surface (window, pixel buffer or pixmap) configured for GL rendering." \
		)
	case 0x300E:
		return(
			"A power management event has occurred. The application must destroy all contexts and reinitialise OpenGL ES state and objects to continue rendering." \
		)
	}
	return fmt.tprintf("the EGL error %#x", code)
}

// EGL's string `name` of `display`, or of the library for a nil one, "" where it has
// none. Borrowed: valid while the display is initialized.
@(private)
@(require_results)
egl_string :: proc(egl: ^Egl, display: Egl_Display, name: i32) -> string {
	return string(egl.QueryString(display, name))
}

// Whether `names`, separated by spaces, has `name`.
@(private)
@(require_results)
has_name :: proc(names, name: string) -> bool {
	rest := names
	for other in strings.split_iterator(&rest, " ") {
		if other == name {
			return true
		}
	}
	return false
}
