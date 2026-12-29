package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"
import "core:time"

import "mln:support"
import "mln:sys/iphlpapi"
import "mln:sys/platform"

// Windows network reachability through IP Helper.
//
// `NotifyRouteChange2` and `NotifyIpInterfaceChange` need no COM apartment, no
// message pump and none of the probes with which Windows checks for the internet.
// A worker thread registers for them, probes the initial state, and cancels them
// when it stops. Their callbacks only signal it, and it waits out bursts and reads
// the interfaces and routes itself, outside IP Helper's lock.

@(private = "file")
DEBOUNCE :: 50 * time.Millisecond

// The monitor and its worker. Crosses threads.
@(private = "file")
Windows_Monitor :: struct {
	platform_monitor: Platform_Monitor,
	callback:         Monitor_Callback, // Strong.
	worker:           Join_Handle(struct {}), // Owned.
	finished:         bool, // atomic. The worker has ended.
	mutex:            sync.Mutex,
	wake:             sync.Cond, // Signalled when `dirty` or `stop` is set.
	dirty:            bool, // guarded by mutex. Something changed.
	stop:             bool, // guarded by mutex
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
windows_monitor_vtable := Platform_Monitor_VTable {
	is_alive = windows_monitor_is_alive,
	destroy  = windows_monitor_destroy,
}

@(private = "file")
windows_monitor_is_alive :: proc(monitor: ^Platform_Monitor) -> bool {
	self := container_of(monitor, Windows_Monitor, "platform_monitor")
	return !sync.atomic_load_explicit(&self.finished, .Acquire)
}

// Stops the worker, waits for it and frees the monitor.
@(private = "file")
windows_monitor_destroy :: proc(monitor: ^Platform_Monitor) {
	self := container_of(monitor, Windows_Monitor, "platform_monitor")
	sync.mutex_lock(&self.mutex)
	self.stop = true
	sync.mutex_unlock(&self.mutex)
	sync.cond_signal(&self.wake)
	join_handle_join(self.worker)
	support.arc_release(self.callback)
	free(self, self.allocator)
}

// Logs `message` with the system's text for the Win32 error `code`.
@(private = "file")
warn :: proc(message: string, code: u32) {
	text := strings.builder_make(context.temp_allocator)
	support.write_rust_os_error(&text, i32(code))
	support.log_event(.Warn, LOG_TARGET_GENERAL, message, {"error", strings.to_string(text)})
}

// Starts a monitor of the routes and interfaces, or logs why it can't and returns
// nil, and the caller then assumes `Status.Online`. Starting and stopping it never
// waits for IP Helper. Takes ownership of `callback` on every path. The monitor is
// from `allocator`; free it with `platform_monitor_destroy`.
@(private)
network_monitor_start :: proc(callback: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor {
	self := new(Windows_Monitor, allocator)
	self^ = {
		platform_monitor = {vtable = &windows_monitor_vtable},
		callback = callback,
		allocator = allocator,
	}
	worker, err := spawn("NetworkMonitor", support.job_make(self, proc(self: ^^Windows_Monitor) {
				windows_monitor_run(self^)
				sync.atomic_store_explicit(&self^.finished, true, .Release)
			}, allocator = allocator), allocator)
	if err != platform.NO_ERROR {
		warn("Could not spawn Windows network monitor thread", u32(err))
		support.arc_release(callback)
		free(self, allocator)
		return nil
	}
	self.worker = worker
	return &self.platform_monitor
}

// Tells the worker that something changed.
@(private = "file")
on_change :: proc "system" (caller_context: rawptr, row: rawptr, notification_type: i32) {
	self := (^Windows_Monitor)(caller_context)
	context = support.thread_context(self.allocator)
	sync.mutex_lock(&self.mutex)
	self.dirty = true
	sync.mutex_unlock(&self.mutex)
	sync.cond_signal(&self.wake)
}

// Registers for route and interface changes, reports the initial state, and
// reports each burst of changes until the monitor is destroyed, then cancels the
// registrations.
@(private = "file")
windows_monitor_run :: proc(self: ^Windows_Monitor) {
	api, problem := iphlpapi.load()
	if api == nil {
		support.log_event(
			.Warn,
			LOG_TARGET_GENERAL,
			"The network monitor needs IP Helper, which can't be used",
			{"error", problem},
		)
		return
	}
	// Cancelling one waits for the callback that runs, so that none outlives this.
	routes, interfaces: win32.HANDLE
	if err := api.NotifyRouteChange2(iphlpapi.AF_UNSPEC, on_change, self, false, &routes); err != iphlpapi.NO_ERROR {
		warn("NotifyRouteChange2 failed", err)
		return
	}
	defer api.CancelMibChangeNotify2(routes)
	if err := api.NotifyIpInterfaceChange(iphlpapi.AF_UNSPEC, on_change, self, false, &interfaces);
	   err != iphlpapi.NO_ERROR {
		warn("NotifyIpInterfaceChange failed", err)
		return
	}
	defer api.CancelMibChangeNotify2(interfaces)

	// Wine reports the initial state here even where it stubs the notifications.
	windows_monitor_report(self, api, false)
	for windows_monitor_wait(self) {
		windows_monitor_report(self, api, true)
	}
}

// Waits for a change, and then for the rest of its burst. False once the monitor
// is destroyed.
@(private = "file", require_results)
windows_monitor_wait :: proc(self: ^Windows_Monitor) -> bool {
	sync.guard(&self.mutex)
	for !self.dirty && !self.stop {
		sync.cond_wait(&self.wake, &self.mutex)
	}
	self.dirty = false
	if !self.stop {
		sync.cond_wait_with_timeout(&self.wake, &self.mutex, DEBOUNCE)
		self.dirty = false
	}
	return !self.stop
}

// Tells the callback whether there is a default route now, if the system says.
@(private = "file")
windows_monitor_report :: proc(self: ^Windows_Monitor, api: ^iphlpapi.Api, path_changed: bool) {
	if online, known := has_default_route(api); known {
		self.callback.closure.call(
			self.callback.closure.env,
			Status.Online if online else Status.Offline,
			path_changed,
		)
	}
	free_all(context.temp_allocator)
}

// Whether the system has a default route on an active interface. `known` is false
// when it doesn't say.
@(private = "file", require_results)
has_default_route :: proc(api: ^iphlpapi.Api) -> (found: bool, known: bool) {
	interfaces: ^iphlpapi.If_Table
	if api.GetIfTable2(&interfaces) != iphlpapi.NO_ERROR || interfaces == nil {
		return
	}
	defer api.FreeMibTable(interfaces)
	routes: ^iphlpapi.Ip_Forward_Table
	if api.GetIpForwardTable2(iphlpapi.AF_UNSPEC, &routes) != iphlpapi.NO_ERROR || routes == nil {
		return
	}
	defer api.FreeMibTable(routes)
	return routes_have_default(
			([^]iphlpapi.Ip_Forward_Row)(&routes.Table)[:routes.NumEntries],
			([^]iphlpapi.If_Row)(&interfaces.Table)[:interfaces.NumEntries],
		),
		true
}

// Whether one of `routes` is a default route (`0.0.0.0/0`, `::/0`, or a `/1`
// split-default VPN route) out of an operational interface that isn't a loopback.
@(private, require_results)
routes_have_default :: proc(routes: []iphlpapi.Ip_Forward_Row, interfaces: []iphlpapi.If_Row) -> bool {
	active := make([dynamic]iphlpapi.Net_Luid, context.temp_allocator)
	for &interface in interfaces {
		if interface.OperStatus == .Up && interface.Type != iphlpapi.IF_TYPE_SOFTWARE_LOOPBACK {
			append(&active, interface.InterfaceLuid)
		}
	}
	for &route in routes {
		if route.DestinationPrefix.PrefixLength <= 1 && slice.contains(active[:], route.InterfaceLuid) {
			return true
		}
	}
	return false
}
