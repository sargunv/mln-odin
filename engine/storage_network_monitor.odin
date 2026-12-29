package mln_engine

import "mln:support"

// Platform-specific OS network reachability monitors.
//
// Each target watches the operating system's network path, routing table, or
// connectivity callbacks and reports `Status.Online` or `Status.Offline` to
// `Network_Controller`. A platform without a monitor here counts as online.

// A running OS network reachability monitor.
//
// Destroying it stops monitoring and waits for any in-flight OS callback to
// return, so no callback executes afterwards.
//
// The implementation embeds this interface and finds itself with
// `container_of`. Crosses threads.
@(private)
Platform_Monitor :: struct {
	vtable: ^Platform_Monitor_VTable,
}

@(private)
Platform_Monitor_VTable :: struct {
	// Whether it still watches the OS. A monitor that starts on a worker
	// thread dies when that thread ends early, such as when it fails to
	// register for notifications. nil: it always does.
	is_alive: proc(monitor: ^Platform_Monitor) -> bool,
	// Stops monitoring, then frees the implementation.
	destroy:  proc(monitor: ^Platform_Monitor),
}

// Whether `monitor` still watches the OS (`Platform_Monitor_VTable.is_alive`,
// true when the slot is nil).
@(private)
platform_monitor_is_alive :: proc(monitor: ^Platform_Monitor) -> bool {
	return monitor.vtable.is_alive == nil || monitor.vtable.is_alive(monitor)
}

// Stops `monitor` and frees it. Nil is allowed.
@(private)
platform_monitor_destroy :: proc(monitor: ^Platform_Monitor) {
	if monitor != nil {
		monitor.vtable.destroy(monitor)
	}
}

// Called by a platform monitor whenever reachability is observed or changes.
//
// `path_changed` is `true` when the underlying route or interface changed even
// if the device remained online (for example, switching between Wi-Fi and
// cellular), allowing failed connection requests to retry immediately.
//
// Crosses threads.
@(private)
Monitor_Callback :: ^support.Arc_Closure(proc(env: rawptr, status: Status, path_changed: bool))
