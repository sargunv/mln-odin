package mln_third_party_raw_window_handle

import "core:c"
import "core:strings"

// Raw display handle for Xlib.
Xlib_Display_Handle :: struct {
	// A pointer to an Xlib `Display`.
	//
	// It is strongly recommended to set this value, however it may be nil
	// to request the default display when using EGL.
	display: rawptr, // Borrowed: valid while the host keeps the display; nil if there is none.

	// An X11 screen to use with this display handle.
	//
	// Note, that X11 could have multiple screens, however
	// graphics APIs could work only with one screen at the time,
	// given that multiple screens usually reside on different GPUs.
	screen:  c.int,
}

xlib_display_handle_debug_format :: proc(b: ^strings.Builder, h: Xlib_Display_Handle) {
	strings.write_string(b, "XlibDisplayHandle { display: ")
	write_debug_maybe_pointer(b, h.display)
	strings.write_string(b, ", screen: ")
	strings.write_i64(b, i64(h.screen))
	strings.write_string(b, " }")
}

// Raw window handle for Xlib.
Xlib_Window_Handle :: struct {
	// An Xlib `Window`.
	window:    c.ulong,
	// An Xlib visual ID, or 0 if unknown.
	visual_id: c.ulong,
}

xlib_window_handle_debug_format :: proc(b: ^strings.Builder, h: Xlib_Window_Handle) {
	strings.write_string(b, "XlibWindowHandle { window: ")
	strings.write_u64(b, u64(h.window))
	strings.write_string(b, ", visual_id: ")
	strings.write_u64(b, u64(h.visual_id))
	strings.write_string(b, " }")
}

// Raw display handle for Xcb.
Xcb_Display_Handle :: struct {
	// A pointer to an X server `xcb_connection_t`.
	//
	// It is strongly recommended to set this value, however it may be nil
	// to request the default display when using EGL.
	connection: rawptr, // Borrowed: valid while the host keeps the connection; nil if there is none.

	// An X11 screen to use with this display handle.
	//
	// Note, that X11 could have multiple screens, however
	// graphics APIs could work only with one screen at the time,
	// given that multiple screens usually reside on different GPUs.
	screen:     c.int,
}

xcb_display_handle_debug_format :: proc(b: ^strings.Builder, h: Xcb_Display_Handle) {
	strings.write_string(b, "XcbDisplayHandle { connection: ")
	write_debug_maybe_pointer(b, h.connection)
	strings.write_string(b, ", screen: ")
	strings.write_i64(b, i64(h.screen))
	strings.write_string(b, " }")
}

// Raw window handle for Xcb.
Xcb_Window_Handle :: struct {
	// An X11 `xcb_window_t`. Never 0.
	window:    u32, // Based on xproto.h
	// An X11 `xcb_visualid_t`, or 0 if unknown.
	visual_id: u32,
}

xcb_window_handle_debug_format :: proc(b: ^strings.Builder, h: Xcb_Window_Handle) {
	strings.write_string(b, "XcbWindowHandle { window: ")
	strings.write_u64(b, u64(h.window))
	strings.write_string(b, ", visual_id: ")
	write_debug_maybe_nonzero(b, i64(h.visual_id))
	strings.write_string(b, " }")
}

// Raw display handle for Wayland.
Wayland_Display_Handle :: struct {
	// A pointer to a `wl_display`.
	display: rawptr, // Borrowed: valid while the host keeps the display; never nil.
}

wayland_display_handle_debug_format :: proc(b: ^strings.Builder, h: Wayland_Display_Handle) {
	strings.write_string(b, "WaylandDisplayHandle { display: ")
	write_debug_pointer(b, h.display)
	strings.write_string(b, " }")
}

// Raw window handle for Wayland.
Wayland_Window_Handle :: struct {
	// A pointer to a `wl_surface`.
	surface: rawptr, // Borrowed: valid while the host keeps the window; never nil.
}

wayland_window_handle_debug_format :: proc(b: ^strings.Builder, h: Wayland_Window_Handle) {
	strings.write_string(b, "WaylandWindowHandle { surface: ")
	write_debug_pointer(b, h.surface)
	strings.write_string(b, " }")
}

// Raw display handle for the Linux Kernel Mode Set/Direct Rendering Manager.
Drm_Display_Handle :: struct {
	// The drm file descriptor.
	fd: i32,
}

drm_display_handle_debug_format :: proc(b: ^strings.Builder, h: Drm_Display_Handle) {
	strings.write_string(b, "DrmDisplayHandle { fd: ")
	strings.write_i64(b, i64(h.fd))
	strings.write_string(b, " }")
}

// Raw window handle for the Linux Kernel Mode Set/Direct Rendering Manager.
Drm_Window_Handle :: struct {
	// The primary drm plane handle.
	plane: u32,
}

drm_window_handle_debug_format :: proc(b: ^strings.Builder, h: Drm_Window_Handle) {
	strings.write_string(b, "DrmWindowHandle { plane: ")
	strings.write_u64(b, u64(h.plane))
	strings.write_string(b, " }")
}

// Raw display handle for the Linux Generic Buffer Manager.
Gbm_Display_Handle :: struct {
	// The gbm device.
	gbm_device: rawptr, // Borrowed: valid while the host keeps the device; never nil.
}

gbm_display_handle_debug_format :: proc(b: ^strings.Builder, h: Gbm_Display_Handle) {
	strings.write_string(b, "GbmDisplayHandle { gbm_device: ")
	write_debug_pointer(b, h.gbm_device)
	strings.write_string(b, " }")
}

// Raw window handle for the Linux Generic Buffer Manager.
Gbm_Window_Handle :: struct {
	// The gbm surface.
	gbm_surface: rawptr, // Borrowed: valid while the host keeps the surface; never nil.
}

gbm_window_handle_debug_format :: proc(b: ^strings.Builder, h: Gbm_Window_Handle) {
	strings.write_string(b, "GbmWindowHandle { gbm_surface: ")
	write_debug_pointer(b, h.gbm_surface)
	strings.write_string(b, " }")
}
