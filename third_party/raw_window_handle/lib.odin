// Package mln_third_party_raw_window_handle has the platform handles of windows
// and displays, as the raw-window-handle crate 0.6.2 (MIT, Apache-2.0 or Zlib
// license) declares them: the common ground between a library that opens windows
// and one that draws into them. It creates and manages no window.
//
// - `Raw_Window_Handle` and `Raw_Display_Handle`: a variant per windowing
//   system, each of them on every target. Some windowing systems have a separate
//   connection to a display server; for the others the display's variant is
//   empty.
// - `Window_Handle` and `Display_Handle`: raw handles that are known to be valid.
// - `Has_Window_Handle` and `Has_Display_Handle`: the interfaces that hand them
//   out.
//
// A `*_debug_format` proc writes a handle as raw-window-handle's debug output
// does, as in `AppKit(AppKitWindowHandle { ns_view: 0x7f8a12345670 })`.
package mln_third_party_raw_window_handle

import "core:strings"

// A window handle for a particular windowing system.
//
// Each variant contains a struct with fields specific to that windowing system
// (e.g. `Win32_Window_Handle` will include a HWND, `Wayland_Window_Handle` uses wl_surface,
// etc.)
//
// HWND: https://learn.microsoft.com/en-us/windows/win32/winmsg/about-windows#window-handle
// wl_surface: https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_surface
//
// Every variant exists on every target. The notes on a variant say where to
// expect it, but an implementation may return an unexpected one: an
// `Xlib_Window_Handle` on macOS, say, with XQuartz.
Raw_Window_Handle :: union #no_nil {
	// A raw window handle for UIKit (Apple's non-macOS windowing library).
	//
	// This variant is likely to be used on iOS, tvOS, (in theory) watchOS, and
	// Mac Catalyst (which can use UIKit or AppKit), as these are the targets
	// that (currently) support UIKit.
	Ui_Kit_Window_Handle,
	// A raw window handle for AppKit.
	//
	// This variant is likely to be used on macOS, and may be on Mac Catalyst
	// (which can use UIKit or AppKit).
	App_Kit_Window_Handle,
	// A raw window handle for the Redox operating system.
	//
	// This variant is used by the Orbital Windowing System in the Redox
	// operating system.
	Orbital_Window_Handle,
	// A raw window handle for the OpenHarmony OS NDK
	//
	// This variant is used on OpenHarmony OS.
	Ohos_Ndk_Window_Handle,
	// A raw window handle for Xlib.
	//
	// This variant is likely to show up anywhere someone manages to get X11
	// working that Xlib can be built for, which is to say, most (but not all)
	// Unix systems.
	Xlib_Window_Handle,
	// A raw window handle for Xcb.
	//
	// This variant is likely to show up anywhere someone manages to get X11
	// working that XCB can be built for, which is to say, most (but not all)
	// Unix systems.
	Xcb_Window_Handle,
	// A raw window handle for Wayland.
	//
	// This variant should be expected anywhere Wayland works, which is
	// currently some subset of unix systems.
	Wayland_Window_Handle,
	// A raw window handle for the Linux Kernel Mode Set/Direct Rendering Manager
	//
	// This variant is used on Linux when neither X nor Wayland are available
	Drm_Window_Handle,
	// A raw window handle for the Linux Generic Buffer Manager.
	//
	// This variant is present regardless of windowing backend and likely to be used with
	// EGL_MESA_platform_gbm or EGL_KHR_platform_gbm.
	Gbm_Window_Handle,
	// A raw window handle for Win32.
	//
	// This variant is used on Windows systems.
	Win32_Window_Handle,
	// A raw window handle for WinRT.
	//
	// This variant is used on Windows systems.
	Win_Rt_Window_Handle,
	// A raw window handle for the Web.
	//
	// This variant is used on Wasm or asm.js targets when targeting the Web/HTML5.
	Web_Window_Handle,
	// A raw window handle for a Web canvas registered via `wasm-bindgen`.
	//
	// This variant is used on Wasm or asm.js targets when targeting the Web/HTML5.
	//
	// `wasm-bindgen`: https://crates.io/crates/wasm-bindgen
	Web_Canvas_Window_Handle,
	// A raw window handle for a Web offscreen canvas registered via `wasm-bindgen`.
	//
	// This variant is used on Wasm or asm.js targets when targeting the Web/HTML5.
	//
	// `wasm-bindgen`: https://crates.io/crates/wasm-bindgen
	Web_Offscreen_Canvas_Window_Handle,
	// A raw window handle for Android NDK.
	//
	// This variant is used on Android targets.
	Android_Ndk_Window_Handle,
	// A raw window handle for Haiku.
	//
	// This variant is used on HaikuOS.
	Haiku_Window_Handle,
}

