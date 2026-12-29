package mln_engine

import "base:runtime"

import "mln:support"

// The browser's network reachability: `navigator.onLine`, and the `online` and
// `offline` events of the page or the worker.

foreign import mln_web_network "mln_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_web_network {
	// Calls `mln_js_network_changed` with `monitor` for each of the events until
	// `network_unwatch`. False where the global object has no events.
	network_watch :: proc(monitor: ^Web_Monitor) -> b32 ---
	network_unwatch :: proc(monitor: ^Web_Monitor) ---
	// `navigator.onLine`; true where the browser doesn't say.
	network_is_online :: proc() -> b32 ---
}

@(private = "file")
Web_Monitor :: struct {
	platform_monitor: Platform_Monitor,
	callback:         Monitor_Callback, // Strong.
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
web_monitor_vtable := Platform_Monitor_VTable {
	destroy = web_monitor_destroy,
}

@(private = "file")
web_monitor_destroy :: proc(monitor: ^Platform_Monitor) {
	self := container_of(monitor, Web_Monitor, "platform_monitor")
	network_unwatch(self)
	support.arc_release(self.callback)
	free(self, self.allocator)
}

// Starts a monitor, which reports the status now, or returns nil where there are
// no events to follow, and the caller then assumes `Status.Online`. Takes
// ownership of `callback` on every path. The monitor is from `allocator`; free it
// with `platform_monitor_destroy`.
@(private)
network_monitor_start :: proc(callback: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor {
	self := new(Web_Monitor, allocator)
	self^ = {
		platform_monitor = {vtable = &web_monitor_vtable},
		callback = callback,
		allocator = allocator,
	}
	if !network_watch(self) {
		platform_monitor_destroy(&self.platform_monitor)
		return nil
	}
	callback.closure.call(callback.closure.env, .Online if network_is_online() else .Offline, false)
	return &self.platform_monitor
}

// The browser went on or off line.
@(export, private = "file")
mln_js_network_changed :: proc "c" (self: ^Web_Monitor, online: b32) {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	self.callback.closure.call(self.callback.closure.env, .Online if online else .Offline, true)
}
