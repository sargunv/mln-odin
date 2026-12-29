package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import CF "core:sys/darwin/CoreFoundation"
import "mln:support"
import "mln:sys/darwin"

// Apple (`macOS`, `iOS`, `tvOS`, `visionOS`) network reachability via
// `Network.framework`'s `nw_path_monitor`.

// `nw_path_status_unsatisfied` from `<Network/path.h>`.
//
// `nw_path_status_satisfied` (1) and `nw_path_status_satisfiable` (3) both map
// to `Status.Online`: a satisfiable path can connect on demand (for example,
// cellular or VPN-on-demand) once a request is issued.
@(private = "file")
NW_PATH_STATUS_UNSATISFIED :: darwin.nw_path_status_t.unsatisfied

@(private = "file")
QUEUE_LABEL :: cstring("org.maplibre.mln-rs.network-monitor")

@(private = "file")
drain_noop :: proc "c" (_context: rawptr) {}

// Tells the monitor's destroy that the cancel handler ran. Crosses threads.
@(private = "file")
Cancel_Signal :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	cancelled: bool, // guarded by mutex
	condvar:   sync.Cond,
}

@(private = "file")
cancel_signal_signal :: proc(self: ^Cancel_Signal) {
	{
		sync.mutex_guard(&self.mutex)
		self.cancelled = true
	}
	sync.cond_broadcast(&self.condvar)
}

@(private = "file")
cancel_signal_wait :: proc(self: ^Cancel_Signal) {
	sync.mutex_guard(&self.mutex)
	for !self.cancelled {
		sync.cond_wait(&self.condvar, &self.mutex)
	}
}

// What the update handler's block captures. The block runs on the monitor's
// serial queue. Crosses threads.
@(private = "file")
Update_Block_Env :: struct {
	callback:     Monitor_Callback, // Strong.
	seen_initial: bool, // atomic
	allocator:    runtime.Allocator, // the monitor's; the block's context uses it
}

// `nw_path_monitor_t` and `dispatch_queue_t` are thread-safe Apple OS
// objects, and its destroy cancels and drains the serial queue before
// releasing them. Crosses threads.
@(private = "file")
Apple_Monitor :: struct {
	platform_monitor: Platform_Monitor,
	monitor:          darwin.nw_path_monitor_t, // Strong (+1).
	queue:            CF.dispatch_queue_t, // Strong (+1).
	cancel_signal:    ^Cancel_Signal, // Strong.
	// What the two blocks capture. The monitor copies the blocks, which don't
	// own their captures.
	_update_block:    ^Update_Block_Env, // Owned.
	_cancel_block:    ^Cancel_Signal, // Strong.
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
apple_monitor_vtable := Platform_Monitor_VTable {
	destroy = apple_monitor_destroy,
}

// Cancels the monitor, waits for the cancel handler, drains the queue, releases
// both objects and frees the monitor.
//
// Cancelling triggers the cancel handler after the last update handler has
// finished, and `dispatch_sync_f` drains the serial queue so the cancel
// handler itself has returned before releasing anything. It never runs inside
// an `nw_path_monitor` callback, so the queue is not executing on this thread.
@(private = "file")
apple_monitor_destroy :: proc(monitor: ^Platform_Monitor) {
	self := container_of(monitor, Apple_Monitor, "platform_monitor")
	darwin.nw_path_monitor_cancel(self.monitor)
	cancel_signal_wait(self.cancel_signal)
	CF.dispatch_sync_f(self.queue, nil, drain_noop)
	darwin.nw_release(self.monitor)
	CF.dispatch_release(CF.dispatch_object_t{_dq = self.queue})
	support.arc_release(self.cancel_signal)
	support.arc_release(self._update_block.callback)
	free(self._update_block, self._update_block.allocator)
	support.arc_release(self._cancel_block)
	free(self, self.allocator)
}

// Starts a monitor of every interface type, or logs why it can't and returns
// nil, and the caller then assumes `Status.Online`. Takes ownership of
// `callback` on every path. The monitor is from `allocator`; free it with
// `platform_monitor_destroy`.
@(private)
network_monitor_start :: proc(callback: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor {
	monitor := darwin.nw_path_monitor_create()
	if monitor == nil {
		support.log_event(.Warn, LOG_TARGET_GENERAL, "Could not create nw_path_monitor")
		support.arc_release(callback)
		return nil
	}
	// A nil attribute selects a serial queue.
	queue := CF.dispatch_queue_create(QUEUE_LABEL, nil)
	if queue == nil {
		darwin.nw_release(monitor)
		support.log_event(.Warn, LOG_TARGET_GENERAL, "Could not create network monitor dispatch queue")
		support.arc_release(callback)
		return nil
	}

	cancel_signal := support.arc_create(Cancel_Signal{}, allocator)
	update_env := new(Update_Block_Env, allocator)
	update_env^ = {
		callback  = callback,
		allocator = allocator,
	}
	update_block := intrinsics.objc_block(
	update_env,
	proc "c" (path: darwin.nw_path_t, env: ^Update_Block_Env) {
		context = support.thread_context(env.allocator)
		// The queue's threads are the system's, and nothing frees their own
		// temp memory when they end.
		temp := runtime.Arena {
			backing_allocator  = support.process_allocator(),
			minimum_block_size = 4096,
		}
		defer runtime.arena_destroy(&temp)
		context.temp_allocator = runtime.arena_allocator(&temp)
		support.autorelease_scope()
		if path == nil {
			return
		}
		status := Status.Offline if darwin.nw_path_get_status(path) == NW_PATH_STATUS_UNSATISFIED else Status.Online
		path_changed := sync.atomic_exchange_explicit(&env.seen_initial, true, .Acq_Rel)
		env.callback.closure.call(env.callback.closure.env, status, path_changed)
	},
	)

	signal_for_cancel := support.arc_clone(cancel_signal)
	cancel_block := intrinsics.objc_block(
	signal_for_cancel,
	proc "c" (signal_for_cancel: ^Cancel_Signal) {
		// Uses no temp memory, as above.
		context = support.thread_context(signal_for_cancel.allocator)
		support.autorelease_scope()
		cancel_signal_signal(signal_for_cancel)
	},
	)

	// The monitor copies both blocks, which are on this proc's stack.
	darwin.nw_path_monitor_set_queue(monitor, queue)
	darwin.nw_path_monitor_set_update_handler(monitor, update_block)
	darwin.nw_path_monitor_set_cancel_handler(monitor, cancel_block)
	darwin.nw_path_monitor_start(monitor)

	self := new(Apple_Monitor, allocator)
	self^ = {
		platform_monitor = {vtable = &apple_monitor_vtable},
		monitor = monitor,
		queue = queue,
		cancel_signal = cancel_signal,
		_update_block = update_env,
		_cancel_block = signal_for_cancel,
		allocator = allocator,
	}
	return &self.platform_monitor
}
