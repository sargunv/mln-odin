#+build darwin
#+test
#+private file
package mln_sys_darwin

import "base:intrinsics"
import "core:sync"
import CF "core:sys/darwin/CoreFoundation"
import "core:testing"
import "mln:support/testkit"

Monitor_State :: struct {
	status:    i32, // atomic: the first path's status
	updates:   int, // atomic
	updated:   sync.One_Shot_Event,
	cancelled: sync.One_Shot_Event,
}

drain_noop :: proc "c" (_: rawptr) {}

// The handlers do only contextless work: they run on the monitor's queue.
@(test)
port__network__a_path_monitor_reports_a_path_then_cancels :: proc(t: ^testing.T) {
	testkit.begin(t)
	state: Monitor_State
	monitor := nw_path_monitor_create()
	if !testing.expect(t, monitor != nil, "nw_path_monitor_create") {
		return
	}
	queue := CF.dispatch_queue_create("org.maplibre.mln-rs.sys-darwin-test", nil)
	if !testing.expect(t, queue != nil, "dispatch_queue_create") {
		nw_release(monitor)
		return
	}
	nw_path_monitor_set_queue(monitor, queue)
	// The monitor copies both blocks, so these stack literals may go out of
	// scope; `state` outlives the monitor's last callback.
	nw_path_monitor_set_update_handler(
		monitor,
		intrinsics.objc_block(&state, proc "c" (path: nw_path_t, state: ^Monitor_State) {
				if path == nil {
					return
				}
				if sync.atomic_add_explicit(&state.updates, 1, .Acq_Rel) == 0 {
					sync.atomic_store_explicit(&state.status, i32(nw_path_get_status(path)), .Release)
					sync.one_shot_event_signal(&state.updated)
				}
			}),
	)
	nw_path_monitor_set_cancel_handler(monitor, intrinsics.objc_block(&state, proc "c" (state: ^Monitor_State) {
			sync.one_shot_event_signal(&state.cancelled)
		}))
	nw_path_monitor_start(monitor)

	// The first update is the current path, whatever the network.
	sync.one_shot_event_wait(&state.updated)
	status := nw_path_status_t(sync.atomic_load_explicit(&state.status, .Acquire))
	testing.expectf(t, status == .satisfied || status == .unsatisfied || status == .satisfiable, "status %v", status)

	nw_path_monitor_cancel(monitor)
	sync.one_shot_event_wait(&state.cancelled)
	// Drains the serial queue, so the cancel handler has returned.
	CF.dispatch_sync_f(queue, nil, drain_noop)
	nw_release(monitor)
	CF.dispatch_release(CF.dispatch_object_t{_dq = queue})
	testing.expect(t, sync.atomic_load_explicit(&state.updates, .Acquire) >= 1)
}
