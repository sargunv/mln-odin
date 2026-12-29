#+build !darwin
#+build !linux
#+build !windows
package mln_examples_desktop

// The window where the app has none. No event loop opens, so nothing makes a
// window, a proxy or an active event loop: their procs answer as those of a
// closed window.

import "base:runtime"

import mln_gfx "mln:gfx"
import "mln:support"
import raw_window_handle "mln:third_party/raw_window_handle"

@(private)
Event_Loop :: struct {}

@(private, require_results)
event_loop_make :: proc() -> (event_loop: Event_Loop, err: Maybe(string)) {
	return {}, "this platform has no window"
}

@(private)
event_loop_destroy :: proc(self: ^Event_Loop) {}

@(private, require_results)
event_loop_create_proxy :: proc(self: ^Event_Loop) -> Event_Loop_Proxy {
	return {}
}

@(private)
event_loop_run_app :: proc(self: ^Event_Loop, app: ^Host) -> Maybe(string) {
	return "this platform has no window"
}

@(private)
Active_Event_Loop :: struct {}

@(private, require_results)
active_event_loop_create_window :: proc(
	self: ^Active_Event_Loop,
	attributes: Window_Attributes,
) -> (
	window: ^Window,
	err: Maybe(string),
) {
	return nil, "this platform has no window"
}

@(private)
active_event_loop_exit :: proc(self: ^Active_Event_Loop) {}

@(private)
Event_Loop_Proxy :: struct {}

@(private, require_results)
event_loop_proxy_clone :: proc(self: ^Event_Loop_Proxy) -> Event_Loop_Proxy {
	return self^
}

@(private)
event_loop_proxy_destroy :: proc(self: ^Event_Loop_Proxy) {}

@(private)
event_loop_proxy_send_event :: proc(self: ^Event_Loop_Proxy, event: User_Event) -> (ok: bool) {
	owned := event
	user_event_destroy(&owned)
	return false
}

@(private)
Window :: struct {
	using arc: support.Arc,
}

@(private)
window_destroy :: proc(self: ^Window) {}

@(private, require_results)
window_window_handle :: proc(
	self: ^Window,
) -> (
	handle: raw_window_handle.Raw_Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	return {}, .Not_Supported
}

// Nil: there is no window.
@(private, require_results)
window_gfx_window :: proc(self: ^Window) -> ^mln_gfx.Window {
	return nil
}

@(private, require_results)
window_scale_factor :: proc(self: ^Window) -> f64 {
	return 1.0
}

@(private, require_results)
window_inner_size :: proc(self: ^Window) -> Physical_Size {
	return {}
}

@(private)
window_request_inner_size :: proc(self: ^Window, size: Logical_Size(f64)) -> (applied: Physical_Size, ok: bool) {
	return {}, false
}

@(private)
window_set_title :: proc(self: ^Window, title: string) {}

@(private, require_results)
window_has_focus :: proc(self: ^Window) -> bool {
	return false
}

@(private)
window_set_cursor :: proc(self: ^Window, icon: Cursor_Icon) {}

@(private, require_results)
window_refresh_rate_millihertz :: proc(self: ^Window) -> (rate: u32, ok: bool) {
	return 0, false
}

// Nothing to play.
@(private)
perform_notch :: proc() {}

@(private, require_results)
clipboard_text :: proc(allocator: runtime.Allocator) -> (contents: string, ok: bool) {
	return "", false
}

@(private)
clipboard_set_text :: proc(text: string) {}

@(private)
open_url_in_browser :: proc(url: string) {}
