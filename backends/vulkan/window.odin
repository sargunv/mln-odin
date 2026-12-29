package mln_backends_vulkan

import "core:strings"
import mln_gfx "mln:gfx"
import "mln:support"
import raw_window_handle "mln:third_party/raw_window_handle"
import vk "vendor:vulkan"

// The surfaces that targets present to: a window's, made from its handles.

// Makes the surface that a target presents to, and makes it again once it is lost. Free
// it with `surface_provider_destroy`.
@(private)
Surface_Provider :: struct {
	// The instance extensions that the surface needs. Borrowed: static.
	instance_extensions: []string,
	// Owned. Returns a new surface of `device`'s instance, which the caller destroys.
	create_surface:      support.Closure(
		proc(env: rawptr, device: ^Device) -> (surface: vk.SurfaceKHR, err: mln_gfx.Error),
	),
}

@(private)
surface_provider_destroy :: proc(self: ^Surface_Provider) {
	support.closure_destroy(&self.create_surface)
	self^ = {}
}

@(private = "file", rodata)
wayland_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME}
@(private = "file", rodata)
xlib_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, vk.KHR_XLIB_SURFACE_EXTENSION_NAME}
@(private = "file", rodata)
xcb_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, vk.KHR_XCB_SURFACE_EXTENSION_NAME}
@(private = "file", rodata)
win32_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, vk.KHR_WIN32_SURFACE_EXTENSION_NAME}
@(private = "file", rodata)
android_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, vk.KHR_ANDROID_SURFACE_EXTENSION_NAME}
@(private = "file", rodata)
ohos_extensions := [?]string{vk.KHR_SURFACE_EXTENSION_NAME, OHOS_SURFACE_EXTENSION_NAME}

// The surfaces of `window`, made from its handles. Takes ownership of `window`, a strong
// reference.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` for a window of a kind Vulkan has no
// surface for, and with `mln_gfx.Error_Kind.Failed` for a window without handles.
// Returns memory from `allocator`; free it with `surface_provider_destroy`.
@(private)
@(require_results)
window_surface_provider :: proc(
	window: ^mln_gfx.Window,
	allocator := context.allocator,
) -> (
	provider: Surface_Provider,
	err: mln_gfx.Error,
) {
	// Vulkan's Win32 surface requires a module instance, which `raw_window_handle` leaves
	// optional.
	owned := mln_gfx.with_win32_hinstance(window, allocator)
	defer if err != nil {
		mln_gfx.window_release(owned)
	}
	display := window_display(owned) or_return
	#partial switch _ in display {
	case raw_window_handle.Wayland_Display_Handle:
		provider.instance_extensions = wayland_extensions[:]
	case raw_window_handle.Xlib_Display_Handle:
		provider.instance_extensions = xlib_extensions[:]
	case raw_window_handle.Xcb_Display_Handle:
		provider.instance_extensions = xcb_extensions[:]
	case raw_window_handle.Windows_Display_Handle:
		provider.instance_extensions = win32_extensions[:]
	case raw_window_handle.Android_Display_Handle:
		provider.instance_extensions = android_extensions[:]
	case raw_window_handle.Ohos_Display_Handle:
		provider.instance_extensions = ohos_extensions[:]
	case:
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "No Vulkan surface for this display: ")
		raw_window_handle.raw_display_handle_debug_format(&b, &display)
		return {}, mln_gfx.error_unsupported(strings.to_string(b))
	}
	provider.create_surface = support.closure_create(
		owned,
		proc(env: rawptr, device: ^Device) -> (surface: vk.SurfaceKHR, err: mln_gfx.Error) {
			return window_create_surface((^^mln_gfx.Window)(env)^, device)
		},
		proc(window: ^^mln_gfx.Window) {
			mln_gfx.window_release(window^)
		},
		allocator,
	)
	return provider, nil
}

// The display's handles, Borrowed: valid while `window` is.
@(private = "file")
window_display :: proc(
	window: ^mln_gfx.Window,
) -> (
	display: raw_window_handle.Raw_Display_Handle,
	err: mln_gfx.Error,
) {
	// The slots take the `^Window` as their interface pointer (see `mln_gfx.Window`).
	handle, handle_err := window.vtable.display_handle((^raw_window_handle.Has_Display_Handle)(window))
	return handle.raw, window_handle_error("The window has no display: ", handle_err)
}

@(private = "file")
window_handle_error :: proc(what: string, err: raw_window_handle.Handle_Error) -> mln_gfx.Error {
	if err == .None {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, what)
	raw_window_handle.handle_error_format(&b, err)
	return mln_gfx.error_failed(strings.to_string(b))
}

