package mln_gfx

import "mln:support"
import raw_window_handle "mln:third_party/raw_window_handle"

// The windows that window targets present to.

// A native window, by its handle and its display's: what a backend makes
// the surface that a window target presents to with. The handles must stay
// valid while a target uses them.
//
// An implementation embeds this interface and finds itself with
// `container_of`. Callers pass the `^Window` as the handles' interface
// pointer (`^raw_window_handle.Has_Window_Handle`,
// `^raw_window_handle.Has_Display_Handle`), and implementations cast it
// back. Crosses threads.
Window :: struct {
	owner:  ^support.Arc, // the implementation's header; nil for a window that isn't counted
	vtable: ^Window_VTable,
}

// The procs that give a window's handle and its display's.
Window_VTable :: struct {
	using has_window_handle:  raw_window_handle.Has_Window_Handle_VTable,
	using has_display_handle: raw_window_handle.Has_Display_Handle_VTable,
}

// Adds a strong reference and returns `w`. Nil is allowed.
window_retain :: proc(w: ^Window) -> ^Window {
	return support.arc_clone(w)
}

// Releases one strong reference. Nil is allowed.
window_release :: proc(w: ^Window) {
	if w == nil {
		return
	}
	support.arc_release(w.owner)
}

// `window` with its Win32 module instance (`GWLP_HINSTANCE`) filled in when
// it hands out a Win32 handle without one: Vulkan's Win32 surface requires
// `hinstance` even though `raw_window_handle` leaves it optional.
//
// Takes ownership of `window` (a strong reference) and returns a strong
// reference, whose memory is from `allocator`. Only Windows needs it: elsewhere
// it returns `window` itself.
@(require_results)
with_win32_hinstance :: proc(window: ^Window, allocator := context.allocator) -> ^Window {
	return win32_with_hinstance(window, allocator)
}

// Whether `window` has an area to present to, as far as its window system
// says: a Win32 window doesn't while it is minimized or its client area is
// empty. Other window systems give a client no such state, so their windows
// always have one, and the extent of a window's surface, where the graphics
// API reports it, says the rest.
@(require_results)
has_area :: proc(window: ^Window) -> bool {
	// An error counts as a window that has an area.
	borrowed, err := window.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(window))
	if handle, is_win32 := borrowed.raw.(raw_window_handle.Win32_Window_Handle); err == .None && is_win32 {
		return win32_has_area(handle)
	}
	return true
}
