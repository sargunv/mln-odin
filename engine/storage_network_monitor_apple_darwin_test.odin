#+build darwin
#+test
#+private file
package mln_engine

import "base:runtime"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// What the callback of a monitor saw of its first call.
First_Call :: struct {
	using arc:    support.Arc,
	done:         sync.One_Shot_Event,
	seen:         bool,
	path_changed: bool,
	own_temp:     bool, // Temp memory that isn't the thread's own.
}

// Network.framework runs the callback on a thread of its own, whose temp
// memory nothing frees when it ends: the callback gets temp memory that does
// not outlive the call.
@(test)
port__storage__network_monitor__apple__the_callback_has_temp_memory_of_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The monitor's thread can free the last reference to the callback.
	context.allocator = support.process_allocator()
	call := support.arc_create(First_Call{})
	defer support.arc_release(call)
	callback := support.arc_closure_create(
	support.arc_clone(call),
	proc(env: rawptr, _status: Status, path_changed: bool) {
		call := (^^First_Call)(env)^
		// The monitor's queue is serial.
		if call.seen {
			return
		}
		call.seen = true
		call.path_changed = path_changed
		call.own_temp = context.temp_allocator.data != &runtime.global_default_temp_allocator_data
		sync.one_shot_event_signal(&call.done)
	},
	proc(env: ^^First_Call) {support.arc_release(env^)},
	)
	monitor := network_monitor_start(callback, context.allocator)
	if !testing.expect(t, monitor != nil, "a monitor") do return
	sync.one_shot_event_wait(&call.done)
	platform_monitor_destroy(monitor)
	testing.expect(t, call.own_temp)
	testing.expect(t, !call.path_changed)
}