// A surface of `window`, whose display's surface extension the instance has.
@(private = "file")
window_create_surface :: proc(
	window: ^mln_gfx.Window,
	device: ^Device,
) -> (
	surface: vk.SurfaceKHR,
	err: mln_gfx.Error,
) {
	display := window_display(window) or_return
	handle, handle_err := window.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(window))
	window_handle_error("The window has no handle: ", handle_err) or_return
	target := handle.raw

	// Calls the function `name` of the instance, `T`, which makes a surface of `info`.
	create :: proc(device: ^Device, name: cstring, $T: typeid, info: ^$I) -> (vk.SurfaceKHR, vk.Result) {
		instance := device.shared.instance.handle
		function := T(device.shared.entry.GetInstanceProcAddr(instance, name))
		if function == nil {
			return 0, .ERROR_EXTENSION_NOT_PRESENT
		}
		surface: vk.SurfaceKHR
		result := function(instance, info, nil, &surface)
		return surface, result
	}
	result: vk.Result
	made: bool
	#partial switch d in display {
	case raw_window_handle.Wayland_Display_Handle:
		if w, matches := target.(raw_window_handle.Wayland_Window_Handle); matches {
			info := vk.WaylandSurfaceCreateInfoKHR {
				sType   = .WAYLAND_SURFACE_CREATE_INFO_KHR,
				display = (^vk.wl_display)(d.display),
				surface = (^vk.wl_surface)(w.surface),
			}
			surface, result = create(device, "vkCreateWaylandSurfaceKHR", vk.ProcCreateWaylandSurfaceKHR, &info)
			made = true
		}
	case raw_window_handle.Xlib_Display_Handle:
		if w, matches := target.(raw_window_handle.Xlib_Window_Handle); matches {
			if d.display == nil {
				return 0, mln_gfx.error_failed("The window has no Xlib display")
			}
			info := vk.XlibSurfaceCreateInfoKHR {
				sType  = .XLIB_SURFACE_CREATE_INFO_KHR,
				dpy    = (^vk.XlibDisplay)(d.display),
				window = vk.XlibWindow(w.window),
			}
			surface, result = create(device, "vkCreateXlibSurfaceKHR", vk.ProcCreateXlibSurfaceKHR, &info)
			made = true
		}
	case raw_window_handle.Xcb_Display_Handle:
		if w, matches := target.(raw_window_handle.Xcb_Window_Handle); matches {
			if d.connection == nil {
				return 0, mln_gfx.error_failed("The window has no XCB connection")
			}
			info := vk.XcbSurfaceCreateInfoKHR {
				sType      = .XCB_SURFACE_CREATE_INFO_KHR,
				connection = (^vk.xcb_connection_t)(d.connection),
				window     = vk.xcb_window_t(w.window),
			}
			surface, result = create(device, "vkCreateXcbSurfaceKHR", vk.ProcCreateXcbSurfaceKHR, &info)
			made = true
		}
	case raw_window_handle.Windows_Display_Handle:
		if w, matches := target.(raw_window_handle.Win32_Window_Handle); matches {
			if w.hinstance == 0 {
				return 0, mln_gfx.error_failed("The window has no Win32 module instance")
			}
			info := vk.Win32SurfaceCreateInfoKHR {
				sType     = .WIN32_SURFACE_CREATE_INFO_KHR,
				hinstance = vk.HINSTANCE(uintptr(w.hinstance)),
				hwnd      = vk.HWND(uintptr(w.hwnd)),
			}
			surface, result = create(device, "vkCreateWin32SurfaceKHR", vk.ProcCreateWin32SurfaceKHR, &info)
			made = true
		}
	case raw_window_handle.Android_Display_Handle:
		if w, matches := target.(raw_window_handle.Android_Ndk_Window_Handle); matches {
			info := vk.AndroidSurfaceCreateInfoKHR {
				sType  = .ANDROID_SURFACE_CREATE_INFO_KHR,
				window = (^vk.ANativeWindow)(w.a_native_window),
			}
			surface, result = create(device, "vkCreateAndroidSurfaceKHR", vk.ProcCreateAndroidSurfaceKHR, &info)
			made = true
		}
	case raw_window_handle.Ohos_Display_Handle:
		if w, matches := target.(raw_window_handle.Ohos_Ndk_Window_Handle); matches {
			info := Surface_Create_Info_Ohos {
				sType  = .SURFACE_CREATE_INFO_OHOS,
				window = w.native_window,
			}
			surface, result = create(device, "vkCreateSurfaceOHOS", Proc_Create_Surface_Ohos, &info)
			made = true
		}
	}
	if !made {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "No Vulkan surface for this window: ")
		raw_window_handle.raw_window_handle_debug_format(&b, &target)
		strings.write_string(&b, " on ")
		raw_window_handle.raw_display_handle_debug_format(&b, &display)
		return 0, mln_gfx.error_unsupported(strings.to_string(b))
	}
	if result != .SUCCESS {
		return 0, mln_gfx.error_failedf("Failed to create a surface for the window: %s", result_string(result))
	}
	return surface, nil
}

// `VkSurfaceCreateInfoOHOS`, of `VK_OHOS_surface`.
@(private = "file")
Surface_Create_Info_Ohos :: struct {
	sType:  vk.StructureType,
	pNext:  rawptr,
	flags:  vk.Flags,
	window: rawptr, // An `OHNativeWindow*`.
}

@(private = "file")
Proc_Create_Surface_Ohos :: #type proc "system" (
	instance: vk.Instance,
	info: ^Surface_Create_Info_Ohos,
	allocator: ^vk.AllocationCallbacks,
	surface: ^vk.SurfaceKHR,
) -> vk.Result