// A display server handle for a particular windowing system.
//
// The display usually represents a connection to some display server, but it is not necessarily
// tied to a particular window. Some APIs can use the display handle without ever creating a window
// handle (e.g. offscreen rendering, headless event handling).
//
// Each variant contains a struct with fields specific to that windowing system
// (e.g. `Xlib_Display_Handle` contains a Display connection to an X Server,
// `Wayland_Display_Handle` uses wl_display to connect to a compositor). Not all windowing
// systems have a separate display handle (or they haven't been implemented yet) and their variants
// contain empty structs.
//
// Display: https://www.x.org/releases/current/doc/libX11/libX11/libX11.html#Display_Functions
// wl_display: https://wayland.freedesktop.org/docs/html/apb.html#Client-classwl__display
//
// Every variant exists on every target. The notes on a variant say where to
// expect it, but an implementation may return an unexpected one: an
// `Xlib_Display_Handle` on macOS, say, with XQuartz.
Raw_Display_Handle :: union #no_nil {
	// A raw display handle for UIKit (Apple's non-macOS windowing library).
	//
	// This variant is likely to be used on iOS, tvOS, (in theory) watchOS, and
	// Mac Catalyst (which can use UIKit or AppKit), as these are the targets
	// that (currently) support UIKit.
	Ui_Kit_Display_Handle,
	// A raw display handle for AppKit.
	//
	// This variant is likely to be used on macOS, and may be on Mac Catalyst
	// (which can use UIKit or AppKit).
	App_Kit_Display_Handle,
	// A raw display handle for the Redox operating system.
	//
	// This variant is used by the Orbital Windowing System in the Redox
	// operating system.
	Orbital_Display_Handle,
	// A raw display handle for OpenHarmony OS NDK
	//
	// This variant is used on OpenHarmony OS.
	Ohos_Display_Handle,
	// A raw display handle for Xlib.
	//
	// This variant is likely to show up anywhere someone manages to get X11
	// working that Xlib can be built for, which is to say, most (but not all)
	// Unix systems.
	Xlib_Display_Handle,
	// A raw display handle for Xcb.
	//
	// This variant is likely to show up anywhere someone manages to get X11
	// working that XCB can be built for, which is to say, most (but not all)
	// Unix systems.
	Xcb_Display_Handle,
	// A raw display handle for Wayland.
	//
	// This variant should be expected anywhere Wayland works, which is
	// currently some subset of unix systems.
	Wayland_Display_Handle,
	// A raw display handle for the Linux Kernel Mode Set/Direct Rendering Manager
	//
	// This variant is used on Linux when neither X nor Wayland are available
	Drm_Display_Handle,
	// A raw display handle for the Linux Generic Buffer Manager.
	//
	// This variant is present regardless of windowing backend and likely to be used with
	// EGL_MESA_platform_gbm or EGL_KHR_platform_gbm.
	Gbm_Display_Handle,
	// A raw display handle for Win32.
	//
	// This variant is used on Windows systems.
	Windows_Display_Handle,
	// A raw display handle for the Web.
	//
	// This variant is used on Wasm or asm.js targets when targeting the Web/HTML5.
	Web_Display_Handle,
	// A raw display handle for Android NDK.
	//
	// This variant is used on Android targets.
	Android_Display_Handle,
	// A raw display handle for Haiku.
	//
	// This variant is used on HaikuOS.
	Haiku_Display_Handle,
}

// An error that can occur while fetching a display or window handle. `.None` is success.
// derive(Debug)
Handle_Error :: enum {
	None,
	// The underlying handle cannot be represented using the types in this package.
	//
	// This may be returned if the underlying window system does not support any of the
	// representative C window handles in this package: a library that speaks X11 without
	// Xlib or XCB, or a system that has no variant, like some game consoles.
	//
	// In the event that this error is returned, you should try to use the underlying window
	// system's native API to get the handle you need.
	Not_Supported,
	// The underlying handle is not available.
	//
	// In some cases the underlying window handle may become temporarily unusable. For example, on
	// Android, the native window pointer can arbitrarily be replaced or removed by the system. In
	// this case, returning a window handle would be disingenuous, as it would not be usable. A
	// similar situation can occur on Wayland for the layer shell windows.
	//
	// In the event that this error is returned, you should wait until the handle becomes available
	// again.
	Unavailable,
}

// Writes what went wrong; nothing for `.None`.
handle_error_format :: proc(b: ^strings.Builder, err: Handle_Error) {
	switch err {
	case .None:
	case .Not_Supported:
		strings.write_string(b, "the underlying handle cannot be represented using the types in this crate")
	case .Unavailable:
		strings.write_string(b, "the underlying handle is not available")
	}
}

