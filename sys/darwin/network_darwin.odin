package mln_sys_darwin

// Network.framework's `nw_path_monitor`, which reports when the device goes on
// or offline.

import CF "core:sys/darwin/CoreFoundation"

foreign import network "system:Network.framework"

nw_object :: struct {}
// A path monitor; released with `nw_release`.
nw_path_monitor_t :: ^nw_object
// A network path, borrowed for the duration of an update handler.
nw_path_t :: ^nw_object

// `nw_path_status_t`. `.unsatisfied` is offline; `.satisfied` and
// `.satisfiable` (connects on demand) are online.
nw_path_status_t :: enum i32 {
	invalid     = 0,
	satisfied   = 1,
	unsatisfied = 2,
	satisfiable = 3,
}

// Called on the monitor's queue with each path, first with the current one.
// Make one with `intrinsics.objc_block`; the monitor copies it.
nw_path_monitor_update_handler_t :: ^Objc_Block(proc "c" (path: nw_path_t))
// Called on the monitor's queue once `nw_path_monitor_cancel` has stopped
// the monitor, after its last update.
nw_path_monitor_cancel_handler_t :: ^Objc_Block(proc "c" ())

@(default_calling_convention = "c")
foreign network {
	// A monitor of every interface type, or nil. The caller releases it with
	// `nw_release`.
	nw_path_monitor_create :: proc() -> nw_path_monitor_t ---
	nw_path_monitor_set_queue :: proc(monitor: nw_path_monitor_t, queue: CF.dispatch_queue_t) ---
	nw_path_monitor_set_update_handler :: proc(monitor: nw_path_monitor_t, update_handler: nw_path_monitor_update_handler_t) ---
	nw_path_monitor_set_cancel_handler :: proc(monitor: nw_path_monitor_t, cancel_handler: nw_path_monitor_cancel_handler_t) ---
	nw_path_monitor_start :: proc(monitor: nw_path_monitor_t) ---
	nw_path_monitor_cancel :: proc(monitor: nw_path_monitor_t) ---
	nw_path_get_status :: proc(path: nw_path_t) -> nw_path_status_t ---
	nw_release :: proc(obj: rawptr) ---
}