// Writes the variant's name around its struct's text, as
// `AppKit(AppKitWindowHandle { ns_view: 0x7f8a12345670 })`.
raw_window_handle_debug_format :: proc(b: ^strings.Builder, h: ^Raw_Window_Handle) {
	switch v in h^ {
	case Ui_Kit_Window_Handle:
		strings.write_string(b, "UiKit(")
		ui_kit_window_handle_debug_format(b, v)
	case App_Kit_Window_Handle:
		strings.write_string(b, "AppKit(")
		app_kit_window_handle_debug_format(b, v)
	case Orbital_Window_Handle:
		strings.write_string(b, "Orbital(")
		orbital_window_handle_debug_format(b, v)
	case Ohos_Ndk_Window_Handle:
		strings.write_string(b, "OhosNdk(")
		ohos_ndk_window_handle_debug_format(b, v)
	case Xlib_Window_Handle:
		strings.write_string(b, "Xlib(")
		xlib_window_handle_debug_format(b, v)
	case Xcb_Window_Handle:
		strings.write_string(b, "Xcb(")
		xcb_window_handle_debug_format(b, v)
	case Wayland_Window_Handle:
		strings.write_string(b, "Wayland(")
		wayland_window_handle_debug_format(b, v)
	case Drm_Window_Handle:
		strings.write_string(b, "Drm(")
		drm_window_handle_debug_format(b, v)
	case Gbm_Window_Handle:
		strings.write_string(b, "Gbm(")
		gbm_window_handle_debug_format(b, v)
	case Win32_Window_Handle:
		strings.write_string(b, "Win32(")
		win32_window_handle_debug_format(b, v)
	case Win_Rt_Window_Handle:
		strings.write_string(b, "WinRt(")
		win_rt_window_handle_debug_format(b, v)
	case Web_Window_Handle:
		strings.write_string(b, "Web(")
		web_window_handle_debug_format(b, v)
	case Web_Canvas_Window_Handle:
		strings.write_string(b, "WebCanvas(")
		web_canvas_window_handle_debug_format(b, v)
	case Web_Offscreen_Canvas_Window_Handle:
		strings.write_string(b, "WebOffscreenCanvas(")
		web_offscreen_canvas_window_handle_debug_format(b, v)
	case Android_Ndk_Window_Handle:
		strings.write_string(b, "AndroidNdk(")
		android_ndk_window_handle_debug_format(b, v)
	case Haiku_Window_Handle:
		strings.write_string(b, "Haiku(")
		haiku_window_handle_debug_format(b, v)
	}
	strings.write_byte(b, ')')
}

// Writes the variant's name around its struct's text, as
// `Xlib(XlibDisplayHandle { display: Some(0x1000), screen: 0 })`.
raw_display_handle_debug_format :: proc(b: ^strings.Builder, h: ^Raw_Display_Handle) {
	switch v in h^ {
	case Ui_Kit_Display_Handle:
		strings.write_string(b, "UiKit(")
		ui_kit_display_handle_debug_format(b, v)
	case App_Kit_Display_Handle:
		strings.write_string(b, "AppKit(")
		app_kit_display_handle_debug_format(b, v)
	case Orbital_Display_Handle:
		strings.write_string(b, "Orbital(")
		orbital_display_handle_debug_format(b, v)
	case Ohos_Display_Handle:
		strings.write_string(b, "Ohos(")
		ohos_display_handle_debug_format(b, v)
	case Xlib_Display_Handle:
		strings.write_string(b, "Xlib(")
		xlib_display_handle_debug_format(b, v)
	case Xcb_Display_Handle:
		strings.write_string(b, "Xcb(")
		xcb_display_handle_debug_format(b, v)
	case Wayland_Display_Handle:
		strings.write_string(b, "Wayland(")
		wayland_display_handle_debug_format(b, v)
	case Drm_Display_Handle:
		strings.write_string(b, "Drm(")
		drm_display_handle_debug_format(b, v)
	case Gbm_Display_Handle:
		strings.write_string(b, "Gbm(")
		gbm_display_handle_debug_format(b, v)
	case Windows_Display_Handle:
		strings.write_string(b, "Windows(")
		windows_display_handle_debug_format(b, v)
	case Web_Display_Handle:
		strings.write_string(b, "Web(")
		web_display_handle_debug_format(b, v)
	case Android_Display_Handle:
		strings.write_string(b, "Android(")
		android_display_handle_debug_format(b, v)
	case Haiku_Display_Handle:
		strings.write_string(b, "Haiku(")
		haiku_display_handle_debug_format(b, v)
	}
	strings.write_byte(b, ')')
}

// Writes the address as `0x` and lowercase hex digits.
@(private)
write_debug_pointer :: proc(b: ^strings.Builder, p: rawptr) {
	strings.write_string(b, "0x")
	strings.write_u64(b, u64(uintptr(p)), 16)
}

// Writes `Some(<address>)`, or `None` for nil.
@(private)
write_debug_maybe_pointer :: proc(b: ^strings.Builder, p: rawptr) {
	if p == nil {
		strings.write_string(b, "None")
		return
	}
	strings.write_string(b, "Some(")
	write_debug_pointer(b, p)
	strings.write_byte(b, ')')
}

// Writes `Some(<v>)`, or `None` for 0.
@(private)
write_debug_maybe_nonzero :: proc(b: ^strings.Builder, v: i64) {
	if v == 0 {
		strings.write_string(b, "None")
		return
	}
	strings.write_string(b, "Some(")
	strings.write_i64(b, v)
	strings.write_byte(b, ')')
}
